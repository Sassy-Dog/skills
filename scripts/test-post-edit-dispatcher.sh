#!/usr/bin/env bash
# test-post-edit-dispatcher.sh — runs the setup-hooks post-edit dispatcher
# template's three BLOCKING routes (ruff, markdownlint, shellcheck) and pins
# which linter exits block an edit (issue #722).
#
# The template's contract is that only a linter's FINDINGS exit blocks (exit 2
# to the harness) and anything unexpected exits 0. The routes used to test
# `if ! out=$(linter ...)`, so every non-zero linter exit blocked: a bad config,
# an unreadable file or a bad SHELLCHECK_OPTS blocked every edit, and nothing
# the agent could change in the file would clear it. The failure mode is a
# session that cannot edit, reported as "findings" — and a green tree, because
# no gate ran the dispatcher before this one.
#
# Two kinds of case, both against the TEMPLATE with every block present (its
# marker lines are comments, so it is valid bash as shipped):
#
#   - STUBBED linters on PATH (ruff, npx for markdownlint-cli2, shellcheck),
#     whose exit code and output the case sets. Per route: exit 1 blocks (2);
#     exit 0, 2 and 3 pass (0). Shellcheck additionally: exit 1 with only SC1071
#     passes, exit 1 with SC1071 plus another finding blocks. These need no
#     installed linter, so they run everywhere. ruff's and markdownlint-cli2's
#     documented exit codes (0 clean, 1 findings, 2 abnormal) are what the
#     stubs model.
#   - REAL shellcheck, when installed (the measured table from the issue): clean
#     bash passes, a real finding (SC2034) blocks, a zsh script named *.sh
#     (SC1071) passes, an unreadable file passes, SHELLCHECK_OPTS=--bogus passes.
#     Skipped with a note when shellcheck is absent, and the unreadable-file row
#     when the file cannot be made unreadable (running as root); the stubs still
#     cover the exit codes.
#
# Mutants (each must turn the matrix red, or the cases are vacuous): the ruff,
# markdownlint and shellcheck routes each put back to "any non-zero exit blocks",
# and the shellcheck SC1071 exemption removed.
#
# npx that cannot fetch markdownlint-cli2 (offline, registry down) exits 1 with
# only `npm <word> ...` lines. The route drops lines starting `npm ` (with the
# space) and blocks only when something is left, so that case passes; npm lines
# beside a real finding still block, and so does a finding in a file named
# `npm-guide.md`, whose line starts `npm-` and must survive the filter. Mutants:
# the non-empty requirement removed, and the filter loosened to `^npm`.
#
# Scratch space only (its own mktemp -d): no network, no repo mutation, no fixed
# path, so it is safe beside every other gate.
set -uo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
TEMPLATE="$ROOT/skills/setup-hooks/references/templates/sassydog-post-edit.template.sh"
[ -f "$TEMPLATE" ] || { echo "post-edit-dispatcher tests: template not found at $TEMPLATE" >&2; exit 1; }
command -v jq >/dev/null 2>&1 || { echo "post-edit-dispatcher tests: jq not on PATH" >&2; exit 1; }

WORK=$(mktemp -d)
trap 'chmod -R u+rwx "$WORK" 2>/dev/null; rm -rf "$WORK"' EXIT
# The real-shellcheck rows must not inherit the caller's options or config: shellcheck
# reads SHELLCHECK_OPTS, ~/.shellcheckrc and $XDG_CONFIG_HOME/shellcheckrc. The --bogus
# row sets its own SHELLCHECK_OPTS per case. shellcheck also searches the script's own
# directory and every parent for a `.shellcheckrc`; that is not isolated here, so one above
# $TMPDIR still applies and would fail these rows loudly.
unset SHELLCHECK_OPTS
mkdir -p "$WORK/home"
export HOME="$WORK/home" XDG_CONFIG_HOME="$WORK/home"

fail=0
ok() { echo "  ok    $1" >&2; }
bad() { echo "  FAIL  $1" >&2; fail=1; }

# Stub linters: behaviour comes from STUB_RC / STUB_OUT in the case's env.
STUBS="$WORK/stubs"
mkdir -p "$STUBS"
cat >"$STUBS/ruff" <<'STUB'
#!/usr/bin/env bash
[ "${1:-}" = format ] && exit 0
[ -n "${STUB_OUT:-}" ] && printf '%s\n' "$STUB_OUT"
exit "${STUB_RC:-0}"
STUB
# npx runs markdownlint-cli2 twice: --fix (always allowed to fail) then the check.
cat >"$STUBS/npx" <<'STUB'
#!/usr/bin/env bash
for a in "$@"; do [ "$a" = "--fix" ] && exit 0; done
[ -n "${STUB_OUT:-}" ] && printf '%s\n' "$STUB_OUT"
exit "${STUB_RC:-0}"
STUB
cat >"$STUBS/shellcheck" <<'STUB'
#!/usr/bin/env bash
[ -n "${STUB_OUT:-}" ] && printf '%s\n' "$STUB_OUT"
exit "${STUB_RC:-0}"
STUB
chmod +x "$STUBS/ruff" "$STUBS/npx" "$STUBS/shellcheck"

TARGETS="$WORK/targets"
mkdir -p "$TARGETS"
: >"$TARGETS/a.py"
: >"$TARGETS/a.md"
: >"$TARGETS/a.sh"

# run_case <script> <stub-dir|-> <file> [VAR=value ...]  -> prints the hook's exit code
run_case() {
    local script="$1" pre="$2" file="$3" p
    shift 3
    if [ "$pre" = "-" ]; then p="$PATH"; else p="$pre:$PATH"; fi
    printf '{"tool_input":{"file_path":"%s"}}' "$file" | env PATH="$p" "$@" bash "$script" >/dev/null 2>&1
    echo $?
}

# matrix <script>: every stubbed case; prints a "FAIL ..." line per wrong answer.
matrix() {
    local s="$1" route file rc want name got pair sc1071 other
    sc1071='a.sh:1:1: error: ShellCheck only supports sh/bash/dash/ksh/busybox sh scripts. [SC1071]'
    other='a.sh:3:1: warning: x appears unused. Verify use (or export if used externally). [SC2034]'
    for route in ruff:a.py markdownlint:a.md shellcheck:a.sh; do
        name="${route%%:*}"; file="$TARGETS/${route##*:}"
        for pair in 0:0 1:2 2:0 3:0; do
            rc="${pair%%:*}"; want="${pair##*:}"
            got=$(run_case "$s" "$STUBS" "$file" STUB_RC="$rc" STUB_OUT="findings text [SC2034]")
            [ "$got" = "$want" ] || echo "FAIL $name linter exit $rc -> hook exit $got, want $want"
        done
    done
    got=$(run_case "$s" "$STUBS" "$TARGETS/a.md" STUB_RC=1 STUB_OUT="npm error code ENOTFOUND"$'\n'"npm error network offline")
    [ "$got" = 0 ] || echo "FAIL markdownlint exit 1 with only npm lines -> hook exit $got, want 0"
    got=$(run_case "$s" "$STUBS" "$TARGETS/a.md" STUB_RC=1 STUB_OUT="npm warn x"$'\n'"a.md:1 MD041 first line")
    [ "$got" = 2 ] || echo "FAIL markdownlint exit 1 with npm lines and a finding -> hook exit $got, want 2"
    got=$(run_case "$s" "$STUBS" "$TARGETS/a.md" STUB_RC=1 STUB_OUT="npm-guide.md:1 MD041/first-line-heading First line in a file should be a top-level heading")
    [ "$got" = 2 ] || echo "FAIL markdownlint finding in a file named npm-*.md -> hook exit $got, want 2"
    got=$(run_case "$s" "$STUBS" "$TARGETS/a.sh" STUB_RC=1 STUB_OUT="$sc1071")
    [ "$got" = 0 ] || echo "FAIL shellcheck exit 1 with only SC1071 -> hook exit $got, want 0"
    got=$(run_case "$s" "$STUBS" "$TARGETS/a.sh" STUB_RC=1 STUB_OUT="$sc1071"$'\n'"$other")
    [ "$got" = 2 ] || echo "FAIL shellcheck exit 1 with SC1071 and a real finding -> hook exit $got, want 2"
}

out=$(matrix "$TEMPLATE")
if [ -z "$out" ]; then
    ok "stubbed linters: exit 1 blocks, every other exit passes, on the ruff, markdownlint and shellcheck routes"
    ok "stubbed shellcheck: exit 1 with only SC1071 passes; with another finding it blocks"
else
    bad "stubbed matrix: $out"
fi

# --- real shellcheck (the measured table from issue #722) ---------------------
real_row() { # <label> <want> <file> [VAR=value ...]
    local label="$1" want="$2" file="$3" got
    shift 3
    got=$(run_case "$TEMPLATE" - "$file" "$@")
    if [ "$got" = "$want" ]; then ok "real shellcheck: $label -> $want"; else bad "real shellcheck: $label -> $got, want $want"; fi
}
if command -v shellcheck >/dev/null 2>&1; then
    printf '#!/usr/bin/env bash\necho ok\n' >"$TARGETS/clean.sh"
    printf '#!/usr/bin/env bash\nunused=1\n' >"$TARGETS/finding.sh"
    printf '#!/usr/bin/env zsh\necho ok\n' >"$TARGETS/zsh.sh"
    real_row "clean bash" 0 "$TARGETS/clean.sh"
    real_row "a real finding (SC2034)" 2 "$TARGETS/finding.sh"
    real_row "zsh script named *.sh (SC1071)" 0 "$TARGETS/zsh.sh"
    real_row "SHELLCHECK_OPTS=--bogus" 0 "$TARGETS/finding.sh" SHELLCHECK_OPTS=--bogus
    cp "$TARGETS/finding.sh" "$TARGETS/unreadable.sh"
    chmod 000 "$TARGETS/unreadable.sh"
    if [ -r "$TARGETS/unreadable.sh" ]; then
        echo "  skip  real shellcheck: unreadable file (cannot make a file unreadable here, e.g. running as root)" >&2
    else
        real_row "unreadable file" 0 "$TARGETS/unreadable.sh"
    fi
else
    echo "  skip  real shellcheck rows: shellcheck not installed (the stubbed rows still pin the exit codes)" >&2
fi

# --- mutants -------------------------------------------------------------------
# mutant <label>: the mutated template arrives on stdin.
mutant() {
    local label="$1" m="$WORK/mutant.sh" n
    cat >"$m"
    if bash -n "$m" && ! diff -q "$m" "$TEMPLATE" >/dev/null; then
        n=$(matrix "$m" | grep -c '^FAIL')
        if [ "$n" -gt 0 ]; then ok "mutant '$label' is caught by $n assertion(s)"; else bad "mutant '$label' passed the matrix: the cases are vacuous"; fi
    else
        bad "mutant '$label' could not be built (anchor moved?)"
    fi
}
# nth <n>: the nth `if [ "$rc" -eq 1 ]; then` goes back to "any non-zero exit blocks".
nth() { awk -v n="$1" '/if \[ "\$rc" -eq 1 \]/ { c++; if (c == n) sub(/-eq 1/, "-ne 0") } { print }' "$TEMPLATE"; }
nth 1 | mutant 'ruff route blocks on any non-zero exit'
nth 2 | mutant 'markdownlint route blocks on any non-zero exit'
nth 3 | mutant 'shellcheck route blocks on any non-zero exit'
sed "s/grep -v '^npm '/grep -v '^npm'/" "$TEMPLATE" | mutant 'npm filter loosened to ^npm'
sed 's/ && \[ -n "\$md_findings" \]//' "$TEMPLATE" | mutant 'markdownlint npm-only output blocks'
sed 's/\[ "\$codes" = "\[SC1071\]" \] || //' "$TEMPLATE" | mutant 'SC1071 exemption removed'

if [ "$fail" -eq 0 ]; then
    echo "post-edit-dispatcher tests: all green" >&2
    exit 0
fi
echo "post-edit-dispatcher tests: FAILURES above" >&2
exit 1
