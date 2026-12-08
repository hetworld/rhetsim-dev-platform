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
IRQ="${ACTIVE_CHILD_IRQ:-0}"
while [ $# -gt 0 ]; do
    case "$1" in
        --instance) INSTANCE="$2"; shift 2 ;;
        --instance=*) INSTANCE="${1#*=}"; shift ;;
        --timeout) TIMEOUT="$2"; shift 2 ;;
        --timeout=*) TIMEOUT="${1#*=}"; shift ;;
        --steps) STEPS="$2"; shift 2 ;;
        --steps=*) STEPS="${1#*=}"; shift ;;
        --irq) IRQ=1; shift ;;
        --help|-h)
            echo "usage: $0 [--instance NAME] [--timeout SEC] [--steps N] [--irq]"
            echo "  ACTIVE_CHILD_REBOOT=1 adds a guest reboot and expects two child boots"
            echo "  --irq drives the child from a PLIC external-interrupt handler"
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

if [ "$IRQ" = "1" ]; then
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

def j_type(rd, imm):
    imm &= 0x1FFFFF
    return (((imm >> 20) & 1) << 31) | (((imm >> 1) & 0x3FF) << 21) \
        | (((imm >> 11) & 1) << 20) | (((imm >> 12) & 0xFF) << 12) | (rd << 7) | 0x6F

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

def csrrw(rd, csr, rs1):
    return (csr << 20) | (rs1 << 15) | (1 << 12) | (rd << 7) | 0x73

def csrrs(rd, csr, rs1):
    return (csr << 20) | (rs1 << 15) | (2 << 12) | (rd << 7) | 0x73

def csrsi(csr, imm):
    return (csr << 20) | ((imm & 0x1F) << 15) | (6 << 12) | 0x73

UART = 0x46000000
WINDOW = 0x47000000
PLIC = 0x45000000
MAGIC = 0xCAFEBABE
REPLY = 0x0D0C0DE0

def puts(code, text):
    for ch in text.encode():
        code.append(addi(10, 0, ch))  # a0 = char
        code.append(sb(10, 8, 0))     # *uart = char

setup = []
setup += li(8, UART)          # s0 = child UART
setup += li(9, WINDOW)        # s1 = child Channel window
puts(setup, "CHILD_IRQ_BOOT\n")
setup += li(12, PLIC)         # a2 = PLIC base
setup += li(16, 7)
setup.append(sw(16, 12, 8))   # priority[2] = 7
setup += li(14, PLIC + 0x2000)
setup += li(16, 4)
setup.append(sw(16, 14, 0))   # context 0 enable bit 2
setup += li(14, PLIC + 0x200000)
setup.append(sw(0, 14, 0))    # context 0 threshold = 0

handler = []
handler += li(13, PLIC + 0x200004)  # claim/complete, context 0
handler.append(lw(11, 13, 0))       # a1 = claimed source
handler.append(lw(12, 9, 0))        # a2 = DATA0
handler += li(15, MAGIC)
bne_idx = len(handler)
handler.append(bne(12, 15, 0))      # patched to the non-magic path
handler += li(16, REPLY)
handler.append(sw(16, 9, 4))        # DATA1 = reply
handler += li(16, 1)
handler.append(sw(16, 9, 0x28))     # IRQ_ACK clears the child-side pending
handler.append(sw(11, 13, 0))       # complete the PLIC claim
puts(handler, "CHILD_IRQ_SEEN\n")
puts(handler, "CHILD_IRQ_OK\n")
handler.append(csrrw(0, 0x305, 0))  # mtvec = 0 so ECALL halts the hart
handler.append(0x00000073)          # ECALL halts the child in M-mode
skip = len(handler)
handler.append(sw(11, 13, 0))       # complete on the non-magic path
handler.append(0x30200073)          # MRET
handler[bne_idx] = bne(12, 15, (skip - bne_idx) * 4)

# mtvec is loaded after the setup; the handler starts after the 8-word
# prologue and the main WFI loop follows the handler.
extra_len = 2 + 1 + 2 + 1 + 1 + 1
handler_addr = 0x40000000 + (len(setup) + extra_len) * 4
main_addr = handler_addr + len(handler) * 4
jal_pc = 0x40000000 + (len(setup) + extra_len - 1) * 4
setup += li(12, handler_addr)
setup.append(csrrw(0, 0x305, 12))   # mtvec = handler
setup += li(16, 0x800)
setup.append(csrrs(0, 0x304, 16))   # mie.MEIE
setup.append(csrsi(0x300, 8))       # mstatus.MIE
setup.append(j_type(0, main_addr - jal_pc))
setup += handler
setup.append(0x10500073)            # main: WFI
setup.append(j_type(0, -4))         # jump back to WFI

with open(out, "wb") as f:
    for word in setup:
        f.write(struct.pack("<I", word))
PY
else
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
fi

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
elif [ "$IRQ" = "1" ]; then
    reboot_cmd="busybox poweroff -f"
fi
if [ "$IRQ" = "1" ]; then
cat > "$input" <<EOF
echo ACTIVE_CHILD_IRQ_BEGIN
busybox devmem 0x3000002C 32
busybox devmem 0x30000000 32 0xCAFEBABE
busybox devmem 0x30000024 32 1
busybox sleep 1
busybox devmem 0x30000004 32
cat /proc/device-tree/soc/channel@30000000/compatible; echo
echo ACTIVE_CHILD_IRQ_ROOT_OK
$reboot_cmd
EOF
else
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
fi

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
if [ "$IRQ" = "1" ]; then
    begin_mark=ACTIVE_CHILD_IRQ_BEGIN
    ok_mark=ACTIVE_CHILD_IRQ_ROOT_OK
    child_marks=(CHILD_IRQ_BOOT CHILD_IRQ_SEEN CHILD_IRQ_OK)
else
    begin_mark=ACTIVE_CHILD_BEGIN
    ok_mark=ACTIVE_CHILD_ROOT_OK
    child_marks=(CHILD_BOOT CHILD_SEEN CHILD_OK)
fi
grep -aq 'RHETSIM_INIT_OK' "$console" \
    || { echo "missing RHETSIM_INIT_OK"; ok=0; }
grep -aq "$begin_mark" "$console" \
    || { echo "missing $begin_mark"; ok=0; }
grep -qai '0x43484E4C' "$console" \
    || { echo "missing CHNL ID 0x43484E4C"; ok=0; }
grep -qai '0x0D0C0DE0' "$console" \
    || { echo "missing child reply 0x0D0C0DE0"; ok=0; }
grep -aq 'rhetsim,boundary-channel' "$console" \
    || { echo "missing DTB compatible rhetsim,boundary-channel"; ok=0; }
grep -aq "$ok_mark" "$console" \
    || { echo "missing $ok_mark"; ok=0; }
if [ -f "$child_log" ]; then
    for mark in "${child_marks[@]}"; do
        grep -aq "$mark" "$child_log" \
            || { echo "missing child $mark"; ok=0; }
    done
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
