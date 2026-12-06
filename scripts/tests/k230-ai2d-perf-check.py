#!/usr/bin/env python3
"""Validate RhetSim K230 AI2D L1 performance reports.

Usage: k230-ai2d-perf-check.py [--expect-jobs N] <report.json> [...]

Checks the deterministic digest, schema, work identities, timing parameters
and the exact integer-nanosecond decomposition for both fidelity levels.
Exits non-zero on the first failed check.
"""

import json
import sys

FNV_OFFSET = 0xCBF29CE484222325
FNV_PRIME = 0x100000001B3
LEVELS = ["fast", "balanced", "accurate"]
FIELDS = [
    "jobs",
    "output_pixels",
    "pad_pixels",
    "total_pixels",
    "taps",
    "src_bytes",
    "dst_bytes",
    "total_bytes",
    "dma_reads",
    "dma_writes",
    "dma_ops",
    "failed_jobs",
]
BREAKDOWN_FIELDS = [
    "jobs",
    "output_pixels",
    "pad_pixels",
    "taps",
    "src_bytes",
    "dst_bytes",
    "px_ns",
    "sram_ns",
    "compute_ns",
    "transfer_ns",
    "memory_ns",
    "core_ns",
    "overhead_ns",
    "stall_ns",
    "duration_ns",
]
PARAM_FIELDS = [
    "clock_hz",
    "pixels_per_cycle",
    "sram_bytes_per_ns",
    "ddr_bytes_per_ns",
    "dma_latency_ns",
    "tile_overhead_ns",
]


def fail(path, message):
    print(f"::error::k230-ai2d-perf-check: {path}: {message}", file=sys.stderr)
    sys.exit(1)


def fnv1a64(data):
    digest = FNV_OFFSET
    for byte in data:
        digest ^= byte
        digest = (digest * FNV_PRIME) & 0xFFFFFFFFFFFFFFFF
    return digest


def ceil_div(numerator, denominator):
    return (numerator + denominator - 1) // denominator


def check_digest(path, payload):
    digest = payload.pop("digest", None)
    if not isinstance(digest, str) or not digest.startswith("fnv1a64:"):
        fail(path, "missing fnv1a64 digest")
    canonical = json.dumps(payload, sort_keys=True, separators=(",", ":"))
    expected = f"fnv1a64:{fnv1a64(canonical.encode()):016x}"
    if digest != expected:
        fail(path, f"digest mismatch: {digest} != {expected}")
    payload["digest"] = digest


def check_int(value, path, name):
    if not isinstance(value, int) or isinstance(value, bool) or value < 0:
        fail(path, f"{name} must be a non-negative integer (got {value!r})")
    return value


def check_positive(value, path, name):
    value = check_int(value, path, name)
    if value == 0:
        fail(path, f"{name} must be positive")
    return value


def check_params(path, level, params):
    if not isinstance(params, dict):
        fail(path, f"missing models.ai2d.{level}")
    for name in PARAM_FIELDS:
        check_positive(params.get(name), path, f"{level}.{name}")
    overlap = params.get("overlap")
    if not isinstance(overlap, bool):
        fail(path, f"{level}.overlap must be a boolean")
    return params


def expected_breakdown(metrics, params):
    jobs = metrics["jobs"]
    pixels = metrics["output_pixels"]
    transfer_bytes = metrics["src_bytes"] + metrics["dst_bytes"]
    denominator = params["clock_hz"] * params["pixels_per_cycle"]
    px_ns = ceil_div(pixels * 1_000_000_000, denominator)
    sram_ns = ceil_div(transfer_bytes, params["sram_bytes_per_ns"])
    compute_ns = max(px_ns, sram_ns)
    transfer_ns = ceil_div(transfer_bytes, params["ddr_bytes_per_ns"])
    memory_ns = jobs * params["dma_latency_ns"] + transfer_ns
    if params["overlap"]:
        core_ns = max(compute_ns, memory_ns)
    else:
        core_ns = compute_ns + memory_ns
    overhead_ns = jobs * params["tile_overhead_ns"]
    stall_ns = 0
    duration_ns = core_ns + overhead_ns + stall_ns
    return {
        "jobs": jobs,
        "output_pixels": metrics["output_pixels"],
        "pad_pixels": metrics["pad_pixels"],
        "taps": metrics["taps"],
        "src_bytes": metrics["src_bytes"],
        "dst_bytes": metrics["dst_bytes"],
        "px_ns": px_ns,
        "sram_ns": sram_ns,
        "compute_ns": compute_ns,
        "transfer_ns": transfer_ns,
        "memory_ns": memory_ns,
        "core_ns": core_ns,
        "overhead_ns": overhead_ns,
        "stall_ns": stall_ns,
        "duration_ns": duration_ns,
    }


def check_report(path, expect_jobs):
    with open(path, encoding="utf-8") as handle:
        payload = json.load(handle)
    if not isinstance(payload, dict):
        fail(path, "report is not a JSON object")
    check_digest(path, payload)

    if payload.get("report") != "rhetsim-k230-ai2d-perf":
        fail(path, "unexpected report name")
    if payload.get("schema") != 1:
        fail(path, "unsupported schema")
    label = payload.get("label")
    if not isinstance(label, str) or not label:
        fail(path, "empty label")
    if payload.get("workload") != label:
        fail(path, "workload does not match label")
    if payload.get("levels") != LEVELS:
        fail(path, "levels must be fast/balanced/accurate")
    if not isinstance(payload.get("assumptions"), list) or not payload["assumptions"]:
        fail(path, "missing assumptions")

    models = payload.get("models", {}).get("ai2d")
    if not isinstance(models, dict) or models.get("fast") is not None:
        fail(path, "models.ai2d.fast must be null")
    timing = payload.get("ai2d", {}).get("timing")
    if not isinstance(timing, dict) or timing.get("fast") is not None:
        fail(path, "ai2d.timing.fast must be null")
    balanced_params = check_params(path, "balanced", models.get("balanced"))
    accurate_params = check_params(path, "accurate", models.get("accurate"))
    if balanced_params["overlap"] is not True:
        fail(path, "balanced.overlap must be true")
    if accurate_params["overlap"] is not False:
        fail(path, "accurate.overlap must be false")

    metrics = payload.get("ai2d", {}).get("metrics")
    if not isinstance(metrics, dict):
        fail(path, "missing ai2d.metrics")
    for name in FIELDS:
        check_int(metrics.get(name), path, f"metrics.{name}")
    jobs = metrics["jobs"]
    if jobs == 0:
        fail(path, "the AI2D executed no jobs")
    if expect_jobs is not None and jobs != expect_jobs:
        fail(path, f"jobs {jobs} != expected {expect_jobs}")
    if metrics["failed_jobs"] != 0:
        fail(path, "failed_jobs is not zero")
    if metrics["taps"] != 4 * metrics["output_pixels"]:
        fail(path, "taps != 4 * output_pixels")
    if metrics["dst_bytes"] != metrics["output_pixels"] + metrics["pad_pixels"]:
        fail(path, "dst_bytes != output_pixels + pad_pixels")
    if metrics["total_pixels"] != metrics["output_pixels"] + metrics["pad_pixels"]:
        fail(path, "total_pixels != output_pixels + pad_pixels")
    if metrics["total_bytes"] != metrics["src_bytes"] + metrics["dst_bytes"]:
        fail(path, "total_bytes != src_bytes + dst_bytes")
    if metrics["dma_ops"] != metrics["dma_reads"] + metrics["dma_writes"]:
        fail(path, "dma_ops != dma_reads + dma_writes")
    if metrics["dma_reads"] == 0 or metrics["dma_writes"] == 0:
        fail(path, "DMA transaction counters must be positive")

    verification = payload.get("verification")
    if not isinstance(verification, dict):
        fail(path, "missing verification block")
    if verification.get("source") != "performance":
        fail(path, "verification.source must be performance")
    if verification.get("jobs") != jobs:
        fail(path, "verification.jobs != metrics.jobs")
    if verification.get("failed_jobs") != metrics["failed_jobs"]:
        fail(path, "verification.failed_jobs != metrics.failed_jobs")

    durations = {}
    for level, params in (("balanced", balanced_params), ("accurate", accurate_params)):
        row = timing.get(level)
        if not isinstance(row, dict):
            fail(path, f"missing ai2d.timing.{level}")
        expected = expected_breakdown(metrics, params)
        for name in BREAKDOWN_FIELDS:
            value = check_int(row.get(name), path, f"{level}.{name}")
            if value != expected[name]:
                fail(path, f"{level}.{name} {value} != expected {expected[name]}")
        if row["duration_ns"] == 0:
            fail(path, f"{level}.duration_ns is zero")
        durations[level] = row["duration_ns"]
    if durations["accurate"] < durations["balanced"]:
        fail(path, "accurate duration is below balanced")

    dram = payload.get("dram")
    if not isinstance(dram, dict) or dram.get("standard") != "LPDDR3":
        fail(path, "missing LPDDR3 DRAM assumptions")
    if dram.get("model_ddr_bytes_per_ns") != balanced_params["ddr_bytes_per_ns"]:
        fail(path, "dram.model_ddr_bytes_per_ns != balanced ddr_bytes_per_ns")
    if dram.get("assumed_latency_ns") != balanced_params["dma_latency_ns"]:
        fail(path, "dram.assumed_latency_ns != balanced dma_latency_ns")

    print(
        f"k230-ai2d-perf-check: {path}: ok "
        f"({label}, source=performance, jobs={jobs}, "
        f"pixels={metrics['total_pixels']}, "
        f"balanced={durations['balanced']}ns, "
        f"accurate={durations['accurate']}ns)"
    )


def main():
    args = sys.argv[1:]
    expect_jobs = None
    if "--expect-jobs" in args:
        index = args.index("--expect-jobs")
        if index + 1 >= len(args):
            print("--expect-jobs expects a value", file=sys.stderr)
            return 2
        try:
            expect_jobs = int(args[index + 1])
        except ValueError:
            print("--expect-jobs expects an integer", file=sys.stderr)
            return 2
        del args[index : index + 2]
    if not args:
        print(
            "usage: k230-ai2d-perf-check.py [--expect-jobs N] <report.json> [...]",
            file=sys.stderr,
        )
        return 2
    for path in args:
        check_report(path, expect_jobs)
    return 0


if __name__ == "__main__":
    sys.exit(main())
