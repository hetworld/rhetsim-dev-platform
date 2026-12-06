#!/usr/bin/env bash
# K230 dual-console interaction test.
#
# Starts the K230 tmux split detached with caller-supplied aux log and FIFO,
# waits for the RT-Smart msh prompt, sends "help" to the right pane and
# requires the command echo plus the RT-Thread command list in that custom
# log. The default big-core-uart.log must stay untouched, proving the
# launcher honors custom paths instead of silently tailing the default one.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# shellcheck source=scripts/lib/common.sh
source "$ROOT/scripts/lib/common.sh"
# shellcheck source=scripts/lib/tmux.sh
source "$ROOT/scripts/lib/tmux.sh"

INSTANCE="canmv-k230"
BUILD=1
TIMEOUT="${K230_CONSOLE_TIMEOUT:-180}"

usage() {
    cat <<EOF
usage: $0 [instance] [--instance NAME] [--no-build] [--timeout SEC]

Starts scripts/instance-k230-tmux.sh detached with a custom aux log/FIFO,
types "help" into the RT-Smart pane and checks the result in that log.
EOF
}

while [ $# -gt 0 ]; do
    case "$1" in
        --instance) INSTANCE="$2"; shift 2 ;;
        --instance=*) INSTANCE="${1#*=}"; shift ;;
        --no-build) BUILD=0; shift ;;
        --timeout) TIMEOUT="$2"; shift 2 ;;
        --timeout=*) TIMEOUT="${1#*=}"; shift ;;
        --help|-h) usage; exit 0 ;;
        -*) die "unknown argument: $1 (try --help)" ;;
        *) INSTANCE="$1"; shift ;;
    esac
done

validate_instance_name "$INSTANCE"
[ "$BUILD" -eq 1 ] && "$ROOT/run.sh" build "$INSTANCE"
ws="$(instance_workspace "$INSTANCE")"
require_dir "$ws"
for f in "$ws/bin/rhetsim-cli" "$ws/bin/platform.toml" \
    "$ws/bin/big-core-fw_payload.bin"; do
    require_file "$f"
done
tmux_bin="$(resolve_tmux)" || die "tmux not found; install tmux to run the console test"

report_dir="$ws/logs/k230-console"
rm -rf "$report_dir"
mkdir -p "$report_dir"
aux_log="$report_dir/big-core-uart.log"
aux_in="$ws/run/k230-console.in"
default_log="$ws/logs/big-core-uart.log"
start_log="$report_dir/tmux-start.log"
pane_log="$report_dir/rt-smart-pane.txt"
session="rhetsim-$INSTANCE-console-test"

log_msg() { printf '[k230-console] %s\n' "$*"; }
fail() {
    printf '::error::%s\n' "$*" >&2
    exit 1
}

cleanup() {
    "$tmux_bin" kill-session -t "$session" 2>/dev/null || true
    for _ in $(seq 1 50); do
        pgrep -f "$ws/bin/rhetsim-cli" >/dev/null 2>&1 || break
        sleep 0.1
    done
}
trap cleanup EXIT

# The test owns a distinct session name. Refuse to run while the user's
# interactive session is active; the instance lock would fail anyway.
if "$tmux_bin" has-session -t "rhetsim-$INSTANCE" 2>/dev/null; then
    fail "tmux session rhetsim-$INSTANCE is active; close it before running the console test"
fi
"$tmux_bin" kill-session -t "$session" 2>/dev/null || true
rm -f "$aux_in" "$aux_log"

if [ -e "$default_log" ]; then
    default_hash="$(sha256sum "$default_log" | awk '{print $1}')"
else
    default_hash=""
fi

log_msg "starting detached tmux session with custom aux paths"
set +e
RHETSIM_TMUX_DETACH=1 RHETSIM_TMUX_SESSION="$session" \
    "$ROOT/scripts/instance-k230-tmux.sh" "$INSTANCE" \
    --aux-uart-log "$aux_log" --aux-uart-input-fifo "$aux_in" \
    >"$start_log" 2>&1
rc=$?
set -e
if [ "$rc" -ne 0 ]; then
    tail -30 "$start_log" >&2 || true
    fail "tmux launcher failed (exit $rc)"
fi

for _ in $(seq 1 50); do
    "$tmux_bin" has-session -t "$session" 2>/dev/null && break
    sleep 0.1
done
"$tmux_bin" has-session -t "$session" 2>/dev/null || {
    tail -30 "$start_log" >&2 || true
    fail "tmux session did not start"
}

wait_for() {
    local pattern="$1" label="$2"
    local deadline=$(( $(date +%s) + TIMEOUT ))
    while [ "$(date +%s)" -lt "$deadline" ]; do
        if grep -aq -- "$pattern" "$aux_log" 2>/dev/null; then
            log_msg "ok: $label"
            return 0
        fi
        if ! "$tmux_bin" has-session -t "$session" 2>/dev/null; then
            tail -30 "$start_log" >&2 || true
            fail "session exited while waiting for $label"
        fi
        sleep 0.5
    done
    tail -40 "$aux_log" >&2 2>/dev/null || true
    fail "timed out after ${TIMEOUT}s waiting for $label"
}

wait_for "msh />" "RT-Smart msh prompt"
[ -p "$aux_in" ] || fail "custom FIFO $aux_in was not created"

"$tmux_bin" send-keys -t "$session:0.1" 'help' Enter
wait_for "RT-Thread shell commands" "RT-Thread help output"
grep -aq '^help' "$aux_log" || fail "the typed command was not echoed"
log_msg "ok: command echo"

"$tmux_bin" capture-pane -p -t "$session:0.1" -S -200 >"$pane_log" 2>/dev/null || true

if [ -n "$default_hash" ]; then
    now_hash="$(sha256sum "$default_log" | awk '{print $1}')"
    [ "$now_hash" = "$default_hash" ] ||
        fail "default aux log $default_log was modified"
else
    [ ! -e "$default_log" ] || fail "default aux log $default_log was created"
fi
log_msg "ok: custom paths honored (default log untouched)"

log_msg "PASS canmv-k230 dual console interaction"
log_msg "evidence: $report_dir"
