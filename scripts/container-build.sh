#!/usr/bin/env bash
# Build the RhetSim dev-platform OCI image.
#
# The image bakes the Ubuntu 22.04 build dependencies (libslirp/glib, dtc,
# cross toolchain) and a pinned Rust toolchain, so the host no longer needs
# a user-local libslirp prefix or a matching glibc. The container user ids
# default to the invoking user, which keeps bind-mounted workspace files
# writable.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=scripts/lib/common.sh
source "$ROOT/scripts/lib/common.sh"
# shellcheck source=scripts/lib/container.sh
source "$ROOT/scripts/lib/container.sh"

TAG="$(container_default_tag)"
RUNTIME=""
USER_UID="$(id -u)"
USER_GID="$(id -g)"
USERNAME="dev"
RUST_TOOLCHAIN="1.100.1"
NO_CACHE=0
DRY_RUN=0

usage() {
    cat <<EOF
usage: $0 [--tag IMAGE] [--runtime docker|podman] [--uid N] [--gid N]
          [--user-name NAME] [--rust-toolchain VERSION] [--no-cache] [--dry-run]

Builds containers/Containerfile with the caller's uid/gid by default.
EOF
}

while [ $# -gt 0 ]; do
    case "$1" in
        --tag) TAG="$2"; shift 2 ;;
        --tag=*) TAG="${1#*=}"; shift ;;
        --runtime) RUNTIME="$2"; shift 2 ;;
        --runtime=*) RUNTIME="${1#*=}"; shift ;;
        --uid) USER_UID="$2"; shift 2 ;;
        --uid=*) USER_UID="${1#*=}"; shift ;;
        --gid) USER_GID="$2"; shift 2 ;;
        --gid=*) USER_GID="${1#*=}"; shift ;;
        --user-name) USERNAME="$2"; shift 2 ;;
        --user-name=*) USERNAME="${1#*=}"; shift ;;
        --rust-toolchain) RUST_TOOLCHAIN="$2"; shift 2 ;;
        --rust-toolchain=*) RUST_TOOLCHAIN="${1#*=}"; shift ;;
        --no-cache) NO_CACHE=1; shift ;;
        --dry-run) DRY_RUN=1; shift ;;
        --help|-h) usage; exit 0 ;;
        *) die "unknown argument: $1 (try --help)" ;;
    esac
done

case "$USER_UID" in
    ''|*[!0-9]*) die "--uid must be numeric" ;;
esac
case "$USER_GID" in
    ''|*[!0-9]*) die "--gid must be numeric" ;;
esac
[ "$USER_UID" -gt 0 ] || die "build as a non-root user or pass --uid with a non-zero id"
[ "$USER_GID" -gt 0 ] || die "build as a non-root user or pass --gid with a non-zero id"

if [ -n "$RUNTIME" ]; then
    command -v "$RUNTIME" >/dev/null 2>&1 ||
        die "container runtime '$RUNTIME' not found"
else
    RUNTIME="$(container_runtime)" ||
        die "docker or podman not found; install one or set CONTAINER_RUNTIME"
fi

cmd=(
    "$RUNTIME" build
    -f "$ROOT/containers/Containerfile"
    -t "$TAG"
    --build-arg "USER_UID=$USER_UID"
    --build-arg "USER_GID=$USER_GID"
    --build-arg "USERNAME=$USERNAME"
    --build-arg "RUST_TOOLCHAIN=$RUST_TOOLCHAIN"
)
[ "$NO_CACHE" -eq 1 ] && cmd+=(--no-cache)
cmd+=("$ROOT")

log "runtime: $RUNTIME"
log "image:   $TAG (rust $RUST_TOOLCHAIN, uid $USER_UID:$USER_GID)"
if [ "$DRY_RUN" -eq 1 ]; then
    printf '%q ' "${cmd[@]}"
    printf '\n'
    exit 0
fi
"${cmd[@]}"
log "image ready: $TAG"
log "run it with: ./run.sh container --tag $TAG"
