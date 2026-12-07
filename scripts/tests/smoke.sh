#!/usr/bin/env bash
# Repository smoke test: syntax, required files, version manifest parsing.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# shellcheck source=scripts/lib/common.sh
source "$ROOT/scripts/lib/common.sh"

fail=0
check_file() { [ -f "$ROOT/$1" ] || { echo "MISSING file: $1"; fail=1; }; }

while IFS= read -r script; do
    bash -n "$script" || { echo "SYNTAX error: ${script#$ROOT/}"; fail=1; }
done < <(find "$ROOT/scripts" "$ROOT/tools" -name '*.sh' -type f; echo "$ROOT/run.sh")

for f in \
    CLAUDE.md Makefile run.sh .gitignore \
    env/versions.toml env/sdk.toml env/host-deps.toml \
    docs/status.json scripts/status.py \
    env/instances/riscv-virt/instance.toml \
    env/instances/riscv-virt/platform.toml \
    env/configs/linux/fragments/smp-8hart.config \
    scripts/build-smp-kernel.sh \
    scripts/tests/smp-boot.sh \
    tools/bench/rhetsim-bench.c \
    tools/bench/start.S \
    tools/bench/selftest.expected \
    tools/bench/README.md \
    scripts/build-bench.sh \
    scripts/build-bench-initramfs.sh \
    scripts/build-hetero-driver.sh \
    software/README.md \
    software/hetero/firmware/hetero.bin \
    software/hetero/guest/Makefile \
    software/hetero/guest/hetero_pci.c \
    scripts/build-inner-os.sh \
    tools/inner-os/inner.dts \
    tools/inner-os/m5d-service.c \
    tools/inner-os/m5d-init.sh \
    scripts/tests/x86-smoke.sh \
    .claude/skills/bootstrap/SKILL.md \
    .claude/skills/build/SKILL.md \
    .claude/skills/run-debug/SKILL.md \
    .claude/skills/release/SKILL.md \
    .claude/skills/memory-sync/SKILL.md \
    docs/memory/MEMORY.md \
    scripts/package-rhetsim-release.sh \
    scripts/package-sdk-env.sh \
    scripts/tests/sdk-release.sh \
    scripts/lib/verify_release_manifest.py; do
    check_file "$f"
done

if ! python3 "$ROOT/scripts/lib/versions.py" list | grep -q '^rhetsim|'; then
    echo "versions.toml: rhetsim component not parsed"
    fail=1
fi

if [ "$(python3 "$ROOT/scripts/lib/instance.py" \
    --file "$ROOT/env/instances/riscv-virt/instance.toml" \
    platform profile)" != "custom" ]; then
    echo "instance.toml: platform profile not parsed"
    fail=1
fi

if ! (cd "$ROOT" && ./run.sh help >/dev/null); then
    echo "./run.sh help failed"
    fail=1
fi

if ! (cd "$ROOT" && make help >/dev/null); then
    echo "make help failed"
    fail=1
fi

if ! (cd "$ROOT" && ./run.sh status check); then
    echo "status check failed"
    fail=1
fi

if [ "$fail" -ne 0 ]; then
    die "smoke test failed"
fi
log "smoke test passed"
