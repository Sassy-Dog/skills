#!/usr/bin/env bash
# agy-secret-guard.sh — Antigravity PreToolUse(run_command) entry point. Reads
# Antigravity's camelCase JSON event on stdin, delegates classification to
# agy-secret-guard.py (which imports bash-secret-guard.py's analyze()), and emits
# Antigravity's protojson verdict on stdout:
#   exit 0 + {"decision":"allow"} or {"decision":"deny","reason":"..."}
#   exit 1 + {} and stderr notice when the guard cannot classify (fail open, loudly)
#
# Must stay bash 3.2 portable (docs/HARNESS-PORTABILITY.md, "Shell portability").
set -u

fail_open() {
    echo "bash-secret-guard: $1; command NOT checked (fail open)" >&2
    printf '{}\n'
    exit 1
}

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)" || fail_open "cannot resolve its own directory"
if ! command -v python3 >/dev/null 2>&1; then
    fail_open "python3 not found on PATH"
fi
py="$here/agy-secret-guard.py"
core="$here/bash-secret-guard.py"
if [ ! -f "$py" ] || [ ! -r "$py" ]; then
    fail_open "classifier agy-secret-guard.py is missing or unreadable"
fi
if [ ! -f "$core" ] || [ ! -r "$core" ]; then
    fail_open "classifier bash-secret-guard.py is missing or unreadable"
fi
{ exec 3<&0; } 2>/dev/null || fail_open "stdin is closed"
exec 3<&-

out="$(python3 -I -X utf8 "$py")"
rc=$?
if [ "$rc" -eq 0 ]; then
    case "$out" in
        "{"*"}")
            printf '%s\n' "$out"
            exit 0 ;;
    esac
fi
if [ "$rc" -eq 1 ] && [ "$out" = "{}" ]; then
    printf '{}\n'
    exit 1
fi
fail_open "classifier crashed (exit $rc)"
