#!/usr/bin/env bash
# lib-bash32.sh — find a bash older than 4 on this machine, and build the PATH shim
# that makes it the `bash` a gate's nested commands resolve (issue #690). SOURCED,
# never executed. It is bash 3.2 compatible itself, because test-bash-portability.sh
# sources it under whichever bash runs that gate.
#
# WHY THIS EXISTS. Shipped scripts (skills/*/scripts/**, hooks/**) run on users'
# machines under whatever `bash` is first on PATH, which on a Mac without Homebrew
# bash is /bin/bash 3.2.57. Both development Macs put bash 5 first, so a plain run
# of any gate exercises 3.2 nowhere. The runtime pass is therefore: run the gate
# with the CURRENT bash 4+ and a PATH whose `bash` is the old one, so the gate
# itself keeps its syntax and every shipped script it starts (`bash x.sh` or
# `#!/usr/bin/env bash`) runs 3.2. The shim also leads with the stock macOS `python3` and
# `jq` when they exist and run non-interactively (#693). The rule's one home, including
# what a stock Mac has, is docs/HARNESS-PORTABILITY.md.
#
# API:
#   b32_find           print the first bash on this machine whose major version is
#                      below 4 and return 0; print nothing and return 1 when none
#                      exists (CI's ubuntu runner). Candidates: /bin/bash, then every
#                      `bash` on PATH.
#   b32_shim DIR OLD   make DIR/bash a symlink to OLD (DIR is a fresh mktemp -d the
#                      CALLER owns and removes), and DIR/python3 and DIR/jq symlinks to
#                      the stock copies when b32_stock_ok accepts them. Sets B32_NOTUSED
#                      to one visible line per stock tool NOT linked (newline terminated,
#                      empty when both were), for the caller to print.
#   b32_stock_ok PATH ARGS...
#                      return 0 only when PATH is executable and `PATH ARGS...` runs and
#                      exits 0 without a terminal. On macOS, /usr/bin/python3 is the shared
#                      xcrun shim (link count ~78), which opens an install dialog when no
#                      developer directory holds a python3, so it is run only when
#                      `xcode-select -p` prints a directory whose usr/bin/python3 is
#                      executable (Xcode's and the Command Line Tools' layouts both have one).
#                      That does NOT prove the shim then runs cleanly: an xcode-select that
#                      lies, or a broken python3 in that directory, is caught only by the
#                      probe run itself, which could still open a dialog in those cases.
#                      /usr/bin/jq is a real OS binary (link count 1), never a stub, so it has
#                      no such gate; on a macOS release without it, it is not linked.
#
# TEST-ONLY OVERRIDES (read by test-preflight-wiring.sh, never set by a person): the stock
# paths B32_STOCK_PYTHON3 and B32_STOCK_JQ, and the xcode-select command B32_XCODE_SELECT.
#
# What it does NOT do: it does not make `git` old (out of scope, #693). A gate's own
# python3 and jq are shimmed too, since the shim cannot tell them from a shipped script's.

b32_major() { # <bash path> -> its BASH_VERSINFO[0], empty when it will not run
    "$1" -c 'printf "%s" "${BASH_VERSINFO[0]}"' 2>/dev/null
}

b32_find() {
    local c m
    for c in /bin/bash $(type -ap bash 2>/dev/null); do
        [ -x "$c" ] || continue
        m=$(b32_major "$c")
        case "$m" in ''|*[!0-9]*) continue ;; esac
        if [ "$m" -lt 4 ]; then
            printf '%s\n' "$c"
            return 0
        fi
    done
    return 1
}

b32_stock_ok() { # <path> <probe args...>
    local p="$1" d
    shift
    [ -x "$p" ] || return 1
    if [ "$(uname -s)" = Darwin ]; then
        case "$p" in
            /usr/bin/python3) d=$("${B32_XCODE_SELECT:-xcode-select}" -p 2>/dev/null) && [ -x "$d/usr/bin/python3" ] || return 1 ;;
        esac
    fi
    "$p" "$@" >/dev/null 2>&1 </dev/null
}

B32_NOTUSED=""
b32_link_stock() { # <dir> <name> <stock path> <probe args...>
    local d="$1" n="$2" p="$3"
    shift 3
    if b32_stock_ok "$p" "$@"; then
        ln -s "$p" "$d/$n"
    else
        B32_NOTUSED="${B32_NOTUSED}bash 3.2 pass: stock $n NOT used ($p is missing, unusable or needs an install); the gates run with the $n on PATH
"
    fi
}

b32_shim() { # <dir> <old bash>
    B32_NOTUSED=""
    ln -s "$2" "$1/bash" || return 1
    b32_link_stock "$1" python3 "${B32_STOCK_PYTHON3:-/usr/bin/python3}" -c 'import sys'
    b32_link_stock "$1" jq "${B32_STOCK_JQ:-/usr/bin/jq}" -n 1
}
