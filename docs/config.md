# Configuration

Night Shift reads two files you create from the examples in the repo root:

| File | Default location | Example |
|---|---|---|
| Config | `~/.config/night-shift/config.env` (`$XDG_CONFIG_HOME` is honored) | [`config.env.example`](../config.env.example) |
| Repos list | `~/.config/night-shift/repos` (`NS_REPOS_FILE`) | [`repos.example`](../repos.example) |

`NIGHT_SHIFT_CONFIG=<file>` or `--config <file>` points at another config. The config is **sourced as
shell** by all three scripts, so it must not be writable by group or others (the scripts refuse it
otherwise). Keep it `chmod 600`, outside any repo.

## Config keys

### What runs

| Key | Default | Meaning |
|---|---|---|
| `NS_REPOS_FILE` | `~/.config/night-shift/repos` | The repos list (below). |
| `NS_AGENT_KIT` | `agent-kit` | The Mission Kit CLI: a name on `PATH` or an absolute path. |
| `NS_KIT_VERSION` | empty | When set, the loop refuses to start unless `agent-kit --version` contains it. Set it to the version you installed (`6.33.0`), so an upgrade is a decision, not a surprise. |
| `NS_BACKEND` | `claude` | Passed as `countdown --backend`. The budget only works with a backend that reports cost (today `claude`); others record `cost_usd: null`, counted as 0. |

### The window

| Key | Default | Meaning |
|---|---|---|
| `NS_WINDOW_START` | `23:00` | Local time the night starts (`HH:MM`). Your timer should start the loop at this time. Tonight's spend is counted from here, even when the loop is started later. |
| `NS_WINDOW_END` | `06:00` | Local time the night ends. May be after midnight. Outside the window the loop exits 0 without firing. |
| `NS_FIRE_WINDOW_MIN` | `45` | Passed as `countdown --window-min`. A fire starts only when `now + NS_FIRE_WINDOW_MIN` is not past the window end, so no tick is killed at the end of the night. |
| `NS_STALL_MIN` | `15` | Passed as `countdown --stall-min`: a job with no output for this long is stopped (Circuit's Dead). |

On a daylight-saving change night the window is off by the shift (one hour).

### Caps

| Key | Default | Meaning |
|---|---|---|
| `NS_MAX_FIRES_REPO` | `4` | Fires per repo per pass when every fire exits 0. A repo line can override it with `max_fires=N`. |
| `NS_MAX_FIRES_NIGHT` | `12` | Fires per night across all repos. |
| `NS_PASSES` | `1` | Passes over the repos list. With 2 or more, a later pass returns only to repos that hit their cap while still doing work. |

### Waiting for a free machine

| Key | Default | Meaning |
|---|---|---|
| `NS_HOLD_HOOK` | empty | Command asked before **every** fire whether the machine is free, run as `sh -c "$NS_HOLD_HOOK"`. Empty: fires never wait. |
| `NS_HOLD_POLL_S` | `60` | Seconds between two questions while waiting. |
| `NS_HOLD_TIMEOUT_S` | `30` | Seconds one run of the hook may take (never past the window end). |

| The hook | The loop |
|---|---|
| exits 0 | Fires. |
| exits 1 | Waits and asks again. The first line of the hook's stdout is the reason. |
| exits with anything else (126 and 127 included: not executable, not found) | Ends the night as broken (exit 3) without firing. |
| does not exit in time | Kills the hook and its process group, then waits as for exit 1. If the hook is still not answering at the window end, the night ends as broken. |

For example, to wait while a systemd user unit is running:

```sh
NS_HOLD_HOOK='s=$(systemctl --user show -p ActiveState --value backup.service); case $s in inactive|failed) exit 0 ;; *) echo "backup.service is ${s:-unknown}"; exit 1 ;; esac'
```

`systemctl is-active` alone is not enough here: a `Type=oneshot` unit reads as `activating`, not `active`,
while it runs. For anything longer than one line, point the key at a script of your own.

During a wait the kill switch, the window end and the budget are checked before every question, and once
more after the hook says the machine is free. The hook is only asked before a fire: a fire already running
is not paused or stopped.

The run log gets one `event:hold` line when a wait starts and one each time the reason changes, then one
`event:hold-end`, so keep the reason stable (no load average or timestamp in it). A hook failure is an
`event:hold-error` line. When the window ends during a wait, the night's end cause carries the reason, and
the morning report shows it ("Night ended: window end while waiting: ..."); a hook failure is listed under
Broken. `night-shift --check` runs the hook once and prints its answer, without firing.

### Billing and budget

| Key | Default | Meaning |
|---|---|---|
| `NS_BILLING` | `subscription` | `subscription`: fires run with `ANTHROPIC_API_KEY` removed from their environment, so a stray key cannot switch the agent to paid API billing. `api-key`: every fire goes through `bin/night-shift-key`, which injects the key into that fire only. `api-key` requires at least one of the two budgets below. `local`: a model served on your own machine (see "Endpoint" below); fires run without `ANTHROPIC_API_KEY` or a per-tick cap, no `--budget-remaining` is passed, the three budgets are ignored and the fires' ledger lines count as 0 (claude prints a made-up price for a model it does not know). Refuses to start without `ANTHROPIC_BASE_URL` on `127.0.0.1`, `localhost` or `[::1]`: the host must be exactly one of those, with an optional numeric port, and a URL with userinfo (`@`) in its authority counts as remote. |
| `NS_API_KEY_FILE` | empty | File holding the API key (first line). Must be a regular file you own with mode exactly `600`. Empty: `night-shift-key` uses an `ANTHROPIC_API_KEY` already in its environment, else refuses. |
| `NS_KILL_SWITCH` | `~/.config/night-shift/STOP` | While this file exists, the loop fires nothing and `night-shift-key` runs nothing (exit 10). `touch` it to stop at once. |
| `NS_NIGHT_BUDGET_USD` | empty | Ceiling for tonight: spend summed from the cost ledgers since the window start. |
| `NS_MONTH_BUDGET_USD` | empty | Ceiling for the calendar month in UTC, summed from the cost ledgers. |
| `NS_TICK_BUDGET_USD` | empty | Exported to each fire as `AGENT_KIT_CLAUDE_MAX_BUDGET_USD`: the kit caps one `claude` tick at it, and refuses a fire whose `--budget-remaining` is below it. |

Before each fire the loop computes `min(night budget - spent tonight, month budget - spent this
month)`, rounds it down to the cent and passes it as `countdown --budget-remaining=<usd>`. When it is 0 or
less, the night ends without firing. When countdown refuses a fire for the budget (exit 2, reason
`budget: ...`), the night ends too: every other repo would be refused the same way. With neither budget
set, no `--budget-remaining` is passed.

The ledgers are `<repo>/.cursor/context/cost-ledger.ndjson` in each listed repo, written by the kit on
every fire. Each line counts `cost_usd_reported` when it is set (kit 6.26.0 and later), else `cost_usd`,
so a fire on a model `claude` cannot price (`cost_usd: null`, `cost_basis: "unknown"`) counts at the
figure `claude` reported, while fires listed in `local-fires.tsv` still count 0. Spend in a repo that is
not on the list (a daytime clone, another machine) is not counted, so leave headroom or list those clones
too.

### Endpoint

The config file is sourced, not exported. These keys are the exception: when set, the loop exports them
to every fire, so a gateway or local model server written here reaches `claude`. Unset, `claude` talks to
Anthropic.

| Key | Default | Meaning |
|---|---|---|
| `ANTHROPIC_BASE_URL` | empty | Anthropic-protocol endpoint (gateway or local model server). Required with `NS_BILLING=local`. The kit redacts it from its logs; the run log names it only when it is loopback. |
| `ANTHROPIC_AUTH_TOKEN` | empty | Sent as `Authorization: Bearer`. Never printed by the loop or the kit. |
| `ANTHROPIC_DEFAULT_HAIKU_MODEL`, `ANTHROPIC_DEFAULT_SONNET_MODEL`, `ANTHROPIC_DEFAULT_OPUS_MODEL`, `CLAUDE_CODE_SUBAGENT_MODEL` | empty | Model names `claude` uses for its aliases, background calls and subagents. With a local server, set them to a model it serves, or those calls ask it for a Claude model it does not have. |
| `NS_LOCAL_REMOTE_OK` | `0` | `1` lets `NS_BILLING=local` use an endpoint that is not loopback (a model server on another machine). Set it only when that server bills nothing: local mode applies no budget. |

Local fires are listed in `~/.local/state/night-shift/local-fires.tsv` (repo, start, end). The spend sums
skip the ledger lines those fires wrote, so switching back to `api-key` later in the month does not
count money that was never spent.

### Model per task class

| Key | Default | Meaning |
|---|---|---|
| `NS_MODEL_TRIAGE` | empty | `--model` for repos with `class=triage` (small model). |
| `NS_MODEL_SYNTHESIS` | empty | `--model` for repos with `class=synthesis` (mid model). |
| `NS_MODEL_CODE` | empty | `--model` for repos with `class=code` (top model). |

An empty value means no `--model`: the repo's plan `worker_model` or `roles.worker.model` in its
`.cursor/context/config.json` decides. See the README for the mapping.

### State and the morning report

| Key | Default | Meaning |
|---|---|---|
| `NS_STATE_DIR` | `~/.local/state/night-shift` (`$XDG_STATE_HOME` is honored) | Lock, run log, fire output and reports. Never inside a repo. |
| `NS_FIRE_LOG_DAYS` | `14` | Fire output files older than this are deleted at the start of a night. |
| `NS_PREPROD_BRANCH` | `staging` | The branch the report checks merges against: `origin/<name>` when it exists, else the local branch. |
| `NS_REPORT_FETCH` | `0` | `1`: the report runs `git fetch --prune --quiet origin` in each repo first. Off by default, so the report touches local refs only. |
| `NS_REPORT_FILE` | empty | Also copy the report to this file (same as `--out`). |
| `NS_REPORT_HOOK` | empty | Delivery command, run as `sh -c "$NS_REPORT_HOOK" night-shift-report <report file>`. Write it in single quotes so `"$1"` is expanded when it runs. A failing hook makes the report exit 1. |

## Repos list

One repo per line, in the order the loop visits them. `#` starts a comment.

```text
<absolute path> [class=triage|synthesis|code] [model=<id>] [max_fires=N]
```

| Field | Meaning |
|---|---|
| path | Absolute path of a clone the loop owns. It must be marked once with `git -C <path> config night-shift.owned true`; an unmarked repo is skipped and reported as broken. |
| `class=` | Task class: picks `NS_MODEL_TRIAGE`, `NS_MODEL_SYNTHESIS` or `NS_MODEL_CODE`. |
| `model=` | A model id or alias passed as `--model`, overriding `class=`. |
| `max_fires=` | Per-repo cap, overriding `NS_MAX_FIRES_REPO`. |

**Worktrees.** Prefer a dedicated clone. In a worktree, plain `git config` writes the config shared by
every worktree of that repo, so the checkout you edit by hand would read as owned too. To use a
worktree anyway, give it its own config first:
`git -C <path> config extensions.worktreeConfig true`, then
`git -C <path> config --worktree night-shift.owned true`.

## Files the scripts write

| Path (under `NS_STATE_DIR`) | Written by | Content |
|---|---|---|
| `lock/` | `night-shift` | Single-instance lock (a directory holding the pid). A lock whose pid is gone is taken over. |
| `runs.tsv` | `night-shift` | One tab-separated line per fire and per event (start, end, and the waits of `NS_HOLD_HOOK`): `time`, `night`, `repo`, `exit`, `outcome`, `cost_usd` (the figure the budget counts: `cost_usd_reported` when the kit printed one, else `cost_usd`; empty in local mode), `plan`, `todo`, `reason`, `branches` (branches the fire created). `-` marks an empty field. |
| `fires/<stamp>-<repo>-<n>.log` | `night-shift` | The full output of one fire (already redacted by the kit). |
| `local-fires.tsv` | `night-shift` | One line per fire made with `NS_BILLING=local`: repo, start, end (UTC). Spend sums skip the ledger lines written inside those intervals. |
| `reports/<night>.md` | `night-shift-report` | Each report. |

## Exit codes

| Script | Exit | Meaning |
|---|---|---|
| `night-shift` | 0 | Night ended normally (or outside the window, or another instance holds the lock). |
| | 5 | At least one repo waits for you (a gate or a question) and none is broken. |
| | 3 | At least one repo is broken (Circuit's Dead, no result line, not owned, not a repo), or `NS_HOLD_HOOK` failed. |
| | 1 | Configuration or setup error, or the key wrapper refused. With `--check`: also a hold hook that fails or does not answer. |
| `night-shift-key` | the command's | The command ran. |
| | 10 | Kill switch on. |
| | 11 | Key refused: missing, empty, symlink, wrong mode or owner, or no key at all. |
| | 12 | Usage error. |
| `night-shift-report` | 0 / 1 | Report written / setup error or the hook failed. |

## Test seam

`NIGHT_SHIFT_TEST_CLOCK=<file>` makes the scripts read the current time (epoch seconds) from that file.
The tests use it to move the clock without sleeping; the wait between two hold questions moves it forward. Leave it unset in real use.
