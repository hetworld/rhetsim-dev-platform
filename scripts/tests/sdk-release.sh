#!/usr/bin/env bash
# SDK 0.3.0 release gate: build, package rhetsim-cli and the SDK env, verify
# both assets end to end, dry-run publication and optionally tag the producing
# commit. Never calls gh and never pushes.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
export ROOT
# shellcheck source=scripts/lib/common.sh
source "$ROOT/scripts/lib/common.sh"

INSTANCE="$DEFAULT_INSTANCE"
VERSION=""
BUILD=1
BOOT=1
TAG=0
ALLOW_EXISTING_TAG=0
STEP_TIMEOUT="${SDK_RELEASE_STEP_TIMEOUT:-3600}"
while [ $# -gt 0 ]; do
    case "$1" in
        --instance) INSTANCE="$2"; shift 2 ;;
        --instance=*) INSTANCE="${1#*=}"; shift ;;
        --version) VERSION="$2"; shift 2 ;;
        --version=*) VERSION="${1#*=}"; shift ;;
        --no-build) BUILD=0; shift ;;
        --skip-boot) BOOT=0; shift ;;
        --tag) TAG=1; shift ;;
        --allow-existing-tag) ALLOW_EXISTING_TAG=1; shift ;;
        --step-timeout) STEP_TIMEOUT="$2"; shift 2 ;;
        --step-timeout=*) STEP_TIMEOUT="${1#*=}"; shift ;;
        --help|-h)
            echo "usage: $0 [--instance NAME] [--version VER] [--no-build]"
            echo "          [--skip-boot] [--tag] [--allow-existing-tag] [--step-timeout SEC]"
            echo "  --allow-existing-tag  validate on a newer commit when v<version>"
            echo "                        already points at the original release commit"
            exit 0
            ;;
        *) die "unknown argument: $1" ;;
    esac
done

[ "$TAG" -eq 0 ] || [ "$ALLOW_EXISTING_TAG" -eq 0 ] ||
    die "--tag and --allow-existing-tag are mutually exclusive"

validate_instance_name "$INSTANCE"
VERSION="${VERSION:-$(sdk_env_version)}"
[ -n "$VERSION" ] || die "no SDK version in env/sdk.toml (pass --version)"
[ "$VERSION" = "$(sdk_env_version)" ] ||
    die "release version $VERSION does not match env/sdk.toml ($(sdk_env_version))"
require_cmd git
require_cmd python3
require_cmd tar
require_cmd gzip
require_cmd sha256sum
require_cmd od
require_cmd cmp
require_cmd timeout

ws="$(instance_workspace "$INSTANCE")"
require_dir "$ws"
report_dir="$ws/logs/sdk-release"
rm -rf "$report_dir"
mkdir -p "$report_dir"
steps_file="$report_dir/steps.tsv"
: >"$steps_file"

log_msg() { printf '[sdk-release] %s\n' "$*"; }
fail() {
    printf '::error::%s\n' "$*" >&2
    exit 1
}
run_step() {
    local name="$1"
    shift
    log_msg "$name: $*"
    local start rc seconds status
    start="$(date +%s)"
    set +e
    timeout "$STEP_TIMEOUT" "$@" >"$report_dir/$name.log" 2>&1
    rc=$?
    set -e
    seconds=$(( $(date +%s) - start ))
    status="passed"
    if [ "$rc" -ne 0 ]; then
        status="failed"
        failed=1
    fi
    printf '%s\t%s\t%s\n' "$name" "$status" "$seconds" >>"$steps_file"
    log_msg "$name: $status (${seconds}s, log $report_dir/$name.log)"
}

# --- preflight -------------------------------------------------------------
[ -z "$(git -C "$ROOT" status --porcelain)" ] ||
    fail "working tree is dirty; commit before running the release gate"
platform_commit="$(git -C "$ROOT" rev-parse HEAD)"
rhetsim_commit="$(git -C "$REPOS_DIR/rhetsim" rev-parse HEAD)"
export SOURCE_DATE_EPOCH="${SOURCE_DATE_EPOCH:-$(git -C "$ROOT" show -s --format=%ct HEAD)}"
tag_ref="refs/tags/v$VERSION"
tag_commit=""
validation_tag_commit=""
if git -C "$ROOT" rev-parse -q --verify "$tag_ref" >/dev/null; then
    [ "$(git -C "$ROOT" cat-file -t "v$VERSION")" = "tag" ] ||
        fail "tag v$VERSION is not annotated"
    tag_commit="$(git -C "$ROOT" rev-parse "v$VERSION^{}")"
    if [ "$tag_commit" = "$platform_commit" ]; then
        log_msg "reusing tag v$VERSION at $platform_commit"
    elif [ "$TAG" -eq 1 ]; then
        fail "tag v$VERSION exists at another commit"
    elif [ "$ALLOW_EXISTING_TAG" -eq 1 ]; then
        validation_tag_commit="$tag_commit"
        log_msg "validation run: tag v$VERSION is at $tag_commit, HEAD is $platform_commit"
    else
        fail "tag v$VERSION exists at another commit (pass --allow-existing-tag for a validation rerun)"
    fi
else
    tag_commit=""
fi
log_msg "version=$VERSION platform=$platform_commit rhetsim=$rhetsim_commit epoch=$SOURCE_DATE_EPOCH"

if [ -n "$validation_tag_commit" ]; then
    # Keep evidence builds away from the official release directory: a
    # validation rerun must never overwrite assets that belong to the tag.
    release_dir="$DIST_DIR/releases/validation-${platform_commit:0:12}"
    log_msg "validation output: $release_dir (official release assets untouched)"
else
    release_dir="$DIST_DIR/releases"
fi
mkdir -p "$release_dir"
arch="$(uname -m)"
cli_archive="$release_dir/rhetsim-cli-$VERSION-$arch.tar.gz"
env_archive="$release_dir/rhetsim-sdk-env-$VERSION.tar.gz"

failed=0
# --- gates -----------------------------------------------------------------
run_step verify_lock "$ROOT/run.sh" verify-lock
if [ "$BUILD" -eq 1 ]; then
    # Always build from the canonical pinned checkout. An instance worktree at
    # ws/src/rhetsim can lag behind a pin change and would otherwise leak a
    # stale simulator commit into the release assets.
    run_step build env RHETSIM_SRC="$REPOS_DIR/rhetsim" \
        "$ROOT/run.sh" build "$INSTANCE"
fi
if [ "$BOOT" -eq 1 ] && [ "$BUILD" -eq 1 ]; then
    run_step boot "$ROOT/run.sh" test boot "$INSTANCE"
fi
run_step package_cli "$ROOT/scripts/package-rhetsim-release.sh" \
    --instance "$INSTANCE" --version "$VERSION" \
    --output-dir "$release_dir" --force --dry-run-publish
run_step package_env "$ROOT/scripts/package-sdk-env.sh" \
    --version "$VERSION" --output-dir "$release_dir" --force --dry-run-publish

run_step repro_cli bash -c '
    set -euo pipefail
    out="$1"
    "$2" --instance "$3" --version "$4" --output-dir "$out" --force >/dev/null
    cmp "$5" "$out/$(basename "$5")"
' _ "$report_dir/repro-cli" "$ROOT/scripts/package-rhetsim-release.sh" \
    "$INSTANCE" "$VERSION" "$cli_archive"
run_step repro_env bash -c '
    set -euo pipefail
    out="$1"
    "$2" --version "$3" --output-dir "$out" --force >/dev/null
    cmp "$4" "$out/$(basename "$4")"
' _ "$report_dir/repro-env" "$ROOT/scripts/package-sdk-env.sh" \
    "$VERSION" "$env_archive"

extract_and_verify() {
    local kind="$1" archive="$2" dest="$3" version="$4"
    rm -rf "$dest"
    mkdir -p "$dest"
    tar -xzf "$archive" -C "$dest" --no-same-owner
    local name
    name="$(basename "$archive" .tar.gz)"
    [ -d "$dest/$name" ]
    python3 "$ROOT/scripts/lib/verify_release_manifest.py" --kind "$kind" \
        --root "$dest/$name" --archive "$archive" \
        --version "$version" --release
}
export -f extract_and_verify
run_step verify_cli bash -c 'extract_and_verify cli "$1" "$2" "$3"' \
    _ "$cli_archive" "$report_dir/extract-cli" "$VERSION"
run_step verify_env bash -c 'extract_and_verify env "$1" "$2" "$3"' \
    _ "$env_archive" "$report_dir/extract-env" "$VERSION"

cli_manifest="$report_dir/extract-cli/rhetsim-cli-$VERSION-$arch/manifest.json"
env_manifest="$report_dir/extract-env/rhetsim-sdk-env-$VERSION/manifest.json"
cli_manifest_commit="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["commit"])' "$cli_manifest" 2>/dev/null || true)"
run_step provenance python3 - "$cli_manifest" "$env_manifest" \
    "$rhetsim_commit" "$platform_commit" <<'PY'
import json
import sys

cli_path, env_path, rhetsim_expected, platform_expected = sys.argv[1:]
cli = json.load(open(cli_path))
env = json.load(open(env_path))
if cli.get("commit") != rhetsim_expected:
    sys.exit(f"cli commit {cli.get('commit')} != rhetsim pin {rhetsim_expected}")
if env.get("dev_platform_commit") != platform_expected:
    sys.exit(
        f"env commit {env.get('dev_platform_commit')} != platform HEAD {platform_expected}"
    )
print("provenance ok")
PY

if [ -n "$validation_tag_commit" ]; then
    log_msg "dry_run: skipped (v$VERSION is already tagged at $validation_tag_commit)"
else
    run_step dry_run bash -c '
        set -euo pipefail
        cli_cmd="$(tr -s " " < "$1/package_cli.log")"
        env_cmd="$(tr -s " " < "$1/package_env.log")"
        printf "%s\n" "$cli_cmd" | grep -q "gh release create v$2 "
        printf "%s\n" "$cli_cmd" | grep -q -- "--repo hetworld/rhetsim "
        printf "%s\n" "$cli_cmd" | grep -q -- "--target $3"
        printf "%s\n" "$env_cmd" | grep -q "gh release create v$2 "
        printf "%s\n" "$env_cmd" | grep -q -- "--repo hetworld/rhetsim-dev-platform "
        printf "%s\n" "$env_cmd" | grep -q -- "--target $4"
        ! printf "%s\n%s\n" "$cli_cmd" "$env_cmd" | grep -q -- "--execute"
    ' _ "$report_dir" "$VERSION" "${cli_manifest_commit:-missing}" "$platform_commit"
fi
if [ "$failed" -ne 0 ]; then
    fail "one or more SDK release steps failed; see $report_dir"
fi

# --- tag (only after every step passed) ------------------------------------
tag_commit=""
if [ "$TAG" -eq 1 ]; then
    cli_sha="$(sha256_of "$cli_archive")"
    env_sha="$(sha256_of "$env_archive")"
    cat >"$report_dir/tag-message.txt" <<EOF
RhetSim SDK v$VERSION

Release assets:
  rhetsim-cli-$VERSION-$arch.tar.gz  sha256=$cli_sha
  rhetsim-sdk-env-$VERSION.tar.gz    sha256=$env_sha
Producing dev-platform commit: $platform_commit
Components:
  rhetsim $rhetsim_commit
Verified: deterministic packages, strict manifest/checksum verification,
  extracted-archive checks, dry-run publication.
Signed-off-by: Leo Hou <leohou1402@gmail.com>
EOF
    if git -C "$ROOT" rev-parse -q --verify "$tag_ref" >/dev/null; then
        log_msg "tag v$VERSION already exists at $platform_commit"
    else
        git -C "$ROOT" tag -a "v$VERSION" -F "$report_dir/tag-message.txt"
        log_msg "created annotated tag v$VERSION -> $platform_commit"
    fi
    tag_commit="$(git -C "$ROOT" rev-parse "v$VERSION^{}")"
    [ "$(git -C "$ROOT" cat-file -t "v$VERSION")" = "tag" ] ||
        fail "v$VERSION is not an annotated tag"
    [ "$tag_commit" = "$platform_commit" ] ||
        fail "tag v$VERSION points at $tag_commit, expected $platform_commit"
fi

# --- report ----------------------------------------------------------------
python3 - "$report_dir" "$steps_file" "$VERSION" "$INSTANCE" \
    "$platform_commit" "$rhetsim_commit" "$SOURCE_DATE_EPOCH" \
    "$cli_archive" "$env_archive" "${tag_commit:-}" \
    "${validation_tag_commit:-}" <<'PY'
import hashlib
import json
import sys
from pathlib import Path

(
    report_dir, steps_file, version, instance, platform_commit, rhetsim_commit,
    epoch, cli_archive, env_archive, tag_commit, validation_tag_commit,
) = sys.argv[1:]

steps = []
for line in Path(steps_file).read_text().splitlines():
    name, status, seconds = line.split("\t")
    steps.append({"name": name, "status": status, "seconds": int(seconds)})

def sha256(path):
    digest = hashlib.sha256()
    with open(path, "rb") as handle:
        for chunk in iter(lambda: handle.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()

cli_sha = sha256(cli_archive)
env_sha = sha256(env_archive)
cli_manifest = json.loads(
    (Path(report_dir) / "extract-cli" /
     (Path(cli_archive).name[:-7]) / "manifest.json").read_text()
)
env_manifest = json.loads(
    (Path(report_dir) / "extract-env" /
     (Path(env_archive).name[:-7]) / "manifest.json").read_text()
)
payload = {
    "report": "rhetsim-sdk-release",
    "schema": 1,
    "version": version,
    "instance": instance,
    "platform_commit": platform_commit,
    "rhetsim_commit": rhetsim_commit,
    "source_date_epoch": int(epoch),
    "tag": f"v{version}" if tag_commit else None,
    "tag_commit": tag_commit or None,
    "validation_only": bool(validation_tag_commit),
    "validation_tag_commit": validation_tag_commit or None,
    "steps": steps,
    "result": "passed" if all(s["status"] == "passed" for s in steps) else "failed",
    "cli": {
        "archive": cli_archive,
        "sha256": cli_sha,
        "manifest_sha256": sha256(
            str(Path(report_dir) / "extract-cli" /
                (Path(cli_archive).name[:-7]) / "manifest.json")
        ),
        "build_id": cli_manifest.get("build_id"),
        "commit": cli_manifest.get("commit"),
    },
    "env": {
        "archive": env_archive,
        "sha256": env_sha,
        "manifest_sha256": sha256(
            str(Path(report_dir) / "extract-env" /
                (Path(env_archive).name[:-7]) / "manifest.json")
        ),
        "dev_platform_commit": env_manifest.get("dev_platform_commit"),
        "instances": sorted(env_manifest.get("instances", {})),
    },
}
canonical = json.dumps(payload, sort_keys=True, separators=(",", ":"))
digest = 0xCBF29CE484222325
for byte in canonical.encode():
    digest ^= byte
    digest = (digest * 0x100000001B3) & 0xFFFFFFFFFFFFFFFF
payload["digest"] = f"fnv1a64:{digest:016x}"
Path(report_dir, "sdk-release.json").write_text(
    json.dumps(payload, indent=2, sort_keys=True) + "\n"
)

lines = [
    "# RhetSim SDK release gate",
    "",
    f"- result: **{payload['result']}**",
    f"- version: {version}",
    f"- platform commit: `{platform_commit}`",
    f"- rhetsim commit: `{rhetsim_commit}`",
    f"- tag: `{payload['tag'] or '-'}`",
    f"- digest: `{payload['digest']}`",
]
if validation_tag_commit:
    lines.append(
        f"- validation only: `v{version}` is tagged at `{validation_tag_commit}`"
    )
lines += [
    "",
    "| Step | Status | Seconds |",
    "|---|---|---:|",
]
for step in steps:
    lines.append(f"| `{step['name']}` | {step['status']} | {step['seconds']} |")
lines += [
    "",
    "| Asset | SHA-256 |",
    "|---|---|",
    f"| `{Path(cli_archive).name}` | `{cli_sha}` |",
    f"| `{Path(env_archive).name}` | `{env_sha}` |",
    "",
]
Path(report_dir, "sdk-release.md").write_text("\n".join(lines))
print("\n".join(lines))
PY

if [ "$TAG" -eq 1 ]; then
    log_msg "tag: v$VERSION -> $platform_commit"
fi
log_msg "SDK release gate passed"
log_msg "cli: $cli_archive"
log_msg "env: $env_archive"
log_msg "evidence: $report_dir/sdk-release.md"
