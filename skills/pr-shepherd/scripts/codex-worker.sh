#!/usr/bin/env bash
# Foreground Codex worker for checkout-guard.sh. Run from the guarded checkout.
set -euo pipefail

case "${1:-}" in
    check)
        [ "$#" -eq 1 ] || exit 64
        command -v codex >/dev/null || exit 69
        help=$(codex exec --help)
        for flag in --ephemeral --add-dir --disable --sandbox; do
            case "$help" in
                *"$flag"*) ;;
                *) printf 'Codex exec does not support %s\n' "$flag" >&2; exit 69 ;;
            esac
        done
        codex login status
        ;;
    run)
        [ "$#" -eq 2 ] || exit 64
        prompt="$2"
        case "$prompt" in
            /*) [ -f "$prompt" ] && [ -r "$prompt" ] || exit 66 ;;
            *) exit 64 ;;
        esac
        git_dir=$(git rev-parse --absolute-git-dir)
        common_dir=$(git rev-parse --path-format=absolute --git-common-dir)
        exec codex -a never exec --ephemeral --sandbox workspace-write \
            --disable multi_agent --disable multi_agent_v2 \
            -c sandbox_workspace_write.network_access=true \
            --add-dir "$git_dir" --add-dir "$common_dir" - < "$prompt"
        ;;
    *)
        printf '%s\n' 'Usage: codex-worker.sh check | run <absolute-prompt-file>' >&2
        exit 64
        ;;
esac
