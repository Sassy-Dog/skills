#!/usr/bin/env bash
# test-model-tiers.sh — every dispatched agent runs at a TIER, and every tier
# binding in the tree agrees with the one table in docs/MODEL-TIERS.md.
#
# Why this exists: model choice used to be implicit. `take-it` passed no model,
# so its workers inherited the session's; `dispatch-ready` pinned workers to
# Opus as "the cheaper tier relative to the coordinator's session model", a
# premise that died the day the session model became Opus; and nothing set a
# model for review at all, so the orchestrator and up to nine reviewers per PR
# inherited Opus too. Measured over 14 days: 60 worker transcripts and 666
# review-agent transcripts, almost all Opus, burning a weekly budget in 2–3
# days. The fix names a tier at every dispatch site, and this gate is what
# stops it quietly decaying back into inheritance.
#
# The tier is a harness-neutral word (S-Tier/A-Tier/B-Tier/C-Tier) because the skills
# must port to harnesses other than Claude Code. Claude Code and omp both read
# a `model:` frontmatter key but their value spaces are disjoint (`sonnet` vs
# `@task`), so a tier can never live in frontmatter: it is bound at the
# DISPATCH SITE, inline, in one fixed form a cold agent can act on without
# opening another file. Inline copies are safe only because this gate
# re-derives each one from the table — the owner-plus-gate shape this repo uses
# for its label taxonomy, rather than a transcription left to drift.
#
# A binding also carries an EFFORT (light/standard/deep; absent means standard),
# and the doc holds four tables: Tiers, Efforts, Model bindings, Effort bindings
# (issue #668). The gate matches ONLY the bound forms
#   `B-Tier` (Claude Code: `model: "sonnet"` · omp: `model: "@task"` · agy: `Model: "flash"`)
#   `S-Tier` · `deep` (Claude Code: `model: "fable"`, `effort: "xhigh"` · omp: `model: "@slow"` · agy: `Model: "pro"`)
# and never the bare words: `standard` and `light` are ordinary English, and a
# gate keyed on them would fail on prose or, worse, be loosened until it
# checked nothing. The raw Google model column of the doc is documentation only,
# while the `agy` `Model:` column is live and gated alongside Claude Code and omp.
# Codex, Pi (#748), OpenClaw (#749) and Hermes Agent (#750) are deliberately absent: none has a
# tier-shaped selector (Pi's and OpenClaw's `--model` and Hermes's `-m` are operator-chosen model
# names), so a binding cannot name a value for them and the pattern is the three-harness form. A
# `pi:`, `openclaw:` or `hermes:` entry added to a site would not match it. What this gate therefore
# does NOT check is the Pi, OpenClaw or Hermes worker's model and `--thinking` / `--reasoning` choice,
# which docs/MODEL-TIERS.md ("Configured-model harnesses") records as unmeasured.
#
# Seven properties, over every tracked Markdown file under skills/ and agents/
# (6 also reads docs/ and the root AGENTS.md and README.md, and 2 also reads
# docs/MODEL-TIERS.md's own examples):
#
#   1. The four tables parse: a row for each of the four tiers (Tiers and Model
#      bindings), each of the three efforts (Efforts and Effort bindings).
#   2. Every inline binding names a tier in the table, with exactly that row's
#      Claude Code alias, omp role, and agy `Model:` value, and its effort part agrees with the
#      Effort bindings table: `light` -> `effort: "low"`, `standard` (or no
#      effort word) -> no `effort:` key at all, `deep` -> `effort: "xhigh"`.
#      An effort word outside the three, inside a binding, fails here.
#   3. No bare model choice survives outside a binding — a Claude Code alias
#      (`opus|sonnet|haiku|fable`), a full `claude-*` model id, or an agy
#      `Model:` enum (`inherit|flash_lite|flash|pro`), under a YAML-style
#      `model:`/`Model:` or JSON-style `"model":`/`"Model":` key, in either quote
#      style — `model: 'opus'` was once a gap. A bare choice is
#      harness-specific and nobody can rebind it from the table — the shape
#      `dispatch-ready`'s Opus pin had.
#   4. No agents/*.md carries `model:` frontmatter. The dispatch site owns the
#      tier; a frontmatter model is harness-specific and silently loses to (or
#      silently overrides) the site, depending on the harness.
#   5. Each REQUIRED dispatch site still carries its tier, counted PER SITE:
#      the `required` table holds the minimum number of bindings of each tier
#      per file. Removing a binding breaks nothing visible — the agent just
#      inherits the session model again — so presence is asserted, and it is
#      counted rather than merely looked for, because two files bind the same
#      tier twice (take-it's `A-Tier` at step 6 and in §6; the orchestrator's
#      `B-Tier` in Step 3 and in the Parent recovery batch). A per-file "is the
#      tier present anywhere" check let either copy be deleted green, and one of
#      them is Step 3 — the fan-out every PR review takes. The table is the
#      enumerated member list the repo's count rule asks for: a claim that
#      "every dispatch site is tiered" means exactly these.
#   6. No near-miss tier spelling in any tracked Markdown under skills/, agents/
#      or docs/, nor in the root AGENTS.md and README.md. The one spelling is a
#      capital letter, a hyphen and a capital T. CAUGHT: a hyphenated form in any
#      case (`S-tier`, `s-tier`, `S-TIER`, `a-tier`); a joined form (`STier`,
#      `STIER`, `sTier`); and a spaced form for S, B and C (`S tier`, `S Tier`,
#      `B tier`, `C tier`, and a lone lowercase `s tier`). NOT CAUGHT, by design,
#      because each is ordinary English the gate must not fail: the article, as
#      `A tier`, `A Tier of ...` at a sentence start, and `a tier`; and a
#      possessive, `site's tier` or `site’s tier` (straight or curly). So a bare
#      `A tier` or `A Tier` passes. The lowercase spaced forms `a tier`, `b tier`
#      and `c tier` are never flagged, and a lone `s tier` is the only lowercase
#      spaced form that is. The apostrophe exemption (the possessive) belongs to
#      that lone `s tier` pattern alone: the hyphenated, joined and spaced
#      patterns only refuse a word character or a hyphen before them, so a
#      single-quoted `'S-tier'`, `'STier'`, `'B-tier'` or `'B tier'` is caught.
#      The match is on the written form only, so a near-miss inside a code fence
#      is caught too.
#   7. An `effort:` value outside a bound form fails, the effort twin of property
#      3: a valid binding followed by "pass `effort: "max"` on that call" is a
#      per-call override nobody can rebind from the table. Read over skills/ and
#      agents/ with the bindings removed. CAUGHT: the key `effort` (bare, or
#      quoted in either style) followed by a colon and one of Claude Code's five
#      values `low`, `medium`, `high`, `xhigh` or `max`, with or without quotes,
#      and with no word character or hyphen before the key. NOT CAUGHT, by
#      design: the key with no value (prose such as "`effort:` is unset"), a value
#      outside those five, and any longer key that merely ends in `effort`, so
#      `reasoning_effort: "high"` is another vendor's setting and passes.
#
# Wrapping: prose wraps at ~100 columns and take-it's worker template is a
# blockquote, so a binding routinely splits across lines behind `> `. Each file
# is flattened (quote markers stripped, whitespace collapsed) before matching,
# the same treatment the other prose gates give wrapped text.
#
# Mutation-proven below against forty mutants, each of which must FAIL:
#   M1 a binding's Claude Code alias flipped (B-Tier → opus)   -> property 2
#   M2 dispatch-ready's bare `model: "opus"` pin restored     -> property 3
#   M3 an agent given `model: sonnet` frontmatter             -> property 4
#   M4 send-it's `A-Tier` binding deleted                        -> property 5
#   M5 the table's B-Tier row rebound to haiku, sites untouched -> property 2
#   M6 only the orchestrator's Step-3 `B-Tier` binding removed  -> property 5
#   M7 a JSON-style `"model": "claude-sonnet-5"` added         -> property 3
#   M8 a single-quoted `'model': 'opus'` added                 -> property 3
#   M9 the isolation probe worker's `B-Tier` binding removed    -> property 5
#   M10 the supervised serial worker's `B-Tier` binding removed -> property 5
#   M11 take-it's nit roll-in delta-review `A-Tier` binding removed -> property 5
#   M12 dispatch-ready's nit roll-in delta-review `A-Tier` binding removed -> property 5
#   M13 a near-miss `S-tier` added to a skill                  -> property 6
#   M14 a near-miss `s-tier` added to a skill                  -> property 6
#   M15 a near-miss `S tier` added to a skill                  -> property 6
#   M16 a near-miss `STier` added to a skill                   -> property 6
#   M17 a near-miss `B-tier` added to a doc under docs/        -> property 6 (asserts the message)
#   M18 an unknown effort word `heavy` inside a binding         -> property 2
#   M19 a deep binding whose Claude Code effort is `high`       -> property 2
#   M20 a standard binding that sets `effort: "low"`            -> property 2
#   M21 a light binding that omits its `effort:`                -> property 2
#   M22 the Effort bindings table's deep row rebound to `max`, a well-formed
#       deep binding added, sites untouched                     -> property 2
#   M23 the Effort bindings table loses its `deep` row          -> property 1
#   M24 the Model bindings table loses its `C-Tier` row         -> property 1
#   M25 a valid binding, then a per-call `effort: "max"` outside one -> property 7
#   M26 the Tiers table loses its `C-Tier` row                  -> property 1
#   M27 the Efforts table loses its `deep` row                  -> property 1
#   M28 the Effort bindings table gives `standard` a Claude Code effort -> property 1
#   M29 a near-miss `B tier` added to a skill                   -> property 6
#   M30 a near-miss `C tier` added to a skill                   -> property 6
#   M31 a near-miss `S-TIER` added to a skill                   -> property 6
#   M32 a near-miss `S-tier` added to the root AGENTS.md        -> property 6
#   M33 a near-miss `S-tier` added to the root README.md        -> property 6
#   M34 a single-quoted near-miss `'S-tier'` added to a skill   -> property 6
#   M35 an unquoted `effort: max` outside a binding             -> property 7
#   M36 take-it's `S-Tier` · `deep` arbitration binding removed      -> property 5
#   M37 dispatch-ready's `S-Tier` · `light` check-in binding removed -> property 5
#   M38 a binding's agy `Model:` flipped (B-Tier → pro)              -> property 2
#   M39 the table's B-Tier agy column rebound to flash_lite          -> property 2
#   M40 a bare agy `Model: "flash"` outside a tier binding           -> property 3
#   Positive controls (must PASS, so the mutants above fail for their mutation
#   and the gate is not simply hostile to every new form):
#   C1 prose using the bare words `standard`, `light` and `deep`, the article
#      ("a tier", "A tier", "A Tier of work") and a possessive in both apostrophe
#      styles ("each site's tier", "the orchestrator’s tier")
#   C2 a well-formed `S-Tier` · `deep` and an `S-Tier` · `light` binding
#   C4 prose naming the key with no value (`effort:` is unset), and another
#      vendor's `reasoning_effort: "high"`, are not a bare Claude Code effort
#   C3 prose that mentions Gemini CLI and a Google model id is not itself flagged.
#      That Google entries are NOT required is proved by the real tree, whose
#      every binding is Google-free and which passes: no separate control is
#      needed for it, and none greps the tree.
# A gate that passes a mutant is vacuous for that property. Each mutant must
# also fail FOR ITS OWN REASON: an unmutated control copy has to pass first,
# and each mutant's failure output has to name its property. Without both, a
# copy broken in some unrelated way fails every mutant at once, and the whole
# proof reads green while measuring nothing. That is not hypothetical: the
# first draft built its copies from `git ls-files` while the new table was not
# yet tracked, so every copy lacked it, and all five mutants "failed as they
# must" on the missing table alone — one of them without its mutation ever
# having applied.
#
# Source-level: python3 stdlib, no gh, no network.
set -uo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)

command -v python3 >/dev/null 2>&1 || {
    echo "model-tier tests: python3 not found" >&2
    exit 1
}

FAILED=0
ok() { echo "  ok    $1" >&2; }
bad() {
    echo "  FAIL  $1" >&2
    FAILED=1
}

CHECKER=$(mktemp)
WORK=$(mktemp -d)
trap 'rm -f "$CHECKER"; rm -rf "$WORK"' EXIT

cat >"$CHECKER" <<'PY'
import pathlib, re, subprocess, sys
from collections import Counter

root = pathlib.Path(sys.argv[1])
problems = []

TIERS = ("S-Tier", "A-Tier", "B-Tier", "C-Tier")
EFFORTS = ("light", "standard", "deep")

# --- 1. the four tables ------------------------------------------------------
table_path = root / "docs" / "MODEL-TIERS.md"
doc = table_path.read_text() if table_path.is_file() else ""
if not doc:
    problems.append("docs/MODEL-TIERS.md is missing")

def section(name):
    m = re.search(r"^## " + re.escape(name) + r"\s*$(.*?)(?=^## |\Z)", doc, re.M | re.S)
    return m.group(1) if m else ""

def rows(text):
    out = []
    for ln in text.splitlines():
        if ln.startswith("|") and not re.match(r"^\|\s*-", ln):
            out.append([c.strip() for c in ln.strip().strip("|").split("|")])
    return out[1:]  # drop the header row

def tick(cell):
    m = re.match(r"^`([^`]+)`", cell)
    return m.group(1) if m else None

tiers_t = {r[0].strip("`"): r for r in rows(section("Tiers")) if len(r) >= 2}
models_t = {}      # tier -> (claude code alias, omp role, agy Model)
for r in rows(section("Model bindings")):
    if len(r) >= 4 and tick(r[0]) and tick(r[1]) and tick(r[2]) and tick(r[3]):
        models_t[tick(r[0])] = (tick(r[1]), tick(r[2]), tick(r[3]))
efforts_t = {r[0].strip("`") for r in rows(section("Efforts")) if r}
cc_effort = {}     # effort -> the Claude Code effort value, or None when omitted
for r in rows(section("Effort bindings")):
    if len(r) >= 2 and tick(r[0]):
        cc_effort[tick(r[0])] = tick(r[1])   # "omitted (...)" has no leading tick -> None
for tier in TIERS:
    if tier not in tiers_t:
        problems.append(f"Tiers table has no row for tier `{tier}`")
    if tier not in models_t:
        problems.append(f"Model bindings table has no row for tier `{tier}`")
for eff in EFFORTS:
    if eff not in efforts_t:
        problems.append(f"Efforts table has no row for effort `{eff}`")
    if eff not in cc_effort:
        problems.append(f"Effort bindings table has no row for effort `{eff}`")
if cc_effort.get("standard") is not None:
    problems.append("Effort bindings table gives `standard` a Claude Code effort; it must be omitted")

# --- the scan set: tracked *.md under skills/ and agents/ --------------------
def tracked(pattern):
    out = subprocess.run(["git", "-C", str(root), "ls-files", pattern],
                         capture_output=True, text=True).stdout.split()
    return [root / p for p in out]

files = tracked("skills/*.md") + tracked("agents/*.md")
docs_files = tracked("docs/*.md") + tracked("AGENTS.md") + tracked("README.md")
if not files:
    # an empty scan set would pass every property below vacuously
    problems.append("scan set is empty — every property below would pass vacuously")

def flatten(text):
    lines = [re.sub(r"^\s*(>\s?)+", "", ln) for ln in text.splitlines()]
    return re.sub(r"\s+", " ", " ".join(lines))

# `TIER` [· `EFFORT`] (Claude Code: `model: "A"`[, `effort: "E"`] · omp: `model: "@R"` · agy: `Model: "G"`)
bind_re = re.compile(
    r"`([^`]+)`(?: · `([^`]*)`)? \(Claude Code: `model: \"(\w+)\"`"
    r"(?:, `effort: \"(\w+)\"`)? · omp: `model: \"(@\w+)\"` · agy: `Model: \"(\w+)\"`\)")
bare_re = re.compile(
    r"[\"']?(?:model[\"']?\s*:\s*[\"']?(?:opus|sonnet|haiku|fable|claude-[\w.-]+)"
    r"|Model[\"']?\s*:\s*[\"']?(?:inherit|flash_lite|flash|pro))\b")
# bare Claude Code effort value outside a binding (property 7): the closed value set,
# quoted or not, with a left boundary so `reasoning_effort` is not this key. Prose
# naming the key with no value (`effort:` is unset) is untouched.
bare_effort_re = re.compile(
    r"(?<![\w-])[\"']?effort[\"']?\s*:\s*[\"']?(?:low|medium|high|xhigh|max)\b[\"']?")
# near-miss tier spellings. Not flagged, because English: the article (`A tier`,
# `a tier`) and a possessive (`site's tier`, curly apostrophe too).
# The apostrophe exemption is the possessive's, so only the lone `s tier` pattern
# carries it: the other three refuse just a word character or a hyphen before them,
# which lets a single-quoted `'S-tier'` through to be caught.
_nb = r"(?<![\w-])"
_nbp = r"(?<![\w'\u2019-])"
near_res = [
    re.compile(_nb + r"[SABCsabc]-(?i:tier)\b"),     # hyphenated, any case
    re.compile(_nb + r"[SABCsabc](?:[Tt]ier|TIER)\b"),  # joined
    re.compile(_nb + r"[SBC] (?i:tier)\b"),          # spaced, S B C only
    re.compile(_nbp + r"s tier\b"),                  # a lone lowercase s
]

def check_bindings(rel, flat):
    n = 0
    found = Counter()
    for tier, eff, cc, cce, omp, agy in bind_re.findall(flat):
        n += 1
        found[tier] += 1
        # --- 2. each binding agrees with its rows ---------------------------
        if tier not in models_t:
            problems.append(f"{rel}: binds unknown tier `{tier}`")
        elif (cc, omp, agy) != models_t[tier]:
            problems.append(
                f"{rel}: tier `{tier}` bound to Claude Code `{cc}` · omp `{omp}` · agy `{agy}`, "
                f"table says `{models_t[tier][0]}` · `{models_t[tier][1]}` · `{models_t[tier][2]}`")
        effort = eff or "standard"
        if effort not in EFFORTS:
            problems.append(f"{rel}: binding of tier `{tier}` names unknown effort `{effort}`")
        elif effort in cc_effort and (cce or None) != cc_effort[effort]:
            problems.append(
                f"{rel}: tier `{tier}` at effort `{effort}` sets Claude Code effort "
                f"`{cce or 'none'}`, table says `{cc_effort[effort] or 'none'}`")
    return n, found

tiers_by_file = {}
n_bindings = 0
for f in files:
    rel = str(f.relative_to(root))
    text = f.read_text()
    flat = flatten(text)
    n, found = check_bindings(rel, flat)
    n_bindings += n
    tiers_by_file[rel] = found
    # --- 3. no bare alias outside a binding --------------------------------
    for m in bare_re.finditer(bind_re.sub("", flat)):
        problems.append(f"{rel}: bare `{m.group(0)}` outside a tier binding")
    # --- 7. no bare Claude Code effort outside a binding --------------------
    for m in bare_effort_re.finditer(bind_re.sub("", flat)):
        problems.append(f"{rel}: bare `{m.group(0)}` outside a tier binding — an effort is set by its binding")
    # --- 4. no model: frontmatter on agents --------------------------------
    if rel.startswith("agents/"):
        fm = re.match(r"\A---\n(.*?)\n---", text, re.S)
        if fm and re.search(r"^model:", fm.group(1), re.M):
            problems.append(f"{rel}: carries `model:` frontmatter — the dispatch site owns the tier")

# the doc's own example bindings obey the same tables (never counted as sites)
if doc:
    check_bindings("docs/MODEL-TIERS.md", flatten(doc))

if n_bindings == 0:
    problems.append("no tier bindings found anywhere — the binding pattern matches nothing")

# --- 6. no near-miss tier spelling in skills, agents or docs ------------------
for f in files + docs_files:
    rel = str(f.relative_to(root))
    for lineno, ln in enumerate(f.read_text().splitlines(), 1):
        ln = re.sub(r"`?(?<![\w-])[SABC]-Tier\b`?", "", ln)   # the one right spelling, removed first
        for rx in near_res:
            for m in rx.finditer(ln):
                problems.append(f"{rel}:{lineno}: near-miss tier spelling `{m.group(0)}` — write S-Tier, A-Tier, B-Tier or C-Tier")

# --- 5. required dispatch sites keep their tier -------------------------------
# Minimum bindings per (file, tier). Each count is a set of dispatch sites:
required = {
    # §5 worker dispatch (B-Tier); step-6 orchestrator + §6 coordinator gate + §6 nit roll-in
    # delta review (A-Tier ×3)
    # plus the two arbitration sites (#667): S-Tier deep for a disputed or persistent finding,
    # S-Tier light for the scheduled check-in
    "skills/take-it/SKILL.md": {"B-Tier": 1, "A-Tier": 3, "S-Tier": 2},
    # the isolation probe worker (#451), the supervised serial worker (#484), and
    # the three agy dispatch sites (probe, parallel worker, reviewer fan-out, #747)
    "skills/take-it/references/isolation-confirmation.md": {"B-Tier": 5},
    # §5 worker model policy (B-Tier); §2 coordinator review + §2 nit roll-in delta review (A-Tier ×2)
    # plus its own two arbitration sites (#667), deep and light, the same pair
    "skills/dispatch-ready-tick/SKILL.md": {"B-Tier": 1, "A-Tier": 2, "S-Tier": 2},
    # §4 review gate
    "skills/send-it/SKILL.md": {"A-Tier": 1},
    # Step 3 fan-out + Parent recovery batch
    "agents/pr-review-orchestrator.md": {"B-Tier": 2},
    # Phase 1 audit fan-out
    "skills/assess-it/SKILL.md": {"B-Tier": 1},
    # audit Dispatch rule + refute-pass skeptics
    "skills/assess-it/orchestration.md": {"B-Tier": 2},
    # org-sweep subagent fan-out
    "skills/whats-on-fire/references/cloud-fallback.md": {"B-Tier": 1},
}
for rel, need in required.items():
    have = tiers_by_file.get(rel, Counter())
    for tier, n in sorted(need.items()):
        if have[tier] < n:
            problems.append(
                f"{rel}: required dispatch tier `{tier}` bound {have[tier]}x, needs at least {n}x")

for p in problems:
    print(p)
print(f"BINDINGS {n_bindings}")
sys.exit(1 if problems else 0)
PY

# --- the real tree ------------------------------------------------------------
out=$(python3 "$CHECKER" "$ROOT")
status=$?
n=$(printf '%s\n' "$out" | sed -n 's/^BINDINGS //p')
if [ "$status" = 0 ]; then
    ok "the four tables parse; $n inline bindings agree with them, model and effort"
    ok "no bare model alias outside a binding; no agent carries model: frontmatter"
    ok "every required dispatch site carries its tier"
    ok "no near-miss tier spelling in skills, agents, docs, AGENTS.md or README.md; no bare effort outside a binding"
else
    printf '%s\n' "$out" | grep -v '^BINDINGS ' | while IFS= read -r line; do bad "$line"; done
fi

# --- mutation proof: each mutant must FAIL, for its own reason ----------------
# A copy of just what the checker reads, as a throwaway git repo so its
# `git ls-files` scan behaves exactly as it does on the real tree.
make_copy() {
    local dst="$WORK/$1"
    mkdir -p "$dst"
    (cd "$ROOT" && git ls-files 'skills/*.md' 'agents/*.md' 'docs/*.md' AGENTS.md README.md) |
        while IFS= read -r p; do
            mkdir -p "$dst/$(dirname "$p")"
            cp "$ROOT/$p" "$dst/$p"
        done
    # The table is read by path, never via ls-files — copy it by path too, or
    # a not-yet-tracked table silently vanishes from every copy.
    mkdir -p "$dst/docs"
    cp "$ROOT/docs/MODEL-TIERS.md" "$dst/docs/MODEL-TIERS.md"
    git -C "$dst" init -q
    git -C "$dst" add -A >/dev/null 2>&1
    printf '%s' "$dst"
}

# Mutate in place; exit non-zero when the anchor is absent, so a mutant that
# never applied is reported as broken rather than counted as a proof.
mutate() { # mutate <file> <regex> <replacement>
    python3 - "$1" "$2" "$3" <<'PY'
import pathlib, re, sys
p = pathlib.Path(sys.argv[1]); s = p.read_text()
new, n = re.subn(sys.argv[2], lambda _m: sys.argv[3], s, count=1)
if not n:
    sys.exit(1)
p.write_text(new)
PY
}

# expect_fail <name> <copy dir> <substring its failure must contain>
expect_fail() {
    local name=$1 dst=$2 why=$3 out
    git -C "$dst" add -A >/dev/null 2>&1
    if out=$(python3 "$CHECKER" "$dst" 2>&1); then
        bad "$name: mutant PASSED — that property is vacuous"
    elif grep -qF -- "$why" <<<"$out"; then
        ok "$name: fails, naming its own property"
    else
        bad "$name: fails, but NOT for its own reason (wanted '$why') — the proof measures something else"
    fi
}

d=$(make_copy control)
if python3 "$CHECKER" "$d" >/dev/null 2>&1; then
    ok "control: an unmutated copy passes, so each mutant below fails for its mutation"
else
    bad "control: an UNMUTATED copy fails — every mutant below would 'fail' vacuously"
fi

d=$(make_copy m1)
mutate "$d/skills/take-it/SKILL.md" 'Claude Code: `model: "sonnet"`' 'Claude Code: `model: "opus"`' ||
    bad "M1: mutation did not apply"
expect_fail "M1 flipped binding alias" "$d" 'table says'

d=$(make_copy m2)
printf '\nPass `model: "opus"` on every dispatched Agent call.\n' >>"$d/skills/dispatch-ready-tick/SKILL.md"
expect_fail "M2 bare Opus pin restored" "$d" 'outside a tier binding'

d=$(make_copy m3)
mutate "$d/agents/security-reviewer.md" '\A---\n' $'---\nmodel: sonnet\n' ||
    bad "M3: mutation did not apply"
expect_fail "M3 agent model: frontmatter" "$d" 'carries `model:` frontmatter'

d=$(make_copy m4)
mutate "$d/skills/send-it/SKILL.md" ' at `A-Tier` \(Claude Code:\s*`model: "opus"` · omp:\s*`model: "@default"` · agy:\s*`Model: "pro"`\)' '' ||
    bad "M4: mutation did not apply"
expect_fail "M4 required A-Tier site removed" "$d" 'required dispatch tier `A-Tier` bound 0x'

d=$(make_copy m5)
mutate "$d/docs/MODEL-TIERS.md" '\| `B-Tier` \| `sonnet` \|' '| `B-Tier` | `haiku` |' ||
    bad "M5: mutation did not apply"
expect_fail "M5 table row rebound, sites untouched" "$d" 'table says `haiku`'

d=$(make_copy m6)
mutate "$d/agents/pr-review-orchestrator.md" ' at\s+`B-Tier` \(Claude Code:\s*`model: "sonnet"` · omp:\s*`model: "@task"` · agy:\s*`Model: "flash"`\)' '' ||
    bad "M6: mutation did not apply"
expect_fail "M6 one of two orchestrator B-Tier sites removed" "$d" 'required dispatch tier `B-Tier` bound 1x, needs at least 2x'

d=$(make_copy m7)
printf '\nConfigure with `"model": "claude-sonnet-5"` for this call.\n' >>"$d/skills/take-it/SKILL.md"
expect_fail "M7 JSON-style full model id" "$d" 'outside a tier binding'

d=$(make_copy m8)
printf "\nPass \`'model': 'opus'\` here.\n" >>"$d/skills/dispatch-ready-tick/SKILL.md"
expect_fail "M8 single-quoted bare pin" "$d" 'outside a tier binding'

d=$(make_copy m9)
mutate "$d/skills/take-it/references/isolation-confirmation.md" ' at `B-Tier` \(Claude Code:\s*`model: "sonnet"` · omp:\s*`model: "@task"` · agy:\s*`Model: "flash"`\)' '' ||
    bad "M9: mutation did not apply"
expect_fail "M9 isolation probe worker's B-Tier site removed" "$d" 'isolation-confirmation.md: required dispatch tier `B-Tier` bound 4x, needs at least 5x'

d=$(make_copy m10)
mutate "$d/skills/take-it/references/isolation-confirmation.md" 'serial worker, a dispatch at `B-Tier` \(Claude Code:\s*`model: "sonnet"` · omp:\s*`model: "@task"` · agy:\s*`Model: "flash"`\)' 'serial worker' ||
    bad "M10: mutation did not apply"
expect_fail "M10 serial worker's B-Tier site removed" "$d" 'isolation-confirmation.md: required dispatch tier `B-Tier` bound 4x, needs at least 5x'

d=$(make_copy m11)
mutate "$d/skills/take-it/SKILL.md" 'Dispatch the same agent at `A-Tier` \(Claude Code:\s*`model:\s*"opus"` · omp:\s*`model:\s*"@default"` · agy:\s*`Model:\s*"pro"`\) with `base_override`' 'Dispatch the same agent with `base_override`' ||
    bad "M11: mutation did not apply"
expect_fail "M11 take-it nit roll-in delta review's A-Tier site removed" "$d" 'take-it/SKILL.md: required dispatch tier `A-Tier` bound 2x, needs at least 3x'

d=$(make_copy m12)
mutate "$d/skills/dispatch-ready-tick/SKILL.md" 'a delta review through `base_override` at `A-Tier` \(Claude Code: `model: "opus"` · omp: `model:\s*"@default"` · agy: `Model:\s*"pro"`\)' 'a delta review through `base_override`' ||
    bad "M12: mutation did not apply"
expect_fail "M12 dispatch-ready-tick nit roll-in delta review's A-Tier site removed" "$d" 'dispatch-ready-tick/SKILL.md: required dispatch tier `A-Tier` bound 1x, needs at least 2x'

# --- the effort dimension and the spelling rule (#668) -------------------------
# Positive controls first: the new forms must PASS, or the mutants below could be
# failing because the gate is hostile to every non-standard binding.
expect_pass() { # expect_pass <name> <copy dir>
    local name=$1 dst=$2 out
    git -C "$dst" add -A >/dev/null 2>&1
    if out=$(python3 "$CHECKER" "$dst" 2>&1); then
        ok "$name: passes"
    else
        bad "$name: FAILED, but it is well-formed: $(head -n 3 <<<"$out" | tr '\n' ' ')"
    fi
}

# Well-formed non-standard bindings, as they would appear at a dispatch site.
DEEP='`S-Tier` · `deep` (Claude Code: `model: "fable"`, `effort: "xhigh"` · omp: `model: "@slow"` · agy: `Model: "pro"`)'
LIGHT='`S-Tier` · `light` (Claude Code: `model: "fable"`, `effort: "low"` · omp: `model: "@slow"` · agy: `Model: "pro"`)'

d=$(make_copy c1)
printf '\nKeep the prompt light, the checks standard and the review deep. A tier of work is not a tier word.\n' >>"$d/skills/take-it/SKILL.md"
printf "\nA Tier of work, a tier of work, each site's tier and the orchestrator’s tier are English.\n" >>"$d/skills/take-it/SKILL.md"
expect_pass "C1 bare effort words, the article and both possessive styles are never matched" "$d"

d=$(make_copy c2)
printf '\nArbitrate at %s; check in at %s.\n' "$DEEP" "$LIGHT" >>"$d/skills/take-it/SKILL.md"
expect_pass "C2 a well-formed S-Tier deep binding and light binding" "$d"

d=$(make_copy c3)
printf '\nGemini CLI subagents take gemini-4-hydrogen; the Google column is documentation only.\n' >>"$d/skills/take-it/SKILL.md"
expect_pass "C3 Google prose is not flagged, and (real tree) no binding needs a Google entry" "$d"

d=$(make_copy m13)
printf '\nRun this at S-tier.\n' >>"$d/skills/take-it/SKILL.md"
expect_fail "M13 near-miss S-tier" "$d" 'near-miss tier spelling `S-tier`'

d=$(make_copy m14)
printf '\nRun this at s-tier.\n' >>"$d/skills/take-it/SKILL.md"
expect_fail "M14 near-miss s-tier" "$d" 'near-miss tier spelling `s-tier`'

d=$(make_copy m15)
printf '\nRun this at S tier.\n' >>"$d/skills/take-it/SKILL.md"
expect_fail "M15 near-miss S tier" "$d" 'near-miss tier spelling `S tier`'

d=$(make_copy m16)
printf '\nRun this at STier.\n' >>"$d/agents/security-reviewer.md"
expect_fail "M16 near-miss STier, in an agent" "$d" 'near-miss tier spelling `STier`'

d=$(make_copy m17)
printf '\nThe workers run at B-tier.\n' >>"$d/docs/ARCHITECTURE.md"
expect_fail "M17 near-miss B-tier, in docs/" "$d" 'near-miss tier spelling `B-tier`'

d=$(make_copy m18)
printf '\nArbitrate at `S-Tier` · `heavy` (Claude Code: `model: "fable"` · omp: `model: "@slow"` · agy: `Model: "pro"`).\n' >>"$d/skills/take-it/SKILL.md"
expect_fail "M18 unknown effort word inside a binding" "$d" 'unknown effort `heavy`'

d=$(make_copy m19)
printf '\nArbitrate at `S-Tier` · `deep` (Claude Code: `model: "fable"`, `effort: "high"` · omp: `model: "@slow"` · agy: `Model: "pro"`).\n' >>"$d/skills/take-it/SKILL.md"
expect_fail "M19 deep binding with the wrong Claude Code effort" "$d" 'at effort `deep` sets Claude Code effort `high`, table says `xhigh`'

d=$(make_copy m20)
printf '\nRun at `B-Tier` (Claude Code: `model: "sonnet"`, `effort: "low"` · omp: `model: "@task"` · agy: `Model: "flash"`).\n' >>"$d/skills/take-it/SKILL.md"
expect_fail "M20 standard binding that sets an effort" "$d" 'at effort `standard` sets Claude Code effort `low`, table says `none`'

d=$(make_copy m21)
printf '\nCheck in at `S-Tier` · `light` (Claude Code: `model: "fable"` · omp: `model: "@slow"` · agy: `Model: "pro"`).\n' >>"$d/skills/take-it/SKILL.md"
expect_fail "M21 light binding that omits its effort" "$d" 'at effort `light` sets Claude Code effort `none`, table says `low`'

d=$(make_copy m22)
printf '\nArbitrate at %s.\n' "$DEEP" >>"$d/skills/take-it/SKILL.md"
mutate "$d/docs/MODEL-TIERS.md" '\| `deep` \| `xhigh` \|' '| `deep` | `max` |' ||
    bad "M22: mutation did not apply"
expect_fail "M22 Effort bindings deep row rebound, a deep site untouched" "$d" 'table says `max`'

d=$(make_copy m23)
mutate "$d/docs/MODEL-TIERS.md" '\| `deep` \| `xhigh` \|[^\n]*\n' '' ||
    bad "M23: mutation did not apply"
expect_fail "M23 Effort bindings table loses its deep row" "$d" 'Effort bindings table has no row for effort `deep`'

d=$(make_copy m24)
mutate "$d/docs/MODEL-TIERS.md" '\| `C-Tier` \| `haiku` \|[^\n]*\n' '' ||
    bad "M24: mutation did not apply"
expect_fail "M24 Model bindings table loses its C-Tier row" "$d" 'Model bindings table has no row for tier `C-Tier`'


d=$(make_copy m25)
printf '\nArbitrate at %s, then pass `effort: "max"` on that call.\n' "$DEEP" >>"$d/skills/take-it/SKILL.md"
expect_fail "M25 per-call effort outside a binding" "$d" 'bare `effort: "max"` outside a tier binding'

d=$(make_copy m26)
mutate "$d/docs/MODEL-TIERS.md" '\| `C-Tier` \| 4 \|[^\n]*\n' '' ||
    bad "M26: mutation did not apply"
expect_fail "M26 Tiers table loses its C-Tier row" "$d" 'Tiers table has no row for tier `C-Tier`'

d=$(make_copy m27)
mutate "$d/docs/MODEL-TIERS.md" '\| `deep` \| The model[^\n]*\n' '' ||
    bad "M27: mutation did not apply"
expect_fail "M27 Efforts table loses its deep row" "$d" 'Efforts table has no row for effort `deep`'

d=$(make_copy m28)
mutate "$d/docs/MODEL-TIERS.md" '\| `standard` \| omitted \(the agent' '| `standard` | `low` (the agent' ||
    bad "M28: mutation did not apply"
expect_fail "M28 standard bound to a Claude Code effort" "$d" '`standard` a Claude Code effort; it must be omitted'

d=$(make_copy m29)
printf '\nRun this at B tier.\n' >>"$d/skills/take-it/SKILL.md"
expect_fail "M29 near-miss B tier" "$d" 'near-miss tier spelling `B tier`'

d=$(make_copy m30)
printf '\nRun this at C tier.\n' >>"$d/skills/take-it/SKILL.md"
expect_fail "M30 near-miss C tier" "$d" 'near-miss tier spelling `C tier`'

d=$(make_copy m31)
printf '\nRun this at S-TIER.\n' >>"$d/skills/take-it/SKILL.md"
expect_fail "M31 near-miss S-TIER" "$d" 'near-miss tier spelling `S-TIER`'

d=$(make_copy m32)
printf '\nThe orchestrator runs at S-tier.\n' >>"$d/AGENTS.md"
expect_fail "M32 near-miss S-tier in the root AGENTS.md" "$d" 'near-miss tier spelling `S-tier`'

d=$(make_copy m33)
printf '\nThe orchestrator runs at S-tier.\n' >>"$d/README.md"
expect_fail "M33 near-miss S-tier in the root README.md" "$d" 'near-miss tier spelling `S-tier`'

d=$(make_copy m34)
printf "\nThe orchestrator runs at 'S-tier' and 'STier'.\n" >>"$d/skills/take-it/SKILL.md"
expect_fail "M34 a single-quoted near-miss 'S-tier'" "$d" 'near-miss tier spelling `S-tier`'

d=$(make_copy m35)
printf '\nPass effort: max on that call.\n' >>"$d/skills/take-it/SKILL.md"
expect_fail "M35 an unquoted per-call effort outside a binding" "$d" 'bare `effort: max` outside a tier binding'

d=$(make_copy m36)
mutate "$d/skills/take-it/SKILL.md" '`S-Tier` · `deep` \(Claude\s+Code:\s*`model:\s*"fable"`,\s*`effort:\s*"xhigh"`\s*·\s*omp:\s*`model:\s*"@slow"`\s*·\s*agy:\s*`Model:\s*"pro"`\)' 'the top tier' ||
    bad "M36: mutation did not apply"
expect_fail "M36 take-it's arbitration binding removed" "$d" 'take-it/SKILL.md: required dispatch tier `S-Tier` bound 1x, needs at least 2x'

d=$(make_copy m37)
mutate "$d/skills/dispatch-ready-tick/SKILL.md" 'or at `S-Tier` · `light` \(Claude Code: `model:\s*"fable"`, `effort: "low"` · omp: `model: "@slow"` · agy: `Model: "pro"`\)' 'or at the top tier' ||
    bad "M37: mutation did not apply"
expect_fail "M37 dispatch-ready-tick's scheduled check-in binding removed" "$d" 'dispatch-ready-tick/SKILL.md: required dispatch tier `S-Tier` bound 1x, needs at least 2x'

d=$(make_copy m38)
mutate "$d/skills/take-it/SKILL.md" 'agy: `Model: "flash"`' 'agy: `Model: "pro"`' ||
    bad "M38: mutation did not apply"
expect_fail "M38 flipped agy binding alias" "$d" 'table says `sonnet` · `@task` · `flash`'

d=$(make_copy m39)
mutate "$d/docs/MODEL-TIERS.md" '\| `B-Tier` \| `sonnet` \| `@task` \| `flash` \|' '| `B-Tier` | `sonnet` | `@task` | `flash_lite` |' ||
    bad "M39: mutation did not apply"
expect_fail "M39 agy table column rebound, sites untouched" "$d" 'table says `sonnet` · `@task` · `flash_lite`'

d=$(make_copy m40)
printf '\nPass `Model: "flash"` on every agy subagent call.\n' >>"$d/skills/take-it/SKILL.md"
expect_fail "M40 bare agy Model pin outside a tier binding" "$d" 'outside a tier binding'

d=$(make_copy c4)
printf '\nThe field `effort:` is unset here, and a vendor may take reasoning_effort: "high" instead.\n' >>"$d/skills/take-it/SKILL.md"
expect_pass "C4 the key with no value, and another vendor's reasoning_effort, are not a bare effort" "$d"

if [ "$FAILED" = 0 ]; then
    echo "model-tier tests: all green" >&2
    exit 0
else
    echo "model-tier tests: FAILURES above" >&2
    exit 1
fi
