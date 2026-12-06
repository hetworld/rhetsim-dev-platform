#!/usr/bin/env bash
# Start a K230 instance in a tmux split view:
#   left  - CPU0 Linux console (UART0, interactive)
#   right - CPU1 RT-Smart console (UART3, interactive via a FIFO)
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
session="${RHETSIM_TMUX_SESSION:-rhetsim-$INSTANCE}"
big_core_log="$ws/logs/big-core-uart.log"
big_core_in="$ws/run/big-core-uart.in"
aux_log="$big_core_log"
aux_in="$big_core_in"
has_aux_log=0
has_aux_input=0
has_instance=0
args=("$@")
for ((i = 0; i < ${#args[@]}; i++)); do
    case "${args[i]}" in
        --aux-uart-log)
            has_aux_log=1
            if [ $((i + 1)) -lt ${#args[@]} ]; then aux_log="${args[i + 1]}"; fi
            ;;
        --aux-uart-log=*) has_aux_log=1; aux_log="${args[i]#*=}" ;;
        --aux-uart-input-fifo)
            has_aux_input=1
            if [ $((i + 1)) -lt ${#args[@]} ]; then aux_in="${args[i + 1]}"; fi
            ;;
        --aux-uart-input-fifo=*) has_aux_input=1; aux_in="${args[i]#*=}" ;;
        --instance|--instance=*) has_instance=1 ;;
    esac
done
mkdir -p "$ws/logs" "$(dirname "$aux_log")" "$(dirname "$aux_in")"
touch "$aux_log"
if [ ! -p "$aux_in" ]; then
    rm -f "$aux_in"
    mkfifo "$aux_in" 2>/dev/null || true
fi

quote() { printf '%q' "$1"; }
left="cd $(quote "$ROOT") && RHETSIM_NO_TMUX=1 ./run.sh start"
if [ "$has_instance" -eq 0 ]; then
    left+=" --instance $(quote "$INSTANCE")"
fi
for arg in "$@"; do
    left+=" $(quote "$arg")"
done
if [ "$has_aux_log" -eq 0 ]; then
    left+=" --aux-uart-log $(quote "$aux_log")"
fi
if [ "$has_aux_input" -eq 0 ]; then
    left+=" --aux-uart-input-fifo $(quote "$aux_in")"
fi
left+="; $(quote "$tmux_bin") kill-session -t $(quote "$session") 2>/dev/null || true"
right="stty -echo -icanon -isig min 1 time 0 2>/dev/null; exec python3 $(quote "$ROOT/scripts/uart-relay.py") $(quote "$aux_in") $(quote "$aux_log") 'RT-Smart console (UART3, keyboard enabled)'"

enter_session() {
    if [ "${RHETSIM_TMUX_DETACH:-0}" = "1" ]; then
        return 0
    fi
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
    " C-b Left/Right: switch | C-b q: numbers | C-b d: detach | right pane: RT-Smart keyboard "
"$tmux_bin" set-option -t "$session" status-right-length 110
"$tmux_bin" set-option -t "$session" status-style "bg=colour24,fg=white"
"$tmux_bin" select-pane -t "$session:0.0"
enter_session
