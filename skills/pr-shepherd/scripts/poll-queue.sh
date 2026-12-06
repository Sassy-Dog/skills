#!/usr/bin/env bash
# Poll merge-queue state for one or more enqueued PRs; exit when all are terminal.
# Queue-phase companion to poll-prs.sh: poll-prs.sh waits for *checks* to finish;
# this waits for the *queue* to finish after `gh pr merge --auto` has enqueued.
#
# Terminal per PR:
#   MERGED                        -> result "merged"   (queue succeeded)
#   OPEN  + isInMergeQueue:false  -> disambiguate via the last RemovedFromMergeQueueEvent:
#     reason "merged"               -> result "merged"   (queue merged it; the PR-state flip
#                                      to MERGED lags the queue-entry removal by a beat — #60)
#     no event, but seen in queue   -> NOT terminal      (the removal EVENT lags too — #234; a
#                                      non-empty QSTATES disproves "never enqueued", so re-read
#                                      next tick rather than guess a verdict)
#     any other reason              -> result "ejected"  (queue ejected it)
#     no event AND never in queue   -> result "not-enqueued"  (it was never enqueued: the --auto
#                                      method-flag trap, or a PR GitHub holds BLOCKED, e.g. on
#                                      unresolved review threads, so the enqueue was refused —
#                                      #678; this is NOT an eject and must not be recovered as one)
#   CLOSED (not merged)           -> result "closed"   (closed without merge)
#
# Does NOT merge, re-enqueue, or recover — coordinator inspects exit state and decides.
# Prints a one-line status per PR per tick to stderr; emits final JSON to stdout:
#   {"prs":[{"pr":N,"result":"merged|ejected|not-enqueued|closed","queueEntryState":"..."}]}
# "not-enqueued" is judged only from what THIS run saw: no removal event on the PR's timeline and
# no queue entry on any tick. It cannot say WHY the enqueue did not happen (merge-shepherd.sh's
# `BLOCKED BY GITHUB` line, exit 26, names GitHub's reason; its `EJECTED` line, exit 27, says the queue has removed the PR for failed checks twice at its head). The case it can misread: a
# poller whose FIRST tick comes after the entry has already left the queue while the removal
# event still lags (#234). Nothing was seen in the queue by this run and the timeline is still
# empty, so a real eject or merge reads `not-enqueued`. (A long-ago eject is not this case: the
# query takes `last:1` removal events, so it still reads `ejected`.) Start the poller while the
# PR is queued, or treat `not-enqueued` as "not seen in the queue by this run", never as proof.
# A failed `gh api graphql` call logs and retries next tick — it never kills the watch.
#
# Usage: poll-queue.sh <PR1> [PR2 ...]
# Env:   REPO=owner/name        target repo (default: inferred from cwd)
#        POLL_INTERVAL=60       seconds between ticks (queue cycles are slow)
#        POLL_MAX_TICKS=60      ceiling (60 * 60s = 1 hour); exit 124 when hit

set -euo pipefail

if [[ $# -lt 1 ]]; then
    echo "usage: $0 <PR-number> [PR-number ...]" >&2
    exit 64
fi

PRS=("$@")
for pr in "${PRS[@]}"; do
    if [[ ! "$pr" =~ ^[0-9]+$ ]]; then
        echo "error: '$pr' is not a PR number" >&2
        exit 64
    fi
done

INTERVAL="${POLL_INTERVAL:-60}"
MAX_TICKS="${POLL_MAX_TICKS:-60}"  # 60 ticks * 60s = 1 hour ceiling

if [[ -n "${REPO:-}" ]]; then
    if [[ "$REPO" != */* ]]; then
        echo "error: REPO must be owner/name" >&2
        exit 64
    fi
    OWNER="${REPO%%/*}"
    NAME="${REPO##*/}"
else
    if ! repo_json=$(gh repo view --json owner,name 2>/dev/null); then
        echo "error: not in a GitHub repo and REPO env not set" >&2
        exit 64
    fi
    OWNER=$(jq -r '.owner.login' <<<"$repo_json")
    NAME=$(jq -r '.name' <<<"$repo_json")
fi

# isInMergeQueue / mergeQueueEntry are GraphQL-only — `gh pr view --json
# isInMergeQueue` fails with `Unknown JSON field`. This is the query from
# references/merge-queue.md "Confirm the enqueue took", plus the timeline read
# that disambiguates a real eject from the merged-but-state-not-flipped race
# (#60) — same round-trip, no second call.
query_pr() {
    local pr="$1"
    gh api graphql \
        -f query='query($owner:String!,$name:String!,$pr:Int!){
            repository(owner:$owner,name:$name){
                pullRequest(number:$pr){
                    state isInMergeQueue mergeQueueEntry{ state position }
                    timelineItems(itemTypes:[REMOVED_FROM_MERGE_QUEUE_EVENT], last:1){
                        nodes{ ... on RemovedFromMergeQueueEvent { reason } }}}}}' \
        -f owner="$OWNER" -f name="$NAME" -F pr="$pr" \
        --jq '.data.repository.pullRequest' 2>/dev/null
}

# Parallel arrays aligned with PRS (no associative arrays — macOS bash 3.2).
RESULTS=()  # "" until terminal, then merged|ejected|not-enqueued|closed
QSTATES=()  # last seen mergeQueueEntry.state, "" if never seen in queue
for i in "${!PRS[@]}"; do
    RESULTS[i]=""
    QSTATES[i]=""
done

tick=0
while true; do
    tick=$((tick + 1))
    echo "--- tick $tick / $MAX_TICKS  ($(date +%H:%M:%S)) ---" >&2
    all_done=1
    for i in "${!PRS[@]}"; do
        pr="${PRS[$i]}"
        if [[ -n "${RESULTS[$i]}" ]]; then
            printf 'PR #%-5s  terminal: %s\n' "$pr" "${RESULTS[$i]}" >&2
            continue
        fi

        if ! view=$(query_pr "$pr") || [[ -z "$view" || "$view" == "null" ]]; then
            echo "PR #$pr   WARN: gh api graphql failed (transient — retrying next tick)" >&2
            all_done=0
            continue
        fi

        state=$(jq -r '.state' <<<"$view")
        in_queue=$(jq -r '.isInMergeQueue' <<<"$view")
        q_state=$(jq -r '.mergeQueueEntry.state // empty' <<<"$view")
        q_pos=$(jq -r '.mergeQueueEntry.position // empty' <<<"$view")
        [[ -n "$q_state" ]] && QSTATES[$i]="$q_state"

        case "$state/$in_queue" in
            MERGED/*)
                RESULTS[$i]="merged"
                printf 'PR #%-5s  MERGED ✅\n' "$pr" >&2
                ;;
            CLOSED/*)
                RESULTS[$i]="closed"
                printf 'PR #%-5s  CLOSED without merge ❌\n' "$pr" >&2
                ;;
            OPEN/true)
                all_done=0
                printf 'PR #%-5s  OPEN  in queue  entry: %s  position: %s\n' \
                    "$pr" "${q_state:-?}" "${q_pos:-?}" >&2
                ;;
            OPEN/false)
                # Race guard (#60): GitHub removes the queue entry a beat before
                # flipping the PR to MERGED, so OPEN + isInMergeQueue:false is
                # momentarily true for a PR the queue just merged. The removal
                # event's reason disambiguates. Allowlist the benign — reason is
                # an open String, so ONLY "merged" is a healthy exit; any other
                # reason is a genuine eject, and no removal event at all is a
                # genuine eject ONLY for a PR never seen in the queue (#234).
                removal_reason=$(jq -r '.timelineItems.nodes[-1].reason // empty' <<<"$view")
                if [[ "$removal_reason" == "merged" ]]; then
                    RESULTS[$i]="merged"
                    printf 'PR #%-5s  MERGED ✅  (removal reason "merged"; PR-state flip lagging)\n' "$pr" >&2
                elif [[ -z "$removal_reason" && -n "${QSTATES[$i]}" ]]; then
                    # The removal EVENT lags too (#234): the entry is gone and
                    # the timeline is still empty. An empty timeline alone does
                    # NOT mean "never enqueued" — QSTATES says this PR was in
                    # the queue on an earlier tick, so that reading is disproven
                    # and neither "merged" nor "ejected" is supported yet. Stay
                    # non-terminal and re-read; the loop's global POLL_MAX_TICKS
                    # ceiling (exit 124 = undetermined) already bounds this, so
                    # deliberately NO per-PR counter — its fall-through verdict
                    # would re-create the false "ejected" on a merely slow
                    # timeline that this branch exists to remove.
                    all_done=0
                    printf 'PR #%-5s  queue entry gone, removal event not yet visible (last queue-entry state: %s) — re-reading\n' \
                        "$pr" "${QSTATES[$i]}" >&2
                elif [[ -z "$removal_reason" ]]; then
                    # No removal event AND never seen in the queue (the lag case above
                    # already took the seen-in-queue shape): the PR was never enqueued (#678).
                    RESULTS[$i]="not-enqueued"
                    {
                        printf 'PR #%-5s  NOT ENQUEUED ⚠️  OPEN, isInMergeQueue:false, no removal event, not seen in the queue by this run\n' "$pr"
                        echo "           This run saw no eject. Usually the enqueue never took: a PR GitHub holds BLOCKED"
                        echo "           (unresolved review threads, a missing approval) refuses it, and so does the"
                        echo "           --auto method-flag trap. merge-shepherd.sh prints GitHub's reason"
                        echo "           (BLOCKED BY GITHUB, exit 26). Do NOT treat it as 'Eject recovery'."
                    } >&2
                else
                    RESULTS[$i]="ejected"
                    {
                        printf 'PR #%-5s  EJECTED 🚨  OPEN with isInMergeQueue:false (removal reason: %s; last queue-entry state: %s)\n' \
                            "$pr" "${removal_reason:-none}" "${QSTATES[$i]:-never seen in queue}"
                        echo "           A removal reason that is not \"merged\" means the queue ejected it"
                        echo "           (merge_group failed on the rebased ref). A missing event on a PR that WAS seen in the queue is neither:"
                        echo "           that case stays non-terminal and re-reads (#234). One never seen in the queue is not-enqueued (#678)."
                        echo "           Do NOT blindly re-enqueue — see 'Eject recovery' in references/merge-queue.md."
                    } >&2
                fi
                ;;
            *)
                echo "PR #$pr   WARN: unexpected response ($state / inQueue=$in_queue) — retrying next tick" >&2
                all_done=0
                ;;
        esac
    done

    if [[ "$all_done" == "1" ]]; then
        echo "--- all PRs terminal at tick $tick ---" >&2
        break
    fi

    if [[ "$tick" -ge "$MAX_TICKS" ]]; then
        echo "--- max ticks reached, exiting non-zero ---" >&2
        exit 124  # match GNU timeout's "timed out" convention
    fi

    sleep "$INTERVAL"
done

# Final JSON for the coordinator to parse + decide (merged vs eject recovery).
out='{"prs":['
first=1
for i in "${!PRS[@]}"; do
    [[ "$first" == "1" ]] || out+=','
    out+=$(jq -cn --argjson pr "${PRS[$i]}" --arg result "${RESULTS[$i]}" --arg qs "${QSTATES[$i]}" \
        '{pr:$pr, result:$result, queueEntryState:(if $qs=="" then null else $qs end)}')
    first=0
done
out+=']}'
echo "$out"
