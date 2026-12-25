# shellcheck shell=bash
# common.sh: helpers shared by bin/night-shift, bin/night-shift-key and bin/night-shift-report.
# Sourced, never run. Written for bash 3.2 (macOS) and later: no associative arrays, no mapfile.

NS_VERSION=0.1.0

ns_err() { printf '%s: %s\n' "${NS_PROG:-night-shift}" "$*" >&2; }

# ns_now: the current time in epoch seconds. NIGHT_SHIFT_TEST_CLOCK names a file holding the time, so the
# tests can move the clock without sleeping. It is a test seam only; leave it unset in real use.
ns_now() {
  if [ -n "${NIGHT_SHIFT_TEST_CLOCK:-}" ]; then
    cat "$NIGHT_SHIFT_TEST_CLOCK"
  else
    date +%s
  fi
}

# ns_sleep SECONDS: wait without delaying a signal (bash runs a trap only after a foreground command ends;
# `wait` returns at once). With the test clock set it moves that clock forward instead of sleeping.
NS_SLEEP_PID=''
ns_sleep() {
  if [ -n "${NIGHT_SHIFT_TEST_CLOCK:-}" ]; then
    echo $(($(ns_now) + $1)) >"$NIGHT_SHIFT_TEST_CLOCK"
    return 0
  fi
  sleep "$1" &
  NS_SLEEP_PID=$!
  wait "$NS_SLEEP_PID"
  NS_SLEEP_PID=''
}

# ns_fmt EPOCH FORMAT: local time. ns_fmt_utc EPOCH FORMAT: UTC. GNU date first, then BSD/macOS date.
ns_fmt() { date -d "@$1" "+$2" 2>/dev/null || date -r "$1" "+$2"; }
ns_fmt_utc() { date -u -d "@$1" "+$2" 2>/dev/null || date -u -r "$1" "+$2"; }

# ns_hm_seconds HH:MM: seconds since midnight, or failure when the value is not a valid time of day.
ns_hm_seconds() {
  case $1 in
    [0-1][0-9]:[0-5][0-9] | 2[0-3]:[0-5][0-9]) ;;
    *) return 1 ;;
  esac
  echo $((10#${1%%:*} * 3600 + 10#${1##*:} * 60))
}

# ns_mode_ok FILE: true when FILE is not writable by group or others. Parsed from ls, which works the same
# on GNU and BSD systems (stat flags differ).
ns_mode_ok() {
  local perms
  perms=$(ls -ld "$1" 2>/dev/null | awk '{print $1}')
  [ -n "$perms" ] || return 1
  case ${perms:5:1}${perms:8:1} in
    *w*) return 1 ;;
  esac
  return 0
}

# ns_load_config: source the config file named by NIGHT_SHIFT_CONFIG (default
# ~/.config/night-shift/config.env), then fill in the defaults. Set NS_CONFIG_OPTIONAL=1 to allow a
# missing file (the key wrapper can run on the environment alone).
ns_load_config() {
  local cfg_home=${XDG_CONFIG_HOME:-$HOME/.config}
  NS_CONFIG=${NIGHT_SHIFT_CONFIG:-$cfg_home/night-shift/config.env}
  if [ -f "$NS_CONFIG" ]; then
    if ! ns_mode_ok "$NS_CONFIG"; then
      ns_err "$NS_CONFIG is writable by group or others; chmod 600 it (it is sourced as shell)"
      return 1
    fi
    # shellcheck source=/dev/null
    . "$NS_CONFIG" || { ns_err "could not read $NS_CONFIG"; return 1; }
  elif [ "${NS_CONFIG_OPTIONAL:-0}" != 1 ]; then
    ns_err "config not found: $NS_CONFIG (copy config.env.example there, see docs/config.md)"
    return 1
  fi

  NS_REPOS_FILE=${NS_REPOS_FILE:-$cfg_home/night-shift/repos}
  NS_STATE_DIR=${NS_STATE_DIR:-${XDG_STATE_HOME:-$HOME/.local/state}/night-shift}
  NS_KILL_SWITCH=${NS_KILL_SWITCH:-$cfg_home/night-shift/STOP}
  NS_AGENT_KIT=${NS_AGENT_KIT:-agent-kit}
  NS_KIT_VERSION=${NS_KIT_VERSION:-}
  NS_BACKEND=${NS_BACKEND:-claude}
  NS_WINDOW_START=${NS_WINDOW_START:-23:00}
  NS_WINDOW_END=${NS_WINDOW_END:-06:00}
  NS_FIRE_WINDOW_MIN=${NS_FIRE_WINDOW_MIN:-45}
  NS_STALL_MIN=${NS_STALL_MIN:-15}
  NS_MAX_FIRES_REPO=${NS_MAX_FIRES_REPO:-4}
  NS_MAX_FIRES_NIGHT=${NS_MAX_FIRES_NIGHT:-12}
  NS_PASSES=${NS_PASSES:-1}
  NS_HOLD_HOOK=${NS_HOLD_HOOK:-}
  NS_HOLD_POLL_S=${NS_HOLD_POLL_S:-60}
  NS_HOLD_TIMEOUT_S=${NS_HOLD_TIMEOUT_S:-30}
  NS_BILLING=${NS_BILLING:-subscription}
  NS_API_KEY_FILE=${NS_API_KEY_FILE:-}
  NS_NIGHT_BUDGET_USD=${NS_NIGHT_BUDGET_USD:-}
  NS_MONTH_BUDGET_USD=${NS_MONTH_BUDGET_USD:-}
  NS_TICK_BUDGET_USD=${NS_TICK_BUDGET_USD:-}
  NS_MODEL_TRIAGE=${NS_MODEL_TRIAGE:-}
  NS_MODEL_SYNTHESIS=${NS_MODEL_SYNTHESIS:-}
  NS_MODEL_CODE=${NS_MODEL_CODE:-}
  NS_FIRE_LOG_DAYS=${NS_FIRE_LOG_DAYS:-14}
  NS_PREPROD_BRANCH=${NS_PREPROD_BRANCH:-staging}
  NS_REPORT_FETCH=${NS_REPORT_FETCH:-0}
  NS_REPORT_FILE=${NS_REPORT_FILE:-}
  NS_REPORT_HOOK=${NS_REPORT_HOOK:-}
  NS_LOCAL_REMOTE_OK=${NS_LOCAL_REMOTE_OK:-0}
  NS_RUN_LOG=$NS_STATE_DIR/runs.tsv
  NS_LOCAL_FIRES=$NS_STATE_DIR/local-fires.tsv
  ns_export_gateway
  return 0
}

# ns_hold_ask LIMIT: run NS_HOLD_HOOK once, for at most LIMIT seconds. Sets HOLD_ANSWER and HOLD_REASON:
#   free      exit 0
#   hold      exit 1; the reason is the first line of its stdout
#   timeout   no exit within LIMIT; the hook and everything it started in its process group are killed
#   error     any other exit; the reason holds the status and the first line of its stderr
# Call it in the current shell, not in $(...): it sets variables, and the EXIT trap needs HOLD_PID.
# `set -m` gives the hook its own process group, so a hung child dies with it (macOS has no `timeout` or
# `setsid`). The hook is polled, not waited for: a process stuck in the kernel ignores even SIGKILL.
HOLD_PID='' HOLD_DIR='' HOLD_ANSWER='' HOLD_REASON=''
ns_hold_ask() {
  local deadline rc line=''
  HOLD_ANSWER=error HOLD_REASON=''
  HOLD_DIR=$(mktemp -d "${TMPDIR:-/tmp}/night-shift-hold.XXXXXX") || {
    HOLD_DIR='' HOLD_REASON="hold hook not run: no temporary directory"
    return 0
  }
  set -m
  sh -c "$NS_HOLD_HOOK" night-shift-hold >"$HOLD_DIR/out" 2>"$HOLD_DIR/err" </dev/null &
  HOLD_PID=$!
  set +m
  deadline=$((SECONDS + $1))
  while kill -0 "$HOLD_PID" 2>/dev/null; do
    if [ "$SECONDS" -ge "$deadline" ]; then
      disown "$HOLD_PID" 2>/dev/null
      ns_hold_cleanup
      HOLD_ANSWER=timeout HOLD_REASON="hold hook did not answer in $1 s"
      return 0
    fi
    sleep 0.1 2>/dev/null || sleep 1
  done
  wait "$HOLD_PID" 2>/dev/null
  rc=$?
  HOLD_PID=''
  case $rc in
    0) HOLD_ANSWER=free ;;
    1)
      IFS= read -r line <"$HOLD_DIR/out"
      HOLD_ANSWER=hold HOLD_REASON=$(ns_clean_field "${line:0:200}")
      [ "$HOLD_REASON" != - ] || HOLD_REASON="no reason given by the hold hook"
      ;;
    *)
      IFS= read -r line <"$HOLD_DIR/err"
      HOLD_REASON=$(ns_clean_field "hold hook exited $rc${line:+: ${line:0:200}}")
      ;;
  esac
  ns_hold_cleanup
}

# ns_hold_cleanup: kill a hook (or a wait) still running and remove its temporary files. Safe at any time.
ns_hold_cleanup() {
  [ -z "$HOLD_PID" ] || kill -KILL -- "-$HOLD_PID" 2>/dev/null
  [ -z "$NS_SLEEP_PID" ] || kill "$NS_SLEEP_PID" 2>/dev/null
  [ -z "$HOLD_DIR" ] || rm -rf "$HOLD_DIR"
  HOLD_PID='' NS_SLEEP_PID='' HOLD_DIR=''
}

# Endpoint and model-name variables the claude CLI reads. The config file is sourced, not exported, so a
# value set there would never reach a fire; ns_export_gateway exports the ones that are set.
NS_GATEWAY_VARS='ANTHROPIC_BASE_URL ANTHROPIC_AUTH_TOKEN ANTHROPIC_DEFAULT_OPUS_MODEL ANTHROPIC_DEFAULT_SONNET_MODEL ANTHROPIC_DEFAULT_HAIKU_MODEL CLAUDE_CODE_SUBAGENT_MODEL'
ns_export_gateway() {
  local v
  for v in $NS_GATEWAY_VARS; do
    if [ -n "$(eval "printf '%s' \"\${$v:-}\"")" ]; then export "${v?}"; fi
  done
}

# ns_endpoint_label: host:port of ANTHROPIC_BASE_URL when it is loopback, else "remote endpoint" (a remote
# address is kept out of the run log, like the kit keeps it out of its own logs). A loopback URL has no
# userinfo (ns_is_loopback_url refuses one), so the label never carries a user name or password.
ns_endpoint_label() {
  if ns_is_loopback_url "${ANTHROPIC_BASE_URL:-}"; then
    local auth=${ANTHROPIC_BASE_URL#*://}
    echo "${auth%%/*}"
  else
    echo "remote endpoint"
  fi
}

# ns_is_loopback_url URL: true when URL is http(s) on 127.0.0.1, localhost or [::1], with an optional
# numeric port, then the end of the URL or a path. Scheme and host match in any case. The authority (from
# "://" to the first "/") must be exactly that host and port: userinfo ("@", also percent-encoded), a
# trailing dot, a longer host name, a non-numeric or empty port, or a "?" or "#" right after the host are
# all refused. Parsed without command substitution, so a trailing newline is not silently dropped.
ns_is_loopback_url() {
  local auth host port
  case $1 in
    [Hh][Tt][Tt][Pp]://* | [Hh][Tt][Tt][Pp][Ss]://*) ;;
    *) return 1 ;;
  esac
  auth=${1#*://}
  auth=${auth%%/*}
  case $auth in
    '[::1]'*) host='[::1]' ;;
    *) host=${auth%%:*} ;;
  esac
  port=${auth#"$host"}
  case $host in
    127.0.0.1 | [Ll][Oo][Cc][Aa][Ll][Hh][Oo][Ss][Tt] | '[::1]') ;;
    *) return 1 ;;
  esac
  [ -n "$port" ] || return 0
  case $port in :*) ;; *) return 1 ;; esac
  ns_is_uint "${port#:}"
}

ns_is_uint() { case $1 in '' | *[!0-9]*) return 1 ;; esac; }
ns_is_usd() {
  case $1 in
    '' | .* | *. | *.*.* | *[!0-9.]*) return 1 ;;
  esac
}

# ns_read_repos: parse NS_REPOS_FILE into the parallel arrays NS_R_PATH, NS_R_CLASS, NS_R_MODEL, NS_R_MAX.
# One repo per line: "<absolute path> [class=triage|synthesis|code] [model=<id>] [max_fires=N]".
# Blank lines and lines starting with # are ignored.
ns_read_repos() {
  NS_R_PATH=() NS_R_CLASS=() NS_R_MODEL=() NS_R_MAX=()
  if [ ! -f "$NS_REPOS_FILE" ]; then
    ns_err "repos file not found: $NS_REPOS_FILE (see repos.example)"
    return 1
  fi
  local line lineno=0 path class model max kv
  set -f
  while IFS= read -r line || [ -n "$line" ]; do
    lineno=$((lineno + 1))
    line=${line%%#*}
    # shellcheck disable=SC2086
    set -- $line
    [ $# -gt 0 ] || continue
    path=$1 class='' model='' max=$NS_MAX_FIRES_REPO
    shift
    case $path in
      /*) ;;
      *) ns_err "$NS_REPOS_FILE:$lineno: repo path must be absolute: $path"; set +f; return 1 ;;
    esac
    for kv in "$@"; do
      case $kv in
        class=triage | class=synthesis | class=code) class=${kv#class=} ;;
        class=*) ns_err "$NS_REPOS_FILE:$lineno: class must be triage, synthesis or code"; set +f; return 1 ;;
        model=*)
          model=${kv#model=}
          case $model in
            '' | *[!A-Za-z0-9._:/@\[\]-]*) ns_err "$NS_REPOS_FILE:$lineno: bad model value"; set +f; return 1 ;;
          esac
          ;;
        max_fires=*)
          max=${kv#max_fires=}
          ns_is_uint "$max" && [ "$max" -gt 0 ] || { ns_err "$NS_REPOS_FILE:$lineno: max_fires must be a positive integer"; set +f; return 1; }
          ;;
        *) ns_err "$NS_REPOS_FILE:$lineno: unknown key: $kv"; set +f; return 1 ;;
      esac
    done
    NS_R_PATH+=("${path%/}") NS_R_CLASS+=("$class") NS_R_MODEL+=("$model") NS_R_MAX+=("$max")
  done <"$NS_REPOS_FILE"
  set +f
  if [ ${#NS_R_PATH[@]} -eq 0 ]; then
    ns_err "no repos listed in $NS_REPOS_FILE"
    return 1
  fi
}

# ns_model_for INDEX: the --model value for repo INDEX, or empty for "pass no --model" (then the plan's
# worker_model or roles.worker in the repo's .cursor/context/config.json decide, as the kit documents).
ns_model_for() {
  if [ -n "${NS_R_MODEL[$1]}" ]; then
    echo "${NS_R_MODEL[$1]}"
    return
  fi
  case ${NS_R_CLASS[$1]} in
    triage) echo "$NS_MODEL_TRIAGE" ;;
    synthesis) echo "$NS_MODEL_SYNTHESIS" ;;
    code) echo "$NS_MODEL_CODE" ;;
    *) echo '' ;;
  esac
}

# ns_spend SINCE UNTIL MONTH: prints "<night total> <month total>" in USD, summed over the cost ledgers of
# every listed repo. SINCE and UNTIL are UTC stamps (YYYY-MM-DDTHH:MM:SS, UNTIL may be empty for "now");
# MONTH is YYYY-MM (UTC). Lines that are not JSON objects are skipped. Each line counts at NS_JQ_COST.
# Lines written by a fire on a local model (see NS_JQ_LOCAL) are skipped too: claude prints a made-up
# price for a model it does not know, and that money was never spent.
ns_spend() {
  local files=() p f
  for p in "${NS_R_PATH[@]}"; do
    f=$p/.cursor/context/cost-ledger.ndjson
    [ -f "$f" ] && files+=("$f")
  done
  if [ ${#files[@]} -eq 0 ]; then
    echo "0 0"
    return 0
  fi
  jq -rRn --arg since "$1" --arg until "$2" --arg month "$3" --rawfile lf "$(ns_local_fires_file)" "$NS_JQ_LOCAL$NS_JQ_COST"'
    [inputs | fromjson? | select(type == "object") | select(local_fire | not)] as $l
    | ($l | map(select((.at // "") >= $since and ($until == "" or (.at // "") < $until))
                | line_cost) | add // 0) as $night
    | ($l | map(select((.at // "") | startswith($month)) | line_cost) | add // 0) as $mon
    | "\($night) \($mon)"' "${files[@]}"
}

# ns_repo_spend REPO SINCE UNTIL: USD spent by one repo in the window (local-model fires skipped).
ns_repo_spend() {
  local f=$1/.cursor/context/cost-ledger.ndjson
  [ -f "$f" ] || { echo 0; return 0; }
  jq -rRn --arg since "$2" --arg until "$3" --rawfile lf "$(ns_local_fires_file)" "$NS_JQ_LOCAL$NS_JQ_COST"'
    [inputs | fromjson? | select(type == "object") | select(local_fire | not)
     | select((.at // "") >= $since and ($until == "" or (.at // "") < $until))
     | line_cost] | add // 0' "$f"
}

# ns_unpriced SINCE UNTIL: how many ledger lines in the window, across the listed repos, have cost_basis
# "unknown" (claude could not price the model). Local-model fires are not counted.
ns_unpriced() {
  local files=() p f
  for p in "${NS_R_PATH[@]}"; do
    f=$p/.cursor/context/cost-ledger.ndjson
    [ -f "$f" ] && files+=("$f")
  done
  if [ ${#files[@]} -eq 0 ]; then
    echo 0
    return 0
  fi
  jq -rRn --arg since "$1" --arg until "$2" --rawfile lf "$(ns_local_fires_file)" "$NS_JQ_LOCAL"'
    [inputs | fromjson? | select(type == "object") | select(local_fire | not)
     | select((.at // "") >= $since and ($until == "" or (.at // "") < $until))
     | select(.cost_basis == "unknown")] | length' "${files[@]}"
}

# NS_LOCAL_FIRES ($NS_STATE_DIR/local-fires.tsv) holds one line per fire made with NS_BILLING=local:
# "<repo basename>\t<start>\t<end>", UTC stamps YYYY-MM-DDTHH:MM:SS. A ledger line belongs to such a fire
# when its repo matches and the first 19 characters of its "at" fall in [start, end). The kit stamps "at"
# when the fire begins, so the end is exclusive: the next fire may start in the second this one ended.
# shellcheck disable=SC2016
NS_JQ_LOCAL='
  ($lf | split("\n") | map(select(length > 0) | split("\t") | select(length == 3))) as $fires
  | def local_fire: (.repo // "") as $r | ((.at // "") | .[0:19]) as $a
      | any($fires[]; .[0] == $r and .[1] <= $a and $a < .[2]);
'
# NS_JQ_COST defines line_cost, what one ledger line (or result line) counts against a budget:
# cost_usd_reported when it is a number, else cost_usd, else 0. Since kit 6.26.0 a fire on a model claude
# cannot price records cost_usd null, cost_usd_reported (the figure claude printed) and cost_basis
# "unknown"; counting cost_usd_reported fails closed for a paid model claude does not know. Older lines
# only have cost_usd. Fires on a local model are skipped before this (local_fire), so they still count 0.
# shellcheck disable=SC2016
NS_JQ_COST='
  def line_cost: (.cost_usd_reported | numbers) // (.cost_usd | numbers) // 0;
'
# ns_local_fires_file: NS_LOCAL_FIRES when it exists, else /dev/null, so jq always gets a readable file.
ns_local_fires_file() {
  if [ -f "${NS_LOCAL_FIRES:-}" ]; then echo "$NS_LOCAL_FIRES"; else echo /dev/null; fi
}

# ns_preprod_ref REPO: the ref merges are checked against: origin/<NS_PREPROD_BRANCH> when it exists, else
# the local branch, else nothing.
ns_preprod_ref() {
  if git -C "$1" rev-parse --verify --quiet "refs/remotes/origin/$NS_PREPROD_BRANCH" >/dev/null; then
    echo "origin/$NS_PREPROD_BRANCH"
  elif git -C "$1" rev-parse --verify --quiet "refs/heads/$NS_PREPROD_BRANCH" >/dev/null; then
    echo "$NS_PREPROD_BRANCH"
  fi
}

# ns_money X: X formatted with two decimals.
ns_money() { awk -v x="$1" 'BEGIN { printf "%.2f", x }'; }

# ns_clean_field TEXT: one log field: tabs and newlines become spaces, empty becomes "-".
ns_clean_field() {
  local v
  v=$(printf '%s' "$1" | tr '\t\r\n' '   ')
  [ -n "$v" ] || v=-
  printf '%s' "$v"
}
