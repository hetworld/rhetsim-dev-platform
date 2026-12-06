#!/usr/bin/env bash
# Package the SDK env release asset: env definitions, build scripts and tools.
#
# The asset carries every instance definition (env/instances), the build
# recipes (scripts/ minus tests, tools/, run.sh) and a manifest with per-
# instance config digests plus external-resource references/checksums. It is
# published to the rhet-sim-dev-platform release; --dry-run-publish only
# prints the gh command.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=scripts/lib/common.sh
source "$ROOT/scripts/lib/common.sh"
# shellcheck source=scripts/lib/release_pack.sh
source "$ROOT/scripts/lib/release_pack.sh"

VERSION=""
OUT_DIR="$DIST_DIR/releases"
FORCE=0
DRY_RUN=0
while [ $# -gt 0 ]; do
    case "$1" in
        --version) VERSION="$2"; shift 2 ;;
        --version=*) VERSION="${1#*=}"; shift ;;
        --output-dir) OUT_DIR="$2"; shift 2 ;;
        --output-dir=*) OUT_DIR="${1#*=}"; shift ;;
        --force) FORCE=1; shift ;;
        --dry-run-publish) DRY_RUN=1; shift ;;
        --help|-h)
            echo "usage: $0 [--version VER] [--output-dir DIR] [--force] [--dry-run-publish]"
            exit 0
            ;;
        *) die "unknown argument: $1" ;;
    esac
done

VERSION="${VERSION:-$(sdk_env_version)}"
[ -n "$VERSION" ] || die "no SDK version in env/sdk.toml (pass --version)"
require_cmd python3 tar gzip sha256sum od

epoch="$(release_epoch "$ROOT")"
created="$(release_timestamp "$epoch")"
commit="$(git -C "$ROOT" rev-parse HEAD)"
pkg_name="rhetsim-sdk-env-$VERSION"
pkg="$OUT_DIR/$pkg_name"
archive="$OUT_DIR/$pkg_name.tar.gz"

if [ -d "$pkg" ]; then
    [ "$FORCE" -eq 1 ] || die "package directory exists: $pkg (use --force)"
    rm -rf "$pkg"
fi
mkdir -p "$pkg"

cp -a "$ROOT/env" "$pkg/env"
cp -a "$ROOT/scripts" "$pkg/scripts"
cp -a "$ROOT/tools" "$pkg/tools"
cp -f "$ROOT/run.sh" "$pkg/run.sh"
cp -f "$ROOT/LICENSE" "$pkg/LICENSE"
cp -f "$ROOT/NOTICE" "$pkg/NOTICE"
# The default build overlays the NPU KMD into the initramfs; these platform-
# owned guest sources are build inputs, not fetched components.
if [ -d "$ROOT/software/npu" ]; then
    mkdir -p "$pkg/software"
    cp -a "$ROOT/software/npu" "$pkg/software/npu"
fi
# Reference platform manifests and DTBs are generated from the rhetsim source
# tree; ship them so an external rhetsim-cli can build instances without a
# simulator checkout (set RHETSIM_SRC to the env root).
require_dir "$REPOS_DIR/rhetsim/platforms/reference"
mkdir -p "$pkg/platforms"
cp -a "$REPOS_DIR/rhetsim/platforms/reference" "$pkg/platforms/reference"
# Build recipes only: tests and the SDK packaging/publishing scripts live in
# the software platform, not in the env asset.
rm -rf "$pkg/scripts/tests" \
    "$pkg/scripts/package-sdk.sh" "$pkg/scripts/publish-sdk.sh"

cat >"$pkg/README.md" <<EOF
# RhetSim SDK env $VERSION

Environment contract and build recipes for the RhetSim SDK software platform.

- source commit: \`$commit\`
- env version: \`$VERSION\`
- license: Apache-2.0 (Copyright 2026 OpenFunTech; HetWorld Community)
- attribution: see NOTICE
- instances: $(find "$pkg/env/instances" -mindepth 1 -maxdepth 1 -type d -printf '%f ' | sed 's/ $//')

Layout:
- env/            component pins (versions.toml), sdk contract (sdk.toml),
                  configs/, patches/ and every instance definition
- scripts/        build/create/fetch orchestration (tests excluded)
- tools/          optional toolchain/initramfs maintainer recipes
- software/npu/   platform-owned guest driver sources used by the default build
- platforms/      rhetsim reference platform manifests and DTBs
- run.sh          command entry
- LICENSE, NOTICE Apache-2.0 text and copyright/community attribution

Usage:
    ./run.sh fetch                 # clone the pinned component sources
    ./run.sh create <instance>     # materialize env/instances/<name>
    RHETSIM_SRC=$PWD RHETSIM_CLI=<rhetsim-cli> ./run.sh build <instance>

External resources (distribution images, firmware) are referenced with
SHA-256 in manifest.json; they are not bundled.
EOF

python3 "$ROOT/scripts/lib/write_release_manifest.py" \
    --kind env \
    --root "$pkg" \
    --version "$VERSION" \
    --created "$created" \
    --source-date-epoch "$epoch" \
    --commit "$commit" \
    --instances-root "$ROOT/env/instances" \
    --versions "$ROOT/env/versions.toml" >/dev/null

release_normalize_tree "$pkg" "$epoch"
rm -f "$archive" "$archive.sha256"
release_make_tar "$OUT_DIR" "$pkg_name" "$epoch" "$archive"
release_write_sha256 "$archive"
log "SDK env release ready: $archive"

if [ "$DRY_RUN" -eq 1 ]; then
    cmd=(gh release create "v$VERSION" "$archive" "$archive.sha256"
         --repo hetworld/rhetsim-dev-platform
         --target "$commit"
         --title "RhetSim SDK env $VERSION"
         --notes "SDK env $VERSION from rhet-sim-dev-platform commit $commit. Instances, build recipes and external resource references are in manifest.json.")
    log "dry run; would execute:"
    printf '  %q' "${cmd[@]}"
    printf '\n'
fi
