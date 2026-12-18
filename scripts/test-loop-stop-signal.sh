#!/usr/bin/env bash
# test-loop-stop-signal.sh — executes skills/dispatch-ready-tick/scripts/loop-stop-signal.sh, the stop
# signal a loop driver reads, and pins the prose that points at it (issue #766, updated for #775).
#
# THE BUG. dispatch-ready §7 ended a drain by cancelling its driver: no further ScheduleWakeup,
# CronDelete. omp's /loop has neither: it re-submits after every yield, `5m` is a duration bound,
# the model cannot turn loop mode off, and only a count, a duration, a second /loop or `--until '<cmd>'` ends
# it. A drained queue ticked forever. The fix records what §7 decided in an untracked marker under
# the checkout's git dir and gives external drivers / `--until` a read-only `check` whose exit status is
# omp's / drain-loop.sh's verdict (0 halts, 1 continues, anything above 1 stops with an error).
#
# WHAT THIS GATE PINS, by running the script against scratch repositories (no gh, no network, no
# real harness, no omp):
#   1. every one of the four terminal states records and then reads as terminal (exit 0), the
#      marker sits under the git dir and is never tracked or listed by git status;
#   2. `record` takes exactly the four states and writes nothing for anything else;
#   3. `clear` (every tick's first act) removes a marker and a leftover temp file, is idempotent,
#      and a cleared checkout reads as continue (exit 1): that is what a non-terminal tick leaves;
#   4. FAIL CLOSED. A marker that is damaged in any of the ways case_damaged lists, or is not a regular file, or is
#      unreadable, or belongs to another checkout, or is dated in the future, exits 3 and NEVER 0:
#      omp reads 3 as a broken condition and stops with an error, which is the deliberate choice
#      over exit 1 (an endless loop that hides a writer bug) and exit 0 (a false "drained").
#      A stale marker (older than --max-age) is the ordinary "not a verdict on this drain" and
#      exits 1. Outside a git checkout, or with no git on PATH, every subcommand exits 3 and never
#      0: a condition that cannot run is an error, not "drained";
#      EVERY exit-3 BRANCH is reached by a case and has a mutant that silences it. case_exit3 holds: clear over a directory, record over a directory (which `mv -f` used to
#      "succeed" at by moving the temp file INTO it), an unwritable git dir, a failing and a lying
#      rename, an empty cksum key, an empty git-path, and an unreadable clock in record and check,
#      and `command`'s unresolvable script directory; case_cannot_run holds not-a-checkout and no
#      git, case_damaged every damaged and future-dated marker. No exit-3 branch is left untested;
#   5. two checkouts, a subdirectory of one, and a linked worktree of one never share a marker, and
#      a marker copied between checkouts is rejected;
#   6. `check --pace S` sleeps only when it answers "continue", never before a terminal answer or
#      an error, and rejects a value above 25 (omp's condition deadline is 30 s by default) or a
#      non-number rather than clamping it;
#   7. `command` prints the exact `/loop … --until '…' /skill:dispatch-ready-tick` line, the part inside
#      the single quotes runs as printed, and a path that could break either quoting layer is
#      refused (exit 64) rather than escaped;
#   8. the prose: dispatch-ready-tick SKILL.md's tick-start and §7 record steps, work-ready SKILL.md's
#      loop tiers and omp command guidance, HARNESS-PORTABILITY.md row 11's evidenced tier rows per
#      supported harness, and the README.
#      dispatch-ready-tick §7's own wording is pinned verbatim by test-drain-terminal-states.sh's canon;
#      this section reads only that the pieces this script needs exist.
#
# MUTATION-PROVEN. Each fail-closed rule has an in-memory mutant of the script (a sed on a scratch
# copy, checked to have applied) that must redden ITS case. A mutant runs ONLY its named case, never
# the whole suite: that is what keeps the gate at a few seconds, after the 30-minute CI job timeout
# was nearly reached on 2026-12-16 by suites that reran everything per mutant.
#
# CONCURRENCY. Every case works in its own `mktemp -d` under one scratch root, with a private HOME
# and no global git config, so it is safe beside every other gate (#567). It never touches the real
# checkout's git state.
set -uo pipefail
export LC_ALL=C

REPO_ROOT="$(git rev-parse --show-toplevel 2>/dev/null)"
[ -z "$REPO_ROOT" ] && { echo "test-loop-stop-signal: not in a git repo" >&2; exit 1; }
SCRIPT="$REPO_ROOT/skills/dispatch-ready-tick/scripts/loop-stop-signal.sh"
SKILL="$REPO_ROOT/skills/dispatch-ready-tick/SKILL.md"
WORK_READY="$REPO_ROOT/skills/work-ready/SKILL.md"
HARNESS="$REPO_ROOT/docs/HARNESS-PORTABILITY.md"
README="$REPO_ROOT/README.md"
[ -f "$SCRIPT" ] || { echo "test-loop-stop-signal: missing $SCRIPT" >&2; exit 1; }

WORK="$(mktemp -d "${TMPDIR:-/tmp}/loop-stop-signal.XXXXXX")" || exit 1
trap 'chmod -R u+rwx "$WORK" 2>/dev/null; rm -rf "$WORK"' EXIT
export HOME="$WORK/home"
mkdir -p "$HOME"
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.invalid GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.invalid
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE
# Nothing under $WORK may find a repository above it.
export GIT_CEILING_DIRECTORIES="$WORK"

fails=0
asserts=0
case_fails=0
ok()  { asserts=$((asserts + 1)); echo "  ok    $1"; }
bad() { asserts=$((asserts + 1)); case_fails=$((case_fails + 1)); fails=$((fails + 1)); echo "  FAIL  $1" >&2; }
expect_eq() { # got want label
    if [ "$1" = "$2" ]; then ok "$3"; else bad "$3 (got '$1', want '$2')"; fi
}
section() { echo "-- $1"; }

# Called inside $(…), so a counter would not survive the subshell: mktemp names it.
mk_repo() { # prints a fresh repo path
    local d
    d=$(mktemp -d "$WORK/r.XXXXXX") && git -C "$d" init -q . >/dev/null 2>&1
    printf '%s\n' "$d"
}
# run <script> <dir> <args…>: sets rc and out (stdout and stderr), runs from <dir> with the PATH bash.
run() {
    local s="$1" d="$2"
    shift 2
    out=$(cd "$d" && bash "$s" "$@" 2>&1)
    rc=$?
}
marker_of() { ls "$1"/.git/dispatch-ready-loop-stop-* 2>/dev/null | head -1; }
now() { date +%s; }

# ---- cases: each takes the script under test and reports through ok/bad ------------------

case_record_states() {
    local s="$1" st r m
    for st in COMPLETE DEFERRED STALLED DEGRADED; do
        r=$(mk_repo)
        run "$s" "$r" record "$st"
        expect_eq "$rc" 0 "record $st exits 0"
        run "$s" "$r" check
        expect_eq "$rc" 0 "check after record $st exits 0 (terminal)"
        m=$(marker_of "$r")
        if [ -n "$m" ] && [ "$(sed -n 2p "$m")" = "state=$st" ] && [ "$(sed -n 4p "$m")" = "top=$(cd "$r" && pwd -P)" ]; then
            ok "the $st marker sits under the git dir and records its state and checkout"
        else bad "the $st marker is missing or wrong (marker='$m')"; fi
        expect_eq "$(git -C "$r" status --porcelain 2>&1)" "" "the $st marker is invisible to git status"
        expect_eq "$(git -C "$r" ls-files 2>&1)" "" "the $st marker is never tracked"
    done
}

case_record_bad_state() {
    local s="$1" st r
    for st in "" complete COMPLETEX SUSPECTED "COMPLETE " "COMPLETE
DEFERRED"; do
        r=$(mk_repo)
        run "$s" "$r" record "$st"
        expect_eq "$rc" 64 "record '$(printf '%s' "$st" | tr '\n' '|')' is a usage error (64)"
        expect_eq "$(marker_of "$r")" "" "and writes no marker"
    done
    r=$(mk_repo)
    run "$s" "$r" record
    expect_eq "$rc" 64 "record with no state exits 64"
    run "$s" "$r" record COMPLETE STALLED
    expect_eq "$rc" 64 "record with two states exits 64"
    expect_eq "$(marker_of "$r")" "" "neither wrote a marker"
}

case_clear() {
    local s="$1" r m
    r=$(mk_repo)
    run "$s" "$r" clear
    expect_eq "$rc" 0 "clear with no marker exits 0"
    run "$s" "$r" record COMPLETE
    run "$s" "$r" clear
    expect_eq "$rc" 0 "clear exits 0"
    expect_eq "$(marker_of "$r")" "" "clear removed the marker"
    run "$s" "$r" check
    expect_eq "$rc" 1 "a cleared checkout reads as continue (1)"
    run "$s" "$r" record STALLED
    m=$(marker_of "$r")
    : >"$m.tmp.4242"
    run "$s" "$r" clear
    expect_eq "$(ls "$r"/.git/dispatch-ready-loop-stop-* 2>/dev/null)" "" "clear also removed a leftover temp file"
}

case_nonterminal_tick() {
    local s="$1" r
    r=$(mk_repo)
    run "$s" "$r" record COMPLETE
    run "$s" "$r" clear
    run "$s" "$r" check
    expect_eq "$rc" 1 "a tick that begins with clear and records nothing leaves continue (1)"
    run "$s" "$r" record COMPLETE
    run "$s" "$r" check
    expect_eq "$rc" 0 "and the next terminal tick records again (0)"
}

case_absent() {
    local s="$1" r
    r=$(mk_repo)
    run "$s" "$r" check
    expect_eq "$rc" 1 "no marker: continue (1)"
}

# write_marker <repo> <content…>: replace the repo's marker body with the given printf lines.
write_marker() {
    local r="$1" m
    shift
    run "$SCRIPT" "$r" record COMPLETE
    m=$(marker_of "$r")
    rm -f "$m"
    printf '%s\n' "$@" >"$m"
}

case_damaged() {
    local s="$1" r m top t i name l1 l2 l3 l4 l5 l6
    local H="dispatch-ready-loop-stop v1"
    r=$(mk_repo)
    top=$(cd "$r" && pwd -P)
    t=$(now)
    i=0
    # name|line1|line2|line3|line4|line5…  (empty field skips)
    while IFS='|' read -r name l1 l2 l3 l4 l5 l6; do
        [ -n "$name" ] || continue
        i=$((i + 1))
        write_marker "$r" "$l1" "$l2" "$l3" "$l4" "$l5"
        [ -z "$l6" ] || printf '%s\n' "$l6" >>"$(marker_of "$r")"
        run "$s" "$r" check
        if [ "$rc" = 3 ]; then ok "damaged ($name) exits 3, the loop stops with an error"
        elif [ "$rc" = 0 ]; then bad "damaged ($name) read as TERMINAL (0)"
        else bad "damaged ($name) exited $rc, want 3"; fi
    done <<EOF
wrong header|dispatch-ready-loop-stop v2|state=COMPLETE|at=$t|top=$top|end
unknown state|$H|state=SUSPECTED|at=$t|top=$top|end
lowercase state|$H|state=complete|at=$t|top=$top|end
no state key|$H|COMPLETE|at=$t|top=$top|end
at not a number|$H|state=COMPLETE|at=abc|top=$top|end
at empty|$H|state=COMPLETE|at=|top=$top|end
at too long|$H|state=COMPLETE|at=1234567890123|top=$top|end
at negative|$H|state=COMPLETE|at=-5|top=$top|end
no at key|$H|state=COMPLETE|time=$t|top=$top|end
another checkout|$H|state=COMPLETE|at=$t|top=/somewhere/else|end
truncated before end|$H|state=COMPLETE|at=$t|top=$top|
no end line|$H|state=COMPLETE|at=$t|top=$top|stop
extra line after end|$H|state=COMPLETE|at=$t|top=$top|end|extra
CRLF header|$H$(printf '\r')|state=COMPLETE|at=$t|top=$top|end
state with trailing text|$H|state=COMPLETE and more|at=$t|top=$top|end
future by an hour|$H|state=COMPLETE|at=$((t + 3600))|top=$top|end
EOF
    # An empty file, a one-line file, and binary junk.
    m=$(marker_of "$r")
    : >"$m"
    run "$s" "$r" check
    expect_eq "$rc" 3 "damaged (empty file) exits 3"
    printf 'dispatch-ready-loop-stop v1\n' >"$m"
    run "$s" "$r" check
    expect_eq "$rc" 3 "damaged (header only) exits 3"
    head -c 64 /dev/urandom >"$m" 2>/dev/null
    run "$s" "$r" check
    if [ "$rc" = 3 ]; then ok "damaged (binary junk) exits 3"; else bad "damaged (binary junk) exited $rc, want 3"; fi
    # Not a regular file: a directory, and a symlink to a perfectly good marker.
    rm -f "$m"
    mkdir "$m"
    run "$s" "$r" check
    expect_eq "$rc" 3 "damaged (a directory where the marker goes) exits 3"
    rmdir "$m"
    run "$s" "$r" record COMPLETE
    local real="$WORK/real-marker-$i"
    cp "$m" "$real"
    rm -f "$m"
    ln -s "$real" "$m"
    run "$s" "$r" check
    expect_eq "$rc" 3 "damaged (a symlink, even to a valid marker) exits 3"
    rm -f "$m"
    # Unreadable. Root reads anything, so the case is skipped there and says so.
    if [ "$(id -u)" -ne 0 ]; then
        run "$s" "$r" record COMPLETE
        chmod 000 "$m"
        run "$s" "$r" check
        expect_eq "$rc" 3 "damaged (unreadable, mode 000) exits 3"
        chmod 600 "$m"
    else
        echo "  note  running as root: the unreadable-marker case is skipped (root reads mode 000)"
    fi
}

case_stale() {
    local s="$1" r top t
    r=$(mk_repo)
    top=$(cd "$r" && pwd -P)
    t=$(now)
    write_marker "$r" "dispatch-ready-loop-stop v1" "state=COMPLETE" "at=$((t - 700))" "top=$top" "end"
    run "$s" "$r" check
    expect_eq "$rc" 1 "a marker 700 s old is stale under the 600 s default: continue (1)"
    run "$s" "$r" check --max-age 1000
    expect_eq "$rc" 0 "the same marker is fresh under --max-age 1000 (0)"
    write_marker "$r" "dispatch-ready-loop-stop v1" "state=STALLED" "at=$((t - 100))" "top=$top" "end"
    run "$s" "$r" check
    expect_eq "$rc" 0 "a marker 100 s old is fresh (0)"
    run "$s" "$r" check --max-age 5
    expect_eq "$rc" 1 "the same marker is stale under --max-age 5: continue (1)"
    write_marker "$r" "dispatch-ready-loop-stop v1" "state=DEGRADED" "at=$((t + 30))" "top=$top" "end"
    run "$s" "$r" check
    expect_eq "$rc" 0 "a marker 30 s in the future is within clock skew (0)"
}

case_cannot_run() {
    local s="$1" nogit rc1 st
    nogit="$WORK/not-a-repo"
    mkdir -p "$nogit"
    for st in "check" "clear" "record COMPLETE"; do
        run "$s" "$nogit" $st
        if [ "$rc" = 3 ]; then ok "outside a git checkout, '$st' exits 3"
        elif [ "$rc" = 0 ]; then bad "outside a git checkout, '$st' exited 0"
        else bad "outside a git checkout, '$st' exited $rc, want 3"; fi
    done
    local r
    r=$(mk_repo)
    out=$(cd "$r" && env PATH=/nonexistent "$(command -v bash)" "$s" check 2>&1)
    rc1=$?
    if [ "$rc1" = 3 ]; then ok "with no git on PATH, check exits 3 (a condition that cannot run is an error)"
    elif [ "$rc1" = 0 ]; then bad "with no git on PATH, check read as terminal (0)"
    else bad "with no git on PATH, check exited $rc1, want 3"; fi
}

case_per_checkout() {
    local s="$1" a b w ma mb
    a=$(mk_repo)
    b=$(mk_repo)
    run "$s" "$a" record COMPLETE
    run "$s" "$b" check
    expect_eq "$rc" 1 "another checkout does not see this checkout's marker (1)"
    run "$s" "$b" clear
    run "$s" "$a" check
    expect_eq "$rc" 0 "clearing another checkout leaves this one's marker (0)"
    mkdir -p "$a/sub/dir"
    run "$s" "$a/sub/dir" check
    expect_eq "$rc" 0 "a subdirectory of the checkout reads the same marker (0)"
    git -C "$a" commit -q --allow-empty -m init >/dev/null 2>&1
    w="$WORK/wt-of-a"
    git -C "$a" worktree add -q "$w" -b wt >/dev/null 2>&1
    run "$s" "$w" check
    expect_eq "$rc" 1 "a linked worktree of the same repository has its own marker (1)"
    run "$s" "$w" record DEFERRED
    run "$s" "$a" check
    expect_eq "$rc" 0 "and recording there leaves the main checkout's marker alone (0)"
    run "$s" "$b" record STALLED
    ma=$(marker_of "$a")
    mb=$(marker_of "$b")
    cp "$ma" "$mb"
    run "$s" "$b" check
    expect_eq "$rc" 3 "a marker copied from another checkout is rejected (3), never believed"
}

case_pace() {
    local s="$1" r t0 t1 sd
    r=$(mk_repo)
    # The wait is read from a stand-in `sleep` that logs its argument, never from the clock:
    # `date +%s` on either side of a run that did NOT sleep still differs by 1 whenever a second
    # boundary falls inside it, which let the "pace ignored" mutant survive and reddened the gate.
    sd=$(mk_shim sleep 'echo "$1" >>"$0.calls"')
    run_shim "$sd" "$s" "$r" check --pace 1
    expect_eq "$rc" 1 "check --pace 1 with nothing recorded still answers continue (1)"
    expect_eq "$(cat "$sd/sleep.calls" 2>/dev/null)" "1" "and it slept its one second, once, before answering"
    run "$s" "$r" record COMPLETE
    t0=$(now)
    run "$s" "$r" check --pace 25
    t1=$(now)
    expect_eq "$rc" 0 "a terminal answer with --pace 25 is still 0"
    if [ $((t1 - t0)) -lt 5 ]; then ok "and it did not wait before a terminal answer"; else bad "a terminal answer waited $((t1 - t0)) s"; fi
    write_marker "$r" "dispatch-ready-loop-stop v1" "garbage"
    t0=$(now)
    run "$s" "$r" check --pace 25
    t1=$(now)
    expect_eq "$rc" 3 "a damaged marker with --pace 25 is still 3"
    if [ $((t1 - t0)) -lt 5 ]; then ok "and an error did not wait either"; else bad "an error waited $((t1 - t0)) s"; fi
    local a
    for a in "--pace 26" "--pace x" "--pace" "--pace -1" "--pace 1.5" "--pace 123456" "--max-age 0" "--max-age 86401" "--max-age" "--bogus" "extra"; do
        run "$s" "$r" check $a
        expect_eq "$rc" 64 "check $a is a usage error (64), not a silent clamp"
    done
}

# shim <name> <body…>: a stand-in for one tool on a private PATH directory; prints the directory.
mk_shim() {
    local d name="$1"
    shift
    d=$(mktemp -d "$WORK/shim.XXXXXX")
    printf '#!/bin/sh\n%s\n' "$*" >"$d/$name"
    chmod +x "$d/$name"
    printf '%s\n' "$d"
}
# run_shim <shimdir> <script> <repo> <args…>: like run, with the shim directory first on PATH.
run_shim() {
    local sd="$1" s="$2" d="$3"
    shift 3
    out=$(cd "$d" && PATH="$sd:$PATH" bash "$s" "$@" 2>&1)
    rc=$?
}
expect_out() { # label substring
    case "$out" in *"$2"*) ok "$1: says '$2'" ;; *) bad "$1: output lacks '$2' (got: $out)" ;; esac
}

# One case per exit-3 branch of record/clear/resolve/clock. Each is reached for real: a directory
# at the marker path, a git whose git-path is empty or unwritable, and PATH shims for cksum, date
# and mv. Every branch must exit 3, say why, and leave no marker that reads as terminal.
case_exit3() {
    local s="$1" r m sd real_git
    real_git=$(command -v git)
    # A directory where the marker goes.
    r=$(mk_repo)
    run "$s" "$r" record COMPLETE
    m=$(marker_of "$r")
    rm -f "$m"
    mkdir "$m"
    run "$s" "$r" record STALLED
    expect_eq "$rc" 3 "record over a directory exits 3, not a silent 0"
    expect_out "record over a directory" "not a regular file"
    expect_eq "$(ls "$m" 2>/dev/null)" "" "and nothing was moved into the directory"
    run "$s" "$r" clear
    expect_eq "$rc" 3 "clear over a directory exits 3 (it cannot remove it)"
    expect_out "clear over a directory" "could not clear"
    rmdir "$m"
    # git gives no git-path.
    r=$(mk_repo)
    sd=$(mk_shim git "case \"\$*\" in *--git-path*) exit 1 ;; esac; exec $real_git \"\$@\"")
    run_shim "$sd" "$s" "$r" check
    expect_eq "$rc" 3 "check with no git-path exits 3"
    expect_out "no git-path" "git gave no git-path"
    # git-path points into a directory that does not exist: the temp write fails.
    sd=$(mk_shim git "case \"\$*\" in *--git-path*) echo $WORK/no-such-dir/marker; exit 0 ;; esac; exec $real_git \"\$@\"")
    run_shim "$sd" "$s" "$r" record COMPLETE
    expect_eq "$rc" 3 "record that cannot write exits 3"
    expect_out "unwritable git dir" "could not write"
    # cksum gives no number.
    sd=$(mk_shim cksum "exit 0")
    run_shim "$sd" "$s" "$r" check
    expect_eq "$rc" 3 "check with no cksum key exits 3"
    expect_out "no cksum" "cksum gave no number"
    # The clock is unreadable.
    sd=$(mk_shim date "echo notanumber")
    run_shim "$sd" "$s" "$r" record COMPLETE
    expect_eq "$rc" 3 "record with an unreadable clock exits 3"
    expect_out "record clock" "the clock is unreadable"
    run_shim "$sd" "$s" "$r" check
    expect_eq "$rc" 3 "check with an unreadable clock exits 3"
    expect_out "check clock" "cannot judge the stop signal"
    # command cannot resolve its own directory (dirname names a path that does not exist).
    sd=$(mk_shim dirname 'echo /no/such/dir/anywhere')
    run_shim "$sd" "$s" "$r" command
    expect_eq "$rc" 3 "command whose script directory cannot be resolved exits 3"
    expect_out "unresolvable dir" "cannot resolve this script's own directory"
    # mv fails, and mv lies (exits 0 and moves nothing).
    sd=$(mk_shim mv "exit 1")
    run_shim "$sd" "$s" "$r" record COMPLETE
    expect_eq "$rc" 3 "record whose rename fails exits 3"
    expect_out "failed rename" "could not move"
    sd=$(mk_shim mv "exit 0")
    run_shim "$sd" "$s" "$r" record COMPLETE
    expect_eq "$rc" 3 "record whose rename silently does nothing exits 3"
    expect_out "lying rename" "not in place after the write"
    run "$s" "$r" check
    expect_eq "$rc" 1 "and none of the failed records left a terminal marker (1)"
}

case_usage() {
    local s="$1" r a
    r=$(mk_repo)
    for a in "" "frob" "clear extra" "--help"; do
        run "$s" "$r" $a
        expect_eq "$rc" 64 "invoking with '$a' exits 64"
    done
}

case_command() {
    local s="$1" r cmd inner d
    r=$(mk_repo)
    run "$s" "$r" command
    expect_eq "$rc" 0 "command exits 0"
    cmd="$out"
    case "$cmd" in
        "/loop --until 'bash \""*"/scripts/loop-stop-signal.sh\" check --pace 20' /skill:dispatch-ready-tick") ok "command prints the exact /loop --until form with --pace 20" ;;
        *) bad "command printed an unexpected line: $cmd" ;;
    esac
    run "$s" "$r" command --limit 4h --pace 0
    case "$out" in
        "/loop 4h --until 'bash \""*"check --pace 0' /skill:dispatch-ready-tick") ok "--limit 4h puts the duration bound first, as omp's parser requires" ;;
        *) bad "command --limit 4h printed: $out" ;;
    esac
    inner=${out#*--until \'}
    inner=${inner%\' /skill:dispatch-ready-tick}
    run "$s" "$r" clear
    out=$(cd "$r" && bash -c "$inner" 2>&1)
    rc=$?
    expect_eq "$rc" 1 "the printed condition, run as printed, continues when nothing is recorded (1)"
    run "$s" "$r" record COMPLETE
    out=$(cd "$r" && bash -c "$inner" 2>&1)
    rc=$?
    expect_eq "$rc" 0 "and halts after a terminal record (0)"
    run "$s" "$r" command --limit
    expect_eq "$rc" 64 "command --limit with no token is a usage error (64)"
    run "$s" "$r" command --limit ""
    expect_eq "$rc" 64 "command --limit '' is a usage error (64)"
    run "$s" "$r" command --limit 4H
    expect_eq "$rc" 64 "command --limit 4H (not omp's lowercase unit) is a usage error (64)"
    run "$s" "$r" command --limit "4 h"
    expect_eq "$rc" 64 "command --limit '4 h' is a usage error (64)"
    run "$s" "$r" command --limit "4h;touch x"
    expect_eq "$rc" 64 "command --limit with a shell metacharacter is a usage error (64)"
    run "$s" "$r" command --pace 26
    expect_eq "$rc" 64 "command --pace 26 is a usage error (64)"
    run "$s" "$r" command --pace x
    expect_eq "$rc" 64 "command --pace x is a usage error (64)"
    run "$s" "$r" command --nope
    expect_eq "$rc" 64 "command --nope is a usage error (64)"
    for d in "it's" 'say "hi"' 'dollar$sign' 'back\slash'; do
        mkdir -p "$WORK/odd/$d"
        cp "$s" "$WORK/odd/$d/loop-stop-signal.sh"
        out=$(cd "$r" && bash "$WORK/odd/$d/loop-stop-signal.sh" command 2>&1)
        rc=$?
        expect_eq "$rc" 64 "a path containing [$d] is refused (64) rather than escaped"
        case "$out" in
            "/loop"*) bad "and still printed a /loop line for [$d]" ;;
            *) ok "and printed no /loop line for [$d]" ;;
        esac
    done
}

ALL_CASES="record_states record_bad_state clear nonterminal_tick absent damaged stale cannot_run per_checkout pace usage command exit3"
for c in $ALL_CASES; do
    section "case $c"
    "case_$c" "$SCRIPT"
done

# ---- mutants: each must redden ITS case, and only that case runs -------------------------------
section "mutants: each fail-closed rule is proven by a script that breaks it"
MUT_N=0
# mutant <name> <sed expression> <case>: apply to a scratch copy, require the copy to differ, run
# only <case> against it, and require at least one failure. The failures are not the gate's.
mutant() {
    local name="$1" expr="$2" cs="$3" copy saved_fails saved_asserts
    MUT_N=$((MUT_N + 1))
    copy="$WORK/mutant-$MUT_N.sh"
    sed "$expr" "$SCRIPT" >"$copy"
    if cmp -s "$copy" "$SCRIPT"; then
        bad "mutant '$name' did not apply: its sed matched nothing"
        return
    fi
    saved_fails=$fails
    saved_asserts=$asserts
    case_fails=0
    "case_$cs" "$copy" >/dev/null 2>&1
    local caught=$case_fails
    fails=$saved_fails
    asserts=$saved_asserts
    if [ "$caught" -gt 0 ]; then ok "mutant '$name' is caught by case $cs ($caught failing assertions)"
    else bad "mutant '$name' SURVIVED case $cs"; fi
}
mutant "damaged marker continues instead of erroring" '/stopping the loop with an error rather than guessing (run/{n;s/return 3/return 1/;}' damaged
mutant "damaged marker reads as terminal" '/stopping the loop with an error rather than guessing (run/{n;s/return 3/return 0/;}' damaged
mutant "stale marker accepted" 's/if \[ "\$age" -le "\$max_age" \]; then/if true; then/' stale
mutant "another checkout's marker believed" 's/\[ "\$line" = "top=\$top" \] ||/true ||/' per_checkout
mutant "future-dated marker accepted" 's/if \[ "\$age" -lt "-\$MAX_FUTURE_SKEW" \]; then/if false; then/' damaged
mutant "symlinked marker followed" 's/if \[ -L "\$marker" \] || \[ ! -f "\$marker" \]/if [ ! -f "$marker" ]/' damaged
mutant "pace ignored" 's/sleep "\$pace"/:/' pace
mutant "record accepts any state" 's/COMPLETE | DEFERRED | STALLED | DEGRADED) ;;/*) ;;/' record_bad_state
mutant "clear leaves the marker" 's/rm -f "\$marker" "\$marker".tmp.\* 2>\/dev\/null/:/' clear
mutant "no git checkout is not an error" '/not inside a git checkout"/{n;s/return 1/return 0/;}' cannot_run
mutant "unknown subcommand is not a usage error" '/^        usage$/{n;s/exit 64/exit 0/;}' usage
mutant "command does not refuse a quote in the path" 's/^        \*"[^ ]*"\* | .*)$/        NEVERMATCH)/' command
mutant "clear that cannot remove reports success" '/could not clear the stop signal/{n;s/return 3/return 0/;}' exit3
mutant "record over a directory is not refused" '/exists and is not a regular file"/{n;s/return 3/return 0/;}' exit3
mutant "record write failure reports success" '/could not write the stop signal under the git dir/{n;s/return 3/return 0/;}' exit3
mutant "record rename failure reports success" '/could not move the stop signal into place/{n;s/return 3/return 0/;}' exit3
mutant "record is not read back" '/the stop signal is not in place after the write/{n;s/return 3/return 0/;}' exit3
mutant "command with an unresolvable directory reports success" '/cannot resolve this script/{n;s/return 3/return 0/;}' exit3
mutant "empty cksum key is not an error" '/cannot key the stop signal/{n;s/return 1/return 0/;}' exit3
mutant "empty git-path is not an error" '/git gave no git-path/{n;s/return 1/return 0/;}' exit3
mutant "record with an unreadable clock reports success" '/cannot record the stop signal: the clock is unreadable/{n;s/return 3/return 0/;}' exit3
mutant "check with an unreadable clock halts the loop as drained" '/cannot judge the stop signal/{n;s/return 3/return 0/;}' exit3

# ---- prose pins: only that the pieces this script needs exist --------------------------------
section "prose: the skill, the harness table and the README point at the script"
flat() { tr '\n' ' ' <"$1" | tr -s ' '; }
skill_flat="$(flat "$SKILL")"
work_ready_flat="$(flat "$WORK_READY")"
has() { # haystack needle label
    case "$1" in *"$2"*) ok "$3" ;; *) bad "$3 — missing: $2" ;; esac
}
lacks() {
    case "$1" in *"$2"*) bad "$3 — still present: $2" ;; *) ok "$3" ;; esac
}
has "$skill_flat" 'loop-stop-signal.sh clear' "dispatch-ready-tick SKILL.md carries the clear step"
has "$skill_flat" 'loop-stop-signal.sh record STATE' "dispatch-ready-tick SKILL.md carries the record step"
has "$skill_flat" 'loop-stop-signal.sh command' "dispatch-ready-tick SKILL.md carries the command step"
has "$skill_flat" 'when `record` exited `0`, `Stop signal recorded: <STATE>. A loop started with --until' "dispatch-ready-tick SKILL.md qualifies Stop signal recorded on record exit 0"
has "$skill_flat" '`record` takes exactly `COMPLETE`, `DEFERRED`, `STALLED` or `DEGRADED`' "dispatch-ready-tick SKILL.md names all four terminal states beside record"
has "$skill_flat" 'A loop started without it cannot be stopped by this tick: type /loop to end it; Esc only pauses it' "dispatch-ready-tick SKILL.md warns that a condition-less omp loop cannot be stopped by the tick"
has "$skill_flat" 'loop command:' "dispatch-ready-tick SKILL.md carries the loop command diagnostic label"
has "$skill_flat" '**Tick start.**' "dispatch-ready-tick SKILL.md has a Tick start paragraph that runs clear first"
has "$skill_flat" '### Stop signal — every terminal state' "dispatch-ready-tick SKILL.md has the Stop signal section"
lacks "$skill_flat" 'Designed to run under "/loop 5m /dispatch-ready"' "dispatch-ready-tick no longer claims /loop 5m"
has "$work_ready_flat" 'loop-stop-signal.sh command' "work-ready SKILL.md carries the command step"
has "$work_ready_flat" 'Stop signal recorded: <STATE>' "work-ready SKILL.md aligns with dispatch-ready-tick's omp diagnostic"
has "$work_ready_flat" 'loop command' "work-ready documents the loop command trigger"

harness_row="$(awk '/^### 11\. `\/loop`/{f=1;next} /^### 12\./{f=0} f' "$HARNESS" | tr '\n' ' ' | tr -s ' ')"
[ -n "$harness_row" ] && ok "HARNESS-PORTABILITY.md row 11 resolves" || bad "HARNESS-PORTABILITY.md row 11 did not resolve"
for h in 'Claude Code' 'agy' 'omp' 'Codex' 'Pi' 'OpenClaw' 'Hermes Agent'; do
    has "$harness_row" "**$h (" "row 11 carries a tier-mapped row for $h"
done
for t in 'Tier 1' 'Tier 2' 'Tier 3'; do
    has "$harness_row" "$t" "row 11 maps harnesses to $t"
done
lacks "$harness_row" 'is a partial equivalent only' "row 11 no longer calls omp's /loop a partial equivalent"
has "$harness_row" 'loop-stop-signal.sh' "row 11 names the stop-signal script"
has "$harness_row" 'drain-loop.sh' "row 11 names the Tier 3 drain-loop script"
readme_flat="$(flat "$README")"
has "$readme_flat" 'loop-stop-signal.sh' "the README names the stop-signal script"
has "$readme_flat" '--until' "the README gives the omp --until form"

echo
if [ "$fails" -eq 0 ]; then
    echo "loop-stop-signal tests: all green ($asserts assertions)"
    exit 0
fi
echo "loop-stop-signal tests: $fails FAILED of $asserts assertions" >&2
exit 1
