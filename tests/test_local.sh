#!/usr/bin/env bash
# Gateway variables reach the fire, and NS_BILLING=local: fail-closed guards, no budgets, no made-up spend.
. "$(dirname "$0")/lib.sh"

run_report() { OUT=$("$ROOT/bin/night-shift-report" "$@" 2>&1); RC=$?; }
calls() { cat "$FAKE_CALLS"; }

echo "# gateway variables written in config.env (not exported) reach the fire"
setup
A=$(make_repo acme-app)
repos "$A"
write_config "ANTHROPIC_BASE_URL=http://127.0.0.1:11434" "ANTHROPIC_AUTH_TOKEN=gw-token-value-789"
queue acme-app "5 0.1 k1 agent requested stop: q"
export ANTHROPIC_API_KEY=test-not-a-real-key
run_loop
unset ANTHROPIC_API_KEY
contains "subscription: the base URL reached the fire" "$(calls)" "base=http://127.0.0.1:11434"
contains "subscription: the token reached the fire" "$(calls)" "token=set"
contains "subscription: the stray key is still stripped" "$(calls)" "key=unset"
lacks "the token is not in the loop output" "$OUT" "gw-token-value-789"
lacks "the token is not in the run log" "$(cat "$XDG_STATE_HOME/night-shift/runs.tsv")" "gw-token-value-789"

echo "# local billing refuses to start without an endpoint"
setup
A=$(make_repo acme-app)
repos "$A"
write_config NS_BILLING=local
run_loop
eq "no endpoint: exit 1" 1 "$RC"
contains "no endpoint: message" "$OUT" "NS_BILLING=local needs ANTHROPIC_BASE_URL"
eq "no endpoint: nothing fired" 0 "$(wc -l <"$FAKE_CALLS" | tr -d ' ')"

echo "# local billing refuses a remote endpoint unless vouched for"
setup
A=$(make_repo acme-app)
repos "$A"
write_config NS_BILLING=local "ANTHROPIC_BASE_URL=https://gateway.example.com"
run_loop
eq "remote endpoint: exit 1" 1 "$RC"
contains "remote endpoint: message" "$OUT" "NS_LOCAL_REMOTE_OK=1"
eq "remote endpoint: nothing fired" 0 "$(wc -l <"$FAKE_CALLS" | tr -d ' ')"
write_config NS_BILLING=local "ANTHROPIC_BASE_URL=https://gateway.example.com" NS_LOCAL_REMOTE_OK=1
queue acme-app "5 0.1 k1 agent requested stop: q"
run_loop
eq "vouched remote endpoint: fired" 1 "$(wc -l <"$FAKE_CALLS" | tr -d ' ')"
lacks "a remote address stays out of the run log" "$(cat "$XDG_STATE_HOME/night-shift/runs.tsv")" "gateway.example.com"
for u in http://localhost:8080/v1 "http://[::1]:11434" https://127.0.0.1; do
  setup
  A=$(make_repo acme-app)
  repos "$A"
  write_config NS_BILLING=local "ANTHROPIC_BASE_URL=$u"
  run_loop --check
  eq "loopback $u accepted" 0 "$RC"
done
for u in http://127.0.0.1.example.com http://localhost.example.com:80 ftp://127.0.0.1; do
  setup
  A=$(make_repo acme-app)
  repos "$A"
  write_config NS_BILLING=local "ANTHROPIC_BASE_URL=$u"
  run_loop --check
  eq "look-alike $u refused" 1 "$RC"
done

echo "# a local night: no key, no budget flag, no tick cap, no cost in the run log"
setup
A=$(make_repo acme-app)
repos "$A"
write_config NS_BILLING=local "ANTHROPIC_BASE_URL=http://127.0.0.1:11434" "ANTHROPIC_AUTH_TOKEN=local-token" \
  NS_NIGHT_BUDGET_USD=1 NS_MONTH_BUDGET_USD=1 NS_TICK_BUDGET_USD=0.5 NS_MAX_FIRES_REPO=3
# made-up prices well above the ceilings: a local night must not stop on them
queue acme-app "0 0.90 k1 completed" "0 0.90 k2 completed" "0 0.90 k3 completed"
export ANTHROPIC_API_KEY=test-not-a-real-key AGENT_KIT_CLAUDE_MAX_BUDGET_USD=2
run_loop
unset ANTHROPIC_API_KEY AGENT_KIT_CLAUDE_MAX_BUDGET_USD
eq "all three fires ran" "acme-app acme-app acme-app" "$(order)"
lacks "no --budget-remaining" "$(calls)" "budget-remaining"
lacks "no key in any fire" "$(calls)" "key=set"
eq "no tick cap in any fire, inherited or configured" 3 "$(grep -c 'tickcap=unset$' "$FAKE_CALLS")"
contains "the endpoint reached the fire" "$(calls)" "base=http://127.0.0.1:11434"
contains "start event names local billing" "$OUT" "billing local (127.0.0.1:11434), budgets not applied"
eq "no cost in the run log" "- - -" "$(awk -F'\t' '$5 == "ok" { print $6 }' "$XDG_STATE_HOME/night-shift/runs.tsv" | paste -sd' ' -)"
eq "three local fires recorded" 3 "$(wc -l <"$XDG_STATE_HOME/night-shift/local-fires.tsv" | tr -d ' ')"
eq "the ledger still holds the kit's figures" 3 "$(wc -l <"$A/.cursor/context/cost-ledger.ndjson" | tr -d ' ')"
run_loop --check
contains "--check says the budget is not applied" "$OUT" "budget: not applied (billing: local, endpoint 127.0.0.1:11434)"

echo "# the made-up spend of local fires does not count when billing changes back"
write_config NS_BILLING=api-key NS_MONTH_BUDGET_USD=1
run_loop --check
contains "month budget untouched by local fires" "$OUT" "budget left for the next fire: 1.00"
# a fire that is not local still counts
queue acme-app "0 0.30 k4 completed" "5 0 k5 agent requested stop: q"
printf 'test-key-value-123\n' >"$TMP/key"
chmod 600 "$TMP/key"
write_config NS_BILLING=api-key NS_MONTH_BUDGET_USD=1 "NS_API_KEY_FILE=$TMP/key"
run_loop
run_loop --check
contains "only the paid fire is subtracted" "$OUT" "budget left for the next fire: 0.70"

echo "# the morning report after a local night"
setup
A=$(make_repo acme-app)
repos "$A"
write_config NS_BILLING=local "ANTHROPIC_BASE_URL=http://127.0.0.1:11434" NS_NIGHT_BUDGET_USD=20
queue acme-app "0 0.90 k1 completed" "5 0.10 k2 agent requested stop: q"
"$ROOT/bin/night-shift" >/dev/null 2>&1
run_report --no-hook
eq "report exit 0" 0 "$RC"
contains "local spend is 0 tonight" "$OUT" "| Tonight | 0.00 | not applied |"
contains "per repo too" "$OUT" "| acme-app tonight | 0.00 | |"
contains "the report says why" "$OUT" "Billing is local"
lacks "no made-up cost on the done item" "$OUT" "\$0.90"

finish
