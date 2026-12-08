#!/usr/bin/env bash
# F1.10 guest PowerControl over a Channel boundary.
#
# One Linux boot with two active children:
#   dpu0: grants off/on/reset; power-cycled by the root guest.
#   mcu0: always_on with grants on/reset; off must be denied and it must stay
#         alive while dpu0 is reset.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# shellcheck source=scripts/lib/common.sh
source "$ROOT/scripts/lib/common.sh"

INSTANCE="$DEFAULT_INSTANCE"
TIMEOUT="${POWER_CONTROL_TIMEOUT:-120}"
while [ $# -gt 0 ]; do
    case "$1" in
        --instance) INSTANCE="$2"; shift 2 ;;
        --instance=*) INSTANCE="${1#*=}"; shift ;;
        --timeout) TIMEOUT="$2"; shift 2 ;;
        --timeout=*) TIMEOUT="${1#*=}"; shift ;;
        --help|-h)
            echo "usage: $0 [--instance NAME] [--timeout SEC]"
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

evidence="$(mktemp -d "$ws/logs/power-control.XXXXXX")"
manifest="$ws/bin/.power-control-$$.toml"
bad_manifest="$ws/bin/.power-control-bad-$$.toml"
payload="$ws/bin/.power-control-payload-$$.bin"
cleanup() {
    rm -f "$manifest" "$bad_manifest" "$payload" "$ws/bin/.power-control-input-$$"-*.txt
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

def beq(rs1, rs2, imm):
    return b_type(0x63, 0, rs1, rs2, imm)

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
code += li(13, MAGIC)     # a3 = DATA0 magic
code += li(14, REPLY)     # a4 = DATA1 reply

def puts(text):
    for ch in text.encode():
        code.append(addi(10, 0, ch))
        code.append(sb(10, 11, 0))

code.append(sw(0, 12, 0))  # DATA0 = 0 at startup
puts("CHILD_BOOT\n")
loop = len(code)
code.append(lw(15, 12, 0))
bne_index = len(code)
code.append(bne(15, 13, (loop - bne_index) * 4))
code.append(sw(14, 12, 4))  # DATA1 = REPLY
code.append(sw(0, 12, 0))   # DATA0 = 0
puts("CHILD_REPLY\n")
back_index = len(code)
code.append(beq(0, 0, (loop - back_index) * 4))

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

[[domains]]
id = "mcu0"
parent = "root"
execution = { local = "deterministic" }
always_on = true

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
id = "mcu-bus"
initiators = ["cpu0"]
targets = [
  { unit = "dram0", base = 0x40000000, size = 1048576 },
  { unit = "clint0", base = 0x44000000, size = 65536 },
  { unit = "plic0", base = 0x45000000, size = 4194304 },
  { unit = "uart0", base = 0x46000000, size = 4096 },
]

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

[[boundaries]]
id = "mbox1"
kind = "channel"

[[boundaries.sides]]
domain = "root"
window_base = 0x30001000
irq = 2
irq_sink = "plic0"

[[boundaries.sides]]
domain = "mcu0"
window_base = 0x47000000
irq = 2
irq_sink = "plic0"

[[power_grants]]
boundary = "mbox0"
side = "a"
target = "dpu0"
actions = ["off", "on", "reset"]

[[power_grants]]
boundary = "mbox1"
side = "a"
target = "mcu0"
actions = ["on", "reset"]
EOF

# Negative preflight: an always_on target must not be granted "off".
cp "$manifest" "$bad_manifest"
cat >> "$bad_manifest" <<'EOF'

[[power_grants]]
boundary = "mbox1"
side = "a"
target = "mcu0"
actions = ["off"]
EOF
bad_out="$evidence/bad-manifest.log"
if "$ws/bin/rhetsim-cli" "$bad_manifest" --list-power >"$bad_out" 2>&1; then
    die "always_on off grant was accepted"
fi
grep -aqi 'always_on' "$bad_out" \
    || die "always_on off grant failed without an always_on message"

"$ws/bin/rhetsim-cli" "$manifest" --list-power > "$evidence/list-power.log"
grep -aq 'dpu0  always_on=false' "$evidence/list-power.log" \
    || die "--list-power is missing dpu0"
grep -aq 'mcu0  always_on=true' "$evidence/list-power.log" \
    || die "--list-power is missing always_on mcu0"
grep -aq 'mbox0 side a -> dpu0' "$evidence/list-power.log" \
    || die "--list-power is missing the dpu0 grant"
"$ws/bin/rhetsim-cli" "$manifest" --print-boot-plan > "$evidence/boot-plan.log"
grep -aq 'dpu0  role=active' "$evidence/boot-plan.log" \
    || die "--print-boot-plan is missing dpu0"
grep -aq 'mcu0  role=active' "$evidence/boot-plan.log" \
    || die "--print-boot-plan is missing mcu0"

# Ten-second guest-time chunks; each request completes within one batch.
mk_input() {
    local path="$1"
    shift
    printf '%s\n' "$@" > "$path"
}
inputs=()
mk_input "$ws/bin/.power-control-input-$$-1.txt" \
    'echo POWER_BEGIN' \
    'cat /proc/device-tree/soc/channel@30000000/rhetsim,boundary-id; echo' \
    'cat /proc/device-tree/soc/channel@30001000/rhetsim,boundary-id; echo' \
    'cat /proc/device-tree/soc/channel@30000000/compatible; echo' \
    'cat /proc/device-tree/soc/channel@30001000/compatible; echo' \
    'busybox devmem 0x30000000 32 0xCAFEBABE' \
    'busybox devmem 0x30001000 32 0xCAFEBABE'
mk_input "$ws/bin/.power-control-input-$$-2.txt" \
    'echo DPU_INIT_REPLY=$(busybox devmem 0x30000004 32)' \
    'echo MCU_INIT_REPLY=$(busybox devmem 0x30001004 32)' \
    'busybox devmem 0x30000030 32 0x00000102'
mk_input "$ws/bin/.power-control-input-$$-3.txt" \
    'echo DPU_SUSPEND_STATUS=$(busybox devmem 0x30000034 32)' \
    'echo DPU_SUSPEND_STATE=$(busybox devmem 0x3000003C 32)' \
    'busybox devmem 0x30000030 32 0x00000201'
mk_input "$ws/bin/.power-control-input-$$-4.txt" \
    'echo DPU_OFF_STATUS=$(busybox devmem 0x30000034 32)' \
    'echo DPU_OFF_STATE=$(busybox devmem 0x3000003C 32)' \
    'busybox devmem 0x30000004 32 0xA5A5A5A5' \
    'busybox devmem 0x30000000 32 0xCAFEBABE'
mk_input "$ws/bin/.power-control-input-$$-5.txt" \
    'echo DPU_OFF_DATA0=$(busybox devmem 0x30000000 32)' \
    'echo DPU_OFF_DATA1=$(busybox devmem 0x30000004 32)' \
    'echo DPU_OFF_CHNL=$(busybox devmem 0x3000002C 32)' \
    'busybox devmem 0x30000030 32 0x00000300'
mk_input "$ws/bin/.power-control-input-$$-6.txt" \
    'echo DPU_ON_STATUS=$(busybox devmem 0x30000034 32)' \
    'echo DPU_ON_STATE=$(busybox devmem 0x3000003C 32)' \
    'echo DPU_ON_DATA0=$(busybox devmem 0x30000000 32)' \
    'busybox devmem 0x30000000 32 0xCAFEBABE' \
    'busybox devmem 0x30001030 32 0x00000401'
mk_input "$ws/bin/.power-control-input-$$-7.txt" \
    'echo DPU_ON_REPLY=$(busybox devmem 0x30000004 32)' \
    'echo MCU_OFF_STATUS=$(busybox devmem 0x30001034 32)' \
    'echo MCU_OFF_STATE=$(busybox devmem 0x3000103C 32)' \
    'busybox devmem 0x30001004 32 0x5A5A5A5A' \
    'busybox devmem 0x30001000 32 0xCAFEBABE'
mk_input "$ws/bin/.power-control-input-$$-8.txt" \
    'echo MCU_ALIVE_REPLY=$(busybox devmem 0x30001004 32)' \
    'busybox devmem 0x30000030 32 0x00000504'
mk_input "$ws/bin/.power-control-input-$$-9.txt" \
    'echo DPU_RESET_STATUS=$(busybox devmem 0x30000034 32)' \
    'echo DPU_RESET_STATE=$(busybox devmem 0x3000003C 32)' \
    'echo DPU_RESET_DATA0=$(busybox devmem 0x30000000 32)' \
    'busybox devmem 0x30000000 32 0xCAFEBABE' \
    'busybox devmem 0x30001000 32 0xCAFEBABE'
mk_input "$ws/bin/.power-control-input-$$-10.txt" \
    'echo DPU_RESET_REPLY=$(busybox devmem 0x30000004 32)' \
    'echo MCU_RESET_ALIVE=$(busybox devmem 0x30001004 32)' \
    'echo POWER_CONTROL_OK' \
    'busybox poweroff -f'

input_args=()
for index in $(seq 1 10); do
    inputs+=("$ws/bin/.power-control-input-$$-$index.txt")
    input_args+=(--uart-input-at "$((7000 + (index - 1) * 1000)):${inputs[$((index - 1))]}")
done

log "booting '$INSTANCE' with two active children and guest PowerControl (timeout ${TIMEOUT}s)"
set +e
timeout "$TIMEOUT" "$ws/bin/rhetsim-cli" "$manifest" \
    "${input_args[@]}" \
    --child-uart-log "$evidence/child" \
    > "$evidence/console.log" \
    2> "$evidence/simulator.log"
rc=$?
set -e

console="$evidence/console.log"
ok=1
expect() {
    grep -aqF -- "$1" "$console" || { echo "missing '$1'"; ok=0; }
}
require_count() {
    local file="$1" text="$2" expected="$3" got
    got="$(grep -acF -- "$text" "$file" 2>/dev/null || true)"
    [ "$got" -eq "$expected" ] \
        || { echo "expected $expected '$text' in $file, got $got"; ok=0; }
}

expect 'RHETSIM_INIT_OK'
expect 'POWER_BEGIN'
expect 'mbox0'
expect 'mbox1'
expect 'rhetsim,boundary-channel'
expect 'DPU_INIT_REPLY=0x0D0C0DE0'
expect 'MCU_INIT_REPLY=0x0D0C0DE0'
expect 'DPU_SUSPEND_STATUS=0x00000146'
expect 'DPU_SUSPEND_STATE=0x00000001'
expect 'DPU_OFF_STATUS=0x00000222'
expect 'DPU_OFF_STATE=0x00000000'
expect 'DPU_OFF_DATA0=0xCAFEBABE'
expect 'DPU_OFF_DATA1=0xA5A5A5A5'
expect 'DPU_OFF_CHNL=0x43484E4C'
expect 'DPU_ON_STATUS=0x00000302'
expect 'DPU_ON_STATE=0x00000001'
expect 'DPU_ON_DATA0=0x00000000'
expect 'DPU_ON_REPLY=0x0D0C0DE0'
expect 'MCU_OFF_STATUS=0x00000426'
expect 'MCU_OFF_STATE=0x00000001'
expect 'MCU_ALIVE_REPLY=0x0D0C0DE0'
expect 'DPU_RESET_STATUS=0x00000582'
expect 'DPU_RESET_STATE=0x00000001'
expect 'DPU_RESET_DATA0=0x00000000'
expect 'DPU_RESET_REPLY=0x0D0C0DE0'
expect 'MCU_RESET_ALIVE=0x0D0C0DE0'
expect 'POWER_CONTROL_OK'
if grep -aq 'guest reset: rebooting' "$console"; then
    echo "unexpected root reboot"
    ok=0
fi

dpu_log="$evidence/child/dpu0.log"
mcu_log="$evidence/child/mcu0.log"
for log_file in "$dpu_log" "$mcu_log"; do
    if [ -f "$log_file" ]; then
        if grep -aq 'RHETSIM_INIT' "$log_file"; then
            echo "$log_file contains root init markers"
            ok=0
        fi
    else
        echo "missing child UART log $log_file"
        ok=0
    fi
done
require_count "$dpu_log" 'CHILD_BOOT' 3
require_count "$dpu_log" 'CHILD_REPLY' 3
require_count "$mcu_log" 'CHILD_BOOT' 1
require_count "$mcu_log" 'CHILD_REPLY' 3

sim="$evidence/simulator.log"
require_sim() {
    grep -aqF -- "$1" "$sim" || { echo "missing simulator line '$1'"; ok=0; }
}
require_sim "active child 'dpu0' entry"
require_sim "active child 'mcu0' entry"
require_sim 'power complete boundary=mbox0 side=a target=dpu0 action=off seq=2 result=ok state=off'
require_sim 'power complete boundary=mbox0 side=a target=dpu0 action=on seq=3 result=ok state=on'
require_sim 'power complete boundary=mbox0 side=a target=dpu0 action=reset seq=5 result=ok state=on'
require_sim 'power complete boundary=mbox1 side=a target=mcu0 action=off seq=4 result=denied state=on'
require_sim 'power request denied: boundary=mbox0 side=a target=dpu0 action=suspend'
dpu_entries="$(grep -acF "active child 'dpu0' entry" "$sim" || true)"
mcu_entries="$(grep -acF "active child 'mcu0' entry" "$sim" || true)"
[ "$dpu_entries" -eq 3 ] || { echo "expected 3 dpu0 entries, got $dpu_entries"; ok=0; }
[ "$mcu_entries" -eq 1 ] || { echo "expected 1 mcu0 entry, got $mcu_entries"; ok=0; }

if [ "$ok" -ne 1 ]; then
    echo "---- tail of console.log ----"
    tail -n 120 "$console" || true
    echo "---- tail of simulator.log ----"
    tail -n 80 "$sim" || true
    if [ -f "$dpu_log" ]; then
        echo "---- tail of dpu0.log ----"
        tail -n 40 "$dpu_log" || true
    fi
    if [ -f "$mcu_log" ]; then
        echo "---- tail of mcu0.log ----"
        tail -n 40 "$mcu_log" || true
    fi
    die "power-control test failed (simulator exit code $rc)"
fi

log "power-control test passed (exit $rc, evidence: $evidence)"
