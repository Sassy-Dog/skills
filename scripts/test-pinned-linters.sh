#!/usr/bin/env bash
# test-pinned-linters.sh — proves scripts/install-pinned-linters.sh and
# preflight.sh's local pinned-linter PATH lookup (issue #791).
#
# Covers:
#   1. Happy-path install and idempotent re-run for linux/x86_64 (uses ci.yml's
#      SHELLCHECK_SHA256 / ACTIONLINT_SHA256 without gh).
#   2. Happy-path install and idempotent re-run for darwin/arm64 (uses gh api
#      .assets[].digest for shellcheck and checksums.txt / gh api fallback for
#      actionlint).
#   3. SHA-256 mismatch fails closed without creating or overwriting cached
#      binaries (linux/x86_64 and darwin/arm64, both linters).
#   4. Missing/unreadable/unparseable pin in ci.yml fails closed.
#   5. Missing/empty/malformed digest on darwin/arm64 fails closed.
#   6. Download failure fails closed.
#   7. Unwritable cache dir fails closed (skipped when running as root).
#   8. Real .github/workflows/ci.yml pins resolve cleanly in --print-path.
#   9. --print-path and preflight.sh prefer matching cached binaries over
#      mismatched PATH binaries (zero WARN lines) and fall back offline cleanly
#      when cache is absent, stale, or under CI=true.
#  10. Mutants proving the SHA-256 mismatch and pin-read checks are load-bearing.
#
# Parallel-safe (#567): its own mktemp -d, no writes inside checkout, no network,
# no real gh, no fixed paths.
set -uo pipefail
export LC_ALL=C

REPO_ROOT="$(git rev-parse --show-toplevel 2>/dev/null)" || { echo "test-pinned-linters: not in a git repo" >&2; exit 1; }
INSTALLER="$REPO_ROOT/scripts/install-pinned-linters.sh"
PREFLIGHT="$REPO_ROOT/scripts/preflight.sh"
CHECKER="$REPO_ROOT/scripts/check-linter-versions.sh"
REAL_CI_YML="$REPO_ROOT/.github/workflows/ci.yml"

for f in "$INSTALLER" "$PREFLIGHT" "$CHECKER" "$REAL_CI_YML"; do
    [ -r "$f" ] || { echo "test-pinned-linters: missing $f" >&2; exit 1; }
done

WORK="$(mktemp -d "${TMPDIR:-/tmp}/pinned-linters.XXXXXX")" || { echo "test-pinned-linters: no scratch dir" >&2; exit 1; }
trap 'chmod -R u+rwx "$WORK" 2>/dev/null || true; rm -rf "$WORK"' EXIT

pass=0
fail=0
ok()  { pass=$((pass + 1)); echo "  ok   $*" >&2; }
bad() { fail=$((fail + 1)); echo "  FAIL $*" >&2; }

sha256_of() {
    if command -v sha256sum >/dev/null 2>&1; then
        sha256sum "$1" | awk '{print tolower($1)}'
    else
        shasum -a 256 "$1" | awk '{print tolower($1)}'
    fi
}

# Build a clean base PATH holding standard system tools needed by the scripts
# without exposing the host's own shellcheck, actionlint, or gh.
BASE_BIN="$WORK/base-bin"
mkdir -p "$BASE_BIN"
for tool in bash sh awk sed grep head tr cut cat cp mv mkdir rm rmdir chmod mktemp tar xz gzip uname dirname readlink xargs env wc diff sort uniq git curl date sleep ln ps; do
    p="$(command -v "$tool" 2>/dev/null || true)"
    [ -n "$p" ] && [ ! -e "$BASE_BIN/$tool" ] && ln -s "$p" "$BASE_BIN/$tool"
done
for tool in sha256sum shasum xcode-select; do
    p="$(command -v "$tool" 2>/dev/null || true)"
    [ -n "$p" ] && [ ! -e "$BASE_BIN/$tool" ] && ln -s "$p" "$BASE_BIN/$tool"
done

# Build fake release archives under $WORK/mirror for versions v0.12.0 and 1.7.7.
SC_VER="v0.12.0"
AL_VER="1.7.7"
MIRROR="$WORK/mirror"
STAGE="$WORK/stage"

build_sc_tarball() {
    local os="$1" sc_arch="$2" marker="$3"
    local asset="shellcheck-${SC_VER}.${os}.${sc_arch}.tar.xz"
    local dl_dir="$MIRROR/koalaman/shellcheck/releases/download/${SC_VER}"
    local sdir="$STAGE/sc-${os}-${sc_arch}"
    mkdir -p "$dl_dir" "$sdir/shellcheck-${SC_VER}"
    cat >"$sdir/shellcheck-${SC_VER}/shellcheck" <<EOF
#!/bin/sh
if [ "\${1:-}" = "--version" ]; then
    echo "ShellCheck - shell script analysis tool"
    echo "version: 0.12.0"
    exit 0
fi
echo "MARKER:$marker"
exit 0
EOF
    chmod +x "$sdir/shellcheck-${SC_VER}/shellcheck"
    tar -cJf "$dl_dir/$asset" -C "$sdir" "shellcheck-${SC_VER}"
    sha256_of "$dl_dir/$asset"
}

build_al_tarball() {
    local os="$1" al_arch="$2" marker="$3"
    local asset="actionlint_${AL_VER}_${os}_${al_arch}.tar.gz"
    local dl_dir="$MIRROR/rhysd/actionlint/releases/download/v${AL_VER}"
    local sdir="$STAGE/al-${os}-${al_arch}"
    mkdir -p "$dl_dir" "$sdir"
    cat >"$sdir/actionlint" <<EOF
#!/bin/sh
if [ "\${1:-}" = "-version" ]; then
    echo "1.7.7"
    exit 0
fi
echo "MARKER:$marker"
exit 0
EOF
    chmod +x "$sdir/actionlint"
    tar -czf "$dl_dir/$asset" -C "$sdir" actionlint
    sha256_of "$dl_dir/$asset"
}

SC_LINUX_SHA="$(build_sc_tarball linux x86_64 linux-sc)"
AL_LINUX_SHA="$(build_al_tarball linux amd64 linux-al)"
SC_DARWIN_SHA="$(build_sc_tarball darwin aarch64 darwin-sc)"
AL_DARWIN_SHA="$(build_al_tarball darwin arm64 darwin-al)"

AL_CHECKSUMS_FILE="$MIRROR/rhysd/actionlint/releases/download/v${AL_VER}/actionlint_${AL_VER}_checksums.txt"
cat >"$AL_CHECKSUMS_FILE" <<EOF
${AL_DARWIN_SHA}  actionlint_${AL_VER}_darwin_arm64.tar.gz
${AL_LINUX_SHA}  actionlint_${AL_VER}_linux_amd64.tar.gz
EOF

CI_FIX="$WORK/ci-linux.yml"
cat >"$CI_FIX" <<EOF
env:
  SHELLCHECK_VERSION: ${SC_VER}
  SHELLCHECK_SHA256: ${SC_LINUX_SHA}
  ACTIONLINT_VERSION: ${AL_VER}
  ACTIONLINT_SHA256: ${AL_LINUX_SHA}
EOF

# Stub gh helper factory: writes $dir/gh returning specified digests.
make_stub_gh() {
    local dir="$1" sc_digest="$2" al_digest="$3"
    mkdir -p "$dir"
    cat >"$dir/gh" <<EOF
#!/bin/sh
args="\$*"
case "\$args" in
    *"repos/koalaman/shellcheck/"*)
        [ -n "${sc_digest}" ] && printf '%s\n' "${sc_digest}"
        exit 0
        ;;
    *"repos/rhysd/actionlint/"*)
        [ -n "${al_digest}" ] && printf '%s\n' "${al_digest}"
        exit 0
        ;;
esac
exit 1
EOF
    chmod +x "$dir/gh"
}

# --- 1. Happy-path + idempotent re-run for linux/x86_64 ----------------------
C1="$WORK/cache-1"
OUT1="$(PATH="$BASE_BIN" LINTER_CACHE_DIR="$C1" LINTER_CI_YML="$CI_FIX" \
    LINTER_OS=linux LINTER_ARCH=x86_64 LINTER_DOWNLOAD_BASE="file://$MIRROR" \
    bash "$INSTALLER" 2>&1)"
RC1=$?
sc1="$C1/shellcheck-${SC_VER}/bin/shellcheck"
al1="$C1/actionlint-${AL_VER}/bin/actionlint"
if [ "$RC1" -eq 0 ] && [ -x "$sc1" ] && [ -x "$al1" ] &&
   [ "$("$sc1")" = "MARKER:linux-sc" ] && [ "$("$al1")" = "MARKER:linux-al" ]; then
    ok "1a. linux/x86_64 install succeeds with ci.yml SHA-256 and no gh"
else
    bad "1a. linux/x86_64 install failed (rc=$RC1): $OUT1"
fi

OUT1B="$(PATH="$BASE_BIN" LINTER_CACHE_DIR="$C1" LINTER_CI_YML="$CI_FIX" \
    LINTER_OS=linux LINTER_ARCH=x86_64 LINTER_DOWNLOAD_BASE="file://$WORK/nonexistent" \
    bash "$INSTALLER" 2>&1)"
RC1B=$?
if [ "$RC1B" -eq 0 ] && [ -x "$sc1" ] && [ -x "$al1" ]; then
    ok "1b. linux/x86_64 idempotent re-run succeeds without downloading"
else
    bad "1b. linux/x86_64 idempotent re-run failed (rc=$RC1B): $OUT1B"
fi

# --- 2. Happy-path + idempotent re-run for darwin/arm64 ----------------------
GH2="$WORK/gh-ok"
make_stub_gh "$GH2" "sha256:${SC_DARWIN_SHA}" ""
C2="$WORK/cache-2"
OUT2="$(PATH="$GH2:$BASE_BIN" LINTER_CACHE_DIR="$C2" LINTER_CI_YML="$CI_FIX" \
    LINTER_OS=darwin LINTER_ARCH=arm64 LINTER_DOWNLOAD_BASE="file://$MIRROR" \
    bash "$INSTALLER" 2>&1)"
RC2=$?
sc2="$C2/shellcheck-${SC_VER}/bin/shellcheck"
al2="$C2/actionlint-${AL_VER}/bin/actionlint"
if [ "$RC2" -eq 0 ] && [ -x "$sc2" ] && [ -x "$al2" ] &&
   [ "$("$sc2")" = "MARKER:darwin-sc" ] && [ "$("$al2")" = "MARKER:darwin-al" ]; then
    ok "2a. darwin/arm64 install succeeds via gh api + checksums.txt"
else
    bad "2a. darwin/arm64 install failed (rc=$RC2): $OUT2"
fi

OUT2B="$(PATH="$BASE_BIN" LINTER_CACHE_DIR="$C2" LINTER_CI_YML="$CI_FIX" \
    LINTER_OS=darwin LINTER_ARCH=arm64 LINTER_DOWNLOAD_BASE="file://$WORK/nonexistent" \
    bash "$INSTALLER" 2>&1)"
RC2B=$?
if [ "$RC2B" -eq 0 ] && [ -x "$sc2" ] && [ -x "$al2" ]; then
    ok "2b. darwin/arm64 idempotent re-run succeeds without network or gh"
else
    bad "2b. darwin/arm64 idempotent re-run failed (rc=$RC2B): $OUT2B"
fi

# 2c: actionlint gh api fallback when checksums.txt is absent
MIRROR_NOCHK="$WORK/mirror-nochk"
mkdir -p "$MIRROR_NOCHK/koalaman/shellcheck/releases/download/${SC_VER}"
mkdir -p "$MIRROR_NOCHK/rhysd/actionlint/releases/download/v${AL_VER}"
cp "$MIRROR/koalaman/shellcheck/releases/download/${SC_VER}/shellcheck-${SC_VER}.darwin.aarch64.tar.xz" \
    "$MIRROR_NOCHK/koalaman/shellcheck/releases/download/${SC_VER}/"
cp "$MIRROR/rhysd/actionlint/releases/download/v${AL_VER}/actionlint_${AL_VER}_darwin_arm64.tar.gz" \
    "$MIRROR_NOCHK/rhysd/actionlint/releases/download/v${AL_VER}/"
GH2C="$WORK/gh-both"
make_stub_gh "$GH2C" "sha256:${SC_DARWIN_SHA}" "sha256:${AL_DARWIN_SHA}"
C2C="$WORK/cache-2c"
OUT2C="$(PATH="$GH2C:$BASE_BIN" LINTER_CACHE_DIR="$C2C" LINTER_CI_YML="$CI_FIX" \
    LINTER_OS=darwin LINTER_ARCH=arm64 LINTER_DOWNLOAD_BASE="file://$MIRROR_NOCHK" \
    bash "$INSTALLER" 2>&1)"
RC2C=$?
if [ "$RC2C" -eq 0 ] && [ -x "$C2C/actionlint-${AL_VER}/bin/actionlint" ]; then
    ok "2c. darwin/arm64 actionlint falls back to gh api digest when checksums.txt is absent"
else
    bad "2c. darwin/arm64 gh api fallback failed (rc=$RC2C): $OUT2C"
fi

# --- 3. SHA-256 mismatch fails closed without creating/overwriting -----------
BAD_SHA="0000000000000000000000000000000000000000000000000000000000000000"
CI_BAD_SC="$WORK/ci-bad-sc.yml"
sed "s/${SC_LINUX_SHA}/${BAD_SHA}/" "$CI_FIX" >"$CI_BAD_SC"
C3A="$WORK/cache-3a"
OUT3A="$(PATH="$BASE_BIN" LINTER_CACHE_DIR="$C3A" LINTER_CI_YML="$CI_BAD_SC" \
    LINTER_OS=linux LINTER_ARCH=x86_64 LINTER_DOWNLOAD_BASE="file://$MIRROR" \
    bash "$INSTALLER" 2>&1)"
RC3A=$?
if [ "$RC3A" -ne 0 ] && [ ! -e "$C3A/shellcheck-${SC_VER}/bin/shellcheck" ] && [ ! -e "$C3A/actionlint-${AL_VER}/bin/actionlint" ]; then
    ok "3a. linux/x86_64 shellcheck SHA-256 mismatch fails closed without caching either binary"
else
    bad "3a. linux/x86_64 shellcheck SHA-256 mismatch did not fail closed (rc=$RC3A): $OUT3A"
fi

# 3b: actionlint mismatch must not overwrite pre-cached shellcheck or install actionlint
CI_BAD_AL="$WORK/ci-bad-al.yml"
sed "s/${AL_LINUX_SHA}/${BAD_SHA}/" "$CI_FIX" >"$CI_BAD_AL"
C3B="$WORK/cache-3b"
mkdir -p "$C3B/shellcheck-${SC_VER}/bin"
printf '#!/bin/sh\necho PREEXISTING\n' >"$C3B/shellcheck-${SC_VER}/bin/shellcheck"
chmod +x "$C3B/shellcheck-${SC_VER}/bin/shellcheck"
OUT3B="$(PATH="$BASE_BIN" LINTER_CACHE_DIR="$C3B" LINTER_CI_YML="$CI_BAD_AL" \
    LINTER_OS=linux LINTER_ARCH=x86_64 LINTER_DOWNLOAD_BASE="file://$MIRROR" \
    bash "$INSTALLER" 2>&1)"
RC3B=$?
if [ "$RC3B" -ne 0 ] && [ ! -e "$C3B/actionlint-${AL_VER}/bin/actionlint" ] &&
   [ "$("$C3B/shellcheck-${SC_VER}/bin/shellcheck")" = "PREEXISTING" ]; then
    ok "3b. linux/x86_64 actionlint SHA-256 mismatch fails closed without creating actionlint or overwriting shellcheck"
else
    bad "3b. linux/x86_64 actionlint mismatch check failed (rc=$RC3B): $OUT3B"
fi

# 3c: darwin/arm64 shellcheck digest mismatch
GH3C="$WORK/gh-bad-sc"
make_stub_gh "$GH3C" "sha256:${BAD_SHA}" ""
C3C="$WORK/cache-3c"
OUT3C="$(PATH="$GH3C:$BASE_BIN" LINTER_CACHE_DIR="$C3C" LINTER_CI_YML="$CI_FIX" \
    LINTER_OS=darwin LINTER_ARCH=arm64 LINTER_DOWNLOAD_BASE="file://$MIRROR" \
    bash "$INSTALLER" 2>&1)"
RC3C=$?
if [ "$RC3C" -ne 0 ] && [ ! -e "$C3C/shellcheck-${SC_VER}/bin/shellcheck" ] && [ ! -e "$C3C/actionlint-${AL_VER}/bin/actionlint" ]; then
    ok "3c. darwin/arm64 shellcheck gh digest mismatch fails closed"
else
    bad "3c. darwin/arm64 shellcheck digest mismatch did not fail closed (rc=$RC3C): $OUT3C"
fi

# 3d: darwin/arm64 actionlint checksums.txt mismatch
MIRROR_BADCHK="$WORK/mirror-badchk"
cp -R "$MIRROR" "$MIRROR_BADCHK"
printf '%s  actionlint_%s_darwin_arm64.tar.gz\n' "$BAD_SHA" "$AL_VER" \
    >"$MIRROR_BADCHK/rhysd/actionlint/releases/download/v${AL_VER}/actionlint_${AL_VER}_checksums.txt"
C3D="$WORK/cache-3d"
OUT3D="$(PATH="$GH2:$BASE_BIN" LINTER_CACHE_DIR="$C3D" LINTER_CI_YML="$CI_FIX" \
    LINTER_OS=darwin LINTER_ARCH=arm64 LINTER_DOWNLOAD_BASE="file://$MIRROR_BADCHK" \
    bash "$INSTALLER" 2>&1)"
RC3D=$?
if [ "$RC3D" -ne 0 ] && [ ! -e "$C3D/actionlint-${AL_VER}/bin/actionlint" ] && [ ! -e "$C3D/shellcheck-${SC_VER}/bin/shellcheck" ]; then
    ok "3d. darwin/arm64 actionlint checksums.txt mismatch fails closed"
else
    bad "3d. darwin/arm64 actionlint checksums.txt mismatch did not fail closed (rc=$RC3D): $OUT3D"
fi

# --- 4. Missing/unreadable pin in ci.yml fails closed ------------------------
check_pin_fail() {
    local label="$1" yml="$2"
    local cdir="$WORK/cache-pin-$label"
    local out rc
    out="$(PATH="$BASE_BIN" LINTER_CACHE_DIR="$cdir" LINTER_CI_YML="$yml" \
        LINTER_OS=linux LINTER_ARCH=x86_64 LINTER_DOWNLOAD_BASE="file://$MIRROR" \
        bash "$INSTALLER" 2>&1)"
    rc=$?
    if [ "$rc" -ne 0 ] && [ ! -e "$cdir" ]; then
        ok "4 ($label): missing/unreadable pin fails closed"
    else
        bad "4 ($label): expected non-zero and no cache (rc=$rc): $out"
    fi
}

check_pin_fail "absent-ci-yml" "$WORK/does-not-exist.yml"
grep -v 'SHELLCHECK_VERSION' "$CI_FIX" >"$WORK/ci-nosc.yml"
check_pin_fail "missing-shellcheck-ver" "$WORK/ci-nosc.yml"
grep -v 'ACTIONLINT_VERSION' "$CI_FIX" >"$WORK/ci-noal.yml"
check_pin_fail "missing-actionlint-ver" "$WORK/ci-noal.yml"
sed 's/ACTIONLINT_VERSION: .*/ACTIONLINT_VERSION: latest/' "$CI_FIX" >"$WORK/ci-latest.yml"
check_pin_fail "unparseable-version" "$WORK/ci-latest.yml"
grep -v 'SHELLCHECK_SHA256' "$CI_FIX" >"$WORK/ci-noscsha.yml"
check_pin_fail "missing-shellcheck-sha" "$WORK/ci-noscsha.yml"
grep -v 'ACTIONLINT_SHA256' "$CI_FIX" >"$WORK/ci-noalsha.yml"
check_pin_fail "missing-actionlint-sha" "$WORK/ci-noalsha.yml"

# --- 5. Missing/empty/malformed digest fails closed --------------------------
GH5A="$WORK/gh-empty"
make_stub_gh "$GH5A" "" ""
C5A="$WORK/cache-5a"
OUT5A="$(PATH="$GH5A:$BASE_BIN" LINTER_CACHE_DIR="$C5A" LINTER_CI_YML="$CI_FIX" \
    LINTER_OS=darwin LINTER_ARCH=arm64 LINTER_DOWNLOAD_BASE="file://$MIRROR" \
    bash "$INSTALLER" 2>&1)"
RC5A=$?
if [ "$RC5A" -ne 0 ] && [ ! -e "$C5A/shellcheck-${SC_VER}/bin/shellcheck" ]; then
    ok "5a. darwin/arm64 empty gh digest for shellcheck fails closed"
else
    bad "5a. empty gh digest did not fail closed (rc=$RC5A): $OUT5A"
fi

C5B="$WORK/cache-5b"
OUT5B="$(PATH="$GH2:$BASE_BIN" LINTER_CACHE_DIR="$C5B" LINTER_CI_YML="$CI_FIX" \
    LINTER_OS=darwin LINTER_ARCH=arm64 LINTER_DOWNLOAD_BASE="file://$MIRROR_NOCHK" \
    bash "$INSTALLER" 2>&1)"
RC5B=$?
if [ "$RC5B" -ne 0 ] && [ ! -e "$C5B/actionlint-${AL_VER}/bin/actionlint" ]; then
    ok "5b. darwin/arm64 missing actionlint checksums.txt and empty gh digest fails closed"
else
    bad "5b. missing actionlint digest did not fail closed (rc=$RC5B): $OUT5B"
fi

MIRROR_MALCHK="$WORK/mirror-malchk"
cp -R "$MIRROR" "$MIRROR_MALCHK"
printf 'not-a-sha256  actionlint_%s_darwin_arm64.tar.gz\n' "$AL_VER" \
    >"$MIRROR_MALCHK/rhysd/actionlint/releases/download/v${AL_VER}/actionlint_${AL_VER}_checksums.txt"
C5C="$WORK/cache-5c"
OUT5C="$(PATH="$GH2:$BASE_BIN" LINTER_CACHE_DIR="$C5C" LINTER_CI_YML="$CI_FIX" \
    LINTER_OS=darwin LINTER_ARCH=arm64 LINTER_DOWNLOAD_BASE="file://$MIRROR_MALCHK" \
    bash "$INSTALLER" 2>&1)"
RC5C=$?
if [ "$RC5C" -ne 0 ] && [ ! -e "$C5C/actionlint-${AL_VER}/bin/actionlint" ]; then
    ok "5c. darwin/arm64 malformed checksums.txt hash fails closed"
else
    bad "5c. malformed checksums.txt hash did not fail closed (rc=$RC5C): $OUT5C"
fi

# --- 6. Download failure fails closed ----------------------------------------
C6="$WORK/cache-6"
OUT6="$(PATH="$BASE_BIN" LINTER_CACHE_DIR="$C6" LINTER_CI_YML="$CI_FIX" \
    LINTER_OS=linux LINTER_ARCH=x86_64 LINTER_DOWNLOAD_BASE="file://$WORK/missing-mirror" \
    bash "$INSTALLER" 2>&1)"
RC6=$?
if [ "$RC6" -ne 0 ] && [ ! -e "$C6/shellcheck-${SC_VER}/bin/shellcheck" ] && [ ! -e "$C6/actionlint-${AL_VER}/bin/actionlint" ]; then
    ok "6. download failure fails closed without installing"
else
    bad "6. download failure did not fail closed (rc=$RC6): $OUT6"
fi

# --- 7. Unwritable cache dir fails closed (skipped when root) ----------------
if [ "$(id -u)" -eq 0 ]; then
    echo "  SKIP 7. unwritable cache dir check skipped when running as root" >&2
else
    RO_PARENT="$WORK/ro-parent"
    mkdir -p "$RO_PARENT"
    chmod 0555 "$RO_PARENT"
    OUT7A="$(PATH="$BASE_BIN" LINTER_CACHE_DIR="$RO_PARENT/linters" LINTER_CI_YML="$CI_FIX" \
        LINTER_OS=linux LINTER_ARCH=x86_64 LINTER_DOWNLOAD_BASE="file://$MIRROR" \
        bash "$INSTALLER" 2>&1)"
    RC7A=$?
    chmod 0755 "$RO_PARENT"
    if [ "$RC7A" -ne 0 ]; then
        ok "7a. unwritable cache parent dir fails closed"
    else
        bad "7a. unwritable cache parent dir did not fail closed (rc=$RC7A): $OUT7A"
    fi

    RO_CACHE="$WORK/ro-cache"
    mkdir -p "$RO_CACHE"
    chmod 0555 "$RO_CACHE"
    OUT7B="$(PATH="$BASE_BIN" LINTER_CACHE_DIR="$RO_CACHE" LINTER_CI_YML="$CI_FIX" \
        LINTER_OS=linux LINTER_ARCH=x86_64 LINTER_DOWNLOAD_BASE="file://$MIRROR" \
        bash "$INSTALLER" 2>&1)"
    RC7B=$?
    chmod 0755 "$RO_CACHE"
    if [ "$RC7B" -ne 0 ]; then
        ok "7b. unwritable existing cache dir fails closed"
    else
        bad "7b. unwritable existing cache dir did not fail closed (rc=$RC7B): $OUT7B"
    fi
fi

# --- 8. Real .github/workflows/ci.yml compatibility --------------------------
C8="$WORK/cache-8-empty"
mkdir -p "$C8"
OUT8A="$(PATH="$BASE_BIN" LINTER_CACHE_DIR="$C8" bash "$INSTALLER" --print-path 2>&1)"
RC8A=$?
if [ "$RC8A" -eq 0 ] && [ -z "$OUT8A" ]; then
    ok "8. --print-path against real ci.yml and empty cache exits 0 cleanly"
else
    bad "8. --print-path against real ci.yml failed (rc=$RC8A): $OUT8A"
fi

# --- 9. --print-path and preflight.sh integration ----------------------------
OUT9_EMPTY="$(PATH="$BASE_BIN" LINTER_CACHE_DIR="$WORK/absent-cache" LINTER_CI_YML="$CI_FIX" \
    bash "$INSTALLER" --print-path 2>&1)"
if [ -z "$OUT9_EMPTY" ]; then
    ok "9a-1. --print-path returns empty when cache dir is absent"
else
    bad "9a-1. --print-path expected empty, got '$OUT9_EMPTY'"
fi

C9_STALE="$WORK/cache-stale"
mkdir -p "$C9_STALE/shellcheck-v0.11.0/bin" "$C9_STALE/actionlint-1.7.6/bin"
printf '#!/bin/sh\nexit 0\n' >"$C9_STALE/shellcheck-v0.11.0/bin/shellcheck"
printf '#!/bin/sh\nexit 0\n' >"$C9_STALE/actionlint-1.7.6/bin/actionlint"
chmod +x "$C9_STALE/shellcheck-v0.11.0/bin/shellcheck" "$C9_STALE/actionlint-1.7.6/bin/actionlint"
OUT9_STALE="$(PATH="$BASE_BIN" LINTER_CACHE_DIR="$C9_STALE" LINTER_CI_YML="$CI_FIX" \
    bash "$INSTALLER" --print-path 2>&1)"
if [ -z "$OUT9_STALE" ]; then
    ok "9a-2. --print-path returns empty when cache only holds mismatched versions"
else
    bad "9a-2. --print-path returned stale cache path: '$OUT9_STALE'"
fi

OUT9_BOTH="$(PATH="$BASE_BIN" LINTER_CACHE_DIR="$C1" LINTER_CI_YML="$CI_FIX" \
    bash "$INSTALLER" --print-path 2>&1)"
if [ "$OUT9_BOTH" = "$C1/shellcheck-${SC_VER}/bin:$C1/actionlint-${AL_VER}/bin" ]; then
    ok "9a-3. --print-path prints exact PATH prefix for matching cached binaries"
else
    bad "9a-3. --print-path mismatch: got '$OUT9_BOTH'"
fi

# Build a minimal scratch repo to test preflight.sh's PATH preference & fallback.
PF_REPO="$WORK/pf-repo"
mkdir -p "$PF_REPO/scripts" "$PF_REPO/.github/workflows"
cp "$PREFLIGHT" "$PF_REPO/scripts/preflight.sh"
cp "$INSTALLER" "$PF_REPO/scripts/install-pinned-linters.sh"
cp "$CHECKER" "$PF_REPO/scripts/check-linter-versions.sh"
cp "$REPO_ROOT/scripts/lib-parallel-gates.sh" "$PF_REPO/scripts/lib-parallel-gates.sh"
cp "$REPO_ROOT/scripts/lib-bash32.sh" "$PF_REPO/scripts/lib-bash32.sh"
cp "$CI_FIX" "$PF_REPO/.github/workflows/ci.yml"
( cd "$PF_REPO" && git init -q . && git add -A ) >/dev/null 2>&1

# Mismatched PATH linters + network-trap curl/gh stubs
PATH_STUBS="$WORK/path-stubs"
mkdir -p "$PATH_STUBS"
PF_CALLS="$WORK/pf-calls.log"
cat >"$PATH_STUBS/shellcheck" <<EOF
#!/bin/sh
if [ "\${1:-}" = "--version" ]; then
    echo "version: 0.11.0"
    exit 0
fi
echo "path-shellcheck" >>"$PF_CALLS"
exit 0
EOF
cat >"$PATH_STUBS/actionlint" <<EOF
#!/bin/sh
if [ "\${1:-}" = "-version" ]; then
    echo "1.7.12"
    exit 0
fi
echo "path-actionlint" >>"$PF_CALLS"
exit 0
EOF
cat >"$PATH_STUBS/curl" <<EOF
#!/bin/sh
echo "NETWORK_CALL:curl" >>"$PF_CALLS"
exit 99
EOF
cat >"$PATH_STUBS/gh" <<EOF
#!/bin/sh
echo "NETWORK_CALL:gh" >>"$PF_CALLS"
exit 99
EOF
chmod +x "$PATH_STUBS/shellcheck" "$PATH_STUBS/actionlint" "$PATH_STUBS/curl" "$PATH_STUBS/gh"

# Populate a cache with logging versions of v0.12.0 and 1.7.7
C9_PF="$WORK/cache-pf"
mkdir -p "$C9_PF/shellcheck-${SC_VER}/bin" "$C9_PF/actionlint-${AL_VER}/bin"
cat >"$C9_PF/shellcheck-${SC_VER}/bin/shellcheck" <<EOF
#!/bin/sh
if [ "\${1:-}" = "--version" ]; then
    echo "version: 0.12.0"
    exit 0
fi
echo "cached-shellcheck" >>"$PF_CALLS"
exit 0
EOF
cat >"$C9_PF/actionlint-${AL_VER}/bin/actionlint" <<EOF
#!/bin/sh
if [ "\${1:-}" = "-version" ]; then
    echo "1.7.7"
    exit 0
fi
echo "cached-actionlint" >>"$PF_CALLS"
exit 0
EOF
chmod +x "$C9_PF/shellcheck-${SC_VER}/bin/shellcheck" "$C9_PF/actionlint-${AL_VER}/bin/actionlint"

# 9b: populated matching cache -> prefers cached, zero WARN lines, no network calls
: >"$PF_CALLS"
PF_OUT_HIT="$(cd "$PF_REPO" && env -u PREFLIGHT_SHARD -u CI PREFLIGHT_SHARD=lint \
    LINTER_CACHE_DIR="$C9_PF" LINTER_CI_YML="$PF_REPO/.github/workflows/ci.yml" \
    PATH="$PATH_STUBS:$BASE_BIN" bash scripts/preflight.sh 2>&1 || true)"
if grep -qxF "cached-shellcheck" "$PF_CALLS" &&
   grep -qxF "cached-actionlint" "$PF_CALLS" &&
   ! grep -qE '^(path-|NETWORK_CALL:)' "$PF_CALLS" &&
   ! grep -q '^WARN ' <<<"$PF_OUT_HIT"; then
    ok "9b. preflight prefers cached matching linters over mismatched PATH with zero WARN and zero network"
else
    bad "9b. preflight cached run failed. calls=[$(tr '\n' ' ' <"$PF_CALLS")] out=[$PF_OUT_HIT]"
fi

# 9c: absent cache -> falls back cleanly to PATH, emits WARN, zero network
: >"$PF_CALLS"
PF_OUT_MISS="$(cd "$PF_REPO" && env -u PREFLIGHT_SHARD -u CI PREFLIGHT_SHARD=lint \
    LINTER_CACHE_DIR="$WORK/absent-cache" LINTER_CI_YML="$PF_REPO/.github/workflows/ci.yml" \
    PATH="$PATH_STUBS:$BASE_BIN" bash scripts/preflight.sh 2>&1 || true)"
if grep -qxF "path-shellcheck" "$PF_CALLS" &&
   grep -qxF "path-actionlint" "$PF_CALLS" &&
   ! grep -qE '^(cached-|NETWORK_CALL:)' "$PF_CALLS" &&
   grep -q '^WARN  shellcheck 0.11.0 differs' <<<"$PF_OUT_MISS" &&
   grep -q '^WARN  actionlint 1.7.12 differs' <<<"$PF_OUT_MISS"; then
    ok "9c. preflight falls back to PATH + check-linter-versions WARN when cache is absent (strictly offline)"
else
    bad "9c. preflight fallback run failed. calls=[$(tr '\n' ' ' <"$PF_CALLS")] out=[$PF_OUT_MISS]"
fi

# 9d: stale cache -> falls back cleanly to PATH, ignores stale cache
: >"$PF_CALLS"
PF_OUT_STALE="$(cd "$PF_REPO" && env -u PREFLIGHT_SHARD -u CI PREFLIGHT_SHARD=lint \
    LINTER_CACHE_DIR="$C9_STALE" LINTER_CI_YML="$PF_REPO/.github/workflows/ci.yml" \
    PATH="$PATH_STUBS:$BASE_BIN" bash scripts/preflight.sh 2>&1 || true)"
if grep -qxF "path-shellcheck" "$PF_CALLS" &&
   grep -qxF "path-actionlint" "$PF_CALLS" &&
   grep -q '^WARN  shellcheck 0.11.0 differs' <<<"$PF_OUT_STALE"; then
    ok "9d. preflight ignores version-mismatched cache entries and falls back to PATH"
else
    bad "9d. preflight stale-cache fallback failed. calls=[$(tr '\n' ' ' <"$PF_CALLS")] out=[$PF_OUT_STALE]"
fi

# 9e: CI=true ignores local cache
: >"$PF_CALLS"
PF_OUT_CI="$(cd "$PF_REPO" && env -u PREFLIGHT_SHARD CI=true PREFLIGHT_SHARD=lint \
    LINTER_CACHE_DIR="$C9_PF" LINTER_CI_YML="$PF_REPO/.github/workflows/ci.yml" \
    PATH="$PATH_STUBS:$BASE_BIN" bash scripts/preflight.sh 2>&1 || true)"
if grep -qxF "path-shellcheck" "$PF_CALLS" && ! grep -q '^cached-' "$PF_CALLS"; then
    ok "9e. preflight under CI=true does not prepend local cache"
else
    bad "9e. preflight under CI=true prepended local cache (calls: $(tr '\n' ' ' <"$PF_CALLS") out: $PF_OUT_CI)"
fi

# 9f: pg_start / gate 26 (test-template-actionlint.sh) also inherits cached PATH
# Seed stub exit-0 scripts for BASH32_SET entries so the 3.2 pass in $PF_REPO
# exercises pg_start/pg_gate cleanly under PREFLIGHT_JOBS=2.
while IFS= read -r b32_entry; do
    [ -n "$b32_entry" ] || continue
    [ -e "$PF_REPO/$b32_entry" ] && continue
    printf '#!/usr/bin/env bash\nexit 0\n' >"$PF_REPO/$b32_entry"
    chmod +x "$PF_REPO/$b32_entry"
done < <(sed -n "/^BASH32_SET=\$(cat <<'B32SET'\$/,/^B32SET\$/p" "$PF_REPO/scripts/preflight.sh" | sed '1d;$d')
cat >"$PF_REPO/scripts/test-template-actionlint.sh" <<'EOF'
#!/usr/bin/env bash
actionlint
shellcheck
exit 0
EOF
chmod +x "$PF_REPO/scripts/test-template-actionlint.sh"
( cd "$PF_REPO" && git add scripts ) >/dev/null 2>&1
: >"$PF_CALLS"
PF_OUT_GATE26="$(cd "$PF_REPO" && env -u PREFLIGHT_SHARD -u CI PREFLIGHT_SHARD=1/1 PREFLIGHT_JOBS=2 \
    LINTER_CACHE_DIR="$C9_PF" LINTER_CI_YML="$PF_REPO/.github/workflows/ci.yml" \
    PATH="$PATH_STUBS:$BASE_BIN" bash scripts/preflight.sh 2>&1)"
PF_RC_GATE26=$?
if [ "$PF_RC_GATE26" -eq 0 ] &&
   grep -qxF "cached-actionlint" "$PF_CALLS" &&
   grep -qxF "cached-shellcheck" "$PF_CALLS" &&
   ! grep -q '^path-' "$PF_CALLS" &&
   ! grep -qiE 'command not found|No such file or directory' <<<"$PF_OUT_GATE26"; then
    ok "9f. preflight background runner (gate 26) inherits cached pinned linters"
else
    bad "9f. preflight gate 26 did not inherit cached linters (rc=$PF_RC_GATE26 calls: $(tr '\n' ' ' <"$PF_CALLS") out: $PF_OUT_GATE26)"
fi

# --- 10. Mutants proving checksum-mismatch and pin-read checks can fail ------
MUT_SHA="$WORK/mut-nosha.sh"
sed 's/if \[ "\$sc_actual" != "\$sc_expected" \]; then/if false; then/' "$INSTALLER" >"$MUT_SHA"
if cmp -s "$INSTALLER" "$MUT_SHA"; then
    bad "10a. mutant (checksum check neutered) changed nothing"
else
    CMUT="$WORK/cache-mut-sha"
    OUT_MSHA="$(PATH="$BASE_BIN" LINTER_CACHE_DIR="$CMUT" LINTER_CI_YML="$CI_BAD_SC" \
        LINTER_OS=linux LINTER_ARCH=x86_64 LINTER_DOWNLOAD_BASE="file://$MIRROR" \
        bash "$MUT_SHA" 2>&1)"
    RC_MSHA=$?
    if [ "$RC_MSHA" -eq 0 ] && [ -x "$CMUT/shellcheck-${SC_VER}/bin/shellcheck" ]; then
        ok "10a. mutant: neutering SHA-256 verification breaks case 3a (proving mismatch check is load-bearing)"
    else
        bad "10a. mutant (checksum check neutered) still failed case 3a (rc=$RC_MSHA): $OUT_MSHA"
    fi
fi

MUT_PIN="$WORK/mut-nopin.sh"
sed 's/sc_ver="\$(read_yml_var "\$CI_YML" SHELLCHECK_VERSION)".*/sc_ver="v0.12.0"/' "$INSTALLER" >"$MUT_PIN"
if cmp -s "$INSTALLER" "$MUT_PIN"; then
    bad "10b. mutant (pin-read check neutered) changed nothing"
else
    CMUTP="$WORK/cache-mut-pin"
    OUT_MPIN="$(PATH="$BASE_BIN" LINTER_CACHE_DIR="$CMUTP" LINTER_CI_YML="$WORK/ci-nosc.yml" \
        LINTER_OS=linux LINTER_ARCH=x86_64 LINTER_DOWNLOAD_BASE="file://$MIRROR" \
        bash "$MUT_PIN" 2>&1)"
    RC_MPIN=$?
    if [ "$RC_MPIN" -eq 0 ] && [ -x "$CMUTP/shellcheck-${SC_VER}/bin/shellcheck" ]; then
        ok "10b. mutant: neutering pin-read check breaks case 4b (proving pin-read check is load-bearing)"
    else
        bad "10b. mutant (pin-read check neutered) still failed case 4b (rc=$RC_MPIN): $OUT_MPIN"
    fi
fi

echo "pinned-linters tests: $pass ok, $fail failed" >&2
[ "$fail" -eq 0 ]
