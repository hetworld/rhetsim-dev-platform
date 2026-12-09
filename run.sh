#!/usr/bin/env bash
# RhetSim dev-platform command entry.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=scripts/lib/common.sh
source "$ROOT/scripts/lib/common.sh"

usage() {
    cat <<'EOF'
usage: ./run.sh <command> [args]

Commands:
  help                         Show this help
  version                      Show the repository version
  check-host                   Check host build dependencies
  fetch                        Fetch pinned component sources into repos/
  create <instance>            Materialize workspace/instances/<instance>
  build <instance> [opts]      Build or link an instance
  start <instance> [args]      Run the simulator; extra args go to rhetsim-cli
  console <instance>           Attach an interactive console (tmux if available)
  container [build|run|test]   Build/run the OCI dev image or smoke-test it
  update <instance>            Refresh instance config from its definition
  export <instance>            Export instance artifacts as a tarball
  clean <instance> [opts]      Remove instance build/run state
  destroy <instance>           Remove the instance workspace
  test [smoke|boot|boot-matrix|smp|isa|difftest|sim|x86|hetero-soc|npu|npu-bench|dpu-bench|k230|k230-console|k230-image|k230-rtos|k230-official-rt|k230-media|k230-perf-device|k230-sharefs|k230-probe|k230-ai|k230-k4|k230-perf-bench|boundary-guest|active-child|active-child-irq|active-child-linux|active-child-linux-smp|power-control|dc-1|em-1|sdk-release|evidence|p1-closeout|a2-closeout|a3-closeout|a4-closeout|a5-preflight|boot-sequence|a5-closeout|container]
                               Run tests (default: smoke)
  bench [opts]                 Benchmark the Linux boot or a guest compute workload
  gc [opts]                    Garbage-collect the shared build cache
  pin <component> [ref]        Pin/update a component in env/versions.toml
  verify-lock                  Verify repos/ matches env/versions.toml
  status [check|render|accept-pins]
                               Check/regenerate README + roadmap status from docs/status.json

Examples:
  ./run.sh fetch
  ./run.sh verify-lock
  ./run.sh create riscv-virt
  ./run.sh build riscv-virt --reuse-existing /path/to/rhet
  ./run.sh start riscv-virt --batch --steps 200000000
  ./run.sh test boot riscv-virt
  ./run.sh test sim
  ./run.sh bench --runs 3
  ./run.sh pin rhetsim dev --from-local /path/to/rhetsim
EOF
}

cmd="${1:-help}"
if [ $# -gt 0 ]; then
    shift
fi

case "$cmd" in
    help|-h|--help)
        usage
        ;;
    version)
        git -C "$ROOT" describe --tags --always --dirty 2>/dev/null || echo "0.1.0-dev"
        ;;
    check-host)
        exec "$ROOT/scripts/check-host.sh" "$@"
        ;;
    fetch)
        exec "$ROOT/scripts/fetch-sources.sh" "$@"
        ;;
    create)
        exec "$ROOT/scripts/instance-create.sh" "$@"
        ;;
    build)
        exec "$ROOT/scripts/instance-build.sh" "$@"
        ;;
    start)
        if [ $# -gt 0 ] && [[ "$1" != -* ]]; then
            inst="$1"
            shift
            exec "$ROOT/scripts/instance-run.sh" --instance "$inst" "$@"
        fi
        exec "$ROOT/scripts/instance-run.sh" "$@"
        ;;
    console)
        exec "$ROOT/scripts/instance-console.sh" "$@"
        ;;
    container)
        sub="${1:-run}"
        if [ $# -gt 0 ]; then
            shift
        fi
        case "$sub" in
            build) exec "$ROOT/scripts/container-build.sh" "$@" ;;
            run|shell) exec "$ROOT/scripts/container-run.sh" "$@" ;;
            test) exec "$ROOT/scripts/tests/container.sh" "$@" ;;
            help|--help|-h) usage ;;
            *) die "unknown container command: $sub (expected build|run|test)" ;;
        esac
        ;;
    update)
        exec "$ROOT/scripts/instance-update.sh" "$@"
        ;;
    export)
        exec "$ROOT/scripts/instance-export.sh" "$@"
        ;;
    clean)
        exec "$ROOT/scripts/clean.sh" "$@"
        ;;
    destroy)
        exec "$ROOT/scripts/instance-destroy.sh" "$@"
        ;;
    test)
        sub="${1:-smoke}"
        if [ $# -gt 0 ]; then
            shift
        fi
        case "$sub" in
            smoke)
                exec "$ROOT/scripts/tests/smoke.sh" "$@"
                ;;
            boot)
                if [ $# -gt 0 ] && [[ "$1" != -* ]]; then
                    inst="$1"
                    shift
                    exec "$ROOT/scripts/tests/boot-linux.sh" --instance "$inst" "$@"
                fi
                exec "$ROOT/scripts/tests/boot-linux.sh" "$@"
                ;;
            boot-matrix)
                exec "$ROOT/scripts/tests/boot-matrix.sh" "$@"
                ;;
            boundary-guest)
                if [ $# -gt 0 ] && [[ "$1" != -* ]]; then
                    inst="$1"
                    shift
                    exec "$ROOT/scripts/tests/boundary-guest.sh" --instance "$inst" "$@"
                fi
                exec "$ROOT/scripts/tests/boundary-guest.sh" "$@"
                ;;
            active-child)
                if [ $# -gt 0 ] && [[ "$1" != -* ]]; then
                    inst="$1"
                    shift
                    exec "$ROOT/scripts/tests/active-child.sh" --instance "$inst" "$@"
                fi
                exec "$ROOT/scripts/tests/active-child.sh" "$@"
                ;;
            active-child-linux)
                if [ $# -gt 0 ] && [[ "$1" != -* ]]; then
                    inst="$1"
                    shift
                    exec "$ROOT/scripts/tests/active-child-linux.sh" --instance "$inst" "$@"
                fi
                exec "$ROOT/scripts/tests/active-child-linux.sh" "$@"
                ;;
            active-child-irq)
                if [ $# -gt 0 ] && [[ "$1" != -* ]]; then
                    inst="$1"
                    shift
                    exec "$ROOT/scripts/tests/active-child.sh" --instance "$inst" --irq "$@"
                fi
                exec "$ROOT/scripts/tests/active-child.sh" --irq "$@"
                ;;
            active-child-linux-smp)
                if [ $# -gt 0 ] && [[ "$1" != -* ]]; then
                    inst="$1"
                    shift
                    exec "$ROOT/scripts/tests/active-child-linux-smp.sh" --instance "$inst" "$@"
                fi
                exec "$ROOT/scripts/tests/active-child-linux-smp.sh" "$@"
                ;;
            dc-1)
                if [ $# -gt 0 ] && [[ "$1" != -* ]]; then
                    inst="$1"
                    shift
                    exec "$ROOT/scripts/tests/dc-1.sh" --instance "$inst" "$@"
                fi
                exec "$ROOT/scripts/tests/dc-1.sh" "$@"
                ;;
            power-control)
                if [ $# -gt 0 ] && [[ "$1" != -* ]]; then
                    inst="$1"
                    shift
                    exec "$ROOT/scripts/tests/power-control.sh" --instance "$inst" "$@"
                fi
                exec "$ROOT/scripts/tests/power-control.sh" "$@"
                ;;
            em-1)
                if [ $# -gt 0 ] && [[ "$1" != -* ]]; then
                    inst="$1"
                    shift
                    exec "$ROOT/scripts/tests/em-1.sh" --instance "$inst" "$@"
                fi
                exec "$ROOT/scripts/tests/em-1.sh" "$@"
                ;;
            smp)
                if [ $# -gt 0 ] && [[ "$1" != -* ]]; then
                    inst="$1"
                    shift
                    exec "$ROOT/scripts/tests/smp-boot.sh" --instance "$inst" "$@"
                fi
                exec "$ROOT/scripts/tests/smp-boot.sh" "$@"
                ;;
            isa)
                exec "$ROOT/scripts/tests/isa.sh" "$@"
                ;;
            difftest)
                exec "$ROOT/scripts/tests/difftest.sh" "$@"
                ;;
            sim)
                exec "$ROOT/scripts/tests/sim.sh" "$@"
                ;;
            hetero-soc)
                if [ $# -gt 0 ] && [[ "$1" != -* ]]; then
                    inst="$1"; shift
                    exec "$ROOT/scripts/tests/hetero-soc.sh" --instance "$inst" "$@"
                fi
                exec "$ROOT/scripts/tests/hetero-soc.sh" "$@"
                ;;
            x86)
                exec "$ROOT/scripts/tests/x86-smoke.sh" "$@"
                ;;
            npu)
                if [ $# -gt 0 ] && [[ "$1" != -* ]]; then
                    inst="$1"; shift
                    exec "$ROOT/scripts/tests/npu-smoke.sh" --instance "$inst" "$@"
                fi
                exec "$ROOT/scripts/tests/npu-smoke.sh" "$@"
                ;;
            npu-bench)
                exec "$ROOT/scripts/tests/npu-bench.sh" "$@"
                ;;
            k230)
                if [ $# -gt 0 ] && [[ "$1" != -* ]]; then
                    inst="$1"; shift
                    exec "$ROOT/scripts/tests/k230.sh" --instance "$inst" "$@"
                fi
                exec "$ROOT/scripts/tests/k230.sh" "$@"
                ;;
            k230-console)
                if [ $# -gt 0 ] && [[ "$1" != -* ]]; then
                    inst="$1"; shift
                    exec "$ROOT/scripts/tests/k230-console.sh" --instance "$inst" "$@"
                fi
                exec "$ROOT/scripts/tests/k230-console.sh" "$@"
                ;;
            k230-image)
                if [ $# -gt 0 ] && [[ "$1" != -* ]]; then
                    inst="$1"; shift
                    exec "$ROOT/scripts/tests/k230-image.sh" --instance "$inst" "$@"
                fi
                exec "$ROOT/scripts/tests/k230-image.sh" "$@"
                ;;
            k230-rtos)
                if [ $# -gt 0 ] && [[ "$1" != -* ]]; then
                    inst="$1"; shift
                    exec "$ROOT/scripts/tests/k230-rtos.sh" --instance "$inst" "$@"
                fi
                exec "$ROOT/scripts/tests/k230-rtos.sh" "$@"
                ;;
            k230-official-rt)
                if [ $# -gt 0 ] && [[ "$1" != -* ]]; then
                    inst="$1"; shift
                    exec "$ROOT/scripts/tests/k230-official-rt.sh" --instance "$inst" "$@"
                fi
                exec "$ROOT/scripts/tests/k230-official-rt.sh" "$@"
                ;;
            k230-media)
                if [ $# -gt 0 ] && [[ "$1" != -* ]]; then
                    inst="$1"; shift
                    exec "$ROOT/scripts/tests/k230-media.sh" --instance "$inst" "$@"
                fi
                exec "$ROOT/scripts/tests/k230-media.sh" "$@"
                ;;
            k230-perf-device)
                if [ $# -gt 0 ] && [[ "$1" != -* ]]; then
                    inst="$1"; shift
                    exec "$ROOT/scripts/tests/k230-perf-device.sh" --instance "$inst" "$@"
                fi
                exec "$ROOT/scripts/tests/k230-perf-device.sh" "$@"
                ;;
            k230-sharefs)
                if [ $# -gt 0 ] && [[ "$1" != -* ]]; then
                    inst="$1"; shift
                    exec "$ROOT/scripts/tests/k230-sharefs.sh" --instance "$inst" "$@"
                fi
                exec "$ROOT/scripts/tests/k230-sharefs.sh" "$@"
                ;;
            k230-probe)
                if [ $# -gt 0 ] && [[ "$1" != -* ]]; then
                    inst="$1"; shift
                    exec "$ROOT/scripts/tests/k230-probe.sh" --instance "$inst" "$@"
                fi
                exec "$ROOT/scripts/tests/k230-probe.sh" "$@"
                ;;
            k230-ai)
                if [ $# -gt 0 ] && [[ "$1" != -* ]]; then
                    inst="$1"; shift
                    exec "$ROOT/scripts/tests/k230-ai.sh" --instance "$inst" "$@"
                fi
                exec "$ROOT/scripts/tests/k230-ai.sh" "$@"
                ;;
            k230-k4)
                if [ $# -gt 0 ] && [[ "$1" != -* ]]; then
                    inst="$1"; shift
                    exec "$ROOT/scripts/tests/k230-k4.sh" --instance "$inst" "$@"
                fi
                exec "$ROOT/scripts/tests/k230-k4.sh" "$@"
                ;;
            k230-perf-bench)
                if [ $# -gt 0 ] && [[ "$1" != -* ]]; then
                    inst="$1"; shift
                    exec "$ROOT/scripts/tests/k230-perf-bench.sh" --instance "$inst" "$@"
                fi
                exec "$ROOT/scripts/tests/k230-perf-bench.sh" "$@"
                ;;
            dpu-bench)
                if [ $# -gt 0 ] && [[ "$1" != -* ]]; then
                    inst="$1"; shift
                    exec "$ROOT/scripts/tests/dpu-bench.sh" --instance "$inst" "$@"
                fi
                exec "$ROOT/scripts/tests/dpu-bench.sh" "$@"
                ;;
            evidence)
                if [ $# -gt 0 ] && [[ "$1" != -* ]]; then
                    inst="$1"; shift
                    exec "$ROOT/scripts/tests/evidence.sh" --instance "$inst" "$@"
                fi
                exec "$ROOT/scripts/tests/evidence.sh" "$@"
                ;;
            p1-closeout)
                if [ $# -gt 0 ] && [[ "$1" != -* ]]; then
                    inst="$1"; shift
                    exec "$ROOT/scripts/tests/p1-closeout.sh" --instance "$inst" "$@"
                fi
                exec "$ROOT/scripts/tests/p1-closeout.sh" "$@"
                ;;
            a2-closeout)
                if [ $# -gt 0 ] && [[ "$1" != -* ]]; then
                    inst="$1"; shift
                    exec "$ROOT/scripts/tests/a2-closeout.sh" --instance "$inst" "$@"
                fi
                exec "$ROOT/scripts/tests/a2-closeout.sh" "$@"
                ;;
            a3-closeout)
                if [ $# -gt 0 ] && [[ "$1" != -* ]]; then
                    inst="$1"; shift
                    exec "$ROOT/scripts/tests/a3-closeout.sh" --instance "$inst" "$@"
                fi
                exec "$ROOT/scripts/tests/a3-closeout.sh" "$@"
                ;;
            a4-closeout)
                if [ $# -gt 0 ] && [[ "$1" != -* ]]; then
                    inst="$1"; shift
                    exec "$ROOT/scripts/tests/a4-closeout.sh" --instance "$inst" "$@"
                fi
                exec "$ROOT/scripts/tests/a4-closeout.sh" "$@"
                ;;
            a5-preflight)
                if [ $# -gt 0 ] && [[ "$1" != -* ]]; then
                    inst="$1"; shift
                    exec "$ROOT/scripts/tests/a5-preflight.sh" --instance "$inst" "$@"
                fi
                exec "$ROOT/scripts/tests/a5-preflight.sh" "$@"
                ;;
            boot-sequence)
                if [ $# -gt 0 ] && [[ "$1" != -* ]]; then
                    inst="$1"; shift
                    exec "$ROOT/scripts/tests/boot-sequence.sh" --instance "$inst" "$@"
                fi
                exec "$ROOT/scripts/tests/boot-sequence.sh" "$@"
                ;;
            a5-closeout)
                if [ $# -gt 0 ] && [[ "$1" != -* ]]; then
                    inst="$1"; shift
                    exec "$ROOT/scripts/tests/a5-closeout.sh" --instance "$inst" "$@"
                fi
                exec "$ROOT/scripts/tests/a5-closeout.sh" "$@"
                ;;
            sdk-release)
                if [ $# -gt 0 ] && [[ "$1" != -* ]]; then
                    inst="$1"; shift
                    exec "$ROOT/scripts/tests/sdk-release.sh" --instance "$inst" "$@"
                fi
                exec "$ROOT/scripts/tests/sdk-release.sh" "$@"
                ;;
            container)
                exec "$ROOT/scripts/tests/container.sh" "$@"
                ;;
            *)
                die "unknown test suite: $sub (expected smoke|boot|boot-matrix|smp|isa|difftest|sim|x86|hetero-soc|npu|npu-bench|dpu-bench|k230|k230-console|k230-image|k230-rtos|k230-official-rt|k230-media|k230-perf-device|k230-sharefs|k230-probe|k230-ai|k230-k4|k230-perf-bench|sdk-release|evidence|p1-closeout|a2-closeout|a3-closeout|a4-closeout|a5-preflight|boot-sequence|a5-closeout|container)"
                ;;
        esac
        ;;
    bench)
        exec "$ROOT/scripts/tests/bench.sh" "$@"
        ;;
    gc)
        exec "$ROOT/scripts/cache-gc.sh" "$@"
        ;;
    pin)
        exec "$ROOT/scripts/pin-source.sh" "$@"
        ;;
    verify-lock)
        exec "$ROOT/scripts/verify-lock.sh" "$@"
        ;;
    status)
        sub="${1:-check}"
        case "$sub" in
            check|render|accept-pins)
                exec python3 "$ROOT/scripts/status.py" "$sub" ;;
            *)
                die "unknown status command: $sub (expected check|render|accept-pins)" ;;
        esac
        ;;
    *)
        usage >&2
        die "unknown command: $cmd"
        ;;
esac
