#!/usr/bin/env bash
# F1.13 EM-1 — boot the K230 through the soc/little/big domain contract.
#
# Generates a v2 manifest from the built canmv-k230 platform.toml (root keeps
# the whole K230 machine; little/big become Local execution domains joined by
# a declarative IPCM channel and a little->big power grant), checks the
# contract through the CLI listings, then boots it without any asset flags:
# the little boot assets come from the little domain and the big-core
# firmware from the big domain through the EM-1 adapter. UART0 must reach the
# Linux init marker and UART3 the RT-Smart msh prompt.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# shellcheck source=scripts/lib/common.sh
source "$ROOT/scripts/lib/common.sh"

INSTANCE="${EM1_INSTANCE:-canmv-k230}"
BUILD=1
STEPS="${EM1_STEPS:-2000000000}"
BOOT_TIMEOUT="${EM1_TIMEOUT:-600}"

usage() {
    cat <<EOF
usage: $0 [instance] [--instance NAME] [--no-build] [--steps N] [--timeout SEC]

Boots canmv-k230 from a generated EM-1 domain manifest. Set RHETSIM_SRC to a
rhetsim worktree when rebuilding the instance.
EOF
}

while [ $# -gt 0 ]; do
    case "$1" in
        --instance) INSTANCE="$2"; shift 2 ;;
        --instance=*) INSTANCE="${1#*=}"; shift ;;
        --no-build) BUILD=0; shift ;;
        --steps) STEPS="$2"; shift 2 ;;
        --steps=*) STEPS="${1#*=}"; shift ;;
        --timeout) BOOT_TIMEOUT="$2"; shift 2 ;;
        --timeout=*) BOOT_TIMEOUT="${1#*=}"; shift ;;
        --help|-h) usage; exit 0 ;;
        -*) die "unknown argument: $1 (try --help)" ;;
        *) INSTANCE="$1"; shift ;;
    esac
done

validate_instance_name "$INSTANCE"
ws="$(instance_workspace "$INSTANCE")"
require_dir "$ws"
for f in "$ws/bin/platform.toml" "$ws/bin/rhetsim-cli"; do
    require_file "$f"
done

if [ "$BUILD" -eq 1 ]; then
    log "building '$INSTANCE' (RHETSIM_SRC=${RHETSIM_SRC:-<instance src>})"
    RHETSIM_NO_TMUX=1 "$ROOT/run.sh" build "$INSTANCE" || die "build failed"
fi
for f in "$ws/bin/fw_jump.bin" "$ws/bin/Image" "$ws/bin/initramfs.cpio" \
    "$ws/bin/k230.dtb" "$ws/bin/big-core-fw_payload.bin"; do
    require_file "$f"
done

bin="$ws/bin/rhetsim-cli"
platform="$ws/bin/platform.toml"
manifest="$ws/bin/em-1.toml"
evidence="$(mktemp -d "$ws/logs/em-1.XXXXXX")"

log "generating EM-1 manifest from $platform"
"$bin" "$platform" --print-expanded >"$evidence/expanded.toml" 2>"$evidence/expanded.err" \
    || die "failed to expand $platform; see $evidence/expanded.err"

# Drop the flat manifest's top-level [boot] table (its dtb path points at the
# source tree) and declare the boot authorities on the execution domains.
python3 - "$evidence/expanded.toml" "$manifest" <<'PY'
import sys

src, dst = sys.argv[1], sys.argv[2]
lines = open(src, encoding="utf-8").read().splitlines()
out = []
skipping = False
for line in lines:
    if line.strip() == "[boot]":
        skipping = True
        continue
    if skipping:
        if line.startswith("["):
            skipping = False
        else:
            continue
    out.append(line)
extra = '''
[[domains]]
id = "little"
parent = "root"
execution = { local = "deterministic" }

[domains.boot]
firmware = "fw_jump.bin"
firmware_addr = 0x8000000
kernel = "Image"
kernel_addr = 0x8200000
initrd = "initramfs.cpio"
initrd_addr = 0xa100000
dtb = "k230.dtb"
dtb_addr = 0xa000000

[[domains]]
id = "big"
parent = "root"
execution = { local = "deterministic" }

[domains.boot]
firmware = "big-core-fw_payload.bin"
firmware_addr = 0x200000

[[boundaries]]
id = "ipcm0"
kind = "channel"
declarative = true

[[boundaries.sides]]
domain = "little"

[[boundaries.sides]]
domain = "big"

[[power_grants]]
boundary = "ipcm0"
side = "a"
target = "big"
actions = ["off", "on"]
'''
with open(dst, "w", encoding="utf-8") as handle:
    handle.write("\n".join(out).rstrip("\n") + "\n" + extra)
print(dst)
PY
require_file "$manifest"
log "manifest: $manifest"

log "checking the domain contract (no boot)"
"$bin" "$manifest" --list-domains >"$evidence/domains.log" 2>&1 \
    || die "--list-domains failed; see $evidence/domains.log"
"$bin" "$manifest" --list-boundaries >"$evidence/boundaries.log" 2>&1 \
    || die "--list-boundaries failed; see $evidence/boundaries.log"
"$bin" "$manifest" --list-power >"$evidence/power.log" 2>&1 \
    || die "--list-power failed; see $evidence/power.log"

grep -q 'Domains (3) for' "$evidence/domains.log" \
    || die "EM-1 manifest does not declare three domains"
grep -q 'root  parent=-' "$evidence/domains.log" \
    || die "EM-1 root (soc) domain is missing"
grep -q 'little  parent=root  execution=local(deterministic)  units=0' "$evidence/domains.log" \
    || die "EM-1 little domain is not an empty Local execution domain"
grep -q 'big  parent=root  execution=local(deterministic)  units=0' "$evidence/domains.log" \
    || die "EM-1 big domain is not an empty Local execution domain"

grep -q 'ipcm0  kind=channel  owner=platform' "$evidence/boundaries.log" \
    || die "EM-1 IPCM channel is missing"
grep -q 'caps=sync,power_control  declarative=true' "$evidence/boundaries.log" \
    || die "EM-1 IPCM channel is not declarative sync+power_control"
grep -q 'side a  domain=little' "$evidence/boundaries.log" \
    || die "EM-1 channel little side is missing"
grep -q 'side b  domain=big' "$evidence/boundaries.log" \
    || die "EM-1 channel big side is missing"
[ "$(grep -c 'window=-' "$evidence/boundaries.log")" -eq 2 ] \
    || die "EM-1 declarative channel must not own side windows"

grep -q 'ipcm0 side a -> big  actions=off,on' "$evidence/power.log" \
    || die "EM-1 little->big power grant is missing"
grep -q 'little  always_on=false' "$evidence/power.log" \
    || die "EM-1 little domain must not be always_on"
grep -q 'big  always_on=false' "$evidence/power.log" \
    || die "EM-1 big domain must not be always_on"
log "contract preflight passed"

linux_log="$evidence/linux.log"
rt_log="$evidence/rt.log"
sim_log="$evidence/sim.log"
rm -f "$linux_log" "$rt_log" "$sim_log"
log "booting '$INSTANCE' from the domain manifest (timeout ${BOOT_TIMEOUT}s, steps ${STEPS})"
set +e
timeout "$BOOT_TIMEOUT" "$bin" "$manifest" \
    --batch --no-init-early-stop --steps "$STEPS" \
    --uart-log "$linux_log" --aux-uart-log "$rt_log" --log-file "$sim_log" \
    >"$evidence/stdout.log" 2>"$evidence/stderr.log"
rc=$?
set -e
if [ "$rc" -ne 0 ]; then
    tail -40 "$evidence/stderr.log" >&2 || true
    tail -40 "$evidence/stdout.log" >&2 || true
    tail -40 "$linux_log" >&2 2>/dev/null || true
    die "EM-1 boot failed (exit $rc; evidence: $evidence)"
fi

ok=1
expect_file() {
    if [ -f "$1" ]; then
        grep -aqF -- "$2" "$1" || { echo "missing '$2' in $1"; ok=0; }
    else
        echo "missing log file $1"
        ok=0
    fi
}
expect_file "$linux_log" 'Linux version'
expect_file "$linux_log" 'RHETSIM_INIT_OK'
expect_file "$rt_log" 'msh />'
expect_file "$sim_log" 'EM-1 adapter: little=little big=big boundary=ipcm0'
expect_file "$sim_log" 'Big core'
expect_file "$sim_log" 'boot asset plan: 3 domain(s)'
expect_file "$sim_log" 'passive child domains: 2'
expect_file "$sim_log" 'boundaries: 1 (0 root side views)'
expect_file "$sim_log" 'Boot SUCCESS'
if [ -f "$sim_log" ] && grep -aq 'Error building platform' "$sim_log"; then
    echo "platform build error"
    ok=0
fi
for marker in 'Canaan K230 big core (RT-Smart)' 'RT-SMART Hello RISC-V'; do
    if grep -aqF -- "$marker" "$rt_log" 2>/dev/null; then
        log "ok (diagnostic): $marker"
    fi
done

if [ "$ok" -ne 1 ]; then
    echo "---- tail of linux.log ----"
    tail -n 60 "$linux_log" 2>/dev/null || true
    echo "---- tail of rt.log ----"
    tail -n 60 "$rt_log" 2>/dev/null || true
    echo "---- tail of sim.log ----"
    tail -n 60 "$sim_log" 2>/dev/null || true
    die "EM-1 boot assertions failed (evidence: $evidence)"
fi

log "EM-1 boot passed (exit $rc, evidence: $evidence)"
