#!/usr/bin/env python3
"""Validate RhetSim K230 KPU L1 performance reports.

Usage: k230-perf-check.py <report.json> [<report.json> ...]

Checks the deterministic digest, schema, counter identities, timing
decomposition, fidelity invariants, the report source (functional trace
oracle vs pure-performance device) and the datasheet calibration
arithmetic. Exits non-zero on the first failed check.
"""

import json
import sys

FNV_OFFSET = 0xCBF29CE484222325
FNV_PRIME = 0x100000001B3
LEVELS = ["fast", "balanced", "accurate"]
TARGETS = {"resnet50": 85, "mobilenetv2": 670, "yolov5s": 38}


def fail(path, message):
    print(f"::error::k230-perf-check: {path}: {message}", file=sys.stderr)
    sys.exit(1)


def fnv1a64(data):
    digest = FNV_OFFSET
    for byte in data:
        digest ^= byte
        digest = (digest * FNV_PRIME) & 0xFFFFFFFFFFFFFFFF
    return digest


def trunc_div(numerator, denominator):
    """Integer division truncating toward zero (matches Rust's `/`)."""
    if denominator == 0:
        return 0
    if numerator >= 0:
        return numerator // denominator
    return -((-numerator) // denominator)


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


def check_report(path):
    with open(path, encoding="utf-8") as handle:
        payload = json.load(handle)
    if not isinstance(payload, dict):
        fail(path, "report is not a JSON object")
    check_digest(path, payload)

    if payload.get("report") != "rhetsim-k230-perf":
        fail(path, "unexpected report name")
    if payload.get("schema") != 2:
        fail(path, "unsupported schema")
    label = payload.get("label")
    if not isinstance(label, str) or not label:
        fail(path, "empty label")
    if payload.get("workload") != label:
        fail(path, "workload does not match label")
    if payload.get("levels") != LEVELS:
        fail(path, "levels must be fast/balanced/accurate")

    models = payload.get("models", {}).get("kpu")
    if not isinstance(models, dict) or models.get("fast") is not None:
        fail(path, "models.kpu.fast must be null")
    timing = payload.get("kpu", {}).get("timing")
    if not isinstance(timing, dict) or timing.get("fast") is not None:
        fail(path, "kpu.timing.fast must be null")
    for level in ("balanced", "accurate"):
        if not isinstance(models.get(level), dict):
            fail(path, f"missing models.kpu.{level}")
        if not isinstance(timing.get(level), dict):
            fail(path, f"missing kpu.timing.{level}")

    metrics = payload.get("kpu", {}).get("metrics")
    if not isinstance(metrics, dict):
        fail(path, "missing kpu.metrics")
    instructions = check_int(metrics.get("instructions"), path, "instructions")
    if instructions == 0:
        fail(path, "the KPU executed no instructions")
    jobs = check_int(metrics.get("jobs"), path, "jobs")
    if jobs == 0:
        fail(path, "the KPU completed no jobs")
    classes = metrics.get("instruction_classes")
    if not isinstance(classes, dict):
        fail(path, "missing instruction_classes")
    class_sum = sum(
        check_int(classes.get(name), path, f"instruction_classes.{name}")
        for name in ("scalar", "control", "l2", "conv", "mfu", "pdp")
    )
    if class_sum != instructions:
        fail(path, "instruction classes do not sum to instructions")
    if metrics.get("l2_bytes") != check_int(
        metrics.get("l2_read_bytes"), path, "l2_read_bytes"
    ) + check_int(metrics.get("l2_write_bytes"), path, "l2_write_bytes"):
        fail(path, "l2_bytes != l2_read_bytes + l2_write_bytes")
    if metrics.get("ddr_bytes") != check_int(
        metrics.get("ddr_read_bytes"), path, "ddr_read_bytes"
    ) + check_int(metrics.get("ddr_write_bytes"), path, "ddr_write_bytes"):
        fail(path, "ddr_bytes != ddr_read_bytes + ddr_write_bytes")

    verification = payload.get("verification")
    if not isinstance(verification, dict):
        fail(path, "missing verification block")
    source = verification.get("source")
    if source not in ("functional", "performance"):
        fail(path, f"unexpected report source {source!r}")
    if verification.get("jobs") != jobs:
        fail(path, "verification.jobs != metrics.jobs")
    replay_steps = check_int(
        verification.get("replay_steps"), path, "verification.replay_steps"
    )
    if replay_steps == 0:
        fail(path, "the replay executed no instructions")
    if replay_steps != instructions:
        fail(path, "verification.replay_steps != metrics.instructions")
    failed_jobs = check_int(
        verification.get("failed_jobs"), path, "verification.failed_jobs"
    )
    if failed_jobs != 0:
        fail(path, "failed_jobs is not zero")
    if source == "functional":
        functional_steps = verification.get("functional_steps")
        if not isinstance(functional_steps, int) or functional_steps <= 0:
            fail(path, "functional_steps must be a positive integer")
        if functional_steps != replay_steps:
            fail(path, "functional and replay step counts differ")
        if verification.get("match") is not True:
            fail(path, "verification.match is not true")
    else:
        if verification.get("functional_steps") is not None:
            fail(path, "performance reports must not carry functional_steps")
        if verification.get("match") is not None:
            fail(path, "performance reports must not carry a match verdict")

    durations = {}
    for level in ("balanced", "accurate"):
        row = timing[level]
        check_int(row.get("jobs"), path, f"{level}.jobs")
        if row["jobs"] != jobs:
            fail(path, f"{level}.jobs != metrics.jobs")
        check_int(row.get("ops"), path, f"{level}.ops")
        if row["ops"] != check_int(row.get("macs"), path, f"{level}.macs") + check_int(
            row.get("element_ops"), path, f"{level}.element_ops"
        ):
            fail(path, f"{level}.ops != macs + element_ops")
        if row.get("macs") != metrics.get("macs"):
            fail(path, f"{level}.macs != metrics.macs")
        if row.get("l2_bytes") != metrics.get("l2_bytes"):
            fail(path, f"{level}.l2_bytes != metrics.l2_bytes")
        if row.get("ddr_bytes") != metrics.get("ddr_bytes"):
            fail(path, f"{level}.ddr_bytes != metrics.ddr_bytes")
        duration = check_int(row.get("duration_ns"), path, f"{level}.duration_ns")
        core = check_int(row.get("core_ns"), path, f"{level}.core_ns")
        overhead = check_int(row.get("overhead_ns"), path, f"{level}.overhead_ns")
        stall = check_int(row.get("stall_ns"), path, f"{level}.stall_ns")
        if duration != core + overhead + stall:
            fail(path, f"{level}.duration_ns != core + overhead + stall")
        if duration == 0:
            fail(path, f"{level}.duration_ns is zero")
        if row["ops"] > 0 and check_int(
            row.get("compute_ns"), path, f"{level}.compute_ns"
        ) == 0:
            fail(path, f"{level}.compute_ns is zero with non-zero ops")
        durations[level] = duration
    if durations["accurate"] < durations["balanced"]:
        fail(path, "accurate duration is below balanced")

    calibration = payload.get("kpu", {}).get("calibration")
    if not isinstance(calibration, dict):
        fail(path, "missing kpu.calibration")
    if not isinstance(calibration.get("convention"), str):
        fail(path, "missing calibration convention")
    if calibration.get("trm_claim_fps") != {"resnet50": 70, "mobilenetv2": 560}:
        fail(path, "unexpected TRM cross-check figures")
    networks = calibration.get("networks")
    if not isinstance(networks, list) or len(networks) != 3:
        fail(path, "calibration must list three networks")
    seen = {}
    for network in networks:
        name = network.get("network")
        if name not in TARGETS:
            fail(path, f"unexpected calibration network {name!r}")
        target = check_int(network.get("target_fps"), path, f"{name}.target_fps")
        if target != TARGETS[name]:
            fail(path, f"{name} target fps {target} != {TARGETS[name]}")
        macs = check_int(network.get("macs"), path, f"{name}.macs")
        if macs == 0:
            fail(path, f"{name} has zero MACs")
        implied = check_int(
            network.get("implied_gmac_s"), path, f"{name}.implied_gmac_s"
        )
        if implied != target * macs // 1_000_000_000:
            fail(path, f"{name} implied throughput is inconsistent")
        for level in ("balanced", "accurate"):
            row = network.get("levels", {}).get(level)
            if not isinstance(row, dict):
                fail(path, f"{name}.levels.{level} missing")
            fps = check_int(row.get("modeled_fps_milli"), path, f"{name}.{level}.fps")
            if fps == 0:
                fail(path, f"{name}.{level} modeled fps is zero")
            error = row.get("error_permille")
            if not isinstance(error, int):
                fail(path, f"{name}.{level}.error_permille must be an integer")
            expected = trunc_div((fps - target * 1000) * 1000, target * 1000)
            if error != expected:
                fail(path, f"{name}.{level}.error_permille {error} != {expected}")
        seen[name] = True
    if set(seen) != set(TARGETS):
        fail(path, "calibration network set is incomplete")

    dram = payload.get("dram")
    if not isinstance(dram, dict) or dram.get("standard") != "LPDDR3":
        fail(path, "missing LPDDR3 DRAM assumptions")
    if (
        check_int(
            dram.get("model_ddr_bytes_per_ns"),
            path,
            "dram.model_ddr_bytes_per_ns",
        )
        == 0
    ):
        fail(path, "dram.model_ddr_bytes_per_ns must be non-zero")

    print(
        f"k230-perf-check: {path}: ok "
        f"({label}, source={source}, jobs={jobs}, "
        f"instructions={instructions}, "
        f"balanced={durations['balanced']}ns, "
        f"accurate={durations['accurate']}ns)"
    )


def main():
    if len(sys.argv) < 2:
        print(
            "usage: k230-perf-check.py <report.json> [<report.json> ...]",
            file=sys.stderr,
        )
        return 2
    for path in sys.argv[1:]:
        check_report(path)
    return 0


if __name__ == "__main__":
    sys.exit(main())
