#!/usr/bin/env bash
# Routing, caps, window, budget, lock and guards of bin/night-shift, against the fake agent-kit.
. "$(dirname "$0")/lib.sh"

echo "# routing: 0 fires the same repo again; 5, 2 and 3 move on"
setup
A=$(make_repo acme-app) B=$(make_repo acme-api) C=$(make_repo acme-web)
repos "$A" "$B" "$C"
write_config
queue acme-app "0 1.00 k1 completed" "0 1.25 k2 completed" "5 0.40 k3 agent requested stop: which database?"
queue acme-api "2 0.30 - gate reached; gate exit pending"
queue acme-web "3 0.10 - Circuit's Dead: job exited with code 1"
run_loop
eq "fire order" "acme-app acme-app acme-app acme-api acme-web" "$(order)"
eq "exit 3 when a repo is broken" 3 "$RC"
log=$(cat "$XDG_STATE_HOME/night-shift/runs.tsv")
contains "run log has the question" "$log" "agent requested stop: which database?"
contains "run log has the end event" "$log" "event:end"
eq "one run-log line per fire plus start and end" 7 "$(wc -l <"$XDG_STATE_HOME/night-shift/runs.tsv" | tr -d ' ')"
eq "run log cost field" "1.25" "$(awk -F'\t' 'NR == 3 { print $6 }' "$XDG_STATE_HOME/night-shift/runs.tsv")"
check "fire output kept" test "$(ls "$XDG_STATE_HOME/night-shift/fires" | wc -l | tr -d ' ')" -eq 5

echo "# exit 5 alone ends with 5 (waiting for you is not a failure)"
setup
A=$(make_repo acme-app)
repos "$A"
write_config
queue acme-app "5 0.40 k3 agent requested stop: pick a name"
run_loop
eq "exit 5" 5 "$RC"

echo "# plan exhausted moves on without refiring"
setup
A=$(make_repo acme-app) B=$(make_repo acme-api)
repos "$A" "$B"
write_config
queue acme-app "0 0.20 - plan exhausted: nothing to do"
queue acme-api "0 0.50 k1 completed" "0 0.20 - plan exhausted: nothing to do"
run_loop
eq "fire order" "acme-app acme-api acme-api" "$(order)"
eq "exit 0" 0 "$RC"

echo "# per-repo cap"
setup
A=$(make_repo acme-app) B=$(make_repo acme-api)
repos "$A max_fires=2" "$B"
write_config
queue acme-app "0 0.1 k1 completed" "0 0.1 k2 completed" "0 0.1 k3 completed"
queue acme-api "5 0.1 k1 agent requested stop: question"
run_loop
eq "acme-app stops at max_fires=2" "acme-app acme-app acme-api" "$(order)"

echo "# a second pass revisits repos that still had work at their cap"
setup
A=$(make_repo acme-app) B=$(make_repo acme-api)
repos "$A max_fires=1" "$B"
write_config NS_PASSES=2
queue acme-app "0 0.1 k1 completed" "5 0.1 k2 agent requested stop: question"
queue acme-api "2 0.1 - gate reached"
run_loop
eq "pass 2 returns to acme-app only" "acme-app acme-api acme-app" "$(order)"

echo "# night cap"
setup
A=$(make_repo acme-app) B=$(make_repo acme-api)
repos "$A max_fires=2" "$B"
write_config NS_MAX_FIRES_NIGHT=3
queue acme-app "0 0.1 k1 completed" "0 0.1 k2 completed"
queue acme-api "0 0.1 k1 completed" "0 0.1 k2 completed"
run_loop
eq "three fires in total" "acme-app acme-app acme-api" "$(order)"
contains "end reason" "$(cat "$XDG_STATE_HOME/night-shift/runs.tsv")" "night cap of 3 fires"

echo "# window end: a fire starts only when its whole --window-min fits"
setup
A=$(make_repo acme-app)
repos "$A max_fires=20"
# window 23:00 to 01:00, 30 min per fire, the fake moves the clock 30 min per fire
write_config NS_WINDOW_END=01:00 NS_MAX_FIRES_NIGHT=20
queue acme-app "0 0.1 k1 x" "0 0.1 k2 x" "0 0.1 k3 x" "0 0.1 k4 x" "0 0.1 k5 x" "0 0.1 k6 x"
run_loop
eq "four fires fit in two hours" 4 "$(wc -l <"$FAKE_CALLS" | tr -d ' ')"
contains "end reason" "$(cat "$XDG_STATE_HOME/night-shift/runs.tsv")" "window end"
contains "--window-min passed" "$(head -n 1 "$FAKE_CALLS")" "--window-min 30"

echo "# outside the window nothing fires"
setup
A=$(make_repo acme-app)
repos "$A"
write_config
echo $((T0 + 8 * 3600)) >"$NIGHT_SHIFT_TEST_CLOCK" # 07:00
queue acme-app "0 0.1 k1 x"
run_loop
eq "no fire at 07:00" 0 "$(wc -l <"$FAKE_CALLS" | tr -d ' ')"
eq "exit 0" 0 "$RC"

echo "# started mid-window, the night still starts at the window start"
setup
A=$(make_repo acme-app)
repos "$A"
write_config NS_NIGHT_BUDGET_USD=10
mkdir -p "$A/.cursor/context"
# spent at 23:30 tonight; the loop is started at 02:00
echo '{"at":"2026-11-27T23:30:00.000Z","repo":"acme-app","cost_usd":4,"exit":0,"outcome":"ok"}' >"$A/.cursor/context/cost-ledger.ndjson"
echo $((T0 + 3 * 3600)) >"$NIGHT_SHIFT_TEST_CLOCK"
queue acme-app "5 0.1 k1 agent requested stop: q"
run_loop
contains "earlier spend tonight still counts" "$(cat "$FAKE_CALLS")" "--budget-remaining=6.00"

echo "# local time: the window follows the local clock, not UTC"
setup
export TZ='<-03>3' # UTC-3, written without a place name
A=$(make_repo acme-app)
repos "$A"
write_config NS_WINDOW_START=20:00 NS_WINDOW_END=03:00 NS_NIGHT_BUDGET_USD=10
mkdir -p "$A/.cursor/context"
# 22:50 UTC is 19:50 local (before the window, not tonight); 23:30 UTC is 20:30 local (tonight)
{
  echo '{"at":"2026-11-27T22:50:00.000Z","repo":"acme-app","cost_usd":5,"exit":0,"outcome":"ok"}'
  echo '{"at":"2026-11-27T23:30:00.000Z","repo":"acme-app","cost_usd":1,"exit":0,"outcome":"ok"}'
} >"$A/.cursor/context/cost-ledger.ndjson"
echo $((T0 + 5 * 3600)) >"$NIGHT_SHIFT_TEST_CLOCK" # 04:00 UTC = 01:00 local
queue acme-app "5 0.1 k1 agent requested stop: q"
run_loop
contains "only spend since 20:00 local counts" "$(cat "$FAKE_CALLS")" "--budget-remaining=9.00"
: >"$FAKE_CALLS"
echo $((T0 + 6 * 3600 + 1860)) >"$NIGHT_SHIFT_TEST_CLOCK" # 05:31 UTC = 02:31 local: a 30 min fire no longer fits
run_loop
eq "no fire when it would end after 03:00 local" 0 "$(wc -l <"$FAKE_CALLS" | tr -d ' ')"
export TZ=UTC

echo "# budget: night and month left from every ledger, the smaller one passed"
setup
A=$(make_repo acme-app) B=$(make_repo acme-api)
repos "$A" "$B"
write_config NS_NIGHT_BUDGET_USD=10 NS_MONTH_BUDGET_USD=20 NS_TICK_BUDGET_USD=2
mkdir -p "$A/.cursor/context" "$B/.cursor/context"
{
  echo '{"at":"2026-11-27T23:10:00.000Z","repo":"acme-app","cost_usd":3.00,"exit":0,"outcome":"ok"}'
  echo '{"at":"2026-11-03T02:00:00.000Z","repo":"acme-app","cost_usd":4.00,"exit":0,"outcome":"ok"}'
  echo '{"at":"2026-10-30T02:00:00.000Z","repo":"acme-app","cost_usd":10.00,"exit":0,"outcome":"ok"}'
  echo 'not json'
} >"$A/.cursor/context/cost-ledger.ndjson"
{
  echo '{"at":"2026-11-27T23:20:00.000Z","repo":"acme-api","cost_usd":2.50,"exit":0,"outcome":"ok"}'
  echo '{"at":"2026-11-27T23:25:00.000Z","repo":"acme-api","cost_usd":null,"exit":2,"outcome":"needs-operator"}'
} >"$B/.cursor/context/cost-ledger.ndjson"
queue acme-app "0 1.00 k1 completed" "2 null - budget: 3.50 left is below the per-tick cap 2 x 1 tick"
queue acme-api "0 1.00 k1 completed"
run_loop
eq "first fire gets night 10 - 5.50" "--budget-remaining=4.50" "$(head -n 1 "$FAKE_CALLS" | tr ' \t' '\n\n' | grep budget-remaining)"
eq "second fire sees the first fire's cost" "--budget-remaining=3.50" "$(sed -n 2p "$FAKE_CALLS" | tr ' \t' '\n\n' | grep budget-remaining)"
eq "a budget refusal ends the night (acme-api not fired)" "acme-app acme-app" "$(order)"
contains "end reason" "$(cat "$XDG_STATE_HOME/night-shift/runs.tsv")" "budget: countdown refused the fire"

echo "# budget: the month ceiling wins when it is lower"
setup
A=$(make_repo acme-app)
repos "$A"
write_config NS_NIGHT_BUDGET_USD=10 NS_MONTH_BUDGET_USD=8
mkdir -p "$A/.cursor/context"
echo '{"at":"2026-11-10T02:00:00.000Z","repo":"acme-app","cost_usd":6.255,"exit":0,"outcome":"ok"}' >"$A/.cursor/context/cost-ledger.ndjson"
queue acme-app "5 0.1 k1 agent requested stop: q"
run_loop
contains "month left 1.745 rounds down to 1.74" "$(cat "$FAKE_CALLS")" "--budget-remaining=1.74"

echo "# budget exhausted: no fire at all"
setup
A=$(make_repo acme-app)
repos "$A"
write_config NS_NIGHT_BUDGET_USD=5
mkdir -p "$A/.cursor/context"
echo '{"at":"2026-11-27T23:05:00.000Z","repo":"acme-app","cost_usd":5.00,"exit":0,"outcome":"ok"}' >"$A/.cursor/context/cost-ledger.ndjson"
queue acme-app "0 0.1 k1 x"
run_loop
eq "no fire" 0 "$(wc -l <"$FAKE_CALLS" | tr -d ' ')"
contains "end reason" "$(cat "$XDG_STATE_HOME/night-shift/runs.tsv")" "budget exhausted"

echo "# no budget configured: no --budget-remaining flag"
setup
A=$(make_repo acme-app)
repos "$A"
write_config
queue acme-app "5 0.1 k1 agent requested stop: q"
run_loop
lacks "flag absent" "$(cat "$FAKE_CALLS")" "budget-remaining"

echo "# api-key billing refuses to run without a ceiling"
setup
A=$(make_repo acme-app)
repos "$A"
write_config NS_BILLING=api-key
run_loop
eq "exit 1" 1 "$RC"
contains "message" "$OUT" "needs NS_NIGHT_BUDGET_USD or NS_MONTH_BUDGET_USD"

echo "# model per task class, and no --model when the repo names none"
setup
A=$(make_repo acme-app) B=$(make_repo acme-api) C=$(make_repo acme-web)
repos "$A class=triage" "$B" "$C class=code model=custom-model"
write_config NS_MODEL_TRIAGE=small-model NS_MODEL_CODE=top-model
queue acme-app "5 0.1 k1 agent requested stop: q"
queue acme-api "5 0.1 k1 agent requested stop: q"
queue acme-web "5 0.1 k1 agent requested stop: q"
run_loop
contains "triage maps to the small model" "$(sed -n 1p "$FAKE_CALLS")" "--model small-model"
lacks "no class, no --model" "$(sed -n 2p "$FAKE_CALLS")" "--model"
contains "model= overrides the class" "$(sed -n 3p "$FAKE_CALLS")" "--model custom-model"

echo "# lock: a second instance does not fire; a stale lock is taken over"
setup
A=$(make_repo acme-app)
repos "$A"
write_config
mkdir -p "$XDG_STATE_HOME/night-shift/lock"
echo $$ >"$XDG_STATE_HOME/night-shift/lock/pid"
queue acme-app "5 0.1 k1 agent requested stop: q"
run_loop
eq "held lock: no fire" 0 "$(wc -l <"$FAKE_CALLS" | tr -d ' ')"
contains "held lock: message" "$OUT" "another night-shift is running"
check "held lock left in place" test -d "$XDG_STATE_HOME/night-shift/lock"
( exit 0 ) & dead=$!
wait "$dead"
echo "$dead" >"$XDG_STATE_HOME/night-shift/lock/pid"
run_loop
eq "stale lock: fired" 1 "$(wc -l <"$FAKE_CALLS" | tr -d ' ')"
check "lock released at the end" test ! -e "$XDG_STATE_HOME/night-shift/lock"

echo "# guards: repo not marked as owned, kill switch, subscription strips a stray key, version pin"
setup
A=$(make_repo acme-app no) B=$(make_repo acme-api)
repos "$A" "$B"
write_config
queue acme-api "5 0.1 k1 agent requested stop: q"
export ANTHROPIC_API_KEY=test-not-a-real-key
run_loop
unset ANTHROPIC_API_KEY
eq "unowned repo skipped" "acme-api" "$(order)"
contains "skip logged" "$(cat "$XDG_STATE_HOME/night-shift/runs.tsv")" "not marked as owned"
contains "subscription billing: no key in the fire" "$(cat "$FAKE_CALLS")" "key=unset"
eq "exit 3 (skipped repo is broken)" 3 "$RC"
touch "$XDG_CONFIG_HOME/night-shift/STOP"
: >"$FAKE_CALLS"
queue acme-api "5 0.1 k1 agent requested stop: q"
run_loop
eq "kill switch: no fire" 0 "$(wc -l <"$FAKE_CALLS" | tr -d ' ')"
rm "$XDG_CONFIG_HOME/night-shift/STOP"
write_config NS_KIT_VERSION=9.9.9
run_loop
eq "version pin mismatch: exit 1" 1 "$RC"
contains "version message" "$OUT" "pins 9.9.9"

echo "# config: a group-writable config is refused; --check reports"
setup
A=$(make_repo acme-app)
repos "$A"
write_config
chmod 664 "$XDG_CONFIG_HOME/night-shift/config.env"
run_loop
eq "group-writable config: exit 1" 1 "$RC"
chmod 600 "$XDG_CONFIG_HOME/night-shift/config.env"
run_loop --check
eq "--check: exit 0" 0 "$RC"
contains "--check lists the repo" "$OUT" "repo $A: ok"
eq "--check fires nothing" 0 "$(wc -l <"$FAKE_CALLS" | tr -d ' ')"

echo "# api-key billing goes through the key wrapper"
setup
A=$(make_repo acme-app)
repos "$A"
printf 'test-key-value-123\n' >"$TMP/key"
chmod 600 "$TMP/key"
write_config NS_BILLING=api-key NS_NIGHT_BUDGET_USD=5 "NS_API_KEY_FILE=$TMP/key"
export FAKE_KEY_SEEN=$TMP/seen
queue acme-app "5 0.1 k1 agent requested stop: q"
run_loop
eq "the fire received the key" "test-key-value-123" "$(cat "$TMP/seen")"
lacks "the key is not in the loop output" "$OUT" "test-key-value-123"
lacks "the key is not in the run log" "$(cat "$XDG_STATE_HOME/night-shift/runs.tsv")" "test-key-value-123"
chmod 644 "$TMP/key"
: >"$FAKE_CALLS"
run_loop
eq "bad key mode: the night stops with exit 1" 1 "$RC"
eq "bad key mode: countdown never ran" 0 "$(wc -l <"$FAKE_CALLS" | tr -d ' ')"

echo "# api-key billing with --config outside the default location reaches the key wrapper"
setup
A=$(make_repo acme-app)
repos "$A"
printf 'other-key-value-456\n' >"$TMP/other.key"
chmod 600 "$TMP/other.key"
write_config NS_BILLING=api-key NS_NIGHT_BUDGET_USD=5 "NS_API_KEY_FILE=$TMP/other.key" "NS_KILL_SWITCH=$TMP/halt" "NS_REPOS_FILE=$XDG_CONFIG_HOME/night-shift/repos"
mv "$XDG_CONFIG_HOME/night-shift/config.env" "$TMP/other.env"
export FAKE_KEY_SEEN=$TMP/seen
queue acme-app "5 0.1 k1 agent requested stop: q"
run_loop --config "$TMP/other.env"
eq "the wrapper read the key file from that config" "other-key-value-456" "$(cat "$TMP/seen" 2>/dev/null)"
touch "$TMP/halt"
: >"$FAKE_CALLS"
queue acme-app "5 0.1 k1 agent requested stop: q"
run_loop --config "$TMP/other.env"
eq "the kill switch from that config holds" 0 "$(wc -l <"$FAKE_CALLS" | tr -d ' ')"

finish
