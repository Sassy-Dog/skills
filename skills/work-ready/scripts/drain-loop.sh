#!/usr/bin/env bash
# drain-loop.sh — Tier 3 external CLI loop runner for work-ready (issue #775).
#
# Drives one fresh `dispatch-ready-tick` (`context: looped`) session per iteration against a git
# repository until `skills/dispatch-ready-tick/scripts/loop-stop-signal.sh` confirms one of the four
# terminal states (COMPLETE, DEFERRED, STALLED, DEGRADED).
#
# Supported harnesses (`--harness`):
#   codex, pi, openclaw, hermes (primary Tier 3 targets), plus claude, omp, agy (optional
#   fresh-context unattended drains that avoid single-session context growth).
#
# Exit codes:
#   0   terminal state confirmed by loop-stop-signal.sh check (or --dry-run succeeded)
#   2   --max-iterations reached without a confirmed terminal state
#   3   fail-closed stop: missing/unresolvable repo, git, signal script, or runner CLI; clear
#       failure; non-zero runner exit; or damaged/unreadable stop signal (check exit >= 2)
#   64  usage error (missing/unknown --harness, bad integer range, unknown flag)
#
# Shipped script: runs on macOS bash 3.2 (no mapfile, no associative arrays, no empty-array
# expansions under `set -u`). Covered by `scripts/test-drain-loop.sh`.
set -u
export LC_ALL=C

DEFAULT_PACE=60
MAX_PACE=3600
MAX_ITERATIONS_CAP=10000
MAX_MAX_AGE=86400

say() { printf '%s\n' "drain-loop: $*"; }

usage() {
    cat <<'USAGE'
usage: drain-loop.sh --harness <codex|pi|openclaw|hermes|claude|omp|agy>
                     [--repo PATH] [--pace SECS] [--max-iterations N]
                     [--max-age SECS] [--model SELECTOR] [--prompt TEXT] [--dry-run]
USAGE
}

is_int_in() { # value min max
    case "$1" in
        '' | *[!0-9]*) return 1 ;;
    esac
    [ "${#1}" -le 6 ] || return 1
    [ "$1" -ge "$2" ] && [ "$1" -le "$3" ]
}

runner_for_harness() {
    case "$1" in
        codex | pi | openclaw | hermes | claude | omp | agy)
            printf '%s\n' "$1"
            return 0
            ;;
        *)
            return 1
            ;;
    esac
}

harness=""
repo="."
pace="$DEFAULT_PACE"
max_iterations=0
max_age=""
model=""
custom_prompt=""
dry_run=0

while [ $# -gt 0 ]; do
    case "$1" in
        --harness)
            [ $# -ge 2 ] || { say "--harness requires a value"; exit 64; }
            harness="$2"
            shift 2
            ;;
        --repo)
            [ $# -ge 2 ] || { say "--repo requires a path"; exit 64; }
            repo="$2"
            shift 2
            ;;
        --pace)
            is_int_in "${2:-}" 0 "$MAX_PACE" || {
                say "--pace needs whole seconds from 0 to $MAX_PACE"
                exit 64
            }
            pace="$2"
            shift 2
            ;;
        --max-iterations)
            is_int_in "${2:-}" 1 "$MAX_ITERATIONS_CAP" || {
                say "--max-iterations needs a whole number from 1 to $MAX_ITERATIONS_CAP"
                exit 64
            }
            max_iterations="$2"
            shift 2
            ;;
        --max-age)
            is_int_in "${2:-}" 1 "$MAX_MAX_AGE" || {
                say "--max-age needs whole seconds from 1 to $MAX_MAX_AGE"
                exit 64
            }
            max_age="$2"
            shift 2
            ;;
        --model)
            [ $# -ge 2 ] && [ -n "$2" ] || { say "--model requires a non-empty selector"; exit 64; }
            model="$2"
            shift 2
            ;;
        --prompt)
            [ $# -ge 2 ] && [ -n "$2" ] || { say "--prompt requires non-empty text"; exit 64; }
            custom_prompt="$2"
            shift 2
            ;;
        --dry-run)
            dry_run=1
            shift
            ;;
        -h | --help)
            usage
            exit 0
            ;;
        *)
            say "unknown argument '$1'"
            usage >&2
            exit 64
            ;;
    esac
done

if [ -z "$harness" ]; then
    say "--harness is required"
    usage >&2
    exit 64
fi

runner_bin=$(runner_for_harness "$harness") || {
    say "unsupported harness '$harness' (expected codex, pi, openclaw, hermes, claude, omp, or agy)"
    exit 64
}

self="${BASH_SOURCE[0]}"
dir=$(cd "$(dirname "$self")" 2>/dev/null && pwd -P) || dir=""
if [ -z "$dir" ]; then
    say "cannot resolve this script's own directory"
    exit 3
fi

signal_script=$(cd "$dir/../../dispatch-ready-tick/scripts" 2>/dev/null && pwd -P) || signal_script=""
if [ -z "$signal_script" ] || [ ! -f "$signal_script/loop-stop-signal.sh" ]; then
    say "cannot locate loop-stop-signal.sh relative to $dir"
    exit 3
fi
signal_script="$signal_script/loop-stop-signal.sh"

command -v git >/dev/null 2>&1 || {
    say "git is required but not on PATH"
    exit 3
}

if [ ! -d "$repo" ]; then
    say "repo directory does not exist: $repo"
    exit 3
fi

top=$(cd "$repo" && git rev-parse --show-toplevel 2>/dev/null) || top=""
if [ -z "$top" ]; then
    say "not inside a git checkout: $repo"
    exit 3
fi

if [ -n "$custom_prompt" ]; then
    tick_prompt="$custom_prompt"
else
    tick_prompt="Execute one tick of the sassy-dog:dispatch-ready-tick skill (skills/dispatch-ready-tick/SKILL.md) with context: looped in repository $top. Follow every rule including Tick start (loop-stop-signal.sh clear) and §7 (loop-stop-signal.sh record STATE on a confirmed terminal state)."
fi

describe_command() {
    case "$harness" in
        claude)
            if [ -n "$model" ]; then
                printf 'claude -p --model %s <prompt>' "$model"
            else
                printf 'claude -p <prompt>'
            fi
            ;;
        omp)
            if [ -n "$model" ]; then
                printf 'omp -p --no-session --model %s <prompt>' "$model"
            else
                printf 'omp -p --no-session <prompt>'
            fi
            ;;
        codex)
            if [ -n "$model" ]; then
                printf 'codex exec -m %s <prompt>' "$model"
            else
                printf 'codex exec <prompt>'
            fi
            ;;
        agy)
            if [ -n "$model" ]; then
                printf 'agy --print --mode accept-edits --model %s -p <prompt>' "$model"
            else
                printf 'agy --print --mode accept-edits -p <prompt>'
            fi
            ;;
        pi)
            if [ -n "$model" ]; then
                printf 'pi --print --no-session --model %s @<prompt-file> "Execute the attached tick instructions."' "$model"
            else
                printf 'pi --print --no-session @<prompt-file> "Execute the attached tick instructions."'
            fi
            ;;
        openclaw)
            if [ -n "$model" ]; then
                printf 'openclaw agent exec --cwd %s --model %s --message-file <prompt-file>' "$top" "$model"
            else
                printf 'openclaw agent exec --cwd %s --message-file <prompt-file>' "$top"
            fi
            ;;
        hermes)
            if [ -n "$model" ]; then
                printf 'hermes chat --oneshot -Q --in %s -m %s --query-file <prompt-file>' "$top" "$model"
            else
                printf 'hermes chat --oneshot -Q --in %s --query-file <prompt-file>' "$top"
            fi
            ;;
    esac
}

if [ "$dry_run" -eq 1 ]; then
    say "dry-run harness=$harness repo=$top pace=$pace max_iterations=$max_iterations signal=$signal_script"
    say "command: $(describe_command)"
    exit 0
fi

command -v "$runner_bin" >/dev/null 2>&1 || {
    say "runner '$runner_bin' is not installed or not on PATH"
    exit 3
}

prompt_file=""
cleanup() {
    if [ -n "$prompt_file" ]; then
        rm -f "$prompt_file" 2>/dev/null
    fi
}
trap cleanup EXIT
trap 'cleanup; exit 130' INT
trap 'cleanup; exit 143' TERM

case "$harness" in
    pi | openclaw | hermes)
        prompt_file=$(mktemp "${TMPDIR:-/tmp}/drain-loop-prompt.XXXXXX") || {
            say "cannot create temporary prompt file"
            exit 3
        }
        printf '%s\n' "$tick_prompt" >"$prompt_file" || {
            say "cannot write temporary prompt file"
            exit 3
        }
        ;;
esac

clear_out=$(cd "$top" && bash "$signal_script" clear 2>&1)
clear_rc=$?
if [ "$clear_rc" -ne 0 ]; then
    say "cannot clear prior stop signal before loop start (exit $clear_rc): $clear_out"
    exit 3
fi

run_tick() {
    case "$harness" in
        claude)
            if [ -n "$model" ]; then
                (cd "$top" && "$runner_bin" -p --model "$model" "$tick_prompt")
            else
                (cd "$top" && "$runner_bin" -p "$tick_prompt")
            fi
            ;;
        omp)
            if [ -n "$model" ]; then
                (cd "$top" && "$runner_bin" -p --no-session --model "$model" "$tick_prompt")
            else
                (cd "$top" && "$runner_bin" -p --no-session "$tick_prompt")
            fi
            ;;
        codex)
            if [ -n "$model" ]; then
                (cd "$top" && "$runner_bin" exec -m "$model" "$tick_prompt")
            else
                (cd "$top" && "$runner_bin" exec "$tick_prompt")
            fi
            ;;
        agy)
            if [ -n "$model" ]; then
                (cd "$top" && "$runner_bin" --print --mode accept-edits --model "$model" -p "$tick_prompt")
            else
                (cd "$top" && "$runner_bin" --print --mode accept-edits -p "$tick_prompt")
            fi
            ;;
        pi)
            if [ -n "$model" ]; then
                (cd "$top" && "$runner_bin" --print --no-session --model "$model" "@$prompt_file" "Execute the attached tick instructions.")
            else
                (cd "$top" && "$runner_bin" --print --no-session "@$prompt_file" "Execute the attached tick instructions.")
            fi
            ;;
        openclaw)
            if [ -n "$model" ]; then
                (cd "$top" && "$runner_bin" agent exec --cwd "$top" --model "$model" --message-file "$prompt_file")
            else
                (cd "$top" && "$runner_bin" agent exec --cwd "$top" --message-file "$prompt_file")
            fi
            ;;
        hermes)
            if [ -n "$model" ]; then
                (cd "$top" && "$runner_bin" chat --oneshot -Q --in "$top" -m "$model" --query-file "$prompt_file")
            else
                (cd "$top" && "$runner_bin" chat --oneshot -Q --in "$top" --query-file "$prompt_file")
            fi
            ;;
    esac
}

iter=0
while :; do
    iter=$((iter + 1))
    say "tick $iter starting (harness=$harness, repo=$top)"
    run_tick
    runner_rc=$?
    if [ "$runner_rc" -ne 0 ]; then
        say "tick $iter failed: runner '$runner_bin' exited $runner_rc; stopping fail-closed"
        exit 3
    fi

    if [ -n "$max_age" ]; then
        check_out=$(cd "$top" && bash "$signal_script" check --pace 0 --max-age "$max_age" 2>&1)
    else
        check_out=$(cd "$top" && bash "$signal_script" check --pace 0 2>&1)
    fi
    check_rc=$?

    case "$check_rc" in
        0)
            say "terminal state confirmed after tick $iter ($check_out)"
            exit 0
            ;;
        1)
            if [ "$max_iterations" -gt 0 ] && [ "$iter" -ge "$max_iterations" ]; then
                say "reached max iterations ($max_iterations) without a terminal state"
                exit 2
            fi
            if [ "$pace" -gt 0 ]; then
                sleep "$pace"
            fi
            ;;
        *)
            say "stop signal check failed after tick $iter (exit $check_rc): $check_out"
            exit 3
            ;;
    esac
done
