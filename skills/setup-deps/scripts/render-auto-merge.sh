#!/usr/bin/env bash
# render-auto-merge.sh — render .github/workflows/dependabot-auto-merge.yml from
# its template (issues #719, #790).
#
# Modes:
#   polling       default; renders dependabot-auto-merge.template.yml with the
#                 all-checks polling gate and GATE_MINUTES deadline (5..300,
#                 default 45; job timeout-minutes = GATE_MINUTES + 15).
#   workflow_run  opt-in via --on-workflow-run <name> (repeatable); renders
#                 dependabot-auto-merge-event.template.yml with
#                 on.workflow_run.workflows and a fixed timeout-minutes: 10.
#                 Preferred for repos with slow PR CI so hosted runners are not
#                 held idle while CI runs.
#
# What it does, and nothing else:
#   arm        --merge-gate merge-queue keeps the MERGE_QUEUE block and drops
#              DIRECT_MERGE; --merge-gate direct does the opposite. Whether the
#              repo gets this workflow at all (visibility, a merge gate, a
#              required check) is SKILL.md's decision, made before this runs.
#   header     everything above the template's `---` line is deleted; the
#              `generated-by:` line below it stays.
#   deadline   (polling mode) {{GATE_MINUTES}} is the deadline in minutes and
#              {{GATE_JOB_MINUTES}} (the job's timeout-minutes) is that plus 15.
#              The rendered file carries `GATE_MINUTES: "N"` in the gate step's
#              env, which a re-render reads back.
#   triggers   (workflow_run mode) {{TRIGGER_WORKFLOWS}} is substituted with the
#              single-quoted, comma-separated workflow names.
#   tokens     a `{{TOKEN}}` left after the substitutions refuses the render.
#
# Mode & deadline precedence:
#   - --on-workflow-run selects workflow_run mode. It cannot be combined with
#     --polling or --gate-minutes (both exit 1). --cadence-impl is ignored in
#     workflow_run mode.
#   - --polling explicitly switches back to polling mode when re-rendering a
#     committed workflow_run file via --compare-to.
#   - On a flagless re-render with --compare-to: if the committed file has
#     on.workflow_run.workflows, those workflows are carried forward and
#     workflow_run mode is used (ignoring --cadence-impl, and refusing an
#     explicit --gate-minutes without --polling). Otherwise polling mode is
#     used with deadline precedence:
#       1. --gate-minutes N
#       2. --cadence-impl FILE (`GATE_MINUTES:` line)
#       3. --compare-to FILE (`GATE_MINUTES:` line)
#       4. 45
#
# Usage:
#   render-auto-merge.sh --merge-gate merge-queue|direct --out-dir DIR
#                        [--on-workflow-run NAME ...] [--polling]
#                        [--gate-minutes N] [--cadence-impl FILE] [--compare-to FILE]
#   (--template FILE is a test hook, for mutations; nothing in SKILL.md uses it)
# Writes DIR/dependabot-auto-merge.yml only when every check passes, and prints a
# JSON summary (`mode`, `merge_arm`, `gate_minutes`, `gate_minutes_source`,
# `trigger_workflows`, `file`) on stdout. Reasons go to stderr.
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
POLLING_TEMPLATE="$SCRIPT_DIR/../references/templates/dependabot-auto-merge.template.yml"
EVENT_TEMPLATE="$SCRIPT_DIR/../references/templates/dependabot-auto-merge-event.template.yml"
TEMPLATE_OVERRIDE=""

MERGE_GATE=""
OUT_DIR=""
CADENCE_IMPL=""
COMPARE_TO=""
GATE_MINUTES_ARG=""
GATE_N=0
POLLING_FLAG=0
WORKFLOW_RUN_FLAG=0
WORKFLOW_LINES=""

die() { echo "render-auto-merge: $1" >&2; exit "${2:-1}"; }

validate_workflow_name() {
    local src="$1" wf="$2"
    [ -n "$wf" ] || die "$src workflow name must not be empty"
    case "$wf" in
        *[![:space:]]*) ;;
        *) die "$src workflow name '$wf' must not be whitespace-only" ;;
    esac
    if [ "$(printf '%s' "$wf" | LC_ALL=C tr -cd '[:cntrl:]' | wc -c | tr -d ' ')" -ne 0 ]; then
        die "$src workflow name contains a newline or control character"
    fi
    case "$wf" in
        *"'"*|*'"'*) die "$src workflow name '$wf' must not contain quotes" ;;
        *"{{"*|*"}}"*) die "$src workflow name '$wf' must not contain '{{' or '}}'" ;;
        *"\\"*) die "$src workflow name '$wf' must not contain a backslash" ;;
    esac
    if [ -n "$WORKFLOW_LINES" ] && grep -qxF -- "$wf" <<<"$WORKFLOW_LINES"; then
        die "$src workflow name '$wf' was given twice; each workflow name must be unique"
    fi
}

add_workflow_name() {
    validate_workflow_name "$1" "$2"
    if [ -z "$WORKFLOW_LINES" ]; then
        WORKFLOW_LINES="$2"
    else
        WORKFLOW_LINES="$WORKFLOW_LINES"$'\n'"$2"
    fi
}

while [ "$#" -gt 0 ]; do
    case "$1" in
        --merge-gate|--out-dir|--gate-minutes|--cadence-impl|--compare-to|--template|--on-workflow-run)
            [ "$#" -ge 2 ] || die "$1 needs a value" ;;
    esac
    case "$1" in
        --merge-gate)       MERGE_GATE="${2:-}"; shift 2 || exit 1 ;;
        --out-dir)          OUT_DIR="${2:-}"; shift 2 || exit 1 ;;
        --on-workflow-run)  WORKFLOW_RUN_FLAG=1; add_workflow_name "--on-workflow-run" "${2:-}"; shift 2 || exit 1 ;;
        --polling)          POLLING_FLAG=1; shift ;;
        --gate-minutes)     GATE_MINUTES_ARG="${2:-}"; GATE_N=$((GATE_N + 1)); shift 2 || exit 1 ;;
        --cadence-impl)     CADENCE_IMPL="${2:-}"; shift 2 || exit 1 ;;
        --compare-to)       COMPARE_TO="${2:-}"; shift 2 || exit 1 ;;
        --template)         TEMPLATE_OVERRIDE="${2:-}"; shift 2 || exit 1 ;;   # test hook (mutations)
        *) die "unknown argument '$1'" ;;
    esac
done

case "$MERGE_GATE" in
    merge-queue) ARM=MERGE_QUEUE; DROP=DIRECT_MERGE ;;
    direct)      ARM=DIRECT_MERGE; DROP=MERGE_QUEUE ;;
    *)           die "--merge-gate '$MERGE_GATE' is not merge-queue or direct (a repo with no merge gate gets no auto-merge workflow)" ;;
esac
[ -n "$OUT_DIR" ] || die "--out-dir is required"

if [ "$WORKFLOW_RUN_FLAG" -eq 1 ] && [ "$POLLING_FLAG" -eq 1 ]; then
    die "--on-workflow-run cannot be combined with --polling"
fi
if [ "$WORKFLOW_RUN_FLAG" -eq 1 ] && [ "$GATE_N" -gt 0 ]; then
    die "--gate-minutes cannot be combined with --on-workflow-run (event-driven mode has no polling gate deadline)"
fi
if [ "$GATE_N" -gt 1 ]; then die "--gate-minutes was given $GATE_N times; give it once"; fi
if [ "$GATE_N" -eq 1 ] && ! gate_minutes_ok "$GATE_MINUTES_ARG"; then
    die "--gate-minutes '$GATE_MINUTES_ARG' is not a whole number of minutes from 5 to 300 (the job's timeout-minutes is that plus 15, and a GitHub-hosted job stops at 360)"
fi

# read_committed_workflows <flag-name> <file> — checks whether <file> declares
# on.workflow_run.workflows. Returns 0 and sets WORKFLOW_LINES when found,
# returns 10 when <file> has no on.workflow_run section (polling workflow), or
# exits 1 when on.workflow_run is malformed.
read_committed_workflows() {
    local flag="$1" file="$2" parsed rc
    command -v python3 >/dev/null 2>&1 || die "python3 not on PATH (required to inspect $flag '$file')"
    parsed="$(python3 -c '
import re, sys

path = sys.argv[1]
try:
    with open(path, "r", encoding="utf-8", errors="surrogateescape") as fh:
        raw_lines = fh.read().splitlines()
except OSError as exc:
    print("cannot read %s: %s" % (path, exc), file=sys.stderr)
    sys.exit(1)

def strip_comment(s):
    q = None
    i = 0
    while i < len(s):
        ch = s[i]
        if q is None:
            if ch == "\x27" or ch == "\"":
                q = ch
            elif ch == "#" and (i == 0 or s[i - 1].isspace()):
                return s[:i].rstrip()
        elif q == "\x27":
            if ch == "\x27":
                if i + 1 < len(s) and s[i + 1] == "\x27":
                    i += 1
                else:
                    q = None
        elif q == "\"":
            if ch == "\\":
                i += 1
            elif ch == "\"":
                q = None
        i += 1
    return s.rstrip()

def unquote_scalar(s):
    s = s.strip()
    if not s:
        return ""
    if s[0] == "\x27":
        if len(s) < 2 or s[-1] != "\x27":
            raise ValueError("unterminated single-quoted workflow name")
        return s[1:-1].replace("\x27\x27", "\x27")
    if s[0] == "\"":
        if len(s) < 2 or s[-1] != "\"":
            raise ValueError("unterminated double-quoted workflow name")
        inner = s[1:-1]
        out = []
        i = 0
        while i < len(inner):
            ch = inner[i]
            if ch == "\\":
                i += 1
                if i >= len(inner):
                    raise ValueError("dangling escape in double-quoted workflow name")
                esc = inner[i]
                escapes = {"n": "\n", "r": "\r", "t": "\t", "\\": "\\", "\"": "\""}
                out.append(escapes.get(esc, esc))
            else:
                out.append(ch)
            i += 1
        return "".join(out)
    return s

def parse_flow_list(text):
    t = text.strip()
    if not (t.startswith("[") and t.endswith("]")):
        raise ValueError("expected [...] flow list for workflows")
    body = t[1:-1].strip()
    if not body:
        return []
    items = []
    cur = []
    q = None
    i = 0
    while i < len(body):
        ch = body[i]
        if q is None:
            if ch == "\x27" or ch == "\"":
                q = ch
                cur.append(ch)
            elif ch == ",":
                items.append(unquote_scalar("".join(cur)))
                cur = []
            else:
                cur.append(ch)
        elif q == "\x27":
            cur.append(ch)
            if ch == "\x27":
                if i + 1 < len(body) and body[i + 1] == "\x27":
                    i += 1
                    cur.append(body[i])
                else:
                    q = None
        elif q == "\"":
            cur.append(ch)
            if ch == "\\":
                i += 1
                if i < len(body):
                    cur.append(body[i])
            elif ch == "\"":
                q = None
        i += 1
    if q is not None:
        raise ValueError("unterminated quote in workflows list")
    items.append(unquote_scalar("".join(cur)))
    return items

def parse_key_val(clean):
    m = re.match(r"^([ ]*)(.*)$", clean)
    ind = len(m.group(1))
    rest = m.group(2)
    if rest.startswith("- "):
        return ind, None, None
    km = re.match(r"^(\x27[^\x27]+\x27|\"[^\"]+\"|[A-Za-z0-9_.-]+)[ ]*:(?:[ ]+(.*)|[ ]*)$", rest)
    if not km:
        return ind, None, None
    k = km.group(1)
    if (k.startswith("\"") and k.endswith("\"")) or (k.startswith("\x27") and k.endswith("\x27")):
        k = k[1:-1]
    v = (km.group(2) or "").strip()
    return ind, k, v

in_on = False
on_ind = -1
in_wr = False
wr_ind = -1
found_wr = False
found_workflows = False
workflows = []

i = 0
n = len(raw_lines)
while i < n:
    raw = raw_lines[i]
    clean = strip_comment(raw)
    if not clean.strip() or clean.strip() in ("---", "..."):
        i += 1
        continue
    ind, key, val = parse_key_val(clean)
    if in_wr and ind <= wr_ind:
        in_wr = False
    if in_on and ind <= on_ind:
        in_on = False
    if not in_on:
        if ind == 0 and key == "on":
            if val != "":
                # Inline `on: push` or `on: [push]` is not workflow_run
                sys.exit(10)
            in_on = True
            on_ind = 0
        i += 1
        continue
    if not in_wr:
        if key == "workflow_run":
            found_wr = True
            if val != "":
                print("workflow_run must be a mapping", file=sys.stderr)
                sys.exit(1)
            in_wr = True
            wr_ind = ind
        i += 1
        continue
    if key == "workflows":
        found_workflows = True
        try:
            if val.startswith("["):
                acc = val
                while not acc.rstrip().endswith("]") and i + 1 < n:
                    i += 1
                    acc += " " + strip_comment(raw_lines[i]).strip()
                workflows = parse_flow_list(acc)
            elif val == "":
                wf_ind = ind
                j = i + 1
                while j < n:
                    c2 = strip_comment(raw_lines[j])
                    if not c2.strip():
                        j += 1
                        continue
                    m2 = re.match(r"^([ ]*)-(?:[ ]+(.*)|[ ]*)$", c2)
                    ind2 = len(re.match(r"^([ ]*)", c2).group(1))
                    if m2 and ind2 >= wf_ind:
                        workflows.append(unquote_scalar(m2.group(2) or ""))
                        j += 1
                        continue
                    if ind2 <= wf_ind:
                        break
                    raise ValueError("unexpected line in workflows block sequence")
                i = j - 1
            else:
                raise ValueError("workflows must be a list")
        except ValueError as exc:
            print("%s" % exc, file=sys.stderr)
            sys.exit(1)
        break
    i += 1

if not found_wr:
    sys.exit(10)
if not found_workflows or not workflows:
    print("workflow_run has no non-empty workflows list", file=sys.stderr)
    sys.exit(1)

seen = set()
for wf in workflows:
    if not wf or not wf.strip():
        print("workflow name must not be empty", file=sys.stderr)
        sys.exit(1)
    if any(ord(ch) < 32 or ord(ch) == 127 for ch in wf):
        print("workflow name contains control character", file=sys.stderr)
        sys.exit(1)
    if "\x27" in wf or "\"" in wf or "{{" in wf or "}}" in wf or "\\" in wf:
        print("workflow name %r contains disallowed characters" % wf, file=sys.stderr)
        sys.exit(1)
    if wf in seen:
        print("duplicate workflow name %r" % wf, file=sys.stderr)
        sys.exit(1)
    seen.add(wf)
    print(wf)
' "$file" 2>"$WORK_PARSE_ERR")"
    rc=$?
    if [ "$rc" -eq 10 ]; then
        return 10
    elif [ "$rc" -ne 0 ]; then
        die "$flag '$file' carries invalid workflow_run.workflows: $(cat "$WORK_PARSE_ERR")"
    fi
    while IFS= read -r wf; do
        [ -n "$wf" ] || continue
        add_workflow_name "$flag" "$wf"
    done <<<"$parsed"
    return 0
}

# read_committed <flag-name> <file> — the committed GATE_MINUTES value, validated.
# Sets COMMITTED_FOUND=1 and COMMITTED_VALUE, or COMMITTED_FOUND=0 when the file
# is not named or carries no GATE_MINUTES line. A named path that is not a
# readable regular file is bad input: a typo, or a directory (grep on one fails
# and would read as "no setting"), must not reset the deadline to 45.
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

WORK="$(mktemp -d)" || die "cannot create a scratch directory"
trap 'rm -rf "$WORK"' EXIT
WORK_PARSE_ERR="$WORK/parse.err"

MODE="polling"
if [ "$WORKFLOW_RUN_FLAG" -eq 1 ]; then
    MODE="workflow_run"
elif [ "$POLLING_FLAG" -eq 1 ]; then
    MODE="polling"
elif [ -n "$COMPARE_TO" ] && [ -f "$COMPARE_TO" ] && [ -r "$COMPARE_TO" ]; then
    if read_committed_workflows "--compare-to" "$COMPARE_TO"; then
        MODE="workflow_run"
        if [ "$GATE_N" -gt 0 ]; then
            die "--gate-minutes cannot be combined with an event-driven --compare-to (pass --polling to switch back to polling)"
        fi
    fi
fi

GATE_MINUTES=45
GATE_SOURCE=default
if [ "$MODE" = polling ]; then
    if [ "$GATE_N" -eq 1 ]; then GATE_MINUTES="$GATE_MINUTES_ARG"; GATE_SOURCE=flag; fi
    if [ "$GATE_SOURCE" = default ]; then
        read_committed "--cadence-impl" "$CADENCE_IMPL"
        if [ "$COMMITTED_FOUND" -eq 1 ]; then GATE_MINUTES="$COMMITTED_VALUE"; GATE_SOURCE=cadence; fi
    fi
    if [ "$GATE_SOURCE" = default ]; then
        read_committed "--compare-to" "$COMPARE_TO"
        if [ "$COMMITTED_FOUND" -eq 1 ]; then GATE_MINUTES="$COMMITTED_VALUE"; GATE_SOURCE=carried; fi
    fi
fi

if [ -n "$TEMPLATE_OVERRIDE" ]; then
    TEMPLATE="$TEMPLATE_OVERRIDE"
elif [ "$MODE" = workflow_run ]; then
    TEMPLATE="$EVENT_TEMPLATE"
else
    TEMPLATE="$POLLING_TEMPLATE"
fi
[ -r "$TEMPLATE" ] || die "cannot read the template '$TEMPLATE'"

TRIGGER_WORKFLOWS=""
if [ "$MODE" = workflow_run ]; then
    while IFS= read -r wf; do
        [ -n "$wf" ] || continue
        TRIGGER_WORKFLOWS="${TRIGGER_WORKFLOWS:+$TRIGGER_WORKFLOWS, }'$wf'"
    done <<<"$WORKFLOW_LINES"
    [ -n "$TRIGGER_WORKFLOWS" ] || die "workflow_run mode requires at least one workflow name"
fi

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
    if [ "$MODE" = workflow_run ]; then
        line="${line//\{\{TRIGGER_WORKFLOWS\}\}/$TRIGGER_WORKFLOWS}"
    else
        line="${line//\{\{GATE_MINUTES\}\}/$GATE_MINUTES}"
        line="${line//\{\{GATE_JOB_MINUTES\}\}/$((GATE_MINUTES + 15))}"
    fi
    printf '%s\n' "$line" >> "$WORK/out.yml"
done < "$TEMPLATE"

[ -s "$WORK/out.yml" ] || die "the render is empty (no '---' document start in the template?)"
if grep -qE '\{\{[A-Za-z_]+(:[A-Za-z_]+)?\}\}' "$WORK/out.yml"; then
    leftover="$(grep -nE '\{\{[A-Za-z_]+(:[A-Za-z_]+)?\}\}' "$WORK/out.yml" | head -3 | tr '\n' ' ')"
    die "unsubstituted token(s) survived the render: $leftover"
fi
if [ "$MODE" = workflow_run ]; then
    grep -qE '^[[:space:]]*workflow_run:[[:space:]]*$' "$WORK/out.yml" \
        || die "the event-driven render does not carry a workflow_run trigger"
    grep -qE '^[[:space:]]*workflows:[[:space:]]*\[' "$WORK/out.yml" \
        || die "the event-driven render does not carry a workflow_run.workflows list"
else
    [ "$(grep -cE '^[[:space:]]*GATE_MINUTES: "[0-9]+"$' "$WORK/out.yml")" -eq 1 ] \
        || die "the render does not carry exactly one 'GATE_MINUTES: \"N\"' line a re-render can read back"
fi

mkdir -p "$OUT_DIR" || die "cannot create '$OUT_DIR'"
cp "$WORK/out.yml" "$OUT_DIR/dependabot-auto-merge.yml" || die "cannot write '$OUT_DIR/dependabot-auto-merge.yml'"

if [ "$MODE" = workflow_run ]; then
    wf_json="$(printf '%s\n' "$WORKFLOW_LINES" | jq -R -s -c 'split("\n") | map(select(length > 0))')"
    jq -nc --arg mode "$MODE" --arg arm "$ARM" --argjson wfs "$wf_json" --arg f "dependabot-auto-merge.yml" \
        '{mode: $mode, merge_arm: $arm, gate_minutes: null, gate_minutes_source: null, trigger_workflows: $wfs, file: $f}'
else
    jq -nc --arg mode "$MODE" --arg arm "$ARM" --arg gm "$GATE_MINUTES" --arg gms "$GATE_SOURCE" --arg f "dependabot-auto-merge.yml" \
        '{mode: $mode, merge_arm: $arm, gate_minutes: ($gm | tonumber), gate_minutes_source: $gms, trigger_workflows: [], file: $f}'
fi
