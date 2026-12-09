#!/usr/bin/env bash
# A5 boot-sequence test: SCP-first, release AP, timeout and release checks.
#
# Generates a tiny bare-metal RISC-V SCP payload (prints SCP_READY and writes
# Channel DATA0) and a root kernel payload (prints ROOT_RUNNING), then boots
# a structural manifest where the root starts Off. The SCP output and the
# ready marker must arrive before the root output. The timeout and
# missing-release cases must fail deterministically.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# shellcheck source=scripts/lib/common.sh
source "$ROOT/scripts/lib/common.sh"

INSTANCE="${A5_INSTANCE:-riscv-virt}"
while [ $# -gt 0 ]; do
    case "$1" in
        --instance) INSTANCE="$2"; shift 2 ;;
        --instance=*) INSTANCE="${1#*=}"; shift ;;
        --help|-h)
            echo "usage: $0 [--instance NAME]"
            exit 0
            ;;
        *) die "unknown argument: $1" ;;
    esac
done

validate_instance_name "$INSTANCE"
ws="$(instance_workspace "$INSTANCE")"
src="${RHETSIM_SRC:-$ROOT/workspace/instances/riscv-virt/src/rhetsim}"
require_dir "$src"
cli="${RHETSIM_CLI:-$ws/bin/rhetsim-cli}"
if [ ! -x "$cli" ]; then
    cli="$src/target/debug/rhetsim-cli"
fi
require_file "$cli"

fw=""
for candidate in \
    "$ROOT/workspace/dist/rhetsim-sdk-0.1.0-dev/firmware/fw_jump.bin" \
    "$(find "$SHARED_DIR/build/firmware" -name fw_jump.bin -type f 2>/dev/null | head -n1)"; do
    if [ -n "$candidate" ] && [ -f "$candidate" ]; then
        fw="$candidate"
        break
    fi
done
[ -n "$fw" ] || die "fw_jump.bin not found; build the SDK firmware first"

dtb=""
for candidate in \
    "$ROOT/workspace/dist/rhetsim-sdk-0.1.0-dev/platforms/riscv-virt.dtb" \
    "$(find "$DIST_DIR" -name 'riscv-virt.dtb' -type f 2>/dev/null | head -n1)"; do
    if [ -n "$candidate" ] && [ -f "$candidate" ]; then
        dtb="$candidate"
        break
    fi
done
[ -n "$dtb" ] || die "riscv-virt.dtb not found in the SDK distribution"

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

python3 -I - "$tmp" <<'PY'
import pathlib
import struct
import sys

out = pathlib.Path(sys.argv[1])
UART = 0x1000_0000
CHAN = 0x4000_0000


def lui(rd, imm20):
    return (imm20 << 12) | (rd << 7) | 0x37


def addi(rd, rs1, imm):
    return ((imm & 0xFFF) << 20) | (rs1 << 15) | (rd << 7) | 0x13


def sb(rs2, rs1):
    return (rs2 << 20) | (rs1 << 15) | 0x23


def sw(rs2, rs1):
    return (rs2 << 20) | (rs1 << 15) | (2 << 12) | 0x23


def program(text, marker=None):
    ins = [lui(5, UART >> 12)]
    for byte in text:
        ins.append(addi(6, 0, byte))
        ins.append(sb(6, 5))
    if marker is not None:
        ins.append(lui(5, CHAN >> 12))
        ins.append(lui(6, marker >> 12))
        ins.append(addi(6, 6, marker & 0xFFF))
        ins.append(sw(6, 5))
    ins.append(0x6F)
    return b"".join(struct.pack("<I", word) for word in ins)


(out / "scp.bin").write_bytes(program(b"SCP_READY\n", 0x53435021))
(out / "scp_timeout.bin").write_bytes(program(b"SCP_SILENT\n"))
(out / "root.bin").write_bytes(program(b"ROOT_RUNNING\n"))
PY

write_manifest() {
    local path="$1" scp_payload="$2" timeout_steps="$3" with_release="$4"
    local release_line=""
    if [ "$with_release" = "yes" ]; then
        release_line='  { step = "release", domain = "root" },'
    fi
    cat > "$path" <<EOF
schema_version = 2
name = "a5-boot-sequence"

[[domains]]
id = "root"
initial_power = "off"

[[domains.units]]
id = "rv-core0"
kind = "rhetsim-cpu-riscv"
[domains.units.config]
mem_base = 0x80000000
cpu_type = "rhetsim-rv64imac"

[[domains.units]]
id = "rv-core1"
kind = "rhetsim-cpu-riscv"
[domains.units.config]
mem_base = 0x80000000
cpu_type = "rhetsim-rv64imac"

[[domains.units]]
id = "dram0"
kind = "rhetsim-mem-dram"
[domains.units.config]
size = 67108864
base = 0x80000000

[[domains.units]]
id = "clint0"
kind = "rhetsim-intc-clint"
[domains.units.config]
num_harts = 2
base = 0x02000000

[[domains.units]]
id = "plic0"
kind = "rhetsim-intc-plic"
[domains.units.config]
num_sources = 64
num_contexts = 4
base = 0x0c000000

[[domains.units]]
id = "uart0"
kind = "rhetsim-io-uart"

[[domains.buses]]
kind = "mem"
id = "root-sys"
initiators = ["rv-core0", "rv-core1"]
targets = [
  { unit = "dram0", base = 0x80000000, size = 67108864 },
  { unit = "clint0", base = 0x02000000, size = 65536 },
  { unit = "plic0", base = 0x0c000000, size = 67108864 },
  { unit = "uart0", base = 0x10000000, size = 256 },
]

[[domains.buses]]
kind = "irq"
id = "root-irq"
connections = [
  { from = "uart0", to = "plic0", port = "irq", irq = 10 },
]

[domains.boot]
firmware = "$fw"
firmware_addr = 0x80000000
kernel = "$tmp/root.bin"
kernel_addr = 0x80200000
sequence = [
  { step = "power_on", domain = "scp" },
  { step = "wait_ready", domain = "scp", boundary = "mhu0", side = "b", register = 0, value = 0x53435021, timeout_steps = $timeout_steps },
$release_line
]

[[domains]]
id = "scp"
parent = "root"
execution = { local = "deterministic" }
always_on = true
initial_power = "on"

[[domains.units]]
id = "cpu0"
kind = "rhetsim-cpu-riscv"

[[domains.units]]
id = "dram0"
kind = "rhetsim-mem-dram"
[domains.units.config]
size = 1048576
base = 0x80000000

[[domains.units]]
id = "clint0"
kind = "rhetsim-intc-clint"
[domains.units.config]
num_harts = 1

[[domains.units]]
id = "plic0"
kind = "rhetsim-intc-plic"
[domains.units.config]
num_sources = 64
num_contexts = 2

[[domains.units]]
id = "uart0"
kind = "rhetsim-io-uart"

[[domains.buses]]
kind = "mem"
id = "scp-sys"
initiators = ["cpu0"]
targets = [
  { unit = "dram0", base = 0x80000000 },
  { unit = "clint0", base = 0x02000000 },
  { unit = "plic0", base = 0x0c000000 },
  { unit = "uart0", base = 0x10000000 },
]

[domains.boot]
firmware = "$scp_payload"

[[boundaries]]
id = "mhu0"
kind = "channel"
owner = "platform"

[[boundaries.sides]]
domain = "root"
view = "mhu0"
window_base = 0x40000000
window_size = 0x1000

[[boundaries.sides]]
domain = "scp"
view = "mhu0"
window_base = 0x40000000
window_size = 0x1000
EOF
}

run_cli() {
    local manifest="$1" log="$2"
    timeout 240 "$cli" "$manifest" --batch --steps 20000000 --dtb "$dtb" \
        > "$log.out" 2> "$log.err"
}

# --- Positive: SCP first, then release the root ---------------------------
write_manifest "$tmp/ok.toml" "$tmp/scp.bin" 200000 yes
set +e
run_cli "$tmp/ok.toml" "$tmp/ok"
rc=$?
set -e
grep -q "boot sequence: 3 step(s) complete (root_released=true)" "$tmp/ok.err" || {
    sed -n '1,40p' "$tmp/ok.err" >&2
    die "boot sequence did not complete"
}
scp_line="$(grep -n 'SCP_READY' "$tmp/ok.out" | head -n1 | cut -d: -f1)"
root_line="$(grep -n 'ROOT_RUNNING' "$tmp/ok.out" | head -n1 | cut -d: -f1)"
[ -n "$scp_line" ] || die "SCP_READY missing from the console"
[ -n "$root_line" ] || die "ROOT_RUNNING missing from the console"
[ "$scp_line" -lt "$root_line" ] || die "root output preceded SCP_READY (lines $root_line vs $scp_line)"
if [ "$rc" -ne 0 ]; then
    # The toy kernel never starts a Linux init process; the sequence and
    # marker ordering are the success criteria for this test.
    grep -q "Boot INCOMPLETE" "$tmp/ok.err" || die "boot failed unexpectedly (rc=$rc)"
fi
log "boot sequence: SCP_READY (line $scp_line) precedes ROOT_RUNNING (line $root_line)"

# --- Negative: ready timeout ---------------------------------------------
write_manifest "$tmp/timeout.toml" "$tmp/scp_timeout.bin" 2000 yes
set +e
run_cli "$tmp/timeout.toml" "$tmp/timeout"
rc=$?
set -e
[ "$rc" -ne 0 ] || die "timeout case unexpectedly succeeded"
grep -q "did not report ready on boundary 'mhu0'" "$tmp/timeout.err" || {
    sed -n '1,40p' "$tmp/timeout.err" >&2
    die "timeout error message missing"
}
if grep -q 'ROOT_RUNNING' "$tmp/timeout.out"; then
    die "root ran after a sequence timeout"
fi
log "boot sequence: timeout rejected before root execution"

# --- Negative: missing release -------------------------------------------
write_manifest "$tmp/no-release.toml" "$tmp/scp.bin" 200000 no
set +e
"$cli" "$tmp/no-release.toml" --print-expanded > "$tmp/no-release.out" 2> "$tmp/no-release.err"
rc=$?
set -e
[ "$rc" -ne 0 ] || die "missing-release manifest unexpectedly validated"
grep -q "never releases it" "$tmp/no-release.err" || {
    sed -n '1,20p' "$tmp/no-release.err" >&2
    die "missing-release error message absent"
}
log "boot sequence: root Off without release rejected"

log "boot-sequence passed"
