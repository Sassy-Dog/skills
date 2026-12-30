#!/usr/bin/env bash
# test-deps-cadence-render.sh — proves setup-deps' render-cadence.sh, the
# renderer for the monthly lockfile-refresh pair (issue #509), against
# synthetic repo trees.
#
# What it pins, in the renderer's own terms:
#
#   1. LANES come from the SAME detection as dependabot.yml (detect-ecosystems.sh
#      → lib-ecosystems.sh), restricted to ecosystems with a refresh command and
#      to directories that TRACK that ecosystem's lockfile. Every such location
#      is in LANES and every lane's lockfile exists; a location without one is
#      reported as not refreshed; the other detected ecosystems are listed as
#      having no refresh command, never silently dropped.
#   2. The impl template's case arms name exactly CADENCE_ECOSYSTEMS, and each
#      arm stages that ecosystem's lockfile. The commands live in the template
#      because they run in the consumer repo; this is what stops them drifting
#      from the lib's table.
#   3. Toolchain SOURCES are derived from the repo and every source exists:
#      bun / node from CI (a version FILE CI reads, else CI's literal), else a
#      root pin file; Flutter from .fvmrc / .fvm/fvm_config.json / an exact
#      pubspec environment.flutter; Rust from rust-toolchain(.toml). A missing,
#      floating or disagreeing pin REFUSES the render (exit 4, no files), and
#      setup-deps' own rendered workflows are not read as the repo's pins.
#   3a. CI pins are read in every YAML form the fleet uses: block, flow
#      mapping (`with: { bun-version: latest }`), quoted, flow sequence and
#      expression; a commented-out pin is not one. A line-start-only reader
#      (mutation) renders what2wear's disagreeing pins instead of refusing.
#   3c. A workspace-root bun lane needs bun >= 1.4.0 (`bun update --recursive`
#      moves no member before it), refused otherwise.
#   3b. No runner fact: --runner is refused and the render runs on
#      ubuntu-latest (template version 2; the job holds the org-wide App token
#      after running package-manager code, so never the self-hosted fleet).
#   4. The two declines (exit 3, no files): a PUBLIC repo (org secrets do not
#      reach it; Sassy-Dog/platform#1054 owns that case) and a merge gate that
#      is not a queue. A repo with nothing to refresh declines too.
#   5. --compare-to fails (exit 5) a re-render that drops a committed lane.
#   6. Renders are complete: no leftover {{TOKEN}} or IF marker, both files
#      carry the generated-by marker, and the schedule-bearing render
#      references only local workflows. When actionlint is on PATH the main
#      render is linted too (test-template-actionlint.sh lints the templates
#      in CI either way).
#
#   7. The opt-in codegen workflow (#519): --codegen-command, --codegen-toolchain
#      and --codegen-globs are explicit inputs a human confirmed. All three
#      render deps-cadence-codegen.yml beside the pair; none renders nothing;
#      any other count REFUSES (exit 4). The command must be one line with no
#      single quote or {{ }}; the toolchain one of bun/node/flutter/rust with
#      the repo's own exact pin (and kept out of the impl); each glob a plain
#      relative path glob with a literal leading directory and a literal
#      extension that matches a tracked file (any tracked file, including under
#      directories lane detection ignores) and no workflow, manifest or
#      lockfile. Nine renderer mutations each flip the case that pins them.
#
#   7a. An OWNED (generated-by marker) deps-cadence-codegen.yml/.yaml already in
#      the target and NO codegen flag: exit 5 OWNED-UNMANAGED, nothing written,
#      the file named and a proposal read back from it; the three flags refresh
#      it, --keep-codegen leaves it as-is (exit 0, state kept), and a
#      hand-written file without the marker is not this case. Whitespace-only
#      values and a repeated codegen flag refuse (exit 4), as do partial inputs.
#
#   8. The all-checks gate's deadline is a per-repo setting (#706):
#      --gate-minutes N, a whole number of minutes from 5 to 300, default 45.
#      A repo that never sets it renders exactly the 45 it always had (the
#      impl's `GATE_MINUTES: "45"` and open-pr's `timeout-minutes: 60`); a set
#      value renders as itself and as N + 15 for open-pr's timeout; the summary
#      reports gate_minutes and its source. A re-sync keeps a set value: with
#      --compare-to naming the committed impl and no flag, the committed
#      `GATE_MINUTES:` is carried over (an impl from before version 13 has none,
#      so it is the default); an explicit flag wins over the committed value; a
#      repeated, non-numeric, zero-padded or out-of-range value is bad input
#      (exit 1, nothing written), as is an unreadable committed value. Five
#      renderer mutations each flip the case that pins them.
#
#   9. render-auto-merge.sh (#719), the auto-merge workflow's renderer: it picks the
#      MERGE_QUEUE or DIRECT_MERGE arm, strips the template header and sets the
#      same per-repo deadline. Precedence, highest first, each source with its own
#      case: --gate-minutes, the committed deps-cadence-impl.yml's GATE_MINUTES,
#      the value the committed auto-merge file carries, 45. The value rides one
#      `GATE_MINUTES: "N"` line (a re-render of the script's own output keeps it),
#      the job's timeout-minutes is N + 15, and the range is the one function the
#      cadence renderer calls (lib-ecosystems.sh). A source is read only when no
#      higher one supplied the value (as render-cadence.sh does), so a malformed
#      lower file does not block a render the flag or the cadence impl decides;
#      a malformed file that would be the source is refused. Bad input (a value
#      outside 5 to 300, a repeated flag, an unknown argument, a flag with no
#      value, an unparseable committed file, a path that is not a readable regular
#      file such as a typo or a directory, no --merge-gate, a template that is
#      unreadable, carries a stray token or an unknown arm, has no or two
#      GATE_MINUTES lines or no document start) exits 1 with nothing written, and
#      each case asserts its OWN guard's stderr fragment, so one guard deleted
#      turns exactly its case red. Failures that leave no out dir to inspect (no
#      --out-dir, an out dir that cannot be created or written, a missing jq, a
#      failing mktemp first on PATH) are asserted on exit and message the same
#      way; the unwritable case is skipped when run as root. Fifteen mutations of
#      the script and the shared lib each flip the check that pins them. The script
#      ships to users' Macs, and this gate is in preflight's BASH32_SET, so the
#      cases run under bash 3.2. NOT covered here: that the rendered file lints
#      (test-template-actionlint.sh lints this script's output) or that its gate
#      behaves (test-auto-merge-policy.sh reads the template, not the output).
#      Also covers `--on-workflow-run` (repeatable) and `--polling` (#790):
#      event-driven mode renders dependabot-auto-merge-event.template.yml,
#      carries committed `on.workflow_run.workflows` via `--compare-to`, ignores
#      `--cadence-impl`'s GATE_MINUTES in event mode, switches back with
#      `--polling`, reports `mode` and `trigger_workflows` in the JSON summary,
#      and refuses invalid/duplicate workflow names or conflicting flags.
#
# Mutation-proof: the arms check must fail on a template with an arm removed,
# and a template carrying an unknown token must fail the render.
#
# No gh, no network. Uses the --files-from / --root test hook that
# detect-ecosystems.sh and render-cadence.sh share; nothing in SKILL.md passes it.
#
# Wired into scripts/preflight.sh; run directly:
#   bash scripts/test-deps-cadence-render.sh
set -uo pipefail
export LC_ALL=C

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SCRIPTS="$ROOT/skills/setup-deps/scripts"
DETECT="$SCRIPTS/detect-ecosystems.sh"
RENDER="$SCRIPTS/render-cadence.sh"
IMPL_TPL="$ROOT/skills/setup-deps/references/templates/deps-cadence-impl.template.yml"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

fail=0
ok()  { echo "  ok   $*"; }
# bad also leaves a marker file: the *_case helpers run on the right of a pipe
# (`printf … | bun_case …`), so in a subshell, where `fail=1` alone is lost and
# their FAIL lines used to print while the suite still exited 0.
bad() { echo "  FAIL $*"; fail=1; : > "$WORK/.failed"; }

command -v jq >/dev/null 2>&1 || { echo "test-deps-cadence-render: jq not on PATH" >&2; exit 1; }

# tree <name> — build a repo tree from "path<TAB>content" lines on stdin
# (content may carry \n escapes) plus its file list.
tree() {
    local d="$WORK/$1" p c
    rm -rf "$d" "$d.list"; mkdir -p "$d"
    while IFS=$'\t' read -r p c; do
        [ -n "$p" ] || continue
        mkdir -p "$d/$(dirname "$p")"
        printf '%b\n' "$c" > "$d/$p"
    done
    (cd "$d" && find . -type f | sed 's#^\./##' | sort) > "$d.list"
}

# run_render <name> [args…] — detect, then render; sets RC, OUT, ERR, OUTDIR.
run_render() {
    local d="$WORK/$1"; shift
    bash "$DETECT" --files-from "$d.list" --root "$d" > "$d.detect.json" 2>/dev/null
    OUTDIR="$d.out"; rm -rf "$OUTDIR"
    OUT="$(bash "$RENDER" --detect-json "$d.detect.json" --visibility internal --merge-gate merge-queue \
        --out-dir "$OUTDIR" --files-from "$d.list" --root "$d" "$@" 2>"$d.err")"
    RC=$?
    ERR="$(cat "$d.err")"
}

# expect_rc <label> <rc> — and, for any non-zero exit, that no file was written.
expect_rc() {
    if [ "$RC" -ne "$2" ]; then
        bad "$1: exit $RC, expected $2 ($(tail -n1 <<<"$ERR"))"; return 1
    fi
    if [ "$2" -ne 0 ] && [ -e "$OUTDIR" ]; then
        bad "$1: exit $2 but files were written to the out dir"; return 1
    fi
    return 0
}
jqv() { jq -r "$1" <<<"$OUT" 2>/dev/null; }
impl_has() { grep -qF -- "$1" "$OUTDIR/deps-cadence-impl.yml"; }

# injected_awk_matches — the program between `ignore_rules_awk='` and its closing
# quote in the rendered impl, dedented by the step's 10 spaces, equals the
# lib's IGNORE_RULES_AWK (the leading newline of the variable aside).
injected_awk_matches() {
    local got want
    [ -f "$OUTDIR/deps-cadence-impl.yml" ] || return 1
    got="$(awk '/^          ignore_rules_awk=.$/ {f = 1; next} f && /^          .$/ {exit} f {sub(/^          /, ""); print}' "$OUTDIR/deps-cadence-impl.yml")"
    want="$( . "$SCRIPTS/lib-ecosystems.sh"; printf '%s' "$IGNORE_RULES_AWK" )"
    want="${want#$'\n'}"
    [ -n "$got" ] && [ "$got" = "$want" ]
}

# arms_of <impl-template> — ecosystems named by the refresh step's case arms.
arms_of() {
    awk '
        index($0, "      - name: Refresh each lane within its declared ranges") == 1 { f = 1; next }
        f && /^      - / { exit }
        f && /^              [a-z][a-z-]*\)$/ { a = $0; gsub(/[ )]/, "", a); print a }
    ' "$1" | sort -u | tr '\n' ' '
}
# arms_check <impl-template> — 0 when the arms equal CADENCE_ECOSYSTEMS and
# each arm stages its lockfile.
arms_check() {
    local tpl="$1" want got eco lock rc=0
    want="$(bash -c '. "$1"; printf "%s\n" $CADENCE_ECOSYSTEMS' _ "$SCRIPTS/lib-ecosystems.sh" | sort -u | tr '\n' ' ')"
    got="$(arms_of "$tpl")"
    if [ -z "$got" ]; then echo "no case arms found in the refresh step"; return 1; fi
    if [ "$got" != "$want" ]; then echo "template arms '$got' != CADENCE_ECOSYSTEMS '$want'"; rc=1; fi
    local sets
    for eco in $got; do
        lock="$(bash -c '. "$1"; cadence_lockfile "$2"' _ "$SCRIPTS/lib-ecosystems.sh" "$eco")" || continue
        sets="$(awk -v arm="              $eco)" '
                index($0, arm) == 1 { f = 1; next }
                f && /^              [a-z*][a-z-]*\)$/ { exit }
                f && /^[[:space:]]*set -- / { print }' "$tpl")"
        if ! grep -qF "$lock" <<<"$sets"; then
            echo "the $eco arm does not stage $lock"; rc=1
        fi
    done
    return "$rc"
}

echo "deps-cadence render:"

# --- 2. arms vs the lib table ---------------------------------------------------
if out="$(arms_check "$IMPL_TPL")"; then
    ok "template case arms = CADENCE_ECOSYSTEMS ($(arms_of "$IMPL_TPL")), each staging its lockfile"
else
    while IFS= read -r l; do bad "$l"; done <<<"$out"
fi
MUT="$WORK/mut-impl.yml"
perl -0pe 's/\n              cargo\)\n.*?;;\n//s' "$IMPL_TPL" > "$MUT"
if cmp -s "$MUT" "$IMPL_TPL"; then
    bad "mutation (arm removed) changed nothing, so it proves nothing"
elif arms_check "$MUT" >/dev/null; then
    bad "mutation (cargo arm removed) PASSED the arms check"
else
    ok "mutation (cargo arm removed) fails the arms check"
fi

# --- 1, 3, 6. a monorepo with every refreshable ecosystem ------------------------
tree mono <<'EOF'
package.json	{"name":"root","workspaces":["packages/*"]}
bun.lock	lock
packages/a/package.json	{"name":"a"}
tools/package.json	{"name":"tools"}
tools/bun.lock	lock
legacy/package.json	{"name":"legacy"}
app/pubspec.yaml	name: app\nenvironment:\n  sdk: ^3.5.0
app/pubspec.lock	lock
app/.fvmrc	{"flutter": "3.44.1"}
Cargo.toml	[workspace]\nmembers = ["crates/x"]
crates/x/Cargo.toml	[package]\nname = "x"
Cargo.lock	lock
rust-toolchain.toml	[toolchain]\nchannel = "1.85.0"\ncomponents = ["clippy"]
android/settings.gradle	include ':app'
android/build.gradle	// build
.bun-version	1.4.0
.github/workflows/ci.yml	jobs:\n  t:\n    steps:\n      - uses: oven-sh/setup-bun@v2\n        with:\n          bun-version-file: .bun-version
.github/workflows/dependabot-bun-lockfile.yml	---\n# generated-by: sassy-dog:setup-deps | template: lockfile-sync-bun | template-version: 10\njobs:\n  x:\n    steps:\n      - with:\n          bun-version: latest
EOF
run_render mono
if expect_rc "monorepo render" 0; then
    [ "$(jqv .lanes_line)" = "bun:/ bun:/tools pub:/app cargo:/" ] \
        && ok "LANES from detection: $(jqv .lanes_line)" \
        || bad "LANES is '$(jqv .lanes_line)', expected 'bun:/ bun:/tools pub:/app cargo:/'"
    [ "$(jqv '[.not_refreshed[].lane] | join(" ")')" = "bun:/legacy" ] \
        && ok "a location without its lockfile is reported as not refreshed (bun:/legacy)" \
        || bad "not_refreshed is '$(jqv '[.not_refreshed[].lane] | join(" ")')', expected bun:/legacy"
    [ "$(jqv '.no_refresh_command | join(",")')" = "github-actions,gradle" ] \
        && ok "ecosystems with no refresh command are listed: $(jqv '.no_refresh_command | join(",")')" \
        || bad "no_refresh_command is '$(jqv '.no_refresh_command | join(",")')'"
    # every refreshable location that tracks its lockfile is a lane; every lane's lockfile exists
    miss=""
    while IFS=$'\t' read -r eco dir; do
        lock="$(bash -c '. "$1"; cadence_lockfile "$2"' _ "$SCRIPTS/lib-ecosystems.sh" "$eco")" || continue
        if [ "$dir" = "/" ]; then p="$lock"; else p="${dir#/}/$lock"; fi
        if [ -f "$WORK/mono/$p" ]; then
            case " $(jqv .lanes_line) " in *" $eco:$dir "*) ;; *) miss+="$eco:$dir(missing) " ;; esac
        fi
    done < <(jq -r '.locations[] | [.ecosystem, .directory] | @tsv' "$WORK/mono.detect.json")
    for l in $(jqv .lanes_line); do
        eco="${l%%:*}"; dir="${l#*:}"
        lock="$(bash -c '. "$1"; cadence_lockfile "$2"' _ "$SCRIPTS/lib-ecosystems.sh" "$eco")"
        if [ "$dir" = "/" ]; then p="$lock"; else p="${dir#/}/$lock"; fi
        [ -f "$WORK/mono/$p" ] || miss+="$l(no $p) "
    done
    [ -z "$miss" ] && ok "every refreshable location with a lockfile is a lane, and every lane's lockfile exists" \
        || bad "lane/lockfile mismatch: $miss"
    tc="$(jqv '.toolchains | to_entries | map("\(.key)=\(.value.kind):\(.value.source)") | join(" ")')"
    [ "$tc" = "bun=file:.bun-version flutter=file:app/.fvmrc rust=file:rust-toolchain.toml" ] \
        && ok "toolchain sources derived: $tc (setup-deps' own workflow ignored)" \
        || bad "toolchain sources are '$tc'"
    srcmiss=""
    for s in $(jqv '.toolchains[] | select(.kind == "file") | .source'); do [ -f "$WORK/mono/$s" ] || srcmiss+="$s "; done
    [ -z "$srcmiss" ] && ok "every toolchain source file exists" || bad "toolchain sources missing: $srcmiss"
    impl_has 'LANES: "bun:/ bun:/tools pub:/app cargo:/"' && impl_has "bun-version-file: '.bun-version'" \
        && impl_has "PIN_FILE: 'app/.fvmrc'" && impl_has "PIN_FILE: 'rust-toolchain.toml'" \
        && ! impl_has "setup-node" && ! impl_has "bun-version: '" \
        && ok "impl renders the derived facts and only the arms they select" \
        || bad "impl render does not carry the derived facts / arms"
    # The bare ignore: holds report parses dependabot.yml with the program
    # extract_ignore_rules runs, injected at render time (#524): byte-equal.
    injected_awk_matches && ok "the impl carries lib-ecosystems.sh's IGNORE_RULES_AWK byte for byte" \
        || bad "the impl's ignore: parser is not the lib's IGNORE_RULES_AWK (a hand copy, or a re-indent that changed a byte)"
    left="$(grep -nE '\{\{[A-Za-z_]+(:[A-Za-z_]+)?\}\}' "$OUTDIR"/*.yml)"
    [ -z "$left" ] && ok "no leftover token or IF marker in either render" || bad "leftovers: $left"
    for f in deps-cadence.yml deps-cadence-impl.yml; do
        grep -qE '^# generated-by: sassy-dog:setup-deps \| template: deps-cadence(-impl)? \| template-version: [0-9]+$' "$OUTDIR/$f" \
            || bad "$f carries no generated-by marker"
    done
    nonlocal="$(grep -E '^[[:space:]]*(- )?uses:' "$OUTDIR/deps-cadence.yml" | grep -vE 'uses:[[:space:]]*\./')"
    { grep -qE '^[[:space:]]*schedule:' "$OUTDIR/deps-cadence.yml" && [ -z "$nonlocal" ]; } \
        && ok "the schedule-bearing render references only local workflows" \
        || bad "schedule-bearing render: ${nonlocal:-no schedule}"
    if command -v actionlint >/dev/null 2>&1; then
        mkdir -p "$WORK/lint/.github/workflows"
        cp "$OUTDIR"/*.yml "$WORK/lint/.github/workflows/"
        printf 'self-hosted-runner:\n  labels:\n    - sassy-dog\n' > "$WORK/lint/al.yaml"
        if lout="$(cd "$WORK/lint" && actionlint -config-file al.yaml -no-color .github/workflows/*.yml 2>&1)"; then
            ok "actionlint clean on the rendered pair"
        else
            bad "actionlint on the rendered pair: $(head -5 <<<"$lout" | tr '\n' ' ')"
        fi
    else
        echo "  skip actionlint on the rendered pair (not on PATH; test-template-actionlint.sh covers the templates)"
    fi
fi

# --- 3. toolchain pins ------------------------------------------------------------
# bun_case <name> <expect-rc> <expect-in-impl-or-err> — a one-lane bun repo plus
# the extra files on stdin.
bun_case() {
    local name="$1" rc="$2" want="$3"
    { printf 'web/package.json\t{"name":"w"}\nweb/bun.lock\tlock\n'; cat; } | tree "$name"
    run_render "$name"
    expect_rc "$name" "$rc" || return
    if [ "$rc" -eq 0 ]; then
        impl_has "$want" && ok "$name → $want" || bad "$name: impl lacks '$want'"
    else
        grep -qF -- "$want" <<<"$ERR" && [ "$(jqv '.refusals | length')" -gt 0 ] \
            && ok "$name refused (exit $rc): $want" || bad "$name: refusal does not mention '$want': $ERR"
    fi
}
CI='.github/workflows/ci.yml'
printf '%s\t      - with:\\n          bun-version: 1.3.5\n' "$CI" | bun_case "bun-ci-literal" 0 "bun-version: '1.3.5'"
printf '%s\t      - with:\\n          bun-version: "1.3.x"\n' "$CI" | bun_case "bun-ci-range" 4 "1.3.x"
printf '%s\t      - with:\\n          bun-version: latest\n' "$CI" | bun_case "bun-ci-latest" 4 "latest"
printf '%s\t      - with:\\n          bun-version: 1.3.5\\n      - with:\\n          bun-version-file: .bun-version\n.bun-version\t1.3.5\n' "$CI" \
    | bun_case "bun-ci-both-forms" 4 "both as bun-version"
printf '%s\t      - with:\\n          bun-version: 1.3.5\\n      - with:\\n          bun-version: 1.3.6\n' "$CI" | bun_case "bun-ci-disagree" 4 "2 different versions"
printf 'package.json\t{"packageManager":"bun@1.2.3+sha512.abc"}\n' | bun_case "bun-packagemanager" 0 "bun-version-file: 'package.json'"
printf 'package.json\t{"name":"r"}\n' | bun_case "bun-no-pin" 4 "bun: no pin"
printf '.bun-version\tlatest\n' | bun_case "bun-file-floating" 4 ".bun-version pins it, but not as an exact version"

# Every YAML form a CI pin takes in the fleet's workflows, not just a key at
# the start of a line. The disagree case is what2wear's real shape: six
# `with: { bun-version: latest }` and one block-style `bun-version: 1.4.0`.
printf '%s\t      - with: { bun-version: 1.4.0 }\n' "$CI" | bun_case "bun-ci-inline" 0 "bun-version: '1.4.0'"
printf '%s\t      - with: {bun-version: "1.4.0", no-cache: true}\n' "$CI" | bun_case "bun-ci-inline-multikey" 0 "bun-version: '1.4.0'"
printf '%s\t      - with: { bun-version: latest }\\n      - with: { bun-version: latest }\\n      - with:\\n          bun-version: 1.4.0\n' "$CI" \
    | bun_case "bun-ci-inline-disagree" 4 "2 different versions"
printf '%s\t      - with: { bun-version: latest }\n' "$CI" | bun_case "bun-ci-inline-latest" 4 "latest"
printf '%s\t      - with: { bun-version-file: .bun-version }\n.bun-version\t1.4.0\n' "$CI" | bun_case "bun-ci-inline-file" 0 "bun-version-file: '.bun-version'"
printf '%s\t      # with: { bun-version: latest }\\n      - with:\\n          bun-version: 1.4.0\n' "$CI" | bun_case "bun-ci-comment-ignored" 0 "bun-version: '1.4.0'"
# shellcheck disable=SC2016  # a literal GitHub expression, not shell
printf '%s\t      - with: { bun-version: ${{ matrix.bun }} }\n' "$CI" | bun_case "bun-ci-expression" 4 'matrix.bun'
printf '%s\t    strategy:\\n      matrix:\\n        bun-version: [1.4.0, latest]\n' "$CI" | bun_case "bun-ci-flow-sequence" 4 "2 different versions"

# 3d. A job that checks THIS repository out under `path: P` names its pin file
# P/F, which is the tracked F, not a second pin (a consumer's release workflow
# checks out into `ship/` and reads `ship/.bun-version`; before this the render
# refused with "2 different bun-version-file values"). Every other shape stays
# literal and refuses as before.
REL='.github/workflows/release.yml'
SHIP_CO='      - uses: actions/checkout@v4\n        with:\n          path: ship\n          sparse-checkout: |\n            /.bun-version\n      - uses: oven-sh/setup-bun@v2\n        with:\n          bun-version-file: ship/.bun-version'
ROOT_PIN="$CI"'\t      - with:\\n          bun-version-file: .bun-version\n.bun-version\t1.4.0\n'
# shellcheck disable=SC2059  # the fixtures are format strings on purpose: \t and \n build the tree
{ printf "$ROOT_PIN"; printf '%s\t%s\n' "$REL" "$SHIP_CO"; } | bun_case "bun-ci-checkout-path" 0 "bun-version-file: '.bun-version'"
# shellcheck disable=SC2059
{ printf "$ROOT_PIN"; printf '%s\t      - uses: actions/checkout@v4\\n        with: { path: ./ship/ }\\n      - with:\\n          bun-version-file: ship/.bun-version\n' "$REL"; } \
    | bun_case "bun-ci-checkout-path-flow" 0 "bun-version-file: '.bun-version'"
# shellcheck disable=SC2016,SC2059  # a literal GitHub expression, not shell
{ printf "$ROOT_PIN"; printf '%s\t      - uses: actions/checkout@v4\\n        with:\\n          repository: ${{ github.repository }}\\n          path: ship\\n      - with:\\n          bun-version-file: ship/.bun-version\n' "$REL"; } \
    | bun_case "bun-ci-checkout-path-self-repo" 0 "bun-version-file: '.bun-version'"
# shellcheck disable=SC2059
{ printf "$ROOT_PIN"; printf '%s\t      - uses: actions/checkout@v4\\n        with:\\n          repository: acme/other\\n          path: ship\\n      - with:\\n          bun-version-file: ship/.bun-version\n' "$REL"; } \
    | bun_case "bun-ci-checkout-other-repo" 4 "2 different bun-version-file values"
# shellcheck disable=SC2059
{ printf "$ROOT_PIN"; printf '%s\t      - uses: actions/upload-artifact@v4\\n        with:\\n          path: ship\\n      - with:\\n          bun-version-file: ship/.bun-version\n' "$REL"; } \
    | bun_case "bun-ci-path-not-checkout" 4 "2 different bun-version-file values"
printf '%s\t      - uses: actions/checkout@v4\\n        with:\\n          path: ship\\n      - with:\\n          bun-version-file: ship/.missing\n.bun-version\t1.4.0\n' "$REL" \
    | bun_case "bun-ci-checkout-path-untracked" 4 "'ship/.missing' is not a tracked file"
printf '%s\t      - uses: actions/checkout@v4\\n        with:\\n          path: ship\\n      - with:\\n          bun-version-file: ship2/.bun-version\n.bun-version\t1.4.0\nship2/x\tx\n' "$REL" \
    | bun_case "bun-ci-checkout-path-prefix-only" 4 "'ship2/.bun-version' is not a tracked file"
# shellcheck disable=SC2059
{ printf "$ROOT_PIN"; printf '%s\t      - uses: actions/checkout@v4\\n        with:\\n          path: ../ship\\n      - with:\\n          bun-version-file: ../ship/.bun-version\n' "$REL"; } \
    | bun_case "bun-ci-checkout-path-dotdot" 4 "2 different bun-version-file values"
# shellcheck disable=SC2059
{ printf "$ROOT_PIN"; printf '%s\t      - uses: actions/checkout@v4\\n        with:\\n          path: ship\\n          path: other\\n      - with:\\n          bun-version-file: ship/.bun-version\n' "$REL"; } \
    | bun_case "bun-ci-checkout-two-paths" 4 "2 different bun-version-file values"
# shellcheck disable=SC2059
{ printf "$ROOT_PIN"; printf '%s\t      - run: |\\n          cat <<Y\\n          - uses: actions/checkout@v4\\n            with:\\n              path: ship\\n          Y\\n      - with:\\n          bun-version-file: ship/.bun-version\n' "$REL"; } \
    | bun_case "bun-ci-checkout-in-run-block" 4 "2 different bun-version-file values"

# A workspace-root bun lane runs `bun update --recursive`, which moves the
# members only from bun 1.4.0 (1.3.5 and 1.3.14 accept the flag and move none).
ws_case() {
    local name="$1" ver="$2" rc="$3" want="$4"
    printf 'package.json\t{"name":"r","workspaces":["apps/*"]}\nbun.lock\tlock\napps/a/package.json\t{"name":"a"}\n.bun-version\t%s\n' "$ver" | tree "$name"
    run_render "$name"
    expect_rc "$name" "$rc" || return
    if [ "$rc" -eq 0 ]; then ok "$name: bun $ver renders a workspace-root lane"
    elif grep -qF -- "$want" <<<"$ERR"; then ok "$name refused (exit $rc): bun $ver on a workspace root"
    else bad "$name: refusal does not mention '$want': $ERR"; fi
}
ws_case "bun-workspace-1.3.14" 1.3.14 4 "moves workspace members only from bun 1.4.0"
ws_case "bun-workspace-1.3.5" 1.3.5 4 "moves workspace members only from bun 1.4.0"
ws_case "bun-workspace-1.4.0" 1.4.0 0 ""

# flutter_case <name> <expect-rc> <want> — a pub lane at /app plus stdin files.
flutter_case() {
    local name="$1" rc="$2" want="$3"
    { printf 'app/pubspec.lock\tlock\n'; cat; } | tree "$name"
    run_render "$name"
    expect_rc "$name" "$rc" || return
    if [ "$rc" -eq 0 ]; then
        impl_has "$want" && ok "$name → $want" || bad "$name: impl lacks '$want'"
    else
        grep -qF -- "$want" <<<"$ERR" && ok "$name refused (exit $rc): $want" || bad "$name: refusal does not mention '$want': $ERR"
    fi
}
PUB='app/pubspec.yaml\tname: app\\nenvironment:\\n  sdk: ^3.5.0'
printf "$PUB"'\napp/.fvm/fvm_config.json\t{"flutterSdkVersion": "3.47.0"}\n' | flutter_case "flutter-fvm-config" 0 "PIN_FILE: 'app/.fvm/fvm_config.json'"
printf "$PUB"'\napp/.fvmrc\t{"flutter": "stable"}\n' | flutter_case "flutter-floating" 4 "does not pin an exact Flutter version"
printf "$PUB"'\napp/.fvmrc\t{"flutter": "3.44.1"}\napp/.fvm/fvm_config.json\t{"flutterSdkVersion": "3.47.0"}\n' \
    | flutter_case "flutter-disagree" 4 "pins disagree"
printf 'app/pubspec.yaml\tname: app\\nenvironment:\\n  sdk: ^3.5.0\\n  flutter: "3.44.1"\n' | flutter_case "flutter-pubspec" 0 "PIN_FILE: 'app/pubspec.yaml'"
printf 'app/pubspec.yaml\tname: app\\nenvironment:\\n  sdk: ^3.5.0\\n  flutter: ">=3.0.0"\n' | flutter_case "flutter-constraint-only" 4 "flutter: no pin"

# rust_case <name> <expect-rc> <want>
rust_case() {
    local name="$1" rc="$2" want="$3"
    { printf 'Cargo.toml\t[package]\\nname = "r"\nCargo.lock\tlock\n'; cat; } | tree "$name"
    run_render "$name"
    expect_rc "$name" "$rc" || return
    if [ "$rc" -eq 0 ]; then
        impl_has "$want" && ok "$name → $want" || bad "$name: impl lacks '$want'"
    else
        grep -qF -- "$want" <<<"$ERR" && ok "$name refused (exit $rc): $want" || bad "$name: refusal does not mention '$want': $ERR"
    fi
}
printf 'rust-toolchain.toml\t[toolchain]\\nchannel = "stable"\n' | rust_case "rust-floating" 4 "does not pin an exact Rust toolchain"
printf 'README.md\tno toolchain\n' | rust_case "rust-missing" 4 "rust: no pin"
printf 'rust-toolchain\t1.80.0\n' | rust_case "rust-legacy-file" 0 "PIN_FILE: 'rust-toolchain'"

# node (npm lanes)
npm_case() {
    local name="$1" rc="$2" want="$3"
    { printf 'package.json\t{"name":"n"}\npackage-lock.json\t{}\n'; cat; } | tree "$name"
    run_render "$name"
    expect_rc "$name" "$rc" || return
    if [ "$rc" -eq 0 ]; then
        impl_has "$want" && ok "$name → $want" || bad "$name: impl lacks '$want'"
    else
        grep -qF -- "$want" <<<"$ERR" && ok "$name refused (exit $rc): $want" || bad "$name: refusal does not mention '$want': $ERR"
    fi
}
printf '.nvmrc\t24\n' | npm_case "node-major-only" 4 ".nvmrc pins it, but not as an exact version"
printf '.nvmrc\tv24.1.0\n' | npm_case "node-nvmrc" 0 "node-version-file: '.nvmrc'"
printf '%s\t      - with:\\n          node-version: 22.11.0\n' "$CI" | npm_case "node-ci-literal" 0 "node-version: '22.11.0'"
printf '%s\t      - with: { node-version: 22.11.0 }\n' "$CI" | npm_case "node-ci-inline" 0 "node-version: '22.11.0'"
printf '%s\t      - with: { node-version-file: .nvmrc }\n.nvmrc\t24.1.0\n' "$CI" | npm_case "node-ci-inline-file" 0 "node-version-file: '.nvmrc'"
printf '%s\t      - with: { node-version: "24" }\\n      - with:\\n          node-version: 22.11.0\n' "$CI" | npm_case "node-ci-inline-disagree" 4 "2 different versions"

# --- 4. declines -------------------------------------------------------------------
run_render mono --visibility public
if expect_rc "public repo" 3; then
    grep -qF 'Sassy-Dog/platform#1054' <<<"$ERR" && ok "a public repo is declined (exit 3) and pointed at Sassy-Dog/platform#1054" \
        || bad "public decline does not point at Sassy-Dog/platform#1054: $ERR"
fi
run_render mono --visibility PUBLIC
expect_rc "public repo (upper case, as gh prints it)" 3 && ok "visibility is matched case-insensitively (gh prints PUBLIC)"
run_render mono --merge-gate direct
expect_rc "direct-merge repo" 3 && ok "a repo without a merge queue is declined (exit 3)"
printf 'android/settings.gradle\tinclude\nandroid/build.gradle\t// b\n' | tree gradle-only
run_render gradle-only
expect_rc "nothing to refresh" 3 && ok "a repo with nothing to refresh is declined (exit 3)"

run_render mono --runner '[self-hosted, linux, sassy-dog]'
if expect_rc "--runner" 1; then
    grep -qF 'GitHub-hosted' <<<"$ERR" && ok "--runner is refused (exit 1): the cadence renders only for an ephemeral GitHub-hosted runner" \
        || bad "--runner refusal does not say why: $ERR"
fi
run_render mono
grep -qE '^[[:space:]]*runs-on: ubuntu-latest$' "$OUTDIR/deps-cadence-impl.yml" && [ "$(jqv .runner)" = "ubuntu-latest" ] \
    && ok "the render runs on ubuntu-latest, never the fleet" || bad "the render's runs-on is not ubuntu-latest"

# --- 5. --compare-to ----------------------------------------------------------------
printf -- '---\njobs:\n  refresh:\n    env:\n      LANES: "bun:/ bun:/tools pub:/app cargo:/ bun:/gone"\n' > "$WORK/committed-extra.yml"
printf -- '---\njobs:\n  refresh:\n    env:\n      LANES: "bun:/ pub:/app"\n' > "$WORK/committed-subset.yml"
run_render mono --compare-to "$WORK/committed-extra.yml"
if expect_rc "compare-to, committed lane dropped" 5; then
    grep -q 'DIVERGED committed lane bun:/gone' <<<"$ERR" && ok "a re-render that drops a committed lane is DIVERGED (exit 5)" \
        || bad "DIVERGED not reported: $ERR"
fi
run_render mono --compare-to "$WORK/committed-subset.yml"
expect_rc "compare-to, lanes added" 0 && ok "a re-render that only adds lanes passes --compare-to"

# --- 8. the gate deadline (#706) --------------------------------------------------
gate_of() { sed -n 's/^ *GATE_MINUTES: "\([^"]*\)"$/\1/p' "$OUTDIR/deps-cadence-impl.yml" | head -1; }
job_timeout_of() { awk '/^  open-pr:/ { on = 1; next } on && /^    timeout-minutes:/ { print $2; exit }' "$OUTDIR/deps-cadence-impl.yml"; }
run_render mono
if expect_rc "gate default" 0; then
    if [ "$(gate_of)" = 45 ] && [ "$(job_timeout_of)" = 60 ] && [ "$(jqv .gate_minutes)" = 45 ] && [ "$(jqv .gate_minutes_source)" = default ]; then
        ok "no setting renders the 45-minute gate and open-pr's 60-minute timeout, as before"
    else bad "default gate: GATE_MINUTES '$(gate_of)', timeout '$(job_timeout_of)', summary '$(jqv .gate_minutes)/$(jqv .gate_minutes_source)' (wanted 45, 60, 45/default)"; fi
fi
run_render mono --gate-minutes 90
if expect_rc "gate set" 0; then
    if [ "$(gate_of)" = 90 ] && [ "$(job_timeout_of)" = 105 ] && [ "$(jqv .gate_minutes)" = 90 ] && [ "$(jqv .gate_minutes_source)" = flag ]; then
        ok "--gate-minutes 90 renders GATE_MINUTES 90 and open-pr's timeout-minutes 105 (deadline + 15)"
    else bad "set gate: GATE_MINUTES '$(gate_of)', timeout '$(job_timeout_of)', summary '$(jqv .gate_minutes)/$(jqv .gate_minutes_source)' (wanted 90, 105, 90/flag)"; fi
fi
cp "$OUTDIR/deps-cadence-impl.yml" "$WORK/committed-90.yml"
run_render mono --compare-to "$WORK/committed-90.yml"
if expect_rc "gate carried over" 0; then
    if [ "$(gate_of)" = 90 ] && [ "$(job_timeout_of)" = 105 ] && [ "$(jqv .gate_minutes_source)" = carried ]; then
        ok "a re-sync with no flag keeps the committed 90 (read back from the rendered impl)"
    else bad "carry-over: GATE_MINUTES '$(gate_of)', timeout '$(job_timeout_of)', source '$(jqv .gate_minutes_source)' (wanted 90, 105, carried)"; fi
fi
run_render mono --compare-to "$WORK/committed-90.yml" --gate-minutes 30
if expect_rc "gate flag over committed" 0; then
    [ "$(gate_of)" = 30 ] && [ "$(job_timeout_of)" = 45 ] && ok "an explicit --gate-minutes wins over the committed value"         || bad "flag over committed: GATE_MINUTES '$(gate_of)', timeout '$(job_timeout_of)' (wanted 30, 45)"
fi
run_render mono --compare-to "$WORK/committed-subset.yml"
if expect_rc "gate, committed impl without a setting" 0; then
    [ "$(gate_of)" = 45 ] && [ "$(jqv .gate_minutes_source)" = default ] && ok "a committed impl with no GATE_MINUTES (before version 13) re-syncs to the default 45"         || bad "no committed setting: GATE_MINUTES '$(gate_of)', source '$(jqv .gate_minutes_source)'"
fi
for v in 4 301 0 045 abc 4.5 ''; do
    run_render mono --gate-minutes "$v"
    expect_rc "gate-minutes '$v'" 1 && ok "--gate-minutes '$v' is bad input (exit 1, nothing written)"
done
run_render mono --gate-minutes 60 --gate-minutes 70
expect_rc "gate-minutes twice" 1 && ok "a repeated --gate-minutes is bad input (exit 1)"
for form in '90' "'90'" '"90" # slow e2e' '90 # slow e2e'; do
    printf -- '---\njobs:\n  open-pr:\n    env:\n      LANES: "bun:/"\n      GATE_MINUTES: %s\n' "$form" > "$WORK/committed-form.yml"
    run_render mono --compare-to "$WORK/committed-form.yml"
    if expect_rc "gate carried, form $form" 0; then
        [ "$(gate_of)" = 90 ] && [ "$(job_timeout_of)" = 105 ] && [ "$(jqv .gate_minutes_source)" = carried ] \
            && ok "a committed GATE_MINUTES written as $form carries 90 over" \
            || bad "form $form: GATE_MINUTES '$(gate_of)', timeout '$(job_timeout_of)', source '$(jqv .gate_minutes_source)' (wanted 90, 105, carried)"
    fi
done
for form in forty "'forty'" '"90" extra' ''; do
    printf -- '---\njobs:\n  open-pr:\n    env:\n      LANES: "bun:/"\n      GATE_MINUTES: %s\n' "$form" > "$WORK/committed-form.yml"
    run_render mono --compare-to "$WORK/committed-form.yml"
    expect_rc "gate committed bad form '$form'" 1 && ok "a committed GATE_MINUTES of '$form' is bad input, never reset to 45"
done
printf -- '---\njobs:\n  open-pr:\n    env:\n      LANES: "bun:/"\n      GATE_MINUTES: "forty"\n' > "$WORK/committed-bad.yml"
run_render mono --compare-to "$WORK/committed-bad.yml"
expect_rc "unreadable committed gate" 1 && ok "an unreadable committed GATE_MINUTES is bad input, not silently reset to 45"
# --- mutation: a line-start-only pin reader must miss what2wear's shape ------------
MUTPLUG="$WORK/mutplug/skills/setup-deps"
mkdir -p "$MUTPLUG"; cp -R "$ROOT/skills/setup-deps/scripts" "$ROOT/skills/setup-deps/references" "$MUTPLUG/"
FROM='(?:^|[\s{,])' TO='^\s*' perl -0pi -e 's/\Q$ENV{FROM}\E/$ENV{TO}/' "$MUTPLUG/scripts/render-cadence.sh"
if cmp -s "$MUTPLUG/scripts/render-cadence.sh" "$RENDER"; then
    bad "mutation (inline pin ignored) changed nothing, so it proves nothing"
else
    REAL_RENDER="$RENDER"; RENDER="$MUTPLUG/scripts/render-cadence.sh"
    run_render bun-ci-inline-disagree
    RENDER="$REAL_RENDER"
    if [ "$RC" -eq 4 ]; then
        bad "mutation (inline pin ignored) still refused the what2wear shape; the case cannot tell the readers apart"
    else
        ok "mutation (inline pin ignored) renders the what2wear shape (exit $RC), which the real reader refuses"
    fi
fi
# --- 3d mutations: each checkout-path guard flips the case that pins it -------------
# co_mutant <label> <from> <to> <case> <rc-the-real-reader-gives> [<real-message>]
# — copy the plugin, replace <from> with <to> in render-cadence.sh, re-run
# <case>, and require a different exit than the real reader's, or, when the
# guard only changes WHICH refusal prints, require <real-message> to be gone.
co_mutant() {
    local label="$1" from="$2" to="$3" case_name="$4" real_rc="$5" msg="${6:-}" mp="$WORK/comut/skills/setup-deps"
    rm -rf "$WORK/comut"; mkdir -p "$mp"; cp -R "$ROOT/skills/setup-deps/scripts" "$ROOT/skills/setup-deps/references" "$mp/"
    FROM="$from" TO="$to" perl -0pi -e 's/\Q$ENV{FROM}\E/$ENV{TO}/' "$mp/scripts/render-cadence.sh"
    if cmp -s "$mp/scripts/render-cadence.sh" "$RENDER"; then
        bad "mutation ($label) changed nothing, so it proves nothing"; return
    fi
    local real="$RENDER"; RENDER="$mp/scripts/render-cadence.sh"
    run_render "$case_name"
    RENDER="$real"
    if [ -n "$msg" ] && [ "$RC" -eq "$real_rc" ]; then
        if grep -qF -- "$msg" <<<"$ERR"; then
            bad "mutation ($label): $case_name still refuses with '$msg'; the case cannot see the guard"
        else
            ok "mutation ($label) changes $case_name's refusal (no longer '$msg')"
        fi
    elif [ "$RC" -eq "$real_rc" ]; then
        bad "mutation ($label): $case_name still exits $RC; the case cannot see the guard"
    else
        ok "mutation ($label) flips $case_name (exit $RC, real reader $real_rc)"
    fi
}
co_mutant "no checkout-path resolution" 'ci_values "$filekey" | resolve_checkout_prefix' 'ci_values "$filekey"' bun-ci-checkout-path 0
co_mutant "another repository's checkout accepted" 'next if @repos > 1 ||' 'next if 0 &&' bun-ci-checkout-other-repo 4
co_mutant "any action's path: accepted" 'next unless $uses =~ m{^actions/checkout@};' '' bun-ci-path-not-checkout 4
co_mutant "run: | bodies read as steps" '$bs = length($1) if' '$bs = -1 if' bun-ci-checkout-in-run-block 4
co_mutant "checkout path not validated" 'next unless $p =~ m{^[A-Za-z0-9._@+-]+(/[A-Za-z0-9._@+-]+)*$} && $p !~ m{(^|/)\.\.?(/|$)};' '' bun-ci-checkout-path-dotdot 4
co_mutant "a step with two path: keys resolved" 'next unless @paths == 1;' 'next unless @paths >= 1;' bun-ci-checkout-two-paths 4
co_mutant "untracked remainder accepted" 'if grep -qxF -- "${f#"$p"/}" <<<"$ALL_FILES"; then' 'if true; then' bun-ci-checkout-path-untracked 4 "'ship/.missing' is not a tracked file"
# No mutant for the `"$p"/*` slash: dropping it is equivalent, because the strip
# `${f#"$p"/}` then removes nothing from ship2/… and the tracked check refuses it
# anyway. bun-ci-checkout-path-prefix-only pins the behaviour either way.

# --- 6. mutation: an unknown token must fail the render -----------------------------
sed 's/^name: Dependency cadence (impl)$/name: Dependency cadence (impl) {{UNKNOWN_FACT}}/' "$IMPL_TPL" > "$WORK/mut-token.yml"
if cmp -s "$WORK/mut-token.yml" "$IMPL_TPL"; then
    bad "mutation (unknown token) changed nothing, so it proves nothing"
else
    run_render mono --impl-template "$WORK/mut-token.yml"
    if [ "$RC" -eq 1 ] && grep -q 'left a token' <<<"$ERR" && [ ! -e "$OUTDIR" ]; then
        ok "mutation (unknown token) fails the render with nothing written"
    else
        bad "mutation (unknown token) was not refused: exit $RC"
    fi
fi

# --- 7. the optional codegen workflow (#519) ----------------------------------------
# deps-cadence-codegen.yml is opt-in. Its command, toolchain and generated-path
# globs are EXPLICIT inputs a human confirmed; the renderer refuses unless all
# three are supplied and renders nothing when none are. It never parses workflow
# YAML to derive them.
GEN="apps/mobile/lib/graphql/__generated__"
tree cg <<EOF
apps/mobile/pubspec.yaml	name: app\nenvironment:\n  sdk: ^3.5.0
apps/mobile/pubspec.lock	lock
apps/mobile/.fvmrc	{"flutter": "3.44.1"}
$GEN/weather.req.gql.dart	// generated
$GEN/weather.req.gql.g.dart	// generated
apps/mobile/test/providers/chat_test.mocks.dart	// mocks
apps/mobile/test/fixtures/odd_test.mocks.dart	// a mock under a directory the lane detection ignores
.bun-version	1.4.0
.github/workflows/ci.yml	name: ci
EOF
CG_CMD='(cd apps/mobile && flutter pub get && dart run build_runner build --delete-conflicting-outputs)'
CG_GLOBS="$GEN/*.gql.dart $GEN/*.gql.g.dart apps/mobile/test/**/*_test.mocks.dart"
cg_args=(--codegen-command "$CG_CMD" --codegen-toolchain flutter --codegen-globs "$CG_GLOBS")
cg_has() { grep -qF -- "$1" "$OUTDIR/deps-cadence-codegen.yml"; }

# cg_refused <label> <fragment> <args…> — exit 4, the reason named, no file.
cg_refused() {
    local label="$1" frag="$2"; shift 2
    run_render cg "$@"
    expect_rc "codegen: $label" 4 || return
    if grep -qF -- "$frag" <<<"$ERR" && [ "$(jqv '.refusals | length')" -gt 0 ] && [ "$(jqv '.codegen')" = "null" ]; then
        ok "codegen refused (exit 4): $label"
    else
        bad "codegen: $label — refusal does not say '$frag': $ERR"
    fi
}

run_render cg
if expect_rc "codegen absent" 0; then
    { [ ! -e "$OUTDIR/deps-cadence-codegen.yml" ] && [ "$(jqv .codegen)" = "null" ] && [ "$(jqv '.files | length')" = "2" ]; } \
        && ok "no codegen input: no codegen workflow, and the summary lists the pair only" \
        || bad "no codegen input still produced a codegen file or summary entry"
fi

run_render cg "${cg_args[@]}"
if expect_rc "codegen render" 0; then
    [ -s "$OUTDIR/deps-cadence-codegen.yml" ] && [ "$(jqv '.files | length')" = "3" ] \
        && ok "all three inputs render deps-cadence-codegen.yml beside the pair" \
        || bad "codegen file missing or not in the summary"
    grep -qE '^# generated-by: sassy-dog:setup-deps \| template: deps-cadence-codegen \| template-version: [0-9]+$' "$OUTDIR/deps-cadence-codegen.yml" \
        && ok "the codegen render carries its generated-by marker" || bad "codegen render has no generated-by marker"
    cg_has "CODEGEN_COMMAND: '$CG_CMD'" && cg_has "CODEGEN_GLOBS: '$CG_GLOBS'" \
        && ok "the confirmed command and globs are rendered verbatim" || bad "command or globs not rendered verbatim"
    cg_has "PIN_FILE: 'apps/mobile/.fvmrc'" && ! cg_has "setup-bun" && ! cg_has "setup-node" \
        && ok "only the named toolchain is set up, from the repo's own pin" || bad "codegen toolchain steps wrong"
    left="$(grep -nE '\{\{[A-Za-z_]+(:[A-Za-z_]+)?\}\}' "$OUTDIR/deps-cadence-codegen.yml")"
    [ -z "$left" ] && ok "no leftover token or IF marker in the codegen render" || bad "codegen leftovers: $left"
    # The impl is the same file it was without codegen: the codegen toolchain
    # does not leak into it.
    run_render cg; plain_impl="$(cat "$OUTDIR/deps-cadence-impl.yml")"
    run_render cg "${cg_args[@]}"
    [ "$(cat "$OUTDIR/deps-cadence-impl.yml")" = "$plain_impl" ] \
        && ok "supplying codegen leaves deps-cadence-impl.yml byte-identical" || bad "codegen inputs changed the impl render"
    if command -v actionlint >/dev/null 2>&1; then
        rm -rf "$WORK/lint2"; mkdir -p "$WORK/lint2/.github/workflows"
        cp "$OUTDIR"/*.yml "$WORK/lint2/.github/workflows/"
        printf 'self-hosted-runner:\n  labels:\n    - sassy-dog\n' > "$WORK/lint2/al.yaml"
        if lout="$(cd "$WORK/lint2" && actionlint -config-file al.yaml -no-color .github/workflows/*.yml 2>&1)"; then
            ok "actionlint clean on the rendered trio"
        else
            bad "actionlint on the rendered trio: $(head -5 <<<"$lout" | tr '\n' ' ')"
        fi
    fi
fi

# A toolchain no lane uses is still pinned from the repo, and stays out of the impl.
run_render cg --codegen-command 'bunx graphql-codegen' --codegen-toolchain bun --codegen-globs "$GEN/*.gql.dart"
if expect_rc "codegen bun" 0; then
    cg_has "bun-version-file: '.bun-version'" && ! impl_has "setup-bun" \
        && ok "a codegen-only toolchain is set up in the codegen workflow and never in the impl" \
        || bad "codegen-only bun leaked into the impl or is missing from the codegen workflow"
fi
run_render cg --codegen-command 'node gen.js' --codegen-toolchain node --codegen-globs "$GEN/*.gql.dart"
expect_rc "codegen node, no pin" 4 && grep -qF 'node: no pin' <<<"$ERR" \
    && ok "an unpinned codegen toolchain refuses like a lane's would (node: no pin)" || bad "unpinned codegen toolchain not refused: $ERR"

# Explicit means all three, or none.
cg_refused "command only" "--codegen-toolchain --codegen-globs" --codegen-command "$CG_CMD"
cg_refused "globs only" "--codegen-command --codegen-toolchain" --codegen-globs "$CG_GLOBS"
cg_refused "toolchain and globs, no command" "missing or empty: --codegen-command" --codegen-toolchain flutter --codegen-globs "$CG_GLOBS"
cg_refused "an empty command" "missing or empty: --codegen-command" --codegen-command '' --codegen-toolchain flutter --codegen-globs "$CG_GLOBS"
cg_refused "an unknown toolchain" "is not one of bun, node, flutter, rust" --codegen-command x --codegen-toolchain python --codegen-globs "$CG_GLOBS"
# The command lands in a single-quoted YAML scalar run by bash -c.
cg_refused "a single quote in the command" "single quote" --codegen-command "echo 'hi'" --codegen-toolchain flutter --codegen-globs "$CG_GLOBS"
cg_refused "a newline in the command" "one line" --codegen-command $'make gen\nrm -rf x' --codegen-toolchain flutter --codegen-globs "$CG_GLOBS"
# shellcheck disable=SC2016  # a literal GitHub expression, not shell
cg_refused "an expression in the command" "'{{' or '}}'" --codegen-command 'echo ${{ secrets.X }}' --codegen-toolchain flutter --codegen-globs "$CG_GLOBS"
# The globs are the push job's allowlist: nothing broad, nothing that is a
# workflow, manifest or lockfile, nothing that names no file.
cg_refused "a glob that is a lockfile" "a workflow, manifest or lockfile" --codegen-command x --codegen-toolchain flutter --codegen-globs "apps/mobile/*.lock"
# #526: names the deny list gained. A Podfile.lock under a glob must be refused at render time.
tree cgpods <<EOF
apps/mobile/pubspec.yaml	name: app\\nenvironment:\\n  sdk: ^3.5.0
apps/mobile/pubspec.lock	lock
apps/mobile/.fvmrc	{"flutter": "3.44.1"}
ios/Runner/Generated/a.g.dart	// generated
ios/Podfile	source
ios/Podfile.lock	lock
web/yarn.lock	lock
web/pnpm-lock.yaml	lock
web/.npmrc	rc
.github/workflows/ci.yml	name: ci
EOF
# Podfile and Gemfile have no extension, so no render-legal glob reaches them: they have no render case.
tree cgrb <<EOF
apps/mobile/pubspec.yaml	name: app\\nenvironment:\\n  sdk: ^3.5.0
apps/mobile/pubspec.lock	lock
apps/mobile/.fvmrc	{"flutter": "3.44.1"}
ios/Runner/Generated/a.g.dart	// generated
ios/Gemfile.lock	lock
web/pnpm-workspace.yaml	packages: []
.github/workflows/ci.yml	name: ci
EOF
cg_named() { # glob tree path
    run_render "$2" --codegen-command x --codegen-toolchain flutter --codegen-globs "$1"
    expect_rc "codegen: glob $1 reaches $3" 4 || return
    if grep -qF "matches $3, a workflow, manifest or lockfile" <<<"$ERR"; then ok "codegen refused glob $1 naming $3"; else bad "glob $1 refusal does not name $3: $ERR"; fi
}
cg_named "ios/**/*.lock" cgpods ios/Podfile.lock
cg_named "web/*.lock" cgpods web/yarn.lock
cg_named "web/*.yaml" cgpods web/pnpm-lock.yaml
cg_named "web/*.npmrc" cgpods web/.npmrc
cg_named "web/*.yaml" cgrb web/pnpm-workspace.yaml
cg_named "ios/*.lock" cgrb ios/Gemfile.lock
# #538: package-manager config and lockfile names added after #526.
tree cgmisc <<EOF
apps/mobile/pubspec.yaml	name: app\\nenvironment:\\n  sdk: ^3.5.0
apps/mobile/pubspec.lock	lock
apps/mobile/.fvmrc	{"flutter": "3.44.1"}
ios/Runner/Generated/a.g.dart	// generated
web/.yarnrc.yml	rc
web/bunfig.toml	rc
web/.pnpmfile.cjs	hook
web/npm-shrinkwrap.json	lock
ios/Package.resolved	lock
svc/go.sum	lock
.github/workflows/ci.yml	name: ci
EOF
cg_named "web/*.yml" cgmisc web/.yarnrc.yml
cg_named "web/*.toml" cgmisc web/bunfig.toml
cg_named "web/*.cjs" cgmisc web/.pnpmfile.cjs
cg_named "web/*.json" cgmisc web/npm-shrinkwrap.json
cg_named "ios/*.resolved" cgmisc ios/Package.resolved
cg_named "svc/*.sum" cgmisc svc/go.sum
cg_refused "a glob that reaches a manifest" "pubspec.yaml, a workflow" --codegen-command x --codegen-toolchain flutter --codegen-globs "apps/**/*.yaml"
cg_refused "a glob that reaches a workflow" "must begin with a literal directory" --codegen-command x --codegen-toolchain flutter --codegen-globs ".github/workflows/*.yml"
cg_refused "a glob that starts with a wildcard" "must begin with a literal directory" --codegen-command x --codegen-toolchain flutter --codegen-globs "**/*.dart"
cg_refused "a glob with no directory" "must begin with a literal directory" --codegen-command x --codegen-toolchain flutter --codegen-globs "weather.gql.dart"
cg_refused "a glob that names a directory, not files" "must end in a literal file extension" --codegen-command x --codegen-toolchain flutter --codegen-globs "$GEN/*"
cg_refused "a glob that ends in a wildcard extension" "must end in a literal file extension" --codegen-command x --codegen-toolchain flutter --codegen-globs "$GEN/weather.*"
cg_refused "a glob that matches no tracked file" "matches no tracked file" --codegen-command x --codegen-toolchain flutter --codegen-globs "$GEN/*.nothing.dart"
cg_refused "a glob that walks out of the repo" "not a plain relative path glob" --codegen-command x --codegen-toolchain flutter --codegen-globs "apps/../etc/*.dart"
cg_refused "a glob with shell metacharacters" "not a plain relative path glob" --codegen-command x --codegen-toolchain flutter --codegen-globs 'apps/$(id)/*.dart'
# The globs are matched against EVERY tracked file, not only the ones the lane
# detection reads: a mock under test/fixtures/ is generated code too.
run_render cg --codegen-command x --codegen-toolchain flutter --codegen-globs "apps/mobile/test/fixtures/*_test.mocks.dart"
expect_rc "codegen glob into an excluded directory" 0 && ok "a glob matches tracked files under directories the lane detection ignores (fixtures/)" \
    || bad "a glob into test/fixtures was refused"
# Declines still come first.
run_render cg --visibility public "${cg_args[@]}"
expect_rc "codegen on a public repo" 3 && ok "a public repo is declined (exit 3) whatever codegen inputs are given"
run_render cg --merge-gate direct "${cg_args[@]}"
expect_rc "codegen without a merge queue" 3 && ok "a repo without a merge queue is declined (exit 3) whatever codegen inputs are given"

# Whitespace-only values are empty; a repeated flag is refused, not last-wins.
cg_refused "a whitespace-only command" "missing or empty: --codegen-command" --codegen-command ' ' --codegen-toolchain flutter --codegen-globs "$CG_GLOBS"
cg_refused "a whitespace-only toolchain" "missing or empty: --codegen-toolchain" --codegen-command x --codegen-toolchain ' ' --codegen-globs "$CG_GLOBS"
cg_refused "whitespace-only globs" "missing or empty: --codegen-globs" --codegen-command x --codegen-toolchain flutter --codegen-globs ' '
cg_refused "a repeated command" "given more than once: --codegen-command" --codegen-command x --codegen-command y --codegen-toolchain flutter --codegen-globs "$CG_GLOBS"
cg_refused "a repeated toolchain" "given more than once: --codegen-toolchain" --codegen-command x --codegen-toolchain flutter --codegen-toolchain bun --codegen-globs "$CG_GLOBS"
cg_refused "repeated globs" "given more than once: --codegen-globs" --codegen-command x --codegen-toolchain flutter --codegen-globs "$CG_GLOBS" --codegen-globs "$CG_GLOBS"
# Partial inputs beyond the single-flag cases above.
cg_refused "toolchain only" "missing or empty: --codegen-command --codegen-globs" --codegen-toolchain flutter
cg_refused "command and globs, no toolchain" "missing or empty: --codegen-toolchain" --codegen-command x --codegen-globs "$CG_GLOBS"

# --- an OWNED codegen file left unmanaged by a flagless re-sync ---------------------
# Render it for real, plant that output in the target as the earlier run would
# have, then re-render WITHOUT the flags. The owned file must not go stale
# silently: exit 5, nothing written, the file named, the proposal read back
# from the file itself. A hand-written file (no marker) is a different case and
# must not trigger it.
run_render cg "${cg_args[@]}"
planted="$WORK/cg-owned-codegen.yml"
cp "$OUTDIR/deps-cadence-codegen.yml" "$planted"
plant_codegen() { # <tree> <source-file> [ext]
    mkdir -p "$WORK/$1/.github/workflows"
    cp "$2" "$WORK/$1/.github/workflows/deps-cadence-codegen.${3:-yml}"
}
plant_codegen cg "$planted"
run_render cg
if expect_rc "owned codegen, no flags" 5; then
    if [ "$(jqv .codegen_unmanaged.state)" = "owned-unmanaged" ] \
        && [ "$(jqv .codegen_unmanaged.file)" = ".github/workflows/deps-cadence-codegen.yml" ] \
        && grep -qF 'OWNED-UNMANAGED' <<<"$ERR" && [ "$(jqv .codegen)" = "null" ]; then
        ok "an owned codegen file with no codegen flags exits 5 (OWNED-UNMANAGED), names the file, writes nothing"
    else
        bad "owned codegen file not reported as owned-unmanaged: $ERR / $OUT"
    fi
    if [ "$(jqv .codegen_unmanaged.proposal.toolchain)" = "flutter" ] \
        && [ "$(jqv .codegen_unmanaged.proposal.command)" = "$CG_CMD" ] \
        && [ "$(jqv '.codegen_unmanaged.proposal.globs | join(" ")')" = "$CG_GLOBS" ]; then
        ok "the proposal carries the owned file's own command, toolchain and globs"
    else
        bad "owned-unmanaged proposal does not round-trip the file's values: $(jqv .codegen_unmanaged.proposal)"
    fi
fi
# The .yaml spelling is owned too.
mv "$WORK/cg/.github/workflows/deps-cadence-codegen.yml" "$WORK/cg/.github/workflows/deps-cadence-codegen.yaml"
run_render cg
expect_rc "owned codegen .yaml, no flags" 5 && ok "the .yaml spelling of the owned file is caught too" || true
mv "$WORK/cg/.github/workflows/deps-cadence-codegen.yaml" "$WORK/cg/.github/workflows/deps-cadence-codegen.yml"
# Refresh: the three flags manage it, no finding.
run_render cg "${cg_args[@]}"
{ expect_rc "owned codegen, refreshed" 0 && [ "$(jqv .codegen_unmanaged.state)" = "null" ]; } \
    && ok "supplying the three flags refreshes the owned file with no unmanaged finding" || bad "refresh of an owned codegen file reported unmanaged"
# Keep: acknowledged, the pair renders, the file is reported as kept and untouched.
before="$(cksum < "$WORK/cg/.github/workflows/deps-cadence-codegen.yml")"
run_render cg --keep-codegen
if expect_rc "owned codegen, --keep-codegen" 0 && [ "$(jqv .codegen_unmanaged.state)" = "kept" ] \
    && [ ! -e "$OUTDIR/deps-cadence-codegen.yml" ] && [ "$(jqv '.files | length')" = "2" ] \
    && [ "$before" = "$(cksum < "$WORK/cg/.github/workflows/deps-cadence-codegen.yml")" ]; then
    ok "--keep-codegen renders the pair, reports state kept, and leaves the owned file untouched"
else
    bad "--keep-codegen mishandled: $ERR / $OUT"
fi
run_render cg --keep-codegen "${cg_args[@]}"
[ "$RC" -eq 1 ] && ok "--keep-codegen with codegen flags is bad input (exit 1)" || bad "--keep-codegen with codegen flags exited $RC"
# A hand-written file (no marker) is not the owned case.
rm -f "$WORK/cg/.github/workflows/deps-cadence-codegen.yml"
printf 'name: my own codegen\non: pull_request\n' > "$WORK/cg/.github/workflows/deps-cadence-codegen.yml"
run_render cg
{ expect_rc "hand-written codegen, no flags" 0 && [ "$(jqv .codegen_unmanaged)" = "null" ]; } \
    && ok "a hand-written deps-cadence-codegen.yml (no marker) does not trigger OWNED-UNMANAGED" \
    || bad "a hand-written codegen file was treated as owned: $ERR"
rm -f "$WORK/cg/.github/workflows/deps-cadence-codegen.yml"

# Mutations of the renderer itself. Each must flip the case that pins it.
mutate_render() { # <name> <from> <to> <case-fn> <expect-rc-without-the-rule: not this> [file, default render-cadence.sh]
    local name="$1" from="$2" to="$3" fn="$4" want_not="$5" file="${6:-render-cadence.sh}" real="$RENDER"
    local mp="$WORK/mutcg-$RANDOM/skills/setup-deps"
    mkdir -p "$mp"; cp -R "$ROOT/skills/setup-deps/scripts" "$ROOT/skills/setup-deps/references" "$mp/"
    FROM="$from" TO="$to" perl -0pi -e 's/\Q$ENV{FROM}\E/$ENV{TO}/' "$mp/scripts/$file"
    if cmp -s "$mp/scripts/$file" "$SCRIPTS/$file"; then
        bad "mutation ($name) changed nothing, so it proves nothing"; return
    fi
    RENDER="$mp/scripts/render-cadence.sh"
    "$fn"
    RENDER="$real"
    if [ "$RC" -eq "$want_not" ]; then
        bad "mutation ($name) still behaves as before (exit $RC); no case pins that rule"
    else
        ok "mutation ($name) changes the outcome (exit $RC, was $want_not)"
    fi
}
case_command_only() { run_render cg --codegen-command "$CG_CMD"; grep -qF 'all three of --codegen-command' <<<"$ERR" || RC=99; }
case_lockfile_glob() { run_render cg --codegen-command x --codegen-toolchain flutter --codegen-globs "apps/mobile/*.lock"; }
case_no_match() { run_render cg --codegen-command x --codegen-toolchain flutter --codegen-globs "$GEN/*.nothing.dart"; }
case_quote() { run_render cg --codegen-command "echo 'hi'" --codegen-toolchain flutter --codegen-globs "$CG_GLOBS"; }
case_wild_first() { run_render cg --codegen-command x --codegen-toolchain flutter --codegen-globs "**/*.dart"; }
case_dir_only() { run_render cg --codegen-command x --codegen-toolchain flutter --codegen-globs "$GEN/*"; }
case_bun_codegen() { run_render cg --codegen-command 'bunx graphql-codegen' --codegen-toolchain bun --codegen-globs "$GEN/*.gql.dart"; if grep -qF "setup-bun" "$OUTDIR/deps-cadence-impl.yml"; then RC=99; fi; }
mutate_render "all-three check dropped" 'if [ -n "$cg_missing" ]; then' 'if false; then' case_command_only 4
mutate_render "lockfile/manifest check dropped" 'if [[ "$f" =~ $cg_denied ]]; then bad_hit' 'if false; then bad_hit' case_lockfile_glob 4
mutate_render "no-match check dropped" 'elif [ "$hits" -eq 0 ]; then' 'elif false; then' case_no_match 4
mutate_render "single-quote check dropped" 'elif [[ "$CODEGEN_COMMAND" == *"'"'"'"* ]]; then' 'elif false; then' case_quote 4
mutate_render "literal-directory check dropped" 'if [ "$first" = "$g" ] || [[ "$first" == *[*?]* ]] || [[ "$first" == .git* ]]; then' 'if false; then' case_wild_first 4
mutate_render "literal-extension check dropped" 'if ! [[ "${g##*/}" =~ \.[A-Za-z0-9]{1,8}$ ]]; then' 'if false; then' case_dir_only 4
case_hand_written() { printf 'name: mine\n' > "$WORK/cg/.github/workflows/deps-cadence-codegen.yml"; run_render cg; rm -f "$WORK/cg/.github/workflows/deps-cadence-codegen.yml"; }
case_owned_unmanaged() { plant_codegen cg "$planted"; run_render cg; rm -f "$WORK/cg/.github/workflows/deps-cadence-codegen.yml"; }
mutate_render "owned-unmanaged exit dropped" 'if [ -n "$UNMANAGED_FILE" ] && [ "$KEEP_CODEGEN" -eq 0 ]; then' 'if false; then' case_owned_unmanaged 5
mutate_render "owned marker check dropped" "grep -qE 'generated-by: [^ ]+ \\| template: deps-cadence-codegen( |\$)' \"\$ROOT/\$f\" || continue" ':' case_hand_written 0
mutate_render "codegen toolchain flags leak into the impl" 'render "$IMPL_TPL" "${IMPL_FLAGS#,}"' 'render "$IMPL_TPL" "${IMPL_FLAGS#,}${TF_bun}"' case_bun_codegen 0

case_awk_injection() { run_render mono; injected_awk_matches || RC=99; }
mutate_render "ignore: parser injected unindented" 'printf '"'"'%s%s\n'"'"' "${line%%[![:space:]]*}" "$aline"' 'printf '"'"'%s\n'"'"' "$aline"' case_awk_injection 0
mutate_render "ignore: parser not injected" "if [ \"\$trimmed\" = '{{IGNORE_RULES_AWK}}' ]; then" "if false; then" case_awk_injection 0

# 8, mutations (#706)
case_gate_set() { run_render mono --gate-minutes 90; { [ "$(gate_of)" = 90 ] && [ "$(job_timeout_of)" = 105 ]; } || RC=99; }
case_gate_carry() { run_render mono --compare-to "$WORK/committed-90.yml"; [ "$(gate_of)" = 90 ] || RC=99; }
case_gate_bad() { printf -- '---\njobs:\n  open-pr:\n    env:\n      LANES: "bun:/"\n      GATE_MINUTES: forty\n' > "$WORK/committed-form.yml"; run_render mono --compare-to "$WORK/committed-form.yml"; grep -q 'carries a GATE_MINUTES line' <<<"$ERR" || RC=99; }
case_gate_range() { run_render mono --gate-minutes 301; }
mutate_render "gate setting ignored" 'GATE_MINUTES="$GATE_MINUTES_ARG"; GATE_SOURCE=flag' 'GATE_MINUTES=45; GATE_SOURCE=flag' case_gate_set 0
mutate_render "carry-over dropped" 'GATE_MINUTES="$carried"; GATE_SOURCE=carried' 'GATE_MINUTES=45; GATE_SOURCE=carried' case_gate_carry 0
mutate_render "job timeout not deadline + 15" '$((GATE_MINUTES + 15))' '60' case_gate_set 0
mutate_render "unparseable committed value tolerated" '|| die "--compare-to '"'"'$COMPARE_TO'"'"' carries a GATE_MINUTES line' '|| GATE_MINUTES=45; true || die "--compare-to '"'"'$COMPARE_TO'"'"' carries a GATE_MINUTES line' case_gate_bad 1
mutate_render "range check dropped (it lives in lib-ecosystems.sh)" '[ "$1" -ge 5 ] && [ "$1" -le 300 ]' 'true' case_gate_range 1 lib-ecosystems.sh


# --- 9. render-auto-merge.sh (#719) ------------------------------------------------
# The auto-merge workflow's renderer: the merge-strategy arm, the header strip and
# the all-checks gate's deadline. Same range rule as --gate-minutes (one function in
# lib-ecosystems.sh). This script ships to users' Macs and this gate is in
# preflight's BASH32_SET, so every case below also runs under bash 3.2 there.
AM="$SCRIPTS/render-auto-merge.sh"
AMOUT="$WORK/am.out"

# run_am [args…] — sets RC, OUT, ERR; renders into $AMOUT (removed first).
run_am() {
    rm -rf "$AMOUT"
    OUT="$(bash "$AM" --out-dir "$AMOUT" "$@" 2>"$WORK/am.err")"
    RC=$?
    ERR="$(cat "$WORK/am.err")"
}
am_file() { echo "$AMOUT/dependabot-auto-merge.yml"; }
am_gate() { sed -n 's/^ *GATE_MINUTES: "\([^"]*\)"$/\1/p' "$(am_file)" | head -1; }
am_job() { sed -n 's/^    timeout-minutes: \([0-9]*\).*$/\1/p' "$(am_file)" | head -1; }
am_src() { jq -r .gate_minutes_source <<<"$OUT"; }
am_sum() { jq -r .gate_minutes <<<"$OUT"; }
# am_is <minutes> <source> — the render carries the value, its job timeout (+15), and reports both.
am_is() {
    [ "$RC" -eq 0 ] && [ "$(am_gate)" = "$1" ] && [ "$(am_job)" = "$(($1 + 15))" ] && [ "$(am_sum)" = "$1" ] && [ "$(am_src)" = "$2" ]
}
# committed files carrying a value, and one carrying none
printf -- '---\njobs:\n  open-pr:\n    env:\n      LANES: "bun:/"\n      GATE_MINUTES: "120"\n' > "$WORK/am-cadence-120.yml"
printf -- '---\njobs:\n  open-pr:\n    env:\n      LANES: "bun:/"\n' > "$WORK/am-cadence-none.yml"
printf -- '---\njobs:\n  auto-merge:\n    steps:\n      - env:\n          GATE_MINUTES: "60"\n' > "$WORK/am-committed-60.yml"
printf -- '---\njobs:\n  auto-merge:\n    steps:\n      - env:\n          GATE_MINUTES: forty\n' > "$WORK/am-committed-bad.yml"
printf -- '---\njobs:\n  open-pr:\n    env:\n      GATE_MINUTES: "301"\n' > "$WORK/am-cadence-bad.yml"

# The arms: the queue render keeps the plain-arm step and drops the direct one, and
# the other way round; both strip the header and keep the generated-by line.
run_am --merge-gate merge-queue
if [ "$RC" -eq 0 ] && grep -qF 'name: Enqueue minor/patch' "$(am_file)" && ! grep -qF 'Auto-merge minor/patch once checks pass' "$(am_file)"; then
    ok "--merge-gate merge-queue renders the MERGE_QUEUE arm and drops DIRECT_MERGE"
else bad "queue arm: exit $RC ($ERR)"; fi
run_am --merge-gate direct
if [ "$RC" -eq 0 ] && grep -qF 'Auto-merge minor/patch once checks pass' "$(am_file)" && ! grep -qF 'name: Enqueue minor/patch' "$(am_file)"; then
    ok "--merge-gate direct renders the DIRECT_MERGE arm and drops MERGE_QUEUE"
else bad "direct arm: exit $RC ($ERR)"; fi
if [ "$(head -1 "$(am_file)")" = "---" ] && grep -qF 'generated-by: sassy-dog:setup-deps | template: dependabot-auto-merge | template-version: ' <<<"$(sed -n 2p "$(am_file)")" \
    && ! grep -qE '^# (TEMPLATE|Rendered by)|\{\{[A-Za-z_:]+\}\}' "$(am_file)"; then
    ok "the render starts at the --- line with the generated-by marker second, and carries no header or {{TOKEN}}"
else bad "the render's header was not stripped, or a token survived"; fi

# The four sources of the deadline, one case each, then the order between them.
run_am --merge-gate direct
am_is 45 default && ok "no source renders 45, job timeout-minutes 60, source default" \
    || bad "default: GATE_MINUTES '$(am_gate)', job '$(am_job)', summary '$(am_sum)/$(am_src)' (wanted 45, 60, 45/default)"
run_am --merge-gate direct --compare-to "$WORK/am-committed-60.yml"
am_is 60 carried && ok "source 3: the committed auto-merge file's value is carried (60, job 75)" \
    || bad "carried: GATE_MINUTES '$(am_gate)', job '$(am_job)', summary '$(am_sum)/$(am_src)' (wanted 60, 75, 60/carried)"
run_am --merge-gate direct --cadence-impl "$WORK/am-cadence-120.yml"
am_is 120 cadence && ok "source 2: the committed deps-cadence-impl.yml's GATE_MINUTES is used (120, job 135)" \
    || bad "cadence: GATE_MINUTES '$(am_gate)', job '$(am_job)', summary '$(am_sum)/$(am_src)' (wanted 120, 135, 120/cadence)"
run_am --merge-gate direct --gate-minutes 90
am_is 90 flag && ok "source 1: --gate-minutes 90 renders 90, job 105, source flag" \
    || bad "flag: GATE_MINUTES '$(am_gate)', job '$(am_job)', summary '$(am_sum)/$(am_src)' (wanted 90, 105, 90/flag)"
run_am --merge-gate direct --compare-to "$WORK/am-committed-60.yml" --cadence-impl "$WORK/am-cadence-120.yml"
am_is 120 cadence && ok "the cadence impl wins over the committed auto-merge file" \
    || bad "cadence over carried: '$(am_gate)/$(am_src)' (wanted 120/cadence)"
run_am --merge-gate direct --compare-to "$WORK/am-committed-60.yml" --cadence-impl "$WORK/am-cadence-none.yml"
am_is 60 carried && ok "a cadence impl with no GATE_MINUTES line falls through to the committed auto-merge file" \
    || bad "cadence without a value: '$(am_gate)/$(am_src)' (wanted 60/carried)"
run_am --merge-gate direct --compare-to "$WORK/am-committed-60.yml" --cadence-impl "$WORK/am-cadence-120.yml" --gate-minutes 30
am_is 30 flag && ok "an explicit --gate-minutes wins over both committed files" \
    || bad "flag over committed: '$(am_gate)/$(am_src)' (wanted 30/flag)"
# A re-render of its own output keeps the value: it is read back from the line it wrote.
run_am --merge-gate merge-queue --gate-minutes 90
cp "$(am_file)" "$WORK/am-rendered-90.yml"
run_am --merge-gate merge-queue --compare-to "$WORK/am-rendered-90.yml"
am_is 90 carried && ok "a re-render of the script's own output keeps the raised deadline (read back from its GATE_MINUTES line)" \
    || bad "re-render of its own output: '$(am_gate)/$(am_src)' (wanted 90/carried)"

# Bad input: exit 1, nothing written, and the message that guard writes. Each case
# names a fragment of its OWN guard's stderr, so deleting one guard turns exactly
# its case red even when a later guard would still exit 1 (rule 7).
am_bad() { # <label> <stderr fragment> <args…>
    local label="$1" frag="$2"; shift 2
    run_am "$@"
    if [ "$RC" -eq 1 ] && [ ! -e "$AMOUT" ] && grep -qF -- "$frag" <<<"$ERR"; then ok "$label is bad input (exit 1, nothing written, says '$frag')"
    else bad "$label: exit $RC, out dir present: $([ -e "$AMOUT" ] && echo yes || echo no), stderr: $ERR (wanted '$frag')"; fi
}
for v in 4 301 0 045 abc 4.5 ''; do am_bad "--gate-minutes '$v'" "is not a whole number of minutes" --merge-gate direct --gate-minutes "$v"; done
am_bad "a repeated --gate-minutes" "was given 2 times" --merge-gate direct --gate-minutes 60 --gate-minutes 70
am_bad "an unknown argument" "unknown argument '--bogus'" --merge-gate direct --bogus
am_bad "a trailing --gate-minutes with no value" "--gate-minutes needs a value" --merge-gate direct --gate-minutes
am_bad "a trailing --compare-to with no value" "--compare-to needs a value" --merge-gate direct --compare-to
am_bad "a committed auto-merge file with an unparseable value" "carries a GATE_MINUTES line" --merge-gate direct --compare-to "$WORK/am-committed-bad.yml"
am_bad "a cadence impl with an out-of-range value" "carries a GATE_MINUTES line" --merge-gate direct --cadence-impl "$WORK/am-cadence-bad.yml"
am_bad "an unreadable --compare-to" "is not a readable file" --merge-gate direct --compare-to "$WORK/does-not-exist.yml"
am_bad "an unreadable --cadence-impl" "is not a readable file" --merge-gate direct --cadence-impl "$WORK/does-not-exist.yml"
mkdir -p "$WORK/am-adir"
am_bad "a directory as --compare-to" "--compare-to '$WORK/am-adir' is not a readable file" --merge-gate direct --compare-to "$WORK/am-adir"
am_bad "a directory as --cadence-impl" "--cadence-impl '$WORK/am-adir' is not a readable file" --merge-gate direct --cadence-impl "$WORK/am-adir"
am_bad "no --merge-gate" "is not merge-queue or direct" --gate-minutes 60
am_bad "--merge-gate none" "is not merge-queue or direct" --merge-gate none
am_bad "no --out-dir" "--out-dir needs a value" --merge-gate direct --out-dir
am_bad "an unreadable template" "cannot read the template" --merge-gate direct --template "$WORK/does-not-exist.yml"

# Lazy precedence (as render-cadence.sh does): a source is read only when no higher
# one supplied the value, so a malformed LOWER file does not block the render.
run_am --merge-gate direct --gate-minutes 30 --compare-to "$WORK/am-committed-bad.yml"
am_is 30 flag && ok "a valid --gate-minutes never reads a malformed --compare-to" || bad "flag over a bad --compare-to: exit $RC, '$(am_gate)/$(am_src)', $ERR (wanted 30/flag)"
run_am --merge-gate direct --gate-minutes 30 --cadence-impl "$WORK/am-cadence-bad.yml"
am_is 30 flag && ok "a valid --gate-minutes never reads a malformed --cadence-impl" || bad "flag over a bad --cadence-impl: exit $RC, '$(am_gate)/$(am_src)', $ERR (wanted 30/flag)"
run_am --merge-gate direct --cadence-impl "$WORK/am-cadence-120.yml" --compare-to "$WORK/am-committed-bad.yml"
am_is 120 cadence && ok "a valid --cadence-impl never reads a malformed --compare-to" || bad "cadence over a bad --compare-to: exit $RC, '$(am_gate)/$(am_src)', $ERR (wanted 120/cadence)"
run_am --merge-gate direct --cadence-impl "$WORK/does-not-exist.yml" --gate-minutes 30
am_is 30 flag && ok "a valid --gate-minutes never reads an unreadable --cadence-impl" || bad "flag over a missing --cadence-impl: exit $RC (wanted 30/flag)"
# A cadence impl with no GATE_MINUTES line does not stop the next source being read.
am_bad "a cadence impl with no value and a malformed --compare-to" "carries a GATE_MINUTES line" --merge-gate direct --cadence-impl "$WORK/am-cadence-none.yml" --compare-to "$WORK/am-committed-bad.yml"

# Failures outside the arguments: run the script directly (no out dir to assert on).
am_fail() { # <label> <stderr fragment> <command words…>
    local label="$1" frag="$2"; shift 2
    OUT="$(env "$@" 2>&1)"; RC=$?
    if [ "$RC" -eq 1 ] && grep -qF -- "$frag" <<<"$OUT"; then ok "$label is a failure (exit 1, says '$frag')"
    else bad "$label: exit $RC, output: $OUT (wanted '$frag')"; fi
}
am_fail "no --out-dir" "--out-dir is required" bash "$AM" --merge-gate direct
: > "$WORK/am-blocker"
am_fail "an out dir that cannot be created" "cannot create '$WORK/am-blocker/sub'" bash "$AM" --merge-gate direct --out-dir "$WORK/am-blocker/sub"
am_fail "a missing jq" "jq not on PATH" PATH=/nonexistent-bin /bin/bash "$AM" --merge-gate direct --out-dir "$WORK/am-nojq"
mkdir -p "$WORK/am-fakebin"
printf '#!/bin/sh\nexit 1\n' > "$WORK/am-fakebin/mktemp"; chmod +x "$WORK/am-fakebin/mktemp"
am_fail "a scratch directory that cannot be created (a failing mktemp first on PATH)" "cannot create a scratch directory" PATH="$WORK/am-fakebin:$PATH" bash "$AM" --merge-gate direct --out-dir "$WORK/am-nomk"
# An out dir that exists but cannot be written (root ignores the mode, so skipped there).
if [ "$(id -u)" -ne 0 ]; then
    mkdir -p "$WORK/am-ro"; chmod 555 "$WORK/am-ro"
    am_fail "an unwritable out dir" "cannot write '$WORK/am-ro/dependabot-auto-merge.yml'" bash "$AM" --merge-gate direct --out-dir "$WORK/am-ro"
    chmod 755 "$WORK/am-ro"
    [ ! -e "$WORK/am-ro/dependabot-auto-merge.yml" ] && ok "an unwritable out dir leaves no file behind" || bad "an unwritable out dir left a file"
fi
# A template with a token this script does not set, an arm it does not know, no
# GATE_MINUTES line, two of them, or no document start refuses the render rather than
# shipping it. Each case has its own guard's message.
printf -- '---\nname: x {{UNKNOWN_FACT}}\nenv:\n  GATE_MINUTES: "{{GATE_MINUTES}}"\n' >"$WORK/am-tpl-token.yml"
printf -- '---\nenv:\n  GATE_MINUTES: "{{GATE_MINUTES}}"\n# {{IF:OTHER}}\nx: 1\n# {{ENDIF}}\n' > "$WORK/am-tpl-arm.yml"
printf -- '---\nname: x\n' > "$WORK/am-tpl-noline.yml"
printf -- '---\nenv:\n  GATE_MINUTES: "{{GATE_MINUTES}}"\n  GATE_MINUTES: "{{GATE_MINUTES}}"\n' > "$WORK/am-tpl-twolines.yml"
printf -- 'no document start\n' > "$WORK/am-tpl-nodoc.yml"
am_bad "a template with a token no substitution sets" "unsubstituted token" --merge-gate direct --template "$WORK/am-tpl-token.yml"
am_bad "a template with an arm the script does not know" "this script does not know" --merge-gate direct --template "$WORK/am-tpl-arm.yml"
am_bad "a template with no GATE_MINUTES line" "exactly one 'GATE_MINUTES" --merge-gate direct --template "$WORK/am-tpl-noline.yml"
am_bad "a template with two GATE_MINUTES lines" "exactly one 'GATE_MINUTES" --merge-gate direct --template "$WORK/am-tpl-twolines.yml"
am_bad "a template with no document start" "the render is empty" --merge-gate direct --template "$WORK/am-tpl-nodoc.yml"

# Mutations: break one rule in a COPY of the scripts, confirm the check that pins it
# fails. Each check passes on the real script (the cases above).
am_mutate() { # <name> <file> <from> <to> <check-fn>
    local name="$1" file="$2" from="$3" to="$4" fn="$5" mp="$WORK/mutam-$RANDOM/skills/setup-deps" real="$AM"
    mkdir -p "$mp"; cp -R "$ROOT/skills/setup-deps/scripts" "$ROOT/skills/setup-deps/references" "$mp/"
    FROM="$from" TO="$to" perl -0pi -e 's/\Q$ENV{FROM}\E/$ENV{TO}/' "$mp/scripts/$file"
    if cmp -s "$mp/scripts/$file" "$SCRIPTS/$file"; then bad "mutation ($name) changed nothing, so it proves nothing"; return; fi
    AM="$mp/scripts/render-auto-merge.sh"
    if "$fn"; then bad "mutation ($name) still passes its check; no case pins that rule"; else ok "mutation ($name) fails its check"; fi
    AM="$real"
}
amc_flag() { run_am --merge-gate direct --gate-minutes 90 --cadence-impl "$WORK/am-cadence-120.yml" --compare-to "$WORK/am-committed-60.yml"; am_is 90 flag; }
amc_cadence() { run_am --merge-gate direct --cadence-impl "$WORK/am-cadence-120.yml" --compare-to "$WORK/am-committed-60.yml"; am_is 120 cadence; }
amc_carried() { run_am --merge-gate direct --compare-to "$WORK/am-committed-60.yml"; am_is 60 carried; }
amc_default() { run_am --merge-gate direct; am_is 45 default; }
amc_job() { run_am --merge-gate direct --gate-minutes 90; am_is 90 flag; }
amc_range() { run_am --merge-gate direct --gate-minutes 301; [ "$RC" -eq 1 ] && [ ! -e "$AMOUT" ]; }
amc_committed_range() { run_am --merge-gate direct --cadence-impl "$WORK/am-cadence-bad.yml"; [ "$RC" -eq 1 ] && [ ! -e "$AMOUT" ]; }
amc_arm() { run_am --merge-gate merge-queue; [ "$RC" -eq 0 ] && grep -qF 'name: Enqueue minor/patch' "$(am_file)" && ! grep -qF 'Auto-merge minor/patch once checks pass' "$(am_file)"; }
amc_header() { run_am --merge-gate direct; [ "$RC" -eq 0 ] && [ "$(head -1 "$(am_file)")" = "---" ]; }
amc_token() { run_am --merge-gate direct --template "$WORK/am-tpl-token.yml"; [ "$RC" -eq 1 ]; }
amc_missing() { run_am --merge-gate direct --compare-to "$WORK/does-not-exist.yml"; [ "$RC" -eq 1 ]; }
amc_dir() { run_am --merge-gate direct --compare-to "$WORK/am-adir"; [ "$RC" -eq 1 ] && [ ! -e "$AMOUT" ]; }
amc_lazy_flag() { run_am --merge-gate direct --gate-minutes 30 --cadence-impl "$WORK/am-cadence-bad.yml"; am_is 30 flag; }
amc_lazy_cadence() { run_am --merge-gate direct --cadence-impl "$WORK/am-cadence-120.yml" --compare-to "$WORK/am-committed-bad.yml"; am_is 120 cadence; }
am_mutate "the flag no longer wins" render-auto-merge.sh 'if [ "$GATE_N" -eq 1 ]; then GATE_MINUTES="$GATE_MINUTES_ARG"; GATE_SOURCE=flag; fi' 'true' amc_flag
am_mutate "the cadence impl is ignored" render-auto-merge.sh 'GATE_MINUTES="$COMMITTED_VALUE"; GATE_SOURCE=cadence' 'true' amc_cadence
am_mutate "the cadence impl loses to the committed file" render-auto-merge.sh 'read_committed "--cadence-impl" "$CADENCE_IMPL"' 'read_committed "--cadence-impl" ""' amc_cadence
am_mutate "the committed file's value is dropped" render-auto-merge.sh 'GATE_MINUTES="$COMMITTED_VALUE"; GATE_SOURCE=carried' 'true' amc_carried
am_mutate "the default is not 45" render-auto-merge.sh 'GATE_MINUTES=45' 'GATE_MINUTES=30' amc_default
am_mutate "the job timeout is not the deadline + 15" render-auto-merge.sh '$((GATE_MINUTES + 15))' '60' amc_job
am_mutate "the range rule is dropped (in the shared lib)" lib-ecosystems.sh '[ "$1" -ge 5 ] && [ "$1" -le 300 ]; }' 'true; }' amc_range
am_mutate "a committed value is not range-checked" render-auto-merge.sh 'gate_minutes_ok "$v" || die' 'true || die' amc_committed_range
am_mutate "the arms are swapped" render-auto-merge.sh 'merge-queue) ARM=MERGE_QUEUE; DROP=DIRECT_MERGE ;;' 'merge-queue) ARM=DIRECT_MERGE; DROP=MERGE_QUEUE ;;' amc_arm
am_mutate "the header is not stripped" render-auto-merge.sh '[ "$line" = "---" ] || continue' 'true' amc_header
am_mutate "a leftover token is shipped" render-auto-merge.sh 'if grep -qE '"'"'\{\{[A-Za-z_]+(:[A-Za-z_]+)?\}\}'"'"' "$WORK/out.yml"; then' 'if false; then' amc_token
am_mutate "an unreadable committed file reads as no setting" render-auto-merge.sh '{ [ -f "$2" ] && [ -r "$2" ]; } || die "$1 '"'"'$2'"'"' is not a readable file"' 'true' amc_missing
am_mutate "a directory passes for a committed file" render-auto-merge.sh '{ [ -f "$2" ] && [ -r "$2" ]; }' '[ -r "$2" ]' amc_dir
am_mutate "the cadence impl is read even when the flag supplied the value" render-auto-merge.sh '    if [ "$GATE_SOURCE" = default ]; then
        read_committed "--cadence-impl"' '    if true; then
        read_committed "--cadence-impl"' amc_lazy_flag
am_mutate "--compare-to is read even when the cadence impl supplied the value" render-auto-merge.sh '    if [ "$GATE_SOURCE" = default ]; then
        read_committed "--compare-to"' '    if true; then
        read_committed "--compare-to"' amc_lazy_cadence

# --- 9b. render-auto-merge.sh event-driven mode (#790) ------------------------
am_mode() { jq -r .mode <<<"$OUT"; }
am_wfs()  { jq -c .trigger_workflows <<<"$OUT"; }

# Default polling summary includes mode and empty trigger_workflows.
run_am --merge-gate merge-queue
if [ "$RC" -eq 0 ] && [ "$(am_mode)" = "polling" ] && [ "$(am_wfs)" = "[]" ]; then
    ok "polling render summary reports mode=polling and trigger_workflows=[]"
else
    bad "polling render summary: exit $RC, mode='$(am_mode)', trigger_workflows='$(am_wfs)'"
fi

# --on-workflow-run renders dependabot-auto-merge-event.template.yml for both arms.
for gate_kind in merge-queue direct; do
    run_am --merge-gate "$gate_kind" --on-workflow-run "CI" --on-workflow-run "E2E Tests (iOS & Android)"
    if [ "$RC" -eq 0 ] \
        && [ "$(am_mode)" = "workflow_run" ] \
        && [ "$(am_wfs)" = '["CI","E2E Tests (iOS & Android)"]' ] \
        && [ "$(jq -r .gate_minutes <<<"$OUT")" = "null" ] \
        && [ "$(jq -r .gate_minutes_source <<<"$OUT")" = "null" ] \
        && grep -qF "template: dependabot-auto-merge-event | template-version: " "$(am_file)" \
        && grep -qF "workflows: ['CI', 'E2E Tests (iOS & Android)']" "$(am_file)" \
        && grep -qF "timeout-minutes: 10" "$(am_file)" \
        && ! grep -qE '^[[:space:]]*GATE_MINUTES:' "$(am_file)"; then
        ok "event-driven render ($gate_kind) emits workflow_run template, trigger_workflows, timeout-minutes 10, no GATE_MINUTES"
    else
        bad "event-driven render ($gate_kind): exit $RC, out='$OUT', err='$ERR'"
    fi
done

# Carry-over via --compare-to (flow list and block sequence) without flags.
cp "$(am_file)" "$WORK/am-event-committed.yml"
run_am --merge-gate direct --compare-to "$WORK/am-event-committed.yml"
if [ "$RC" -eq 0 ] && [ "$(am_mode)" = "workflow_run" ] && [ "$(am_wfs)" = '["CI","E2E Tests (iOS & Android)"]' ]; then
    ok "flagless --compare-to carries forward on.workflow_run.workflows automatically"
else
    bad "flagless --compare-to carry-over: exit $RC, mode='$(am_mode)', wfs='$(am_wfs)', err='$ERR'"
fi

cat > "$WORK/am-event-block.yml" <<'YML'
---
name: Dependabot auto-merge
on:
  workflow_run:
    workflows:
      - Build
      - "Test / Lint"
    types: [completed]
YML
run_am --merge-gate merge-queue --compare-to "$WORK/am-event-block.yml"
if [ "$RC" -eq 0 ] && [ "$(am_mode)" = "workflow_run" ] && [ "$(am_wfs)" = '["Build","Test / Lint"]' ]; then
    ok "flagless --compare-to carries forward block-sequence workflows too"
else
    bad "block-sequence carry-over: exit $RC, mode='$(am_mode)', wfs='$(am_wfs)', err='$ERR'"
fi

# Explicit --on-workflow-run replaces committed workflow list.
run_am --merge-gate merge-queue --compare-to "$WORK/am-event-committed.yml" --on-workflow-run "Fast CI"
if [ "$RC" -eq 0 ] && [ "$(am_mode)" = "workflow_run" ] && [ "$(am_wfs)" = '["Fast CI"]' ]; then
    ok "explicit --on-workflow-run overrides committed workflows"
else
    bad "explicit --on-workflow-run override: exit $RC, wfs='$(am_wfs)', err='$ERR'"
fi

# --cadence-impl GATE_MINUTES is ignored in event-driven mode (flag and carried).
run_am --merge-gate merge-queue --on-workflow-run "CI" --cadence-impl "$WORK/am-cadence-120.yml"
if [ "$RC" -eq 0 ] && [ "$(am_mode)" = "workflow_run" ]; then
    ok "--on-workflow-run ignores --cadence-impl's GATE_MINUTES"
else
    bad "--on-workflow-run with --cadence-impl: exit $RC, err='$ERR'"
fi
run_am --merge-gate merge-queue --compare-to "$WORK/am-event-committed.yml" --cadence-impl "$WORK/am-cadence-bad.yml"
if [ "$RC" -eq 0 ] && [ "$(am_mode)" = "workflow_run" ]; then
    ok "carried event-driven --compare-to ignores --cadence-impl rather than failing re-sync"
else
    bad "carried event-driven with --cadence-impl: exit $RC, err='$ERR'"
fi

# --polling opts back out from event-driven to polling.
run_am --merge-gate merge-queue --compare-to "$WORK/am-event-committed.yml" --polling
if [ "$RC" -eq 0 ] && [ "$(am_mode)" = "polling" ] && am_is 45 default && grep -qF 'template: dependabot-auto-merge |' "$(am_file)"; then
    ok "--polling reverts an event-driven workflow back to polling mode (default 45)"
else
    bad "--polling revert: exit $RC, mode='$(am_mode)', err='$ERR'"
fi
run_am --merge-gate direct --compare-to "$WORK/am-event-committed.yml" --polling --cadence-impl "$WORK/am-cadence-120.yml"
if [ "$RC" -eq 0 ] && [ "$(am_mode)" = "polling" ] && am_is 120 cadence; then
    ok "--polling with --cadence-impl uses cadence's GATE_MINUTES"
else
    bad "--polling with --cadence-impl: exit $RC, err='$ERR'"
fi

# Event-mode error paths (each checks its own stderr fragment, exit 1, nothing written).
am_bad "empty --on-workflow-run" "must not be empty" --merge-gate direct --on-workflow-run ""
am_bad "whitespace-only --on-workflow-run" "must not be whitespace-only" --merge-gate direct --on-workflow-run "   "
am_bad "single quote in workflow name" "must not contain quotes" --merge-gate direct --on-workflow-run "CI's"
am_bad "double quote in workflow name" "must not contain quotes" --merge-gate direct --on-workflow-run 'CI "fast"'
am_bad "newline in workflow name" "newline or control character" --merge-gate direct --on-workflow-run $'CI\nTest'
am_bad "control char in workflow name" "newline or control character" --merge-gate direct --on-workflow-run $'CI\tTest'
am_bad "opening template token in workflow name" "must not contain '{{' or '}}'" --merge-gate direct --on-workflow-run "CI {{x}}"
am_bad "closing template token in workflow name" "must not contain '{{' or '}}'" --merge-gate direct --on-workflow-run "CI}}"
am_bad "backslash in workflow name" "must not contain a backslash" --merge-gate direct --on-workflow-run 'CI\Test'
am_bad "duplicate workflow name" "was given twice" --merge-gate direct --on-workflow-run "CI" --on-workflow-run "CI"
am_bad "trailing --on-workflow-run with no value" "--on-workflow-run needs a value" --merge-gate direct --on-workflow-run
am_bad "--on-workflow-run combined with --polling" "cannot be combined with --polling" --merge-gate direct --on-workflow-run "CI" --polling
am_bad "--on-workflow-run combined with --gate-minutes" "cannot be combined with --on-workflow-run" --merge-gate direct --on-workflow-run "CI" --gate-minutes 90
am_bad "carried event-driven --compare-to combined with --gate-minutes without --polling" "cannot be combined with an event-driven --compare-to" --merge-gate direct --compare-to "$WORK/am-event-committed.yml" --gate-minutes 90

printf -- '---\non:\n  workflow_run:\n    workflows: []\n' > "$WORK/am-event-empty.yml"
am_bad "committed workflow_run with empty workflows list" "carries invalid workflow_run.workflows" --merge-gate direct --compare-to "$WORK/am-event-empty.yml"
printf -- '---\non:\n  workflow_run:\n    types: [completed]\n' > "$WORK/am-event-nowfs.yml"
am_bad "committed workflow_run with missing workflows key" "carries invalid workflow_run.workflows" --merge-gate direct --compare-to "$WORK/am-event-nowfs.yml"
printf -- '---\non:\n  workflow_run:\n    workflows: ["bad'\''quote"]\n' > "$WORK/am-event-badwf.yml"
am_bad "committed workflow_run with disallowed quote in name" "carries invalid workflow_run.workflows" --merge-gate direct --compare-to "$WORK/am-event-badwf.yml"

printf -- '---\nenv:\n  TRIGGER_WORKFLOWS: {{TRIGGER_WORKFLOWS}}\n' > "$WORK/am-tpl-no-wr.yml"
am_bad "event template missing workflow_run trigger" "does not carry a workflow_run trigger" --merge-gate direct --on-workflow-run "CI" --template "$WORK/am-tpl-no-wr.yml"

# Event-mode mutations of render-auto-merge.sh.
amc_ev_carry() { run_am --merge-gate direct --compare-to "$WORK/am-event-committed.yml"; [ "$RC" -eq 0 ] && [ "$(am_mode)" = "workflow_run" ]; }
amc_ev_cad_ignore() { run_am --merge-gate merge-queue --on-workflow-run "CI" --cadence-impl "$WORK/am-cadence-bad.yml"; [ "$RC" -eq 0 ] && [ "$(am_mode)" = "workflow_run" ]; }
amc_ev_conflict_gm() { run_am --merge-gate direct --on-workflow-run "CI" --gate-minutes 90; [ "$RC" -eq 1 ] && [ ! -e "$AMOUT" ]; }
amc_ev_conflict_poll() { run_am --merge-gate direct --on-workflow-run "CI" --polling; [ "$RC" -eq 1 ] && [ ! -e "$AMOUT" ]; }
amc_ev_dup() { run_am --merge-gate direct --on-workflow-run "CI" --on-workflow-run "CI"; [ "$RC" -eq 1 ] && [ ! -e "$AMOUT" ]; }
amc_ev_quotes() { run_am --merge-gate direct --on-workflow-run "CI's"; [ "$RC" -eq 1 ] && [ ! -e "$AMOUT" ]; }
amc_ev_braces() { run_am --merge-gate direct --on-workflow-run "CI}}"; [ "$RC" -eq 1 ] && [ ! -e "$AMOUT" ]; }
amc_ev_ctrl() { run_am --merge-gate direct --on-workflow-run $'CI\nTest'; [ "$RC" -eq 1 ] && [ ! -e "$AMOUT" ]; }

am_mutate "event carry-over dropped" render-auto-merge.sh '    if read_committed_workflows "--compare-to" "$COMPARE_TO"; then' '    if false; then' amc_ev_carry
am_mutate "cadence-impl read in workflow_run mode" render-auto-merge.sh 'if [ "$MODE" = polling ]; then' 'if true; then' amc_ev_cad_ignore
am_mutate "--gate-minutes with --on-workflow-run allowed" render-auto-merge.sh 'if [ "$WORKFLOW_RUN_FLAG" -eq 1 ] && [ "$GATE_N" -gt 0 ]; then' 'if false; then' amc_ev_conflict_gm
am_mutate "--polling with --on-workflow-run allowed" render-auto-merge.sh 'if [ "$WORKFLOW_RUN_FLAG" -eq 1 ] && [ "$POLLING_FLAG" -eq 1 ]; then' 'if false; then' amc_ev_conflict_poll
am_mutate "duplicate workflow name allowed" render-auto-merge.sh '    if [ -n "$WORKFLOW_LINES" ] && grep -qxF -- "$wf" <<<"$WORKFLOW_LINES"; then' '    if false; then' amc_ev_dup
am_mutate "quotes in workflow name allowed" render-auto-merge.sh '*"'"'"'"*|*'"'"'"'"'"'*) die "$src workflow name' 'never-match) die "$src workflow name' amc_ev_quotes
am_mutate "template braces in workflow name allowed" render-auto-merge.sh '*"{{"*|*"}}"*) die "$src workflow name' 'never-match) die "$src workflow name' amc_ev_braces
am_mutate "control char in workflow name allowed" render-auto-merge.sh "if [ \"\$(printf '%s' \"\$wf\" | LC_ALL=C tr -cd '[:cntrl:]' | wc -c | tr -d ' ')\" -ne 0 ]; then" 'if false; then' amc_ev_ctrl


[ -e "$WORK/.failed" ] && fail=1
exit "$fail"
