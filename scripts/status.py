#!/usr/bin/env python3
"""Single source of truth for repository status.

`docs/status.json` is the only hand-edited status document.  `render` writes
the marked blocks in README.md, docs/roadmap.md and docs/memory/current-plan.md;
`check` fails when a block is stale or when env/versions.toml pins changed since
the last status review.  The check runs in the repository smoke test and in the
P1 closeout gate, so status cannot drift silently.
"""
import argparse
import difflib
import json
import sys
from datetime import date
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "scripts" / "lib"))

import versions  # noqa: E402  (repo helper, stdlib only)

STATUS_FILE = ROOT / "docs" / "status.json"
VERSIONS_FILE = ROOT / "env" / "versions.toml"
TARGETS = [
    Path("README.md"),
    Path("docs/roadmap.md"),
    Path("docs/memory/current-plan.md"),
]
BEGIN_PREFIX = "<!-- status:begin"
END_PREFIX = "<!-- status:end"
ALLOWED_PHASE_STATUS = {"Done", "In progress", "Partial", "Planned"}
REQUIRED_KEYS = {"schema", "updated", "release", "platform", "phases", "pinned"}


def fail(message: str) -> "None":
    print(f"status: {message}", file=sys.stderr)
    raise SystemExit(1)


def load_status() -> dict:
    try:
        data = json.loads(STATUS_FILE.read_text(encoding="utf-8"))
    except FileNotFoundError:
        fail(f"missing {STATUS_FILE.relative_to(ROOT)}")
    except json.JSONDecodeError as exc:
        fail(f"{STATUS_FILE.relative_to(ROOT)} is not valid JSON: {exc}")
    missing = REQUIRED_KEYS - set(data)
    if missing:
        fail(f"status.json is missing keys: {', '.join(sorted(missing))}")
    if data["schema"] != 1:
        fail(f"unsupported status schema: {data['schema']}")
    try:
        date.fromisoformat(data["updated"])
    except (TypeError, ValueError):
        fail(f"status.json updated is not an ISO date: {data['updated']!r}")
    if not str(data["release"].get("tag", "")).startswith("v"):
        fail("status.json release.tag must start with 'v'")
    phases = data["phases"]
    if not phases:
        fail("status.json has no phases")
    ids = [phase.get("id") for phase in phases]
    if len(set(ids)) != len(ids):
        fail("status.json phase ids are not unique")
    for phase in phases:
        if not phase.get("id") or not phase.get("goal"):
            fail("status.json phase entries need id and goal")
        if phase.get("status") not in ALLOWED_PHASE_STATUS:
            fail(f"phase {phase['id']} has unknown status {phase.get('status')!r}")
    return data


def short_ref(ref: str) -> str:
    return ref[:12]


def _words_keeping_code_spans(text: str) -> list:
    """Split on spaces but never split an inline `code span` or a URL."""
    words = []
    buffer = []
    in_code = False
    for token in text.split(" "):
        buffer.append(token)
        if token.count("`") % 2 == 1:
            in_code = not in_code
        if not in_code:
            words.append(" ".join(buffer))
            buffer = []
    if buffer:
        words.append(" ".join(buffer))
    return words


def wrap_quote(text: str, width: int = 78) -> list:
    """Greedy-wrap prose into Markdown blockquote lines."""
    if not text:
        return [">"]
    lines = []
    current = ""
    for word in _words_keeping_code_spans(text):
        if not current:
            current = word
        elif len(current) + 1 + len(word) <= width - 2:
            current += " " + word
        else:
            lines.append(f"> {current}")
            current = word
    if current:
        lines.append(f"> {current}")
    return lines


def wrap_paragraphs(paragraphs: list) -> list:
    lines = []
    for index, paragraph in enumerate(paragraphs):
        if index:
            lines.append(">")
        lines.extend(wrap_quote(paragraph))
    return lines


def render_readme(status: dict) -> list:
    pinned = status["pinned"]["rhetsim"]
    return wrap_paragraphs([
        f"**Status: {status['platform']['headline']}.** "
        f"{status['platform']['summary']}",
        f"**Current focus: {status['platform']['focus_title']}.** "
        f"{status['platform']['focus']}",
        f"Platform release `{status['release']['tag']}`; pinned simulator "
        f"`{short_ref(pinned)}`; status updated {status['updated']}.",
    ])


def render_roadmap(status: dict) -> list:
    pinned = status["pinned"]["rhetsim"]
    lines = wrap_paragraphs([
        f"Current focus: {status['platform']['roadmap_focus']}",
        f"Platform release `{status['release']['tag']}`; pinned simulator "
        f"`{short_ref(pinned)}`; status updated {status['updated']}.",
    ])
    lines.append("")
    lines.append("| Phase | Status | Goal |")
    lines.append("|---|---|---|")
    for phase in status["phases"]:
        lines.append(f"| {phase['id']} | {phase['status']} | {phase['goal']} |")
    return lines


def render_current_plan(status: dict) -> list:
    pinned = status["pinned"]["rhetsim"]
    return wrap_paragraphs([
        f"**Status snapshot (generated).** Platform release "
        f"`{status['release']['tag']}` · simulator pinned "
        f"`{short_ref(pinned)}` · updated {status['updated']}. "
        f"Current focus: {status['platform']['focus_title']}.",
        "Source of truth: `docs/status.json`; rendered by "
        "`./run.sh status render` into `README.md` and `docs/roadmap.md`.",
    ])


RENDERERS = {
    Path("README.md"): render_readme,
    Path("docs/roadmap.md"): render_roadmap,
    Path("docs/memory/current-plan.md"): render_current_plan,
}


def find_block(path: Path, lines: list) -> tuple:
    starts = [i for i, line in enumerate(lines) if line.startswith(BEGIN_PREFIX)]
    ends = [i for i, line in enumerate(lines) if line.startswith(END_PREFIX)]
    if len(starts) != 1 or len(ends) != 1:
        fail(
            f"{path}: expected exactly one '{BEGIN_PREFIX} ...' and one "
            f"'{END_PREFIX}' marker; add the generated status block first"
        )
    if starts[0] >= ends[0]:
        fail(f"{path}: status:end marker appears before status:begin")
    return starts[0], ends[0]


def read_block(path: Path) -> list:
    lines = path.read_text(encoding="utf-8").splitlines()
    start, end = find_block(path, lines)
    return lines[start + 1:end]


def write_block(path: Path, body: list) -> None:
    lines = path.read_text(encoding="utf-8").splitlines()
    start, end = find_block(path, lines)
    updated = lines[:start + 1] + body + lines[end:]
    path.write_text("\n".join(updated) + "\n", encoding="utf-8")


def check_pins(status: dict) -> list:
    try:
        components = versions.load(VERSIONS_FILE)
    except FileNotFoundError:
        fail(f"missing {VERSIONS_FILE.relative_to(ROOT)}")
    reviewed = status["pinned"]
    problems = []
    for name in sorted(set(components) | set(reviewed)):
        if name not in reviewed:
            problems.append(f"{name}: not recorded in docs/status.json")
        elif name not in components:
            problems.append(f"{name}: recorded in docs/status.json but no longer pinned")
        else:
            current = components[name].get("ref", "")
            if current != reviewed[name]:
                problems.append(
                    f"{name}: reviewed {short_ref(reviewed[name])} -> "
                    f"env/versions.toml {short_ref(current)}"
                )
    if problems:
        fail(
            "component pins changed since the last status review:\n  "
            + "\n  ".join(problems)
            + "\nReview the roadmap/README status, then run "
            "`./run.sh status accept-pins`."
        )
    return sorted(components)


def cmd_check(_args) -> int:
    status = load_status()
    components = check_pins(status)
    stale = []
    for target in TARGETS:
        path = ROOT / target
        if not path.exists():
            stale.append(f"{target}: missing")
            continue
        current = read_block(path)
        expected = RENDERERS[target](status)
        if current != expected:
            diff = difflib.unified_diff(
                current,
                expected,
                fromfile=f"{target} (current)",
                tofile=f"{target} (docs/status.json)",
                lineterm="",
                n=2,
            )
            stale.append("\n".join(list(diff)[:80]))
    if stale:
        print("status: generated blocks are stale:", file=sys.stderr)
        for item in stale:
            print(item, file=sys.stderr)
        print("run `./run.sh status render` to regenerate them", file=sys.stderr)
        return 1
    print(
        f"status: ok ({len(TARGETS)} generated blocks, "
        f"{len(components)} reviewed pins, {status['release']['tag']})"
    )
    return 0


def cmd_render(_args) -> int:
    status = load_status()
    for target in TARGETS:
        path = ROOT / target
        if not path.exists():
            fail(f"{target}: missing")
        write_block(path, RENDERERS[target](status))
        print(f"status: rendered {target}")
    return 0


def cmd_accept_pins(_args) -> int:
    status = load_status()
    components = versions.load(VERSIONS_FILE)
    status["pinned"] = {
        name: component.get("ref", "")
        for name, component in sorted(components.items())
    }
    status["updated"] = date.today().isoformat()
    STATUS_FILE.write_text(
        json.dumps(status, indent=2, ensure_ascii=False) + "\n",
        encoding="utf-8",
    )
    print(f"status: recorded {len(components)} pins, updated {status['updated']}")
    return cmd_render([])


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("action", choices=["check", "render", "accept-pins"])
    args = parser.parse_args()
    return {
        "check": cmd_check,
        "render": cmd_render,
        "accept-pins": cmd_accept_pins,
    }[args.action](args)


if __name__ == "__main__":
    sys.exit(main())
