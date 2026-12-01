#!/usr/bin/env bash
# Check the host dependencies needed to build and run the platform.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=scripts/lib/common.sh
source "$ROOT/scripts/lib/common.sh"

QUIET=0
case "${1:-}" in
    --quiet|-q) QUIET=1 ;;
    --help|-h)
        echo "usage: $0 [--quiet]"
        exit 0
        ;;
esac

required=(git make gcc bison flex bc python3 cargo rustc flock cpio file sha256sum tar curl
          pkg-config riscv64-linux-gnu-gcc riscv64-linux-gnu-ar riscv64-linux-gnu-objcopy
          riscv64-linux-gnu-nm)
optional=(tmux jq zstd xz bzip2 gcc-12)

missing=0
[ "$QUIET" -eq 1 ] || echo "Required:"
for cmd in "${required[@]}"; do
    if ! command -v "$cmd" >/dev/null 2>&1; then
        printf '  MISS  %s\n' "$cmd"
        missing=$((missing + 1))
        continue
    fi
    if [ "$cmd" = cargo ] && ! cargo_supports_lockfile_v4 "$(command -v cargo)"; then
        printf '  OLD   %-28s %s (need >= 1.78 for Cargo.lock v4)\n' \
            "$cmd" "$("$cmd" --version 2>/dev/null | head -n1 || true)"
        missing=$((missing + 1))
        continue
    fi
    [ "$QUIET" -eq 1 ] || printf '  ok    %-28s %s\n' "$cmd" "$("$cmd" --version 2>/dev/null | head -n1 || true)"
done

[ "$QUIET" -eq 1 ] || echo "Optional:"
for cmd in "${optional[@]}"; do
    if command -v "$cmd" >/dev/null 2>&1; then
        [ "$QUIET" -eq 1 ] || printf '  ok    %-28s %s\n' "$cmd" "$("$cmd" --version 2>/dev/null | head -n1 || true)"
    else
        [ "$QUIET" -eq 1 ] || printf '  skip  %s\n' "$cmd"
    fi
done

if command -v pkg-config >/dev/null 2>&1 && ! pkg-config --exists slirp; then
    printf '  MISS  %-28s %s\n' "libslirp (pkg-config)" \
        "install libslirp-dev and libglib2.0-dev"
    missing=$((missing + 1))
fi

if [ "$missing" -ne 0 ]; then
    die "$missing required command(s) missing or unusable"
fi
[ "$QUIET" -eq 1 ] || echo "Host looks good."
