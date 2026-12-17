#!/usr/bin/env bash
# test-poll-queue-eject.sh — pins poll-queue.sh's OPEN/isInMergeQueue:false
# disambiguation (issue #234).
#
# Why this exists: the race guard added in #60 anticipates the PR-STATE flip
# lagging the queue-entry removal, and disambiguates on the last
# RemovedFromMergeQueueEvent's reason. But the removal EVENT can lag too. On
# qr-ninja#847 a tick landed in the sub-second window where GraphQL answered
# `isInMergeQueue:false` with an EMPTY timeline for a PR that had merged
# cleanly that same second, and the fallback called it `ejected` — a terminal,
# loud verdict whose attached guidance points at eject recovery, i.e. at
# re-enqueueing something that has already landed.
#
# What makes it worth a gate rather than a memo is that it is wrong in BOTH
# directions at once: the human-facing line shouts EJECTED about a merge, and
# the final JSON says `"result":"ejected"` with no warning at all, so a
# coordinator branching on that JSON takes the recovery path silently. An empty
# timeline simply does not distinguish "never enqueued" from "the removal event
# has not materialised yet" — and the script already holds the disproof in
# QSTATES, which it was printing in the very line that got it wrong.
#
# Six properties are asserted about poll-queue.sh (part 7 below adds merge-shepherd.sh's
# --expected-head cases, #585, against a second stubbed `gh` beside this one; part 8
# adds merge-shepherd.sh's primary-checkout teardown cases, #615, #618 and #621, run against real scratch
# git repos; part 9 adds merge-shepherd.sh's --direct merge method, against part 7's stub):
# Part 11 adds the rate-limited-read cases (#698): a GraphQL error body on stdout is unreadable state (exit 11), never 25 or 21.
# Part 10 adds the BLOCKED-with-green-checks cases (#678): poll-queue.sh's `not-enqueued` result
# (case 4 below, plus its source guards) and merge-shepherd.sh's `BLOCKED BY GITHUB` line, exit 26.
# Parts 7 and 8's mutant helpers report a mutated copy that does not parse (`bash -n`, plus
# `ast.parse` of each `<<'PY'` heredoc) as not applied, and the `unapplied` fixtures prove that
# deleting either guard fails the gate (#630).
#
#   1. The lag case is NOT terminal: seen in the queue on an earlier tick, then
#      isInMergeQueue:false with an empty timeline, re-reads instead of
#      emitting a verdict — and keeps re-reading until the GLOBAL
#      POLL_MAX_TICKS ceiling stops it with exit 124 (undetermined). That
#      "runs to the ceiling" assertion is also how "no per-PR counter was
#      added" is enforced behaviourally: any per-PR fall-through would resolve
#      `ejected` before the ceiling and fail here.
#   2. The lag RESOLVES: once the removal event materialises with reason
#      "merged", the same PR terminates as `merged`. A non-terminal branch that
#      could never converge would be a hang, not a fix.
#   3. A genuine eject stays terminal and immediate: a removal event whose
#      reason is not "merged" still resolves `ejected` on the tick it appears.
#   4. A PR that truly never enqueued stays terminal and immediate: empty
#      QSTATES plus an empty timeline is `not-enqueued` (#678), no longer
#      `ejected`: it was never in the queue, so "eject recovery" is the wrong
#      advice. The --auto method-flag trap and a PR GitHub holds BLOCKED both
#      land here, and the new branch must not swallow the lag case.
#   5. #60's own case is untouched: reason "merged" resolves `merged`.
#   6. Source-level: exactly ONE assignment of `ejected` exists (a second one
#      is what a per-PR bounding counter would look like), and the two prose
#      call sites that documented the old two-way split — the header contract
#      and the operator guidance under EJECTED — no longer state it. Those
#      must-not-exist checks run against a WHITESPACE-FLATTENED copy of the
#      script, because both call sites are hard-wrapped comment/echo blocks and
#      a line-scoped grep for stale wording turns a re-wrap into a false PASS.
#
# Network-free: a PATH-shimmed mock `gh` serving recorded GraphQL payloads, one
# per call, from a scenario directory. poll-queue.sh's only other gh use is the
# repo lookup, which REPO= suppresses — so a machine with a real authenticated
# gh behaves exactly like CI, and any unexpected invocation makes the mock exit
# non-zero, which surfaces as a WARN line the passing scenarios refute.
#
# Wired into scripts/preflight.sh; run directly:
#   bash scripts/test-poll-queue-eject.sh
set -uo pipefail
export LC_ALL=C

REPO_ROOT="$(git rev-parse --show-toplevel 2>/dev/null)"
[ -z "$REPO_ROOT" ] && { echo "test-poll-queue-eject: not in a git repo" >&2; exit 1; }
cd "$REPO_ROOT" || exit 1

POLL="$REPO_ROOT/skills/pr-shepherd/scripts/poll-queue.sh"
[ -f "$POLL" ] || { echo "test-poll-queue-eject: $POLL not found" >&2; exit 1; }
command -v jq >/dev/null 2>&1 || { echo "test-poll-queue-eject: jq is required" >&2; exit 1; }

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
BIN="$WORK/bin"
mkdir -p "$BIN"

fail=0
ok() { echo "  ok    $1" >&2; }
bad() { echo "  FAIL  $1" >&2; fail=1; }

echo "poll-queue-eject tests (work: $WORK)" >&2

# --- the mock gh --------------------------------------------------------------
# poll-queue.sh makes exactly one kind of gh call per PR per tick: `gh api
# graphql … --jq .data.repository.pullRequest`, i.e. it expects the pullRequest
# object itself on stdout. The mock serves the Nth call from <scenario>/N.json,
# falling back to <scenario>/repeat.json once the recorded ticks run out.
cat >"$BIN/gh" <<'MOCK'
#!/usr/bin/env bash
case "${1:-}" in
    api)
        n=$(( $(cat "$MOCK_COUNTER") + 1 ))
        echo "$n" >"$MOCK_COUNTER"
        echo "graphql" >>"$MOCK_CALLS"
        f="$SCENARIO_DIR/$n.json"
        [ -f "$f" ] || f="$SCENARIO_DIR/repeat.json"
        [ -f "$f" ] || { echo "mock gh: no payload for call $n in $SCENARIO_DIR" >&2; exit 1; }
        cat "$f"
        ;;
    *) echo "mock gh: unhandled invocation: $*" >&2; exit 1 ;;
esac
MOCK
chmod +x "$BIN/gh"

# --- recorded payloads --------------------------------------------------------
# The three shapes the OPEN/false guard has to tell apart, plus the in-queue
# tick that is what populates QSTATES in the first place.
IN_QUEUE='{"state":"OPEN","isInMergeQueue":true,"mergeQueueEntry":{"state":"AWAITING_CHECKS","position":1},"timelineItems":{"nodes":[]}}'
GONE_NO_EVENT='{"state":"OPEN","isInMergeQueue":false,"mergeQueueEntry":null,"timelineItems":{"nodes":[]}}'
GONE_MERGED='{"state":"OPEN","isInMergeQueue":false,"mergeQueueEntry":null,"timelineItems":{"nodes":[{"reason":"merged"}]}}'
GONE_DEQUEUED='{"state":"OPEN","isInMergeQueue":false,"mergeQueueEntry":null,"timelineItems":{"nodes":[{"reason":"dequeued"}]}}'

scenario() { # <name> <payload> [payload ...]  — the last one also becomes repeat.json
    local dir="$WORK/scenario-$1" n=0 p=""
    shift
    mkdir -p "$dir"
    for p in "$@"; do
        n=$((n + 1))
        printf '%s\n' "$p" >"$dir/$n.json"
    done
    printf '%s\n' "$p" >"$dir/repeat.json"
    echo "$dir"
}

# --- runner + assertions ------------------------------------------------------
STDOUT=""
STDERR=""
STATUS=0
CALLS=0
run_poll() { # <scenario_dir> <max_ticks>
    local dir="$1" max="$2"
    echo 0 >"$WORK/counter"
    : >"$WORK/calls"
    PATH="$BIN:$PATH" \
    SCENARIO_DIR="$dir" MOCK_COUNTER="$WORK/counter" MOCK_CALLS="$WORK/calls" \
    REPO=mock-org/mock-repo POLL_INTERVAL=0 POLL_MAX_TICKS="$max" \
        bash "$POLL" 847 >"$WORK/stdout" 2>"$WORK/stderr"
    STATUS=$?
    STDOUT="$(cat "$WORK/stdout")"
    STDERR="$(cat "$WORK/stderr")"
    CALLS="$(grep -c . "$WORK/calls")"
}

dump() {
    printf '%s\n' "$STDERR" | sed 's/^/          | E /' >&2
    printf '%s\n' "$STDOUT" | sed 's/^/          | O /' >&2
}

expect_err() { # <label> <needle>
    if grep -qF -- "$2" <<<"$STDERR"; then ok "$1"; else bad "$1 — expected on stderr: $2"; dump; fi
}
refute_err() { # <label> <needle>
    if grep -qF -- "$2" <<<"$STDERR"; then bad "$1 — must NOT appear on stderr: $2"; dump; else ok "$1"; fi
}
expect_out() { # <label> <needle>
    if grep -qF -- "$2" <<<"$STDOUT"; then ok "$1"; else bad "$1 — expected on stdout: $2"; dump; fi
}
refute_out() { # <label> <needle>
    if grep -qF -- "$2" <<<"$STDOUT"; then bad "$1 — must NOT appear on stdout: $2"; dump; else ok "$1"; fi
}
expect_status() { # <label> <expected>
    if [ "$STATUS" = "$2" ]; then ok "$1 (exit $STATUS)"; else bad "$1 — exit $STATUS, expected $2"; dump; fi
}

# --- 1. the lag case is non-terminal and runs to the global ceiling -----------
# Tick 1 sees the PR in the queue (this is what fills QSTATES); every tick after
# that is the failing shape from #234 — entry gone, timeline still empty.
echo "1. removal-event lag stays non-terminal (issue #234)" >&2
D="$(scenario lag "$IN_QUEUE" "$GONE_NO_EVENT")"
run_poll "$D" 4
expect_status "unresolved run ends at the POLL_MAX_TICKS ceiling, not with a verdict" 124
expect_err "the lag is reported as a re-read" "queue entry gone, removal event not yet visible"
expect_err "  and it names the queue-entry state that disproves 'never enqueued'" "AWAITING_CHECKS"
refute_err "no EJECTED verdict for a PR that was seen in the queue" "EJECTED"
refute_out "no final JSON verdict either" '"result":"ejected"'
# The ceiling is the ONLY thing that stopped it: a per-PR counter with a
# fall-through would have resolved `ejected` before tick 4 (issue #234 decision).
expect_err "it kept re-reading all the way to the ceiling" "--- tick 4 / 4"
if [ "$CALLS" = "4" ]; then
    ok "one GraphQL read per tick, four ticks (no extra calls)"
else
    bad "expected 4 GraphQL reads, got $CALLS"
    dump
fi
refute_err "no gh call fell outside the mock's contract" "WARN:"

# --- 2. the lag resolves rather than hanging ---------------------------------
echo "2. once the removal event lands, the same PR terminates" >&2
D="$(scenario lag-resolves "$IN_QUEUE" "$GONE_NO_EVENT" "$GONE_MERGED")"
run_poll "$D" 8
expect_status "run completes normally" 0
expect_err "the intermediate tick re-read" "queue entry gone, removal event not yet visible"
expect_err "the PR resolves merged once the event materialises" 'removal reason "merged"'
expect_err "  terminal on the tick the event appeared" "--- all PRs terminal at tick 3 ---"
expect_out "final JSON reports merged" '"result":"merged"'
refute_out "final JSON never says ejected" '"result":"ejected"'

# --- 3. a genuine eject is still terminal and immediate ----------------------
echo "3. a real eject (removal event, reason not 'merged') still fires" >&2
D="$(scenario real-eject "$IN_QUEUE" "$GONE_DEQUEUED")"
run_poll "$D" 8
expect_status "run completes normally" 0
expect_err "EJECTED is reported" "EJECTED"
expect_err "  the reason is carried through" "removal reason: dequeued"
expect_err "  terminal on the tick the event appeared" "--- all PRs terminal at tick 2 ---"
expect_out "final JSON reports ejected" '"result":"ejected"'
expect_out "  and carries the last queue-entry state" '"queueEntryState":"AWAITING_CHECKS"'
refute_err "the eject is not softened into a re-read" "removal event not yet visible"

# --- 4. never enqueued is still terminal and immediate -----------------------
# The --auto method-flag trap: the enqueue never took, so the PR is OPEN,
# isInMergeQueue:false, timeline empty AND QSTATES empty. The new branch must
# not swallow this one — it is the case the loud verdict exists for.
echo "4. a PR that never enqueued is called immediately, as not-enqueued (#678)" >&2
D="$(scenario never-enqueued "$GONE_NO_EVENT")"
run_poll "$D" 8
expect_status "run completes normally" 0
expect_err "NOT ENQUEUED is reported" "NOT ENQUEUED"
expect_err "  and says the PR was not seen in the queue by this run" "not seen in the queue by this run"
expect_err "  and points at merge-shepherd's reason line, not at eject recovery" "BLOCKED BY GITHUB"
expect_err "  terminal on the very first tick" "--- all PRs terminal at tick 1 ---"
expect_out "final JSON reports not-enqueued" '"result":"not-enqueued"'
refute_out "  and never ejected" '"result":"ejected"'
refute_err "  and prints no EJECTED verdict" "EJECTED"
expect_out "  with a null queue-entry state" '"queueEntryState":null'
refute_err "not softened into a re-read" "removal event not yet visible"

# --- 5. #60's case is untouched ----------------------------------------------
echo "5. the #60 merged-but-state-not-flipped race still resolves merged" >&2
D="$(scenario merged-race "$IN_QUEUE" "$GONE_MERGED")"
run_poll "$D" 8
expect_status "run completes normally" 0
expect_err "MERGED is reported with the lagging-flip note" 'removal reason "merged"; PR-state flip lagging'
expect_out "final JSON reports merged" '"result":"merged"'
refute_err "no eject" "EJECTED"

# --- 6. source-level guards ---------------------------------------------------
echo "6. source-level shape and prose guards" >&2
ne_sites="$(grep -c 'RESULTS\[\$i\]="not-enqueued"' "$POLL")"
if [ "$ne_sites" = "1" ]; then ok "'not-enqueued' is assigned at exactly one site"
else bad "'not-enqueued' is assigned at $ne_sites sites in $POLL, expected 1"; fi
ejected_sites="$(grep -c 'RESULTS\[\$i\]="ejected"' "$POLL")"
if [ "$ejected_sites" = "1" ]; then
    ok "'ejected' is assigned at exactly one site"
else
    bad "'ejected' is assigned at $ejected_sites sites in $POLL — a second one is what a per-PR bounding counter looks like, and its fall-through verdict re-creates issue #234 on a merely slow timeline"
fi

# Both prose call sites are hard-wrapped, so a line-scoped grep would read a
# re-wrap as a removal. Flatten first: the question is whether the wording is
# still in the file at all, not which line it sits on.
FLAT="$WORK/poll-queue.flat"
tr '\n' ' ' <"$POLL" | tr -s ' \t' ' ' >"$FLAT"
refute_flat() { # <label> <needle>
    if grep -qF -- "$2" "$FLAT"; then
        bad "$1 — still present in $POLL: $2"
    else
        ok "$1"
    fi
}
expect_flat() { # <label> <needle>
    if grep -qF -- "$2" "$FLAT"; then ok "$1"; else bad "$1 — missing from $POLL: $2"; fi
}
refute_flat "header contract no longer collapses 'no event' into ejected" \
    'any other reason, or no event -> result "ejected"'
expect_flat "header contract documents the non-terminal third branch" \
    'no event, but seen in queue -> NOT terminal'
refute_flat "operator guidance no longer enumerates only two cases" \
    'Either the queue ejected it (merge_group failed on the rebased ref)'
expect_flat "operator guidance names the re-read case it no longer covers" \
    'stays non-terminal and re-reads (#234)'
refute_flat "header contract no longer calls a never-enqueued PR ejected" \
    'no event AND never in queue -> result "ejected"'
expect_flat "header contract names not-enqueued" \
    'result "not-enqueued"'
expect_flat "the eject guidance still warns against blind re-enqueue" \
    'Do NOT blindly'

# --- 7. merge-shepherd.sh --expected-head (issue #585) -----------------------
# The merge half of the same queue family. test-teardown-args.sh already pins
# merge-shepherd.sh's post-merge teardown() at source level; these cases are the
# first to EXECUTE the script, against a stubbed gh, and are scoped to
# --expected-head (the parse and validation, the head gate and exit 25, the
# bound writes and the re-read after a refused one, the bound --direct
# staleness update, --watch). They prove nothing about its other gates.
echo "7. merge-shepherd.sh --expected-head binds the merge to the reviewed commit (#585)" >&2
MS_SRC="$REPO_ROOT/skills/pr-shepherd/scripts"
H1="$(printf 'a%.0s' $(seq 1 40))"
H2="$(printf 'b%.0s' $(seq 1 40))"
H64="$(printf 'c%.0s' $(seq 1 64))"

MSBIN="$WORK/msbin"; mkdir -p "$MSBIN"
# A second mock gh, for the write path. It logs every argv to $MS_CALLS and
# answers by query text; `--jq` outputs are served already filtered. State
# transitions (enqueue -> in queue, squash merge -> MERGED) go through $MS_STATE
# so the script's own confirmation read agrees with what the mock was asked to do.
cat >"$MSBIN/gh" <<'MOCK'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$MS_CALLS"
all="$*"
# MS_RATELIMIT=1 (#698): every state/head/rollup READ answers gh's rate-limit error body on STDOUT and exits
# MS_RATELIMIT_RC (default 1; 0 models a body arriving with a success status). MS_HEAD_BODY does the same for
# the head read alone, exiting MS_HEAD_BODY_RC.
EH_EMPTY='{"data":{"repository":{"pullRequest":{"removed":{"nodes":[]},"commits":{"nodes":[]},"forces":{"nodes":[]}}}}}'
RLBODY='{"errors":[{"type":"RATE_LIMIT","code":"graphql_rate_limit","message":"API rate limit already exceeded for user ID 1."}]}'
if [ -n "${MS_HEAD_BODY:-}" ]; then
    case "$all" in *headRefOid*) printf '%s' "$RLBODY"; exit "${MS_HEAD_BODY_RC:-1}" ;; esac
fi
# MS_FAILSTATUS=state|head|checks|node: that read answers a well-shaped value but exits 1 (a failing status
# alone, so only the exit-status guard can refuse it). MS_NODE_BODY: the node-id read answers the error body.
if [ -n "${MS_FAILSTATUS:-}" ]; then
    case "$MS_FAILSTATUS:$all" in
        state:*isInMergeQueue*) cat "$MS_STATE"; exit 1 ;;
        head:*headRefOid*) echo "$MS_HEAD"; exit 1 ;;
        checks:*statusCheckRollup*) echo "${MS_CHECKS:-0 0 1}"; exit 1 ;;
        node:*"pullRequest(number:\$pr){ id }"*) echo "PR_node_1"; exit 1 ;;
    esac
fi
if [ -n "${MS_NODE_BODY:-}" ]; then
    case "$all" in *"pullRequest(number:\$pr){ id }"*) printf '%s' "$RLBODY"; exit "${MS_NODE_BODY_RC:-1}" ;; esac
fi
if [ -n "${MS_STATE_BODY:-}" ]; then
    case "$all" in *isInMergeQueue*) printf '%s' "$RLBODY"; exit "${MS_STATE_BODY_RC:-1}" ;; esac
fi
if [ -n "${MS_RATELIMIT:-}" ]; then
    case "$all" in
        *isInMergeQueue*|*headRefOid*|*statusCheckRollup*) printf '%s' "$RLBODY"; exit "${MS_RATELIMIT_RC:-1}" ;;
    esac
fi
case "$1" in
    api)
        case "$all" in
            # The eject-budget history read (#718). MS_HISTORY is the JSON it answers (default: no removals and no commits);
            # MS_HISTORY_RC is its exit status; MS_HISTORY_BODY=1 answers the rate-limit error body instead.
            *REMOVED_FROM_MERGE_QUEUE_EVENT*)
                [ -z "${MS_HISTORY_BODY:-}" ] || { printf '%s' "$RLBODY"; exit "${MS_HISTORY_RC:-1}"; }
                [ -z "${MS_HISTORY_EMPTY:-}" ] || exit "${MS_HISTORY_RC:-0}"
                printf '%s\n' "${MS_HISTORY:-$EH_EMPTY}"; exit "${MS_HISTORY_RC:-0}" ;;
            *update-branch*)      [ "${MS_UPDATE_RC:-0}" = 0 ] && { echo '{}'; exit 0; }; echo "update refused" >&2; exit 1 ;;
            *enqueuePullRequest*)
                # MS_LAG: the mutation succeeds but the queue entry is not visible yet (#592)
                if [ "${MS_ENQUEUE_RC:-0}" = 0 ]; then [ -n "${MS_LAG:-}" ] || echo "OPEN CLEAN true" >"$MS_STATE"; echo '{}'; exit 0; fi
                # MS_ENQUEUE_ERR_FIRST: the first attempt hits a transient error, later ones answer MS_ENQUEUE_ERR
                if [ -n "${MS_ENQUEUE_ERR_FIRST:-}" ] && [ ! -e "$MS_CALLS.enqfirst" ]; then
                    : >"$MS_CALLS.enqfirst"; printf '%s\n' "$MS_ENQUEUE_ERR_FIRST" >&2; exit 1
                fi
                # MS_ENQUEUE_JSON: gh api's real shape, a JSON body on stdout with no trailing newline, then `gh: <msg>` on stderr (#594)
                if [ -n "${MS_ENQUEUE_JSON:-}" ]; then printf '%s' "$MS_ENQUEUE_JSON"; printf 'gh: %s\n' "${MS_ENQUEUE_ERR:-enqueue refused}" >&2; exit "${MS_ENQUEUE_RC}"; fi
                printf '%s\n' "${MS_ENQUEUE_ERR:-enqueue refused}" >&2; exit "${MS_ENQUEUE_RC}" ;;
            *isInMergeQueue*)     cat "$MS_STATE" ;;
            *headRefOid*)         [ "${MS_HEAD_RC:-0}" = 0 ] || exit 1
                                  n=$(( $(cat "$MS_HEADCNT") + 1 )); echo "$n" >"$MS_HEADCNT"
                                  # a read that fails from the Nth on (the gate's own read still works)
                                  if [ -n "${MS_HEAD_FAIL_AT:-}" ] && [ "$n" -ge "$MS_HEAD_FAIL_AT" ]; then exit 1; fi
                                  if [ -n "${MS_MOVE_AT:-}" ] && [ "$n" -ge "$MS_MOVE_AT" ]; then echo "$MS_HEAD_LATER"; else echo "$MS_HEAD"; fi ;;
            *"pullRequest(number:\$pr){ id }"*) [ -n "${MS_NOID:-}" ] || echo "PR_node_1" ;;
            */stacks*)            echo "HTTP/2.0 404 Not Found"; exit 1 ;;
            */compare/*)          echo "${MS_BEHIND:-0}" ;;
            *) echo "mock gh: unhandled api: $all" >&2; exit 1 ;;
        esac ;;
    pr)
        case "$2" in
            # MS_CHECKS: "FAILS PENDING TOTAL" the rollup read answers (default one green check); MS_CHECKS_RC=1 fails that read.
            # MS_REVIEW: the PR's reviewDecision (default empty: none required); MS_REVIEW_RC=1 fails that read (#678).
            view)  case "$all" in
                       *reviewDecision*) [ "${MS_REVIEW_RC:-0}" = 0 ] || exit 1; echo "${MS_REVIEW:-}" ;;
                       *) [ "${MS_CHECKS_RC:-0}" = 0 ] || exit 1; echo "${MS_CHECKS:-0 0 1}" ;;
                   esac ;;
            update-branch) exit 0 ;;
            # MS_MERGE_TOOK_ANYWAY: the PR merges on GitHub but the call still exits non-zero (a failed local branch delete)
            # MS_MERGE_ERR_FIRST: the first merge call hits a transient error, later ones succeed, so gh-retry logs its
            # retry lines to stderr and the call still exits 0 (#636)
            merge) if [ -n "${MS_MERGE_ERR_FIRST:-}" ] && [ ! -e "$MS_CALLS.mergefirst" ]; then
                       : >"$MS_CALLS.mergefirst"; printf '%s\n' "$MS_MERGE_ERR_FIRST" >&2; exit 1
                   fi
                   if [ -n "${MS_MERGE_TOOK_ANYWAY:-}" ]; then echo "MERGED CLEAN false" >"$MS_STATE"; fi
                   if [ "${MS_MERGE_RC:-0}" != 0 ]; then printf '%s\n' "${MS_MERGE_ERR:-merge refused}" >&2; fi
                   if [ "${MS_MERGE_RC:-0}" = 0 ]; then
                       case "$all" in
                           # MS_MERGE_LAG: the merge call succeeds but the PR does not read MERGED yet (#629)
                           *" --squash "*|*" --merge "*|*" --rebase "*) [ -n "${MS_MERGE_LAG:-}" ] || echo "MERGED CLEAN false" >"$MS_STATE" ;;
                           *--auto*)   echo "OPEN CLEAN true" >"$MS_STATE" ;;
                       esac
                   fi
                   exit "${MS_MERGE_RC:-0}" ;;
            *) echo "mock gh: unhandled pr: $all" >&2; exit 1 ;;
        esac ;;
    repo)
        # Part 9: the allowed merge methods. Unlike the rest of this mock, the
        # script's own query is EXECUTED rather than answered by pattern: the repo
        # argument must be the one given, an unknown --json field is refused the way
        # gh refuses it, only the requested fields are present, and the script's
        # real --jq expression runs through jq. MS_METHODS is the three booleans
        # ("squash merge rebase", default all true). MS_METHODS_RAW, when set (even
        # to empty), is served verbatim instead: a malformed answer.
        case "$2" in
            view) set -- "${@:3}"; target="${1:-}"; json=""; jqx=""
                  while [ $# -gt 0 ]; do
                      case "$1" in --json) json="${2:-}"; shift 2 ;; --jq) jqx="${2:-}"; shift 2 ;; *) shift ;; esac
                  done
                  [ "$target" = mock-org/mock-repo ] || { echo "mock gh: repo view of '$target'" >&2; exit 1; }
                  [ "${MS_METHODS_RC:-0}" = 0 ] || exit 1
                  if [ -n "${MS_METHODS_RAW+x}" ]; then printf '%s\n' "$MS_METHODS_RAW"; exit 0; fi
                  for f in ${json//,/ }; do
                      case "$f" in squashMergeAllowed|mergeCommitAllowed|rebaseMergeAllowed) ;;
                          *) echo "Unknown JSON field: \"$f\"" >&2; exit 1 ;; esac
                  done
                  read -r s m r <<<"${MS_METHODS:-true true true}"
                  jq -n --argjson s "$s" --argjson m "$m" --argjson r "$r" --arg f "$json" \
                      '{squashMergeAllowed:$s, mergeCommitAllowed:$m, rebaseMergeAllowed:$r}
                       | with_entries(select(.key as $k | ($f | split(",")) | index($k)))' \
                      | jq -r "$jqx" ;;
            *) echo "mock gh: unhandled repo: $all" >&2; exit 1 ;;
        esac ;;
    *) echo "mock gh: unhandled: $all" >&2; exit 1 ;;
esac
MOCK
printf '#!/bin/sh\nexit 0\n' >"$MSBIN/sleep"
chmod +x "$MSBIN/gh" "$MSBIN/sleep"

MS_CALLS="$WORK/ms-calls"; MS_STATE="$WORK/ms-state"; MS_HEADCNT="$WORK/ms-headcnt"
MS_OUT=""; MS_RC=0
ms_run() { # <script> <head the PR reports> <args…>   (env MS_* passes through; MS_INIT_STATE seeds "STATE MERGESTATE INQUEUE")
    local script="$1" head="$2"; shift 2
    : >"$MS_CALLS"; echo "${MS_INIT_STATE:-OPEN CLEAN false}" >"$MS_STATE"; echo 0 >"$MS_HEADCNT"
    # GIT_DIR points nowhere, so the script finds no local checkout and skips
    # its teardown instead of touching this repo's.
    # MS_SPLIT=1 keeps stderr apart: MS_OUT is then stdout alone and MS_ERR is stderr alone,
    # so a case can tell which stream a line reached (#636). Otherwise both go to MS_OUT.
    MS_ERR=""
    if [ -n "${MS_SPLIT:-}" ]; then
        : >"$WORK/ms-stderr"
        MS_OUT="$(ms_exec "$script" "$head" "$@" 2>"$WORK/ms-stderr")"
        MS_RC=$?
        MS_ERR="$(cat "$WORK/ms-stderr")"
    else
        MS_OUT="$(ms_exec "$script" "$head" "$@" 2>&1)"
        MS_RC=$?
    fi
}
ms_exec() { # <script> <head> <args…> — one merge-shepherd run; the caller owns the redirections
    local script="$1" head="$2"; shift 2
    cd "$WORK" && PATH="$MSBIN:$PATH" MS_CALLS="$MS_CALLS" MS_STATE="$MS_STATE" MS_HEADCNT="$MS_HEADCNT" MS_HEAD="$head" \
        MERGE_SHEPHERD_UPDATE_WAIT="${MS_UPDATE_WAIT:-0}" MERGE_SHEPHERD_UPDATE_POLL="${MS_UPDATE_POLL:-0}" \
        GIT_DIR="$WORK/no-such-git-dir" bash "$script" 585 --repo mock-org/mock-repo "$@"
}
bline() { grep '^BOUND ENQUEUE FAILED' <<<"$MS_OUT" || true; }
ms_wrote() { grep -qE 'enqueuePullRequest|pr merge' "$MS_CALLS"; }
ms_any_call() { [ -s "$MS_CALLS" ]; }

# ms_suite <script> — appends a label to MS_FAILED for each case that does not hold.
ESC=$'\033'
MS_FAILED=""
ms_expect() { # <label> <condition rc: 0 holds>
    [ "$2" = 0 ] || MS_FAILED="$MS_FAILED|$1"
}
ms_rc() { # <label> <expected exit status of the last ms_run>
    [ "$MS_RC" = "$2" ] || MS_FAILED="$MS_FAILED|$1 (exit $MS_RC)"
}
MS_FAIL_FAST=0
ms_ff() { [ "${MS_FAIL_FAST:-0}" = 1 ] && [ -n "$MS_FAILED" ]; }
ms_suite() {
    local sc="$1" r
    MS_FAILED=""
    # no flag: unchanged — no head read, no expectedHeadOid, no --match-head-commit
    ms_run "$sc" "$H1"
    ms_rc "no flag: queue enqueues (exit 10)" 10
    ms_expect "no flag: no expectedHeadOid and no head read" "$(! grep -qE 'expectedHeadOid|headRefOid' "$MS_CALLS"; echo $?)"
    ms_ff && return 0
    ms_run "$sc" "$H1" --direct
    ms_rc "no flag: direct merges (exit 0)" 0
    ms_expect "no flag: direct merge carries no --match-head-commit" "$(! grep -q -- '--match-head-commit' "$MS_CALLS"; echo $?)"
    ms_ff && return 0
    # match: queue
    ms_run "$sc" "$H1" --expected-head "$H1"
    ms_rc "match: queue enqueues (exit 10)" 10
    ms_expect "match: a successful bound enqueue prints no BOUND ENQUEUE FAILED" "$(! grep -q 'BOUND ENQUEUE FAILED' <<<"$MS_OUT"; echo $?)"
    ms_expect "match: the mutation input carries expectedHeadOid" "$(grep -q 'expectedHeadOid:\$eho' "$MS_CALLS"; echo $?)"
    ms_expect "match: the mutation is given the reviewed id" "$(grep -q "eho=$H1" "$MS_CALLS"; echo $?)"
    ms_ff && return 0
    ms_run "$sc" "$H64" --expected-head "$H64"
    ms_rc "match: a 64-hex id is accepted" 10
    ms_ff && return 0
    # match: direct
    ms_run "$sc" "$H1" --direct --expected-head "$H1"
    ms_rc "match: direct merges (exit 0)" 0
    ms_expect "match: direct merge carries --match-head-commit" \
        "$(grep -qE "pr merge 585 .*--squash --delete-branch --match-head-commit $H1" "$MS_CALLS"; echo $?)"
    ms_ff && return 0
    # mismatch: queue and direct — exit 25, nothing written
    ms_run "$sc" "$H2" --expected-head "$H1"
    ms_rc "mismatch queue: exit 25" 25
    ms_expect "mismatch queue: no enqueue or merge call" "$(! ms_wrote; echo $?)"
    ms_expect "mismatch queue: says the head moved" "$(grep -q 'HEAD MOVED' <<<"$MS_OUT"; echo $?)"
    ms_ff && return 0
    ms_run "$sc" "$H2" --direct --expected-head "$H1"
    ms_rc "mismatch direct: exit 25" 25
    ms_expect "mismatch direct: no enqueue or merge call" "$(! ms_wrote; echo $?)"
    ms_ff && return 0
    # an unreadable head is a wait, never a merge
    MS_HEAD_RC=1 ms_run "$sc" "$H1" --expected-head "$H1"
    ms_rc "unreadable head: exit 11" 11
    ms_expect "unreadable head: no enqueue or merge call" "$(! ms_wrote; echo $?)"
    ms_ff && return 0
    # no flag, the --auto fallback: unbound, exactly as before
    MS_ENQUEUE_RC=1 ms_run "$sc" "$H1"
    ms_rc "no flag: fallback enqueues (exit 10)" 10
    ms_expect "no flag: the unbound fallback prints no BOUND ENQUEUE FAILED" "$(! grep -q 'BOUND ENQUEUE FAILED' <<<"$MS_OUT"; echo $?)"
    ms_ff && return 0
    MS_ENQUEUE_RC=1 MS_MERGE_RC=1 ms_run "$sc" "$H1"
    ms_rc "no flag: mutation and fallback both fail: exit 11" 11
    ms_expect "no flag: a failing unbound enqueue prints no BOUND ENQUEUE FAILED (the fallback owns it)" "$(! grep -q 'BOUND ENQUEUE FAILED' <<<"$MS_OUT"; echo $?)"
    ms_expect "no flag: fallback is a bare gh pr merge --auto" \
        "$(grep -qE 'pr merge 585 .*--auto( |$)' "$MS_CALLS" && ! grep -q -- '--match-head-commit' "$MS_CALLS"; echo $?)"
    ms_ff && return 0
    # a failing merge call is not confirmed (also keeps MS_MERGE_RC honest)
    MS_MERGE_RC=1 ms_run "$sc" "$H1" --direct
    ms_rc "no flag: a failed direct merge is not confirmed (exit 11)" 11
    ms_ff && return 0
    # a refused BOUND write: a moved head is 25 and the fallback is not tried
    MS_ENQUEUE_RC=1 MS_MOVE_AT=2 MS_HEAD_LATER="$H2" ms_run "$sc" "$H1" --expected-head "$H1"
    ms_rc "bound enqueue refused, head moved: exit 25" 25
    ms_expect "bound enqueue refused, head moved: the --auto fallback is not tried" "$(! grep -q 'pr merge' "$MS_CALLS"; echo $?)"
    ms_ff && return 0
    # #587: no armed state outlives a bound run. --match-head-commit is checked only when
    # auto-merge is ARMED, so a bound run never arms the --auto fallback: the mutation failing
    # (or the node id unresolved) is exit 11, with no `pr merge` call at all.
    MS_ENQUEUE_RC=1 ms_run "$sc" "$H1" --expected-head "$H1"
    ms_rc "bound enqueue refused, head unchanged: exit 11, retried next pass" 11
    # #590: that 11 is indistinguishable from "checks pending" without a stable stdout reason line
    ms_expect "bound enqueue refused, head unchanged: stdout names BOUND ENQUEUE FAILED and the cause" \
        "$(grep -q '^BOUND ENQUEUE FAILED — the enqueue mutation failed: .*the head is unchanged' <<<"$MS_OUT"; echo $?)"
    ms_expect "bound enqueue refused: the cause says refused, with gh's exit status and its first stderr line (#592)" \
        "$(grep -q '^BOUND ENQUEUE FAILED — .*refused (gh exit 1): enqueue refused; the head is unchanged' <<<"$MS_OUT"; echo $?)"
    ms_expect "bound enqueue refused: the line states the repeat rule's observable half (#592)" \
        "$(grep -q 're-run, and if the next pass prints this again a human enqueues or merges it)$' <<<"$MS_OUT"; echo $?)"
    ms_expect "bound enqueue refused: the line never says every appearance needs a human (#592)" \
        "$(! grep -q 'a human must enqueue or merge it' <<<"$MS_OUT"; echo $?)"
    ms_ff && return 0
    # #592: a gh-retry that ran out of attempts on transient errors is not a refusal
    MS_ENQUEUE_RC=1 MS_ENQUEUE_ERR="502 Bad Gateway" ms_run "$sc" "$H1" --expected-head "$H1"
    ms_rc "bound enqueue, retries exhausted: exit 11" 11
    ms_expect "bound enqueue, retries exhausted: the cause says retries ran out (gh-retry 124), not refused" \
        "$(grep -q '^BOUND ENQUEUE FAILED — .*retries ran out on transient errors (gh-retry 124); the head is unchanged' <<<"$MS_OUT" && ! grep -q '^BOUND ENQUEUE FAILED — .*refused (gh exit' <<<"$MS_OUT"; echo $?)"
    ms_ff && return 0
    # #592: the refusal text is one line of at most 200 characters, token-shaped strings masked
    long="$(printf 'x%.0s' $(seq 1 300))"
    MS_ENQUEUE_RC=4 MS_ENQUEUE_ERR="$(printf 'ghp_SECRET123 %s\nsecond line' "$long")" ms_run "$sc" "$H1" --expected-head "$H1"
    ms_expect "bound enqueue refused: the cause carries gh's own exit status (4)" "$(grep -q '^BOUND ENQUEUE FAILED — .*refused (gh exit 4): ' <<<"$MS_OUT"; echo $?)"
    ms_expect "bound enqueue refused: the stderr text is cut to at most 200 characters" \
        "$(grep -qE '^BOUND ENQUEUE FAILED.*x{150}' <<<"$MS_OUT" && ! grep -qE '^BOUND ENQUEUE FAILED.*x{201}' <<<"$MS_OUT"; echo $?)"
    ms_expect "bound enqueue refused: a token-shaped string is masked" "$(! grep -q 'SECRET123' <<<"$(bline)"; echo $?)"
    ms_ff && return 0
    MS_ENQUEUE_RC=4 MS_ENQUEUE_ERR="$(printf 'first line\nsecond line')" ms_run "$sc" "$H1" --expected-head "$H1"
    ms_expect "bound enqueue refused: only the first stderr line reaches the cause" \
        "$(grep -q 'refused (gh exit 4): first line; the head' <<<"$MS_OUT" && ! grep -q 'second line' <<<"$(bline)"; echo $?)"
    ms_ff && return 0
    # #592: the Bearer/token mask and the control-byte strip each have their own case
    MS_ENQUEUE_RC=4 MS_ENQUEUE_ERR="Authorization: Bearer abc123BEARER rejected" ms_run "$sc" "$H1" --expected-head "$H1"
    ms_expect "bound enqueue refused: a Bearer credential is masked in the cause" \
        "$(grep -q 'refused (gh exit 4): Authorization: Bearer \*\*\*' <<<"$(bline)" && ! grep -q 'abc123BEARER' <<<"$(bline)"; echo $?)"
    ms_ff && return 0
    MS_ENQUEUE_RC=4 MS_ENQUEUE_ERR="bad${ESC}[31mred" ms_run "$sc" "$H1" --expected-head "$H1"
    bl="$(bline)"
    ms_expect "bound enqueue refused: control bytes are stripped from the cause" \
        "$(case "$bl" in *"$ESC"*) echo 1 ;; *"refused (gh exit 4): bad[31mred"*) echo 0 ;; *) echo 1 ;; esac)"
    ms_ff && return 0
    # #592: a transient error before the refusal: gh-retry's own log line is not the cause, but still reaches stderr
    rm -f "$MS_CALLS.enqfirst"
    MS_ENQUEUE_RC=4 MS_ENQUEUE_ERR="Pull request is not mergeable" MS_ENQUEUE_ERR_FIRST="502 Bad Gateway" ms_run "$sc" "$H1" --expected-head "$H1"
    ms_expect "bound enqueue refused after a transient error: the cause is GitHub's reason, not gh-retry's log line" \
        "$(grep -q 'refused (gh exit 4): Pull request is not mergeable' <<<"$(bline)" && ! grep -q 'gh-retry\]' <<<"$(bline)"; echo $?)"
    ms_expect "bound enqueue refused after a transient error: gh-retry's log still reaches stderr" \
        "$(grep -q '^\[gh-retry\] attempt 1/5' <<<"$MS_OUT"; echo $?)"
    rm -f "$MS_CALLS.enqfirst"
    ms_ff && return 0
    # #594: gh's real shape is a JSON body on stdout (no trailing newline) then `gh: <msg>`; the cause carries the message
    MS_ENQUEUE_RC=1 MS_ENQUEUE_JSON='{"data":{"enqueuePullRequest":null},"errors":[{"type":"NOT_FOUND","message":"scaffold"}]}' MS_ENQUEUE_ERR="Pull request is not queueable" ms_run "$sc" "$H1" --expected-head "$H1"
    ms_expect "bound enqueue refused with a JSON body: the cause carries gh's message, not the JSON body (#594)" \
        "$(grep -q 'refused (gh exit 1): Pull request is not queueable; the head' <<<"$(bline)" && ! grep -q '{"data"' <<<"$(bline)"; echo $?)"
    ms_ff && return 0
    # #592: a mutation that SUCCEEDED but whose queue entry lags prints no BOUND ENQUEUE FAILED
    MS_LAG=1 ms_run "$sc" "$H1" --expected-head "$H1"
    ms_rc "bound enqueue succeeded, confirm lags: exit 11" 11
    ms_expect "bound enqueue succeeded, confirm lags: prints no BOUND ENQUEUE FAILED" "$(! grep -q 'BOUND ENQUEUE FAILED' <<<"$MS_OUT"; echo $?)"
    ms_expect "bound enqueue succeeded, confirm lags: says enqueue not confirmed — re-run" "$(grep -q 'enqueue not confirmed — re-run' <<<"$MS_OUT"; echo $?)"
    ms_expect "bound enqueue refused, head unchanged: no auto-merge armed (no pr merge call)" "$(! grep -q 'pr merge' "$MS_CALLS"; echo $?)"
    ms_ff && return 0
    MS_NOID=1 ms_run "$sc" "$H1" --expected-head "$H1"
    ms_rc "bound, node id unresolved: exit 11" 11
    ms_expect "bound, node id unresolved: stdout names BOUND ENQUEUE FAILED and the cause" \
        "$(grep -q '^BOUND ENQUEUE FAILED — the PR node id did not resolve' <<<"$MS_OUT"; echo $?)"
    ms_ff && return 0
    # a refused enqueue whose head re-read ALSO fails must not claim "unchanged" (#590 review)
    MS_ENQUEUE_RC=1 MS_HEAD_FAIL_AT=2 ms_run "$sc" "$H1" --expected-head "$H1"
    ms_rc "bound enqueue refused, head re-read fails: exit 11" 11
    ms_expect "bound enqueue refused, head re-read fails: says the head could not be re-read" \
        "$(grep -q '^BOUND ENQUEUE FAILED — .*the head could not be re-read' <<<"$MS_OUT"; echo $?)"
    ms_expect "bound enqueue refused, head re-read fails: never claims the head is unchanged" \
        "$(! grep -q 'head is unchanged' <<<"$MS_OUT"; echo $?)"
    ms_expect "bound, node id unresolved: no auto-merge armed (no pr merge call)" "$(! grep -q 'pr merge' "$MS_CALLS"; echo $?)"
    ms_ff && return 0
    # node id unresolved AND the head moves after the gate's read: no bound write was attempted, so this pass
    # does not re-read the head and answers 11; the NEXT pass's head gate (the PR now reports H2) answers 25.
    MS_NOID=1 MS_MOVE_AT=2 MS_HEAD_LATER="$H2" ms_run "$sc" "$H1" --expected-head "$H1"
    ms_rc "bound, node id unresolved, head moved after the gate: exit 11 (no write was attempted)" 11
    ms_expect "bound, node id unresolved, head moved: no auto-merge armed" "$(! grep -q 'pr merge' "$MS_CALLS"; echo $?)"
    ms_ff && return 0
    MS_NOID=1 ms_run "$sc" "$H2" --expected-head "$H1"
    ms_rc "bound, node id unresolved, next pass sees the moved head: exit 25" 25
    ms_expect "bound, next pass: nothing written" "$(! ms_wrote; echo $?)"
    ms_ff && return 0
    MS_NOID=1 ms_run "$sc" "$H1"
    ms_rc "no flag, node id unresolved: the --auto fallback still enqueues (exit 10)" 10
    ms_ff && return 0
    MS_MERGE_RC=1 MS_MOVE_AT=3 MS_HEAD_LATER="$H2" ms_run "$sc" "$H1" --direct --expected-head "$H1"
    ms_rc "bound direct merge refused, head moved: exit 25" 25
    ms_ff && return 0
    MS_MERGE_RC=1 ms_run "$sc" "$H1" --direct --expected-head "$H1"
    ms_rc "bound direct merge refused, head unchanged: exit 11 as before" 11
    ms_ff && return 0
    # the bound --direct staleness update
    # #590: the REST update is asynchronous (202), so 25 only once the head has actually moved.
    MS_BEHIND=3 MS_MOVE_AT=2 MS_HEAD_LATER="$H2" ms_run "$sc" "$H1" --direct --expected-head "$H1"
    ms_rc "stale + bound: update succeeds and the head moved, exit 25 (re-review the update; not 11, a re-run would only reach 25)" 25
    ms_expect "stale + bound: the 25 names the new head" "$(grep -q "to $H2" <<<"$MS_OUT"; echo $?)"
    ms_ff && return 0
    MS_BEHIND=3 ms_run "$sc" "$H1" --direct --expected-head "$H1"
    ms_rc "stale + bound: update accepted but the head never moves within the bound, exit 11" 11
    ms_expect "stale + bound: never moved: says update requested, head not yet moved" \
        "$(grep -q 'update requested, head not yet moved — re-run' <<<"$MS_OUT"; echo $?)"
    ms_expect "stale + bound: never moved: no merge call" "$(! grep -qE '^pr merge' "$MS_CALLS"; echo $?)"
    ms_ff && return 0
    # the wait env is validated before any PUT: a poll below 1 with a wait above 0 would spin
    MS_UPDATE_WAIT=5 MS_UPDATE_POLL=0 MS_BEHIND=3 ms_run "$sc" "$H1" --direct --expected-head "$H1"
    ms_rc "update wait above 0 with poll 0: refused, exit 1" 1
    ms_expect "update wait above 0 with poll 0: refused before ANY gh call (so before the PUT)" "$(! ms_any_call; echo $?)"
    ms_ff && return 0
    MS_UPDATE_WAIT=0 MS_UPDATE_POLL=0 MS_BEHIND=3 MS_MOVE_AT=2 MS_HEAD_LATER="$H2" ms_run "$sc" "$H1" --direct --expected-head "$H1"
    ms_rc "update wait 0 with poll 0 is allowed" 25
    ms_ff && return 0
    MS_UPDATE_WAIT=x MS_UPDATE_POLL=1 ms_run "$sc" "$H1" --direct --expected-head "$H1"
    ms_rc "a non-numeric update wait: refused, exit 1" 1
    ms_ff && return 0
    # "08" is invalid octal to bash arithmetic: it must read as 8
    MS_UPDATE_WAIT=08 MS_UPDATE_POLL=01 MS_BEHIND=3 MS_MOVE_AT=2 MS_HEAD_LATER="$H2" ms_run "$sc" "$H1" --direct --expected-head "$H1"
    ms_rc "update wait 08 and poll 01 are read as decimal (accepted, head moved: exit 25)" 25
    ms_ff && return 0
    # under --watch the wait is clamped to the watch budget. The case compares the bound the script PRINTS
    # against the watch budget (5) while the configured wait is 30. The stub moves the head on the first
    # poll, so neither the real run nor a mutant waits; the printed bound is floored at 0 by the script.
    # The assertion is 0 <= bound <= 5, which a slow runner cannot push out of range (a clamped bound can
    # only shrink with elapsed time, and the unclamped mutant prints about 30).
    MS_UPDATE_WAIT=30 MS_UPDATE_POLL=1 MS_BEHIND=3 MS_MOVE_AT=2 MS_HEAD_LATER="$H2" ms_run "$sc" "$H1" --direct --expected-head "$H1" --watch 5 --poll 0
    wbound="$(sed -n 's/^  waiting up to \([0-9][0-9]*\)s for the head to move$/\1/p' <<<"$MS_OUT" | sed -n 1p)"
    ms_expect "watch: the update wait is clamped to the watch budget (printed bound is between 0 and 5)" \
        "$(if [ -n "$wbound" ] && [ "$wbound" -ge 0 ] && [ "$wbound" -le 5 ]; then echo 0; else echo 1; fi)"
    ms_expect "watch: a clamped wait whose head moves still exits 25" "$(if [ "$MS_RC" = 25 ]; then echo 0; else echo 1; fi)"
    ms_ff && return 0
    MS_BEHIND=3 MS_MOVE_AT=2 MS_HEAD_LATER="$H2" ms_run "$sc" "$H1" --direct --expected-head "$H1"
    ms_expect "stale + bound: says the head moved by design" "$(grep -q 'moved by design' <<<"$MS_OUT"; echo $?)"
    ms_expect "stale + bound: REST update carries expected_head_sha" "$(grep -q "update-branch -f expected_head_sha=$H1" "$MS_CALLS"; echo $?)"
    ms_expect "stale + bound: no unbound gh pr update-branch and no merge" "$(! grep -qE '^pr (update-branch|merge)' "$MS_CALLS"; echo $?)"
    ms_ff && return 0
    MS_BEHIND=3 MS_UPDATE_RC=1 MS_MOVE_AT=3 MS_HEAD_LATER="$H2" ms_run "$sc" "$H1" --direct --expected-head "$H1"
    ms_rc "stale + bound: update refused, head moved: exit 25" 25
    ms_ff && return 0
    MS_BEHIND=3 MS_UPDATE_RC=1 ms_run "$sc" "$H1" --direct --expected-head "$H1"
    ms_rc "stale + bound: update refused, head unchanged: exit 11" 11
    ms_expect "stale + bound: update refused, head unchanged: update it by hand" "$(grep -q 'update it by hand' <<<"$MS_OUT"; echo $?)"
    ms_ff && return 0
    MS_BEHIND=3 ms_run "$sc" "$H1" --direct
    ms_rc "stale + no flag: unchanged, exit 11" 11
    ms_expect "stale + no flag: uses gh pr update-branch, not the REST form" \
        "$(grep -q '^pr update-branch' "$MS_CALLS" && ! grep -q 'expected_head_sha' "$MS_CALLS"; echo $?)"
    ms_ff && return 0
    # 25 is terminal under --watch (not re-polled)
    ms_run "$sc" "$H2" --expected-head "$H1" --watch 1 --poll 0
    ms_expect "watch: exit 25 ends the loop" "$([ "$MS_RC" = 25 ] && ! grep -q 'bounded-exit' <<<"$MS_OUT"; echo $?)"
    ms_ff && return 0
    # malformed ids: exit 1 before ANY gh call
    for r in "" HEAD main abc123 "${H1}0" "${H1:0:39}" "$(printf 'A%.0s' $(seq 1 40))" "-x" "${H1:0:39}g"; do
        ms_run "$sc" "$H1" --expected-head "$r"
        ms_rc "malformed '$r': exit 1" 1
        ms_expect "malformed '$r': refused before any gh call" "$(! ms_any_call; echo $?)"
        ms_ff && return 0
    done
    ms_run "$sc" "$H1" --expected-head
    ms_expect "missing value: exit 1 before any gh call" "$([ "$MS_RC" = 1 ] && ! ms_any_call; echo $?)"
    ms_ff && return 0
    # Timed wait cases run last so fast-failing mutants do not sit through real sleeps.
    MS_UPDATE_WAIT=2 MS_UPDATE_POLL=1 MS_BEHIND=3 ms_run "$sc" "$H1" --direct --expected-head "$H1" --watch 1 --poll 0
    ms_expect "watch: an unmoved head under the clamp still exits through the bounded watch (11)" \
        "$([ "$MS_RC" = 11 ] && grep -q 'bounded-exit' <<<"$MS_OUT"; echo $?)"
    ms_ff && return 0
    MS_UPDATE_WAIT=2 MS_UPDATE_POLL=1 MS_BEHIND=3 MS_MOVE_AT=4 MS_HEAD_LATER="$H2" ms_run "$sc" "$H1" --direct --expected-head "$H1"
    ms_rc "stale + bound: the head moves on a later read within the bound: exit 25" 25
}

ms_suite "$MS_SRC/merge-shepherd.sh"
if [ -z "$MS_FAILED" ]; then ok "merge-shepherd --expected-head: every committed case holds"
else bad "merge-shepherd --expected-head cases failed:$MS_FAILED"; fi

# Mutants: each changes one construct in a COPY (with its siblings) and the same
# suite must then fail. A mutant that does not apply, or that leaves the suite
# green, is a vacuous case.
# Under preflight's bash 3.2 pass (PREFLIGHT_BASH32_PASS=1, issue #690) every mutation section is
# skipped: the pass exists to run poll-queue.sh and merge-shepherd.sh under 3.2, the unmutated cases do
# that, and the mutants prove this gate's own cases, which the plain run already ran. Pinned by
# test-preflight-wiring.sh (each helper's first line is the guard).
if [ "${PREFLIGHT_BASH32_PASS:-}" = 1 ]; then echo "SKIPPED  every mutation section below: the bash 3.2 pass runs the unmutated cases only (the plain run runs the mutants)" >&2; fi
MUT="$WORK/ms-mut"; mkdir -p "$MUT"
# mutant_parses <file>: does a mutated copy still parse? A copy that does not fails every
# case whatever the cases check, so it would "fail the suite" while proving nothing about
# the construct it changed (#630). `bash -n` reads the file; a script that embeds a Python
# heredoc (checkout-guard.sh's `exec python3 -I - "$@" <<'PY'`) hides its logic from
# `bash -n` as a string, so the text between each `<<'PY'` opener and the closing `PY` line
# is also parsed as Python. An opener with no closing line does not parse.
mutant_parses() {
    bash -n "$1" 2>/dev/null || return 1
    python3 -I -c '
import ast, sys
lines = open(sys.argv[1]).read().split("\n")
i = 0
while i < len(lines):
    if lines[i].rstrip().endswith("<<\x27PY\x27"):
        j = i + 1
        while j < len(lines) and lines[j] != "PY":
            j += 1
        if j == len(lines):
            sys.exit(1)
        ast.parse("\n".join(lines[i + 1:j]))
        i = j
    i += 1
' "$1" 2>/dev/null
}
# Proof the parse guards are real (#630): run a helper on a replacement that applies but
# leaves the copy unparseable, with ok/bad swapped for recorders in a subshell so the
# deliberate failure cannot fail this gate. Deleting a guard makes the helper run its suite
# (it then says "fails the suite" or "passes the suite", neither of which is the parse report)
# and the case below fails.
unapplied() { # <label> <helper + args...>: the helper must report the copy as not parsing
    [ "${PREFLIGHT_BASH32_PASS:-}" = 1 ] && return 0   # the 3.2 pass runs the unmutated cases only (#690)
    local label="$1" out; shift
    out="$( ok() { echo "OK: $1"; }; bad() { echo "BAD: $1"; }; "$@" 2>&1 )"
    if [[ "$out" == "BAD: "*"the mutated copy does not parse)" ]]; then
        ok "$label: an unparseable replacement is reported as not applied"
    else bad "$label: an unparseable replacement was not reported as not applied (got: ${out:-nothing})"; fi
}
ms_mutant() { # <label> <old text, must occur once> <new text>
    [ "${PREFLIGHT_BASH32_PASS:-}" = 1 ] && return 0   # the 3.2 pass runs the unmutated cases only (#690)
    local label="$1" d="$MUT/$1"
    rm -rf "$d"; mkdir -p "$d"; cp "$MS_SRC"/*.sh "$d/"
    if ! python3 -I -c '
import sys
p, old, new = sys.argv[1:4]
s = open(p).read()
if s.count(old) != 1:
    sys.exit(1)
open(p, "w").write(s.replace(old, new))
' "$d/merge-shepherd.sh" "$2" "$3"; then
        bad "merge-shepherd mutant '$label' did not apply (its anchor moved)"; return
    fi
    if ! mutant_parses "$d/merge-shepherd.sh"; then
        bad "merge-shepherd mutant '$label' did not apply (the mutated copy does not parse)"; return
    fi
    MS_FAIL_FAST=1 ms_suite "$d/merge-shepherd.sh"
    if [ -n "$MS_FAILED" ]; then ok "merge-shepherd mutant '$label' fails the suite"
    else bad "merge-shepherd mutant '$label' passes the suite — its case is vacuous"; fi
}
unapplied "ms_mutant" ms_mutant proof-unparseable '[ "$live_head" != "$EXPECTED_HEAD" ]' '"never closed'
ms_mutant no-mismatch-gate '[ "$live_head" != "$EXPECTED_HEAD" ]' 'false'
ms_mutant no-unreadable-gate 'if [ -z "$live_head" ]; then' 'if false; then'
ms_mutant no-expectedHeadOid-field 'enqueuePullRequest(input:{pullRequestId:$prid,expectedHeadOid:$eho})' 'enqueuePullRequest(input:{pullRequestId:$prid})'
ms_mutant empty-expectedHeadOid-value '-f eho="$EXPECTED_HEAD"' '-f eho=""'
ms_mutant bound-run-arms-auto-fallback 'under --expected-head; re-run" >&2
    return 1' 'under --expected-head; re-run" >&2
    bash "$GH_RETRY" -- pr merge "$PR" --repo "$REPO" --auto --match-head-commit "$EXPECTED_HEAD" >/dev/null && return 0
    return 1'
ms_mutant no-match-on-direct '          --match-head-commit "$EXPECTED_HEAD" 2>&1 >/dev/null)"; mg_rc=$?' '          2>&1 >/dev/null)"; mg_rc=$?'
ms_mutant no-charset-check '*[!0-9a-f]*) echo' 'NEVER) echo'
ms_mutant no-length-check '40|64) : ;;' '*) : ;;'
ms_mutant 25-not-terminal '0|1|20|22|24|25|26|27) exit' '0|1|20|22|24|26|27) exit'
ms_mutant empty-value-runs-unbound 'EXPECTED_HEAD="$2"; EXPECTED_HEAD_SET=1; shift 2' '[ -n "$2" ] && EXPECTED_HEAD_SET=1; EXPECTED_HEAD="$2"; shift 2'
ms_mutant no-moved-check-after-bound-enqueue '      elif [ "$refused_head" != "$EXPECTED_HEAD" ]; then
        return 25' '      elif false; then
        return 25'
ms_mutant no-moved-check-after-bound-direct 'if [ "$EXPECTED_HEAD_SET" = 1 ] && head_moved; then' 'if false; then'
ms_mutant noid-path-rereads-head 'under --expected-head; re-run" >&2
    return 1' 'under --expected-head; re-run" >&2
    head_moved && return 25
    return 1'
ms_mutant bound-update-exits-11 'then re-run with the new head"
              return 25' 'then re-run with the new head"
              return 11'
ms_mutant no-expected-sha-on-update '-f expected_head_sha="$EXPECTED_HEAD"' '-f expected_head_sha=""'
ms_mutant no-moved-check-after-refused-update 'elif head_moved; then
            echo "HEAD MOVED — reviewed' 'elif false; then
            echo "HEAD MOVED — reviewed'
ms_mutant update-wait-loop-removed '              [ -n "$new_head" ] && [ "$new_head" != "$EXPECTED_HEAD" ] && break' '              break'
ms_mutant bound-failed-line-claims-unchanged-on-failed-read 'if [ -z "$refused_head" ]; then' 'if false; then'
ms_mutant no-poll-floor 'if [ "$UPDATE_WAIT" -gt 0 ] && [ "$UPDATE_POLL" -lt 1 ]; then' 'if false; then'
ms_mutant no-octal-normalisation 'UPDATE_WAIT=$((10#$UPDATE_WAIT)); UPDATE_POLL=$((10#$UPDATE_POLL))' 'UPDATE_WAIT=$((UPDATE_WAIT)); UPDATE_POLL=$((UPDATE_POLL))'
ms_mutant no-watch-clamp '[ "$WATCH" -gt 0 ] && [ "$upd_until" -gt "$deadline" ] && upd_until="$deadline"' ':'
ms_mutant update-25-without-waiting-for-the-head 'if [ -n "$new_head" ]; then' 'if true; then'
ms_mutant update-never-moved-exits-25 'echo "  update requested, head not yet moved — re-run"
            return 11' 'echo "  update requested, head not yet moved — re-run"
            return 25'
ms_mutant no-bound-enqueue-failed-line '      [ -n "$bound_cause" ] && echo "BOUND ENQUEUE FAILED' '      false && echo "BOUND ENQUEUE FAILED'
ms_mutant bound-failed-line-on-unbound-run '[ "$erc" -ne 0 ] && [ "$EXPECTED_HEAD_SET" = 1 ] && bound_cause="$ENQ_CAUSE"' '[ "$erc" -ne 0 ] && bound_cause="${ENQ_CAUSE:-x}"'
ms_mutant lagged-success-prints-bound-failed '[ "$erc" -ne 0 ] && [ "$EXPECTED_HEAD_SET" = 1 ] && bound_cause="$ENQ_CAUSE"' '[ "$EXPECTED_HEAD_SET" = 1 ] && bound_cause="${ENQ_CAUSE:-the mutation lagged}"'
ms_mutant cause-drops-retry-exhaustion 'if [ "$enq_rc" -eq 124 ]; then' 'if false; then'
ms_mutant cause-drops-gh-exit-status 'echo "refused (gh exit $enq_rc): $enq_line"' 'echo "refused: $enq_line"'
ms_mutant cause-drops-gh-prefix-extraction 'case "$enq_body" in *'"'"'gh: '"'"'*) enq_body="${enq_body##*gh: }" ;; esac' ':'
ms_mutant cause-stderr-uncut ' | cut -c1-200)"' ')"'
ms_mutant cause-keeps-gh-retry-log "grep -v '^\\[gh-retry\\]' <<<\"\$enq_err\" || true" 'printf "%s" "$enq_err"'
ms_mutant cause-gh-retry-log-swallowed '[ -n "$enq_err" ] && printf '"'"'%s\n'"'"' "$enq_err" >&2' ':'
ms_mutant cause-bearer-unmasked "; s/([Bb]earer|[Tt]oken) +[^ ]+/\\1 ***/g'" "'"
ms_mutant cause-control-bytes-kept "LC_ALL=C tr -d '\\000-\\037\\177'" 'cat'
ms_mutant cause-stderr-unmasked 's/(gh[pousr]_|github_pat_)[A-Za-z0-9_]+/\1***/g; ' ''
ms_mutant cause-stderr-multiline "sed -n '/./{p;q;}' <<<" 'cat <<<'
ms_mutant head-read-without-flag 'if [ "$EXPECTED_HEAD_SET" = 1 ]; then
    live_head' 'if true; then
    live_head'

# --- 8. merge-shepherd.sh teardown leaves an unrelated primary checkout (#615) --
# Executes teardown() against real scratch repos (local bare origin) and a stubbed
# gh that reports the PR MERGED. Not test-teardown-args.sh's #560: that is teardown.sh,
# a different script; this function lives in merge-shepherd.sh and this file is
# the gate that already executes that script. Shapes caught: primary on an unrelated
# branch (KEEP, unmoved), on the PR's head (switched + ff), on the default branch
# (ff), on the default branch with a same-named tag (ff), detached (switched + ff),
# the default and detached paths making no `gh pr view` call, PR head read failing,
# empty, or noisy (KEEP, and the KEEP reason says the head was unreadable), HEAD
# unreadable (KEEP), and #615's own scenario end to end: a real linked worktree on a
# worktree-agent-* branch torn down while the primary holds an unrelated branch.
# A relative --worktree is the caller's path: naming nothing from the caller's cwd it
# removes nothing, though the primary has a live worktree at that path (the live
# worktree, its uncommitted file and its isolation branch all survive); naming a sibling
# through .. it is honoured; already gone, it still names the isolation branch; and
# `.` names it from the real directory rather than from ".".
# #618/#621: a primary with a git operation under way (mid-bisect, mid-rebase) is KEPT whether it is
# detached, on the default branch or on the PR's head branch: HEAD unmoved, main not
# fast-forwarded, a KEEP line naming the operation; a primary with none is still switched and
# ff'd. The check runs ahead of the three arms (mutants op-check-detached-only,
# op-check-skips-default and op-check-skips-pr-head are the old shape and each must fail at its
# own case). The marker list is a copy of teardown.sh's worktree_op_in_progress list and a case
# fails if the two differ; checkout-guard.sh's no_git_operation() holds a third copy, in Python, pinned the
# same way with `index.lock` its one deliberate extra, which is filtered out of the comparison and
# so asserted present by its own case (a mutant per file drops `sequencer`; one more drops
# `index.lock` from the guard). The
# detached mid-bisect and mid-rebase fixtures are real: a
# bisect at a genuine midpoint and a `git rebase -i` stopped at `break` with a clean tree. The
# attached ones are `git bisect start` on main and on the PR's head branch (no midpoint, which
# is the shape the issue measured), plus a bare sequencer marker on main. The
# rebase stops at `break` rather than on a conflict because a conflict makes git refuse the ff
# by itself, so only the script's own KEEP holds HEAD here. Since #621 a second guard also
# holds it: git refuses `switch` mid-rebase and the post-switch check then skips the ff, so the
# HEAD assertion alone no longer tells the KEEP from that check. Mutant detached-op-ignored
# therefore must fail at this case's KEEP-line assertion, and mutant keep-line-still-ffs-detached
# (prints KEEP, then reconciles) at the mid-bisect case, where the switch is allowed. An unreadable git dir (a shim fails
# `rev-parse --absolute-git-dir`) is KEPT. Not covered: the merge, cherry-pick and revert
# markers individually.
# #621: after `git switch` the primary must be on the default branch (the full ref, read again),
# else the ff and the closing line are skipped and `ff reconcile skipped` prints. Fixtures: a
# tracked file that exists on the PR's head and not on main, left modified, so the switch is
# refused. Cases: from the PR's head and from a detached HEAD (squash-merged: nothing moves, no
# `main @` line), and from a PR head that is an ancestor of origin/main (the PR branch is not
# fast-forwarded). A shim that makes every `symbolic-ref -q HEAD` after the first fail covers the
# unreadable-HEAD-after-the-switch fail-closed. Mutants: closing-line-unconditional (prints the
# closing line after a refused switch) must fail at the squash-merged case, ff-unconditional (runs
# the ff after a refused switch) at the ancestor case, and after-switch-unreadable-trusted at the
# shim case.
echo "8. merge-shepherd.sh teardown only moves a primary checkout that is the PR's, default or idle-detached (#615, #618, #621)" >&2
T8="$WORK/t8"; mkdir -p "$T8/bin"
cat >"$T8/bin/gh" <<'MOCK'
#!/usr/bin/env bash
all="$*"
printf '%s\n' "$all" >>"$T8_CALLS"
case "$1" in
    api) case "$all" in
             *isInMergeQueue*) echo "MERGED CLEAN false" ;;
             *) echo "mock gh: unhandled api: $all" >&2; exit 1 ;;
         esac ;;
    pr)  case "$2" in
             view) [ "${T8_HEAD_RC:-0}" = 0 ] || exit 1
                   printf '%s\n' "${T8_HEAD:-}"
                   [ -z "${T8_NOISE:-}" ] || echo "warning: noisy stderr" >&2 ;;
             *) exit 1 ;;
         esac ;;
    *) echo "mock gh: unhandled: $all" >&2; exit 1 ;;
esac
MOCK
chmod +x "$T8/bin/gh"
mkdir -p "$T8/gitshim"; REAL_GIT="$(command -v git)"
cat >"$T8/gitshim/git" <<SHIM
#!/usr/bin/env bash
case " \$* " in *" symbolic-ref -q HEAD "*) exit 128 ;; esac
exec "$REAL_GIT" "\$@"
SHIM
chmod +x "$T8/gitshim/git"
mkdir -p "$T8/gitshim2"
cat >"$T8/gitshim2/git" <<SHIM
#!/usr/bin/env bash
case " \$* " in *" rev-parse --absolute-git-dir "*) exit 128 ;; esac
exec "$REAL_GIT" "\$@"
SHIM
chmod +x "$T8/gitshim2/git"
# fails every `symbolic-ref -q HEAD` after the first: the read before the switch works, the one after it does not
mkdir -p "$T8/gitshim3"
cat >"$T8/gitshim3/git" <<SHIM
#!/usr/bin/env bash
case " \$* " in *" symbolic-ref -q HEAD "*)
    n=\$(cat "$T8/shim3.n" 2>/dev/null || echo 0); echo \$((n+1)) >"$T8/shim3.n"
    [ "\$n" -ge 1 ] && exit 128 ;;
esac
exec "$REAL_GIT" "\$@"
SHIM
chmod +x "$T8/gitshim3/git"
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
t8_git() { git -c user.name=t -c user.email=t@example.invalid "$@"; }
t8_mk() { # <name> -> repo with origin/main one commit ahead of the local main
    local d="$T8/$T8_N-$1" o="$T8/$T8_N-$1-origin.git"
    if [ ! -d "$T8/tmpl-origin.git" ]; then
        git init -q --bare -b main "$T8/tmpl-origin.git"
        git init -q -b main "$T8/tmpl-repo"
        t8_git -C "$T8/tmpl-repo" commit -q --allow-empty -m base
        git -C "$T8/tmpl-repo" remote add origin "$T8/tmpl-origin.git"; git -C "$T8/tmpl-repo" push -q -u origin main
        git -C "$T8/tmpl-repo" symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/main
        t8_git -C "$T8/tmpl-repo" switch -q -c feat/pr
        t8_git -C "$T8/tmpl-repo" switch -q -c feat/other main
        git clone -q "$T8/tmpl-origin.git" "$T8/tmpl-up"
        t8_git -C "$T8/tmpl-up" commit -q --allow-empty -m squash-merge
        git -C "$T8/tmpl-up" push -q origin main
    fi
    cp -R "$T8/tmpl-origin.git" "$o"
    cp -R "$T8/tmpl-repo" "$d"
    git -C "$d" remote set-url origin "$o"
    if [ "$1" = rc ]; then
        cp -R "$T8/tmpl-up" "$T8/$T8_N-$1-up"
        git -C "$T8/$T8_N-$1-up" remote set-url origin "$o"
    fi
    echo "$d"
}
T8_OUT=""; T8_N=0; T8_CALLS="$T8/calls"
t8_run() { # <repo> [extra merge-shepherd args] -- env T8_HEAD / T8_HEAD_RC / T8_NOISE pass through
    local d="$1"; shift
    : >"$T8_CALLS"
    T8_OUT="$(cd "${T8_CWD:-$d}" && PATH="$T8/bin:$PATH" T8_CALLS="$T8_CALLS" bash "$MS_SRC/merge-shepherd.sh" 977 --repo mock-org/mock-repo "$@" 2>&1)"
    T8_RC=$?
}
t8_cur() { local r; r="$(git -C "$1" symbolic-ref -q HEAD)" && echo "${r#refs/heads/}" || echo DETACHED; }
# compares to the remote's own main (ls-remote), not origin/main, which is stale until a fetch
t8_mains() { [ "$(git -C "$1" rev-parse refs/heads/main)" = "$(git -C "$1" ls-remote origin refs/heads/main | cut -f1)" ]; }
t8_viewed() { grep -q '^pr view' "$T8_CALLS"; }
# the op-marker list on a `for f in ... ; do` line, sorted; and checkout-guard.sh's no_git_operation() tuple minus its one extra
t8_list_sh() { sed -n 's/.*for f in \(.*\); do.*/\1/p' "$1" | head -1 | tr ' ' '\n' | sort | paste -sd' ' -; }
# exits 0 only when no_git_operation()'s tuple still names index.lock, the one extra the list comparison filters out
t8_guard_has_lock() {
    python3 -I -c '
import re, sys
m = re.search(r"def no_git_operation\(self\):\s+for name in \(([^)]*)\):", open(sys.argv[1]).read())
sys.exit(0 if m and "\"index.lock\"" in m.group(1) else 1)
' "$1"
}
t8_list_guard() {
    python3 -I -c '
import re, sys
m = re.search(r"def no_git_operation\(self\):\s+for name in \(([^)]*)\):", open(sys.argv[1]).read())
names = re.findall(r"\"([^\"]+)\"", m.group(1)) if m else []
print(" ".join(sorted(n for n in names if n != "index.lock")))
' "$1"
}
# <repo>: the PR's head branch gains f.txt (absent on main) and is left checked out with f.txt modified,
# so `git switch main` is refused. Leaves the primary on feat/pr.
t8_refuse_switch_fixture() {
    git -C "$1" switch -q feat/pr
    echo one >"$1/f.txt"; git -C "$1" add f.txt; t8_git -C "$1" commit -q -m pr-file
    echo dirty >>"$1/f.txt"
    if git -C "$1" switch -q main 2>/dev/null; then return 1; fi
}
T8_FAIL_FAST=0
t8_suite() { # <script path> [required failure substring]   (sets T8_FAILED)
    MS_SRC_SAVE="$MS_SRC"; MS_SRC="$(dirname "$1")"; T8_FAILED=""; T8_N=$((T8_N+1))
    local d wt want="${2:-}"
    f() { T8_FAILED="$T8_FAILED|$1"; }
    t8_ff() {
        [ "${T8_FAIL_FAST:-0}" = 1 ] || return 1
        if [ -n "$want" ]; then [[ "$T8_FAILED|" == *"|$want|"* ]]; else [ -n "$T8_FAILED" ]; fi
    }
    l_td="$(t8_list_sh "$MS_SRC/teardown.sh")"
    [ -n "$l_td" ] && [ "$(t8_list_sh "$MS_SRC/merge-shepherd.sh")" = "$l_td" ] \
        || f "op marker list differs from teardown.sh's"
    [ -n "$l_td" ] && [ "$(t8_list_guard "$MS_SRC/checkout-guard.sh")" = "$l_td" ] \
        || f "op marker list differs from checkout-guard.sh's no_git_operation()"
    t8_guard_has_lock "$MS_SRC/checkout-guard.sh" || f "checkout-guard.sh's no_git_operation() lost index.lock"
    t8_ff && { MS_SRC="$MS_SRC_SAVE"; return 0; }
    d="$(t8_mk a)"; git -C "$d" switch -q feat/other
    T8_HEAD=feat/pr t8_run "$d"
    [ "$(t8_cur "$d")" = feat/other ] || f "unrelated: branch moved"
    grep -q '^  KEEP primary checkout on feat/other' <<<"$T8_OUT" || f "unrelated: no KEEP line"
    grep -q ' @ ' <<<"$T8_OUT" && f "unrelated: printed the default-branch HEAD line"
    t8_mains "$d" && f "unrelated: main was fast-forwarded"
    t8_ff && { MS_SRC="$MS_SRC_SAVE"; return 0; }
    d="$(t8_mk b)"; git -C "$d" switch -q feat/pr
    T8_HEAD=feat/pr t8_run "$d"
    [ "$(t8_cur "$d")" = main ] || f "own head: not switched to main"
    t8_mains "$d" || f "own head: main not fast-forwarded"
    grep -q 'KEEP primary' <<<"$T8_OUT" && f "own head: printed KEEP"
    t8_ff && { MS_SRC="$MS_SRC_SAVE"; return 0; }
    d="$(t8_mk c)"; git -C "$d" switch -q main
    T8_HEAD=feat/pr t8_run "$d"
    [ "$(t8_cur "$d")" = main ] || f "default: left main"
    t8_mains "$d" || f "default: not fast-forwarded"
    t8_viewed && f "default: made a gh pr view call"
    t8_ff && { MS_SRC="$MS_SRC_SAVE"; return 0; }
    # a tag named like the branch: `symbolic-ref --short` would print heads/main and miss
    d="$(t8_mk t)"; git -C "$d" switch -q main; git -C "$d" tag main
    T8_HEAD=feat/pr t8_run "$d"
    [ "$(t8_cur "$d")" = main ] || f "default with same-named tag: left main"
    t8_mains "$d" || f "default with same-named tag: not fast-forwarded"
    grep -q 'KEEP primary' <<<"$T8_OUT" && f "default with same-named tag: printed KEEP"
    t8_ff && { MS_SRC="$MS_SRC_SAVE"; return 0; }
    d="$(t8_mk d)"; git -C "$d" switch -q --detach feat/other
    T8_HEAD=feat/pr t8_run "$d"
    [ "$(t8_cur "$d")" = main ] || f "detached: not switched to main"
    t8_mains "$d" || f "detached: not fast-forwarded"
    t8_viewed && f "detached: made a gh pr view call"
    t8_ff && { MS_SRC="$MS_SRC_SAVE"; return 0; }
    # #618: detached mid-bisect and mid-rebase are KEPT
    d="$(t8_mk i)"; git -C "$d" switch -q feat/other
    t8_git -C "$d" commit -q --allow-empty -m c1; t8_git -C "$d" commit -q --allow-empty -m c2; t8_git -C "$d" commit -q --allow-empty -m c3
    git -C "$d" switch -q --detach feat/other
    git -C "$d" bisect start >/dev/null || f "mid-bisect: bisect start failed"
    git -C "$d" bisect bad >/dev/null || f "mid-bisect: bisect bad failed"
    git -C "$d" bisect good main >/dev/null || f "mid-bisect: bisect good failed (no midpoint)"
    [ -e "$(git -C "$d" rev-parse --absolute-git-dir)/BISECT_LOG" ] || f "mid-bisect: fixture has no BISECT_LOG"
    h0="$(git -C "$d" rev-parse HEAD)"
    T8_HEAD=feat/pr t8_run "$d"
    [ "$(git -C "$d" rev-parse HEAD)" = "$h0" ] || f "detached mid-bisect: HEAD moved"
    t8_mains "$d" && f "detached mid-bisect: main was fast-forwarded"
    grep -q '^  KEEP primary checkout on (detached) (a git operation' <<<"$T8_OUT" || f "detached mid-bisect: no KEEP line"
    t8_ff && { MS_SRC="$MS_SRC_SAVE"; return 0; }
    d="$(t8_mk j)"; git -C "$d" switch -q feat/other
    echo one >"$d/f.txt"; git -C "$d" add f.txt; t8_git -C "$d" commit -q -m one
    git -C "$d" switch -q --detach feat/other
    # the todo becomes a lone `break`: stopped on main's old tip with a clean tree, where a conflict would make git refuse the ff itself
    GIT_SEQUENCE_EDITOR='echo break >' t8_git -C "$d" rebase -i main >/dev/null 2>&1
    [ -d "$(git -C "$d" rev-parse --absolute-git-dir)/rebase-merge" ] || f "mid-rebase: fixture is not stopped mid-rebase"
    [ -z "$(git -C "$d" status --porcelain)" ] || f "mid-rebase: fixture tree is not clean"
    h0="$(git -C "$d" rev-parse HEAD)"
    T8_HEAD=feat/pr t8_run "$d"
    [ "$(git -C "$d" rev-parse HEAD)" = "$h0" ] || f "detached mid-rebase: HEAD moved"
    t8_mains "$d" && f "detached mid-rebase: main was fast-forwarded"
    grep -q '^  KEEP primary checkout on (detached) (a git operation' <<<"$T8_OUT" || f "detached mid-rebase: no KEEP line"
    t8_ff && { MS_SRC="$MS_SRC_SAVE"; return 0; }
    d="$(t8_mk k)"; git -C "$d" switch -q --detach feat/other
    touch "$(git -C "$d" rev-parse --absolute-git-dir)/sequencer"
    T8_HEAD=feat/pr t8_run "$d"
    t8_mains "$d" && f "detached with only a sequencer marker: main was fast-forwarded"
    t8_ff && { MS_SRC="$MS_SRC_SAVE"; return 0; }
    # #621: an attached primary with an operation under way is KEPT too
    d="$(t8_mk p)"; git -C "$d" switch -q main
    git -C "$d" bisect start >/dev/null || f "default mid-bisect: bisect start failed"
    [ -e "$(git -C "$d" rev-parse --absolute-git-dir)/BISECT_LOG" ] || f "default mid-bisect: fixture has no BISECT_LOG"
    h0="$(git -C "$d" rev-parse HEAD)"
    T8_HEAD=feat/pr t8_run "$d"
    [ "$(git -C "$d" rev-parse HEAD)" = "$h0" ] || f "default mid-bisect: HEAD moved"
    [ "$(t8_cur "$d")" = main ] || f "default mid-bisect: left main"
    t8_mains "$d" && f "default mid-bisect: main was fast-forwarded"
    grep -q '^  KEEP primary checkout on main (a git operation' <<<"$T8_OUT" || f "default mid-bisect: no KEEP line"
    t8_ff && { MS_SRC="$MS_SRC_SAVE"; return 0; }
    d="$(t8_mk q)"; git -C "$d" switch -q feat/pr
    git -C "$d" bisect start >/dev/null || f "PR head mid-bisect: bisect start failed"
    [ -e "$(git -C "$d" rev-parse --absolute-git-dir)/BISECT_LOG" ] || f "PR head mid-bisect: fixture has no BISECT_LOG"
    T8_HEAD=feat/pr t8_run "$d"
    [ "$(t8_cur "$d")" = feat/pr ] || f "PR head mid-bisect: HEAD moved"
    t8_mains "$d" && f "PR head mid-bisect: main was fast-forwarded"
    grep -q '^  KEEP primary checkout on feat/pr (a git operation' <<<"$T8_OUT" || f "PR head mid-bisect: no KEEP line"
    t8_ff && { MS_SRC="$MS_SRC_SAVE"; return 0; }
    d="$(t8_mk s)"; git -C "$d" switch -q main
    touch "$(git -C "$d" rev-parse --absolute-git-dir)/sequencer"
    T8_HEAD=feat/pr t8_run "$d"
    t8_mains "$d" && f "default with only a sequencer marker: main was fast-forwarded"
    grep -q '^  KEEP primary checkout on main (a git operation' <<<"$T8_OUT" || f "default with only a sequencer marker: no KEEP line"
    t8_ff && { MS_SRC="$MS_SRC_SAVE"; return 0; }
    # #621: a refused switch skips the ff and the closing line
    d="$(t8_mk ra)"; t8_refuse_switch_fixture "$d" || f "refused switch, PR head: fixture switch was not refused"
    h0="$(git -C "$d" rev-parse HEAD)"
    T8_HEAD=feat/pr t8_run "$d"
    [ "$(git -C "$d" rev-parse HEAD)" = "$h0" ] || f "refused switch, PR head: HEAD moved"
    [ "$(t8_cur "$d")" = feat/pr ] || f "refused switch, PR head: left the PR branch"
    grep -q '^  main @' <<<"$T8_OUT" && f "refused switch, PR head: printed the closing line"
    grep -q 'ff reconcile skipped' <<<"$T8_OUT" || f "refused switch, PR head: no ff reconcile skipped line"
    t8_mains "$d" && f "refused switch, PR head: main was fast-forwarded"
    t8_ff && { MS_SRC="$MS_SRC_SAVE"; return 0; }
    d="$(t8_mk rb)"; t8_refuse_switch_fixture "$d" || f "refused switch, detached: fixture switch was not refused"
    h0="$(git -C "$d" rev-parse HEAD)"; git -C "$d" switch -q --detach feat/pr 2>/dev/null || f "refused switch, detached: could not detach"
    T8_HEAD=feat/pr t8_run "$d"
    [ "$(git -C "$d" rev-parse HEAD)" = "$h0" ] || f "refused switch, detached: HEAD moved"
    [ "$(t8_cur "$d")" = DETACHED ] || f "refused switch, detached: no longer detached"
    grep -q '^  main @' <<<"$T8_OUT" && f "refused switch, detached: printed the closing line"
    grep -q 'ff reconcile skipped' <<<"$T8_OUT" || f "refused switch, detached: no ff reconcile skipped line"
    t8_ff && { MS_SRC="$MS_SRC_SAVE"; return 0; }
    d="$(t8_mk rc)"; t8_refuse_switch_fixture "$d" || f "refused switch, ancestor: fixture switch was not refused"
    git -C "$d" push -q origin feat/pr
    git -C "$T8/$T8_N-rc-up" fetch -q origin
    t8_git -C "$T8/$T8_N-rc-up" merge -q --no-edit origin/feat/pr
    git -C "$T8/$T8_N-rc-up" push -q origin main
    h0="$(git -C "$d" rev-parse refs/heads/feat/pr)"
    T8_HEAD=feat/pr t8_run "$d"
    [ "$(git -C "$d" rev-parse refs/heads/feat/pr)" = "$h0" ] || f "refused switch, PR head an ancestor of origin/main: the PR branch moved"
    grep -q '^  main @' <<<"$T8_OUT" && f "refused switch, PR head an ancestor of origin/main: printed the closing line"
    t8_ff && { MS_SRC="$MS_SRC_SAVE"; return 0; }
    d="$(t8_mk rd)"; git -C "$d" switch -q main; rm -f "$T8/shim3.n"
    T8_HEAD=feat/pr PATH="$T8/gitshim3:$PATH" t8_run "$d"
    t8_mains "$d" && f "HEAD unreadable after the switch: main was fast-forwarded"
    grep -q '^  main @' <<<"$T8_OUT" && f "HEAD unreadable after the switch: printed the closing line"
    grep -q 'ff reconcile skipped' <<<"$T8_OUT" || f "HEAD unreadable after the switch: no ff reconcile skipped line"
    t8_ff && { MS_SRC="$MS_SRC_SAVE"; return 0; }
    d="$(t8_mk e)"; git -C "$d" switch -q feat/other
    T8_HEAD_RC=1 t8_run "$d"
    [ "$(t8_cur "$d")" = feat/other ] || f "head read fails: branch moved"
    grep -q '^  KEEP primary checkout on feat/other' <<<"$T8_OUT" || f "head read fails: no KEEP line"
    grep -q 'KEEP primary.*PR head branch unreadable' <<<"$T8_OUT" || f "head read fails: KEEP does not say the head ref was unreadable"
    t8_ff && { MS_SRC="$MS_SRC_SAVE"; return 0; }
    d="$(t8_mk f)"; git -C "$d" switch -q feat/other
    T8_HEAD="" t8_run "$d"
    [ "$(t8_cur "$d")" = feat/other ] || f "head empty: branch moved"
    grep -q '^  KEEP primary checkout on feat/other' <<<"$T8_OUT" || f "head empty: no KEEP line"
    grep -q 'KEEP primary.*PR head branch unreadable' <<<"$T8_OUT" || f "head empty: KEEP does not say the head ref was unreadable"
    t8_ff && { MS_SRC="$MS_SRC_SAVE"; return 0; }
    # gh-retry returns gh's combined stdout+stderr: a noisy read is not a branch name
    d="$(t8_mk n)"; git -C "$d" switch -q feat/pr
    T8_HEAD=feat/pr T8_NOISE=1 t8_run "$d"
    [ "$(t8_cur "$d")" = feat/pr ] || f "noisy head read: branch moved"
    grep -q 'KEEP primary.*PR head branch unreadable' <<<"$T8_OUT" || f "noisy head read: KEEP does not say the head ref was unreadable"
    t8_ff && { MS_SRC="$MS_SRC_SAVE"; return 0; }
    d="$(t8_mk g)"; git -C "$d" switch -q main
    T8_HEAD_RC=1 t8_run "$d"
    if [ "$(t8_cur "$d")" = main ] && t8_mains "$d"; then :; else f "head read fails on default: not reconciled"; fi
    t8_ff && { MS_SRC="$MS_SRC_SAVE"; return 0; }
    # unreadable HEAD: a git shim makes `symbolic-ref -q HEAD` fail with 128 (not 1 = detached)
    d="$(t8_mk h)"; git -C "$d" switch -q feat/other
    T8_HEAD=feat/pr PATH="$T8/gitshim:$PATH" t8_run "$d"
    [ "$(t8_cur "$d")" = feat/other ] || f "unreadable HEAD: branch moved"
    grep -q '^  KEEP primary checkout on (unknown)' <<<"$T8_OUT" || f "unreadable HEAD: no KEEP line"
    t8_ff && { MS_SRC="$MS_SRC_SAVE"; return 0; }
    # #618 fail-closed: a detached primary whose git dir cannot be read (rev-parse --absolute-git-dir fails) is KEPT
    d="$(t8_mk m)"; git -C "$d" switch -q --detach feat/other
    h0="$(git -C "$d" rev-parse HEAD)"
    T8_HEAD=feat/pr PATH="$T8/gitshim2:$PATH" t8_run "$d"
    [ "$(git -C "$d" rev-parse HEAD)" = "$h0" ] || f "detached, git dir unreadable: HEAD moved"
    t8_mains "$d" && f "detached, git dir unreadable: main was fast-forwarded"
    grep -q '^  KEEP primary checkout on (detached) (a git operation' <<<"$T8_OUT" || f "detached, git dir unreadable: no KEEP line"
    t8_ff && { MS_SRC="$MS_SRC_SAVE"; return 0; }
    # #615's own scenario end to end: a linked worktree on an isolation branch, primary on an unrelated branch
    d="$(t8_mk w)"; git -C "$d" switch -q feat/other
    wt="$d-wts/agent-wt1"; mkdir -p "$d-wts"
    git -C "$d" worktree add -q -b worktree-agent-wt1 "$wt" main
    T8_HEAD=feat/pr t8_run "$d" --worktree "$wt"
    [ ! -e "$wt" ] || f "linked worktree, unrelated primary: worktree not removed"
    git -C "$d" show-ref --verify --quiet refs/heads/worktree-agent-wt1 && f "linked worktree, unrelated primary: isolation branch not deleted"
    [ "$(t8_cur "$d")" = feat/other ] || f "linked worktree, unrelated primary: primary moved"
    grep -q '^  KEEP primary checkout on feat/other' <<<"$T8_OUT" || f "linked worktree, unrelated primary: no KEEP line"
    t8_ff && { MS_SRC="$MS_SRC_SAVE"; return 0; }
    d="$(t8_mk x)"; git -C "$d" switch -q feat/other
    wt="$d-wts/agent-wt2"; mkdir -p "$d-wts"
    git -C "$d" worktree add -q -b worktree-agent-wt2 "$wt" main
    T8_HEAD_RC=1 t8_run "$d" --worktree "$wt"
    [ ! -e "$wt" ] || f "linked worktree, head read fails: worktree not removed"
    git -C "$d" show-ref --verify --quiet refs/heads/worktree-agent-wt2 || f "linked worktree, head read fails: isolation branch deleted without the head ref"
    [ "$(t8_cur "$d")" = feat/other ] || f "linked worktree, head read fails: primary moved"
    grep -q '^  KEEP primary checkout on feat/other' <<<"$T8_OUT" || f "linked worktree, head read fails: no KEEP line"
    t8_ff && { MS_SRC="$MS_SRC_SAVE"; return 0; }
    # run FROM INSIDE the worktree it removes: the cwd vanishes mid-run, and a good head ref
    # must still read as good (primary on the PR's head is switched + ff'd, isolation branch deleted)
    d="$(t8_mk y)"; git -C "$d" switch -q feat/pr
    wt="$d-wts/agent-wt3"; mkdir -p "$d-wts"
    git -C "$d" worktree add -q -b worktree-agent-wt3 "$wt" main
    T8_CWD="$wt" T8_HEAD=feat/pr t8_run "$d" --worktree "$wt"
    [ "$T8_RC" = 0 ] || f "run from inside the removed worktree: exit $T8_RC"
    [ ! -e "$wt" ] || f "run from inside the removed worktree: worktree not removed"
    [ "$(t8_cur "$d")" = main ] || f "run from inside the removed worktree: primary on the PR head not switched to main"
    t8_mains "$d" || f "run from inside the removed worktree: main not fast-forwarded"
    git -C "$d" show-ref --verify --quiet refs/heads/worktree-agent-wt3 && f "run from inside the removed worktree: isolation branch not deleted"
    t8_ff && { MS_SRC="$MS_SRC_SAVE"; return 0; }
    # --worktree is the CALLER's path. From linked worktree wt4, "nested/agent-wt5" names
    # nothing, so nothing is removed, although the primary teardown moves to does have a live
    # worktree at that path: resolved there, `worktree remove --force` deleted it and its
    # uncommitted work, printed "worktree removed" and exited 0.
    d="$(t8_mk z)"; git -C "$d" switch -q feat/other
    wt="$d-wts/agent-wt4"; mkdir -p "$d-wts"
    git -C "$d" worktree add -q -b worktree-agent-wt4 "$wt" main
    git -C "$d" worktree add -q -b worktree-agent-wt5 "$d/nested/agent-wt5" main
    echo wip >"$d/nested/agent-wt5/uncommitted"
    T8_CWD="$wt" T8_HEAD=feat/pr t8_run "$d" --worktree nested/agent-wt5
    [ "$T8_RC" = 0 ] || f "relative --worktree naming nothing from the caller's cwd: exit $T8_RC"
    [ -e "$d/nested/agent-wt5/uncommitted" ] || f "relative --worktree naming nothing from the caller's cwd: resolved against the primary, another worktree deleted"
    grep -q 'worktree removed' <<<"$T8_OUT" && f "relative --worktree naming nothing from the caller's cwd: claimed a removal"
    git -C "$d" show-ref --verify --quiet refs/heads/worktree-agent-wt5 || f "relative --worktree naming nothing from the caller's cwd: live worktree's isolation branch deleted"
    t8_ff && { MS_SRC="$MS_SRC_SAVE"; return 0; }
    # the relative form is honoured when it does name something from the caller's cwd: a
    # sibling worktree the primary has nothing at, reached through a leading ..
    d="$(t8_mk u)"; git -C "$d" switch -q feat/other
    wt="$d-wts/agent-wt6"; mkdir -p "$d-wts"
    git -C "$d" worktree add -q -b worktree-agent-wt6 "$wt" main
    git -C "$d" worktree add -q -b worktree-agent-wt7 "$d-wts/agent-wt7" main
    T8_CWD="$wt" T8_HEAD=feat/pr t8_run "$d" --worktree ../agent-wt7
    [ ! -e "$d-wts/agent-wt7" ] || f "relative --worktree from the caller's cwd: worktree not removed"
    [ -e "$wt" ] || f "relative --worktree from the caller's cwd: removed the caller's own worktree"
    git -C "$d" show-ref --verify --quiet refs/heads/worktree-agent-wt7 && f "relative --worktree from the caller's cwd: isolation branch not deleted"
    t8_ff && { MS_SRC="$MS_SRC_SAVE"; return 0; }
    # an idempotent re-run after the directory has gone: the path still names the isolation branch
    d="$(t8_mk r)"; git -C "$d" switch -q feat/other
    git -C "$d" worktree add -q -b worktree-agent-wt8 "$d/nested/agent-wt8" main
    git -C "$d" worktree remove --force "$d/nested/agent-wt8"
    T8_HEAD=feat/pr t8_run "$d" --worktree nested/agent-wt8
    git -C "$d" show-ref --verify --quiet refs/heads/worktree-agent-wt8 && f "relative --worktree already gone: isolation branch not deleted"
    t8_ff && { MS_SRC="$MS_SRC_SAVE"; return 0; }
    # `--worktree .` from inside it, checked out on the PR head: only the real directory name,
    # never ".", can name the isolation branch
    d="$(t8_mk v)"; git -C "$d" switch -q feat/other
    wt="$d-wts/agent-wt9"; mkdir -p "$d-wts"
    git -C "$d" branch worktree-agent-wt9 main
    git -C "$d" worktree add -q "$wt" feat/pr
    T8_CWD="$wt" T8_HEAD=feat/pr t8_run "$d" --worktree .
    [ ! -e "$wt" ] || f "--worktree . from inside it: worktree not removed"
    git -C "$d" show-ref --verify --quiet refs/heads/worktree-agent-wt9 && f "--worktree . from inside it: isolation branch not deleted"
    MS_SRC="$MS_SRC_SAVE"
}
t8_suite "$MS_SRC/merge-shepherd.sh"
if [ -z "$T8_FAILED" ]; then ok "merge-shepherd teardown primary-checkout cases: every committed case holds"
else bad "merge-shepherd teardown primary-checkout cases failed:$T8_FAILED"; fi
t8_mutant() { # <label> <old> <new> [the case failure that must be among those it causes]
    [ "${PREFLIGHT_BASH32_PASS:-}" = 1 ] && return 0   # the 3.2 pass runs the unmutated cases only (#690)
    local d="$MUT/t8-$1"; rm -rf "$d"; mkdir -p "$d"; cp "$MS_SRC"/*.sh "$d/"
    # T8_MUT_FILE names the copied file to mutate (default merge-shepherd.sh); the suite always runs merge-shepherd.sh
    if ! python3 -I -c '
import sys
p, old, new = sys.argv[1:4]
s = open(p).read()
if s.count(old) != 1:
    sys.exit(1)
open(p, "w").write(s.replace(old, new))
' "$d/${T8_MUT_FILE:-merge-shepherd.sh}" "$2" "$3"; then bad "teardown mutant '$1' did not apply (its anchor moved)"; return; fi
    # parse the file that was mutated (not always merge-shepherd.sh); checkout-guard.sh's Python heredoc too
    if ! mutant_parses "$d/${T8_MUT_FILE:-merge-shepherd.sh}"; then
        bad "teardown mutant '$1' did not apply (the mutated copy does not parse)"; return
    fi
    T8_FAIL_FAST=1 t8_suite "$d/merge-shepherd.sh" "${4:-}"
    if [ -z "$T8_FAILED" ]; then bad "teardown mutant '$1' passes the suite — its case is vacuous"
    elif [ -n "${4:-}" ] && [[ "$T8_FAILED|" != *"|$4|"* ]]; then bad "teardown mutant '$1' fails the suite, but not at: $4"
    else ok "teardown mutant '$1' fails the suite"; fi
}
unapplied "t8_mutant (bash, merge-shepherd.sh)" t8_mutant proof-unparseable 'if [ -n "$keep_why" ]; then' '"never closed'
T8_MUT_FILE=teardown.sh unapplied "t8_mutant (bash, teardown.sh)" t8_mutant proof-unparseable 'REVERT_HEAD BISECT_LOG sequencer; do' 'REVERT_HEAD BISECT_LOG sequencer; do "never closed'
T8_MUT_FILE=checkout-guard.sh unapplied "t8_mutant (Python heredoc, checkout-guard.sh)" t8_mutant proof-unparseable '"BISECT_LOG", "index.lock"):' '"BISECT_LOG", "index.lock"'
# bash -n exits 0 on an unclosed heredoc, so only mutant_parses' missing-closer branch catches this one
T8_MUT_FILE=checkout-guard.sh unapplied "t8_mutant (unclosed Python heredoc, checkout-guard.sh)" t8_mutant proof-unclosed-heredoc 'sys.exit(main())
PY
' 'sys.exit(main())
'
t8_mutant always-switch '  if [ -n "$keep_why" ]; then' '  if false; then'
t8_mutant keep-line-still-ffs-detached 'no ff reconcile"
    return 0
  fi' 'no ff reconcile"
    [ "$cur" = "(detached)" ] || return 0
  fi' "detached mid-bisect: HEAD moved"
t8_mutant unreadable-head-ref-trusted 'if [ -z "$PR_HEAD_REF" ]; then keep_why="PR head branch unreadable, cannot prove it is the PR'"'"'s"' 'if [ -z "$PR_HEAD_REF" ]; then :'
t8_mutant default-branch-kept 'if [ "$cur" = "$BRANCH" ]; then :' 'if false; then :'
t8_mutant detached-op-ignored 'if git_op_in_progress "$MAIN_WT"; then
    case' 'if false; then
    case' "detached mid-rebase: no KEEP line"
# the pre-#621 shape: the op check reached only the detached arm
t8_mutant op-check-detached-only 'if git_op_in_progress "$MAIN_WT"; then
    case' 'if [ "$cur_rc" -eq 1 ] && git_op_in_progress "$MAIN_WT"; then
    case' "default mid-bisect: HEAD moved"
t8_mutant op-check-skips-default 'if git_op_in_progress "$MAIN_WT"; then
    case' 'if [ "$cur" != "$BRANCH" ] && git_op_in_progress "$MAIN_WT"; then
    case' "default mid-bisect: HEAD moved"
t8_mutant op-check-skips-pr-head 'if git_op_in_progress "$MAIN_WT"; then
    case' 'if { [ "$cur_rc" -ne 0 ] || [ "$cur" = "$BRANCH" ]; } && git_op_in_progress "$MAIN_WT"; then
    case' "PR head mid-bisect: HEAD moved"
t8_mutant closing-line-unconditional 'echo "  ff reconcile skipped (residual local state — check by hand)"
    return 0
  fi
  git_retry' 'echo "  ff reconcile skipped (residual local state — check by hand)"
    echo "  $BRANCH @ $(git -C "$MAIN_WT" log --oneline -1 2>/dev/null)"
    return 0
  fi
  git_retry' "refused switch, PR head: printed the closing line"
t8_mutant ff-unconditional 'echo "  ff reconcile skipped (residual local state — check by hand)"
    return 0
  fi
  git_retry' 'echo "  ff reconcile skipped (residual local state — check by hand)"
  fi
  git_retry' "refused switch, PR head an ancestor of origin/main: the PR branch moved"
t8_mutant after-switch-unreadable-trusted 'if [ "$(git -C "$MAIN_WT" symbolic-ref -q HEAD 2>/dev/null)" != "refs/heads/$BRANCH" ]; then' 'if [ -n "$(git -C "$MAIN_WT" symbolic-ref -q HEAD 2>/dev/null)" ] && [ "$(git -C "$MAIN_WT" symbolic-ref -q HEAD 2>/dev/null)" != "refs/heads/$BRANCH" ]; then' "HEAD unreadable after the switch: main was fast-forwarded"
T8_MUT_FILE=teardown.sh t8_mutant list-teardown-sequencer-dropped 'REVERT_HEAD BISECT_LOG sequencer; do' 'REVERT_HEAD BISECT_LOG; do' "op marker list differs from teardown.sh's"
T8_MUT_FILE=checkout-guard.sh t8_mutant list-guard-sequencer-dropped '"rebase-apply", "sequencer", "BISECT_LOG", "index.lock"):' '"rebase-apply", "BISECT_LOG", "index.lock"):' "op marker list differs from checkout-guard.sh's no_git_operation()"
T8_MUT_FILE=checkout-guard.sh t8_mutant list-guard-index-lock-dropped '"BISECT_LOG", "index.lock"):' '"BISECT_LOG"):' "checkout-guard.sh's no_git_operation() lost index.lock"
T8_MUT_FILE=checkout-guard.sh t8_mutant list-guard-extra-marker 'BISECT_LOG", "index.lock"):' 'BISECT_LOG", "index.lock", "ORIG_HEAD"):' "op marker list differs from checkout-guard.sh's no_git_operation()"
t8_mutant unreadable-gitdir-trusted 'gd="$(git -C "$1" rev-parse --absolute-git-dir 2>/dev/null)" || return 0' 'gd="$(git -C "$1" rev-parse --absolute-git-dir 2>/dev/null)" || return 1'
t8_mutant op-marker-sequencer-dropped 'REVERT_HEAD BISECT_LOG sequencer; do
    [ -e "$gd/$f" ] && return 0
  done
  return 1
}

teardown()' 'REVERT_HEAD BISECT_LOG; do
    [ -e "$gd/$f" ] && return 0
  done
  return 1
}

teardown()' "op marker list differs from teardown.sh's"
t8_mutant detached-kept 'elif [ "$cur_rc" -ne 1 ]; then' 'elif [ "$cur_rc" -ne 0 ]; then'
t8_mutant unreadable-head-switched 'keep_why="HEAD unreadable"; cur="(unknown)"' 'cur="(unknown)"'
t8_mutant own-head-kept 'elif [ "$cur" != "$PR_HEAD_REF" ]; then' 'elif true; then'
t8_mutant short-ref-read 'symbolic-ref -q HEAD 2>/dev/null)"; cur_rc=$?' 'symbolic-ref -q --short HEAD 2>/dev/null)"; cur_rc=$?'
t8_mutant head-read-before-the-arm 'cur="${cur#refs/heads/}"' 'cur="${cur#refs/heads/}"; read_pr_head_ref'
t8_mutant no-cd-out-of-removed-worktree '  cd "$MAIN_WT" 2>/dev/null || true
' ''
t8_mutant head-ref-unvalidated 'if [ -n "$out" ] && git check-ref-format --branch "$out" >/dev/null 2>&1; then' 'if [ -n "$out" ]; then'
t8_mutant relative-worktree-not-anchored 'case "$WT" in ""|/*) ;; *) WT="$PWD/$WT" ;; esac' ':'
t8_mutant relative-worktree-anchored-to-primary 'WT="$PWD/$WT"' 'WT="$MAIN_WT/$WT"'
t8_mutant worktree-path-not-normalized '[ -n "$WT" ] && [ -d "$WT" ] && WT="$(cd "$WT" && pwd)"' ':'
t8_mutant missing-relative-worktree-dropped 'case "$WT" in ""|/*) ;; *) WT="$PWD/$WT" ;; esac' 'case "$WT" in ""|/*) ;; *) [ -e "$WT" ] && WT="$PWD/$WT" || WT="" ;; esac'

# --- 9. merge-shepherd.sh --direct merges by a method the repo allows ---------
# The direct path used to hardcode `--squash`. GitHub rejects that outright in a
# repo with squash merges disabled, and the rejection read as exit 11 "merge not
# confirmed — re-run" on every pass, so a caller looping on 11 retried forever.
# These cases run the script against part 7's stubbed gh, whose `repo view` runs
# the script's real --json field list and --jq expression over MS_METHODS ("squash
# merge rebase" as three booleans), and assert:
# squash stays preferred wherever it is allowed; a disabled squash falls to merge,
# then rebase; the bound (--expected-head) merge carries the derived method too;
# a repo allowing none is exit 1 with no merge call; an unreadable or malformed
# answer is exit 11 with no merge call (unknown is never squash); and queue mode
# never reads the method at all. Part 9 also holds the DIRECT MERGE FAILED line (#629):
# a refused merge call, bound and unbound, prints it with the mock's refusal text and
# exits 11; a merge call that failed but whose PR then reads MERGED exits 0 with no
# such line; a merge that succeeded but is not yet MERGED prints no such line; and
# gh-retry's retry lines from a merge call that exited 0 still reach STDERR (captured
# apart from stdout with MS_SPLIT=1, and absent from stdout), bound and unbound
# (#636), so the print is neither tied to a failed call nor sent to stdout. Not
# covered: the retry-exhaustion cause (124) on the direct path, which shares gh_cause
# with the bound enqueue and is pinned there.
echo "9. merge-shepherd.sh --direct merges by a method the repo allows" >&2
MM_FAILED=""
mm_expect() { [ "$2" = 0 ] || MM_FAILED="$MM_FAILED|$1"; }
mm_rc() { [ "$MS_RC" = "$2" ] || MM_FAILED="$MM_FAILED|$1 (exit $MS_RC)"; }
mm_merged_with() { # <method>: exactly one merge call, by that method, deleting the branch
    [ "$(grep -c 'pr merge' "$MS_CALLS")" = 1 ] && grep -qE -- "pr merge 585 .*--$1 --delete-branch" "$MS_CALLS"
}
mm_no_merge() { ! grep -q 'pr merge' "$MS_CALLS"; }
MM_FAIL_FAST=0
mm_ff() { [ "${MM_FAIL_FAST:-0}" = 1 ] && [ -n "$MM_FAILED" ]; }
mm_suite() {
    local sc="$1" i m
    MM_FAILED=""
    MS_METHODS="true true true" ms_run "$sc" "$H1" --direct
    mm_rc "all allowed: merges" 0
    mm_expect "all allowed: squash is preferred" "$(mm_merged_with squash; echo $?)"
    mm_ff && return 0
    MS_METHODS="true false false" ms_run "$sc" "$H1" --direct
    mm_expect "squash only: squash" "$(mm_merged_with squash; echo $?)"
    mm_ff && return 0
    MS_METHODS="false true true" ms_run "$sc" "$H1" --direct
    mm_rc "squash disabled: merges" 0
    mm_expect "squash disabled: a merge commit is preferred over rebase, and no --squash" \
        "$(mm_merged_with merge && ! grep -q -- '--squash' "$MS_CALLS"; echo $?)"
    mm_ff && return 0
    MS_METHODS="false false true" ms_run "$sc" "$H1" --direct
    mm_rc "rebase only: merges" 0
    mm_expect "rebase only: rebase" "$(mm_merged_with rebase; echo $?)"
    mm_ff && return 0
    MS_METHODS="false true false" ms_run "$sc" "$H1" --direct --expected-head "$H1"
    mm_rc "bound, merge only: merges" 0
    mm_expect "bound, merge only: the derived method carries --match-head-commit" \
        "$(grep -qE -- "pr merge 585 .*--merge --delete-branch --match-head-commit $H1" "$MS_CALLS"; echo $?)"
    mm_ff && return 0
    MS_METHODS="false false false" ms_run "$sc" "$H1" --direct
    mm_rc "none allowed: exit 1" 1
    mm_expect "none allowed: no merge call" "$(mm_no_merge; echo $?)"
    mm_expect "none allowed: says NO MERGE METHOD" "$(grep -q 'NO MERGE METHOD' <<<"$MS_OUT"; echo $?)"
    mm_ff && return 0
    MS_METHODS_RC=1 ms_run "$sc" "$H1" --direct
    mm_rc "probe fails: exit 11" 11
    mm_expect "probe fails: no merge call" "$(mm_no_merge; echo $?)"
    mm_ff && return 0
    i=0
    for m in "" "null null null" "true true" "true true true true" "$(printf 'true true true\nnotice')"; do
        i=$((i + 1))
        MS_METHODS_RAW="$m" ms_run "$sc" "$H1" --direct
        mm_rc "malformed answer $i: exit 11" 11
        mm_expect "malformed answer $i: no merge call" "$(mm_no_merge; echo $?)"
        mm_ff && return 0
    done
    MS_MERGE_RC=1 MS_MERGE_ERR="Merge commits are not allowed on this repository" ms_run "$sc" "$H1" --direct
    mm_rc "unbound refusal: exit 11" 11
    mm_expect "unbound refusal: stdout names DIRECT MERGE FAILED and gh's refusal text" \
        "$(grep -q '^DIRECT MERGE FAILED — refused (gh exit 1): Merge commits are not allowed on this repository' <<<"$MS_OUT"; echo $?)"
    mm_expect "unbound refusal: no BOUND ENQUEUE FAILED" "$(! grep -q 'BOUND ENQUEUE FAILED' <<<"$MS_OUT"; echo $?)"
    mm_ff && return 0
    MS_MERGE_RC=1 MS_MERGE_ERR="Pull request is not mergeable: linear history required" ms_run "$sc" "$H1" --direct --expected-head "$H1"
    mm_rc "bound refusal, head unchanged: exit 11" 11
    mm_expect "bound refusal: stdout names DIRECT MERGE FAILED and gh's refusal text" \
        "$(grep -q '^DIRECT MERGE FAILED — refused (gh exit 1): Pull request is not mergeable: linear history required' <<<"$MS_OUT"; echo $?)"
    mm_expect "bound refusal, head unchanged: not HEAD MOVED" "$(! grep -q 'HEAD MOVED' <<<"$MS_OUT"; echo $?)"
    mm_ff && return 0
    MS_MERGE_RC=1 MS_MERGE_TOOK_ANYWAY=1 MS_MERGE_ERR="failed to delete local branch" ms_run "$sc" "$H1" --direct
    mm_rc "merge call failed but the PR reads MERGED: exit 0" 0
    mm_expect "merge call failed but the PR reads MERGED: prints no DIRECT MERGE FAILED" "$(! grep -q 'DIRECT MERGE FAILED' <<<"$MS_OUT"; echo $?)"
    mm_ff && return 0
    rm -f "$MS_CALLS.mergefirst"
    MS_SPLIT=1 MS_MERGE_ERR_FIRST="502 Bad Gateway" ms_run "$sc" "$H1" --direct
    mm_rc "unbound merge recovered after a retry: exit 0" 0
    mm_expect "unbound merge recovered after a retry: the retry line reaches stderr" \
        "$(grep -q '^\[gh-retry\] gh stderr: 502 Bad Gateway' <<<"$MS_ERR"; echo $?)"
    mm_expect "unbound merge recovered after a retry: the retry line is not on stdout" \
        "$(! grep -q 'gh-retry' <<<"$MS_OUT"; echo $?)"
    mm_ff && return 0
    rm -f "$MS_CALLS.mergefirst"
    MS_SPLIT=1 MS_MERGE_ERR_FIRST="502 Bad Gateway" ms_run "$sc" "$H1" --direct --expected-head "$H1"
    mm_rc "bound merge recovered after a retry: exit 0" 0
    mm_expect "bound merge recovered after a retry: the retry line reaches stderr" \
        "$(grep -q '^\[gh-retry\] gh stderr: 502 Bad Gateway' <<<"$MS_ERR"; echo $?)"
    mm_expect "bound merge recovered after a retry: the retry line is not on stdout" \
        "$(! grep -q 'gh-retry' <<<"$MS_OUT"; echo $?)"
    mm_ff && return 0
    MS_MERGE_LAG=1 ms_run "$sc" "$H1" --direct
    mm_rc "unbound merge succeeded, not yet MERGED: exit 11" 11
    mm_expect "unbound merge succeeded, not yet MERGED: prints no DIRECT MERGE FAILED" "$(! grep -q 'DIRECT MERGE FAILED' <<<"$MS_OUT"; echo $?)"
    mm_expect "unbound merge succeeded, not yet MERGED: ordinary waiting line" "$(grep -q 'merge not confirmed — re-run' <<<"$MS_OUT"; echo $?)"
    mm_ff && return 0
    MS_MERGE_LAG=1 ms_run "$sc" "$H1" --direct --expected-head "$H1"
    mm_rc "bound merge succeeded, not yet MERGED: exit 11" 11
    mm_expect "bound merge succeeded, not yet MERGED: prints no DIRECT MERGE FAILED" "$(! grep -q 'DIRECT MERGE FAILED' <<<"$MS_OUT"; echo $?)"
    mm_ff && return 0
    MS_METHODS="false true false" ms_run "$sc" "$H1"
    mm_rc "queue mode: enqueues" 10
    mm_expect "queue mode: the merge method is never read" "$(! grep -q '^repo view' "$MS_CALLS"; echo $?)"
}
mm_suite "$MS_SRC/merge-shepherd.sh"
if [ -z "$MM_FAILED" ]; then ok "merge-shepherd merge method: every committed case holds"
else bad "merge-shepherd merge method cases failed:$MM_FAILED"; fi

mm_mutant() { # <label> <old text, must occur once> <new text>
    [ "${PREFLIGHT_BASH32_PASS:-}" = 1 ] && return 0   # the 3.2 pass runs the unmutated cases only (#690)
    local label="$1" d="$MUT/mm-$1"
    rm -rf "$d"; mkdir -p "$d"; cp "$MS_SRC"/*.sh "$d/"
    if ! python3 -I -c '
import sys
p, old, new = sys.argv[1:4]
s = open(p).read()
if s.count(old) != 1:
    sys.exit(1)
open(p, "w").write(s.replace(old, new))
' "$d/merge-shepherd.sh" "$2" "$3"; then
        bad "merge-method mutant '$label' did not apply (its anchor moved)"; return
    fi
    # A copy that does not parse fails every case whatever the cases check, so it
    # would "fail the suite" while proving nothing about the construct it changed.
    if ! bash -n "$d/merge-shepherd.sh" 2>/dev/null; then
        bad "merge-method mutant '$label' did not apply (the mutated copy does not parse)"; return
    fi
    MM_FAIL_FAST=1 mm_suite "$d/merge-shepherd.sh"
    if [ -n "$MM_FAILED" ]; then ok "merge-method mutant '$label' fails the suite"
    else bad "merge-method mutant '$label' passes the suite — its case is vacuous"; fi
}
mm_mutant unbound-squash-hardcoded '"--$method" --delete-branch 2>&1 >/dev/null)"' '--squash --delete-branch 2>&1 >/dev/null)"'
mm_mutant bound-squash-hardcoded '"--$method" --delete-branch \' '--squash --delete-branch \'
mm_mutant merge-preferred-over-squash 'if [ "$s" = true ]; then echo squash
  elif [ "$m" = true ]; then echo merge' 'if [ "$m" = true ]; then echo merge
  elif [ "$s" = true ]; then echo squash'
mm_mutant rebase-preferred-over-merge 'elif [ "$m" = true ]; then echo merge
  elif [ "$r" = true ]; then echo rebase' 'elif [ "$r" = true ]; then echo rebase
  elif [ "$m" = true ]; then echo merge'
mm_mutant none-allowed-waits 'a human enables one in the repo settings"
           return 1 ;;' 'a human enables one in the repo settings"
           return 11 ;;'
mm_mutant failed-probe-is-squash '2>/dev/null)" || return 2' '2>/dev/null)" || { echo squash; return 0; }'
mm_mutant unreadable-merges-anyway '*) echo "merge methods unreadable (transient) — not merging this pass"; return 11 ;;' '*) method=squash ;;'
mm_mutant no-boolean-check 'case "$v" in true|false) ;; *) return 2 ;; esac' ':'
mm_mutant extra-words-accepted '[ -z "$rest" ] || return 2' ':'
mm_mutant multiline-accepted "case \"\$line\" in *\$'\\n'*) return 2 ;; esac" ':'
mm_mutant no-direct-merge-failed-line '[ -n "$direct_cause" ] && echo "DIRECT MERGE FAILED' 'false && echo "DIRECT MERGE FAILED'
mm_mutant direct-merge-failed-line-on-confirmed-later-path '[ -n "$direct_cause" ] && echo "DIRECT MERGE FAILED' 'echo "DIRECT MERGE FAILED'
mm_mutant merge-stderr-printed-only-on-failure '[ -n "$mg_err" ] && printf' '[ "$mg_rc" -ne 0 ] && [ -n "$mg_err" ] && printf'
mm_mutant merge-stderr-printed-to-stdout '"$mg_err" >&2' '"$mg_err"'
mm_mutant direct-cause-dropped 'direct_cause="$(gh_cause "$mg_rc" "$mg_err")"' 'direct_cause="the merge call failed"'
mm_mutant direct-merge-failed-line-before-merged-check '      if [ "$st" = MERGED ]; then echo "  MERGED — tearing down"; teardown; return 0; fi' '      [ -n "$direct_cause" ] && echo "DIRECT MERGE FAILED — $direct_cause"
      if [ "$st" = MERGED ]; then echo "  MERGED — tearing down"; teardown; return 0; fi'
mm_mutant method-read-in-queue-mode 'read -r st ms inq <<<"$(pr_state)"' 'merge_method >/dev/null; read -r st ms inq <<<"$(pr_state)"'
# The query itself: a field gh does not know, a field the --jq reads but --json
# never requested, and a probe of the cwd repo instead of --repo's.
mm_mutant probe-json-field-misspelt '--json squashMergeAllowed,mergeCommitAllowed,rebaseMergeAllowed' '--json squashMergeAllowed,mergeCommitAllowd,rebaseMergeAllowed'
mm_mutant probe-json-field-dropped '--json squashMergeAllowed,mergeCommitAllowed,rebaseMergeAllowed' '--json squashMergeAllowed,rebaseMergeAllowed'
mm_mutant probe-jq-field-misspelt '\(.mergeCommitAllowed)' '\(.mergeCommitAllowd)'
mm_mutant probe-repo-dropped 'gh repo view "$REPO" --json' 'gh repo view --json'

# --- 10. merge-shepherd.sh: BLOCKED with every check green (issue #678) -------
# Seen on #676: checks green, MERGEABLE, mergeStateStatus BLOCKED; the cause showed only when the
# enqueue was attempted by hand ("All comments must be resolved"). The script printed
# `WAITING (checks pending: 0, fails: 0)` forever. Now queue mode asks GitHub with the same enqueue
# attempt and, on GitHub's own GraphQL refusal, prints `BLOCKED BY GITHUB — <cause>` and exits 26;
# a required review is named WITHOUT a write; a transport/auth-shaped failure is inconclusive (11).
# Reuses part 7's stub; MS_INIT_STATE seeds the BLOCKED state, MS_CHECKS and MS_REVIEW the reads.
# Each case is a function and each mutant runs ONLY the case that kills it (gate runtime, #678).
echo "10. a BLOCKED PR with green checks names GitHub's reason, exit 26 (#678)" >&2
BL_REASON='Pull request All comments must be resolved.'
BL_JSON='{"data":{"enqueuePullRequest":null},"errors":[{"type":"UNPROCESSABLE","message":"Pull request All comments must be resolved."}]}'
bl_blocked() { MS_INIT_STATE="OPEN BLOCKED false" "$@"; }
bl_refuse() { # <script> <head> <args…> — BLOCKED, enqueue refused with GitHub's GraphQL error
    MS_INIT_STATE="OPEN BLOCKED false" MS_ENQUEUE_RC=1 MS_ENQUEUE_JSON="$BL_JSON" MS_ENQUEUE_ERR="$BL_REASON" ms_run "$@"
}
bl_no_pr_merge() { ! grep -q 'pr merge' "$MS_CALLS"; }
bl_c_refused() {
    bl_refuse "$1" "$H1"
    ms_rc "blocked + refused enqueue: exit 26" 26
    ms_expect "blocked + refused: the stable line carries GitHub's own message" \
        "$(grep -q "BLOCKED BY GITHUB — .*refused (gh exit 1): $BL_REASON" <<<"$MS_OUT"; echo $?)"
    ms_expect "blocked + refused: the line states the one re-run rule" \
        "$(grep -q 're-run once.*if the next pass prints this again, hold the PR for a human' <<<"$MS_OUT"; echo $?)"
    ms_expect "blocked + refused: no WAITING line" "$(! grep -q 'WAITING (checks pending' <<<"$MS_OUT"; echo $?)"
    ms_expect "blocked + refused: not reported as BOUND ENQUEUE FAILED" "$(! grep -q 'BOUND ENQUEUE FAILED' <<<"$MS_OUT"; echo $?)"
    ms_expect "blocked + refused: the unbound probe never arms gh pr merge --auto" "$(bl_no_pr_merge; echo $?)"
    ms_expect "blocked + refused: the attempt is the plain enqueue mutation" "$(grep -q 'enqueuePullRequest' "$MS_CALLS"; echo $?)"
}
bl_c_bound() {
    bl_refuse "$1" "$H1" --expected-head "$H1"
    ms_rc "bound, blocked + refused: exit 26" 26
    ms_expect "bound, blocked + refused: the probe is head-bound" "$(grep -q "eho=$H1" "$MS_CALLS"; echo $?)"
    ms_expect "bound, blocked + refused: no --auto fallback" "$(bl_no_pr_merge; echo $?)"
}
bl_c_moved() { # the erc 25 branch
    MS_MOVE_AT=2 MS_HEAD_LATER="$H2" bl_refuse "$1" "$H1" --expected-head "$H1"
    ms_rc "bound, blocked, head moved under the probe: exit 25" 25
}
bl_c_watch() { # 26 is terminal, so the loop stops instead of polling to the deadline (a 1s bound, not a long watch)
    bl_refuse "$1" "$H1" --watch 1 --poll 1
    ms_rc "--watch: 26 stops the loop" 26
    ms_expect "--watch: no bounded-exit line" "$(! grep -q 'bounded-exit' <<<"$MS_OUT"; echo $?)"
}
bl_c_transient() { # gh-retry's 124 is not a reason
    MS_INIT_STATE="OPEN BLOCKED false" MS_ENQUEUE_RC=1 MS_ENQUEUE_JSON="$BL_JSON" MS_ENQUEUE_ERR="502 Bad Gateway" ms_run "$1" "$H1"
    ms_expect "blocked + transient failure: WAITING, never a false reason" \
        "$([ "$MS_RC" = 11 ] && grep -q 'WAITING (checks pending' <<<"$MS_OUT" && ! grep -q '^BLOCKED BY GITHUB' <<<"$MS_OUT"; echo $?)"
    MS_INIT_STATE="OPEN BLOCKED false" MS_ENQUEUE_RC=1 MS_ENQUEUE_JSON="$BL_JSON" MS_ENQUEUE_ERR="502 Bad Gateway" ms_run "$1" "$H1" --expected-head "$H1"
    ms_expect "bound, blocked + transient failure: WAITING, never a false reason" \
        "$([ "$MS_RC" = 11 ] && grep -q 'WAITING (checks pending' <<<"$MS_OUT" && ! grep -q '^BLOCKED BY GITHUB' <<<"$MS_OUT"; echo $?)"
}
bl_c_transport() { # n1: a non-transient failure with no GraphQL error body (auth, DNS, TLS, rate limit) is inconclusive
    MS_INIT_STATE="OPEN BLOCKED false" MS_ENQUEUE_RC=1 MS_ENQUEUE_ERR="HTTP 401: Bad credentials (https://api.github.com/graphql)" ms_run "$1" "$H1"
    ms_rc "blocked + auth-shaped failure: exit 11, not 26" 11
    ms_expect "blocked + auth-shaped failure: no BLOCKED BY GITHUB line, says inconclusive" \
        "$(! grep -q '^BLOCKED BY GITHUB' <<<"$MS_OUT" && grep -q 'inconclusive' <<<"$MS_OUT"; echo $?)"
    MS_INIT_STATE="OPEN BLOCKED false" MS_ENQUEUE_RC=1 MS_ENQUEUE_ERR="error connecting to api.github.com" ms_run "$1" "$H1" --expected-head "$H1"
    ms_rc "bound, blocked + transport failure: exit 11, not 26" 11
    ms_expect "bound, blocked + transport failure: no BLOCKED BY GITHUB line" "$(! grep -q '^BLOCKED BY GITHUB' <<<"$MS_OUT"; echo $?)"
}
bl_rl() { # <script> <errors-body JSON> — BLOCKED, the enqueue answered with a GraphQL errors body
    MS_INIT_STATE="OPEN BLOCKED false" MS_ENQUEUE_RC=1 MS_ENQUEUE_JSON="$2" MS_ENQUEUE_ERR="" ms_run "$1" "$H1"
}
bl_c_ratelimit() { # #681: a RATE_LIMITED type alone (no phrase) is no refusal of this PR: inconclusive, 11
    bl_rl "$1" '{"data":null,"errors":[{"type":"RATE_LIMITED","message":"Slow down."}]}'
    ms_rc "blocked + errors body typed RATE_LIMITED only: exit 11, not 26" 11
    ms_expect "blocked + RATE_LIMITED type only: no BLOCKED BY GITHUB line" "$(! grep -q '^BLOCKED BY GITHUB' <<<"$MS_OUT"; echo $?)"
}
bl_c_ratephrase() { # #681: the "rate limit exceeded" phrase alone (no type) is no refusal either
    bl_rl "$1" '{"data":null,"errors":[{"type":"OTHER","message":"API rate limit exceeded for user ID 1."}]}'
    ms_rc "blocked + errors body with the rate-limit phrase only: exit 11, not 26" 11
    ms_expect "blocked + rate-limit phrase only: no BLOCKED BY GITHUB line" "$(! grep -q '^BLOCKED BY GITHUB' <<<"$MS_OUT"; echo $?)"
}
bl_c_genuine() { # #681: an errors body that is NOT rate limiting stays a refusal
    bl_rl "$1" "$BL_JSON"
    ms_rc "blocked + unresolved-threads errors body: still exit 26" 26
    ms_expect "blocked + unresolved-threads errors body: still the BLOCKED BY GITHUB line" "$(grep -q '^BLOCKED BY GITHUB — ' <<<"$MS_OUT"; echo $?)"
}
bl_c_noid() {
    MS_INIT_STATE="OPEN BLOCKED false" MS_NOID=1 ms_run "$1" "$H1"
    ms_rc "blocked + node id unresolved: exit 11" 11
    ms_expect "blocked + node id unresolved: no --auto" "$(bl_no_pr_merge; echo $?)"
}
bl_c_accepted() { # the erc 0 branch
    MS_INIT_STATE="OPEN BLOCKED false" ms_run "$1" "$H1"
    ms_rc "blocked, enqueue accepted: exit 10" 10
}
bl_c_direct() {
    MS_INIT_STATE="OPEN BLOCKED false" MS_ENQUEUE_RC=1 MS_ENQUEUE_JSON="$BL_JSON" MS_ENQUEUE_ERR="$BL_REASON" ms_run "$1" "$H1" --direct
    ms_rc "--direct, blocked: still exit 11" 11
    ms_expect "--direct, blocked: still the WAITING line, no write" "$(grep -q 'WAITING (checks pending' <<<"$MS_OUT" && ! ms_wrote; echo $?)"
}
bl_c_unstable() {
    MS_INIT_STATE="OPEN UNSTABLE false" MS_ENQUEUE_RC=1 MS_ENQUEUE_JSON="$BL_JSON" MS_ENQUEUE_ERR="$BL_REASON" ms_run "$1" "$H1"
    ms_rc "UNSTABLE: still exit 11" 11
    ms_expect "UNSTABLE: no enqueue attempt" "$(! ms_wrote; echo $?)"
}
bl_c_pending() { # n4: BLOCKED with a pending check is waiting on the check, and asks GitHub nothing
    MS_CHECKS="0 1 2" MS_INIT_STATE="OPEN BLOCKED false" MS_ENQUEUE_RC=1 MS_ENQUEUE_JSON="$BL_JSON" MS_ENQUEUE_ERR="$BL_REASON" ms_run "$1" "$H1"
    ms_rc "BLOCKED + pending check: exit 11" 11
    ms_expect "BLOCKED + pending check: WAITING names the pending check, no enqueue attempt" \
        "$(grep -q 'WAITING (checks pending: 1, fails: 0)' <<<"$MS_OUT" && ! ms_wrote; echo $?)"
}
bl_c_fails() { # n4: BLOCKED with a failing check and nothing pending is the RED outcome of today, never a probe
    MS_CHECKS="1 0 2" MS_INIT_STATE="OPEN BLOCKED false" MS_ENQUEUE_RC=1 MS_ENQUEUE_JSON="$BL_JSON" MS_ENQUEUE_ERR="$BL_REASON" ms_run "$1" "$H1"
    ms_rc "BLOCKED + failing check: exit 20 (RED)" 20
    ms_expect "BLOCKED + failing check: no enqueue attempt" "$(! ms_wrote; echo $?)"
}
bl_c_failspend() { # n4: a failing AND a pending check: today's WAITING, never a probe
    MS_CHECKS="1 1 3" MS_INIT_STATE="OPEN BLOCKED false" MS_ENQUEUE_RC=1 MS_ENQUEUE_JSON="$BL_JSON" MS_ENQUEUE_ERR="$BL_REASON" ms_run "$1" "$H1"
    ms_rc "BLOCKED + failing and pending checks: exit 11" 11
    ms_expect "BLOCKED + failing and pending checks: WAITING, no enqueue attempt" \
        "$(grep -q 'WAITING (checks pending: 1, fails: 1)' <<<"$MS_OUT" && ! ms_wrote; echo $?)"
}
bl_c_unreadable() { # n4: an unreadable rollup is unknown, never green: no probe
    MS_CHECKS_RC=1 MS_INIT_STATE="OPEN BLOCKED false" MS_ENQUEUE_RC=1 MS_ENQUEUE_JSON="$BL_JSON" MS_ENQUEUE_ERR="$BL_REASON" ms_run "$1" "$H1" --allow-no-checks
    ms_rc "BLOCKED + unreadable checks: exit 11" 11
    ms_expect "BLOCKED + unreadable checks: no enqueue attempt" "$(! ms_wrote; echo $?)"
    # A half-read rollup (failures known, pending not) was #681's synthetic input for the `:-1` defaults on
    # `pend`/`fails`. Since #698 checks() rejects anything but three counts and advance() answers 11 on an
    # empty total before the probe, so this case pins the exit-11 outcome that either guard produces (the shape
    # check itself is pinned by rl_c_checks) and the defaults are defence in depth.
    MS_CHECKS="0" MS_INIT_STATE="OPEN BLOCKED false" MS_ENQUEUE_RC=1 MS_ENQUEUE_JSON="$BL_JSON" MS_ENQUEUE_ERR="$BL_REASON" ms_run "$1" "$H1" --allow-no-checks
    ms_rc "BLOCKED + half-read checks: exit 11" 11
    ms_expect "BLOCKED + half-read checks: no enqueue attempt" "$(! ms_wrote; echo $?)"
}
bl_c_review() { # n10: a required review is named with no write
    local v
    for v in REVIEW_REQUIRED CHANGES_REQUESTED; do
        MS_REVIEW="$v" bl_refuse "$1" "$H1"
        ms_rc "BLOCKED, reviewDecision=$v: exit 26" 26
        ms_expect "reviewDecision=$v: the line names it" \
            "$(grep -q "BLOCKED BY GITHUB — review required (reviewDecision=$v) " <<<"$MS_OUT"; echo $?)"
        ms_expect "reviewDecision=$v: its own suffix (only an approving review clears it, a re-run will not), not the refusal's re-run rule" \
            "$(grep -q 'only an approving review.*a re-run will not.*hold the PR for a human' <<<"$MS_OUT" && ! grep -q 're-run once' <<<"$MS_OUT"; echo $?)"
        ms_expect "reviewDecision=$v: no write at all" "$(! ms_wrote; echo $?)"
    done
    MS_REVIEW="APPROVED" bl_refuse "$1" "$H1"
    ms_rc "BLOCKED, reviewDecision=APPROVED: asks GitHub (exit 26 from the refusal)" 26
    ms_expect "reviewDecision=APPROVED: the enqueue attempt was made" "$(ms_wrote; echo $?)"
}
bl_c_reviewunread() { # n10: an unreadable reviewDecision is unknown: no write, exit 11
    MS_REVIEW_RC=1 bl_refuse "$1" "$H1"
    ms_rc "BLOCKED, reviewDecision unreadable: exit 11" 11
    ms_expect "reviewDecision unreadable: no write" "$(! ms_wrote; echo $?)"
}
BL_CASES="refused bound moved watch transient transport ratelimit ratephrase genuine noid accepted direct unstable pending fails failspend unreadable review reviewunread"
bl_suite() { # <script> [case …] — default: every case
    local sc="$1" c cases; shift
    cases="${*:-$BL_CASES}"
    MS_FAILED=""
    for c in $cases; do "bl_c_$c" "$sc"; done
}
bl_suite "$MS_SRC/merge-shepherd.sh"
if [ -z "$MS_FAILED" ]; then ok "blocked-with-green-checks cases all hold"; else bad "blocked-with-green-checks cases failed:${MS_FAILED//|/
    - }"; fi

bl_mutant() { # <label> <case> <old text> <new text> — the mutated copy must fail the case that targets it
    [ "${PREFLIGHT_BASH32_PASS:-}" = 1 ] && return 0   # the 3.2 pass runs the unmutated cases only (#690)
    local label="$1" kill="$2" d="$MUT/bl-$1"
    rm -rf "$d"; mkdir -p "$d"; cp "$MS_SRC"/*.sh "$d/"
    if ! python3 -I -c '
import sys
p, old, new = sys.argv[1:4]
s = open(p).read()
if s.count(old) != 1:
    sys.exit(1)
open(p, "w").write(s.replace(old, new))
' "$d/merge-shepherd.sh" "$3" "$4"; then
        bad "blocked mutant '$label' did not apply (its anchor moved)"; return
    fi
    if ! bash -n "$d/merge-shepherd.sh" 2>/dev/null; then
        bad "blocked mutant '$label' did not apply (the mutated copy does not parse)"; return
    fi
    bl_suite "$d/merge-shepherd.sh" $kill
    if [ -n "$MS_FAILED" ]; then ok "blocked mutant '$label' fails case(s) $kill"
    else bad "blocked mutant '$label' passes case(s) $kill — its case is vacuous"; fi
}
bl_mutant blocked-branch-removed refused 'if [ "$ms" = BLOCKED ] && [ "$DIRECT" != 1 ]' 'if false && [ "$DIRECT" != 1 ]'
bl_mutant blocked-probe-in-direct direct 'if [ "$ms" = BLOCKED ] && [ "$DIRECT" != 1 ]' 'if [ "$ms" = BLOCKED ]'
bl_mutant refusal-exits-11 refused 'echo "BLOCKED BY GITHUB — $ENQ_CAUSE $BLOCKED_RULE"
      return 26' 'echo "BLOCKED BY GITHUB — $ENQ_CAUSE $BLOCKED_RULE"
      return 11'
bl_mutant transport-counts-as-refusal transport '    *'"'"'"errors"'"'"'*) return 0 ;;' '    *) return 0 ;;'
bl_mutant ratelimit-type-check-dropped ratelimit '    *RATE_LIMITED* | *'"'"'rate limit exceeded'"'"'*) return 1 ;;' '    *'"'"'rate limit exceeded'"'"'*) return 1 ;;'
bl_mutant ratelimit-phrase-check-dropped ratephrase '    *RATE_LIMITED* | *'"'"'rate limit exceeded'"'"'*) return 1 ;;' '    *RATE_LIMITED*) return 1 ;;'
bl_mutant review-suffix-swapped-back review 'review required (reviewDecision=$rdec) $REVIEW_RULE"' 'review required (reviewDecision=$rdec) $BLOCKED_RULE"'
bl_mutant transient-counts-as-refusal transient '  [ "$1" -ne 124 ] || return 1' '  true'
bl_mutant unbound-probe-falls-back-to-auto refused '[ "$PROBE" = 1 ] && [ "$EXPECTED_HEAD_SET" != 1 ]' '[ "$PROBE" = 2 ]'
bl_mutant exit-26-not-terminal watch '0|1|20|22|24|25|26|27) exit' '0|1|20|22|24|25|27) exit'
bl_mutant cause-dropped refused 'echo "BLOCKED BY GITHUB — $ENQ_CAUSE $BLOCKED_RULE"' 'echo "BLOCKED BY GITHUB — blocked $BLOCKED_RULE"'
bl_mutant rerun-rule-dropped refused 'echo "BLOCKED BY GITHUB — $ENQ_CAUSE $BLOCKED_RULE"' 'echo "BLOCKED BY GITHUB — $ENQ_CAUSE"'
bl_mutant pending-clause-dropped pending '&& [ "${pend:-1}" -eq 0 ] && [ "${fails:-1}" -eq 0 ]; then' '&& [ "${fails:-1}" -eq 0 ]; then'
# The `fails` clause has no mutant: a failing check with nothing pending on a BLOCKED PR already
# returned RED (20) above the probe (case `fails`), so the clause is defence in depth, not reachable alone.
# The `pend` and `fails` defaults have no mutant since #698: checks() rejects a rollup that is not three
# counts and advance() answers 11 on an empty total ahead of the probe (BLOCKED included), so no input reaches
# the probe with either count empty; the `:-1` defaults stay as defence in depth.
bl_mutant head-moved-branch-dropped moved 'PROBE=1; enqueue; erc=$?; PROBE=0
    if [ "$erc" -eq 25 ]; then' 'PROBE=1; enqueue; erc=$?; PROBE=0
    if false; then'
bl_mutant accepted-branch-dropped accepted 'if [ "$erc" -eq 0 ]; then
      sleep 8' 'if false; then
      sleep 8'
bl_mutant review-gate-dropped review 'REVIEW_REQUIRED|CHANGES_REQUESTED)' 'NEVER_MATCHES)'
bl_mutant review-only-one-value review 'REVIEW_REQUIRED|CHANGES_REQUESTED)' 'REVIEW_REQUIRED)'
bl_mutant review-unreadable-probes reviewunread 'echo "BLOCKED — reviewDecision unreadable (transient) — no enqueue attempt this pass; re-run"; return 11' 'rdec=""'

# --- 11. merge-shepherd.sh: a rate-limited GraphQL read is not live state (issue #698) --
# Under a GraphQL rate limit gh prints the error body on STDOUT. pr_state() split it into three
# non-empty words (an OPEN, unqueued PR) and pr_head() returned it as the head, so a bound run
# printed HEAD MOVED and exited 25 for a head that never moved; the empty rollup an unbound run
# got exited 21. Every read must be unreadable (exit 11), whether the body arrives with a failing
# exit status or with a success status (the shape check alone). Reuses part 7's stub.
# A "remaining points" pre-check is no substitute: the incident reported 3,831/5,000 left while every query was refused.
echo "11. a rate-limited read exits 11, never 25 or 21 (#698)" >&2
rl_c_status() { # every read answers the error body with a failing status
    MS_RATELIMIT=1 ms_run "$1" "$H1"
    ms_rc "rate limited, unbound: exit 11 (not 21)" 11
    ms_expect "rate limited, unbound: no write" "$(! ms_wrote; echo $?)"
    MS_RATELIMIT=1 ms_run "$1" "$H1" --expected-head "$H1"
    ms_rc "rate limited, bound: exit 11 (not 25)" 11
    ms_expect "rate limited, bound: no HEAD MOVED line" "$(! grep -q 'HEAD MOVED' <<<"$MS_OUT"; echo $?)"
    ms_expect "rate limited, bound: no write" "$(! ms_wrote; echo $?)"
}
rl_c_shape() { # every read answers the error body with exit 0 (the shape check alone)
    MS_RATELIMIT=1 MS_RATELIMIT_RC=0 ms_run "$1" "$H1"
    ms_rc "error body with exit 0, unbound: exit 11" 11
    ms_expect "error body with exit 0, unbound: no write" "$(! ms_wrote; echo $?)"
    MS_RATELIMIT=1 MS_RATELIMIT_RC=0 ms_run "$1" "$H1" --expected-head "$H1"
    ms_rc "error body with exit 0, bound: exit 11" 11
    ms_expect "error body with exit 0, bound: no write" "$(! ms_wrote; echo $?)"
}
rl_c_state() { # head and rollup readable, only the state read is refused
    # Without the shape check the body reads as an OPEN, unqueued PR and the run falls through to WAITING (also 11),
    # so the exit status alone cannot tell the two apart: the unreadable-state line is what proves the read was refused.
    MS_STATE_BODY=1 MS_STATE_BODY_RC=0 ms_run "$1" "$H1"
    ms_rc "state read returns an error body (exit 0), unbound: exit 11" 11
    ms_expect "state error body (exit 0), unbound: reported as unavailable, not read as an OPEN PR" "$(grep -q 'state unavailable' <<<"$MS_OUT"; echo $?)"
    MS_STATE_BODY=1 MS_STATE_BODY_RC=0 ms_run "$1" "$H1" --expected-head "$H1"
    ms_rc "state read returns an error body (exit 0), bound: exit 11" 11
    ms_expect "state error body (exit 0), bound: reported as unavailable" "$(grep -q 'state unavailable' <<<"$MS_OUT"; echo $?)"
    ms_expect "state error body: no write" "$(! ms_wrote; echo $?)"
    MS_STATE_BODY=1 ms_run "$1" "$H1" --expected-head "$H1"
    ms_rc "state read returns an error body (exit 1), bound: exit 11" 11
}
rl_c_head() { # state readable, only the head read is refused (the observed PR 1530 shape)
    MS_HEAD_BODY=1 ms_run "$1" "$H1" --expected-head "$H1"
    ms_rc "head read returns an error body (exit 1): exit 11 (not 25)" 11
    MS_HEAD_BODY=1 MS_HEAD_BODY_RC=0 ms_run "$1" "$H1" --expected-head "$H1"
    ms_rc "head read returns an error body (exit 0): exit 11 (not 25)" 11
    ms_expect "head error body: no write" "$(! ms_wrote; echo $?)"
}
rl_c_checks() { # state and head readable, only the rollup read is refused
    MS_CHECKS='{"errors":[{"type":"RATE_LIMIT","message":"API rate limit already exceeded"}]}' ms_run "$1" "$H1"
    ms_rc "rollup returns an error body, unbound: exit 11 (not 21)" 11
    ms_expect "rollup error body: reported unreadable (a body read as counts would not say so)" "$(grep -q 'checks unreadable' <<<"$MS_OUT"; echo $?)"
    MS_CHECKS_RC=1 ms_run "$1" "$H1"
    ms_rc "rollup read fails, unbound: exit 11 (not 21)" 11
    ms_expect "rollup unreadable: no write" "$(! ms_wrote; echo $?)"
}
rl_c_blocked() { # a BLOCKED PR with an unreadable rollup: unknown, never "no checks" (the guard has no BLOCKED exemption)
    local a
    for a in "" "--expected-head $H1"; do
        MS_INIT_STATE="OPEN BLOCKED false" MS_CHECKS_RC=1 ms_run "$1" "$H1" $a
        ms_rc "BLOCKED, rollup read fails (${a:-unbound}): exit 11 (not 21)" 11
        ms_expect "BLOCKED, rollup read fails (${a:-unbound}): no NO CHECKS line" "$(! grep -q 'NO CHECKS' <<<"$MS_OUT"; echo $?)"
        ms_expect "BLOCKED, rollup read fails (${a:-unbound}): no write" "$(! ms_wrote; echo $?)"
        MS_INIT_STATE="OPEN BLOCKED false" MS_CHECKS='{"errors":[{"type":"RATE_LIMIT","message":"API rate limit already exceeded"}]}' ms_run "$1" "$H1" $a
        ms_rc "BLOCKED, rollup returns an error body (${a:-unbound}): exit 11 (not 21)" 11
        ms_expect "BLOCKED, rollup error body (${a:-unbound}): no NO CHECKS line" "$(! grep -q 'NO CHECKS' <<<"$MS_OUT"; echo $?)"
        ms_expect "BLOCKED, rollup error body (${a:-unbound}): no write" "$(! ms_wrote; echo $?)"
    done
}
rl_node_unresolved() { # <label> — a bound CLEAN run whose node-id read was refused: the existing unresolved branch, no mutation
    ms_rc "$1: exit 11" 11
    ms_expect "$1: reports the node id did not resolve" "$(grep -q 'the PR node id did not resolve' <<<"$MS_OUT"; echo $?)"
    ms_expect "$1: no enqueue mutation was sent" "$(! grep -q 'enqueuePullRequest' "$MS_CALLS"; echo $?)"
}
rl_c_nodestatus() { # node-id read: well-shaped id with a failing status
    MS_FAILSTATUS="node" ms_run "$1" "$H1" --expected-head "$H1"
    rl_node_unresolved "node-id read exits 1 with an id"
}
rl_c_nodeshape() { # node-id read: the error body, with a failing and with a success status
    MS_NODE_BODY=1 ms_run "$1" "$H1" --expected-head "$H1"
    rl_node_unresolved "node-id read returns an error body (exit 1)"
    MS_NODE_BODY=1 MS_NODE_BODY_RC=0 ms_run "$1" "$H1" --expected-head "$H1"
    rl_node_unresolved "node-id read returns an error body (exit 0)"
}
rl_c_statusstate() { # state read: well-shaped value, failing status
    MS_FAILSTATUS="state" ms_run "$1" "$H1"
    ms_rc "state read exits 1 with a value: exit 11" 11
    ms_expect "state read exits 1 with a value: no write" "$(! ms_wrote; echo $?)"
}
rl_c_statushead() { # head read: well-shaped id, failing status
    MS_FAILSTATUS="head" ms_run "$1" "$H1" --expected-head "$H1"
    ms_rc "head read exits 1 with an id: exit 11" 11
    ms_expect "head read exits 1 with an id: no write" "$(! ms_wrote; echo $?)"
}
rl_c_statuschecks() { # rollup read: well-shaped counts, failing status
    MS_FAILSTATUS="checks" ms_run "$1" "$H1"
    ms_rc "rollup read exits 1 with counts: exit 11" 11
    ms_expect "rollup read exits 1 with counts: no write" "$(! ms_wrote; echo $?)"
}
RL_CASES="status shape state head checks blocked nodestatus nodeshape statusstate statushead statuschecks"
rl_suite() { # <script> [case …]
    local sc="$1" c cases; shift
    cases="${*:-$RL_CASES}"
    MS_FAILED=""
    for c in $cases; do "rl_c_$c" "$sc"; done
}
rl_suite "$MS_SRC/merge-shepherd.sh"
if [ -z "$MS_FAILED" ]; then ok "rate-limited-read cases all hold"; else bad "rate-limited-read cases failed:${MS_FAILED//|/
    - }"; fi
rl_mutant() { # <label> <case> <old text> <new text> — the mutated copy must fail the case that targets it
    [ "${PREFLIGHT_BASH32_PASS:-}" = 1 ] && return 0   # the 3.2 pass runs the unmutated cases only (#690)
    local label="$1" kill="$2" d="$MUT/rl-$1"
    rm -rf "$d"; mkdir -p "$d"; cp "$MS_SRC"/*.sh "$d/"
    if ! python3 -I -c '
import sys
p, old, new = sys.argv[1:4]
s = open(p).read()
if s.count(old) != 1:
    sys.exit(1)
open(p, "w").write(s.replace(old, new))
' "$d/merge-shepherd.sh" "$3" "$4"; then
        bad "rate-limit mutant '$label' did not apply (its anchor moved)"; return
    fi
    if ! bash -n "$d/merge-shepherd.sh" 2>/dev/null; then
        bad "rate-limit mutant '$label' did not apply (the mutated copy does not parse)"; return
    fi
    rl_suite "$d/merge-shepherd.sh" $kill
    if [ -n "$MS_FAILED" ]; then ok "rate-limit mutant '$label' fails case(s) $kill"
    else bad "rate-limit mutant '$label' passes case(s) $kill — its case is vacuous"; fi
}
# Each exit-status guard has its own mutant, killed by a stub that answers a well-shaped value and exits 1
# (MS_FAILSTATUS): the shape check cannot refuse that, so only the status check can.
rl_mutant state-status-dropped statusstate "isInMergeQueue)\"' 2>/dev/null)\" || return 1" "isInMergeQueue)\"' 2>/dev/null)\" || true"
rl_mutant head-status-dropped statushead "headRefOid' 2>/dev/null)\" || return 1" "headRefOid' 2>/dev/null)\" || true"
rl_mutant checks-status-dropped statuschecks "|length)\"' 2>/dev/null)\" || return 1" "|length)\"' 2>/dev/null)\" || true"
rl_mutant node-status-dropped nodestatus "pullRequest.id' 2>/dev/null)\" || prid=\"\"" "pullRequest.id' 2>/dev/null)\""
rl_mutant node-shape-dropped nodeshape "  grep -Eq '^[A-Za-z0-9_=-]+\$' <<<\"\$prid\" || prid=\"\"" '  true'
rl_mutant blocked-exemption-restored blocked '  if [ -z "${total:-}" ]; then' '  if [ -z "${total:-}" ] && [ "$ms" != BLOCKED ]; then'
rl_mutant state-shape-dropped state '  [ -z "$extra" ] || return 1
  case "$st" in OPEN|CLOSED|MERGED) ;; *) return 1 ;; esac
  case "$inq" in true|false) ;; *) return 1 ;; esac
  case "$ms" in
    BEHIND|BLOCKED|CLEAN|DIRTY|DRAFT|HAS_HOOKS|UNKNOWN|UNSTABLE|CONFLICTING) ;;
    *) return 1 ;;
  esac
' ''
rl_mutant head-shape-dropped head "  grep -Eq '^([0-9a-f]{40}|[0-9a-f]{64})\$' <<<\"\$out\" || return 1" '  true'
rl_mutant checks-shape-dropped checks "  grep -Eq '^[0-9]+ [0-9]+ [0-9]+\$' <<<\"\$out\" || return 1" '  true'
rl_mutant checks-guard-dropped "checks blocked" '  if [ -z "${total:-}" ]; then' '  if false; then'

# --- 12. merge-shepherd.sh: a failed-checks eject budget per head (issue #718) ---------
# The merge queue removing a PR for failed checks leaves the PR head's own checks green (merge_group runs sit on
# the queue's ref), so the PR is CLEAN and not queued again and the next pass re-enqueued it, without limit: 25
# enqueues in 38 minutes on velovate, every one returned as the same 10/11 a healthy queued PR returns. The budget
# is two failed-checks removals since the current head arrived, then exit 27 with no enqueue. Reuses part 7's stub,
# whose history read answers MS_HISTORY. Shapes that stay with today's behaviour: one removal (the transient-eject
# recovery), a head newer than the removals, a latest removal that is not failed checks, --direct. Shapes that
# fail closed (11): an unreadable history, an error body, a malformed removal, and two failed-checks removals with
# no readable arrival time, or an empty body with a success status. The BLOCKED probe's enqueue runs the same gate.
# NOT covered, because committedDate is set by the client: a commit authored before an earlier removal but pushed
# after it counts that removal (a false 27), and a forward-dated committer date puts the arrival after the real
# removals, so the budget never fires (a missed 27). Nor is sort_by(createdAt) given an out-of-order fixture.
echo "12. two failed-checks ejects at one head stop the re-enqueue, exit 27 (#718)" >&2
eh_json() { # <arrival: commit date|-> <force-push date|-> <removal "time|reason">… — the history read's answer
    local cd="$1" fd="$2"; shift 2
    printf '%s\n' "$@" | jq -R -s --arg cd "$cd" --arg fd "$fd" '
        {data:{repository:{pullRequest:{
          removed:{nodes:(split("\n") | map(select(length > 0) | split("|") | {createdAt:.[0], reason:(if .[1] == "null" then null else .[1] end)}))},
          commits:{nodes:(if $cd == "-" then [] else [{commit:{committedDate:$cd}}] end)},
          forces:{nodes:(if $fd == "-" then [] else [{createdAt:$fd}] end)}}}}}'
}
EH_T1="2026-12-02T06:30:00Z"; EH_T2="2026-12-02T06:40:00Z"; EH_BEFORE="2026-12-02T06:00:00Z"; EH_AFTER="2026-12-02T07:00:00Z"
eh_hist_calls() { grep -c REMOVED_FROM_MERGE_QUEUE_EVENT "$MS_CALLS" || true; }
eh_no_enqueue() { ! grep -q 'enqueuePullRequest' "$MS_CALLS"; }
eh_c_budget() { # two failed-checks removals after the head arrived: 27, no write
    MS_HISTORY="$(eh_json "$EH_BEFORE" - "$EH_T1|failed_checks" "$EH_T2|failed_checks")" ms_run "$1" "$H1"
    ms_rc "two failed-checks ejects at this head: exit 27" 27
    ms_expect "two ejects: no enqueue call" "$(eh_no_enqueue; echo $?)"
    ms_expect "two ejects: the stable EJECTED line" "$(grep -q 'EJECTED — removed from the merge queue for failed checks 2 times at ' <<<"$MS_OUT"; echo $?)"
    ms_expect "two ejects: no CLEAN-enqueuing line" "$(! grep -q 'CLEAN — enqueuing' <<<"$MS_OUT"; echo $?)"
    MS_HISTORY="$(eh_json "$EH_BEFORE" - "$EH_T1|failed_checks" "$EH_T2|failed_checks")" ms_run "$1" "$H1" --expected-head "$H1"
    ms_rc "two ejects, bound: exit 27" 27
    ms_expect "two ejects, bound: no enqueue call" "$(eh_no_enqueue; echo $?)"
    MS_HISTORY="$(eh_json "$EH_BEFORE" - "$EH_T1|FAILED_CHECKS" "$EH_T2|Failed_Checks")" ms_run "$1" "$H1"
    ms_rc "two ejects, reason in another case: exit 27" 27
    MS_HISTORY="$(eh_json "$EH_BEFORE" - "2026-12-02T05:00:00Z|manual" "$EH_T1|failed_checks" "$EH_T2|failed_checks")" ms_run "$1" "$H1"
    ms_rc "a manual removal before two failed ones does not reset the budget: exit 27" 27
    MS_HISTORY="$(eh_json "$EH_BEFORE" - "2026-12-02T05:00:00Z|failed_checks" "$EH_T1|failed_checks" "$EH_T2|failed_checks")" ms_run "$1" "$H1"
    ms_rc "three ejects, one of them before the head arrived: exit 27 on the two since" 27
    ms_expect "three ejects, one before the head: the count names the two since" "$(grep -q 'failed checks 2 times' <<<"$MS_OUT"; echo $?)"
}
eh_c_once() { # one failed-checks removal: the transient-eject recovery stays
    MS_HISTORY="$(eh_json "$EH_BEFORE" - "$EH_T1|failed_checks")" ms_run "$1" "$H1"
    ms_rc "one failed-checks eject: re-enqueues (exit 10)" 10
    ms_expect "one eject: the enqueue call was made" "$(grep -q 'enqueuePullRequest' "$MS_CALLS"; echo $?)"
    MS_HISTORY="$(eh_json "$EH_BEFORE" - "2026-12-02T05:00:00Z|failed_checks" "$EH_T1|failed_checks")" ms_run "$1" "$H1"
    ms_rc "two failed-checks ejects but only one since the head arrived: exit 10" 10
}
eh_c_newhead() { # two removals, then a new head
    MS_HISTORY="$(eh_json "$EH_AFTER" - "$EH_T1|failed_checks" "$EH_T2|failed_checks")" ms_run "$1" "$H1"
    ms_rc "two ejects, then a newer commit: re-enqueues (exit 10)" 10
    MS_HISTORY="$(eh_json "$EH_BEFORE" "$EH_AFTER" "$EH_T1|failed_checks" "$EH_T2|failed_checks")" ms_run "$1" "$H1"
    ms_rc "two ejects, then a force-push: re-enqueues (exit 10)" 10
    MS_HISTORY="$(eh_json "$EH_AFTER" "$EH_BEFORE" "$EH_T1|failed_checks" "$EH_T2|failed_checks")" ms_run "$1" "$H1"
    ms_rc "two ejects, newer commit and older force-push: the later one wins (exit 10)" 10
}
eh_c_otherreason() { # the latest removal is not failed checks: today's behaviour
    MS_HISTORY="$(eh_json "$EH_BEFORE" - "$EH_T1|failed_checks" "$EH_T2|manual")" ms_run "$1" "$H1"
    ms_rc "latest removal manual: re-enqueues (exit 10)" 10
    MS_HISTORY="$(eh_json "$EH_BEFORE" - "$EH_T1|failed_checks" "$EH_T2|failed_checks" "2026-12-02T06:50:00Z|manual")" ms_run "$1" "$H1"
    ms_rc "two failed then a manual removal: re-enqueues (exit 10)" 10
    MS_HISTORY="$(eh_json "$EH_BEFORE" - "$EH_T1|failed_checks" "$EH_T2|null")" ms_run "$1" "$H1"
    ms_rc "latest removal with a null reason: re-enqueues (exit 10)" 10
}
eh_c_unreadable() { # fail closed: 11, no enqueue
    MS_HISTORY_RC=1 ms_run "$1" "$H1"
    ms_rc "history read fails: exit 11" 11
    ms_expect "history read fails: no enqueue" "$(eh_no_enqueue; echo $?)"
    ms_expect "history read fails: says so" "$(grep -q 'eject history unreadable' <<<"$MS_OUT"; echo $?)"
    MS_HISTORY_BODY=1 MS_HISTORY_RC=0 ms_run "$1" "$H1"
    ms_rc "history answers a rate-limit body (exit 0): exit 11" 11
    ms_expect "rate-limit body (exit 0): no enqueue" "$(eh_no_enqueue; echo $?)"
    MS_HISTORY_BODY=1 ms_run "$1" "$H1"
    ms_rc "history answers a rate-limit body (exit 1): exit 11" 11
    ms_expect "rate-limit body (exit 1): no enqueue" "$(eh_no_enqueue; echo $?)"
    MS_HISTORY='{"data":{"repository":{"pullRequest":null}}}' ms_run "$1" "$H1"
    ms_rc "history for a null pull request: exit 11" 11
    MS_HISTORY='{"data":{"repository":{"pullRequest":{"removed":{"nodes":[{"createdAt":"yesterday","reason":"failed_checks"}]},"commits":{"nodes":[]},"forces":{"nodes":[]}}}}}' ms_run "$1" "$H1"
    ms_rc "a removal with a malformed timestamp: exit 11" 11
    MS_HISTORY='{"data":{"repository":{"pullRequest":{"removed":{"nodes":[{}]},"commits":{"nodes":[]},"forces":{"nodes":[]}}}}}' ms_run "$1" "$H1"
    ms_rc "a removal node with no fields: exit 11" 11
    MS_HISTORY='not json' ms_run "$1" "$H1"
    ms_rc "history is not JSON: exit 11" 11
    MS_HISTORY="$(eh_json - - "$EH_T1|failed_checks" "$EH_T2|failed_checks")" ms_run "$1" "$H1"
    ms_rc "two failed ejects and no arrival time: exit 11" 11
    ms_expect "two failed ejects and no arrival time: no enqueue" "$(eh_no_enqueue; echo $?)"
    MS_HISTORY="$(eh_json "2026-12-02T06:00:00+01:00" - "$EH_T1|failed_checks" "$EH_T2|failed_checks")" ms_run "$1" "$H1"
    ms_rc "two failed ejects and a non-UTC arrival time: exit 11" 11
    MS_HISTORY="$(eh_json - - "$EH_T1|failed_checks")" ms_run "$1" "$H1"
    ms_rc "one failed eject needs no arrival time: exit 10" 10
    MS_HISTORY_EMPTY=1 ms_run "$1" "$H1"
    ms_rc "history answers an empty body with exit 0: exit 11" 11
    ms_expect "empty body (exit 0): no enqueue" "$(eh_no_enqueue; echo $?)"
    MS_HISTORY_EMPTY=1 ms_run "$1" "$H1" --expected-head "$H1"
    ms_rc "empty body (exit 0), bound: exit 11" 11
    ms_expect "empty body (exit 0), bound: no enqueue" "$(eh_no_enqueue; echo $?)"
}
eh_c_nohead() { # the budget is spent but the head cannot be read: 11, no placeholder head, no enqueue
    MS_HEAD_RC=1 MS_HISTORY="$(eh_json "$EH_BEFORE" - "$EH_T1|failed_checks" "$EH_T2|failed_checks")" ms_run "$1" "$H1"
    ms_rc "two ejects, head unreadable: exit 11 (not 27)" 11
    ms_expect "two ejects, head unreadable: no EJECTED line with a placeholder head" "$(! grep -q 'EJECTED —' <<<"$MS_OUT"; echo $?)"
    ms_expect "two ejects, head unreadable: no enqueue" "$(eh_no_enqueue; echo $?)"
}
eh_c_probe() { # the BLOCKED probe's enqueue is budgeted too
    MS_INIT_STATE="OPEN BLOCKED false" MS_HISTORY="$(eh_json "$EH_BEFORE" - "$EH_T1|failed_checks" "$EH_T2|failed_checks")" ms_run "$1" "$H1"
    ms_rc "BLOCKED, two ejects: exit 27" 27
    ms_expect "BLOCKED, two ejects: the probe enqueue is never made" "$(eh_no_enqueue; echo $?)"
    MS_INIT_STATE="OPEN BLOCKED false" MS_HISTORY="$(eh_json "$EH_BEFORE" - "$EH_T1|failed_checks")" ms_run "$1" "$H1"
    ms_rc "BLOCKED, one eject: the probe enqueues (exit 10)" 10
    MS_INIT_STATE="OPEN BLOCKED false" MS_HISTORY_RC=1 ms_run "$1" "$H1"
    ms_rc "BLOCKED, history unreadable: exit 11" 11
    ms_expect "BLOCKED, history unreadable: no enqueue" "$(eh_no_enqueue; echo $?)"
}
eh_c_watch() { # 27 is terminal: the loop does not poll on, and the history is read once
    MS_HISTORY="$(eh_json "$EH_BEFORE" - "$EH_T1|failed_checks" "$EH_T2|failed_checks")" ms_run "$1" "$H1" --watch 5 --poll 1
    ms_rc "--watch: 27 stops the loop" 27
    ms_expect "--watch: no bounded-exit line" "$(! grep -q 'bounded-exit' <<<"$MS_OUT"; echo $?)"
    ms_expect "--watch: the history was read once" "$([ "$(eh_hist_calls)" = 1 ]; echo $?)"
}
eh_c_direct() { # --direct has no queue: the budget is not read, the merge goes ahead
    MS_HISTORY="$(eh_json "$EH_BEFORE" - "$EH_T1|failed_checks" "$EH_T2|failed_checks")" ms_run "$1" "$H1" --direct
    ms_rc "--direct with two ejects in the history: merges (exit 0)" 0
    ms_expect "--direct: the history is never read" "$([ "$(eh_hist_calls)" = 0 ]; echo $?)"
}
EH_CASES="budget once newhead otherreason unreadable nohead probe watch direct"
eh_suite() { # <script> [case …]
    local sc="$1" c cases; shift
    cases="${*:-$EH_CASES}"
    MS_FAILED=""
    for c in $cases; do "eh_c_$c" "$sc"; done
}
eh_suite "$MS_SRC/merge-shepherd.sh"
if [ -z "$MS_FAILED" ]; then ok "eject-budget cases all hold"; else bad "eject-budget cases failed:${MS_FAILED//|/
    - }"; fi
eh_mutant() { # <label> <case> <old text> <new text> — the mutated copy must fail the case that targets it
    [ "${PREFLIGHT_BASH32_PASS:-}" = 1 ] && return 0   # the 3.2 pass runs the unmutated cases only (#690)
    local label="$1" kill="$2" d="$MUT/eh-$1"
    rm -rf "$d"; mkdir -p "$d"; cp "$MS_SRC"/*.sh "$d/"
    if ! python3 -I -c '
import sys
p, old, new = sys.argv[1:4]
s = open(p).read()
if s.count(old) != 1:
    sys.exit(1)
open(p, "w").write(s.replace(old, new))
' "$d/merge-shepherd.sh" "$3" "$4"; then
        bad "eject-budget mutant '$label' did not apply (its anchor moved)"; return
    fi
    if ! bash -n "$d/merge-shepherd.sh" 2>/dev/null; then
        bad "eject-budget mutant '$label' did not apply (the mutated copy does not parse)"; return
    fi
    eh_suite "$d/merge-shepherd.sh" $kill
    if [ -n "$MS_FAILED" ]; then ok "eject-budget mutant '$label' fails case(s) $kill"
    else bad "eject-budget mutant '$label' passes case(s) $kill — its case is vacuous"; fi
}
eh_mutant guard-removed budget 'if [ "$n" -ge "$EJECT_LIMIT" ] && [ "$latest" = 1 ]; then' 'if false; then'
eh_mutant limit-of-three budget 'EJECT_LIMIT=2' 'EJECT_LIMIT=3'
eh_mutant limit-of-one once 'EJECT_LIMIT=2' 'EJECT_LIMIT=1'
eh_mutant latest-clause-dropped otherreason ' && [ "$latest" = 1 ]; then' '; then'
eh_mutant arrival-ignored "newhead once" '| map(select(.createdAt > $arrived))' '| map(select(true))'
eh_mutant arrival-max-becomes-min newhead '| ($arr | max) as $arrived' '| ($arr | min) as $arrived'
eh_mutant reason-case-sensitive budget '((.reason // "") | ascii_downcase) == "failed_checks"' '(.reason // "") == "failed_checks"'
eh_mutant unreadable-proceeds unreadable 'if ! hist="$(eject_history)"; then' 'if false; then'
eh_mutant shape-check-dropped unreadable 'def must(c): if c then . else error("shape") end;' 'def must(c): .;'
eh_mutant arrival-demand-dropped unreadable '| must(($arr | length) > 0 and ($arr | all(zt)))' ''
eh_mutant empty-body-accepted unreadable "  grep -Eq '^[0-9]+ [01]\$' <<<\"\$res\" || return 1" '  true'
eh_mutant placeholder-head nohead '    if ! head="$(pr_head)"; then' '    if ! head="$(pr_head)" && false; then'
eh_mutant clean-gate-removed budget '    eject_gate; grc=$?
    [ "$grc" -ne 0 ] && return "$grc"
    echo "CLEAN — enqueuing' '    echo "CLEAN — enqueuing'
eh_mutant probe-gate-removed probe '    eject_gate; grc=$?
    [ "$grc" -ne 0 ] && return "$grc"
    echo "BLOCKED — all checks green' '    echo "BLOCKED — all checks green'
eh_mutant 27-not-terminal watch '0|1|20|22|24|25|26|27) exit' '0|1|20|22|24|25|26) exit'

# ------------------------------------------------------------------------------
if [ "$fail" -eq 0 ]; then
    echo "poll-queue-eject tests: all green" >&2
    exit 0
else
    echo "poll-queue-eject tests: FAILURES above" >&2
    exit 1
fi
