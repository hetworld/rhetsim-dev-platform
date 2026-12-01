#!/usr/bin/env bash
# Install tmux into workspace/shared/tools/tmux without root by extracting the
# distribution package. Used by the x86 hetero-soc instance's split console
# when the host has no system tmux.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=scripts/lib/common.sh
source "$ROOT/scripts/lib/common.sh"

require_cmd apt-get
require_cmd dpkg-deb
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
(cd "$tmp" && apt-get download tmux >/dev/null)
deb="$(find "$tmp" -maxdepth 1 -name 'tmux_*.deb' | head -n1)"
[ -n "$deb" ] || die "apt-get download tmux produced no package"
version="$(dpkg-deb -f "$deb" Version)"
dest="$SHARED_DIR/tools/tmux/$version"
mkdir -p "$dest"
dpkg-deb -x "$deb" "$dest"
bin="$dest/usr/bin/tmux"
[ -x "$bin" ] || die "tmux binary missing from $deb"
"$bin" -V >/dev/null 2>&1 || die "extracted tmux cannot run on this host: $bin"
log "tmux installed: $bin"
printf '%s\n' "$bin"
