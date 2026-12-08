#!/usr/bin/env bash
# F1.11.2 — boot a two-hart Linux active child and drive its console.
#
# The child gets two CPU units, a CLINT sized for both harts and a PLIC with
# four contexts (M/S per hart). It runs the shared fw_jump/Image/initramfs
# bundle, reaches SMP, then receives scripted console input. Batch mode stops
# on the child's own marker instead of the root RHETSIM_INIT_OK marker.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# shellcheck source=scripts/lib/common.sh
source "$ROOT/scripts/lib/common.sh"

INSTANCE="$DEFAULT_INSTANCE"
TIMEOUT="${ACTIVE_CHILD_LINUX_SMP_TIMEOUT:-300}"
STEPS="${ACTIVE_CHILD_LINUX_SMP_STEPS:-400000000}"
INPUT_MS="${ACTIVE_CHILD_LINUX_SMP_INPUT_MS:-12000}"
while [ $# -gt 0 ]; do
    case "$1" in
        --instance) INSTANCE="$2"; shift 2 ;;
        --instance=*) INSTANCE="${1#*=}"; shift ;;
        --timeout) TIMEOUT="$2"; shift 2 ;;
        --timeout=*) TIMEOUT="${1#*=}"; shift ;;
        --steps) STEPS="$2"; shift 2 ;;
        --steps=*) STEPS="${1#*=}"; shift ;;
        --input-ms) INPUT_MS="$2"; shift 2 ;;
        --input-ms=*) INPUT_MS="${1#*=}"; shift ;;
        --help|-h)
            echo "usage: $0 [--instance NAME] [--timeout SEC] [--steps N] [--input-ms MS]"
            exit 0
            ;;
        *) die "unknown argument: $1" ;;
    esac
done

validate_instance_name "$INSTANCE"
ws="$(instance_workspace "$INSTANCE")"
require_dir "$ws"
for f in bin/rhetsim-cli bin/platform.toml bin/fw_jump.bin bin/Image bin/initramfs.cpio; do
    require_file "$ws/$f"
done

evidence="$(mktemp -d "$ws/logs/active-child-linux-smp.XXXXXX")"
manifest="$ws/bin/.active-child-linux-smp-$$.toml"
bad_clint="$ws/bin/.active-child-linux-smp-clint-$$.toml"
bad_plic="$ws/bin/.active-child-linux-smp-plic-$$.toml"
input="$ws/bin/.active-child-linux-smp-input-$$.txt"
cleanup() {
    rm -f "$manifest" "$bad_clint" "$bad_plic" "$input"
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
num_harts = 2

[[domains.units]]
id = "plic0"
kind = "rhetsim-intc-plic"
[domains.units.config]
base = 0x0c000000
num_sources = 64
num_contexts = 4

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

[[domains.units]]
id = "cpu1"
kind = "rhetsim-cpu-riscv"
[domains.units.config]
mem_base = 0x80000000
cpu_type = "rhetsim-rv64imac"

[[domains.buses]]
kind = "mem"
id = "dpu-bus"
initiators = ["cpu0", "cpu1"]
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

# Preflight: the plan must accept the two-hart child and generate its DTB.
"$ws/bin/rhetsim-cli" "$manifest" --print-boot-plan > "$evidence/boot-plan.log"
grep -aq 'dpu0  role=active' "$evidence/boot-plan.log" \
    || die "--print-boot-plan is missing the active child"
grep -aq 'runnable=yes' "$evidence/boot-plan.log" \
    || die "two-hart active child is not runnable"
grep -aq 'dtb  generated from the domain view' "$evidence/boot-plan.log" \
    || die "--print-boot-plan is missing the generated child DTB"

# Negative preflights: undersized CLINT/PLIC must fail before any asset read.
awk '
    /^id = "dpu0"$/ { child = 1 }
    child && /^num_harts = 2$/ { print "num_harts = 1"; next }
    { print }
' "$manifest" > "$bad_clint"
awk '
    /^id = "dpu0"$/ { child = 1 }
    child && /^num_contexts = 4$/ { print "num_contexts = 2"; next }
    { print }
' "$manifest" > "$bad_plic"

for pair in "clint:$bad_clint:CLINT num_harts 1 is smaller than the 2 CPU units" \
            "plic:$bad_plic:PLIC num_contexts 2 is smaller than 2 x 2 harts"; do
    name="${pair%%:*}"
    rest="${pair#*:}"
    bad="${rest%%:*}"
    needle="${rest#*:}"
    out="$evidence/bad-$name.log"
    if "$ws/bin/rhetsim-cli" "$bad" --batch >"$out" 2>&1; then
        die "two-hart child with undersized $name was accepted"
    fi
    grep -aqF -- "$needle" "$out" \
        || die "undersized $name failed without the sizing message"
    if grep -aq 'Failed to read' "$out"; then
        die "undersized $name was rejected only after reading assets"
    fi
done

cat > "$input" <<EOF
echo CHILD_CONSOLE_OK
EOF

log "booting '$INSTANCE' with a two-hart child (timeout ${TIMEOUT}s)"
set +e
timeout "$TIMEOUT" "$ws/bin/rhetsim-cli" "$manifest" \
    --batch \
    --steps "$STEPS" \
    --child-uart-input-at "dpu0:$INPUT_MS:$input" \
    --child-stop-marker "dpu0:CHILD_CONSOLE_OK" \
    --child-uart-log "$evidence/child" \
    > "$evidence/console.log" \
    2> "$evidence/simulator.log"
rc=$?
set -e

console="$evidence/console.log"
child_log="$evidence/child/dpu0.log"
sim="$evidence/simulator.log"
ok=1
expect_root() {
    tr -d '\r' < "$console" | grep -qF -- "$1" || { echo "missing root '$1'"; ok=0; }
}
expect_child() {
    if [ -f "$child_log" ]; then
        grep -aqF -- "$1" "$child_log" || { echo "missing child '$1'"; ok=0; }
    else
        echo "missing child UART log $child_log"
        ok=0
    fi
}
expect_child_line() {
    if [ -f "$child_log" ]; then
        tr -d '\r' < "$child_log" | grep -qxF -- "$1" \
            || { echo "missing child line '$1'"; ok=0; }
    else
        ok=0
    fi
}
expect_sim() {
    grep -aqF -- "$1" "$sim" || { echo "missing simulator '$1'"; ok=0; }
}

if [ "$rc" -ne 0 ]; then
    echo "simulator exit code $rc"
    ok=0
fi
expect_root 'RHETSIM_INIT_OK'

expect_child 'OpenSBI v'
expect_child 'Linux version'
expect_child 'smp: Brought up 1 node, 2 CPUs'
expect_child 'CPU1'
expect_child 'RHETSIM_INIT_OK'
expect_child_line 'CHILD_CONSOLE_OK'

expect_sim "child 'dpu0' firmware"
expect_sim "child 'dpu0' kernel"
expect_sim "child 'dpu0' DTB"
expect_sim "child 'dpu0' initrd"
expect_sim "active child 'dpu0' entry"
expect_sim "machine=built"
expect_sim "child 'dpu0' marker 'CHILD_CONSOLE_OK' reached"
expect_sim 'Boot SUCCESS: child stop marker(s) reached'

if grep -aq 'cannot build active child' "$sim"; then
    echo "child machine build failed"
    ok=0
fi

if [ "$ok" -ne 1 ]; then
    echo "---- tail of console.log ----"
    tail -n 60 "$console" || true
    echo "---- tail of simulator.log ----"
    tail -n 80 "$sim" || true
    if [ -f "$child_log" ]; then
        echo "---- tail of child dpu0.log ----"
        tail -n 100 "$child_log" || true
    fi
    die "active-child-linux-smp test failed (simulator exit code $rc)"
fi

log "active-child-linux-smp test passed (exit $rc, evidence: $evidence)"
