#!/usr/bin/env bash
# Helpers for the x86 KVM backend (host kernel resolution).

# Resolve a bootable host bzImage for the running release. Prefer an explicit
# override, then the smoke cache, then /boot, then cache the installed
# linux-image package with apt-get download.
resolve_x86_kernel() {
    local release cache deb candidate
    release="$(uname -r)"
    if [ -n "${RHETSIM_X86_KERNEL:-}" ]; then
        require_file "$RHETSIM_X86_KERNEL"
        printf '%s\n' "$RHETSIM_X86_KERNEL"
        return 0
    fi
    cache="$SHARED_DIR/resources/x86/kernel/$release/vmlinuz-$release"
    if [ -r "$cache" ]; then
        printf '%s\n' "$cache"
        return 0
    fi
    if [ -r "/boot/vmlinuz-$release" ]; then
        printf '%s\n' "/boot/vmlinuz-$release"
        return 0
    fi
    deb=""
    for candidate in "$(dirname "$cache")"/linux-image-"$release"_*.deb \
        "$SHARED_DIR"/resources/x86/kernel/linux-image-"$release"_*.deb \
        /var/cache/apt/archives/linux-image-"$release"_*.deb \
        /tmp/linux-image-"$release"_*.deb; do
        if [ -f "$candidate" ]; then
            deb="$candidate"
            break
        fi
    done
    if [ -z "$deb" ]; then
        command -v apt-get >/dev/null 2>&1 ||
            die "no readable kernel and apt-get is unavailable; pass RHETSIM_X86_KERNEL=<bzImage>"
        log "downloading linux-image-$release (cached for later runs)" >&2
        mkdir -p "$(dirname "$cache")"
        if ! (cd "$(dirname "$cache")" && apt-get download "linux-image-$release" >/dev/null); then
            die "failed to download linux-image-$release; pass RHETSIM_X86_KERNEL"
        fi
        deb="$(find "$(dirname "$cache")" -maxdepth 1 -name "linux-image-$release*.deb" | head -n1)"
    fi
    [ -n "$deb" ] || die "no linux-image-$release package found; pass RHETSIM_X86_KERNEL"
    require_cmd dpkg-deb
    mkdir -p "$(dirname "$cache")"
    dpkg-deb --fsys-tarfile "$deb" |
        tar -xO --wildcards './boot/vmlinuz-*' > "$cache"
    chmod 644 "$cache"
    [ -s "$cache" ] || die "failed to extract vmlinuz-$release from $deb"
    printf '%s\n' "$cache"
}
