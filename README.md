# skills

Sassy Dog AI agent skills marketplace for Claude Code, Antigravity, and other AI coding tools.

The catalog lives in `skills/` as Markdown instructions with bundled scripts. Claude Code consumes it as a plugin via the marketplace below. Other agents can use the same skill directories directly when their runtime supports the workflow. Model choice is harness-neutral: every dispatch site names a tier, bound per harness in [`docs/MODEL-TIERS.md`](docs/MODEL-TIERS.md). The dispatch *mechanics* are still Claude-Code-shaped (the Agent tool, `isolation: "worktree"`, `${CLAUDE_PLUGIN_ROOT}`), so another harness has to supply those.

**[Contributing](CONTRIBUTING.md)** · **[Security](SECURITY.md)** · **[Versioning](docs/VERSIONING.md)** · Licensed [Apache-2.0](LICENSE)

## Codex local catalog

From a stable checkout of this repository, use Python 3.9 or newer:

```bash
python3 scripts/codex-skills.py link --dry-run
python3 scripts/codex-skills.py link
python3 scripts/codex-skills.py verify --cwd /path/to/consuming-repo
```

The linker installs one directory symlink per skill in `~/.agents/skills/`. It
works on machines without Codex, and an existing conflicting entry stops the
install before any links are created. Use `link --destination .agents/skills`
from a consuming repository for a project-local install. Keep the skills
checkout at a stable path so existing links keep working as it updates.

The verifier asks Codex for the enabled skill list for the consumer repository
and checks the source path of each entry. It reports a skip when the Codex CLI
is missing. This checks discovery only. The catalog includes workflows that
depend on Claude-specific hooks, config injection, and worker orchestration.
See [Harness portability](docs/HARNESS-PORTABILITY.md) for those dependencies.
Use the Claude Code marketplace for workflows that rely on its plugin hooks.

Codex CLI 0.174.0 discovered the full catalog from a separate fixture repository
and ran the bundled read-only `repo-health` tech debt scan. A second run
loaded `survey-work`, read the fixture's config, and applied its scan scope
through `repo-health`. A Codex worker started in a separate Git worktree changed
the fixture in that worktree and left the coordinator checkout clean.
`take-it` and `dispatch-ready-tick` still need end-to-end Codex orchestration checks.
Run the installer's local tests with `python3 scripts/test-codex-skills.py`.

### Supervised Codex worker

Use a trusted checkout and worker prompt. With `PLUGIN_ROOT` set to the absolute
path of this skills repository, acquire the checkout guard and run this from the
guarded checkout before claiming an issue:

```bash
bash "$PLUGIN_ROOT/skills/pr-shepherd/scripts/codex-worker.sh" check
```

The check verifies the required Codex CLI flags and an active login. Stop on
failure. Use the locally configured model and confirm that review can run at
the coordinator site, or that review is explicitly skipped by configuration.
A review configuration that requires a nested worker reviewer stops the claim.

The coordinator keeps the guard token and launches one foreground worker at a
time in its own shared checkout. Before reusing the checkout or starting review,
the coordinator verifies that the worker and its descendants exited, the tree is
clean, and the committed branch tip matches the freshly read remote tip.
Find the worker's scoped check results in the PR's Verification section. The
coordinator runs the configured full preflight on the verified PR head and
records the passing head SHA as `preflight_head` in the authenticated attempt
record on the issue. A change to the PR head invalidates that pass. The
coordinator must run full preflight again and record a pass for the new head
before merge.

After a timeout, interruption, or failed verification, a retained guard is an
ownership hold. Use `checkout-guard.sh status` to inspect its path, owner, and
phase. Preserve the branch and artifacts and follow the operator runbook in the
[shared isolation contract](skills/take-it/references/isolation-confirmation.md#checkout-ownership).

After the quota resets, the original coordinator may resume a Codex worker
interrupted by quota once, using the original checkout guard and token and the
existing authenticated recovery reservation. Confirm the quota failure and
verify that the worker and its descendants exited before resuming. Keep the
assigned branch checked out and preserve local edits so the worker can inspect
them and rerun its sandbox-compatible checks. Follow the
[quota recovery instructions](skills/take-it/references/isolation-confirmation.md#synchronous-serial-execution)
in the shared isolation contract.

The live canary in [issue #737](https://github.com/Sassy-Dog/skills/issues/737)
exercises a GitHub claim and supervised worker PR creation. Automated issue
selection, parallel dispatch, review, and merge still need end-to-end Codex
verification.

## Oh My Pi local catalog

OMP can use the same linked catalog. After linking with the command above,
check the source OMP selects for each skill:

```bash
python3 scripts/codex-skills.py verify --harness omp --cwd /path/to/consuming-repo
```

Verification skips when OMP is absent. If OMP selects an installed marketplace
copy or an imported Claude cache ahead of the linked checkout, the verifier
reports the selected path. This check is for the linked checkout.

To install the published catalog through OMP's marketplace:

```bash
omp plugin marketplace add Sassy-Dog/skills
omp plugin install sassy-dog@skills
omp skill list
```

OMP 19.0.0 discovered the full catalog through both routes. A local
`survey-work` run read the consumer repo config and applied its scan scope
through the bundled `repo-health` script. See [Harness portability](docs/HARNESS-PORTABILITY.md)
for worker isolation and workflow support.

## Shared catalog across harnesses

Use the same linked checkout for Codex, OMP, Copilot CLI, OpenCode,
Antigravity, Pi, OpenClaw, and Hermes Agent. Claude Code uses the marketplace below. To check every available local
harness from a consuming repository, run:

```bash
python3 scripts/codex-skills.py verify --harness all --cwd /path/to/consuming-repo
```

Checking Hermes, which `--harness all` does whenever `hermes` is on `PATH`, runs Hermes's home maintenance
against your real Hermes profile and can fetch its plugin catalog over HTTPS; naming a different
`--harness` avoids that.

Run one check with `--harness codex`, `omp`, `copilot`, `opencode`, `agy`, `pi`,
`openclaw`, `hermes`, or `claude`. Missing CLIs are skipped independently. The Claude Code check
validates the marketplace checkout and its namespaced catalog. Antigravity's
ACP discovery reports command names. Run `/skills` in `agy` to inspect the
selected file paths when skills share a name.

### Antigravity app and CLI

For **full support** (all 24 skills, all 10 PR-review agents (`pr-review-orchestrator` and the 9
`*-reviewer` agents), and the `PreToolUse` secret guard (`hooks.json`)), load this repository as an
Antigravity plugin (backed by `.antigravity-plugin/plugin.json`). Antigravity discovers plugin
agents as real files under their **bare** names (`pr-review-orchestrator`, `security-reviewer`,
etc.) and ignores symlinked `.md` files under `agents/`. There are two ways to load it, and which
one is right depends on whether the machine also uses the shared catalog above.

The observations below were made by the maintainer with `agy` 1.5.32 ([#770](https://github.com/Sassy-Dog/skills/issues/770)).

**Machine that also runs Codex, OMP, Copilot CLI, OpenCode or another harness (preferred).**
Register the local checkout in `~/.gemini/config/plugins.json` instead of installing a copy:

```json
{
  "entries": [
    {
      "path": "<directory that contains your checkout>",
      "include_only": ["<your checkout's directory name>"]
    }
  ]
}
```

Here `path` is the directory that *contains* the checkout, and `include_only` lists the checkout's
own directory name (`skills` for a default `git clone` of this repository, which is a different
thing from the repository's `skills/` folder). Antigravity de-duplicates by resolved file path. `~/.agents/skills/<name>` (from `link` above) and
the registered checkout resolve to the same `skills/<name>/SKILL.md`, so each skill appears once.
Plugin agents and `hooks.json` still load, and a `git pull` in the checkout updates every harness
at once.

**Standalone `agy` machine with no `~/.agents/skills/` catalog.** `agy plugin install` copies a
snapshot of the checkout into `~/.gemini/config/plugins/sassy-dog/`, which you refresh by
installing again:

```bash
agy plugin validate /path/to/skills
agy plugin install /path/to/skills
agy plugin list
```

**Do not combine `agy plugin install` with a linked catalog.** `agy` discovers
`~/.agents/skills/` globally and `~/.gemini/config/skills/` as well, so a copied plugin plus either
catalog exposes every skill twice: bare as `/<name>` and namespaced as `/sassy-dog:<name>`. The
copy resolves to different files than the links, so nothing de-duplicates them. `link` prints a
warning when it writes to either directory and the copy exists.

**Migrating from the earlier `link --destination ~/.gemini/config/skills` setup.** Remove its
symlinks, then use the `plugins.json` entry above (or `agy plugin install` on a standalone
machine). `unlink` removes only symlinks that resolve into this checkout's `skills/` directory and
leaves real directories, regular files and any other symlink; try `--dry-run` first:

```bash
python3 scripts/codex-skills.py unlink --destination ~/.gemini/config/skills --dry-run
python3 scripts/codex-skills.py unlink --destination ~/.gemini/config/skills
# if you also installed the copy, remove ~/.gemini/config/plugins/sassy-dog (see `agy plugin list`)
```

For skills-only discovery without bundled agents or hooks, you can still link `skills/` into the
shared personal directory and verify ACP command discovery:

```bash
python3 scripts/codex-skills.py link
python3 scripts/codex-skills.py verify --harness agy --cwd /path/to/consuming-repo
```

The verifier uses Antigravity CLI (`agy`), which replaces the previous Gemini
CLI check. See [Harness portability](docs/HARNESS-PORTABILITY.md#antigravity-cli-agy-spike-results-747)
for `agy` isolation confirmation (`Workspace: "share"`), bare-name review fan-out, model tier
bindings (`docs/MODEL-TIERS.md`), and recommended `~/.gemini/antigravity-cli/settings.json`
sandbox permissions.

### Pi

Pi (`pi`, the `@earendil-works/pi-coding-agent` CLI) discovers `~/.agents/skills/` and
`.agents/skills/` on its own, so the linked catalog above is all it needs:

```bash
python3 scripts/codex-skills.py verify --harness pi --cwd /path/to/consuming-repo
```

The verifier starts `pi --mode rpc --no-session --no-extensions`, asks for `get_commands` (no login
and no model call) and checks each skill's reported path. Pi needs `node` on `PATH`. Pi 1.9.0 has no
subagent tool, does not load `agents/*.md` and does not run either `hooks.json`, so it runs the
skills but not the review fan-out or the secret guard. Only attended `take-it` uses Pi's supervised
serial binding, and it stops before claiming with `review unavailable on Pi` unless `review_agent: skip`
is configured. `dispatch-ready-tick` stops before claiming with `unattended serial unverified on Pi` (while `work-ready` maps Pi to Tier 3 `drain-loop.sh`).
Use the Pi binding only for a trusted checkout and worker prompt: the worker runs unsandboxed `bash` with
your full environment and no secret guard, against text taken from the issue.
`send-it` records `review: SKIPPED` and can merge unreviewed. See
[Harness portability](docs/HARNESS-PORTABILITY.md#pi-pi-spike-results-748)
for the reasoning and what was and was not verified, and [model tiers](docs/MODEL-TIERS.md#configured-model-harnesses)
for how it picks a model.

### OpenClaw

OpenClaw (`openclaw`) discovers `~/.agents/skills/` and `<workspace>/.agents/skills/` on its own, so
the linked catalog above is all it needs, **provided it runs on its default state directory**: a
`--profile`, `--dev` or `OPENCLAW_STATE_DIR` run skips `~/.agents/skills`, and then the catalog has to
sit in the workspace's `.agents/skills` or `skills.load.extraDirs`.

```bash
python3 scripts/codex-skills.py verify --harness openclaw --cwd /path/to/consuming-repo
```

The verifier runs `openclaw skills list --json`, then `openclaw skills info <name> --json` for each
catalog skill to read its path (no login and no model call; about 25 seconds). Do not use
`openclaw plugins install` for this repository: it loads a copy of the skills, not your checkout, and
`hooks.json` is not run. OpenClaw does not load `agents/*.md` or either `hooks.json`, so it runs the
skills but not the review fan-out or the secret guard. Only attended `take-it` uses OpenClaw's
supervised serial binding (`openclaw agent exec`), and it stops before claiming with
`review unavailable on OpenClaw` unless `review_agent: skip` is configured. `dispatch-ready-tick` stops
before claiming with `unattended serial unverified on OpenClaw` (while `work-ready` maps OpenClaw to Tier 3 `drain-loop.sh`). `send-it` records `review: SKIPPED`
and can merge unreviewed. Use the OpenClaw binding only for a trusted checkout and worker prompt: the
worker runs with your OpenClaw credentials, the default tool profile, no secret guard and an unobserved
approval posture, against text taken from the issue, and nothing stops it launching sub-agents. No model call was made in testing, so the worker run itself is
unverified. See [Harness portability](docs/HARNESS-PORTABILITY.md#openclaw-openclaw-spike-results-749)
for the reasoning and what was and was not verified, and [model tiers](docs/MODEL-TIERS.md#configured-model-harnesses)
for how it picks a model.

### Hermes Agent

Hermes Agent (`hermes`) does **not** read `~/.agents/skills`. Point it at the linked catalog with one
line in its own `~/.hermes/config.yaml`, which nothing in this repository writes:

```yaml
skills:
  external_dirs:
    - ~/.agents/skills
```

(`hermes config set skills.external_dirs '["~/.agents/skills"]'` writes the same list.) Do not rely on a
repository's own `.agents/skills`: Hermes loads that only after `hermes skills trust` for that
repository, a per-repository step only you can take. Check the result with:

```bash
python3 scripts/codex-skills.py verify --harness hermes --cwd /path/to/consuming-repo
```

The verifier parses `hermes skills list` (it has no `--json` and prints no paths), so it confirms
every catalog skill is listed as enabled from a `local`, `external`, `project` or `create_dir` source, but it cannot tell your
linked checkout from a stale copy of the same name. It needs no login and makes no model call, but
`hermes skills list` is not read-only: it runs Hermes's home maintenance, which can create state
and fetch Hermes's plugin catalog over HTTPS. Hermes does not load `agents/*.md` or either
`hooks.json`, so it runs the skills but not the review fan-out or the secret guard. Only attended
`take-it` uses Hermes's supervised serial binding (`hermes chat --oneshot`), and it stops before
claiming with `review unavailable on Hermes` unless `review_agent: skip` is configured.
`dispatch-ready-tick` stops before claiming with `unattended serial unverified on Hermes` (while `work-ready` maps Hermes to Tier 3 `drain-loop.sh`). `send-it`
records `review: SKIPPED` and can merge unreviewed. Use the Hermes binding only for a trusted checkout
and worker prompt: the worker runs with your Hermes profile (its credentials, memory, plugins, MCP
servers and shell hooks), the default toolsets on the terminal backend you configured (the default,
`local`, is not a sandbox), no secret guard and an unobserved approval posture, against text taken from
the issue, and nothing stops it launching sub-agents. No model call was made in testing, so the worker
run itself is unverified. See
[Harness portability](docs/HARNESS-PORTABILITY.md#hermes-agent-hermes-spike-results-750) for the
reasoning and what was and was not verified, and
[model tiers](docs/MODEL-TIERS.md#configured-model-harnesses) for how it picks a model.

### Export for a hosted Copilot workspace

Hosted workspaces need actual files in their checkout. From the skills repo,
export a pinned revision into a consuming repository with no existing
`.agents/` directory:

```bash
python3 scripts/codex-skills.py export --revision FULL_SOURCE_COMMIT_SHA \
  --destination /path/to/consuming-repo/.agents
```

Review and commit the generated directory in the consuming repository. The
export includes the skills, references, bundled and shared scripts, reviewer
definitions, license, and source revision. Keep the tree together so paths
relative to the exported catalog root still resolve. If the repository already
has an `.agents/` directory, export to a staging directory and review the paths
before integrating the files. The exporter refuses an existing destination.

### Compatibility checks

Catalog discovery was verified with Copilot CLI 1.0.114, OpenCode 1.19.6,
Antigravity CLI 1.5.26, Pi 1.9.0, OpenClaw 2026.9.6, and Hermes Agent 1.0.4 (all 23 skills, from a temporary link catalog).
Copilot CLI discovered the pinned export and ran its bundled read-only scan. OpenCode loaded a skill and read its bundled script. Claude
Code 2.1.339 exposed the full namespaced marketplace catalog in a session and
read the same bundled script.

An authenticated Antigravity CLI session invoked a skill and read its bundled
script from the shared personal directory. Hosted Copilot execution requires
a consuming repository with the committed export. These
checks do not certify live dispatch, merge, or reviewer orchestration.

## Plugins

| Plugin | Skills | Description |
|--------|--------|-------------|
| `sassy-dog` | `survey-work` | Prioritized work plate — customer pain, backlog, tech debt, security exposure, dev experience, synthesized next bets (formerly `plate-it`) |
| `sassy-dog` | `groom-backlog` | Backlog grooming — refine issues until dispatchable, then promote to Ready (formerly `groom-it`, originally `fill-it`) |
| `sassy-dog` | `take-it` | Parallel issue-shipping — "take #341, #432", one worktree sub-agent per issue |
| `sassy-dog` | `dispatch-ready-tick` | Single-tick Ready dispatcher — one idempotent tick of the drain state machine (`context: looped` or `manual`) + `loop-stop-signal.sh` (split from `dispatch-ready`, formerly `drain-it`) |
| `sassy-dog` | `work-ready` | Cross-harness continuous backlog drain driver — detects harness and drives `dispatch-ready-tick` across Tier 1 (Claude Code `ScheduleWakeup`/`CronCreate`, `agy` `schedule` + `manage_task`), Tier 2 (`omp` `/loop --until`), and Tier 3 (`drain-loop.sh` for Codex, Pi, OpenClaw, Hermes, or fresh-context drains) |
| `sassy-dog` | `send-it` | Single-PR end-to-end — worktree audit, freshness gates, pre-flight, doc reconciliation, PR body, watch, merge |
| `sassy-dog` | `tidy-repo` | Post-shipping git reconciliation — stale branches, worktrees, stashes, untracked noise (formerly `clean-it`) |
| `sassy-dog` | `github-secrets` | GitHub Actions secrets & variables — scope hierarchy, CLI usage, common mistakes |
| `sassy-dog` | `testflight` | TestFlight / App Store Connect API — builds, testers, feedback |
| `sassy-dog` | `assess-it` | Multi-agent repository audit → deduped, PR-sized GitHub Issues under a tracking Epic |
| `sassy-dog` | `recap` | Session wrap-up report — work completed, what surfaced, issues to file, immediate next steps |
| `sassy-dog` | `setup-repo` | Orchestrator: owns the broad "set up this repo" intent — runs `setup-config` → `setup-hooks` → `setup-deps` strictly in sequence behind one combined plan gate, and reports what ran, what was skipped, and why |
| `sassy-dog` | `setup-config` | Generator/refresher: writes and re-syncs a repo's `.claude/sassy-dog/*.md` workflow-skill config plus its `.claude/settings.json` plugin declaration and, on opt-in, the omp isolation keys in `.omp/config.yml` (plus one `.git/info/exclude` line under tracking `local`) |
| `sassy-dog` | `setup-hooks` | Generator/refresher: renders a repo's Claude Code hooks (`.claude/hooks/sassydog-*.sh` + `.claude/settings.json` wiring, or `settings.local.json` in a public repo) — a stack-specific format-on-edit/lint dispatcher from detection, plus an always-on stray-artifact guard that keeps throwaway binaries out of the repo root; re-runnable as the stack evolves |
| `sassy-dog` | `setup-deps` | Generator/refresher: renders a repo's `.github/dependabot.yml` (grouped, per detected ecosystem) plus its dependency automation workflows — auto-merge, `bun.lock` sync, pod lockfile sync, the monthly `deps-cadence` lockfile refresh, and (opt-in) a codegen workflow that regenerates committed generated code on the refresh PR — from stack detection; re-runnable as the stack evolves |
| `sassy-dog` | `github-issues` | Issue/board reads, stale-issue detection, idempotent dedupe-then-file issue creation |
| `sassy-dog` | `sentry-triage` | Gate-and-escalate Sentry triage; qualifying hits escalate via `github-issues` |
| `sassy-dog` | `pr-shepherd` | PR lifecycle mechanics — check polling, merge queue vs direct merge, coupled-PR serialization, worktree teardown |
| `sassy-dog` | `repo-cleanup` | Post-shipping git reconciliation mechanics — `[gone]`/squash-merged branch sweep, stale-worktree teardown, stash triage, untracked-noise sweep (the engine behind a repo's `tidy-repo`) |
| `sassy-dog` | `repo-health` | Scripted signal scans — TODO/FIXME markers, skipped tests, CI duration/flake, mobile release lag, code/secret scanning |
| `sassy-dog` | `whats-on-fire` | Org-wide portfolio sweep — Sentry issues + crons, stalled PRs, red default branches, Dependabot exposure, code/secret scanning, and blind spots (products with no monitoring/alerting/scanning); ranks across products and routes each to the owning repo's `survey-work` |
| `sassy-dog` | `whats-behind` | Portfolio currency audit — peer-relative version drift across pinned Actions, toolchains, runner labels, and Dependabot coverage; reports which repos lag and whether the cause is a missing automation config |
| `sassy-dog` | `work-recommendations` | Work a survey-work plate in order — resolve each recommendation to an issue (filing the issue-less ones behind one preview), then ship them through `take-it` in plate order |
| `sassy-dog` | `work-fire-watch` | Work this repo's items from the latest `daily-fire-watch` Slack post — exact-name routing, report order preserved, delegates the loop to `work-recommendations` |

### Workflow skills + capability skills

The six workflow skills — `survey-work` (prioritized work plate), `groom-backlog` (backlog grooming to
Ready), `take-it` (parallel issue-shipping: "take #341, #432"), `dispatch-ready-tick` (single-tick
Ready dispatcher, driven in a loop by `work-ready`), `send-it` (single-PR end-to-end), and
`tidy-repo` (post-shipping git reconciliation) — each have **one** generic implementation,
shipped in the plugin. There is no per-repo copy.

Per-repo behavior lives in that repo's `.claude/sassy-dog/<skill>.md`: YAML frontmatter for facts
and toggles, `##` sections for freeform prose that survives refreshes. Each skill inlines its config
at load time, and treats a missing config as a first-class `NO_CONFIG` state — degrading to a
conservative mode rather than erroring. `take-it` and `dispatch-ready-tick` are the two workflow
exceptions that stop instead, because both act unattended and outward-facing (`work-ready` and the
two `take-it` dispatch front-ends below stop with them, reading shared `dispatch-ready.md` and
`take-it.md` configs).

Facts that can be derived are never configured: repo slug, default branch, and
`delete_branch_on_merge` all come from `gh repo view` at runtime, so they cannot drift.

Two dispatch front-ends sit on top of the six workflow skills and carry **no config template of their own**:
`work-recommendations` turns a `survey-work` plate's ordered recommendations into one `take-it`
batch (filing the issue-less items first, preview-then-confirm), and `work-fire-watch` reads the
latest `daily-fire-watch` post from Slack, keeps the lines routed to the current repo by exact
name, and hands them to `work-recommendations` — one implementation of the loop. Both read the
repo's existing `take-it.md` only, and stop on `NO_CONFIG`.

[Stacked PRs](https://docs.github.com/en/pull-requests/get-started/about-stacked-prs) are supported
and **opt-in per repo** via a `stacked_prs:` config block, absent by default. Handling an existing
stack safely is not opt-in: `pr-shepherd` always probes before merging, because a middle layer
reports green + `MERGEABLE` + `CLEAN` exactly like an ordinary PR and merging on that reading lands
it out of order. Whether a repo is enabled for the preview, whether a PR is a layer, and whether a
layer is safe to merge now are all derived at runtime by `pr-shepherd`'s `stack-probe.sh` — the
config carries only the policy.

Workflow skills stay thin by delegating shared mechanics to the capability skills
(`github-issues`, `sentry-triage`, `pr-shepherd`, `repo-cleanup`, `repo-health`, `testflight`).
`repo-cleanup` remains distinct from `tidy-repo`: the former is the mechanics engine, the latter the
user-facing flow.

`setup-hooks` is the same pattern one layer down: it detects the repo's stack (ruff,
prettier, markdownlint, shellcheck, dart, rustfmt, gofmt, dotnet format — keyed on repo config, not
installed binaries) and renders a PostToolUse dispatcher into `.claude/hooks/`, wired into
`.claude/settings.json` (`.claude/settings.local.json` by default in a public repo). Formatters fix silently; unfixable lint findings exit 2 so they feed
straight back for an immediate fix. Alongside it, a stack-agnostic **stray-artifact guard** is
always rendered: it keeps screenshots and other throwaway binaries out of the repo root, pointing
them at a gitignored `tmp/` that `tidy-repo` already sweeps. It reports, never relocates. Re-runs reconcile only entries the generator owns (command path
references `sassydog-`), never hand-written hooks. The generated script itself carries a
`generated-by:` producer marker, and because that marker is committed in every consumer repo the
ownership matcher accepts every producer name this generator has ever emitted, in either marker
namespace, and normalises to the current form on write — a matcher narrowed to the current name
would treat every pre-rename consumer script as hand-written and silently skip it.

`setup-deps` is the third generator in that family, aimed at dependency automation: it detects the
repo's ecosystems from tracked files, renders `.github/dependabot.yml` grouped per ecosystem, and
adds the workflows that keep Dependabot's PRs mergeable — auto-merge behind a real required check,
plus `bun.lock` / `Podfile.lock` sync where Dependabot cannot rewrite the lockfile itself, and a
monthly `deps-cadence` workflow that refreshes each lockfile within its declared ranges and reports
stale exact pins (bun, npm, pub and cargo) and bare `ignore:` holds that have fallen behind latest; a repo that commits generated code can opt in to a
`deps-cadence-codegen` workflow that regenerates it on that PR and holds a non-trivial change for
human review (a re-sync that finds that owned workflow unmanaged reports it and writes nothing until you refresh, remove or keep it). Its
`generated-by:` marker is committed inside every consumer repo's `.github/`, so the same ownership
rule applies: the matcher accepts every producer name this generator has ever emitted, in either
marker namespace, normalising to the current form on write, while a file with no marker at all is
reported as hand-written and never overwritten. The one exception is an `npm` lane on a text
`bun.lock`, which Dependabot refuses outright: `convert-npm-lanes.sh` rewrites exactly those lanes as
`bun`, in an owned or hand-written file alike, the latter only as a change the user approves.

`setup-repo` sits above all three as the umbrella entry point, and owns the broad *"set up this
repo"* intent so nobody reaches for one generator and silently gets a third of a setup. It holds no
generation logic — it picks which generators apply, prints one combined plan of every file they
would touch, runs them **strictly in sequence** (`setup-config` → `setup-hooks` → `setup-deps`), and
reports what ran and what was skipped. The order is load-bearing rather than cosmetic: the first two
both write `.claude/` settings (the marketplace/plugin declaration and the `PostToolUse` entry; in a public repo the default is to keep them local, with `setup-hooks` targeting `settings.local.json`, and the user may choose to commit them instead; `setup-config`'s "Tracking choice in the plan" owns that choice),
each merging surgically into its own keys, so sequential runs compose while a concurrent or
last-write-wins run drops one of the two with no error anywhere.

### Harness support

Which skills are expected to run outside Claude Code. Statuses are `expected`, `untested` or
`not supported`. **`untested` is the default**: installation, narrow runtime probes and offline
scratch workflows are not certification of a complete live-GitHub shipping flow. Claude Code
remains the shipping target. The rows cited are the mechanism
numbers in the inventory of [`docs/HARNESS-PORTABILITY.md`](docs/HARNESS-PORTABILITY.md), and each
skill's rows are the ones whose reproducing command matches files under that skill, except row 14 (`mcp__` literals), which the inventory says is not a dependency and which this matrix omits. The omp spike
([#424](https://github.com/Sassy-Dog/skills/issues/424)) reported: row 5 (`${CLAUDE_PLUGIN_ROOT}`)
has a path-resolvable equivalent, and row 6 (`` !`...` `` config injection) has no load-time equivalent:
the `` !`...` `` line reaches the model unexecuted. The model-backed checks of
[#440](https://github.com/Sassy-Dog/skills/issues/440) then ran toy probe skills on omp 18.6.0, with this repo's own
`CLAUDE.md` in the model's context per omp's source (it walks up past a nested repository's root), one run each with one model: the agent
ran the literal `${CLAUDE_PLUGIN_ROOT}` token first, failed, and recovered by searching, and an agent told to
read the repo config by absolute path did so and used its value. Neither result is evidence about a consumer repo.
[#425](https://github.com/Sassy-Dog/skills/issues/425) then repeated both out of tree on shipped skills with no context file loaded, again one model, ten runs: with
`github-issues` unchanged the agent searched for the script, and with a root-resolution paragraph that also forbids searching it used the right root and did not search in 2 of 2 runs, and a wording without that clause searched in its one run; the unchanged `send-it`
was handled correctly in three runs even though its `` !`...` `` line arrives unexecuted, because the agent ran or read the config itself. The designs for both rows are in
[`docs/HARNESS-PORTABILITY.md`](docs/HARNESS-PORTABILITY.md). Row 5's paragraph has since shipped
([#454](https://github.com/Sassy-Dog/skills/issues/454)): every `SKILL.md` that carries `${CLAUDE_PLUGIN_ROOT}` now carries one token-free paragraph before the first fenced command that uses it,
which tells an agent whose harness leaves the placeholder unexpanded to take the plugin root from the skill's own path line and not to search. On omp it was run out of tree, five runs with one model: on `github-issues` the first command used the right
root with no search in 3 of 3 runs, and a reference-doc command did too in 2 of 2, but not through
the `PLUGIN_ROOT` preamble (see [A‴ in the doc](docs/HARNESS-PORTABILITY.md#token-free-paragraph-at-the-shipping-placement-454)).
It is inert in Claude Code, which was checked once. Row 6 has shipped too
([#455](https://github.com/Sassy-Dog/skills/issues/455)): `send-it`, `survey-work`, `groom-backlog`
and `tidy-repo` explicitly read unexpanded config context. The five `NO_CONFIG` stoppers do not
carry that paragraph: unchanged `take-it` and `dispatch-ready` read config correctly in 12 omp
runs, while `work-ready` (sharing `dispatch-ready.md`) and the two `take-it` front-ends were
included by inference, not exercised. Those
config-only probes did not change support status; they stopped before workflow execution.

The dispatch family's parallel/review/merge flow is not certified on omp: it concentrates
Agent-tool fan-out (row 1), worktree isolation (row 3) and skill delegation (row 4).
Parallel dispatch still requires `task.isolation.enabled: true`,
`task.isolation.apply: false` and `task.isolation.merge: patch`, verified by settings reads,
an isolated probe and an after-batch check. The plugin does not write operator profiles; `setup-config` can offer the three settings in the repo's own `.omp/config.yml`, and it says for every other harness why nothing is configured
([per-harness table](skills/setup-config/references/isolation-settings.md#the-per-harness-table)). A configured setting is not runtime-confirmed.

**Disabled isolation no longer means a stalled Ready queue.** `dispatch-ready-tick` can run one
eligible independent issue synchronously per tick, including an eligible recovery before its
capacity stop. It reuses take-it's serial contract and a durable checkout guard acquired
**before reconciliation**. Actual worker exit and an independently verified pushed tip are
required before checkout reuse. Dirty/unpushed work, active writers and unresolved ownership
remain visible safety holds; timeout never expires ownership. A guard left by a coordinator that
died holding it stops the loop through DRAIN STALLED rather than ticking forever, and only the
operator clears it, with `checkout-guard.sh abandon`, which still requires proven worker exit,
a clean tree and pushed tips; after investigating a timed-out or interrupted run, its
`--investigated` form replaces only the durable exit record, never the live-process, clean-tree
or pushed-tip checks. The guard (shipped in `pr-shepherd`) needs Python 3 alongside Bash (3.2 or newer, see [Shell portability](docs/HARNESS-PORTABILITY.md#shell-portability-shipped-scripts-run-on-bash-32-the-gates-need-bash-4)), Git and POSIX `ps`; `pr-shepherd`'s
`teardown.sh` and `merge-shepherd.sh`'s post-merge teardown, and `repo-cleanup`, refuse to mutate the local
checkout under a guard they hold no token for.
This is cooperative exclusion, not a sandbox. See [runtime evidence and limits](docs/HARNESS-PORTABILITY.md#safe-serial-runtime-checks-484).
The matrix leaves the full workflow untested rather than treating a serial smoke as proof of
parallel dispatch, live review or merge behavior.

**Cross-harness drain loops (`work-ready` + `dispatch-ready-tick`).** `work-ready` detects the
active harness (`isolation-confirmation.md` §0) and drives `dispatch-ready-tick` (`context: looped`)
through one of three tiers:

- **Tier 1 (in-session wakeup / timer):** Claude Code (`ScheduleWakeup` / `CronCreate` / `CronDelete`) and Antigravity CLI (`agy`: `schedule` with `DurationSeconds=300`, `TimerCondition="any"` + `manage_task`, standalone or under `/goal`).
- **Tier 2 (`omp` `/loop --until`):** `omp`'s `/loop` re-submits after every yield, so every `dispatch-ready-tick` records a confirmed terminal state in an untracked marker under the checkout's git dir (`skills/dispatch-ready-tick/scripts/loop-stop-signal.sh`), and `omp` stops when its `--until` condition reads it: `/loop --until 'bash "<skill dir>/scripts/loop-stop-signal.sh" check --pace 20' /skill:dispatch-ready-tick`. Ask `/skill:work-ready loop command` for the line with the real path; `--pace 20` keeps `check` inside `omp`'s 30 s condition deadline.
- **Tier 3 (external CLI runner):** `skills/work-ready/scripts/drain-loop.sh` drives one fresh headless `dispatch-ready-tick` per iteration for Codex, Pi, OpenClaw, Hermes (or optional fresh-context drains on Claude Code, `omp`, or `agy`), polling `loop-stop-signal.sh check` until terminal exit 0 (Pi, OpenClaw, and Hermes remain gated inside `dispatch-ready-tick` §5 by `unattended serial unverified` until their coordinator tool deadlines are runtime-verified). Per-harness rows are in [row 11](docs/HARNESS-PORTABILITY.md#11-loop).

| Skill | Family | Claude Code | omp | Inventory rows |
|-------|--------|-------------|-----|----------------|
| `take-it` | Dispatch | expected | not supported | 1, 3, 4, 5, 6, 7, 13 |
| `dispatch-ready-tick` | Dispatch | expected | untested | 1, 3, 4, 5, 6, 7, 11 |
| `work-ready` | Dispatch | expected | untested | 4, 5, 6, 7, 11 |
| `send-it` | Dispatch | expected | not supported | 1, 4, 5, 6, 7, 13 |
| `assess-it` | Dispatch | expected | not supported | 1, 2, 5 |
| `work-recommendations` | Dispatch | expected | not supported | 4, 5, 6, 7, 13 |
| `work-fire-watch` | Dispatch | expected | not supported | 4, 6, 7, 13 |
| `survey-work` | Config-driven workflow | expected | untested | 4, 5, 6, 7 |
| `groom-backlog` | Config-driven workflow | expected | untested | 4, 5, 6, 7 |
| `tidy-repo` | Config-driven workflow | expected | untested | 4, 6, 7, 13 |
| `whats-on-fire` | Config-driven workflow | expected | untested | 1, 4, 5, 7 |
| `setup-repo` | Generator | expected | untested | 4, 7, 8, 9 |
| `setup-config` | Generator | expected | untested | 5, 6, 7, 8, 9, 10, 13 |
| `setup-hooks` | Generator | expected | untested | 5, 9 |
| `setup-deps` | Generator | expected | untested | 5 |
| `github-issues` | Capability | expected | untested | 5, 7, 11 |
| `pr-shepherd` | Capability | expected | untested | 3, 5, 15 |
| `repo-cleanup` | Capability | expected | untested | 3, 5, 15 |
| `repo-health` | Capability | expected | untested | 5, 8, 9, 13, 15 |
| `whats-behind` | Capability | expected | untested | 5 |
| `sentry-triage` | Capability | expected | untested | none |
| `testflight` | Capability | expected | untested | none |
| `github-secrets` | Capability | expected | untested | 16 |
| `recap` | Session report | expected | untested | none |

Notes on reading it:

- The plugin-wide `hooks/` guard (the [Bash guard hook](#bash-guard-hook)) is not a skill and has no row here: Layer 1 (`PreToolUse`) enforces on **Claude Code** (`hooks/hooks.json`, needing `${CLAUDE_PLUGIN_ROOT}` expansion and `python3`) and **Antigravity (`agy`)** (root `hooks.json` -> `hooks/agy-secret-guard.{sh,py}`, loaded as an Antigravity plugin, by `plugins.json` registration or `agy plugin install`), while Layer 2 (`SessionStart` `CLAUDE_ENV_FILE` PATH shim) enforces on Claude Code unless another harness puts `hooks/shim` first on its shell `PATH`. On `omp` or any harness that loads neither hook file it silently does nothing; there is no equivalent to rely on.
- `none` means no inventory mechanism matched under that skill's directory (row 14 excluded: not a dependency per the inventory), which is not evidence
  it runs on omp. The skill may still use a Claude Code tool that no row covers.
- `whats-on-fire` hits row 1 only through its cloud-routine fallback, and `pr-shepherd` and
  `repo-cleanup` hit row 3 only to describe worktree teardown. Both are weaker dependencies than
  the same row in the dispatch family, but neither has been verified on omp.
- `setup-config` and `setup-hooks` write Claude Code files (`.claude/settings.json`,
  `.claude/hooks/`), so what they generate is Claude-Code-shaped even where the skill itself runs.
- The row sets above were derived with the reproducing commands in the inventory scoped to
  `skills/<name>`. Nothing gates them, so re-run the commands rather than trusting this table when
  the tree moves.

### Bash guard hook

The plugin ships `hooks/hooks.json` (auto-discovered by Claude Code, nothing to configure): a `PreToolUse` hook on `Bash` that runs `hooks/bash-secret-guard.sh`, and a `SessionStart` hook that runs `hooks/session-path.sh`. For Antigravity (`agy`), the plugin also ships root `hooks.json`, whose `PreToolUse` hook on `run_command` runs `hooks/agy-secret-guard.sh` -> `hooks/agy-secret-guard.py` (sharing `hooks/bash-secret-guard.py`'s classifier directly; Layer 2's `SessionStart` PATH shim stays Claude Code–only unless another harness adds `hooks/shim` to `PATH`, see [Harness support](#harness-support)). Both need `python3` (stdlib only). The guard exists because a hook cannot see a command's output, so a secret leak has to be stopped by a rule that blocks only commands that could print a secret value to the transcript. The first rule has two layers, and the text layer reads only what the text SPELLS:

**Layer 2, the argv wrapper (#670).** A text matcher cannot know what a shell expansion, glob, brace or variable will become, and every attempt to guess lost to a new spelling. So `hooks/shim/doppler` (entry point; `hooks/doppler-wrapper.py` is the classifier) runs the same allow list on **argv, after the shell has parsed**, and execs the real CLI only when it passes. The `SessionStart` hook puts `hooks/shim` first on the PATH of the agent's Bash tool by appending to `CLAUDE_ENV_FILE`; it does not touch a human's terminal. A plugin `bin/` is not used: Claude Code appends it late on the PATH (position 32 of 32 measured), so `command -v` would name the real binary and the shim would never run. The wrapper cannot see redirections, only the file descriptor it is handed, so it classifies stdout by `fstat`: on Claude Code 2.1.332 the capture is one append-mode regular file shared as fd 1 and fd 2, and the printing forms (`get`, `download`, `substitute` without a path) are allowed only when stdout is a regular file the caller named (`> /literal/path`), never the capture. The bootstrap shape is allowed only into a pipe; `secrets set` and `secrets delete` need fd 1 and fd 2 both on `/dev/null`; names-only, `run`, bare subcommands, the non-printing management create commands (`environments create`, `configs create`, `projects create`) and `download PATH` / `substitute --output` are allowed on any sink. A denied call exits 126 stating which part could print a secret value and ending with the same ask-the-user line, a missing real CLI exits 127, and an infrastructure failure of the classifier fails open and says so. The wrapper imports the guard module, so the flag tables are shared. The pipe form `get NAME --plain | gh secret set NAME` is gone (a wrapper cannot tell it from a capture pipe): its replacement is `doppler [global flags | -p P | -c C] sassydog-gh-secret-set NAME [-p P] [-c C] [--repo R] [--env E] [--app A]`, which holds the value in memory, hands it to `gh secret set` on stdin and refuses on an empty value, a CLI failure or a missing `gh`. The same shim also runs `doppler [global flags | -p P | -c C] sassydog-secret-set NAME [-p P] [-c C] < /literal/path` and `doppler [global flags | -p P | -c C] sassydog-secret-delete NAME [-p P] [-c C]` (#755, #784, form 3e below), the only forms that can show WHY a write or delete failed: the CLI's stderr is captured, not discarded, and `-p`/`-c` given before a `sassydog-*` subcommand are forwarded after `secrets`. Other harnesses put `hooks/shim` first on the agent shell's PATH themselves (see `docs/HARNESS-PORTABILITY.md`) or use the silent non-wrapper forms (`secrets set ... >/dev/null 2>&1`, `secrets delete ... --yes >/dev/null 2>&1`). Named limits of this layer: where the shim is not first on PATH (the absolute path to the real binary, `PATH=` on the command, `env -i`, `command -p`, `hash -p`, a session whose SessionStart hook did not run) a name the text does not spell is caught by NEITHER layer, which the base text guard denied (a regression against it, accepted: the deleted rules were guesses); the CLI's own environment variables (API host, dashboard host, TLS verification, config dir; each prefixed with the CLI's name) can redirect the real CLI because the wrapper does not inspect the environment, which the base denied in its `export` spelling (a regression); the bootstrap argv is allowed into ANY pipe (`download --no-file --format env | cat`), not only an eval, where the base required the eval shape (a regression); a harness whose capture is a non-append separate file or two pipes; `> /dev/stdout 2>err` on Linux; and a child of `run` printing its own environment. Two copies of the shim on PATH (an older plugin version's line still in the env file, a `--plugin-dir` copy) do not exec each other: the shim skips any file carrying its marker line, and reaches the real CLI or answers 127. A decided deny cannot fail open: the classifier writes its refusal by file descriptor, guards the working directory lookup, and reads the descriptors before it opens any file, so `2>&-`, `>&-` and a deleted working directory still deny. `session-path.sh` fails are in the Failure mode paragraph. Pinned by `scripts/test-argv-wrapper.sh`.

The rules:

1. **Doppler value-printing guard, a whole-command allow list and read-only mention allow list.** `doppler secrets get`, `download`, `substitute`, `secrets set` (with output showing), `secrets delete` and bare `doppler secrets` print secret values in their default output, which could print a secret value to the transcript. There is no shell parser: if the raw command text mentions `doppler` in any spelling it can show (case-folded, so `DOPPLER` on a case-insensitive filesystem; ANSI-C escapes decoded (`\x`, `\u`, `\U`, octal, `\c`, `\e`); a backslash-newline joined first, as the shell does; quotes, backslashes, braces, brackets and wildcards stripped, so `$'doppler'`, `{doppler,}`, `doppl[e]r` and `d"o"ppler` all count), then the command must be either a safe read-only mention (below) or one single simple command of these forms, or it is denied (no `;` `&` `|` `&&` `||`, newline, backtick, `$(`, `<(`, `<<`, no env prefix, no wrapper; every flag from a per-subcommand allow list with a literal value; an unknown flag denies; the exceptions are form 3d below, which carries its own `< path`, `$(cat path)` and `>/dev/null 2>&1`, form 3e's `< path`, and form 4's `create` subcommands, which allow quoted literal names/descriptions):
   1. `doppler secrets --only-names` (bare flag; `-p`/`-c`/`--json` etc. allowed), optionally piped to `wc -l`, `head -n N` or `grep LITERAL`;
   2. `doppler run [flags] -- <cmd>` or `doppler run --command '<string>'`, where `<cmd>` is one simple command that does not itself mention doppler and has no `$(`, backtick or `<(`, and nothing the override's single-command scan refuses (`$'..'`, `$"..."`, `$[...]`, a quote inside `${...}`, an unquoted `$#` or `${x#y}`; the list is in the Bypass paragraph below) (the child decides what prints: a child can print its own environment, so `doppler run -- env`, `printenv` or `doppler run --command 'echo $X'` prints secrets, and the guard cannot see inside the child); `run` also accepts `--no-fallback` (no encrypted copy of the fetched secrets under `~/.doppler`) and `--only-secrets A,B` or `--only-secrets=A,B` (the child gets only those secrets; the value is a comma list of upper-case names, `[A-Z_][A-Z0-9_]*(?:,[A-Z_][A-Z0-9_]*)*`, so `A,,B`, lower case and `$X` are denied), on `run` only and only after the `run` word (plus `--no-fallback` on `secrets download`); neither prints a value, and on a read subcommand `--only-secrets` is still denied;
   3. `doppler secrets get NAME... [flags] > /literal/path`, `secrets download --no-file [flags] > /literal/path` (or `download <path>`), `secrets substitute <template> (> | --output) /literal/path`; and, form 3d, to WRITE or DELETE a secret without the wrapper, `doppler [global flags] secrets set NAME [-p P] [-c C] < /literal/path >/dev/null 2>&1`, `... set NAME="$(cat /literal/path)" ... >/dev/null 2>&1`, or `doppler [global flags] secrets delete NAME [-p P] [-c C] [--yes] >/dev/null 2>&1` (each also accepts `>/dev/null 2>/dev/null`; a blank is required before the first `>`, optional after it; for `set`, the value comes from a file so it never appears in the command, and a value on the command line is not allowed; for both `set` and `delete`, stdout AND stderr must both be discarded because `set` prints the values it wrote and `delete` prints the remaining secrets table, so raw `secrets delete` or a stdout-only `>/dev/null` is still denied by design and the denial names the accepted shape). Because stderr is discarded too, a failed write or delete shows only an exit code: form 3e below is the same write/delete with a readable failure when `hooks/shim` is on `PATH`, while form 3d serves as the fallback on harnesses without `CLAUDE_ENV_FILE` wiring (such as Antigravity CLI). The path is `[A-Za-z0-9._/~-]`, with no `.`/`..` segment, not under `/dev`, `/proc` or `/sys` (compared case-folded: `/DEV/stdout` is denied), and, outside form 3d, a redirect must be the last thing. The file is yours: **reading it back is your responsibility**, and the guard cannot see what you do with it afterwards. This file form stays ALLOWED but the deny message does not offer it (#666): the value lands on disk, and the natural next step, reading the file back, puts it in the transcript (the Read tool is not covered by this guard). Form 3e (#755, #784), the wrapper's own write and delete subcommands: `doppler [global flags | -p P | -c C] sassydog-secret-set NAME [-p P] [-c C] < /literal/path` (same path rules as form 3d; nothing after the path, no discard tail, no `$(cat ...)` spelling) and `doppler [global flags | -p P | -c C] sassydog-secret-delete NAME [-p P] [-c C]` (a plain simple command). The wrapper reads the value from its stdin, runs the real `secrets set NAME` with the value on the CLI's stdin and stdout discarded (the CLI prints a table of values there), and captures the CLI's stderr. On success it prints one line, `set NAME in P/C`, and nothing else; P and C are the project and config flags actually passed (the last of each repeated flag, whether before or after the subcommand, which is the one the CLI uses), and a scope not passed prints as `(configured project)` or `(configured config)` (neither passed: `(configured project/config)`), because the CLI resolves it from its own setup or environment. On failure it prints the CLI's stderr with the value removed (the whole value and each line of a multi-line value, in the spellings a CLI may echo, as `[redacted]`) and exits with the CLI's status (a CLI killed by a signal has none, so the wrapper exits 1 and names the signal); a fail-closed backstop withholds the CLI's whole message when a slice of the value still shows after that. What is still uncaught (an encoding such as base64) is named in `doppler-wrapper.py`. An empty value, a terminal, a closed descriptor or a directory as stdin, or a CLI that cannot be run stops with nothing set. A directory as stdout or stderr is refused by the shim (126) before Python can fail to start and fail open. `sassydog-secret-delete` runs `secrets delete NAME --yes` with stdout discarded (that command prints the remaining secrets table, so raw `secrets delete` with output showing stays denied), confirms with `deleted NAME in P/C` and shows a failure. Both exist only behind the shim and are pinned by `scripts/test-argv-wrapper.sh` (behaviour) and `scripts/test-bash-secret-guard.sh` (the text allow list); the Antigravity adapter shares the classifier, so it allows them with no rule of its own.;
   4. a bare or create non-printing subcommand: `login`, `logout`, `setup`, `configs`, `projects`, `environments`, `me`, `update`, `activity`, `changelog`, `open`, `settings`, `flags`, `help`, `--version`, `--help`, `run --help`, plus `doppler environments create "<name>" <slug> -p <project>`, `doppler configs create NAME -p <project> -e <env>`, and `doppler projects create NAME [--description "..."]` (none of which print secret values; `configs tokens ...`, `configs get`, `configure get`, `configure --all`, `--print-config`, and any other `secrets` form stay denied because they print tokens, credentials or secret values). Two more narrow forms exist because the plugin's own skills emit them: `doppler sassydog-gh-secret-set NAME [--repo R] [--env E] [--app A]` (the wrapper reads the value and hands it to `gh secret set`, which prints none of it; the text layer validates the name and flags, and `--body`, `-b`, a redirect or a pipe deny), and the `secret_bootstrap` shape `eval "$(doppler secrets download --no-file --format env [-p P] [-c C] [2>/dev/null])"` as the whole command, with nothing after it (no `&&`, `;`, pipe or newline). Each Bash call is a fresh shell, so a follow-up command runs through `doppler run [-p P] [-c C] -- <command>` (form 2) instead of after the eval. The shape is exactly `--no-file --format env` plus `-p`/`-c`: Doppler's default format is json, and `eval` of json, `env-no-quotes` or a `--name-transformer` output prints the values in eval's own error text, so no other format, no transformer and no global flag rides there. `--debug` and `--api-host` (it would send the token to any host) are on no list. Anything that prints credentials (`configure get`, `configure --all`, `--print-config`, `configs tokens`, any other `secrets` form) is not on the list.

   There are no expansion or glob triggers any more (#670). A command word that only becomes the CLI's name after the shell expands it (`$D secrets get X`, `dop*ler me`, `${X}pler run`) is not guessed at by the text layer, so prose such as `echo "$HOME" let me know`, `echo "$(date)" me` or a python heredoc holding `{name:18} me` is allowed again; the wrapper denies the real command on argv. A multi-line recipe written with backslash-newline continuations (#657) is read joined, as the shell reads it; a backslash-backslash-newline or a CR before the newline is not a continuation and still denies.

   Nothing else is trusted once the name is spelled (a subcommand that is not spelled literally and a name the text does not spell are separate limits, see Known limits): not `--plain` on its own, not `--silent` (it suppresses info messages, not values), not a pipe into `wc`/`sed`/`grep`/`sha256sum`, not a `$(...)` capture, not `bash -c`/`ssh`/`xargs`/`python -c` strings. Because the trigger is the raw text, text that merely mentions doppler is denied (`echo "uses doppler"`) with two narrow exceptions: (a) a small closed set of read-only inspection commands (`cd`, `cat`, `head`, `tail`, `nl`, `wc`, `ls`, `stat`, `file`, `basename`, `dirname`, `realpath`, `readlink`, `cmp`, `uniq`, `cut`, `tr`, `sort`, `diff`, `grep`, `egrep`, `fgrep`, `rg`, `sed` limited to `p`-only address scripts so `e`/`w`/`r`/`-i` stay denied, and read-only `git status|log|show|diff|grep|blame|ls-files|rev-parse|branch` and non-interactive `git add` without `-c`/`--ext-diff`/`-p`/`-e`/`-i`), chained with `|`/`&&`/`||`/`;`, with NO expansion, NO substitution, NO unquoted glob, NO redirect except optional `2>/dev/null`, each using only its approved options, and NO argument or `cwd` referencing a Doppler credential/config path (any segment starting with `.doppler`, such as `~/.doppler/.doppler.yaml`, which stays explicitly denied); and (b) ONE tokenizer and allow list (`sanitize()`, for message text). `sanitize()` reads the whole command left to right and only strips message text when every character of it is positively recognised: words of letters, digits and `_./:=,+@%-`; single-quoted strings; double-quoted strings holding no `$`, backtick or backslash; the operators `; && || | & newline > >> < >& <&`; and at most one quoted-delimiter heredoc per owner line (`<<'EOF'` as the last thing on its line, body to an exact terminator line). EVERY simple command in the input must be an owner or one of `git add`, `git status`, `cd`. An owner is `git commit|tag`, `gh issue create|edit|comment|close|reopen`, `gh pr create|edit|comment|close|reopen|review|merge` or `gh release create|edit` (after assignments from a closed list: `GIT_AUTHOR_*`, `GIT_COMMITTER_*`, `GH_REPO`, `GH_PROMPT_DISABLED`, `NO_COLOR`); its options must be on an exact-spelling allow list (git accepts any unique prefix of a long option, so `--edi` is `--edit` and no prefix is listed; `-e`, `-c`, `-C`, `--amend`, `--fixup`, `--squash` are not), and a git owner must carry `-m` or `-F` (a commit with no message opens an editor). Only an owner's quoted strings and heredoc bodies are blanked before the trigger runs, and every separator and the end of a heredoc resets to the start of a new command, so text after a terminator line is held to the same rules. So `git commit -m "doppler guard"` and `git commit -F - <<'EOF'` or `gh pr create --body-file - <<'EOF'` with the word in the body pass. ANYTHING else returns the raw text for the whole input, which the trigger then checks: `$` (so `$(`, `$'`, `${`, and the `-m "$(cat <<'EOF'...)"` form, which shells disagree about: bash ends that heredoc at a line `EOF)` and bash 3.2 at the first `)` in the body), backtick, backslash, `#`, parentheses, `<(`, `>(`, `<<-`, `<<<`, a CR, any other character outside the list, an unbalanced quote, an unterminated heredoc, a pipe after an owner, an unlisted option, a commit or tag with no message, and any other command in the input (`export`, `git config`, `alias`, `eval`, `sh`, an assignment alone or outside the closed list), so editor state set by an earlier command cannot turn a blanked message into code. So `git commit -m "$(doppler secrets get X)"`, `git -c core.pager='...' log`, `bash <<'EOF'`, `cat <<'EOF' | bash`, `export GIT_EDITOR=sh; git commit --edi -m '...'` and a command after a heredoc terminator still deny. For anything else a human puts the bypass in front (an agent that is denied stops and asks, see Bypass). A false deny costs a human's bypass token; a false allow costs a secret in a transcript. The denial states which part of the command could print a secret value, names the forms that keep values out of the transcript (`doppler run -- <cmd>` first, then `--only-names`, then a bare or create non-printing subcommand, the `sassydog-gh-secret-set` subcommand (it replaces the old `gh secret set` pipe), the write form `sassydog-secret-set`, which never prints, takes its value from a file you already hold and shows why a write failed, `sassydog-secret-delete`, the non-wrapper silent `secrets set ... >/dev/null 2>&1` and `secrets delete ... --yes >/dev/null 2>&1` forms (whose failure shows only an exit code), and the eval bootstrap), then tells the agent to stop and ask the user (see Bypass).
2. **Literal credentialed URL guard.** A word embedding `scheme://[user]:password@host` for `postgres(ql)`, `mysql`, `mongodb`, `redis(s)` or `amqp(s)` (case-insensitive, an optional `+driver` suffix such as `postgresql+asyncpg`, an empty user allowed) is denied; pass the value through the environment (`doppler run`) instead of the command line. A password starting with an unquoted `$name`, `${` or `$(` is an environment-variable reference and passes; a single-quoted or escaped `$ecret` is a literal and is denied. Obviously fake credentials are allowed: a fixed list of placeholder passwords (`password`, `passwd`, `pass`, `pwd`, `secret`, `changeme`, `placeholder`, `redacted`, `dummy`, `fake`, `test`, `example`, `xxx`, `***`, `<password>`, ...) or a reserved RFC 2606/6761 host (`example.com`, `example.net`, `example.org`, `*.example.com`, `*.example.net`, `*.example.org`, `*.example`, `*.invalid`); any real-looking password on a non-reserved host is still denied. The `password=` / `?password=` query forms are not covered.

**Bypass (for humans).** A human puts the variable at the very start of the command it applies to (before any `cd ... &&`, which makes it an ordinary argument), as an unquoted assignment, on a single simple command (a plain redirect such as `>/dev/null 2>&1` is fine, `&>` is not (dash reads it as a background job); `;`, `&&`, a pipe, `$(`, a backtick, `<(`, a heredoc, a quote written `$'...'` or `$"..."` anywhere, an arithmetic expansion `$[...]` anywhere, a backslash-newline continuation anywhere, `${` followed by a blank, tab, newline or `|` (bash 5.3 runs that text as a command), a quote character inside `${...}` (so `"${x:-'a'}"` loses the override; plain `"${PWD}"` keeps it), and a `#` other than mid-word or a plain trailing comment (after a real blank, outside `${...}` and `[...]`, with no `; & | < > ( )`, backtick or CR in it) are not, and then the override is ignored; these checks are deliberately wider than the text they must stop, so `'$'` in single quotes, an unquoted `$#`, `${#x}` or `${x#y}`, a hash after an escaped blank (`a\ #foo`), and a comment such as `# see (x)` also lose the override): `SASSYDOG_ALLOW_DOPPLER_PRINT=1 doppler secrets get X` or `SASSYDOG_ALLOW_CREDENTIAL_URL=1 psql ...`. **The deny messages do not name either override** (#666): neither `SASSYDOG_ALLOW_DOPPLER_PRINT` nor `SASSYDOG_ALLOW_CREDENTIAL_URL` appears in them. Only the agent reads a message, and naming an override hands the bypass to every agent the guard stops, and to any injected instruction, so the guard would hold only against an agent that chooses not to use it. In its place the message says: "If you believe this is a false deny, stop and ask the user; do not look for a way around it." The overrides stay for a human, or for a skill a human wrote that names one for one specific command (`skills/whats-on-fire/references/cron-recovery.md` does); this paragraph is where they are documented. The override is a speed bump, not protection against an injected or adversarial instruction. Known limits, not modelled, beside `eval` and `bash -c` (the gate pins as allowed rows that really print only the `(e)` literal-default form and the four arithmetic-subscript forms below; `${x@P}` and `${(e)x}` on a variable are named here and not pinned): an expansion that evaluates text as code, `${x@P}` in bash and zsh's `(e)` flag on any word (`${(e)x}`, and a literal default in double quotes such as `"${(e):-\$(...)}"`, which prints under zsh 5.9); and bash's arithmetic-subscript evaluation inside builtins (`let 'a[$(...)]'`, `declare -i y='a[$(...)]'`, `printf -v 'a[$(...)]' x`, `test -v 'a[$(...)]'`; `let` and `declare -i` run it on bash 3.2 and bash 5, `printf -v` and `test -v` on bash 5 only). It applies to that command (and the strings it runs) only, and it is visible in the transcript on purpose: the hook never reads its own environment and never matches the token anywhere else in the text, so a bypass cannot be left switched on, and a deliberate override leaves a record of who chose it.

**Failure mode.** The SessionStart hook `hooks/session-path.sh` exits 1 with a message (shown as a non-blocking error; the second layer is then absent for the session) when it cannot resolve its own directory, the shim is missing or not executable, `CLAUDE_ENV_FILE` is unset (a harness that gives a SessionStart hook no env file), or the env file cannot be written; it exits 0 and writes nothing when no real CLI is on its own PATH (the shim would only turn `command -v` into a false "installed"). It starts its appended line on a new line, so an env file with no trailing newline stays intact. If the PreToolUse hook cannot classify an event it **fails open and says so** on stderr (exit 1, a non-blocking error Claude Code shows). Exactly these paths do, each pinned by `scripts/test-bash-secret-guard.sh` (the `unclassifiable input` and `#660` sections) except the two no case drives, the unresolvable directory and a read error on stdin: empty stdin, stdin closed (the wrapper checks, because a closed stdin would otherwise hang the classifier until the harness timeout), malformed JSON (a UTF-8 BOM included), a non-object event, a Bash event with no command string, the hook script's own directory unresolvable, `python3` missing from `PATH`, `bash-secret-guard.py` missing or unreadable (a partial plugin-cache sync; chosen over failing closed because a broken install must not block every Bash call, and without the check `python3` itself exits 2, which the harness reads as a deny), a read error on stdin (`cannot read the hook event`), an internal fault while classifying, and a crash of the classifier (a syntax or import error, a signal, any exit other than 0 or a 2 carrying its `BLOCKED` banner), which prints `classifier crashed (exit N)` plus the last lines of its error. A harness timeout also fails open, but silently: Claude Code lets a timed-out PreToolUse hook through, and `hooks/hooks.json` sets no `timeout`, so the harness default (600 s) applies; an explicit one would only make the guard fail open sooner (the gate pins only that none is set; the timeout behaviour is the harness's, per the Claude Code hooks documentation). Not a fail-open: non-UTF-8 bytes inside a command are classified like any other text (the wrapper runs the classifier with `-X utf8`, so this holds under any locale and Python version, pinned under the host locale, `C` and `en_US.UTF-8`), and a closed stdout or stderr does not change a deny (still exit 2, reason lost with stderr). This is a seatbelt against the accident, not a sandbox. Known limits of the text layer (each is caught on argv by the wrapper where the shim is first on PATH, see Layer 2 for where it is not, and pinned as an allow in the gate): aliases and functions; a name the text does not spell, produced by an expansion, glob, brace or variable (`$D secrets get X`, `dop*ler me`, `echo "$($D secrets get X)"`, `env $D ...`, `xargs`); a subcommand word that is not spelled literally; a command name assembled at run time from pieces the text never spells (printf formatting); symlinked redirect targets; a redirected file that is read back afterwards; a two-step symlink rename; `doppler run -- env`, `printenv` or `doppler run --command 'echo $X'` print secrets because the child decides; a relative redirect target is resolved against the event's `cwd`, so with no `cwd` it is checked as written; the `password=` URL forms. Also out of scope: an on-disk script or Makefile that holds the command, an encoded payload piped to a shell, a name split inside an interpreter string (`python3 -c` with implicit `"dop" "pler"` or spaced `"dop" + "pler"` passes; unspaced `"dop"+"pler"` still denies), reading a credential file that does not mention the CLI directly (such as `.env`; paths with `.doppler` segments like `~/.doppler/.doppler.yaml` are denied), and any tool other than Bash and Monitor (Monitor commands arrive through the Bash matcher and are covered, see "Tools the hook sees"; Read, Grep, PowerShell and MCP shell tools are not). Outside the closed read-only inspection commands above and sanitized message arguments in `git`/`gh` commands, any command text that spells the name outside an allowed CLI form still denies whatever surrounds it. A PostToolUse tripwire for credentialed URLs in tool results is not shipped. Pinned by `scripts/test-bash-secret-guard.sh`.

**Tools the hook sees.** The matcher is `Bash` and must stay `Bash`. Per the Claude Code hooks documentation ("Match Monitor commands", <https://code.claude.com/docs/en/hooks.md>), a `PreToolUse` hook with a `Bash` matcher also runs on shell commands Claude starts with the Monitor tool (Claude Code v2.1.314 or later), delivered as a Bash call: `tool_name` is `Bash` and the command is in `tool_input.command`. Verified live on Claude Code 2.1.332 with a logging hook on the `Bash` matcher, and an exit 2 blocks the Monitor command. Only `allow` and `updatedInput` are ignored for Monitor, and the guard emits neither. So a printing command run through Monitor is denied like any other. Widening the matcher to `Bash|Monitor` (or `.*`, or no matcher) would REMOVE that protection: the call would then arrive with `tool_name` `Monitor` (command still in `tool_input.command`), and the classifier exits 0 for any `tool_name` other than `Bash`, so Monitor commands would go unguarded unless the classifier gained a reviewed Monitor branch. Not covered, and not claimed: Claude Code older than v2.1.314 (Monitor commands never reach the hook); a Monitor WebSocket watch (the `Bash` matcher does not run for it, and it carries no shell command); shell commands injected by a skill (`PreToolUse` does not fire for them, only `PreSkillShellCommand` sees them); plugin-declared monitors (whether a hook is dispatched for them is unknown); the PowerShell tool (`Bash|PowerShell` would be needed, and the classifier reads bash syntax); MCP tools that run a shell command (`mcp__<server>__<tool>` names); and the tools that never carry a command (Read, Grep, Edit, ...). The gate pins the classifier's exit 0 for any non-Bash `tool_name`, Monitor-named events included, and pins the `Bash` matcher; the gate itself cannot exercise the harness's dispatch.

### Review agents

Nine domain reviewers ship with the plugin (namespaced `sassy-dog:<name>`):
`architecture-reviewer`, `code-quality-reviewer`, `security-reviewer`, `testing-reviewer`,
`cicd-release-reviewer`, `infra-platform-reviewer`, `observability-ops-reviewer`,
`dx-docs-reviewer`, `dependency-supply-chain-reviewer`. Each runs in either of two modes and
returns the same findings envelope (`{"findings": [...]}`) and finding schema in both: **audit mode**, a whole-repo sweep dispatched by
`assess-it`, and **diff-scoped mode**, one changeset dispatched by `pr-review-orchestrator`.

`pr-review-orchestrator` is the tenth agent and the diff-scoped entry point, dispatched by `send-it`
before the PR body is drafted. It reads the diff versus the derived default branch (or, for a
coordinator's review of a nit roll-in delta, a validated caller-supplied base commit), classifies the
changed paths into surfaces, fans out in parallel to the touched surfaces' reviewers only, runs its
own integration-check pass for the cross-surface concerns no single specialist can see, then
aggregates and dedupes into one report split into Blocking versus Nits. It dispatches **only** these
nine — a default fanning out to an agent a consumer repo may not have fails the whole review rather
than degrading.

**It is the default reviewer**, so no repo has to opt in: `send-it` dispatches the `review_agent:`
configured in `.claude/sassy-dog/send-it.md` if there is one, and this orchestrator otherwise. A
repo that wants a different reviewer names it; a repo that genuinely wants none says so explicitly,
and that run still reports the verbatim line
`review: SKIPPED — no review_agent resolved (lint/type/test only)`:

```yaml
review_agent: my-own-orchestrator   # override — omit the key to get sassy-dog:pr-review-orchestrator
# review_agent: skip                # explicit opt-out: no review runs, and the run says so
review_surfaces:                    # optional — steer the routing without owning an agent
  "ops/**": sassy-dog:infra-platform-reviewer
```

Between those two sits a third tier. The optional **`review_surfaces:`** map steers which of the
nine a path routes to, for a repo whose layout the built-in heuristics do not match. It only ever
*adds* a route — nothing it can say removes one, so it cannot quietly under-dispatch — its values
are restricted to the nine agents that ship here, and an unresolvable value discards the whole map
and comes back as a Blocking finding rather than a skipped surface.

The two dispatching paths reach the same gate through **`review_site:`** in their own config
(`take-it.md`, `dispatch-ready.md`), which chooses *where* it runs: `agent`, each dispatched
sub-agent reviewing its own diff before it opens a PR, or `coordinator`, the dispatching loop
reviewing each PR after it opens and before it merges. An absent key selects `coordinator`.
`setup-config` seeds it once from repo visibility (public → `agent`, internal/private →
`coordinator`) and writes the resolved value explicitly rather than re-deriving it, so a later
visibility change cannot silently rewrite a repo's review architecture. It chooses only the site —
`review_agent:` still chooses the agent — and a Blocking finding is never merged past. On
`coordinator`, nits are ranked by impact and probability (a high/high nit is treated as Blocking,
high/medium and medium/high roll in once or go on one follow-up issue per claimed issue as a checklist, the rest are accepted with one
line and no issue) and the roll-in set goes back to the same worker once per PR, outside the
recovery allowance below (`take-it` §6). A Blocking finding, or a failed check the PR itself caused,
has no retry cap: it is worked in numbered review rounds, each recorded on the issue, and a finding
that persists, oscillates, is disputed by the worker or leaves the coordinator unsure (or a round
number that is a multiple of three) goes to an `S-Tier` arbitration that returns one of `FIX`,
`ACCEPT`, `DESCOPE`, `REJECT` or `ESCALATE` and is followed without a human; `ESCALATE` is the only verdict that
ends a finding in `blocked`, and a spent arbitration hold is an infrastructure stop, not a verdict. The unattended paths share one automatic recovery allowance across missing/faulty
reports and parent fan-out recovery; another failure of those gets the `blocked` label, and an infra
or platform failure keeps `pr-shepherd`'s retry and probe and then that allowance's one redispatch.
`DESCOPE` keeps the PR's `Closes #N`, files the descoped part as a follow-up and links it, and a
security finding is never auto-filed publicly (`DESCOPE` on one is `ESCALATE`).
The durable `recovery_used` value survives new heads, agents and dispatcher ticks.
Only authenticated workflow-owned records bound to the actual attempt supply that budget.
`send-it` checkpoints issue-less pre-PR recovery under the Git common directory and transfers
the consumed state into the eventual PR; later-tick retries reserve pending state before the
scheduling tick ends.
Exhausted failures before PR creation use an authenticated issue-only terminal handoff.
Both coordinators reconcile it before PR filtering; only confirmed blocking frees capacity,
and an absent PR or spent reservation alone never labels a still-working agent terminal.

**However the gate is sited, the report is *returned*** — it is the reviewing agent's final text,
never a message sent to a session it would first have to address, because an address is the thing a
reviewer cannot reliably resolve. The dispatching side of that rule is carried by all three shipping
paths — `send-it`, `take-it` and `dispatch-ready-tick` — since one living only in `send-it` never runs
for the two that carry most of the PR volume: read the returned report yourself, never block while a
review you dispatched is outstanding, and treat a dispatch that came back with nothing as its own
outcome —

```text
review: NO REPORT — <agent> dispatched, no report returned (lint/type/test only)
```

— never as the SKIPPED line above, which says no agent ran at all. In the two **dispatching** paths
(`take-it`, `dispatch-ready-tick`) a PR whose review reached nobody is additionally **held** rather than
merged, on either `review_site:`. The discriminator is **unattended merging**, not whether a PR
exists yet: those two go on to merge with nobody reading along, so a lost report there becomes an
unreviewed merge. `send-it` hands its run back to the person who started it, who is reading the
output, so it records the outcome and carries on.

**Nested fan-out remains the default.** Only the shipped PR orchestrator supports the
[parent recovery protocol](agents/pr-review-orchestrator.md#parent-recovery-protocol):
an explicit plan-only request or inability to dispatch nested reviewers returns a
`review-fanout-plan` control object, not reviewed coverage or a completed report. Its actual
caller may dispatch only missing/unusable surfaces in one concurrent round, retaining real
successful returns, then request `aggregate-only` with the complete plan and results. The
orchestrator rechecks changeset and context identity, rejects stale reuse, performs its
whole-diff integration pass and returns the usual Markdown report. It never reruns successful
specialists during aggregation. This does not change audit mode, custom reviewers or `review_site:`.

That batch plus aggregation consumes the same single recovery allowance, not one per surface.
A control object alone, failed aggregation or still-missing required surface is **NO REPORT**,
with causes and any partial report retained — never SKIPPED or clean. `take-it` and
`dispatch-ready-tick` hold the PR and use their existing second-failure path once recovery is spent
(review findings do not draw on this allowance).
`send-it` records the degraded outcome and continues its operator-facing flow; its one automatic
recovery does not limit an explicit operator-directed repair.

**The same rule binds the fan-out one level down.** Each of the nine reviewers returns its findings
envelope as its own final text — `{"findings": []}` included — because a reviewer can no more reliably
address the orchestrator that dispatched it than the orchestrator can address the session that
dispatched *it*, and the fan-out brief carries that rule down as one of its enumerated items rather
than assuming each agent's own file gets read. It does not make the hop reliable and is not meant
to: a reviewer that errors, times out, or comes back unparseable is still scored `!` and named on
every run, never rolled into Clean. **Audit mode scores a lost reviewer too, in its own idiom** — the sibling of that rule rather than a copy of it: `assess-it` keeps a per-domain outcome ledger and prints it in the Phase 4 preview *before* the approval prompt, so a domain whose reviewer never came back is named dark rather than filed as clean. The consequence differs because audit mode **writes**: a diff-scoped hole costs a re-run, while a filed Epic missing a domain becomes the durable record and reads complete. It is surfaced, not a veto — filing still proceeds on approval.

Each dispatch site names a **model tier** rather than letting its agent inherit the session's
model. Implementation workers and the nine reviewers run at `B-Tier` (Sonnet on
Claude Code), and the orchestrator runs at `A-Tier` (Opus). A site may also name an effort
(`light`, `standard` or `deep`); none means `standard`, and every site names none today. On the
coordinator site a worker is told outright not to review, and reports `review=deferred`. Tiers are harness-neutral words so the
skills port beyond Claude Code. The bindings live in [`docs/MODEL-TIERS.md`](docs/MODEL-TIERS.md),
and `scripts/test-model-tiers.sh` enumerates the sites and holds each one to those tables.

## Installation

### Claude Code

```bash
# Add as a marketplace
claude plugin marketplace add Sassy-Dog/skills

# Install the plugin
claude plugin install sassy-dog
```

### Local Development

```bash
claude --plugin-dir ~/Repos/sassy-dog/skills
```

## Updating / Troubleshooting

### One-time re-add after the rename to `sassy-dog` (legacy — pre-2026-08 installs only)

> Skip this unless you installed the plugin before August 2026 under its old name. A fresh
> install from the [Installation](#installation) section above is unaffected.

The plugin was renamed `ai-agent-skills` → `sassy-dog` and the marketplace `sassy-dog-skills` →
`skills` in the same release (issue #71). A machine that added the marketplace under the
old name cannot update across the rename — plugin name, marketplace name, and cache path all moved
at once. Treat it as uninstall-and-reinstall, exactly once per machine:

```bash
claude plugin marketplace remove sassy-dog-skills
claude plugin marketplace add Sassy-Dog/skills
claude plugin install sassy-dog
```

Plugin updates are **manual** — the cache does not follow the repo. Content lands on `main` on every merge, while `.claude-plugin/plugin.json` is stamped only by a dedicated release PR (`scripts/stamp-version.sh` — see `docs/VERSIONING.md`), so "has there been a release?" is the wrong question to ask. Run the update whenever you want `main`'s current skills, and use the content check below to find out whether you are behind:

```bash
claude plugin update sassy-dog@skills --scope user   # or: project, local, managed
```

`--scope` defaults to `user`. If this machine has a *project*-scope install of the plugin, that is the copy your sessions in that project run, and the bare command will not touch it — see step 1 below for how to tell.

**To do all of it for every copy on this machine at once**, run the bundled script from a checkout of this repo — it refreshes the clone, updates the `user` copy and every live `project` copy from inside its own path, prunes registry entries left by torn-down worktrees, prunes the pin of any *live* linked worktree too (see below), and verifies each survivor **by content** rather than version string. Dry run by default:

```bash
bash scripts/update-plugin-everywhere.sh          # report only
bash scripts/update-plugin-everywhere.sh --apply  # update, prune, verify; then restart sessions
```

**A linked worktree's pin cannot be moved by `plugin update`.** Run inside a linked worktree, `claude plugin update --scope project` resolves to the *main* checkout's entry, prints "already at the latest version" and leaves the worktree's own entry stale (measured 2026-10-25: two worktree pins at `2026.10.52` and `2026.10.64` beside a current `2026.10.101`; [#590](https://github.com/Sassy-Dog/skills/issues/590)). So the script never tries: the dry run counts such pins separately (`linked-worktree pin(s)`), and `--apply` removes them after the registry backup, exactly as it removes a dead path. Nothing is lost, because a pin is re-created at whatever is current the next time a session opens in that worktree. A submodule is not a linked worktree and is updated normally. `scripts/test-update-plugin-everywhere.sh` runs the script against a stubbed `claude` and a fixture registry.

It also names the one stale state the installer cannot fix: every copy already at the latest *stamped* version while `main` has merged newer content. `claude plugin update` is version-keyed and copies nothing there; the remedy is a release stamp (`docs/VERSIONING.md`), after which the next run installs a fresh version directory.

### The bare plugin name fails

`claude plugin update sassy-dog` returns "not found" — the error doesn't hint at the fix. The marketplace-qualified name is required: `sassy-dog@skills`.

### `claude plugin marketplace update` is not a plugin update

`claude plugin marketplace update` only `git pull`s the marketplace clone. It succeeds even when the *plugin cache* — the code your skills actually run from — is still stale.

**Do not diagnose this by comparing version strings.** The manifest is stamped only by a dedicated release PR, while content lands on every merge, so a cached copy and `main` routinely carry the *same* `version` over different files. Measured 2026-08-28: the marketplace clone, the live cache and `main` all read `2026.8.100`, and 18 skill files differed along with every file in `agents/` — all nine reviewers and the orchestrator ([#296](https://github.com/Sassy-Dog/skills/issues/296)). Matching version strings are not evidence that the cache is current — only comparing content is.

**1. Find which cached copy is live.** The cache keeps every version ever installed (ten directories on the machine measured above) and installs are per scope, so `ls` cannot answer this. Run this from the project *root* (the match is an exact path comparison — a subdirectory returns only the `user` row):

```bash
jq -r --arg p "$PWD" '
  .plugins["sassy-dog@skills"][]
  | select(.scope != "project" or .projectPath == $p)
  | "\(.scope)\t\(.installPath)"
' ~/.claude/plugins/installed_plugins.json
```

A `project` row wins for sessions in that project; the `user` row is the answer when there is no project row. Do not assume a worktree has no project row — most do, written when a session first runs there, which is where `take-it` and `dispatch-ready-tick` do nearly all of this repo's work. That row cannot be fixed with `plugin update` (run inside a linked worktree it resolves to the main checkout's row): delete it, or let `update-plugin-everywhere.sh --apply` prune it, and the next open re-takes a current snapshot. Read the filter's output rather than predicting it. **Keep both the `installPath` and the `scope`** — the path is what you compare in step 3, and the scope is what you must pass when you fix it. The two are routinely at *different* versions — `2026.8.100` user against `2026.8.94` project on the machine measured — so picking the wrong one silently checks a copy you are not running. Ignore `gitCommitSha` in that file: it records the commit the *marketplace* was added at, is not refreshed by a plugin update, and was 101 commits behind on the machine measured.

**2. Refresh the marketplace clone**, so that what you compare against is current:

```bash
claude plugin marketplace update skills
```

**3. Compare content** — the clone against that install path, over all four directories that load or execute:

```bash
INSTALL_PATH='<paste the installPath from step 1>'
CLONE="$HOME/.claude/plugins/marketplaces/skills"
for d in skills agents scripts hooks; do
  [ -d "$INSTALL_PATH/$d" ] || { echo "NOT COMPARED: $d — check INSTALL_PATH (a cache that predates hooks/ also lands here: it is stale)"; continue; }
  diff -rq "$CLONE/$d" "$INSTALL_PATH/$d" 2>&1
done
```

The quoting and the `[ -d ]` guard are not decoration. The quotes are what make pasting with the placeholder left in merely set a literal string — **unquoted**, `INSTALL_PATH=<...>` is a *redirection* and the block dies with a syntax error, which is the form to avoid; pointed at a path that does not exist, `diff` writes to **stderr** and stdout stays empty — so an unguarded version of this block reports silence, and silence is the answer that means "current". The `2>&1` and the guard exist so that the rule below is true of what you actually see.

`scripts/` belongs in that list because of one file: `align-labels.sh` is the only root-`scripts/` path any skill invokes at runtime through `${CLAUDE_PLUGIN_ROOT}` (every other bundled script lives under `skills/` — almost all under `skills/<skill>/scripts/`, plus the two `skills/setup-hooks/references/templates/*.template.sh` renderer inputs — and is already covered by the first directory). One file is enough — a merge touching only it leaves `skills/` and `agents/` identical while changing what a label-writing run actually executes, which is the #167 failure. Most of root `scripts/` is CI gates that never run at plugin runtime, so drift counts there are not evidence about runtime behaviour and are not offered as any.

`hooks/` is in the list because it loads at runtime: the plugin cache carries the `bash-secret-guard` PreToolUse hook, so a stale cache keeps the old guard. A cache that predates `hooks/` has no such directory, which the guard above reports as `NOT COMPARED` — treat that as stale too.

**Any output at all means the cache is stale, or the comparison did not run** — either way it is not current, so run the update in step 4. Silence across all four directories means they are current. The shapes say different things, and a reader scanning only for the word "differ" skips the one that matters most:

| Output | Meaning |
| --- | --- |
| `Files … differ` | that file changed upstream |
| `Only in …/marketplaces/…` | your cache is missing that file outright — a whole skill or bundled script may be absent |
| `Only in …/cache/…` | that file was removed upstream |
| no output | that directory is current |

Measured against the `2026.8.94` project copy, `verify-gotcha-claims.sh` — one of the bundled scripts issue #296 cites — was **absent** rather than merely changed, which is why the row exists. (Every count on this page names the copy it came from: the two copies on the measured machine disagree, which is the section's whole point.)

An error naming a path that does not exist is **not** a clean result: the comparison did not run. Fix `INSTALL_PATH` and repeat.

**4. Update the scope you actually found**, because the default is not always yours:

```bash
claude plugin update sassy-dog@skills --scope project   # or: user, local, managed
```

If step 1's row is a linked worktree's, this update cannot move it: delete that row, or run `scripts/update-plugin-everywhere.sh --apply` (see "A linked worktree's pin cannot be moved by `plugin update`" above).

`--scope` defaults to `user`. A reader who correctly identifies a `project` copy in step 1 and then runs the bare command updates the *user* copy, sees no error, and finds step 3 unchanged — the same wrong-copy trap as step 1, on the write side. The update also says "restart required to apply": until you restart, the session keeps running the old skills and agents. Then re-run step 1 and step 3 — an update that crosses a release installs into a *new* version directory, so the `INSTALL_PATH` you just used now points at an abandoned copy that will differ forever.

Step 2 is load-bearing rather than tidiness: an unrefreshed clone is stale in the same way the cache is, and matches it exactly. On the measurement above that identical pair of directories reported **zero** differences before the refresh and **28** after it, with nothing about the repo having changed in between.

This failure mode is silent: no error anywhere — skills just keep old bugs and trigger phrases stop matching.

### Updates freeze at the cached version

Re-run the update from step 4 above, with the `--scope` that matches the copy you are running. If that copy is a linked worktree's, the update cannot move it (the linked-worktree paragraph above): delete its row or run `scripts/update-plugin-everywhere.sh --apply`. There is no marketplace auto-refresh unless you opt in, so a cache goes stale simply because nobody refreshed it.

This repo is **public**, so install and update clone it over anonymous HTTPS — no SSH key, no SSO authorization, no SAML step. If you are reading an older note about `Configure SSO` on <https://github.com/settings/keys>, it applied while the repo was `INTERNAL` and no longer does.

## Repository layout

This repo is a single plugin: skills, agents, the hooks, and the manifest live at the root.

```
skills/
├── .claude-plugin/plugin.json   # Plugin manifest
├── hooks/hooks.json             # Plugin hooks: PreToolUse(Bash) secret guard + SessionStart PATH wiring (see Bash guard hook)
├── agents/                      # Subagents (auto-discovered, namespaced sassy-dog:<name>)
│   ├── *-reviewer.md            # Nine domain reviewers — audit mode or diff-scoped mode
│   └── pr-review-orchestrator.md  # Diff-scoped fan-out over those nine
└── skills/
    └── my-skill/
        ├── SKILL.md             # Required — frontmatter + instructions
        ├── references/          # Optional — detailed reference docs
        └── scripts/             # Optional — executable tools
```
