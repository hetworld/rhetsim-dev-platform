#!/usr/bin/env bash
# Container runtime helpers shared by the OCI build/run/smoke scripts.

# Print a usable docker/podman command, honoring CONTAINER_RUNTIME.
container_runtime() {
    local candidate
    if [ -n "${CONTAINER_RUNTIME:-}" ]; then
        candidate="$CONTAINER_RUNTIME"
        command -v "$candidate" >/dev/null 2>&1 || return 1
        printf '%s\n' "$candidate"
        return 0
    fi
    for candidate in docker podman; do
        if command -v "$candidate" >/dev/null 2>&1; then
            printf '%s\n' "$candidate"
            return 0
        fi
    done
    return 1
}

container_default_tag() {
    printf '%s\n' "${RHETSIM_CONTAINER_IMAGE:-rhetsim-dev-platform:local}"
}
