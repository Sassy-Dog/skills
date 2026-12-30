---
name: setup-deps
description: >
  This skill should be used when the user asks to "set up Dependabot for this repo", "set up
  dependency automation", "set up dependency updates here", "set up dependabot auto-merge", "set
  up the dependency workflows", "add dependabot config here", "wire up dependabot auto-merge",
  "group the dependabot PRs", "stop the dependabot PR flood", "why do dependabot PRs keep failing
  CI", "fix the bun.lock dependabot problem", "regenerate lockfiles on dependabot PRs", or
  "standardize dependency updates across our repos", "set up the monthly dependency cadence", or
  "add the monthly lockfile refresh". Generates and re-syncs a repo's `.github/dependabot.yml`
  plus its dependency automation workflows (auto-merge, bun.lock sync, pod lockfile sync, the
  monthly deps-cadence lockfile refresh, and, opt-in, the codegen regenerate workflow that keeps
  committed generated code fresh on the refresh PR) from detected ecosystems. Run from inside the
  target repository; re-runnable as the stack evolves.
---

<!-- generated-by-companion: templates in references/templates/ -->

# Setup Deps

Generator/refresher for a repo's dependency automation, in the same family as
`setup-config` and `setup-hooks`: detect the stack, render from templates,
reconcile only what this generator owns.

It renders these files:

| File | When |
|---|---|
| `.github/dependabot.yml` | always — grouped, one entry per (ecosystem, **directory**) |
| `.github/workflows/dependabot-auto-merge.yml` | when the repo has a merge gate **AND is not public** — two preconditions, see §2; rendered by `render-auto-merge.sh` (polling by default, or opt-in `--on-workflow-run` for slow PR CI) |
| `.github/workflows/dependabot-bun-lockfile.yml` | legacy fallback — only when npm has `lockfile_risk` (a binary `bun.lockb`, which no ecosystem writes) **AND the repo is not public**; a text `bun.lock` renders the native `bun` ecosystem instead, no sync workflow, and an existing sync for a text-`bun.lock` root is reported `OBSOLETE` (§1). One per bun install root, not one per repo |
| `.github/workflows/dependabot-pod-lockfile.yml` | when cocoapods is detected **and** the app's `ios/Podfile.lock` is tracked (see §3) **AND the repo is not public** |
| `.github/workflows/deps-cadence.yml` + `deps-cadence-impl.yml` | the monthly lockfile refresh, rendered as a pair by `render-cadence.sh` — when a bun, npm, pub or cargo lane tracks its lockfile, every such lane's toolchain is pinned, the merge gate is a queue, **AND the repo is not public** (see "The monthly lockfile refresh" in §3) |
| `.github/workflows/deps-cadence-codegen.yml` | **opt-in, a third file beside the pair**: regenerates a repo's committed generated code on the cadence PR. Rendered only when the pair is AND the user confirmed all three codegen inputs (command, toolchain, generated-path globs) in the plan; a repo with no codegen freshness gate renders nothing. Same preconditions as the pair, **AND the repo is not public** (see "Optional: regenerate committed codegen" in §3) |

Bundled scripts (`scripts/`): `detect-ecosystems.sh` (probe), `convert-npm-lanes.sh` (rewrites
`npm` lanes on a text `bun.lock` as `bun`, owned file or not, and reports the workflows that leaves
stale — §1), `render-dependabot.sh` (render), `validate-dependabot.sh` (post-render assertion +
divergence check), `render-cadence.sh` (the deps-cadence pair, plus the optional codegen workflow), `render-auto-merge.sh`
(`dependabot-auto-merge.yml`: its merge-strategy arm, polling gate deadline or `--on-workflow-run` trigger), and `lib-ecosystems.sh` — the one
ecosystem table the first five read (and the one deadline range rule both gate renderers call), so the validator can never agree with a renderer that is wrong, the
converter folds exactly the lanes a render folds, and the cadence's lanes can never disagree with
Dependabot's about where a project lives.

Ownership marker: the `generated-by:` comment on the first non-blank line after the YAML document
start. Re-runs reconcile **only** files carrying that marker — a hand-written `dependabot.yml` is
reported and left alone, never overwritten. **One narrow exception:** an `npm` lane on a text
`bun.lock` is a lane Dependabot refuses outright, so `convert-npm-lanes.sh` rewrites those lanes in
place — and only those — in a hand-written file too, as a plan item the user approves by name (see
"npm lanes on a text `bun.lock`" in §1).

**Ownership matching is deliberately wide: accept EITHER marker namespace — the current
`sassy-dog:` prefix and the pre-rename `ai-agent-skills:` prefix (plugin ≤ 2026.8.20) — paired
with ANY producer name this generator has ever emitted: `setup-deps` (current), `refresh-deps`
(plugin ≤ 2026.8.39), and `refresh-sassydog-deps` (plugin ≤ 2026.7.21).** A file is owned when its
marker matches:

```text
generated-by: (sassy-dog|ai-agent-skills):(setup-deps|refresh-deps|refresh-sassydog-deps)
```

All six namespace × producer-name combinations are owned. The plugin rename moved the namespace
*before* the colon; the two generator renames moved the name after it. This matters more here than
almost anywhere else in the plugin: the marker is committed **inside every consumer repo**, in
`.github/dependabot.yml` and each dependency workflow, so a matcher narrowed to the current
producer name would classify every pre-rename file as hand-written and refuse to reconcile it —
and it would fail *silently*, because the contract above is report-and-skip, not error.
**Normalise the marker to the current `sassy-dog:setup-deps` form on write** (expect a one-line
diff per file on a pre-rename repo's first re-run; that is the intended outcome, not drift).

## 1. Detect

Before rendering anything, classify each target file: marker matching the wide pattern above →
**owned**, reconcile it; no `generated-by:` marker at all → **hand-written**, report and skip.
Never narrow that probe to the current producer name — skipping a repo's own generated files
because they carry a superseded name is the silent-failure path this contract exists to prevent.

**Plugin root.** If the plugin-root placeholder in the command below reaches you unexpanded, do not run it and do not search for the script. Take the path in the `[Skill file: ...]` or `[Skill directory: ...]` line at the top of this skill and cut it at `/skills/setup-deps`: what comes before the cut is the plugin root. Write that absolute root into the command in place of the placeholder, then run it.

```bash
bash ${CLAUDE_PLUGIN_ROOT}/skills/setup-deps/scripts/detect-ecosystems.sh
```

Emits `{repo, ci_workflow, ecosystems{<eco>: {detected, lockfile_risk, directories[], why}},
present[], needs_lockfile_sync[], locations[], vendored_excluded{}, detect_failures[]}`. Evidence
is tracked repo files only, never what is installed locally.

`needs_lockfile_sync` is the field that decides whether this repo's Dependabot PRs can ever merge.
Read §3 before skipping it.

**`directories` is the field that decides whether Dependabot finds anything at all.** Dependabot
reads the manifest AT `directory:` and does not recurse, so an ecosystem detected in a
subdirectory and rendered at `/` is a lane pointing at nothing — valid YAML, zero PRs, no error
(issue #169). The probe therefore reports one directory per manifest, with three ecosystem-specific
collapses. Two are backed by a consumer repo's committed config: **gradle** folds modules into the
build root that holds `settings.gradle` (tailoredtip: `/app/android`, never `/app/android/app`) and
**cargo** folds `[workspace]` members into their workspace root (devcanopy: `/` and `/agent`, never
the nine `crates/*`). The third is backed by observed failures instead (issue #467): **bun** folds
workspace members into a root that holds a text `bun.lock` and whose `package.json` declares a
top-level `workspaces` (array form or `{"packages": [...]}`). A member is a directory whose path
under that root matches one of those globs and that carries no bun lockfile of its own — membership,
not ancestry, so a `package.json` the globs do not name keeps its lane. Globs follow Bun's syntax
(`*` stays inside one segment, `**/` is zero or more segments, `[ab]`, one level of `{a,b}`); every
`!` glob excludes after all positive globs whatever its list position, and a `!` glob's trailing `/**`
also matches zero segments — each undocumented point resolves toward keeping a lane. `**` is
honoured only as a whole path segment. A glob the translator cannot handle — for example nested
braces, extglob, an unterminated `[` or `{`, a class range whose ends are not both within one of `0-9`, `a-z` or
`A-Z` (`[.-0]`), an empty `{a,}` alternative, a `**` that is not a whole
segment, or any pattern the local `grep -E` refuses to compile — collapses nothing under that root
and is reported in `detect_failures`. A member-only PR never
rewrites the root lockfile, so it fails `bun install --frozen-lockfile` and cannot merge (what2wear:
seven red PRs, while the root entry's grouped PR passed). A repo with only the binary `bun.lockb` is
not bun at all — it stays npm + lockfile-sync, and its lanes do not collapse. npm, pub, nuget and
docker do **not** collapse — velovate's hand-written config lists every pubspec including a nested
one, every `.csproj` folder and every Dockerfile folder, and that is the coverage it wants. It also
listed every JS workspace member as an `npm` lane on its root text `bun.lock` until velovate#2400
folded them into one `bun` lane at `/`; those lanes were never evidence that per-member lanes merge
(see "npm lanes on a text `bun.lock`" below). An ecosystem
detected with an empty `directories` is reported in `detect_failures` and rendered as nothing;
never paper over it with `/`.

### npm lanes on a text `bun.lock` — convert before anything else, owned or not

**Dependabot's `npm_and_yarn` updater refuses a directory that has a `bun.lock` and no
`package-lock.json`, `yarn.lock` or `pnpm-lock.yaml`.** Every run of such a lane fails with
`misconfigured_tooling` ("Dependabot's `npm_and_yarn` ecosystem cannot update `bun.lock`. Set
`package-ecosystem: "bun"`…"), opens no PR, and turns nothing red anywhere a person looks. During
the deps-cadence rollout ([#509](https://github.com/Sassy-Dog/skills/issues/509)) setup-deps ran in
qr-ninja, francisco and velovate and left exactly those lanes in place for two to four weeks. Two
things let it: all three `dependabot.yml` files were hand-written, so the report-and-skip contract
never read a lane; and this skill still called "a repo deliberately kept on grouped npm + sync" a
valid stance, so qr-ninja's owned `dependabot-bun-lockfile.yml` was re-rendered to keep a dead lane
company. That stance is gone: a text `bun.lock` is always the native `bun` ecosystem. Run the
converter on every `dependabot.yml`, owned or hand-written, **before** the divergence check below:

```bash
bash ${CLAUDE_PLUGIN_ROOT}/skills/setup-deps/scripts/convert-npm-lanes.sh \
  --out /tmp/dependabot.converted.yml
```

It applies the renderer's own rule (`bun_cover_root` in `lib-ecosystems.sh`, the bun collapse of
"directories" above), so it folds exactly the lanes a fresh render would fold:

- `CONVERTED npm 'D' -> bun 'D'` — `D` holds a text `bun.lock`. Only the `package-ecosystem:` value
  changes; groups, `ignore:`, labels, commit-message prefix, schedule, cooldown and comments are the
  entry's own lines and stay.
- `COLLAPSED npm 'M' -> bun 'R'` — `M` is a workspace member of the text-`bun.lock` root `R`. The
  member's `ignore:` rules are carried into `R`'s lane, once; its other keys are dropped and the
  line says so. With no lane at `R`, the first member lane is retargeted there instead.
- `OBSOLETE <workflow>` — a `bun.lock` sync workflow whose install root now holds a text
  `bun.lock`. It has nothing left to sync and still mints the org App token on every Dependabot
  `package.json` PR. **Owned: delete it in this run** — this generator no longer renders it there.
  **Hand-written: deleting it is a plan item the user approves by name.**
- `STALE dependabot-auto-merge.yml` — the gate conditions on `package-ecosystem` and never names an
  ecosystem `dependabot.yml` has (a hand-written `npm_and_yarn` gate holds every `bun` PR for a
  human). An owned one is re-rendered on every run anyway; the v4 template conditions on no
  ecosystem. A hand-written one is replaced by the template render as a plan item approved by name.
- `REFUSED …` (exit `1`, nothing written) — an `npm` `directories:` list naming a covered directory,
  an `npm` entry whose list item does not start with `package-ecosystem:`, a member rule that
  cannot be appended without mixing indents, or a directory or workflow name outside a conservative
  charset (`/[A-Za-z0-9._@+/-]*`, no `..`). Paths come from the target repo and are untrusted; the
  script never places them in a sed/awk program and refuses rather than escaping them. Fix the committed file by hand,
  then re-run.

Carry every finding line into the run report verbatim, whether or not the change is applied —
"would convert" is as loud as "converted". `NO-OP …` is the one-line clean result, and the output
file is then byte-identical to the committed one. A binary `bun.lockb`-only directory is not
covered: it stays npm + sync, and its sync workflow is never `OBSOLETE`.

What the converter produced is applied differently by ownership:

- **Owned file:** use `/tmp/dependabot.converted.yml` wherever this skill says
  `.github/dependabot.yml` as an *input* — `--keep-ignores-from`, `--compare-to` and the cooldown
  read below. Forgetting this fails closed: `--compare-to` reports the dead lane as `DIVERGED` and
  names this script.
- **Hand-written file:** the converted file **is** the proposed change, and the only edit this skill
  makes to a hand-written `dependabot.yml`. Show its diff in the plan; write it only on approval.

The converter cannot see a repo's other consumers of the old lane. After converting, check the
three the hand fixes needed (qr-ninja#919, velovate#2400): a script or gate that finds the
Dependabot entry or PR by its `npm` ecosystem, and a CI install loosened for `dependabot[bot]` that
only existed for the npm + sync pairing (`bun install` without `--frozen-lockfile` — make it frozen
again). Comments that still say `npm` are the third; the first command finds most of them:

```bash
git grep -nE "package-ecosystem.{0,12}npm" -- ':!.github/dependabot.yml'
git grep -nE 'bun install *$' -- .github/workflows
```

Bun security updates are not supported upstream (version updates only), and the npm path no longer
delivers them on a text-`bun.lock` root either, because the npm updater refuses the directory. A JS
advisory there surfaces as an alert only: fix it by hand, or let `deps-cadence` pick it up when the
patched version is in range.

### The diverged-but-owned case

Before reconciling an owned `dependabot.yml`, render the fresh one (§3) and compare it with what
is already committed:

```bash
bash ${CLAUDE_PLUGIN_ROOT}/skills/setup-deps/scripts/render-dependabot.sh \
  --detect-json /tmp/deps.json --keep-ignores-from .github/dependabot.yml --cooldown bun=7 \
  --out /tmp/dependabot.new.yml
bash ${CLAUDE_PLUGIN_ROOT}/skills/setup-deps/scripts/validate-dependabot.sh /tmp/dependabot.new.yml \
  --compare-to .github/dependabot.yml --cooldown bun=7
```

**Always pass `--keep-ignores-from .github/dependabot.yml` when re-rendering an owned file.** It
carries every `ignore:` rule the committed file declares into the same (ecosystem, directory) lane
of the render, verbatim and with the comments above it, without duplicating a rule the template
already renders there (the npm/bun semver-major hold). Hand-added holds cannot be derived from the
repo, and the committed file is their only record: what2wear's bun lane carries 11 Expo SDK and
React holds (what2wear#244, what2wear#257) whose loss once let a minor/patch group break its mobile test
harness (what2wear#238). The renderer refuses the carry rather than doing part of it when a rule's
lane is not in the render, when a rule is a flow-form `ignore: [...]`, or when it is indented
differently from the template's six spaces. Fix the committed file or stop; never edit the render.
Carrying is a no-op on a file with no hand-added rules, so the flag is always safe to pass.

The `--cooldown bun=7` above stands for every cooldown the committed file already carries: the
request is not stored anywhere but that file, so read each ecosystem's `cooldown:` /
`default-days:` from `.github/dependabot.yml` and pass it as `--cooldown ECOSYSTEM=DAYS` to **both**
the render and this validate. Omit the flag when the committed file carries no cooldown.

Any lane the existing file declares that the fresh render does not is printed as `DIVERGED` and
fails the run. So is every `ignore:` rule the existing file declares for a lane that the render
does not reproduce exactly, one `DIVERGED` line per rule. A rule's identity is its whole content
(`dependency-name`, `update-types`, `versions`), so a narrowed rule counts as dropped. The likeliest
cause is a forgotten `--keep-ignores-from`. To retire a hold deliberately, remove it from the
committed file as its own reviewed change, then re-render; there is no flag that waves a dropped
rule through. So is a `cooldown:` the existing file carries that the fresh render lacks, reported
as `DROPPED`; the likeliest cause is a forgotten `--cooldown`, not a hand-added block. A cooldown
the render carries at a different value is reported as `CHANGED`. Both are covered under "Changing
or removing a cooldown" below. **A lost lane is the stop signal, not a formality.** A file stamped
`template-version: N` whose content a fresh render no longer reproduces is the most dangerous
state this generator has: the matcher says "mine, reconcile it", the render quietly drops lanes
the repo depends on, and nothing errors — tailoredtip sat in exactly that state with four
correctly-directed lanes under a v2 marker. Report the dropped lanes to the user and stop; do not
overwrite, and do not "fix" it by re-stamping the marker, which only launders a diverged file as
current.

**A vendored example manifest is not a project.** Scaffolder templates, test fixtures and sample
projects commit real-looking manifests, and an unfiltered path match counts them as evidence: a
scaffolding `templates/package.json` whose fields are literally `{{PROJECT_ID}}` once made this
probe report `npm: detected` on a repo with no npm project at all. `dependabot.yml` then gets an
ecosystem block for a directory that is not a project, and Dependabot either opens PRs against a
placeholder or silently does nothing — the render is otherwise correct, so nothing surfaces the
mistake. The probe therefore drops these paths from the corpus **before** any ecosystem test runs:

```text
(^|/)(templates?|fixtures?|__fixtures__|testdata|test-?data|examples?|node_modules)(/|$)
```

Two properties to preserve if you touch it:

- **Exclude by directory NAME, never by depth.** That is what keeps the `(^|/)` anchoring intact —
  `packages/web/package.json` is still detected (the workspaces monorepos in this org depend on
  it) while `templates/package.json` and `packages/web/__fixtures__/package.json` are not.
- **Path convention beats content-sniffing.** A fixture manifest can be perfectly valid JSON and
  still not be a project, so parsing it would not help. The assumption this rests on: anything
  genuinely built from those directories also has a real manifest outside them. A repo that
  violates it — a real app living only under `examples/` — needs the ecosystem added by hand.

`vendored_excluded` reports `{count, pattern}` so the filter is visible rather than silent; a
detection that quietly drops files is the same class of problem as the one it fixes. When a count
looks wrong, list what went: `git ls-files | grep -E '<pattern>'`.

## 2. Confirm the merge gate

Auto-merge is only safe behind a required check. Probe both — legacy branch protection and rulesets
are different APIs, and a repo protected by a ruleset returns 404 from the protection endpoint,
which reads as "unprotected" if you only ask one:

```bash
gh api "repos/${REPO}/branches/${BRANCH}/protection" --jq '.required_status_checks.checks[]?.context'
gh api "repos/${REPO}/rulesets" --jq '.[] | select(.enforcement=="active") | .name'
```

**Read the HTTP status, not the empty stdout — the protection probe has three outcomes, not two.**
A failed `gh api` prints the code on stderr (`gh: Branch not protected (HTTP 404)`); when a wrapper
swallows that line, force the status into view by re-running the same call with `--include` and
taking the first line of output.

| Response | Means | What it changes about the advice |
| --- | --- | --- |
| `200` | Legacy branch protection exists | read the required contexts off the response |
| `404` | No *legacy* protection — a ruleset may still gate the branch | ask the rulesets probe before concluding anything |
| `403` | The plan does not offer protection **at all** | there is nothing to enable; stop recommending a gate |

`403` is what a **private repo on a free personal account** returns, and it comes back from *both*
probes — branch protection and rulesets alike require GitHub Pro or a public repo. Never fold it
into `404`: `404` means "you could enable this", `403` means "you cannot, so this skill's refusal to
render the auto-merge workflow is the only enforcement there will ever be." Reported as a `404`, it
turns into advice the account cannot act on.

### The second precondition: repo visibility

**A merge gate is necessary but NOT sufficient. Probe visibility before classifying — it can veto
every arm below.**

```bash
gh repo view "${REPO}" --json visibility --jq .visibility
```

`public` → **do not render ANY of the App-token workflows**, whatever the gate says:
`dependabot-auto-merge.yml`, `dependabot-bun-lockfile.yml`, `dependabot-pod-lockfile.yml`, and the
`deps-cadence.yml` pair. `render-cadence.sh` enforces its half itself: `--visibility public` exits
`3` before reading anything else. Dependency automation for public repos runs from
`Sassy-Dog/platform` instead, where the App key stays at `private` visibility
([Sassy-Dog/platform#1054](https://github.com/Sassy-Dog/platform/issues/1054)).

**The precondition belongs to the credential, not to the auto-merge workflow.** All four mint a
GitHub App token from the same two org secrets, and org secrets at `private` visibility (= private +
internal) **exclude public repos** — in the Actions store *and* the Dependabot store alike. Rendered
anyway, `secrets.*` resolves to the empty string and `create-github-app-token` fails, but not until
that repo's next Dependabot PR (or, for `deps-cadence`, the 1st of the next month) — days or weeks
later, as an auth error that looks unrelated to the render that caused it. Scoping this rule to auto-merge alone is what shipped the identical failure
through two other doors ([#186](https://github.com/Sassy-Dog/skills/issues/186)).

The two lockfile templates are the **worse** case, and the ordering is worth noticing:
`dependabot-auto-merge` deliberately never checks out ("no checkout. PR code never executes here"),
while both lockfile templates `actions/checkout` the **PR head SHA** and run package-manager code on
it. Since template versions 12 (bun) and 7 (pod) they do that in a job that holds no secret and never
mints the credential; a second job on a fresh VM runs no package manager, validates the patch the
first uploaded, and only then mints and pushes (see "Credential-bearing workflows that run
package-manager code" below). They are hard-gated to `dependabot[bot]`, bun runs `--ignore-scripts`,
and since [#232](https://github.com/Sassy-Dog/skills/issues/232) the token is never handed to
`checkout` — `persist-credentials: false`, no `token:`, and the push authenticated from its own
step `env:`. Before that restructuring the two templates carrying the most surface were the two
without the precondition.

Report the skip and its reason; per this skill's report-and-skip contract, a skipped file is a
reported outcome, never a silent omission. **For the two lockfile templates the report must also
carry the consequence and the manual path**, because unlike auto-merge — which had run zero times in
sixty and was simply dropped — losing lockfile sync breaks the very thing the template exists for:

> `SKIPPED dependabot-bun-lockfile.yml` — repo is public, so `PLATFORM_WRITER_APP_*` cannot resolve
> here (#178). **Consequence:** every npm-path Dependabot PR will fail a frozen-lockfile CI install
> and cannot merge. **Workaround:** regenerate the lockfile locally on the PR branch and push it,
> per PR — this is the answer for public repos, not a stopgap (see below).

### The manual path IS the answer for a public repo — deliberate non-automation

Decided in [#190](https://github.com/Sassy-Dog/skills/issues/190). **A public repo
regenerates its lockfile by hand on the PR branch. Do not automate it, and do not invent a
substitute credential to fill the gap.**

This is a decision, not an unfinished item, and it should not read as one. Automating it requires a
**write-capable credential living inside a public repo**, and every route there is worse than the
manual push:

- **`GITHUB_TOKEN`** — ruled out twice over. See the trap immediately below for the first reason;
  the second is that a `GITHUB_TOKEN` push lands as `github-actions[bot]`, which does **not**
  re-trigger CI on the new commit. The lockfile would be fixed on a PR whose checks never re-run,
  so a human is still required — automation that does not remove the human is not automation.
- **Re-scoping the org secrets to `all` visibility** — widens `PLATFORM_WRITER_APP_*` to every
  public repo in the org to serve one, inverting the `private`-visibility default deliberately.
- **A PAT** — a standing credential in a public repo, on a workflow that checks out the PR head ref.

**If the manual cost ever genuinely bites**, the one acceptable route is a **dedicated App installed
only on that repo** with `contents: write`, its credentials held as **repo-level Dependabot secrets**
(not org). That keeps the blast radius to the single repo. Take that route only when a real repo is
paying the cost — not pre-emptively.

Do not reach for a `GITHUB_TOKEN` variant as a consolation prize without testing it first: workflows
triggered by Dependabot's `pull_request` get a **read-only** `GITHUB_TOKEN` and are served from the
Dependabot secret store, not Actions, so the naive swap fails for a second, different reason.

The `private`/`internal` case falls through to the gate classification below, unchanged.

Classify into exactly one:

- **merge queue** → render the `MERGE_QUEUE` arm (plain `--auto`, no method flag; `--merge-gate merge-queue` to `render-auto-merge.sh`). This is the
  only arm that also renders the `deps-cadence` pair: it enqueues with plain `gh pr merge --auto` (no method flag; bound to the gated head with `--match-head-commit`)
  too, so `render-cadence.sh --merge-gate` declines (exit `3`) every other classification. Both
  workflows arm auto-merge only after **every** check on the PR head has passed, not just the
  required ones (see "The all-checks gate" below).
- **required checks, no queue** → render the `DIRECT_MERGE` arm (`--merge-gate direct`), and confirm
  `allow_auto_merge` is on (`gh api repos/${REPO} --jq .allow_auto_merge`); enable it if not.
  The arm chooses its merge method at run time from the repo's allowed set (squash, then merge,
  then rebase) and fails without merging if that cannot be read or nothing is allowed, so the
  render carries no method fact.
- **no gate at all** → **do not render the auto-merge workflow.** Render `dependabot.yml`, plus any
  lockfile-sync workflow that its own preconditions still allow — **the visibility veto above
  applies here too**, so a public repo gets `dependabot.yml` alone. Tell the user the repo needs a
  gate first. With no required
  check, `--auto` merges immediately and the review gate is imaginary.
  **`403` lands in this arm too, but for the opposite reason** — not "has not enabled a gate" but
  "cannot". Same behaviour, different report: say the plan offers no gate at all, that the missing
  auto-merge workflow is therefore permanent rather than pending, and that reviewing Dependabot PRs
  by hand is the enforcement. Do not hand that repo an "enable a required check first" follow-up.

## 3. Render

Substitute `{{FACT}}` values and delete the `# {{IF:FLAG}}` / `# {{ENDIF}}` blocks that do not
apply. Never hand-edit a rendered file to fix a bug; fix the template and re-render.

**`dependabot.yml` is rendered by script, and VALIDATED AFTER RENDER — it is no longer valid by
construction.** `dependabot.yml.template` (v5, or v6 when a cooldown is requested) repeats a block
per (ecosystem, directory) pair, which deletion alone cannot express, so the old static guarantee
is gone here on purpose. What replaced
it is stronger: the render is parsed and every emitted `directory:` is asserted to hold the
manifest it claims. The old guarantee never caught the bug that forced the change — a v2 render was
always valid YAML, it just pointed at directories with no manifests. (`setup-hooks` keeps its
deletion-only invariant; it has no per-location repetition and needs none.)

```bash
bash ${CLAUDE_PLUGIN_ROOT}/skills/setup-deps/scripts/detect-ecosystems.sh > /tmp/deps.json
bash ${CLAUDE_PLUGIN_ROOT}/skills/setup-deps/scripts/render-dependabot.sh \
  --detect-json /tmp/deps.json --out /tmp/dependabot.new.yml
bash ${CLAUDE_PLUGIN_ROOT}/skills/setup-deps/scripts/validate-dependabot.sh /tmp/dependabot.new.yml
```

**`dependabot-auto-merge.yml` is rendered by script too.** `render-auto-merge.sh` keeps the one
merge-strategy arm §2 chose and drops the other, strips the template header, and selects either the
default polling mode (`dependabot-auto-merge.template.yml`, setting `GATE_MINUTES`) or the opt-in
event-driven mode (`--on-workflow-run`, rendering `dependabot-auto-merge-event.template.yml`).
Prefer `--on-workflow-run <workflow-name>` (repeatable once per PR CI workflow) for repos with slow
PR CI so a hosted runner is not held idle for `GATE_MINUTES`; fast-CI repos keep the polling default.

```bash
bash ${CLAUDE_PLUGIN_ROOT}/skills/setup-deps/scripts/render-auto-merge.sh \
  --merge-gate merge-queue|direct --out-dir /tmp/auto-merge \
  [--on-workflow-run "<workflow-name>" ...] [--polling] \
  [--compare-to .github/workflows/dependabot-auto-merge.yml] \
  [--cadence-impl .github/workflows/deps-cadence-impl.yml] \
  [--gate-minutes N]
```

Pass `--compare-to` and `--cadence-impl` whenever those files are committed (a first render has
neither). On a flagless re-render with `--compare-to`, a committed event-driven workflow carries its
`on.workflow_run.workflows` list forward automatically (ignoring `--cadence-impl`'s `GATE_MINUTES`);
pass `--polling` to revert to polling mode, and `--gate-minutes` cannot be combined with
`--on-workflow-run` (or an event-driven `--compare-to` without `--polling`). The script prints a
JSON summary (`mode`, `merge_arm`, `gate_minutes`, `gate_minutes_source`, `trigger_workflows`,
`file`) and writes `dependabot-auto-merge.yml` into the out dir only when every check passes; any
problem is exit `1` with nothing written. Put the summary in the plan.

**Why the github-actions group is minor/patch only.** Every version-updates group the template
declares carries `update-types: ["minor", "patch"]`, the github-actions `actions` group included
(since v5). fetch-metadata reports a grouped PR's **highest** update-type, and the auto-merge
workflow enqueues only an explicit semver-minor or semver-patch. So one Actions major in a group
with no `update-types` held the whole weekly group for a human, and the minor and patch bumps riding
with it stalled (velovate#2391 and qr-ninja#914 were fixed by hand). With the restriction, a major
falls outside the group and arrives as its own ungrouped PR, which a human reviews. github-actions
deliberately carries **no** semver-major `ignore:` (npm and bun do): an Actions major should still
be proposed, just never grouped. `test-dependabot-render.sh` fails a render whose version-updates
group lacks the restriction.

**Optional per-ecosystem cooldown.** `dependabot.yml` can carry Dependabot's release-age buffer on
chosen ecosystems: pass `--cooldown ECOSYSTEM=DAYS` (repeatable, one per ecosystem, DAYS an integer
1..90) to **both** scripts. It cannot be derived from the repo, so ask the user which ecosystems want
one; absent the flag, nothing is rendered. Example, a 7-day cooldown on routine Bun version updates
(the first consumer, brewslate#112):

```bash
bash ${CLAUDE_PLUGIN_ROOT}/skills/setup-deps/scripts/render-dependabot.sh \
  --detect-json /tmp/deps.json --cooldown bun=7 --out /tmp/dependabot.new.yml
bash ${CLAUDE_PLUGIN_ROOT}/skills/setup-deps/scripts/validate-dependabot.sh /tmp/dependabot.new.yml \
  --cooldown bun=7
```

It renders `cooldown:` / `default-days: N` on **every lane of that ecosystem** (a `bun` request
covers each bun directory) and on no other entry, and the file header gains a paragraph saying so.
Dependabot applies `cooldown` to **version updates only**, so security updates still arrive at once
and the security groups are untouched. Only `default-days` is supported; `semver-*-days`, `include`
and `exclude` are not rendered. The request is refused, never silently dropped, when DAYS is not
1..90, an ecosystem is named twice, or the ecosystem has no lane in the render. The validator
accepts a `cooldown:` only where the same `--cooldown` request says so and fails any other (a
hand-added one, a different value, a lane missing it, extra keys). Both scripts parse the request
through one shared function in `lib-ecosystems.sh`, so they refuse the same input. The cooldown is
purely additive: a render with no request carries none of it and stamps `template-version: 5`, and
a cooldown render adds only the `cooldown:` blocks and their header paragraph and stamps
`template-version: 6`, both set by the renderer. (The pair was 3 and 4 until v5 made the
github-actions group minor/patch only; see "Why the github-actions group is minor/patch only"
below. A v5 render of a repo differs from its v3 render by that one line, the stamp and comment
text, and nothing else.)

**Re-rendering keeps the cooldown only if you carry it.** The request is not stored in the repo;
the committed `.github/dependabot.yml` is its only record. Before any re-render, read each
ecosystem's `cooldown:` / `default-days:` from that file and pass it as `--cooldown ECOSYSTEM=DAYS`
to both scripts. Forgetting it fails closed: the validator reports the dropped cooldown as
`DROPPED`, naming the forgotten flag, and never writes a file that strips it. Hand-added `ignore:`
rules have the same single record and the same fail-closed check: pass `--keep-ignores-from
.github/dependabot.yml` to the render (see "The diverged-but-owned case" in §1).

**Changing or removing a cooldown is a deliberate plan item, not drift.** Put it in the plan the
user approves (`bun` 7 days to 14, or `bun` cooldown removed), then run the sequence below. The
`--change-cooldown ECOSYSTEM` flag is the explicit acknowledgement that the committed cooldown for
that one ecosystem is meant to differ; it is accepted only with `--compare-to`, only for an
ecosystem whose committed cooldown the render really changes or drops, and it waves through nothing
else. A forgotten `--cooldown` has no such acknowledgement, so it keeps failing. Example, brewslate's
`bun` 7-day cooldown:

```bash
# Change 7 -> 14: the NEW value goes to render and validate; the acknowledgement goes to validate.
bash ${CLAUDE_PLUGIN_ROOT}/skills/setup-deps/scripts/render-dependabot.sh \
  --detect-json /tmp/deps.json --cooldown bun=14 --out /tmp/dependabot.new.yml
bash ${CLAUDE_PLUGIN_ROOT}/skills/setup-deps/scripts/validate-dependabot.sh /tmp/dependabot.new.yml \
  --cooldown bun=14 --change-cooldown bun --compare-to .github/dependabot.yml

# Remove: no --cooldown for bun at all; the acknowledgement is what permits the drop.
bash ${CLAUDE_PLUGIN_ROOT}/skills/setup-deps/scripts/render-dependabot.sh \
  --detect-json /tmp/deps.json --out /tmp/dependabot.new.yml
bash ${CLAUDE_PLUGIN_ROOT}/skills/setup-deps/scripts/validate-dependabot.sh /tmp/dependabot.new.yml \
  --change-cooldown bun --compare-to .github/dependabot.yml
```

A run that reports `CHANGED` or `DROPPED` for an ecosystem the user did not ask to touch is the
forgotten-flag case: re-render with the committed value instead of adding `--change-cooldown`.

**A newly detected lane is a plan item, not drift.** `--compare-to` fails a render that adds an
(ecosystem, directory) pair the committed file lacks (`DIVERGED: this render adds <eco> '<dir>'`),
because a repo's deliberate absence of a lane (a root `bun.lock` with no per-workspace bun lanes) is
otherwise unprotected. Put the lane in the plan the user approves; only after they confirm it, pass
`--accept-added-lane ECOSYSTEM:DIRECTORY` (repeatable, e.g. `bun:/web`) to the validator. It needs
`--compare-to`, accepts exactly that one pair, and is refused for a pair the render does not add. The
`convert-npm-lanes.sh` flow needs no flag: its converted file, passed as `--compare-to`, already
holds the `bun` lane.

**Never write a render the validator rejected**, and never "fix" a rejection by editing the output:
a failing lane means the derivation is wrong, so fix `lib-ecosystems.sh` and re-render. The two
lockfile-sync workflow templates stay hand-rendered — they carry no per-location repeat.
`render-auto-merge.sh` renders `dependabot-auto-merge.yml` (above) and `render-cadence.sh` the
`deps-cadence` pair (below).

Every template already carries the current `generated-by: sassy-dog:setup-deps` marker, so a
render normalises a pre-rename file's marker for free — keep the template's marker line verbatim
rather than preserving whatever the existing file carried. Leave each template's
`template-version` alone. The one exception is `dependabot.yml`, whose stamp the renderer sets: 5, or 6
when a cooldown is rendered (`BASE_VERSION` / `COOLDOWN_VERSION` in `render-dependabot.sh`). A
content change to that template moves **both**, to the next unused pair, since every render
changes whether or not it carries a cooldown. Otherwise move a stamp only when the template's *content* changed. The
producer rename is an identity change, and the stamp should not move for it. **A bump does not trigger anything** —
measured while shipping [#316](https://github.com/Sassy-Dog/skills/issues/316): no script
reads `template-version`, and re-render is decided *solely* by the `generated-by:` ownership
matcher, so a marker-owned file is reconciled on any run regardless of its stamp and a marker-less
one is skipped regardless of its stamp. The stamp is provenance that rides along on a re-render,
never a trigger for one. **Nothing compares a consumer's committed version to the shipped one**, so
consumer drift is invisible from here — that is why a template change rolls out as one issue per
consumer repo rather than by waiting for re-runs.

Facts: `{{APP_DIR}}`, `{{PKG_DIR}}`, `{{FLUTTER_VERSION}}` (keep in lockstep with the
release workflow; pod only), and for `lockfile-sync-bun` the bun pin (`{{BUN_VERSION_FILE}}` under `BUN_PIN_FILE`,
or `{{BUN_VERSION}}` under `BUN_PIN_LITERAL`; keep exactly one arm). `{{APP_DIR}}` is the Flutter app directory relative to the repo root — `app` for
tailoredtip, `apps/mobile` for velovate, `.` for a root-level app. It replaces the pod template's
v1 `{{PUBSPEC_PATH}}`/`{{IOS_DIR}}` facts: all three named points on the same directory, and
overlapping facts that must agree will eventually disagree — every pubspec/Podfile path now
derives from the one fact. Render rules are in the template header: a nested app substitutes the
token and deletes only the `# {{IF:NESTED_APP}}` marker comments; a root-level app deletes those
blocks wholesale and collapses each `{{APP_DIR}}/` prefix to nothing (a `./` prefix would break
the `on.paths` filter), which keeps root renders byte-identical to v1 output.

**Hand-render precondition for `{{PKG_DIR}}` and `{{APP_DIR}}`: refuse, and report why, a directory
containing a `..` segment or any character that is neither in `[A-Za-z0-9._@,~/ -]` nor non-ASCII.** An allowlist, not a growing
denylist, because the directory is substituted into several places that each treat different characters
specially: the `on.paths` filter entries (bun's `'<dir>/**/package.json'`; pod's
`'<dir>/pubspec.yaml'`), the `working-directory:` lines (bun's two, pod's two), job 1's diff pathspec
(`-- '<dir>/…'`), and the validators' `allowed=` string (bun) or array (pod). In the `on.paths`
entries, `+` and a leading `!` change how the filter reads the entry. In the pathspec, which is
glob-matched (it carries no `:(literal)`), `*`, `?` and `[` match other files, `\` is an fnmatch
escape (the pathspec `'a\b/bun.lock'` also matches `ab/bun.lock`), and a leading `:` is pathspec
magic. A `'` breaks the single-quoted shell strings. `@`, `,` and `~` are inert at every one of those
sites, so scoped roots such as `packages/@acme/ui` are allowed (the lane-directory charset admits `@` too).
There is no render script to refuse at, so the renderer (you) stops here. Spaces and non-ASCII are
allowed; `--numstat -z` handles the non-ASCII paths git would otherwise C-quote. Job 1's pathspecs are intentionally not `:(literal)`: refusal
is the single strategy.

`{{PKG_DIR}}` is the same shape one template over: the **bun install root** for
`lockfile-sync-bun` — the directory holding the `package.json` + `bun.lock` that workflow syncs
(`web` for tailoredtip, `.` for qr-ninja), with the identical nested-vs-root render rule
(`# {{IF:NESTED_PKG}}`, `{{PKG_DIR}}/` collapsing to nothing at the root, so a root render stays
byte-identical to v5's `'**/package.json'` trigger). v5 assumed the root outright, which is why
tailoredtip's copy is hand-tuned: reconciling it to v5 would have pointed `bun install` at a
directory that does not exist and fired the workflow on `scripts/package.json`, which its body
cannot handle. **One rendered workflow per install root** — a repo with two independent
`bun.lock` files needs two, each owning its own lockfile.

**No template takes a runner fact.** `lockfile-sync-bun` has hard-coded `runs-on: ubuntu-latest` on
both of its jobs since template version 11 (#528), as `dependabot-auto-merge` has since version 5 and
`deps-cadence` always has, because it runs bun on PR-authored manifests and the App token pushes the
result (see "Credential-bearing workflows that run package-manager code" below). Version 12 splits it
into two jobs so bun never shares a VM with the token, and drops the cache; version 13 leases the
push to the head SHA; version 14 reads `--numstat -z`, so an install root whose path git C-quotes
(non-ASCII, or a `"` or `\` a hand render would refuse first) validates instead of being rejected; the record is split by hand rather
than by `read`'s IFS, which would trim a leading or trailing tab from the path. Its bun is `oven-sh/setup-bun` at
the **repo's own pin**. The derivation is `render-cadence.sh`'s `derive_setup_pin`, and a hand render
follows it exactly, first match wins:

1. CI's `bun-version-file:` renders `BUN_PIN_FILE` (the file must be tracked and name an exact `X.Y.Z`;
   a value under the `path:` of a checkout of this repository names the tracked file beneath it, see
   the toolchain rule in "The monthly lockfile refresh").
2. Otherwise CI's literal `bun-version:` renders `BUN_PIN_LITERAL` (it must be exact; a CI pin bump
   then needs a re-render).
3. Otherwise the first of `.bun-version`, `.tool-versions`, `package.json` (`packageManager`
   `bun@X.Y.Z`) that pins bun renders `BUN_PIN_FILE`. A file that does not mention bun is skipped; one
   that pins it inexactly stops the render.

All of these paths are relative to the **repo root**, whatever `{{PKG_DIR}}` is: the fallback files are
never read inside a nested install root. When CI sets both a file and a literal, names two different
values, or pins a floating or inexact version (`latest`, `1.3.x`), or when **no pin source exists at
all**, the agent stops and reports; it never renders a guess. The image's `bun` is never used. There
is **no cache of any kind** (no `actions/cache`, and every setup action's built-in cache disabled):
the fleet's warm install cache went with the fleet, and a cache save under
`pull_request_target` would land in the default-branch cache scope from an install of the PR head's
lockfile (cache poisoning), so every run is a cold install. `oven-sh/setup-bun` saves its own
`bun-<hash>` entry after the job unless `no-cache: true` is set, so both of its steps (one per pin arm)
set it (version 15, [#551](https://github.com/Sassy-Dog/skills/issues/551)). That departs from #515's "`actions/cache`
keyed on `bun.lock`" decision on purpose; the workflow fires only on Dependabot PRs, where a cold
install is acceptable.

`lockfile-sync-pod` takes no runner fact either, since template version 7
([#529](https://github.com/Sassy-Dog/skills/issues/529)): its first job, the only one that needs
macOS, hard-codes `runs-on: macos-latest` (a GitHub-hosted runner, about ten times the minutes of
Linux, an accepted cost recorded on [#515](https://github.com/Sassy-Dog/skills/issues/515) because the
workflow fires only on Dependabot pub PRs), and the job that holds the token runs on
`ubuntu-latest`. Flutter comes from `subosito/flutter-action` at `{{FLUTTER_VERSION}}`; CocoaPods
comes from the macOS image and is **unpinned**, so the `pod` that writes `Podfile.lock` moves with
image updates. No rendered workflow names a self-hosted label, and a render never writes one.

**The lockfile trap — the single most important thing this skill exists for.** Dependabot updates a
manifest but writes only the lockfile formats it supports; CI running a frozen-lockfile install then
rejects every PR it opens. One repo in this org merged **0 of 20** npm PRs that way before deleting
the ecosystem to stop the noise. The bun half of that trap is closed by default now: Dependabot's
native `bun` ecosystem (GA 2025-02) reads and rewrites the text `bun.lock` itself (bun >= 1.1.39),
so a bun repo renders the `bun` block and no sync workflow. The npm + `lockfile-sync-bun` pairing
survives only as the legacy fallback for a binary `bun.lockb`, which no ecosystem writes. It is no
longer a choice for a text `bun.lock`: the npm updater now refuses that directory outright, so an
npm lane there opens nothing at all — version or security — and its sync workflow has nothing to
sync (see "npm lanes on a text `bun.lock`" in §1). An earlier version of this paragraph kept the
pairing alive for "a repo that deliberately stays on grouped npm" and for security PRs arriving via
the npm path; both reasons died with that refusal, and keeping them is how three repos' JS lanes
stayed dead through a setup-deps run. CocoaPods is the trap in full force: Dependabot has no cocoapods ecosystem at all, so the
pod sync workflow is never optional there — without it the security PRs are dead on arrival and the
alerts stay open.

**Pod-template precondition — a tracked Podfile is necessary but not sufficient.** Render
`lockfile-sync-pod` only when the app's `ios/Podfile.lock` is itself tracked; check with
`git ls-files -- "<app-dir>/ios/Podfile.lock"` (empty output = gitignored or untracked). A repo
that gitignores the lock (tailoredtip: release builds regenerate it every run, so it is a build
artifact there, not a committed version pin) has nothing to sync. Before template version 7 the
rendered workflow hard-failed on it (`git add` of an explicitly-ignored path exits 1 under `bash -e`:
the tailoredtip#252 field report); the patch is now `git diff HEAD` over the two lockfile paths, which
never sees an untracked file, so it no longer fails, but it would regenerate a `Podfile.lock` it can
never push and spend macOS minutes doing it on every pub PR. Gitignored `Podfile.lock` → **do not
render**; record in the run report why the pod workflow was skipped, so the next refresh skips it
deliberately instead of shipping a workflow that does nothing. If the repo later wants a committed pod pin (velovate's posture), tracking
the lock is the prerequisite change — the template becomes renderable the moment it lands.

### The monthly lockfile refresh (`deps-cadence`)

Dependabot proposes version updates; nothing refreshes a lockfile **within** its declared ranges
unless something runs the package manager. `deps-cadence` does that once a month (09:00 UTC on the
1st, plus `workflow_dispatch`) and opens one PR, `chore(deps): monthly lockfile refresh YYYY-MM`,
which it enqueues once every check on the PR head is green (see "The all-checks gate" below). It is two files, rendered together and owned together (plus an optional third,
`deps-cadence-codegen.yml`, below):

- `deps-cadence.yml` — **thin trigger only**: the `schedule:`, `workflow_dispatch` and a call to
  `./.github/workflows/deps-cadence-impl.yml`, passing exactly the two App secrets. It carries no
  facts and is identical in every repo. A `schedule:` is attributed to whoever last touched its
  file, so a third-party `uses:` here would let a Dependabot bump re-attribute the cron to
  `dependabot[bot]`, and the schedule would stop firing silently.
- `deps-cadence-impl.yml` — every real step, in three jobs (see "Credential-bearing workflows" below
  for why they are separate). The refresh is one `run:` looping over an env line such as
  `LANES: "bun:/web bun:/scripts pub:/app"` with one `case` arm per ecosystem: `bun update`
  (`bun update --recursive` when the lane's `package.json` declares `workspaces`, since a plain
  `bun update` at a workspace root moves only the root's own dependencies), `npm update`,
  `flutter pub upgrade`, `cargo update`. Other detected ecosystems (gradle, nuget, docker,
  github-actions, cocoapods, …) have no refresh command and are listed in the file header as a
  deliberate absence.

```bash
gh repo view --json visibility --jq .visibility          # → --visibility
bash ${CLAUDE_PLUGIN_ROOT}/skills/setup-deps/scripts/render-cadence.sh \
  --detect-json /tmp/deps.json --visibility "$VISIBILITY" --merge-gate merge-queue \
  --out-dir /tmp/cadence [--compare-to .github/workflows/deps-cadence-impl.yml] \
  [--codegen-command CMD --codegen-toolchain TOOL --codegen-globs "GLOB GLOB"]   # all three, or none
  [--keep-codegen]   # only to leave an owned codegen workflow as-is, see "Owned and unmanaged"
  [--gate-minutes N]   # the all-checks gate's deadline, 5-300, default 45; see "The gate deadline"
```

`--merge-gate` is the §2 classification (`merge-queue`, `direct`, `none` or `unavailable`). The
script prints a JSON summary (lanes, `not_refreshed`, `no_refresh_command`, each toolchain's source
and version, `refusals`, `codegen`, `codegen_unmanaged`) and writes the files only when every check passes, plus `gate_minutes` and `gate_minutes_source`. Put the
summary in the plan; on a refusal it still prints, so the plan can name exactly what the repo is
missing.

| Exit | Means | What to do |
| --- | --- | --- |
| `0` | rendered | copy the files the summary's `files` lists into `.github/workflows/` (the pair, plus the codegen workflow when its inputs were given) |
| `3` | declined: public repo, merge gate not a queue, or no lane to refresh | report the skip and its reason; nothing to fix here |
| `4` | refused: a toolchain pin is missing, floating or disagrees, or a codegen input is incomplete, repeated, whitespace-only or unsafe | report each `REFUSED` line; the repo needs the pin first, or the codegen input corrected |
| `5` | `--compare-to`: a committed lane is missing from the fresh render; or an owned `deps-cadence-codegen.yml` exists and no codegen flag was given (`OWNED-UNMANAGED`, nothing written) | report the `DIVERGED` lanes and stop; for `OWNED-UNMANAGED` follow "Owned and unmanaged" below |
| `1` | bad input or a malformed template | fix the input; never hand-render instead |

What it derives, from the repo only:

- **Lanes** come from the same `detect-ecosystems.sh` locations as `dependabot.yml` (no second
  ecosystem table), restricted to bun, npm, pub and cargo, and to directories that **track** that
  ecosystem's lockfile. A location without one is reported under `not_refreshed` and never
  refreshed into a brand-new lockfile.
- **Toolchains**, each set up only when a lane needs it and always from the repo's own pin. A
  different bun, npm, Flutter or cargo can write a different lockfile from the one CI validates.
  bun and node use the pin CI uses: a `bun-version-file:` / `node-version-file:` CI reads
  (rendered as that file, so a bump needs no re-render), else CI's `bun-version:` /
  `node-version:` literal (rendered as-is, so **a CI pin bump needs a re-render**), else
  `.bun-version` / `package.json` `packageManager`, or `.nvmrc` / `.node-version`. A CI job that
  checks this repository out under `path: P` names its pin file `P/F`, and that is the tracked file
  `F`, not a second pin ([#715](https://github.com/Sassy-Dog/skills/issues/715)): the renderer reads it so only when `P/F` is not itself
  tracked, `P` is the `path:` of an `actions/checkout` step in the same workflow with no other
  `repository:`, and `F` is tracked. Any other spelling stays literal and refuses as before. Flutter comes
  from `.fvmrc`, `.fvm/fvm_config.json` or an exact `environment.flutter` in a pub lane's
  `pubspec.yaml`, and Rust from `rust-toolchain.toml` / `rust-toolchain`. Both are read at run time
  by the impl's own reader steps, which the renderer also runs on each candidate, so render time and
  run time cannot read a pin differently. A missing pin, a floating one (`1.3.x`, `latest`,
  `stable`, a bare major) or two that disagree **refuses** with exit `4`, so the failure lands at
  render time and not at 09:00 on the 1st. CI pins are read in **every YAML form** the fleet's
  workflows use, not only a key at the start of a line: block (`bun-version: 1.4.0`, quoted or not),
  flow mapping (`with: { bun-version: latest }`), a quoted key, a flow sequence (each element is a
  pin) and an expression (`${{ matrix.bun }}`, which refuses). Comments are dropped first. A
  line-start reader once saw only what2wear's one block-style `1.4.0` and missed six
  `with: { bun-version: latest }`, so it rendered where it had to refuse.
- **bun on a workspace root needs 1.4.0 or later.** `bun update --recursive` is in `--help` from
  bun 1.2.20, but on 1.2.20 to 1.3.14 it moves no workspace member (checked on 1.2.20, 1.3.5 and
  1.3.14: only the root's dependencies changed); 1.4.0 and 1.4.2 move every member. A
  workspace-root lane pinned below 1.4.0 refuses with exit `4`.
- **Runner**: none to derive. The impl hard-codes `runs-on: ubuntu-latest`, and `--runner` is
  refused (exit `1`). Every lane installs its toolchain through an action (setup-bun, setup-node,
  subosito/flutter-action, which supports Linux, and dtolnay/rust-toolchain), so nothing needs the
  fleet. The rule is below.

#### Credential-bearing workflows that run package-manager code use ephemeral GitHub-hosted runners

A generated workflow that **both** runs package-manager code **and** holds the org-wide
`PLATFORM_WRITER_APP_*` token (contents and pull-request write on every installed repo) runs only
on ephemeral GitHub-hosted runners, never on the self-hosted fleet. The fleet is persistent and
shared: any earlier job on the same machine, including another repo's PR CI and the dependency
install scripts it runs, can leave behind a PATH-shadowing `git`, `gh`, `bun` or `cargo`, a global
gitconfig with `core.hooksPath`, `core.fsmonitor` or a credential helper, or a modified tool-cache
SDK. Any of those captures the token the moment the job uses it. A GitHub-hosted VM starts clean
and is destroyed after the job.

**And the package managers never share a VM with the token.** Template version 2 minted the token
late but in the same job. A process the package managers started, or a poisoned tool cache, can
outlive its step and read the token from `/proc/*/environ`, `$RUNNER_TEMP` or step files. So version
3 splits the work into three jobs, each on its own fresh `ubuntu-latest` VM:

| Job | Runs | Holds |
| --- | --- | --- |
| `plan` | no checkout, no repo code: the credential presence check and the month plan (default branch, this month's branch, its open PR) | the secret values for the presence test only; `contents: read`, `pull-requests: read` |
| `refresh` | the package managers and the exact-pin and bare `ignore:` hold reports, then uploads one artifact: `git diff --cached --binary` of the recorded lane files, plus `lanes.md` and `pins.md` | **no secret at all**; `contents: read` |
| `open-pr` | no package-manager or repo code: checkout, download the artifact, validate and apply it, then mint the App token, commit, push, open the PR, wait for every check on its head and enqueue it (or comment why not) | the App token, minted only after the patch is applied |

**The artifact is untrusted.** `open-pr` re-derives the allowed paths from `LANES` with the same
mapping as the refresh's case arms (bun: the lane's own `package.json` and `bun.lock` plus each
workspace member, the directories its `workspaces` globs name, read from the base commit and never from the patch;
npm: `package.json`, `package-lock.json`; pub: `pubspec.yaml`, `pubspec.lock`; cargo:
`Cargo.lock`; nothing under `.github/` for any lane), then asks git what the patch would do and
rejects it, before anything is applied, when:

- `git apply --summary` reports anything: a create, delete, rename, copy or mode change;
- `git apply --numstat` shows a binary hunk, an unusual path (quoted, `..`, characters outside
  `[A-Za-z0-9._/@+-]`) or a path outside the allowed set (`.github/**` included);
- a path is not a tracked regular file in the checkout (mode `100644` / `100755`), which is how a
  symlink (`120000`) or a submodule (`160000`) is refused;
- the patch, applied to a throwaway index, changes more than a version inside an allowed file: a
  `package.json` may change dependency version strings in its four dependency maps and nothing else
  (same keys, no new source such as a git URL, tarball, file path or `..`, and no repeated key,
  because bun and npm disagree about which copy wins); a bun `workspaces.catalog` rewrite, which
  `bun update --recursive` can make, is refused and named as such; a `pubspec.yaml` only
  version constraints under its dependency sections; and a lockfile may not name a host, registry
  or source its base version does not already use, and may only change what a real refresh
  writes, as an allow-list rather than a scan for bad spellings: a `package-lock.json` `resolved`
  must be an `https` URL under a registry prefix the base already uses (or be unchanged from the
  base), an entry may not lose its `resolved`, and every dependency-map value in it must be
  unchanged, a plain version range or an `npm:` alias range; a `bun.lock` is parsed, not read line by line, and may differ
  from its base only in version numbers, a workspace's name, version and dependency maps (the same
  set of workspaces), and `packages` entries that are unchanged, a registry tuple holding a plain
  version, or the base's own git tuple with only its commit moved, and any other top-level key must
  be unchanged from the base; a `package-lock.json` below the base's `lockfileVersion` or below 2 is
  refused; so is any other spelling in a `pubspec.lock` or `Cargo.lock`. A changed lane file
  holding a NUL byte is refused outright. Refused rather than trusted: a base `bun.lock` holding a
  backslash or a comment, a workspace added or removed, a git commit moving in a `package-lock.json`.
  `scripts/test-deps-cadence-policy.sh` (decision 10) lists what each of these catches and what it
  does not.

Those content rejections happen before the tree is touched. It then runs `git apply --index` with
hooks and fsmonitor off, and re-checks that only allowed paths are staged and nothing else
changed; that re-check rejects after the apply but still before the App token is minted.

The token rules from version 2 still hold inside `open-pr`:

- **Never put the token in argv or a git config file.** The push reads it through a one-shot
  credential helper (`credential.helper=!f() { … echo "password=$GH_TOKEN"; }; f`, single-quoted so
  git's own shell expands it), with an empty `credential.helper=` clearing any other helper first.
  `checkout` keeps `persist-credentials: false`.
- **Ignore inherited git config and hooks.** The validate and PR steps export
  `GIT_CONFIG_NOSYSTEM=1` and `GIT_CONFIG_GLOBAL=/dev/null`, and every git call that could run a hook
  or an fsmonitor program passes `-c core.hooksPath=/dev/null -c core.fsmonitor=false`. A hook
  inherits the step's environment, `GH_TOKEN` included.
- **Read-only built-in token.** The workflow grants `contents: read`, and only the `plan` job adds
  `pull-requests: read`, so the built-in token can never stand in for the App token as a write
  fallback.

`scripts/test-deps-cadence-policy.sh` pins all of it. Statically, it checks secrets per job, the
single mint in `open-pr` after validation, the actions `open-pr` may use, no package-manager command
in `open-pr`, and hosted runners. Executed, the refresh and package steps run in one scratch repo,
the validate and PR steps run in a fresh clone (as `open-pr` does), and hostile patches (a
`.github/` edit, a rename, a mode change, a symlink retarget, a new file, a binary hunk, a path
outside every lane, and since version 11 a `scripts` or `bin` change, a dependency added or repointed at a git URL, a `package.json` outside the workspace globs, a `pubspec.yaml` change outside its dependency sections, a lockfile naming a new host) must each be rejected with the tree untouched, and a patch that only moves versions must still apply. A logging `git` wrapper and a
poisoned global gitconfig prove the token reaches no argv and no hook.

The optional `deps-cadence-codegen.yml` follows the same rule and the same split (a `regen` job
that runs the repo's generator with no secret, a `push` job that runs none and mints the token
last); see "Optional: regenerate committed codegen" below.

`dependabot-auto-merge` follows the rule since template version 5 (no checkout, no package code,
but it hands the token to the runner's local `gh`): `runs-on: ubuntu-latest` is hard-coded and
`render` takes no runner for it. `lockfile-sync-bun` follows it, runner since template version 11
([#528](https://github.com/Sassy-Dog/skills/issues/528)) and the never-share-a-VM split since version
12, in two jobs rather than the three of `deps-cadence` (it has no plan step), each on its own fresh
`ubuntu-latest` VM (version 13 adds the push lease below; version 14 reads `git apply --numstat -z`):

| Job | Runs | Holds |
| --- | --- | --- |
| `update-bun-lock` | `setup-bun` at the repo's pin, the two `bun install --ignore-scripts` steps, then uploads one artifact: `git diff HEAD --binary` of the install root's `bun.lock` | **no secret at all**; `contents: read` |
| `push-bun-lock` | no package manager: checkout (`persist-credentials: false`), download the artifact, validate and apply the patch, the presence step, the mint, then commit and push | the App token, minted only after the patch is applied |

The patch is untrusted. Before the mint, `push-bun-lock` asks git what it would do (`git apply
--summary` and `--numstat -z`) and rejects a create, delete, rename, copy or mode change, a binary
hunk, more than one file, any path other than exactly the install root's `bun.lock`, and a path that
is not a tracked regular file; it then applies with `git apply --index` and re-checks that only that
path is staged and that nothing sits outside the index. Both jobs check out the PR's head SHA rather
than its branch name (the `--force-with-lease` on that SHA is the guard: a branch that moved or was deleted between the jobs fails the lease closed), a
per-PR `concurrency` group serializes runs, and the push goes only to the PR's own head repo and
branch. Both jobs keep the `github.actor == 'dependabot[bot]'` gate under `pull_request_target`.
The push goes through an env-reading credential helper (no token in a URL or argv) with system and
global git config ignored and hooks and fsmonitor off on every git call. `--numstat -z` (NUL-separated,
unquoted paths, written to a file because a shell variable drops NULs) is deliberate: plain `--numstat`
C-quotes a non-ASCII or special-character install root, so no path ever matched and every patch for
that root was rejected with a misleading `X is not Y` naming the C-quoted path; the post-apply staged-set check reads `diff --cached --name-only -z`
for the same reason.
`scripts/test-lockfile-sync-policy.sh` pins each: statically the job split, the pins, the token's
single binding and the push destination, and by execution the validator itself, run from the
extracted step against crafted patch artifacts for a root, a nested and a non-ASCII, space-containing install root (each hostile
patch must exit 1 with its own reason, and each enforcing construct has a mutant that neuters it
while keeping its message; the two `git cannot parse it` sites, `--summary` and `--numstat`, each
have their own mutant, driven by a `git` that fails only `apply --summary` or only `apply --numstat`, and a tracked
tab-named lockfile must be rejected by the read loop's own reason).

`lockfile-sync-pod` has had the same two-job shape since template version 7
([#529](https://github.com/Sassy-Dog/skills/issues/529); version 8 reads `--numstat -z`, as bun's 14 does), not the single late-mint job that issue
first described: `pod install` evaluates the Podfile and podspec Ruby, which is arbitrary code, so it
must not share a VM with the token any more than bun does. The one difference is the first job's
runner, because CocoaPods needs macOS:

| Job | Runs | Holds |
| --- | --- | --- |
| `update-pod-lock` on `macos-latest` | `subosito/flutter-action` at `{{FLUTTER_VERSION}}`, `flutter pub get`, the clean `pod install --repo-update`, then uploads one artifact: `git diff HEAD --binary` of exactly `{{APP_DIR}}/pubspec.lock` and `{{APP_DIR}}/ios/Podfile.lock` | **no secret at all**; `contents: read` |
| `push-pod-lock` on `ubuntu-latest` | no package manager and nothing that needs macOS: checkout, download, validate and apply the patch, the presence step, the mint, then commit and push | the App token, minted only after the patch is applied |

Its validator allows a **non-empty subset** of those two paths (the patch may carry one lockfile or
both), each at most once; anything else it rejects before the mint, with the same git-reported checks
as bun's (no create, delete, rename, copy or mode change, no binary hunk, every path a tracked regular
file). It no longer pushes whatever `git add -- '*.lock'` staged. Both templates push with
`--force-with-lease="refs/heads/${PR_HEAD_REF}:${PR_HEAD_SHA}"`, so a branch that moved or was
deleted between the jobs fails closed instead of being overwritten or recreated. Neither template
caches anything: no `actions/cache`, bun's `setup-bun` steps set `no-cache: true`, and the Flutter action's
`cache:` input (default false) saves through `actions/cache`, so pod sets none.
`scripts/test-lockfile-sync-policy.sh` runs the same property set, mutants and executed validator
against both, for a root, a nested and a non-ASCII, space-containing app.

Behaviour the impl guarantees, each pinned by `scripts/test-deps-cadence-policy.sh`: nothing moved
exits `0` with a `::notice::`, uploads nothing and skips `open-pr`, so no token is minted; this month's `chore/deps-YYYY-MM` already existing exits
`0` with a notice naming its open PR, so a re-dispatch never stacks branches; **any failed refresh
fails the job**; only the lanes' manifests and lockfiles are staged (by the impl; generated code is
the optional codegen workflow's separate commit, below); the PR body lists each lane's
delta plus an **exact-pin report**: `### Exact pins (bun and npm lanes)`, then, when a pub or cargo
lane exists, a second section `### Exact pins (pub and cargo lanes)` in the same table format (pub
from `flutter pub outdated --json`; cargo from `cargo metadata --no-deps` plus `cargo search`, so
only crates.io dependencies pinned as `=x.y.z` are checked). The sections are separate steps. Only
the bun and npm section is frozen for routines: it is never reworded, because Sassy-Dog/routines
reads it by literal strings; the pub and cargo section is byte-identical to its first release and
the holds section below is new in version 6. The report also
goes to the job summary and is written even in a month where nothing moved, because an exact pin
never moves within a range and a stale one is a finding, not a clean month. A pin the tools could
not evaluate is listed as such, never as current. A third section, `### Bare ignore: holds`
(`| Lane | Package | Resolved | Latest |`, always written, in its own step), lists each **bare**
`ignore:` rule in `.github/dependabot.yml` (a `dependency-name` with no `update-types` or
`versions`) whose resolved version is behind latest, since such a hold stops Dependabot moving the
dependency and an exact pin is out of the refresh's reach too. The holds are read at run time from
the checked-out file, so a hand-added hold is reported without a re-render, with the parser
`extract_ignore_rules` runs (`IGNORE_RULES_AWK` in `lib-ecosystems.sh`, which `render-cadence.sh`
injects at the impl's `{{IGNORE_RULES_AWK}}` placeholder rather than copying). Versions come from
the same tools the exact-pin reports use, run again per declaring directory (`bun outdated`, `npm outdated --json`, `flutter pub outdated --json`,
`cargo metadata` plus `cargo search`), so only bun, npm, pub and cargo lanes are evaluated; a hold in
any other ecosystem, in a directory no refreshed lane covers, or whose lookup failed is listed as
`Could not evaluate (<reason>)`, never as current. "Current" is never concluded from a tool's
silence: those tools list only what is behind, and `bun outdated` and `npm outdated` cover only the
package they run in, so a bun, npm or pub hold is checked only when the lane positively contains
the package as a direct dependency of a manifest under it, looked up in the directory of each
manifest that declares it (a workspace member's dependency is looked up in the member). A typo, a
removed dependency or a transitive-only one is `Could not evaluate (not a dependency of this lane)`,
and an npm or pub entry with no installed version is not evaluable either, nor is a failed
`npm outdated` that answers with its JSON `{"error":…}` envelope or with no output at all (npm prints `{}` itself
when nothing is outdated, so silence means it never ran). A crate with several versions in `Cargo.lock` is
compared at the version a workspace member's own dependency edge names, and is `Could not evaluate` when
that edge names none or more than one. The table lists only holds that
are **behind**; current ones collapse into one line (`No bare ignore: hold is behind its latest
release among the N evaluated.`, or `No bare ignore: hold in .github/dependabot.yml.` when there is
none), the same way the exact-pin sections do, and the unevaluated ones follow as a list.

**The all-checks gate.** `gh pr merge --auto` and the merge queue wait only for the repo's
**required** checks, so a failing non-required check (an expensive, path-filtered or self-hosted
suite such as a mobile e2e job) used to stop nothing: a monthly refresh PR merged over one and
broke every release from the default branch. Both bot-merge paths, `deps-cadence-impl.yml` (impl
version 17) and `dependabot-auto-merge.yml` (template version 13), run a gate step first (the gate
arrived in impl version 12 and template version 8). It
polls every check run and commit status on the PR head with the built-in **read-only** token
(`checks: read`, `statuses: read`, and `pull-requests: read` to read the PR's head; never the
App token) and arms auto-merge only when each is `success`, `skipped` or `neutral`, counting the
settle time (120s) and the two-stable-polls rule from when the current head was first seen, so a
repaired head whose checks have not registered yet cannot read green on zero checks. A failing
check does not end the wait at once: the lockfile-sync and codegen workflows repair a red head by
pushing a commit with the App token, and that push starts no new gate. They run as checks on the
red head, so while any check is still running the gate keeps polling, and a push that moves the
head restarts the settle time and the two-stable-polls rule. Once every check on the head has
completed, one failed and the head has stayed put for 5 minutes (the red grace), the result is
red and the PR is commented on then. The deadline is fixed from the start of the step, not
restarted by a head move: a per-repo setting in both workflows, default 45 minutes (inside the
job's `timeout-minutes`, the deadline plus 15; see "The gate deadline" below). The result at the deadline is final: `red` if the current head has
a failed check (even while a repair's check is still running), `timeout` if its checks are
pending (counted as not green), unreadable, or all passing but not yet settled. A repair pushed
after that is not gated: once every check on that head has passed it needs
`gh pr merge --auto --match-head-commit <sha> <N>` (with the repo's method flag, `--squash`,
`--merge` or `--rebase`, in a direct-merge repo, which only `dependabot-auto-merge` serves). When the
result is not green the PR gets one comment per head SHA naming the checks and saying how to
arm: once every check on that head has passed, `gh pr merge --auto --match-head-commit <sha> <N>`. The dependabot job ignores its own check (it would wait on
itself), mints the App token only after the gate, so the wait never spends the token's hour, and
carries a job-level concurrency group keyed on the PR number that cancels a superseded run. The
cadence job mints one token before the push (the PR step) and a second, fresh one after the gate
(`arm_token`, for the enqueue and comment steps), so its wait is no longer capped by the first
token's hour. The cadence enqueue step also fails closed on the codegen review hold: it arms only
if every commit with the codegen subject carries the `Codegen-Review: not-required` trailer (a
commit list it cannot read fails the step, and so does a list that does not END at the gated head,
because a list read from a different head is no evidence about the gated one), and it still
refuses a PR carrying codegen's review comment. A trailer hold with no codegen review comment on the PR also gets a comment of its own, through the same comment step (one per gated head, marker `codegen-hold`), because codegen posts that comment after its push and a failed post would otherwise leave the PR waiting with a green run and nothing said; the run stays green (an unreadable comment list fails the run with an `::error::` and still enqueues nothing). The cadence enqueue step re-reads `headRefOid` and
refuses a head that is not the gated one. That pre-check fails with an `::error::` and the
shared comment step posts once per new head (marker `head-moved`). The comment names both
heads, confirms nothing was enqueued, and gives the bound arm command for the new head
once every check on it has passed. The arm itself is bound to the gated head:
`gh pr merge --auto --match-head-commit "$GATE_SHA" "$PR_URL"`, still with no method flag, so a
push that lands between the re-read and the arm is refused by GitHub (impl version 13, the same
binding the next sentence describes for the Dependabot arms). The dependabot job's two
arm steps (queue `Enqueue minor/patch`, direct-merge `Auto-merge minor/patch once checks pass`)
have no separate head pre-check. Both pass `--match-head-commit "$GATE_SHA"` (the gate's
`sha` output), so GitHub refuses to arm a head that moved after the gate judged it, and the step
fails with an `::error::` saying so (an empty `GATE_SHA` fails before any `gh` call, because an
empty value would leave the arm unbound). The queue path still passes plain `--auto` with no
method flag. The gate is pinned and executed by `scripts/test-auto-merge-policy.sh`; a repo
picks it up by re-running `setup-deps`.

For repos with slow PR CI, the opt-in event-driven mode (`dependabot-auto-merge-event.template.yml`
version 1, rendered via `render-auto-merge.sh --on-workflow-run <name>`) evaluates once per
completed `workflow_run` in a `timeout-minutes: 10` `ubuntu-latest` job (with `cancel-in-progress:
false` concurrency keyed by head branch so sibling workflow completions serialize) instead of
polling for `GATE_MINUTES`:

- Job `if:` rejects non-`pull_request` events and forks before any step starts; `meta` resolves
  open PRs for `head=${OWNER}:${HEAD_BRANCH}`, requires exactly one open non-draft PR authored by
  `dependabot[bot]` at `workflow_run.head_sha`, and parses Dependabot's `updated-dependencies:`
  YAML commit metadata fail-closed (`semver-major` > `semver-minor` > `semver-patch`, with any
  missing block, empty value or unrecognised `update-type` becoming `unknown` and routing to the
  hold step).
- The one-shot `gate` reads check runs and commit statuses once (ignoring its own job): any pending
  check (including while a repair workflow is running on a red head) or zero reported checks exits
  cleanly with `result=pending` (no comment, no App token mint); all passing waits `GATE_SETTLE_SECS`
  (default `15`s) and performs one confirming read before emitting `result=green` (a head move or
  new check exits `pending`); a failure with no pending check emits `result=red` and writes the
  deduped comment body.

**Who pushed the head** (`dependabot-auto-merge` template version 9, impl version 13, #706). The
gate follows a head that moves while it waits, because that is how a lockfile-sync or codegen
repair gets gated. It used to adopt whatever head anyone with write access pushed, so a person's
unreviewed commit on a Dependabot branch (or on the refresh branch) pushed during the wait was
armed, which undid the author-and-actor guard on the job for a gate already running. A step
between the gate and the arm steps (`Refuse a head nobody trusted pushed`, `id: pusher`) now
refuses a head GitHub does not attribute to an allowed pusher. Allowed pushers: `dependabot[bot]`
(branch creation and rebase force-pushes) and the App's bot, the one that pushes a lockfile-sync
or codegen repair, in `dependabot-auto-merge`; the App's bot alone in the cadence, whose refresh
branch only the cadence job and codegen push to. The commit author cannot tell the pushes apart
(a person can set the same `git config` the repair workflows use), so the step reads GitHub's own
record of each push, `GET /repos/{owner}/{repo}/activity?ref=refs/heads/<branch>` (one entry per
push with its `before`, `after` and `actor`), and walks back from the judged head, one push at a
time, to the head the run started on (the event's head in `dependabot-auto-merge`, the commit the
PR step pushed in the cadence). Every push on the way must be by an allowed pusher. The endpoint
needs only repository Contents: read, which both workflows already grant; no job gains a
permission, and `deps-cadence.yml` is unchanged. A head with no matching entry, a pusher outside
the list, a null actor and a failed read all refuse, and a refusal ends with the result
`refused`, not `red` or `timeout`: nothing is armed, and the PR gets one comment per head naming
the head, the pusher (or "unknown") and how to arm (once every check on that head has passed,
`gh pr merge --auto --match-head-commit <sha> <N>`; in a direct-merge repo add the method the repo
allows, `--squash`, `--merge` or `--rebase`). The cadence impl's bound arm can also be refused by
GitHub (a commit landed after the gate); that gets its own comment, one per gated head, naming the
same command for the head as it now stands, where the run log's `::error::` used to be the only record. The App's login is
known only after the mint, so in `dependabot-auto-merge` the step runs after it and before any
arm step; every arm step's `if:` requires the step's `ok`, and the comment step's `if:` carries
`refused`, so a refused head never ends silently. In the event-driven template
(`dependabot-auto-merge-event` version 1), `workflow_run` does not guarantee `github.actor ==
'dependabot[bot]'`, so `pusher` walks `activity` from `GATE_SHA` all the way back to branch
creation (`before == 0000000000000000000000000000000000000000`). Executed and mutation-pinned by
`scripts/test-auto-merge-policy.sh`.

**The gate deadline** (impl version 13; `dependabot-auto-merge` template version 12, #719). Both
gates wait on the same PR CI, so the deadline is one per-repo value, rendered into each as
`GATE_MINUTES: "N"` (a whole number of minutes from 5 to 300, default 45) with the job's
`timeout-minutes` at N + 15 (45 gives the 60 both always had). A repo that does not set it renders
exactly as before. The range is one function, `gate_minutes_ok` in `lib-ecosystems.sh`, which
`render-cadence.sh` and `render-auto-merge.sh` both call. Raise it only for a repo whose own slow
checks (a non-required end-to-end run, say) need more than 45 minutes.

`render-cadence.sh --gate-minutes N` sets the cadence's. A re-sync keeps a set value: pass
`--compare-to .github/workflows/deps-cadence-impl.yml` as for any re-render and, with no
`--gate-minutes`, the committed `GATE_MINUTES` is read back (an impl from before version 13 has no
`GATE_MINUTES` line, so it is 45); an explicit flag wins. Any `GATE_MINUTES:` line in that file counts
as a set value, whether the value is double-quoted, single-quoted or bare and with or without a
trailing `# comment`; a value that is not a whole number of minutes from 5 to 300 is bad input
(exit 1), never silently reset to 45. The summary reports `gate_minutes` and `gate_minutes_source`
(`default`, `flag` or `carried`): show it in the plan.

`render-auto-merge.sh` takes the same `--gate-minutes N` and applies one precedence, highest first:
`--gate-minutes`; else the committed `deps-cadence-impl.yml`'s `GATE_MINUTES:` line
(`--cadence-impl`), so a repo that raised the cadence's deadline gets the same one here; else the
value the committed `dependabot-auto-merge.yml` carries (`--compare-to`); else 45. A source is read only
when no higher one supplied the value, so a malformed lower file does not block a render the flag or
the cadence impl decides, and a malformed file that would be the source is refused (exit 1). A raise
made only on the auto-merge workflow survives a re-sync only when the cadence impl carries no
`GATE_MINUTES` line: otherwise the cadence value outranks it, so raise it in the cadence too
(re-render that first) or pass `--gate-minutes` every time. Its summary's `gate_minutes_source` is `flag`, `cadence`, `carried` or
`default`. Pass both committed files whenever they exist. A file from before template version 12 has
no `GATE_MINUTES` line, so it contributes nothing. The cadence renderer does not read the
auto-merge file in return: re-render the cadence first when raising both, then pass it as
`--cadence-impl`. In event-driven mode (`--on-workflow-run` or a carried `on.workflow_run.workflows`
list), `--gate-minutes` is refused and `--cadence-impl`'s `GATE_MINUTES` is ignored rather than
failing a re-sync. Pinned by `scripts/test-deps-cadence-render.sh` (both renderers, every source of
the precedence) and `scripts/test-auto-merge-policy.sh` (both templates' deadline and job timeout).

**Re-render and ownership.** Both files carry the `generated-by:` marker, and each has its own
`template-version` (`deps-cadence.yml` is `4`, `deps-cadence-impl.yml` is `18`, and the optional
`deps-cadence-codegen.yml` is `7`). Impl history: impl version 1 ran on the fleet and minted the token first;
impl version 2 ran the package managers and the token in one job; impl version 3 split the token from the
package managers; impl version 4 adds the pub and cargo exact-pin section; impl version 5 passes the
hook-disabling `nohooks` to the validator's `git ls-files -s`, the one git call in `open-pr` that
lacked it; impl version 6 adds the bare `ignore:` holds section; impl version 7 makes empty `npm outdated --json` output `Could not evaluate` and resolves a crate with several versions in `Cargo.lock` through a workspace member's dependency edge; impl version 8 lists empty `npm outdated --json` output in the bun and npm exact-pin section's existing `Could not evaluate` list instead of reading it as nothing behind; impl version 9 disables the built-in cache of every `oven-sh/setup-bun` (`no-cache: true`) and `actions/setup-node` (`package-manager-cache: false`) step, so the refresh job on the default branch saves no cache entry that a self-hosted CI sharing the scope could restore ([#551](https://github.com/Sassy-Dog/skills/issues/551)); `subosito/flutter-action` (`cache:` defaults to false, none set) and `dtolnay/rust-toolchain` (no cache) were checked and need nothing. Impl version 10 only moves the pinned `actions/create-github-app-token` (v3.3.0) and `subosito/flutter-action` (v2.23.0) SHAs and writes the full `# v2.2.0` comment on `oven-sh/setup-bun` ([#564](https://github.com/Sassy-Dog/skills/issues/564)). Impl version 11 makes `open-pr` check what a patch changes inside each lane file, not only the file's path ([#669](https://github.com/Sassy-Dog/skills/issues/669)); a repo's rendered copy carries the old path-only check until `setup-deps` re-syncs it. Impl version 12 adds the all-checks gate ([#696](https://github.com/Sassy-Dog/skills/issues/696)): `open-pr` no longer enqueues the PR straight after `gh pr create`, and a rendered copy keeps enqueueing immediately until `setup-deps` re-syncs it. Impl version 13 closes three gaps in that gate ([#706](https://github.com/Sassy-Dog/skills/issues/706)): a pusher check (the gate no longer adopts a head pushed by anyone but the App's bot), an enqueue bound to the gated head with the codegen-hold read pinned to it, and a per-repo gate deadline with the enqueue token minted after the gate (see "Who pushed the head" and "The gate deadline"); a rendered copy keeps version 12's behaviour until it is re-synced, and `deps-cadence.yml` needs no re-sync for it. Impl version 14 quotes the gate's `result="timeout"`, which shellcheck 0.12 reports as SC2209 when bare, so a consumer that lints its workflows with it is not red on every workflow PR ([#715](https://github.com/Sassy-Dog/skills/issues/715)); it changes no behaviour. Impl version 15 corrects what its comments and notices tell a person to do for a PR it never armed ([#720](https://github.com/Sassy-Dog/skills/issues/720)): "arm", not "re-arm", once every check on the head has passed, with the bound `gh pr merge --auto --match-head-commit <sha> <N>`; and GitHub's refusal of the bound arm now gets a PR comment (one per gated head), where the run log's `::error::` was the only record and it prescribed a re-run that cannot arm. Impl version 16 comments on a codegen trailer hold when codegen's own review comment is not on the PR ([#721](https://github.com/Sassy-Dog/skills/issues/721)): the comment names the codegen commit and the bound arm command; the hold itself still ends the run green. Impl version 17 makes a failed read of the PR head leave the gate's head empty instead of the error JSON `gh` prints on stdout, so a timeout that falls on such a poll writes the marker `sha=` (empty) and the `<head sha>` placeholder in its arm command, never GitHub's error text ([#730](https://github.com/Sassy-Dog/skills/issues/730)). Impl version 18 posts a PR comment when the enqueue pre-check sees the head move ([#729](https://github.com/Sassy-Dog/skills/issues/729)). The step still fails without enqueuing, and the comment is posted once per new head. `dependabot-auto-merge.yml` version 9 adds the same pusher check (the version 8 gate, its arm binding and everything else are unchanged), version 10 the same quoting, version 11 the same arm wording, and version 12 makes the gate's deadline the per-repo setting (#719; a rendered copy keeps its fixed 45 minutes until `setup-deps` re-syncs it), and version 13 posts the "held for a human" comment once per update type however often Dependabot rebases the PR (a comment list that cannot be read fails the step with an `::error::`; the comment text and its first line are unchanged), names both places the App credentials can come from in its header and its missing-secret error (the org's Dependabot store, or a repo-level Dependabot secret of the same name, which takes precedence), and shares impl version 17's head-read fix ([#730](https://github.com/Sassy-Dog/skills/issues/730)). `deps-cadence.yml` version 4 grants the caller-side `checks: read` and `statuses: read` the gate needs (a called workflow cannot exceed its caller, so a version 3 trigger with a version 12 impl fails at startup: re-sync both files together), and codegen version 6 writes its review verdict into its own commit (see "The review rule" below). Codegen history: codegen version 1 shipped the push job's `denied=` list with the `package.json`, bun, npm, pub and cargo manifests and lockfiles ([#525](https://github.com/Sassy-Dog/skills/pull/525)); codegen version 2 widens it
to CocoaPods, Bundler, yarn, pnpm and `.npmrc`; codegen version 3 adds `.yarnrc.yml`, `bunfig.toml`, `.pnpmfile.cjs`, `npm-shrinkwrap.json`, SwiftPM's `Package.resolved` and `go.sum`; codegen version 4 sets the same two cache-off inputs on its setup-bun and setup-node steps ([#551](https://github.com/Sassy-Dog/skills/issues/551)); codegen version 5 is the same action-pin move as impl version 10; codegen version 6 writes the `Codegen-Review: not-required` trailer into a non-substantive regeneration's commit ([#696](https://github.com/Sassy-Dog/skills/issues/696)); codegen version 7 makes its review comment and log claim only what the run did (a dequeue or a disable only when that call succeeded) and names the arm command bound to the pushed head ([#720](https://github.com/Sassy-Dog/skills/issues/720)). Re-sync the caller (`deps-cadence.yml`), the impl and the codegen workflow (where present) together: a version 5 codegen beside a version 13 impl writes no trailer, so every regenerated PR is held for a human, and a version 3 caller beside a version 12 impl fails at startup. The ownership rules in §1 apply to each. Re-render owned files with
`--compare-to .github/workflows/deps-cadence-impl.yml`: a committed lane the fresh render drops is
`DIVERGED` (exit `5`), the same stop signal as a dropped `dependabot.yml` lane. A `deps-cadence.yml`
**without** the marker is a hand copy: report it and skip it. Replacing a hand copy (several
predate this template and carry a PAT or `GITHUB_TOKEN` fallback) is a plan item the user approves
by name, never an automatic overwrite. Never edit a rendered file; change the template and
re-render.

#### Optional: regenerate committed codegen (`deps-cadence-codegen`)

The refresh stages only lane manifests and lockfiles, by design. When it moves a **code generator**
in a repo that commits generated code and gates its freshness in CI, the cadence PR can never land
unaided: the generated files go stale and the freshness gate fails (the first velovate run,
code_builder 4.11.1 to 4.12.0, added a blank line to 130 Ferry files). `deps-cadence-codegen.yml`
closes that gap. It is **opt-in** and a **third file** beside the pair; a repo with no codegen
freshness gate renders nothing, and the pair is unchanged either way.

**The three facts are explicit inputs, confirmed by a human. The renderer parses no workflow YAML
to derive them and refuses unless all three are supplied** (exit `4`, nothing written; none supplied
means no codegen file):

| Flag | Is | Refused when |
| --- | --- | --- |
| `--codegen-command` | the repo's regenerate command, mirroring what its CI freshness job runs | empty, multi-line, holds a single quote (it lands in a single-quoted YAML scalar), or holds `{{` or `}}` |
| `--codegen-toolchain` | one of `bun`, `node`, `flutter`, `rust`: the toolchain the command needs, set up from the repo's own exact pin by the same derivation and reader steps as a lane's | not one of those, or its pin is missing, floating or disagrees (exit `4` like a lane) |
| `--codegen-globs` | space- or comma-separated globs of the **generated** files, the only paths the workflow will ever commit | any glob is not a plain relative path glob, does not begin with a literal directory, does not end in a literal extension, matches no tracked file, or matches a workflow, manifest or lockfile |

**Propose, then confirm.** Only when a tracked CI workflow has a job that regenerates code and then
checks the tree is clean (a step running a generator followed by `git diff --exit-code`, or a job
named like `codegen-freshness`) may the plan *propose* values, read from that job: the generator
steps become the command, the toolchain it sets up becomes `--codegen-toolchain`, and the paths its
diff check covers become the globs. Show all three in the plan as proposals and wait: the user
confirms or edits each one, because a wrong glob widens what a bot may commit to a PR branch. If a
value cannot be read from the job, ask for it; if the user does not confirm all three, or the repo
has no such job, pass none of the flags and record `codegen: not rendered (<reason>)` in the run
report. Never pass a value the user did not confirm.

**Same split as the pair**, one more step apart (`scripts/test-deps-cadence-policy.sh` pins it):

| Job | Runs | Holds |
| --- | --- | --- |
| `regen` | checks out the PR head, sets up the toolchain from the repo's pin, runs the regenerate command, uploads a patch of the tracked changes or reports "already fresh" | **no secret**; `contents: read`; ephemeral GitHub-hosted |
| `push` | a fresh VM that runs no repo or package code: validates the untrusted patch (nothing outside the globs, nothing under `.git/` or `.github/` or named in the template's single `denied=` line (the manifests, lockfiles and package-manager files named on that line), no create, delete, rename, copy or mode change, no binary hunk, tracked regular files only, an odd-path check, a staged-set re-check), classifies it, then mints the App token (scoped to this repo, `contents` and `pull-requests` write), commits as the App and pushes non-force through the same env-reading credential helper, hooks, fsmonitor and system and global git config off | the App token, minted only after validation and classification |

It runs on `pull_request` (never `pull_request_target`), only for a PR authored by the
`sassydog-platform-writer[bot]` App from a `chore/deps-*` branch in this repo, every job repeating
that gate; `push` also requires the event's **sender** to be the App, so a human push to the branch
is never committed under the App's name. The commit never touches a path named on the template's single `denied=` line (the manifests,
lockfiles and package-manager config the line spells out), and `render-cadence.sh` refuses at render
time a glob that matches any name on it. That is a blocklist, not a guarantee that no lockfile can
be touched: a lockfile format the line does not name is only as safe as the confirmed globs, so a
lockfile-identity guard in the repo is unaffected only for the names on the line.

**The review rule is required, not a setting.** Generated code is app code from generators the same
refresh bumped, and the cadence PR otherwise auto-merges with zero human review; path validation
cannot help because the allowed paths *are* app code. So `push` classifies the staged diff on a
plain `--unified=0` diff: it keeps the PR's auto-merge **only if every changed line is exactly
empty** (at least one hunk, every hunk line exactly `+` or `-`). It never uses `-w` or
`--ignore-blank-lines`: `-w` ignores whitespace inside a line, including inside string literals
(GraphQL documents, URLs), and would pass a changed string as cosmetic. Anything else is
**substantive** (spaces- or tab-only lines, CR or CRLF, reorders, mode changes, `\ No newline`,
binary headers, an empty or malformed diff, a classification error, any value other than an
explicit `false`): auto-merge is disabled and the PR dequeued (whichever applies) **before** the push, nothing is
pushed unless the re-read PR state shows it neither armed nor queued, and one PR comment lists the
changed generated files and the lockfile changes, asking for a human review before anyone arms
it. The comment claims only what this run did (dequeued, disabled auto-merge, both, or neither,
logged the same way) and ends with the arm command bound to the pushed head. A substantive PR
therefore waits for a person by design. Since codegen version 6 the
verdict is also written into the codegen commit: only a non-substantive regeneration carries the
`Codegen-Review: not-required` trailer, because the cadence impl now arms auto-merge only after
codegen has run and the disarm above holds nothing by itself; the impl's enqueue step reads the
trailer and fails closed without it, even when the review comment never posts.

**No loop, proven by idempotence.** The App's push re-fires `synchronize` and `regen` then finds
nothing. If a second regen ever did produce a diff, `push` refuses to stack a codegen commit on a
head that already is one, so a non-deterministic generator fails loudly instead of looping.

**Owned and unmanaged.** A re-sync without the three codegen flags would leave an owned
`deps-cadence-codegen.yml` (it carries the `generated-by:` marker from an earlier run) neither
refreshed nor mentioned, and a stale App-token push workflow is not a state to leave unreported. So
when that file exists and no flag was given, `render-cadence.sh` exits `5` (`OWNED-UNMANAGED`),
writes nothing, never deletes or rewrites the file, and prints `codegen_unmanaged` in the summary
(`file`, `state`, and a `proposal` of the file's own command, toolchain and globs). Surface it in the
plan as a **keep-or-remove** item, and show the proposal as starting values only: the human
re-confirms each one, exactly as in "Propose, then confirm" (the renderer reads values back out of
its own owned file for the proposal and never parses CI YAML). Then one of: **refresh**, passing all
three confirmed flags; **remove**, the user deleting the file in the same plan; or **keep**, passing
`--keep-codegen`, which renders the pair, leaves the file untouched and reports
`codegen: kept (owned, not refreshed)` in the run report. A hand-written file has no marker and is
not this case (below).

**Ownership.** The file carries the `generated-by:` marker and its own `template-version` (stated under "Re-render and ownership" above). A
hand-written `deps-cadence-codegen.yml` (a repo may already carry one) has no marker: report it and
skip it, and replace it only as a plan item the user approves by name. Its CI codegen job and its
generated paths stay the repo's; the renderer never reads a hand-written copy as a source of facts.

## 4. Prerequisites the render assumes

- **`PLATFORM_WRITER_APP_CLIENT_ID` / `PLATFORM_WRITER_APP_PRIVATE_KEY` in the DEPENDABOT secrets store**,
  not the Actions store. Dependabot-triggered runs cannot see Actions secrets at all — this is the
  most common reason a copied workflow silently no-ops. Org-level with `private` visibility
  (= private + internal), or a repo-level Dependabot secret of the same name, which also works and
  takes precedence over the org one; source of truth is Doppler `_scm/github`. **The org secret does
  NOT cover a public repo** — `private` visibility excludes public repos in both the Actions and
  Dependabot stores, so its credentials resolve to empty strings there and the failure surfaces
  weeks later on that repo's next Dependabot PR. A repo-level Dependabot secret does resolve in a
  public repo, but the render refuses a public repo wherever the secret lives and must not emit
  this workflow into one. See
  [#178](https://github.com/Sassy-Dog/skills/issues/178); a merge gate is a necessary but
  not sufficient precondition, repo visibility is the other one.
  **The CLIENT ID, not the numeric App ID** — `actions/create-github-app-token` v3.2.0 deprecated the
  `app-id:` input in favour of `client-id:` ([#316](https://github.com/Sassy-Dog/skills/issues/316)),
  and every template here mints with `client-id:`. `PLATFORM_WRITER_APP_ID` still exists in both org
  stores and is a DIFFERENT value; do not substitute it to avoid provisioning. GitHub's JWT `iss`
  claim happens to accept either, so the shortcut works and is still wrong: it puts an App ID in an
  input named `client-id` in every consumer, and the next reader believes the name.
  The value is the App's **client ID** (`Iv23…`), readable from the App settings page or
  `gh api /orgs/<org>/installations`; it already exists in both org stores at `private`. A new org
  adds it to Doppler `_scm/github` and syncs, never by hand — and note `gh api …/secrets` pages at
  30, so check with `--paginate` before concluding it is absent.
- **For `deps-cadence` and event-driven `dependabot-auto-merge` (`--on-workflow-run`): the same two
  App credentials in the ACTIONS secrets store.** Both run from the default branch (`schedule` or
  `workflow_run`), not as a Dependabot-triggered `pull_request` run, so they read the Actions store;
  both names exist there at org level with `private` visibility. A missing one fails the run with an
  error naming the Actions store, by design: there is no fallback credential. For `deps-cadence`, the
  App also needs `contents` and `pull-requests` write on the repo to push the branch, open the PR
  and enqueue it. The optional codegen workflow reads the same two secrets (from the Actions store,
  on a `pull_request` run by the App, so they resolve) and uses the same write permissions to push
  the regenerated commit and, for a substantive change, to disable auto-merge, dequeue the PR and
  comment.
- **`allow_auto_merge`** on the repo, for the direct-merge arm.
- A **CI workflow** whose check is actually required. If `detect_failures` reports no conventional
  CI workflow, that repo needs one before auto-merge means anything.

## 5. Verify

```bash
gh api "repos/${REPO}/dependabot/alerts?state=open&per_page=100" --jq 'length'
```

After the first Dependabot run, confirm the PRs are **grouped** (one entry per (ecosystem,
directory), not one per package) and that a pod repo's PR — or a legacy npm+sync bun repo's —
carries a follow-up lockfile
commit (a native-`bun` PR edits `bun.lock` in the PR itself; no follow-up). An ungrouped flood means
a group is missing `applies-to: security-updates` — a group without it covers version updates only,
silently leaving security PRs ungrouped, and the mistake is invisible until the flood arrives.

## Guardrails

- Never render the auto-merge workflow into a repo with no required check.
- Never render **any App-token workflow** — auto-merge, bun lockfile-sync, pod lockfile-sync, or
  the `deps-cadence` pair and its optional codegen workflow — into a **public** repo. Their org secrets are `private`-visibility and cannot resolve there, so
  the render produces a workflow that fails late and looks unrelated. The precondition belongs to
  the credential, not to one workflow: scoping it to auto-merge left the two templates that check
  out PR head ungated (#186). For the lockfile ones, report the consequence and the manual
  regenerate-and-push path too — dropping them is not free the way dropping auto-merge was.
- Never auto-merge semver-major. A green build does not disprove an API break. And never express
  that as `!= semver-major`: fetch-metadata emits an empty update-type when it cannot classify a
  bump, which that condition merges. The merge step matches semver-minor or semver-patch
  explicitly and everything else is held with one comment per update type.
- Never let a version-updates group admit majors, github-actions included. fetch-metadata
  classifies a grouped PR by its highest bump, so one major in the group holds every minor and
  patch beside it. Restrict the group to `update-types: ["minor", "patch"]` so the major arrives
  on its own; do not add an actions `ignore:` to get there, since a major should still be proposed.
- Never gate auto-merge on the PR author alone. A human or agent pushing to a Dependabot branch
  triggers a run the author check admits; the polling job also requires `github.actor == 'dependabot[bot]'`,
  and the event-driven job requires every push in repository activity back to branch creation to
  belong to `dependabot[bot]` or the App's bot.
- Never widen the `dependabot[bot]` actor gate on a `pull_request_target` workflow — that gate is
  what keeps contributor code out of a write-capable context.
- Never inline `github.event.pull_request.head.ref` into a `run:` shell; funnel it through `env:`.
- Never hand the minted App token to `actions/checkout` in either lockfile-sync template, and never
  drop their `persist-credentials: false`. `checkout` defaults that to true, which writes the
  credential into `.git/config` for the rest of a job whose workspace holds PR-authored content —
  for no benefit, since only the push needs write and it authenticates from its own step `env:`
  ([#232](https://github.com/Sassy-Dog/skills/issues/232)).
- Never overwrite a `dependabot.yml` lacking this generator's marker; report it and stop. The one
  exception is `convert-npm-lanes.sh`'s edit of `npm` lanes on a text `bun.lock`, applied only as a
  plan item the user approves by name.
- Never leave an `npm` lane on a text `bun.lock`, in an owned file or a hand-written one, without a
  `CONVERTED` / `COLLAPSED` line in the run report, and never render or keep a `bun.lock` sync
  workflow for a text-`bun.lock` root. Dependabot refuses that lane, so it is dead and nothing says
  so.
- Never write a `dependabot.yml` that `validate-dependabot.sh` rejected, and never default a lane
  to `directory: "/"` because the location is unclear. A lane pointing at a directory with no
  manifest is the one failure here nothing else surfaces: no error, no PRs, no signal.
- Never hand-add a `cooldown:` to a rendered `dependabot.yml`, and never render one nobody asked
  for: the request is `--cooldown ECOSYSTEM=DAYS`, validated with the same flag.
- Never drop or change a committed cooldown without the user's approval of that exact change as a
  plan item, and never pass `--change-cooldown` to turn a failing run green: a forgotten
  `--cooldown` is fixed by passing the committed value.
- Never pass `--accept-added-lane` to turn a failing run green: an added lane is accepted only after
  the user approved that exact (ecosystem, directory) pair as a plan item. If the lane's absence was
  deliberate, the detection is wrong; fix it instead.
- Never overwrite an owned file whose committed lanes or `ignore:` rules a fresh render drops
  (`--compare-to` reports `DIVERGED`). Report it and stop — and do not re-stamp its marker, which
  only makes a diverged file look current.
- Never give `deps-cadence` a fallback credential. No PAT and no `GITHUB_TOKEN`: a PR opened with
  `GITHUB_TOKEN` never fires CI, so a fallback turns a missing secret into a green run that needs a
  human every month. No App secret fails the run.
- Never let a failed `deps-cadence` refresh skip its lane and carry on, never stage beyond the
  lanes' manifests and lockfiles, never add `--label` to its PR (a missing label fails
  `gh pr create`), and never give its `gh pr merge --auto` a method flag.
- Never run `deps-cadence` on a self-hosted runner, reference a secret or mint the App token in its
  `refresh` job, run any package-manager or repo code in `open-pr`, apply the refresh's patch
  without re-deriving its allowed paths from `LANES`, or let the token reach argv, a URL, a git
  config file or a git hook. It runs repo and dependency tooling, then holds a write token for every
  installed repo.
- Never render `deps-cadence-codegen.yml` from a guess. Its command, toolchain and generated-path
  globs are inputs the user confirmed in the plan, all three or none; a repo with no codegen
  freshness gate gets no codegen workflow, and the renderer never parses workflow YAML to derive
  the facts.
- Never let `deps-cadence-codegen` push generated code that is not provably empty-lines-only
  without first disabling the PR's auto-merge and dequeueing it, never classify with `-w` or
  `--ignore-blank-lines`, and never push when the re-read PR state still shows it armed or queued.
  Never give its `regen` job a secret, run repo or package code in its `push` job, mint the token
  before the patch is validated and classified, or widen its globs to a workflow, manifest or
  lockfile.
- Never put a third-party `uses:` in `deps-cadence.yml`. It carries the `schedule:`; everything
  else lives in the impl.
- Never render `deps-cadence` from a floating or guessed toolchain pin. A refusal (exit `4`) is
  fixed in the repo by pinning, never by hand-editing the render.
- Never re-render an owned `dependabot.yml` without `--keep-ignores-from .github/dependabot.yml`,
  and never retire a hand-added hold by letting a re-render drop it. Removing a hold is its own
  reviewed edit to the committed file, made before the re-render.
