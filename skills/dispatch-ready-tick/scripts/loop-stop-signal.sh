#!/usr/bin/env bash
# loop-stop-signal.sh — the harness-neutral stop signal for a dispatch-ready-tick drain whose loop
# driver cannot be told to stop from inside a tick (issue #766, #775).
#
#   loop-stop-signal.sh clear                      first thing every tick does
#   loop-stop-signal.sh record <STATE>             a tick that §7 confirmed terminal
#   loop-stop-signal.sh check [--pace S] [--max-age S]    the loop driver's condition
#   loop-stop-signal.sh command [--limit TOKEN] [--pace S]   print the exact omp /loop command
#
# WHY IT EXISTS. dispatch-ready-tick §7 ends a drain at a terminal state, and work-ready Tier 1
# drivers can stop themselves (no further wakeup/timer, CronDelete, or manage_task kill). omp's /loop
# (src/slash-commands/builtin-modes.ts, src/modes/loop-limit.ts, src/modes/loop-condition.ts, omp
# 19.4.4) and Tier 3 external runners (`drain-loop.sh`) drive fresh ticks from outside: omp's /loop
# prompt after every yield, `5m` is a duration bound, the model has no tool to turn loop mode off,
# and the loop ends only on its count or duration, a second /loop (Esc only pauses it), or a `--while`/`--until
# '<cmd>'` condition. So a drained queue kept ticking. This script is the one thing such a
# condition can read: a tick RECORDS what §7 decided, and the loop driver CHECKS it by exit status.
# §7 stays the only place a terminal state is decided. `record` never derives a state, and `check`
# never reads GitHub.
#
# WHERE THE MARKER LIVES. In the checkout's git dir, `git rev-parse --git-path`, so it is local and
# never tracked (it cannot reach a commit, a PR or `git status`). The file name carries a cksum of
# the checkout's top-level path and the marker repeats that path on its `top=` line: two drains in
# two checkouts, or in two worktrees of one repository, never share a marker, and a marker copied
# between checkouts is rejected as malformed rather than believed. `git rev-parse --git-path` is
# per worktree on git 2.x, and the key does not rely on that.
#
# THE LIFECYCLE, and why a NEW DRAIN CANNOT INHERIT AN OLD ONE'S MARKER. omp evaluates the
# condition AFTER a yield, before RE-submitting: the first tick of a loop always runs, and only the
# ticks after it are gated. Every tick therefore runs `clear` BEFORE it does anything else, and a
# tick that ends terminal runs `record` as its last act. Whatever the previous drain left behind is
# gone before the new drain's first condition evaluation, and a tick that dies midway (an API
# failure, a crash, a context limit) has already cleared it and so leaves the loop running. A
# non-terminal tick needs no clear of its own: it began with one. `check` adds one
# more defence, so a marker that survives anyway (an operator pausing a loop with Esc and resuming
# it with another prompt much later) is not a verdict on THIS drain: a marker older than --max-age
# (default 600 s; a terminal tick is read within seconds of being written) is stale and means
# "continue".
#
# EXIT CODES OF `check`, written for omp's rule (src/modes/loop-condition.ts): for `--until`,
# exit 0 halts the loop, exit 1 continues it, and ANY other status is "the condition itself is
# broken": the loop is disabled with an error. So:
#   0   the last tick recorded a terminal state, fresh, well formed, for THIS checkout
#   1   keep looping: no marker, or a marker older than --max-age
#   3   the condition cannot give an honest answer: not in a git checkout, the marker is present
#       but unreadable, malformed, for another checkout, or dated in the future, or the clock is
#       unreadable. The loop is STOPPED WITH AN ERROR and never read as drained.
#   64  usage error (an unknown flag, a bad number, an unknown state)
# THE DECISION THAT LOOKS LIKE AN INCONSISTENCY: a marker that exists but is damaged exits 3
# (stop, loudly) rather than 1 (keep looping). Exit 1 would hide a writer bug behind an endless
# loop, which is the very failure this file exists to end; exit 0 would be a false "drained", and
# a drained queue is the one verdict that makes the operator walk away. A damaged marker cannot
# arise from `record` (it writes a temp file and renames it into place, so a reader sees all of
# it or none), so exit 3 means somebody or something else touched it, and a human should look.
# An ABSENT or STALE marker is the ordinary "not terminal" answer and exits 1.
#
# PACING (`check --pace S`). omp re-submits the instant the model yields (after an 800 ms Esc
# window), with no interval, so ticks that merely wait on CI run back to back. The one place a
# delay can go without raising an omp setting is the condition itself: when it answers "continue",
# `check` sleeps S seconds first. It sleeps ONLY on exit 1, never before a terminal answer or an
# error. omp's deadline for one evaluation is `loop.conditionTimeoutMs`, default 30 s, and a
# timeout disables the loop, so S is capped at 25 and a larger value is a usage error rather than
# a silent clamp. This script never changes an omp setting; the cap is hard (`check --pace 60` is a
# usage error), and an operator who LOWERED the deadline (omp offers 10 s) must pass a --pace below it.
#
# DIAGNOSTICS go to stdout, one line. omp's error message previews the condition's `output`; this
# file did not verify that stderr is part of it, so the line that matters is on stdout.
#
# Shipped script: it runs on macOS's bash 3.2 (no mapfile, no associative array, no empty array
# under `set -u`), needs only git, cksum, cut, date, dirname, mv, rm, sed and sleep, and writes nothing but the marker.
# `scripts/test-loop-stop-signal.sh` executes every exit-3 branch below and mutation-proves each.
# Which case holds which branch is listed in one place, that gate's header (item 4), not here.
# Untested by name: none.
set -u
export LC_ALL=C

MARKER_HEADER="dispatch-ready-loop-stop v1"
MARKER_END="end"
DEFAULT_MAX_AGE=600
MAX_PACE=25
MAX_MAX_AGE=86400
MAX_FUTURE_SKEW=60

say() { printf '%s\n' "loop-stop-signal: $*"; }

usage() {
    say "usage: loop-stop-signal.sh clear | record COMPLETE|DEFERRED|STALLED|DEGRADED | check [--pace S] [--max-age S] | command [--limit TOKEN] [--pace S]"
}

# A bounded non-negative integer: digits only, at most 5 of them, within [min, max].
is_int_in() { # value min max
    case "$1" in
        '' | *[!0-9]*) return 1 ;;
    esac
    [ "${#1}" -le 5 ] || return 1
    [ "$1" -ge "$2" ] && [ "$1" -le "$3" ]
}

# Sets top and marker; on failure prints the reason and returns 1.
resolve_marker() {
    top=$(git rev-parse --show-toplevel 2>/dev/null) || top=""
    if [ -z "$top" ]; then
        say "cannot locate the stop signal: not inside a git checkout"
        return 1
    fi
    key=$(printf '%s' "$top" | cksum | cut -d' ' -f1)
    case "$key" in
        '' | *[!0-9]*)
            say "cannot key the stop signal: cksum gave no number"
            return 1
            ;;
    esac
    marker=$(cd "$top" && git rev-parse --git-path "dispatch-ready-loop-stop-$key" 2>/dev/null) || marker=""
    if [ -z "$marker" ]; then
        say "cannot locate the stop signal: git gave no git-path"
        return 1
    fi
    case "$marker" in
        /*) ;;
        *) marker="$top/$marker" ;;
    esac
    return 0
}

now_epoch() {
    now=$(date +%s 2>/dev/null) || now=""
    case "$now" in
        '' | *[!0-9]*) return 1 ;;
    esac
    return 0
}

cmd_clear() {
    resolve_marker || return 3
    rm -f "$marker" "$marker".tmp.* 2>/dev/null
    if [ -e "$marker" ] || [ -L "$marker" ]; then
        say "could not clear the stop signal at $marker"
        return 3
    fi
    say "stop signal cleared"
    return 0
}

cmd_record() {
    state="${1:-}"
    case "$state" in
        COMPLETE | DEFERRED | STALLED | DEGRADED) ;;
        *)
            say "unknown terminal state '$state' (exactly COMPLETE, DEFERRED, STALLED or DEGRADED)"
            return 64
            ;;
    esac
    resolve_marker || return 3
    now_epoch || {
        say "cannot record the stop signal: the clock is unreadable"
        return 3
    }
    # `mv -f` onto a directory moves the temp file INTO it and exits 0, a record that wrote nothing.
    # A symlink to a regular file is fine: rename replaces the link itself.
    if [ -e "$marker" ] && [ ! -f "$marker" ]; then
        say "cannot record the stop signal: $marker exists and is not a regular file"
        return 3
    fi
    tmp="$marker.tmp.$$"
    if ! printf '%s\n' "$MARKER_HEADER" "state=$state" "at=$now" "top=$top" "$MARKER_END" >"$tmp" 2>/dev/null; then
        rm -f "$tmp" 2>/dev/null
        say "could not write the stop signal under the git dir"
        return 3
    fi
    if ! mv -f "$tmp" "$marker" 2>/dev/null; then
        rm -f "$tmp" 2>/dev/null
        say "could not move the stop signal into place"
        return 3
    fi
    # Never report a record that is not there: read back what the rename was supposed to leave.
    if [ -L "$marker" ] || [ ! -f "$marker" ] || [ "$(sed -n 2p "$marker" 2>/dev/null)" != "state=$state" ]; then
        say "the stop signal is not in place after the write: $marker"
        return 3
    fi
    say "stop signal recorded: $state at $now"
    return 0
}

# Reads $marker. Returns 0 well formed (m_state, m_at set), 1 absent, 2 damaged (bad_reason set).
read_marker() {
    m_state=""
    m_at=""
    bad_reason=""
    if [ ! -e "$marker" ] && [ ! -L "$marker" ]; then
        return 1
    fi
    if [ -L "$marker" ] || [ ! -f "$marker" ] || [ ! -r "$marker" ]; then
        bad_reason="the stop signal exists but is not a readable regular file"
        return 2
    fi
    n=0
    while IFS= read -r line || [ -n "$line" ]; do
        n=$((n + 1))
        case "$n" in
            1)
                [ "$line" = "$MARKER_HEADER" ] || {
                    bad_reason="the stop signal has the wrong header"
                    return 2
                }
                ;;
            2)
                case "$line" in
                    state=COMPLETE | state=DEFERRED | state=STALLED | state=DEGRADED) m_state="${line#state=}" ;;
                    *)
                        bad_reason="the stop signal names no terminal state"
                        return 2
                        ;;
                esac
                ;;
            3)
                m_at="${line#at=}"
                case "$line" in
                    at=*) ;;
                    *)
                        bad_reason="the stop signal has no time"
                        return 2
                        ;;
                esac
                case "$m_at" in
                    '' | *[!0-9]*)
                        bad_reason="the stop signal time is not a number"
                        return 2
                        ;;
                esac
                [ "${#m_at}" -le 12 ] || {
                    bad_reason="the stop signal time is out of range"
                    return 2
                }
                ;;
            4)
                [ "$line" = "top=$top" ] || {
                    bad_reason="the stop signal belongs to another checkout"
                    return 2
                }
                ;;
            5)
                [ "$line" = "$MARKER_END" ] || {
                    bad_reason="the stop signal is truncated or carries extra text"
                    return 2
                }
                ;;
            *)
                bad_reason="the stop signal carries extra lines"
                return 2
                ;;
        esac
    done <"$marker"
    if [ "$n" -ne 5 ]; then
        bad_reason="the stop signal is truncated"
        return 2
    fi
    return 0
}

cmd_check() {
    pace=0
    max_age="$DEFAULT_MAX_AGE"
    while [ $# -gt 0 ]; do
        case "$1" in
            --pace)
                is_int_in "${2:-}" 0 "$MAX_PACE" || {
                    say "--pace needs whole seconds from 0 to $MAX_PACE (omp's condition deadline is 30 s by default)"
                    return 64
                }
                pace="$2"
                shift 2
                ;;
            --max-age)
                is_int_in "${2:-}" 1 "$MAX_MAX_AGE" || {
                    say "--max-age needs whole seconds from 1 to $MAX_MAX_AGE"
                    return 64
                }
                max_age="$2"
                shift 2
                ;;
            *)
                say "unknown check argument '$1'"
                return 64
                ;;
        esac
    done
    resolve_marker || return 3
    read_marker
    rc=$?
    if [ "$rc" -eq 2 ]; then
        say "$bad_reason; stopping the loop with an error rather than guessing (run 'clear' to remove it)"
        return 3
    fi
    now_epoch || {
        say "the clock is unreadable; cannot judge the stop signal"
        return 3
    }
    if [ "$rc" -eq 0 ]; then
        age=$((now - m_at))
        if [ "$age" -lt "-$MAX_FUTURE_SKEW" ]; then
            say "the stop signal is dated in the future; stopping the loop with an error rather than guessing"
            return 3
        fi
        if [ "$age" -le "$max_age" ]; then
            say "terminal: $m_state, recorded ${age}s ago"
            return 0
        fi
    fi
    # Absent, or older than --max-age: not a verdict on this drain. Pace, then continue.
    if [ "$pace" -gt 0 ]; then
        sleep "$pace"
    fi
    return 1
}

cmd_command() {
    limit=""
    pace=20
    while [ $# -gt 0 ]; do
        case "$1" in
            --limit)
                case "${2:-}" in
                    '' | *[!0-9a-z]*)
                        say "--limit takes omp's count or duration token, for example 4h or 30"
                        return 64
                        ;;
                esac
                limit="$2"
                shift 2
                ;;
            --pace)
                is_int_in "${2:-}" 0 "$MAX_PACE" || {
                    say "--pace needs whole seconds from 0 to $MAX_PACE"
                    return 64
                }
                pace="$2"
                shift 2
                ;;
            *)
                say "unknown command argument '$1'"
                return 64
                ;;
        esac
    done
    self="${BASH_SOURCE[0]}"
    dir=$(cd "$(dirname "$self")" 2>/dev/null && pwd -P) || dir=""
    if [ -z "$dir" ]; then
        say "cannot resolve this script's own directory"
        return 3
    fi
    script="$dir/loop-stop-signal.sh"
    # The path goes inside double quotes inside single quotes. A character that would break out of
    # either layer is refused rather than escaped: a printed command that does not mean what it
    # says is worse than none.
    case "$script" in
        *"'"* | *'"'* | *'\'* | *'$'* | *'`'*)
            say "this script's path contains a quote, backslash, dollar or backtick; install the plugin under a plain path"
            return 64
            ;;
    esac
    if [ -n "$limit" ]; then limit="$limit "; fi
    printf '%s\n' "/loop ${limit}--until 'bash \"$script\" check --pace $pace' /skill:dispatch-ready-tick"
    return 0
}

sub="${1:-}"
[ $# -gt 0 ] && shift
case "$sub" in
    clear)
        if [ $# -ne 0 ]; then
            usage
            exit 64
        fi
        cmd_clear
        exit $?
        ;;
    record)
        if [ $# -ne 1 ]; then
            usage
            exit 64
        fi
        cmd_record "$1"
        exit $?
        ;;
    check)
        cmd_check "$@"
        exit $?
        ;;
    command)
        cmd_command "$@"
        exit $?
        ;;
    *)
        usage
        exit 64
        ;;
esac
