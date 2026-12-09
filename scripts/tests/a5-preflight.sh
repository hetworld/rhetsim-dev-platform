#!/usr/bin/env bash
# A5 reference-topology preflight.
#
# Validates the DC-2/EM-2 reference manifests and their negative cases with
# the built rhetsim-cli listings. It does not boot a full machine: the point
# is the manifest schema, capability routing, power/sequence metadata and
# composite expansion.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# shellcheck source=scripts/lib/common.sh
source "$ROOT/scripts/lib/common.sh"

INSTANCE="${A5_INSTANCE:-riscv-virt}"
NO_BUILD=0
while [ $# -gt 0 ]; do
    case "$1" in
        --instance) INSTANCE="$2"; shift 2 ;;
        --instance=*) INSTANCE="${1#*=}"; shift ;;
        --no-build) NO_BUILD=1; shift ;;
        --help|-h)
            echo "usage: $0 [--instance NAME] [--no-build]"
            exit 0
            ;;
        *) die "unknown argument: $1" ;;
    esac
done

validate_instance_name "$INSTANCE"
ws="$(instance_workspace "$INSTANCE")"
src="${RHETSIM_SRC:-$ROOT/workspace/instances/riscv-virt/src/rhetsim}"
require_dir "$src"
require_file "$src/Cargo.toml"

cli="${RHETSIM_CLI:-$ws/bin/rhetsim-cli}"
if [ ! -x "$cli" ]; then
    if [ "$NO_BUILD" -eq 1 ]; then
        cli="$src/target/debug/rhetsim-cli"
    else
        log "building rhetsim-cli in $src"
        cargo build --manifest-path "$src/Cargo.toml" -p rhetsim-cli
        cli="$src/target/debug/rhetsim-cli"
    fi
fi
require_file "$cli"

dc2="$src/platforms/reference/server/dc2-ap-scp/manifest.toml"
em2="$src/platforms/reference/embedded/em2-mcu-soc/manifest.toml"
require_file "$dc2"
require_file "$em2"

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
failed=0

run_ok() {
    local name="$1"
    shift
    if ! "$@" > "$tmp/$name.log" 2>&1; then
        printf 'FAIL %s: command failed\n' "$name" >&2
        sed -n '1,20p' "$tmp/$name.log" >&2
        failed=1
    fi
}

assert_contains() {
    local name="$1" needle="$2"
    if ! grep -qF -- "$needle" "$tmp/$name.log"; then
        printf 'FAIL %s: missing %s\n' "$name" "$needle" >&2
        failed=1
    fi
}

expect_error() {
    local name="$1" manifest="$2" needle="$3"
    local log="$tmp/$name.log"
    set +e
    "$cli" "$manifest" --print-expanded > "$log" 2>&1
    local rc=$?
    set -e
    if [ "$rc" -eq 0 ]; then
        printf 'FAIL %s: expected a validation error\n' "$name" >&2
        failed=1
        return
    fi
    if ! grep -qF -- "$needle" "$log"; then
        printf 'FAIL %s: missing %s\n' "$name" "$needle" >&2
        sed -n '1,10p' "$log" >&2
        failed=1
    fi
}

# --- DC-2: Arm AP + RISC-V SCP -------------------------------------------
run_ok dc2_expanded "$cli" "$dc2" --print-expanded
for needle in \
    'id = "scp"' \
    'id = "accel0"' \
    'id = "accel0.pf"' \
    'id = "accel0.mbox"' \
    'id = "scp.dma0"' \
    'kind = "translation_domain"' \
    'kind = "irq_domain"' \
    'step = "wait_ready"' \
    'domain = "scp"'; do
    assert_contains dc2_expanded "$needle"
done

run_ok dc2_domains "$cli" "$dc2" --list-domains
assert_contains dc2_domains "Domains (3)"
assert_contains dc2_domains "accel0  parent=root  execution=passive"

run_ok dc2_boundaries "$cli" "$dc2" --list-boundaries
assert_contains dc2_boundaries "accel0.pf  kind=pcie_function  owner=composite"
assert_contains dc2_boundaries "accel0.mbox  kind=channel  owner=composite"
assert_contains dc2_boundaries "smmu0  kind=translation_domain"
assert_contains dc2_boundaries "its0  kind=irq_domain"
assert_contains dc2_boundaries "details=flr"
assert_contains dc2_boundaries "caps=sync,dma_port,translation"
assert_contains dc2_boundaries "caps=sync,irq_remap"

run_ok dc2_power "$cli" "$dc2" --list-power
assert_contains dc2_power "root  always_on=false  scope=0  initial=off"
assert_contains dc2_power "scp  always_on=true  scope=1  initial=on"
assert_contains dc2_power "mhu0 side b -> root  actions=on"
assert_contains dc2_power "Boot sequence (3 step(s))"
assert_contains dc2_power "wait_ready scp boundary=mhu0 side=b"

run_ok dc2_plan "$cli" "$dc2" --print-boot-plan
assert_contains dc2_plan "scp  role=active"
assert_contains dc2_plan "Boot sequence (3 step(s))"

# --- EM-2: SoC + MCU ------------------------------------------------------
run_ok em2_expanded "$cli" "$em2" --print-expanded
for needle in \
    'id = "mcu"' \
    'id = "noc0"' \
    'id = "mpu0"' \
    'id = "mcu.dma0"' \
    'kind = "fabric_port"' \
    'step = "power_on"' \
    'domain = "mcu"'; do
    assert_contains em2_expanded "$needle"
done

run_ok em2_domains "$cli" "$em2" --list-domains
assert_contains em2_domains "Domains (2)"

run_ok em2_boundaries "$cli" "$em2" --list-boundaries
assert_contains em2_boundaries "noc0  kind=fabric_port"
assert_contains em2_boundaries "caps=sync,fabric_window,qos"
assert_contains em2_boundaries "mpu0  kind=translation_domain"
assert_contains em2_boundaries "dma_ports=1"

run_ok em2_power "$cli" "$em2" --list-power
assert_contains em2_power "mcu  always_on=false  scope=1  initial=off"
assert_contains em2_power "mbox0 side a -> mcu  actions=on,off"
assert_contains em2_power "Boot sequence (2 step(s))"
assert_contains em2_power "power_on mcu"

run_ok em2_plan "$cli" "$em2" --print-boot-plan
assert_contains em2_plan "mcu  role=active"

# --- Negative manifests ---------------------------------------------------
cat > "$tmp/base-domains.toml" <<'EOF'
schema_version = 2
name = "a5-negative"

[[domains]]
id = "root"

[[domains.buses]]
kind = "mem"
id = "root-sys"
initiators = []
targets = []

[[domains]]
id = "dev"
parent = "root"
execution = { local = "deterministic" }

[[domains.buses]]
kind = "mem"
id = "dev-sys"
initiators = []
targets = []
EOF

cp "$tmp/base-domains.toml" "$tmp/block-kind.toml"
cat >> "$tmp/block-kind.toml" <<'EOF'

[[boundaries]]
id = "bad0"
kind = "channel"
owner = "platform"

[[boundaries.sides]]
domain = "root"
view = "v0"
window_base = 0x40000000
window_size = 0x1000

[[boundaries.sides]]
domain = "dev"
view = "v1"
window_base = 0x40000000
window_size = 0x1000

[boundaries.translation]
ats = false
pri = false
EOF
expect_error block_kind "$tmp/block-kind.toml" "not valid for kind 'channel'"

cp "$tmp/base-domains.toml" "$tmp/declarative-wait.toml"
cat >> "$tmp/declarative-wait.toml" <<'EOF'

[domains.boot]
sequence = [
  { step = "wait_ready", domain = "dev", boundary = "mbox0", side = "b", register = 0, value = 1, timeout_steps = 10 },
]

[[boundaries]]
id = "mbox0"
kind = "channel"
owner = "platform"
declarative = true

[[boundaries.sides]]
domain = "root"
window_base = 0
window_size = 0

[[boundaries.sides]]
domain = "dev"
window_base = 0
window_size = 0
EOF
expect_error declarative_wait "$tmp/declarative-wait.toml" "cannot poll declarative channel"

cp "$tmp/base-domains.toml" "$tmp/owner-unit.toml"
cat >> "$tmp/owner-unit.toml" <<'EOF'

[[boundaries]]
id = "bad0"
kind = "channel"
owner = "composite"
owner_unit = "missing"

[[boundaries.sides]]
domain = "root"
view = "v0"
window_base = 0x40000000
window_size = 0x1000

[[boundaries.sides]]
domain = "dev"
view = "v1"
window_base = 0x40000000
window_size = 0x1000
EOF
expect_error owner_unit "$tmp/owner-unit.toml" "owner_unit 'missing' is not a unit"

cp "$tmp/base-domains.toml" "$tmp/always-on-off.toml"
python3 - "$tmp/always-on-off.toml" <<'PY'
import pathlib, sys
p = pathlib.Path(sys.argv[1])
s = p.read_text().replace(
    'id = "dev"\nparent = "root"',
    'id = "dev"\nparent = "root"\nalways_on = true\ninitial_power = "off"',
)
p.write_text(s)
PY
expect_error always_on_off "$tmp/always-on-off.toml" "always_on cannot start in state off"

cp "$tmp/base-domains.toml" "$tmp/missing-release.toml"
python3 - "$tmp/missing-release.toml" <<'PY'
import pathlib, sys
p = pathlib.Path(sys.argv[1])
s = p.read_text().replace(
    'id = "root"\n',
    'id = "root"\ninitial_power = "off"\n',
    1,
)
s = s.replace(
    '\n[[domains]]\nid = "dev"',
    '\n[domains.boot]\nsequence = [\n  { step = "power_on", domain = "dev" },\n]\n\n[[domains]]\nid = "dev"',
    1,
)
p.write_text(s)
PY
expect_error missing_release "$tmp/missing-release.toml" "never releases it"

cp "$tmp/base-domains.toml" "$tmp/grant-cycle.toml"
cat >> "$tmp/grant-cycle.toml" <<'EOF'

[[boundaries]]
id = "mbox0"
kind = "channel"
owner = "platform"

[[boundaries.sides]]
domain = "root"
view = "mbox0"
window_base = 0x40000000
window_size = 0x1000

[[boundaries.sides]]
domain = "dev"
view = "mbox0"
window_base = 0x40000000
window_size = 0x1000

[[power_grants]]
boundary = "mbox0"
side = "a"
target = "dev"
actions = ["on"]

[[power_grants]]
boundary = "mbox0"
side = "b"
target = "root"
actions = ["on"]
EOF
expect_error grant_cycle "$tmp/grant-cycle.toml" "control graph contains a cycle"

if [ "$failed" -ne 0 ]; then
    die "A5 preflight failed; see $tmp"
fi
log "A5 preflight passed (DC-2, EM-2 and 6 negative manifests)"
