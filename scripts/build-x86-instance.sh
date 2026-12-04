#!/usr/bin/env bash
# Build an x86 KVM instance:
#   simulator + host bzImage + BusyBox ext4 rootfs + scenario manifests.
# The heterogeneous-SoC variant ([machine] variant = "hetero") additionally
# stages the hetero/vDPA guest tooling and builds the M5-D inner OS bundle.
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
            echo "  --skip-inner  hetero variant only: skip the M5-D inner OS bundle"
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
variant="$(instance_machine_variant "$INSTANCE")"
case "$variant" in
    plain|hetero) ;;
    *) die "invalid [machine] variant '$variant' (expected plain or hetero)" ;;
esac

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

mkdir -p "$ws/bin" "$ws/bin/scenarios" "$ws/logs"
[ "$variant" != "hetero" ] || mkdir -p "$ws/bin/inner-os"
ln -sfn "$sim" "$ws/bin/rhetsim-cli"
cp -f --remove-destination "$kernel" "$ws/bin/vmlinuz"
chmod 644 "$ws/bin/vmlinuz"
# The sriov scenario uses the host kernel so the host-built hetero module
# (with sriov_configure) matches the running kernel; virtio/ext4/IOV are
# built-in on the validated hosts.
host_kernel="${RHETSIM_HOST_KERNEL:-/boot/vmlinuz-$(uname -r)}"
if [ -r "$host_kernel" ]; then
    cp -f --remove-destination "$host_kernel" "$ws/bin/vmlinuz-host"
    chmod 644 "$ws/bin/vmlinuz-host"
else
    warn "host kernel '$host_kernel' is not readable; the sriov scenario needs RHETSIM_HOST_KERNEL"
fi

init="$ws/config/init.sh"
[ -f "$init" ] || die "instance init script missing: $init"
rootfs="$ws/bin/rootfs.img"
rootfs_args=(--output "$rootfs" --init "$init")
if [ "$variant" = "hetero" ]; then
    rootfs_args+=(--with-hetero --with-vdpa)
fi
"$ROOT/scripts/build-x86-rootfs.sh" "${rootfs_args[@]}" >/dev/null

if [ "$variant" = "hetero" ] && [ "$SKIP_INNER" -eq 0 ]; then
    log "building the M5-D inner OS bundle"
    bundle="$("$ROOT/scripts/build-inner-os.sh" --m5d | tail -n1)"
    require_dir "$bundle"
    ln -sfn "$bundle" "$ws/bin/inner-os/m5d"
elif [ "$variant" = "hetero" ]; then
    warn "skipping the M5-D inner bundle; inner/vdpa/shell scenarios will fail until it is built"
fi

scenario_files=("$ws/config"/scenarios/*.toml)
[ -f "${scenario_files[0]}" ] || die "no scenario manifests in $ws/config/scenarios"
scenarios=()
for f in "${scenario_files[@]}"; do
    scenarios+=("$(basename "$f" .toml)")
done
rm -f "$ws/bin/scenarios"/*.toml
cp -f "${scenario_files[@]}" "$ws/bin/scenarios/"
require_file "$ws/bin/scenarios/shell.toml"

python3 - "$ws/bin/runtime.manifest.json" "$INSTANCE" "$(uname -r)" "$kernel" "$variant" "${scenarios[@]}" <<'PY'
import json
import sys

path, instance, release, kernel, variant, *scenarios = sys.argv[1:]
payload = {
    "instance": instance,
    "machine": "x86-kvm",
    "variant": variant,
    "kernel_release": release,
    "kernel": kernel,
    "scenarios": scenarios,
}
with open(path, "w", encoding="utf-8") as f:
    json.dump(payload, f, indent=2, sort_keys=True)
    f.write("\n")
PY

scenario_list="$(IFS='|'; echo "${scenarios[*]}")"
log "instance '$INSTANCE' built under $ws/bin"
log "start: ./run.sh start $INSTANCE --platform --scenario <$scenario_list>"
