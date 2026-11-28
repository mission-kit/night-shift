#!/usr/bin/env bash
# scripts/hygiene-scan.sh: flags leaks without printing them, passes a clean tree.
. "$(dirname "$0")/lib.sh"

setup
mkdir -p "$TMP/tree"
echo "nothing to see, see admin@example.com and 192.0.2.10" >"$TMP/tree/clean.md"
OUT=$(bash "$ROOT/scripts/hygiene-scan.sh" "$TMP/tree" 2>&1)
eq "clean tree passes" 0 "$?"

# built at run time so this file itself never holds a token shape
tok="sk-ant-$(printf 'x%.0s' $(seq 1 24))"
printf 'key=%s\n' "$tok" >"$TMP/tree/leak.env"
printf 'mail ops@%s.io\n' "acme-corp" >"$TMP/tree/mail.md"
printf 'server 10.%s.3.4\n' 20 >"$TMP/tree/ip.md"
printf 'cd /%s/someone/src\n' home >"$TMP/tree/path.md"
OUT=$(bash "$ROOT/scripts/hygiene-scan.sh" "$TMP/tree" 2>&1)
RC=$?
eq "leaks fail the scan" 1 "$RC"
contains "secret rule" "$OUT" "leak.env:1 [secret]"
contains "email rule" "$OUT" "mail.md:1 [email]"
contains "ipv4 rule" "$OUT" "ip.md:1 [ipv4]"
contains "path rule" "$OUT" "path.md:1 [path]"
lacks "the token is never printed" "$OUT" "$tok"

printf 'acme-secret-project\n' >"$TMP/deny.txt"
rm "$TMP/tree/leak.env" "$TMP/tree/mail.md" "$TMP/tree/ip.md" "$TMP/tree/path.md"
echo "notes about ACME-SECRET-PROJECT" >"$TMP/tree/notes.md"
OUT=$(HYGIENE_DENYLIST=$TMP/deny.txt bash "$ROOT/scripts/hygiene-scan.sh" "$TMP/tree" 2>&1)
eq "denylist hit fails" 1 "$?"
contains "deny rule" "$OUT" "notes.md:1 [deny]"
lacks "denied term not printed" "$OUT" "SECRET-PROJECT"

finish
