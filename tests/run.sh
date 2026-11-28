#!/usr/bin/env bash
# run.sh: runs every tests/test_*.sh. Needs bash, git, jq and coreutils; no network, no agent CLI.
set -u
dir=$(cd "$(dirname "$0")" && pwd)
status=0
for t in "$dir"/test_*.sh; do
  echo "== $(basename "$t")"
  bash "$t" || status=1
done
if [ "$status" -eq 0 ]; then echo "all tests passed"; else echo "some tests failed" >&2; fi
exit "$status"
