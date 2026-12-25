#!/usr/bin/env bash
# NS_HOLD_HOOK: waiting for a free machine before each fire, against the fake agent-kit. The waits move the
# test clock instead of sleeping; only the hook's own time limit is real time (1 s here).
. "$(dirname "$0")/lib.sh"

log() { cat "$XDG_STATE_HOME/night-shift/runs.tsv"; }
events() { awk -F'\t' -v e="event:$1" '$5 == e { print $9 }' "$XDG_STATE_HOME/night-shift/runs.tsv"; }
fires() { wc -l <"$FAKE_CALLS" | tr -d ' '; }
# hook LINE...: a hook script. It counts its calls in $TMP/asked and has the count in $n.
hook() {
  {
    echo "echo x >>'$TMP/asked'"
    echo "n=\$(wc -l <'$TMP/asked' | tr -d ' ')"
    printf '%s\n' "$@"
  } >"$TMP/hook.sh"
}
asked() { wc -l <"$TMP/asked" | tr -d ' '; }
gone() { # PID: true once the process is gone (it may take a moment to be reaped)
  local k
  for k in 1 2 3 4 5 6 7 8 9 10; do kill -0 "$1" 2>/dev/null || return 0; sleep 0.2; done
  return 1
}
one_repo() { # KEY=VALUE...: a fresh setup with one repo and the hook script configured
  setup
  A=$(make_repo acme-app)
  repos "$A"
  write_config "NS_HOLD_HOOK='sh $TMP/hook.sh'" "$@"
}

echo "# free: every fire asks first, and nothing is logged about it"
one_repo
hook 'exit 0'
queue acme-app "0 0.1 k1 completed" "0 0.1 k2 completed" "5 0.1 k3 agent requested stop: q"
run_loop
eq "three fires" 3 "$(fires)"
eq "asked once per fire" 3 "$(asked)"
eq "exit 5, as without a hook" 5 "$RC"
lacks "no hold event" "$(log)" "event:hold"

echo "# busy, then free: waits, logs changes only, recomputes the budget, fires"
one_repo NS_NIGHT_BUDGET_USD=10
mkdir -p "$A/.cursor/context"
# While it is busy, another job in the same clone spends 4 USD.
hook "[ \$n -ne 2 ] || echo '{\"at\":\"2026-11-27T23:01:00.000Z\",\"repo\":\"acme-app\",\"cost_usd\":4,\"exit\":0}' >>'$A/.cursor/context/cost-ledger.ndjson'" \
  'if [ $n -le 3 ]; then echo "backup is running"; echo "second line"; exit 1; fi' \
  'if [ $n -le 5 ]; then echo "build is running"; exit 1; fi'
queue acme-app "5 0.1 k1 agent requested stop: q"
run_loop
eq "one fire" 1 "$(fires)"
eq "asked until free" 6 "$(asked)"
eq "one event per reason, first line only" "backup is running,build is running" "$(events hold | paste -sd, -)"
eq "one end of the wait: five polls of 60 s" "waited 5 min" "$(events hold-end)"
contains "budget computed after the wait" "$(cat "$FAKE_CALLS")" "--budget-remaining=6.00"
lacks "the end cause does not mention a wait that ended" "$(events end)" "waiting"

echo "# the hook is asked again before the next fire, also in the next repo"
setup
A=$(make_repo acme-app) B=$(make_repo acme-api)
repos "$A" "$B"
write_config "NS_HOLD_HOOK='sh $TMP/hook.sh'" NS_HOLD_POLL_S=600
hook 'if [ $n -eq 2 ]; then echo "in use"; exit 1; fi'
queue acme-app "5 0.1 k1 agent requested stop: q"
queue acme-api "5 0.1 k1 agent requested stop: q"
run_loop
eq "both repos fired" "acme-app acme-api" "$(order)"
eq "the wait between them used NS_HOLD_POLL_S" "waited 10 min" "$(events hold-end)"

echo "# busy until the window end: no fire, and the cause says why, in the report too"
one_repo NS_HOLD_POLL_S=1000
hook 'echo "backup is running"; exit 1'
queue acme-app "0 0.1 k1 completed"
run_loop
eq "no fire" 0 "$(fires)"
eq "a busy night is not a failure" 0 "$RC"
contains "end cause" "$(events end)" "window end while waiting: backup is running; 0 fires"
eq "one hold event for the whole wait" 1 "$(events hold | wc -l | tr -d ' ')"
eq "one end of the wait" 1 "$(events hold-end | wc -l | tr -d ' ')"
# The last fire could start at 05:30, so the last question is asked then and not at 06:00.
eq "the wait stops at the last possible start" "$((T0 + 23400 + 1))" "$(cat "$NIGHT_SHIFT_TEST_CLOCK")"
OUT=$("$ROOT/bin/night-shift-report" --no-hook 2>&1)
contains "report: the cause" "$OUT" "Night ended: window end while waiting: backup is running; 0 fires."
contains "report: nothing broken" "$OUT" "## Broken (0)"

echo "# exit 1 without a reason still waits"
one_repo NS_HOLD_POLL_S=9000
hook 'exit 1'
queue acme-app "0 0.1 k1 completed"
run_loop
eq "no fire" 0 "$(fires)"
contains "a reason is logged" "$(events hold)" "no reason given by the hold hook"

echo "# any other exit: the night ends as broken, nothing fires"
for code in 2 126 127 130; do
  one_repo
  hook "echo 'cannot tell' >&2" "exit $code"
  queue acme-app "0 0.1 k1 completed"
  run_loop
  eq "exit $code: no fire" 0 "$(fires)"
  eq "exit $code: the night is broken" 3 "$RC"
  contains "exit $code: end cause" "$(events end)" "hold hook exited $code: cannot tell; 0 fires"
done
OUT=$("$ROOT/bin/night-shift-report" --no-hook 2>&1)
contains "report: listed as broken" "$OUT" "## Broken (1)"
contains "report: which key and why" "$OUT" "- \`NS_HOLD_HOOK\`: hold hook exited 130: cannot tell"

echo "# a hook that does not exist, and one that fails after a wait"
setup
A=$(make_repo acme-app)
repos "$A"
write_config "NS_HOLD_HOOK=$TMP/no-such-hook"
queue acme-app "0 0.1 k1 completed"
run_loop
eq "missing command: no fire" 0 "$(fires)"
eq "missing command: broken" 3 "$RC"
contains "missing command: status" "$(events hold-error)" "hold hook exited 127"
one_repo
hook 'if [ $n -eq 1 ]; then echo "in use"; exit 1; fi' 'exit 4'
queue acme-app "0 0.1 k1 completed"
run_loop
eq "fails after a wait: no fire" 0 "$(fires)"
eq "fails after a wait: broken" 3 "$RC"
eq "fails after a wait: the wait is closed" "waited 1 min, no fire" "$(events hold-end)"
eq "fails after a wait: end cause" "hold hook exited 4; 0 fires" "$(events end)"

echo "# kill switch during a wait, and while the hook runs"
one_repo
hook "[ \$n -lt 3 ] || touch '$XDG_CONFIG_HOME/night-shift/STOP'" 'echo "in use"; exit 1'
queue acme-app "0 0.1 k1 completed"
run_loop
eq "no fire" 0 "$(fires)"
eq "not asked again after the switch" 3 "$(asked)"
contains "end cause" "$(events end)" "kill switch"
contains "end cause names the wait" "$(events end)" "while waiting: in use"
one_repo
hook "touch '$XDG_CONFIG_HOME/night-shift/STOP'"
queue acme-app "0 0.1 k1 completed"
run_loop
eq "the switch wins over a hook that says free" 0 "$(fires)"
contains "end cause" "$(events end)" "kill switch"

echo "# a free answer that comes too late does not fire past the window"
one_repo
hook "echo $((T0 + 23401)) >'$TMP/clock'"
queue acme-app "0 0.1 k1 completed"
run_loop
eq "no fire" 0 "$(fires)"
contains "end cause" "$(events end)" "window end; 0 fires"

echo "# a hook that hangs once is a wait; what it started is killed"
one_repo NS_HOLD_TIMEOUT_S=1
hook 'if [ $n -eq 1 ]; then trap "" TERM; sleep 300 & echo $! >"$0.child"; echo $$ >"$0.pid"; wait; fi'
queue acme-app "5 0.1 k1 agent requested stop: q"
run_loop
eq "fires once the hook answers" 1 "$(fires)"
contains "the reason" "$(events hold)" "hold hook did not answer in 1 s"
eq "not an error" "" "$(events hold-error)"
check "the hook is gone" gone "$(cat "$TMP/hook.sh.pid")"
check "its child is gone" gone "$(cat "$TMP/hook.sh.child")"

echo "# a hook that always hangs cannot hold the night past the window, and is reported"
one_repo NS_HOLD_TIMEOUT_S=1 NS_HOLD_POLL_S=9000
hook 'sleep 300'
queue acme-app "0 0.1 k1 completed"
mkdir "$TMP/tmpdir"
TMPDIR=$TMP/tmpdir run_loop
eq "no fire" 0 "$(fires)"
eq "broken: the hook stopped answering" 3 "$RC"
contains "end cause" "$(events end)" "window end while waiting: hold hook did not answer in 1 s"
contains "report lists it" "$("$ROOT/bin/night-shift-report" --no-hook 2>&1)" "still so at the window end"
eq "no temporary files left" "" "$(ls "$TMP/tmpdir")"

echo "# stopping the loop while the hook hangs"
one_repo
hook 'echo $$ >"$0.pid"; sleep 300'
queue acme-app "0 0.1 k1 completed"
"$ROOT/bin/night-shift" >/dev/null 2>&1 &
loop=$!
for k in $(seq 50); do [ -s "$TMP/hook.sh.pid" ] && break; sleep 0.1; done
kill "$loop"
wait "$loop"
eq "exit 143" 143 "$?"
check "the hook is gone" gone "$(cat "$TMP/hook.sh.pid")"
check "the lock is released" test ! -e "$XDG_STATE_HOME/night-shift/lock"
eq "no fire" 0 "$(fires)"

echo "# stopping the loop between two questions does not wait for the poll (real clock)"
now=$(date +%s)
one_repo NS_HOLD_POLL_S=300 "NS_WINDOW_START=$(date -u -d "@$now" +%H:%M 2>/dev/null || date -u -r "$now" +%H:%M)" \
  "NS_WINDOW_END=$(date -u -d "@$((now + 7200))" +%H:%M 2>/dev/null || date -u -r $((now + 7200)) +%H:%M)"
hook 'echo "in use"; exit 1'
env -u NIGHT_SHIFT_TEST_CLOCK "$ROOT/bin/night-shift" >/dev/null 2>&1 &
loop=$!
for k in $(seq 50); do grep -q event:hold "$XDG_STATE_HOME/night-shift/runs.tsv" 2>/dev/null && break; sleep 0.1; done
sleep 0.3
t=$SECONDS
kill "$loop"
wait "$loop"
eq "exit 143" 143 "$?"
check "at once" test $((SECONDS - t)) -lt 5
eq "asked once" 1 "$(asked)"

echo "# --check says what the hook answers now, and fires nothing"
one_repo NS_HOLD_TIMEOUT_S=1
hook 'exit 0'
run_loop --check
contains "free" "$OUT" "hold hook: free"
eq "free: exit 0" 0 "$RC"
hook 'echo "backup is running"; exit 1'
run_loop --check
contains "busy" "$OUT" "a fire would wait now: backup is running"
eq "busy: exit 0" 0 "$RC"
hook 'exit 7'
run_loop --check
contains "error" "$OUT" "hold hook exited 7"
eq "error: exit 1" 1 "$RC"
hook 'sleep 300'
run_loop --check
contains "no answer" "$OUT" "hold hook did not answer in 1 s"
eq "no answer: exit 1" 1 "$RC"
eq "nothing fired" 0 "$(fires)"
check "nothing logged" test ! -e "$XDG_STATE_HOME/night-shift/runs.tsv"

echo "# without a hook nothing changes; bad values are refused"
setup
A=$(make_repo acme-app)
repos "$A"
write_config
run_loop --check
contains "--check says there is none" "$OUT" "hold hook: not set"
queue acme-app "0 0.1 k1 completed" "5 0.1 k2 agent requested stop: q"
run_loop
eq "two fires" 2 "$(fires)"
lacks "no hold event" "$(log)" "hold"
eq "start, two fires, end" 4 "$(log | wc -l | tr -d ' ')"
write_config NS_HOLD_POLL_S=0
run_loop
eq "NS_HOLD_POLL_S=0: exit 1" 1 "$RC"
write_config NS_HOLD_TIMEOUT_S=soon
run_loop
eq "NS_HOLD_TIMEOUT_S=soon: exit 1" 1 "$RC"

finish
