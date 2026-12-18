#!/usr/bin/env bash
# test-drain-loop.sh — tests the Tier 3 external CLI loop runner
# (skills/work-ready/scripts/drain-loop.sh), its fail-closed exit-3 paths, its
# mutation-proven error guards, and the cross-harness decomposition prose split
# between work-ready and dispatch-ready-tick (issue #775).
#
# WHAT THIS GATE PINS (scratch repos + stub CLIs; no network, no gh, no real models):
#   1. Usage validation (exit 64): missing/unsupported --harness, missing flag values,
#      out-of-range/non-numeric --pace / --max-iterations / --max-age, empty --model /
#      --prompt, unknown flags, and -h/--help (exit 0).
#   2. Every fail-closed exit-3 branch: nonexistent repo, outside a git repo, missing git,
#      unresolvable script dir, missing sibling loop-stop-signal.sh, missing or unreadable
#      dispatch-ready-tick/SKILL.md, missing runner CLI, unwritable git dir before tick-1
#      clear, mktemp failure on file-prompt harnesses, non-zero runner exit, and damaged
#      stop signal (check exit >= 2).
#   3. --dry-run across all 7 supported harnesses (codex, pi, openclaw, hermes, claude,
#      omp, agy), with and without --model, verifying exact flags (including codex
#      --sandbox workspace-write / --add-dir / network_access and openclaw --timeout 14400).
#   4. Loop semantics: immediate terminal (COMPLETE on tick 1 -> exit 0, 0 sleeps), 2-tick
#      progression (continue on tick 1 -> 1 sleep -> terminal on tick 2 -> exit 0, 0 extra
#      sleeps), --max-iterations reached (N ticks, N-1 sleeps -> exit 2), prompt-file
#      delivery and cleanup for pi/openclaw/hermes, executed argv + stdin-closed + --model
#      + --prompt override checks across harnesses, resolved absolute SKILL.md path in
#      default prompt, --max-age forwarding, and ISO-8601 UTC / timing observability logs.
#   5. Mutation proof: verifies unmutated copy passes case_fail_closed & case_loop first,
#      then disables key fail-closed branches in isolated copies and proves each is caught.
#   6. Cross-harness decomposition prose: work-ready/SKILL.md maps every harness from
#      isolation-confirmation.md §0 to Tier 1/2/3 (including agy schedule/TimerCondition/
#      manage_task and /goal compatibility), dispatch-ready-tick/SKILL.md contains zero
#      loop-driver tools, and continuous-drain triggers live only in work-ready.
#
# CONCURRENCY. Scratch directories under mktemp -d + isolated HOME/GIT_CONFIG_* so
# this runs safely in parallel inside preflight (#567) and in preflight's BASH32_SET.
set -uo pipefail
export LC_ALL=C

REPO_ROOT="$(git rev-parse --show-toplevel 2>/dev/null)"
[ -z "$REPO_ROOT" ] && { echo "test-drain-loop: not in a git repo" >&2; exit 1; }
SCRIPT="$REPO_ROOT/skills/work-ready/scripts/drain-loop.sh"
SIG_REL="skills/dispatch-ready-tick/scripts/loop-stop-signal.sh"
WORK_READY="$REPO_ROOT/skills/work-ready/SKILL.md"
TICK_SKILL="$REPO_ROOT/skills/dispatch-ready-tick/SKILL.md"
[ -f "$SCRIPT" ] || { echo "test-drain-loop: missing $SCRIPT" >&2; exit 1; }

WORK="$(mktemp -d "${TMPDIR:-/tmp}/drain-loop-test.XXXXXX")" || exit 1
trap 'chmod -R u+rwx "$WORK" 2>/dev/null; rm -rf "$WORK"' EXIT
export HOME="$WORK/home"
mkdir -p "$HOME"
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.invalid GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.invalid
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE
export GIT_CEILING_DIRECTORIES="$WORK"

fails=0
asserts=0
case_fails=0
section() { echo "-- $1" >&2; }
ok()  { asserts=$((asserts + 1)); echo "  ok    $1"; }
bad() { asserts=$((asserts + 1)); case_fails=$((case_fails + 1)); fails=$((fails + 1)); echo "  FAIL  $1" >&2; }
expect_eq() {
    if [ "$1" = "$2" ]; then ok "$3"; else bad "$3 (got '$1', want '$2')"; fi
}
expect_has() {
    if grep -qF -- "$2" <<<"$1"; then ok "$3"; else bad "$3 — missing '$2' in: $1"; fi
}
expect_lacks() {
    if grep -qF -- "$2" <<<"$1"; then bad "$3 — unexpected '$2'"; else ok "$3"; fi
}

mk_repo() {
    local base="${1:-$WORK}" r
    r="$(mktemp -d "$base/repo.XXXXXX")" || return 1
    git -C "$r" init -q >/dev/null 2>&1
    echo x >"$r/README.md"
    git -C "$r" add README.md >/dev/null 2>&1
    git -C "$r" commit -qm init >/dev/null 2>&1
    printf '%s\n' "$r"
}

mk_bin() {
    local name="$1" base="${2:-$WORK}"
    local d="$base/bin-$name"
    mkdir -p "$d"
    printf '%s\n' "$d"
}

make_tree_copy() {
    local dst="$1" src="${2:-$SCRIPT}"
    mkdir -p "$dst/skills/work-ready/scripts" "$dst/skills/dispatch-ready-tick/scripts"
    cp "$src" "$dst/skills/work-ready/scripts/drain-loop.sh"
    cp "$REPO_ROOT/$SIG_REL" "$dst/$SIG_REL"
    cp "$TICK_SKILL" "$dst/skills/dispatch-ready-tick/SKILL.md"
    chmod +x "$dst/skills/work-ready/scripts/drain-loop.sh" "$dst/$SIG_REL"
    printf '%s/skills/work-ready/scripts/drain-loop.sh\n' "$dst"
}

# Clean minimal PATH holding standard system binaries (plus active bash/git)
BASE_PATH="/usr/bin:/bin:/usr/sbin:/sbin"
for extra_dir in "$(dirname "$(command -v git)")" "$(dirname "$(command -v bash)")"; do
    case ":$BASE_PATH:" in
        *":$extra_dir:"*) : ;;
        *) BASE_PATH="$extra_dir:$BASE_PATH" ;;
    esac
done

out=""
rc=0
run_dl() { # <script> <path_prefix_or_empty> <args...>
    local s="$1" pfx="$2"
    shift 2
    if [ -n "$pfx" ]; then
        out=$(PATH="$pfx:$BASE_PATH" bash "$s" "$@" 2>&1)
    else
        out=$(PATH="$BASE_PATH" bash "$s" "$@" 2>&1)
    fi
    rc=$?
}

# ---- 1. Usage & help ---------------------------------------------------------
case_usage() {
    local s="$1"
    out=$(bash "$s" --help 2>&1); rc=$?
    expect_eq "$rc" 0 "--help exits 0"
    expect_has "$out" "usage: drain-loop.sh" "--help prints usage"

    out=$(bash "$s" -h 2>&1); rc=$?
    expect_eq "$rc" 0 "-h exits 0"

    run_dl "$s" ""
    expect_eq "$rc" 64 "missing --harness exits 64"

    run_dl "$s" "" --harness unknown
    expect_eq "$rc" 64 "unsupported --harness exits 64"

    run_dl "$s" "" --harness
    expect_eq "$rc" 64 "--harness with no value exits 64"

    run_dl "$s" "" --harness codex --repo
    expect_eq "$rc" 64 "--repo with no value exits 64"

    run_dl "$s" "" --harness codex --model ""
    expect_eq "$rc" 64 "empty --model exits 64"

    run_dl "$s" "" --harness codex --prompt ""
    expect_eq "$rc" 64 "empty --prompt exits 64"

    run_dl "$s" "" --harness codex --bogus
    expect_eq "$rc" 64 "unknown flag exits 64"

    for bad_pace in "-1" "3601" "abc" ""; do
        run_dl "$s" "" --harness codex --pace "$bad_pace"
        expect_eq "$rc" 64 "invalid --pace '$bad_pace' exits 64"
    done

    for bad_iter in "0" "10001" "abc" ""; do
        run_dl "$s" "" --harness codex --max-iterations "$bad_iter"
        expect_eq "$rc" 64 "invalid --max-iterations '$bad_iter' exits 64"
    done

    for bad_age in "0" "86401" "abc" ""; do
        run_dl "$s" "" --harness codex --max-age "$bad_age"
        expect_eq "$rc" 64 "invalid --max-age '$bad_age' exits 64"
    done
}

# ---- 2. Dry-run across all 7 harnesses ---------------------------------------
case_dry_run() {
    local s="$1" r r_top r_git r_common h want_plain want_model
    r=$(mk_repo)
    r_top=$(cd "$r" && git rev-parse --show-toplevel)
    r_git=$(cd "$r_top" && git rev-parse --absolute-git-dir)
    r_common=$(cd "$r_top" && git rev-parse --path-format=absolute --git-common-dir)
    for h in codex pi openclaw hermes claude omp agy; do
        case "$h" in
            claude)
                want_plain='claude -p <prompt>'
                want_model='claude -p --model test-model <prompt>'
                ;;
            omp)
                want_plain='omp -p --no-session <prompt>'
                want_model='omp -p --no-session --model test-model <prompt>'
                ;;
            codex)
                want_plain="codex -a never exec --ephemeral --sandbox workspace-write --disable multi_agent --disable multi_agent_v2 -c sandbox_workspace_write.network_access=true --add-dir $r_git --add-dir $r_common <prompt>"
                want_model="codex -a never exec --ephemeral --sandbox workspace-write --disable multi_agent --disable multi_agent_v2 -c sandbox_workspace_write.network_access=true --add-dir $r_git --add-dir $r_common -m test-model <prompt>"
                ;;
            agy)
                want_plain='agy --print --mode accept-edits -p <prompt>'
                want_model='agy --print --mode accept-edits --model test-model -p <prompt>'
                ;;
            pi)
                want_plain='pi --print --no-session @<prompt-file> "Execute the attached tick instructions."'
                want_model='pi --print --no-session --model test-model @<prompt-file> "Execute the attached tick instructions."'
                ;;
            openclaw)
                want_plain="openclaw agent exec --cwd $r_top --timeout 14400 --message-file <prompt-file>"
                want_model="openclaw agent exec --cwd $r_top --model test-model --timeout 14400 --message-file <prompt-file>"
                ;;
            hermes)
                want_plain="hermes chat --oneshot -Q --in $r_top --query-file <prompt-file>"
                want_model="hermes chat --oneshot -Q --in $r_top -m test-model --query-file <prompt-file>"
                ;;
        esac
        run_dl "$s" "" --harness "$h" --repo "$r" --dry-run
        expect_eq "$rc" 0 "dry-run $h exits 0 without runner on PATH"
        expect_has "$out" "dry-run harness=$h" "dry-run prints harness=$h"
        expect_has "$out" "command: $want_plain" "dry-run $h renders exact plain command"
        if grep -qE '^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z drain-loop:' <<<"$out"; then
            ok "dry-run $h logs ISO-8601 UTC timestamp prefix"
        else
            bad "dry-run $h missing ISO-8601 UTC timestamp prefix in: $out"
        fi

        run_dl "$s" "" --harness "$h" --repo "$r" --model "test-model" --dry-run
        expect_eq "$rc" 0 "dry-run $h with --model exits 0"
        expect_has "$out" "command: $want_model" "dry-run $h renders exact --model command"
    done
}

# ---- 3. Fail-closed exit 3 paths ---------------------------------------------
case_fail_closed() {
    local s="$1" case_dir r b alone no_skill nogit bad_dir bad_mktemp tmp_b
    case_dir="$(mktemp -d "$WORK/fc.XXXXXX")" || return 1
    r=$(mk_repo "$case_dir")

    # Nonexistent --repo
    run_dl "$s" "" --harness codex --repo "$case_dir/does-not-exist"
    expect_eq "$rc" 3 "missing --repo exits 3"

    # Outside git checkout
    mkdir -p "$case_dir/not-git"
    run_dl "$s" "" --harness codex --repo "$case_dir/not-git"
    expect_eq "$rc" 3 "non-git --repo exits 3"

    # Missing git binary (symlinks only needed tools excluding git)
    nogit="$case_dir/nogit-bin"
    mkdir -p "$nogit"
    for tool in bash dirname pwd cd cat printf grep rm sleep mktemp date; do
        if command -v "$tool" >/dev/null 2>&1; then
            ln -sf "$(command -v "$tool")" "$nogit/$tool" 2>/dev/null || true
        fi
    done
    out=$(PATH="$nogit" /bin/bash "$s" --harness codex --repo "$r" 2>&1); rc=$?
    expect_eq "$rc" 3 "missing git on PATH exits 3"

    # Unresolvable script directory (dirname stub fails)
    bad_dir=$(mk_bin bad-dir "$case_dir")
    cat >"$bad_dir/dirname" <<'EOF'
#!/usr/bin/env bash
exit 1
EOF
    chmod +x "$bad_dir/dirname"
    run_dl "$s" "$bad_dir" --harness codex --repo "$r"
    expect_eq "$rc" 3 "unresolvable script dir exits 3"

    # Missing sibling loop-stop-signal.sh
    alone="$case_dir/alone/drain-loop.sh"
    mkdir -p "$case_dir/alone"
    cp "$s" "$alone"
    run_dl "$alone" "" --harness codex --repo "$r"
    expect_eq "$rc" 3 "missing sibling loop-stop-signal.sh exits 3"

    # Missing sibling dispatch-ready-tick/SKILL.md (fail closed before runner or dry-run)
    no_skill=$(make_tree_copy "$case_dir/no-skill" "$s")
    rm -f "$case_dir/no-skill/skills/dispatch-ready-tick/SKILL.md"
    run_dl "$no_skill" "" --harness codex --repo "$r" --dry-run
    expect_eq "$rc" 3 "missing dispatch-ready-tick/SKILL.md exits 3"
    expect_has "$out" "cannot locate readable dispatch-ready-tick/SKILL.md" "missing SKILL.md reports clear error"

    # Missing runner binary on PATH (does not reach clear or loop)
    run_dl "$s" "" --harness codex --repo "$r" --pace 0 --max-iterations 1
    expect_eq "$rc" 3 "missing codex binary exits 3"
    expect_has "$out" "is not installed or not on PATH" "missing runner explains why"

    # Clear failure before tick 1 (signal path blocked by directory)
    b=$(mk_bin clear-fail "$case_dir")
    local clear_ran="$case_dir/clear-fail-tick1-ran"
    rm -f "$clear_ran"
    cat >"$b/codex" <<EOF
#!/usr/bin/env bash
touch '$clear_ran'
exit 0
EOF
    chmod +x "$b/codex"
    local r_ro sig_key git_dir_r top_r
    r_ro=$(mk_repo "$case_dir")
    git_dir_r="$(cd "$r_ro" && git rev-parse --git-dir)"
    top_r="$(cd "$r_ro" && git rev-parse --show-toplevel)"
    sig_key="$(printf '%s' "$top_r" | cksum | cut -d' ' -f1)"
    mkdir -p "$r_ro/$git_dir_r/dispatch-ready-loop-stop-$sig_key"
    run_dl "$s" "$b" --harness codex --repo "$r_ro" --pace 0 --max-iterations 1
    expect_eq "$rc" 3 "clear failure before tick 1 exits 3"
    if [ ! -f "$clear_ran" ]; then ok "clear failure aborts before invoking runner"; else bad "runner ran even though clear failed"; fi

    # mktemp failure for file-prompt harness (pi)
    bad_mktemp=$(mk_bin bad-mktemp "$case_dir")
    cat >"$bad_mktemp/pi" <<'EOF'
#!/usr/bin/env bash
exit 0
EOF
    cat >"$bad_mktemp/mktemp" <<'EOF'
#!/usr/bin/env bash
exit 1
EOF
    chmod +x "$bad_mktemp/pi" "$bad_mktemp/mktemp"
    run_dl "$s" "$bad_mktemp" --harness pi --repo "$r" --pace 0 --max-iterations 1
    expect_eq "$rc" 3 "mktemp failure on file-prompt harness exits 3"

    # Runner exits non-zero -> fail-closed exit 3
    tmp_b=$(mk_bin fail-runner "$case_dir")
    cat >"$tmp_b/codex" <<'EOF'
#!/usr/bin/env bash
exit 17
EOF
    chmod +x "$tmp_b/codex"
    run_dl "$s" "$tmp_b" --harness codex --repo "$r" --pace 0 --max-iterations 1
    expect_eq "$rc" 3 "non-zero runner exit stops fail-closed with 3"
    expect_has "$out" "exited 17; stopping fail-closed" "reports exact runner exit code"

    # Runner leaves damaged stop-signal marker -> check exits 3 -> drain-loop exits 3
    local r_dmg dmg_b dmg_top dmg_key dmg_marker
    r_dmg=$(mk_repo "$case_dir")
    dmg_top="$(cd "$r_dmg" && git rev-parse --show-toplevel)"
    dmg_key="$(printf '%s' "$dmg_top" | cksum | cut -d' ' -f1)"
    dmg_marker="$dmg_top/.git/dispatch-ready-loop-stop-$dmg_key"
    dmg_b=$(mk_bin dmg-runner "$case_dir")
    cat >"$dmg_b/codex" <<EOF
#!/usr/bin/env bash
printf 'GARBAGE\n' >'$dmg_marker'
exit 0
EOF
    chmod +x "$dmg_b/codex"
    run_dl "$s" "$dmg_b" --harness codex --repo "$r_dmg" --pace 0 --max-iterations 3
    expect_eq "$rc" 3 "damaged marker after tick exits 3 instead of looping or stopping clean"
}

# ---- 4. Loop behavior (immediate, 2-tick, max-iter, file-prompt, argv, max-age) ---
case_loop() {
    local s="$1" case_dir r b sig tick_skill
    case_dir="$(mktemp -d "$WORK/loop.XXXXXX")" || return 1
    sig="$(cd "$(dirname "$s")/../../dispatch-ready-tick/scripts" && pwd -P)/loop-stop-signal.sh"
    tick_skill="$(cd "$(dirname "$s")/../../dispatch-ready-tick" && pwd -P)/SKILL.md"

    # 4a. Immediate COMPLETE on tick 1 -> exit 0, 0 sleeps
    r=$(mk_repo "$case_dir")
    b=$(mk_bin loop-imm "$case_dir")
    local sleep_log="$case_dir/sleep-imm.log"
    cat >"$b/sleep" <<EOF
#!/usr/bin/env bash
printf '%s\n' "\$1" >>'$sleep_log'
EOF
    cat >"$b/codex" <<EOF
#!/usr/bin/env bash
bash '$sig' record COMPLETE
EOF
    chmod +x "$b/sleep" "$b/codex"
    run_dl "$s" "$b" --harness codex --repo "$r" --pace 15 --max-iterations 5
    expect_eq "$rc" 0 "tick-1 COMPLETE exits 0"
    expect_eq "$([ -f "$sleep_log" ] && wc -l <"$sleep_log" | tr -d ' ' || echo 0)" "0" "terminal tick 1 never sleeps"
    expect_has "$out" "tick 1 finished in " "logs tick completion and elapsed time"

    # 4b. Two-tick confirmation: tick 1 leaves no signal (sleeps 15 once), tick 2 records STALLED (exits 0, no second sleep)
    r=$(mk_repo "$case_dir")
    b=$(mk_bin loop-2tick "$case_dir")
    local count_f="$case_dir/count-2tick" sleep_2="$case_dir/sleep-2tick.log"
    echo 0 >"$count_f"
    cat >"$b/sleep" <<EOF
#!/usr/bin/env bash
printf '%s\n' "\$1" >>'$sleep_2'
EOF
    cat >"$b/codex" <<EOF
#!/usr/bin/env bash
n=\$(cat '$count_f')
n=\$((n + 1))
echo "\$n" >'$count_f'
if [ "\$n" -eq 2 ]; then
    bash '$sig' record STALLED
fi
exit 0
EOF
    chmod +x "$b/sleep" "$b/codex"
    run_dl "$s" "$b" --harness codex --repo "$r" --pace 15 --max-iterations 5
    expect_eq "$rc" 0 "2-tick confirmation STALLED exits 0"
    expect_eq "$(cat "$count_f")" "2" "ran exactly 2 ticks"
    expect_eq "$(wc -l <"$sleep_2" | tr -d ' ')" "1" "slept once between tick 1 and tick 2, never after tick 2"
    expect_eq "$(cat "$sleep_2")" "15" "passed --pace seconds to sleep"
    expect_has "$out" "tick 1 continuing; sleeping 15s before tick 2" "logs pacing sleep on check_rc=1"

    # 4c. --max-iterations reached without terminal -> exit 2, N ticks, N-1 sleeps
    r=$(mk_repo "$case_dir")
    b=$(mk_bin loop-max "$case_dir")
    local count_max="$case_dir/count-max" sleep_max="$case_dir/sleep-max.log"
    echo 0 >"$count_max"
    cat >"$b/sleep" <<EOF
#!/usr/bin/env bash
printf '%s\n' "\$1" >>'$sleep_max'
EOF
    cat >"$b/codex" <<EOF
#!/usr/bin/env bash
n=\$(cat '$count_max')
n=\$((n + 1))
echo "\$n" >'$count_max'
exit 0
EOF
    chmod +x "$b/sleep" "$b/codex"
    run_dl "$s" "$b" --harness codex --repo "$r" --pace 7 --max-iterations 3
    expect_eq "$rc" 2 "reaching --max-iterations 3 exits 2"
    expect_eq "$(cat "$count_max")" "3" "ran all 3 iterations"
    expect_eq "$(wc -l <"$sleep_max" | tr -d ' ')" "2" "slept twice (never after final tick)"

    # 4d. File-prompt delivery (pi, openclaw, hermes) + argv + temp file cleanup
    for fh in pi openclaw hermes; do
        r=$(mk_repo "$case_dir")
        b=$(mk_bin "fh-$fh" "$case_dir")
        local pf_seen="$case_dir/pf-seen-$fh" argv_seen="$case_dir/argv-seen-$fh"
        cat >"$b/$fh" <<EOF
#!/usr/bin/env bash
printf '%s\n' "\$@" >'$argv_seen'
prev=""
for arg in "\$@"; do
    case "\$arg" in
        @*) p="\${arg#@}"; cat "\$p" >'$pf_seen'; echo "\$p" >'${pf_seen}.path' ;;
    esac
    if [ "\$prev" = "--message-file" ] || [ "\$prev" = "--query-file" ]; then
        cat "\$arg" >'$pf_seen'
        echo "\$arg" >'${pf_seen}.path'
    fi
    prev="\$arg"
done
bash '$sig' record DEFERRED
EOF
        chmod +x "$b/$fh"
        run_dl "$s" "$b" --harness "$fh" --repo "$r" --pace 0 --max-iterations 1
        expect_eq "$rc" 0 "file-prompt harness $fh completes tick 1 cleanly"
        expect_has "$(cat "$pf_seen" 2>/dev/null || true)" "$tick_skill" "$fh default prompt carries resolved SKILL.md path"
        expect_has "$(cat "$pf_seen" 2>/dev/null || true)" "$sig" "$fh default prompt carries resolved signal script path"
        if [ "$fh" = "openclaw" ]; then
            expect_has "$(cat "$argv_seen" 2>/dev/null || true)" "--timeout" "openclaw receives --timeout"
            expect_has "$(cat "$argv_seen" 2>/dev/null || true)" "14400" "openclaw receives --timeout 14400"
        fi
        local recorded_pf
        recorded_pf=$(cat "${pf_seen}.path" 2>/dev/null || true)
        if [ -n "$recorded_pf" ] && [ ! -e "$recorded_pf" ]; then
            ok "$fh temporary prompt file cleaned up on exit"
        else
            bad "$fh temporary prompt file was left behind ($recorded_pf)"
        fi
    done

    # 4e. Executed run_tick argv checks across inline harnesses + codex flags + --model + --prompt + closed stdin
    local ih argv_ih stdin_ih prompt_ih r_ih_top r_ih_git r_ih_common
    for ih in claude omp agy codex; do
        r=$(mk_repo "$case_dir")
        r_ih_top=$(cd "$r" && git rev-parse --show-toplevel)
        r_ih_git=$(cd "$r_ih_top" && git rev-parse --absolute-git-dir)
        r_ih_common=$(cd "$r_ih_top" && git rev-parse --path-format=absolute --git-common-dir)
        b=$(mk_bin "ih-$ih" "$case_dir")
        argv_ih="$case_dir/argv-$ih"
        stdin_ih="$case_dir/stdin-$ih"
        cat >"$b/$ih" <<EOF
#!/usr/bin/env bash
printf '%s\n' "\$@" >'$argv_ih'
cat >'$stdin_ih'
bash '$sig' record COMPLETE
EOF
        chmod +x "$b/$ih"
        out=$(printf 'UNEXPECTED_CALLER_STDIN\n' | PATH="$b:$BASE_PATH" bash "$s" --harness "$ih" --repo "$r" --model "m-test" --pace 0 --max-iterations 1 2>&1); rc=$?
        expect_eq "$rc" 0 "$ih run_tick with --model exits 0"
        expect_eq "$(cat "$stdin_ih" 2>/dev/null || true)" "" "$ih run_tick closes stdin (never forwards caller stdin)"
        prompt_ih=$(tail -n 1 "$argv_ih")
        expect_has "$prompt_ih" "at $tick_skill;" "$ih receives resolved SKILL.md path"
        expect_has "$prompt_ih" "bash $sig " "$ih receives resolved signal script path"
        expect_lacks "$prompt_ih" "(skills/dispatch-ready-tick/SKILL.md)" "$ih prompt uses resolved path, not repo-relative SKILL.md"
        case "$ih" in
            claude)
                expect_eq "$(sed -n '1,3p' "$argv_ih" | tr '\n' ' ')" "-p --model m-test " "$ih passes -p --model"
                ;;
            omp)
                expect_eq "$(sed -n '1,4p' "$argv_ih" | tr '\n' ' ')" "-p --no-session --model m-test " "$ih passes -p --no-session --model"
                ;;
            agy)
                expect_eq "$(sed -n '1,6p' "$argv_ih" | tr '\n' ' ')" "--print --mode accept-edits --model m-test -p " "$ih passes --print --mode accept-edits --model -p"
                ;;
            codex)
                expect_eq "$(sed -n '1,18p' "$argv_ih" | tr '\n' ' ')" "-a never exec --ephemeral --sandbox workspace-write --disable multi_agent --disable multi_agent_v2 -c sandbox_workspace_write.network_access=true --add-dir $r_ih_git --add-dir $r_ih_common -m m-test " "$ih passes codex-worker sandbox/git-dir/network flags and -m"
                ;;
        esac
    done

    # Custom --prompt override forwarded verbatim
    r=$(mk_repo "$case_dir")
    b=$(mk_bin prompt-ovr "$case_dir")
    local ovr_argv="$case_dir/argv-ovr"
    cat >"$b/claude" <<EOF
#!/usr/bin/env bash
printf '%s\n' "\$@" >'$ovr_argv'
bash '$sig' record COMPLETE
EOF
    chmod +x "$b/claude"
    run_dl "$s" "$b" --harness claude --repo "$r" --prompt "CUSTOM_TICK_PROMPT_775" --pace 0 --max-iterations 1
    expect_eq "$rc" 0 "--prompt override completes cleanly"
    expect_eq "$(cat "$ovr_argv" | tail -n 1)" "CUSTOM_TICK_PROMPT_775" "--prompt override is passed verbatim"

    # 4f. --max-age causes an expired marker to read as continue (exit 2 at max-iterations 1)
    r=$(mk_repo "$case_dir")
    b=$(mk_bin loop-age "$case_dir")
    local r_top r_key r_marker
    r_top="$(cd "$r" && git rev-parse --show-toplevel)"
    r_key="$(printf '%s' "$r_top" | cksum | cut -d' ' -f1)"
    r_marker="$r_top/.git/dispatch-ready-loop-stop-$r_key"
    cat >"$b/codex" <<EOF
#!/usr/bin/env bash
bash '$sig' record COMPLETE || exit 1
sed 's/^at=.*/at=100/' '$r_marker' >'${r_marker}.aged' && mv '${r_marker}.aged' '$r_marker'
EOF
    chmod +x "$b/codex"
    run_dl "$s" "$b" --harness codex --repo "$r" --pace 0 --max-age 60 --max-iterations 1
    expect_eq "$rc" 2 "stale marker under --max-age does not halt (exits 2 at max-iterations 1)"
}

# ---- 5. Mutation proofs on fail-closed guards --------------------------------
case_mutants() {
    local mut_n=0 ctrl_s ctrl_fc ctrl_lp saved_f saved_a m_root m_s

    # Self-check: unmutated copy must pass case_fail_closed & case_loop cleanly so
    # mutants can never appear caught due to stale or shared scratch files.
    ctrl_s=$(make_tree_copy "$WORK/ctrl-copy")
    saved_f=$fails
    saved_a=$asserts
    case_fails=0
    case_fail_closed "$ctrl_s" >/dev/null 2>&1
    ctrl_fc=$case_fails
    case_fails=0
    case_loop "$ctrl_s" >/dev/null 2>&1
    ctrl_lp=$case_fails
    fails=$saved_f
    asserts=$saved_a
    expect_eq "$ctrl_fc" 0 "unmutated copy passes case_fail_closed (0 failures)"
    expect_eq "$ctrl_lp" 0 "unmutated copy passes case_loop (0 failures)"

    run_mut() { # <name> <sed> <case>
        local name="$1" expr="$2" cs="$3" sf sa
        mut_n=$((mut_n + 1))
        m_root="$WORK/mut-$mut_n"
        m_s=$(make_tree_copy "$m_root")
        sed "$expr" "$SCRIPT" >"${m_s}.new"
        if cmp -s "${m_s}.new" "$SCRIPT"; then
            bad "mutant '$name' did not apply"
            return
        fi
        mv "${m_s}.new" "$m_s"
        chmod +x "$m_s"
        if ! bash -n "$m_s" >/dev/null 2>&1; then
            bad "mutant '$name' produced invalid bash syntax"
            return
        fi
        sf=$fails
        sa=$asserts
        case_fails=0
        "case_$cs" "$m_s" >/dev/null 2>&1
        local caught=$case_fails
        fails=$sf
        asserts=$sa
        if [ "$caught" -gt 0 ]; then
            ok "mutant '$name' is caught by case_$cs ($caught assertions)"
        else
            bad "mutant '$name' SURVIVED case_$cs"
        fi
    }

    run_mut "missing SKILL.md guard bypassed" 's/\[ ! -f "\$tick_skill\/SKILL.md" \] || \[ ! -r "\$tick_skill\/SKILL.md" \]/false/' fail_closed
    run_mut "missing runner guard bypassed" 's/command -v "\$runner_bin" >\/dev\/null 2>&1 ||/false \&\&/' fail_closed
    run_mut "runner non-zero exit ignored" 's/if \[ "\$runner_rc" -ne 0 \]; then/if false; then/' fail_closed
    run_mut "damaged stop-signal loops instead of exiting 3" '/stop signal check failed after tick/{n;s/exit 3/exit 2/;}' fail_closed
    run_mut "failed clear before loop ignored" 's/if \[ "\$clear_rc" -ne 0 \]; then/if false; then/' fail_closed
    run_mut "max-iterations exits 0 instead of 2" '/reached max iterations/{n;s/exit 2/exit 0/;}' loop
}

# ---- 6. Decomposition prose boundaries & trigger disjointness ----------------
case_prose() {
    local wr_flat tk_flat wr_desc tk_desc tok
    wr_flat=$(tr '\n' ' ' <"$WORK_READY" | tr -s ' ')
    tk_flat=$(tr '\n' ' ' <"$TICK_SKILL" | tr -s ' ')

    # All 7 harnesses mapped across Tier 1/2/3 in work-ready/SKILL.md
    for tok in "Claude Code" "agy" "omp" "Codex" "Pi" "OpenClaw" "Hermes" "Tier 1" "Tier 2" "Tier 3"; do
        expect_has "$wr_flat" "$tok" "work-ready maps $tok"
    done
    # agy Tier 1 contract: schedule timer + TimerCondition="any" + manage_task + /goal compatibility
    for tok in "DurationSeconds: 300" 'TimerCondition: "any"' "manage_task" "/goal" "ScheduleWakeup" "CronCreate" "CronDelete" "loop-stop-signal.sh command" "drain-loop.sh"; do
        expect_has "$wr_flat" "$tok" "work-ready documents $tok"
    done
    # Shared config at dispatch-ready.md and NO_CONFIG
    expect_has "$wr_flat" ".claude/sassy-dog/dispatch-ready.md" "work-ready reads shared dispatch-ready.md config"
    expect_has "$wr_flat" "NO_CONFIG" "work-ready stops on NO_CONFIG"

    # dispatch-ready-tick owns zero loop-driver tools
    for tok in "ScheduleWakeup" "CronCreate" "CronList" "CronDelete" "manage_task" "TimerCondition" "/loop --until"; do
        expect_lacks "$tk_flat" "$tok" "dispatch-ready-tick owns no loop-driver token ($tok)"
    done

    # Zero continuous-drain trigger overlap: extract YAML frontmatter descriptions
    wr_desc=$(awk 'NR>1 && /^---$/{exit} NR>1{print}' "$WORK_READY" | tr '\n' ' ' | tr -s ' ')
    tk_desc=$(awk 'NR>1 && /^---$/{exit} NR>1{print}' "$TICK_SKILL" | tr '\n' ' ' | tr -s ' ')
    for tok in '"work ready items"' '"let'\''s work ready items"' '"drain it"' '"drain the backlog"' '"work the ready queue"' '"work through Ready"' '"keep shipping until Ready is empty"'; do
        expect_has "$wr_desc" "$tok" "work-ready description carries continuous trigger $tok"
    done
    for tok in '"let'\''s work ready items"' '"work the ready queue"' '"work through Ready"' '"keep shipping until Ready is empty"' '"dispatch ready items"'; do
        expect_lacks "$tk_desc" "$tok" "dispatch-ready-tick description excludes continuous trigger $tok"
    done
    expect_has "$tk_desc" '"run one dispatch-ready tick"' "dispatch-ready-tick carries explicit single-tick trigger"
}

section "1. usage"
case_usage "$SCRIPT"
section "2. dry-run"
case_dry_run "$SCRIPT"
section "3. fail-closed exit 3"
case_fail_closed "$SCRIPT"
section "4. loop execution"
case_loop "$SCRIPT"
section "5. mutation proofs"
case_mutants
section "6. decomposition prose"
case_prose

echo
if [ "$fails" -eq 0 ]; then
    echo "drain-loop tests: all green ($asserts assertions)"
    exit 0
fi
echo "drain-loop tests: $fails FAILED of $asserts assertions" >&2
exit 1
