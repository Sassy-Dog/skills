#!/usr/bin/env bash
# test-auto-merge-policy.sh — pins the FAIL-CLOSED merge policy of setup-deps'
# dependabot-auto-merge template (template version 4, runner hardened in 5), and
# the all-checks gate that template (version 8, pusher check in 9) and the
# deps-cadence impl (version 12, pusher check, bound enqueue and a per-repo
# deadline in 13) both run before arming auto-merge.
#
# Version 5 (#527, part of #515) adds a third property that is not a merge
# condition: the job runs on `ubuntu-latest`, hard-coded. It hands the org-wide
# App token to the runner's local `gh`, and a persistent shared self-hosted
# runner can carry a PATH-shadowing `gh` or a modified tool cache from any
# earlier job, in any repo. Modelled on test-deps-cadence-policy.sh property 9;
# `{{RUNNER}}` is refused as well as any self-hosted label, because a render
# fact would let a consumer re-open the hole.
#
# Versions 1-3 shipped two fail-open conditions to every consumer, found by a
# security review on 2026-10-11 while francisco rendered the template:
#
#   1. The merge step ran on `update-type != 'version-update:semver-major'`.
#      fetch-metadata emits an EMPTY update-type when it cannot classify a bump,
#      and `'' != 'version-update:semver-major'` is true — so an unclassified
#      bump was enqueued exactly as if it were a patch.
#   2. The job gated only on the PR AUTHOR being dependabot[bot]. A `synchronize`
#      run triggered by a human or agent pushing to a Dependabot branch passed
#      that gate, minted the write-capable App token, and enqueued their
#      unreviewed commit.
#
# Both are the kind of defect actionlint cannot see: the expressions are valid,
# just permissive. So this gate asserts the policy itself, on the template
# source (not a render — the conditions are identical in both merge arms, and
# test-template-actionlint.sh already proves the renders lint):
#
#   - the job `if:` requires the author AND github.actor to be dependabot[bot]
#   - every step that runs `gh pr merge` matches semver-minor / semver-patch
#     with `==` only — no `!=` anywhere in its condition
#   - the hold step is the exact complement (`!=` minor `&&` `!=` patch), so
#     every PR either merges or is held with a comment, never neither
#
# Version 7 (#628) adds a fourth property: the DIRECT_MERGE arm chooses its merge
# method at run time. GitHub refuses a method the repo disallows, so the literal
# `--squash` it used to carry failed every Dependabot PR in a squash-disabled
# repo. Pinned source-level (no gh, no network): the direct arm's `gh pr merge`
# line is exactly `gh pr merge --auto "$method" --delete-branch --match-head-commit
# "$GATE_SHA" "$PR_URL"` (the head binding is #700), so no literal method flag in
# any spelling, and "$method" is not dropped; the step reads
# squashMergeAllowed, mergeCommitAllowed and rebaseMergeAllowed; and it has an
# `exit 1` for an unreadable read and another for "no method allowed", each
# BEFORE the `gh pr merge` line. The merge-queue arm keeps plain `--auto`
# (`gh pr merge --auto --match-head-commit "$GATE_SHA" "$PR_URL"`, no method
# flag). These #628 pins read the text, not the behaviour; the shell logic is
# linted by shellcheck and actionlint via test-template-actionlint.sh. The method
# derivation is executed only on its squash-allowed path (by #700's
# `arm_exec_check`, below, whose fake `gh` answers `repo view` with squash
# allowed); its merge, rebase, no-method and unreadable paths are not executed
# here. It shares with merge-shepherd.sh's merge_method() (whose behaviour
# test-poll-queue-eject.sh executes) the order squash, merge, rebase
# and failing closed on an unreadable or empty read. It does NOT share the
# multi-line-output rejection: merge_method() rejects it, the template's `read -r`
# takes the first line (`gh repo view` with that --jq always prints one line).
# Not pinned: the method ORDER and the malformed-output handling (text-level pins
# there would only restate the script).
#
# The #628 mutants: "hardcoded --squash restored", "short -s restored",
# 'dropped "$method"', "gh pr merge before the settings read", "no read of
# mergeCommitAllowed", "unreadable read does not exit", "no-method path falls
# through", "merge-queue arm gains a method flag". The "before the settings read"
# mutant also asserts that both its substitutions applied.
#
# Vacuous-green guard: zero merge steps found is a FAILURE (a renamed command
# or reflowed step would otherwise check nothing). Mutation-proof: every mutant
# is applied to a copy and must fail the check. They are: the three regressions
# above (merge on != semver-major, author-only job gate, hold only semver-major),
# the two runner mutants (a render-fact runner and a self-hosted runs-on; the
# runner is hard-coded ubuntu-latest), and the #628 mutants listed above.
#
# Version 13 (#730) executes the hold step too (`hold_exec_check`): a held PR gets one
# comment per update type however often it is rebased (first run posts, a second run
# with that comment present posts nothing, another update type still posts, a
# comment that only QUOTES the hold text, mid-body or at the start of a later line,
# does not suppress it, while a multi-line comment whose FIRST line is the hold does,
# and so does one among several others, leading whitespace ignored as the reducer
# ignores it; an unreadable comment list fails with an ::error:: and posts nothing), the comment's
# first line still STARTS with the held-for-a-human text (a downstream reducer matches
# that prefix, so a marker may only be appended), and both gates' failed head read
# leaves the head empty (case I2: the fake gh prints GitHub's error JSON on stdout as
# the real one does, and the timeout comment's marker is exactly `sha=` with nothing
# after it). Eight hold mutants (the substring grep (`grep -qF` on each comment's first line, labelled "not anchored to the start of a line") drops only the line-start anchor and the quoting case h5 kills it; reading every line of a comment drops the first-line limit and h5 kills that too; dropping the leading-whitespace strip is killed by the indented case, h7) and one head-read mutant per template. The fake gh runs the step's own --jq against a GitHub-shaped comments.json in those cases. NOT covered: the
# credential wording in the header and the missing-secret error, which no case executes
# (both names are only read by a person).
#
# Version 8 (#696) adds the all-checks gate, which is EXECUTED rather than read:
# see the long comment above the "all-checks gate" section below. That section
# reads three tracked templates (this one, the deps-cadence impl, and the
# codegen workflow for one phrase), runs their real step bodies against a fake
# `gh`, and mutation-proves each guard. The earlier sections stay source-level.
#
# Version 8 also binds both Dependabot arm steps to the head the gate judged
# (#700): each passes `--match-head-commit "$GATE_SHA"` (the gate's `sha` output),
# and fails with an `::error::` when GitHub refuses it, so a commit pushed after
# the gate is not armed. An EMPTY `GATE_SHA` fails before any `gh` call, because
# an empty value could leave the arm unbound. The binding is checked at the source
# level (the exact arm lines, `GATE_SHA` from the gate's output, the `||` error)
# and executed by `arm_exec_check`, whose fake `gh` refuses a bound `pr merge`
# whose head differs from the PR's, and accepts an unbound one whatever the head.
# Six #700 mutants: the green condition, the head binding and the empty-head
# guard, each dropped from each of the two steps (gmutate replaces the first
# occurrence only, so the direct step's green mutant is anchored on the
# multi-line env block ending in `REPO:`, which, of the two arm steps, only the
# direct step carries).
#
# Version 9 / impl version 13 (#706) add three more properties, all executed or
# pinned below:
#
#   - WHO PUSHED THE GATED HEAD. Both gates follow a head that moves while they
#     wait (that is how a lockfile-sync or codegen repair gets gated), and used
#     to adopt whatever head anyone with write access pushed, which undid the
#     author-and-actor guard above for a gate already running. A `pusher` step
#     between the gate and the arm steps now walks GitHub's repository activity
#     records (`GET /repos/{owner}/{repo}/activity`, one entry per push with its
#     before, after and actor) from the judged head back to the head the run
#     started on, and refuses (result `refused`, a comment of its own, nothing
#     armed) unless every push on the way is attributed to an allowed pusher:
#     dependabot[bot] and the App's bot in the Dependabot template, the App's bot
#     alone in the cadence. No entry, a pusher outside the list, a null actor and
#     a failed read all refuse. `pusher_exec_check` executes the step's real body
#     for an App push, a Dependabot force-push, a person's push, a person's push
#     buried under an App push, an unattributable head, a failed read, a null
#     actor, an empty head and a branch created by Dependabot. Each fake entry
#     carries a DECOY `commit_author` that is always allowed, so a mutant that
#     takes the commit author as the pusher is caught. The comment step's `if:`
#     and every arm step's `if:` must carry the new result (static pins), so a
#     refused head never ends silently and never arms.
#   - THE CADENCE ENQUEUE IS BOUND. `gh pr merge --auto --match-head-commit
#     "$GATE_SHA" "$PR_URL"`, no method flag (a method flag silently never merges
#     under a queue), and the commit list the codegen hold reads must END at
#     GATE_SHA or the step refuses (a list read from a different head is not
#     evidence about the gated one). Executed by enqueue_exec_check.
#   - A TRAILER HOLD IS NOT SILENT (#721). With a codegen commit lacking the trailer
#     and no codegen review comment on the PR, the enqueue step writes a hold body
#     (marker `sha=<gated head> codegen-hold`, the codegen commit, the bound arm
#     command behind the every-check wait) and outputs result=held, which the
#     comment step's `if:` carries; with the review comment present it writes
#     nothing; a repeat on one head is the comment step's marker dedupe. Executed by
#     enqueue_exec_check and comment_exec_check. A comment list that cannot be read
#     fails the step on the hold path (an ::error::, no body, no result, no arm) and on the
#     no-hold path (an ::error::, no arm), because it cannot be told from "no codegen
#     comment". NOT covered: that the live
#     codegen workflow's own comment is the one detected (the phrase is pinned
#     against the codegen template elsewhere), and the head moving between the gate
#     and the hold (#720's known gap, unchanged).
#   - THE CADENCE DEADLINE IS A SETTING, AND THE ARM TOKEN IS MINTED AFTER THE
#     GATE. The gate's default deadline is GATE_MINUTES * 60 (render-cadence.sh
#     --gate-minutes, default 45; test-deps-cadence-render.sh pins the render),
#     open-pr's timeout-minutes is GATE_MINUTES + 15, and the enqueue and comment
#     steps use a token minted after the gate, so the token minted before the push
#     no longer caps the wait. Pinned in gate_static_check.
#   - THE AUTO-MERGE DEADLINE IS THE SAME SETTING (#719). dependabot-auto-merge's
#     gate also defaults to GATE_MINUTES * 60, GATE_MINUTES rides one line a
#     re-render reads back, and the job's timeout-minutes is the render's
#     GATE_JOB_MINUTES (GATE_MINUTES + 15). It was a fixed 2700 s in a fixed
#     60-minute job through template version 11. Pinned in gate_static_check, with
#     a mutant for each literal coming back; render-auto-merge.sh's substitution
#     and its precedence are pinned by test-deps-cadence-render.sh, because this
#     gate is in BASH32_EXEMPT and the script must run under bash 3.2.
#
# No real gh, no network, no actionlint; perl for the literal-string mutations.
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TEMPLATE="$ROOT/skills/setup-deps/references/templates/dependabot-auto-merge.template.yml"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

fail=0
ok()  { echo "  ok   $*"; }
bad() { echo "  FAIL $*"; fail=1; }

MINOR="steps.meta.outputs.update-type == 'version-update:semver-minor'"
PATCH="steps.meta.outputs.update-type == 'version-update:semver-patch'"
NOT_MINOR="steps.meta.outputs.update-type != 'version-update:semver-minor'"
NOT_PATCH="steps.meta.outputs.update-type != 'version-update:semver-patch'"
AUTHOR="github.event.pull_request.user.login == 'dependabot[bot]'"
ACTOR="github.actor == 'dependabot[bot]'"

# step_ifs <file> <pattern> — prints the `if:` line of every step whose body
# contains <pattern> (fixed string), one per line. Steps start at
# `      - name:` (6-space indent) — the template's only step indent.
step_ifs() {
    awk -v pat="$2" '
        function flush() { if (has && cond != "") print cond; else if (has) print "<no if>"; has = 0; cond = "" }
        /^      - name:/ { flush(); instep = 1; next }
        /^    [a-z]/     { flush(); instep = 0 }
        instep && /^        if:/ { cond = $0 }
        instep && index($0, pat) { has = 1 }
        END { flush() }
    ' "$1"
}

# check <file> — 0 when the policy holds, 1 (with reasons on stdout) otherwise.
check() {
    local f="$1" rc=0 job runs merges holds line

    job="$(grep -E '^    if:' "$f")"
    if [[ "$job" != *"$AUTHOR"* || "$job" != *"$ACTOR"* || "$job" != *"&&"* ]]; then
        echo "job if: must require author AND actor == dependabot[bot]: ${job:-<none>}"; rc=1
    fi

    runs="$(grep -E '^    runs-on:' "$f")"
    if [ "$runs" != "    runs-on: ubuntu-latest" ]; then
        echo "the job must hard-code runs-on: ubuntu-latest (no render fact, no self-hosted label): ${runs:-<none>}"; rc=1
    fi

    merges="$(step_ifs "$f" 'gh pr merge')"
    if [ -z "$merges" ]; then
        echo "no step runs 'gh pr merge' — the check would cover nothing"; rc=1
    fi
    while IFS= read -r line; do
        [ -z "$line" ] && continue
        if [[ "$line" != *"$MINOR"* || "$line" != *"$PATCH"* || "$line" == *"!="* ]]; then
            echo "merge step must match minor/patch explicitly with == only: $line"; rc=1
        fi
    done <<<"$merges"

    holds="$(step_ifs "$f" 'held for a human')"
    if [ -z "$holds" ]; then
        echo "no hold step found"; rc=1
    fi
    while IFS= read -r line; do
        [ -z "$line" ] && continue
        if [[ "$line" != *"$NOT_MINOR"* || "$line" != *"$NOT_PATCH"* || "$line" != *"&&"* || "$line" == *"=="* ]]; then
            echo "hold step must be the exact complement (!= minor && != patch): $line"; rc=1
        fi
    done <<<"$holds"
    method_check "$f" || rc=1
    return "$rc"
}

# method_check <file> — the direct arm picks its merge method at run time.
method_check() {
    local f="$1" rc=0 step lines mline lastexit k ctx qstep qlines
    step="$(awk '/^      - name:/ { on = ($0 ~ /Auto-merge minor\/patch once checks pass/) } on' "$f")"
    if [ -z "$step" ]; then
        echo "no direct-merge step ('Auto-merge minor/patch once checks pass') found"; return 1
    fi
    lines="$(grep -E '^[[:space:]]*gh pr merge' <<<"$step" | sed 's/ || {.*$//')"
    if [ "$(grep -c . <<<"$lines")" != 1 ]; then
        echo "the direct-merge step must run exactly one gh pr merge"; rc=1
    fi
    # Pin the exact line. A regex over long flags alone let `-s` (short squash)
    # and a dropped "$method" (which refuses in a non-interactive run) through.
    if [ "$(sed 's/^[[:space:]]*//' <<<"$lines")" != 'gh pr merge --auto "$method" --delete-branch --match-head-commit "$GATE_SHA" "$PR_URL"' ]; then
        echo "the direct-merge gh pr merge must be exactly: gh pr merge --auto \"\$method\" --delete-branch --match-head-commit \"\$GATE_SHA\" \"\$PR_URL\" (got: $lines)"; rc=1
    fi
    grep -qF 'GATE_SHA: ${{ steps.gate.outputs.sha }}' <<<"$step" || { echo "the direct-merge step does not take GATE_SHA from the gate's sha output"; rc=1; }
    grep -q '|| {.*::error::.*exit 1; }$' <<<"$(grep -E '^[[:space:]]*gh pr merge' <<<"$step")" || { echo "the direct-merge step does not say why a refused bound arm failed"; rc=1; }
    for k in squashMergeAllowed mergeCommitAllowed rebaseMergeAllowed; do
        grep -q "$k" <<<"$step" || { echo "the direct-merge step does not read $k"; rc=1; }
    done
    grep -q 'Could not read the merge methods' <<<"$step" || { echo "no fail-closed exit for an unreadable settings read"; rc=1; }
    grep -q 'allows no merge method' <<<"$step" || { echo "no fail-closed exit for a repo that allows no method"; rc=1; }
    # Each of those messages must be followed by an `exit 1` on the next line,
    # and every exit must precede the merge line.
    ctx="$(grep -A1 'Could not read the merge methods' <<<"$step")"
    if ! grep -q 'exit 1' <<<"$ctx"; then
        echo "the unreadable-read path does not exit 1"; rc=1
    fi
    ctx="$(grep -A1 'allows no merge method' <<<"$step")"
    if ! grep -q 'exit 1' <<<"$ctx"; then
        echo "the no-method-allowed path does not exit 1"; rc=1
    fi
    mline="$(grep -nE '^[[:space:]]*gh pr merge' <<<"$step" | head -1 | cut -d: -f1)"
    lastexit="$(grep -n 'exit 1' <<<"$step" | grep -v 'gh pr merge' | tail -1 | cut -d: -f1)"
    if [ -z "$mline" ] || [ -z "$lastexit" ] || [ "$lastexit" -ge "$mline" ]; then
        echo "the direct-merge step's failure exits must all precede gh pr merge"; rc=1
    fi
    # The merge-queue arm keeps plain --auto with no method flag.
    qstep="$(awk '/^      - name:/ { on = ($0 ~ /Enqueue minor\/patch/) } on' "$f")"
    qlines="$(grep -E '^[[:space:]]*gh pr merge' <<<"$qstep")"
    if [ "$(grep -c . <<<"$qlines")" != 1 ] || [ "$(sed 's/^[[:space:]]*//; s/ || {.*$//' <<<"$qlines")" != 'gh pr merge --auto --match-head-commit "$GATE_SHA" "$PR_URL"' ]; then
        echo "the merge-queue arm must be exactly: gh pr merge --auto --match-head-commit \"\$GATE_SHA\" \"\$PR_URL\" (plain --auto, no method flag; got: $qlines)"; rc=1
    fi
    grep -qF 'GATE_SHA: ${{ steps.gate.outputs.sha }}' <<<"$qstep" || { echo "the merge-queue step does not take GATE_SHA from the gate's sha output"; rc=1; }
    grep -q '|| {.*::error::.*exit 1; }$' <<<"$qlines" || { echo "the merge-queue step does not say why a refused bound arm failed"; rc=1; }
    return "$rc"
}

echo "auto-merge policy:"

if out="$(check "$TEMPLATE")"; then
    ok "template fails closed (explicit minor/patch, author+actor gate, complementary hold)"
    n="$(step_ifs "$TEMPLATE" 'gh pr merge' | wc -l | tr -d ' ')"
    ok "covered $n merge step(s)"
else
    while IFS= read -r l; do bad "$l"; done <<<"$out"
fi

# --- mutations: each historical regression must fail the check ---------------
# mutate <name> <from> <to> — LITERAL replacement (perl \Q…\E): the patterns
# carry `[bot]`, `$`, `{` and `|`, which sed would read as regex syntax.
mutate() {
    local name="$1" m="$WORK/mutant.yml"
    FROM="$2" TO="$3" perl -0777 -pe 's/\Q$ENV{FROM}\E/$ENV{TO}/g' "$TEMPLATE" > "$m"
    if cmp -s "$m" "$TEMPLATE"; then
        bad "mutation ($name) changed nothing, so it proves nothing (template reworded?)"
    elif check "$m" >/dev/null; then
        bad "mutation ($name) PASSED the check — the gate cannot catch it"
    else
        ok "mutation ($name) fails the check"
    fi
}

MAJOR_NE="steps.meta.outputs.update-type != 'version-update:semver-major'"
MAJOR_EQ="steps.meta.outputs.update-type == 'version-update:semver-major'"
mutate "merge on != semver-major" "$MINOR || $PATCH" "$MAJOR_NE"
mutate "author-only job gate"     " && $ACTOR"        ""
mutate "hold only semver-major"   "$NOT_MINOR && $NOT_PATCH" "$MAJOR_EQ"
mutate "runner as a render fact"  'runs-on: ubuntu-latest' 'runs-on: {{RUNNER}}'
mutate "self-hosted runs-on"      'runs-on: ubuntu-latest' 'runs-on: [self-hosted, linux, sassy-dog]'

mutate "hardcoded --squash restored" 'gh pr merge --auto "$method" --delete-branch' 'gh pr merge --auto --squash --delete-branch'
mutate "short -s restored" 'gh pr merge --auto "$method" --delete-branch' 'gh pr merge --auto -s --delete-branch'
mutate 'dropped "$method"' 'gh pr merge --auto "$method" --delete-branch' 'gh pr merge --auto --delete-branch'
# Moving the merge above the settings read: delete the final merge line and
# re-insert it before the read, so only the exit-before-merge pin can catch it.
m="$WORK/mutant.yml"
perl -0777 -pe 'my ($l) = /\n( *gh pr merge --auto "\$method"[^\n]*)\n/; s/\n *gh pr merge --auto "\$method"[^\n]*\n/\n/; s/( *)(if ! settings=)/$l\n$1$2/' "$TEMPLATE" > "$m"
# Both substitutions must have applied, or the mutant could pass for the wrong
# reason (only the delete, or only the insert): the merge line must now occur
# exactly once, and on an earlier line than the settings read.
mline='gh pr merge --auto "$method" --delete-branch --match-head-commit'
mcount="$(grep -cF -- "$mline" "$m")"
mfirst="$(grep -nF -- "$mline" "$m" | head -n1 | cut -d: -f1)"
rfirst="$(grep -n 'if ! settings=' "$m" | head -n1 | cut -d: -f1)"
if cmp -s "$m" "$TEMPLATE"; then
    bad "mutation (gh pr merge before the settings read) changed nothing"
elif [ "$mcount" != 1 ] || [ -z "$mfirst" ] || [ -z "$rfirst" ] || [ "$mfirst" -ge "$rfirst" ]; then
    bad "mutation (gh pr merge before the settings read) did not apply both substitutions (merge line count $mcount, at line ${mfirst:-none}, read at ${rfirst:-none})"
elif check "$m" >/dev/null; then
    bad "mutation (gh pr merge before the settings read) PASSED the check"
else
    ok "mutation (gh pr merge before the settings read) fails the check"
fi
mutate "no read of mergeCommitAllowed" 'mergeCommitAllowed' 'mergeX'
mutate "unreadable read does not exit" 'Could not read the merge methods allowed on $REPO; not merging."
            exit 1' 'Could not read the merge methods allowed on $REPO; not merging."
            true'
mutate "no-method path falls through" 'Not merging."
            exit 1
          fi
          gh pr merge' 'Not merging."
          fi
          gh pr merge'
mutate "merge-queue arm gains a method flag" 'gh pr merge --auto --match-head-commit' 'gh pr merge --auto --squash --match-head-commit'

# =============================================================================
# The ALL-CHECKS GATE (#696: dependabot-auto-merge template version 8, the
# deps-cadence impl version 12). Executed, not read.
#
# `gh pr merge --auto` and the merge queue wait only for the repo's REQUIRED
# checks. A monthly refresh PR merged over a failing non-required mobile e2e
# check, and the app crashed at launch. Both templates now carry a gate step
# that reads every check run and commit status on the PR head and enqueues
# only when each is success, skipped or neutral.
#
# What is executed: the gate step's real `run:` body in each template against a
# fake `gh` (one scenario directory per case: head sha, check-run rows, status
# rows, per-poll overrides, a switch that fails the first N reads), plus the
# comment step in each template, the cadence enqueue step, and (#700) both
# Dependabot arm steps (head unmoved arms with the exact arguments, head moved
# does not arm and says why, empty GATE_SHA fails closed). Cases: all green
# (success, skipped, neutral and a success status), a failing run, cancelled,
# timed_out and action_required runs, a failing and a pending status, pending
# turning green, a check that registers late, no checks at all, a head that
# moves, pending still at the timeout, checks unreadable at the timeout, a read
# that fails once and recovers, the job's own check ignored, a check name with
# spaces, slashes and parentheses. The enqueue step: green, the PR closed, the
# head moved, a codegen human-review comment. The comment step: once, and not
# twice for the same head. Round 1 (#696) adds: a red head repaired by a push is
# gated and arms, a red head that never moves is red after the red grace (case N: the default grace outlasts its deadline, so it ends at the deadline), the
# enqueue step's fail-closed codegen hold (a codegen commit without the
# Codegen-Review: not-required trailer holds, an unreadable or empty commit list
# fails, no codegen commit arms), the subject and trailer spelled identically in
# both templates, and the dependabot job's job-level concurrency group. Default
# gate timeout in the cases is 30s (GATE_TEST_TIMEOUT; mutants run at MUTANT_DEADLINE, below); any
# case whose correct path can outlast the mutant deadline (red and timeout cases,
# and green case P, which needs about 9s) sets its own GATE_TIMEOUT_SECS, so no
# green case races whole-second SECONDS ticks. Structural guard (#696 f9): before
# scoring a check's mutants, gmutate runs that check once on the UNMODIFIED
# template at the mutant deadline and, if it fails, reports `bad` and scores none
# of them, because a baseline that cannot pass makes every mutant read as caught
# (the self-check below proves the guard fires, and that a null mutant, a
# comment-word edit, is reported as passing the check).
#
# Fail-fast (#699): a mutant need only be shown to fail, so gmutate sets
# GATE_FAIL_FAST=1 and gate_exec_check stops after the first case group that
# failed (the slowest real-time cases run last, in the order N, O, Q, P, so only a
# mutant every earlier case passed reaches them; G2 and I wait about 2s each on a
# real deadline and run earlier). The baseline and the null mutant never set
# it, so the unmodified template still runs every case.
#
# Mutant deadline (#709): mutants (and the baseline and null-mutant runs) use a fixed
# default gate deadline, MUTANT_DEADLINE=10s, up from 4s. Alone, the default-deadline
# cases finished in at most 0.44s and the pusher cases in 0.03s (2026-12-04), so 10s
# is more than twenty times the work; a fixed 4s lost to two overlapping preflights
# three times in #707 and #708. Deriving the deadline from the measured baseline, the
# first idea, cannot work: the baseline times the whole check, which holds about 18s of
# fixed real-time waits (cases P, G2, I, N, Q and O), so its time does not track load
# and the derived value always clamped to its ceiling. Only a mutant that ends in a
# timeout waits the longer deadline, so the cost is small.
#
# Whole-second bars (#709): the cases whose subject is a time (N, Q, P, O) no longer
# count how many polls fit in a deadline, because a slow poll reaches a deadline in
# fewer polls. N, Q and P count whole clock seconds the way the gate does. The gate
# sets SECONDS to 0 and leaves its wait at `SECONDS >= deadline`, and bash counts
# from the second in which SECONDS was assigned, so a correct gate can leave after
# just over (deadline - 1) real seconds. The suite reads its own SECONDS before the
# gate starts and again after it returns, so its count covers a wider interval than
# the gate's own and cannot be smaller: load cannot fail a correct gate on these bars.
# N: a red head that never moves is back after at least 2 whole seconds (its 2s
# deadline). Q: a failed check beside a running one is back after at least 3 (its 3s
# deadline). P: the fake gh stamps each head read in the case's own scratch directory
# (polltimes), the whole second by truncation; green must come at least GATE_SETTLE_SECS
# (4) whole seconds after the poll that first served the new head, whose stamp precedes
# the gate's own read of that head, with the closing reading after the settle test.
# The case fails when that poll has no stamp. O is the exception: it is an upper
# bound, red under 6s of poll stamps against a 10s deadline, and a single poll of about
# 5s would break it. O also asserts at least two polls, which a correct gate needs for
# the grace to pass, barring a clock tick falling between two reads on its first poll.
# Missing stamps fail the check rather than reading as a span of zero.
#
# Which mutant each bar decides, under fail-fast: O catches "no red grace", Q catches
# "red grace ignores a running check", P catches "settle measured from gate start".
# "red ends the wait at once" is stopped earlier, by case M, and "no settle time" by
# G2. No mutant is decided at N's bar; N only guards the unmodified gate.
#
# What this does not cover. Any case can still fail by reaching MUTANT_DEADLINE or P's
# own 30s deadline under extreme load, and a mutant that should survive can then be
# read as caught for that reason; nothing detects it. A mutant survives, loudly (the
# run fails with `PASSED the check`), when the rest of its run crosses a bar: P's
# "settle measured from gate start" does so when its polls are slow enough that 4 whole
# seconds pass between the new head and green.
#
# Nit roll-in (#696 d1, d2): a red head with EVERY check completed (so no
# sibling repair workflow is still running) reports red once the red grace
# (GATE_RED_GRACE_SECS, 300s default) has passed with the head unmoved, long
# before the deadline; a failed check beside a still-running one keeps the wait
# going whatever the grace. The settle time counts from when the CURRENT head
# was first seen, so a repaired head with no checks registered yet cannot read
# green on zero checks; the red grace counts from red_since (set once every
# check on the current head has completed and at least one failed; cleared by a
# pending check, an all-passing read or a head move, a reset no case pins). The
# deadline stays fixed from the start of the step, and its result is final (red
# with a failed check; timeout when checks are pending, unreadable, or all
# passing but not yet settled). Cases O, P and Q; mutants: settle from gate
# start, no red grace, the grace ignoring a running check.
#
# Static pins: the gate precedes the App-token mint (dependabot) or follows the
# PR step (cadence); every step that runs `gh pr merge` is gated on
# `steps.gate.outputs.result == 'green'`; the gate reads with the built-in
# token (read-only), never the App token; checks and statuses are `read`
# permissions; both gates' deadline is GATE_MINUTES * 60 and their job's timeout follows the render setting, and the enqueue and comment steps use `arm_token`, minted after the gate;
# the codegen workflow still writes the phrase the cadence enqueue step looks
# for.
#
# NOT claimed: that a real GitHub run behaves the same. The fake `gh` answers
# what the step asks (head sha, TSV rows), so a changed API shape is not caught
# here. The gate reads the combined status (one entry per context, latest
# state) and the latest check run per name (the check-runs default filter); a
# re-run that supersedes a failure is therefore seen, a failure that was
# superseded by a newer green run of the same name is not. A check that
# registers after the PR has been green and stable for two polls is missed:
# the settle time and the two-identical-polls rule narrow that window, they do
# not close it. No checks at all, after the settle time, is green (vacuous).
#
# Mutants (each applied to both templates' gate): skipped not passing, neutral
# not passing, a failing status passing, a pending status failing, an
# unfinished run passing, the two-identical-polls rule gone, the settle time
# gone, a timeout read as green, a deadline with failures read as a timeout, a red
# head that ends the wait at once (f3: a repair push must be gated), an
# unreadable head tolerated, the job's own check not ignored, the arm line
# gone from the comment, the head left out of the stability signature. And in
# the enqueue and comment steps: the closed-PR, moved-head, codegen-hold and
# once-per-head guards each removed, and each Dependabot merge step losing its green
# condition, its head binding (#700) or its empty-head guard (#700).
# #729 extends the moved-head case to exercise the shared comment step with
# the generated body twice. A mutant that drops the body must fail.
#
# Event-driven template (#790, dependabot-auto-merge-event.template.yml version 1):
#   Adds static, execution (against fake `gh`), and mutation-proof checks for
#   the opt-in `workflow_run` template: job `if:` fork/non-PR rejection,
#   hard-coded `ubuntu-latest`, `timeout-minutes: 10`, no checkout,
#   `cancel-in-progress: false` per head branch, Actions-store credentials error,
#   no token mint on `pending`, fail-closed PR resolution + `updated-dependencies:`
#   YAML commit metadata classification (patch/minor/major/grouped-mixed/missing/
#   unrecognized/non-dependabot/draft/stale-sha/fork/api-error), one-shot gate
#   (green after settle, pending exits cleanly, red+pending exits pending,
#   red+no-pending posts once per head, zero checks -> pending, head/check-set
#   change during settle -> pending, API error fails closed), full-branch
#   activity pusher walk back to branch creation (zeros), bound arming,
#   runtime direct-merge method derivation (squash/merge/rebase/none/unreadable),
#   and deduped hold comments.
# =============================================================================
EVENT_TEMPLATE="$ROOT/skills/setup-deps/references/templates/dependabot-auto-merge-event.template.yml"
CADENCE="$ROOT/skills/setup-deps/references/templates/deps-cadence-impl.template.yml"
CODEGEN="$ROOT/skills/setup-deps/references/templates/deps-cadence-codegen.template.yml"
GATE_STEP="Wait for every check on the PR head"
ENQ_STEP="Enqueue the PR now that every check is green"
COMMENT_STEP="Comment why the PR was not enqueued"
PUSHER_STEP="Refuse a head nobody trusted pushed"
HOLD_PHRASE='Regenerated code needs a human review before this PR is enqueued'

# step_run <file> <name> — that step's `run: |` body, dedented.
step_run() {
    awk -v want="      - name: $2" '
        index($0, want) == 1 { step = 1; next }
        step && /^        run: \|$/ { body = 1; next }
        body && /^[[:space:]]*$/ { print ""; next }
        body && !/^          / { exit }
        body { sub(/^          /, ""); print }' "$1"
}
# step_text <file> <name> — the step's lines, from `- name:` to the next step.
step_text() {
    awk -v want="      - name: $2" '
        index($0, want) == 1 { f = 1; print; next }
        f && /^      - (name|uses):/ { exit }
        f && /^# \{\{/ { exit }
        f { print }' "$1"
}

FBIN="$WORK/fakebin"
mkdir -p "$FBIN"
cat > "$FBIN/gh" <<'SH'
#!/usr/bin/env bash
# A scenario directory ($FAKE_DIR) holds the answers: head (and head.N for the
# Nth poll), runs.tsv / stats.tsv (and runs.N.tsv), state and prhead for
# `pr view`, comments. FAKE_FAIL_POLLS=N fails the first N head reads (FAKE_FAIL_JSON=1
# also prints GitHub's error JSON body on stdout, as the real gh does). Each head
# read appends its time (seconds, 3 decimals) and its whole second to polltimes.
d="$FAKE_DIR"
printf '%s\n' "$*" >> "$d/gh.log"
case "$*" in
    "api repos/o/r/pulls/7 "*)
        n=$(( $(cat "$d/polls" 2>/dev/null || echo 0) + 1 )); echo "$n" > "$d/polls"
        perl -MTime::HiRes=time -e '$t = time; printf "%.3f %d\n", $t, int($t)' >> "$d/polltimes"
        if [ "$n" -le "${FAKE_FAIL_POLLS:-0}" ]; then
            # FAKE_FAIL_JSON: like the real gh, print GitHub's error JSON on STDOUT too.
            [ -z "${FAKE_FAIL_JSON:-}" ] || echo '{"message":"Not Found","documentation_url":"https://docs.github.com/rest/pulls/pulls#get-a-pull-request","status":"404"}'
            echo "gh: HTTP 502" >&2; exit 1
        fi
        if [ -f "$d/head.$n" ]; then cat "$d/head.$n"; else cat "$d/head"; fi ;;
    "api --paginate -X GET repos/o/r/pulls "*)
        [ -e "$d/pulls.fail" ] && { echo "gh: HTTP 500" >&2; exit 1; }
        cat "$d/pulls.json" 2>/dev/null || echo "[]"; exit 0 ;;
    "api --paginate -X GET repos/o/r/pulls/"*"/commits"*)
        [ -e "$d/prcommits.fail" ] && { echo "gh: HTTP 500" >&2; exit 1; }
        cat "$d/prcommits.json" 2>/dev/null || echo "[]"; exit 0 ;;
    "api --paginate -X GET repos/o/r/activity "*)
        # The repository activity API. Like the commit list below, the step's own
        # --jq filter is executed against GitHub-shaped JSON ($d/activity.json).
        [ -e "$d/activity.fail" ] && { echo "gh: HTTP 403" >&2; exit 1; }
        f=""; prev=""; for a in "$@"; do [ "$prev" = --jq ] && f="$a"; prev="$a"; done
        jq -r "$f" "$d/activity.json"; exit $? ;;
    "api --paginate repos/o/r/commits/"*"/check-runs"*)
        [ -e "$d/runs.fail" ] && { echo "gh: HTTP 502" >&2; exit 1; }
        n="$(cat "$d/polls")"; f="$d/runs.$n.tsv"; [ -f "$f" ] || f="$d/runs.tsv"; cat "$f" 2>/dev/null; exit 0 ;;
    "api --paginate repos/o/r/commits/"*"/status"*)
        [ -e "$d/stats.fail" ] && { echo "gh: HTTP 502" >&2; exit 1; }
        n="$(cat "$d/polls")"; f="$d/stats.$n.tsv"; [ -f "$f" ] || f="$d/stats.tsv"; cat "$f" 2>/dev/null; exit 0 ;;
    "pr view "*"--json state,headRefOid"*)
        # viewhead (when present) is the head the re-read reports; prhead is the head a
        # bound arm is checked against: they differ when a push lands between the two.
        if [ -f "$d/viewhead" ]; then echo "$(cat "$d/state") $(cat "$d/viewhead")"; else echo "$(cat "$d/state") $(cat "$d/prhead")"; fi ;;
    "pr view "*"--json headRefOid"*)
        # The head as it stands now (the refused-arm path reads it for the comment).
        cat "$d/prhead" ;;
    "pr merge "*)
        # Models GitHub: a bound arm (--match-head-commit X) is refused when the PR's
        # head ($d/prhead) is not X; an unbound arm is accepted whatever the head.
        want=""; prev=""; for a in "$@"; do [ "$prev" = --match-head-commit ] && want="$a"; prev="$a"; done
        if [ -n "$want" ] && [ "$want" != "$(cat "$d/prhead")" ]; then echo "gh: Head branch was modified" >&2; exit 1; fi
        exit 0 ;;
    "repo view "*)
        [ -e "$d/repoview.fail" ] && { echo "gh: HTTP 500" >&2; exit 1; }
        cat "$d/repoview" 2>/dev/null || echo "true false false"; exit 0 ;;
    "pr view "*"--json comments"*)
        [ -e "$d/comments.fail" ] && exit 1
        # comments.json (when present) is GitHub-shaped and the step's own --jq runs against it.
        if [ -f "$d/comments.json" ]; then
            f=""; prev=""; for a in "$@"; do [ "$prev" = --jq ] && f="$a"; prev="$a"; done
            jq -r "$f" "$d/comments.json"; exit $?
        fi
        cat "$d/comments" 2>/dev/null; exit 0 ;;
    "pr view "*"--json commits"*)
        # The one answer that is real GitHub-shaped JSON: the step's own --jq
        # filter is executed against it (needs jq), so the trailer parse is tested.
        [ -e "$d/commits.fail" ] && exit 1
        f=""; prev=""; for a in "$@"; do [ "$prev" = --jq ] && f="$a"; prev="$a"; done
        jq -r "$f" "$d/commits.json"; exit $? ;;
esac
exit 0
SH
chmod +x "$FBIN/gh"

# mk_commits <dir> [codegen-subject codegen-body] — the PR's commits as the JSON
# `gh pr view --json commits` returns; with a subject, a codegen commit follows.
# The LAST commit's oid is abc1234, the head the enqueue cases gate on.
mk_commits() {
    jq -n --arg s "${2-}" --arg b "${3-}" '{commits: (
        if $s == "" then [{oid: "abc1234", messageHeadline: "chore(deps): monthly lockfile refresh 2026-12", messageBody: ""}]
        else [{oid: "1110000", messageHeadline: "chore(deps): monthly lockfile refresh 2026-12", messageBody: ""},
              {oid: "abc1234", messageHeadline: $s, messageBody: $b}] end)}' > "$1/commits.json"
}
# mk_activity <dir> [after before actor type]… — the activity API's JSON for the
# branch: one object per argument group "after before actor type" (actor `null`
# is a null actor). Every entry carries a decoy commit_author that is always an
# allowed pusher, so reading the commit author instead of the actor is caught.
mk_activity() {
    local d="$1"; shift
    printf '%s\n' "$@" | jq -R -s -c '[split("\n")[] | select(length > 0) | split(" ")
        | {id: 1, node_id: "x", after: .[0], before: .[1], ref: "refs/heads/dependabot/npm/x",
           actor: (if .[2] == "null" then null else {login: .[2]} end), activity_type: .[3],
           timestamp: "2026-12-04T00:00:00Z", commit_author: "the-app[bot]"}]' > "$d/activity.json"
}
# mk_comments <dir> <body>… — the PR's comments as the JSON `gh pr view --json comments` returns.
mk_comments() {
    local d="$1"; shift
    printf '%s\0' "$@" | jq -R -s -c '{comments: [split("\u0000")[] | select(length > 0) | {body: .}]}' > "$d/comments.json"
}
# scen <name> [head] — a fresh scenario directory; prints its path.
scen() {
    local d="$WORK/sc-$1"
    rm -rf "$d"; mkdir -p "$d/tmp"
    printf '%s\n' "${2:-abc1234def5678}" > "$d/head"
    : > "$d/runs.tsv"; : > "$d/stats.tsv"; : > "$d/comments"; : > "$d/gh.log"; : > "$d/out"
    mk_commits "$d"
    echo "$d"
}
# run_step <script> <dir> [VAR=val…] — a step body the way GitHub runs it.
run_step() {
    local s="$1" d="$2"; shift 2
    env FAKE_DIR="$d" RUNNER_TEMP="$d/tmp" GITHUB_OUTPUT="$d/out" REPO=o/r PR_NUMBER=7 GATE_WHO=test-who \
        GATE_MINUTES=1 GATE_SETTLE_SECS=0 GATE_INTERVAL_SECS=0.02 GATE_TIMEOUT_SECS="${GATE_TEST_TIMEOUT:-30}" GH_TOKEN=x PATH="$FBIN:$PATH" \
        "$@" bash --noprofile --norc -eo pipefail "$s" > "$d/stdout" 2>&1
}
g_result() { sed -n 's/^result=//p' "$1/out"; }

# g_case <label> <dir> <want-result> [want-polls] [VAR=val…] — runs the gate,
# prints a reason and returns 1 when the step failed, the result differs, the
# poll count differs, or the gate ran `gh pr merge` itself.
g_case() {
    local label="$1" d="$2" want="$3" polls="${4-}"
    if [ "$#" -ge 4 ]; then shift 4; else shift 3; fi
    if ! run_step "$GATE_SH" "$d" "$@"; then
        echo "$label: the gate step exited non-zero (it must report through its outputs): $(tail -n2 "$d/stdout" | tr '\n' ' ')"; return 1
    fi
    if [ "$(g_result "$d")" != "$want" ]; then
        echo "$label: result '$(g_result "$d")', wanted '$want'"; return 1
    fi
    if [ -n "$polls" ] && [ "$(cat "$d/polls" 2>/dev/null)" != "$polls" ]; then
        echo "$label: $(cat "$d/polls" 2>/dev/null) polls, wanted $polls"; return 1
    fi
    if grep -q 'pr merge' "$d/gh.log"; then
        echo "$label: the gate itself ran gh pr merge"; return 1
    fi
    if [ "$want" != green ] && [ ! -s "$d/tmp/all-checks-gate.md" ]; then
        echo "$label: not green, but no PR comment body was written (a silent hold)"; return 1
    fi
    if [ "$want" != green ] && ! grep -q '::warning::' "$d/stdout"; then
        echo "$label: not green, but no ::warning:: was logged"; return 1
    fi
    if [ "$want" = green ] && [ -e "$d/tmp/all-checks-gate.md" ]; then
        echo "$label: green, yet a comment body was written"; return 1
    fi
    return 0
}
# poll_span <dir> — seconds from the first head read to the last, from the stamps the
# fake gh wrote; fails when there are none.
poll_span() { awk 'NR == 1 { a = $1 } { b = $1 } END { if (NR < 1) exit 1; printf "%.3f", b - a }' "$1/polltimes" 2>/dev/null; }
# secs_since_poll <dir> <poll> — whole clock seconds from the second in which the fake gh
# served that poll's head read to now; fails when that poll never happened.
secs_since_poll() {
    local s; s="$(awk -v f="$2" 'NR == f { print $2; ok = 1 } END { exit !ok }' "$1/polltimes" 2>/dev/null)" || return 1
    echo $(( $(date +%s) - s ))
}
# span_lt <label> <dir> <max-seconds> <what> — fails unless the span is short enough.
span_lt() {
    local s; s="$(poll_span "$2")" || { echo "$1: no poll stamps were written, so the wait cannot be measured"; return 1; }
    awk -v x="$s" -v y="$3" 'BEGIN { exit !(x < y) }' || { echo "$1: the gate waited ${s}s, not under ${3}s: $4"; return 1; }
}
# g_body <label> <dir> <fixed-string>… — the comment body names each string.
g_body() {
    local label="$1" d="$2" s; shift 2
    for s in "$@"; do
        grep -qF -- "$s" "$d/tmp/all-checks-gate.md" 2>/dev/null || { echo "$label: the comment body does not contain: $s"; return 1; }
    done
}

# gate_exec_check <template> — 0 when every gate case holds on that template.
gate_exec_check() {
    local f="$1" rc=0 d out
    GATE_SH="$WORK/gate-run.sh"
    step_run "$f" "$GATE_STEP" > "$GATE_SH"
    if [ ! -s "$GATE_SH" ]; then echo "could not slice the gate step's run block (renamed?)"; return 1; fi
    # Fail-fast (#699): a mutant need only be shown to fail, so under GATE_FAIL_FAST
    # the cases stop at the first group that failed; the baseline and the null
    # mutant never set it and run every case.
    gate_ff() { [ "$rc" -ne 0 ] && [ -n "${GATE_FAIL_FAST:-}" ]; }
    # Timed cases live in helpers so a hinted mutant can probe its own case
    # first (under GATE_FAIL_FAST) instead of sleeping through unrelated timeouts;
    # if the hint passes, run_all still runs every case.
    case_g2() {
        d="$(scen g2)"; g_case "no checks before the settle time" "$d" timeout "" GATE_SETTLE_SECS=9999 GATE_TIMEOUT_SECS=2 || rc=1
    }
    case_i() {
        # I. the checks cannot be read at all: timeout, never green.
        d="$(scen i)"; printf 'lint\tcompleted\tsuccess\n' > "$d/runs.tsv"
        g_case "unreadable checks" "$d" timeout "" FAKE_FAIL_POLLS=99 GATE_TIMEOUT_SECS=2 || rc=1
        g_body "unreadable checks" "$d" 'could not be read' "gh pr merge --auto --match-head-commit <head sha> 7" || rc=1
        # N5 (#720): no command with an empty SHA is rendered when no head was ever read.
        ! grep -qE -- '--match-head-commit  ' "$d/tmp/all-checks-gate.md" || { echo "unreadable checks: the comment renders an arm command with an empty SHA"; rc=1; }
    }
    case_i2() {
        # I2. the head read fails the way the real gh does: the error JSON on STDOUT,
        # exit 1. The deadline falls on such a poll: the head is empty, so the marker
        # is `sha=` with nothing after it, the comment says "the PR head" and arms
        # with the `<head sha>` placeholder, the sha output is empty, and no part of
        # the error body reaches the comment or the output (#730).
        d="$(scen i2)"; printf 'lint\tcompleted\tsuccess\n' > "$d/runs.tsv"
        g_case "a head read that prints an error body" "$d" timeout "" FAKE_FAIL_POLLS=99 FAKE_FAIL_JSON=1 GATE_TIMEOUT_SECS=2 || rc=1
        [ "$(head -n1 "$d/tmp/all-checks-gate.md")" = '<!-- all-checks-gate sha= -->' ] || { echo "a head read that prints an error body: the marker is not exactly '<!-- all-checks-gate sha= -->': $(head -n1 "$d/tmp/all-checks-gate.md")"; rc=1; }
        g_body "a head read that prints an error body" "$d" 'on the PR head' 'gh pr merge --auto --match-head-commit <head sha> 7' || rc=1
        [ -z "$(sed -n 's/^sha=//p' "$d/out")" ] || { echo "a head read that prints an error body: the sha output is not empty: $(sed -n 's/^sha=//p' "$d/out")"; rc=1; }
        ! grep -qE 'Not Found|documentation_url|message|\{' "$d/tmp/all-checks-gate.md" "$d/out" || { echo "a head read that prints an error body: the error text reached the comment or the output"; rc=1; }
    }
    case_n() {
        # N. a red head that never moves (default 300s red grace, longer than the 2s deadline): red at the deadline,
        # not before it (2 whole clock seconds, counted the way the gate does), with the comment naming the check.
        d="$(scen n)"; printf 'lint\tcompleted\tsuccess\ne2e\tcompleted\tfailure\n' > "$d/runs.tsv"
        local t0=$SECONDS
        g_case "a red head that stays put" "$d" red "" GATE_TIMEOUT_SECS=2 || rc=1
        [ $((SECONDS - t0)) -ge 2 ] || { echo "a red head that stays put: back after $((SECONDS - t0)) clock second(s), before its 2s deadline: it gave up instead of waiting for the head to move"; rc=1; }
        g_body "a red head that stays put" "$d" 'e2e' '(failure)' 'gh pr merge --auto --match-head-commit abc1234def5678 7' 'every check on' || rc=1
    }
    case_o() {
        # O. a red head with every check completed and no repair coming: red
        # after the red grace (1s here), long before the 10s deadline (#696 d1).
        d="$(scen o)"; printf 'lint\tcompleted\tsuccess\ne2e\tcompleted\tfailure\n' > "$d/runs.tsv"
        g_case "a red head with every check completed" "$d" red "" GATE_RED_GRACE_SECS=1 GATE_TIMEOUT_SECS=10 || rc=1
        span_lt "a red head with every check completed" "$d" 6 "red waited for the deadline instead of the red grace" || rc=1
        [ "$(cat "$d/polls" 2>/dev/null || echo 0)" -ge 2 ] || { echo "a red head with every check completed: reported red on the first poll, with no grace"; rc=1; }
    }
    case_q() {
        # Q. a failed check beside one still running: a sibling repair workflow
        # may yet push, so even a zero grace does not end the wait (d1).
        d="$(scen q)"; printf 'e2e\tcompleted\tfailure\nsync\tin_progress\t\n' > "$d/runs.tsv"
        local t0=$SECONDS
        g_case "a red head with a check still running" "$d" red "" GATE_RED_GRACE_SECS=0 GATE_TIMEOUT_SECS=3 || rc=1
        [ $((SECONDS - t0)) -ge 3 ] || { echo "a red head with a check still running: back after $((SECONDS - t0)) clock second(s), before its 3s deadline: it gave up while a check was still running"; rc=1; }
    }
    case_p() {
        # P. the head moves AFTER the settle time has already passed since gate
        # start, onto a head with no checks yet: green only after the NEW head's
        # own settle time (4s from first seeing it), never on zero checks at once
        # (#696 d2). The fake gh serves head A for polls 1-9 (about 4.5s, past the
        # 4s settle) and head B from poll 10. Green must come at least 4 whole clock
        # seconds after the second in which poll 10 was served: that stamp is taken
        # before the gate's seen_at read and the closing reading after its settle test,
        # so a correct gate cannot fall short. The settle-from-gate-start mutant is
        # green two polls after B appears, in about 0.5s alone.
        d="$(scen p)"; : > "$d/runs.tsv"
        local i w; for i in 1 2 3 4 5 6 7 8 9; do printf 'aaa1111\n' > "$d/head.$i"; printf 'lint\tin_progress\t\n' > "$d/runs.$i.tsv"; done
        printf 'bbb2222\n' > "$d/head"
        g_case "a repaired head with no checks yet" "$d" green "" GATE_SETTLE_SECS=4 GATE_INTERVAL_SECS=0.5 GATE_TIMEOUT_SECS=30 || rc=1
        if w="$(secs_since_poll "$d" 10)"; then
            [ "$w" -ge 4 ] || { echo "a repaired head with no checks yet: green $w clock second(s) after the new head was first served, before its own 4s settle time"; rc=1; }
        else echo "a repaired head with no checks yet: the gate finished before the new head was ever served"; rc=1; fi
    }
    if [ -n "${GATE_FAIL_FAST:-}" ] && [ -n "${GATE_HINT:-}" ]; then
        "case_$GATE_HINT"
        gate_ff && return "$rc"
    fi
    run_all() {
        # A. green: success, skipped and neutral runs and a success status.
        d="$(scen a)"
        printf 'lint\tcompleted\tsuccess\nmaestro\tcompleted\tskipped\ne2e\tcompleted\tneutral\n' > "$d/runs.tsv"
        printf 'ci/legacy\tsuccess\n' > "$d/stats.tsv"
        g_case "all green" "$d" green 2 || rc=1
        [ "$(sed -n 's/^sha=//p' "$d/out")" = abc1234def5678 ] || { echo "all green: the sha output is not the head"; rc=1; }
        gate_ff && return 0
        # B. a failing run among passing ones: red on the first poll, named.
        d="$(scen b)"
        printf 'lint\tcompleted\tsuccess\nmaestro-e2e / Maestro e2e (iOS simulator)\tcompleted\tfailure\nunit\tin_progress\t\n' > "$d/runs.tsv"
        g_case "a failing run" "$d" red 1 GATE_TIMEOUT_SECS=0 || rc=1
        g_body "a failing run" "$d" 'all-checks-gate sha=abc1234def5678' 'maestro-e2e / Maestro e2e (iOS simulator)' '(failure)' 'gh pr merge --auto --match-head-commit abc1234def5678 7' 'every check on' 'abc1234' || rc=1
        ! grep -qiF 're-arm' "$d/tmp/all-checks-gate.md" || { echo "a failing run: the comment says re-arm for a PR this workflow never armed"; rc=1; }
        gate_ff && return 0
        # C. every other non-passing conclusion is red.
        local c
        for c in cancelled timed_out action_required stale startup_failure; do
            d="$(scen c-$c)"; printf 'x\tcompleted\t%s\n' "$c" > "$d/runs.tsv"
            g_case "a $c run" "$d" red 1 GATE_TIMEOUT_SECS=0 || rc=1
        done
        gate_ff && return 0
        # D. a failing status is red; an error status is red; a pending one waits.
        d="$(scen d1)"; printf 'lint\tcompleted\tsuccess\n' > "$d/runs.tsv"; printf 'ci/legacy\tfailure\n' > "$d/stats.tsv"
        g_case "a failing status" "$d" red 1 GATE_TIMEOUT_SECS=0 || rc=1; g_body "a failing status" "$d" 'ci/legacy' || rc=1
        d="$(scen d2)"; printf 'ci/legacy\terror\n' > "$d/stats.tsv"
        g_case "an error status" "$d" red 1 GATE_TIMEOUT_SECS=0 || rc=1
        d="$(scen d3)"; printf 'lint\tcompleted\tsuccess\n' > "$d/runs.tsv"; printf 'ci/legacy\tpending\n' > "$d/stats.tsv"
        g_case "a pending status at the timeout" "$d" timeout "" GATE_TIMEOUT_SECS=0 || rc=1
        g_body "a pending status at the timeout" "$d" 'ci/legacy' 'not all finished' 'treated as not green' || rc=1
        gate_ff && return 0
        # E. pending turns green: three polls (pending, then two identical).
        d="$(scen e)"
        printf 'unit\tin_progress\t\n' > "$d/runs.1.tsv"
        printf 'unit\tcompleted\tsuccess\n' > "$d/runs.tsv"
        g_case "pending turning green" "$d" green 3 || rc=1
        gate_ff && return 0
        # F. a check that registers late restarts the stability wait.
        d="$(scen f)"
        printf 'a\tcompleted\tsuccess\n' > "$d/runs.1.tsv"
        printf 'a\tcompleted\tsuccess\nb\tcompleted\tsuccess\n' > "$d/runs.tsv"; cp "$d/runs.tsv" "$d/runs.2.tsv"
        g_case "a late-registering check" "$d" green 3 || rc=1
        gate_ff && return 0
        # G1. no checks at all: green after the settle time (vacuous).
        d="$(scen g1)"; g_case "no checks after the settle time" "$d" green 2 || rc=1
        gate_ff && return 0
        # H. pending at the timeout: not green, named in the comment.
        d="$(scen h)"; printf 'lint\tcompleted\tsuccess\nslow-e2e\tqueued\t\n' > "$d/runs.tsv"
        g_case "pending at the timeout" "$d" timeout "" GATE_TIMEOUT_SECS=0 || rc=1
        g_body "pending at the timeout" "$d" 'slow-e2e' 'not all finished' 'gh pr merge --auto --match-head-commit abc1234def5678 7' 'every check on' || rc=1
        gate_ff && return 0
        # J. one failed read, then recovery: the failed poll does not count
        # toward the two identical polls (fail, ok, ok).
        d="$(scen j)"; printf 'lint\tcompleted\tsuccess\n' > "$d/runs.tsv"
        g_case "a read that fails once" "$d" green 3 FAKE_FAIL_POLLS=1 || rc=1
        gate_ff && return 0
        # K. the job's own check is ignored; without the ignore it is waited on.
        d="$(scen k1)"; printf 'lint\tcompleted\tsuccess\nauto-merge\tin_progress\t\n' > "$d/runs.tsv"
        g_case "own check ignored" "$d" green 2 GATE_IGNORE=auto-merge || rc=1
        d="$(scen k2)"; printf 'lint\tcompleted\tsuccess\nauto-merge\tin_progress\t\n' > "$d/runs.tsv"
        g_case "own check not ignored" "$d" timeout "" GATE_TIMEOUT_SECS=0 || rc=1
        gate_ff && return 0
        # L. the head moves between polls: the wait restarts on the new head,
        # and the sha output is the head that was gated.
        d="$(scen l)"; printf 'lint\tcompleted\tsuccess\n' > "$d/runs.tsv"
        printf 'aaa1111\n' > "$d/head.1"; printf 'bbb2222\n' > "$d/head"
        g_case "a head that moves" "$d" green 3 || rc=1
        [ "$(sed -n 's/^sha=//p' "$d/out")" = bbb2222 ] || { echo "a head that moves: the sha output is not the final head"; rc=1; }
        gate_ff && return 0
        # M. a red head that a sibling workflow repairs by pushing a commit: the
        # wait goes on, and the repaired head is gated and arms (#696 f3).
        d="$(scen m)"; printf 'lint\tcompleted\tfailure\n' > "$d/runs.1.tsv"
        printf 'lint\tcompleted\tsuccess\n' > "$d/runs.tsv"
        printf 'aaa1111\n' > "$d/head.1"; printf 'bbb2222\n' > "$d/head"
        g_case "a red head repaired by a push" "$d" green 3 || rc=1
        [ "$(sed -n 's/^sha=//p' "$d/out")" = bbb2222 ] || { echo "a red head repaired by a push: the sha output is not the repaired head"; rc=1; }
        gate_ff && return 0
        # Timed cases run after all 0-second cases so non-timing mutants never wait on real sleeps.
        case_g2; gate_ff && return 0
        case_i; gate_ff && return 0
        case_i2; gate_ff && return 0
        case_n; gate_ff && return 0
        case_o; gate_ff && return 0
        case_q; gate_ff && return 0
        case_p
    }
    run_all
    return "$rc"
}

# enqueue_exec_check <cadence-template> — the enqueue step's guards.
enqueue_exec_check() {
    local f="$1" rc=0 d b s="$WORK/enqueue-run.sh" url=https://github.com/o/r/pull/7 subj
    subj="$(sed -n 's/^ *CODEGEN_SUBJECT: "\(.*\)"$/\1/p' "$CODEGEN")"
    [ -n "$subj" ] || { echo "no CODEGEN_SUBJECT in the codegen template"; return 1; }
    step_run "$f" "$ENQ_STEP" > "$s"
    if [ ! -s "$s" ]; then echo "could not slice the enqueue step's run block (renamed?)"; return 1; fi
    d="$(scen q1)"; printf 'OPEN\n' > "$d/state"; printf 'abc1234\n' > "$d/prhead"
    if ! run_step "$s" "$d" PR_URL="$url" GATE_SHA=abc1234 CODEGEN_SUBJECT="$subj"; then echo "enqueue, green: the step failed: $(tail -n2 "$d/stdout" | tr '\n' ' ')"; rc=1
    elif ! grep -qxF "pr merge --auto --match-head-commit abc1234 $url" "$d/gh.log" || [ "$(grep -c 'pr merge' "$d/gh.log")" != 1 ]; then
        echo "enqueue, green: gh did not receive exactly one 'pr merge --auto --match-head-commit abc1234 <url>' (bound, no method flag): $(grep 'pr merge' "$d/gh.log")"; rc=1
    fi
    d="$(scen q2)"; printf 'CLOSED\n' > "$d/state"; printf 'abc1234\n' > "$d/prhead"
    if ! run_step "$s" "$d" PR_URL="$url" GATE_SHA=abc1234 CODEGEN_SUBJECT="$subj"; then echo "enqueue, PR closed: the step failed, it should exit 0 with a notice"; rc=1
    elif grep -q 'pr merge' "$d/gh.log"; then echo "enqueue, PR closed: ran gh pr merge"; rc=1; fi
    local gated_head=abc1234def5678901234567890abcdef12345678
    local moved_head=fff9999abc1234567890abcdef1234567890abcd
    d="$(scen q3)"; printf 'OPEN\n' > "$d/state"; printf '%s\n' "$moved_head" > "$d/prhead"
    if run_step "$s" "$d" PR_URL="$url" GATE_SHA="$gated_head" CODEGEN_SUBJECT="$subj"; then echo "enqueue, head moved: the step succeeded, it must fail so the move is not silent"; rc=1
    elif grep -q 'pr merge' "$d/gh.log"; then echo "enqueue, head moved: ran gh pr merge on an ungated commit"; rc=1
    elif ! grep -qF "::error::The head moved from $gated_head to $moved_head" "$d/stdout"; then echo "enqueue, head moved: no ::error:: naming both heads"; rc=1; fi
    [ "$(g_result "$d")" = head-moved ] || { echo "enqueue, head moved: missing result=head-moved"; rc=1; }
    grep -qF "steps.arm.outputs.result == 'head-moved'" <<<"$(step_text "$f" "$COMMENT_STEP" | grep -E '^        if:')" \
        || { echo "comment, head moved: the step does not accept result=head-moved"; rc=1; }
    b="$d/tmp/all-checks-gate.md"
    if [ ! -s "$b" ]; then echo "enqueue, head moved: no comment body was written"; rc=1
    else
        [ "$(head -n1 "$b")" = "<!-- all-checks-gate sha=$moved_head head-moved -->" ] || { echo "enqueue, head moved: the marker is not bound to the new head"; rc=1; }
        grep -qF "nothing was enqueued.** The PR head moved from \`$gated_head\` to \`$moved_head\`" "$b" || { echo "enqueue, head moved: the comment does not explain the refusal and name both heads"; rc=1; }
        grep -qF "once every check on the current head \`${moved_head:0:7}\` has passed, arm with \`gh pr merge --auto --match-head-commit $moved_head 7\`" "$b" || { echo "enqueue, head moved: the comment lacks the every-check wait and bound arm for the new head"; rc=1; }
        step_run "$f" "$COMMENT_STEP" > "$d/comment-run.sh"
        if ! run_step "$d/comment-run.sh" "$d" PR_URL="$url" || [ "$(grep -c '^pr comment' "$d/gh.log")" != 1 ]; then
            echo "comment, head moved: expected one comment"; rc=1
        fi
        cp "$b" "$d/comments"
        if ! run_step "$d/comment-run.sh" "$d" PR_URL="$url" || [ "$(grep -c '^pr comment' "$d/gh.log")" != 1 ]; then
            echo "comment, repeated head move: expected no second comment"; rc=1
        fi
    fi
    d="$(scen q4)"; printf 'OPEN\n' > "$d/state"; printf 'abc1234\n' > "$d/prhead"
    printf '**%s.** Review it.\n' "$HOLD_PHRASE" > "$d/comments"
    if ! run_step "$s" "$d" PR_URL="$url" GATE_SHA=abc1234 CODEGEN_SUBJECT="$subj"; then echo "enqueue, codegen hold: the step failed, it should exit 0 with a notice"; rc=1
    elif grep -q 'pr merge' "$d/gh.log"; then echo "enqueue, codegen hold: armed a PR the codegen workflow held for a human"; rc=1; fi
    # f4: the hold fails closed. A substantive codegen commit with NO comment
    # (the comment failed to post) is held; a non-substantive one (the trailer)
    # arms; a PR with no codegen commit arms; commits that cannot be read hold.
    d="$(scen q5)"; printf 'OPEN\n' > "$d/state"; printf 'abc1234\n' > "$d/prhead"
    mk_commits "$d" "$subj" 'Regenerated by the repo codegen command.'
    if ! run_step "$s" "$d" PR_URL="$url" GATE_SHA=abc1234 PR_NUMBER=7 CODEGEN_SUBJECT="$subj"; then echo "enqueue, substantive codegen, no comment: the step failed, it should exit 0 with a notice"; rc=1
    elif grep -q 'pr merge' "$d/gh.log"; then echo "enqueue, substantive codegen, no comment: armed unreviewed generated code"; rc=1; fi
    # #721: that hold is no longer silent. The step records a hold comment body for the
    # comment step: a marker per gated head and kind, the codegen commit, the bound arm
    # command behind the every-check wait, and its result output. The run stays green.
    b="$d/tmp/all-checks-gate.md"
    if [ ! -s "$b" ]; then echo "enqueue, trailer hold, no codegen comment: no hold comment body was written (a silent hold)"; rc=1
    else
        [ "$(head -n1 "$b")" = "<!-- all-checks-gate sha=abc1234 codegen-hold -->" ] || { echo "enqueue, trailer hold: the marker is not the gated head's own hold marker: $(head -n1 "$b")"; rc=1; }
        grep -qF -- 'the codegen commit `abc1234` has' "$b" || { echo "enqueue, trailer hold: the comment does not name the codegen commit"; rc=1; }
        grep -qF -- 'gh pr merge --auto --match-head-commit abc1234 7' "$b" || { echo "enqueue, trailer hold: the comment does not name the bound arm command"; rc=1; }
        grep -qF -- 'every check on' "$b" || { echo "enqueue, trailer hold: the comment does not say to wait for every check"; rc=1; }
        ! grep -qiF 're-arm' "$b" || { echo "enqueue, trailer hold: the comment says re-arm for a PR this workflow never armed"; rc=1; }
        ! grep -qF -- "$HOLD_PHRASE" "$b" || { echo "enqueue, trailer hold: the comment carries codegen's own hold phrase, which would read as codegen's review comment"; rc=1; }
    fi
    [ "$(sed -n 's/^result=//p' "$d/out")" = held ] || { echo "enqueue, trailer hold: the step did not output result=held"; rc=1; }
    # An unreadable comment list cannot be told from "no codegen comment": the step fails
    # with an error naming the read, and writes nothing, arms nothing.
    d="$(scen q5c)"; printf 'OPEN\n' > "$d/state"; printf 'abc1234\n' > "$d/prhead"; : > "$d/comments.fail"
    mk_commits "$d" "$subj" 'Regenerated by the repo codegen command.'
    if run_step "$s" "$d" PR_URL="$url" GATE_SHA=abc1234 PR_NUMBER=7 CODEGEN_SUBJECT="$subj"; then echo "enqueue, trailer hold, unreadable comments: the step succeeded, it must fail"; rc=1
    elif ! grep -qF -- '::error::Could not read the comments' "$d/stdout"; then echo "enqueue, trailer hold, unreadable comments: no ::error:: naming the comments read"; rc=1
    elif grep -q 'pr merge' "$d/gh.log"; then echo "enqueue, trailer hold, unreadable comments: armed"; rc=1
    elif [ -e "$d/tmp/all-checks-gate.md" ] || grep -q '^result=' "$d/out" 2>/dev/null; then echo "enqueue, trailer hold, unreadable comments: wrote a hold body or result despite the failed read"; rc=1; fi
    # The same read feeds the comment-hold check and the arm, so with no commit held an
    # unreadable list still fails the step and arms nothing.
    d="$(scen q5d)"; printf 'OPEN\n' > "$d/state"; printf 'abc1234\n' > "$d/prhead"; : > "$d/comments.fail"
    if run_step "$s" "$d" PR_URL="$url" GATE_SHA=abc1234 PR_NUMBER=7 CODEGEN_SUBJECT="$subj"; then echo "enqueue, no hold, unreadable comments: the step succeeded, it must fail"; rc=1
    elif ! grep -qF -- '::error::Could not read the comments' "$d/stdout"; then echo "enqueue, no hold, unreadable comments: no ::error:: naming the comments read"; rc=1
    elif grep -q 'pr merge' "$d/gh.log"; then echo "enqueue, no hold, unreadable comments: armed without knowing whether codegen's review comment is on the PR"; rc=1; fi
    # With codegen's review comment already on the PR the hold says nothing more.
    d="$(scen q5b)"; printf 'OPEN\n' > "$d/state"; printf 'abc1234\n' > "$d/prhead"
    mk_commits "$d" "$subj" 'Regenerated by the repo codegen command.'
    printf '**%s.** Review it.\n' "$HOLD_PHRASE" > "$d/comments"
    if ! run_step "$s" "$d" PR_URL="$url" GATE_SHA=abc1234 PR_NUMBER=7 CODEGEN_SUBJECT="$subj"; then echo "enqueue, trailer hold, codegen comment present: the step failed, it should exit 0"; rc=1
    elif grep -q 'pr merge' "$d/gh.log"; then echo "enqueue, trailer hold, codegen comment present: armed"; rc=1
    elif [ -e "$d/tmp/all-checks-gate.md" ] || grep -q '^result=' "$d/out" 2>/dev/null; then echo "enqueue, trailer hold, codegen comment present: wrote a second hold comment beside codegen's own"; rc=1; fi
    d="$(scen q6)"; printf 'OPEN\n' > "$d/state"; printf 'abc1234\n' > "$d/prhead"
    mk_commits "$d" "$subj" $'Regenerated by the repo codegen command.\n\nCodegen-Review: not-required'
    if ! run_step "$s" "$d" PR_URL="$url" GATE_SHA=abc1234 CODEGEN_SUBJECT="$subj"; then echo "enqueue, non-substantive codegen: the step failed"; rc=1
    elif ! grep -qxF "pr merge --auto --match-head-commit abc1234 $url" "$d/gh.log"; then echo "enqueue, non-substantive codegen: did not arm a PR whose codegen commit carries the trailer"; rc=1; fi
    d="$(scen q7)"; printf 'OPEN\n' > "$d/state"; printf 'abc1234\n' > "$d/prhead"; : > "$d/commits.fail"
    if run_step "$s" "$d" PR_URL="$url" GATE_SHA=abc1234 CODEGEN_SUBJECT="$subj"; then echo "enqueue, unreadable commits: the step succeeded, it must fail"; rc=1
    elif grep -q 'pr merge' "$d/gh.log"; then echo "enqueue, unreadable commits: armed without being able to rule out a codegen hold"; rc=1; fi
    d="$(scen q8)"; printf 'OPEN\n' > "$d/state"; printf 'abc1234\n' > "$d/prhead"; printf '{"commits":[]}\n' > "$d/commits.json"
    if run_step "$s" "$d" PR_URL="$url" GATE_SHA=abc1234 CODEGEN_SUBJECT="$subj"; then echo "enqueue, empty commit list: the step succeeded, it must fail"; rc=1
    elif grep -q 'pr merge' "$d/gh.log"; then echo "enqueue, empty commit list: armed"; rc=1; fi
    # #706: the commit list the hold reads must be the gated head's. A list that
    # ends at another commit (a push landed after the gate) fails closed, and the
    # arm is refused by GitHub when the head moved between the re-read and the call.
    d="$(scen q9)"; printf 'OPEN\n' > "$d/state"; printf 'abc1234\n' > "$d/prhead"
    printf '{"commits":[{"oid":"abc1234","messageHeadline":"chore(deps): monthly lockfile refresh 2026-12","messageBody":""},{"oid":"fff9999","messageHeadline":"fix: someone elses push","messageBody":""}]}\n' > "$d/commits.json"
    if run_step "$s" "$d" PR_URL="$url" GATE_SHA=abc1234 CODEGEN_SUBJECT="$subj"; then echo "enqueue, commit list of another head: the step succeeded, it must fail"; rc=1
    elif grep -q 'pr merge' "$d/gh.log"; then echo "enqueue, commit list of another head: armed on evidence about a head nobody gated"; rc=1
    elif ! grep -q '::error::' "$d/stdout"; then echo "enqueue, commit list of another head: no ::error:: was logged"; rc=1; fi
    d="$(scen q10)"; printf 'OPEN\n' > "$d/state"
    # The head moves AFTER the step's own re-read (the re-read sees the gated head, the
    # arm sees a moved one): modelled by a PR head that the fake `gh pr view` reports as
    # the gated one but whose merge head is another.
    printf 'abc1234\n' > "$d/viewhead"; printf 'fff9999\n' > "$d/prhead"
    if run_step "$s" "$d" PR_URL="$url" GATE_SHA=abc1234 CODEGEN_SUBJECT="$subj"; then echo "enqueue, head moved after the re-read: the step succeeded, it must not arm"; rc=1
    elif ! grep -q '::error::Not armed' "$d/stdout"; then echo "enqueue, head moved after the re-read: no ::error::Not armed saying why"; rc=1
    elif grep -qF 'Re-run' "$d/stdout"; then echo "enqueue, head moved after the re-read: the error still prescribes a re-run, which cannot arm a PR"; rc=1; fi
    # #720: GitHub's refusal is also a PR comment body (the comment step posts it): the
    # marker is per gated head, the command is the bound arm of the head as it now
    # stands, and the step still reports through its outputs.
    b="$d/tmp/all-checks-gate.md"
    if [ ! -s "$b" ]; then echo "enqueue, refused bound arm: no comment body was written (the run log was the only record)"; rc=1
    else
        [ "$(head -n1 "$b")" = "<!-- all-checks-gate sha=abc1234 arm-refused -->" ] || { echo "enqueue, refused bound arm: the marker is not the gated head's own: $(head -n1 "$b")"; rc=1; }
        grep -qF -- 'gh pr merge --auto --match-head-commit fff9999 7' "$b" || { echo "enqueue, refused bound arm: the comment does not name the bound arm of the current head"; rc=1; }
        grep -qF -- 'every check on' "$b" || { echo "enqueue, refused bound arm: the comment does not say to wait for every check"; rc=1; }
        # The current head was looked at by neither the gate nor the pusher check: the
        # comment asks for a review of what was pushed after the gated head first.
        grep -qF -- 'Review the commits pushed after `abc1234` and who pushed them. If you trust them' "$b" || { echo "enqueue, refused bound arm: the comment does not ask for a review of the later pushes before the arm command"; rc=1; }
        ! grep -qF 'Re-run' "$b" || { echo "enqueue, refused bound arm: the comment prescribes a re-run"; rc=1; }
    fi
    [ "$(sed -n 's/^result=//p' "$d/out")" = refused ] || { echo "enqueue, refused bound arm: the step did not output result=refused"; rc=1; }
    # An unreadable current head still yields a comment, with the placeholder form.
    d="$(scen q11)"; printf 'OPEN\n' > "$d/state"
    printf 'abc1234\n' > "$d/viewhead"; printf 'fff9999\n' > "$d/prhead"
    printf '#!/usr/bin/env bash\nif grep -q headRefOid <<<"$*" && ! grep -q state <<<"$*"; then exit 1; fi\nexec "%s/gh" "$@"\n' "$FBIN" > "$d/gh-wrap"
    mkdir -p "$d/bin"; cp "$d/gh-wrap" "$d/bin/gh"; chmod +x "$d/bin/gh"
    if run_step "$s" "$d" PATH="$d/bin:$FBIN:$PATH" PR_URL="$url" GATE_SHA=abc1234 CODEGEN_SUBJECT="$subj"; then echo "enqueue, refused bound arm, head unreadable: the step succeeded"; rc=1
    elif ! grep -qF -- "gh pr merge --auto --match-head-commit <that head's sha> 7" "$d/tmp/all-checks-gate.md" 2>/dev/null; then echo "enqueue, refused bound arm, head unreadable: no placeholder arm command in the comment body"; rc=1; fi
    return "$rc"
}

# pusher_exec_check <template> <dep|cad> — the pusher step's real body (#706),
# executed against the fake gh's activity API. The head the run started on is
# aaa1111; the allowed pushers are dependabot[bot] and the-app[bot] (dep) or
# the-app[bot] alone (cad). A refusal must end with result=refused, a comment
# body naming the head, the pusher when known and the bound arm command, a ::warning::,
# and no `gh pr merge` from this step.
pusher_exec_check() {
    local f="$1" which="$2" rc=0 d s="$WORK/pusher-run.sh" allowed trusted=aaa1111 zeros
    zeros=0000000000000000000000000000000000000000
    step_run "$f" "$PUSHER_STEP" > "$s"
    if [ ! -s "$s" ]; then echo "$which: could not slice the pusher step's run block (renamed?)"; return 1; fi
    if [ "$which" = dep ]; then allowed=$'dependabot[bot]\nthe-app[bot]'; else allowed='the-app[bot]'; fi
    # p_case <label> <dir> <gate-sha> <want-result> <want-pusher>
    p_case() {
        local label="$1" d="$2" gate="$3" want="$4" wp="$5" got
        if ! run_step "$s" "$d" BRANCH=dependabot/npm/x TRUSTED_SHA="$trusted" GATE_SHA="$gate" ALLOWED_PUSHERS="$allowed" GATE_WHO=test-who; then
            echo "$which: $label: the step exited non-zero (it must report through its outputs): $(tail -n2 "$d/stdout" | tr '\n' ' ')"; return 1
        fi
        got="$(sed -n 's/^result=//p' "$d/out")"
        [ "$got" = "$want" ] || { echo "$which: $label: result '$got', wanted '$want'"; return 1; }
        got="$(sed -n 's/^pusher=//p' "$d/out")"
        [ "$got" = "$wp" ] || { echo "$which: $label: pusher output '$got', wanted '$wp'"; return 1; }
        if grep -q 'pr merge' "$d/gh.log"; then echo "$which: $label: the pusher step ran gh pr merge"; return 1; fi
        if [ "$want" = ok ]; then
            [ ! -e "$d/tmp/all-checks-gate.md" ] || { echo "$which: $label: ok, yet a comment body was written"; return 1; }
            return 0
        fi
        local b="$d/tmp/all-checks-gate.md"
        [ -s "$b" ] || { echo "$which: $label: refused, but no comment body was written (a silent hold)"; return 1; }
        [ "$(head -n1 "$b")" = "<!-- all-checks-gate sha=$gate refused -->" ] || { echo "$which: $label: the comment marker is not the head's own: $(head -n1 "$b")"; return 1; }
        grep -qF -- "$gate" "$b" && grep -qF -- "gh pr merge --auto --match-head-commit $gate 7" "$b" && grep -qF -- 'every check on' "$b" \
            || { echo "$which: $label: the comment does not name the head and the bound arm command after every check has passed"; return 1; }
        ! grep -qiF 're-arm' "$b" || { echo "$which: $label: the comment says re-arm for a PR this workflow never armed"; return 1; }
        if [ "$which" = dep ]; then
            grep -qF -- "gh pr merge --auto --squash --match-head-commit $gate 7" "$b" || { echo "$which: $label: the direct-merge arm command lost its method flag or its head binding"; return 1; }
        fi
        if [ -n "$wp" ]; then grep -qF -- "pusher: \`$wp\`" "$b" || { echo "$which: $label: the comment does not name the pusher $wp"; return 1; }
        else grep -qF -- 'pusher: unknown' "$b" || { echo "$which: $label: the comment does not say the pusher is unknown"; return 1; }; fi
        grep -q '::warning::' "$d/stdout" || { echo "$which: $label: refused, but no ::warning:: was logged"; return 1; }
        return 0
    }
    # 1. the head the run started on: nothing to attribute, and no activity read.
    d="$(scen pu1)"
    p_case "head unmoved" "$d" "$trusted" ok "" || rc=1
    if grep -q 'activity' "$d/gh.log"; then echo "$which: head unmoved: read the activity API for a head that needs no attribution"; rc=1; fi
    # 2. the App's bot pushed a repair onto the head the run started on: allowed.
    d="$(scen pu2)"; mk_activity "$d" "bbb2222 aaa1111 the-app[bot] push"
    p_case "an App push" "$d" bbb2222 ok the-app[bot] || rc=1
    grep -qF -- '-f ref=refs/heads/dependabot/npm/x' "$d/gh.log" || { echo "$which: an App push: the activity read was not scoped to the branch's ref"; rc=1; }
    # 3. Dependabot rebased (a force-push): allowed for the Dependabot template only.
    d="$(scen pu3)"; mk_activity "$d" "bbb2222 aaa1111 dependabot[bot] force_push"
    if [ "$which" = dep ]; then p_case "a Dependabot force-push" "$d" bbb2222 ok dependabot[bot] || rc=1
    else p_case "a Dependabot force-push" "$d" bbb2222 refused dependabot[bot] || rc=1; fi
    # 4. a person pushed: refused, and named.
    d="$(scen pu4)"; mk_activity "$d" "bbb2222 aaa1111 mallory push"
    p_case "a person's push" "$d" bbb2222 refused mallory || rc=1
    # 5. a person's push buried under an App push: the chain is walked, not just
    # the newest hop.
    d="$(scen pu5)"; mk_activity "$d" "ccc3333 bbb2222 the-app[bot] push" "bbb2222 aaa1111 mallory push"
    p_case "a person's push under an App push" "$d" ccc3333 refused mallory || rc=1
    # 6. an App push on a person's push of the same head chain, but with a gap:
    # no entry for bbb2222 means the chain cannot be attributed.
    d="$(scen pu6)"; mk_activity "$d" "ccc3333 bbb2222 the-app[bot] push"
    p_case "a chain with a gap" "$d" ccc3333 refused the-app[bot] || rc=1
    # 7. no entry at all for the head: unattributable.
    d="$(scen pu7)"; mk_activity "$d" "eee5555 aaa1111 the-app[bot] push"
    p_case "an unattributable head" "$d" bbb2222 refused "" || rc=1
    d="$(scen pu7b)"; mk_activity "$d"
    p_case "an empty activity list" "$d" bbb2222 refused "" || rc=1
    # 8. the read fails: nothing is armed.
    d="$(scen pu8)"; mk_activity "$d" "bbb2222 aaa1111 the-app[bot] push"; : > "$d/activity.fail"
    p_case "a failed activity read" "$d" bbb2222 refused "" || rc=1
    # 9. a null actor (a deleted account) is nobody on the list.
    d="$(scen pu9)"; mk_activity "$d" "bbb2222 aaa1111 null push"
    p_case "a null actor" "$d" bbb2222 refused "" || rc=1
    # 10. the gate recorded no head: fail closed.
    d="$(scen pu10)"; mk_activity "$d"
    p_case "an empty gated head" "$d" "" refused "" || rc=1
    # 11. a branch Dependabot created (no `before`): the chain ends there.
    d="$(scen pu11)"; mk_activity "$d" "bbb2222 $zeros dependabot[bot] branch_creation"
    if [ "$which" = dep ]; then p_case "a branch Dependabot created" "$d" bbb2222 ok dependabot[bot] || rc=1
    else p_case "a branch Dependabot created" "$d" bbb2222 refused dependabot[bot] || rc=1; fi
    return "$rc"
}

# arm_exec_check <dependabot template> — both arm steps, executed with the fake
# gh (which refuses a bound arm whose head is not the PR's). The head the gate
# judged is passed as GATE_SHA; a head that moved after it must not arm, and
# must say why. No waits: the steps poll nothing.
arm_exec_check() {
    local f="$1" rc=0 d s step url=https://github.com/o/r/pull/7 want
    for step in "Enqueue minor/patch" "Auto-merge minor/patch once checks pass"; do
        s="$WORK/arm-run.sh"
        step_run "$f" "$step" > "$s"
        if [ ! -s "$s" ]; then echo "could not slice the '$step' run block (renamed?)"; rc=1; continue; fi
        if [ "$step" = "Enqueue minor/patch" ]; then want="pr merge --auto --match-head-commit abc1234 $url"
        else want="pr merge --auto --squash --delete-branch --match-head-commit abc1234 $url"; fi
        d="$(scen a1)"; printf 'abc1234\n' > "$d/prhead"
        if ! run_step "$s" "$d" PR_URL="$url" GATE_SHA=abc1234; then echo "$step, head unmoved: the step failed: $(tail -n2 "$d/stdout" | tr '\n' ' ')"; rc=1
        elif [ "$(grep -c '^pr merge' "$d/gh.log")" != 1 ] || ! grep -qxF "$want" "$d/gh.log"; then
            echo "$step, head unmoved: gh did not receive exactly '$want': $(grep '^pr merge' "$d/gh.log")"; rc=1; fi
        d="$(scen a2)"; printf 'fff9999\n' > "$d/prhead"
        if run_step "$s" "$d" PR_URL="$url" GATE_SHA=abc1234; then echo "$step, head moved after the gate: the step succeeded, it must not arm"; rc=1
        elif ! grep -q '::error::Not armed' "$d/stdout"; then echo "$step, head moved after the gate: no ::error:: saying why"; rc=1; fi
        d="$(scen a3)"; printf 'abc1234\n' > "$d/prhead"
        if run_step "$s" "$d" PR_URL="$url" GATE_SHA=; then echo "$step, empty GATE_SHA: the step succeeded, it must fail closed"; rc=1
        elif grep -q '^pr merge' "$d/gh.log"; then echo "$step, empty GATE_SHA: ran gh pr merge unbound"; rc=1; fi
    done
    return "$rc"
}

# comment_exec_check <template> — one comment per head SHA.
comment_exec_check() {
    local f="$1" rc=0 d s="$WORK/comment-run.sh" url=https://github.com/o/r/pull/7
    step_run "$f" "$COMMENT_STEP" > "$s"
    if [ ! -s "$s" ]; then echo "could not slice the comment step's run block (renamed?)"; return 1; fi
    d="$(scen m1)"; printf '<!-- all-checks-gate sha=abc1234 -->\n**x: not enqueued.**\n' > "$d/tmp/all-checks-gate.md"
    if ! run_step "$s" "$d" PR_URL="$url"; then echo "comment: the step failed: $(tail -n2 "$d/stdout" | tr '\n' ' ')"; rc=1
    elif [ "$(grep -c '^pr comment' "$d/gh.log")" != 1 ] || ! grep -qF -- "--body-file $d/tmp/all-checks-gate.md" "$d/gh.log"; then
        echo "comment: gh did not receive exactly one 'pr comment --body-file <body>': $(grep 'pr comment' "$d/gh.log")"; rc=1; fi
    d="$(scen m2)"; printf '<!-- all-checks-gate sha=abc1234 -->\n**x: not enqueued.**\n' > "$d/tmp/all-checks-gate.md"
    printf 'earlier\n<!-- all-checks-gate sha=abc1234 -->\n**x: not enqueued.**\n' > "$d/comments"
    if ! run_step "$s" "$d" PR_URL="$url"; then echo "comment, repeat: the step failed"; rc=1
    elif grep -q '^pr comment' "$d/gh.log"; then echo "comment, repeat: commented twice for the same head"; rc=1; fi
    d="$(scen m2b)"; printf '<!-- all-checks-gate sha=abc1234 codegen-hold -->\n**x: held.**\n' > "$d/tmp/all-checks-gate.md"
    printf '<!-- all-checks-gate sha=abc1234 codegen-hold -->\n**x: held.**\n' > "$d/comments"
    if ! run_step "$s" "$d" PR_URL="$url"; then echo "comment, repeated hold: the step failed"; rc=1
    elif grep -q '^pr comment' "$d/gh.log"; then echo "comment, repeated hold: commented twice for the same head's hold"; rc=1; fi
    d="$(scen m2c)"; printf '<!-- all-checks-gate sha=abc1234 codegen-hold -->\n**x: held.**\n' > "$d/tmp/all-checks-gate.md"
    printf '<!-- all-checks-gate sha=abc1234 -->\n**x: not enqueued.**\n<!-- all-checks-gate sha=abc1234 arm-refused -->\n' > "$d/comments"
    if ! run_step "$s" "$d" PR_URL="$url"; then echo "comment, hold beside other kinds: the step failed"; rc=1
    elif [ "$(grep -c '^pr comment' "$d/gh.log")" != 1 ]; then echo "comment, hold beside other kinds: another kind's marker for the same head swallowed the hold comment"; rc=1; fi
    d="$(scen m3)"; printf '<!-- all-checks-gate sha=def5678 -->\n**x: not enqueued.**\n' > "$d/tmp/all-checks-gate.md"
    printf '<!-- all-checks-gate sha=abc1234 -->\nold head\n' > "$d/comments"
    if ! run_step "$s" "$d" PR_URL="$url"; then echo "comment, new head: the step failed"; rc=1
    elif [ "$(grep -c '^pr comment' "$d/gh.log")" != 1 ]; then echo "comment, new head: a new head must get its own comment"; rc=1; fi
    return "$rc"
}

# hold_exec_check <dependabot-auto-merge template> — the hold step posts one comment
# per update type (#730, template version 13). Executed against the fake gh, whose
# `pr view --json comments` answers from $d/comments and fails when comments.fail exists.
hold_exec_check() {
    local f="$1" rc=0 d s="$WORK/hold-run.sh" url=https://github.com/o/r/pull/7 posted
    local prefix='dependabot-auto-merge: **held for a human** (update-type: version-update:semver-major).'
    step_run "$f" "Hold anything that is not an explicit minor/patch" > "$s"
    if [ ! -s "$s" ]; then echo "could not slice the hold step's run block (renamed?)"; return 1; fi
    # First run: no comments yet, one comment, whose first line STARTS with the held text.
    d="$(scen h1)"
    if ! run_step "$s" "$d" PR_URL="$url" UPDATE_TYPE=version-update:semver-major; then echo "hold, first run: the step failed: $(tail -n2 "$d/stdout" | tr '\n' ' ')"; rc=1
    elif [ "$(grep -c '^pr comment' "$d/gh.log")" != 1 ]; then echo "hold, first run: gh did not receive exactly one 'pr comment': $(grep 'pr comment' "$d/gh.log")"; rc=1
    else
        posted="$(sed -n 's/^pr comment [^ ]* --body //p' "$d/gh.log")"
        case "$posted" in
            "$prefix "*) ;;
            *) echo "hold, first run: the comment does not START with '$prefix': $posted"; rc=1 ;;
        esac
        # Second run, with that comment now on the PR: nothing more is posted.
        d="$(scen h2)"; printf '%s\n' "$posted" > "$d/comments"
        if ! run_step "$s" "$d" PR_URL="$url" UPDATE_TYPE=version-update:semver-major; then echo "hold, second run: the step failed: $(tail -n2 "$d/stdout" | tr '\n' ' ')"; rc=1
        elif grep -q '^pr comment' "$d/gh.log"; then echo "hold, second run: commented again for the same update type"; rc=1; fi
    fi
    # An earlier comment of another update type does not stand in for this one.
    d="$(scen h3)"; printf '%s Only an explicit semver-minor or semver-patch auto-merges.\n' "$prefix" > "$d/comments"
    if ! run_step "$s" "$d" PR_URL="$url" UPDATE_TYPE=; then echo "hold, other update type: the step failed: $(tail -n2 "$d/stdout" | tr '\n' ' ')"; rc=1
    elif [ "$(grep -c '^pr comment' "$d/gh.log")" != 1 ] || ! grep -qF -- '(update-type: unknown).' "$d/gh.log"; then
        echo "hold, other update type: a major's hold comment swallowed the unclassified one: $(grep 'pr comment' "$d/gh.log")"; rc=1; fi
    # Only a comment whose FIRST line starts with the hold text counts (round 1, n1).
    # (a) one that quotes the full held sentence, mid-line and at the start of a LATER
    # line, does not suppress it.
    d="$(scen h5)"; mk_comments "$d" "intro line"$'\n'"$prefix quoted on line 2" "Dependabot says: $prefix quoted mid-line"
    if ! run_step "$s" "$d" PR_URL="$url" UPDATE_TYPE=version-update:semver-major; then echo "hold, quoted: the step failed"; rc=1
    elif [ "$(grep -c '^pr comment' "$d/gh.log")" != 1 ]; then echo "hold, quoted: a comment that only quotes the hold text suppressed the post"; rc=1; fi
    # (b) a multi-line comment whose first line is the hold suppresses it.
    d="$(scen h6)"; mk_comments "$d" "earlier"$'\nsecond' "$prefix Only an explicit semver-minor."$'\nmore text\nand more' "later"
    if ! run_step "$s" "$d" PR_URL="$url" UPDATE_TYPE=version-update:semver-major; then echo "hold, multi-line: the step failed"; rc=1
    elif grep -q '^pr comment' "$d/gh.log"; then echo "hold, multi-line: commented again though a comment's first line is the hold"; rc=1; fi
    # (c) a hold comment among several others suppresses it (leading whitespace is ignored).
    d="$(scen h7)"; mk_comments "$d" "looks good" "please rebase" "  $prefix Only an explicit semver-minor."$'\nthanks' "ok"
    if ! run_step "$s" "$d" PR_URL="$url" UPDATE_TYPE=version-update:semver-major; then echo "hold, among others: the step failed"; rc=1
    elif grep -q '^pr comment' "$d/gh.log"; then echo "hold, among others: commented again though the hold is already among the comments"; rc=1; fi
    # An unreadable comment list fails with an ::error:: and posts nothing.
    d="$(scen h4)"; : > "$d/comments.fail"
    if run_step "$s" "$d" PR_URL="$url" UPDATE_TYPE=version-update:semver-major; then echo "hold, unreadable comments: the step succeeded"; rc=1
    elif ! grep -q '^::error::' "$d/stdout"; then echo "hold, unreadable comments: no ::error:: saying why"; rc=1
    elif grep -q '^pr comment' "$d/gh.log"; then echo "hold, unreadable comments: posted a comment anyway"; rc=1; fi
    return "$rc"
}

# arm_wording_check <template> <dep|cad|cg> — the single-line messages a rendered
# workflow prints to a person (echo, ::notice:: and ::error:: lines, comment bodies)
# that name a `gh pr merge --auto` command, #720. None says re-arm anywhere in the
# file, and every such command on such a line is the bound form with the every-check
# wait on the same line; the direct-merge form keeps its method flag.
# What it does NOT cover, by construction: a line that STARTS with `gh pr merge` is an
# arm step's own executed command, pinned elsewhere, and so is the `::error::` text
# after its `||` (those messages name no arm command today, and nothing here would
# notice one that started to); a command split across two echo lines; and a command
# built in a variable. The floor is how many message lines the scan must find, so a
# reworded template cannot make it pass by matching nothing (impl 8, dep 2, cg 1).
arm_wording_check() {
    local f="$1" which="$2" rc=0 msgs n floor
    case "$which" in cad) floor=8 ;; dep) floor=2 ;; *) floor=1 ;; esac
    if grep -qi 're-arm' "$f"; then echo "$which: the template says re-arm: $(grep -ni 're-arm' "$f" | head -1)"; rc=1; fi
    msgs="$(grep -E 'gh pr merge --auto' "$f" | grep -vE '^[[:space:]]*(#|gh pr merge)' || true)"
    n="$(grep -c . <<<"$msgs" || true)"
    if [ "${n:-0}" -lt "$floor" ]; then echo "$which: found $n message line(s) naming gh pr merge --auto, wanted at least $floor (reworded? the scan would prove nothing)"; rc=1; fi
    while IFS= read -r l; do
        [ -n "$l" ] || continue
        # Per command, not per line: one line can carry a bound and a plain form.
        if [ -n "$(awk '{ n = split($0, a, "gh pr merge --auto"); for (i = 2; i <= n; i++) if (a[i] !~ /^( --(squash|merge|rebase))? --match-head-commit/) print "x" }' <<<"$l")" ]; then
            echo "$which: a message gives an arm command not bound to the head: $(cut -c1-140 <<<"$l")"; rc=1
        fi
        grep -qiF -- 'every check on' <<<"$l" || { echo "$which: a message gives an arm command without the every-check wait: $(cut -c1-140 <<<"$l")"; rc=1; }
    done <<<"$msgs"
    if [ "$which" = dep ]; then
        grep -qF -- '--auto --squash --match-head-commit' <<<"$msgs" || { echo "dep: no message carries the direct-merge form with its method flag and head binding"; rc=1; }
        if grep -vqF -- '--squash --match-head-commit' <<<"$(grep -F -- '--squash' <<<"$msgs" || true)"; then echo "dep: a direct-merge arm message lost its head binding"; rc=1; fi
    fi
    return "$rc"
}

# gate_static_check <template> <dep|cad> — ordering, tokens, permissions, guards.
gate_static_check() {
    local f="$1" which="$2" rc=0 gate_ln mint_ln pr_ln enq_ln txt n t green='steps.gate.outputs.result == '"'green'"
    gate_ln="$(grep -nF "      - name: $GATE_STEP" "$f" | head -1 | cut -d: -f1)"
    mint_ln="$(grep -nE 'actions/create-github-app-token@' "$f" | head -1 | cut -d: -f1)"
    if [ -z "$gate_ln" ] || [ -z "$mint_ln" ]; then echo "$which: could not locate the gate and mint steps"; return 1; fi
    txt="$(step_text "$f" "$GATE_STEP")"
    grep -qE '^        id: gate$' <<<"$txt" || { echo "$which: the gate step has no 'id: gate'"; rc=1; }
    if grep -qE 'app_token' <<<"$txt"; then echo "$which: the gate step reads the App token; it reads with the built-in token"; rc=1; fi
    grep -qE '^          GH_TOKEN: \$\{\{ (secrets\.GITHUB_TOKEN|github\.token) \}\}$' <<<"$txt" \
        || { echo "$which: the gate step's GH_TOKEN is not the built-in token"; rc=1; }
    # #706 (cadence), #719 (auto-merge): the deadline is the per-repo setting, not a
    # literal. The job's timeout-minutes is the same setting plus 15 (the checks
    # below), so the gate's wait always fits inside its job.
    grep -qF 'GATE_TIMEOUT_SECS:-$((GATE_MINUTES * 60))' <<<"$(step_run "$f" "$GATE_STEP")" \
        || { echo "$which: the gate's default deadline is not GATE_MINUTES * 60 (the per-repo setting)"; rc=1; }
    grep -qF 'GATE_MINUTES: "{{GATE_MINUTES}}"' "$f" || { echo "$which: the gate does not carry the GATE_MINUTES render setting"; rc=1; }
    # #706: the pusher step. Ordered after the gate, before every arm; reads with
    # the built-in token; the allowed list is exactly the pushers each template
    # legitimately has; the result reaches every arm step and the comment step.
    ptxt="$(step_text "$f" "$PUSHER_STEP")"
    pusher_ln="$(grep -nF "      - name: $PUSHER_STEP" "$f" | head -1 | cut -d: -f1)"
    if [ -z "$ptxt" ] || [ -z "$pusher_ln" ]; then echo "$which: no '$PUSHER_STEP' step"; rc=1
    else
        grep -qE '^        id: pusher$' <<<"$ptxt" || { echo "$which: the pusher step has no 'id: pusher'"; rc=1; }
        grep -qF -- "$green" <<<"$(grep -E '^        if:' <<<"$ptxt")" || { echo "$which: the pusher step does not run on a green gate"; rc=1; }
        grep -qE '^          GH_TOKEN: \$\{\{ (secrets\.GITHUB_TOKEN|github\.token) \}\}$' <<<"$ptxt" || { echo "$which: the pusher step's GH_TOKEN is not the built-in token"; rc=1; }
        [ "$pusher_ln" -gt "$gate_ln" ] || { echo "$which: the pusher step is not after the gate"; rc=1; }
        grep -qF 'app-slug' <<<"$ptxt" || { echo "$which: the pusher step does not allow the App's bot (app-slug)"; rc=1; }
        if [ "$which" = dep ]; then
            grep -qF 'dependabot[bot]' <<<"$(sed -n '/ALLOWED_PUSHERS/,/run:/p' <<<"$ptxt")" || { echo "dep: the pusher step does not allow dependabot[bot]"; rc=1; }
            [ "$pusher_ln" -gt "$mint_ln" ] || { echo "dep: the pusher step precedes the mint, so the App's login is not known"; rc=1; }
        elif grep -qF 'dependabot[bot]' <<<"$(sed -n '/ALLOWED_PUSHERS/,/run:/p' <<<"$ptxt")"; then
            echo "cad: the pusher step allows dependabot[bot]; only the App's bot pushes to the refresh branch"; rc=1
        fi
        for t in "$([ "$which" = dep ] && echo 'Enqueue minor/patch' || echo "$ENQ_STEP")" "$([ "$which" = dep ] && echo 'Auto-merge minor/patch once checks pass' || echo "$ENQ_STEP")"; do
            grep -qF -- "steps.pusher.outputs.result == 'ok'" <<<"$(step_text "$f" "$t" | grep -E '^        if:')" || { echo "$which: step '$t' is not gated on the pusher step's ok"; rc=1; }
            [ "$pusher_ln" -lt "$(grep -nF "      - name: $t" "$f" | head -1 | cut -d: -f1)" ] || { echo "$which: step '$t' precedes the pusher step"; rc=1; }
        done
        grep -qF -- "steps.pusher.outputs.result == 'refused'" <<<"$(step_text "$f" "$COMMENT_STEP" | grep -E '^        if:')" \
            || { echo "$which: the comment step does not run on a refused head, so a refusal would end silently"; rc=1; }
        # #720: GitHub's refusal of the cadence's bound arm is a comment too. The arm
        # step carries the id the comment step reads, and `!cancelled()` is what lets
        # the comment step run after that step failed.
        if [ "$which" = cad ]; then
            grep -qE '^        id: arm$' <<<"$(step_text "$f" "$ENQ_STEP")" || { echo "cad: the enqueue step has no 'id: arm'"; rc=1; }
            cif="$(step_text "$f" "$COMMENT_STEP" | grep -E '^        if:')"
            grep -qF -- "steps.arm.outputs.result == 'refused'" <<<"$cif" || { echo "cad: the comment step does not run on a refused bound arm, so GitHub's refusal would end in the run log only"; rc=1; }
            grep -qF -- "steps.arm.outputs.result == 'held'" <<<"$cif" || { echo "cad: the comment step does not run on a codegen trailer hold, so the hold would end silent (#721)"; rc=1; }
            grep -qF -- '!cancelled()' <<<"$cif" || { echo "cad: the comment step's if has no !cancelled(), so it is skipped after the arm step fails"; rc=1; }
        fi
    fi
    for t in 'checks: read' 'statuses: read'; do
        grep -qF -- "$t" <<<"$(grep -vE '^[[:space:]]*#' "$f")" || { echo "$which: no '$t' permission for the gate"; rc=1; }
    done
    t="$(grep -E '^[[:space:]]*[a-z-]+:[[:space:]]*write' <<<"$(grep -vE '^[[:space:]]*#' "$f")" || true)"
    if [ -n "$t" ]; then echo "$which: a permissions block grants write to the built-in token"; rc=1; fi
    if [ "$which" = dep ]; then
        [ "$gate_ln" -lt "$mint_ln" ] || { echo "dep: the App token is minted before the gate; a long wait would spend its hour"; rc=1; }
        for t in "Enqueue minor/patch" "Auto-merge minor/patch once checks pass"; do
            grep -qF -- "$green" <<<"$(step_text "$f" "$t")" || { echo "dep: step '$t' is not gated on $green"; rc=1; }
        done
        grep -qE '^    timeout-minutes: \{\{GATE_JOB_MINUTES\}\}( |$)' "$f" || { echo "dep: the job's timeout-minutes does not follow the gate's deadline (GATE_MINUTES + 15)"; rc=1; }
        # n2: the concurrency group is on the JOB (4-space indent), keyed on the PR
        # number, cancelling superseded runs; never at workflow level.
        grep -qE '^    concurrency:$' "$f" || { echo "dep: no job-level concurrency"; rc=1; }
        grep -qF '      group: dependabot-auto-merge-${{ github.event.pull_request.number }}' "$f" || { echo "dep: the concurrency group is not keyed on the PR number"; rc=1; }
        grep -qE '^      cancel-in-progress: true$' "$f" || { echo "dep: concurrency does not cancel superseded runs"; rc=1; }
        grep -qE '^concurrency:' "$f" && { echo "dep: a workflow-level concurrency would let a skipped App-push run cancel the gating run"; rc=1; }
    else
        pr_ln="$(grep -nF "      - name: Open the refresh PR" "$f" | head -1 | cut -d: -f1)"
        enq_ln="$(grep -nF "      - name: $ENQ_STEP" "$f" | head -1 | cut -d: -f1)"
        if [ -z "$pr_ln" ] || [ -z "$enq_ln" ] || ! [ "$pr_ln" -lt "$gate_ln" ] || ! [ "$gate_ln" -lt "$enq_ln" ]; then
            echo "cad: the steps are not ordered PR, gate, enqueue"; rc=1
        fi
        grep -qF -- "$green" <<<"$(step_text "$f" "$ENQ_STEP")" || { echo "cad: the enqueue step is not gated on $green"; rc=1; }
        # #706: the arm token is minted AFTER the gate, and the steps after it use it.
        mint2_ln="$(grep -nF '      - name: Mint GitHub App token for the enqueue' "$f" | head -1 | cut -d: -f1)"
        if [ -z "$mint2_ln" ] || ! [ "$gate_ln" -lt "$mint2_ln" ] || ! [ "$mint2_ln" -lt "$enq_ln" ]; then
            echo "cad: the enqueue token is not minted after the gate and before the enqueue"; rc=1
        fi
        grep -qE '^        id: arm_token$' <<<"$(step_text "$f" 'Mint GitHub App token for the enqueue')" || { echo "cad: the post-gate mint has no 'id: arm_token'"; rc=1; }
        for t in "$ENQ_STEP" "$COMMENT_STEP"; do
            grep -qF 'GH_TOKEN: ${{ steps.arm_token.outputs.token }}' <<<"$(step_text "$f" "$t")" || { echo "cad: step '$t' does not use the token minted after the gate"; rc=1; }
        done
        if [ -n "$(tail -n +"$gate_ln" "$f" | grep -vE '^[[:space:]]*#' | grep -F 'steps.app_token.outputs.token')" ]; then
            echo "cad: a step after the gate uses the App token minted before the push (it ages while the gate waits)"; rc=1
        fi
        grep -qF 'echo "head=$(git "${nohooks[@]}" rev-parse HEAD)"' "$f" || { echo "cad: the PR step does not record the commit it pushed (the pusher step's trust anchor)"; rc=1; }
        grep -qF 'TRUSTED_SHA: ${{ steps.pr.outputs.head }}' <<<"$ptxt" || { echo "cad: the pusher step does not trust exactly the commit the PR step pushed"; rc=1; }
        grep -qF -- "$HOLD_PHRASE" <<<"$(step_text "$f" "$ENQ_STEP")" || { echo "cad: the enqueue step does not look for the codegen human-review phrase"; rc=1; }
        [ "$(grep -cF 'timeout-minutes: {{GATE_JOB_MINUTES}}' "$f")" -ge 1 ] || { echo "cad: open-pr's timeout-minutes does not follow the gate's deadline"; rc=1; }
        [ "$(grep -cE 'gh pr merge' <<<"$(grep -vE '^[[:space:]]*#' "$f")")" -ge 1 ] || { echo "cad: no gh pr merge"; rc=1; }
        # every code line that runs gh pr merge lives in the enqueue step or the
        # gate's own comment text; no other step may enqueue.
        local steps_with
        steps_with="$(awk '/^      - name:/ { name = $0 } /^[[:space:]]*#/ { next } /gh pr merge/ { print name }' "$f" | sort -u)"
        if [ "$(grep -vcF -e "      - name: $ENQ_STEP" -e "      - name: $GATE_STEP" -e "      - name: $PUSHER_STEP" <<<"$steps_with")" != 0 ]; then
            echo "cad: a step other than the enqueue step mentions gh pr merge: $steps_with"; rc=1
        fi
    fi
    return "$rc"
}

# phrase pin: the codegen workflow writes what the cadence enqueue step reads.
codegen_phrase_check() {
    local a b
    a="$(sed -n 's/^ *CODEGEN_SUBJECT: "\(.*\)"$/\1/p' "$CODEGEN" | head -n1)"
    b="$(sed -n 's/^ *CODEGEN_SUBJECT: "\(.*\)"$/\1/p' "$CADENCE" | head -n1)"
    if [ -z "$a" ] || [ "$a" != "$b" ]; then
        echo "the codegen subject differs between the templates (codegen '$a', impl '$b'); the enqueue step would not recognise codegen's commit"; return 1
    fi
    if ! grep -qF 'Codegen-Review: not-required' "$CODEGEN" || ! grep -qF 'Codegen-Review: not-required' "$CADENCE"; then
        echo "the Codegen-Review: not-required trailer is not spelled in both templates"; return 1
    fi
    # the trailer is added only on the non-substantive path
    if ! grep -qF '[ "$substantive" = true ] || trailer=(-m "Codegen-Review: not-required")' "$CODEGEN"; then
        echo "the codegen commit does not add the trailer only when the change is not substantive"; return 1
    fi
    if [ "$(grep -cF -- "$HOLD_PHRASE" "$CODEGEN")" -lt 2 ]; then
        echo "the codegen template does not write '$HOLD_PHRASE' in both its comment paths; the cadence enqueue step would arm a PR held for a human"; return 1
    fi
}

echo "all-checks gate (executed):"
for pair in "dep:$TEMPLATE" "cad:$CADENCE"; do
    w="${pair%%:*}"; t="${pair#*:}"
    for fn in gate_exec_check comment_exec_check; do
        if out="$($fn "$t")"; then ok "$w: $fn"; else while IFS= read -r l; do bad "$w: $l"; done <<<"$out"; fi
    done
    if out="$(arm_wording_check "$t" "$w")"; then ok "$w: every message's arm command is bound to the head and waits for every check, none says re-arm"
    else while IFS= read -r l; do bad "$l"; done <<<"$out"; fi
    if out="$(gate_static_check "$t" "$w")"; then ok "$w: static pins (order, built-in token, permissions, timeout, green condition)"
    else while IFS= read -r l; do bad "$l"; done <<<"$out"; fi
done
for w in dep cad; do
    t="$TEMPLATE"; [ "$w" = cad ] && t="$CADENCE"
    if out="$(pusher_exec_check "$t" "$w")"; then ok "$w: pusher step (executed: App push, Dependabot force-push, person's push, unattributable head)"
    else while IFS= read -r l; do bad "$l"; done <<<"$out"; fi
done
if out="$(arm_exec_check "$TEMPLATE")"; then ok "dep: both arm steps are bound to the gated head (executed)"; else while IFS= read -r l; do bad "dep: $l"; done <<<"$out"; fi
if out="$(hold_exec_check "$TEMPLATE")"; then ok "dep: the hold step comments once per update type (executed: first run, second run, other type, quoted and multi-line comments h5-h7, unreadable list)"; else while IFS= read -r l; do bad "dep: $l"; done <<<"$out"; fi
if out="$(enqueue_exec_check "$CADENCE")"; then ok "cad: enqueue step guards"; else while IFS= read -r l; do bad "$l"; done <<<"$out"; fi
if out="$(arm_wording_check "$CODEGEN" cg)"; then ok "cg: the codegen comment's arm command is bound to the head and waits for every check, none says re-arm"; else while IFS= read -r l; do bad "$l"; done <<<"$out"; fi
if out="$(codegen_phrase_check)"; then ok "codegen writes the human-review phrase the enqueue step reads"; else bad "$out"; fi

# Mutant deadline (#709): the default gate deadline every mutant, baseline and
# null-mutant run uses. See the header.
MUTANT_DEADLINE=10
# run_check <fn> <file> <dep|cad> — one check at the mutant deadline.
run_check() {
    if [ "$1" = gate_static_check ] || [ "$1" = pusher_exec_check ] || [ "$1" = arm_wording_check ]; then
        if [ "$1" = pusher_exec_check ]; then GATE_TEST_TIMEOUT="$MUTANT_DEADLINE" "$1" "$2" "$3" >/dev/null 2>&1; else "$1" "$2" "$3" >/dev/null; fi
    else GATE_TEST_TIMEOUT="$MUTANT_DEADLINE" "$1" "$2" >/dev/null 2>&1; fi
}
# baseline_ok <dep|cad> <fn> — the check on the UNMODIFIED template at the mutant
# deadline, once per template and check. A failing baseline is reported with `bad`
# (once) and returns 1, so the caller scores none of that check's mutants: they
# would all read as caught for a reason unrelated to them (#696 f9).
baseline_ok() {
    local f="$WORK/baseline-$1-$2" src="$TEMPLATE"
    [ "$1" = cad ] && src="$CADENCE"
    if [ ! -e "$f" ]; then
        if run_check "$2" "$src" "$1"; then echo 0 > "$f"; else echo 1 > "$f"; bad "baseline ($1: $2) FAILS on the unmodified template at the mutant deadline; its mutants are not scored"; fi
    fi
    [ "$(cat "$f")" = 0 ]
}
# gmutate <name> <dep|cad> <from> <to> <check-fn> [check-arg] — LITERAL, first
# occurrence only; the mutant must change the file and the check must fail.
gmutate() {
    # GATE_SKIP_MUTANTS=1 runs only the cases (to loop them for flakiness); CI never sets it.
    [ -z "${GATE_SKIP_MUTANTS:-}" ] || return 0
    local name="$1" which="$2" src="$TEMPLATE" m="$WORK/gmutant.yml" rc
    [ "$which" = cad ] && src="$CADENCE"
    FROM="$3" TO="$4" perl -0777 -pe 's/\Q$ENV{FROM}\E/$ENV{TO}/' "$src" > "$m"
    if cmp -s "$m" "$src"; then
        bad "mutation ($which: $name) changed nothing, so it proves nothing (template reworded?)"; return
    fi
    baseline_ok "$which" "$5" || return 0
    GATE_FAIL_FAST=1 GATE_HINT="${6:-}" run_check "$5" "$m" "$which"
    rc=$?
    if [ "$rc" -eq 0 ]; then bad "mutation ($which: $name) PASSED the check — the gate cannot catch it"
    else ok "mutation ($which: $name) fails the check"; fi
}
for w in dep cad; do
    gmutate "skipped not passing" $w '$3 == "success" || $3 == "skipped" || $3 == "neutral"' '$3 == "success" || $3 == "neutral"' gate_exec_check
    gmutate "neutral not passing" $w '$3 == "success" || $3 == "skipped" || $3 == "neutral"' '$3 == "success" || $3 == "skipped"' gate_exec_check
    gmutate "an error status passes" $w 'if ($2 == "success") v = "pass"' 'if ($2 == "success" || $2 == "error") v = "pass"' gate_exec_check
    gmutate "a failing status passes" $w 'if ($2 == "success") v = "pass"' 'v = "pass"; if ($2 == "success") v = "pass"' gate_exec_check
    gmutate "a pending status fails" $w 'else if ($2 == "pending") v = "pending"' 'else if ($2 == "pending") v = "fail"' gate_exec_check
    gmutate "an unfinished run passes" $w 'if ($2 != "completed") v = "pending"' 'if ($2 != "completed") v = "pass"' gate_exec_check
    gmutate "no two-identical-polls rule" $w '[ "$sig" = "$prev" ]' 'true' gate_exec_check
    gmutate "no settle time" $w '[ $((SECONDS - seen_at)) -ge "$settle" ]' 'true' gate_exec_check g2
    gmutate "settle measured from gate start" $w '[ $((SECONDS - seen_at)) -ge "$settle" ]' '[ "$SECONDS" -ge "$settle" ]' gate_exec_check p
    gmutate "no red grace" $w '[ $((SECONDS - red_since)) -ge "$red_grace" ]' 'false' gate_exec_check o
    gmutate "red grace ignores a running check" $w $'if [ -n "$pending" ]; then\n                  red_since=""' $'if false; then\n                  red_since=""' gate_exec_check q
    gmutate "a timeout reads as green" $w 'if [ -n "$fails" ]; then result=red; else result="timeout"; fi' 'result=green' gate_exec_check
    gmutate "a deadline with failures reads as timeout" $w 'if [ -n "$fails" ]; then result=red; else result="timeout"; fi' 'result="timeout"' gate_exec_check
    gmutate "red ends the wait at once" $w $'prev=""\n                if [ -n "$pending" ]; then' $'result=red; break\n                if [ -n "$pending" ]; then' gate_exec_check n
    gmutate "an unreadable head tolerated" $w '--jq .head.sha)" || { head_sha=""; return 1; }' '--jq .head.sha)" || true' gate_exec_check i
    gmutate "a failed head read leaves gh's error body in head_sha" $w '--jq .head.sha)" || { head_sha=""; return 1; }' '--jq .head.sha)" || return 1' gate_exec_check i2
    gmutate "own check not ignored" $w $' && !($1 in skip) {\n                  v = "fail"\n                  if ($2 != "completed")' $' {\n                  v = "fail"\n                  if ($2 != "completed")' gate_exec_check
    gsha='${head_sha:-<head sha>}'; [ "$w" = dep ] && gsha='${arm_sha}'
    gmutate "no arm line in the comment" $w '\`gh pr merge --auto --match-head-commit '"$gsha"' ${PR_NUMBER}\`' 'it' gate_exec_check
    gmutate "the comment's arm line is not bound to the head" $w '--match-head-commit '"$gsha"' ${PR_NUMBER}\`' '${PR_NUMBER}\`' gate_exec_check
    gmutate "the comment does not wait for every check" $w 'Fix or re-run the check. Once every check on' 'Fix or re-run the check. Once' gate_exec_check
    gmutate "the pusher comment's arm line is not bound to the head" $w '--match-head-commit ${GATE_SHA} ${PR_NUMBER}\`' '${PR_NUMBER}\`' pusher_exec_check
    gmutate "the pusher comment says re-arm" $w 'and once every check on' 'and re-arm, once every check on' pusher_exec_check
    gmutate "the head left out of the signature" $w 'sig="$head_sha"$'"'"'\n'"'"'"$rows"' 'sig="$rows"' gate_exec_check
    gmutate "commented twice for one head" $w 'if grep -qF -- "$marker" <<<"$comments"; then' 'if false; then' comment_exec_check
done
HOLD_DEDUPE="if awk -v h=\"\$held\" '{ sub(/^[[:space:]]+/, \"\") } index(\$0, h) == 1 { f = 1 } END { exit !f }' <<<\"\$comments\"; then"
gmutate "the hold comments on every run" dep "$HOLD_DEDUPE" 'if false; then' hold_exec_check
gmutate "the hold dedupes on any hold comment, not its update type" dep "$HOLD_DEDUPE" "if awk -v h='dependabot-auto-merge: **held for a human**' '{ sub(/^[[:space:]]+/, \"\") } index(\$0, h) == 1 { f = 1 } END { exit !f }' <<<\"\$comments\"; then" hold_exec_check
gmutate "the hold dedupe is not anchored to the start of a line" dep "$HOLD_DEDUPE" 'if grep -qF -- "$held" <<<"$comments"; then' hold_exec_check
gmutate "the hold reads every line of a comment" dep ' | split("\n")[0]' '' hold_exec_check
gmutate "the hold does not ignore leading whitespace" dep '{ sub(/^[[:space:]]+/, "") } ' '' hold_exec_check
gmutate "the hold tolerates an unreadable comment list" dep "[0]')\"; then" "[0]' || true)\"; then" hold_exec_check
gmutate "the hold's unreadable-list failure has no ::error::" dep 'echo "::error::Could not read the comments on $PR_URL' 'echo "Could not read the comments on $PR_URL' hold_exec_check
gmutate "a marker goes in front of the hold text" dep 'held="dependabot-auto-merge: **held' 'held="<!-- hold --> dependabot-auto-merge: **held' hold_exec_check
# One mutant per merge step (gmutate replaces the FIRST occurrence only, so the
# direct-merge step's is anchored on the multi-line env block ending in `REPO:`,
# which, of the two arm steps, only the direct step carries).
gmutate "the green condition dropped from the queue merge step" dep $'&& steps.gate.outputs.result == \'green\' && steps.pusher.outputs.result == \'ok\' }}\n        env:\n          GH_TOKEN: ${{ steps.app_token.outputs.token }}\n          PR_URL: ${{ github.event.pull_request.html_url }}\n          GATE_SHA' $'&& steps.pusher.outputs.result == \'ok\' }}\n        env:\n          GH_TOKEN: ${{ steps.app_token.outputs.token }}\n          PR_URL: ${{ github.event.pull_request.html_url }}\n          GATE_SHA' gate_static_check
gmutate "the green condition dropped from the direct merge step" dep $'&& steps.gate.outputs.result == \'green\' && steps.pusher.outputs.result == \'ok\' }}\n        env:\n          GH_TOKEN: ${{ steps.app_token.outputs.token }}\n          PR_URL: ${{ github.event.pull_request.html_url }}\n          REPO' $'&& steps.pusher.outputs.result == \'ok\' }}\n        env:\n          GH_TOKEN: ${{ steps.app_token.outputs.token }}\n          PR_URL: ${{ github.event.pull_request.html_url }}\n          REPO' gate_static_check
gmutate "the head binding dropped from the queue merge step" dep 'gh pr merge --auto --match-head-commit "$GATE_SHA" "$PR_URL"' 'gh pr merge --auto "$PR_URL"' arm_exec_check
gmutate "the head binding dropped from the direct merge step" dep '--delete-branch --match-head-commit "$GATE_SHA" "$PR_URL"' '--delete-branch "$PR_URL"' arm_exec_check
gmutate "the empty-head guard dropped from the queue merge step" dep $'[ -n "$GATE_SHA" ] || { echo "::error::The gate recorded no head to bind to; not arming."; exit 1; }\n          gh pr merge --auto --match' $'gh pr merge --auto --match' arm_exec_check
gmutate "the empty-head guard dropped from the direct merge step" dep $'[ -n "$GATE_SHA" ] || { echo "::error::The gate recorded no head to bind to; not arming."; exit 1; }\n          if ! settings' $'if ! settings' arm_exec_check
gmutate "enqueue ignores a closed PR" cad 'if [ "$pr_state" != OPEN ]; then' 'if false; then' enqueue_exec_check
gmutate "enqueue ignores a moved head" cad 'if [ "$pr_head" != "$GATE_SHA" ]; then' 'if false; then' enqueue_exec_check
gmutate "enqueue drops the moved-head comment" cad $'} > "$RUNNER_TEMP/all-checks-gate.md"\n            echo "result=head-moved"' $'} > /dev/null\n            echo "result=head-moved"' enqueue_exec_check
gmutate "enqueue ignores the codegen hold" cad "if grep -qF -- '$HOLD_PHRASE' <<<\"\$comments\"; then" 'if false; then' enqueue_exec_check
gmutate "enqueue ignores a codegen commit without the trailer" cad 'if [ -n "$held" ]; then' 'if false; then' enqueue_exec_check
# (No mutant for the `[ -z "$commits" ]` guard: since #706 an empty list also fails the
# last-commit check, so dropping the guard changes no outcome. The q8 case still runs.)
gmutate "enqueue tolerates an unreadable commit list" cad $'not enqueuing."\n            exit 1\n          fi\n          held=' $'not enqueuing."\n            true\n          fi\n          held=' enqueue_exec_check
gmutate "enqueue reads the trailer from the wrong key" cad 'Codegen-Review: not-required")) != null' 'Codegen-Review: required")) != null' enqueue_exec_check
gmutate "enqueue step not gated on green" cad "if: \${{ steps.gate.outputs.result == 'green' && steps.pusher.outputs.result == 'ok' }}" "if: \${{ always() }}" gate_static_check
gmutate "gate reads with the App token" cad $'          GH_TOKEN: ${{ github.token }}\n          REPO:' $'          GH_TOKEN: ${{ steps.app_token.outputs.token }}\n          REPO:' gate_static_check
gmutate "gate deadline ignores the per-repo setting" cad 'GATE_TIMEOUT_SECS:-$((GATE_MINUTES * 60))' 'GATE_TIMEOUT_SECS:-2700' gate_static_check
gmutate "gate deadline is a literal again" dep 'GATE_TIMEOUT_SECS:-$((GATE_MINUTES * 60))' 'GATE_TIMEOUT_SECS:-2700' gate_static_check
gmutate "gate deadline is not carried on a GATE_MINUTES line" dep 'GATE_MINUTES: "{{GATE_MINUTES}}"' 'GATE_MINUTES: "45"' gate_static_check
gmutate "the job's timeout is a literal again" dep 'timeout-minutes: {{GATE_JOB_MINUTES}}' 'timeout-minutes: 60' gate_static_check
gmutate "open-pr's timeout is a literal again" cad 'timeout-minutes: {{GATE_JOB_MINUTES}}' 'timeout-minutes: 60' gate_static_check
gmutate "the enqueue arm is not bound to the gated head" cad 'gh pr merge --auto --match-head-commit "$GATE_SHA" "$PR_URL" ||' 'gh pr merge --auto "$PR_URL" ||' enqueue_exec_check
gmutate "an arm message in the enqueue step loses its head binding" cad 'arm it with: gh pr merge --auto --match-head-commit $pr_head $PR_URL' 'arm it with: gh pr merge --auto $PR_URL' arm_wording_check
gmutate "a codegen-hold notice says re-arm" cad 'A person reviews it and, once every check on' 'A person reviews it and re-arms, once every check on' arm_wording_check
gmutate "a codegen-hold notice loses the every-check wait" cad 'A person, once every check on $GATE_SHA has passed, arms it' 'A person arms it' arm_wording_check
gmutate "the direct-merge message loses its head binding" dep '--auto --squash --match-head-commit ${arm_sha}' '--auto --squash' arm_wording_check
gmutate "the pusher message gives a plain arm" dep 'arm with \`gh pr merge --auto --match-head-commit ${GATE_SHA} ${PR_NUMBER}\` in a merge-queue' 'arm with \`gh pr merge --auto ${PR_NUMBER}\` in a merge-queue' arm_wording_check
gmutate "a refused bound arm leaves no comment body" cad '|| { arm_refused; echo' '|| { echo' enqueue_exec_check
gmutate "the refused-arm marker is not per gated head" cad '<!-- all-checks-gate sha=${GATE_SHA} arm-refused -->' '<!-- all-checks-gate arm-refused -->' enqueue_exec_check
gmutate "the refused-arm comment names the stale head" cad 'arm with \`gh pr merge --auto --match-head-commit ${new_head} ${PR_NUMBER}' 'arm with \`gh pr merge --auto --match-head-commit ${GATE_SHA} ${PR_NUMBER}' enqueue_exec_check
gmutate "the refused-arm comment prescribes a re-run" cad 'Usually a commit landed after the gate read the checks.' 'Re-run once the new head checks pass.' enqueue_exec_check
gmutate "the enqueue arm gains a method flag" cad 'gh pr merge --auto --match-head-commit "$GATE_SHA" "$PR_URL" ||' 'gh pr merge --auto --squash --match-head-commit "$GATE_SHA" "$PR_URL" ||' enqueue_exec_check
gmutate "the codegen-hold read is not pinned to the gated head" cad 'if [ "$last_oid" != "$GATE_SHA" ]; then' 'if false; then' enqueue_exec_check
gmutate "the enqueue uses the token minted before the push" cad $'        if: ${{ steps.gate.outputs.result == \'green\' && steps.pusher.outputs.result == \'ok\' }}\n        env:\n          GH_TOKEN: ${{ steps.arm_token.outputs.token }}' $'        if: ${{ steps.gate.outputs.result == \'green\' && steps.pusher.outputs.result == \'ok\' }}\n        env:\n          GH_TOKEN: ${{ steps.app_token.outputs.token }}' gate_static_check
gmutate "the comment uses the token minted before the push" cad $'|| steps.arm.outputs.result == \'refused\' || steps.arm.outputs.result == \'head-moved\') }}\n        env:\n          GH_TOKEN: ${{ steps.arm_token.outputs.token }}' $'|| steps.arm.outputs.result == \'refused\' || steps.arm.outputs.result == \'head-moved\') }}\n        env:\n          GH_TOKEN: ${{ steps.app_token.outputs.token }}' gate_static_check
gmutate "the enqueue step not gated on the pusher step" cad $'green\' && steps.pusher.outputs.result == \'ok\' }}\n        env:\n          GH_TOKEN: ${{ steps.arm_token' $'green\' }}\n        env:\n          GH_TOKEN: ${{ steps.arm_token' gate_static_check
gmutate "the refused bound arm dropped from the comment step's if" cad " || steps.arm.outputs.result == 'refused'" '' gate_static_check
gmutate "the trailer hold dropped from the comment step's if" cad " || steps.arm.outputs.result == 'held'" '' gate_static_check
gmutate "the trailer hold leaves no comment body" cad $'              } > "$RUNNER_TEMP/all-checks-gate.md"\n              echo "result=held"' $'              } > /dev/null\n              echo "result=held"' enqueue_exec_check
gmutate "the trailer hold comments beside codegen's own comment" cad 'if ! grep -qF -- '"'$HOLD_PHRASE'"' <<<"$comments"; then
              held_oids' 'if true; then
              held_oids' enqueue_exec_check
gmutate "the trailer hold tolerates an unreadable comment list" cad $'.comments[].body\')"; then\n            echo "::error::Could not read the comments' $'.comments[].body\' || true)"; then\n            echo "::error::Could not read the comments' enqueue_exec_check
gmutate "the trailer hold marker is not per gated head" cad '<!-- all-checks-gate sha=${GATE_SHA} codegen-hold -->' '<!-- all-checks-gate codegen-hold -->' enqueue_exec_check
gmutate "the trailer hold comment does not name the codegen commit" cad 'the codegen commit \`${held_oids}\` has' 'the codegen commit has' enqueue_exec_check
gmutate "the trailer hold comment loses its arm command" cad 'arm with \`gh pr merge --auto --match-head-commit ${GATE_SHA} ${PR_NUMBER}\`."
              } > "$RUNNER_TEMP' 'arm it."
              } > "$RUNNER_TEMP' enqueue_exec_check
gmutate "the comment step's if loses !cancelled()" cad '!cancelled() && ' '' gate_static_check
for w in dep cad; do
    # The comment step must run on a refused head (a refusal that ends silently is the defect).
    gmutate "the refused result dropped from the comment step's if" $w " || steps.pusher.outputs.result == 'refused'" '' gate_static_check
    gmutate "the pusher check skipped for a moved head" $w 'elif [ "$GATE_SHA" != "$TRUSTED_SHA" ]; then' 'elif false; then' pusher_exec_check
    gmutate "a pusher outside the allow-list accepted" $w 'if ! grep -qxF -- "$actor" <<<"$ALLOWED_PUSHERS"; then' 'if false; then' pusher_exec_check
    gmutate "the commit author taken as the pusher" $w '(.actor.login // "-")' '(.commit_author // "-")' pusher_exec_check
    gmutate "an unreadable activity read tolerated" $w 'else
              verdict=refused; why="the branch'"'"'s push activity could not be read, so the head cannot be attributed"' 'else
              true; why="the branch'"'"'s push activity could not be read, so the head cannot be attributed"' pusher_exec_check
    gmutate "no matching entry tolerated" $w 'if [ -z "$row" ]; then verdict=refused;' 'if [ -z "$row" ]; then verdict=ok;' pusher_exec_check
    gmutate "only the newest push checked" $w '                cur="$before"' '                cur="$TRUSTED_SHA"' pusher_exec_check
done
gmutate "the pusher step not gated on a green gate" cad $'        id: pusher\n        if: ${{ steps.gate.outputs.result == \'green\' }}' $'        id: pusher\n        if: ${{ always() }}' gate_static_check
gmutate "the pusher step not gated on a green gate" dep $'&& steps.gate.outputs.result == \'green\' }}\n        env:\n          GH_TOKEN: ${{ secrets.GITHUB_TOKEN }}\n          REPO: ${{ github.repository }}\n          BRANCH' $'}}\n        env:\n          GH_TOKEN: ${{ secrets.GITHUB_TOKEN }}\n          REPO: ${{ github.repository }}\n          BRANCH' gate_static_check
gmutate "an empty gated head tolerated" dep 'verdict=refused; why="the gate recorded no head"' 'verdict=ok; why="the gate recorded no head"' pusher_exec_check
gmutate "an empty gated head tolerated" cad 'verdict=refused; why="the gate or the PR step recorded no head"' 'verdict=ok; why="the gate or the PR step recorded no head"' pusher_exec_check
gmutate "the cadence pusher step allows Dependabot" cad 'ALLOWED_PUSHERS: ${{ steps.app_token.outputs.app-slug }}[bot]' $'ALLOWED_PUSHERS: |\n            dependabot[bot]\n            ${{ steps.app_token.outputs.app-slug }}[bot]' gate_static_check

gmutate "concurrency does not cancel" dep '      cancel-in-progress: true' '      cancel-in-progress: false' gate_static_check
gmutate "concurrency not keyed on the PR" dep 'group: dependabot-auto-merge-${{ github.event.pull_request.number }}' 'group: dependabot-auto-merge' gate_static_check
gmutate "concurrency moved to the workflow" dep $'    concurrency:\n      group:' $'concurrency:\n      group:' gate_static_check
gmutate "the gate step loses its id" dep $'        id: gate\n' '' gate_static_check
# The mint moved ahead of the gate: cut the mint step and re-insert it before
# the gate's leading comment.
m="$WORK/gmutant.yml"
perl -0777 -pe 'if (s/(      - name: Mint GitHub App token\n.*?private-key[^\n]*\n\n)//s) { $mint = $1; s/(      # Wait for EVERY check)/$mint$1/ }' "$TEMPLATE" > "$m"
if cmp -s "$m" "$TEMPLATE"; then
    bad "mutation (dep: App token minted before the gate) changed nothing, so it proves nothing"
elif gate_static_check "$m" dep >/dev/null; then
    bad "mutation (dep: App token minted before the gate) PASSED the check"
else
    ok "mutation (dep: App token minted before the gate) fails the check"
fi

# Self-check of the baseline guard (#696 f9). (1) A check that fails on the
# unmodified template makes baseline_ok report `bad` and return 1, so its
# mutants are never scored; `bad` is stubbed in a subshell so this proof does not
# fail the suite. (2) A null mutant (a comment-word edit in the gate) passes
# gate_exec_check at the mutant deadline on both templates: were the baseline
# not honest at that deadline, this would read as "caught".
if [ -z "${GATE_SKIP_MUTANTS:-}" ]; then
    always_fails() { return 1; }
    out="$( bad() { echo BADCALLED; }; baseline_ok dep always_fails; echo "rc=$?" )"
    if [[ "$out" == *BADCALLED* && "$out" == *rc=1 ]]; then ok "baseline guard: a failing baseline is reported and its mutants are skipped"
    else bad "baseline guard did not fire on a failing baseline: $out"; fi
    for w in dep cad; do
        src="$TEMPLATE"; [ "$w" = cad ] && src="$CADENCE"
        m="$WORK/nullmutant.yml"
        FROM='path-filtered workflow' TO='path-filtered pipeline' perl -0777 -pe 's/\Q$ENV{FROM}\E/$ENV{TO}/' "$src" > "$m"
        if cmp -s "$m" "$src"; then bad "null mutant ($w) changed nothing (comment reworded?)"
        elif run_check gate_exec_check "$m" "$w"; then ok "null mutant ($w: comment-word edit) passes the check at the mutant deadline"
        else bad "null mutant ($w) FAILED gate_exec_check at the mutant deadline: the baseline is not honest, so every mutant would read as caught"; fi
    done
fi

# =============================================================================
# Event-driven auto-merge template (#790): dependabot-auto-merge-event.template.yml
# =============================================================================
EVENT_META_STEP="Resolve PR and classify Dependabot metadata"
EVENT_GATE_STEP="Evaluate every check on the PR head"

event_static_check() {
    local f="$1" rc=0 job runs tout merges holds line t mint_ln gate_ln pusher_ln mint_if cred_step
    local NONCOMMENT
    NONCOMMENT="$(grep -vE '^[[:space:]]*#' "$f")"

    job="$(grep -E '^    if:' "$f")"
    if [[ "$job" != *"github.event.workflow_run.event == 'pull_request'"* ]] \
        || [[ "$job" != *"github.event.workflow_run.head_repository.full_name == github.repository"* ]] \
        || [[ "$job" != *"&&"* ]]; then
        echo "job if: must reject non-PR events and forks: ${job:-<none>}"; rc=1
    fi

    runs="$(grep -E '^    runs-on:' "$f")"
    if [ "$runs" != "    runs-on: ubuntu-latest" ]; then
        echo "the job must hard-code runs-on: ubuntu-latest: ${runs:-<none>}"; rc=1
    fi

    tout="$(grep -E '^    timeout-minutes:' "$f")"
    if [ "$tout" != "    timeout-minutes: 10" ]; then
        echo "the job must fix timeout-minutes: 10: ${tout:-<none>}"; rc=1
    fi

    if grep -qF 'actions/checkout' <<<"$NONCOMMENT"; then
        echo "the event template must never check out PR code"; rc=1
    fi

    grep -qE '^    concurrency:$' "$f" || { echo "no job-level concurrency"; rc=1; }
    grep -qF '      group: dependabot-auto-merge-event-${{ github.event.workflow_run.head_branch }}' "$f" \
        || { echo "concurrency group is not keyed on workflow_run.head_branch"; rc=1; }
    grep -qE '^      cancel-in-progress: false$' "$f" \
        || { echo "event-driven concurrency must set cancel-in-progress: false"; rc=1; }
    grep -qE '^concurrency:' "$f" && { echo "concurrency must live at job level, not workflow level"; rc=1; }

    for t in 'contents: read' 'pull-requests: read' 'checks: read' 'statuses: read'; do
        grep -qF -- "$t" <<<"$NONCOMMENT" || { echo "missing '$t' permission"; rc=1; }
    done
    if grep -qE '^[[:space:]]*[a-z-]+:[[:space:]]*write' <<<"$NONCOMMENT"; then
        echo "permissions block grants write to the built-in token"; rc=1
    fi

    cred_step="$(step_text "$f" "Require the app credentials")"
    grep -qF 'Actions store' <<<"$cred_step" || { echo "credential check does not name the Actions store"; rc=1; }
    grep -qF 'Missing Actions secret(s):' <<<"$cred_step" || { echo "credential check does not emit Missing Actions secret(s) error"; rc=1; }

    gate_ln="$(grep -nF "      - name: $EVENT_GATE_STEP" "$f" | head -1 | cut -d: -f1)"
    mint_ln="$(grep -nE 'actions/create-github-app-token@' "$f" | head -1 | cut -d: -f1)"
    pusher_ln="$(grep -nF "      - name: $PUSHER_STEP" "$f" | head -1 | cut -d: -f1)"
    if [ -z "$gate_ln" ] || [ -z "$mint_ln" ] || [ -z "$pusher_ln" ] || ! [ "$gate_ln" -lt "$mint_ln" ] || ! [ "$mint_ln" -lt "$pusher_ln" ]; then
        echo "step ordering must be gate -> mint -> pusher"; rc=1
    fi

    mint_if="$(step_text "$f" "Mint GitHub App token" | grep -E '^        if:')"
    local want_mint_if="        if: \${{ steps.meta.outputs.found == 'true' && ((steps.meta.outputs.update-type != 'version-update:semver-minor' && steps.meta.outputs.update-type != 'version-update:semver-patch') || steps.gate.outputs.result == 'green' || steps.gate.outputs.result == 'red') }}"
    if [ "$mint_if" != "$want_mint_if" ]; then
        echo "Mint GitHub App token if: must require found == true and exclude pending: $mint_if"; rc=1
    fi

    local gtxt ptxt
    gtxt="$(step_text "$f" "$EVENT_GATE_STEP")"
    grep -qE '^        id: gate$' <<<"$gtxt" || { echo "gate step lacks id: gate"; rc=1; }
    grep -qE '^          GH_TOKEN: \$\{\{ (secrets\.GITHUB_TOKEN|github\.token) \}\}$' <<<"$gtxt" \
        || { echo "gate step does not read with built-in token"; rc=1; }
    if grep -q 'app_token' <<<"$gtxt"; then echo "gate step reads App token"; rc=1; fi

    ptxt="$(step_text "$f" "$PUSHER_STEP")"
    grep -qE '^        id: pusher$' <<<"$ptxt" || { echo "pusher step lacks id: pusher"; rc=1; }
    grep -qF '0000000000000000000000000000000000000000' <<<"$ptxt" || { echo "pusher step does not walk back to zeros"; rc=1; }
    if grep -q 'TRUSTED_SHA' <<<"$ptxt"; then echo "event pusher step must not trust a pre-vetted TRUSTED_SHA"; rc=1; fi
    grep -qF 'dependabot[bot]' <<<"$(sed -n '/ALLOWED_PUSHERS/,/run:/p' <<<"$ptxt")" || { echo "pusher step missing dependabot[bot]"; rc=1; }
    grep -qF 'app-slug' <<<"$ptxt" || { echo "pusher step missing app-slug"; rc=1; }

    local steps_with
    steps_with="$(awk '/^      - name:/ { name = $0 } /^[[:space:]]*#/ { next } /^[[:space:]]*gh pr merge/ { print name }' "$f" | sort -u)"
    if [ "$(grep -vcF -e "      - name: Enqueue minor/patch" -e "      - name: Auto-merge minor/patch once checks pass" <<<"$steps_with")" != 0 ]; then
        echo "gh pr merge executed outside the two arm steps: $steps_with"; rc=1
    fi
    for t in "Enqueue minor/patch" "Auto-merge minor/patch once checks pass"; do
        line="$(step_text "$f" "$t" | grep -E '^        if:')"
        if [[ "$line" != *"steps.meta.outputs.found == 'true'"* ]] \
            || [[ "$line" != *"$MINOR"* || "$line" != *"$PATCH"* || "$line" == *"!="* ]] \
            || [[ "$line" != *"steps.gate.outputs.result == 'green'"* ]] \
            || [[ "$line" != *"steps.pusher.outputs.result == 'ok'"* ]]; then
            echo "merge step '$t' if: must require found, explicit minor/patch (== only), gate green, pusher ok: $line"; rc=1
        fi
    done

    holds="$(step_ifs "$f" 'held for a human')"
    [ -n "$holds" ] || { echo "no hold step found"; rc=1; }
    while IFS= read -r line; do
        [ -z "$line" ] && continue
        if [[ "$line" != *"steps.meta.outputs.found == 'true'"* ]] \
            || [[ "$line" != *"$NOT_MINOR"* || "$line" != *"$NOT_PATCH"* || "$line" == *"=="* && "${line//steps.meta.outputs.found == \'true\'/}" == *"=="* ]]; then
            echo "hold step if: must require found and != minor && != patch: $line"; rc=1
        fi
    done <<<"$holds"

    local cif
    cif="$(step_text "$f" "$COMMENT_STEP" | grep -E '^        if:')"
    if [[ "$cif" != *"steps.meta.outputs.found == 'true'"* ]] \
        || [[ "$cif" != *"steps.gate.outputs.result == 'red'"* ]] \
        || [[ "$cif" != *"steps.pusher.outputs.result == 'refused'"* ]]; then
        echo "comment step if: must run only on found and red|refused: $cif"; rc=1
    fi

    method_check "$f" || rc=1
    return "$rc"
}

mk_pr_json() { # <dir> <number> <login> <draft true|false> <head_sha> <head_ref> <head_repo>
    jq -n --argjson n "$2" --arg login "$3" --argjson draft "$4" --arg sha "$5" --arg ref "$6" --arg repo "$7" \
        '[{number: $n, state: "open", draft: $draft, html_url: ("https://github.com/o/r/pull/" + ($n | tostring)),
           user: {login: $login}, head: {sha: $sha, ref: $ref, repo: {full_name: $repo}}}]' > "$1/pulls.json"
}

mk_prcommits() { # <dir> <author_login> <msg>...
    local d="$1" author="$2"; shift 2
    printf '%s\0' "$@" | jq -R -s -c --arg a "$author" \
        '[split("\u0000")[] | select(length > 0) | {sha: "abc1234", author: (if $a == "" then null else {login: $a} end), commit: {message: .}}]' > "$d/prcommits.json"
}

event_meta_exec_check() {
    local f="$1" rc=0 d s="$WORK/event-meta-run.sh" found ut
    step_run "$f" "$EVENT_META_STEP" > "$s"
    if [ ! -s "$s" ]; then echo "could not slice event meta step"; return 1; fi

    run_emeta() {
        local d="$1"
        run_step "$s" "$d" OWNER=o HEAD_BRANCH=dependabot/npm/x RUN_HEAD_SHA=abc1234def5678
    }
    meta_expect() {
        local label="$1" d="$2" want_found="$3" want_ut="${4-}"
        if ! run_emeta "$d"; then
            echo "meta ($label): exited non-zero: $(tail -n2 "$d/stdout" | tr '\n' ' ')"; rc=1; return
        fi
        found="$(sed -n 's/^found=//p' "$d/out")"
        [ "$found" = "$want_found" ] || { echo "meta ($label): found='$found', wanted '$want_found'"; rc=1; return; }
        if [ "$want_found" = true ]; then
            ut="$(sed -n 's/^update-type=//p' "$d/out")"
            [ "$ut" = "$want_ut" ] || { echo "meta ($label): update-type='$ut', wanted '$want_ut'"; rc=1; }
        fi
    }

    # 1. patch, minor, major
    d="$(scen em1)"; mk_pr_json "$d" 7 "dependabot[bot]" false "abc1234def5678" "dependabot/npm/x" "o/r"
    mk_prcommits "$d" "dependabot[bot]" $'Bumps foo\n\n---\nupdated-dependencies:\n- dependency-name: foo\n  update-type: version-update:semver-patch\n...'
    meta_expect "patch" "$d" true "version-update:semver-patch"

    d="$(scen em2)"; mk_pr_json "$d" 7 "dependabot[bot]" false "abc1234def5678" "dependabot/npm/x" "o/r"
    mk_prcommits "$d" "dependabot[bot]" $'Bumps foo\n\n---\nupdated-dependencies:\n- dependency-name: foo\n  update-type: version-update:semver-minor\n...'
    meta_expect "minor" "$d" true "version-update:semver-minor"

    d="$(scen em3)"; mk_pr_json "$d" 7 "dependabot[bot]" false "abc1234def5678" "dependabot/npm/x" "o/r"
    mk_prcommits "$d" "dependabot[bot]" $'Bumps foo\n\n---\nupdated-dependencies:\n- dependency-name: foo\n  update-type: version-update:semver-major\n...'
    meta_expect "major" "$d" true "version-update:semver-major"

    # 2. grouped mixed: patch+minor -> minor; minor+major -> major
    d="$(scen em4)"; mk_pr_json "$d" 7 "dependabot[bot]" false "abc1234def5678" "dependabot/npm/x" "o/r"
    mk_prcommits "$d" "dependabot[bot]" $'Group\n\n---\nupdated-dependencies:\n- dependency-name: a\n  update-type: version-update:semver-patch\n- dependency-name: b\n  update-type: version-update:semver-minor\n...'
    meta_expect "grouped patch+minor" "$d" true "version-update:semver-minor"

    d="$(scen em5)"; mk_pr_json "$d" 7 "dependabot[bot]" false "abc1234def5678" "dependabot/npm/x" "o/r"
    mk_prcommits "$d" "dependabot[bot]" $'Group\n\n---\nupdated-dependencies:\n- dependency-name: a\n  update-type: version-update:semver-minor\n- dependency-name: b\n  update-type: version-update:semver-major\n...'
    meta_expect "grouped minor+major" "$d" true "version-update:semver-major"

    # 3. missing metadata block, empty value, unrecognized value, partial item missing -> unknown
    d="$(scen em6)"; mk_pr_json "$d" 7 "dependabot[bot]" false "abc1234def5678" "dependabot/npm/x" "o/r"
    mk_prcommits "$d" "dependabot[bot]" "Bumps foo without metadata block"
    meta_expect "missing block" "$d" true "unknown"

    d="$(scen em7)"; mk_pr_json "$d" 7 "dependabot[bot]" false "abc1234def5678" "dependabot/npm/x" "o/r"
    mk_prcommits "$d" "dependabot[bot]" $'Bumps foo\n\n---\nupdated-dependencies:\n- dependency-name: foo\n  update-type:\n...'
    meta_expect "empty update-type" "$d" true "unknown"

    d="$(scen em8)"; mk_pr_json "$d" 7 "dependabot[bot]" false "abc1234def5678" "dependabot/npm/x" "o/r"
    mk_prcommits "$d" "dependabot[bot]" $'Bumps foo\n\n---\nupdated-dependencies:\n- dependency-name: foo\n  update-type: version-update:other\n...'
    meta_expect "unrecognized update-type" "$d" true "unknown"

    d="$(scen em9)"; mk_pr_json "$d" 7 "dependabot[bot]" false "abc1234def5678" "dependabot/npm/x" "o/r"
    mk_prcommits "$d" "dependabot[bot]" $'Group\n\n---\nupdated-dependencies:\n- dependency-name: a\n  update-type: version-update:semver-patch\n- dependency-name: b\n  dependency-type: direct:production\n...'
    meta_expect "grouped partial missing" "$d" true "unknown"

    d="$(scen em9b)"; mk_pr_json "$d" 7 "dependabot[bot]" false "abc1234def5678" "dependabot/npm/x" "o/r"
    printf '[]\n' > "$d/prcommits.json"
    meta_expect "empty commits list" "$d" true "unknown"

    # 4. prose before --- mentioning semver-patch cannot override real semver-major trailer
    d="$(scen em10)"; mk_pr_json "$d" 7 "dependabot[bot]" false "abc1234def5678" "dependabot/npm/x" "o/r"
    mk_prcommits "$d" "dependabot[bot]" $'Release notes:\nupdate-type: version-update:semver-patch\n\n---\nupdated-dependencies:\n- dependency-name: foo\n  update-type: version-update:semver-major\n...'
    meta_expect "prose decoy" "$d" true "version-update:semver-major"

    # 5. repair commit alongside Dependabot commit still classifies Dependabot commit
    d="$(scen em11)"; mk_pr_json "$d" 7 "dependabot[bot]" false "abc1234def5678" "dependabot/npm/x" "o/r"
    jq -n '[
        {sha: "111", author: {login: "dependabot[bot]"}, commit: {message: "Bump\n\n---\nupdated-dependencies:\n- dependency-name: foo\n  update-type: version-update:semver-minor\n..."}},
        {sha: "222", author: {login: "the-app[bot]"}, commit: {message: "chore: lockfile sync"}}
    ]' > "$d/prcommits.json"
    meta_expect "repair commit beside dependabot" "$d" true "version-update:semver-minor"

    # 6. forged updated-dependencies block from non-dependabot commit author yields unknown
    d="$(scen em12)"; mk_pr_json "$d" 7 "dependabot[bot]" false "abc1234def5678" "dependabot/npm/x" "o/r"
    mk_prcommits "$d" "mallory" $'Fake\n\n---\nupdated-dependencies:\n- dependency-name: foo\n  update-type: version-update:semver-patch\n...'
    meta_expect "forged non-dependabot commit" "$d" true "unknown"

    # 7. non-dependabot PR, draft PR, stale head SHA, fork PR, 0 PRs, >1 PRs -> found=false
    d="$(scen em13)"; mk_pr_json "$d" 7 "alice" false "abc1234def5678" "dependabot/npm/x" "o/r"
    meta_expect "non-dependabot PR" "$d" false

    d="$(scen em14)"; mk_pr_json "$d" 7 "dependabot[bot]" true "abc1234def5678" "dependabot/npm/x" "o/r"
    meta_expect "draft PR" "$d" false

    d="$(scen em15)"; mk_pr_json "$d" 7 "dependabot[bot]" false "other999" "dependabot/npm/x" "o/r"
    meta_expect "stale head SHA" "$d" false

    d="$(scen em16)"; mk_pr_json "$d" 7 "dependabot[bot]" false "abc1234def5678" "dependabot/npm/x" "fork/r"
    meta_expect "fork PR" "$d" false

    d="$(scen em17)"; printf '[]\n' > "$d/pulls.json"
    meta_expect "no open PR" "$d" false

    d="$(scen em18)"
    jq -n '[{number: 7, state: "open", draft: false, html_url: "https://github.com/o/r/pull/7", user: {login: "dependabot[bot]"}, head: {sha: "abc1234def5678", ref: "dependabot/npm/x", repo: {full_name: "o/r"}}},
            {number: 8, state: "open", draft: false, html_url: "https://github.com/o/r/pull/8", user: {login: "dependabot[bot]"}, head: {sha: "abc1234def5678", ref: "dependabot/npm/x", repo: {full_name: "o/r"}}}]' > "$d/pulls.json"
    meta_expect "multiple matching PRs" "$d" false

    # 8. API errors fail closed (exit non-zero)
    d="$(scen em19)"; : > "$d/pulls.fail"
    if run_emeta "$d"; then echo "meta (pulls API error): exited 0, must fail closed"; rc=1; fi

    d="$(scen em20)"; mk_pr_json "$d" 7 "dependabot[bot]" false "abc1234def5678" "dependabot/npm/x" "o/r"
    : > "$d/prcommits.fail"
    if run_emeta "$d"; then echo "meta (commits API error): exited 0, must fail closed"; rc=1; fi

    return "$rc"
}

event_gate_exec_check() {
    local f="$1" rc=0 d s="$WORK/event-gate-run.sh"
    step_run "$f" "$EVENT_GATE_STEP" > "$s"
    if [ ! -s "$s" ]; then echo "could not slice event gate step"; return 1; fi

    eg_case() {
        local label="$1" d="$2" want="$3" polls="${4-}"
        if [ "$#" -ge 4 ]; then shift 4; else shift 3; fi
        if ! run_step "$s" "$d" EXPECTED_HEAD=abc1234def5678 "$@"; then
            echo "event gate ($label): exited non-zero: $(tail -n2 "$d/stdout" | tr '\n' ' ')"; rc=1; return
        fi
        [ "$(g_result "$d")" = "$want" ] || { echo "event gate ($label): result '$(g_result "$d")', wanted '$want'"; rc=1; return; }
        if [ -n "$polls" ] && [ "$(cat "$d/polls" 2>/dev/null)" != "$polls" ]; then
            echo "event gate ($label): $(cat "$d/polls" 2>/dev/null) reads, wanted $polls"; rc=1; return
        fi
        if [ "$want" = red ]; then
            [ -s "$d/tmp/all-checks-gate.md" ] || { echo "event gate ($label): red without comment body"; rc=1; }
        else
            [ ! -e "$d/tmp/all-checks-gate.md" ] || { echo "event gate ($label): $want wrote a comment body"; rc=1; }
        fi
    }

    # 1. All green (success, skipped, neutral + status success) -> green after 2 reads
    d="$(scen eg1)"
    printf 'lint\tcompleted\tsuccess\nopt\tcompleted\tskipped\ninfo\tcompleted\tneutral\n' > "$d/runs.tsv"
    printf 'ci/legacy\tsuccess\n' > "$d/stats.tsv"
    eg_case "green after settle" "$d" green 2
    [ "$(sed -n 's/^sha=//p' "$d/out")" = abc1234def5678 ] || { echo "event gate (green): wrong sha"; rc=1; }

    # 2. Pending exits cleanly without commenting (1 read, no settle wait)
    d="$(scen eg2)"
    printf 'lint\tcompleted\tsuccess\ne2e\tin_progress\t\n' > "$d/runs.tsv"
    eg_case "pending exits pending" "$d" pending 1

    # 3. Red WITH a pending check (e.g. lockfile sync running) -> exits pending without commenting
    d="$(scen eg3)"
    printf 'lint\tcompleted\tfailure\nlockfile-sync\tin_progress\t\n' > "$d/runs.tsv"
    eg_case "red with pending exits pending" "$d" pending 1

    # 4. Red with NO pending check -> red, writes comment body once per head SHA
    d="$(scen eg4)"
    printf 'lint\tcompleted\tsuccess\ne2e\tcompleted\tfailure\n' > "$d/runs.tsv"
    eg_case "red with no pending" "$d" red 1
    g_body "event gate red" "$d" '<!-- all-checks-gate sha=abc1234def5678 -->' 'e2e' '(failure)' 'gh pr merge --auto --match-head-commit abc1234def5678 7' 'every check on' || rc=1

    # 5. Zero checks reported -> pending (NEVER green!)
    d="$(scen eg5)"
    eg_case "zero checks refused as pending" "$d" pending 1

    # 6. Head moves during settle -> pending
    d="$(scen eg6)"
    printf 'lint\tcompleted\tsuccess\n' > "$d/runs.tsv"
    printf 'abc1234def5678\n' > "$d/head.1"
    printf 'fff99990001111\n' > "$d/head.2"
    eg_case "head move during settle" "$d" pending 2

    # 7. New check starts during settle (pending or new passing check) -> pending
    d="$(scen eg7)"
    printf 'lint\tcompleted\tsuccess\n' > "$d/runs.1.tsv"
    printf 'lint\tcompleted\tsuccess\nlate\tin_progress\t\n' > "$d/runs.2.tsv"
    eg_case "new pending check during settle" "$d" pending 2

    d="$(scen eg7b)"
    printf 'lint\tcompleted\tsuccess\n' > "$d/runs.1.tsv"
    printf 'lint\tcompleted\tsuccess\nlate\tcompleted\tsuccess\n' > "$d/runs.2.tsv"
    eg_case "new passing check during settle" "$d" pending 2

    # 8. Own job ignored
    d="$(scen eg8)"
    printf 'lint\tcompleted\tsuccess\nauto-merge\tin_progress\t\n' > "$d/runs.tsv"
    eg_case "own job ignored" "$d" green 2 GATE_IGNORE=auto-merge

    # 9. API error fails closed (exit non-zero, no output)
    d="$(scen eg9)"; : > "$d/runs.fail"
    if run_step "$s" "$d" EXPECTED_HEAD=abc1234def5678; then
        echo "event gate (runs API error): exited 0, must fail closed"; rc=1
    elif grep -q 'result=green' "$d/out" 2>/dev/null; then
        echo "event gate (runs API error): emitted green"; rc=1
    fi

    d="$(scen eg10)"
    printf 'lint\tcompleted\tsuccess\n' > "$d/runs.tsv"
    if run_step "$s" "$d" EXPECTED_HEAD=abc1234def5678 FAKE_FAIL_POLLS=1; then
        echo "event gate (PR head API error): exited 0, must fail closed"; rc=1
    fi

    # Confirm read API failure fails closed too
    d="$(scen eg11)"
    printf 'lint\tcompleted\tsuccess\n' > "$d/runs.tsv"
    printf '#!/usr/bin/env bash\nif [ -f "$FAKE_DIR/polls" ] && [ "$(cat "$FAKE_DIR/polls")" -ge 1 ] && [[ "$*" == *"check-runs"* ]]; then exit 1; fi\nexec "%s/gh" "$@"\n' "$FBIN" > "$d/gh-wrap"
    mkdir -p "$d/bin"; cp "$d/gh-wrap" "$d/bin/gh"; chmod +x "$d/bin/gh"
    if run_step "$s" "$d" PATH="$d/bin:$FBIN:$PATH" EXPECTED_HEAD=abc1234def5678; then
        echo "event gate (confirm read API error): exited 0, must fail closed"; rc=1
    fi

    return "$rc"
}

event_pusher_exec_check() {
    local f="$1" rc=0 d s="$WORK/event-pusher-run.sh" allowed zeros
    zeros=0000000000000000000000000000000000000000
    step_run "$f" "$PUSHER_STEP" > "$s"
    if [ ! -s "$s" ]; then echo "could not slice event pusher step"; return 1; fi
    allowed=$'dependabot[bot]\nthe-app[bot]'

    ep_case() {
        local label="$1" d="$2" gate="$3" want="$4" got
        if ! run_step "$s" "$d" BRANCH=dependabot/npm/x GATE_SHA="$gate" ALLOWED_PUSHERS="$allowed"; then
            echo "event pusher ($label): exited non-zero: $(tail -n2 "$d/stdout" | tr '\n' ' ')"; rc=1; return
        fi
        got="$(sed -n 's/^result=//p' "$d/out")"
        [ "$got" = "$want" ] || { echo "event pusher ($label): result='$got', wanted '$want'"; rc=1; return; }
        if [ "$want" = refused ]; then
            local b="$d/tmp/all-checks-gate.md"
            [ -s "$b" ] && [ "$(head -n1 "$b")" = "<!-- all-checks-gate sha=$gate refused -->" ] \
                || { echo "event pusher ($label): missing or bad refused marker"; rc=1; }
        else
            [ ! -e "$d/tmp/all-checks-gate.md" ] || { echo "event pusher ($label): ok wrote a comment"; rc=1; }
        fi
    }

    # 1. Dependabot branch creation (must STILL query activity API!)
    d="$(scen ep1)"; mk_activity "$d" "aaa1111 $zeros dependabot[bot] branch_creation"
    ep_case "Dependabot branch creation" "$d" aaa1111 ok
    grep -q 'activity' "$d/gh.log" || { echo "event pusher: skipped activity API on initial head"; rc=1; }

    # 2. App repair push on top of Dependabot creation
    d="$(scen ep2)"; mk_activity "$d" "bbb2222 aaa1111 the-app[bot] push" "aaa1111 $zeros dependabot[bot] branch_creation"
    ep_case "App repair on Dependabot creation" "$d" bbb2222 ok

    # 3. Human push at branch creation (no TRUSTED_SHA excuse) -> refused
    d="$(scen ep3)"; mk_activity "$d" "aaa1111 $zeros mallory branch_creation"
    ep_case "human branch creation" "$d" aaa1111 refused

    # 4. Human push buried under App repair -> refused (decoy commit_author is the-app[bot])
    d="$(scen ep4)"; mk_activity "$d" "ccc3333 bbb2222 the-app[bot] push" "bbb2222 aaa1111 mallory push" "aaa1111 $zeros dependabot[bot] branch_creation"
    ep_case "human push under App push" "$d" ccc3333 refused

    # 5. Null actor -> refused
    d="$(scen ep5)"; mk_activity "$d" "aaa1111 $zeros null branch_creation"
    ep_case "null actor" "$d" aaa1111 refused

    # 6. >50 hops -> refused
    d="$(scen ep6)"
    local hops_args=() i prev="$zeros" cur
    for i in $(seq 1 51); do
        cur="sha$(printf '%04d' "$i")"
        hops_args+=("$cur $prev the-app[bot] push")
        prev="$cur"
    done
    mk_activity "$d" "${hops_args[@]}"
    ep_case ">50 hops" "$d" "$prev" refused

    # 7. Missing activity entry / gap -> refused
    d="$(scen ep7)"; mk_activity "$d" "bbb2222 aaa1111 the-app[bot] push"
    ep_case "gap before zeros" "$d" bbb2222 refused

    # 8. Unreadable activity API -> refused
    d="$(scen ep8)"; : > "$d/activity.fail"
    ep_case "unreadable activity" "$d" aaa1111 refused

    # 9. Empty GATE_SHA -> refused
    d="$(scen ep9)"
    ep_case "empty GATE_SHA" "$d" "" refused

    return "$rc"
}

event_direct_method_exec_check() {
    local f="$1" rc=0 d s="$WORK/event-direct-run.sh" url=https://github.com/o/r/pull/7
    step_run "$f" "Auto-merge minor/patch once checks pass" > "$s"
    if [ ! -s "$s" ]; then echo "could not slice direct-merge step"; return 1; fi

    d="$(scen edm1)"; printf 'abc1234\n' > "$d/prhead"; printf 'false true false\n' > "$d/repoview"
    if ! run_step "$s" "$d" PR_URL="$url" GATE_SHA=abc1234; then echo "direct method (merge): failed"; rc=1
    elif ! grep -qxF "pr merge --auto --merge --delete-branch --match-head-commit abc1234 $url" "$d/gh.log"; then echo "direct method (merge): wrong args"; rc=1; fi

    d="$(scen edm2)"; printf 'abc1234\n' > "$d/prhead"; printf 'false false true\n' > "$d/repoview"
    if ! run_step "$s" "$d" PR_URL="$url" GATE_SHA=abc1234; then echo "direct method (rebase): failed"; rc=1
    elif ! grep -qxF "pr merge --auto --rebase --delete-branch --match-head-commit abc1234 $url" "$d/gh.log"; then echo "direct method (rebase): wrong args"; rc=1; fi

    d="$(scen edm3)"; printf 'abc1234\n' > "$d/prhead"; printf 'false false false\n' > "$d/repoview"
    if run_step "$s" "$d" PR_URL="$url" GATE_SHA=abc1234; then echo "direct method (none allowed): must fail closed"; rc=1
    elif grep -q '^pr merge' "$d/gh.log"; then echo "direct method (none allowed): ran pr merge"; rc=1; fi

    d="$(scen edm4)"; printf 'abc1234\n' > "$d/prhead"; : > "$d/repoview.fail"
    if run_step "$s" "$d" PR_URL="$url" GATE_SHA=abc1234; then echo "direct method (unreadable): must fail closed"; rc=1
    elif grep -q '^pr merge' "$d/gh.log"; then echo "direct method (unreadable): ran pr merge"; rc=1; fi

    return "$rc"
}

echo "event-driven auto-merge (#790):"
for fn in event_static_check event_meta_exec_check event_gate_exec_check event_pusher_exec_check arm_exec_check event_direct_method_exec_check comment_exec_check hold_exec_check; do
    if out="$($fn "$EVENT_TEMPLATE")"; then ok "event: $fn"
    else while IFS= read -r l; do bad "event: $l"; done <<<"$out"; fi
done
if out="$(arm_wording_check "$EVENT_TEMPLATE" dep)"; then ok "event: arm_wording_check"
else while IFS= read -r l; do bad "event: $l"; done <<<"$out"; fi

emutate() {
    [ -z "${GATE_SKIP_MUTANTS:-}" ] || return 0
    local name="$1" from="$2" to="$3" fn="$4" m="$WORK/emutant.yml"
    FROM="$from" TO="$to" perl -0777 -pe 's/\Q$ENV{FROM}\E/$ENV{TO}/' "$EVENT_TEMPLATE" > "$m"
    if cmp -s "$m" "$EVENT_TEMPLATE"; then
        bad "event mutation ($name) changed nothing, so it proves nothing"; return
    fi
    if "$fn" "$m" >/dev/null 2>&1; then
        bad "event mutation ($name) PASSED the check — the gate cannot catch it"
    else
        ok "event mutation ($name) fails the check"
    fi
}

emutate "fork check dropped" " && github.event.workflow_run.head_repository.full_name == github.repository" "" event_static_check
emutate "non-PR check dropped" "github.event.workflow_run.event == 'pull_request' && " "" event_static_check
emutate "runner fact restored" "runs-on: ubuntu-latest" "runs-on: {{RUNNER}}" event_static_check
emutate "timeout changed from 10" "    timeout-minutes: 10" "    timeout-minutes: 60" event_static_check
emutate "concurrency cancels in-progress" "cancel-in-progress: false" "cancel-in-progress: true" event_static_check
emutate "app_token mints on pending" $'        id: app_token\n        if: ${{ steps.meta.outputs.found == \'true\' && ((steps.meta.outputs.update-type != \'version-update:semver-minor\' && steps.meta.outputs.update-type != \'version-update:semver-patch\') || steps.gate.outputs.result == \'green\' || steps.gate.outputs.result == \'red\') }}' $'        id: app_token\n        if: ${{ steps.meta.outputs.found == \'true\' }}' event_static_check
emutate "direct merge hardcoded --squash" 'gh pr merge --auto "$method" --delete-branch' 'gh pr merge --auto --squash --delete-branch' event_static_check
emutate "merge-queue gains --squash" '          gh pr merge --auto --match-head-commit' '          gh pr merge --auto --squash --match-head-commit' event_static_check

emutate "non-dependabot PR accepted" 'and .user.login == "dependabot[bot]" ' '' event_meta_exec_check
emutate "draft PR accepted" 'and (.draft | not) ' '' event_meta_exec_check
emutate "stale head SHA accepted" 'and .head.sha == $sha ' '' event_meta_exec_check
emutate "unknown update-type treated as patch" $'          if not saw_block or not items:\n              print("unknown")' $'          if not saw_block or not items:\n              print("version-update:semver-patch")' event_meta_exec_check
emutate "rank takes lower severity instead of highest" 'if rank[val] > best:' 'if best == 0 or rank[val] < best:' event_meta_exec_check
emutate "pulls API failure tolerated" '|| { echo "::error::Could not query open pull requests' '|| prs_raw="[]"; true || { echo "::error::Could not query open pull requests' event_meta_exec_check

emutate "zero checks treated as green" 'if [ -z "$rows" ]; then
            echo "No checks reported' 'if false; then
            echo "No checks reported' event_gate_exec_check
emutate "red with pending returns red" 'if [ -n "$pending" ]; then' 'if false; then' event_gate_exec_check
emutate "confirm read skips head move check" 'if [ "$head_sha" != "$first_sha" ] || [ -n "$pending2" ] || [ -z "$rows" ]; then' 'if false; then' event_gate_exec_check
emutate "confirm read skips check-set diff" 'elif [ "$sig2" != "$sig1" ]; then' 'elif false; then' event_gate_exec_check
emutate "gate API failure tolerated" 'if ! snapshot; then
            echo "::error::Could not read' 'if false; then
            echo "::error::Could not read' event_gate_exec_check
emutate "skipped no longer passing" '$3 == "success" || $3 == "skipped" || $3 == "neutral"' '$3 == "success" || $3 == "neutral"' event_gate_exec_check

emutate ">50 hops accepted" 'if [ "$hops" -gt 50 ]; then verdict=refused;' 'if false; then verdict=refused;' event_pusher_exec_check
emutate "commit author taken as pusher" '(.actor.login // "-")' '(.commit_author // "-")' event_pusher_exec_check
emutate "missing activity entry tolerated" 'if [ -z "$row" ]; then verdict=refused;' 'if [ -z "$row" ]; then verdict=ok;' event_pusher_exec_check
emutate "unreadable activity tolerated" 'verdict=refused; why="the branch'"'"'s push activity could not be read' 'verdict=ok; why="the branch'"'"'s push activity could not be read' event_pusher_exec_check
emutate "outside allowlist accepted" 'if ! grep -qxF -- "$actor" <<<"$ALLOWED_PUSHERS"; then' 'if false; then' event_pusher_exec_check
emutate "stops after first push" 'cur="$before"' 'break' event_pusher_exec_check

exit "$fail"
