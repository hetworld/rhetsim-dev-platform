#!/usr/bin/env bash
# Run the RhetSim dev-platform OCI image with the repository bind-mounted.
#
# The image user is created with the build host's uid/gid by default, so the
# workspace mount is writable. Use --kvm when the command needs /dev/kvm
# (x86 KVM instances/tests).
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=scripts/lib/common.sh
source "$ROOT/scripts/lib/common.sh"
# shellcheck source=scripts/lib/container.sh
source "$ROOT/scripts/lib/container.sh"

TAG="$(container_default_tag)"
RUNTIME=""
KVM=0
USER_SPEC=""
COMMAND=()

usage() {
    cat <<EOF
usage: $0 [--tag IMAGE] [--runtime docker|podman] [--kvm] [--user UID:GID]
          [--] [COMMAND...]

Mounts this repository at /workspaces/rhetsim-dev-platform and runs COMMAND
(default: bash). --kvm passes /dev/kvm through and joins its group.
EOF
}

while [ $# -gt 0 ]; do
    case "$1" in
        --tag) TAG="$2"; shift 2 ;;
        --tag=*) TAG="${1#*=}"; shift ;;
        --runtime) RUNTIME="$2"; shift 2 ;;
        --runtime=*) RUNTIME="${1#*=}"; shift ;;
        --kvm) KVM=1; shift ;;
        --user) USER_SPEC="$2"; shift 2 ;;
        --user=*) USER_SPEC="${1#*=}"; shift ;;
        --help|-h) usage; exit 0 ;;
        --) shift; COMMAND=("$@"); break ;;
        *) die "unknown argument: $1 (try --help)" ;;
    esac
done

if [ -n "$RUNTIME" ]; then
    command -v "$RUNTIME" >/dev/null 2>&1 ||
        die "container runtime '$RUNTIME' not found"
else
    RUNTIME="$(container_runtime)" ||
        die "docker or podman not found; install one or set CONTAINER_RUNTIME"
fi

args=(run --rm)
if [ -t 0 ] && [ -t 1 ]; then
    args+=(-it)
else
    args+=(-i)
fi
args+=(
    -v "$ROOT:/workspaces/rhetsim-dev-platform"
    -w /workspaces/rhetsim-dev-platform
    -e "TERM=${TERM:-xterm-256color}"
)
if [ -n "${SSH_AUTH_SOCK:-}" ]; then
    args+=(-v "$SSH_AUTH_SOCK:/ssh-agent" -e SSH_AUTH_SOCK=/ssh-agent)
fi
if [ "$KVM" -eq 1 ]; then
    [ -e /dev/kvm ] || die "/dev/kvm not found; --kvm requires KVM on the host"
    args+=(--device /dev/kvm --group-add "$(stat -c '%g' /dev/kvm)")
fi
[ -n "$USER_SPEC" ] && args+=(--user "$USER_SPEC")
args+=("$TAG")
if [ ${#COMMAND[@]} -gt 0 ]; then
    args+=("${COMMAND[@]}")
else
    args+=(bash)
fi

exec "${args[@]}"
