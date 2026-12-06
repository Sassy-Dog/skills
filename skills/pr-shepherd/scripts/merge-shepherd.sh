#!/usr/bin/env bash
# merge-shepherd.sh — stateless, idempotent single-writer merge step for ONE PR.
#
# Why this exists: the bundled pollers (poll-prs.sh, poll-queue.sh) are
# read-only WATCHERS — all writes stay with the coordinating session. But the
# write step is where long-lived sessions die: on a memory-pressured host,
# macOS memorystatus/jetsam reaps idle long-lived loops at aperiodic intervals,
# and a babysitting session dies mid-merge needing manual re-launch. This
# script inverts that: every run is a SHORT, STATELESS "advance one step"
# against live GitHub state, so a kill mid-run costs nothing — just run it
# again. Under a merge queue, the enqueue keeps the merge itself server-side
# and kill-proof; this adds resilient enqueue + confirmation + teardown.
#
# One step per run: mergeable check → red/pending gate → staleness gate
# (`--direct` only) → enqueue via GraphQL enqueuePullRequest (or a `--direct`
# merge by the repo's allowed method) → GraphQL isInMergeQueue confirmation →
# teardown + ff-only default-branch reconcile.
#
# Usage:
#   merge-shepherd.sh <pr> [--repo owner/name] [--worktree <path>] [--direct]
#                     [--watch <secs>] [--poll <secs>] [--allow-no-checks]
#                     [--expected-head <commit id>]
#   Single-shot by default (advances one step, exits). --watch N polls up to N
#   seconds (keep N under the host's kill window, e.g. 240) then exits cleanly.
#   --worktree: the linked worktree to remove after the merge. Prefer an absolute
#   path: a relative one resolves against the directory this script was started
#   in, and one that names nothing there removes no worktree, though it can
#   still delete that path's worktree-<basename> isolation branch.
#   --direct: for repos WITHOUT a merge queue — merge + --delete-branch instead
#   of enqueueing, by the method the repo allows (MERGE METHOD below). Default
#   is queue mode (GraphQL enqueuePullRequest;
#   `gh pr merge --auto` only as a fallback when the mutation errors or the PR
#   node id does not resolve, and never
#   under --expected-head, #587).
#   --allow-no-checks: merge even when the PR reports ZERO checks in a repo that
#   demonstrably runs CI on pull requests (see the empty-rollup trap below).
#   Repo defaults to the cwd checkout (gh repo view); --repo overrides.
#   --expected-head <commit id>: bind the merge to the head a caller REVIEWED
#   (#585). The id must be a full 40- or 64-hex object id (lowercase), checked
#   before any call. The PR's live headRefOid is read first and a mismatch
#   exits 25 with no enqueue or merge call; a match is then carried INTO the
#   write itself, because a push can land between the read and the call:
#   `expectedHeadOid` in the enqueuePullRequest input, and `--match-head-commit
#   <id>` on the --direct merge (there is NO `gh pr merge --auto` fallback under a
#   bound run, #587: its match is checked only when auto-merge is armed, so an
#   armed fallback could outlive the binding). An
#   unreadable head is exit 11 (re-run), never a merge. A moved head is not a
#   failure: the caller re-reviews.
#   A bound write that GitHub refuses is followed by a re-read of the head: a
#   head that moved is exit 25, an unchanged one is exit 11 and the next pass
#   retries the bound enqueue (a mutation that keeps failing stalls at 11
#   rather than merging: fail closed). That stall prints the stable stdout line
#   `BOUND ENQUEUE FAILED — <cause>` (exit 11 unchanged), so it is not
#   indistinguishable from "checks pending" (#590). It prints only when the bound
#   enqueue call failed after gh-retry, or when the PR node id did not resolve;
#   a mutation that SUCCEEDED but is not yet isInMergeQueue prints only
#   `enqueue not confirmed — re-run`, which is ordinary waiting (#592). The cause
#   names the gh-retry outcome: `retries ran out on transient errors (gh-retry
#   124)`, or `refused (gh exit <n>): <gh's error message>` (the text after the last
#   `gh: ` in gh's output, else the first non-log line; one line, at most 200
#   characters, gh-retry's own `[gh-retry]` log lines skipped, token-shaped strings masked, control bytes stripped). The line is PER PASS: this script
#   is stateless, and what a caller does with one line or a repeat is
#   pr-shepherd's SKILL.md `--expected-head` paragraph, the rule's one home.
#   Without the flag nothing changes. The --direct staleness update
#   is unbound under `gh pr update-branch`, so a bound run uses REST
#   PUT pulls/{pr}/update-branch with expected_head_sha instead: success is exit
#   25 saying the head moved BY DESIGN (the update is a merge commit; the caller
#   re-reviews it and re-runs with the new head; #587: not 11, since a re-run
#   with the same --expected-head would only reach 25 one pass later) ONLY once
#   the head has actually moved: the REST update is asynchronous (202), so the
#   script polls the head up to MERGE_SHEPHERD_UPDATE_WAIT and, if it never
#   moves, answers 11 "update requested, head not yet moved — re-run" and the
#   next pass's head gate gives 25 (#590). A
#   refusal that finds a moved head is 25, any other refusal keeps "update it
#   by hand" and exit 11.
#   The gate runs AFTER the MERGED and IN_QUEUE early returns, deliberately and
#   not to be reordered: MERGED is past binding, and a push to a queued PR
#   ejects it, so the next run sees the new head and this gate.
#
# Env:
#   MERGE_SHEPHERD_UPDATE_WAIT  seconds a bound --direct staleness update waits for the
#                    PR head to move after the REST update returns (default 60; the update
#                    is asynchronous, #590). MERGE_SHEPHERD_UPDATE_POLL is the interval
#                    between head reads (default 5, at least 1 whenever the wait is above 0).
#                    Whole seconds; a leading zero is read as decimal. The wait is clamped to
#                    the time left in a --watch budget. Bad values exit 1 before any PUT.
#   DEFAULT_BRANCH   reconcile target (default: origin/HEAD, fallback "main")
#                    — same contract as teardown.sh
#   ISOLATION_BRANCH_PREFIX   prefix of the Agent runtime's isolation branches
#                    (default "worktree-agent-") — same contract as teardown.sh
#
# Exit codes: 0 merged(+teardown) · 10 enqueued · 11 waiting/in-flight, or an
#             unbound stale branch that was just updated, or (--direct) merge
#             methods that could not be read (re-run)
#             · 20 red checks · 21 no checks reported where CI is expected
#             (re-run) · 22 conflicting · 23 blocked by a lower stack layer
#             (re-run) · 24 stacked under a merge queue (needs a human)
#             · 25 head moved since the reviewed commit (--expected-head only;
#             re-review, then re-run with the new head)
#             · 26 GitHub holds the PR BLOCKED with every check green: it refused
#             the enqueue (a GraphQL refusal) or still requires a review (queue
#             mode; prints `BLOCKED BY GITHUB — <cause>`; the re-run rule is
#             pr-shepherd's SKILL.md `BLOCKED` paragraph's, and this script's
#             mechanism is the BLOCKED WITH GREEN CHECKS paragraph below)
#             · 27 the merge queue removed the PR for failed checks twice at the
#             current head, the latest removal being one (queue mode; no enqueue; prints `EJECTED — …`; the
#             caller rule is pr-shepherd's SKILL.md `EJECTED` paragraph's, and
#             this script's mechanism is the EJECT BUDGET paragraph below)
#             · 1 usage/error/closed, or (--direct) a repo that allows no
#             merge method at all
#   The post-merge local teardown first runs checkout-guard.sh `check` (#486): a
#   refusal skips the local mutations, is reported, and never changes these codes.
#   It then switches and ff-reconciles the primary checkout ONLY when that checkout
#   holds the PR's head branch, the default branch, or a detached HEAD, and has no
#   git operation under way (#615, #618, #621); any other branch, a checkout
#   (attached or detached) mid-bisect/rebase/merge/cherry-pick/revert (or whose git
#   dir cannot be read), an unreadable HEAD, or an unreadable PR head ref prints a
#   KEEP line and leaves it alone. If the switch is then refused (a dirty file it
#   would overwrite) or HEAD cannot be read afterwards, the ff and the closing line
#   are skipped and `ff reconcile skipped` prints (#621). Worktree removal and
#   isolation-branch deletion are unaffected.
#
# ENQUEUE PRIMITIVE: the GraphQL `enqueuePullRequest` mutation (PR node id
# resolved in-script), NOT `gh pr merge --auto`. Some queue configurations
# reject EVERY `gh pr merge` flag including `--auto` ("auto merge is not
# allowed") — on such repos the CLI call can never enqueue, the isInMergeQueue
# confirm reads false, and every pass exits 11 forever. The mutation sidesteps
# the flag matrix entirely (schema-verified: EnqueuePullRequestInput's only
# required field is pullRequestId). `gh pr merge --auto` (NO method flag) is
# retained only as a fallback when the mutation itself errors or the PR node id
# does not resolve, and never under
# --expected-head (#587). The stateless
# eject re-enqueue path (see the queue-ejects note below) reuses the same
# primitive.
#
# EMPTY-ROLLUP TRAP: the merge condition is `mergeStateStatus == CLEAN AND no
# pending checks` — and BOTH are satisfied when there are no checks at all.
# GitHub reports CLEAN whenever nothing blocks the merge, and a base branch
# with no required checks blocks nothing. So a PR targeting an unprotected
# branch (any intermediate chained/stacked PR) reads exactly like a fully green
# one. "No checks reported" and "CI has not started yet" are also
# indistinguishable from the rollup alone. Observed live 2026-08-06: during an
# Actions outage three chained PRs reported CLEAN with zero checks.
#
# A blanket "refuse on zero checks" would break every repo that legitimately
# has no CI, so the gate asks whether THIS repo runs CI on pull requests at all
# (`actions/runs?event=pull_request` total_count) and only refuses when it
# does. Override with --allow-no-checks.
#
# STALE-BRANCH TRAP (--direct only): CLEAN means "no textual conflict" and
# nothing more — it is NOT evidence CI ran against the current base. A PR whose
# checks went green days ago still reports CLEAN while many merges stale, and
# merging it reddens the default branch on the spot. "Require branches to be up
# to date before merging" is a SEPARATE branch-protection setting from "require
# status checks" and is off by default, so required checks alone do not cover
# this; repos without protection at all have nothing. A merge queue DOES cover
# it (the queue rebuilds each entry against the current base), so the gate runs
# on the direct path only. behind_by() answers it with one compare call — no
# checkout, stateless. Behind the base -> `gh pr update-branch` + exit 11: the
# checks re-run against the new base and the next invocation merges (under
# --expected-head the update is the bound REST form and the exit is 25, #587). An UNKNOWN
# behind-count proceeds rather than stalling a healthy merge — unlike the
# empty-rollup and stack gates, the failure mode here is a re-run, and the
# update-branch write is the recovery, so a probe outage must not wedge it.
#
# MERGE METHOD (--direct only): read from the repo's settings at merge time
# (squashMergeAllowed / mergeCommitAllowed / rebaseMergeAllowed) and never
# assumed. `--squash` used to be hardcoded here. GitHub rejects it outright in a
# repo with squash merges disabled, and the rejected call read as "merge not
# confirmed — re-run" (exit 11) on every pass, so a caller looping on 11 retried
# forever with nothing saying why. Preference is squash → merge → rebase, so
# nothing changes wherever squash is allowed. This is an availability rule, not
# a read of intent: the repo-level settings are the one record of intent this
# script can see, so a repo that needs one particular method disables the others.
# setup-config's "keep what is intended" rule (config-contract.md) governs what a
# config refresh writes, and says how it relates to this choice. Branch
# protection's "Require linear history" and rulesets that restrict merge methods
# are NOT consulted: GitHub can still refuse the chosen method there, and that
# refusal (like any refused direct merge) is exit 11 carrying the stable stdout
# line `DIRECT MERGE FAILED — <cause>` (#629), so it is not indistinguishable from
# "merge not confirmed — re-run". The line prints only when the merge call itself
# failed after gh-retry; a call that succeeded but is not yet MERGED prints only
# `merge not confirmed`, which is ordinary waiting. The cause is gh_cause's, the
# same extraction as BOUND ENQUEUE FAILED's. Like that line it is PER PASS, and the
# rule for one line versus a repeat is pr-shepherd's SKILL.md `--expected-head`
# paragraph (the same one home). A repo that allows none is exit 1, since
# nothing can merge until a human enables one. An unreadable answer is exit 11
# and never a merge, the same rule as an unreadable head. Queue mode passes no
# method at all (the method-flag trap in references/merge-queue.md), so the
# method is never read there.
#
# BLOCKED WITH GREEN CHECKS (#678): `mergeStateStatus` BLOCKED with nothing
# pending and nothing failing used to fall through to `WAITING (checks pending: 0,
# fails: 0)` (exit 11) forever, though the cause is not a check: seen on #676, all
# required checks green and MERGEABLE, GitHub answered the enqueue with
# `All comments must be resolved`. The POLICY (the causes, what clears each, the
# re-run rule, what counts as inconclusive) is stated once, in pr-shepherd's
# SKILL.md `BLOCKED` paragraph; this paragraph is only what the script does.
#
# Queue mode reads `reviewDecision` first. REVIEW_REQUIRED or CHANGES_REQUESTED
# prints `BLOCKED BY GITHUB — review required (reviewDecision=<value>)` plus
# REVIEW_RULE and exits 26 with no write; an unreadable `reviewDecision` is exit 11
# and no write. Otherwise it makes the same enqueue attempt the CLEAN path makes
# (one strategy, not a thread query beside it, bound by --expected-head exactly like
# the CLEAN enqueue, a moved head being 25, and with NO `gh pr merge --auto`
# fallback even unbound, so a blocked PR never gets auto-merge armed). When
# graphql_refused says GitHub REFUSED that attempt, it prints the stable line
# `BLOCKED BY GITHUB — <cause>` plus BLOCKED_RULE and exits 26, terminal for the
# run; every other failed attempt is exit 11 as before, and graphql_refused's own
# comment says what it counts as a refusal. The cause is the BOUND ENQUEUE FAILED
# cause (gh_cause), and the two lines stay apart: BOUND ENQUEUE FAILED is the CLEAN
# path whose enqueue failed (exit 11, a re-run retries it); BLOCKED BY GITHUB is a PR
# GitHub itself reports BLOCKED (exit 26, terminal). If the attempt succeeds (the
# block was not a refusal after all) it is confirmed like any enqueue: 10, or 11
# "not confirmed". Shapes this still cannot classify, which keep the `WAITING` line
# or exit 11: --direct mode (no enqueue to ask; the merge is not attempted on a
# BLOCKED PR); a BLOCKED PR whose enqueue attempt ends without a refusal; a PR with
# a pending or failing check; and any status other than BLOCKED
# (BEHIND, UNSTABLE, DRAFT, HAS_HOOKS). Exit 26 covers any refusal text: the cause
# carries GitHub's words and this script does not parse them.
#
# STACKED PRs: a middle layer of a stack reads green + MERGEABLE + CLEAN
# exactly like an ordinary PR, so without a gate this writer would merge layer
# 3 into layer 2's branch while layer 1 is still open. sibling stack-probe.sh
# supplies `lower_open`; a non-empty one stops the merge with exit 23. Stacks
# merge bottom-up, one layer per run — that is already this script's contract.
#
# SINGLE-WRITER CONTRACT: one owner per PR. Never point this writer and a
# watcher session — or two writers — at the same PR from different sessions.
#
# NOTE on queue ejects: a stateless run cannot see an eviction in the PR head's own
# checks (they stay green; `merge_group` runs sit on the queue's ref), so an
# ejected-but-CLEAN PR is re-enqueued on the next pass: the right recovery for a
# transient or false eject. See references/merge-queue.md "Eject recovery", and
# poll-queue.sh for eject-aware watching.
#
# EJECT BUDGET (#718): a PR whose merge_group checks fail deterministically would
# ping-pong in and out of the queue, every pass returning the same 10/11 a healthy
# queued PR does. So before the CLEAN enqueue (queue mode only) the PR's
# RemovedFromMergeQueueEvents are read (`eject_history`): with 2 or more removals for
# `failed_checks` since the current head arrived, AND the latest removal of all being
# one (a `manual` dequeue is a human acting, so today's re-enqueue stands), nothing is
# enqueued: `EJECTED — … at <head>`, exit 27, terminal for --watch. One such removal still
# re-enqueues, which keeps the transient-eject recovery. "Since the head arrived" is
# the later of the newest PullRequestCommit's committedDate and the newest
# HeadRefForcePushedEvent's createdAt, because the removal event's `beforeCommit` is
# not the PR head. committedDate is set by the client, which errs in both directions:
# one authored while the old head was still queued and pushed later can count that
# head's removals toward the new one (a false 27; a human clears it by enqueueing by
# hand), and a forward-dated committer date (clock skew, a pinned GIT_COMMITTER_DATE)
# puts the arrival after the real removals, so the budget never fires. The history is read as ONE query and
# fails closed (exit 11, no enqueue) when it cannot be read or does not validate
# (an error body, a missing field, a timestamp that is not UTC `Z` form); the head's
# arrival time is demanded only once two failed-checks removals exist, so a PR with
# no eject history needs nothing but the removal list. Both enqueue sites run the same
# gate (`eject_gate`): the CLEAN enqueue and the BLOCKED probe's, since a PR GitHub
# holds BLOCKED can still enqueue and be ejected. An answer that is not "<count> <0|1>"
# (an empty body included) is unreadable.
#
# Requires the sibling gh-retry.sh (transient/non-transient retry split) —
# copy both files together if lifting this script out of the plugin.
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
GH_RETRY="$SCRIPT_DIR/gh-retry.sh"
STACK_PROBE="$SCRIPT_DIR/stack-probe.sh"

REPO=""; PR=""; WT=""; WATCH=0; POLL=30; DIRECT=0; ALLOW_NO_CHECKS=0; EXPECTED_HEAD=""; EXPECTED_HEAD_SET=0
UPDATE_WAIT="${MERGE_SHEPHERD_UPDATE_WAIT:-60}"; UPDATE_POLL="${MERGE_SHEPHERD_UPDATE_POLL:-5}"
case "$UPDATE_WAIT$UPDATE_POLL" in *[!0-9]*|"") echo "MERGE_SHEPHERD_UPDATE_WAIT/POLL must be whole seconds" >&2; exit 1 ;; esac
# Base 10 explicitly: a leading zero ("08") is invalid octal to bash arithmetic.
UPDATE_WAIT=$((10#$UPDATE_WAIT)); UPDATE_POLL=$((10#$UPDATE_POLL))
if [ "$UPDATE_WAIT" -gt 0 ] && [ "$UPDATE_POLL" -lt 1 ]; then
  echo "MERGE_SHEPHERD_UPDATE_POLL must be at least 1 when MERGE_SHEPHERD_UPDATE_WAIT is above 0" >&2; exit 1
fi
while [ $# -gt 0 ]; do
  case "$1" in
    --repo) REPO="$2"; shift 2 ;;
    --worktree) WT="$2"; shift 2 ;;
    --watch) WATCH="$2"; shift 2 ;;
    --poll) POLL="$2"; shift 2 ;;
    --direct) DIRECT=1; shift ;;
    --allow-no-checks) ALLOW_NO_CHECKS=1; shift ;;
    --expected-head) [ $# -ge 2 ] || { echo "--expected-head needs a commit id" >&2; exit 1; }
                     EXPECTED_HEAD="$2"; EXPECTED_HEAD_SET=1; shift 2 ;;
    -h|--help) grep '^#' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) if [ -z "$PR" ]; then PR="$1"; shift; else echo "unexpected arg: $1" >&2; exit 1; fi ;;
  esac
done
[ -n "$PR" ] || { echo "usage: merge-shepherd.sh <pr> [--repo o/n] [--worktree p] [--direct] [--watch s] [--poll s] [--allow-no-checks] [--expected-head <commit id>]" >&2; exit 1; }
case "$PR" in *[!0-9]*|'') echo "PR must be numeric, got: $PR" >&2; exit 1 ;; esac
case "$WATCH" in *[!0-9]*|'') echo "--watch must be numeric, got: $WATCH" >&2; exit 1 ;; esac
case "$POLL" in *[!0-9]*|'') echo "--poll must be numeric, got: $POLL" >&2; exit 1 ;; esac
if [ "$EXPECTED_HEAD_SET" = 1 ]; then
  # Keyed on the flag having been GIVEN, never on a non-empty value: `--expected-head ""`
  # must be refused here, not run an unbound merge.
  # A full object id and nothing else (the orchestrator's base_override rule): a
  # branch name, an abbreviation or a leading '-' must never reach gh as a value.
  case "$EXPECTED_HEAD" in
    *[!0-9a-f]*) echo "--expected-head must be a full 40- or 64-hex commit id, got: $EXPECTED_HEAD" >&2; exit 1 ;;
  esac
  case "${#EXPECTED_HEAD}" in
    40|64) : ;;
    *) echo "--expected-head must be a full 40- or 64-hex commit id, got: $EXPECTED_HEAD" >&2; exit 1 ;;
  esac
fi

if [ -z "$REPO" ]; then
  REPO="$(gh repo view --json nameWithOwner --jq .nameWithOwner 2>/dev/null || true)"
  [ -n "$REPO" ] || { echo "error: not in a GitHub repo and --repo not given" >&2; exit 1; }
fi
case "$REPO" in */*) : ;; *) echo "error: repo must be owner/name, got: $REPO" >&2; exit 1 ;; esac
OWNER="${REPO%%/*}"; NAME="${REPO##*/}"

# The MAIN worktree is the first entry of `git worktree list` — NOT
# --show-toplevel, which returns the linked worktree when invoked from inside
# one (teardown would then no-op against the dir it's removing). It may hold
# another session's unrelated branch, so teardown() switches it only when that
# branch is the PR's head, the default branch, or detached, and no git operation is
# under way (#615, #618, #621).
MAIN_WT="$(git worktree list --porcelain 2>/dev/null | sed -n '1s/^worktree //p')"
BRANCH="${DEFAULT_BRANCH:-$(git -C "${MAIN_WT:-.}" symbolic-ref --short refs/remotes/origin/HEAD 2>/dev/null | sed 's|^origin/||')}"
[ -z "$BRANCH" ] && BRANCH=main

ISO_PREFIX="${ISOLATION_BRANCH_PREFIX:-worktree-agent-}"
GUARD_SCRIPT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/checkout-guard.sh"

# Retry transient git network failures (the pressure-induced gh-credential
# subprocess 401, plus 5xx and ref-lock contention). Backs off, then gives up.
git_retry() {
  local n=0 max=5
  until git "$@"; do
    n=$((n+1)); [ "$n" -ge "$max" ] && { echo "  git $1 failed after $max tries" >&2; return 1; }
    echo "  git $1 transient failure — retry $n/$max" >&2; sleep $((n*3))
  done
}

# isInMergeQueue is GraphQL-only (`gh pr view --json isInMergeQueue` fails
# with `Unknown JSON field`) — same query as poll-queue.sh.
#
# Prints the triple only when the read succeeded AND every word has the shape of
# its field, and prints NOTHING (returning 1) otherwise (#698). Under a GraphQL
# rate limit gh writes the error body to STDOUT, so "the capture is non-empty"
# proves nothing: that body splits into three non-empty words and used to read
# as an OPEN PR that is not queued. Callers treat empty as unreadable (exit 11).
pr_state() { # -> "STATE MERGESTATE INQUEUE"
  local out st ms inq extra
  out="$(gh api graphql \
    -f query='query($owner:String!,$name:String!,$pr:Int!){
        repository(owner:$owner,name:$name){
            pullRequest(number:$pr){ state mergeStateStatus isInMergeQueue }}}' \
    -f owner="$OWNER" -f name="$NAME" -F pr="$PR" \
    --jq '.data.repository.pullRequest | "\(.state) \(.mergeStateStatus) \(.isInMergeQueue)"' 2>/dev/null)" || return 1
  read -r st ms inq extra <<<"$out"
  [ -z "$extra" ] || return 1
  case "$st" in OPEN|CLOSED|MERGED) ;; *) return 1 ;; esac
  case "$inq" in true|false) ;; *) return 1 ;; esac
  case "$ms" in
    BEHIND|BLOCKED|CLEAN|DIRTY|DRAFT|HAS_HOOKS|UNKNOWN|UNSTABLE|CONFLICTING) ;;
    *) return 1 ;;
  esac
  echo "$st $ms $inq"
}

# One line saying why a gh-retry-wrapped call failed, from its exit status and
# captured stderr. Shared by the bound enqueue (BOUND ENQUEUE FAILED, #590) and
# the direct merge (DIRECT MERGE FAILED, #629), so the two never word a cause
# differently.
gh_cause() { # <gh-retry exit status> <captured stderr>
  local enq_rc="$1" enq_err="$2" enq_body enq_line
  if [ "$enq_rc" -eq 124 ]; then
    echo "retries ran out on transient errors (gh-retry 124)"
  else
    # gh api prints a GraphQL error's JSON body on stdout with no trailing newline, then `gh: <message>`: take the text after the last `gh: ` (#594).
    enq_body="$(grep -v '^\[gh-retry\]' <<<"$enq_err" || true)"
    case "$enq_body" in *'gh: '*) enq_body="${enq_body##*gh: }" ;; esac
    enq_line="$(sed -n '/./{p;q;}' <<<"$enq_body" | LC_ALL=C tr -d '\000-\037\177' \
      | sed -E 's/(gh[pousr]_|github_pat_)[A-Za-z0-9_]+/\1***/g; s/([Bb]earer|[Tt]oken) +[^ ]+/\1 ***/g' | cut -c1-200)"
    echo "refused (gh exit $enq_rc): $enq_line"
  fi
}
# The enqueue primitive (see ENQUEUE PRIMITIVE in the header): resolve the PR
# node id, then GraphQL enqueuePullRequest — wrapped in gh-retry.sh exactly
# like the old CLI enqueue. Falls back to `gh pr merge --auto` (NO method
# flag) only when the node id cannot be resolved or the mutation errors, and
# never under --expected-head (#587) nor on the BLOCKED probe (PROBE=1, #678):
# those return 1 instead.
# Success here is advisory either way — the caller confirms via the
# isInMergeQueue read, never via this function's exit code.
# Why the last enqueue did not happen, for the stable BOUND ENQUEUE FAILED line
# (#590) and the BLOCKED BY GITHUB line (#678) the caller prints. Set by enqueue(),
# read by advance().
ENQ_CAUSE=""
# 1 when the last enqueue mutation was REFUSED BY GITHUB, as graphql_refused (just
# below) decides. Set by enqueue(), read by advance().
ENQ_REFUSED=0
# graphql_refused: gh-retry ended on a non-transient failure (not its 124) AND the
# output is GitHub's own GraphQL error body (an `"errors"` array). A DNS, TLS or
# auth failure carries no such body, so it is inconclusive, never a reason (#678).
# A rate limit is no refusal of this PR and is inconclusive too, on EITHER signal:
# the GraphQL `RATE_LIMITED` error type (which does arrive in an `errors` array) or
# the phrase `rate limit exceeded` (#681); both are excluded by the first `case`
# arm, so the PR exits 11 like any other inconclusive failure.
graphql_refused() { # <gh-retry exit status> <captured output>
  [ "$1" -ne 124 ] || return 1
  case "$2" in
    *RATE_LIMITED* | *'rate limit exceeded'*) return 1 ;;
    *'"errors"'*) return 0 ;;
    *) return 1 ;;
  esac
}
# 1 on the BLOCKED probe (#678): like a bound run, no `gh pr merge --auto`
# fallback, so a PR GitHub holds as BLOCKED never gets auto-merge armed.
PROBE=0
enqueue() {
  local prid enq_err enq_rc enq_why
  ENQ_CAUSE=""; ENQ_REFUSED=0
  # Exit status AND a node-id shape (#698): a rate-limited gh prints its error body on
  # stdout, and that body is not an id to send in a mutation.
  prid="$(gh api graphql \
    -f query='query($owner:String!,$name:String!,$pr:Int!){
        repository(owner:$owner,name:$name){ pullRequest(number:$pr){ id }}}' \
    -f owner="$OWNER" -f name="$NAME" -F pr="$PR" \
    --jq '.data.repository.pullRequest.id' 2>/dev/null)" || prid=""
  grep -Eq '^[A-Za-z0-9_=-]+$' <<<"$prid" || prid=""
  if [ -n "$prid" ]; then
    if [ "$EXPECTED_HEAD_SET" = 1 ]; then
      # expectedHeadOid makes GitHub itself refuse the enqueue if the head moved
      # after the read in advance() (#585).
      # stdout is discarded and stderr kept (not /dev/null) so the cause can say refusal vs outage (#592).
      enq_err="$(bash "$GH_RETRY" -- api graphql \
        -f query='mutation($prid:ID!,$eho:GitObjectID!){
            enqueuePullRequest(input:{pullRequestId:$prid,expectedHeadOid:$eho}){
                mergeQueueEntry{ position state }}}' \
        -f prid="$prid" -f eho="$EXPECTED_HEAD" 2>&1 >/dev/null)"; enq_rc=$?
      [ "$enq_rc" -eq 0 ] && return 0
      # gh-retry's own log is for the operator, so it still reaches stderr (#592).
      [ -n "$enq_err" ] && printf '%s\n' "$enq_err" >&2
      enq_why="$(gh_cause "$enq_rc" "$enq_err")"
      graphql_refused "$enq_rc" "$enq_err" && ENQ_REFUSED=1
      # A refusal because the head moved is exit 25, and no fallback is tried.
      # Read the head ONCE: "unchanged" is claimed only on a successful read that matched.
      refused_head="$(pr_head)"
      if [ -z "$refused_head" ]; then
        ENQ_CAUSE="the enqueue mutation failed: $enq_why; the head could not be re-read"
      elif [ "$refused_head" != "$EXPECTED_HEAD" ]; then
        return 25
      else
        ENQ_CAUSE="the enqueue mutation failed: $enq_why; the head is unchanged"
      fi
    else
      enq_err="$(bash "$GH_RETRY" -- api graphql \
        -f query='mutation($prid:ID!){
            enqueuePullRequest(input:{pullRequestId:$prid}){
                mergeQueueEntry{ position state }}}' \
        -f prid="$prid" 2>&1 >/dev/null)"; enq_rc=$?
      [ "$enq_rc" -eq 0 ] && return 0
      # gh-retry's own log still reaches stderr, as it did when this call kept stderr unredirected (#678).
      [ -z "$enq_err" ] || printf '%s\n' "$enq_err" >&2
      enq_why="$(gh_cause "$enq_rc" "$enq_err")"
      graphql_refused "$enq_rc" "$enq_err" && ENQ_REFUSED=1
      ENQ_CAUSE="the enqueue mutation failed: $enq_why"
    fi
    [ "$EXPECTED_HEAD_SET" = 1 ] || [ "$PROBE" = 1 ] || echo "  enqueue mutation failed — falling back to gh pr merge --auto" >&2
  else
    [ "$EXPECTED_HEAD_SET" = 1 ] || [ "$PROBE" = 1 ] || echo "  PR node id unresolved — falling back to gh pr merge --auto" >&2
    ENQ_CAUSE="the PR node id did not resolve"
  fi
  if [ "$PROBE" = 1 ] && [ "$EXPECTED_HEAD_SET" != 1 ]; then
    echo "  blocked-PR probe: enqueue not done — no --auto fallback" >&2
    return 1
  fi
  if [ "$EXPECTED_HEAD_SET" = 1 ]; then
    # No --auto fallback under a bound run (#587): --match-head-commit is checked
    # only when auto-merge is ARMED, so an armed fallback could outlive the binding
    # and merge a later push unreviewed. Fail closed: the caller sees 11 and the
    # next pass retries the bound enqueue; nothing armed outlives a run.
    echo "  bound enqueue not done — no --auto fallback under --expected-head; re-run" >&2
    return 1
  fi
  bash "$GH_RETRY" -- pr merge "$PR" --repo "$REPO" --auto >/dev/null
}

# After a FAILED bound write: did the head move? Succeeds only on a positive
# read that differs from the reviewed id. An unreadable head is "not known to
# have moved", so the caller keeps its existing behaviour (#585).
head_moved() {
  local h
  h="$(pr_head)"
  [ -n "$h" ] && [ "$h" != "$EXPECTED_HEAD" ]
}

# The live head, for the --expected-head gate. Prints the id, or NOTHING when
# the read failed or did not return a commit id (the caller treats that as
# "unknown -> re-run", never a merge). A rate-limited gh prints its error body on
# stdout, so the exit status and the id's shape are both checked (#698).
pr_head() {
  local out
  out="$(gh api graphql \
    -f query='query($owner:String!,$name:String!,$pr:Int!){
        repository(owner:$owner,name:$name){pullRequest(number:$pr){headRefOid}}}' \
    -f owner="$OWNER" -f name="$NAME" -F pr="$PR" \
    --jq '.data.repository.pullRequest.headRefOid' 2>/dev/null)" || return 1
  grep -Eq '^([0-9a-f]{40}|[0-9a-f]{64})$' <<<"$out" || return 1
  printf '%s\n' "$out"
}

checks() { # -> "FAILS PENDING TOTAL"
  # Handles both rollup node types (issue #17): CheckRun (.status/.conclusion)
  # and legacy StatusContext (.state only — a bare `.status!="COMPLETED"` or
  # `.conclusion==null` would count every StatusContext as forever-pending and
  # silently block the merge). EXPECTED counts as pending, matching
  # poll-prs.sh's PENDING_FILTER.
  local out
  out="$(gh pr view "$PR" --repo "$REPO" --json statusCheckRollup --jq \
    '"\([.statusCheckRollup[]?|select((.conclusion=="FAILURE"or .conclusion=="CANCELLED"or .conclusion=="TIMED_OUT") or (.state=="FAILURE"or .state=="ERROR"))]|length) \([.statusCheckRollup[]?|select((.status!=null and .status!="COMPLETED") or .state=="PENDING" or .state=="EXPECTED")]|length) \([.statusCheckRollup[]?]|length)"' 2>/dev/null)" || return 1
  # Three counts or nothing: an error body on stdout is not a rollup (#698).
  grep -Eq '^[0-9]+ [0-9]+ [0-9]+$' <<<"$out" || return 1
  printf '%s\n' "$out"
}

# The PR's reviewDecision for the BLOCKED probe (#678). Prints it (empty when no
# review is required); a failed read prints nothing and fails.
review_decision() {
  gh pr view "$PR" --repo "$REPO" --json reviewDecision --jq '.reviewDecision // ""' 2>/dev/null
}

# Does this repo run CI on pull requests AT ALL? One cheap call; total_count>0
# means an empty rollup is anomalous rather than normal. Without this a blanket
# zero-checks refusal would wedge every repo that has no CI by design.
# Unknown (call failed) is treated as "yes, expect checks" — consistent with
# the rest of this script: not knowing is never a licence to merge.
repo_runs_pr_ci() {
  local n
  n="$(gh api "repos/$REPO/actions/runs?event=pull_request&per_page=1" --jq '.total_count' 2>/dev/null)"
  case "$n" in
    ''|*[!0-9]*) return 0 ;;   # probe failed -> assume CI is expected
    0) return 1 ;;             # this repo genuinely never runs PR CI
    *) return 0 ;;
  esac
}

# How far behind the base is this PR's head? (see STALE-BRANCH TRAP above)
# Prints the commit count, or NOTHING when the answer is unknown — a failed
# GraphQL/compare call is never an error here, because the caller proceeds on
# unknown rather than stalling a healthy merge. Deliberately the opposite
# default from repo_runs_pr_ci: there, unknown blocks; here, unknown proceeds.
behind_by() { # -> commits the PR head is behind the base, "" if unknown
  local sha
  sha=$(gh api graphql \
    -f query='query($owner:String!,$name:String!,$pr:Int!){
        repository(owner:$owner,name:$name){pullRequest(number:$pr){headRefOid}}}' \
    -f owner="$OWNER" -f name="$NAME" -F pr="$PR" \
    --jq '.data.repository.pullRequest.headRefOid' 2>/dev/null) || return 0
  [ -z "$sha" ] && return 0
  gh api "repos/$OWNER/$NAME/compare/$BRANCH...$sha" --jq '.behind_by' 2>/dev/null || true
}

# Which method a --direct merge uses (see MERGE METHOD above). Prints it and
# returns 0; returns 1 when the repo allows no method at all (the caller stops:
# nothing can merge until a human enables one), and 2 when the answer cannot be
# read (the caller waits: unknown is never squash). Plain gh, not gh-retry.sh:
# gh-retry returns gh's combined output on success, so even a clean read would
# still need validating, and an unreadable pass is already a re-run here. The
# answer must be exactly three JSON booleans; anything else is unreadable.
merge_method() {
  local line s m r rest v
  line="$(gh repo view "$REPO" --json squashMergeAllowed,mergeCommitAllowed,rebaseMergeAllowed \
    --jq '"\(.squashMergeAllowed) \(.mergeCommitAllowed) \(.rebaseMergeAllowed)"' 2>/dev/null)" || return 2
  case "$line" in *$'\n'*) return 2 ;; esac
  read -r s m r rest <<<"$line"
  [ -z "$rest" ] || return 2
  for v in "$s" "$m" "$r"; do
    case "$v" in true|false) ;; *) return 2 ;; esac
  done
  if [ "$s" = true ]; then echo squash
  elif [ "$m" = true ]; then echo merge
  elif [ "$r" = true ]; then echo rebase
  else return 1
  fi
}

# The PR's head branch, shared by drop_isolation_branch and teardown's
# primary-checkout decision (#615). A successful read is cached for the run; a
# failed one is not, so the next caller retries. Sets PR_HEAD_REF (empty when the
# read fails or is not a clean branch name; callers fail closed on empty). Goes
# through gh-retry.sh because a failed read now leaves the primary on the merged
# head with exit 0 and no later re-run; gh-retry.sh returns gh's combined output
# on success, so the value is validated before it is trusted. Not a command
# substitution at the call site: a subshell would lose the cache.
PR_HEAD_REF=""; PR_HEAD_REF_READ=0
read_pr_head_ref() {
  [ "$PR_HEAD_REF_READ" = 1 ] && return 0
  local out
  out="$(bash "$GH_RETRY" -- pr view "$PR" --repo "$REPO" --json headRefName --jq .headRefName 2>/dev/null)" || out=""
  if [ -n "$out" ] && git check-ref-format --branch "$out" >/dev/null 2>&1; then
    PR_HEAD_REF="$out"; PR_HEAD_REF_READ=1
  else
    PR_HEAD_REF=""
  fi
  return 0
}

# Prevention (issue #26): the Agent runtime checks each worktree out on a
# worktree-agent-<id> isolation branch. The PR merges from the agent's FEATURE
# branch, so the isolation branch never gets an upstream — never [gone], never
# swept — and one orphan accumulates per merge. Delete it here, at the same time
# the worktree is removed. Guards: isolation prefix only; never the default
# branch; never the PR's own head branch (--delete-branch / the [gone] sweep owns
# that); never a branch some live worktree has checked out.
drop_isolation_branch() { # $1 = candidate branch name (may be empty / non-isolation)
  local br="$1" head_ref wts
  [ -n "$br" ] || return 0
  case "$br" in "$ISO_PREFIX"*) : ;; *) return 0 ;; esac
  [ "$br" = "$BRANCH" ] && return 0
  git -C "$MAIN_WT" show-ref --verify --quiet "refs/heads/$br" || return 0
  read_pr_head_ref; head_ref="$PR_HEAD_REF"
  if [ -z "$head_ref" ]; then
    echo "  (PR head ref unavailable — leaving $br for teardown.sh --sweep)"; return 0
  fi
  [ "$br" = "$head_ref" ] && return 0
  # Captured first, never piped into `grep -q` — see teardown.sh's
  # branch_in_live_worktree: pipefail turns grep -q's early close into a 141,
  # and a match read as a miss deletes a branch a live worktree is using.
  wts="$(git -C "$MAIN_WT" worktree list --porcelain)"
  if grep -qxF "branch refs/heads/$br" <<<"$wts"; then
    echo "  KEEP isolation branch $br (checked out by a live worktree)"; return 0
  fi
  git -C "$MAIN_WT" branch -D "$br" >/dev/null 2>&1 && echo "  deleted isolation branch $br" \
    || echo "  ⚠ could not delete isolation branch $br"
}

# Same marker list as teardown.sh's worktree_op_in_progress (test-poll-queue-eject.sh
# part 8 fails if the two drift). An unreadable git dir answers "in progress".
# sequencer outlives CHERRY_PICK_HEAD, so it is in the list. This is the second copy
# of the list; checkout-guard.sh's clean() (Python) holds the third, the same seven
# markers plus index.lock, and part 8 pins it against these two too (#621).
git_op_in_progress() { # $1 = checkout path
  local gd f
  gd="$(git -C "$1" rev-parse --absolute-git-dir 2>/dev/null)" || return 0
  [ -n "$gd" ] || return 0
  for f in rebase-merge rebase-apply MERGE_HEAD CHERRY_PICK_HEAD REVERT_HEAD BISECT_LOG sequencer; do
    [ -e "$gd/$f" ] && return 0
  done
  return 1
}

teardown() { # idempotent: safe whether or not the worktree/branch still exist
  [ -z "$MAIN_WT" ] && { echo "  (no local checkout — skipping teardown)"; return 0; }
  # Checkout guard (#486): a serial worker may own this checkout. A refusal (or a
  # check that cannot run) skips every local mutation below and is reported; it
  # never fails the merge, which already happened server-side.
  local guard_json
  if ! guard_json="$(bash "$GUARD_SCRIPT" check --repo "$MAIN_WT" 2>&1)"; then
    echo "  ⚠ local teardown skipped — refused by the checkout guard (the merge is unaffected): $guard_json"
    return 0
  fi
  local wt_br="" wt_iso=""
  # The run may have been started from inside the worktree removed below; once it
  # is gone the cwd is gone too and every plain git call (check-ref-format in
  # read_pr_head_ref) fails with 128, so move to the primary checkout. Nothing later
  # relies on the old cwd (script paths are absolute, git uses -C, gh uses --repo).
  # WT is the caller's path, so anchor it to the caller's cwd first, whether or not
  # it exists from there: left relative it would resolve against the primary, where
  # `worktree remove --force` can delete another session's worktree. A directory
  # that does exist is then normalized, so `.` or `..` yields a real basename below.
  case "$WT" in ""|/*) ;; *) WT="$PWD/$WT" ;; esac
  [ -n "$WT" ] && [ -d "$WT" ] && WT="$(cd "$WT" && pwd)"
  cd "$MAIN_WT" 2>/dev/null || true
  if [ -n "$WT" ]; then
    # Isolation branch the runtime created the worktree on (worktree-<dirname>) —
    # derived from the PATH so idempotent re-runs still delete it after the
    # directory is already gone.
    wt_iso="worktree-$(basename "$WT")"
    if [ -e "$WT" ]; then
      # Capture the checked-out branch BEFORE removal (gone after).
      wt_br="$(git -C "$WT" branch --show-current 2>/dev/null || true)"
      git -C "$MAIN_WT" worktree remove --force "$WT" 2>/dev/null && echo "  worktree removed" \
        || echo "  ⚠ worktree not removed (locked/dirty?) — --sweep KEEPs those; pass its path to teardown.sh explicitly"
    fi
  fi
  git -C "$MAIN_WT" worktree prune 2>/dev/null || true
  drop_isolation_branch "$wt_br"
  if [ "$wt_iso" != "$wt_br" ]; then drop_isolation_branch "$wt_iso"; fi
  # #615: the primary checkout is switched only when it holds the PR's own head
  # branch, is already on the default branch, or is detached. #618/#621: whichever it
  # is, a primary with a git operation under way (rebase, merge, cherry-pick, revert,
  # bisect) is KEPT first: a bisect on main is attached, and a switch plus ff would
  # move it under the person running it. Any other branch is left alone too. An
  # unreadable HEAD, an unreadable git dir and an unreadable PR head ref all fail
  # closed to KEEP. The full ref is read, never --short: with a tag of the same name,
  # --short prints heads/<name> and both compares would miss.
  local cur cur_rc keep_why=""
  cur="$(git -C "$MAIN_WT" symbolic-ref -q HEAD 2>/dev/null)"; cur_rc=$?
  cur="${cur#refs/heads/}"
  if git_op_in_progress "$MAIN_WT"; then
    case "$cur_rc" in 0) ;; 1) cur="(detached)" ;; *) cur="(unknown)" ;; esac
    keep_why="a git operation (rebase, merge, cherry-pick, revert, bisect) is in progress"
  elif [ "$cur_rc" -eq 0 ]; then
    if [ "$cur" = "$BRANCH" ]; then :
    else
      read_pr_head_ref   # only this arm needs it: default and detached make no gh call
      if [ -z "$PR_HEAD_REF" ]; then keep_why="PR head branch unreadable, cannot prove it is the PR's"
      elif [ "$cur" != "$PR_HEAD_REF" ]; then keep_why="not the PR's head branch $PR_HEAD_REF"
      fi
    fi
  elif [ "$cur_rc" -ne 1 ]; then   # 1 = detached; anything else = unreadable
    keep_why="HEAD unreadable"; cur="(unknown)"
  else                             # detached, no operation under way: reconcile
    cur="(detached)"
  fi
  if [ -n "$keep_why" ]; then
    echo "  KEEP primary checkout on $cur ($keep_why) — not switched to $BRANCH, no ff reconcile"
    return 0
  fi
  git -C "$MAIN_WT" switch "$BRANCH" >/dev/null 2>&1 || true
  # A refused switch (a dirty file it would overwrite) leaves the primary where it was;
  # the ff below would then move THAT branch and the closing line would name its tip as
  # the default's (#621). Fail closed on an unreadable HEAD too. Full ref, as above.
  if [ "$(git -C "$MAIN_WT" symbolic-ref -q HEAD 2>/dev/null)" != "refs/heads/$BRANCH" ]; then
    echo "  ff reconcile skipped (residual local state — check by hand)"
    return 0
  fi
  git_retry -C "$MAIN_WT" fetch origin "$BRANCH" --quiet || true
  git -C "$MAIN_WT" merge --ff-only "origin/$BRANCH" >/dev/null 2>&1 \
    || echo "  ff reconcile skipped (residual local state — check by hand)"
  echo "  $BRANCH @ $(git -C "$MAIN_WT" log --oneline -1 2>/dev/null)"
}

# Stacked-PR gate. Returns 0 proceed · 23 blocked by a lower layer ·
# 24 stacked under a merge queue · 11 unknown (probe failed — wait, re-run).
#
# "Unknown" deliberately WAITS rather than merging: a probe that could not
# answer "is this PR stacked?" is not evidence that it isn't, and the failure
# mode of guessing wrong is an out-of-order merge. Transient failures clear on
# the next run, so waiting costs a re-run and never wedges permanently.
#
# A repo not enabled for stacks (probe exit 11) is a CLEAN answer, not an
# error — it proceeds untouched, which is every repo today.
stack_gate() {
  local sj rc lower broken
  [ -x "$STACK_PROBE" ] || [ -f "$STACK_PROBE" ] || return 0
  sj="$(bash "$STACK_PROBE" "$PR" --repo "$REPO" 2>/dev/null)"; rc=$?
  case "$rc" in
    10|11) return 0 ;;                 # not stacked, or stacks unavailable here
    0) : ;;                            # in a stack — inspect below
    *) echo "  stack probe inconclusive — not merging this pass"; return 11 ;;
  esac
  broken="$(printf '%s' "$sj" | jq -r '.lower_closed_unmerged | join(" ")' 2>/dev/null)"
  if [ -n "$broken" ]; then
    echo "STACK BROKEN — lower layer(s) closed without merging: $broken (needs a human)"
    return 24
  fi
  lower="$(printf '%s' "$sj" | jq -r '.lower_open | join(" ")' 2>/dev/null)"
  if [ -n "$lower" ]; then
    echo "STACKED layer $(printf '%s' "$sj" | jq -r '.position')/$(printf '%s' "$sj" | jq -r '.size') — blocked by open lower layer(s): $lower"
    return 23
  fi
  if [ "$DIRECT" != 1 ]; then
    echo "STACKED under a merge queue — interaction unverified upstream (needs a human)"
    return 24
  fi
  echo "  stacked: bottom-most open layer — clear to merge"
  return 0
}

# Failed-checks removals since the current head arrived (#718; EJECT BUDGET above). Prints
# "<count> <latest removal was failed_checks: 1|0>" and returns 0; returns 1 when the
# history cannot be read or does not validate (the caller fails closed). One GraphQL
# read, validated in jq: `error` on any shape drift, so a rate-limit or errors body (which
# has no .data.repository.pullRequest) is unreadable, never an empty history.
EJECT_LIMIT=2
eject_history() {
  local out res
  out="$(gh api graphql \
    -f query='query($owner:String!,$name:String!,$pr:Int!){
        repository(owner:$owner,name:$name){pullRequest(number:$pr){
          removed: timelineItems(itemTypes:[REMOVED_FROM_MERGE_QUEUE_EVENT], last:50){
            nodes{ ... on RemovedFromMergeQueueEvent { createdAt reason } }}
          commits: timelineItems(itemTypes:[PULL_REQUEST_COMMIT], last:1){
            nodes{ ... on PullRequestCommit { commit { committedDate } } }}
          forces: timelineItems(itemTypes:[HEAD_REF_FORCE_PUSHED_EVENT], last:1){
            nodes{ ... on HeadRefForcePushedEvent { createdAt } }}}}}' \
    -f owner="$OWNER" -f name="$NAME" -F pr="$PR" 2>/dev/null)" || return 1
  res="$(jq -r --argjson limit "$EJECT_LIMIT" '
    def zt: type == "string" and test("^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$");
    def must(c): if c then . else error("shape") end;
    def failed: ((.reason // "") | ascii_downcase) == "failed_checks";
    .data.repository.pullRequest as $p
    | must($p | type == "object")
    | must([$p.removed.nodes, $p.commits.nodes, $p.forces.nodes] | all(type == "array"))
    | must($p.removed.nodes | all(type == "object" and (.createdAt | zt) and (.reason == null or (.reason | type) == "string")))
    | ($p.removed.nodes | sort_by(.createdAt)) as $sorted
    | ($sorted | map(select(failed))) as $failed
    | (if ($sorted | length) > 0 and ($sorted | last | failed) then 1 else 0 end) as $latest
    | if ($failed | length) < $limit then "\($failed | length) \($latest)"
      else
        ([$p.commits.nodes[] | .commit.committedDate] + [$p.forces.nodes[] | .createdAt]) as $arr
        | must(($arr | length) > 0 and ($arr | all(zt)))
        | ($arr | max) as $arrived
        | "\($failed | map(select(.createdAt > $arrived)) | length) \($latest)"
      end' <<<"$out" 2>/dev/null)" || return 1
  # Two numbers or nothing: jq prints nothing and exits 0 on an empty body (#718).
  grep -Eq '^[0-9]+ [01]$' <<<"$res" || return 1
  printf '%s\n' "$res"
}

# The budget gate for BOTH enqueue sites. Returns 0 proceed · 11 unreadable (nothing is
# enqueued) · 27 spent. An unreadable head on the 27 path is 11 too: no placeholder head.
eject_gate() {
  local hist n latest head
  if ! hist="$(eject_history)"; then
    echo "eject history unreadable (transient) — not enqueueing this pass"; return 11
  fi
  read -r n latest <<<"$hist"
  if [ "$n" -ge "$EJECT_LIMIT" ] && [ "$latest" = 1 ]; then
    if ! head="$(pr_head)"; then
      echo "head unreadable (transient) — not reporting EJECTED this pass"; return 11
    fi
    echo "EJECTED — removed from the merge queue for failed checks $n times at $head; not enqueueing again (push a fix, or decide by hand)"
    return 27
  fi
  return 0
}

# The suffix of the refusal's BLOCKED BY GITHUB line (#678): the re-run rule, stated
# in pr-shepherd's SKILL.md `BLOCKED` paragraph. The review-required line prints
# REVIEW_RULE instead.
BLOCKED_RULE="(re-run once, since a refusal can come from a required check that has not registered yet; if the next pass prints this again, hold the PR for a human)"
# The review-required line's own suffix (#681); why it differs from BLOCKED_RULE is
# pr-shepherd's SKILL.md `BLOCKED` paragraph.
REVIEW_RULE="(only an approving review, or resolving the requested changes, clears this; a re-run will not; hold the PR for a human)"

advance() { # one idempotent step against live state
  local st ms inq fails pend total grc bb live_head erc method mrc rdec
  read -r st ms inq <<<"$(pr_state)"
  [ -z "$st" ] && { echo "state unavailable (transient) — retry later"; return 11; }
  case "$st" in
    MERGED) echo "MERGED — tearing down"; teardown; return 0 ;;
    CLOSED) echo "CLOSED (not merged)"; return 1 ;;
  esac
  # OPEN:
  read -r fails pend total <<<"$(checks)"
  [ "$ms" = CONFLICTING ] && { echo "CONFLICTING — needs human/rebase (do NOT auto-rebase)"; return 22; }
  if [ "$inq" = "true" ]; then echo "IN_QUEUE (waiting)"; return 11; fi
  # Reviewed-head gate (#585): before any gate that could lead to a write. A
  # moved head means whatever was reviewed is not what would merge.
  if [ "$EXPECTED_HEAD_SET" = 1 ]; then
    live_head="$(pr_head)"
    if [ -z "$live_head" ]; then
      echo "head unreadable (transient) — not merging this pass"; return 11
    fi
    if [ "$live_head" != "$EXPECTED_HEAD" ]; then
      echo "HEAD MOVED — reviewed $EXPECTED_HEAD, PR head is now $live_head (re-review, then re-run with the new head)"
      return 25
    fi
  fi
  # An unreadable rollup is unknown, not "no checks": without this an outage that
  # empties checks() reaches the NO CHECKS gate below and exits 21 (#698). Unconditional on
  # mergeStateStatus: a BLOCKED PR reaches the NO CHECKS gate too unless --allow-no-checks is set.
  if [ -z "${total:-}" ]; then
    echo "checks unreadable (transient) — not merging this pass"; return 11
  fi
  # Stack gate BEFORE the red gate: on a blocked upper layer, "merge the layer
  # below first" is the actionable report, and its checks re-run on the
  # retargeted ref anyway once the lower layer lands.
  stack_gate; grc=$?
  [ "$grc" -ne 0 ] && return "$grc"
  # Empty rollup: CLEAN + 0 pending is ALSO true when there are no checks at
  # all. Refuse only where this repo demonstrably runs PR CI, so repos without
  # any CI are unaffected.
  if [ "${total:-0}" -eq 0 ] && [ "$ALLOW_NO_CHECKS" != 1 ] && repo_runs_pr_ci; then
    echo "NO CHECKS — this repo runs CI on pull requests, but this PR reports none."
    echo "  Either CI has not started yet, or the base branch has no required checks"
    echo "  (an intermediate chained/stacked PR). Not merging — re-run once checks"
    echo "  appear, or pass --allow-no-checks if this PR genuinely has no CI."
    return 21
  fi
  # Deliberately conservative: counts ADVISORY failures too (e.g. a
  # non-blocking dependency scan), so a PR the queue would accept can still
  # report RED here. Fail-safe by design — a human decides, not the script.
  if [ "${fails:-0}" -gt 0 ] && [ "${pend:-0}" -eq 0 ] && [ "$ms" != CLEAN ]; then
    echo "RED — failing checks (do NOT merge):"
    gh pr checks "$PR" --repo "$REPO" 2>/dev/null | grep -i fail || true
    return 20
  fi
  if [ "$ms" = CLEAN ] && [ "${pend:-1}" -eq 0 ]; then
    if [ "$DIRECT" = 1 ]; then
      # Staleness gate — DIRECT ONLY. A merge queue rebuilds each entry against
      # the current base, so queue mode reaches enqueue untouched. Unknown
      # (empty) proceeds; only a known non-zero behind-count stops the merge.
      bb="$(behind_by)"
      if [ -n "$bb" ] && [ "$bb" -gt 0 ] 2>/dev/null; then
        echo "STALE — $bb commit(s) behind $BRANCH (CLEAN only means no textual conflict)"
        if [ "$EXPECTED_HEAD_SET" = 1 ]; then
          # `gh pr update-branch` has no head guard, so a bound run uses the REST
          # form, which refuses when the head is no longer the reviewed one (#585).
          if bash "$GH_RETRY" -- api -X PUT "repos/$OWNER/$NAME/pulls/$PR/update-branch" \
               -f expected_head_sha="$EXPECTED_HEAD" >/dev/null 2>&1; then
            # The REST update returns 202 and creates the merge commit asynchronously (#590):
            # exit 25 only once the head has actually moved, or the re-review would cover the
            # old head and the next hand-off would get a second 25.
            upd_until=$((SECONDS + UPDATE_WAIT)); new_head=""
            # Under --watch the wait never outlives the watch budget (the loop below owns it).
            [ "$WATCH" -gt 0 ] && [ "$upd_until" -gt "$deadline" ] && upd_until="$deadline"
            # The effective bound is printed so a test can assert the clamp without timing it (#592).
            wait_left=$((upd_until - SECONDS)); [ "$wait_left" -lt 0 ] && wait_left=0
            echo "  waiting up to ${wait_left}s for the head to move" >&2
            while :; do
              new_head="$(pr_head)"
              [ -n "$new_head" ] && [ "$new_head" != "$EXPECTED_HEAD" ] && break
              new_head=""
              [ "$SECONDS" -ge "$upd_until" ] && break
              sleep "$UPDATE_POLL"
            done
            if [ -n "$new_head" ]; then
              echo "  branch updated — the head moved by design to $new_head: re-review the update (a merge commit, so a full review under take-it §6's Delta base rule), then re-run with the new head"
              return 25
            fi
            echo "  update requested, head not yet moved — re-run"
            return 11
          elif head_moved; then
            echo "HEAD MOVED — reviewed $EXPECTED_HEAD, the update was refused because the PR head changed (re-review, then re-run with the new head)"
            return 25
          else
            echo "  update-branch failed — update it by hand, then re-run" >&2
          fi
        elif bash "$GH_RETRY" -- pr update-branch "$PR" --repo "$REPO" >/dev/null 2>&1; then
          echo "  branch updated — checks re-run against $BRANCH; re-run to merge"
        else
          echo "  update-branch failed — update it by hand, then re-run" >&2
        fi
        return 11
      fi
      method="$(merge_method)"; mrc=$?
      case "$mrc" in
        0) ;;
        1) echo "NO MERGE METHOD — $REPO allows none of squash, merge or rebase; a human enables one in the repo settings"
           return 1 ;;
        *) echo "merge methods unreadable (transient) — not merging this pass"; return 11 ;;
      esac
      echo "CLEAN — direct merge (--$method --delete-branch)"
      # stdout is discarded and stderr kept (not /dev/null) so a failed call can name its cause (#629).
      direct_cause=""
      if [ "$EXPECTED_HEAD_SET" = 1 ]; then
        mg_err="$(bash "$GH_RETRY" -- pr merge "$PR" --repo "$REPO" "--$method" --delete-branch \
          --match-head-commit "$EXPECTED_HEAD" 2>&1 >/dev/null)"; mg_rc=$?
      else
        mg_err="$(bash "$GH_RETRY" -- pr merge "$PR" --repo "$REPO" "--$method" --delete-branch 2>&1 >/dev/null)"; mg_rc=$?
      fi
      # gh-retry's own log is for the operator, so it reaches stderr whether or not the call
      # finally succeeded (a retried transient error shows its retry lines).
      [ -n "$mg_err" ] && printf '%s\n' "$mg_err" >&2
      if [ "$mg_rc" -ne 0 ]; then
        if [ "$EXPECTED_HEAD_SET" = 1 ] && head_moved; then
          echo "HEAD MOVED — the bound merge was refused because the PR head changed (re-review, then re-run with the new head)"; return 25
        fi
        echo "  merge call failed (checking whether it took anyway)" >&2
        direct_cause="$(gh_cause "$mg_rc" "$mg_err")"
      fi
      sleep 5
      read -r st _ _ <<<"$(pr_state)"
      if [ "$st" = MERGED ]; then echo "  MERGED — tearing down"; teardown; return 0; fi
      # Printed only when the merge call itself failed: a call that succeeded but is not yet
      # MERGED prints only `merge not confirmed`, which is ordinary waiting (#629).
      [ -n "$direct_cause" ] && echo "DIRECT MERGE FAILED — $direct_cause (re-run, and if the next pass prints this again a human merges it)"
      echo "  merge not confirmed — re-run"; return 11
    fi
    # Eject budget (#718): after the DIRECT branch (which returned), so queue mode only.
    eject_gate; grc=$?
    [ "$grc" -ne 0 ] && return "$grc"
    echo "CLEAN — enqueuing (GraphQL enqueuePullRequest)"
    enqueue; erc=$?
    if [ "$erc" -eq 25 ]; then
      echo "HEAD MOVED — the bound enqueue was refused because the PR head changed (re-review, then re-run with the new head)"
      return 25
    fi
    [ "$erc" -eq 0 ] || echo "  enqueue call failed (checking whether it took anyway)" >&2
    bound_cause=""
    [ "$erc" -ne 0 ] && [ "$EXPECTED_HEAD_SET" = 1 ] && bound_cause="$ENQ_CAUSE"
    sleep 8
    read -r _ _ inq <<<"$(pr_state)"
    if [ "$inq" = "true" ]; then
      echo "  enqueued (isInMergeQueue=true)"; return 10
    else
      # A bound enqueue that keeps failing with the head unchanged returns the same 11 as
      # "checks pending"; this stable stdout line is what names it (#590).
      [ -n "$bound_cause" ] && echo "BOUND ENQUEUE FAILED — $bound_cause (no --auto fallback under --expected-head; re-run, and if the next pass prints this again a human enqueues or merges it)"
      echo "  enqueue not confirmed — re-run"; return 11
    fi
  fi
  # BLOCKED with every check green (#678): nothing pending or failing is the
  # cause, so GitHub's own refusal names it. Queue mode only; see BLOCKED WITH
  # GREEN CHECKS in the header for why --direct and other shapes stay WAITING.
  if [ "$ms" = BLOCKED ] && [ "$DIRECT" != 1 ] && [ "${pend:-1}" -eq 0 ] && [ "${fails:-1}" -eq 0 ]; then
    # A review that is still required needs no write to be named (#678): read it first.
    if ! rdec="$(review_decision)"; then
      echo "BLOCKED — reviewDecision unreadable (transient) — no enqueue attempt this pass; re-run"; return 11
    fi
    case "$rdec" in
      REVIEW_REQUIRED|CHANGES_REQUESTED)
        echo "BLOCKED BY GITHUB — review required (reviewDecision=$rdec) $REVIEW_RULE"
        return 26 ;;
    esac
    # The probe's enqueue can take: the same eject budget applies (#718).
    eject_gate; grc=$?
    [ "$grc" -ne 0 ] && return "$grc"
    echo "BLOCKED — all checks green, GitHub holds the PR; asking GitHub why (enqueue attempt)"
    PROBE=1; enqueue; erc=$?; PROBE=0
    if [ "$erc" -eq 25 ]; then
      echo "HEAD MOVED — the bound enqueue was refused because the PR head changed (re-review, then re-run with the new head)"
      return 25
    fi
    if [ "$erc" -eq 0 ]; then
      sleep 8
      read -r _ _ inq <<<"$(pr_state)"
      if [ "$inq" = "true" ]; then echo "  enqueued (isInMergeQueue=true)"; return 10; fi
      echo "  enqueue not confirmed — re-run"; return 11
    fi
    if [ "$ENQ_REFUSED" = 1 ]; then
      echo "BLOCKED BY GITHUB — $ENQ_CAUSE $BLOCKED_RULE"
      return 26
    fi
    echo "  blocked-PR enqueue attempt inconclusive (${ENQ_CAUSE:-no cause}) — re-run"
  fi
  echo "WAITING (checks pending: ${pend:-?}, fails: ${fails:-0})"; return 11
}

# Single-shot, or bounded watch (exits cleanly within the host's kill window).
deadline=$((SECONDS + WATCH))
while :; do
  out="$(advance)"; rc=$?
  printf '[%ds] %s\n' "$SECONDS" "$out"
  # 23 (blocked by a lower stack layer) is deliberately NOT terminal — it
  # clears on its own once the layer below merges. 24 needs a human, so it stops.
  # 25 (head moved) is terminal for THIS run: the caller must re-review first.
  # 27 (ejected for failed checks twice) is terminal: a re-run at the same head only reaches 27 again.
  case "$rc" in 0|1|20|22|24|25|26|27) exit "$rc" ;; esac    # terminal — stop
  [ "$WATCH" -le 0 ] && exit "$rc"               # single-shot
  [ "$SECONDS" -ge "$deadline" ] && { echo "[bounded-exit] still in-flight — re-run to resume"; exit "$rc"; }
  sleep "$POLL"
done
