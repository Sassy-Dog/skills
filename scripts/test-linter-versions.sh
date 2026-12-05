#!/usr/bin/env bash
# test-linter-versions.sh — proves scripts/check-linter-versions.sh, the preflight
# line that says when a local shellcheck or actionlint differs from CI's pin (#710).
#
# The checker is executed against stub `shellcheck`/`actionlint` binaries on a
# controlled PATH and scratch ci.yml files; the real linters and the real ci.yml
# are never consulted by the cases (one case reads the real ci.yml only to prove
# the pin is still readable from it, since a reworded ci.yml would otherwise
# turn the whole feature into a permanent "cannot read the pin" note).
#
# CASES. Cases 1a, 1b, 2-5 assert the output AND exit 0 (a mismatch is a warning,
# never a failure); 1a and 1b also assert exactly one line. Cases 1c, 1d and 6
# assert the WARN text only; 7 asserts exit 64 only; 8 is a text check:
#   1. mismatch  — stub 9.9.9 against a pin of 0.10.0 / 1.7.7: one WARN line naming
#      the tool, both versions; and a minor-only (shellcheck 0.11.0) and a
#      patch-only (actionlint 1.7.12) difference, each of which a major-only
#      comparison would miss.
#   2. match     — stub equal to the pin, in each tool's own output form: no output.
#   3. missing   — the tool is not on PATH: no output (preflight owns the skip line).
#   4. unreadable pin — ci.yml without the key, an absent ci.yml, and a key with no
#      version: a NOTE saying so, never silence and never a match.
#   5. unparseable local output: a NOTE saying so.
#   6. the real ci.yml still carries a readable pin for both tools.
#   7. a bad tool name exits 64.
#   8. preflight calls the checker for both tools (text check on the non-comment
#      call sites; it does not prove the call runs).
#
# MUTANT. A copy of the checker with the warning line removed must FAIL case 1
# (the copy must differ from the original, so the mutant is proven applied), and
# a copy that compares nothing but prints no NOTE must FAIL case 4.
#
# Parallel-safe (#567): its own mktemp -d, no write in the checkout, no port, no
# network, no gh.
set -uo pipefail
export LC_ALL=C

REPO_ROOT="$(git rev-parse --show-toplevel 2>/dev/null)" || { echo "test-linter-versions: not in a git repo" >&2; exit 1; }
CHECKER="$REPO_ROOT/scripts/check-linter-versions.sh"
[ -f "$CHECKER" ] || { echo "test-linter-versions: $CHECKER is missing" >&2; exit 1; }

WORK="$(mktemp -d "${TMPDIR:-/tmp}/linter-versions.XXXXXX")" || { echo "test-linter-versions: no scratch dir" >&2; exit 1; }
trap 'rm -rf "$WORK"' EXIT

pass=0
fail=0
ok()  { pass=$((pass + 1)); echo "  ok   $*" >&2; }
bad() { fail=$((fail + 1)); echo "  FAIL $*" >&2; }

# A PATH holding only what the checker needs (grep, head, git, bash), so the
# machine's own shellcheck/actionlint can never leak in.
BASE="$WORK/base"
mkdir "$BASE"
for t in grep head git bash; do
    p="$(command -v "$t")" || { echo "test-linter-versions: $t not found" >&2; exit 1; }
    ln -s "$p" "$BASE/$t"
done

# stub <dir> <tool> <stdout...> : a tool printing the given lines for any argument.
stub() {
    local dir="$1" tool="$2"
    shift 2
    mkdir -p "$dir"
    {
        echo '#!/bin/sh'
        for l in "$@"; do printf "echo '%s'\n" "$l"; done
    } >"$dir/$tool"
    chmod +x "$dir/$tool"
}

OUT=""
RC=0
run() { # run <checker> <stubdir|-> <tool> <ci.yml>
    local checker="$1" sd="$2" tool="$3" yml="$4" path="$BASE"
    [ "$sd" = "-" ] || path="$sd:$BASE"
    OUT=$(PATH="$path" bash "$checker" "$tool" "$yml" 2>&1)
    RC=$?
}

CI_OK="$WORK/ci-ok.yml"
cat >"$CI_OK" <<'YML'
        env:
          SHELLCHECK_VERSION: v0.10.0
          SHELLCHECK_SHA256: abc
          ACTIONLINT_VERSION: 1.7.7
YML
CI_NOKEY="$WORK/ci-nokey.yml"
printf 'name: x\n' >"$CI_NOKEY"
CI_EMPTYKEY="$WORK/ci-emptykey.yml"
printf 'SHELLCHECK_VERSION:\nACTIONLINT_VERSION: latest\n' >"$CI_EMPTYKEY"

SC_BAD="$WORK/sc-bad"; stub "$SC_BAD" shellcheck 'ShellCheck - shell script analysis tool' 'version: 9.9.9' 'license: GPL'
SC_OK="$WORK/sc-ok";   stub "$SC_OK" shellcheck 'ShellCheck - shell script analysis tool' 'version: 0.10.0' 'license: GPL'
SC_JUNK="$WORK/sc-junk"; stub "$SC_JUNK" shellcheck 'something unexpected'
AL_BAD="$WORK/al-bad"; stub "$AL_BAD" actionlint '9.9.9' 'installed by go' 'built with go1.22'
AL_OK="$WORK/al-ok";   stub "$AL_OK" actionlint '1.7.7' 'installed by go' 'built with go1.22'
AL_PATCH="$WORK/al-patch"; stub "$AL_PATCH" actionlint '1.7.12'
SC_MINOR="$WORK/sc-minor"; stub "$SC_MINOR" shellcheck 'version: 0.11.0'
AL_JUNK="$WORK/al-junk"; stub "$AL_JUNK" actionlint 'dev build'

# --- 1. mismatch ---------------------------------------------------------------
run "$CHECKER" "$SC_BAD" shellcheck "$CI_OK"
if [ "$RC" -eq 0 ] && [ "$(printf '%s\n' "$OUT" | grep -c .)" -eq 1 ] && grep -q "^WARN  shellcheck 9.9.9 differs from CI's pinned 0.10.0" <<<"$OUT"; then
    ok "1a. shellcheck mismatch: one WARN line naming both versions, exit 0"
else
    bad "1a. shellcheck mismatch (rc=$RC): $OUT"
fi
run "$CHECKER" "$AL_BAD" actionlint "$CI_OK"
if [ "$RC" -eq 0 ] && [ "$(printf '%s\n' "$OUT" | grep -c .)" -eq 1 ] && grep -q "^WARN  actionlint 9.9.9 differs from CI's pinned 1.7.7" <<<"$OUT"; then
    ok "1b. actionlint mismatch: one WARN line naming both versions, exit 0"
else
    bad "1b. actionlint mismatch (rc=$RC): $OUT"
fi

run "$CHECKER" "$SC_MINOR" shellcheck "$CI_OK"
if grep -q "^WARN  shellcheck 0.11.0 differs from CI's pinned 0.10.0" <<<"$OUT"; then ok "1c. minor-only difference (0.11.0 vs v0.10.0) warns"; else bad "1c. minor-only (rc=$RC): $OUT"; fi
run "$CHECKER" "$AL_PATCH" actionlint "$CI_OK"
if grep -q "^WARN  actionlint 1.7.12 differs from CI's pinned 1.7.7" <<<"$OUT"; then ok "1d. patch-only difference (1.7.12 vs 1.7.7) warns"; else bad "1d. patch-only (rc=$RC): $OUT"; fi

# --- 2. match ------------------------------------------------------------------
run "$CHECKER" "$SC_OK" shellcheck "$CI_OK"
if [ "$RC" -eq 0 ] && [ -z "$OUT" ]; then ok "2a. shellcheck matching the v-prefixed pin prints nothing"; else bad "2a. shellcheck match (rc=$RC): $OUT"; fi
run "$CHECKER" "$AL_OK" actionlint "$CI_OK"
if [ "$RC" -eq 0 ] && [ -z "$OUT" ]; then ok "2b. actionlint matching its pin prints nothing"; else bad "2b. actionlint match (rc=$RC): $OUT"; fi

# --- 3. missing linter ---------------------------------------------------------
run "$CHECKER" - shellcheck "$CI_OK"
if [ "$RC" -eq 0 ] && [ -z "$OUT" ]; then ok "3a. missing shellcheck prints nothing (preflight owns the skip line)"; else bad "3a. missing shellcheck (rc=$RC): $OUT"; fi
run "$CHECKER" - actionlint "$CI_OK"
if [ "$RC" -eq 0 ] && [ -z "$OUT" ]; then ok "3b. missing actionlint prints nothing"; else bad "3b. missing actionlint (rc=$RC): $OUT"; fi

# --- 4. unreadable pin ---------------------------------------------------------
for yml in "$CI_NOKEY" "$WORK/absent.yml" "$CI_EMPTYKEY"; do
    run "$CHECKER" "$SC_OK" shellcheck "$yml"
    if [ "$RC" -eq 0 ] && grep -q "^NOTE  shellcheck: cannot read the pinned version" <<<"$OUT"; then
        ok "4. unreadable pin ($(basename "$yml")) says so"
    else
        bad "4. unreadable pin ($(basename "$yml")) (rc=$RC): $OUT"
    fi
done
run "$CHECKER" "$AL_OK" actionlint "$CI_EMPTYKEY"
if [ "$RC" -eq 0 ] && grep -q "^NOTE  actionlint: cannot read the pinned version" <<<"$OUT"; then
    ok "4. a pin with no digits (actionlint: latest) says so"
else
    bad "4. actionlint pin without digits (rc=$RC): $OUT"
fi

# --- 5. unparseable local output -------------------------------------------------
run "$CHECKER" "$SC_JUNK" shellcheck "$CI_OK"
if [ "$RC" -eq 0 ] && grep -q "^NOTE  shellcheck: cannot parse the local version" <<<"$OUT"; then ok "5a. unparseable shellcheck output says so"; else bad "5a. (rc=$RC): $OUT"; fi
run "$CHECKER" "$AL_JUNK" actionlint "$CI_OK"
if [ "$RC" -eq 0 ] && grep -q "^NOTE  actionlint: cannot parse the local version" <<<"$OUT"; then ok "5b. unparseable actionlint output says so"; else bad "5b. (rc=$RC): $OUT"; fi

# --- 6. the real ci.yml still yields both pins ---------------------------------
for pair in "shellcheck:$SC_BAD" "actionlint:$AL_BAD"; do
    t="${pair%%:*}"
    run "$CHECKER" "${pair#*:}" "$t" "$REPO_ROOT/.github/workflows/ci.yml"
    if grep -q "^WARN  $t 9.9.9 differs from CI's pinned [0-9]" <<<"$OUT"; then
        ok "6. the real ci.yml carries a readable $t pin"
    else
        bad "6. the real ci.yml no longer yields a $t pin: $OUT"
    fi
done

# --- 7. bad usage ----------------------------------------------------------------
run "$CHECKER" - nonsense "$CI_OK"
if [ "$RC" -eq 64 ]; then ok "7. unknown tool exits 64"; else bad "7. unknown tool (rc=$RC): $OUT"; fi

# --- 8. preflight wires both calls ----------------------------------------------
PF_CODE="$(grep -vE '^[[:space:]]*#' "$REPO_ROOT/scripts/preflight.sh")"
for t in shellcheck actionlint; do
    if grep -qE "scripts/check-linter-versions\.sh\"? $t" <<<"$PF_CODE"; then
        ok "8. preflight calls the checker for $t"
    else
        bad "8. preflight no longer calls scripts/check-linter-versions.sh for $t"
    fi
done

# --- mutants ---------------------------------------------------------------------
MUT="$WORK/mut-nowarn.sh"
grep -v "^    echo \"WARN " "$CHECKER" >"$MUT"
if cmp -s "$CHECKER" "$MUT"; then
    bad "mutant (warning line removed) was not applied"
else
    run "$MUT" "$SC_BAD" shellcheck "$CI_OK"
    if grep -q "^WARN  shellcheck" <<<"$OUT"; then
        bad "mutant (warning line removed) still passed case 1: the gate is vacuous"
    else
        ok "mutant: removing the WARN line is caught by case 1"
    fi
fi

MUT2="$WORK/mut-nonote.sh"
grep -v "^    echo \"NOTE " "$CHECKER" >"$MUT2"
if cmp -s "$CHECKER" "$MUT2"; then
    bad "mutant (NOTE lines removed) was not applied"
else
    run "$MUT2" "$SC_OK" shellcheck "$CI_NOKEY"
    if grep -q "^NOTE" <<<"$OUT"; then
        bad "mutant (NOTE lines removed) still passed case 4: the gate is vacuous"
    else
        ok "mutant: removing the NOTE lines is caught by case 4"
    fi
fi

echo "linter-version tests: $pass ok, $fail failed" >&2
[ "$fail" -eq 0 ]
