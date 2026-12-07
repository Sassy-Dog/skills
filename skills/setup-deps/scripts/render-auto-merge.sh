#!/usr/bin/env bash
# render-auto-merge.sh — render .github/workflows/dependabot-auto-merge.yml from
# its template (issue #719).
#
# Why a script: the render used to be three hand steps (pick one merge-strategy
# arm and delete the other, strip the template header, keep everything else), and
# the all-checks gate's deadline was a literal 45 minutes (2700 s, job timeout 60)
# that no render could change, while deps-cadence's has been a per-repo setting
# since #706. Both gates wait on the same PR CI, so this one takes the same
# setting and the same range.
#
# What it does, and nothing else:
#   arm        --merge-gate merge-queue keeps the MERGE_QUEUE block and drops
#              DIRECT_MERGE; --merge-gate direct does the opposite. Whether the
#              repo gets this workflow at all (visibility, a merge gate, a
#              required check) is SKILL.md's decision, made before this runs.
#   header     everything above the template's `---` line is deleted; the
#              `generated-by:` line below it stays.
#   deadline   {{GATE_MINUTES}} is the deadline in minutes and {{GATE_JOB_MINUTES}}
#              (the job's timeout-minutes) is that plus 15. The rendered file
#              carries the value on one line, `GATE_MINUTES: "N"` in the gate
#              step's env, which a re-render reads back.
#   tokens     a `{{TOKEN}}` left after the substitutions refuses the render.
#
# Deadline precedence, highest first (the summary's `gate_minutes_source` names
# the one used):
#   flag      --gate-minutes N
#   cadence   --cadence-impl FILE, the committed deps-cadence-impl.yml, when it
#             has a `GATE_MINUTES:` line: one value per repo, because both gates
#             wait on the same PR CI
#   carried   --compare-to FILE, the committed dependabot-auto-merge.yml, when it
#             has a `GATE_MINUTES:` line: with no flag and no cadence value, a
#             re-sync keeps the committed deadline instead of resetting it to
#             45. A cadence value outranks it: on a flagless re-sync that passes
#             a cadence impl carrying one, a raise made only on this workflow
#             returns to the cadence value (SKILL.md, "The gate deadline")
#   default   45
# The range (5 to 300) is gate_minutes_ok in lib-ecosystems.sh, the same function
# render-cadence.sh calls. It applies to every source that is USED: a committed
# file whose value does not validate is bad input, never a silent reset to 45.
# Precedence is applied lazily, as render-cadence.sh does: a source is read only
# when no higher one supplied the value, so a valid flag never reads either file
# and a valid cadence impl never reads --compare-to. A malformed file that would
# NOT be the source is therefore not refused; one that would be, is. A named file
# that is not a readable regular file (a typo, a directory) is bad input when it
# is read. A repeated --gate-minutes is bad input too.
#
# Usage:
#   render-auto-merge.sh --merge-gate merge-queue|direct --out-dir DIR
#                        [--gate-minutes N] [--cadence-impl FILE] [--compare-to FILE]
#   (--template FILE is a test hook, for mutations; nothing in SKILL.md uses it)
# Writes DIR/dependabot-auto-merge.yml only when every check passes, and prints a
# JSON summary (`merge_arm`, `gate_minutes`, `gate_minutes_source`, `file`) on
# stdout. Reasons go to stderr.
# Exit: 0 rendered · 1 bad input, malformed template or tool failure.
#
# Runs on bash 3.2 (it ships to users' Macs): test-deps-cadence-render.sh, which is
# in preflight's BASH32_SET, executes it.
set -uo pipefail
export LC_ALL=C

command -v jq >/dev/null 2>&1 || { echo "render-auto-merge: jq not on PATH" >&2; exit 1; }

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=./lib-ecosystems.sh
. "$SCRIPT_DIR/lib-ecosystems.sh"
TEMPLATE="$SCRIPT_DIR/../references/templates/dependabot-auto-merge.template.yml"

MERGE_GATE=""
OUT_DIR=""
CADENCE_IMPL=""
COMPARE_TO=""
GATE_MINUTES_ARG=""
GATE_N=0

die() { echo "render-auto-merge: $1" >&2; exit "${2:-1}"; }

while [ "$#" -gt 0 ]; do
    case "$1" in
        --merge-gate|--out-dir|--gate-minutes|--cadence-impl|--compare-to|--template)
            [ "$#" -ge 2 ] || die "$1 needs a value" ;;
    esac
    case "$1" in
        --merge-gate)    MERGE_GATE="${2:-}"; shift 2 || exit 1 ;;
        --out-dir)       OUT_DIR="${2:-}"; shift 2 || exit 1 ;;
        --gate-minutes)  GATE_MINUTES_ARG="${2:-}"; GATE_N=$((GATE_N + 1)); shift 2 || exit 1 ;;
        --cadence-impl)  CADENCE_IMPL="${2:-}"; shift 2 || exit 1 ;;
        --compare-to)    COMPARE_TO="${2:-}"; shift 2 || exit 1 ;;
        --template)      TEMPLATE="${2:-}"; shift 2 || exit 1 ;;   # test hook (mutations)
        *) die "unknown argument '$1'" ;;
    esac
done

case "$MERGE_GATE" in
    merge-queue) ARM=MERGE_QUEUE; DROP=DIRECT_MERGE ;;
    direct)      ARM=DIRECT_MERGE; DROP=MERGE_QUEUE ;;
    *)           die "--merge-gate '$MERGE_GATE' is not merge-queue or direct (a repo with no merge gate gets no auto-merge workflow)" ;;
esac
[ -n "$OUT_DIR" ] || die "--out-dir is required"
[ -r "$TEMPLATE" ] || die "cannot read the template '$TEMPLATE'"

if [ "$GATE_N" -gt 1 ]; then die "--gate-minutes was given $GATE_N times; give it once"; fi
if [ "$GATE_N" -eq 1 ] && ! gate_minutes_ok "$GATE_MINUTES_ARG"; then
    die "--gate-minutes '$GATE_MINUTES_ARG' is not a whole number of minutes from 5 to 300 (the job's timeout-minutes is that plus 15, and a GitHub-hosted job stops at 360)"
fi

# read_committed <flag-name> <file> — the committed value, validated. Sets
# COMMITTED_FOUND=1 and COMMITTED_VALUE, or COMMITTED_FOUND=0 when the file is
# not named or carries no GATE_MINUTES line. A named path that is not a readable
# regular file is bad input: a typo, or a directory (grep on one fails and would
# read as "no setting"), must not reset the deadline to 45.
read_committed() {
    COMMITTED_FOUND=0; COMMITTED_VALUE=""
    [ -n "$2" ] || return 0
    { [ -f "$2" ] && [ -r "$2" ]; } || die "$1 '$2' is not a readable file"
    local v
    if v="$(gate_minutes_committed "$2")"; then
        gate_minutes_ok "$v" || die "$1 '$2' carries a GATE_MINUTES line whose value '$v' is not a whole number of minutes from 5 to 300; fix it or pass --gate-minutes"
        COMMITTED_FOUND=1; COMMITTED_VALUE="$v"
    fi
}

GATE_MINUTES=45
GATE_SOURCE=default
if [ "$GATE_N" -eq 1 ]; then GATE_MINUTES="$GATE_MINUTES_ARG"; GATE_SOURCE=flag; fi
if [ "$GATE_SOURCE" = default ]; then
    read_committed "--cadence-impl" "$CADENCE_IMPL"
    if [ "$COMMITTED_FOUND" -eq 1 ]; then GATE_MINUTES="$COMMITTED_VALUE"; GATE_SOURCE=cadence; fi
fi
if [ "$GATE_SOURCE" = default ]; then
    read_committed "--compare-to" "$COMPARE_TO"
    if [ "$COMMITTED_FOUND" -eq 1 ]; then GATE_MINUTES="$COMMITTED_VALUE"; GATE_SOURCE=carried; fi
fi

WORK="$(mktemp -d)" || die "cannot create a scratch directory"
trap 'rm -rf "$WORK"' EXIT

# Bash 5.2 treats `&` in a ${x//p/r} replacement as the match; no value here
# should carry one, and turning it off keeps a future one literal.
shopt -u patsub_replacement 2>/dev/null || true

in_header=1
keep=1
: > "$WORK/out.yml"
while IFS= read -r line || [ -n "$line" ]; do
    if [ "$in_header" -eq 1 ]; then
        [ "$line" = "---" ] || continue
        in_header=0
    fi
    trimmed="${line#"${line%%[![:space:]]*}"}"
    case "$trimmed" in
        "# {{IF:$ARM}}")  keep=1; continue ;;
        "# {{IF:$DROP}}") keep=0; continue ;;
        "# {{IF:"*)       die "the template carries an arm '$trimmed' this script does not know" ;;
        "# {{ENDIF}}")    keep=1; continue ;;
    esac
    [ "$keep" -eq 1 ] || continue
    line="${line//\{\{GATE_MINUTES\}\}/$GATE_MINUTES}"
    line="${line//\{\{GATE_JOB_MINUTES\}\}/$((GATE_MINUTES + 15))}"
    printf '%s\n' "$line" >> "$WORK/out.yml"
done < "$TEMPLATE"

[ -s "$WORK/out.yml" ] || die "the render is empty (no '---' document start in the template?)"
if grep -qE '\{\{[A-Za-z_]+(:[A-Za-z_]+)?\}\}' "$WORK/out.yml"; then
    leftover="$(grep -nE '\{\{[A-Za-z_]+(:[A-Za-z_]+)?\}\}' "$WORK/out.yml" | head -3 | tr '\n' ' ')"
    die "unsubstituted token(s) survived the render: $leftover"
fi
[ "$(grep -cE '^[[:space:]]*GATE_MINUTES: "[0-9]+"$' "$WORK/out.yml")" -eq 1 ] \
    || die "the render does not carry exactly one 'GATE_MINUTES: \"N\"' line a re-render can read back"

mkdir -p "$OUT_DIR" || die "cannot create '$OUT_DIR'"
cp "$WORK/out.yml" "$OUT_DIR/dependabot-auto-merge.yml" || die "cannot write '$OUT_DIR/dependabot-auto-merge.yml'"

jq -nc --arg arm "$ARM" --arg gm "$GATE_MINUTES" --arg gms "$GATE_SOURCE" --arg f "dependabot-auto-merge.yml" \
    '{merge_arm: $arm, gate_minutes: ($gm | tonumber), gate_minutes_source: $gms, file: $f}'
