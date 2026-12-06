#!/usr/bin/env bash
# Smoke-test the dev-platform OCI image.
#
# Builds the image (unless --no-build), mounts this repository and verifies
# that the container provides a complete host: check-host passes with no
# PKG_CONFIG_PATH override, the pinned Rust toolchain/components work, and
# libslirp/dtc are visible. Exits 0 with a skip notice when no container
# runtime is installed.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# shellcheck source=scripts/lib/common.sh
source "$ROOT/scripts/lib/common.sh"
# shellcheck source=scripts/lib/container.sh
source "$ROOT/scripts/lib/container.sh"

IMAGE="$(container_default_tag)"
RUNTIME=""
BUILD=1
WITH_BUILD=0
TIMEOUT="${CONTAINER_TEST_TIMEOUT:-180}"

usage() {
    cat <<EOF
usage: $0 [--image IMAGE] [--runtime docker|podman] [--no-build]
          [--with-build] [--timeout SEC]

  --with-build   also run ./run.sh build riscv-virt inside the container
                 (requires fetched repos/ and a writable workspace)
EOF
}

while [ $# -gt 0 ]; do
    case "$1" in
        --image) IMAGE="$2"; shift 2 ;;
        --image=*) IMAGE="${1#*=}"; shift ;;
        --runtime) RUNTIME="$2"; shift 2 ;;
        --runtime=*) RUNTIME="${1#*=}"; shift ;;
        --no-build) BUILD=0; shift ;;
        --with-build) WITH_BUILD=1; shift ;;
        --timeout) TIMEOUT="$2"; shift 2 ;;
        --timeout=*) TIMEOUT="${1#*=}"; shift ;;
        --help|-h) usage; exit 0 ;;
        *) die "unknown argument: $1 (try --help)" ;;
    esac
done

log_msg() { printf '[container-test] %s\n' "$*"; }

if [ -n "$RUNTIME" ]; then
    command -v "$RUNTIME" >/dev/null 2>&1 ||
        die "container runtime '$RUNTIME' not found"
else
    if ! RUNTIME="$(container_runtime)"; then
        log_msg "skip: docker/podman not found (install one to run this gate)"
        exit 0
    fi
fi

if [ "$BUILD" -eq 1 ]; then
    log_msg "building $IMAGE with $RUNTIME"
    "$ROOT/scripts/container-build.sh" --runtime "$RUNTIME" --tag "$IMAGE"
else
    "$RUNTIME" image inspect "$IMAGE" >/dev/null 2>&1 ||
        die "image '$IMAGE' not found; run without --no-build or pass --image"
fi

script=$(cat <<'EOS'
set -euo pipefail
if [ -n "${PKG_CONFIG_PATH:-}" ]; then
    echo "PKG_CONFIG_PATH must be unset inside the image" >&2
    exit 1
fi
./run.sh check-host --quiet
echo "rustc:   $(rustc --version)"
echo "cargo:   $(cargo --version)"
echo "rustfmt: $(rustfmt --version)"
echo "clippy:  $(cargo clippy --version)"
echo "slirp:   $(pkg-config --modversion slirp)"
echo "dtc:     $(dtc --version)"
echo "tmux:    $(tmux -V)"
# sed consumes the whole stream; `head -n1` would SIGPIPE ldd under pipefail.
ldd --version 2>&1 | sed -n '1p'
EOS
)
if [ "$WITH_BUILD" -eq 1 ]; then
    script+=$'\n./run.sh build riscv-virt'
fi
script+=$'\necho "[container-test] PASS"'

args=(run --rm -i
    -v "$ROOT:/workspaces/rhetsim-dev-platform"
    -w /workspaces/rhetsim-dev-platform)
mkdir -p "$ROOT/workspace/logs"
log="$ROOT/workspace/logs/container-test.log"
log_msg "running smoke checks in $IMAGE (log: ${log#$ROOT/})"
set -o pipefail
timeout --kill-after=10 "$TIMEOUT" "$RUNTIME" "${args[@]}" "$IMAGE" \
    bash -lc "$script" | tee "$log"
log_msg "PASS"
