#!/usr/bin/env python3
"""Read values from an instance definition (env/instances/<name>/instance.toml).

Python 3.11+ uses the standard-library tomllib. On Python 3.8-3.10 the file only
needs `[section]` headers, comments and `key = "value"` lines, which the small
fallback parser below handles; arrays and booleans are ignored.
"""
import argparse
import re
import sys
from pathlib import Path

try:
    import tomllib  # Python 3.11+
except ModuleNotFoundError:  # pragma: no cover - used on Python 3.10 hosts
    tomllib = None

_SECTION = re.compile(r"^\s*\[([^\[\]]+)\]\s*(?:#.*)?$")
_STRING_KV = re.compile(r'^\s*([A-Za-z0-9_.-]+)\s*=\s*"([^"]*)"\s*(?:#.*)?$')


def load(path: Path) -> dict:
    if tomllib is not None:
        with path.open("rb") as f:
            return tomllib.load(f)
    data = {}
    section = data
    for raw in path.read_text(encoding="utf-8").splitlines():
        m = _SECTION.match(raw)
        if m:
            section = data.setdefault(m.group(1).strip(), {})
            continue
        m = _STRING_KV.match(raw)
        if m:
            section[m.group(1)] = m.group(2)
    return data


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--file", required=True)
    ap.add_argument("--default", default="")
    ap.add_argument("section")
    ap.add_argument("key")
    ns = ap.parse_args()

    path = Path(ns.file)
    if not path.is_file():
        print(ns.default)
        return 0

    try:
        data = load(path)
    except (OSError, ValueError) as exc:
        print(f"instance config: {exc}", file=sys.stderr)
        return 2

    print(data.get(ns.section, {}).get(ns.key, ns.default))
    return 0


if __name__ == "__main__":
    sys.exit(main())
