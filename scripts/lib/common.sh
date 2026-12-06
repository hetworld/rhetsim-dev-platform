#!/usr/bin/env bash
# Shared helpers for RhetSim dev-platform scripts.
set -euo pipefail

ROOT="${ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)}"

# The simulator's Cargo.lock is format v4, which needs Rust >= 1.78. If the
# cargo on PATH is missing or too old and a suitable rustup toolchain is
# installed, prefer the rustup one. Hosts with a suitable system cargo keep
# their PATH untouched, and hosts without rustup are left alone so check-host.sh
# can report the real problem instead of silently shadowing anything.
cargo_supports_lockfile_v4() {
    local bin="${1:-cargo}" v major minor
    v="$("$bin" --version 2>/dev/null)" || return 1
    v="${v#cargo }"
    v="${v%% *}"
    IFS=. read -r major minor _ <<<"$v" || return 1
    [[ "$major" =~ ^[0-9]+$ && "$minor" =~ ^[0-9]+$ ]] || return 1
    (( major > 1 || (major == 1 && minor >= 78) ))
}

_rustup_cargo="${CARGO_HOME:-${HOME:-}/.cargo}/bin/cargo"
if [ -x "$_rustup_cargo" ]; then
    _path_cargo="$(command -v cargo 2>/dev/null || true)"
    if { [ -z "$_path_cargo" ] || ! cargo_supports_lockfile_v4 "$_path_cargo"; } &&
        cargo_supports_lockfile_v4 "$_rustup_cargo"; then
        PATH="$(dirname "$_rustup_cargo"):$PATH"
        export PATH
    fi
fi
unset _rustup_cargo _path_cargo

ENV_DIR="$ROOT/env"
REPOS_DIR="$ROOT/repos"
WORKSPACE_DIR="$ROOT/workspace"
INSTANCES_DIR="$WORKSPACE_DIR/instances"
SHARED_DIR="$WORKSPACE_DIR/shared"
LOCKS_DIR="$WORKSPACE_DIR/locks"
DIST_DIR="$WORKSPACE_DIR/dist"
DEFAULT_INSTANCE="${DEFAULT_INSTANCE:-riscv-virt}"

log()  { printf '\033[1;34m[%s]\033[0m %s\n' "${0##*/}" "$*" >&2; }
warn() { printf '\033[1;33m[%s]\033[0m %s\n' "${0##*/}" "$*" >&2; }
die()  { printf '\033[1;31m[%s]\033[0m %s\n' "${0##*/}" "$*" >&2; exit 1; }

require_cmd()  { command -v "$1" >/dev/null 2>&1 || die "missing required command: $1"; }
require_file() { [ -f "$1" ] || die "missing required file: $1"; }
require_dir()  { [ -d "$1" ] || die "missing required directory: $1"; }

validate_instance_name() {
    local name="$1"
    [[ "$name" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]] || die "invalid instance name: $name"
    case "$name" in
        shared|dist|locks) die "reserved instance name: $name" ;;
    esac
}

instance_workspace()  { printf '%s/%s' "$INSTANCES_DIR" "${1:?instance name required}"; }
instance_definition() { printf '%s/instances/%s' "$ENV_DIR" "${1:?instance name required}"; }

# Where an instance worktree for a component lives, relative to the instance dir.
instance_src_path() {
    case "$1" in
        rhetsim) printf 'src/rhetsim' ;;
        opensbi|linux|rhetsim-initramfs|busybox) printf 'src/software/%s' "$1" ;;
        musl|gcc) printf 'src/toolchain/%s' "$1" ;;
        *) printf 'src/%s' "$1" ;;
    esac
}

# Read a value from an instance's materialized config/instance.toml. Missing
# files or keys yield the default so instances created before a key existed
# keep working.
instance_config_get() {
    local inst="$1" section="$2" key="$3" default="${4:-}" file
    file="$(instance_workspace "$inst")/config/instance.toml"
    if [ ! -f "$file" ]; then
        printf '%s' "$default"
        return 0
    fi
    python3 "$ROOT/scripts/lib/instance.py" --file "$file" \
        --default "$default" "$section" "$key"
}

# SDK env version from the committed contract (env/sdk.toml [sdk] version).
sdk_env_version() {
    python3 "$ROOT/scripts/lib/instance.py" --file "$ROOT/env/sdk.toml" \
        --default "" sdk version
}

instance_machine_type() { instance_config_get "$1" machine type riscv; }
# x86 build flavor: "hetero" (RISC-V PCIe endpoint) or "plain" (host-only VM).
# The historical x86 build staged the endpoint, so hetero is the safe default
# for materialized instances created before this key existed.
instance_machine_variant() { instance_config_get "$1" machine variant hetero; }
# Split-view tmux launcher; hetero instances use it by default, plain ones opt out.
instance_machine_tmux() { instance_config_get "$1" machine tmux true; }
instance_run_scenario() { instance_config_get "$1" run scenario shell; }
instance_run_time_ns() { instance_config_get "$1" run time_ns 3600000000000; }
# Default boot mode: "platform" (built kernel/initramfs) or "distro" ([distro]).
instance_run_boot() { instance_config_get "$1" run boot platform; }
instance_run_max_reboots() { instance_config_get "$1" run max_reboots ""; }
instance_run_big_core() { instance_config_get "$1" run big_core ""; }
instance_net_backend() { instance_config_get "$1" net backend ""; }
instance_net_transport() { instance_config_get "$1" net transport mmio; }
instance_distro_get() { instance_config_get "$1" distro "$2" "${3:-}"; }
instance_distro_transport() { instance_config_get "$1" distro transport mmio; }

# Stage a qcow2 distribution image in the instance workspace so the simulator's
# COW overlay (`<path>.cow`) lives per instance instead of beside the shared
# base image. The base is symlinked; an overlay already next to the base is
# copied once (sparse) to preserve guest state such as cloud-init credentials.
# Raw images are returned unchanged: the simulator writes them in place.
instance_stage_distro_image() {
    local ws="$1" image="$2" magic base link
    [ -f "$image" ] || die "distribution image not found: $image"
    magic="$(od -An -tx1 -N4 "$image" 2>/dev/null | tr -d ' \n')"
    if [ "$magic" != "514649fb" ]; then # qcow2 magic: QFI\xfb
        printf '%s\n' "$image"
        return 0
    fi
    image="$(readlink -f "$image")"
    base="$(basename "$image")"
    mkdir -p "$ws/images"
    link="$ws/images/$base"
    if [ "$(readlink "$link" 2>/dev/null || true)" != "$image" ]; then
        ln -sfn "$image" "$link"
    fi
    if [ ! -e "$link.cow" ] && [ -f "$image.cow" ]; then
        cp --sparse=always "$image.cow" "$link.cow"
    fi
    printf '%s\n' "$link"
}
instance_platform_profile() { instance_config_get "$1" platform profile custom; }
instance_platform_manifest_name() { instance_config_get "$1" platform manifest platform.toml; }
instance_platform_dtb_name() { instance_config_get "$1" platform dtb riscv-virt.dtb; }

# Profile recorded by the last build, or empty for pre-profile instances.
instance_built_profile() {
    local file
    file="$(instance_workspace "$1")/bin/runtime.manifest.json"
    [ -f "$file" ] || return 0
    python3 -c 'import json, sys
print(json.load(open(sys.argv[1])).get("platform_profile", ""))' "$file" 2>/dev/null || true
}

# Reference SoC profile names are riscv-virt-<profile>; the custom profile
# uses the simulator's plain riscv-virt DTB.
platform_stem() {
    case "$1" in
        custom) printf 'riscv-virt' ;;
        advanced) printf 'riscv-virt-advanced' ;;
        u74|c908-full) printf '%s' "$1" ;;
        canmv-k230) printf 'k230' ;;
        *) die "unknown platform profile '$1' (expected custom, advanced, u74, c908-full or canmv-k230)" ;;
    esac
}

# Reference machine directory for a platform profile. Machines live under the
# embedded/server/hetero reference classes; the custom profile still uses the
# riscv-virt machine for its reference SoC DTB.
platform_machine_dir() {
    local src="$1" profile="$2"
    case "$profile" in
        custom) printf '%s/platforms/reference/embedded/riscv-virt' "$src" ;;
        u74) printf '%s/platforms/reference/embedded/visionfive2' "$src" ;;
        c908-full) printf '%s/platforms/reference/embedded/c908-full' "$src" ;;
        canmv-k230) printf '%s/platforms/reference/embedded/canmv-k230' "$src" ;;
        advanced) printf '%s/platforms/reference/server/riscv-virt-advanced' "$src" ;;
        *) die "unknown platform profile '$profile' (expected custom, advanced, u74, c908-full or canmv-k230)" ;;
    esac
}

platform_reference_manifest() {
    local src="$1" profile="$2"
    printf '%s/machine.toml' "$(platform_machine_dir "$src" "$profile")"
}

platform_reference_dtb() {
    local src="$1" profile="$2"
    printf '%s/soc/%s.dtb' "$(platform_machine_dir "$src" "$profile")" "$(platform_stem "$profile")"
}

new_run_id() { date -u +%Y%m%dT%H%M%SZ; }

ensure_workspace_dirs() {
    mkdir -p "$INSTANCES_DIR" "$SHARED_DIR" "$LOCKS_DIR" "$DIST_DIR"
}

# Source an instance's config/env.sh with automatic export.
load_instance_env() {
    local inst="$1" f
    f="$(instance_workspace "$inst")/config/env.sh"
    [ -f "$f" ] || return 0
    # shellcheck disable=SC1090
    set -a
    source "$f"
    set +a
}

versions_tool() { printf '%s/scripts/lib/versions.py' "$ROOT"; }

component_get() {
    local name="$1" key="$2"
    python3 "$(versions_tool)" get "$name" "$key"
}

component_ref() { component_get "$1" ref; }

sha256_of() { sha256sum "$1" | awk '{print $1}'; }

# Short, stable build id from a list of inputs.
make_build_id() {
    printf '%s\n' "$@" | sha256sum | awk '{print substr($1, 1, 16)}'
}
