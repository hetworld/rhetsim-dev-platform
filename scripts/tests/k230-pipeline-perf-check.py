#!/usr/bin/env python3
"""Validate RhetSim K230 end-to-end AI2D -> KPU pipeline performance reports.

Usage: k230-pipeline-perf-check.py [--ai2d-report PATH] [--kpu-report PATH]
    [--expect-frames N] [--expect-ai2d-jobs N] [--expect-kpu-jobs N]
    [--expect-ai2d-jobs-per-frame N] [--expect-kpu-jobs-per-frame N]
    <pipeline.json> [...]

The aggregate stage rows cover the whole multi-frame run; the per-frame rows
divide the aggregate work counters by the frame count and are accounted
separately. The pipeline rows are one frame's serialized latency, and
steady_state adds the serialized and ideal cross-frame overlap bounds.
Aggregate durations are not asserted to be frames * per-frame durations:
ceil terms and the KPU queue-depth stall apply to the aggregate work.

The pipeline report is self-contained; when the individual stage reports are
supplied, the aggregate stage rows and timing parameters must match them
field for field. Exits non-zero on the first failed check.
"""

import json
import sys

FNV_OFFSET = 0xCBF29CE484222325
FNV_PRIME = 0x100000001B3
LEVELS = ["fast", "balanced", "accurate"]
STAGE_ORDER = ["ai2d", "kpu"]
AI2D_PARAMS = [
    "clock_hz",
    "pixels_per_cycle",
    "sram_bytes_per_ns",
    "ddr_bytes_per_ns",
    "dma_latency_ns",
    "tile_overhead_ns",
]
KPU_PARAMS = [
    "clock_hz",
    "macs_per_cycle",
    "array_utilization_permille",
    "sram_bytes_per_ns",
    "ddr_bytes_per_ns",
    "dma_latency_ns",
    "queue_overhead_ns",
    "queue_depth",
]
AI2D_FIELDS = [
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
KPU_FIELDS = [
    "jobs",
    "ops",
    "macs",
    "element_ops",
    "l2_bytes",
    "ddr_bytes",
    "fetch_bytes",
    "compute_ns",
    "core_ns",
    "memory_ns",
    "overhead_ns",
    "stall_ns",
    "duration_ns",
]
# Work counters that must scale exactly with the frame count.
AI2D_WORK = ["output_pixels", "pad_pixels", "taps", "src_bytes", "dst_bytes"]
KPU_WORK = ["ops", "macs", "element_ops", "l2_bytes", "ddr_bytes", "fetch_bytes"]


def fail(path, message):
    print(f"::error::k230-pipeline-perf-check: {path}: {message}", file=sys.stderr)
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


def check_params(path, stage, level, params, names):
    if not isinstance(params, dict):
        fail(path, f"missing models.{stage}.{level}")
    for name in names:
        if name == "queue_depth":
            check_int(params.get(name), path, f"{stage}.{level}.{name}")
        else:
            check_positive(params.get(name), path, f"{stage}.{level}.{name}")
    overlap = params.get("overlap")
    if not isinstance(overlap, bool):
        fail(path, f"{stage}.{level}.overlap must be a boolean")
    if level == "balanced" and overlap is not True:
        fail(path, f"{stage}.balanced.overlap must be true")
    if level == "accurate" and overlap is not False:
        fail(path, f"{stage}.accurate.overlap must be false")
    return params


def expected_ai2d(row, params):
    jobs = row["jobs"]
    output = row["output_pixels"]
    pad = row["pad_pixels"]
    if row["taps"] != 4 * output:
        return None
    if row["dst_bytes"] != output + pad:
        return None
    bytes_total = row["src_bytes"] + row["dst_bytes"]
    denominator = params["clock_hz"] * params["pixels_per_cycle"]
    px_ns = ceil_div(output * 1_000_000_000, denominator)
    sram_ns = ceil_div(bytes_total, params["sram_bytes_per_ns"])
    compute_ns = max(px_ns, sram_ns)
    transfer_ns = ceil_div(bytes_total, params["ddr_bytes_per_ns"])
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
        "output_pixels": output,
        "pad_pixels": pad,
        "taps": row["taps"],
        "src_bytes": row["src_bytes"],
        "dst_bytes": row["dst_bytes"],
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


def expected_kpu(row, params):
    jobs = row["jobs"]
    if row["ops"] != row["macs"] + row["element_ops"]:
        return None
    issue_denominator = (
        params["clock_hz"]
        * params["macs_per_cycle"]
        * params["array_utilization_permille"]
    )
    issue_ns = ceil_div(row["ops"] * 1_000_000_000_000, issue_denominator)
    sram_ns = ceil_div(row["l2_bytes"], params["sram_bytes_per_ns"])
    compute_ns = max(issue_ns, sram_ns)
    transfer_ns = ceil_div(row["ddr_bytes"], params["ddr_bytes_per_ns"])
    memory_ns = jobs * params["dma_latency_ns"] + transfer_ns
    if params["overlap"]:
        core_ns = max(compute_ns, memory_ns)
    else:
        core_ns = compute_ns + memory_ns
    overhead_ns = jobs * params["queue_overhead_ns"]
    depth = params["queue_depth"]
    stall_ns = (jobs - depth) * params["dma_latency_ns"] if jobs > depth else 0
    return {
        "jobs": jobs,
        "ops": row["ops"],
        "macs": row["macs"],
        "element_ops": row["element_ops"],
        "l2_bytes": row["l2_bytes"],
        "ddr_bytes": row["ddr_bytes"],
        "fetch_bytes": row["fetch_bytes"],
        "compute_ns": compute_ns,
        "core_ns": core_ns,
        "memory_ns": memory_ns,
        "overhead_ns": overhead_ns,
        "stall_ns": stall_ns,
        "duration_ns": core_ns + overhead_ns + stall_ns,
    }


def load_report(path):
    with open(path, encoding="utf-8") as handle:
        payload = json.load(handle)
    if not isinstance(payload, dict):
        fail(path, "report is not a JSON object")
    check_digest(path, payload)
    return payload


def check_stage_report(path, expected_name, expected_schema):
    payload = load_report(path)
    if payload.get("report") != expected_name:
        fail(path, f"unexpected report name (expected {expected_name})")
    if payload.get("schema") != expected_schema:
        fail(path, f"unsupported schema (expected {expected_schema})")
    verification = payload.get("verification")
    if not isinstance(verification, dict) or verification.get("source") != "performance":
        fail(path, "verification.source must be performance")
    if verification.get("failed_jobs") != 0:
        fail(path, "verification.failed_jobs is not zero")
    return payload


def check_timing_row(path, stage, scope, row, jobs, params, fields):
    if not isinstance(row, dict):
        fail(path, f"missing stages.{stage}.{scope}")
    for name in fields:
        check_int(row.get(name), path, f"{stage}.{scope}.{name}")
    if row["jobs"] != jobs:
        fail(path, f"{stage}.{scope}.jobs {row['jobs']} != {jobs}")
    expected = (
        expected_ai2d(row, params)
        if stage == "ai2d"
        else expected_kpu(row, params)
    )
    if expected is None:
        fail(path, f"{stage}.{scope} work identities are inconsistent")
    for name in fields:
        if row[name] != expected[name]:
            fail(path, f"{stage}.{scope}.{name} {row[name]} != expected {expected[name]}")
    if row["duration_ns"] == 0:
        fail(path, f"{stage}.{scope}.duration_ns is zero")


def check_pipeline(path, payload, ai2d_report, kpu_report, expect):
    if payload.get("report") != "rhetsim-k230-pipeline-perf":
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
    if payload.get("stage_order") != STAGE_ORDER:
        fail(path, "stage_order must be ai2d, kpu")
    if not isinstance(payload.get("assumptions"), list) or not payload["assumptions"]:
        fail(path, "missing assumptions")

    frames = check_positive(payload.get("frames"), path, "frames")
    if expect["frames"] is not None and frames != expect["frames"]:
        fail(path, f"frames {frames} != expected {expect['frames']}")

    pipeline = payload.get("pipeline")
    steady = payload.get("steady_state")
    stages = payload.get("stages")
    models = payload.get("models")
    if not isinstance(pipeline, dict) or pipeline.get("fast") is not None:
        fail(path, "pipeline.fast must be null")
    if not isinstance(steady, dict) or steady.get("fast") is not None:
        fail(path, "steady_state.fast must be null")
    if not isinstance(stages, dict):
        fail(path, "missing stages")
    if not isinstance(models, dict):
        fail(path, "missing models")

    stage_params = {
        "ai2d": {
            "balanced": check_params(path, "ai2d", "balanced",
                                     models.get("ai2d", {}).get("balanced"), AI2D_PARAMS),
            "accurate": check_params(path, "ai2d", "accurate",
                                     models.get("ai2d", {}).get("accurate"), AI2D_PARAMS),
        },
        "kpu": {
            "balanced": check_params(path, "kpu", "balanced",
                                     models.get("kpu", {}).get("balanced"), KPU_PARAMS),
            "accurate": check_params(path, "kpu", "accurate",
                                     models.get("kpu", {}).get("accurate"), KPU_PARAMS),
        },
    }
    for stage in ("ai2d", "kpu"):
        if models.get(stage, {}).get("fast") is not None:
            fail(path, f"models.{stage}.fast must be null")

    per_frame_jobs = {}
    for stage in ("ai2d", "kpu"):
        entry = stages.get(stage)
        if not isinstance(entry, dict):
            fail(path, f"missing stages.{stage}")
        jobs = check_positive(entry.get("jobs"), path, f"{stage}.jobs")
        failed = check_int(entry.get("failed_jobs"), path, f"{stage}.failed_jobs")
        if failed != 0:
            fail(path, f"{stage}.failed_jobs is not zero")
        per_frame = entry.get("per_frame")
        if not isinstance(per_frame, dict):
            fail(path, f"missing stages.{stage}.per_frame")
        pf_jobs = check_positive(
            per_frame.get("jobs"), path, f"{stage}.per_frame.jobs"
        )
        if jobs != frames * pf_jobs:
            fail(path, f"{stage}.jobs {jobs} != frames {frames} * per_frame {pf_jobs}")
        if expect[f"{stage}_jobs"] is not None and jobs != expect[f"{stage}_jobs"]:
            fail(path, f"{stage} jobs {jobs} != expected {expect[f'{stage}_jobs']}")
        if (
            expect[f"{stage}_jobs_per_frame"] is not None
            and pf_jobs != expect[f"{stage}_jobs_per_frame"]
        ):
            fail(
                path,
                f"{stage} per-frame jobs {pf_jobs} != expected "
                f"{expect[f'{stage}_jobs_per_frame']}",
            )
        per_frame_jobs[stage] = pf_jobs

        timing = entry.get("timing")
        pf_timing = per_frame.get("timing")
        if not isinstance(timing, dict) or timing.get("fast") is not None:
            fail(path, f"stages.{stage}.timing.fast must be null")
        if not isinstance(pf_timing, dict) or pf_timing.get("fast") is not None:
            fail(path, f"stages.{stage}.per_frame.timing.fast must be null")
        fields = AI2D_FIELDS if stage == "ai2d" else KPU_FIELDS
        work = AI2D_WORK if stage == "ai2d" else KPU_WORK
        for level in ("balanced", "accurate"):
            check_timing_row(
                path, stage, f"timing.{level}", timing.get(level), jobs,
                stage_params[stage][level], fields,
            )
            check_timing_row(
                path, stage, f"per_frame.timing.{level}", pf_timing.get(level),
                pf_jobs, stage_params[stage][level], fields,
            )
            for name in work:
                aggregate = timing[level][name]
                per_frame_value = pf_timing[level][name]
                if aggregate != frames * per_frame_value:
                    fail(
                        path,
                        f"{stage}.{level}.{name} {aggregate} != frames {frames} * "
                        f"per-frame {per_frame_value}",
                    )

    verification = payload.get("verification")
    if not isinstance(verification, dict) or verification.get("source") != "performance":
        fail(path, "verification.source must be performance")
    vstages = verification.get("stages")
    if not isinstance(vstages, dict):
        fail(path, "missing verification.stages")
    for stage in ("ai2d", "kpu"):
        entry = vstages.get(stage)
        if not isinstance(entry, dict):
            fail(path, f"missing verification.stages.{stage}")
        if entry.get("pending") is not False:
            fail(path, f"verification.stages.{stage}.pending must be false")
        if entry.get("jobs") != stages[stage]["jobs"]:
            fail(path, f"verification.stages.{stage}.jobs != stages.{stage}.jobs")
        if entry.get("failed_jobs") != stages[stage]["failed_jobs"]:
            fail(path, f"verification.stages.{stage}.failed_jobs mismatch")

    durations = {}
    for level in ("balanced", "accurate"):
        row = pipeline.get(level)
        if not isinstance(row, dict):
            fail(path, f"missing pipeline.{level}")
        ai2d_ns = check_int(row.get("ai2d_ns"), path, f"pipeline.{level}.ai2d_ns")
        kpu_ns = check_int(row.get("kpu_ns"), path, f"pipeline.{level}.kpu_ns")
        duration = check_int(row.get("duration_ns"), path, f"pipeline.{level}.duration_ns")
        fps = check_int(row.get("fps_milli"), path, f"pipeline.{level}.fps_milli")
        if ai2d_ns != stages["ai2d"]["per_frame"]["timing"][level]["duration_ns"]:
            fail(path, f"pipeline.{level}.ai2d_ns != AI2D per-frame duration")
        if kpu_ns != stages["kpu"]["per_frame"]["timing"][level]["duration_ns"]:
            fail(path, f"pipeline.{level}.kpu_ns != KPU per-frame duration")
        if duration != ai2d_ns + kpu_ns:
            fail(path, f"pipeline.{level}.duration_ns != ai2d_ns + kpu_ns")
        if duration == 0:
            fail(path, f"pipeline.{level}.duration_ns is zero")
        if fps != 1_000_000_000_000 // duration:
            fail(path, f"pipeline.{level}.fps_milli is inconsistent")
        durations[level] = duration

        steady_row = steady.get(level)
        if not isinstance(steady_row, dict):
            fail(path, f"missing steady_state.{level}")
        s_ai2d = check_int(steady_row.get("ai2d_ns"), path, f"steady_state.{level}.ai2d_ns")
        s_kpu = check_int(steady_row.get("kpu_ns"), path, f"steady_state.{level}.kpu_ns")
        serialized = check_int(
            steady_row.get("serialized_ns"), path, f"steady_state.{level}.serialized_ns"
        )
        serialized_fps = check_int(
            steady_row.get("serialized_fps_milli"),
            path,
            f"steady_state.{level}.serialized_fps_milli",
        )
        overlapped = check_int(
            steady_row.get("overlapped_ns"), path, f"steady_state.{level}.overlapped_ns"
        )
        overlapped_fps = check_int(
            steady_row.get("overlapped_fps_milli"),
            path,
            f"steady_state.{level}.overlapped_fps_milli",
        )
        bound = steady_row.get("bound")
        if s_ai2d != ai2d_ns or s_kpu != kpu_ns:
            fail(path, f"steady_state.{level} stage ns differ from pipeline.{level}")
        if serialized != ai2d_ns + kpu_ns or serialized != duration:
            fail(path, f"steady_state.{level}.serialized_ns is inconsistent")
        if serialized_fps != 1_000_000_000_000 // serialized:
            fail(path, f"steady_state.{level}.serialized_fps_milli is inconsistent")
        if overlapped != max(ai2d_ns, kpu_ns):
            fail(path, f"steady_state.{level}.overlapped_ns != max(ai2d_ns, kpu_ns)")
        if overlapped_fps != 1_000_000_000_000 // overlapped:
            fail(path, f"steady_state.{level}.overlapped_fps_milli is inconsistent")
        expected_bound = "ai2d" if ai2d_ns > kpu_ns else "kpu"
        if bound != expected_bound:
            fail(path, f"steady_state.{level}.bound {bound} != {expected_bound}")
    if durations["accurate"] < durations["balanced"]:
        fail(path, "accurate duration is below balanced")

    if ai2d_report is not None:
        if ai2d_report["verification"]["jobs"] != stages["ai2d"]["jobs"]:
            fail(path, "AI2D report jobs != pipeline aggregate ai2d jobs")
        if ai2d_report["ai2d"]["metrics"]["jobs"] != stages["ai2d"]["jobs"]:
            fail(path, "AI2D report metrics.jobs != pipeline aggregate ai2d jobs")
        for level in ("balanced", "accurate"):
            if stages["ai2d"]["timing"][level] != ai2d_report["ai2d"]["timing"][level]:
                fail(path, f"AI2D aggregate {level} timing row differs from the stage report")
        if models["ai2d"] != ai2d_report["models"]["ai2d"]:
            fail(path, "AI2D timing parameters differ from the stage report")
    if kpu_report is not None:
        if kpu_report["verification"]["jobs"] != stages["kpu"]["jobs"]:
            fail(path, "KPU report jobs != pipeline aggregate kpu jobs")
        if kpu_report["kpu"]["metrics"]["jobs"] != stages["kpu"]["jobs"]:
            fail(path, "KPU report metrics.jobs != pipeline aggregate kpu jobs")
        for level in ("balanced", "accurate"):
            if stages["kpu"]["timing"][level] != kpu_report["kpu"]["timing"][level]:
                fail(path, f"KPU aggregate {level} timing row differs from the stage report")
        if models["kpu"] != kpu_report["models"]["kpu"]:
            fail(path, "KPU timing parameters differ from the stage report")

    print(
        f"k230-pipeline-perf-check: {path}: ok "
        f"({label}, frames={frames}, "
        f"ai2d_jobs={stages['ai2d']['jobs']} ({per_frame_jobs['ai2d']}/frame), "
        f"kpu_jobs={stages['kpu']['jobs']} ({per_frame_jobs['kpu']}/frame), "
        f"balanced={durations['balanced']}ns/{pipeline['balanced']['fps_milli']}mFPS, "
        f"overlapped={steady['balanced']['overlapped_ns']}ns/"
        f"{steady['balanced']['overlapped_fps_milli']}mFPS/"
        f"{steady['balanced']['bound']})"
    )


def main():
    args = sys.argv[1:]
    ai2d_path = None
    kpu_path = None
    expect_names = {
        "--expect-frames": "frames",
        "--expect-ai2d-jobs": "ai2d_jobs",
        "--expect-kpu-jobs": "kpu_jobs",
        "--expect-ai2d-jobs-per-frame": "ai2d_jobs_per_frame",
        "--expect-kpu-jobs-per-frame": "kpu_jobs_per_frame",
    }
    expect = {name: None for name in expect_names.values()}
    paths = []
    index = 0
    while index < len(args):
        arg = args[index]
        if arg == "--ai2d-report":
            index += 1
            if index >= len(args):
                print("--ai2d-report expects a path", file=sys.stderr)
                return 2
            ai2d_path = args[index]
        elif arg == "--kpu-report":
            index += 1
            if index >= len(args):
                print("--kpu-report expects a path", file=sys.stderr)
                return 2
            kpu_path = args[index]
        elif arg in expect_names:
            index += 1
            if index >= len(args):
                print(f"{arg} expects an integer", file=sys.stderr)
                return 2
            try:
                value = int(args[index])
            except ValueError:
                print(f"{arg} expects an integer", file=sys.stderr)
                return 2
            if value < 1:
                print(f"{arg} expects a positive integer", file=sys.stderr)
                return 2
            expect[expect_names[arg]] = value
        elif arg.startswith("-"):
            print(f"unknown option {arg}", file=sys.stderr)
            return 2
        else:
            paths.append(arg)
        index += 1

    if not paths:
        print(
            "usage: k230-pipeline-perf-check.py [--ai2d-report PATH] [--kpu-report PATH] "
            "[--expect-frames N] [--expect-ai2d-jobs N] [--expect-kpu-jobs N] "
            "[--expect-ai2d-jobs-per-frame N] [--expect-kpu-jobs-per-frame N] "
            "<pipeline.json> [...]",
            file=sys.stderr,
        )
        return 2

    ai2d_report = None
    kpu_report = None
    if ai2d_path is not None:
        ai2d_report = check_stage_report(
            ai2d_path, "rhetsim-k230-ai2d-perf", 1
        )
    if kpu_path is not None:
        kpu_report = check_stage_report(kpu_path, "rhetsim-k230-perf", 2)

    for path in paths:
        payload = load_report(path)
        check_pipeline(path, payload, ai2d_report, kpu_report, expect)
    return 0


if __name__ == "__main__":
    sys.exit(main())
