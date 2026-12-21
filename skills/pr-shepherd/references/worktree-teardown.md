# Worktree teardown & session reconcile

After a batch of parallel sub-agents merges (or fails), the coordinating session must clean its own trace inline — not defer to a future cleanup pass. End state to assert: `git worktree list` shows only the main checkout (plus any genuinely-open PR's worktree), local default branch == origin, no leftover feature branches, no leftover `worktree-agent-*` isolation branches except ones `--sweep` surfaced as possibly unmerged, which stay for a human to review.

> **Path resolution.** `${CLAUDE_PLUGIN_ROOT}` is substituted into `SKILL.md` at load time only — **not** into this file (reference docs are read raw), and it is **not** an environment variable in the shell. Before running anything below, set `PLUGIN_ROOT` to the plugin root's absolute path: where it comes from depends on the harness. On Claude Code the invoking `SKILL.md`'s command lines carry the root already substituted; on a harness that leaves the plugin-root placeholder unexpanded (omp), use the root that `SKILL.md`'s **Plugin root.** paragraph resolves, which is the `[Skill file: ...]` or `[Skill directory: ...]` path cut at `/skills/<skill-name>`. Do not search for it. Every command below quotes `"$PLUGIN_ROOT/..."`, so an unset value fails loudly with a 127 rather than resolving against `/`.

## The squash-ancestry trap

**`git branch --merged` is useless when the repo squash-merges.** A squash-merged branch's tip is NOT an ancestor of the default branch, so `--merged` reports it UNMERGED — a false negative that makes naive cleanup keep everything forever.

The reliable merged signal is **"upstream deleted (`[gone]`)"**: merges delete the remote branch (via `--delete-branch`, `delete_branch_on_merge`, or the merge queue's own deletion), so a local worktree branch whose upstream was deleted (`%(upstream:track)` = `[gone]`) has been merged (or deliberately closed). `teardown.sh --sweep` keys off this for a branch worktree: a branch with no upstream was never pushed (a live worker), so it is KEPT, as is any worktree with uncommitted or untracked files, a rebase/merge/cherry-pick/revert/bisect in progress, a lock, or an unreadable HEAD, status, git dir or worktree list (#546). A detached worktree has no upstream to weigh, so it is swept only when it passes those same guards and its HEAD is reachable from a ref other than an isolation branch. An explicit path is the only override. Corollary: never disable remote-branch deletion on merge — the whole cleanup signal depends on it.

## The isolation-branch leak

The Agent runtime checks each agent worktree out on a `worktree-agent-<id>` **isolation branch**. The PR merges from the agent's *feature* branch, so the isolation branch never gets an upstream: after a per-merge teardown removes the worktree directory, the leftover branch is neither a `.claude/worktrees/` path to sweep nor `[gone]` — it just lingers, one per merge (a 35-issue drain left 36 of them). Two rules follow:

- **Prevention** — per-merge teardown (`merge-shepherd.sh`'s teardown step, and `teardown.sh`'s explicit mode) deletes the isolation branch at the same time it removes the worktree. Never the PR's own head branch (`--delete-branch` / the `[gone]` sweep owns that); never a branch another live worktree has checked out.
- **Sweep** — `teardown.sh --sweep` classifies isolation-prefix branches no present worktree has checked out (worktree gone, switched away or detached): tip is an ancestor of the default branch OR a PR merged into the default branch contains the tip (squash-merge false-negative safe, same gotcha as feature branches; a PR merged into another base, such as a stacked PR, does not count) → `-D`; neither → surfaced for a human. `--sweep` never removes a worktree by the "no remote" inference ("no upstream" is an isolation branch's normal state, not a merged signal), and its own worktree removals do **not** delete the isolation branch (#557: the evidence vets the worktree's HEAD, not that branch's tip, which may hold the only copy of unmerged commits). That branch is left to this orphan phase in the same call, which skips only a branch a present worktree has checked out. Explicit-path teardown still deletes it with the worktree.

`merge-shepherd.sh`'s teardown also reconciles the **primary checkout** (switch to the default branch, ff-only), but only when that checkout holds the PR's head branch, the default branch or a detached HEAD, and has no git operation under way (#615, #618, #621: a bisect started on `main` is attached, and a detached HEAD is also what a bisect or rebase looks like, so a primary of any of those three shapes holding rebase, merge, cherry-pick, revert or bisect state, including a leftover `sequencer`, or whose git dir cannot be read, is KEPT, not switched and not fast-forwarded). Another session's unrelated branch, a primary mid-operation, an unreadable HEAD or an unreadable PR head ref prints `KEEP primary checkout on <branch>` and is left alone. A switch that git then refuses (a modified file it would overwrite) skips the fast-forward and the closing line and prints `ff reconcile skipped`, so no line names the wrong branch's tip as the default's. `teardown.sh`'s reconcile tail still snaps HEAD back whenever git lets the switch through (Drift A below), but a refused switch skips its straggler loop and its pull, prints the failure line and, under `--reconcile-only`, exits `1` (#621); it has no KEEP rule of its own.

Prefix override: `ISOLATION_BRANCH_PREFIX` env (default `worktree-agent-`), honored by both scripts.

## Batch manifest

Before an explicit removal that would override a worktree lock, follow the
[shared-write protocol](live-agents.md). Hold that path until resolved; a manifest entry or an
unmatched worktree in the inventory does not clear a lock.

As each sub-agent returns, record `{issue, pr, worktreePath, worktreeBranch}`. Teardown consumes the `worktreePath`s to clean up *exactly* this batch instead of guessing. Write it somewhere durable (e.g. `.git/<batch-name>.json`) so a crashed coordinator can re-run `teardown.sh <wt_path...>` with those explicit paths. `--sweep` is not a substitute: it reclaims only worktrees with positive evidence that they are finished, so a crashed batch's worktrees are mostly KEPT by it.

```bash
bash "$PLUGIN_ROOT/skills/pr-shepherd/scripts/teardown.sh" <wt_path_1> <wt_path_2> ...
# no manifest (older sessions): housekeeping only, reclaims just worktrees proven finished
# ([gone] upstream, or detached on a reachable commit; clean, idle, unlocked). Not crash recovery.
bash "$PLUGIN_ROOT/skills/pr-shepherd/scripts/teardown.sh" --sweep
# this batch AND everything else stale, in one call — flags parse anywhere:
bash "$PLUGIN_ROOT/skills/pr-shepherd/scripts/teardown.sh" <wt_path_1> <wt_path_2> --sweep
```

The manifest form and `--sweep` are **not** alternatives: pass both and the named paths are torn down first, then the sweep runs, then the shared prune/reconcile/residual tail — which is what "tear these down, then sweep" should mean in a single invocation. An argument starting with `-` that is neither flag is rejected with a usage error and exit 2 *before* any teardown, never taken for a path (issue #200). `--reconcile-only` is the exception: it skips every worktree/branch phase, so combining it with anything is rejected.

**Checkout guard (exit 7).** Before its first local mutation `teardown.sh` runs `checkout-guard.sh check`. With no guard it proceeds as always. If a serial worker's guard exists and the caller does not hold it, teardown touches nothing, prints the guard path and `ownership`, and exits `7`. The guard's holder passes its token for that call only: `SASSY_DOG_CHECKOUT_TOKEN=<token> bash …/teardown.sh …`, never on argv. Anyone else follows the operator next action in `skills/take-it/references/isolation-confirmation.md`; do not retry in a loop.

For each named path the script force-removes the worktree (`-f -f` overrides a lock or a dirty tree; a lock is treated as a live agent and a lock left behind by a crashed agent needs an explicit path, so only an explicit path may do this, never `--sweep`), deletes the local branch, prunes, clears origin-identical stragglers, and ff-reconciles the default branch. It reports — but **never auto-drops** — stashes (destructive; human's call).

## Session drift: two failure modes after sub-agent merges

`isolation: "worktree"` shares the underlying `.git` with the main session, so sub-agent activity can corrupt the coordinator's state in two distinct ways:

**Drift A — HEAD on a feature branch.** A sub-agent's commit advanced the session HEAD onto its branch. `git pull --ff-only origin main` then fails with `fatal: Not possible to fast-forward` (the feature tip is the unsquashed commit, not an ancestor of the squash-merge).

**Drift B — cwd inside a sub-agent worktree.** The shell cwd silently became a `.claude/worktrees/agent-*` path. `git switch main` fails with `'main' is already used by worktree at '<main repo path>'`. Symptom: `pwd` shows the worktree path, not the project root.

Single ordered recovery that handles both — `cd` back to the main repo root first (Drift B), then run the scripted reconcile:

```bash
cd <main-repo-root>                         # snap cwd back (Drift B)
bash "$PLUGIN_ROOT/skills/pr-shepherd/scripts/teardown.sh" --reconcile-only
```

```bash
git branch -D <feature-branch>
```

The branch delete is its own block and its own Bash call: the script line carries a shell expansion, and a worktree-isolated session refuses a command that names `git` beside one. Type the feature branch literally; a failed delete (branch already gone) is not an error to chase.

`--reconcile-only` is the script's reconcile tail with nothing else: `git switch <default-branch>` (snaps HEAD back, Drift A), `fetch --prune`, clears origin-identical untracked stragglers that would block the ff (see below), then `pull --ff-only` — and exits `1` when the ff still fails, because in this mode the ff *is* the job. The script reads HEAD again after the switch and runs neither the straggler loop nor the pull unless it is the default branch (a refused switch, #621), so by hand the recipe stops at a refused switch too. Equivalent by hand, if the script is unavailable:

```bash
git switch <default-branch>                 # snap HEAD back (Drift A); if refused, STOP: nothing below may run on the wrong branch
git symbolic-ref -q HEAD                    # must print refs/heads/<default-branch>, else stop
git fetch origin <default-branch> --prune   # refresh + drop deleted-remote refs
git pull --ff-only origin <default-branch>  # advance to the squash-merge commit
```

## Straggler files

A sub-agent whose Bash cwd reset between calls may have written untracked files into the *main* checkout — these block the ff-reconcile. `teardown.sh` clears only the safe subset: untracked files that are now TRACKED on origin's default branch AND byte-identical there (nothing is lost by deleting). Anything else it leaves and reports.

## Rules for the sub-agents themselves (prevention beats cleanup)

Bake these into any dispatch prompt for worktree-isolated sub-agents:

- **Never `git stash`.** Worktrees share one `.git`; stash writes the *global* `refs/stash` — one agent's stash is visible to and collides with every other worktree. Commit WIP to the branch or discard explicitly.
- **`cd` into the assigned worktree on every Bash call** (cwd resets between invocations). Verify with `pwd && git rev-parse --show-toplevel && git branch --show-current` before the first edit.
- **Sub-agents never merge or enqueue.** Single-writer: only the coordinator talks to the merge layer.
