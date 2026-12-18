# Project-local parallel isolation — the offer and the per-harness table

Read this when `SKILL.md` reaches the isolation step (every mode that writes config, direct or
under `setup-repo`). It is the **one home** for which harness has a project-local isolation setting,
what the plan says for each, and how the omp file is written. The runtime contract (what
`take-it` and `dispatch-ready-tick` confirm before a parallel dispatch, and the serial fallback) stays in
`skills/take-it/references/isolation-confirmation.md`; this doc never restates it and changes none of it.

> **Path resolution.** `${CLAUDE_PLUGIN_ROOT}` is substituted into `SKILL.md` at load time only — **not** into this file (reference docs are read raw), and it is **not** an environment variable in the shell. Before running anything below, set `PLUGIN_ROOT` to the plugin root's absolute path: take the announced `Base directory for this skill` (Claude Code) or the `[Skill file: ...]` / `[Skill directory: ...]` line printed when this doc is read (omp) and cut it at `/skills/setup-config`. What comes before the cut is the plugin root. Do not search for it. Every command below quotes `"$PLUGIN_ROOT/..."`, so an unset value fails loudly with a 127 rather than resolving against `/`.

## Why this is a setup choice and not a dispatch step

On omp, isolation is a **setting that defaults to off**, so a configured repo can have free
dispatch slots and still run one supervised worker per tick. Dispatch correctly refuses to enable
anything itself. The missing step is a repository-level choice made once, at setup, with the
trade-off visible. Setting it up **configures** the repo; only `take-it`'s and `dispatch-ready-tick`'s own
probe, checkout guard and after-batch check ever **confirm** isolation at run time. Never infer
confirmation from the setting, and never infer isolation from free capacity.

## The per-harness table

Project-local means a file in the repo, committed or kept repo-local. A profile or home-directory
setting is never written by this plugin: where it is the only route, the plan names it as an
**operator step**. Evidence is this repo's own docs; nothing here is a harness key that those docs do
not already cite.

| Harness | Project-local isolation setting | Evidence | What the plan says |
| --- | --- | --- | --- |
| **Claude Code** | None needed. Isolation is the per-call `isolation: "worktree"` parameter on the `Agent` tool. | `isolation-confirmation.md` §0 ("that parameter is the confirmation") | `Claude Code: nothing to configure; isolation is requested per dispatch call.` |
| **omp** | **Yes: `<repo>/.omp/config.yml`**, three keys under `task.isolation`. `omp config get` reflects it. | `isolation-confirmation.md` step 1; `docs/HARNESS-PORTABILITY.md`, "Isolation settings sources (#453)": the `omp config get` table and run P1 (a committed `.omp/config.yml` drove an untouched-parent run) | The offer below (the only harness with a write). |
| **Codex** | None evidenced. Parallel isolation is unconfirmed, so dispatch is supervised serial. | `isolation-confirmation.md` §0 and "Fail closed" | `Codex: nothing configured; parallel isolation is unconfirmed, so dispatch stays serial.` |
| **Antigravity CLI (`agy`)** | None. `Workspace: "share"` or `"branch"` is a per-call parameter; each dispatch is confirmed with one read-only probe. | `isolation-confirmation.md`, "Antigravity CLI (`agy`)" | `Antigravity CLI: nothing to configure; isolation is requested per call and probed at dispatch.` |
| **Pi (`pi`)** | None. Pi has no subagent tool and no worktree isolation of its own, so dispatch is serial. | `isolation-confirmation.md` §0 and its Pi binding; `docs/HARNESS-PORTABILITY.md` | `Pi: nothing to configure; no isolation exists, dispatch stays serial.` |
| **OpenClaw** | None evidenced. `sessions_spawn` can request `worktree: true` per call, but nothing here can confirm it without a model call, and no project-local layer for it is cited. | `isolation-confirmation.md` §0; `docs/HARNESS-PORTABILITY.md`, OpenClaw "Worker dispatch and isolation" | `OpenClaw: nothing configured; a per-call worktree request cannot be confirmed without a model call, so dispatch stays serial.` |
| **Hermes Agent** | None evidenced project-local (no project config layer was examined). `delegation.worktree_isolation` lives in the operator's own `~/.hermes/config.yaml` (profile scope), is off by default and cannot be confirmed without a model call. A repo's own `.agents/skills` loading is a different thing and is no route. | `isolation-confirmation.md` §0 and its Hermes binding; `docs/HARNESS-PORTABILITY.md`, Hermes "Worker dispatch and isolation" and "Project-local discovery is not a route" | `Hermes Agent: nothing written. delegation.worktree_isolation is a profile-scope setting; enabling it is an operator step in your own Hermes config, and dispatch stays serial because it cannot be confirmed.` |

A harness is a row to **render**, never a row to extend by guess: adding a project-local write for
another harness needs the same kind of cited evidence omp has, in `docs/HARNESS-PORTABILITY.md`,
first.

## The offer (omp)

Shown once in the plan, in every mode that writes config, whether `setup-config` runs directly or
under `setup-repo`. A dispatch tick never reaches this step and never enables anything.

1. **Decide the default** by running `offer`, which prints the recorded decline, the file's state and
   the recommendation (the next section owns the record):

   ```bash
   bash "$PLUGIN_ROOT/skills/setup-config/scripts/omp-isolation.sh" offer --repo "$PWD"
   ```

   It recommends **Yes** when omp is on `PATH` or the repo already has a `.omp/` directory, and **No**
   otherwise (the plan says omp was not found; the user may still opt in, and the file then helps
   whoever runs omp on this repo). **A recorded decline recommends No whatever else is present.**
   `offer` runs the same read-only probes `plan` does (`omp config get`, which calls no model, and
   the repo's other settings layers); it writes nothing, and nothing under a home directory is
   written, declined or not. It also prints `record_decline`: **record a decline only when the
   operator rejects a Yes recommendation** (`record_decline: true`). Accepting the default No
   (omp not found) records nothing, so no standing decline is created that nobody made.
2. **Plan, read-only.** Pass the tracking target (below):

   ```bash
   bash "$PLUGIN_ROOT/skills/setup-config/scripts/omp-isolation.sh" plan --repo "$PWD" --tracking local|committed
   ```

3. **Print the plan lines** (one block, never repeated per generator): the recommendation and its
   default, or, when `offer` reports `recorded: declined`, the line `Parallel isolation: declined
   earlier (recorded in <source>); not recommended again. Say "opt in" to apply it.` in place of a
   recommendation; the three keys; the **effect on other isolated tasks** (next section); the tracking
   choice; the `diff` the script printed; the one line each for the other six harnesses from the
   table; and, when omp is present, the effective values the plan read (`omp config get`, which
   calls no model) beside what the file would set.
4. **On approval** run `apply` with the previewed `plan_id`; on a decline run nothing, and record it
   (next section) only when `offer` printed `record_decline: true`; a default No records nothing. An explicit `task.isolation.enabled: false` of the operator's own is a
   separate, older way to say no: the script reports it as a `conflict` and never changes it.
5. **Verify and report** with `verify`: `configured` (the file carries the three keys),
   `effective` (what `omp config get` reported: `matches`, `differs` or `unread`) and the fixed
   word `runtime: unconfirmed`. A passing `verify` is configured, never runtime-confirmed.

```bash
bash "$PLUGIN_ROOT/skills/setup-config/scripts/omp-isolation.sh" apply  --repo "$PWD" --plan-id ID --tracking local|committed
bash "$PLUGIN_ROOT/skills/setup-config/scripts/omp-isolation.sh" verify --repo "$PWD" --tracking local|committed
```

What is written, and nothing else (the script header owns the file rules):

```yaml
task:
  isolation:
    enabled: true
    apply: false
    merge: patch
```

### The recorded decline

A decline writes nothing to `.omp/config.yml`, so it is recorded in the repo's own workflow config,
as a frontmatter scalar in the config contract's style (`config-contract.md`, `parallel_isolation`,
which says how it differs from the `none` forms):

```yaml
parallel_isolation: declined
```

- **Where.** One top-level frontmatter line in the one home file: `.claude/sassy-dog/take-it.md`, or
  `dispatch-ready.md` only when the repo has no `take-it.md`. `offer` reads that one file and never
  the other, so deleting the line from the home re-offers. The name is harness-neutral on purpose: it
  records that the operator said no to the project-local isolation offer, not which harness the
  offer was made for, so a harness that later gains a project-local write (the table's own rule)
  starts from the same record. Today only omp has a write, and the other six rows need no record
  because they offer nothing to decline.
- **Recording is part of the plan.** It is one more line in the previewed config diff, written on
  approval like every other key. A direct or `setup-repo` run that writes no config file reports
  that the decline could not be recorded and will be asked again; it creates no file for it. A
  home that cannot be read (`recorded: unreadable`) recommends No and is reported, never guessed at.
- **A refresh carries it.** Frontmatter is regenerated on a refresh, so the line is on the carry
  list in `update-mode.md` beside the `none` values; a refresh shows it and does not recommend Yes.
- **Opting in.** When the operator asks, run the normal `plan` and `apply`: the record never blocks
  them. Once the file carries the keys, `offer` reports `stale_record: true` and the refresh drops
  the line when it regenerates the frontmatter. The file always wins over the record.
- **Not a configuration.** The record means "do not recommend", never "configured" and never
  "isolation is off or on". `take-it` and `dispatch-ready-tick` do not read it and keep their probe,
  checkout guard and serial fallback unchanged; `verify` ignores it and still says
  `runtime: unconfirmed`. An unrecognized value (anything but `declined`) records nothing.

### Effect on other isolated tasks (shown in the plan)

`enabled` lets a task call request an isolated checkout. `apply: false` stops omp applying a worker's
already-pushed patch to the coordinator checkout a second time, and the same setting governs **every**
isolated task in this project: any other isolated task's edits are captured as a patch under omp's
temporary directory and are not applied, so that work must be preserved or integrated on purpose.
`merge: patch` avoids leaving local task branches. Measured behaviour is in `docs/HARNESS-PORTABILITY.md`,
"Isolation checks (#426)" and "(#453)"; the plan quotes none of it.

### Tracking

The file is tracked by default (`committed`) so every clone of the repo carries the choice. In a public
repo the user chooses `local` or `committed` once, for `settings.json` and hooks, under `SKILL.md`'s
"Tracking choice in the plan"; reuse that target for this file rather than asking again. `local` adds one
`/.omp/config.yml` line to the repo's own `info/exclude` (never a shared `.gitignore`, never a profile)
and a checkout elsewhere then lacks the file. `omp config get` reflecting an **untracked** project
file was not run (`#453` ran the committed form), so `verify` is what tells you. A tracked file is never
untracked and an ignore rule is never edited: both are reported.

### States the plan can report

| `state` | Meaning | What happens |
| --- | --- | --- |
| `absent`, `needs-keys` | the file or some keys are missing | `apply` inserts only the missing keys |
| `aligned` | all three keys already hold the values | nothing; a repeat is a no-op |
| `conflict` | a key is present with another value (an explicit choice) | reported, nothing written, no partial insert |
| `unsupported` | any line the script cannot prove ends on its own line (block scalars, quoted or flow values that do not close on their line, a tag, anchor, alias or quoted key at the start of a line, list item or value, tabs, odd whitespace, CRLF) and the structural shapes the script header lists: duplicates, flow `task:`, dotted keys | reported with the reason, never rewritten |
| `layer-conflict`, `layer-unreadable` | `.omp/settings.json` or `.claude/settings.json` disagrees or does not parse | reported, nothing written |
| `blocked` | target `committed`, but an untracked file is ignored by a rule (including this script's own `info/exclude` line from an earlier `local` run) | reported naming the rule, nothing written; `verify` fails too. Remove the rule or choose `local`; the script never edits a rule |

Profile, `PI_CONFIG_FILES` and a `--config` overlay are outside the repo: they show up only in the
effective reads, are never edited, and an effective value that differs after a write is reported, not
fixed.
