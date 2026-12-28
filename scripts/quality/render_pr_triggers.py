#!/usr/bin/env python3
"""Render exact PR path filters for check-owner workflows from component_map.json.

Why this shape:
- GitHub evaluates static path filters before any job can run, so a fallback
  path (unknown file/dir, contracts/** full-required) must not be ignored by
  any workflow.
- Every workflow owns a set of checks.  Classifier rules are first-match in
  order; ``paths-ignore`` patterns are evaluated last-match-wins, so emitting
  every rule's patterns in reverse classifier order produces a path filter
  equivalent to the classifier's check selection.  Rules whose components own
  one of the workflow's checks are negated (re-included); disjoint rules are
  ignored.  Paths matching no rule (full fallback) match no ignore pattern and
  therefore trigger every workflow.
- Pure docs/UI/Go/admin/workflow paths keep their narrow targets because the
  matching disjoint rules are ignored.

PR triggers normally use GitHub's default pull_request activity types.
Explicit ``types:`` lines are preserved for workflows that intentionally add
``ready_for_review`` (Draft deferral / Ready continuation); full-matrix runs
stay coordinated by the separate controlled ``ci-full.yml`` entry.
"""

from __future__ import annotations

import json
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
MAP_PATH = ROOT / "scripts/quality/component_map.json"
WORKFLOWS = ROOT / ".github" / "workflows"


def _rule_checks(raw, rule):
    checks = set()
    for component in rule["components"]:
        checks.update(raw["components"][component]["checks"])
    return checks


def check_owners(raw):
    owners = {}
    for check, metadata in raw["checks"].items():
        owners.setdefault(metadata["workflow"], set()).add(check)
    return owners


def trigger_patterns(workflow_name, raw=None):
    """Return ordered paths-ignore entries for one check-owner workflow."""
    if raw is None:
        raw = json.loads(MAP_PATH.read_text(encoding="utf-8"))
    owners = check_owners(raw)
    if workflow_name not in owners:
        raise ValueError(f"{workflow_name!r} owns no classified check")
    owned = owners[workflow_name]
    entries = []
    for rule in reversed(raw["rules"]):
        needed = bool(_rule_checks(raw, rule) & owned)
        prefix = "!" if needed else ""
        for pattern in rule["patterns"]:
            entries.append(prefix + pattern)
    if len(entries) != len(set(entries)):
        raise ValueError(f"duplicate trigger patterns for {workflow_name!r}")
    return entries


def _inline_list(entries):
    # Patterns in this map contain no single quotes; validate before rendering.
    for entry in entries:
        if "'" in entry or "," in entry or "\n" in entry:
            raise ValueError(f"unsupported character in trigger pattern: {entry!r}")
    return "[" + ", ".join(f"'{entry}'" for entry in entries) + "]"


def _workflow_name(text):
    match = re.search(r"(?m)^name: (.+)$", text)
    if match is None:
        raise ValueError("workflow name missing")
    return match.group(1)


def render_text(text, workflow_name, entries):
    """Rewrite the pull_request filter and ci:full labeled subscription."""
    on_match = re.search(r"(?ms)^on:\n(.*?)(?=^[A-Za-z_][\w-]*:|\Z)", text)
    if on_match is None:
        raise ValueError(f"{workflow_name}: no block-style on section")
    on_block = on_match.group(1)
    pr_match = re.search(r"(?m)^  pull_request:[ \t]*$", on_block)
    if pr_match is None:
        raise ValueError(f"{workflow_name}: no block-style pull_request event")
    rest = on_block[pr_match.end():]
    end = re.search(r"(?m)^  [A-Za-z_][\w-]*:", rest)
    pr_block = rest[:end.start()] if end else rest
    tail = rest[end.start():] if end else ""
    lines = [line for line in pr_block.splitlines() if line.strip()]
    kept = []
    index = 0
    has_types = False
    while index < len(lines):
        line = lines[index]
        if re.fullmatch(r"    (?:paths|paths-ignore):.*", line):
            index += 1
            while index < len(lines) and lines[index].startswith("      "):
                index += 1
            continue
        if re.match(r"    types:", line):
            # Preserve explicitly configured activity types (for example
            # ready_for_review on Draft continuation workflows); workflows
            # without an explicit types line keep GitHub PR defaults.
            has_types = True
            kept.append(line)
            index += 1
            continue
        kept.append(line)
        index += 1
    if not any(re.match(r"    branches:", line) for line in kept):
        raise ValueError(f"{workflow_name}: pull_request branches missing")
    kept.append(f"    paths-ignore: {_inline_list(entries)}")
    new_pr = "\n".join(kept) + "\n"
    new_on = on_block[:pr_match.end()] + "\n" + new_pr + tail
    return text[:on_match.start()] + "on:\n" + new_on + text[on_match.end():]


def render_all(check=False):
    raw = json.loads(MAP_PATH.read_text(encoding="utf-8"))
    owners = check_owners(raw)
    changed = []
    for path in sorted(WORKFLOWS.glob("*.yml")):
        text = path.read_text(encoding="utf-8")
        name = _workflow_name(text)
        if name == "Repository Policy":
            continue
        if name not in owners:
            continue
        entries = trigger_patterns(name, raw)
        rendered = render_text(text, name, entries)
        if rendered != text:
            if check:
                changed.append(str(path.relative_to(ROOT)))
            else:
                path.write_text(rendered, encoding="utf-8")
    return changed


def main(argv):
    check = "--check" in argv
    changed = render_all(check=check)
    if check and changed:
        print("PR triggers are stale; run scripts/quality/render_pr_triggers.py:", file=sys.stderr)
        for item in changed:
            print(f"- {item}", file=sys.stderr)
        return 1
    if changed:
        print(f"updated {len(changed)} workflow(s): " + ", ".join(changed))
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
