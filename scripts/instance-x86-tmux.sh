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
scenario=""
prev=""
for arg in "$@"; do
    if [ "$prev" = "--scenario" ]; then
        scenario="$arg"
    fi
    case "$arg" in
        --scenario=*) scenario="${arg#*=}" ;;
    esac
    prev="$arg"
done
scenario="${scenario:-$(instance_run_scenario "$INSTANCE")}"
manifest="$ws/bin/scenarios/$scenario.toml"
boot_mode="$(instance_run_boot "$INSTANCE")"
platform_args=0
for arg in "$@"; do
    case "$arg" in
        --platform|--scenario|--scenario=*) platform_args=1 ;;
    esac
done
use_inner=0
if [ "$platform_args" -eq 1 ]; then
    if [ -f "$manifest" ] && grep -q 'riscv_soc_inner_uart_input' "$manifest"; then
        use_inner=1
    fi
elif [ "$boot_mode" = "distro" ] && [ -n "$(instance_distro_get "$INSTANCE" dpu_inner_os)" ]; then
    use_inner=1
fi

inner_log="$ws/logs/inner-uart.log"
inner_in="$ws/run/inner-uart.in"
mkdir -p "$ws/logs" "$ws/run"
touch "$inner_log"
if [ ! -p "$inner_in" ]; then
    rm -f "$inner_in"
    mkfifo "$inner_in" 2>/dev/null || true
fi

session="rhetsim-$INSTANCE"
# Inside an existing tmux client, attach-session would be rejected ("sessions
# should be nested with care"); switch that client to the simulator session
# instead. Do not exec: the current shell must survive so its pane stays alive.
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

quote() { printf '%q' "$1"; }
left="cd $(quote "$ROOT") && RHETSIM_NO_TMUX=1 ./run.sh start"
for arg in "$@"; do
    left+=" $(quote "$arg")"
done
left+="; $(quote "$tmux_bin") kill-session -t $(quote "$session") 2>/dev/null || true"
if [ "$use_inner" -eq 1 ]; then
    right="stty -echo -icanon -isig min 1 time 0 2>/dev/null; exec python3 $(quote "$ROOT/scripts/uart-relay.py") $(quote "$inner_in") $(quote "$inner_log") 'inner RISC-V UART (keyboard enabled)'"
else
    right="stty -echo 2>/dev/null; printf 'scenario %s has no inner UART\\r\\n' $(quote "$scenario"); tail -n +1 -F $(quote "$inner_log")"
fi

"$tmux_bin" new-session -d -s "$session" -n hetero "$left"
"$tmux_bin" split-window -h -t "$session:0" "$right"
"$tmux_bin" select-pane -t "$session:0.0" -T "outer Linux"
"$tmux_bin" select-pane -t "$session:0.1" -T "inner RISC-V"
"$tmux_bin" set-option -t "$session" pane-border-status top
"$tmux_bin" set-option -t "$session" status on
"$tmux_bin" set-option -t "$session" status-left " [x86-kvm-dpu] "
"$tmux_bin" set-option -t "$session" status-right \
    " C-b Left/Right: switch | C-b q: numbers | C-b d: detach | right pane: inner keyboard "
"$tmux_bin" set-option -t "$session" status-right-length 110
"$tmux_bin" set-option -t "$session" status-style "bg=colour24,fg=white"
"$tmux_bin" select-pane -t "$session:0.0"
enter_session
