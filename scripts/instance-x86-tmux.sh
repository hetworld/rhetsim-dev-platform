#!/usr/bin/env bash
# Start the x86 hetero-soc instance inside a tmux split view:
#   left  - outer x86 Linux console (COM1 + virtio-console shell)
#   right - inner RISC-V Linux UART log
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
inner_log="$ws/logs/inner-uart.log"
mkdir -p "$ws/logs"
touch "$inner_log"

session="rhetsim-$INSTANCE"
if "$tmux_bin" has-session -t "$session" 2>/dev/null; then
    "$tmux_bin" select-pane -t "$session:0.0" 2>/dev/null || true
    exec "$tmux_bin" attach-session -t "$session"
fi

quote() { printf '%q' "$1"; }
left="cd $(quote "$ROOT") && RHETSIM_NO_TMUX=1 ./run.sh start"
for arg in "$@"; do
    left+=" $(quote "$arg")"
done
left+="; $(quote "$tmux_bin") kill-session -t $(quote "$session") 2>/dev/null || true"
right="stty -echo 2>/dev/null; printf 'inner RISC-V UART (output only; use the left pane)\\n'; tail -n +1 -F $(quote "$inner_log")"

"$tmux_bin" new-session -d -s "$session" -n hetero "$left"
"$tmux_bin" split-window -h -t "$session:0" "$right"
"$tmux_bin" select-pane -t "$session:0.0" -T "outer Linux"
"$tmux_bin" select-pane -t "$session:0.1" -T "inner RISC-V (log)"
"$tmux_bin" set-option -t "$session" pane-border-status top
"$tmux_bin" set-option -t "$session" status on
"$tmux_bin" set-option -t "$session" status-left " [x86-hetero-soc] "
"$tmux_bin" set-option -t "$session" status-right \
    " C-b Left/Right: switch | C-b q: numbers | C-b d: detach | right pane is log-only "
"$tmux_bin" set-option -t "$session" status-right-length 110
"$tmux_bin" set-option -t "$session" status-style "bg=colour24,fg=white"
"$tmux_bin" select-pane -t "$session:0.0"
exec "$tmux_bin" attach-session -t "$session"
