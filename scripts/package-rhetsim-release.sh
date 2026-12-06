#!/usr/bin/env bash
# Package the rhetsim-cli release asset (binary + manifest + checksums).
#
# The asset is published to github.com/hetworld/rhetsim; --dry-run-publish
# only prints the gh command. Deterministic packaging uses SOURCE_DATE_EPOCH
# (default: the rhetsim-dev-platform HEAD commit timestamp).
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=scripts/lib/common.sh
source "$ROOT/scripts/lib/common.sh"
# shellcheck source=scripts/lib/release_pack.sh
source "$ROOT/scripts/lib/release_pack.sh"

INSTANCE="${DEFAULT_INSTANCE}"
VERSION=""
CLI=""
OUT_DIR="$DIST_DIR/releases"
FORCE=0
DRY_RUN=0
while [ $# -gt 0 ]; do
    case "$1" in
        --instance) INSTANCE="$2"; shift 2 ;;
        --instance=*) INSTANCE="${1#*=}"; shift ;;
        --version) VERSION="$2"; shift 2 ;;
        --version=*) VERSION="${1#*=}"; shift ;;
        --cli) CLI="$2"; shift 2 ;;
        --cli=*) CLI="${1#*=}"; shift ;;
        --output-dir) OUT_DIR="$2"; shift 2 ;;
        --output-dir=*) OUT_DIR="${1#*=}"; shift ;;
        --force) FORCE=1; shift ;;
        --dry-run-publish) DRY_RUN=1; shift ;;
        --help|-h)
            echo "usage: $0 [--instance NAME] [--version VER] [--cli PATH]"
            echo "          [--output-dir DIR] [--force] [--dry-run-publish]"
            exit 0
            ;;
        *) die "unknown argument: $1" ;;
    esac
done

validate_instance_name "$INSTANCE"
VERSION="${VERSION:-$(sdk_env_version)}"
[ -n "$VERSION" ] || die "no SDK version in env/sdk.toml (pass --version)"
ws="$(instance_workspace "$INSTANCE")"
CLI="${CLI:-$ws/bin/rhetsim-cli}"
require_file "$CLI"
require_cmd python3 tar gzip sha256sum od

epoch="$(release_epoch "$ROOT")"
created="$(release_timestamp "$epoch")"
cli_real="$(readlink -f "$CLI")"
sim_dir="$(dirname "$cli_real")"
commit=""
build_id=""
if [ -f "$sim_dir/manifest.txt" ]; then
    commit="$(sed -n 's/^commit=//p' "$sim_dir/manifest.txt" | head -n1)"
    build_id="$(sed -n 's/^build_id=//p' "$sim_dir/manifest.txt" | head -n1)"
fi
[ -n "$commit" ] || commit="$(git -C "$REPOS_DIR/rhetsim" rev-parse HEAD)"
[ -n "$build_id" ] || build_id="$(basename "$sim_dir")"
arch="$(uname -m)"
pkg_name="rhetsim-cli-$VERSION-$arch"
pkg="$OUT_DIR/$pkg_name"
archive="$OUT_DIR/$pkg_name.tar.gz"

if [ -d "$pkg" ]; then
    [ "$FORCE" -eq 1 ] || die "package directory exists: $pkg (use --force)"
    rm -rf "$pkg"
fi
mkdir -p "$pkg"

cp -f "$cli_real" "$pkg/rhetsim-cli"
cp -f "$REPOS_DIR/rhetsim/LICENSE" "$pkg/LICENSE"
cp -f "$REPOS_DIR/rhetsim/NOTICE" "$pkg/NOTICE"
cat >"$pkg/README.md" <<EOF
# RhetSim CLI $VERSION

RhetSim platform simulator binary.

- source commit: \`$commit\`
- build id: \`$build_id\`
- host: $arch (glibc; see manifest.json for runtime dependencies)
- license: Apache-2.0 (Copyright 2026 OpenFunTech; HetWorld Community)
- attribution: see NOTICE

Run a platform manifest with the matching firmware, kernel, initrd and DTB:

    ./rhetsim-cli <platform.toml> --firmware fw_jump.bin --kernel Image \\
        --initrd initramfs.cpio --dtb platform.dtb --batch
EOF

python3 "$ROOT/scripts/lib/write_release_manifest.py" \
    --kind cli \
    --root "$pkg" \
    --version "$VERSION" \
    --created "$created" \
    --source-date-epoch "$epoch" \
    --commit "$commit" \
    --build-id "$build_id" >/dev/null

release_normalize_tree "$pkg" "$epoch"
rm -f "$archive" "$archive.sha256"
release_make_tar "$OUT_DIR" "$pkg_name" "$epoch" "$archive"
release_write_sha256 "$archive"
log "rhetsim-cli release ready: $archive"

if [ "$DRY_RUN" -eq 1 ]; then
    cmd=(gh release create "v$VERSION" "$archive" "$archive.sha256"
         --repo hetworld/rhetsim
         --target "$commit"
         --title "RhetSim CLI $VERSION"
         --notes "RhetSim CLI $VERSION from commit $commit. See manifest.json for checksums and host requirements.")
    log "dry run; would execute:"
    printf '  %q' "${cmd[@]}"
    printf '\n'
fi
