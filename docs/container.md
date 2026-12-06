# Container image

`containers/Containerfile` builds a stable Ubuntu 22.04 host for building,
running and testing the platform and for consuming the SDK env. It removes the
host-specific setup that previously lived in local notes:

- `libslirp-dev` and `libglib2.0-dev` from apt, so no user-local
  `/tmp/libslirp-prefix` or `PKG_CONFIG_PATH` override;
- `device-tree-compiler`, flex/bison, libssl/libelf and the RISC-V
  cross toolchain for OpenSBI/Linux/K230 builds;
- a pinned Rust toolchain with `rustfmt` and `clippy`;
- tmux, shellcheck, scons and the Spike build dependencies.

The image contains no repository checkout, credentials, proprietary guest
images or firmware. It also does not include the optional soft-float musl
toolchain: without `workspace/shared/toolchain` (or `NPU_CC`) the default
build skips the NPU initramfs overlay with a warning, and the NPU tests still
require building `tools/toolchain`. Mount the repository and fetch resources
at run time.

## Build

```bash
./run.sh container build
# equivalent:
./scripts/container-build.sh --tag rhetsim-dev-platform:local
```

- Runtime: `docker` or `podman` on `PATH`, or `CONTAINER_RUNTIME=<cmd>`.
- The container user defaults to the invoking uid/gid so bind-mounted
  `workspace/` files stay writable. Override with `--uid/--gid/--user-name`.
- Rust is pinned (`--rust-toolchain`, default `1.100.1`); keep it aligned with
  the verified host when updating the image.
- `.dockerignore` keeps `repos/`, `workspace/` and `.git/` out of the build
  context. The image is built from apt/rustup only.

## Run

```bash
./run.sh container                 # shell, repo mounted at
                                   # /workspaces/rhetsim-dev-platform
./run.sh container --kvm           # pass /dev/kvm through for x86 instances
./run.sh container -- ./run.sh check-host
```

The SSH agent socket is forwarded when `SSH_AUTH_SOCK` is set. `--kvm` adds
`--device /dev/kvm` and joins the host kvm group, which the x86 KVM instances
and tests need.

## Smoke gate

```bash
./run.sh test container
./run.sh test container --no-build --image rhetsim-dev-platform:local
./run.sh test container --with-build
```

The gate builds the image and verifies inside it:

- `./run.sh check-host --quiet` passes with no `PKG_CONFIG_PATH`;
- `rustc`, `cargo`, `rustfmt` and `clippy`;
- `pkg-config --modversion slirp`, `dtc`, `tmux` and the glibc version;
- optionally (`--with-build`) `./run.sh build riscv-virt`, which requires a
  fetched `repos/` and a writable workspace.

Without docker/podman the gate prints `skip` and exits 0. Evidence is kept in
`workspace/logs/container-test.log`.

## Devcontainer

VS Code/Codespaces uses `.devcontainer/devcontainer.json`: it builds the same
image, mounts the checkout, updates the remote user uid to the host and, when
no SSH agent is present, rewrites GitHub SSH URLs to HTTPS so `./run.sh fetch`
works tokenlessly. KVM is not passed by default because Docker Desktop hosts
have no `/dev/kvm`; on Linux add `"runArgs": ["--device=/dev/kvm"]` if needed.

## CI

`.github/workflows/container.yml` builds the image with Buildx and runs the
smoke gate on push and pull request. On `main` it also publishes
`ghcr.io/hetworld/rhetsim-dev-platform:latest` and `:sha-<short>` using the
run's `GITHUB_TOKEN` (`packages: write`).

Make the GHCR package public (GitHub → package settings → visibility) if
consumers should pull it without credentials; same-repository workflows can
authenticate with `GITHUB_TOKEN` for private packages. CI jobs that need the
full build stack can use the image as their job container; add
`options: --user root` if the job must write the mounted checkout.

`boot-matrix` and `mttcg` now run in this image (root user, `GITHUB_TOKEN`
credentials) and no longer install apt packages or rustup per run. The image
is private by default, so pull requests from forks cannot pull it until the
package is made public; same-repository pushes and PRs can.

## Version contract

- Base `ubuntu:22.04` (glibc 2.35). Binaries built in the image require
  glibc >= 2.35; this is the intended release/CI baseline.
- Rust `1.100.1` with rustfmt/clippy; bump it here and in the devcontainer
  together.
- Rebuild with `--no-cache` after base or toolchain changes and record the
  image digest in release evidence.

## Limits

- Proprietary instance resources (the K230 SD image, x86 distro images/OVMF)
  are not bundled; fetch them as on a normal host.
- The build needs network access (apt, rustup); `./run.sh fetch` also needs
  network or a populated `repos/` cache.
- The image does not publish releases and carries no GitHub credentials.
