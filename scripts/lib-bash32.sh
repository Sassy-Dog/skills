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
# `#!/usr/bin/env bash`) runs 3.2. The rule's one home is docs/HARNESS-PORTABILITY.md.
#
# API:
#   b32_find           print the first bash on this machine whose major version is
#                      below 4 and return 0; print nothing and return 1 when none
#                      exists (CI's ubuntu runner). Candidates: /bin/bash, then every
#                      `bash` on PATH.
#   b32_shim DIR OLD   make DIR/bash a symlink to OLD (DIR is a fresh mktemp -d the
#                      CALLER owns and removes).
#
# What it does NOT do: it does not make the old bash's tools old. python3, jq and
# git stay whatever is on PATH; stock-macOS tool versions are out of scope (#690).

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

b32_shim() { # <dir> <old bash>
    ln -s "$2" "$1/bash"
}
