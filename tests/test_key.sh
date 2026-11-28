#!/usr/bin/env bash
# bin/night-shift-key: mode and owner checks, kill switch, env-only key, never printed.
. "$(dirname "$0")/lib.sh"

KEY=test-key-value-123
# child: reports whether it got the key (never prints the key itself) and writes it to a file to compare
CHILD=$(mktemp "${TMPDIR:-/tmp}/night-shift-child.XXXXXX")
cat >"$CHILD" <<'EOF'
#!/usr/bin/env bash
if [ -n "${ANTHROPIC_API_KEY:-}" ]; then echo "child: key present"; else echo "child: no key"; fi
printf '%s' "${ANTHROPIC_API_KEY:-}" >"$SEEN"
echo "child: args $*"
exit 7
EOF
chmod +x "$CHILD"
trap 'rm -f "$CHILD"' EXIT

run_key() { OUT=$("$ROOT/bin/night-shift-key" "$@" 2>&1); RC=$?; }

echo "# key file with mode 600 reaches the child only"
setup
trap 'rm -rf $CLEAN "$CHILD"' EXIT
export SEEN=$TMP/seen
printf '%s\n' "$KEY" >"$TMP/key"
chmod 600 "$TMP/key"
write_config "NS_API_KEY_FILE=$TMP/key"
run_key -- "$CHILD" one two
eq "child exit code passes through" 7 "$RC"
eq "child got the key" "$KEY" "$(cat "$SEEN")"
contains "child args pass through" "$OUT" "child: args one two"
lacks "key never printed" "$OUT" "$KEY"
check "the caller's environment has no key" test -z "${ANTHROPIC_API_KEY:-}"

echo "# a key file without a trailing newline, with spaces around it"
printf '  %s  ' "$KEY" >"$TMP/key"
run_key "$CHILD"
eq "trimmed key" "$KEY" "$(cat "$SEEN")"

echo "# bad modes and owners are refused, and the child never runs"
rm -f "$SEEN"
for mode in 644 640 604 700 400; do
  printf '%s\n' "$KEY" >"$TMP/key"
  chmod "$mode" "$TMP/key"
  run_key "$CHILD"
  eq "mode $mode refused with 11" 11 "$RC"
  lacks "mode $mode: key not printed" "$OUT" "$KEY"
done
check "child never ran" test ! -e "$SEEN"
chmod 600 "$TMP/key"
ln -s "$TMP/key" "$TMP/key-link"
write_config "NS_API_KEY_FILE=$TMP/key-link"
run_key "$CHILD"
eq "symlink refused" 11 "$RC"
write_config "NS_API_KEY_FILE=$TMP/missing"
run_key "$CHILD"
eq "missing file refused" 11 "$RC"
: >"$TMP/empty"
chmod 600 "$TMP/empty"
write_config "NS_API_KEY_FILE=$TMP/empty"
run_key "$CHILD"
eq "empty file refused" 11 "$RC"
check "child still never ran" test ! -e "$SEEN"

echo "# kill switch"
write_config "NS_API_KEY_FILE=$TMP/key"
touch "$XDG_CONFIG_HOME/night-shift/STOP"
run_key "$CHILD"
eq "kill switch exits 10" 10 "$RC"
check "child did not run" test ! -e "$SEEN"
rm "$XDG_CONFIG_HOME/night-shift/STOP"
write_config "NS_API_KEY_FILE=$TMP/key" "NS_KILL_SWITCH=$TMP/halt"
touch "$TMP/halt"
run_key "$CHILD"
eq "configured kill switch path" 10 "$RC"
rm "$TMP/halt"

echo "# key from the environment when no file is configured; none at all is refused"
setup
trap 'rm -rf $CLEAN "$CHILD"' EXIT
export SEEN=$TMP/seen
write_config
OUT=$(ANTHROPIC_API_KEY=$KEY "$ROOT/bin/night-shift-key" "$CHILD" 2>&1)
RC=$?
eq "environment key passes" "$KEY" "$(cat "$SEEN")"
lacks "environment key not printed" "$OUT" "$KEY"
rm -f "$SEEN"
run_key "$CHILD"
eq "no key: refused" 11 "$RC"
run_key
eq "no command: usage" 12 "$RC"

echo "# the source never echoes or traces the key"
src=$(cat "$ROOT/bin/night-shift-key")
lacks "no set -x" "$src" "set -x"
lacks "no echo of the key" "$src" 'echo "$key'
lacks "no env KEY=... in argv" "$src" "env ANTHROPIC_API_KEY="

finish
