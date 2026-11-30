#!/usr/bin/env bash
# Spend sums fail closed: a fire on a model claude could not price (kit 6.26.0: cost_usd null,
# cost_usd_reported set, cost_basis "unknown") counts at the reported figure in the paid modes, ledger
# lines in the older format still count, and fires on a local model still count 0.
. "$(dirname "$0")/lib.sh"

run_report() { OUT=$("$ROOT/bin/night-shift-report" "$@" 2>&1); RC=$?; }
runlog() { cat "$XDG_STATE_HOME/night-shift/runs.tsv"; }
key_file() {
  printf 'test-key-value-123\n' >"$TMP/key"
  chmod 600 "$TMP/key"
}

echo "# api-key: an unpriced fire counts at the reported figure and stops the night"
setup
A=$(make_repo acme-app)
repos "$A"
key_file
write_config NS_BILLING=api-key NS_NIGHT_BUDGET_USD=1 "NS_API_KEY_FILE=$TMP/key"
queue acme-app "0 unknown:1.5 k1 completed" "0 0.10 k2 completed"
run_loop
eq "only the first fire ran" "acme-app" "$(order)"
contains "the first fire had the whole night budget" "$(cat "$FAKE_CALLS")" "--budget-remaining=1.00"
contains "the night ends on the budget" "$(runlog)" "budget exhausted"
eq "the run log records the reported figure" "1.5" "$(awk -F'\t' '$5 == "ok" { print $6 }' "$XDG_STATE_HOME/night-shift/runs.tsv")"
run_loop --check
contains "--check counts it" "$OUT" "budget left for the next fire: -0.50"
run_report --no-hook
contains "the report counts it tonight" "$OUT" "| Tonight | 1.50 | 1 |"
contains "and per repo" "$OUT" "| acme-app tonight | 1.50 | |"
contains "the done item shows the reported figure" "$OUT" "to-do \`k1\`, \$1.50"
contains "the report notes the unknown basis" "$OUT" "1 fire(s) tonight used a model claude could not price"

echo "# subscription: the month budget counts an unpriced line too"
setup
A=$(make_repo acme-app)
repos "$A"
write_config NS_MONTH_BUDGET_USD=5
mkdir -p "$A/.cursor/context"
{
  echo '{"at":"2026-11-10T02:00:00.000Z","repo":"acme-app","cost_usd":null,"exit":0,"outcome":"ok","cost_usd_reported":1.5,"cost_basis":"unknown"}'
  echo '{"at":"2026-11-11T02:00:00.000Z","repo":"acme-app","cost_usd":1.25,"exit":0,"outcome":"ok"}'
  echo '{"at":"2026-11-12T02:00:00.000Z","repo":"acme-app","cost_usd":1.85,"exit":0,"outcome":"ok","cost_usd_reported":1.85,"cost_basis":null}'
  echo '{"at":"2026-11-13T02:00:00.000Z","repo":"acme-app","cost_usd":null,"exit":2,"outcome":"needs-operator","cost_usd_reported":null,"cost_basis":null}'
  echo '{"at":"2026-11-14T02:00:00.000Z","repo":"acme-app","cost_usd":null,"exit":2,"outcome":"needs-operator"}'
} >"$A/.cursor/context/cost-ledger.ndjson"
run_loop --check
# 5 - (1.5 unpriced + 1.25 old format + 1.85 priced once + 0 + 0) = 0.40
contains "unpriced, old-format and priced lines each count once" "$OUT" "budget left for the next fire: 0.40"

echo "# old-format result lines still log their cost"
setup
A=$(make_repo acme-app)
repos "$A"
write_config NS_NIGHT_BUDGET_USD=10
queue acme-app "0 1.25 k1 completed" "0 priced:0.75 k2 completed" "5 null k3 agent requested stop: q"
run_loop
eq "old, priced and null costs in the run log" "1.25 0.75 -" \
  "$(awk -F'\t' '$3 != "-" { print $6 }' "$XDG_STATE_HOME/night-shift/runs.tsv" | paste -sd' ' -)"
eq "the third fire saw both costs" "--budget-remaining=8.00" "$(sed -n 3p "$FAKE_CALLS" | tr ' \t' '\n\n' | grep budget-remaining)"
run_report --no-hook
lacks "no unknown-basis note when every fire was priced" "$OUT" "could not price"

echo "# local: an unpriced local fire still counts 0, also after billing changes back"
setup
A=$(make_repo acme-app)
repos "$A"
write_config NS_BILLING=local "ANTHROPIC_BASE_URL=http://127.0.0.1:11434" NS_MAX_FIRES_REPO=2
queue acme-app "0 unknown:0.90 k1 completed" "0 unknown:0.90 k2 completed"
run_loop
eq "both local fires ran" "acme-app acme-app" "$(order)"
eq "no cost in the run log" "- -" "$(awk -F'\t' '$5 == "ok" { print $6 }' "$XDG_STATE_HOME/night-shift/runs.tsv" | paste -sd' ' -)"
run_report --no-hook
contains "local spend is 0 tonight" "$OUT" "| Tonight | 0.00 | not applied |"
lacks "no unknown-basis note for local fires" "$OUT" "could not price"
key_file
write_config NS_BILLING=api-key NS_MONTH_BUDGET_USD=1 "NS_API_KEY_FILE=$TMP/key"
run_loop --check
contains "month budget untouched by the local fires" "$OUT" "budget left for the next fire: 1.00"

finish
