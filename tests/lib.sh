# shellcheck shell=bash
# lib.sh: tiny test helpers. Each test file sources this, calls setup, runs, and ends with finish.
# Everything lives in a temporary directory: HOME, XDG dirs, repos, the clock. No network, no agent.

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
PASS=0 FAILS=0
# 2026-11-27T23:00:00Z, the start of the test night (the tests run with TZ=UTC)
T0=1795820400

ok() { PASS=$((PASS + 1)); printf 'ok   %s\n' "$1"; }
fail() { FAILS=$((FAILS + 1)); printf 'FAIL %s\n' "$1"; [ -z "${2:-}" ] || printf '     %s\n' "$2"; }
check() { # description, then a command
  local d=$1
  shift
  if "$@"; then ok "$d"; else fail "$d"; fi
}
eq() { # description expected actual
  if [ "$2" = "$3" ]; then ok "$1"; else fail "$1" "expected [$2], got [$3]"; fi
}
contains() { # description haystack needle
  case $2 in *"$3"*) ok "$1" ;; *) fail "$1" "[$3] not found in: $2" ;; esac
}
lacks() { # description haystack needle
  case $2 in *"$3"*) fail "$1" "[$3] found in: $2" ;; *) ok "$1" ;; esac
}

setup() {
  TMP=$(mktemp -d "${TMPDIR:-/tmp}/night-shift-test.XXXXXX")
  export HOME=$TMP/home XDG_CONFIG_HOME=$TMP/home/.config XDG_STATE_HOME=$TMP/home/.local/state
  export TZ=UTC NIGHT_SHIFT_TEST_CLOCK=$TMP/clock FAKE_CALLS=$TMP/calls FAKE_DIR=$TMP/fake
  export PATH="$ROOT/tests/fake:$PATH"
  export GIT_AUTHOR_NAME=test GIT_AUTHOR_EMAIL=test@example.com GIT_COMMITTER_NAME=test GIT_COMMITTER_EMAIL=test@example.com
  export GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=$TMP/gitconfig
  unset ANTHROPIC_API_KEY NIGHT_SHIFT_CONFIG FAKE_KEY_SEEN FAKE_ADVANCE ANTHROPIC_BASE_URL ANTHROPIC_AUTH_TOKEN \
    AGENT_KIT_CLAUDE_MAX_BUDGET_USD ANTHROPIC_DEFAULT_OPUS_MODEL ANTHROPIC_DEFAULT_SONNET_MODEL \
    ANTHROPIC_DEFAULT_HAIKU_MODEL CLAUDE_CODE_SUBAGENT_MODEL
  mkdir -p "$XDG_CONFIG_HOME/night-shift" "$FAKE_DIR" "$TMP/repos"
  : >"$FAKE_CALLS"
  echo "$T0" >"$NIGHT_SHIFT_TEST_CLOCK"
  CLEAN="${CLEAN:-} $TMP"
  # shellcheck disable=SC2064
  trap "rm -rf $CLEAN" EXIT
}

# make_repo NAME [owned]: a git repo with one commit on main, marked as owned by the loop unless "no".
make_repo() {
  local r=$TMP/repos/$1
  git init -q -b main "$r"
  echo "# $1" >"$r/README.md"
  git -C "$r" add README.md
  git -C "$r" commit -q -m init
  echo ".cursor/context/" >>"$r/.git/info/exclude"
  [ "${2:-yes}" = no ] || git -C "$r" config night-shift.owned true
  echo "$r"
}

# write_config [KEY=VALUE ...]: config.env with test defaults, then the given overrides.
write_config() {
  {
    echo "NS_WINDOW_START=23:00"
    echo "NS_WINDOW_END=06:00"
    echo "NS_FIRE_WINDOW_MIN=30"
    echo "NS_MAX_FIRES_REPO=4"
    echo "NS_MAX_FIRES_NIGHT=12"
    for kv in "$@"; do echo "$kv"; done
  } >"$XDG_CONFIG_HOME/night-shift/config.env"
  chmod 600 "$XDG_CONFIG_HOME/night-shift/config.env"
}

# repos LINE...: the repos file
repos() { printf '%s\n' "$@" >"$XDG_CONFIG_HOME/night-shift/repos"; }

# queue NAME LINE...: scripted countdown results for repo NAME
queue() {
  local n=$1
  shift
  printf '%s\n' "$@" >"$FAKE_DIR/$n.queue"
}

# order: the repo names countdown was called for, space separated
order() { cut -f1 "$FAKE_CALLS" | paste -sd' ' -; }

run_loop() { # runs the loop, sets OUT and RC
  OUT=$("$ROOT/bin/night-shift" "$@" 2>&1)
  RC=$?
}

finish() {
  printf '%s: %d passed, %d failed\n' "$(basename "$0")" "$PASS" "$FAILS"
  [ "$FAILS" -eq 0 ]
}
