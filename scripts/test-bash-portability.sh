#!/usr/bin/env bash
# test-bash-portability.sh — shipped scripts must run on bash 3.2 (issue #690).
#
# The rule's one home is docs/HARNESS-PORTABILITY.md ("Shell portability"); this header
# says what THIS gate enforces and what it cannot see, and does not restate the rule.
#
# WHAT IT ENFORCES, in three parts.
#   1. STATIC: a grep over every shipped script for an enumerated list of bash 4+
#      constructs. "Shipped" is every tracked file under hooks/, under any
#      skills/*/scripts/, and the setup-hooks templates (they are generated into
#      consumer repos and run there), that is a .sh file or starts with a bash
#      shebang. It runs everywhere, CI included: it needs no old bash.
#   2. MUTANTS: each enumerated construct is planted in a scratch file and must be
#      flagged by the SAME scan function part 1 runs, and the safe spelling of each
#      must stay quiet. The scan is run over a missing file as well: an unreadable
#      input is an error, never "no hits".
#   3. RUNTIME, for two of the shipped scripts no other gate names (the rest are in the
#      "SHIPPED SCRIPTS NO GATE EXECUTES" list below)
#      (pull-mobile-release-lag.sh, pull-version-drift.sh): each is run against a
#      stubbed `gh` / a fixture tree under the CURRENT bash and, when this machine
#      has one, under a bash older than 4 (scripts/lib-bash32.sh). A mutant that
#      restores the unguarded empty-array expansion must fail under the old bash.
#      With no old bash (CI's ubuntu runner) the old-bash cases print one visible
#      `SKIPPED` line and the current-bash cases still run.
#
# WHAT IT MISSES, named so nobody reads green as more than it is.
#   - RUNTIME TRAPS. 3.2 parses a `$(...)` body only when it runs it, so `case`
#     inside `$(...)` (a pattern's `)` ends the substitution) and an empty array
#     expanded under `set -u` are invisible to a grep and to `bash -n`. They are
#     caught only by running the script under 3.2, which is preflight's 3.2 pass
#     (scripts/preflight.sh, the `32:` entries) over the gates that execute shipped
#     scripts. This gate's part 3 does that for two scripts only.
#   - ANY bash 4+ feature not in the list below: `read -t` with a fractional
#     timeout, `printf '%(fmt)T'`, `${var@op}` spellings outside the five letters
#     listed, `inherit_errexit`, `lastpipe`, `declare -p` differences, and so on.
#   - A negative array subscript on the ASSIGNMENT side (`arr[-1]=x`): only the
#     `${arr[-1]}` read form is matched, because the assignment form is
#     indistinguishable from embedded Python (`xs[-1] = y`).
#   - A construct on a line whose first non-blank is `#` (skipped as a comment, so
#     the scan does not flag prose naming them), and one built by `eval` or a
#     generated string. A construct inside a quoted string or an embedded
#     Python/jq/awk body is flagged if it matches the shell spelling, which is a
#     false positive to fix by rewording, not an allowance: there is none.
#   - Scripts that are not tracked, and shell inside Python or Markdown.
#   - SHIPPED SCRIPTS NO GATE EXECUTES, so only part 1 covers them and a runtime trap in
#     one is invisible: skills/repo-health/scripts/pull-ci-health.sh,
#     skills/repo-health/scripts/pull-dependency-exposure.sh,
#     skills/whats-on-fire/scripts/check-dispatch-recovery.sh,
#     skills/whats-on-fire/scripts/pull-org-github.sh (measured by grepping every gate for each
#     script's name on 2026-11-29; each needs a live `gh` and no case here stubs it) and
#     skills/setup-hooks/references/templates/sassydog-post-edit.template.sh (a dispatcher
#     generated into a consumer repo, which runs that repo's formatters and linters keyed on its
#     stack; no fixture here stands one up, so only part 1 reads it). Closing the gap means a
#     stubbed-`gh` or fixture case per script, as part 3 does for the two it covers.
#
# NO `\b`: git's and BSD's ERE do not support it, and a first sweep of this repo
# silently missed every `mapfile` because of that. Words are bounded with explicit
# classes below. A mutant per construct is what proves each pattern is not dead.
#
# PARALLEL SAFE: one mktemp -d, nothing written in the checkout, no port.
set -uo pipefail

ROOT="$(git rev-parse --show-toplevel)" || exit 1
cd "$ROOT" || exit 1
# shellcheck source=scripts/lib-bash32.sh
. "$ROOT/scripts/lib-bash32.sh"

SCRATCH="$(mktemp -d)" || { echo "FAIL  cannot create a scratch directory" >&2; exit 1; }
trap 'rm -rf "$SCRATCH"' EXIT

pass=0
fail=0
ok() { pass=$((pass + 1)); echo "PASS  $1"; }
bad() { fail=$((fail + 1)); echo "FAIL  $1" >&2; }
check() { # <label> <status 0|1>
    if [ "$2" -eq 0 ]; then ok "$1"; else bad "$1"; fi
}
# check_t <label> <command...>: pass when the command succeeds.
check_t() {
    local label="$1"
    shift
    if "$@"; then ok "$label"; else bad "$label"; fi
}
in_list() { grep -qxF "$1" < <(printf '%s\n' "${SHIPPED[@]}"); }
is_quiet() { [ -z "$(scan "$1" 2>&1)" ]; }
scan_rc_is_2() { scan "$1" >/dev/null 2>&1; [ "$?" -eq 2 ]; }

# --- the enumerated bash 4+ constructs: label @@ ERE ------------------------------
CONSTRUCTS=$(cat <<'EOF'
mapfile/readarray/coproc @@ (^|[^A-Za-z0-9_.-])(mapfile|readarray|coproc)([^A-Za-z0-9_-]|$)
declare/local/typeset -A -n -g @@ (declare|local|typeset)([[:space:]]+-[a-zA-Z]+)*[[:space:]]+-[a-zA-Z]*[Ang]
case-modifying expansion @@ \$\{!?[A-Za-z_0-9@*]+(\[[^]]*\])?(\^\^?|,,?)
@Q-style transform @@ \$\{!?[A-Za-z_0-9@*]+(\[[^]]*\])?@[QEPAaKk]\}
|& pipe @@ [^|]\|&
&>> redirect @@ &>>
;;& and ;& case terminators @@ ;&([[:space:]]|$)
wait -n @@ (^|[^A-Za-z0-9_-])wait[[:space:]]+-[a-zA-Z]*n
[[ -v / [ -v @@ \[\[?[[:space:]]+(![[:space:]]+)?-v[[:space:]]
shopt -s globstar @@ shopt[[:space:]]+[^;&|]*globstar
EPOCHSECONDS/EPOCHREALTIME/BASHPID @@ \$\{?(EPOCHSECONDS|EPOCHREALTIME|BASHPID)([^A-Za-z0-9_]|$)
negative array subscript @@ \$\{[A-Za-z_][A-Za-z_0-9]*\[-[0-9]+\]
EOF
)

# scan FILE... — print `file:line: [label] text` for every non-comment hit; return 1
# when anything hit, 0 when clean, 2 when a file could not be read (never "clean").
scan() {
    local f label re out rc hits=0 err=0
    for f in "$@"; do
        if [ ! -r "$f" ]; then
            echo "scan: cannot read $f" >&2
            err=1
            continue
        fi
        while IFS= read -r line; do
            [ -n "$line" ] || continue
            label="${line%% @@ *}"
            re="${line#* @@ }"
            out=$(grep -nE -e "$re" "$f" 2>&1)
            rc=$?
            if [ "$rc" -ge 2 ]; then
                echo "scan: grep failed on $f for [$label]: $out" >&2
                err=1
                continue
            fi
            [ "$rc" -eq 0 ] || continue
            out=$(printf '%s\n' "$out" | grep -vE '^[0-9]+:[[:space:]]*#')
            [ -n "$out" ] || continue
            hits=1
            while IFS= read -r hit; do
                printf '%s:%s: [%s] %s\n' "$f" "${hit%%:*}" "$label" "${hit#*:}"
            done <<EOF3
$out
EOF3
        done <<EOF2
$CONSTRUCTS
EOF2
    done
    [ "$err" -eq 0 ] || return 2
    [ "$hits" -eq 0 ] || return 1
    return 0
}

# --- part 1: the real shipped scripts ---------------------------------------------
SHIPPED=()
while IFS= read -r p; do
    case "$p" in
        *.py|*.md|*.json|*.yml|*.yaml|*.txt|*.tsv) continue ;;
    esac
    case "$p" in
        hooks/*|skills/*/scripts/*|skills/setup-hooks/references/templates/*) ;;
        *) continue ;;
    esac
    case "$p" in
        *.sh) SHIPPED+=("$p") ;;
        *) first=$(head -n 1 "$p" 2>/dev/null)
           case "$first" in '#!'*bash*) SHIPPED+=("$p") ;; esac ;;
    esac
done < <(git ls-files hooks skills)

check_t "the shipped-script list is not vacuous (${#SHIPPED[@]} files)" [ "${#SHIPPED[@]}" -gt 20 ]
for canary in skills/whats-behind/scripts/pull-version-drift.sh hooks/shim/doppler \
              skills/setup-hooks/references/templates/sassydog-post-edit.template.sh; do
    check_t "the shipped-script list names $canary" in_list "$canary"
done

hits=$(scan "${SHIPPED[@]}" 2>&1)
rc=$?
if [ "$rc" -eq 0 ]; then
    ok "no enumerated bash 4+ construct in any shipped script"
else
    bad "bash 4+ construct(s) in shipped scripts (rc=$rc):"
    printf '%s\n' "$hits" >&2
fi

# --- part 2: a mutant per construct, and the safe spelling stays quiet -------------
mutant() { # <label substring> <line planted in a scratch script>
    local f="$SCRATCH/m.sh" out
    printf '#!/usr/bin/env bash\nset -u\n%s\n' "$2" >"$f"
    out=$(scan "$f" 2>&1)
    case "$out" in
        *"[$1"*) ok "mutant flagged: $1  <-  $2" ;;
        *) bad "mutant NOT flagged: $1  <-  $2 (scan said: ${out:-nothing})" ;;
    esac
}
quiet() { # <line that must NOT be flagged>
    local f="$SCRATCH/q.sh"
    printf '#!/usr/bin/env bash\nset -u\n%s\n' "$1" >"$f"
    check_t "safe spelling stays quiet: $1" is_quiet "$f"
}

mutant 'mapfile' 'mapfile -t xs < <(ls)'
mutant 'mapfile' 'readarray -t xs < f'
mutant 'mapfile' 'coproc FOO { cat; }'
mutant 'declare' 'declare -A m'
mutant 'declare' 'local -n ref=x'
mutant 'declare' 'declare -g G=1'
mutant 'declare' 'declare -rA M=()'
mutant 'declare' 'local -r -n r=x'
mutant 'case-modifying' 'y=${x^^}'
mutant 'case-modifying' 'y=${x,,}'
mutant 'case-modifying' 'y=${x^}'
mutant 'case-modifying' 'y=${x,}'
mutant 'case-modifying' 'y=${arr[0]^^}'
mutant '@Q-style' 'y=${x@Q}'
mutant '@Q-style' 'y=${x@E}'
mutant '@Q-style' 'y=${arr[@]@Q}'
mutant '|& pipe' 'cmd |& tee log'
mutant '&>> redirect' 'cmd &>> log'
mutant ';;& and ;&' 'case x in a) echo 1 ;;& b) echo 2 ;; esac'
mutant ';;& and ;&' 'case x in a) echo 1 ;& b) echo 2 ;; esac'
mutant 'wait -n' 'wait -n'
mutant 'wait -n' 'wait -fn'
mutant '[[ -v' '[[ -v NAME ]] && echo set'
mutant '[[ -v' '[[ ! -v NAME ]] && echo unset'
mutant '[[ -v' '[ -v NAME ] && echo set'
mutant 'shopt -s globstar' 'shopt -s globstar'
mutant 'shopt -s globstar' 'shopt -s nullglob globstar'
mutant 'EPOCHSECONDS' 'now=$EPOCHSECONDS'
mutant 'EPOCHSECONDS' 'now=${EPOCHREALTIME}'
mutant 'EPOCHSECONDS' 'pid=$BASHPID'
mutant 'negative array subscript' 'last=${arr[-1]}'

quiet 'while IFS= read -r x; do xs+=("$x"); done < <(ls)'
quiet 'for x in ${xs[@]+"${xs[@]}"}; do echo "$x"; done'
quiet 'local -a list'
quiet 'declare -r CONST=1'
quiet 'y=${x:-a,b}'
quiet 'y=${x//,/ }'
quiet 'y=$(printf "%s" "$x" | tr a-z A-Z)'
quiet 'cmd 2>&1 | tee log'
quiet 'cmd >> log 2>&1'
quiet 'case x in a) echo 1 ;; b) echo 2 ;; esac'
quiet '[[ -n "$v" ]] && [ -d dir ] && [ -x f ]'
quiet 'wait "$pid"'
quiet 'awk "{ if (match(p, /[^ ;&|<>()]+/)) print }" f'
quiet 'python3 -c "print(xs[-1])"'
quiet 'last=${arr[${#arr[@]}-1]}'
quiet '# mapfile and ${x^^} and declare -A named in a comment only'
quiet '   # wait -n, [[ -v X ]], $BASHPID'

# An unreadable input is an error, never a clean scan.
check_t "scan of a missing file is an error (rc 2), not clean" scan_rc_is_2 "$SCRATCH/does-not-exist.sh"

# --- part 3: two of the shipped scripts no other gate names -------------------------
OLD=""
OLD="$(b32_find)" || OLD=""
if [ -n "$OLD" ]; then
    echo "info  old bash for the runtime cases: $OLD ($("$OLD" -c 'echo "$BASH_VERSION"'))"
else
    echo "SKIPPED  no bash older than 4 on this machine: the old-bash runtime cases below run under the current bash only"
fi

# A stub `gh` for pull-mobile-release-lag.sh. `run list --limit 1` is the latest-run
# probe; any other `run list` prints $STUB_ROWS (the scan rows); `run view <id>`
# answers a conclusion from $STUB_DIR/concl.<id>, or the latest leg's status/conclusion.
STUB_DIR="$SCRATCH/stub"
mkdir -p "$STUB_DIR/bin"
cat >"$STUB_DIR/bin/gh" <<'EOF'
#!/usr/bin/env bash
if [ "$1 $2" = "run list" ]; then
    case " $* " in
        *" --limit 1 "*) cat "$STUB_DIR/latest" 2>/dev/null ;;
        *) cat "$STUB_DIR/rows" 2>/dev/null ;;
    esac
    exit 0
fi
if [ "$1 $2" = "run view" ]; then
    case " $* " in
        *".status"*) cat "$STUB_DIR/latest_ios" 2>/dev/null ;;
        *) cat "$STUB_DIR/concl.$3" 2>/dev/null ;;
    esac
    exit 0
fi
exit 1
EOF
chmod +x "$STUB_DIR/bin/gh"
WORK="$SCRATCH/work"
mkdir -p "$WORK"

run_lag() { # <bash> <script> -> JSON on stdout
    ( cd "$WORK" && export STUB_DIR REPO=o/r WORKFLOW=w.yml PATH="$STUB_DIR/bin:$PATH" && "$1" "$2" 2>"$SCRATCH/lag.err" )
}

lag_cases() { # <bash> <tag> <script>
    local b="$1" tag="$2" script="$3" json
    # (a) three runs: newest's iOS leg failed, the second succeeded.
    printf '103\t2026-11-03T00:00:00Z\tccc\n102\t2026-11-02T00:00:00Z\tbbb\n101\t2026-11-01T00:00:00Z\taaa\n' >"$STUB_DIR/rows"
    printf 'failure\n' >"$STUB_DIR/concl.103"
    printf 'success\n' >"$STUB_DIR/concl.102"
    printf 'success\n' >"$STUB_DIR/concl.101"
    printf '103\n' >"$STUB_DIR/latest"
    printf 'completed/failure\n' >"$STUB_DIR/latest_ios"
    json=$(run_lag "$b" "$script")
    if [ "$(jq -r '.last_ios_success_run' <<<"$json" 2>/dev/null)" = "102" ] \
        && [ "$(jq -r '.last_ios_success_sha' <<<"$json")" = "bbb" ] \
        && [ "$(jq -r '.latest_release_ios_leg' <<<"$json")" = "completed/failure" ]; then
        ok "pull-mobile-release-lag [$tag]: newest green iOS leg is found"
    else
        bad "pull-mobile-release-lag [$tag]: newest green iOS leg is found"
    fi
    # (b) no release runs at all: an EMPTY rows array must not trip `set -u`.
    : >"$STUB_DIR/rows"; : >"$STUB_DIR/latest"; : >"$STUB_DIR/latest_ios"
    json=$(run_lag "$b" "$script")
    [ "$(jq -r '.last_ios_success_run' <<<"$json" 2>/dev/null)" = "null" ] \
        && ! grep -q 'unbound variable\|command not found' "$SCRATCH/lag.err"
    rc=$?; check "pull-mobile-release-lag [$tag]: no runs gives a valid object, no unbound-variable error" "$rc"
}

LAG=skills/repo-health/scripts/pull-mobile-release-lag.sh
lag_cases "$BASH" "current bash" "$ROOT/$LAG"
if [ -n "$OLD" ]; then
    lag_cases "$OLD" "bash 3.x" "$ROOT/$LAG"
    # Mutant: restore the unguarded `"${rows[@]}"` expansion. Under 3.2 + `set -u` an
    # empty array is an unbound variable, so case (b) must FAIL; it is the proof that
    # case (b) is not vacuous.
    sed 's/\${rows\[@\]+"\${rows\[@\]}"}/"${rows[@]}"/' "$ROOT/$LAG" >"$SCRATCH/lag-mutant.sh"
    cmp -s "$ROOT/$LAG" "$SCRATCH/lag-mutant.sh" && bad "lag mutant did not change the script (sed matched nothing)"
    : >"$STUB_DIR/rows"; : >"$STUB_DIR/latest"; : >"$STUB_DIR/latest_ios"
    run_lag "$OLD" "$SCRATCH/lag-mutant.sh" >/dev/null 2>&1
    grep -q 'unbound variable' "$SCRATCH/lag.err"
    rc=$?; check "pull-mobile-release-lag mutant (unguarded empty array) fails under $OLD" "$rc"
    # Mutant: `mapfile` back in place of the loop is `command not found` under 3.2.
    sed 's/^rows=()$/mapfile -t rows < <(true)/' "$ROOT/$LAG" >"$SCRATCH/lag-mutant2.sh"
    cmp -s "$ROOT/$LAG" "$SCRATCH/lag-mutant2.sh" && bad "lag mapfile mutant did not change the script"
    run_lag "$OLD" "$SCRATCH/lag-mutant2.sh" >/dev/null 2>&1
    grep -q 'mapfile: command not found' "$SCRATCH/lag.err"
    rc=$?; check "pull-mobile-release-lag mutant (mapfile) fails under $OLD" "$rc"
fi

# pull-version-drift.sh over a fixture portfolio: two repos found by the discovery loop
# (one with workflows, one without), then a portfolio where none is skipped.
FIX="$SCRATCH/portfolio"
mkdir -p "$FIX/a/.git" "$FIX/a/.github/workflows" "$FIX/nest/b/.git"
printf 'jobs:\n  x:\n    runs-on: ubuntu-latest\n    steps:\n      - uses: actions/checkout@v4\n' >"$FIX/a/.github/workflows/ci.yml"
FIX2="$SCRATCH/portfolio2"
mkdir -p "$FIX2/a/.git" "$FIX2/a/.github/workflows"
cp "$FIX/a/.github/workflows/ci.yml" "$FIX2/a/.github/workflows/ci.yml"

run_drift() { # <bash> <script> <root> -> JSON
    PORTFOLIO_ROOT="$3" "$1" "$2" 2>"$SCRATCH/drift.err"
}

drift_cases() { # <bash> <tag> <script>
    local b="$1" tag="$2" script="$3" json
    json=$(run_drift "$b" "$script" "$FIX")
    if [ "$(jq -r '.repos | sort | join(",")' <<<"$json" 2>/dev/null)" = "a,nest/b" ] \
        && [ "$(jq -r '.skipped | length' <<<"$json")" = "1" ] \
        && [ "$(jq -r '.actions["actions/checkout"].a[0]' <<<"$json")" = "4" ]; then
        ok "pull-version-drift [$tag]: repos discovered to depth 2, one skipped, pin read"
    else
        bad "pull-version-drift [$tag]: repos discovered to depth 2, one skipped, pin read"
    fi
    json=$(run_drift "$b" "$script" "$FIX2")
    [ "$(jq -r '.repos | join(",")' <<<"$json" 2>/dev/null)" = "a" ] \
        && [ "$(jq -r '.skipped | length' <<<"$json")" = "0" ] \
        && ! grep -q 'unbound variable\|command not found' "$SCRATCH/drift.err"
    rc=$?; check "pull-version-drift [$tag]: nothing skipped (empty array) is valid, no unbound-variable error" "$rc"
}

DRIFT=skills/whats-behind/scripts/pull-version-drift.sh
drift_cases "$BASH" "current bash" "$ROOT/$DRIFT"
if [ -n "$OLD" ]; then
    drift_cases "$OLD" "bash 3.x" "$ROOT/$DRIFT"
    sed 's/^REPO_DIRS=()$/mapfile -t REPO_DIRS < <(true)/' "$ROOT/$DRIFT" >"$SCRATCH/drift-mutant.sh"
    cmp -s "$ROOT/$DRIFT" "$SCRATCH/drift-mutant.sh" && bad "drift mapfile mutant did not change the script"
    run_drift "$OLD" "$SCRATCH/drift-mutant.sh" "$FIX" >/dev/null 2>&1
    grep -q 'mapfile: command not found' "$SCRATCH/drift.err"
    rc=$?; check "pull-version-drift mutant (mapfile) fails under $OLD" "$rc"
fi

echo
echo "test-bash-portability: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
