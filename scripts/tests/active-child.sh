#!/usr/bin/env bash
# Boot a root Linux plus one active bare-metal child domain. The child runs in
# its own CPU/DRAM/CLINT/PLIC/UART machine, polls the Channel DATA0 register,
# replies through DATA1, and writes its own UART log. The root guest writes the
# magic value and reads the child reply through the root side window.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# shellcheck source=scripts/lib/common.sh
source "$ROOT/scripts/lib/common.sh"

INSTANCE="$DEFAULT_INSTANCE"
TIMEOUT="${ACTIVE_CHILD_TIMEOUT:-60}"
STEPS="${ACTIVE_CHILD_STEPS:-200000000}"
REBOOT="${ACTIVE_CHILD_REBOOT:-0}"
while [ $# -gt 0 ]; do
    case "$1" in
        --instance) INSTANCE="$2"; shift 2 ;;
        --instance=*) INSTANCE="${1#*=}"; shift ;;
        --timeout) TIMEOUT="$2"; shift 2 ;;
        --timeout=*) TIMEOUT="${1#*=}"; shift ;;
        --steps) STEPS="$2"; shift 2 ;;
        --steps=*) STEPS="${1#*=}"; shift ;;
        --help|-h)
            echo "usage: $0 [--instance NAME] [--timeout SEC] [--steps N]"
            echo "  ACTIVE_CHILD_REBOOT=1 adds a guest reboot and expects two child boots"
            exit 0
            ;;
        *) die "unknown argument: $1" ;;
    esac
done

validate_instance_name "$INSTANCE"
ws="$(instance_workspace "$INSTANCE")"
require_dir "$ws"
require_cmd python3
for f in bin/rhetsim-cli bin/platform.toml bin/fw_jump.bin bin/Image bin/riscv-virt.dtb bin/initramfs.cpio; do
    require_file "$ws/$f"
done

evidence="$(mktemp -d "$ws/logs/active-child.XXXXXX")"
manifest="$ws/bin/.active-child-$$.toml"
payload="$ws/bin/.active-child-payload-$$.bin"
input="$ws/bin/.active-child-input-$$.txt"
cleanup() {
    rm -f "$manifest" "$payload" "$input"
}
trap cleanup EXIT

python3 - "$payload" <<'PY'
import struct
import sys

out = sys.argv[1]

def i_type(opcode, rd, funct3, rs1, imm):
    return ((imm & 0xFFF) << 20) | (rs1 << 15) | (funct3 << 12) | (rd << 7) | opcode

def s_type(opcode, funct3, rs1, rs2, imm):
    imm &= 0xFFF
    return (((imm >> 5) & 0x7F) << 25) | (rs2 << 20) | (rs1 << 15) | (funct3 << 12) \
        | ((imm & 0x1F) << 7) | opcode

def b_type(opcode, funct3, rs1, rs2, imm):
    imm &= 0x1FFF
    return (((imm >> 12) & 1) << 31) | (((imm >> 5) & 0x3F) << 25) | (rs2 << 20) \
        | (rs1 << 15) | (funct3 << 12) | (((imm >> 1) & 0xF) << 8) \
        | (((imm >> 11) & 1) << 7) | opcode

def lui(rd, imm20):
    return ((imm20 & 0xFFFFF) << 12) | (rd << 7) | 0x37

def addi(rd, rs1, imm):
    return i_type(0x13, rd, 0, rs1, imm)

def lw(rd, rs1, imm):
    return i_type(0x03, rd, 2, rs1, imm)

def sw(rs2, rs1, imm):
    return s_type(0x23, 2, rs1, rs2, imm)

def sb(rs2, rs1, imm):
    return s_type(0x23, 0, rs1, rs2, imm)

def bne(rs1, rs2, imm):
    return b_type(0x63, 1, rs1, rs2, imm)

def li(rd, value):
    upper = ((value + 0x800) >> 12) & 0xFFFFF
    lower = value - (upper << 12)
    return [lui(rd, upper), addi(rd, rd, lower)]

UART = 0x46000000
WINDOW = 0x47000000
MAGIC = 0xCAFEBABE
REPLY = 0x0D0C0DE0

code = []
code += li(11, UART)      # a1 = child UART
code += li(12, WINDOW)    # a2 = child Channel window
code += li(13, MAGIC)     # a3 = expected DATA0
code += li(14, REPLY)     # a4 = reply DATA1

def puts(text):
    for ch in text.encode():
        code.append(addi(10, 0, ch))  # a0 = char
        code.append(sb(10, 11, 0))    # *uart = char

puts("CHILD_BOOT\n")
lw_index = len(code)
code.append(lw(15, 12, 0))        # a5 = DATA0
bne_index = len(code)
code.append(bne(15, 13, (lw_index - bne_index) * 4))
code.append(sw(14, 12, 4))        # DATA1 = REPLY
puts("CHILD_SEEN\n")
puts("CHILD_OK\n")
code.append(0x00000073)           # ECALL

with open(out, "wb") as f:
    for word in code:
        f.write(struct.pack("<I", word))
PY

"$ws/bin/rhetsim-cli" "$ws/bin/platform.toml" --print-expanded > "$manifest"
cat >> "$manifest" <<EOF

[[domains]]
id = "dpu0"
parent = "root"
execution = { local = "deterministic" }

[domains.boot]
firmware = "$payload"
firmware_addr = 0x40000000

[[domains.units]]
id = "dram0"
kind = "rhetsim-mem-dram"
[domains.units.config]
base = 0x40000000
size_mb = 1

[[domains.units]]
id = "clint0"
kind = "rhetsim-intc-clint"
[domains.units.config]
base = 0x44000000
num_harts = 1

[[domains.units]]
id = "plic0"
kind = "rhetsim-intc-plic"
[domains.units.config]
base = 0x45000000
num_sources = 8
num_contexts = 2

[[domains.units]]
id = "uart0"
kind = "rhetsim-io-uart"
[domains.units.config]
base = 0x46000000

[[domains.units]]
id = "cpu0"
kind = "rhetsim-cpu-riscv"
[domains.units.config]
mem_base = 0x40000000

[[domains.buses]]
kind = "mem"
id = "dpu-bus"
initiators = ["cpu0"]
targets = [
  { unit = "dram0", base = 0x40000000, size = 1048576 },
  { unit = "clint0", base = 0x44000000, size = 65536 },
  { unit = "plic0", base = 0x45000000, size = 4194304 },
  { unit = "uart0", base = 0x46000000, size = 4096 },
]

[[domains.buses]]
kind = "irq"
id = "dpu-irq"
connections = [{ from = "uart0", to = "plic0", irq = 1 }]

[[boundaries]]
id = "mbox0"
kind = "channel"

[[boundaries.sides]]
domain = "root"
window_base = 0x30000000
irq = 1
irq_sink = "plic0"

[[boundaries.sides]]
domain = "dpu0"
window_base = 0x47000000
irq = 2
irq_sink = "plic0"
EOF

reboot_cmd=""
if [ "$REBOOT" = "1" ]; then
    reboot_cmd="busybox reboot -f"
fi
cat > "$input" <<EOF
echo ACTIVE_CHILD_BEGIN
busybox devmem 0x3000002C 32
busybox devmem 0x30000000 32 0xCAFEBABE
busybox sleep 1
busybox devmem 0x30000004 32
cat /proc/device-tree/soc/channel@30000000/compatible; echo
echo ACTIVE_CHILD_ROOT_OK
$reboot_cmd
EOF

reboot_args=()
if [ "$REBOOT" = "1" ]; then
    reboot_args=(--max-reboots 1)
fi

log "booting '$INSTANCE' with an active child (timeout ${TIMEOUT}s)"
set +e
timeout "$TIMEOUT" "$ws/bin/rhetsim-cli" "$manifest" \
    --steps "$STEPS" \
    --uart-input-at "7000:$input" \
    --child-uart-log "$evidence/child" \
    "${reboot_args[@]}" \
    > "$evidence/console.log" \
    2> "$evidence/simulator.log"
rc=$?
set -e

console="$evidence/console.log"
child_log="$evidence/child/dpu0.log"
ok=1
grep -aq 'RHETSIM_INIT_OK' "$console" \
    || { echo "missing RHETSIM_INIT_OK"; ok=0; }
grep -aq 'ACTIVE_CHILD_BEGIN' "$console" \
    || { echo "missing ACTIVE_CHILD_BEGIN"; ok=0; }
grep -qai '0x43484E4C' "$console" \
    || { echo "missing CHNL ID 0x43484E4C"; ok=0; }
grep -qai '0x0D0C0DE0' "$console" \
    || { echo "missing child reply 0x0D0C0DE0"; ok=0; }
grep -aq 'rhetsim,boundary-channel' "$console" \
    || { echo "missing DTB compatible rhetsim,boundary-channel"; ok=0; }
grep -aq 'ACTIVE_CHILD_ROOT_OK' "$console" \
    || { echo "missing ACTIVE_CHILD_ROOT_OK"; ok=0; }
if [ -f "$child_log" ]; then
    grep -aq 'CHILD_BOOT' "$child_log" \
        || { echo "missing child CHILD_BOOT"; ok=0; }
    grep -aq 'CHILD_SEEN' "$child_log" \
        || { echo "missing child CHILD_SEEN"; ok=0; }
    grep -aq 'CHILD_OK' "$child_log" \
        || { echo "missing child CHILD_OK"; ok=0; }
    if grep -aq 'RHETSIM_INIT_OK' "$child_log"; then
        echo "child log contains the root init marker"
        ok=0
    fi
else
    echo "missing child UART log $child_log"
    ok=0
fi
grep -aq "active child 'dpu0' entry" "$evidence/simulator.log" \
    || { echo "missing active child entry log"; ok=0; }
grep -aq 'child dpu0 halted' "$evidence/simulator.log" \
    || { echo "missing child halt log"; ok=0; }
if [ "$REBOOT" = "1" ]; then
    boots="$(grep -ac 'CHILD_BOOT' "$child_log" 2>/dev/null || true)"
    [ "$boots" -ge 2 ] \
        || { echo "expected two child boots after reboot (got $boots)"; ok=0; }
fi

if [ "$ok" -ne 1 ]; then
    echo "---- tail of console.log ----"
    tail -n 80 "$console" || true
    echo "---- tail of simulator.log ----"
    tail -n 40 "$evidence/simulator.log" || true
    if [ -f "$child_log" ]; then
        echo "---- tail of child dpu0.log ----"
        tail -n 40 "$child_log" || true
    fi
    die "active child test failed (simulator exit code $rc)"
fi

log "active child test passed (exit $rc, evidence: $evidence)"
