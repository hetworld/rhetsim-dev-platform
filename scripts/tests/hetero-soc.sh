#!/usr/bin/env bash
# Run the full-system scenarios of the x86 heterogeneous-SoC instance.
# M5-A baremetal is intentionally not part of this suite; it is not a
# full-system (outer Linux + inner Linux) environment.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# shellcheck source=scripts/lib/common.sh
source "$ROOT/scripts/lib/common.sh"

INSTANCE="x86-kvm-dpu"
NO_BUILD=0
TIMEOUT="${HETERO_SOC_TIMEOUT:-300}"
SCENARIOS="virtio inner vdpa sriov"
while [ $# -gt 0 ]; do
    case "$1" in
        --instance) INSTANCE="$2"; shift 2 ;;
        --instance=*) INSTANCE="${1#*=}"; shift ;;
        --no-build) NO_BUILD=1; shift ;;
        --timeout) TIMEOUT="$2"; shift 2 ;;
        --timeout=*) TIMEOUT="${1#*=}"; shift ;;
        --scenarios) SCENARIOS="$2"; shift 2 ;;
        --scenarios=*) SCENARIOS="${1#*=}"; shift ;;
        --help|-h)
            echo "usage: $0 [--instance NAME] [--no-build] [--timeout S] [--scenarios 'virtio inner vdpa sriov']"
            echo "  sriov uses the host kernel; stage it with RHETSIM_HOST_KERNEL=<vmlinuz>"
            echo "  when /boot/vmlinuz-\$(uname -r) is not readable"
            exit 0
            ;;
        *) die "unknown argument: $1" ;;
    esac
done

validate_instance_name "$INSTANCE"
ws="$(instance_workspace "$INSTANCE")"
[ "$(instance_machine_type "$INSTANCE" 2>/dev/null || true)" = "x86-kvm" ] ||
    die "instance '$INSTANCE' is not an x86-kvm instance"

if [ "$NO_BUILD" -eq 0 ]; then
    "$ROOT/run.sh" create "$INSTANCE" >/dev/null
    "$ROOT/run.sh" build "$INSTANCE" >/dev/null
else
    for f in "$ws/bin/rhetsim-cli" "$ws/bin/rootfs.img" "$ws/bin/scenarios/vdpa.toml"; do
        require_file "$f"
    done
fi

failures=0
for scenario in $SCENARIOS; do
    manifest="$ws/bin/scenarios/$scenario.toml"
    if [ ! -f "$manifest" ]; then
        warn "scenario '$scenario': manifest missing ($manifest)"
        failures=$((failures + 1))
        continue
    fi
    inner_log="$ws/logs/inner-uart.log"
    rm -f "$inner_log"
    log "scenario $scenario"
    set +e
    RHETSIM_NO_TMUX=1 timeout "$TIMEOUT" "$ROOT/run.sh" start "$INSTANCE" \
        --platform --scenario "$scenario" --batch >/dev/null 2>&1
    rc=$?
    set -e
    runlog="$ws/logs/latest/uart.log"
    if [ "$rc" -ne 0 ]; then
        warn "scenario '$scenario': simulator exited $rc"
        failures=$((failures + 1))
        [ -f "$runlog" ] && tail -n 40 "$runlog" >&2 || true
        continue
    fi
    missing=()
    if [ "$scenario" = "sriov" ]; then
        for marker in \
            "RHETSIM_INSTANCE_SCENARIO=$scenario" \
            "RHETSIM_INSTANCE_SRIOV_VF_DRIVER=virtio-pci" \
            "RHETSIM_INSTANCE_SRIOV_PF_QUERY=status=1 num_vfs=1 enabled=1" \
            "RHETSIM_INSTANCE_SRIOV_NET_DHCP_OK" \
            "RHETSIM_INSTANCE_SRIOV_NET_PING_OK" \
            "RHETSIM_INSTANCE_SRIOV_OK" \
            "RHETSIM_INSTANCE_STATUS=0"; do
            grep -qF "$marker" "$runlog" 2>/dev/null || missing+=("$marker")
        done
    else
        for marker in \
            "RHETSIM_INSTANCE_SCENARIO=$scenario" \
            "RHETSIM_INSTANCE_VDB_OK" \
            "RHETSIM_INSTANCE_MATCH" \
            "RHETSIM_INSTANCE_STATUS=0"; do
            grep -qF "$marker" "$runlog" 2>/dev/null || missing+=("$marker")
        done
    fi
    if [ "$scenario" = "vdpa" ]; then
        grep -qE '^RHETSIM_INSTANCE_BDF=' "$runlog" 2>/dev/null ||
            missing+=("RHETSIM_INSTANCE_BDF=")
    fi
    if [ "$scenario" = "inner" ] || [ "$scenario" = "vdpa" ]; then
        for marker in M5D_SERVICE_READY M5D_SERVICE_CMD; do
            grep -qF "$marker" "$inner_log" 2>/dev/null || missing+=("inner:$marker")
        done
    fi
    if [ ${#missing[@]} -ne 0 ]; then
        warn "scenario '$scenario': missing ${missing[*]}"
        failures=$((failures + 1))
        [ -f "$runlog" ] && tail -n 40 "$runlog" >&2 || true
        continue
    fi
    log "scenario $scenario: ok"
done

if [ "$failures" -ne 0 ]; then
    die "$failures scenario(s) failed; logs under $ws/logs"
fi
log "hetero-soc scenarios passed: $SCENARIOS"
