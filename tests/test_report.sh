#!/usr/bin/env bash
# bin/night-shift-report: sections, spend, and dropping items resolved after the night (local refs only).
. "$(dirname "$0")/lib.sh"

run_report() { OUT=$("$ROOT/bin/night-shift-report" "$@" 2>&1); RC=$?; }

echo "# a night with done, waiting and broken items, some resolved by morning"
setup
A=$(make_repo acme-app) B=$(make_repo acme-api)
repos "$A" "$B"
write_config NS_NIGHT_BUDGET_USD=20 NS_MONTH_BUDGET_USD=200
git -C "$A" branch staging
git -C "$B" branch staging

# acme-app: two done fires, then a question on k3
queue acme-app "0 1.25 k1 completed" "0 0.75 k2 completed" "5 0.40 k3 agent requested stop: which database?"
# acme-api: a broken fire that opened a branch (later merged), the loop moves on
queue acme-api "3 0.10 k9 make-branch:fix/flaky-test Circuit's Dead: job exited with code 1"
"$ROOT/bin/night-shift" >/dev/null 2>&1
run_report --no-hook
eq "report exit 0" 0 "$RC"
contains "done section counts both fires" "$OUT" "## Done (2)"
contains "done item" "$OUT" "to-do \`k1\`, \$1.25"
contains "question is open" "$OUT" "which database?"
contains "broken item is open" "$OUT" "## Broken (1)"
contains "the fire's branch is recorded" "$(awk -F'\t' '$3 != "-" { print $10 }' "$XDG_STATE_HOME/night-shift/runs.tsv")" "fix/flaky-test"
contains "spend tonight" "$OUT" "| Tonight | 2.50 | 20 |"
contains "spend per repo" "$OUT" "| acme-app tonight | 2.40 | |"
contains "night end cause" "$OUT" "Night ended: all repos visited"

echo "# morning: k3 answered in the plan, the fix branch merged into staging"
mkdir -p "$A/.cursor/plans"
cat >"$A/.cursor/plans/poc.plan.md" <<'EOF'
---
name: poc
todos:
  - id: k1
    content: "first"
    status: completed
  - id: k3
    content: "pick the database"
    status: completed
  - id: k4
    content: "later"
    status: pending
---
EOF
git -C "$B" checkout -q staging
git -C "$B" merge -q --no-edit fix/flaky-test
git -C "$B" checkout -q main
run_report --no-hook
contains "nothing waiting" "$OUT" "## Needs you (0)"
contains "nothing broken" "$OUT" "## Broken (0)"
contains "k3 dropped by plan status" "$OUT" "to-do k3 is completed"
contains "k9 dropped by merged branch" "$OUT" "merged into staging: fix/flaky-test"
contains "done list unchanged" "$OUT" "## Done (2)"

echo "# an empty branch is not 'merged': the question stays open"
setup
A=$(make_repo acme-app)
repos "$A"
write_config
git -C "$A" branch staging
queue acme-app "5 0.40 k8 make-empty-branch:feat/half-done agent requested stop: which API version?"
"$ROOT/bin/night-shift" >/dev/null 2>&1
run_report --no-hook
eq "the empty branch is not recorded" "-" "$(awk -F'\t' '$3 != "-" { print $10 }' "$XDG_STATE_HOME/night-shift/runs.tsv")"
contains "still waiting" "$OUT" "## Needs you (1)"
contains "the question is listed" "$OUT" "which API version?"

echo "# HANDOFF DONE line and gate marker"
setup
A=$(make_repo acme-app) B=$(make_repo acme-api) C=$(make_repo acme-web)
repos "$A" "$B" "$C"
write_config
git -C "$B" branch staging
queue acme-app "5 0.40 k5 agent requested stop: rename the module?"
queue acme-api "2 0.20 k6 gate reached; gate exit pending"
queue acme-web "5 0.30 k7 agent requested stop: which port?"
mkdir -p "$B/.cursor/context"
echo '{"schema":1,"pending":[{"stamp":"20261127T230000Z","branch":"gate-exit/20261127T230000Z"}],"skipped":[]}' >"$B/.cursor/context/gate-exit.json"
"$ROOT/bin/night-shift" >/dev/null 2>&1
run_report --no-hook
contains "three open items before the morning checks" "$OUT" "## Needs you (3)"
mkdir -p "$A/.cursor"
printf '# Handoff\n\n- DONE k5: kept the module name\n- DECIDEDLY not a marker k7\n' >"$A/.cursor/HANDOFF.md"
mkdir -p "$C/.cursor"
printf '# Handoff\n\n- DECIDEDLY not a marker k7\nnotes: DONE k7 is not at line start\n' >"$C/.cursor/HANDOFF.md"
echo '{"schema":1,"pending":[],"skipped":[]}' >"$B/.cursor/context/gate-exit.json"
run_report --no-hook
contains "k5 dropped by HANDOFF" "$OUT" "HANDOFF marks k5 DONE or DECIDED"
contains "k6 dropped once the gate was triaged" "$OUT" "gate exit triaged"
contains "k7 stays: no real marker" "$OUT" "which port?"
contains "one item left" "$OUT" "## Needs you (1)"

echo "# a gate is not triaged while the marker is missing or a gate-exit branch is unmerged"
setup
A=$(make_repo acme-app)
repos "$A"
write_config
git -C "$A" branch staging
queue acme-app "2 null k6 refused: unmerged gate-exit branch(es) with no marker entry: gate-exit/20261127T220000Z"
"$ROOT/bin/night-shift" >/dev/null 2>&1
run_report --no-hook
contains "missing marker: still waiting" "$OUT" "## Needs you (1)"
mkdir -p "$A/.cursor/context"
echo '{"schema":1,"pending":[],"skipped":[]}' >"$A/.cursor/context/gate-exit.json"
c=$(git -C "$A" commit-tree "HEAD^{tree}" -p HEAD -m "gate note")
git -C "$A" branch gate-exit/20261127T220000Z "$c"
run_report --no-hook
contains "unmerged gate-exit branch: still waiting" "$OUT" "## Needs you (1)"
git -C "$A" branch -f staging gate-exit/20261127T220000Z
run_report --no-hook
contains "merged gate-exit branch and empty marker: triaged" "$OUT" "gate exit triaged"

echo "# budget refusals are spend, not items; --out and the hook"
setup
A=$(make_repo acme-app)
repos "$A"
write_config NS_NIGHT_BUDGET_USD=1 "NS_REPORT_HOOK='cp \"\$1\" $TMP/hooked.md'"
queue acme-app "2 null - budget: 0.50 left is below the per-tick cap"
"$ROOT/bin/night-shift" >/dev/null 2>&1
run_report --out "$TMP/out.md"
eq "report exit 0" 0 "$RC"
contains "budget stop counted" "$OUT" "The budget refused 1 fire(s) tonight."
contains "not an item" "$OUT" "## Needs you (0)"
check "--out written" test -s "$TMP/out.md"
check "hook got the report file" cmp -s "$TMP/out.md" "$TMP/hooked.md"
write_config NS_NIGHT_BUDGET_USD=1 "NS_REPORT_HOOK=false"
run_report
eq "failing hook: exit 1" 1 "$RC"

echo "# no night yet"
setup
A=$(make_repo acme-app)
repos "$A"
write_config
run_report
eq "exit 0" 0 "$RC"
contains "says so" "$OUT" "No night recorded yet"

finish
