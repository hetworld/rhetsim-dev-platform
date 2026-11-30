# rhetsim-bench

An original Dhrystone/CoreMark-style integer benchmark for RhetSim guests. It
is a freestanding RV64 Linux program (no libc, no dynamic loader, no third-party
source), so it builds with the same cross compiler as the kernel and needs no
musl sysroot in CI.

## Build

```bash
scripts/build-bench.sh
```

The artifact is cached under `workspace/shared/bench/<build-id>/bench`. The
expected self-test checksum is compiled from `selftest.expected`
(`<iterations> <16-hex-checksum>`); the file is the single source of truth and
the host compares the guest's printed value against it.

Bootstrap a new checksum after changing the workload:

```bash
# 1. set the checksum to 0 and build a bootstrap binary
printf '25000 0\n' > tools/bench/selftest.expected
scripts/build-bench.sh --allow-missing-expected
# 2. stage and run it in a guest, then record the printed checksum
#    RHETSIM_BENCH_SELFTEST ok=1 checksum=<hex> iterations=25000
# 3. write '<iterations> <hex>' back and rebuild normally
scripts/build-bench.sh
```

## Run in a guest

```sh
/bench/bench selftest
/bin/busybox taskset -c 0 /bench/bench run 200000 0
```

`run <iterations> <worker_id>` prints `RHETSIM_BENCH_BEGIN` before the timed
loop and `RHETSIM_BENCH_DONE<worker_id>` after it. All workers use the same
seed and iteration count, so their checksums must match; this is the host-side
cross-hart check. The workload mixes an LCG, a table/pointer chase, 64-bit
mul/div/mod, byte copy/compare and function-pointer dispatch, and folds the
result through an FNV-style checksum so it cannot be optimized away.

## Host integration

`./run.sh bench --intbench --harts 1,2,4,8 --runs 5 --iterations 200000
[--mttcg]`:

- builds the `CONFIG_NR_CPUS=64` kernel variant and this binary;
- stages `/bench/bench` in an appended cpio
  (`scripts/build-bench-initramfs.sh`) and boots quick mode with `-smp N`;
- verifies the guest selftest and the online CPU count, runs one unrecorded
  warmup round, then medians of the timed rounds;
- pins one worker per hart with `/bin/busybox taskset -c <i>` (use `--no-pin`
  to skip);
- reports job-wall and timed-loop medians, aggregate/per-hart throughput,
  `scale_vs_1`/`loop_scale` and every `jit-stats hart=` line.

Job wall (command send to all DONE) includes one process start per worker; the
guest serializes exec/mmap for concurrent starts, so the 8-hart wall is
startup-heavy. The timed-loop window (last BEGIN to last DONE) excludes
startup but can look superlinear because process starts are staggered; use it
as a diagnostic. A persistent-worker variant would give an exact compute
throughput number. The guest `guest_ns` comes from the
shared virtual clock (MTTCG adds retired instructions to it) and is diagnostic
only. Compute timing is noisy; use medians and an idle host.

## Markers

```text
RHETSIM_BENCH_SELFTEST ok=<0|1> checksum=<16 hex> iterations=<n>
RHETSIM_BENCH_BEGIN id=<id> iterations=<n> cpu=<cpu|-1>
RHETSIM_BENCH_DONE<id> checksum=<16 hex> guest_ns=<n> iters=<n> cpu=<cpu|-1>
```

The host sends commands with the shell variable `$i` unexpanded, so the echoed
command lines never contain a marker. Each line is one `write` to reduce UART
interleaving; the parser strips `\r` and matches the marker ID at a boundary.
