#!/usr/bin/env bash
# install-pinned-linters.sh — install SHA-256-verified copies of the CI-pinned
# `shellcheck` and `actionlint` binaries into a version-scoped local cache (issue #791).
#
# Usage:
#   bash scripts/install-pinned-linters.sh               # download, verify, cache
#   bash scripts/install-pinned-linters.sh --print-path  # print PATH prefix if cached
#
# SINGLE SOURCE OF TRUTH. Reads SHELLCHECK_VERSION, SHELLCHECK_SHA256,
# ACTIONLINT_VERSION, and ACTIONLINT_SHA256 directly from .github/workflows/ci.yml
# (or $LINTER_CI_YML); never duplicates version strings or checksums here.
#
# DIGEST VERIFICATION.
#   - linux x86_64/amd64: requires archive SHA-256 to match ci.yml's
#     SHELLCHECK_SHA256 / ACTIONLINT_SHA256.
#   - other supported platforms (darwin arm64/x86_64, linux arm64):
#       * shellcheck: reads .assets[].digest for the asset from GitHub Releases
#         API via `gh api` (shellcheck publishes no checksums file).
#       * actionlint: reads actionlint_<ver>_checksums.txt from the release
#         (falling back to GitHub Releases API .assets[].digest if absent).
#     Fails closed before unpacking if any digest cannot be obtained or differs.
#
# CACHE LAYOUT (version-scoped, atomic binary replacement):
#   ${LINTER_CACHE_DIR:-${XDG_CACHE_HOME:-$HOME/.cache}/sassy-dog/skills/linters}/shellcheck-<ver>/bin/shellcheck
#   .../actionlint-<ver>/bin/actionlint
#
# `--print-path` is strictly offline and read-only on disk so preflight.sh can
# share the exact cache lookup without duplicating it or triggering network I/O.
#
# Test seams (env):
#   LINTER_CACHE_DIR, LINTER_CI_YML, LINTER_OS, LINTER_ARCH, LINTER_DOWNLOAD_BASE
set -uo pipefail
export LC_ALL=C

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

if [ "$#" -gt 1 ]; then
    echo "usage: install-pinned-linters.sh [--print-path]" >&2
    exit 64
fi

MODE="install"
case "${1:-}" in
    "") ;;
    --print-path) MODE="print-path" ;;
    *) echo "usage: install-pinned-linters.sh [--print-path]" >&2; exit 64 ;;
esac

CI_YML="${LINTER_CI_YML:-$REPO_ROOT/.github/workflows/ci.yml}"

resolve_cache_dir() {
    if [ -n "${LINTER_CACHE_DIR:-}" ]; then
        printf '%s\n' "$LINTER_CACHE_DIR"
        return 0
    fi
    local xdg="${XDG_CACHE_HOME:-}"
    if [ -n "$xdg" ]; then
        printf '%s\n' "$xdg/sassy-dog/skills/linters"
        return 0
    fi
    if [ -n "${HOME:-}" ]; then
        printf '%s\n' "$HOME/.cache/sassy-dog/skills/linters"
        return 0
    fi
    return 1
}

read_yml_var() {
    local file="$1" key="$2" line val
    [ -r "$file" ] || return 1
    line="$(grep -E "^[[:space:]]*${key}:" "$file" | head -1)"
    [ -n "$line" ] || return 1
    val="${line#*:}"
    val="$(printf '%s\n' "$val" | sed -E 's/[[:space:]]+#.*$//; s/^[[:space:]]+//; s/[[:space:]]+$//')"
    case "$val" in
        \"*\") val="${val#\"}"; val="${val%\"}" ;;
        \'*\') val="${val#\'}"; val="${val%\'}" ;;
    esac
    [ -n "$val" ] || return 1
    printf '%s\n' "$val"
}

valid_version() {
    grep -Eq '^v?[0-9]+(\.[0-9]+)+$' <<<"$1"
}

valid_sha256() {
    grep -Eq '^[0-9a-f]{64}$' <<<"$1"
}

# --- --print-path (offline, read-only) ---------------------------------------
if [ "$MODE" = "print-path" ]; then
    [ -r "$CI_YML" ] || exit 0
    cache_dir="$(resolve_cache_dir)" || exit 0
    [ -n "$cache_dir" ] || exit 0

    sc_ver="$(read_yml_var "$CI_YML" SHELLCHECK_VERSION 2>/dev/null || true)"
    al_ver_raw="$(read_yml_var "$CI_YML" ACTIONLINT_VERSION 2>/dev/null || true)"
    al_ver="${al_ver_raw#v}"

    prefix=""
    if [ -n "$sc_ver" ] && valid_version "$sc_ver"; then
        sc_bin="$cache_dir/shellcheck-$sc_ver/bin/shellcheck"
        if [ -f "$sc_bin" ] && [ -x "$sc_bin" ]; then
            prefix="$cache_dir/shellcheck-$sc_ver/bin"
        fi
    fi
    if [ -n "$al_ver" ] && valid_version "$al_ver"; then
        al_bin="$cache_dir/actionlint-$al_ver/bin/actionlint"
        if [ -f "$al_bin" ] && [ -x "$al_bin" ]; then
            prefix="${prefix:+$prefix:}$cache_dir/actionlint-$al_ver/bin"
        fi
    fi
    if [ -n "$prefix" ]; then
        printf '%s\n' "$prefix"
    fi
    exit 0
fi

# --- install mode ------------------------------------------------------------
die() {
    echo "install-pinned-linters: $*" >&2
    exit 1
}

[ -r "$CI_YML" ] || die "cannot read workflow pins from $CI_YML"

sc_ver="$(read_yml_var "$CI_YML" SHELLCHECK_VERSION)" || die "missing or empty SHELLCHECK_VERSION in $CI_YML"
valid_version "$sc_ver" || die "unparseable SHELLCHECK_VERSION '$sc_ver' in $CI_YML"

al_ver_raw="$(read_yml_var "$CI_YML" ACTIONLINT_VERSION)" || die "missing or empty ACTIONLINT_VERSION in $CI_YML"
valid_version "$al_ver_raw" || die "unparseable ACTIONLINT_VERSION '$al_ver_raw' in $CI_YML"
al_ver="${al_ver_raw#v}"

os_raw="${LINTER_OS:-$(uname -s)}"
os="$(printf '%s' "$os_raw" | tr '[:upper:]' '[:lower:]')"
case "$os" in
    darwin|linux) ;;
    *) die "unsupported OS '$os_raw' (supported: darwin, linux)" ;;
esac

arch_raw="${LINTER_ARCH:-$(uname -m)}"
arch="$(printf '%s' "$arch_raw" | tr '[:upper:]' '[:lower:]')"
case "$arch" in
    x86_64|amd64)
        norm_arch="amd64"
        sc_arch="x86_64"
        al_arch="amd64"
        ;;
    arm64|aarch64)
        norm_arch="arm64"
        sc_arch="aarch64"
        al_arch="arm64"
        ;;
    *)
        die "unsupported architecture '$arch_raw' (supported: x86_64, amd64, arm64, aarch64)"
        ;;
esac

is_linux_amd64=0
if [ "$os" = "linux" ] && [ "$norm_arch" = "amd64" ]; then
    is_linux_amd64=1
fi

sc_ci_sha=""
al_ci_sha=""
if [ "$is_linux_amd64" -eq 1 ]; then
    sc_ci_sha_raw="$(read_yml_var "$CI_YML" SHELLCHECK_SHA256)" || die "missing SHELLCHECK_SHA256 in $CI_YML"
    sc_ci_sha="$(printf '%s' "$sc_ci_sha_raw" | tr '[:upper:]' '[:lower:]')"
    valid_sha256 "$sc_ci_sha" || die "invalid SHELLCHECK_SHA256 '$sc_ci_sha' in $CI_YML"
    al_ci_sha_raw="$(read_yml_var "$CI_YML" ACTIONLINT_SHA256)" || die "missing ACTIONLINT_SHA256 in $CI_YML"
    al_ci_sha="$(printf '%s' "$al_ci_sha_raw" | tr '[:upper:]' '[:lower:]')"
    valid_sha256 "$al_ci_sha" || die "invalid ACTIONLINT_SHA256 '$al_ci_sha' in $CI_YML"
fi

cache_dir="$(resolve_cache_dir)" || die "cannot determine cache directory (set LINTER_CACHE_DIR, XDG_CACHE_HOME, or HOME)"
[ -n "$cache_dir" ] || die "resolved empty cache directory"

sc_target_dir="$cache_dir/shellcheck-$sc_ver"
sc_target_bin="$sc_target_dir/bin/shellcheck"
al_target_dir="$cache_dir/actionlint-$al_ver"
al_target_bin="$al_target_dir/bin/actionlint"

need_sc=0
need_al=0
if [ ! -f "$sc_target_bin" ] || [ ! -x "$sc_target_bin" ]; then need_sc=1; fi
if [ ! -f "$al_target_bin" ] || [ ! -x "$al_target_bin" ]; then need_al=1; fi

if [ "$need_sc" -eq 0 ] && [ "$need_al" -eq 0 ]; then
    echo "install-pinned-linters: shellcheck $sc_ver and actionlint $al_ver already cached in $cache_dir" >&2
    exit 0
fi

# Verify cache directory exists and is writable before downloading anything.
mkdir -p "$cache_dir" || die "cannot create cache directory $cache_dir"
probe_dir="$(mktemp -d "$cache_dir/.probe.XXXXXX" 2>/dev/null)" || die "cache directory $cache_dir is not writable"
rmdir "$probe_dir" 2>/dev/null || true

command -v curl >/dev/null 2>&1 || die "curl is required to download pinned linters"

sha256_file() {
    local f="$1"
    if command -v sha256sum >/dev/null 2>&1; then
        sha256sum "$f" | awk '{print tolower($1)}'
    elif command -v shasum >/dev/null 2>&1; then
        shasum -a 256 "$f" | awk '{print tolower($1)}'
    else
        echo "install-pinned-linters: neither sha256sum nor shasum found" >&2
        return 1
    fi
}

WORK="$(mktemp -d "${TMPDIR:-/tmp}/install-pinned-linters.XXXXXX")" || die "cannot create temporary directory"
trap 'rm -rf "$WORK"' EXIT

DL_BASE="${LINTER_DOWNLOAD_BASE:-https://github.com}"

gh_release_asset_sha256() {
    local repo="$1" tag="$2" asset="$3" raw
    command -v gh >/dev/null 2>&1 || return 1
    raw="$(gh api "repos/${repo}/releases/tags/${tag}" \
        --jq ".assets[] | select(.name == \"${asset}\") | .digest // empty" 2>/dev/null | head -1)" || return 1
    raw="${raw#sha256:}"
    raw="$(printf '%s' "$raw" | tr -d '[:space:]' | tr '[:upper:]' '[:lower:]')"
    valid_sha256 "$raw" || return 1
    printf '%s\n' "$raw"
}

atomic_install_bin() {
    local src="$1" target_bin="$2" target_bin_dir tmp_bin
    target_bin_dir="$(dirname "$target_bin")"
    mkdir -p "$target_bin_dir" || { echo "install-pinned-linters: cannot create $target_bin_dir" >&2; return 1; }
    tmp_bin="$(mktemp "$target_bin_dir/.install.XXXXXX" 2>/dev/null)" || { echo "install-pinned-linters: cannot write to $target_bin_dir" >&2; return 1; }
    if cp "$src" "$tmp_bin" && chmod 755 "$tmp_bin" && mv -f "$tmp_bin" "$target_bin"; then
        return 0
    fi
    rm -f "$tmp_bin"
    return 1
}

# --- phase 1: resolve digests, download, verify SHA-256, and unpack ----------
sc_extracted=""
if [ "$need_sc" -eq 1 ]; then
    sc_asset="shellcheck-${sc_ver}.${os}.${sc_arch}.tar.xz"
    sc_url="${DL_BASE}/koalaman/shellcheck/releases/download/${sc_ver}/${sc_asset}"
    if [ "$is_linux_amd64" -eq 1 ]; then
        sc_expected="$sc_ci_sha"
    else
        sc_expected="$(gh_release_asset_sha256 "koalaman/shellcheck" "$sc_ver" "$sc_asset")" || \
            die "failed to obtain SHA-256 digest for $sc_asset via gh api"
    fi

    sc_archive="$WORK/$sc_asset"
    curl -fsSL -o "$sc_archive" "$sc_url" || die "failed to download $sc_url"

    sc_actual="$(sha256_file "$sc_archive")" || die "failed to compute SHA-256 for $sc_archive"
    if [ "$sc_actual" != "$sc_expected" ]; then
        die "SHA-256 mismatch for $sc_asset (expected $sc_expected, got $sc_actual)"
    fi

    mkdir -p "$WORK/unpack-sc"
    tar -xJf "$sc_archive" -C "$WORK/unpack-sc" || die "failed to unpack $sc_asset"
    sc_extracted="$WORK/unpack-sc/shellcheck-${sc_ver}/shellcheck"
    [ -f "$sc_extracted" ] || die "expected binary shellcheck-${sc_ver}/shellcheck missing from $sc_asset"
fi

al_extracted=""
if [ "$need_al" -eq 1 ]; then
    al_asset="actionlint_${al_ver}_${os}_${al_arch}.tar.gz"
    al_url="${DL_BASE}/rhysd/actionlint/releases/download/v${al_ver}/${al_asset}"
    if [ "$is_linux_amd64" -eq 1 ]; then
        al_expected="$al_ci_sha"
    else
        al_expected=""
        checksums_url="${DL_BASE}/rhysd/actionlint/releases/download/v${al_ver}/actionlint_${al_ver}_checksums.txt"
        checksums_file="$WORK/actionlint_${al_ver}_checksums.txt"
        if curl -fsSL -o "$checksums_file" "$checksums_url" 2>/dev/null; then
            raw_sum="$(awk -v a="$al_asset" '$2 == a || $2 == ("./" a) { print tolower($1); exit }' "$checksums_file")"
            if [ -n "$raw_sum" ]; then
                valid_sha256 "$raw_sum" || die "malformed SHA-256 '$raw_sum' for $al_asset in $checksums_url"
                al_expected="$raw_sum"
            fi
        fi
        if [ -z "$al_expected" ]; then
            al_expected="$(gh_release_asset_sha256 "rhysd/actionlint" "v${al_ver}" "$al_asset")" || true
        fi
        valid_sha256 "$al_expected" || die "failed to obtain SHA-256 digest for $al_asset"
    fi

    al_archive="$WORK/$al_asset"
    curl -fsSL -o "$al_archive" "$al_url" || die "failed to download $al_url"

    al_actual="$(sha256_file "$al_archive")" || die "failed to compute SHA-256 for $al_archive"
    if [ "$al_actual" != "$al_expected" ]; then
        die "SHA-256 mismatch for $al_asset (expected $al_expected, got $al_actual)"
    fi

    mkdir -p "$WORK/unpack-al"
    tar -xzf "$al_archive" -C "$WORK/unpack-al" || die "failed to unpack $al_asset"
    al_extracted="$WORK/unpack-al/actionlint"
    [ -f "$al_extracted" ] || die "expected binary actionlint missing from $al_asset"
fi

# --- phase 2: atomic install into cache --------------------------------------
if [ "$need_sc" -eq 0 ]; then
    echo "install-pinned-linters: cached shellcheck $sc_ver ($sc_target_bin)" >&2
else
    atomic_install_bin "$sc_extracted" "$sc_target_bin" || die "failed to install $sc_target_bin"
    echo "install-pinned-linters: installed shellcheck $sc_ver -> $sc_target_bin" >&2
fi

if [ "$need_al" -eq 0 ]; then
    echo "install-pinned-linters: cached actionlint $al_ver ($al_target_bin)" >&2
else
    atomic_install_bin "$al_extracted" "$al_target_bin" || die "failed to install $al_target_bin"
    echo "install-pinned-linters: installed actionlint $al_ver -> $al_target_bin" >&2
fi

exit 0
