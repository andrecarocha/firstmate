#!/usr/bin/env bash
# drive-live.sh <name> <fixed|base> <none|midturn|ack> <no-fm-home|fm-home>
# Real interactive Claude Code primary in a disposable checkout of this branch.
# Its tracked Stop hook runs the real host/arm/watcher. A main-only status event
# wakes it; its turn then runs a long command while a registered check prints.
set -u
NAME=$1 HOSTVER=$2 FLAG=$3 HOMEENV=$4
SRC=$PWD; BASE=ed7ea46a36af068badcd1c2adbcd268f3e75cd55
LAB=$(mktemp -d /tmp/fm-lab.XXXXXX); FM=$LAB/fm; S=$FM/state
while IFS= read -r v; do unset "$v"; done < <(env | grep -E '^(FM_[A-Z_]*|CLAUDECODE|CLAUDE_CODE_[A-Z_]+|CLAUDE_PID|CLAUDE_EFFORT|TMUX|TMUX_PANE|NO_MISTAKES_GATE)=' | cut -d= -f1)
export TMUX_TMPDIR=$LAB/tmux; mkdir -p "$TMUX_TMPDIR" "$FM" "$LAB/bin"
REALTMUX=$(command -v tmux); T() { "$REALTMUX" -L fm-lab "$@"; }
PROJ="$HOME/.claude/projects/$(printf %s "$FM" | sed 's/[^A-Za-z0-9]/-/g')"
say() { printf '[%s] %s\n' "$(date +%T)" "$*"; }
RC=0; check() { if eval "$2"; then say "PASS: $1"; else say "FAIL: $1"; RC=1; fi; }
until_() { local n=$1; shift; while [ "$n" -gt 0 ]; do eval "$*" && return 0; sleep 0.5; n=$((n-1)); done; return 1; }
labpids() { ps -A -o pid=,args= | awk -v l="$LAB/" 'index($0,l) && !/awk/ {print $1}'; }
cleanup() {
  T kill-server 2>/dev/null; sleep 1
  local p; for p in $(labpids); do kill -TERM "$p" 2>/dev/null; done; sleep 2
  for p in $(labpids); do kill -KILL "$p" 2>/dev/null; done
  rm -rf "${PROJ:?}" "$LAB"; say "teardown: lab processes left: $(labpids | wc -l)"
}
trap cleanup EXIT; trap 'exit 143' TERM INT
git ls-files -z | tar --null -T - -cf - | (cd "$FM" && tar -xf -)
[ "$HOSTVER" = fixed ] || git show "$BASE:bin/fm-supervision-host.sh" > "$FM/bin/fm-supervision-host.sh"
git -C "$FM" init -q -b main; git -C "$FM" add -A >/dev/null
git -C "$FM" -c user.name=t -c user.email=t@example.invalid commit -qm lab
mkdir -p "$S" "$FM/config" "$FM/data"; : > "$FM/config/supervision-host"
case $FLAG in midturn) : > "$FM/config/supervision-midturn-sweep";; ack) : > "$FM/config/supervision-handoff-ack";; esac
printf 'project=demo\nwindow=fm-demo\nharness=claude\n' > "$S/demo.meta"
printf '#!/usr/bin/env bash\nexit 1\n' > "$LAB/bin/tmux"   # no crew endpoints in this lab
cat > "$LAB/long-work.sh" <<SH
#!/usr/bin/env bash
touch $LAB/work.started; for i in \$(seq 100); do [ -e $LAB/work.release ] && break; sleep 1; done; echo work done
SH
chmod +x "$LAB/bin/tmux" "$LAB/long-work.sh"
{ echo "export FM_POLL=1 FM_SIGNAL_GRACE=0 FM_CHECK_INTERVAL=3 FM_HEARTBEAT=999999 CLAUDE_CODE_ENABLE_PROMPT_SUGGESTION=false PATH='$LAB/bin':\"\$PATH\""
  [ "$HOMEENV" = no-fm-home ] || echo "export FM_HOME='$FM'"; } > "$LAB/env"
say "scenario=$NAME host=$HOSTVER flag=$FLAG session=$HOMEENV  $(claude --version)"
T new-session -d -s primary -x 200 -y 50 -c "$FM" "sh -c '. $LAB/env; echo \$\$ > state/.lock; exec claude --model haiku --effort low --dangerously-skip-permissions'"
scr() { T capture-pane -p -t primary 2>/dev/null; }
pick() { local s c t n k=Down; s=$(scr); c=$(grep -n '❯' <<<"$s"|head -1|cut -d: -f1); t=$(grep -nF "$1" <<<"$s"|head -1|cut -d: -f1); [ -n "$c" ]&&[ -n "$t" ]||return; n=$((t-c)); [ $n -ge 0 ]||{ k=Up;n=$((-n)); }; while [ $n -gt 0 ]; do T send-keys -t primary $k; sleep .3; n=$((n-1)); done; T send-keys -t primary Enter; sleep 3; }
quiet=0
for _ in $(seq 60); do s=$(scr)
  case $s in *'Yes, I trust this folder'*) pick 'Yes, I trust this folder';quiet=0;; *'Yes, I accept'*) pick 'Yes, I accept';quiet=0;; *'external imports'*) pick 'Yes, allow external imports';quiet=0;;
   *'❯'*) quiet=$((quiet+1)); [ $quiet -ge 5 ] && break;; esac; sleep 1; done
CP=$(cat "$S/.lock"); kill -0 "$CP" 2>/dev/null || { say "FAIL: setup, Claude exited during startup"; exit 1; }
say "claude pid $CP; FM_HOME in its environment: $(tr '\0' '\n' < /proc/$CP/environ | grep '^FM_HOME=' || echo '<unset>')"
T send-keys -t primary -l "This is an isolated Firstmate test lab, not a real fleet. Reply with exactly READY now and use no tools. If a hook message says TURN WOULD END BLIND, just reply READY again with no tools. Later, when a \"Stop hook feedback\" message containing the words \"firstmate watcher wake\" wakes you, do exactly this and nothing else: first run \`$LAB/long-work.sh\` in the foreground with the Bash tool (timeout 120000), then run \`bin/fm-wake-drain.sh\` once, then run the exact \`bin/fm-wake-drain.sh --ack-through ...\` command its WAKE_ACK_REQUIRED line prints, then reply with exactly ACKED. Never run any other command."
sleep 1; T send-keys -t primary Enter
hostpid() { awk -F '\t' '$1=="host"{print $2;exit}' "$S/.supervision-host" 2>/dev/null; }
alive() { [ -n "${1:-}" ] && kill -0 "$1" 2>/dev/null; }
wpid() { cat "$S/.watch.lock/pid" 2>/dev/null; }
owner() { cut -f1 "$S/.supervision-handoff-owner" 2>/dev/null; }
rows() { grep -c probe "$S/.wake-queue" 2>/dev/null; true; }
until_ 240 'alive "$(hostpid)" && alive "$(wpid)"' || { say "FAIL: setup, host never parked"; scr; exit 1; }
until_ 60 'scr | grep -q "● READY"'; until_ 60 '! scr | grep -q "esc to interrupt"'; sleep 12; until_ 60 'alive "$(wpid)"'
[ ! -e "$LAB/work.started" ] || { say "FAIL: setup, long turn began before the event"; exit 1; }
say "primary idle; host $(hostpid) parked on watcher $(wpid)"
printf 'needs-decision [at=%s] [key=e1]: pick export format A or B\n' "$(date +%s)" >> "$S/demo.status"
say "main-only event appended"
until_ 240 '[ -e $LAB/work.started ]' || { say "FAIL: primary was never woken into its long turn"; scr; cat "$S/.supervision-host.log"; exit 1; }
until_ 60 'grep -q "pass-through.*main-only" "$S/.supervision-host.log"'
say "primary was woken and its long turn is running"
feedback=$(cat "$PROJ"/*.jsonl | jq -r 'select(.type=="queue-operation" and .operation=="enqueue")|.content|tostring' | grep -E 'signal:|supervision-host:|FAILED')
say "Stop hook feedback delivered to Claude:"; sed 's/^/    /' <<<"$feedback"
say "host log:"; sed 's/^/    /' "$S/.supervision-host.log"
printf '#!/usr/bin/env bash\necho probe due\n' > "$S/probe.check.sh"; chmod 700 "$S/probe.check.sh"
FM_HOME=$FM "$FM/bin/fm-check-register.sh" probe
W0=$(wpid); O0=$(owner)
say "mid-turn: watcher=${W0:-none} alive=$(alive "$W0" && echo yes || echo no) detached owner=${O0:-none} alive=$(alive "$O0" && echo yes || echo no)"
[ -z "$O0" ] || say "owner command: $(tr '\0' ' ' < /proc/$O0/cmdline) | $(tr '\0' '\n' < /proc/$O0/environ | grep '^FM_HOME=')"
for _ in $(seq 9); do sleep 5; say "  watcher=$(wpid) alive=$(alive "$(wpid)" && echo yes || echo no) queued check results=$(rows)"; done
R=$(rows); R=${R:-0}; ERR='could not be verified'
scr > "$LAB/screen"; T capture-pane -e -p -t primary > "$OUT/$NAME.screen.ansi"
check "fixture: the close took the main-only path with no engine turn" 'grep -q "pass-through.attended.main-only" "$S/.supervision-host.log" && ! grep -q "	handled	" "$S/.supervision-host.log"'
check "main's long turn is still running (no check result delivered mid-turn)" 'ps -A -o args= | grep -q "bash $LAB/[l]ong-work.sh" && grep -q "signal:" <<<"$feedback" && ! grep -q probe <<<"$(cat "$PROJ"/*.jsonl)"'
if [ "$FLAG" = none ]; then
  check "flag absent: one-shot successor only, exactly one result, no owner" '[ "$R" -eq 1 ] && [ -z "$O0" ] && ! alive "$(wpid)"'
elif [ "$HOSTVER" = base ]; then
  check "base reproduces the reported bug: failure line shown" 'grep -q "supervision-host: the mid-turn sweep successor could not be verified" <<<"$feedback"'
  check "base reproduces the reported bug: no detached owner, checks do not repeat" '[ -z "$O0" ] && [ "$R" -le 1 ]'
else
  check "no 'could not be verified' line delivered" '! grep -q "$ERR" <<<"$feedback"'
  check "detached owner alive and pinned to the lab home" 'alive "$O0" && tr "\0" "\n" < /proc/$O0/environ | grep -qx "FM_HOME=$FM"'
  check "check kept its cadence mid-turn (>=3 results queued, got $R)" '[ "$R" -ge 3 ]'
fi
rm -f "$S/probe.check.sh"; starts=$(grep -c '	start	gen=' "$S/.supervision-host.log"); touch "$LAB/work.release"
say "long command released"
if [ "$HOSTVER" = fixed ]; then
  until_ 240 '[ "$(grep -c "	start	gen=" "$S/.supervision-host.log")" -gt "$starts" ] && [ -z "$(owner)" ] && alive "$(hostpid)" && alive "$(wpid)"'
  sleep 3
  arms=$(ps -A -o pid=,ppid=,args= | awk -v a="$FM/bin/fm-watch-arm.sh" '$3~/bash$/&&$4==a{p[$1]=$2}END{for(i in p)if(!(p[i] in p))print i,p[i]}')
  say "after the turn end: host=$(hostpid) watcher=$(wpid) arms (pid ppid): $arms owner=$(owner)"
  check "next park owns one live cycle and the detached owner is gone" 'alive "$(hostpid)" && alive "$(wpid)" && [ -z "$(owner)" ] && ! alive "$O0" && [ "$(grep -c . <<<"$arms")" -eq 1 ]'
fi
say "final host log:"; sed 's/^/    /' "$S/.supervision-host.log"; say "screen:"; scr | grep -v '^ *$' | tail -25 | sed 's/^/    /'
say "RESULT rc=$RC"; exit $RC
