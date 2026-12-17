#!/usr/bin/env bash
# test-preflight-wiring.sh — preflight runs every scripts/test-*.sh EXACTLY ONCE,
# and its parallel runner keeps the contract the serial script had (issue #567).
#
# WHY THIS GATE EXISTS. preflight.sh used to be 53 hand-written `if bash
# scripts/test-X.sh; then` blocks, and nothing checked that a new test was
# added to it: a suite that is never invoked is green forever, which is the
# quietest way for a gate to stop gating. Parallelising made the question sharper
# (a test could now be launched but never collected, or collected twice), so the
# wiring is checked rather than assumed.
#
# WHAT IS CHECKED, in three layers.
#  1. WIRING (source-level). For every tracked scripts/test-*.sh, preflight.sh
#     carries exactly ONE non-comment line of the form `if|elif pg_gate
#     scripts/test-X.sh; then` (or `pg_gate_serial`), and no non-comment line runs
#     it by a bare `bash`/`sh`/`source`/`./` call (that is a second invocation, and
#     a copy that skips the runner is a launched-but-never-collected gate; the
#     path inside a PASS/FAIL label is text, not an invocation).
#     The reverse holds too: a wired name that is not a tracked test is a typo,
#     and a tracked test whose path contains whitespace is refused, because the
#     launch list is split on whitespace. Each of those is proved by a MUTANT:
#     the real preflight.sh is copied, edited to commit exactly that sin, and
#     must be rejected with its own reason (unwired, double-wired, a stale
#     `bash` form, a typo, whitespace in a name), while the unedited copy passes.
#     CI's separate template-actionlint step does not change this: preflight
#     still wires that gate once and skips it at run time under CI=true.
#  2. THE RUNNER (behavioural, lib-parallel-gates.sh against stub scripts). At
#     most JOBS run at once and more than one does; an exit status and the
#     captured output of the right script come back from the right gate; the
#     JOBS=1 path runs inline; a script the runner was never given still runs
#     (inline) rather than being skipped.
#  3. END TO END (a scratch git repo holding the real preflight.sh and runner
#     over stub test scripts, two of which fail). preflight exits non-zero and
#     NAMES both failing gates in its closing list and none of the passing ones;
#     every gate's output is contiguous, never interleaved with a neighbour's;
#     and PREFLIGHT_JOBS=1 and a parallel run print the same PASS/FAIL/SKIP
#     lines in the same order. npx and shellcheck are stubbed and CI=true is set,
#     so the run needs no network and no pinned tool.
#
#  4. THE BASH 3.2 PASS (issue #690; the rule's home is docs/HARNESS-PORTABILITY.md).
#     (a) MEMBERSHIP, source-level: every tracked scripts/test-*.sh is in EXACTLY ONE of
#     preflight.sh's BASH32_SET and BASH32_EXEMPT lists, no list names an untracked file,
#     and every exempt entry carries a reason; a mutant per sin (in neither, in both, a
#     typo, a reasonless exemption, a new unclassified test).
#     (b) THE PASS REALLY RUNS UNDER THE SHIM, end to end: over the stub tree, a stub gate
#     in the set reports `BASH_VERSINFO` of itself (must stay 4+) and of a nested `bash`
#     (must be older than 4 in the pass, and is not in the plain run). A lib mutant that
#     drops the PATH prefix must make that check fail.
#     (c) A FAILURE IN THE PASS FAILS PREFLIGHT AND IS NAMED: the failing stub in the set is
#     listed in the closing summary as "bash 3.2 pass: <gate>", and a preflight mutant that
#     stops recording it is detected. A passing set gate is not listed.
#     A passing 3.2 re-run prints its header line alone (a lib mutant that prints it whole is
#     detected), the pass sets PREFLIGHT_BASH32_PASS=1 and the plain run does not (a mutant that
#     drops it is detected), and test-poll-queue-eject.sh's five mutant helpers each return at
#     once on that variable (source-level, with a mutant), so the slowest gate runs only its
#     unmutated cases in the pass. Whether those cases still cover poll-queue.sh and
#     merge-shepherd.sh under 3.2 is not re-measured here.
#     (d) THE EARLY STOP: preflight run by a bash older than 4 prints ONE line naming bash 4
#     and exits non-zero before any gate starts; a mutant with the check weakened is
#     detected. (e) With no old bash the pass prints one SKIPPED line and launches nothing
#     (driven by a lib-bash32.sh stub whose finder fails, so it is checked here too).
#     (b)-(d) need a bash older than 4 on this machine (`/bin/bash` on macOS) and print a
#     visible SKIPPED line without one (CI's ubuntu runner); (a) and (e) run everywhere.
#     (f) THE STOCK python3 AND jq (issue #693): inside the pass the stub gate's `python3` and
#     `jq` are symlinks to /usr/bin/python3 and /usr/bin/jq when scripts/lib-bash32.sh's own probe
#     accepts them (a mutant per link dropped); the plain run's are not those links (a mutant puts
#     the shim on plain entries, caught by that predicate and by the plain SHIMCHECK); with a stock
#     tool absent (a test-only override of the probed path; cases `nopy`, `nojq`) or present but
#     failing (`badpy`, `badjq`), the pass still runs, uses the PATH tool and prints one
#     `stock <tool> NOT used` line for it alone (mutants: line dropped, probe not run). That NOTHING
#     is linked (neither /usr/bin/<tool> nor the override path) is proven only by the
#     present-but-failing cases and the always-link and linked-despite-a-failing-probe mutants, for
#     both python3 and jq, through one predicate. NOT proven: a link made to an ABSENT tool. It is a
#     dangling symlink, `command -v` skips it, and the verdict is `path`, so `nopy`, `nojq` and
#     `nostock` cannot see it. Where no stock tool is usable at all, the PATH tools are accepted
#     (the `nostock` case);
#     and on macOS `/usr/bin/python3` is refused when `xcode-select -p` fails or prints a directory
#     without an executable usr/bin/python3, driven by stubs in the scratch dir (mutants: the guard
#     dropped, the printed directory not checked). A stock tool this machine lacks makes its link
#     mutant a visible SKIPPED line, not a pass, and NO case runs /usr/bin/python3 unless the
#     guarded probe accepted it first. NOT covered: that the real `xcode-select` and the real shim
#     behave as the stubs do on a Mac without Xcode, that the Command Line Tools dialog stays closed
#     there (the guard does not screen an `xcode-select` that lies or a broken python3 inside the
#     directory it prints), that a real Mac without /usr/bin/jq behaves as the `nostock` case (it is
#     driven by an override of the probed paths), and any version floor: this checks wiring, and the versions are whatever /usr/bin holds.
#     NOT covered: that each gate's classification is RIGHT (that a set gate really runs a
#     shipped script, or an exempt one really runs none). That was measured once, by logging
#     every `bash` each gate started, and nothing re-measures it; a gate that starts running
#     a shipped script without moving to the set keeps its old classification silently.
#
# NOT CHECKED HERE, and stated so a later reader does not assume it: that the
# real suites are safe to run side by side. That is an audit of each script's
# scratch space and git usage, recorded in PR #568
# (https://github.com/Sassy-Dog/skills/pull/568); this gate only guarantees the
# wiring and the runner's own behaviour.
# No gh, no network.
set -uo pipefail
export LC_ALL=C

REPO_ROOT="$(git rev-parse --show-toplevel 2>/dev/null)" || { echo "not in a git repo" >&2; exit 1; }
cd "$REPO_ROOT" || exit 1
PREFLIGHT="scripts/preflight.sh"
LIB="scripts/lib-parallel-gates.sh"

WORK="$(mktemp -d "${TMPDIR:-/tmp}/preflight-wiring.XXXXXX")" || exit 1
trap 'rm -rf "$WORK"' EXIT

pass=0
fail=0
ok()  { pass=$((pass + 1)); echo "  ok   $*"; }
bad() { fail=$((fail + 1)); echo "  FAIL $*" >&2; }

# ---------------------------------------------------------------------------
# 1. wiring
# ---------------------------------------------------------------------------
# wiring_violations <preflight-file> <tests-list-file> : one reason per line;
# empty output means clean.
wiring_violations() {
    local pf="$1" list="$2" t n code
    code=$(grep -vE '^[[:space:]]*#' "$pf")
    while IFS= read -r t; do
        [ -n "$t" ] || continue
        case "$t" in *[[:space:]]*) echo "test path contains whitespace: '$t' (the launch list is split on whitespace)"; continue ;; esac
        n=$(printf '%s\n' "$code" | grep -cE "^(if|elif) pg_gate(_serial)? ${t//./\\.}; then\$" || true)
        [ "$n" = 1 ] || echo "$t is wired $n times through pg_gate/pg_gate_serial (must be exactly 1)"
        n=$(printf '%s\n' "$code" | grep -cE "(^|[[:space:];&|(])(bash|sh|source|\\.)[[:space:]]+\"?${t//./\\.}|(^|[[:space:];&|(])\\./${t//./\\.}" || true)
        [ "$n" = 0 ] || echo "$t is invoked $n times outside the runner (a bare bash/sh/source/./ call is a second invocation)"
    done <"$list"
    # the reverse: every wired name is a tracked test
    printf '%s\n' "$code" | sed -nE 's/^(if|elif) pg_gate(_serial)? (scripts\/test-[^ ;]+); then$/\3/p' | while IFS= read -r w; do
        grep -qxF "$w" "$list" || echo "$w is wired but is not a tracked scripts/test-*.sh"
    done
}

git ls-files 'scripts/test-*.sh' >"$WORK/tests.txt"
[ -s "$WORK/tests.txt" ] || { echo "no tracked scripts/test-*.sh found — the gate would cover nothing" >&2; exit 1; }
# This file is a test too; if it is not tracked yet (a fresh checkout of a PR
# branch always has it tracked), count it so the wiring check is not vacuous.
grep -qxF "scripts/test-preflight-wiring.sh" "$WORK/tests.txt" || echo "scripts/test-preflight-wiring.sh" >>"$WORK/tests.txt"

v=$(wiring_violations "$PREFLIGHT" "$WORK/tests.txt")
if [ -z "$v" ]; then ok "every tracked scripts/test-*.sh is wired into preflight exactly once"; else bad "wiring: $v"; fi

# expect_reason <label> <mutated-preflight> <tests-list> <reason-substring>
expect_reason() {
    local label="$1" pf="$2" list="$3" want="$4" out
    out=$(wiring_violations "$pf" "$list")
    if [ -z "$out" ]; then bad "mutant '$label' was NOT detected"
    elif grep -qF -- "$want" <<<"$out"; then ok "mutant '$label' rejected: $want"
    else bad "mutant '$label' rejected for the wrong reason (wanted '$want'): $out"; fi
}

VICTIM="scripts/test-versioning.sh"
grep -qxF "$VICTIM" "$WORK/tests.txt" || { bad "mutation victim $VICTIM is not a tracked test"; VICTIM=$(sed -n 1p "$WORK/tests.txt"); }
LINE_RE="^if pg_gate ${VICTIM//./\\.}; then\$"

# the victim's whole if/else/fi block, as a line range
start=$(grep -nE "$LINE_RE" "$PREFLIGHT" | head -1 | cut -d: -f1)
if [ -z "$start" ]; then
    bad "cannot find the wiring line for $VICTIM in $PREFLIGHT; the mutants below prove nothing"
else
    end=$(awk -v s="$start" 'NR>s && /^fi$/ {print NR; exit}' "$PREFLIGHT")

    # unwired: the whole block deleted
    sed "${start},${end}d" "$PREFLIGHT" >"$WORK/m-unwired.sh"
    expect_reason "test never invoked" "$WORK/m-unwired.sh" "$WORK/tests.txt" "$VICTIM is wired 0 times"

    # double-wired: the block duplicated
    { sed -n "1,${end}p" "$PREFLIGHT"; sed -n "${start},${end}p" "$PREFLIGHT"; sed -n "$((end + 1)),\$p" "$PREFLIGHT"; } >"$WORK/m-double.sh"
    expect_reason "test invoked twice" "$WORK/m-double.sh" "$WORK/tests.txt" "$VICTIM is wired 2 times"

    # a second, runner-bypassing invocation beside the wired one
    { sed -n "1,${end}p" "$PREFLIGHT"; printf 'bash %s\n' "$VICTIM"; sed -n "$((end + 1)),\$p" "$PREFLIGHT"; } >"$WORK/m-bypass.sh"
    expect_reason "extra bare 'bash' invocation" "$WORK/m-bypass.sh" "$WORK/tests.txt" "$VICTIM is invoked 1 times outside the runner"

    # reverted to the pre-runner shape: launched by the scheduler, never collected
    sed "${start}s/pg_gate/bash/" "$PREFLIGHT" >"$WORK/m-stale.sh"
    expect_reason "wiring line reverted to a bare 'bash'" "$WORK/m-stale.sh" "$WORK/tests.txt" "$VICTIM is wired 0 times"

    # a typo in the wired name
    sed "${start}s/test-versioning/test-versionin/" "$PREFLIGHT" >"$WORK/m-typo.sh"
    expect_reason "typo in a wired name" "$WORK/m-typo.sh" "$WORK/tests.txt" "scripts/test-versionin.sh is wired but is not a tracked"

    # the wiring only in a comment
    sed "${start}s/^/# /" "$PREFLIGHT" >"$WORK/m-comment.sh"
    expect_reason "wiring line commented out" "$WORK/m-comment.sh" "$WORK/tests.txt" "$VICTIM is wired 0 times"

    # serial wiring is wiring (the legitimate escape hatch), exactly once
    sed "${start}s/pg_gate/pg_gate_serial/" "$PREFLIGHT" >"$WORK/m-serial.sh"
    out=$(wiring_violations "$WORK/m-serial.sh" "$WORK/tests.txt")
    if [ -z "$out" ]; then ok "pg_gate_serial counts as wiring"; else bad "pg_gate_serial was rejected as wiring: $out"; fi
fi

# a new tracked test that preflight does not know
{ cat "$WORK/tests.txt"; echo "scripts/test-brand-new.sh"; } >"$WORK/tests-plus.txt"
expect_reason "new test added, not wired" "$PREFLIGHT" "$WORK/tests-plus.txt" "scripts/test-brand-new.sh is wired 0 times"

# a name with whitespace
{ cat "$WORK/tests.txt"; echo "scripts/test-has space.sh"; } >"$WORK/tests-ws.txt"
expect_reason "whitespace in a test path" "$PREFLIGHT" "$WORK/tests-ws.txt" "contains whitespace"

# ---------------------------------------------------------------------------
# 1b. the bash 3.2 pass's two lists
# ---------------------------------------------------------------------------
# list_block <preflight-file> <marker>: the lines between `NAME=$(cat <<'MARKER'` and MARKER.
list_block() {
    sed -n "/^BASH32_${2}=\$(cat <<'B32${2}'\$/,/^B32${2}\$/p" "$1" | sed '1d;$d'
}
# lists_violations <preflight-file> <tests-list-file>: one reason per line; empty is clean.
lists_violations() {
    local pf="$1" list="$2" t in_set in_ex set_all ex_all
    set_all=$(list_block "$pf" SET)
    ex_all=$(list_block "$pf" EXEMPT)
    [ -n "$set_all" ] || echo "BASH32_SET is empty or missing"
    [ -n "$ex_all" ] || echo "BASH32_EXEMPT is empty or missing"
    while IFS= read -r t; do
        [ -n "$t" ] || continue
        in_set=$(printf '%s\n' "$set_all" | grep -cxF -- "$t" || true)
        in_ex=$(printf '%s\n' "$ex_all" | sed 's/ :: .*$//' | grep -cxF -- "$t" || true)
        [ "$((in_set + in_ex))" = 1 ] || echo "$t is in $in_set of BASH32_SET and $in_ex of BASH32_EXEMPT (must be exactly one list, once)"
    done <"$list"
    printf '%s\n%s\n' "$set_all" "$(printf '%s\n' "$ex_all" | sed 's/ :: .*$//')" | while IFS= read -r t; do
        [ -n "$t" ] || continue
        grep -qxF -- "$t" "$list" || echo "$t is in a bash 3.2 list but is not a tracked scripts/test-*.sh"
    done
    printf '%s\n' "$ex_all" | while IFS= read -r t; do
        [ -n "$t" ] || continue
        case "$t" in *" :: "?*) ;; *) echo "exempt entry has no reason: $t" ;; esac
    done
}
v=$(lists_violations "$PREFLIGHT" "$WORK/tests.txt")
if [ -z "$v" ]; then ok "every tracked scripts/test-*.sh is in exactly one bash 3.2 list, each exemption with a reason"; else bad "bash 3.2 lists: $v"; fi

list_mutant() { # <label> <sed expr> <reason substring>
    local m="$WORK/m-list.$RANDOM.sh" out
    sed "$2" "$PREFLIGHT" >"$m"
    if cmp -s "$m" "$PREFLIGHT"; then bad "list mutant '$1' changed nothing"; return; fi
    out=$(lists_violations "$m" "$WORK/tests.txt")
    if [ -z "$out" ]; then bad "list mutant '$1' was NOT detected"
    elif grep -qF -- "$3" <<<"$out"; then ok "list mutant '$1' rejected: $3"
    else bad "list mutant '$1' rejected for the wrong reason (wanted '$3'): $out"; fi
}
NL=$'\n'
SETV="scripts/test-claim-lifecycle.sh"
EXV="scripts/test-versioning.sh"
list_mutant "a set gate in neither list" "\\#^${SETV//./\\.}\$#d" "$SETV is in 0 of BASH32_SET and 0 of"
list_mutant "an exempt gate in neither list" "\\#^${EXV//./\\.} :: #d" "$EXV is in 0 of BASH32_SET and 0 of"
list_mutant "a gate in both lists" "s|^${SETV//./\\.}\$|${SETV}\\${NL}${EXV}|" "$EXV is in 1 of BASH32_SET and 1 of"
list_mutant "a typo in the set" "s|^${SETV//./\\.}\$|scripts/test-claim-lifecyle.sh|" "scripts/test-claim-lifecyle.sh is in a bash 3.2 list but is not a tracked"
list_mutant "an exemption with no reason" "s|^${EXV//./\\.} :: .*\$|${EXV}|" "exempt entry has no reason: $EXV"
expect_lists() { # <label> <tests-list> <substring>
    local out
    out=$(lists_violations "$PREFLIGHT" "$2")
    if grep -qF -- "$3" <<<"$out"; then ok "list mutant '$1' rejected: $3"; else bad "list mutant '$1' not rejected as '$3': ${out:-clean}"; fi
}
expect_lists "a new test nobody classified" "$WORK/tests-plus.txt" "scripts/test-brand-new.sh is in 0 of BASH32_SET and 0 of"

# ---------------------------------------------------------------------------
# 2. the runner
# ---------------------------------------------------------------------------
STUBS="$WORK/stubs"
mkdir -p "$STUBS"
CONC="$WORK/conc"
mkdir -p "$CONC"
for i in 1 2 3 4 5 6; do
    cat >"$STUBS/c$i.sh" <<EOF
d="$CONC"
mkdir "\$d/run.\$\$"
ls -d "\$d"/run.* | wc -l | tr -d ' ' >>"\$d/max.log"
sleep 0.6
rmdir "\$d/run.\$\$"
echo "stub c$i output"
EOF
done
printf 'echo "stub-ok output"\nexit 0\n' >"$STUBS/ok.sh"
printf 'echo "stub-bad output"\nexit 3\n' >"$STUBS/bad.sh"
printf 'echo "never launched output"\nexit 0\n' >"$STUBS/unlaunched.sh"

(
    # shellcheck source=lib-parallel-gates.sh
    . "$LIB"
    pg_start 3 "$STUBS/c1.sh" "$STUBS/c2.sh" "$STUBS/c3.sh" "$STUBS/c4.sh" "$STUBS/c5.sh" "$STUBS/c6.sh" "$STUBS/ok.sh" "$STUBS/bad.sh"
    for i in 1 2 3 4 5 6; do pg_gate "$STUBS/c$i.sh" >/dev/null 2>&1 || echo "c$i failed"; done
    pg_gate "$STUBS/ok.sh" >"$WORK/r-ok.out" 2>&1; echo "$?" >"$WORK/r-ok.rc"
    pg_gate "$STUBS/bad.sh" >"$WORK/r-bad.out" 2>&1; echo "$?" >"$WORK/r-bad.rc"
    pg_gate "$STUBS/unlaunched.sh" >"$WORK/r-un.out" 2>&1; echo "$?" >"$WORK/r-un.rc"
    echo "$PG_DIR" >"$WORK/r-dir.txt"
    pg_stop
) >"$WORK/r-all.out" 2>&1

max=$(sort -n "$CONC/max.log" 2>/dev/null | tail -1)
if [ -n "$max" ] && [ "$max" -le 3 ]; then ok "never more than JOBS=3 scripts running at once (peak $max)"; else bad "concurrency bound broken or unmeasured (peak '${max:-none}', JOBS=3)"; fi
if [ -n "$max" ] && [ "$max" -ge 2 ]; then ok "scripts really ran side by side (peak $max)"; else bad "no parallelism observed (peak '${max:-none}')"; fi
[ "$(cat "$WORK/r-ok.rc" 2>/dev/null)" = 0 ] && grep -qF "stub-ok output" "$WORK/r-ok.out" && ok "a passing gate returns 0 and its own output" || bad "passing gate: rc/out wrong ($(cat "$WORK/r-ok.rc" 2>/dev/null))"
[ "$(cat "$WORK/r-bad.rc" 2>/dev/null)" = 3 ] && grep -qF "stub-bad output" "$WORK/r-bad.out" && ok "a failing gate returns its own status (3) and its own output" || bad "failing gate: rc/out wrong ($(cat "$WORK/r-bad.rc" 2>/dev/null))"
[ "$(cat "$WORK/r-un.rc" 2>/dev/null)" = 0 ] && grep -qF "never launched output" "$WORK/r-un.out" && ok "a script the scheduler was not given still runs, inline" || bad "an unlaunched script was skipped or failed"
if ! grep -q 'failed' "$WORK/r-all.out"; then ok "no c-stub gate reported failure"; else bad "unexpected failure: $(cat "$WORK/r-all.out")"; fi

# the capture directory is removed by pg_stop
capdir=$(cat "$WORK/r-dir.txt" 2>/dev/null)
if [ -n "$capdir" ] && [ ! -e "$capdir" ]; then ok "pg_stop removed the capture directory"; else bad "capture directory '$capdir' missing from the record or outlived pg_stop"; fi

# JOBS=1: inline, no scheduler, no capture dir
(
    # shellcheck source=lib-parallel-gates.sh
    . "$LIB"
    pg_start 1 "$STUBS/ok.sh"
    [ -z "$PG_SCHED_PID" ] && [ -z "$PG_DIR" ] || echo "SCHEDULER-STARTED"
    pg_gate "$STUBS/bad.sh" >"$WORK/s-bad.out" 2>&1; echo "$?" >"$WORK/s-bad.rc"
) >"$WORK/s-all.out" 2>&1
if [ "$(cat "$WORK/s-bad.rc" 2>/dev/null)" = 3 ] && ! grep -q SCHEDULER-STARTED "$WORK/s-all.out"; then ok "JOBS=1 starts no scheduler and runs gates inline with their own status"; else bad "JOBS=1 is not serial/inline: $(cat "$WORK/s-all.out")"; fi

# ---------------------------------------------------------------------------
# 2b. failure modes of the runner, each with a mutant of the runner
# ---------------------------------------------------------------------------
# Four cases, run against a runner copy under a watchdog (a hang is a result, not
# a stuck test):
#   A  runners killed (kill -9) before they recorded a result, with every slot
#      taken: the killed gates must read as FAILED (never pass) and must free
#      their slots, or the gate queued behind them never starts and the run spins.
#   B  a gate that dies by signal returns non-zero.
#   C  a gate with an EMPTY capture and exit 0 passes (no "silent means broken").
#   D  pg_stop leaves no gate process and no grandchild alive.
CASE_DIR="$WORK/cases"
mkdir -p "$CASE_DIR"
cat >"$CASE_DIR/slow.sh" <<'EOF'
echo $$ >"$PIDS/$(basename "$0").pid"
sleep 60
EOF
printf 'exit 0\n' >"$CASE_DIR/quick.sh"
printf 'kill -9 $$\n' >"$CASE_DIR/sig.sh"
cp "$CASE_DIR/slow.sh" "$CASE_DIR/slow2.sh"
cat >"$CASE_DIR/tree.sh" <<'EOF'
sleep 60 &
echo $! >"$PIDS/tree-sleep.pid"
echo $$ >"$PIDS/tree.pid"
wait
EOF

# run_cases <lib> — prints one result line: A1= A2= Aq= B= C= D=
run_cases() {
    local lib="$1" pids="$WORK/pids.$RANDOM" out="$WORK/cases.out.$RANDOM" i
    mkdir -p "$pids"
    (
        export PIDS="$pids"
        # shellcheck source=lib-parallel-gates.sh
        . "$lib"
        nz() { if [ "$1" = 0 ]; then echo 0; else echo nz; fi; }
        wait_for() { local n=0; while [ ! -s "$1" ] && [ $n -lt 100 ]; do sleep 0.1; n=$((n + 1)); done; }

        # A: both slots held by slow gates, a third queued; kill both runners.
        pg_start 2 "$CASE_DIR/slow.sh" "$CASE_DIR/slow2.sh" "$CASE_DIR/quick.sh"
        k1=$(pg_key "$CASE_DIR/slow.sh"); k2=$(pg_key "$CASE_DIR/slow2.sh")
        wait_for "$PG_DIR/$k1.wpid"; wait_for "$PG_DIR/$k2.wpid"
        wait_for "$pids/slow.sh.pid"; wait_for "$pids/slow2.sh.pid"
        kill -9 "$(cat "$PG_DIR/$k1.wpid")" "$(cat "$PG_DIR/$k2.wpid")" 2>/dev/null
        pg_gate "$CASE_DIR/slow.sh" >/dev/null 2>&1; a1=$?
        pg_gate "$CASE_DIR/slow2.sh" >/dev/null 2>&1; a2=$?
        pg_gate "$CASE_DIR/quick.sh" >/dev/null 2>&1; aq=$?
        # the orphaned gates outlive their killed runners; reap them here
        for f in "$pids/slow.sh.pid" "$pids/slow2.sh.pid"; do [ -s "$f" ] && pg_killtree "$(cat "$f")"; done
        pg_stop

        # B and C share a run.
        pg_start 2 "$CASE_DIR/sig.sh" "$CASE_DIR/quick.sh"
        pg_gate "$CASE_DIR/sig.sh" >/dev/null 2>&1; b=$?
        c_out=$(pg_gate "$CASE_DIR/quick.sh" 2>&1 >/dev/null); c=$?
        case "$c_out" in "--- "*) ;; *) c=99 ;; esac   # header only, nothing else
        pg_stop

        # D: a gate and its grandchild die with pg_stop.
        pg_start 2 "$CASE_DIR/tree.sh"
        wait_for "$pids/tree-sleep.pid"; wait_for "$pids/tree.pid"
        pg_stop
        sleep 1
        d=dead
        for f in "$pids/tree.pid" "$pids/tree-sleep.pid"; do
            if [ -s "$f" ] && kill -0 "$(cat "$f")" 2>/dev/null; then d=ALIVE; kill -9 "$(cat "$f")" 2>/dev/null; fi
        done
        echo "A1=$(nz $a1) A2=$(nz $a2) Aq=$(nz $aq) B=$(nz $b) C=$(nz $c) D=$d"
    ) >"$out" 2>&1 &
    local pid=$! n=0
    while kill -0 "$pid" 2>/dev/null && [ $n -lt 300 ]; do sleep 0.1; n=$((n + 1)); done
    if kill -0 "$pid" 2>/dev/null; then
        pg_killtree_local() { local p="$1" c; for c in $(ps -eo pid=,ppid= | while read -r a b; do [ "$b" = "$p" ] && echo "$a"; done); do pg_killtree_local "$c"; done; kill -9 "$p" 2>/dev/null; }
        pg_killtree_local "$pid"
        for i in "$pids"/*.pid; do [ -s "$i" ] && kill -9 "$(cat "$i")" 2>/dev/null; done
        echo "TIMEOUT (the runner hung)"
    else
        tail -1 "$out"
    fi
}

WANT="A1=nz A2=nz Aq=0 B=nz C=0 D=dead"
got=$(run_cases "$LIB")
if [ "$got" = "$WANT" ]; then ok "runner failure modes: killed runners FAIL and free their slots; signal exit is non-zero; empty capture + exit 0 passes; pg_stop leaves no process alive"; else bad "runner failure modes: wanted '$WANT', got '$got'"; fi

# mutant_lib <name> <sed expression> <expected substring of the wrong result>
mutant_lib() {
    local name="$1" expr="$2" want="$3" m="$WORK/mlib.$RANDOM.sh" r
    sed "$expr" "$LIB" >"$m"
    if cmp -s "$m" "$LIB"; then bad "runner mutant '$name' changed nothing, so it proves nothing"; return; fi
    r=$(run_cases "$m")
    if [ "$r" = "$WANT" ]; then bad "runner mutant '$name' was NOT detected"
    elif grep -qF -- "$want" <<<"$r"; then ok "runner mutant '$name' detected ($want)"
    else bad "runner mutant '$name' detected, but not as '$want': $r"; fi
}
mutant_lib "a runner with no result reads as passing" 's/return 1 # PG-DEAD-WRAPPER/return 0/' "A1=0"
mutant_lib "slots held by a missing .rc, not a live runner" 's/running=.*# PG-SLOTS/running=$(( $(find "$PG_DIR" -maxdepth 1 -name "*.wpid" | wc -l) - $(find "$PG_DIR" -maxdepth 1 -name "*.rc" | wc -l) ))/' "TIMEOUT"
mutant_lib "signal exit normalised to success" 's/rc=.* # PG-RC/rc=0 # PG-RC/' "B=0"
mutant_lib "empty capture read as failure" 's/rc=.*# PG-RCREAD/rc=$(cat "$PG_DIR\/$k.rc"); [ -s "$PG_DIR\/$k.out" ] || rc=1/' "C=nz"
mutant_lib "pg_stop SIGKILLs the scheduler, orphaning the tree" 's/pg_killtree "\$PG_SCHED_PID"/kill -9 "$PG_SCHED_PID"/' "D=ALIVE"

# ---------------------------------------------------------------------------
# 3. end to end: the real preflight.sh over a stub tree
# ---------------------------------------------------------------------------
E2E="$WORK/e2e"
mkdir -p "$E2E/scripts" "$WORK/bin"
cp "$PREFLIGHT" "$E2E/scripts/preflight.sh"
cp "$LIB" "$E2E/scripts/lib-parallel-gates.sh"
cp scripts/lib-bash32.sh "$E2E/scripts/lib-bash32.sh"
printf '#!/bin/sh\nexit 0\n' >"$WORK/bin/npx"; printf '#!/bin/sh\nexit 0\n' >"$WORK/bin/shellcheck"
chmod +x "$WORK/bin/npx" "$WORK/bin/shellcheck"
FAILERS="scripts/test-versioning.sh scripts/test-stale-issues.sh"
while IFS= read -r t; do
    [ "$t" = "scripts/test-preflight-wiring.sh" ] && continue
    name=$(basename "$t" .sh)
    case " $FAILERS " in *" $t "*) status=1 ;; *) status=0 ;; esac
    {
        echo '#!/usr/bin/env bash'
        # A tagged block with a pause in the middle: interleaving would split it.
        # BLOCK lines only outside the 3.2 pass (nested bash 3.x), so a failing set gate's
        # re-run adds no second block to the contiguity and completeness checks below.
        echo "nested=\$(bash -c 'echo \"\${BASH_VERSINFO[0]}\"')"
        echo "if [ \"\$nested\" != 3 ]; then for i in 1 2 3 4 5 6 7 8; do echo \"BLOCK:$name:\$i\"; [ \$i = 4 ] && sleep 0.3; done; fi"
        # what bash runs this gate, and what a nested `bash` is (the 3.2 pass's whole point)
        echo "echo \"SHIMCHECK:$name:self=\${BASH_VERSINFO[0]}:nested=\$nested\""
        echo "echo \"PASSFLAG:$name:\${PREFLIGHT_BASH32_PASS:-}\""
        # what python3 and jq resolve to: the readlink target of the PATH entry (empty when it is no symlink)
        echo "echo \"TOOLCHECK:$name:py=\$(readlink \"\$(command -v python3)\"):jq=\$(readlink \"\$(command -v jq)\")\""
        echo "exit $status"
    } >"$E2E/$t"
done <"$WORK/tests.txt"
# the wiring gate (this file) is a stub in the scratch tree as well
printf '#!/usr/bin/env bash\necho "BLOCK:test-preflight-wiring:1"\nexit 0\n' >"$E2E/scripts/test-preflight-wiring.sh"
(
    cd "$E2E" && git init -q . && git add -A
) >/dev/null 2>&1

run_e2e() { # <jobs> <outfile>
    ( cd "$E2E" && env -u PREFLIGHT_SHARD CI=true PATH="$WORK/bin:$PATH" PREFLIGHT_JOBS="$1" bash scripts/preflight.sh ) >"$2" 2>&1
    echo "$?" >"$2.rc"
}
run_e2e 4 "$WORK/e2e-par.out"
run_e2e 1 "$WORK/e2e-ser.out"

for mode in par ser; do
    out="$WORK/e2e-$mode.out"
    [ "$(cat "$out.rc")" != 0 ] && ok "[$mode] preflight exits non-zero when gates fail" || bad "[$mode] preflight exited 0 with two failing gates"
    listed=$(sed -n '/^preflight: failed gates:/,$p' "$out")
    for f in $FAILERS; do
        if grep -qF "($f)" <<<"$listed"; then ok "[$mode] failing gate named in the closing list: $f"; else bad "[$mode] failing gate NOT named in the closing list: $f"; fi
    done
    if ! grep -qF "(scripts/test-ownership-matchers.sh)" <<<"$listed"; then ok "[$mode] a passing gate is not in the failed list"; else bad "[$mode] a passing gate was listed as failed"; fi
    # contiguity: a BLOCK tag may form one run only
    runs=$(grep -oE 'BLOCK:[a-z0-9-]+' "$out" | uniq)
    dupes=$(printf '%s\n' "$runs" | sort | uniq -d)
    if [ -z "$dupes" ] && [ -n "$runs" ]; then ok "[$mode] each gate's output is one contiguous block"; else bad "[$mode] gate output interleaved or absent: $dupes"; fi
    # every block complete (8 lines each, stub tests only)
    short=$(grep -oE 'BLOCK:[a-z0-9-]+:[0-9]+' "$out" | cut -d: -f2 | sort | uniq -c | awk '$1 != 8 && $2 != "test-preflight-wiring" {print $2}')
    if [ -z "$short" ]; then ok "[$mode] every gate's captured output arrived whole"; else bad "[$mode] truncated or duplicated output: $short"; fi
done
if diff <(grep -E '^(PASS|FAIL|SKIP) ' "$WORK/e2e-par.out") <(grep -E '^(PASS|FAIL|SKIP) ' "$WORK/e2e-ser.out") >"$WORK/e2e.diff"; then
    ok "PREFLIGHT_JOBS=4 and PREFLIGHT_JOBS=1 print the same PASS/FAIL/SKIP lines in the same order"
else
    bad "parallel and serial runs differ: $(head -5 "$WORK/e2e.diff" | tr '\n' ' ')"
fi
if ( cd "$E2E" && env -u PREFLIGHT_SHARD CI=true PATH="$WORK/bin:$PATH" PREFLIGHT_JOBS=zero bash scripts/preflight.sh ) >/dev/null 2>"$WORK/e2e-bad.err"; then
    bad "a non-numeric PREFLIGHT_JOBS was accepted"
else
    grep -q 'PREFLIGHT_JOBS must be a positive integer' "$WORK/e2e-bad.err" && ok "a non-numeric PREFLIGHT_JOBS is refused with a message" || bad "bad PREFLIGHT_JOBS failed without the message"
fi

# ---------------------------------------------------------------------------
# 3b. test-poll-queue-eject.sh runs only its unmutated cases in the 3.2 pass (issue #690)
# ---------------------------------------------------------------------------
# It is the slowest gate and its mutants prove its own cases, which the plain run already
# ran. The pass sets PREFLIGHT_BASH32_PASS=1 and each mutant helper returns at once on it.
# Source-level: the first line of every helper carries the guard.
PQ="scripts/test-poll-queue-eject.sh"
pq_guard_missing() { # <file> -> names of helpers whose first body line is not the guard
    local f="$1" h second
    for h in ms_mutant t8_mutant mm_mutant bl_mutant unapplied; do
        second=$(grep -A1 -E "^${h}\(\) \{" "$f" | tail -1)
        case "$second" in *'PREFLIGHT_BASH32_PASS:-}" = 1 ] && return 0'*) ;; *) printf '%s ' "$h" ;; esac
    done
}
if [ -z "$(pq_guard_missing "$PQ")" ]; then ok "test-poll-queue-eject.sh: every mutant helper returns at once under PREFLIGHT_BASH32_PASS"; else bad "test-poll-queue-eject.sh: mutant helper(s) without the 3.2 pass guard: $(pq_guard_missing "$PQ")"; fi
sed '/^bl_mutant() {/{n;d;}' "$PQ" >"$WORK/m-pq.sh"
if cmp -s "$WORK/m-pq.sh" "$PQ"; then bad "poll-queue guard mutant changed nothing"; elif [ "$(pq_guard_missing "$WORK/m-pq.sh")" = "bl_mutant " ]; then ok "poll-queue guard mutant (bl_mutant unguarded) rejected"; else bad "poll-queue guard mutant not rejected as bl_mutant: '$(pq_guard_missing "$WORK/m-pq.sh")'"; fi

# ---------------------------------------------------------------------------
# 4. the bash 3.2 pass, end to end (issue #690)
# ---------------------------------------------------------------------------
# shellcheck source=scripts/lib-bash32.sh
. "$REPO_ROOT/scripts/lib-bash32.sh"
OLD_BASH=$(b32_find) || OLD_BASH=""

# e2e_variant <name> <preflight-file> <lib-file> <lib-bash32-file> [env...]: a copy of the stub
# tree running the given files once (4 slots); output in $WORK/v-<name>.out, status in .rc.
e2e_variant() {
    local name="$1" pf="$2" lib="$3" l32="$4" d="$WORK/v-$1"
    shift 4
    rm -rf "$d"
    cp -R "$E2E" "$d"
    cp "$pf" "$d/scripts/preflight.sh"
    cp "$lib" "$d/scripts/lib-parallel-gates.sh"
    cp "$l32" "$d/scripts/lib-bash32.sh"
    ( cd "$d" && env -u PREFLIGHT_SHARD CI=true PATH="$WORK/bin:$PATH" PREFLIGHT_JOBS=4 "$@" bash scripts/preflight.sh ) >"$WORK/v-$name.out" 2>&1
    echo "$?" >"$WORK/v-$name.rc"
}
# the SHIMCHECK line a gate printed inside the 3.2 pass's block for it, or the plain one
pass_shimcheck() { awk -v g="$2" '$0 == "--- 32:" g " ("  || index($0, "--- 32:" g " (") == 1 {f=1; next} /^--- /{f=0} f && /^SHIMCHECK:/ {print}' "$1"; }
pass_flagline() { awk -v g="$2" 'index($0, "--- 32:" g " (") == 1 {f=1; next} /^--- /{f=0} f && /^PASSFLAG:/ {print}' "$1"; }
plain_flagline() { awk -v g="$2" 'index($0, "--- " g " (") == 1 {f=1; next} /^--- /{f=0} f && /^PASSFLAG:/ {print}' "$1"; }
pass_toolcheck() { awk -v g="$2" 'index($0, "--- 32:" g " (") == 1 {f=1; next} /^--- /{f=0} f && /^TOOLCHECK:/ {print}' "$1"; }
plain_toolcheck() { awk -v g="$2" 'index($0, "--- " g " (") == 1 {f=1; next} /^--- /{f=0} f && /^TOOLCHECK:/ {print}' "$1"; }
plain_shimcheck() { awk -v g="$2" 'index($0, "--- " g " (") == 1 {f=1; next} /^--- /{f=0} f && /^SHIMCHECK:/ {print}' "$1"; }

if [ -n "$OLD_BASH" ]; then
    echo "  info old bash for the pass checks: $OLD_BASH ($("$OLD_BASH" -c 'echo "$BASH_VERSION"'))"
    # the e2e run above (par) already ran the pass over the stub tree
    out="$WORK/e2e-par.out"
    # (b) the pass runs the gate under the shim: stale-issues is a failing stub in the set
    G=scripts/test-stale-issues.sh
    nm=$(basename "$G" .sh)
    inpass=$(pass_shimcheck "$out" "$G")
    plain=$(plain_shimcheck "$out" "$G")
    case "$inpass" in
        *"SHIMCHECK:$nm:self="[4-9]*":nested=3") ok "[3.2 pass] the gate itself runs bash 4+ and its nested bash is 3.x: $inpass" ;;
        *) bad "[3.2 pass] wrong shells inside the pass block (wanted self 4+, nested 3): '${inpass:-nothing}'" ;;
    esac
    case "$plain" in
        *":nested=3") bad "[3.2 pass] the PLAIN run's nested bash is already 3.x ($plain), so the pass proves nothing" ;;
        *"SHIMCHECK:$nm:"*) ok "[3.2 pass] the plain run's nested bash is not 3.x: $plain" ;;
        *) bad "[3.2 pass] no SHIMCHECK line in the plain run's block for $G" ;;
    esac
    # (c) failure is named, a pass is not
    listed=$(sed -n '/^preflight: failed gates:/,$p' "$out")
    if grep -qF "bash 3.2 pass: $G" <<<"$listed"; then ok "[3.2 pass] a failing set gate is named in the closing summary as the 3.2 pass"; else bad "[3.2 pass] failing set gate not named as the 3.2 pass in the summary"; fi
    if ! grep -qF "bash 3.2 pass: scripts/test-claim-lifecycle.sh" <<<"$listed" && grep -q '^PASS  bash 3.2 pass: scripts/test-claim-lifecycle.sh' "$out"; then ok "[3.2 pass] a passing set gate prints PASS and is not in the failed list"; else bad "[3.2 pass] passing set gate misreported"; fi
    # A passing re-run prints its header and NOTHING else: the stub always prints SHIMCHECK, so one
    # inside the passing block means the whole output was printed.
    pblock=$(awk 'index($0,"--- 32:scripts/test-claim-lifecycle.sh (")==1{f=1;print;next} /^--- /{f=0} /^PASS  /{f=0} f' "$out")
    if [ "$(printf '%s\n' "$pblock" | grep -c .)" = 1 ] && grep -qE '^--- 32:scripts/test-claim-lifecycle.sh \([0-9?]+s\) ---$' <<<"$pblock"; then ok "[3.2 pass] a passing re-run prints its header line only"; else bad "[3.2 pass] a passing re-run printed its whole output or no header: '${pblock:-nothing}'"; fi
    # (b2) the pass flag a gate may read: set inside the pass block, absent in the plain run
    case "$(pass_flagline "$out" "$G")" in
        "PASSFLAG:$nm:1") ok "[3.2 pass] PREFLIGHT_BASH32_PASS=1 is set inside the pass block" ;;
        *) bad "[3.2 pass] PREFLIGHT_BASH32_PASS is not 1 inside the pass block: '$(pass_flagline "$out" "$G")'" ;;
    esac
    case "$(plain_flagline "$out" "$G")" in
        "PASSFLAG:$nm:") ok "[3.2 pass] PREFLIGHT_BASH32_PASS is unset in the plain run" ;;
        *) bad "[3.2 pass] PREFLIGHT_BASH32_PASS leaked into the plain run: '$(plain_flagline "$out" "$G")'" ;;
    esac
    # (b3) the stock python3 and jq reach the gate (issue #693). The expectation comes from the
    # real lib's own probe, so a machine without a usable stock copy checks the other side.
    want_py=""; want_jq=""
    b32_stock_ok /usr/bin/python3 -c 'import sys' && want_py=/usr/bin/python3
    b32_stock_ok /usr/bin/jq -n 1 && want_jq=/usr/bin/jq
    echo "  info stock tools usable here: python3='${want_py:-none}' jq='${want_jq:-none}'"
    printf '#!/bin/sh\nexit 1\n' >"$WORK/bad-python3"; chmod +x "$WORK/bad-python3"
    cp "$WORK/bad-python3" "$WORK/bad-jq"
    # tools_verdict <out> <py|jq> <want>: what the pass block's tool resolves to: stock (exactly the
    # usable stock copy <want>), linked (a /usr/bin or scratch-dir target that is not <want>: a link
    # the pass must not have made), path (anything else: the tool found on PATH, or no symlink), none.
    tools_verdict() {
        local line v
        line=$(pass_toolcheck "$1" "$G")
        [ -n "$line" ] || { echo none; return; }
        case "$2" in py) v=${line#*:py=}; v=${v%%:jq=*} ;; *) v=${line##*:jq=} ;; esac
        case "$v" in
            "$WORK/"*|/usr/bin/*) if [ -n "$3" ] && [ "$v" = "$3" ]; then echo stock; else echo linked; fi ;;
            *) echo path ;;
        esac
    }
    kind_for() { if [ -n "$1" ]; then echo stock; else echo path; fi; }  # a usable stock copy is linked; none, the PATH one is used
    if [ "$(tools_verdict "$out" py "$want_py")" = "$(kind_for "$want_py")" ] && [ "$(tools_verdict "$out" jq "$want_jq")" = "$(kind_for "$want_jq")" ]; then ok "[3.2 pass] the gate's python3 and jq are the stock copies inside the pass (or the PATH ones where no usable stock copy exists): $(pass_toolcheck "$out" "$G")"; else bad "[3.2 pass] wrong python3/jq inside the pass (wanted py=$(kind_for "$want_py") jq=$(kind_for "$want_jq")): '$(pass_toolcheck "$out" "$G")'"; fi
    # The plain run's PATH entries must not be the pass's shim links. A stock Mac's own PATH
    # may lead with /usr/bin (not a symlink, so empty here); a symlink to the stock copy would
    # mean the plain run went through a shim.
    plain_tools_verdict() { # <out file> -> stocklinked | clean | none
        case "$(plain_toolcheck "$1" "$G")" in
            "TOOLCHECK:$nm:py=/usr/bin/python3:"*|"TOOLCHECK:$nm:py="*":jq=/usr/bin/jq") echo stocklinked ;;
            "TOOLCHECK:$nm:"*) echo clean ;;
            *) echo none ;;
        esac
    }
    case "$(plain_tools_verdict "$out")" in
        stocklinked) bad "[3.2 pass] the PLAIN run resolves python3 or jq through a stock link ($(plain_toolcheck "$out" "$G")), so the pass proves nothing" ;;
        clean) ok "[3.2 pass] the plain run's python3 and jq are not stock links: $(plain_toolcheck "$out" "$G")" ;;
        *) bad "[3.2 pass] no TOOLCHECK line in the plain run's block for $G" ;;
    esac
    # mutant: the shim leads PATH for plain entries too. On a machine whose PATH has no stock tool
    # linked this proves nothing about python3/jq, but the same mutant also moves the plain nested
    # bash to 3.x, which the plain-side SHIMCHECK check above names; both are reported here.
    sed 's|^        \*) bash "\$1" ;;$|        *) ( PATH="$PG_SHIM:$PATH"; export PATH; bash "$1" ) ;;|' "$LIB" >"$WORK/mlib-plainshim.sh"
    if cmp -s "$WORK/mlib-plainshim.sh" "$LIB"; then bad "3.2 mutant 'shim on plain entries' changed nothing"; else
        e2e_variant plainshim "$PREFLIGHT" "$WORK/mlib-plainshim.sh" scripts/lib-bash32.sh
        if [ -z "$want_py$want_jq" ]; then echo "  SKIPPED  3.2 mutant 'shim on plain entries' (tool side): no usable stock tool here"
        elif [ "$(plain_tools_verdict "$WORK/v-plainshim.out")" = stocklinked ]; then ok "3.2 mutant 'shim on plain entries' detected by the plain TOOLCHECK predicate: $(plain_toolcheck "$WORK/v-plainshim.out" "$G")"; else bad "3.2 mutant 'shim on plain entries' was NOT detected by the plain TOOLCHECK predicate: $(plain_toolcheck "$WORK/v-plainshim.out" "$G")"; fi
        case "$(plain_shimcheck "$WORK/v-plainshim.out" "$G")" in
            *":nested=3") ok "3.2 mutant 'shim on plain entries' also detected by the plain SHIMCHECK: the plain nested bash is 3.x" ;;
            *) bad "3.2 mutant 'shim on plain entries' was NOT detected by the plain SHIMCHECK: $(plain_shimcheck "$WORK/v-plainshim.out" "$G")" ;;
        esac
    fi
    if [ -n "$want_py" ] && [ -n "$want_jq" ]; then
        if ! grep -q 'stock .* NOT used' "$out"; then ok "[3.2 pass] with both stock tools usable no 'not used' line is printed"; else bad "[3.2 pass] a 'not used' line was printed although both stock tools are usable"; fi
    fi
    tool_mutant() { # <label> <py|jq> <sed expr on lib-bash32.sh>
        local m="$WORK/ml-$1.sh" got
        sed "$3" scripts/lib-bash32.sh >"$m"
        if cmp -s "$m" scripts/lib-bash32.sh; then bad "3.2 mutant '$1' changed nothing"; return; fi
        e2e_variant "tm-$2" "$PREFLIGHT" "$LIB" "$m"
        got=$(pass_toolcheck "$WORK/v-tm-$2.out" "$G")
        if [ "$2" = py ]; then
            [ -n "$want_py" ] || { echo "  SKIPPED  3.2 mutant '$1': no usable stock python3 here, so dropping its link changes nothing"; return; }
            case "$got" in "TOOLCHECK:$nm:py=$want_py:"*) bad "3.2 mutant '$1' was NOT detected: $got" ;; *) ok "3.2 mutant '$1' detected: the pass block no longer gets the stock python3 ($got)" ;; esac
        else
            [ -n "$want_jq" ] || { echo "  SKIPPED  3.2 mutant '$1': no usable stock jq here, so dropping its link changes nothing"; return; }
            case "$got" in *":jq=$want_jq") bad "3.2 mutant '$1' was NOT detected: $got" ;; *) ok "3.2 mutant '$1' detected: the pass block no longer gets the stock jq ($got)" ;; esac
        fi
    }
    tool_mutant "python3 link dropped" py '/b32_link_stock "\$1" python3/d'
    tool_mutant "jq link dropped" jq '/b32_link_stock "\$1" jq/d'
    # a stock tool that is unavailable (a test-only override of the probed paths) or runs and fails:
    # the pass still runs, links nothing for it, and prints one visible line for it alone
    e2e_variant nopy "$PREFLIGHT" "$LIB" scripts/lib-bash32.sh B32_STOCK_PYTHON3="$WORK/no-such-python3"
    e2e_variant nojq "$PREFLIGHT" "$LIB" scripts/lib-bash32.sh B32_STOCK_JQ="$WORK/no-such-jq"
    e2e_variant badpy "$PREFLIGHT" "$LIB" scripts/lib-bash32.sh B32_STOCK_PYTHON3="$WORK/bad-python3"
    e2e_variant badjq "$PREFLIGHT" "$LIB" scripts/lib-bash32.sh B32_STOCK_JQ="$WORK/bad-jq"
    for v in nopy nojq badpy badjq; do
        case "$v" in nojq|badjq) miss=jq; keep=python3 ;; *) miss=python3; keep=jq ;; esac
        vo="$WORK/v-$v.out"
        if [ "$(grep -c "^bash 3.2 pass: stock $miss NOT used" "$vo")" = 1 ] && ! grep -q "^bash 3.2 pass: stock $keep NOT used" "$vo"; then ok "[$v] one visible 'stock $miss NOT used' line, none for $keep"; else bad "[$v] expected exactly one 'stock $miss NOT used' line and none for $keep: $(grep 'NOT used' "$vo" | tr '\n' '|')"; fi
        if grep -q '^PASS  bash 3.2 pass: scripts/test-claim-lifecycle.sh' "$vo"; then ok "[$v] the pass still runs with a stock tool unavailable"; else bad "[$v] the pass did not run with a stock tool unavailable"; fi
        tl=$(pass_toolcheck "$vo" "$G")
        if [ "$miss" = python3 ]; then exp_p=path; exp_j=$(kind_for "$want_jq"); else exp_p=$(kind_for "$want_py"); exp_j=path; fi
        if [ "$(tools_verdict "$vo" py "$want_py")" = "$exp_p" ] && [ "$(tools_verdict "$vo" jq "$want_jq")" = "$exp_j" ]; then ok "[$v] the PATH $miss is used and $keep is as usual (a link to an absent tool is not observed here; only badpy and badjq prove nothing is linked): $tl"; else bad "[$v] wrong tools with $miss unusable (wanted py=$exp_p jq=$exp_j): $tl"; fi
    done
    # mutant: the 'not used' line is not printed
    sed '/B32_NOTUSED:-}" \]; then printf/d' "$PREFLIGHT" >"$WORK/mpf-nonotice.sh"
    if cmp -s "$WORK/mpf-nonotice.sh" "$PREFLIGHT"; then bad "3.2 mutant 'not-used line dropped' changed nothing"; else
        e2e_variant nonotice "$WORK/mpf-nonotice.sh" "$LIB" scripts/lib-bash32.sh B32_STOCK_JQ="$WORK/no-such-jq"
        if grep -q 'NOT used' "$WORK/v-nonotice.out"; then bad "3.2 mutant 'not-used line dropped' was NOT detected"; else ok "3.2 mutant 'not-used line dropped' detected: the visible line is gone"; fi
    fi
    # mutant: whatever the probe says, the stock tool is linked (the override path stands in)
    sed 's|^    if b32_stock_ok "\$p" "\$@"; then$|    if true; then|' scripts/lib-bash32.sh >"$WORK/ml-alwayslink.sh"
    if cmp -s "$WORK/ml-alwayslink.sh" scripts/lib-bash32.sh; then bad "3.2 mutant 'always link' changed nothing"; else
        e2e_variant alwayslink "$PREFLIGHT" "$LIB" "$WORK/ml-alwayslink.sh" B32_STOCK_PYTHON3="$WORK/bad-python3" B32_STOCK_JQ="$WORK/bad-jq"
        if [ "$(tools_verdict "$WORK/v-alwayslink.out" py "$want_py")" = linked ] && [ "$(tools_verdict "$WORK/v-alwayslink.out" jq "$want_jq")" = linked ]; then ok "3.2 mutant 'always link' detected by the same predicate: both unusable overrides are linked ($(pass_toolcheck "$WORK/v-alwayslink.out" "$G"))"; else bad "3.2 mutant 'always link' was NOT detected: $(pass_toolcheck "$WORK/v-alwayslink.out" "$G")"; fi
    fi
    # mutant: a tool whose probe fails is linked anyway AND still reported as not used
    sed 's|^    else$|    else ln -s "$p" "$d/$n"|' scripts/lib-bash32.sh >"$WORK/ml-linkfail.sh"
    if cmp -s "$WORK/ml-linkfail.sh" scripts/lib-bash32.sh; then bad "3.2 mutant 'linked despite failing probe' changed nothing"; else
        e2e_variant linkfail "$PREFLIGHT" "$LIB" "$WORK/ml-linkfail.sh" B32_STOCK_PYTHON3="$WORK/bad-python3" B32_STOCK_JQ="$WORK/bad-jq"
        lf="$WORK/v-linkfail.out"
        if grep -q '^bash 3.2 pass: stock jq NOT used' "$lf" && [ "$(tools_verdict "$lf" py "$want_py")" = linked ] && [ "$(tools_verdict "$lf" jq "$want_jq")" = linked ]; then ok "3.2 mutant 'linked despite failing probe' detected: the NOT used line is printed yet both failing tools are linked"; else bad "3.2 mutant 'linked despite failing probe' was NOT detected: $(pass_toolcheck "$lf" "$G")"; fi
    fi
    # no usable stock tool at all (the macOS releases without /usr/bin/jq): any PATH tool is accepted,
    # a relative symlink standing in for it so that the check cannot match /usr/bin or the scratch dir
    mkdir -p "$WORK/pathbin" "$WORK/pathreal"
    for t in python3 jq; do printf '#!/bin/sh\nexit 0\n' >"$WORK/pathreal/$t"; chmod +x "$WORK/pathreal/$t"; ln -s "../pathreal/$t" "$WORK/pathbin/$t"; done
    e2e_variant nostock "$PREFLIGHT" "$LIB" scripts/lib-bash32.sh PATH="$WORK/pathbin:$WORK/bin:$PATH" B32_STOCK_PYTHON3="$WORK/no-such-python3" B32_STOCK_JQ="$WORK/no-such-jq"
    ns="$WORK/v-nostock.out"
    if [ "$(tools_verdict "$ns" py "")" = path ] && [ "$(tools_verdict "$ns" jq "")" = path ] && [ "$(grep -c '^bash 3.2 pass: stock .* NOT used' "$ns")" = 2 ]; then ok "[nostock] with no usable stock tool the PATH python3 and jq are used and two 'NOT used' lines are printed (a link to an absent tool is not observed here):$(pass_toolcheck "$ns" "$G")"; else bad "[nostock] wrong tools or lines with no usable stock tool: $(pass_toolcheck "$ns" "$G")"; fi
    # mutant: the probe does not run the tool, so one that fails is linked anyway
    sed 's|^    "\$p" "\$@" >/dev/null 2>&1 </dev/null$|    true|' scripts/lib-bash32.sh >"$WORK/ml-noprobe.sh"
    if cmp -s "$WORK/ml-noprobe.sh" scripts/lib-bash32.sh; then bad "3.2 mutant 'probe not run' changed nothing"; else
        e2e_variant noprobe "$PREFLIGHT" "$LIB" "$WORK/ml-noprobe.sh" B32_STOCK_PYTHON3="$WORK/bad-python3"
        if grep -q 'stock python3 NOT used' "$WORK/v-noprobe.out"; then bad "3.2 mutant 'probe not run' was NOT detected"; else ok "3.2 mutant 'probe not run' detected: a stock python3 that fails is linked"; fi
    fi
    # The Command Line Tools guard (d1). NO case here may run /usr/bin/python3 unless the real,
    # guarded probe has already accepted it on this machine (want_py above): the mutants below strip
    # the guard and would otherwise run the install stub on a Mac without Xcode. The stubs stand in
    # for xcode-select (B32_XCODE_SELECT) and never are the real one.
    if [ "$(uname -s)" = Darwin ] && [ -n "$want_py" ]; then
        mkdir -p "$WORK/xs-good/usr/bin" "$WORK/xs-empty"
        printf '#!/bin/sh\nexit 0\n' >"$WORK/xs-good/usr/bin/python3"; chmod +x "$WORK/xs-good/usr/bin/python3"
        printf '#!/bin/sh\nexit 1\n' >"$WORK/xs-fail"
        printf '#!/bin/sh\necho "%s"\n' "$WORK/xs-empty" >"$WORK/xs-print-empty"
        printf '#!/bin/sh\necho "%s"\n' "$WORK/xs-good" >"$WORK/xs-print-good"
        chmod +x "$WORK/xs-fail" "$WORK/xs-print-empty" "$WORK/xs-print-good"
        if ( B32_XCODE_SELECT="$WORK/xs-fail" b32_stock_ok /usr/bin/python3 -c 'import sys' ); then bad "[stock probe] /usr/bin/python3 was accepted although xcode-select fails"; else ok "[stock probe] /usr/bin/python3 is refused when xcode-select fails"; fi
        if ( B32_XCODE_SELECT="$WORK/xs-print-empty" b32_stock_ok /usr/bin/python3 -c 'import sys' ); then bad "[stock probe] /usr/bin/python3 was accepted although the printed directory has no usr/bin/python3"; else ok "[stock probe] /usr/bin/python3 is refused when the printed directory has no usr/bin/python3"; fi
        if ( B32_XCODE_SELECT="$WORK/xs-print-good" b32_stock_ok /usr/bin/python3 -c 'import sys' ); then ok "[stock probe] /usr/bin/python3 is accepted when the printed directory holds an executable usr/bin/python3"; else bad "[stock probe] /usr/bin/python3 was refused although the printed directory holds usr/bin/python3"; fi
        e2e_variant xsempty "$PREFLIGHT" "$LIB" scripts/lib-bash32.sh B32_XCODE_SELECT="$WORK/xs-print-empty"
        xo="$WORK/v-xsempty.out"
        if [ "$(tools_verdict "$xo" py "$want_py")" = path ] && [ "$(tools_verdict "$xo" jq "$want_jq")" = "$(kind_for "$want_jq")" ] && [ "$(grep -c '^bash 3.2 pass: stock python3 NOT used' "$xo")" = 1 ] && grep -q '^PASS  bash 3.2 pass: scripts/test-claim-lifecycle.sh' "$xo"; then ok "[xs-empty] python3 is not linked, one 'NOT used' line is printed, jq is as usual, the pass runs"; else bad "[xs-empty] wrong tools, missing 'stock python3 NOT used' line, or the pass did not run: $(pass_toolcheck "$xo" "$G")"; fi
        xs_mutant() { # <label> <sed expr>: the mutant accepts a directory with no usr/bin/python3
            local m="$WORK/ml-xs.$RANDOM.sh"
            sed "$2" scripts/lib-bash32.sh >"$m"
            # shellcheck disable=SC1090  # the mutant copy is generated into $WORK
            if cmp -s "$m" scripts/lib-bash32.sh; then bad "3.2 mutant '$1' changed nothing"; elif ( . "$m"; B32_XCODE_SELECT="$WORK/xs-print-empty" b32_stock_ok /usr/bin/python3 -c 'import sys' ); then ok "3.2 mutant '$1' detected: a directory with no usr/bin/python3 is accepted"; else bad "3.2 mutant '$1' was NOT detected"; fi
        }
        xs_mutant "xcode-select guard dropped" 's|^\( *\)/usr/bin/python3) d=.*$|\1/usr/bin/python3) : ;;|'
        xs_mutant "printed directory not checked" 's| \&\& \[ -x "\$d/usr/bin/python3" \]||'
    else
        echo "  SKIPPED  the xcode-select guard cases and their mutants: not macOS, or no usable /usr/bin/python3 here (they would run the install stub, so they never run unguarded)"
    fi
    # mutant: the whole output of a passing 3.2 re-run is printed again
    sed '/32:\*) \[ "\$rc" -eq 0 \] && return 0/d' "$LIB" >"$WORK/mlib-loud.sh"
    if cmp -s "$WORK/mlib-loud.sh" "$LIB"; then bad "3.2 mutant 'passing re-run printed whole' changed nothing"; else
        e2e_variant loud "$PREFLIGHT" "$WORK/mlib-loud.sh" scripts/lib-bash32.sh
        if [ -n "$(awk 'index($0,"--- 32:scripts/test-claim-lifecycle.sh (")==1{f=1;next} /^--- /{f=0} f && /^SHIMCHECK:/' "$WORK/v-loud.out")" ]; then ok "3.2 mutant 'passing re-run printed whole' detected: its SHIMCHECK line shows"; else bad "3.2 mutant 'passing re-run printed whole' was NOT detected"; fi
    fi
    # mutant: the pass flag no longer exported
    sed 's/PREFLIGHT_BASH32_PASS=1; export PREFLIGHT_BASH32_PASS; //' "$LIB" >"$WORK/mlib-noflag.sh"
    if cmp -s "$WORK/mlib-noflag.sh" "$LIB"; then bad "3.2 mutant 'pass flag dropped' changed nothing"; else
        e2e_variant noflag "$PREFLIGHT" "$WORK/mlib-noflag.sh" scripts/lib-bash32.sh
        case "$(pass_flagline "$WORK/v-noflag.out" "$G")" in
            "PASSFLAG:$nm:1") bad "3.2 mutant 'pass flag dropped' was NOT detected" ;;
            "PASSFLAG:"*) ok "3.2 mutant 'pass flag dropped' detected: the pass block no longer carries it" ;;
            *) bad "3.2 mutant 'pass flag dropped': no PASSFLAG line to judge" ;;
        esac
    fi
    [ "$(cat "$out.rc")" != 0 ] || bad "[3.2 pass] preflight exited 0 over failing stubs"

    # mutant: the shim PATH prefix dropped from the lib -> the nested bash is no longer 3.x
    sed 's|PATH="\$PG_SHIM:\$PATH"; export PATH; ||' "$LIB" >"$WORK/mlib-noshim.sh"
    if cmp -s "$WORK/mlib-noshim.sh" "$LIB"; then bad "3.2 mutant 'no shim prefix' changed nothing"; else
        e2e_variant noshim "$PREFLIGHT" "$WORK/mlib-noshim.sh" scripts/lib-bash32.sh
        case "$(pass_shimcheck "$WORK/v-noshim.out" "$G")" in
            *":nested=3") bad "3.2 mutant 'shim prefix dropped' was NOT detected (the nested bash is still 3.x)" ;;
            *"SHIMCHECK:"*) ok "3.2 mutant 'shim prefix dropped' detected: the pass block's nested bash is no longer 3.x" ;;
            *) bad "3.2 mutant 'shim prefix dropped': no SHIMCHECK line to judge" ;;
        esac
    fi
    # mutant: a failure in the pass is recorded as a pass
    sed 's|failed "bash 3.2 pass: \$g"|pass "bash 3.2 pass: $g"|' "$PREFLIGHT" >"$WORK/mpf-quiet.sh"
    if cmp -s "$WORK/mpf-quiet.sh" "$PREFLIGHT"; then bad "3.2 mutant 'failure not recorded' changed nothing"; else
        e2e_variant quiet "$WORK/mpf-quiet.sh" "$LIB" scripts/lib-bash32.sh
        if grep -qF "bash 3.2 pass: $G" < <(sed -n '/^preflight: failed gates:/,$p' "$WORK/v-quiet.out"); then bad "3.2 mutant 'failure not recorded' was NOT detected"; else ok "3.2 mutant 'failure not recorded' detected: the set gate is no longer named as the 3.2 pass"; fi
    fi

    # (d) the early stop, run by the old bash itself
    stop_out="$WORK/stop.out"
    ( cd "$E2E" && env -u PREFLIGHT_SHARD "$OLD_BASH" scripts/preflight.sh ) >"$stop_out" 2>&1
    stop_rc=$?
    if [ "$stop_rc" != 0 ] && [ "$(grep -c . "$stop_out")" = 1 ] && grep -qF 'needs bash 4 or newer' "$stop_out" && grep -qF 'brew install bash' "$stop_out"; then ok "[early stop] preflight under $OLD_BASH prints one line naming bash 4 and Homebrew, and exits $stop_rc"; else bad "[early stop] wrong refusal under the old bash (rc=$stop_rc): $(head -3 "$stop_out" | tr '\n' '|')"; fi
    # mutant: the check weakened so 3.2 passes it. Watchdog: the run goes on under 3.2.
    sed 's/\[ "\${BASH_VERSINFO\[0\]}" -lt 4 \]/[ "${BASH_VERSINFO[0]}" -lt 2 ]/' "$PREFLIGHT" >"$WORK/mpf-nostop.sh"
    if cmp -s "$WORK/mpf-nostop.sh" "$PREFLIGHT"; then bad "early-stop mutant changed nothing"; else
        rm -rf "$WORK/v-nostop"; cp -R "$E2E" "$WORK/v-nostop"; cp "$WORK/mpf-nostop.sh" "$WORK/v-nostop/scripts/preflight.sh"
        ( cd "$WORK/v-nostop" && env -u PREFLIGHT_SHARD CI=true PATH="$WORK/bin:$PATH" PREFLIGHT_JOBS=2 "$OLD_BASH" scripts/preflight.sh ) >"$WORK/v-nostop.out" 2>&1 </dev/null &
        mpid=$!
        n=0
        while kill -0 "$mpid" 2>/dev/null && [ "$n" -lt 400 ]; do sleep 0.1; n=$((n + 1)); done
        if kill -0 "$mpid" 2>/dev/null; then kill -9 "$mpid" 2>/dev/null; fi
        wait "$mpid" 2>/dev/null
        if grep -qF 'needs bash 4 or newer' "$WORK/v-nostop.out"; then bad "early-stop mutant (check weakened) was NOT detected"; else ok "early-stop mutant (check weakened) detected: the old bash is no longer refused"; fi
    fi
else
    echo "  SKIPPED  no bash older than 4 on this machine: the shim, failure-naming and early-stop checks of section 4 did not run (CI's ubuntu runner has none)"
fi

# (e) no old bash: the pass says SKIPPED once and launches nothing. A lib-bash32.sh stub whose
# finder fails stands in for CI's machine, so this runs everywhere.
printf '%s\n' 'b32_find() { return 1; }' 'b32_shim() { return 1; }' >"$WORK/lib-bash32-none.sh"
e2e_variant none "$PREFLIGHT" "$LIB" "$WORK/lib-bash32-none.sh"
nskip=$(grep -c '^SKIP  bash 3.2 pass: SKIPPED' "$WORK/v-none.out")
if [ "$nskip" = 1 ] && ! grep -q '^--- 32:' "$WORK/v-none.out" && ! grep -q 'PASS  bash 3.2 pass' "$WORK/v-none.out"; then ok "[no old bash] one SKIPPED line, no 3.2 entry launched or collected"; else bad "[no old bash] expected one SKIPPED line and no 3.2 entries (skips=$nskip)"; fi
if ! grep -q 'bash 3.2 pass' < <(sed -n '/^preflight: failed gates:/,$p' "$WORK/v-none.out"); then ok "[no old bash] the skipped pass is not a failure"; else bad "[no old bash] the skipped pass was reported as failed"; fi

echo
echo "test-preflight-wiring: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
