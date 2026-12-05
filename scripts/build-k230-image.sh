#!/usr/bin/env bash
# Prepare the official CanMV-K230 SD image for a simulator boot.
#
# The image's "linux" partition starts at 30 MiB and holds a K230 firmware
# header (528 bytes + 4-byte version) followed by a legacy U-Boot multi-image:
# the kernel payload (gzip with a vendor compression-method byte), a 2-byte
# placeholder ramdisk and the board DTB. The script extracts them, builds a
# little-core OpenSBI payload around the official kernel, and rewrites the
# DTB bootargs (the official image leaves them empty; U-Boot injects them).
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=scripts/lib/common.sh
source "$ROOT/scripts/lib/common.sh"

IMAGE="${RHETSIM_K230_IMAGE:-$REPOS_DIR/k230-images/CanMV-K230_sdcard_v2.0_nncase_v2.10.0.img}"
DTC=""

while [ $# -gt 0 ]; do
    case "$1" in
        --image) IMAGE="$2"; shift 2 ;;
        --image=*) IMAGE="${1#*=}"; shift ;;
        --dtc) DTC="$2"; shift 2 ;;
        --dtc=*) DTC="${1#*=}"; shift ;;
        --help|-h)
            echo "usage: $0 [--image PATH] [--dtc PATH]"
            exit 0
            ;;
        *) die "unknown argument: $1" ;;
    esac
done

require_file "$IMAGE"
IMAGE="$(readlink -f -- "$IMAGE")"
image_sha="$(sha256_of "$IMAGE")"
build_id="$(make_build_id "$image_sha" "k230-official-v2")"
out="$SHARED_DIR/resources/k230-image/$build_id"
artifact="$out/official.dtb"
cached=0
if [ -f "$artifact" ] && [ -f "$out/official-Image" ] && [ -f "$out/fw_payload.bin" ]; then
    cached=1
fi

if [ -z "$DTC" ]; then
    DTC="$(find "$SHARED_DIR/build/linux" -path '*/build/scripts/dtc/dtc' -type f 2>/dev/null | head -n1 || true)"
fi
[ "$cached" -eq 1 ] || require_file "$DTC"
require_cmd python3

log "official K230 image: $IMAGE ($build_id)"
mkdir -p "$out"

if [ "$cached" -eq 0 ]; then
    python3 -I - "$IMAGE" "$out" <<'PY'
import gzip
import struct
import sys

image_path, out = sys.argv[1], sys.argv[2]
LINUX_PART_OFFSET = 30 * 1024 * 1024

with open(image_path, "rb") as f:
    f.seek(LINUX_PART_OFFSET)
    head = f.read(532)
    magic, length = struct.unpack_from("<II", head, 0)
    if magic != 0x3033324B:  # "K230"
        raise SystemExit(f"unexpected firmware head magic {magic:#x}")
    # The K230 header is 528 bytes; the generator prepends a 4-byte version.
    f.seek(LINUX_PART_OFFSET + 532)
    image = f.read(length)

(hdr_magic, _hcrc, _time, size, load, ep, _dcrc, _os, _arch, typ, comp) = (
    struct.unpack_from(">IIIIIIIBBBB", image, 0)
)
if hdr_magic != 0x27051956 or typ != 4:  # legacy multi-image
    raise SystemExit("linux partition does not hold a legacy multi-image")
if load != 0x08000000 or ep != 0x08000000:
    raise SystemExit(f"unexpected kernel load/entry {load:#x}/{ep:#x}")

table = 64
sizes = []
while True:
    value = struct.unpack_from(">I", image, table + 4 * len(sizes))[0]
    if value == 0:
        break
    sizes.append(value)
if len(sizes) != 3:
    raise SystemExit(f"expected 3 components, found {len(sizes)}")

data = table + (len(sizes) + 1) * 4
components = []
offset = 0
for size in sizes:
    components.append(image[data + offset : data + offset + size])
    offset += (size + 3) & ~3

payload_gz, _rd, dtb = components
# The vendor gzip uses compression method 9; restore the standard value.
payload_gz = bytearray(payload_gz)
payload_gz[2] = 8
payload = gzip.decompress(bytes(payload_gz))
with open(f"{out}/official-Image", "wb") as f:
    f.write(payload[0x200000:])
with open(f"{out}/official.dtb", "wb") as f:
    f.write(dtb)
print(f"kernel {len(payload) - 0x200000} bytes, dtb {len(dtb)} bytes")
PY
fi

if [ "$cached" -eq 0 ] || [ ! -f "$out/official-patched.dtb" ]; then
    "$DTC" -I dtb -O dts -o "$out/official.dts" "$out/official.dtb" 2>/dev/null
    python3 -I - "$out/official.dts" "$out/official-patched.dts" <<'PY'
import sys

src, dst = sys.argv[1], sys.argv[2]
text = open(src, encoding="utf-8").read()
bootargs = (
    "root=/dev/mmcblk0p3 rw rootfstype=ext4 rootdelay=4 console=ttyS0,115200 "
    "crashkernel=256M-:128M earlycon=sbi "
    # The hwrng core only starts its fill thread when a quality is set, and
    # the K230 TRNG driver leaves it at 0; declare it so the CRNG initializes
    # before userspace waits for entropy (ssh-keygen in the Buildroot rcS).
    "rng_core.default_quality=1024"
)
start = text.find("chosen {")
end = text.find("};", start)
if start < 0 or end < 0:
    raise SystemExit("no /chosen node in the official DTB")
block = text[start:end]
lines = []
for line in block.splitlines():
    stripped = line.strip()
    if stripped.startswith("linux,initrd-start") or stripped.startswith("linux,initrd-end"):
        continue
    if stripped.startswith("bootargs"):
        line = f'\t\tbootargs = "{bootargs}";'
    lines.append(line)
text = text[:start] + "\n".join(lines) + text[end:]
open(dst, "w", encoding="utf-8").write(text)
PY
    "$DTC" -I dts -O dtb -o "$out/official-patched.dtb" "$out/official-patched.dts" 2>/dev/null
fi

if [ "$cached" -eq 0 ] || [ ! -f "$out/fw_payload.link" ]; then
    fw="$("$ROOT/scripts/build-k230-firmware.sh" --kernel "$out/official-Image" | tail -n1)"
    ln -sfn "$fw" "$out/fw_payload.bin"
    echo "$fw" > "$out/fw_payload.link"
fi
require_file "$out/fw_payload.bin"
require_file "$out/official-Image"
require_file "$out/official-patched.dtb"

{
    echo "component=k230-official-image"
    echo "image=$IMAGE"
    echo "image_sha256=$image_sha"
    echo "build_id=$build_id"
    echo "kernel_sha256=$(sha256_of "$out/official-Image")"
    echo "dtb_sha256=$(sha256_of "$out/official-patched.dtb")"
    echo "fw_payload=$(readlink -f "$out/fw_payload.bin")"
} > "$out/manifest.txt"

log "K230 official boot bundle ready: $out"
printf '%s\n' "$out"
