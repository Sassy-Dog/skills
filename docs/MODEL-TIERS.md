# Model tiers

Every dispatch site this plugin has names a **tier**, not a model. A tier is a harness-neutral
word, and each harness binds it to its own model. This file is the single home of that binding.
`scripts/test-model-tiers.sh` holds the sites to it, and its `required` table is the enumerated list
of those sites. "Every dispatch site" means exactly that list. A new site joins it in the same PR
that adds the site, or it inherits the session model unchecked.

There are four tables below, one per question: which tiers exist (Tiers), which efforts exist
(Efforts), which model a tier runs on (Model bindings) and which provider setting an effort maps to
(Effort bindings). One binding changes in one place, without reading the others.

## Tiers

A tier is a rank and a use, nothing harness-specific. The grade carries its own order: S above A
above B above C. A tier is always written exactly `S-Tier`, `A-Tier`, `B-Tier` or `C-Tier`: a capital
letter, a hyphen and a capital T, in backticks. A bare letter is never a tier, because `A` and `B`
also label the options in decision prompts and in take-it attempt records.

| Tier | Rank | Used for |
| --- | --- | --- |
| `S-Tier` | 1 | review-finding arbitration (`take-it` §6, `dispatch-ready-tick` §2): `deep` for a disputed or persistent finding, `light` for the scheduled check-in every third round |
| `A-Tier` | 2 | the resolved review agent (`review_agent:`, by default `pr-review-orchestrator`): the integration pass and the Blocking-vs-Nits judgement |
| `B-Tier` | 3 | implementation workers (`take-it`, `dispatch-ready-tick`); the nine `*-reviewer` agents in both review modes; `assess-it`'s refute-pass skeptics; `whats-on-fire`'s org-sweep subagents |
| `C-Tier` | 4 | reserved — nothing dispatches here today |

Rank 1 is the strongest. History: these were named `astra`, `sol`, `terra` and `luna` until
2026-11-27, and those names said nothing about which tier was stronger. The legacy-name guard
(`scripts/check-legacy-names.sh`) keeps the old names from coming back.

## Efforts

An effort is how hard the model thinks, independent of which model it is. A dispatch site must name
a tier. It may name an effort, and naming none means `standard`. An effort is always `light`,
`standard` or `deep`, lowercase and in backticks.

| Effort | Meaning |
| --- | --- |
| `light` | The fewest thinking tokens per turn the model offers. Cheapest and fastest. |
| `standard` | The provider's default for that model. Every dispatch site runs at this except the two arbitration sites, which bind `deep` and `light` at `S-Tier`. |
| `deep` | The model's highest level short of an unbounded one. |

`standard` is deliberately not the same level on every model: Carbon's default is `medium`, Neon's
is `high`. It means "what the provider tuned this model to run at", not one fixed number. Claude
Code's `max` is not bound, because nothing needs it; if a site ever does, it can be added as a
fourth effort.

## Model bindings

Tier to model, verified 2026-11-27 (Antigravity CLI `agy` column added 2026-12-10, verified on `agy` 1.5.28). The Claude Code column is the value for the Agent tool's
`model` parameter. The omp column is an omp role alias, and it resolves to whatever model that role
is configured to use. The `agy` column is the value for `invoke_subagent`'s `Model` parameter (`inherit | flash_lite | flash | pro`).

| Tier | Claude Code `model:` | omp role | agy `Model:` | Anthropic model | Google model |
| --- | --- | --- | --- | --- | --- |
| `S-Tier` | `fable` | `@slow` | `pro` | `claude-fable-5-2` | `gemini-4-carbon` |
| `A-Tier` | `opus` | `@default` | `pro` | `claude-opus-5-5` | `gemini-4-neon` |
| `B-Tier` | `sonnet` | `@task` | `flash` | `claude-sonnet-5-5` | `gemini-4-hydrogen` |
| `C-Tier` | `haiku` | `@smol` | `flash_lite` | `claude-haiku-5-5` | `gemini-3.5-flash-lite` |

The omp aliases are task-tool bindings, not CLI model selectors. The supervised serial
transport resolves `modelRoles.task` to a concrete `omp --model` selector, falling back
explicitly to configured `modelRoles.default` when task is unset and reporting that fallback.
Missing configuration is a pre-claim hold, never an invented model or a profile write.
On omp 18.8.5 the literal CLI selector `@task` was rejected; the shared invocation lives in
`skills/take-it/references/isolation-confirmation.md`.

The `agy` `Model:` column is live and gated by `scripts/test-model-tiers.sh`: `invoke_subagent`
accepts only the four enum values (`inherit`, `flash_lite`, `flash`, `pro`) and carries no raw
model ID or effort parameter (`S-Tier` and `A-Tier` both map to `pro`, `B-Tier` to `flash`, and
`C-Tier` to `flash_lite`). On `agy`'s non-interactive CLI (`agy --print`), pass a concrete model
from `agy models` and `--effort` from the Effort bindings table below.

The raw **Google model** column stays documentation only for direct API / CLI model selection; no
dispatch site carries a raw `gemini-*` ID:

- Gemini CLI custom subagents take a `model:` frontmatter key with a full ID, or `inherit` by
  default. Antigravity CLI replaced Gemini CLI for unpaid and Google One users on 2026-06-18. omp
  could bind its roles to these IDs.
- Neon and Carbon need the paid API tier. Hydrogen and Flash-Lite are also on the free tier.
- **Pin the IDs.** Google documents no per-family `-latest` alias, only the `gemini-flash-latest`
  naming pattern, so these IDs do not follow new releases on their own, and Google is already
  rerouting retired IDs (`gemini-2.5-pro` and `gemini-2.5-flash` from 2026-12-01). Re-verify both Google columns (this one and the thinking levels in
  Effort bindings) when Google support lands.
- **Price** per 1M tokens (input / output), read 2026-11-27: Carbon $2 / $10, a promotion that runs
  until Nov 30 (the pricing page shows $4 / $20 from Dec 1); Neon $3 / $15; Hydrogen $1.50 / $7.50;
  Flash-Lite $0.30 / $2.50.
- **Argon is deliberately not bound.** Google calls it its "efficient Gemini 4 frontier reasoning
  model", with lower token spend per turn than Carbon, and `S-Tier` · `light` (Carbon at `low`)
  covers that need. Argon appears nowhere on Google's choosing-a-model page, and Gemini CLI's docs
  say it "has not been optimized for Gemini 4 Argon". Revisit only if Carbon at `low` turns out too
  slow or too costly.
- Google's own task guidance
  ([choosing a model](https://aistudio.google.com/docs/choosing-a-model), read 2026-11-27) matches
  the tier uses: Hydrogen for "parallel worker subagents" (`B-Tier`: workers and the nine
  reviewers), Neon where "a developer or coding agent is waiting on the response" (`A-Tier`: the
  orchestrator), Carbon for "deep verification" and to escalate to when Neon at high or xhigh
  "gets stuck" (`S-Tier`), and Flash-Lite as the "fastest, lowest-cost general model for
  high-volume tasks" (`C-Tier`). Its rule, "pick the lowest thinking_level that passes your quality
  bar", is why every site defaults to `standard` and `deep` is opt-in.

## Effort bindings

Effort to each provider's setting, verified 2026-11-27. Gemini's levels are per model and are set
with the API's `thinking_level` parameter (Google's "General-purpose and reasoning models" table:
Carbon `low`, `medium` (default), `high`; Neon and Hydrogen `low`, `medium`, `high` (default),
`xhigh`; Flash-Lite `minimal` (default), `low`, `medium`, `high`).

| Effort | Claude Code `effort:` | agy `invoke_subagent` / CLI `--effort` | Carbon | Neon | Hydrogen | Flash-Lite | omp |
| --- | --- | --- | --- | --- | --- | --- | --- |
| `light` | `low` | none on `invoke_subagent` (CLI `--effort low`) | `low` | `low` | `low` | `minimal` | verify |
| `standard` | omitted (the agent's usual effort, not the session's) | none on `invoke_subagent` (CLI `--effort` omitted) | `medium` (its default) | `high` (its default) | `high` (its default) | `minimal` (its default) | verify |
| `deep` | `xhigh` | none on `invoke_subagent` (CLI `--effort xhigh`) | `high` | `xhigh` | `xhigh` | `high` | verify |

- **Claude Code** reads `effort` on the Agent tool, and its documentation says to set it only when
  the user, or an instruction such as a skill, asks. A skill's inline binding is exactly that
  instruction. `standard` sets none.
- **Antigravity CLI (`agy`)** `invoke_subagent` accepts no effort parameter (its inline binding
  carries `Model:` only and runs at the model's default effort). Its non-interactive CLI (`agy --print`)
  accepts `--effort none|low|medium|high|xhigh|max`, bound in the table above.
- **Google `standard` sets the default value explicitly.** The page lists each model's default but
  does not say what omitting `thinking_level` does, so `standard` writes the default level until
  omitting it is confirmed to give the same result.
- **omp is still to verify.** If omp has no effort setting, its half of a binding carries the model
  only, and this table should record that omp runs every effort at its default. If omp would
  otherwise inherit the session's thinking level, `standard` has to be bound explicitly there.

## Why tiers, and why at the dispatch site

**Implementation and fan-out review run at `B-Tier`, and this is a cost decision.** A measured
14-day window had 60 worker transcripts and 666 review-agent transcripts, nearly all inheriting
the session's Opus model. `dispatch-ready` also pinned its workers to Opus, on the stated premise
that Opus was "the cheaper tier relative to the coordinator's session model". That premise stopped
holding once the session model itself became Opus. One judgement-heavy agent per PR stays at
`A-Tier`: the orchestrator, which derives Blocking from Nits and runs the cross-surface integration
pass. The one `S-Tier` site is **arbitration** (#667): when a Blocking finding persists, a fix
oscillates, a worker disputes a finding or the coordinator is unsure, a read-only agent at
`S-Tier` · `deep` returns one verdict and the coordinator follows it without a human. A wrong call
there either stalls a PR or accepts a real defect, and it fires rarely, so it takes the strongest
model. The scheduled check-in every third round runs at `S-Tier` · `light`, which is cheap enough
to leave on.

**A tier word never goes in `model:` frontmatter.** Claude Code and omp both read a `model:` key,
but their value spaces do not overlap: Claude Code takes `sonnet`, `opus` and the like, while omp
takes `@task`, `@smol` and the like, or a provider id. A tier word is valid in neither. So
**agent files stay model-free**, and the tier is chosen where the agent is dispatched. The same
reviewer then runs at the same tier from every caller, and one table rebinds every site.

**Each dispatch site carries its binding inline.** A `standard` site, which is every site but the two arbitration sites,
looks like this:

```text
`B-Tier` (Claude Code: `model: "sonnet"` · omp: `model: "@task"` · agy: `Model: "flash"`)
```

Any other effort adds the effort word and its Claude Code value:

```text
`S-Tier` · `deep` (Claude Code: `model: "fable"`, `effort: "xhigh"` · omp: `model: "@slow"` · agy: `Model: "pro"`)
```

A cold sub-agent or a `/loop` tick acts on the text in front of it and never opens this file, so
the binding has to be at the site. The copies are safe because the gate re-derives each one from
the tables above, both the model and the effort part. A binding that disagrees with its rows fails
CI. So does a bare `model: "opus"` left outside a binding, a bare `effort:` followed by one of
Claude Code's five values (`low`, `medium`, `high`, `xhigh` or `max`, quoted or not) outside a
binding, an effort word other than the three, a near-miss tier spelling, and removing a required
site's binding. Only the bound forms are matched,
never the bare words, because `standard` and `light` are ordinary English.

## Configured-model harnesses

Codex, Pi (`pi`), OpenClaw (`openclaw`) and Hermes Agent (`hermes`) have no tier-to-model binding
and no column in the tables above. None takes a tier-shaped selector: the `--model` of Pi, OpenClaw
and Hermes (`-m`) is a model name the operator chose, and none of the four resolves a role alias the
way omp does. A dispatch site's inline binding therefore carries no `pi`, `openclaw` or `hermes`
entry, and `scripts/test-model-tiers.sh` neither requires nor accepts one (its binding pattern is
the three-harness form). A Pi, OpenClaw or Hermes serial worker runs on the operator's configured
model whatever tier the site names. That is a documented limit, not a verified mapping:

- **Model.** The Pi runner reads `defaultProvider` and `defaultModel` from
  `$PI_CODING_AGENT_DIR/settings.json` (default `~/.pi/agent/settings.json`) and passes
  `<provider>/<model>` as `--model`. The OpenClaw runner reads `openclaw config get
  agents.defaults.model.primary` and passes that `provider/model` ref as `--model`. The Hermes
  runner reads `hermes config get model.default` and passes it as `-m`; the provider stays whatever
  the profile's `model.provider` says. Nothing is read from a role table, and a missing value stops
  before the claim (`serial runner model unresolved`). The harness never invents a model. Hermes can
  pin its own sub-agents separately (`delegation.model`, `delegation.provider`), which the serial
  worker does not use.
- **Effort.** Pi's `--thinking` accepts `off|minimal|low|medium|high|xhigh|max`, OpenClaw's
  `agent exec --thinking` accepts `off|minimal|low|medium|high|xhigh|adaptive|max|ultra`, and
  Hermes's `chat --reasoning` accepts `none|minimal|low|medium|high|xhigh|max|ultra`. Each serial
  runner binds `light` to `low`, `deep` to `xhigh`, and omits the flag for `standard` so the
  operator's own default applies. These follow the Claude Code column of the Effort bindings table
  and were not measured on a model: no provider was configured when they were written.

## What a tier does not cover

A tier makes the *model choice* portable. The dispatch mechanics are still Claude-Code-shaped: the
Agent tool, `isolation: "worktree"`, the Skill tool, and `${CLAUDE_PLUGIN_ROOT}`. A harness that
runs these skills still has to supply those mechanics. [`HARNESS-PORTABILITY.md`](HARNESS-PORTABILITY.md)
inventories them, records omp's documented equivalent for each, and sets out the options.

The coordinator itself is not tiered. `take-it` and `dispatch-ready-tick` coordinate from whatever session
invoked them, and only the agents they dispatch carry a tier.

## Adding a harness

1. Add a column to the Model bindings table, and one to the Effort bindings table. Every tier and
   every effort needs a value, and the reserved tiers too, so a later site can adopt them without
   a table edit.
2. Extend the inline form in every binding with `· <harness>: \`<value>\``. Then extend the gate's
   binding pattern and table parse to match. Land all three in the same PR, or every site fails the
   gate at once.
