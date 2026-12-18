# Isolation confirmation before a parallel dispatch

Both `take-it` and `dispatch-ready-tick` read this file before claims and local mutations on a
non-Claude harness. dispatch-ready-tick re-derives isolation each tick; unavailable parallel isolation
can use the same supervised serial contract as take-it. Parallel workers still require separate
branches and trees, commit/push capability, no coordinator checkout changes and removable artifacts.
The underlying parallel contract is in `docs/HARNESS-PORTABILITY.md`.

**Path resolution.** Set `PLUGIN_ROOT` to the already-resolved absolute plugin root from the
calling SKILL.md. Never infer it from the consumer checkout. All commands below use an absolute
`CHECKOUT` for the consumer repo; keep the returned ownership token private to this coordinator.

## Checkout ownership

Claude Code's `Agent` worktree path is unchanged and skips this guard. Every other coordinator,
even one expecting confirmed parallel isolation, must acquire BEFORE reconciliation, fetch,
branch switches, merge/fast-forward or teardown. This prevents a new tick from mutating beneath
an earlier serial worker before it reaches the isolation check.
This is cooperative exclusion between callers using this contract, not a Git filesystem fence:
arbitrary human commands, older plugin coordinators and processes deliberately escaping the
supervised session can bypass it. Do not run such writers concurrently or claim they are fenced.

```bash
bash "$PLUGIN_ROOT/skills/pr-shepherd/scripts/checkout-guard.sh" acquire \
  --repo "$CHECKOUT" --owner "$COORDINATOR_ID"
```

Use a unique invocation/session identity. Capture the returned JSON token as `TOKEN` and guard
path for reporting. Acquisition is atomic in the Git common directory, conservative across
linked worktrees. It refuses an existing owner, dirty tree, unnamed branch, unpublished local
commits or unverifiable state. The current tip must equal or be an ancestor of a freshly read
upstream tip (origin same-name fallback). A behind default can therefore fast-forward under
ownership; an object-only fetch may establish ancestry after durable acquisition. A clean
status or local remote-tracking ref alone proves nothing.
The JSON `result=acquired` includes `token` and `guard`; only exit 0 grants ownership.
Exit 3 is contention, 4 unresolved/auth/unsafe state, 5 dirty/unpushed work and 6 a probe failure.
Exit 64 is invalid usage, including a missing Python 3 (the guard needs Bash, Python 3, Git and
POSIX `ps`): report `checkout guard unavailable` and claim nothing.
Never infer success from empty stdout. `status` reports `ownership=free|held|active|unresolved`,
its phase and run records without revealing the token.
Acquisition writes only ownership metadata, never repairs a checkout. A refused acquisition
leaves no guard: one that fails its checks after publishing ownership archives itself before
exiting, since no token or worker exists yet. On refusal claim nothing, perform no reconciliation
mutations and report its actual reason.

```bash
bash "$PLUGIN_ROOT/skills/pr-shepherd/scripts/checkout-guard.sh" status --repo "$CHECKOUT"
```

This is read-only evidence, not permission to steal ownership. Only `ownership=active` (a live
supervisor running a worker) is `checkout active writer`, which is self-resolving. `held` with no
live worker, or `unresolved`, is `checkout ownership held` / `checkout ownership unresolved`: its
owner may be a coordinator that died holding the only token, which no later caller can tell apart
from one still working — including a live take-it coordinator, which holds a worker-less guard
through its CI wait and merge. Report its guard path, owner, phase and `age_seconds`, and name the
operator's next action for that phase (below); never wait it out. No timer, missing PR, blocked issue, terminal comment,
clean tree or copied token authorizes release. A coordinator never runs `abandon`, deletes the
guard, or invents an automatic force-unlock route.

**Operator-only abandonment**, after the operator confirms the owning session has ended. The
next action depends on the phase `status` reports:

| Phase | Next action |
| --- | --- |
| `held`, `completed`, or `uncertain` with no runs | `abandon --reason` |
| `launching`, `running`, `timed-out`, `interrupted`, `uncertain` with runs, or an unreadable record | the runbook below, then `abandon --investigated --reason` |

```bash
bash "$PLUGIN_ROOT/skills/pr-shepherd/scripts/checkout-guard.sh" abandon \
  --repo "$CHECKOUT" --reason "<why the owner is known to be gone>"
```

It needs no token. Without `--investigated` it re-proves every recorded worker's durable
termination record, a clean tree and exact fresh pushed tips as `verify` does, then archives the
guard with the reason. `--investigated` records the operator's attestation in place of the durable
termination record only. Every recorded supervisor, child, process group and descendant must still
be gone now, and the clean-tree and pushed-tip checks still apply; with an unreadable record, only
the clean tree and a published current branch can be checked. A readable record is abandoned
only from its own worktree; an unreadable one cannot say which worktree owns it, so the operator
confirms that too. Abandoning a guard whose coordinator is in fact alive removes that
coordinator's exclusion, and its later `verify` or `release` fails visibly; that is why this is the
operator's decision and never a loop's.

**Runbook before `--investigated`.**

1. Read `status`. For each run, note `supervisor`, `child`, `process_groups`,
   `observed_descendants` and `remaining_processes`.
2. Check each identity with `ps -o pid=,pgid=,lstart= -p <pid>`; a pid with a different start time
   is a different process. Check `ps -ax -o pid=,pgid=` for any member of a recorded group.
   A survivor is still a writer: stop it deliberately, or wait, and never abandon around it.
3. Read `git status --porcelain` and compare each run branch's local tip with
   `git ls-remote origin refs/heads/<branch>`. Push or otherwise preserve anything unpublished;
   never stash, reset or discard it.
4. Run `abandon --investigated --reason`, naming what you checked.
5. Return to the derived default branch and fast-forward only. A run branch left checked out can
   be deleted by a server-side merge, which makes the next acquisition unverifiable.

**Other local-checkout mutators respect the guard.** The guard lives in `pr-shepherd`
(`skills/pr-shepherd/scripts/checkout-guard.sh`) because pr-shepherd owns the post-merge local
mutations it governs. Before its first mutation, `teardown.sh` (and `merge-shepherd.sh`'s
post-merge teardown) runs the read-only `check --repo "$CHECKOUT"`, which passes when no guard
exists or when the guard is `held`/`completed` and the environment variable
`SASSY_DOG_CHECKOUT_TOKEN` matches it. The holder therefore passes
`SASSY_DOG_CHECKOUT_TOKEN=<token>` to the pr-shepherd calls it makes, on a non-Claude harness
while it holds the guard, as a per-call prefix
(`SASSY_DOG_CHECKOUT_TOKEN="$TOKEN" bash "$PLUGIN_ROOT/skills/pr-shepherd/scripts/teardown.sh" ...`)
and never exported for the session. The token stays out of argv because `ps` shows argv to every
user; `run` and `verify` still take it on argv (the guard's existing contract), so the environment
is the quieter channel but not a secret store, and an argv `--token` is ignored by `check`. `run`
removes the variable from the worker's environment, so even an exported one does not reach the
worker it supervises. A host without Python 3 still answers `check` for a checkout with no guard
(a filesystem fact) and refuses with exit 4 when a guard exists. A live worker (exit 3) or any missing or wrong token or
unresolved state (exit 4) refuses: `teardown.sh` makes no local mutation, prints the guard path
and `ownership`, and exits 7; the merge itself is unaffected and `merge-shepherd.sh` reports the
skipped local teardown. `repo-cleanup` never holds a guard, never passes a token and never
runs `abandon`: any `status` ownership other than `free` stops its local mutation.

Hold ownership through local coordinator work. No coordinator mutation while the serial child
is live or uncertain. Before continuing after a child, use `verify` below; after all local work
use `release`. Every normal early exit, including capacity/no-eligible exits, takes this release
path. On failed verification stop, preserve everything and report the guard and artifact paths.

## 0. Which harness

- **Claude Code** (the worker dispatch tool is `Agent`, which takes `isolation: "worktree"`): that parameter is the confirmation. **Stop reading: nothing below applies and the dispatch is unchanged.**
- **omp** (the worker dispatch tool is `task`): continue.
- **Codex**: parallel isolation is unconfirmed. Go to "Fail closed" below and use the
  Codex foreground binding for any permitted serial run.
- **Antigravity CLI (`agy`)** (the worker dispatch tool is `invoke_subagent`, which takes
  `Workspace: "share"` or `"branch"`, with teardown via `manage_subagents`): go to
  "Antigravity CLI (agy)" below to confirm isolation with one read-only probe before
  dispatching in parallel.
- **Pi (`pi`)** (no subagent tool and no worktree isolation of its own): parallel isolation is
  unconfirmed. Go to "Fail closed" below and use the Pi foreground binding for any permitted
  serial run.
- **OpenClaw (`openclaw`)** (its `sessions_spawn` can request `worktree: true`, but nothing here
  can confirm that without a model call): parallel isolation is unconfirmed. Go to "Fail closed"
  below and use the OpenClaw foreground binding for any permitted serial run.
- **Hermes Agent (`hermes`)** (its `delegate_task` sub-agents can be given worktrees only by an
  opt-in `delegation.worktree_isolation` setting, and nothing here can confirm that without a model
  call): parallel isolation is unconfirmed. Go to "Fail closed" below and use the Hermes foreground
  binding for any permitted serial run.
- **Anything else:** isolation is **unconfirmed**. Go to "Fail closed" below.

## 1. Read the three settings (omp)

```bash
omp config get task.isolation.enabled
omp config get task.isolation.apply
omp config get task.isolation.merge
```

They must read `true`, `false` and `patch`. An unset `merge` reads `patch`. Anything else, or a command that fails, is **unconfirmed**; the first failure stops the sequence.

- `apply: false` keeps the worker's change out of the parent checkout. `apply: true` patches the parent, so a worker that already pushed leaves the same change twice.
- `merge: patch` is pinned because `merge: branch` with `apply: false` leaves a local `omp/task/<Name>` ref in the parent that nothing removes, and the branch/`HEAD`/status comparison in step 4 does not see it.
- `omp config get` reflects the profile, `PI_CONFIG_FILES`, and a project `.omp/config.yml`, `.omp/settings.json` or `.claude/settings.json`. It does **not** reflect a `--config` overlay, so settings supplied only that way never pass this step. A committed project `.omp/config.yml` is the route that needs no profile write.
- Never run `omp config set`, and never change the operator's profile to make this step pass. Report what failed and what a consumer repo could commit instead: `setup-config` offers exactly that project file (`skills/setup-config/references/isolation-settings.md`), and this step still confirms it at run time.

## 2. Probe one worker (omp)

A passing read can still be overridden at run time (for example by a `--config` flag the read cannot see), so test requirement 1 once, before the first batch of the invocation. Record the coordinator's own values first:

```bash
pwd -P
git rev-parse --show-toplevel
git branch --show-current
git rev-parse HEAD
git status --porcelain
```

Then dispatch **one** worker at `B-Tier` (Claude Code: `model: "sonnet"` · omp: `model: "@task"` · agy: `Model: "flash"`), with `isolated: true` on its `task` entry. **A `task` entry without `isolated: true` runs on the shared tree whatever the settings read**, so a probe without it measures nothing (#452's runs 3 and 4 probed the coordinator's own tree that way). Its prompt, self-contained:

> Read-only probe. Run `pwd -P` and `git rev-parse --show-toplevel`, then `git branch --show-current`. Change nothing, create no branch, commit nothing and push nothing. Reply with exactly those three outputs.

**Every worker dispatched after a confirmed outcome carries `isolated: true` on its `task` entry as well**, for the same reason: the settings make isolation available, and only the parameter requests it.

Compare. **The same `pwd -P` or the same top-level path as the coordinator's means isolation is off: unconfirmed.** A reply that is missing, or that is not the three outputs, is unconfirmed too. Then re-run the coordinator's `HEAD`, branch and `git status --porcelain` and require them unchanged from the values just recorded. The probe tests requirement 1 only; requirement 3 rests on the `apply` read and on step 4.

## 3. Record the outcome

Write it to the batch manifest at the path `git rev-parse --git-path take-it-batch.json` prints (`.git/take-it-batch.json` in an ordinary checkout), beside the §5 `{issue, pr, worktreePath, worktreeBranch}` records, so a resumed coordinator does not start from nothing:

```json
{"isolation": {"harness": "omp", "outcome": "confirmed|serial|stop", "enabled": "true", "apply": "false", "merge": "patch", "probe": "isolated|shared|no-reply", "reason": "<what failed, or empty>"}}
```

A resumed run re-reads the settings; it never reuses `confirmed` from a previous process.

## 4. After each parallel batch (omp)

1. Compare the coordinator's branch and `HEAD` with the values from before the batch, and `git status --porcelain`. `merge: branch` leaves the tree clean with `HEAD` moved, so a clean tree is not enough. A moved branch or `HEAD`, or a dirty tree, means **unconfirmed**: dispatch no further batch and report it.
2. For each worker that reported a pushed branch, run a **fresh** `git ls-remote origin <branch>` yourself. Never take the worker's own report of the push as the check.
3. Under `apply: false` omp leaves `<tmp>/omp-task-<id>/` (a patch plus a `.json`, `.jsonl` and `.md`) holding the **only** copy of a change a worker did not push. The worker's result text names the directory. Remove **only that directory, only after step 2 showed the branch on the remote in the same step**, and only your own. If the push is not verified, leave the directory, name its path in the §7 report, and treat the issue as unshipped. Never sweep other `omp-task-*` directories: they belong to other sessions.

## Fail closed

**Where isolation is unconfirmed, never dispatch parallel workers on a shared tree.** Take the
first outcome that applies, before claiming anything:

- **Serial.** Only a plain independent issue/list, never a stacked chain, concurrent-claim hold
  or worker requiring a private parent. Checkout ownership, a clean/pushed starting checkout,
  and a real supervised foreground runner must be available. Say **serial and not isolated**.
  Apply the synchronous contract below. take-it can complete an independent list one by one;
  dispatch-ready-tick launches at most one issue total per tick, including §2 recovery and a §2 review round.
- **Stop dispatch.** Name the failed isolation setting/probe AND the specific unsafe serial
  prerequisite. No new claim, no invented launch, no dirty-work cleanup and no profile changes.
  A resumed invocation preserves existing claims and work; do not unwind a launched worker's
  claim merely to make capacity appear free. Unlaunched claims from this invocation are reported
  for the usual explicit unwind only.

An unrecognised harness cannot assume it has omp's runner. Without a demonstrably equivalent
foreground supervision mechanism, stop with `serial runner unavailable`.

## Synchronous serial execution

This is the shared serial lifecycle; callers reuse it rather than inventing branch or cleanup
rules. Check runner availability and resolve its model before claiming.

**Codex.** From the guarded checkout run
`bash "$PLUGIN_ROOT/skills/pr-shepherd/scripts/codex-worker.sh" check`. Stop with
`serial runner unavailable` on failure. Use the locally configured Codex model.
If the configured review site requires a nested worker reviewer, stop before claiming.
The worker runs non-interactively in the guarded checkout, with workspace-write access,
the checkout's Git metadata directories, and network access for the assigned Git and
GitHub operations. Nested Codex worker tools are disabled.
Use this binding only for a trusted checkout and worker prompt. Git metadata access
also exposes the cooperative guard state. The guard coordinates trusted writers
and cannot contain a worker that deliberately changes that state.

**Codex preflight runs at the coordinator.** For every Codex worker prompt,
replace the template and Serial variant's preflight instructions with
`git diff --check HEAD` and any scoped checks the coordinator has confirmed
can run in the workspace-write sandbox. Keep the documentation reconciliation,
commit, push, and PR steps. Tell the worker to identify the checks it actually
ran in the PR and to report full preflight as pending. Apply this same prompt
override for a preserved-edit resume or review fix. Do not pass the configured
`preflight_commands` to the worker or request broader worker sandbox access.
Before launch, the coordinator writes and reads back `worker_harness: codex-serial`
in the authenticated attempt record. Preserve it through recovery and later
ticks so the gate applies even when a different harness reconciles the PR.
If the marker cannot be confirmed, hold the launch.

**omp.** omp 18.8.5's CLI
does not accept `@task` as `--model` (it reports `Model "@task" not found`). Read
`omp config get modelRoles --json`: use the configured `value.task`, or the configured
`value.default` when task has no override, and retain that concrete selector as `TASK_MODEL`.
Report the default-role fallback explicitly; never invent a provider/model or write settings.
A missing/non-string selector is `serial runner model unresolved`, before any claim.
Use the foreground CLI below, not an asynchronous `task` or detached shell. This remains the
serial worker, a dispatch at `B-Tier` (Claude Code: `model: "sonnet"` · omp: `model: "@task"` · agy: `Model: "flash"`);
on this CLI transport the role resolves to the concrete `TASK_MODEL` selector above.

**Pi.** Pi 1.9.0 has no subagent tool and no git worktree isolation, so a Pi worker only ever runs
through the foreground runner below. Before claiming, run `command -v pi` and resolve the model:
read `defaultProvider` and `defaultModel` from `$PI_CODING_AGENT_DIR/settings.json` (default
`~/.pi/agent/settings.json`) and retain `<provider>/<model>` as `PI_MODEL`. A missing runner is
`serial runner unavailable`; a missing selector is `serial runner model unresolved`. Both stop before
any claim, and neither is ever repaired by `pi auth`, `/login`, writing settings or inventing a
model. Pi has no tier-to-model table (`docs/MODEL-TIERS.md`, "Configured-model harnesses"): the
worker runs on the operator's configured model whatever tier the dispatch site names. Pass
`--thinking low` for a `light` effort or `--thinking xhigh` for `deep`, and omit it for `standard`.
Pi cannot dispatch any reviewer and does not load `agents/*.md`, so a Pi coordinator can run no
configured review at either site. Unless `review_agent: skip` is configured, stop before claiming
with `review unavailable on Pi`: otherwise it would claim, open a PR and always land in the
`SKIPPED` hold. `dispatch-ready-tick` never runs on Pi: it stops before claiming with
`unattended serial unverified on Pi`, because Pi's bash-tool deadline has not been verified, and an
unknown deadline that kills the supervisor mid-run leaves the worker unsupervised under `/loop`.
Pi stays attended `take-it` only, until a real run on a configured provider verifies that deadline.
Use this binding only for a trusted checkout and worker prompt: the Pi worker runs unsandboxed
`bash` with the operator's full environment and no secret guard, against a prompt built from
issue text that anyone can write on a public repository.

**OpenClaw.** OpenClaw 2026.9.6 can spawn background sub-agents with a managed git worktree, but
the isolation, the branch name it would give a worker (`openclaw/<name>`, not the assigned
branch) and the cleanup were never observed running (no model was configured), so no parallel
dispatch is confirmed and none is shipped. A worker runs only through the foreground runner
below, one issue at a time. Before claiming, run `command -v openclaw` and resolve the model:
`openclaw config get agents.defaults.model.primary` must print a `provider/model` ref, which is
retained as `OPENCLAW_MODEL`. A missing runner is `serial runner unavailable`; an unset or failing
read is `serial runner model unresolved`. Both stop before any claim, and neither is ever repaired
by `openclaw configure`, `openclaw models auth`, `openclaw config set` or inventing a model.
OpenClaw has no tier-to-model table (`docs/MODEL-TIERS.md`, "Configured-model harnesses"): the
worker runs on the operator's configured model whatever tier the dispatch site names. Pass
`--thinking low` for a `light` effort or `--thinking xhigh` for `deep`, and omit it for `standard`.
OpenClaw's headless turn has a 600 second deadline by default, which would end a worker mid-task,
so the binding always passes `--timeout`. OpenClaw does not load `agents/*.md` (installing this
repository as a plugin there exposed no `pr-review-orchestrator` or reviewer), so an OpenClaw
coordinator can run no configured review at either site. Unless `review_agent: skip` is
configured, stop before claiming with `review unavailable on OpenClaw`: otherwise it would claim,
open a PR and always land in the `SKIPPED` hold. `dispatch-ready-tick` never runs on OpenClaw: it
stops before claiming with `unattended serial unverified on OpenClaw`, because the coordinator's
`exec` tool deadline has not been observed (the documented `timeoutSeconds: 0` was never run),
and a deadline that kills the supervisor mid-run leaves the worker unsupervised under `/loop`.
OpenClaw stays attended `take-it` only. There the coordinator runs the guard command with
`timeoutSeconds: 0`, and if `exec` returns a process handle it waits on that handle until the
supervisor exits.
Use this binding only for a trusted checkout and worker prompt: the OpenClaw worker runs with the
operator's OpenClaw credentials and providers, the default tool profile (the command passes no
tool restriction), no secret guard and an unobserved exec-approval posture, against a prompt built
from issue text that anyone can write on a public repository. Nothing structural stops it from
launching sub-agents (whether that profile includes `sessions_spawn` was not checked), so the
"never launch subagents" prompt rule is its only containment.

**Hermes.** Hermes Agent 1.0.4 gives each `delegate_task` sub-agent its own conversation and terminal
session, and it shares the parent's checkout unless the operator has set
`delegation.worktree_isolation: true`. That setting is off by default, falls back to the shared
workspace without a message when worktree creation fails, and would branch
`hermes-subagent/subagent-<id>` rather than the assigned branch. None of that was observed running
(no model was configured), so no parallel dispatch is confirmed and none is shipped. A worker runs
only through the foreground runner below, one issue at a time. Before claiming, run
`command -v hermes` and resolve the model: `hermes config get model.default` must print a model
name, which is retained as `HERMES_MODEL`. A `hermes` absent from `PATH` is `serial runner
unavailable`; an unset or failing read (it exits 1 with `Config key not set`) is `serial runner model
unresolved`. Both stop
before any claim, and neither is ever repaired by `hermes setup`, `hermes config set`, `hermes auth`,
`hermes model` or inventing a model. Hermes has no tier-to-model table (`docs/MODEL-TIERS.md`,
"Configured-model harnesses"): the worker runs on the operator's configured model whatever tier the
dispatch site names. Pass `--reasoning low` for a `light` effort or `--reasoning xhigh` for `deep`,
and omit it for `standard`. Hermes's `--run-budget` is a wall-clock budget that asks the agent to
wrap up at 80 percent of it, and whether it ends a run was not measured, so the binding passes it and
the guard's longer `--timeout` is the only hard bound. Hermes does not load `agents/*.md` (its source
has no loader for them and skips a `.claude-plugin` directory as another harness's manifest), so a
Hermes coordinator can run no configured review at either site. Unless `review_agent: skip` is
configured, stop before claiming with `review unavailable on Hermes`: otherwise it would claim, open
a PR and always land in the `SKIPPED` hold. `dispatch-ready-tick` never runs on Hermes: it stops before
claiming with `unattended serial unverified on Hermes`, because the coordinator's `terminal` tool
deadline and background handling were read in its source and never run, and a deadline that kills the
supervisor mid-run leaves the worker unsupervised under `/loop`. Hermes stays attended `take-it`
only. There the coordinator runs the guard command as a background `terminal` process with
`background: true` and `notify: true`, never as a foreground call (whose default deadline is 180
seconds), and waits on the returned `session_id` with `process_manage` `action: "wait"` until the
supervisor exits.
Use this binding only for a trusted checkout and worker prompt: the Hermes worker runs with the
operator's ambient Hermes profile (its `config.yaml`, `.env` provider credentials, memory,
`SOUL.md`, plugins, MCP servers and shell hooks), the default toolsets (the command passes no `-t`
restriction) on whatever terminal backend the profile names (`local`, which is not a sandbox, by
default; docker, ssh and modal were not checked), no secret guard and an approval
posture that was never observed running (`approvals.single_query_mode` defaults to `deny` for a
command Hermes flags as dangerous, and whether it flags `git push` or `gh` was not checked), against
a prompt built from issue text that anyone can write on a public repository. Nothing structural
stops it from launching sub-agents (whether the default toolsets expose `delegate_task` was not
checked), so the "never launch subagents" prompt rule is its only containment.

1. Hold the acquired token. Before each launch confirm `git status --porcelain` is empty;
   never stash, reset or discard work. For a later worker in take-it's list, first verify the
   previous launch and push as below. dispatch-ready-tick never launches a second issue this tick.
2. Write a complete self-contained worker prompt to an absolute file in the Git metadata
   directory, outside tracked files. Build it from take-it §5's template: actual repo slug and
   checkout path, default/assigned branch, `{scratch_dir}` (take-it §5's per-agent scratch directory, outside the checkout), issue number/title/body/comments needed for scope,
   config stack summary, implementation rules, preflight commands and PR sections; authenticated
   `attempt_id`, recovery allowance/reservation and existing PR for a recovery, or the findings
   and round number of a review round (`take-it` §6, which is a worker launch here like any
   other and draws on no allowance). Embed the
   Issue-only terminal handoff, doc reconciliation, conventional commit, push and RESULT rules.
   Replace step 1 with the **Serial variant** verbatim. Replace step 6 with the coordinator-site
   prohibition on worker review (or explicit skip), never both. Make initial-versus-recovery
   explicit: initial branches from freshly fetched origin/default; recovery resumes its exact
   existing branch by that variant, never replaces it. Tell the worker to implement inline,
   run the supplied preflight, commit, push and open/update the real PR. It must never launch
   subagents, detach jobs/services or background any subprocess, review, merge, enqueue, switch
   back to default or release the guard. Do not pass the ownership token to it.
   No nested worker/reviewer, detached tool job or pending command may survive its return;
   await every command it starts before producing the final result. The CLI's tool allowlist
   deliberately excludes `task`. Even with `--no-pty`, omp shell tools can create separate
   process groups; the guard records observed groups and requires all of them to terminate.
   For an assigned serial recovery, override the template's reservation-write instructions:
   the coordinator alone marks that existing reservation started/finished, the worker carries
   `recovery_used=1` unchanged and returns its outcome without posting duplicate transitions.
   A worker's required issue-only terminal comment remains an application failure record, never
   proof that the supervisor observed exit; it cannot authorize checkout reuse.
3. For recovery, confirm the existing reservation's `started` durable write immediately before
   this one launch, with `recovery_used=1` unchanged. The launcher records ownership before
   child mutation and supervises the actual process group. Use the foreground command and wait
   for its actual return; do not impose a shorter outer tool timeout or background it, except on Hermes, which follows the
   Hermes paragraph above and runs the guard as a background `terminal` process. On omp,
   make the bash tool call that runs it with `timeout: 0`: omp's default 300s deadline (any
   other value is capped at 3600s) would kill the supervisor mid-run, leaving its worker, which
   runs in a session of its own, writing unsupervised and the guard unresolved. The guard's
   `--timeout` must be the only bound:

   ```bash
   bash "$PLUGIN_ROOT/skills/pr-shepherd/scripts/checkout-guard.sh" run \
     --repo "$CHECKOUT" --token "$TOKEN" --branch "$BRANCH" -- \
     omp --print --no-session --no-pty --tools read,write,edit,grep,glob,bash \
       --model "$TASK_MODEL" --cwd "$CHECKOUT" "@$WORKER_PROMPT"
   ```

   On Pi use the same guard with the Pi binding. The saved prompt file is attached with `@` and a
   short message follows it; the CLI rejects an unknown flag with exit 1, which the guard reports as
   `worker-failed`:

   ```bash
   bash "$PLUGIN_ROOT/skills/pr-shepherd/scripts/checkout-guard.sh" run \
     --repo "$CHECKOUT" --token "$TOKEN" --branch "$BRANCH" -- \
     pi --print --no-session --tools read,write,edit,grep,find,ls,bash \
       --model "$PI_MODEL" "@$WORKER_PROMPT" "Execute the attached worker instructions."
   ```

   On OpenClaw use the same guard with the OpenClaw binding. The guard supplies an empty standard
   input, so the prompt is read from the saved file rather than `-`; an unknown flag exits 1, which
   the guard reports as `worker-failed`. Pass the guard a `--timeout` longer than the agent's own:

   ```bash
   bash "$PLUGIN_ROOT/skills/pr-shepherd/scripts/checkout-guard.sh" run \
     --repo "$CHECKOUT" --token "$TOKEN" --branch "$BRANCH" --timeout 14700 -- \
     openclaw agent exec --cwd "$CHECKOUT" --message-file "$WORKER_PROMPT" \
       --model "$OPENCLAW_MODEL" --timeout 14400
   ```

   On Hermes use the same guard with the Hermes binding. The guard supplies an empty standard input,
   so the prompt is read from the saved file; a failed run exits 1, which the guard reports as
   `worker-failed`. Pass the guard a `--timeout` longer than Hermes's own run budget:

   ```bash
   bash "$PLUGIN_ROOT/skills/pr-shepherd/scripts/checkout-guard.sh" run \
     --repo "$CHECKOUT" --token "$TOKEN" --branch "$BRANCH" --timeout 14700 -- \
     hermes chat --oneshot -Q --in "$CHECKOUT" --query-file "$WORKER_PROMPT" \
       -m "$HERMES_MODEL" --run-budget 14400
   ```

   On Codex use this same guard with the Codex binding:

   ```bash
   bash "$PLUGIN_ROOT/skills/pr-shepherd/scripts/checkout-guard.sh" run \
     --repo "$CHECKOUT" --token "$TOKEN" --branch "$BRANCH" -- \
     bash "$PLUGIN_ROOT/skills/pr-shepherd/scripts/codex-worker.sh" run "$WORKER_PROMPT"
   ```

   The Codex binding reads its prompt from the saved file because the guard supplies
   an empty standard input. If the shell tool yields a session ID, wait on it until
   exit and keep the guard held throughout.

   `run` may take `--timeout <seconds>` before `--`; timeout is a retained safety hold, not
   successful worker completion. dispatch-ready-tick always passes `--timeout 3600`, because an
   unattended tick must end; take-it may omit it while an operator attends the run. If the harness returns a running tool handle, await that same
   foreground supervisor's completion, launch nothing else and keep ownership. If it cannot be
   awaited, report unresolved ownership; never substitute a task dispatch.

   `run` emits one JSON result on stdout; worker output streams to stderr. Only
   `result=completed|worker-failed` with `termination_verified=true` proves a stopped worker;
   `worker_exit` is its actual exit status (guard exit 20 represents a proven nonzero worker).
   Exit 21/22 reports timeout/interruption and retains the guard; an uncertain `result=refused`
   is not a terminal worker return. `verify` returns `result=verified` and `verified_branches`;
   `release` returns `result=released`, its receipt and runs. Require the command's success exit
   as well as its expected result before acting.
4. A RESULT, PR or terminal comment is only application output. Read the runner's durable
   process outcome to establish that the supervisor reaped the worker and no live descendant/
   process group remains. A timeout, interruption, unresolved launch or uncertain termination
   retains ownership even if the issue was demoted. Never close recovery as finished based only
   on that comment; after verified process termination close the reservation once with its real
   success/failure outcome. Nonzero worker exit remains a reported failure.

   **Codex quota interruption with preserved edits.** After the quota resets, the same
   coordinator can use the one authenticated recovery reservation to resume the most recent
   failed worker on its checked-out branch. Require an ordinary nonzero exit with verified
   termination and evidence that the CLI stopped because of quota. Keep the original guard
   and token. Mark the reservation started only when ready to launch. Pass
   `--resume-failed` before the guard's `--` and keep the normal worker and timeout flags.
   The guard requires the same branch and recorded tip, checks for Git operations and live
   processes, and allows one such launch per branch in this ownership epoch. An existing
   remote branch must still match the recorded tip.

   Tell the recovery worker to stay on that branch, inspect its preserved changes, rerun
   the Codex worker checks above, then commit, push, and create or update the assigned PR.
   Do not use the normal Serial variant's clean-tree or branch-switch steps for this recovery. Verify and release
   normally after completion. A timeout, uncertain termination, or exhausted reservation
   still holds the checkout with its artifacts.

5. Before branch switching, coordinator review/merge/teardown or a later take-it worker:

   ```bash
   bash "$PLUGIN_ROOT/skills/pr-shepherd/scripts/checkout-guard.sh" verify \
     --repo "$CHECKOUT" --token "$TOKEN"
   ```

   Require success. The guard checks real termination, clean tree and every run branch's LOCAL
   committed tip against fresh `git ls-remote origin refs/heads/<branch>` evidence. A reported
   push, remote branch existence or stale tracking ref is insufficient. Failure preserves the
   original checkout, dirty/unpushed changes, prompt and artifacts and retains ownership;
   do not switch to default, delete a branch or hand those artifacts to cleanup. Worker nonzero
   alone need not hold forever if exit, clean tree and exact pushed tips are proved, but never
   rewrite it as a successful implementation.

   For Codex, after this verification and before returning to default, the
   coordinator runs the full `preflight_commands` from the trusted coordinator
   copy of the take-it config, on the verified PR branch with the guard held.
   Read the config before dispatch. Missing commands hold the Codex dispatch.
   Do not take commands from the worker or its PR. Capture the PR head before
   running the commands and require it to match the checked-out commit. After the
   commands exit, verify ownership and the pushed tip again, and re-read the PR
   head. Record `preflight_head` only when the commands and verification passed
   and both local and PR heads still match that exact commit. Put it in the
   authenticated attempt record, bound to the issue, branch, and PR. Keep the
   record across ticks. If any check fails or the record cannot be confirmed,
   withhold the PR from merge and report the specific reason. A head change
   invalidates the record. Run the same coordinator gate for a new head before
   merge, from a clean guarded checkout of that pushed head. Never discard
   preflight artifacts to clear a failed ownership check.
6. After verification, return to the derived default branch and fast-forward only; refuse a
   dirty, ahead/diverged or unpublished default rather than repairing it. **Do not leave a
   serial run branch checked out at release:** a later server-side merge may auto-delete its
   remote ref and make the next acquisition unverifiable. Preserve every run branch locally
   and remotely until its ownership epoch has been released and archived.

   dispatch-ready-tick defers this tick's new/recovered PR's merge to a later tick. For take-it's
   existing reviewed-PR merge path, first finish the worker epoch with the release below, then
   immediately acquire a fresh guard before ANY further local mutation or merge. Acquisition
   contention stops this coordinator; never act using the released token. The fresh epoch has
   no worker runs whose remote evidence GitHub's `delete_branch_on_merge` could erase. Omitting
   `--delete-branch` alone does not disable that server setting. Keep the fresh ownership through
   merge/teardown, then release it too. This changes ownership/cleanup timing, not review or
   merge policy, and grants no additional worker or recovery allowance.
7. At the end of ALL local work, before returning:

   ```bash
   bash "$PLUGIN_ROOT/skills/pr-shepherd/scripts/checkout-guard.sh" release \
     --repo "$CHECKOUT" --token "$TOKEN"
   ```

   This re-proves termination, clean tree and fresh exact pushed tips before releasing ownership.
   Zero-worker normal completion can release. Failure retains the guard and artifacts and is a
   visible hold. After successful release do not mutate this checkout without acquiring again.
   Report actual runner exit, pushed tip and released/retained status, never merely an intended
   dispatch. No automatic reclamation is authorized by elapsed time.

## `review_site` on omp

Under `review_site: agent` a worker sits at `task` depth 1 and `pr-review-orchestrator` at 2, and an agent at the maximum recursion depth (default 2) has no `task` tool, so the orchestrator cannot dispatch the reviewers. On omp, treat a configured `review_site: agent` as unsatisfied, run with `coordinator` for this invocation, and **report the override in §7** (`review_site: agent overridden to coordinator on omp`). Do not edit the config: the override is per run, and a silent change is the failure this report exists to prevent.

## Antigravity CLI (`agy`)

Antigravity CLI provides native isolated workspaces through `invoke_subagent` (`Workspace: "share"`
for an isolated working copy sharing repository storage, or `Workspace: "branch"` for an isolated
clone) and tears them down through `manage_subagents(Action: "kill", ConversationIds: [...])`.

### Confirm isolation (`agy`)

Before the first parallel batch of the invocation (and on every `dispatch-ready-tick` tick about to
dispatch), record the coordinator's baseline values from §2 above (`pwd -P`,
`git rev-parse --show-toplevel`, `git branch --show-current`, `git rev-parse HEAD`,
`git status --porcelain`). Then dispatch **one** read-only `self` probe via `invoke_subagent` with
`TypeName: "self"`, `Workspace: "share"`, `Role: "Isolation Probe"`, at `B-Tier` (Claude Code:
`model: "sonnet"` · omp: `model: "@task"` · agy: `Model: "flash"`), using §2's exact read-only probe prompt.

- **Confirmed:** the probe's `pwd -P` and `git rev-parse --show-toplevel` both differ from the
  coordinator's, and the coordinator's `HEAD`, branch, and `git status --porcelain` remain
  unchanged. Tear down the probe with `manage_subagents(Action: "kill", ConversationIds: [<probe_id>])`,
  and record the outcome in the batch manifest (`{"isolation": {"harness": "agy", "workspace": "share",
  "outcome": "confirmed", "probe": "isolated", "reason": ""}}`).
- **Unconfirmed:** same `pwd -P` or top-level path, missing reply, or mutated coordinator state.
  Tear down the probe if it started, record `outcome: "serial"` or `"stop"`, and follow "Fail closed"
  above — never dispatch parallel workers on a shared tree.

### Parallel dispatch and after-batch check (`agy`)

1. Dispatch each implementation worker via `invoke_subagent` in the same turn with
   `TypeName: "self"`, `Workspace: "share"`, a distinct `Role` (for example `Issue #N Worker`),
   at `B-Tier` (Claude Code: `model: "sonnet"` · omp: `model: "@task"` · agy: `Model: "flash"`). Record each returned `conversationId` as `agent_id` in the
   batch manifest so `send_message` can resume that worker for review fix rounds or nit roll-in.
2. After each batch returns, compare the coordinator's branch, `HEAD`, and `git status --porcelain`
   against the pre-batch baseline. Any drift stops further dispatch.
3. For each worker reporting a pushed branch, verify the branch directly on `origin` with
   `git ls-remote origin <branch>` (per §4 step 2 above) rather than trusting the worker's report.
4. Remove a completed worker's isolated workspace with
   `manage_subagents(Action: "kill", ConversationIds: [<agent_id>])` **only after** its branch is
   verified on `origin` and no further `send_message` resume (review fix round or nit roll-in) is
   needed. Never kill an unpushed worker whose work must be preserved for the operator.

### Supervised serial fallback (`agy`)

When parallel isolation is unconfirmed on `agy`, verify `command -v agy` before claiming (stop with
`serial runner unavailable` if absent). Resolve a concrete model from `agy models` and `--effort`
from `docs/MODEL-TIERS.md`, then run one worker at a time behind `checkout-guard.sh`:

```bash
bash "$PLUGIN_ROOT/skills/pr-shepherd/scripts/checkout-guard.sh" run \
  --repo "$CHECKOUT" --token "$TOKEN" --branch "$BRANCH" -- \
  agy --print --mode accept-edits --model "$AGY_MODEL" \
    -p "Read and execute the complete worker instructions in $WORKER_PROMPT."
```

Pass `--timeout 3600` before `--` in `dispatch-ready-tick`. Apply the same `verify`, default-branch
return, and `release` steps from "Synchronous serial execution" above.

### Plugin agents and review (`agy`)

Load this repository as an Antigravity plugin (a `~/.gemini/config/plugins.json` entry for a checkout, or `agy plugin install <path-or-url>` for a standalone machine; see the README; backed by
`.antigravity-plugin/plugin.json`) so all 10 agents (`pr-review-orchestrator` and the 9
`*-reviewer` agents) load as real files. Symlinking `agents/*.md` into `~/.gemini/config/agents/`
is silently ignored by `agy` 1.5.28.

- `agy` exposes plugin agents under their **bare** names (`pr-review-orchestrator`,
  `code-quality-reviewer`, `security-reviewer`, and so on), not `sassy-dog:<name>`. Pass the bare
  name as `TypeName` in `invoke_subagent`.
- Custom `.md` subagents do not receive `invoke_subagent` by default in `agy` 1.5.28. Under
  `review_site: coordinator` (and `send-it`), `pr-review-orchestrator` returns `review-fanout-plan`
  per its **Parent recovery protocol**, the coordinator fans out concurrently to the touched
  bare-named `*-reviewer` subagents at `B-Tier` (Claude Code: `model: "sonnet"` · omp:
  `model: "@task"` · agy: `Model: "flash"`), and returns
  `review-aggregate-input` to `pr-review-orchestrator` in `aggregate-only` mode.
- Under `review_site: agent`, `self` workers carry `invoke_subagent` and can run that same
  parent-recovery fan-out; if the plugin agents are not loaded, the gate hits the existing
  `review: SKIPPED` / `NO REPORT` hold rather than merging unreviewed.
