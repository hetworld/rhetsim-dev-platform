#!/usr/bin/env bash
# Build the x86 KVM heterogeneous-SoC instance:
#   simulator + host bzImage + BusyBox ext4 rootfs + M5-D inner bundle +
#   scenario manifests, all materialized under workspace/instances/<name>/bin.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=scripts/lib/common.sh
source "$ROOT/scripts/lib/common.sh"
# shellcheck source=scripts/lib/x86.sh
source "$ROOT/scripts/lib/x86.sh"

INSTANCE=""
SKIP_INNER=0
while [ $# -gt 0 ]; do
    case "$1" in
        --instance) INSTANCE="$2"; shift 2 ;;
        --instance=*) INSTANCE="${1#*=}"; shift ;;
        --skip-inner) SKIP_INNER=1; shift ;;
        --help|-h)
            echo "usage: $0 [--instance NAME] [--skip-inner]"
            exit 0
            ;;
        *) die "unknown argument: $1" ;;
    esac
done

INSTANCE="${INSTANCE:-$DEFAULT_INSTANCE}"
validate_instance_name "$INSTANCE"
ws="$(instance_workspace "$INSTANCE")"
if [ ! -d "$ws" ]; then
    "$ROOT/scripts/instance-create.sh" "$INSTANCE"
fi
load_instance_env "$INSTANCE"
[ "$(instance_machine_type "$INSTANCE")" = "x86-kvm" ] ||
    die "instance '$INSTANCE' is not an x86-kvm instance"

rhetsim_src="${RHETSIM_SRC:-}"
if [ -z "$rhetsim_src" ]; then
    if [ -e "$ws/src/rhetsim/.git" ]; then
        rhetsim_src="$ws/src/rhetsim"
    else
        rhetsim_src="$REPOS_DIR/rhetsim"
    fi
fi
require_dir "$rhetsim_src"
export RHETSIM_SRC="$rhetsim_src"

sim_patches=(--patch-dir "$ENV_DIR/patches/rhetsim" --patch-dir "$ws/config/patches/rhetsim")
sim="$("$ROOT/scripts/build-simulator.sh" "${sim_patches[@]}" | tail -n1)"
kernel="$(resolve_x86_kernel)"
require_file "$kernel"

mkdir -p "$ws/bin" "$ws/bin/scenarios" "$ws/bin/inner-os" "$ws/logs"
ln -sfn "$sim" "$ws/bin/rhetsim-cli"
cp -f --remove-destination "$kernel" "$ws/bin/vmlinuz"
chmod 644 "$ws/bin/vmlinuz"

init="$ws/config/init.sh"
[ -f "$init" ] || die "instance init script missing: $init"
rootfs="$ws/bin/rootfs.img"
"$ROOT/scripts/build-x86-rootfs.sh" \
    --output "$rootfs" \
    --init "$init" \
    --with-hetero --with-vdpa >/dev/null

if [ "$SKIP_INNER" -eq 0 ]; then
    log "building the M5-D inner OS bundle"
    bundle="$("$ROOT/scripts/build-inner-os.sh" --m5d | tail -n1)"
    require_dir "$bundle"
    ln -sfn "$bundle" "$ws/bin/inner-os/m5d"
else
    warn "skipping the M5-D inner bundle; inner/vdpa/shell scenarios will fail until it is built"
fi

cp -f "$ws/config"/scenarios/*.toml "$ws/bin/scenarios/"
require_file "$ws/bin/scenarios/shell.toml"

python3 - "$ws/bin/runtime.manifest.json" "$INSTANCE" "$(uname -r)" "$kernel" <<'PY'
import json
import sys

path, instance, release, kernel = sys.argv[1:]
payload = {
    "instance": instance,
    "machine": "x86-kvm",
    "kernel_release": release,
    "kernel": kernel,
    "scenarios": ["baremetal", "virtio", "inner", "vdpa", "shell"],
}
with open(path, "w", encoding="utf-8") as f:
    json.dump(payload, f, indent=2, sort_keys=True)
    f.write("\n")
PY

log "instance '$INSTANCE' built under $ws/bin"
log "start: ./run.sh start $INSTANCE --scenario <baremetal|virtio|inner|vdpa|shell>"
