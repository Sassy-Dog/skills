---
name: work-ready
description: >
  Cross-harness continuous backlog drain driver: detects the active harness and drives
  dispatch-ready-tick in a loop until a confirmed terminal state (COMPLETE, DEFERRED, STALLED, or
  DEGRADED). Tier 1 uses in-session timers/wakeups on Claude Code (ScheduleWakeup/CronCreate) and
  Antigravity CLI (schedule with TimerCondition="any" + manage_task, standalone or under /goal);
  Tier 2 drives omp's /loop --until via loop-stop-signal.sh; Tier 3 runs a fresh-context tick per
  iteration via drain-loop.sh for Codex, Pi, OpenClaw, Hermes, or unattended runs on any harness.
  Use when the user says "let's work ready items", "work ready items", "dispatch ready items",
  "dispatch ready items in the backlog", "dispatch the backlog", "work the ready queue", "drain
  it", "drain the backlog", "work through Ready", "keep shipping until Ready is empty", or asks
  for a "loop command". Reads `.claude/sassy-dog/dispatch-ready.md`; stops on NO_CONFIG.
---

# Work-Ready

Continuous cross-harness loop wrapper around `sassy-dog:dispatch-ready-tick`.

Each tick of work — checkout ownership, in-flight PR reconciliation, review gates, Ready filtering,
worker dispatch, 2-tick `STALLED`/`DEGRADED` state, `loop-stop-signal.sh` recording, and `omp`'s
terminal `loop command:` diagnostic — lives in `dispatch-ready-tick`. This skill owns **harness
detection, interactive loop-command generation, loop pacing, and loop termination** so every
harness drains uniformly without a single-tick engine carrying loop-driver code.

> **Compatibility routing.** Consumer repos keep their shared config at
> `.claude/sassy-dog/dispatch-ready.md` (formerly `drain-it`). The old `/dispatch-ready` skill was
> split into `/work-ready` for continuous drains and `/dispatch-ready-tick` for a single tick:
> natural-language continuous-drain requests (`"drain it"`, `"work ready items"`, `"work the ready
> queue"`) route here, while explicit single-tick requests (`"run one dispatch-ready tick"`, `"tick
> the ready queue once"`) route to `sassy-dog:dispatch-ready-tick` with `context: manual`.

## 1. Repo config

!`printf 'CONFIG_CWD: '; pwd -P; printf 'CONFIG_SOURCE: '; git rev-parse --show-toplevel 2>/dev/null || echo "<not a git repo>"; cat .claude/sassy-dog/dispatch-ready.md 2>/dev/null || echo "NO_CONFIG"`

**Check `CONFIG_SOURCE` before using any of this.** It is the repo root resolved from the
**session's** working directory at skill-load time — not necessarily the repo you are about to act
on — and it was printed before any command of yours ran, so nothing you do now changes it. If it
names a repo other than the one you are working in, **discard the block above**, read that repo's
own `.claude/sassy-dog/dispatch-ready.md` by absolute path, and use that instead.

**What the line printed is unconfirmed until you have read the root's file.** The line reads
`.claude/sassy-dog/dispatch-ready.md` relative to the session's working directory, which it prints
as `CONFIG_CWD`, and prints the repo root as `CONFIG_SOURCE` without joining the two (a `$(...)`
around git is refused in a worktree-isolated session). When `CONFIG_CWD` differs from
`CONFIG_SOURCE`, whatever the line printed, a config or `NO_CONFIG`, came from the wrong directory:
a miss hides a config that exists, and a hit may be a stray nested config shown under the root's
name. Read `<CONFIG_SOURCE>/.claude/sassy-dog/dispatch-ready.md` by absolute path and use that; the
config is `NO_CONFIG` only if that file is also absent, or `CONFIG_SOURCE` is `<not a git repo>`.
When the two are equal the line read the root's file and what it printed stands.

**If it reads `NO_CONFIG`**, STOP before starting any loop. Unattended drains against an
unconfigured repo would guess `max_in_flight` and skip migration/codegen serialization. Check first
for a stranded pre-rename config `.claude/sassy-dog/drain-it.md` (route to `sassy-dog:setup-config`
update mode without reading the old file directly), or offer `sassy-dog:setup-config` once per
session (`migrate` if `.claude/skills/drain-it/SKILL.md` carries a `generated-by:` marker,
otherwise `create`).

## 2. Detect harness and pick the loop tier

Identify the active harness using `${CLAUDE_PLUGIN_ROOT}/skills/take-it/references/isolation-confirmation.md` §0 ("Which
harness"); if the plugin-root placeholder in that path reaches you unexpanded, resolve the root first
as §4's **Plugin root.** paragraph describes and never search for the file. Every supported harness maps to one of three loop tiers — **no looping harness falls
through to `Manual invocation`**:

| Tier | Harnesses | Loop mechanism | Stop / cancel path |
| --- | --- | --- | --- |
| **Tier 1 — Agent-callable wakeup / timer** | **Claude Code**, **Antigravity CLI (`agy`)** | Self-paced in-session wakeup/timer (`ScheduleWakeup` / `CronCreate` on Claude Code; `schedule` with `DurationSeconds: 300`, `TimerCondition: "any"` + `manage_task` on `agy`, standalone or under `/goal`) driving `dispatch-ready-tick` (`context: looped`) | Withhold next wakeup/timer on confirmed terminal state; self-cancel active cron via `CronDelete` (Claude Code) or `manage_task` kill (`agy`) |
| **Tier 2 — Harness-managed external loop** | **`omp`** | `/loop [count\|duration] --until 'bash "<plugin>/skills/dispatch-ready-tick/scripts/loop-stop-signal.sh" check --pace 20' /skill:dispatch-ready-tick` | `dispatch-ready-tick` runs `loop-stop-signal.sh record <STATE>`; `--until` exits 0 and halts |
| **Tier 3 — Headless / external CLI runner** | **Codex**, **Pi**, **OpenClaw**, **Hermes** (and optional fresh-context unattended runs on **Claude Code**, **`omp`**, or **`agy`**) | `drain-loop.sh` invokes one fresh `dispatch-ready-tick` (`context: looped`) CLI session per iteration with configurable `--pace` | `drain-loop.sh` polls `loop-stop-signal.sh check` and exits 0 on confirmed terminal state |

## 3. Tier 1 — In-session wakeup / timer (Claude Code and `agy`)

**Loop command shortcut.** If the user explicitly asked for a Tier 2 or Tier 3 external command
(for example, `"loop command"` or `"fresh-context unattended drain"`), jump directly to Tier 2 or
Tier 3 below instead of starting a Tier 1 in-session loop.

Otherwise, execute one iteration of `sassy-dog:dispatch-ready-tick` passing **`context: looped`**,
so 2-tick confirmation via `.git/dispatch-ready-stall.json` and `.git/dispatch-ready-degraded.json`
is uniform across every tier.

### Claude Code

1. Run `Skill: sassy-dog:dispatch-ready-tick` (`context: looped`).
2. Inspect the tick's terminal result:
   - **Not confirmed terminal** (progress, idle wait, `stall: suspected`, `degraded: suspected`, or
     API-failure/unverified tick):
     - If fired by a `CronCreate` / `/loop` job: finish this turn and let the next cron tick run.
     - Otherwise (self-paced): call `ScheduleWakeup` for the next tick (roughly 5 minutes when
       waiting on CI checks, shorter when work just landed).
   - **Confirmed terminal** (`DRAIN COMPLETE`, `DRAIN DEFERRED`, confirmed `DRAIN STALLED`, or
     confirmed `DRAIN DEGRADED`):
     - Self-paced (`ScheduleWakeup`): **do not schedule another wakeup** — the loop ends here.
     - Cron-backed (`CronCreate` / `/loop`): run `CronList` and select the job whose prompt is this
       drain invocation.
       - **Exactly one match** → `CronDelete <id>`, then append the cancellation line to the report:
         - after COMPLETE: `Loop <id> cancelled — run groom-backlog to refill Ready and start a new drain when there's more to ship.`
         - after DEFERRED: `Loop <id> cancelled — run the drain from a checkout those items name.`
         - after STALLED: `Loop <id> cancelled — resolve the gate(s), then restart the drain.`
         - after DEGRADED: `Loop <id> cancelled — the platform recovers on its own; restart the drain once it has.`
       - **Zero, multiple, or ambiguous matches** → delete NOTHING. Announce the terminal state,
         list candidate ids, and tell the user to `CronDelete` the right one.

### Antigravity CLI (`agy`)

Compatible with both standalone sessions and `/goal` runs:

1. Run `dispatch-ready-tick` (`context: looped`). Keep workers isolated via `invoke_subagent` with
   `Workspace: "share"` per `isolation-confirmation.md` (and `manage_subagents` kill only after push
   verification).
2. Inspect the tick's terminal result:
   - **Not confirmed terminal** (including `stall: suspected`, `degraded: suspected`, or active
     in-flight workers/PRs):
     - If running under a `CronExpression` schedule: finish this turn with no further tool calls and
       let the cron fire the next tick.
     - Otherwise (self-paced timer): call `schedule` with `DurationSeconds: 300`,
       `TimerCondition: "any"`, and `Prompt: "Run next work-ready tick (dispatch-ready-tick context: looped)"`, then end your turn without further tool calls. `TimerCondition: "any"` wakes the session early when a subagent worker finishes and otherwise polls CI every 5 minutes.
   - **Confirmed terminal** (`COMPLETE`, `DEFERRED`, confirmed `STALLED`, confirmed `DEGRADED`):
     - Withhold the next `schedule` timer call.
     - If a recurring `schedule` task is driving this drain, run `manage_task(Action: "list")` and
       match the active drain task:
       - **Exactly one match** → `manage_task(Action: "kill", TaskId: "<id>")`, then append the
         same `Loop <id> cancelled — ...` line above (`COMPLETE`, `DEFERRED`, `STALLED`, or
         `DEGRADED`).
       - **Zero, multiple, or ambiguous matches** → kill NOTHING; list the candidate task ids and
         tell the user which `TaskId` to kill.

## 4. Tier 2 — Harness-managed external loop (`omp`)

`omp`'s `/loop` re-submits the prompt immediately after every yield; the model has no tool to end
loop mode, so the stop path is the recorded signal written by `dispatch-ready-tick` and read by
`omp`'s `--until` condition (`loop-stop-signal.sh`).

- **When asked to start a drain on `omp` or print the `loop command`** (outside an already-running
  `/loop` tick): run the command generator and output the exact `/loop` command (never assemble the
  path by hand):

  **Plugin root.** If the plugin-root placeholder in the command below reaches you unexpanded, do not run it and do not search for the script. Take the path in the `[Skill file: ...]` or `[Skill directory: ...]` line at the top of this skill and cut it at `/skills/work-ready`: what comes before the cut is the plugin root. Write that absolute root into the command in place of the placeholder, then run it.

  ```bash
  bash ${CLAUDE_PLUGIN_ROOT}/skills/dispatch-ready-tick/scripts/loop-stop-signal.sh command
  ```

  Optional flags: `--limit <4h|30>` (duration/count backstop placed first, as `omp`'s parser
  requires) and `--pace <0..25>` (default `20` seconds, inside `omp`'s 30 s condition deadline).
- **When already executing inside an `omp` `/loop` tick** (for example `/loop ... /skill:work-ready`
  instead of `/skill:dispatch-ready-tick`): immediately run `dispatch-ready-tick` with
  `context: looped` and preserve its `Stop signal recorded: <STATE>` / `--until` / `Esc` warning
  and `loop command:` diagnostic from `loop-stop-signal.sh command` on confirmed terminal states.

## 5. Tier 3 — Headless / external CLI runner (`drain-loop.sh`)

Use for **Codex**, **Pi**, **OpenClaw**, and **Hermes** (which lack in-session self-cancelling loop
APIs or rely on external CLI orchestration), or for **fresh-context unattended drains** on **Claude
Code**, **`omp`**, or **`agy`** (one fresh process per tick avoids single-session context growth
across multi-hour drains):

```bash
bash ${CLAUDE_PLUGIN_ROOT}/skills/work-ready/scripts/drain-loop.sh \
  --harness <codex|pi|openclaw|hermes|claude|omp|agy> \
  --repo "<repo-root>" \
  [--pace 60] [--max-iterations N] [--model "<selector>"]
```

- Runs `loop-stop-signal.sh clear` before iteration 1, then invokes one fresh headless
  `dispatch-ready-tick` (`context: looped`) session per tick.
- After each tick exits `0`, runs `loop-stop-signal.sh check --pace 0`:
  - **Exit `0`** → terminal state confirmed (`COMPLETE`, `DEFERRED`, `STALLED`, `DEGRADED`); exits `0`.
  - **Exit `1`** → non-terminal (`continue`, including `stall: suspected` / `degraded: suspected`);
    sleeps `--pace` seconds (default `60`) unless `--max-iterations` was reached (exits `2`).
  - **Exit `3` or non-zero runner exit** → fails closed immediately (exit `3`, never loops past a
    crashed tick or damaged stop signal).
- Pass `--dry-run` to inspect the exact headless runner command before launching.
- **Pi, OpenClaw, and Hermes safety gate:** Tier 3 supplies their external loop runner, while
  `dispatch-ready-tick` §5 still enforces its pre-claim serial safety stops (`unattended serial
  unverified on Pi/OpenClaw/Hermes`, plus `review_agent: skip` where `agents/*.md` cannot load)
  until their outer coordinator tool deadlines are runtime-verified.

## Guardrails

- **Uniform 2-tick confirmation:** never self-cancel cron, withhold `ScheduleWakeup`/`schedule`, or
  exit a loop on `stall: suspected`, `degraded: suspected`, a `healthy`/`unknown`/`no verdict`
  probe, an active foreign claim, or an API-failure tick. Wait for `dispatch-ready-tick` to confirm
  one of the four terminal states (`COMPLETE`, `DEFERRED`, `STALLED`, `DEGRADED`).
- **Single-tick boundary:** keep all GitHub reconciliation, filtering, claim/dispatch, review
  gates, and terminal-state decisions in `dispatch-ready-tick`; never duplicate tick logic here.
