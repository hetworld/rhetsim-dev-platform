#!/usr/bin/env bash
# F1.12 DC-1 — boot the x86+DPU instance from a v2 host/DPU domain manifest.
#
# Phase 1 (no KVM or disk images needed) generates the DC-1 manifest and
# checks the domain tree and composite PcieFunction boundary through the CLI.
# Phase 2 boots the AlmaLinux distro with the inner M5-D Linux and asserts the
# outer Linux boot, the inner service and the adapter/scope wiring. The host
# reboot lifecycle is covered by Rust tests; this script exercises one boot.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# shellcheck source=scripts/lib/common.sh
source "$ROOT/scripts/lib/common.sh"

INSTANCE="${DC1_INSTANCE:-x86-kvm-dpu}"
TIMEOUT="${DC1_TIMEOUT:-300}"
TIME_NS="${DC1_TIME_NS:-60000000000}"
QUANTUM_NS="${DC1_QUANTUM_NS:-1000000000}"
NO_BUILD=0
NO_BOOT=0
while [ $# -gt 0 ]; do
    case "$1" in
        --instance) INSTANCE="$2"; shift 2 ;;
        --instance=*) INSTANCE="${1#*=}"; shift ;;
        --timeout) TIMEOUT="$2"; shift 2 ;;
        --timeout=*) TIMEOUT="${1#*=}"; shift ;;
        --time) TIME_NS="$2"; shift 2 ;;
        --time=*) TIME_NS="${1#*=}"; shift ;;
        --quantum) QUANTUM_NS="$2"; shift 2 ;;
        --quantum=*) QUANTUM_NS="${1#*=}"; shift ;;
        --no-build) NO_BUILD=1; shift ;;
        --no-boot) NO_BOOT=1; shift ;;
        --help|-h)
            echo "usage: $0 [--instance NAME] [--timeout SEC] [--time NS] [--quantum NS] [--no-build] [--no-boot]"
            echo "  export RHETSIM_SRC=<rhetsim source worktree> when rebuilding the instance"
            exit 0
            ;;
        *) die "unknown argument: $1" ;;
    esac
done

validate_instance_name "$INSTANCE"
ws="$(instance_workspace "$INSTANCE")"
require_dir "$ws"
evidence="$(mktemp -d "$ws/logs/dc-1.XXXXXX")"

log "DC-1 manifest for '$INSTANCE'"
set +e
RHETSIM_NO_TMUX=1 "$ROOT/run.sh" start "$INSTANCE" --dc1 --print-manifest-only \
    >"$evidence/manifest.log" 2>"$evidence/manifest.err"
rc=$?
set -e
if [ "$rc" -ne 0 ]; then
    cat "$evidence/manifest.err" >&2 || true
    die "DC-1 manifest generation failed (exit $rc)"
fi
manifest="$(tail -n 1 "$evidence/manifest.log")"
require_file "$manifest"
log "manifest: $manifest"

if [ "$NO_BUILD" -eq 0 ]; then
    log "building '$INSTANCE' (RHETSIM_SRC=${RHETSIM_SRC:-<instance src>})"
    RHETSIM_NO_TMUX=1 "$ROOT/run.sh" build "$INSTANCE" >"$evidence/build.log" 2>&1 \
        || die "build failed; see $evidence/build.log"
else
    require_file "$ws/bin/rhetsim-cli"
fi
bin="$ws/bin/rhetsim-cli"

# Phase 1: contract preflight, no KVM.
"$bin" "$manifest" --list-domains >"$evidence/domains.log" 2>&1 \
    || die "--list-domains failed"
"$bin" "$manifest" --list-boundaries >"$evidence/boundaries.log" 2>&1 \
    || die "--list-boundaries failed"
grep -q 'Domains (2) for' "$evidence/domains.log" \
    || die "DC-1 manifest does not declare two domains"
grep -q 'root  parent=-' "$evidence/domains.log" \
    || die "DC-1 root domain is missing"
grep -q 'execution=local(host_driven)' "$evidence/domains.log" \
    || die "DC-1 root domain is not host_driven"
grep -q 'dpu  parent=root  execution=local(free_running)' "$evidence/domains.log" \
    || die "DC-1 dpu domain is not a local child"
grep -q 'dpu-pf  kind=pcie_function  owner=composite' "$evidence/boundaries.log" \
    || die "DC-1 pcie_function boundary is missing"
grep -q 'side a  domain=root  view=cpu0' "$evidence/boundaries.log" \
    || die "DC-1 boundary host side is missing"
grep -q 'side b  domain=dpu  view=soc0' "$evidence/boundaries.log" \
    || die "DC-1 boundary device side is missing"
log "contract preflight passed"

if [ "$NO_BOOT" -eq 1 ]; then
    log "DC-1 preflight only (--no-boot, evidence: $evidence)"
    exit 0
fi

# Phase 2 prerequisites: real distro boot.
image="$(instance_distro_get "$INSTANCE" image "")"
firmware="$(instance_distro_get "$INSTANCE" firmware "")"
if [ ! -e /dev/kvm ]; then
    warn "SKIP DC-1 distro boot: /dev/kvm is not available"
    exit 0
fi
if [ ! -f "$image" ] || [ ! -f "$firmware" ]; then
    warn "SKIP DC-1 distro boot: missing AlmaLinux image or OVMF firmware"
    exit 0
fi
require_file "$ws/bin/inner-os/m5d/fw_jump.bin"

inner_log="$ws/logs/inner-uart.log"
uart="$evidence/console.log"
sim="$evidence/sim.log"
rm -f "$inner_log"
mkdir -p "$ws/run"
if [ ! -e "$ws/run/inner-uart.in" ]; then
    mkfifo "$ws/run/inner-uart.in"
fi
log "booting '$INSTANCE' distro with DC-1 (timeout ${TIMEOUT}s, guest ${TIME_NS}ns, quantum ${QUANTUM_NS}ns)"
set +e
"$bin" "$manifest" -nographic --time "$TIME_NS" --quantum "$QUANTUM_NS" \
    --log-file "$sim" \
    >"$uart" 2>"$evidence/simulator.err" &
sim_pid=$!
set -e

markers_ready() {
    [ -f "$uart" ] && [ -f "$inner_log" ] && [ -f "$sim" ] || return 1
    grep -aqF 'Linux version' "$uart" || return 1
    grep -aqF 'BdsDxe' "$uart" || return 1
    grep -aqF 'M5D_SERVICE_READY' "$inner_log" || return 1
    grep -aqF 'Execution scopes: 2' "$sim" || return 1
    grep -aqF 'DC-1 adapter: domain' "$sim" || return 1
    return 0
}

deadline=$((SECONDS + TIMEOUT))
while [ "$SECONDS" -lt "$deadline" ]; do
    if markers_ready; then
        break
    fi
    if ! kill -0 "$sim_pid" 2>/dev/null; then
        break
    fi
    sleep 1
done
if kill -0 "$sim_pid" 2>/dev/null; then
    kill -TERM "$sim_pid" 2>/dev/null || true
    for _ in $(seq 1 20); do
        kill -0 "$sim_pid" 2>/dev/null || break
        sleep 0.25
    done
    kill -KILL "$sim_pid" 2>/dev/null || true
fi
set +e
wait "$sim_pid" 2>/dev/null
rc=$?
set -e
ok=1
expect_file() {
    if [ -f "$1" ]; then
        grep -aqF -- "$2" "$1" || { echo "missing '$2' in $1"; ok=0; }
    else
        echo "missing log file $1"
        ok=0
    fi
}
echo "simulator stopped (exit $rc)"
expect_file "$uart" 'Linux version'
expect_file "$uart" 'BdsDxe'
expect_file "$sim" 'Execution scopes: 2'
expect_file "$sim" 'mode=host_driven'
expect_file "$sim" 'mode=free_running'
expect_file "$sim" 'Boundaries: 1'
expect_file "$sim" "DC-1 adapter: domain 'dpu'"
expect_file "$inner_log" 'M5D_SERVICE_READY'
if [ -f "$sim" ] && grep -aq 'Error building platform' "$sim"; then
    echo "platform build error"
    ok=0
fi

if [ "$ok" -ne 1 ]; then
    echo "---- tail of uart.log ----"
    tail -n 60 "$uart" 2>/dev/null || true
    echo "---- tail of sim.log ----"
    tail -n 60 "$sim" 2>/dev/null || true
    echo "---- tail of inner-uart.log ----"
    tail -n 40 "$inner_log" 2>/dev/null || true
    die "DC-1 distro boot failed (simulator exit code $rc)"
fi

log "DC-1 test passed (exit $rc, evidence: $evidence)"
