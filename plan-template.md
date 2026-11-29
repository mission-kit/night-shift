# Plan template: adopt Night Shift

Payload for Mission Kit's `/start-project`, run in the repo where you keep your infrastructure notes (not in
one of the repos the loop will own). It turns the Quick start into a plan with a stop at every decision
that needs a human. Replace the `<placeholders>` or let the agent ask for them.

---

**Goal:** run unattended nights of plan ticks across `<number>` repos with Night Shift
(`mission-kit/night-shift`), inside a window of `<window-start>` to `<window-end>` local time, within
`<night budget>` USD per night and `<month budget>` USD per month, with a morning report at
`<report-time>`.

**Constraints:** the kit is pinned at `@dadado/agent-kit-cli@6.25.0`. The operating system timer starts the
loop; nothing schedules it from inside an agent. No step pushes, merges or runs `/git-prod`. Secrets are
placed by the operator, never typed into an agent chat.

**To-dos:**

1. **Prerequisites.** Check `bash`, `git`, `jq`, `gh` or `glab` (authenticated), `claude` and
   `agent-kit --version` (must print `6.25.0`) on the machine that will run the nights. Clone
   `mission-kit/night-shift` and run `bash tests/run.sh`.
2. **HITL: which repos, and which clones the loop owns.** List the repos and their order. For each, decide
   the dedicated clone path (prefer clones to worktrees; never a checkout someone edits by hand), its class
   (`triage`, `synthesis`, `code` or none) and its `max_fires`. Create the clones, run
   `agent-kit install --claude` where the kit is not installed yet, confirm each has an active plan, and
   mark each with `git -C <path> config night-shift.owned true`. Write `~/.config/night-shift/repos`.
3. **HITL: budget ceilings.** Decide the night ceiling, the month ceiling and the per-tick cap
   (`NS_NIGHT_BUDGET_USD`, `NS_MONTH_BUDGET_USD`, `NS_TICK_BUDGET_USD`), and the billing mode
   (`subscription`, `api-key`, or `local` for a model served on the operator's machine). Write `~/.config/night-shift/config.env` from `config.env.example`,
   `chmod 600`.
4. **HITL: API key placement (operator only, api-key billing).** The operator creates the key file
   (`NS_API_KEY_FILE`, mode `600`, outside every repo) or wires a secret manager that provides
   `ANTHROPIC_API_KEY` to the timer's environment. The agent never sees, prints or stores the key; it only
   runs `bin/night-shift-key -- true` to confirm the file is accepted (exit 0) and that
   `touch <kill switch>` makes it exit 10.
5. **HITL: model per task.** Confirm the model for each class (`NS_MODEL_TRIAGE`, `NS_MODEL_SYNTHESIS`,
   `NS_MODEL_CODE`), and which repos should get no class because their plans set `worker_model` or the repo
   sets `roles.worker`.
6. **Dry check.** `bin/night-shift --check`: every repo `ok`, the window and the budget left as expected,
   and the kit version accepted.
7. **Timers.** Fill in and install the templates from `units/` for this OS (systemd user units and
   `loginctl enable-linger`, launchd agents, or cron with `flock`), plus the report delivery
   (`NS_REPORT_HOOK`) and, on systemd, an `OnFailure=` notifier. Do not enable the loop's timer yet.
8. **HITL: first supervised night (acceptance).** Enable the timers and watch one night, or start
   `bin/night-shift` by hand inside the window. Accept only when all of these hold:
   - a repo whose agent asks a question (exit 5) is skipped and the loop moves to the next repo, without
     refiring the question;
   - a repo with a pending gate (exit 2) is skipped;
   - the night stops at the window end, the night cap or the budget, whichever comes first;
   - the morning report lists done, needs you, broken and spend, and drops an item you resolved before it
     ran;
   - the report's spend for the night matches the provider's usage page for the same hours (within
     rounding);
   - nothing in the run log, the fire logs or the unit files contains the API key.
   Until then, the nights stay supervised.

**Acceptance:** to-do 8 passes on one real night; the operator records the result.
