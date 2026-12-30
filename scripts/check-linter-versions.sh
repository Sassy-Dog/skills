#!/usr/bin/env bash
# check-linter-versions.sh — say when a local linter is not the one CI pins (issue #710).
#
# Usage: bash scripts/check-linter-versions.sh <shellcheck|actionlint> [ci.yml]
#
# WHY. CI installs shellcheck and actionlint at exact versions (ci.yml's two
# install steps); locally, `scripts/install-pinned-linters.sh` bootstraps those
# pinned versions into a local cache that `preflight.sh` prefers on PATH when
# present, falling back to whatever is on PATH when absent. `shellcheck -S warning`
# and actionlint's embedded-shell findings are version-dependent, so a green local
# run on a different pair is not proof of a green build: #708 went through a review
# round because shellcheck 0.11.0 / actionlint 1.7.12 stayed silent on an SC2153
# that the pinned pair reported on every head. The gap was documented in three
# places and visible in none of them at the moment it applied; this prints it then.
#
# THE PIN IS READ, NEVER COPIED. It comes from the `SHELLCHECK_VERSION:` /
# `ACTIONLINT_VERSION:` line in ci.yml, so a pin bump there needs no second edit
# here. ci.yml spells shellcheck `v0.12.0` and actionlint `1.7.7`, and the tools
# print their own forms (`version: 0.12.0`; `1.7.7` as the first line of
# `actionlint -version`), so both sides are reduced to bare dotted digits first.
#
# OUTPUT (stderr, one line; ALWAYS exit 0 — a mismatch is a warning, never a
# failure, and preflight ignores the status):
#   tool not on PATH          nothing; preflight prints its own skip line
#   versions equal            nothing
#   versions differ           WARN  <tool> <local> differs from CI's pinned <pin> ...
#   pin unreadable in ci.yml  NOTE  <tool>: cannot read the pinned version ... not compared
#   local output unparseable  NOTE  <tool>: cannot parse the local version ... not compared
# An unreadable side is said out loud rather than staying silent or claiming a
# match: silence here means "compared and equal" and nothing else.
#
# Written to run on bash 3.2 (no bash 4+ constructs), but nothing runs it there:
# scripts/test-linter-versions.sh is on preflight's BASH32_EXEMPT list, so the 3.2
# pass skips it. Cases and mutants: scripts/test-linter-versions.sh.
set -uo pipefail

tool="${1:-}"
case "$tool" in
    shellcheck) key=SHELLCHECK_VERSION ;;
    actionlint) key=ACTIONLINT_VERSION ;;
    *) echo "usage: check-linter-versions.sh <shellcheck|actionlint> [ci.yml]" >&2; exit 64 ;;
esac
ci_yml="${2:-}"
if [ -z "$ci_yml" ]; then
    root="$(git rev-parse --show-toplevel 2>/dev/null || pwd)"
    ci_yml="$root/.github/workflows/ci.yml"
fi

command -v "$tool" >/dev/null 2>&1 || exit 0

# First dotted-digit run in a string, e.g. `v0.10.0` -> 0.10.0.
digits() { printf '%s\n' "$1" | grep -oE '[0-9]+(\.[0-9]+)+' | head -1; }

pin=""
if [ -r "$ci_yml" ]; then
    pin="$(digits "$(grep -E "^[[:space:]]*${key}:" "$ci_yml" | head -1)")"
fi
if [ -z "$pin" ]; then
    echo "NOTE  $tool: cannot read the pinned version ($key) from $ci_yml; local version not compared with CI" >&2
    exit 0
fi

raw=""
case "$tool" in
    shellcheck) raw="$(shellcheck --version 2>/dev/null | grep -i '^version:' | head -1)" ;;
    actionlint) raw="$(actionlint -version 2>/dev/null | head -1)" ;;
esac
local_v="$(digits "$raw")"
if [ -z "$local_v" ]; then
    echo "NOTE  $tool: cannot parse the local version from its --version output; not compared with CI's pinned $pin" >&2
    exit 0
fi

if [ "$local_v" != "$pin" ]; then
    echo "WARN  $tool $local_v differs from CI's pinned $pin ($ci_yml): findings can differ, so a local pass is not proof of a green build" >&2
fi
exit 0
