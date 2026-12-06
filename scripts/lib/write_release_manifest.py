#!/usr/bin/env python3
"""Write manifest.json for a RhetSim release asset.

Kinds:
  cli  rhetsim-cli-<version>-<arch>: simulator binary + metadata.
  env  rhetsim-sdk-env-<version>: env definitions, build scripts, per-instance
       config digests and external-resource references/checksums.

The manifest lists every regular file in the package except itself. Instance
resources are published as references plus SHA-256/size, never embedded.
"""
import argparse
import configparser
import hashlib
import json
import platform
import subprocess
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import instance  # noqa: E402  (sibling helper)


def sha256(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as handle:
        for chunk in iter(lambda: handle.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def tree_sha256(root: Path) -> str:
    """Deterministic digest of a directory tree (paths + file hashes)."""
    digest = hashlib.sha256()
    for path in sorted(p for p in root.rglob("*") if p.is_file()):
        digest.update(path.relative_to(root).as_posix().encode())
        digest.update(b"\0")
        digest.update(bytes.fromhex(sha256(path)))
        digest.update(b"\n")
    return digest.hexdigest()


def artifacts(root: Path, manifest_path: Path) -> list:
    entries = []
    for path in sorted(root.rglob("*")):
        if not path.is_file() or path == manifest_path:
            continue
        entries.append(
            {
                "path": path.relative_to(root).as_posix(),
                "sha256": sha256(path),
                "size": path.stat().st_size,
            }
        )
    return entries


def load_versions(path: Path) -> dict:
    parser = configparser.ConfigParser(interpolation=None)
    parser.read(path, encoding="utf-8")
    components = {}
    for section in parser.sections():
        if not section.startswith("components."):
            continue
        name = section.split(".", 1)[1]
        components[name] = {
            key: value.strip().strip('"').strip("'")
            for key, value in parser.items(section)
        }
    return components


def glibc_version() -> str:
    try:
        out = subprocess.check_output(
            ["ldd", "--version"], text=True, stderr=subprocess.STDOUT
        )
        return out.splitlines()[0].strip()
    except (OSError, subprocess.CalledProcessError):
        return "unknown"


def ldd_dependencies(binary: Path) -> list:
    try:
        out = subprocess.check_output(
            ["ldd", str(binary)], text=True, stderr=subprocess.STDOUT
        )
    except (OSError, subprocess.CalledProcessError):
        return []
    deps = []
    for line in out.splitlines():
        line = line.strip()
        if "=>" in line:
            name = line.split("=>", 1)[0].strip()
        elif line.startswith("/"):
            name = line.split(" (", 1)[0].strip()
        else:
            continue
        deps.append(Path(name).name)
    return sorted(set(deps))


def walk_strings(value, prefix=""):
    """Yield (dotted_key, string) for string values in a nested TOML dict."""
    if isinstance(value, dict):
        for key, item in value.items():
            child = f"{prefix}.{key}" if prefix else key
            yield from walk_strings(item, child)
    elif isinstance(value, list):
        for index, item in enumerate(value):
            yield from walk_strings(item, f"{prefix}[{index}]")
    elif isinstance(value, str):
        yield prefix, value


def instance_entry(inst_dir: Path) -> dict:
    definition = inst_dir / "instance.toml"
    data = instance.load(definition)
    profile = data.get("platform", {}).get("profile", "custom")
    resources = []
    for key, value in walk_strings(data):
        if not value.startswith("/"):
            continue
        if key.rsplit(".", 1)[-1] not in ("image", "firmware", "kernel", "initrd"):
            continue
        path = Path(value)
        entry = {"key": key, "path": value, "exists": path.is_file()}
        if entry["exists"]:
            entry["size"] = path.stat().st_size
            entry["sha256"] = sha256(path)
        else:
            entry["size"] = None
            entry["sha256"] = None
        resources.append(entry)
    return {
        "platform_profile": profile,
        "config_sha256": tree_sha256(inst_dir),
        "resources": resources,
    }


def build_cli(args, root: Path, manifest_path: Path) -> dict:
    binary = root / "rhetsim-cli"
    if not binary.is_file():
        raise SystemExit(f"missing {binary}")
    return {
        "schema_version": 1,
        "name": "rhetsim-cli",
        "version": args.version,
        "created": args.created,
        "source_date_epoch": args.source_date_epoch,
        "commit": args.commit,
        "build_id": args.build_id,
        "host": {
            "arch": platform.machine(),
            "glibc": glibc_version(),
            "runtime_dependencies": ldd_dependencies(binary),
        },
        "artifacts": artifacts(root, manifest_path),
        "license": args.license,
        "copyright": "Copyright 2026 OpenFunTech",
        "community": "HetWorld (https://github.com/hetworld)",
        "source": {"url": args.source_url, "ref": args.commit},
    }


def build_env(args, root: Path, manifest_path: Path) -> dict:
    instances_root = Path(args.instances_root)
    instances = {}
    for inst_dir in sorted(p for p in instances_root.iterdir() if p.is_dir()):
        if (inst_dir / "instance.toml").is_file():
            instances[inst_dir.name] = instance_entry(inst_dir)
    components = load_versions(Path(args.versions))
    return {
        "schema_version": 1,
        "name": "rhetsim-sdk-env",
        "version": args.version,
        "created": args.created,
        "source_date_epoch": args.source_date_epoch,
        "dev_platform_commit": args.commit,
        "components": components,
        "instances": instances,
        "artifacts": artifacts(root, manifest_path),
        "licenses": {
            "rhetsim": "Apache-2.0",
            "linux": "GPL-2.0-only",
            "opensbi": "BSD-2-Clause",
            "busybox": "GPL-2.0-only",
            "musl": "MIT",
        },
        "copyright": "Copyright 2026 OpenFunTech",
        "community": "HetWorld (https://github.com/hetworld)",
        "source_availability": (
            "Component sources and exact refs are listed in components. "
            "Each instance records the external resources it needs by "
            "reference and SHA-256; images and firmware are not bundled. "
            f"Produced from rhetsim-dev-platform commit {args.commit}."
        ),
    }


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--kind", choices=("cli", "env"), required=True)
    parser.add_argument("--root", required=True)
    parser.add_argument("--output")
    parser.add_argument("--version", required=True)
    parser.add_argument("--created", required=True)
    parser.add_argument("--source-date-epoch", type=int, required=True)
    parser.add_argument("--commit", required=True)
    parser.add_argument("--build-id", default="")
    parser.add_argument("--license", default="Apache-2.0")
    parser.add_argument("--source-url", default="https://github.com/hetworld/rhetsim")
    parser.add_argument("--instances-root", default="")
    parser.add_argument("--versions", default="")
    args = parser.parse_args()

    root = Path(args.root).resolve()
    manifest_path = Path(args.output) if args.output else root / "manifest.json"
    if args.kind == "cli":
        payload = build_cli(args, root, manifest_path)
    else:
        if not args.instances_root or not args.versions:
            raise SystemExit("env manifests require --instances-root and --versions")
        payload = build_env(args, root, manifest_path)
    manifest_path.write_text(json.dumps(payload, indent=2, sort_keys=True) + "\n")
    print(manifest_path)
    return 0


if __name__ == "__main__":
    sys.exit(main())
