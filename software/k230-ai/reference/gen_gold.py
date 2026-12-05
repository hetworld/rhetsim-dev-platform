#!/usr/bin/env python3
"""Generate reference tensors for a K230 kmodel from the vendor simulator.

The guest harness (software/k230-ai/harness/main.cc) fills its input tensor
deterministically and copies the input/output buffers into a fixed scratch
window.  This script feeds the same deterministic input to the vendor
nncase 2.10.0 K230 simulator (`_nncase.Simulator`) and writes the reference
tensors in the same self-describing layout:

    struct kai_header { u32 magic; u32 version; u32 count; u32 data_offset;
                        u32 total; u32 reserved[3]; }
    struct kai_record { u32 kind; u32 dtype; u32 bytes; u32 offset;
                        u32 rank; u32 reserved[3]; u32 dims[4]; }

`offset` is relative to the data area (data_offset).  kind 0 = input,
1 = output; dtype is the nncase typecode (uint8 = 6, float32 = 11, ...).

Requires the nncase wheels extracted at --oracle (sys.path entry containing
`_nncase` and `libnncase.simulator.k230.so`) and `nncase.simulator.k230.sc`
on PATH; numpy must be importable.  scripts/tests/k230-ai.sh prepares this
environment from the wheels under repos/k230-ai.
"""
import argparse
import hashlib
import json
import os
import struct
import sys

KAI_MAGIC = 0x3149414B
KAI_VERSION = 1
KAI_DATA_OFFSET = 4096
HEADER = struct.Struct("<8I")
RECORD = struct.Struct("<12I")
TYPECODE = {
    "bool": 0x00,
    "uint8": 0x06,
    "int8": 0x02,
    "int16": 0x03,
    "uint16": 0x07,
    "float16": 0x0A,
    "float32": 0x0B,
}


def fnv1a(data):
    h = 2166136261
    for b in data:
        h ^= b
        h = (h * 16777619) & 0xFFFFFFFF
    return h


def fill_input(dtype_name, count):
    if dtype_name == "uint8":
        return bytes(((k * 7 + 3) & 0xFF) for k in range(count))
    if dtype_name == "float32":
        return b"".join(
            struct.pack("<f", float((k % 256) - 128) / 128.0)
            for k in range(count)
        )
    raise SystemExit(f"unsupported input dtype {dtype_name}")


def record(kind, dtype_name, shape, data):
    dims = [int(d) for d in shape] + [0] * (4 - len(shape))
    return {
        "kind": kind,
        "dtype": TYPECODE[dtype_name],
        "dtype_name": dtype_name,
        "bytes": len(data),
        "rank": len(shape),
        "dims": dims,
        "shape": [int(d) for d in shape],
        "data": data,
    }


def write_kai(path, records, meta):
    blobs = b""
    out_records = []
    for i, rec in enumerate(records):
        out_records.append(
            RECORD.pack(
                rec["kind"],
                rec["dtype"],
                rec["bytes"],
                len(blobs),
                rec["rank"],
                0,
                0,
                0,
                *rec["dims"],
            )
        )
        blobs += rec["data"]
    header = HEADER.pack(
        KAI_MAGIC,
        KAI_VERSION,
        len(out_records),
        KAI_DATA_OFFSET,
        KAI_DATA_OFFSET + len(blobs),
        0,
        0,
        0,
    )
    blob = header + b"".join(out_records)
    blob += b"\x00" * (KAI_DATA_OFFSET - len(blob))
    blob += blobs
    with open(path, "wb") as f:
        f.write(blob)
    with open(path + ".json", "w") as f:
        json.dump(meta, f, indent=2, sort_keys=True)
        f.write("\n")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--model", required=True, help="kmodel path")
    parser.add_argument("--out", required=True, help="output .bin path")
    parser.add_argument(
        "--oracle",
        default=os.environ.get("NNCASE_ORACLE_PY", "/tmp/nncase-py"),
        help="directory containing _nncase and libnncase.simulator.k230.so",
    )
    parser.add_argument(
        "--input",
        help="raw input tensor bytes (e.g. the AI2D output) instead of the "
        "deterministic harness pattern",
    )
    args = parser.parse_args()

    sys.path.insert(0, args.oracle)
    import numpy as np
    import _nncase

    with open(args.model, "rb") as f:
        model = f.read()
    sim = _nncase.Simulator()
    sim.load_model(model)
    if sim.inputs_size != 1:
        raise SystemExit(f"expected one input, got {sim.inputs_size}")

    desc = sim.get_input_desc(0)
    dtype_name = np.dtype(desc.dtype).name
    shape = list(sim.get_input_shape(0))
    count = 1
    for dim in shape:
        count *= dim
    if args.input:
        with open(args.input, "rb") as f:
            raw = f.read()
        if len(raw) != count * np.dtype(desc.dtype).itemsize:
            raise SystemExit(
                f"input file has {len(raw)} bytes, expected "
                f"{count * np.dtype(desc.dtype).itemsize}"
            )
    else:
        raw = fill_input(dtype_name, count)
    array = np.frombuffer(raw, dtype=np.dtype(desc.dtype)).reshape(shape)
    sim.set_input_tensor(0, _nncase.RuntimeTensor.from_numpy(array))
    sim.run()

    records = [record(0, dtype_name, shape, raw)]
    outputs = []
    for i in range(sim.outputs_size):
        tensor = sim.get_output_tensor(i)
        array = tensor.to_numpy()
        out_dtype = np.dtype(array.dtype).name
        data = np.ascontiguousarray(array).tobytes()
        out_shape = list(sim.get_output_shape(i))
        records.append(record(1, out_dtype, out_shape, data))
        outputs.append(
            {
                "index": i,
                "dtype": TYPECODE[out_dtype],
                "shape": out_shape,
                "bytes": len(data),
                "fnv1a": f"{fnv1a(data):08x}",
            }
        )

    meta = {
        "schema": "rhetsim-k230-ai-gold-v1",
        "model": os.path.abspath(args.model),
        "model_sha256": hashlib.sha256(model).hexdigest(),
        "input_source": os.path.abspath(args.input) if args.input else "pattern",
        "input": {
            "dtype": TYPECODE[dtype_name],
            "shape": shape,
            "bytes": len(raw),
            "fnv1a": f"{fnv1a(raw):08x}",
        },
        "outputs": outputs,
    }
    write_kai(args.out, records, meta)
    print(json.dumps({"out": os.path.abspath(args.out), "outputs": outputs}))


if __name__ == "__main__":
    main()
