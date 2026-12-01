#!/usr/bin/env bash
# Resolve a tmux binary: explicit override, system tmux, or a local extraction
# under workspace/shared/tools/tmux (see scripts/install-tmux-local.sh).
resolve_tmux() {
    if [ -n "${RHETSIM_TMUX:-}" ]; then
        [ -x "$RHETSIM_TMUX" ] || return 1
        printf '%s\n' "$RHETSIM_TMUX"
        return 0
    fi
    if command -v tmux >/dev/null 2>&1; then
        command -v tmux
        return 0
    fi
    if [ -d "$SHARED_DIR/tools/tmux" ]; then
        local candidate
        candidate="$(find "$SHARED_DIR/tools/tmux" -name tmux -type f -perm -u+x 2>/dev/null |
            LC_ALL=C sort | tail -n1)"
        if [ -n "$candidate" ]; then
            printf '%s\n' "$candidate"
            return 0
        fi
    fi
    return 1
}
