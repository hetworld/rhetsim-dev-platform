#!/usr/bin/env bash
# Start a K230 instance in a tmux split view:
#   left  - CPU0 Linux console (UART0, interactive)
#   right - CPU1 RT-Smart console (UART3, read-only log)
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=scripts/lib/common.sh
source "$ROOT/scripts/lib/common.sh"
# shellcheck source=scripts/lib/tmux.sh
source "$ROOT/scripts/lib/tmux.sh"

INSTANCE="${1:-}"
[ -n "$INSTANCE" ] || die "instance name required"
shift
validate_instance_name "$INSTANCE"
ws="$(instance_workspace "$INSTANCE")"
[ -d "$ws" ] || die "instance '$INSTANCE' not found; run ./run.sh create $INSTANCE"

tmux_bin="$(resolve_tmux)" || die "tmux not found; run scripts/install-tmux-local.sh or install tmux"
session="rhetsim-$INSTANCE"
big_core_log="$ws/logs/big-core-uart.log"
mkdir -p "$ws/logs"
touch "$big_core_log"

has_aux_log=0
has_instance=0
for arg in "$@"; do
    case "$arg" in
        --aux-uart-log|--aux-uart-log=*) has_aux_log=1 ;;
        --instance|--instance=*) has_instance=1 ;;
    esac
done

quote() { printf '%q' "$1"; }
left="cd $(quote "$ROOT") && RHETSIM_NO_TMUX=1 ./run.sh start"
if [ "$has_instance" -eq 0 ]; then
    left+=" --instance $(quote "$INSTANCE")"
fi
for arg in "$@"; do
    left+=" $(quote "$arg")"
done
if [ "$has_aux_log" -eq 0 ]; then
    left+=" --aux-uart-log $(quote "$big_core_log")"
fi
left+="; $(quote "$tmux_bin") kill-session -t $(quote "$session") 2>/dev/null || true"
right="stty -echo 2>/dev/null; printf 'RT-Smart console (UART3, read-only)\\r\\n'; tail -n +1 -F $(quote "$big_core_log")"

enter_session() {
    if [ -n "${TMUX:-}" ]; then
        "$tmux_bin" switch-client -t "$session"
        exit 0
    fi
    exec "$tmux_bin" attach-session -t "$session"
}
if "$tmux_bin" has-session -t "$session" 2>/dev/null; then
    "$tmux_bin" select-pane -t "$session:0.0" 2>/dev/null || true
    enter_session
fi

"$tmux_bin" new-session -d -s "$session" -n dual "$left"
"$tmux_bin" split-window -h -t "$session:0" "$right"
"$tmux_bin" select-pane -t "$session:0.0" -T "Linux (UART0)"
"$tmux_bin" select-pane -t "$session:0.1" -T "RT-Smart (UART3)"
"$tmux_bin" set-option -t "$session" pane-border-status top
"$tmux_bin" set-option -t "$session" status on
"$tmux_bin" set-option -t "$session" status-left " [$INSTANCE] "
"$tmux_bin" set-option -t "$session" status-right \
    " C-b Left/Right: switch | C-b q: numbers | C-b d: detach | right pane: big-core log "
"$tmux_bin" set-option -t "$session" status-right-length 110
"$tmux_bin" set-option -t "$session" status-style "bg=colour24,fg=white"
"$tmux_bin" select-pane -t "$session:0.0"
enter_session
