#!/usr/bin/env bash
# Extract the official big-core RT-Smart firmware from the CanMV-K230 SD image.
#
# The image's first data partition (10 MiB) holds a K230 container: a 528-byte
# firmware header plus a 4-byte version, followed by a legacy U-Boot multi-image
# (load/entry 0x0020_0000). Its single "rtt" component is a gzip stream whose
# header carries the vendor compression-method byte 9; restoring the standard
# value 8 lets gzip decompress it into the OpenSBI + RT-Smart firmware that the
# K230 bootloader starts on CPU1.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=scripts/lib/common.sh
source "$ROOT/scripts/lib/common.sh"

IMAGE="${RHETSIM_K230_IMAGE:-$REPOS_DIR/k230-images/CanMV-K230_sdcard_v2.0_nncase_v2.10.0.img}"

while [ $# -gt 0 ]; do
    case "$1" in
        --image) IMAGE="$2"; shift 2 ;;
        --image=*) IMAGE="${1#*=}"; shift ;;
        --help|-h)
            echo "usage: $0 [--image PATH]"
            exit 0
            ;;
        *) die "unknown argument: $1" ;;
    esac
done

require_file "$IMAGE"
IMAGE="$(readlink -f -- "$IMAGE")"
image_sha="$(sha256_of "$IMAGE")"
build_id="$(make_build_id "$image_sha" "k230-big-core-v1")"
out="$SHARED_DIR/resources/k230-big-core/$build_id"
artifact="$out/official-rt-smart.bin"
if [ -f "$artifact" ]; then
    log "official K230 big-core firmware cached: $artifact"
    printf '%s\n' "$out"
    exit 0
fi

require_cmd python3
mkdir -p "$out"
log "extracting the official K230 big-core firmware ($build_id)"

python3 -I - "$IMAGE" "$out" <<'PY'
import gzip
import struct
import sys

image_path, out = sys.argv[1], sys.argv[2]
BIG_CORE_PART_OFFSET = 10 * 1024 * 1024

with open(image_path, "rb") as f:
    f.seek(BIG_CORE_PART_OFFSET)
    head = f.read(532)
    magic, length = struct.unpack_from("<II", head, 0)
    if magic != 0x3033324B:  # "K230"
        raise SystemExit(f"unexpected firmware head magic {magic:#x}")
    # The K230 header is 528 bytes; the generator prepends a 4-byte version.
    f.seek(BIG_CORE_PART_OFFSET + 532)
    image = f.read(length)

(hdr_magic, _hcrc, _time, size, load, ep, _dcrc, _os, _arch, typ, comp) = (
    struct.unpack_from(">IIIIIIIBBBB", image, 0)
)
if hdr_magic != 0x27051956 or typ != 4:  # legacy multi-image
    raise SystemExit("big-core partition does not hold a legacy multi-image")
if load != 0x00200000 or ep != 0x00200000:
    raise SystemExit(f"unexpected big-core load/entry {load:#x}/{ep:#x}")
if comp != 1:
    raise SystemExit(f"unexpected big-core compression {comp}")

table = 64
sizes = []
while True:
    value = struct.unpack_from(">I", image, table + 4 * len(sizes))[0]
    if value == 0:
        break
    sizes.append(value)
if len(sizes) != 1:
    raise SystemExit(f"expected 1 component, found {len(sizes)}")

data = table + (len(sizes) + 1) * 4
payload = bytearray(image[data : data + sizes[0]])
# The vendor gzip uses compression method 9; restore the standard value.
payload[2] = 8
firmware = gzip.decompress(bytes(payload))
with open(f"{out}/official-rt-smart.bin", "wb") as f:
    f.write(firmware)
print(f"firmware {len(firmware)} bytes (load 0x{load:08x})")
PY

require_file "$artifact"
{
    echo "component=k230-big-core"
    echo "image=$IMAGE"
    echo "image_sha256=$image_sha"
    echo "build_id=$build_id"
    echo "firmware_sha256=$(sha256_of "$artifact")"
    echo "firmware_size=$(stat -c %s "$artifact")"
    echo "load_addr=0x00200000"
    echo "entry=0x00200000"
} >"$out/manifest.txt"

log "K230 big-core firmware ready: $artifact"
printf '%s\n' "$out"
