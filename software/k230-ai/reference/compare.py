#!/usr/bin/env python3
"""Compare the guest harness tensors with the vendor-simulator reference.

Inputs are two files in the self-describing KAI layout (see gen_gold.py):
the simulator's `--dump-mem-bin` export of the harness scratch window and
the reference written by gen_gold.py.  Only the Python standard library is
used, so the test runs without numpy or the nncase wheels.

Exit status is 0 when the input bytes match exactly (FNV-1a), every output
matches its reference in dtype/shape/size, and every float output is within
--max-abs-diff and --min-cosine of the reference.
"""
import argparse
import json
import math
import struct
import sys

KAI_MAGIC = 0x3149414B
HEADER = struct.Struct("<8I")
RECORD = struct.Struct("<12I")
DT_FLOAT32 = 0x0B
DT_NAMES = {
    0x00: "bool",
    0x02: "int8",
    0x03: "int16",
    0x04: "int32",
    0x06: "uint8",
    0x07: "uint16",
    0x0A: "float16",
    0x0B: "float32",
    0x0C: "float64",
}


def fnv1a(data):
    h = 2166136261
    for b in data:
        h ^= b
        h = (h * 16777619) & 0xFFFFFFFF
    return h


def read_kai(path):
    with open(path, "rb") as f:
        blob = f.read()
    magic, version, count, data_offset, total, _, _, _ = HEADER.unpack_from(blob, 0)
    if magic != KAI_MAGIC:
        raise SystemExit(f"{path}: not a KAI file (magic 0x{magic:08x})")
    if version != 1:
        raise SystemExit(f"{path}: unsupported version {version}")
    records = []
    for i in range(count):
        values = RECORD.unpack_from(blob, HEADER.size + i * RECORD.size)
        kind, dtype, size, offset, rank = values[:5]
        dims = list(values[8:12])
        start = data_offset + offset
        data = blob[start : start + size]
        if len(data) != size:
            raise SystemExit(f"{path}: record {i} exceeds the file")
        records.append(
            {
                "kind": kind,
                "dtype": dtype,
                "bytes": size,
                "rank": rank,
                "dims": dims[:rank],
                "data": data,
                "fnv1a": fnv1a(data),
            }
        )
    return records


def describe(rec):
    return {
        "dtype": rec["dtype"],
        "dtype_name": DT_NAMES.get(rec["dtype"], f"0x{rec['dtype']:02x}"),
        "shape": rec["dims"],
        "bytes": rec["bytes"],
        "fnv1a": f"{rec['fnv1a']:08x}",
    }


def compare_float(guest, gold):
    count = guest["bytes"] // 4
    a = struct.unpack(f"<{count}f", guest["data"])
    b = struct.unpack(f"<{count}f", gold["data"])
    max_abs = 0.0
    dot = 0.0
    norm_a = 0.0
    norm_b = 0.0
    for x, y in zip(a, b):
        diff = abs(x - y)
        if diff > max_abs:
            max_abs = diff
        dot += x * y
        norm_a += x * x
        norm_b += y * y
    if norm_a == 0.0 and norm_b == 0.0:
        cosine = 1.0
    elif norm_a == 0.0 or norm_b == 0.0:
        cosine = 0.0
    else:
        cosine = dot / (math.sqrt(norm_a) * math.sqrt(norm_b))
    return max_abs, cosine


def compare_pair(index, guest, gold, max_abs_diff, min_cosine):
    ok = True
    result = {"index": index, "guest": describe(guest), "gold": describe(gold)}
    if guest["dtype"] != gold["dtype"]:
        result["error"] = "dtype mismatch"
        ok = False
    elif guest["dims"] != gold["dims"]:
        result["error"] = "shape mismatch"
        ok = False
    elif guest["bytes"] != gold["bytes"]:
        result["error"] = "size mismatch"
        ok = False
    else:
        result["exact"] = guest["data"] == gold["data"]
        if guest["dtype"] == DT_FLOAT32:
            max_abs, cosine = compare_float(guest, gold)
            result["max_abs_diff"] = max_abs
            result["cosine"] = cosine
            ok = max_abs <= max_abs_diff and cosine >= min_cosine
        else:
            ok = guest["data"] == gold["data"]
    result["pass"] = ok
    return result


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--scratch", required=True, help="guest --dump-mem-bin export")
    parser.add_argument("--gold", required=True, help="reference .bin from gen_gold.py")
    parser.add_argument(
        "--ai2d-gold",
        help="raw AI2D output bytes; when given, the guest kind-2 record (the "
        "--full path's AI2D result) must match byte-exactly",
    )
    parser.add_argument("--max-abs-diff", type=float, default=0.05)
    parser.add_argument("--min-cosine", type=float, default=0.9999)
    parser.add_argument("--report", help="write the JSON report to this path")
    args = parser.parse_args()

    guest = read_kai(args.scratch)
    gold = read_kai(args.gold)
    guest_in = [r for r in guest if r["kind"] == 0]
    guest_out = [r for r in guest if r["kind"] == 1]
    gold_in = [r for r in gold if r["kind"] == 0]
    gold_out = [r for r in gold if r["kind"] == 1]

    report = {
        "schema": "rhetsim-k230-ai-compare-v1",
        "tolerance": {
            "max_abs_diff": args.max_abs_diff,
            "min_cosine": args.min_cosine,
        },
        "inputs": [],
        "outputs": [],
    }
    passed = True

    if len(guest_in) != len(gold_in):
        report["error"] = f"input count {len(guest_in)} != {len(gold_in)}"
        passed = False
    for i, (g, r) in enumerate(zip(guest_in, gold_in)):
        item = compare_pair(i, g, r, args.max_abs_diff, args.min_cosine)
        # The input must be byte-identical: the harness feeds it deterministically.
        item["exact"] = g["data"] == r["data"]
        item["pass"] = item.get("pass", False) and item["exact"]
        report["inputs"].append(item)
        passed = passed and item["pass"]

    if len(guest_out) != len(gold_out):
        report["error"] = f"output count {len(guest_out)} != {len(gold_out)}"
        passed = False
    for i, (g, r) in enumerate(zip(guest_out, gold_out)):
        item = compare_pair(i, g, r, args.max_abs_diff, args.min_cosine)
        report["outputs"].append(item)
        passed = passed and item["pass"]

    if args.ai2d_gold:
        ai2d_guest = [r for r in guest if r["kind"] == 2]
        with open(args.ai2d_gold, "rb") as f:
            ai2d_gold = f.read()
        item = {"gold_bytes": len(ai2d_gold)}
        if len(ai2d_guest) != 1:
            item["error"] = f"guest AI2D records {len(ai2d_guest)} != 1"
            item["pass"] = False
        else:
            rec = ai2d_guest[0]
            item["guest_bytes"] = rec["bytes"]
            item["fnv1a"] = f"{rec['fnv1a']:08x}"
            item["exact"] = rec["data"] == ai2d_gold
            item["pass"] = item["exact"]
        report["ai2d"] = item
        passed = passed and item["pass"]

    report["pass"] = passed
    text = json.dumps(report, indent=2, sort_keys=True) + "\n"
    if args.report:
        with open(args.report, "w") as f:
            f.write(text)
    sys.stdout.write(text)
    return 0 if passed else 1


if __name__ == "__main__":
    sys.exit(main())
