#!/usr/bin/env bash
# F1.11.1 — boot a single-hart Linux active child through OpenSBI.
#
# The child gets a generated DTB from its DomainView, the shared
# fw_jump/Image/initramfs assets and the standard virt layout in its own
# address space. The root guest sleeps long enough for the child to reach
# /init, then powers off. Child output goes to the child UART log.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# shellcheck source=scripts/lib/common.sh
source "$ROOT/scripts/lib/common.sh"

INSTANCE="$DEFAULT_INSTANCE"
TIMEOUT="${ACTIVE_CHILD_LINUX_TIMEOUT:-300}"
SLEEP_SECS="${ACTIVE_CHILD_LINUX_SLEEP:-20}"
while [ $# -gt 0 ]; do
    case "$1" in
        --instance) INSTANCE="$2"; shift 2 ;;
        --instance=*) INSTANCE="${1#*=}"; shift ;;
        --timeout) TIMEOUT="$2"; shift 2 ;;
        --timeout=*) TIMEOUT="${1#*=}"; shift ;;
        --sleep) SLEEP_SECS="$2"; shift 2 ;;
        --sleep=*) SLEEP_SECS="${1#*=}"; shift ;;
        --help|-h)
            echo "usage: $0 [--instance NAME] [--timeout SEC] [--sleep SEC]"
            exit 0
            ;;
        *) die "unknown argument: $1" ;;
    esac
done

validate_instance_name "$INSTANCE"
ws="$(instance_workspace "$INSTANCE")"
require_dir "$ws"
for f in bin/rhetsim-cli bin/platform.toml bin/fw_jump.bin bin/Image bin/initramfs.cpio bin/riscv-virt.dtb; do
    require_file "$ws/$f"
done

evidence="$(mktemp -d "$ws/logs/active-child-linux.XXXXXX")"
manifest="$ws/bin/.active-child-linux-$$.toml"
bad_manifest="$ws/bin/.active-child-linux-bad-$$.toml"
input="$ws/bin/.active-child-linux-input-$$.txt"
cleanup() {
    rm -f "$manifest" "$bad_manifest" "$input"
}
trap cleanup EXIT

"$ws/bin/rhetsim-cli" "$ws/bin/platform.toml" --print-expanded > "$manifest"
cat >> "$manifest" <<EOF

[[domains]]
id = "dpu0"
parent = "root"
execution = { local = "deterministic" }

[domains.boot]
firmware = "$ws/bin/fw_jump.bin"
kernel = "$ws/bin/Image"
initrd = "$ws/bin/initramfs.cpio"

[[domains.units]]
id = "dram0"
kind = "rhetsim-mem-dram"
[domains.units.config]
base = 0x80000000
size_mb = 64

[[domains.units]]
id = "clint0"
kind = "rhetsim-intc-clint"
[domains.units.config]
base = 0x02000000
num_harts = 1

[[domains.units]]
id = "plic0"
kind = "rhetsim-intc-plic"
[domains.units.config]
base = 0x0c000000
num_sources = 64
num_contexts = 2

[[domains.units]]
id = "uart0"
kind = "rhetsim-io-uart"
[domains.units.config]
base = 0x10000000

[[domains.units]]
id = "cpu0"
kind = "rhetsim-cpu-riscv"
[domains.units.config]
mem_base = 0x80000000
cpu_type = "rhetsim-rv64imac"

[[domains.buses]]
kind = "mem"
id = "dpu-bus"
initiators = ["cpu0"]
targets = [
  { unit = "dram0", base = 0x80000000, size = 0x04000000 },
  { unit = "clint0", base = 0x02000000, size = 0x10000 },
  { unit = "plic0", base = 0x0c000000, size = 0x4000000 },
  { unit = "uart0", base = 0x10000000, size = 0x100 },
]

[[domains.buses]]
kind = "irq"
id = "dpu-irq"
connections = [{ from = "uart0", to = "plic0", irq = 10 }]
EOF

# Preflight: the plan must show the generated DTB and the kernel/initrd.
"$ws/bin/rhetsim-cli" "$manifest" --print-boot-plan > "$evidence/boot-plan.log"
grep -aq 'dpu0  role=active' "$evidence/boot-plan.log" \
    || die "--print-boot-plan is missing the active child"
grep -aq 'kernel  manifest=' "$evidence/boot-plan.log" \
    || die "--print-boot-plan is missing the child kernel"
grep -aq 'initrd  manifest=' "$evidence/boot-plan.log" \
    || die "--print-boot-plan is missing the child initrd"
grep -aq 'dtb  generated from the domain view' "$evidence/boot-plan.log" \
    || die "--print-boot-plan is missing the generated child DTB"

# Negative preflight: a child kernel without firmware must fail before reads.
awk '
    /^\[domains\.boot\]/ { child = 1 }
    child && /^firmware = / { next }
    { print }
' "$manifest" > "$bad_manifest"
bad_out="$evidence/bad-manifest.log"
if "$ws/bin/rhetsim-cli" "$bad_manifest" --batch >"$bad_out" 2>&1; then
    die "child kernel without firmware was accepted"
fi
grep -aqi 'firmware' "$bad_out" \
    || die "kernel without firmware failed without a firmware message"
if grep -aq 'Failed to read' "$bad_out"; then
    die "kernel without firmware was rejected only after reading assets"
fi

cat > "$input" <<EOF
echo ROOT_CHILD_LINUX_BEGIN
busybox sleep $SLEEP_SECS
echo ROOT_CHILD_LINUX_OK
busybox poweroff -f
EOF

log "booting '$INSTANCE' with a Linux child (timeout ${TIMEOUT}s, sleep ${SLEEP_SECS}s)"
set +e
timeout "$TIMEOUT" "$ws/bin/rhetsim-cli" "$manifest" \
    --uart-input-at "7000:$input" \
    --child-uart-log "$evidence/child" \
    > "$evidence/console.log" \
    2> "$evidence/simulator.log"
rc=$?
set -e

console="$evidence/console.log"
child_log="$evidence/child/dpu0.log"
sim="$evidence/simulator.log"
ok=1
# Match complete output lines only: the injected script echoes the command
# text ("~ # echo ROOT_CHILD_LINUX_OK") before the marker is printed.
expect() {
    tr -d '\r' < "$console" | grep -qxF -- "$1" || { echo "missing root '$1'"; ok=0; }
}
expect_child() {
    if [ -f "$child_log" ]; then
        grep -aqF -- "$1" "$child_log" || { echo "missing child '$1'"; ok=0; }
    else
        echo "missing child UART log $child_log"
        ok=0
    fi
}
expect_sim() {
    grep -aqF -- "$1" "$sim" || { echo "missing simulator '$1'"; ok=0; }
}

expect 'RHETSIM_INIT_OK'
expect 'ROOT_CHILD_LINUX_BEGIN'
expect 'ROOT_CHILD_LINUX_OK'

expect_child 'OpenSBI v'
expect_child 'Linux version'
expect_child 'rhetsim.domain=dpu0'
expect_child 'RHETSIM_INIT_BEGIN'
expect_child 'RHETSIM_INIT_SLEPT'
expect_child 'RHETSIM_INIT_OK'

expect_sim "child 'dpu0' firmware"
expect_sim "child 'dpu0' kernel"
expect_sim "child 'dpu0' DTB"
expect_sim "child 'dpu0' initrd"
expect_sim "active child 'dpu0' entry"
expect_sim "machine=built"
if grep -aq 'cannot build active child' "$sim"; then
    echo "child machine build failed"
    ok=0
fi

if [ "$ok" -ne 1 ]; then
    echo "---- tail of console.log ----"
    tail -n 80 "$console" || true
    echo "---- tail of simulator.log ----"
    tail -n 80 "$sim" || true
    if [ -f "$child_log" ]; then
        echo "---- tail of child dpu0.log ----"
        tail -n 120 "$child_log" || true
    fi
    die "active-child-linux test failed (simulator exit code $rc)"
fi

log "active-child-linux test passed (exit $rc, evidence: $evidence)"
