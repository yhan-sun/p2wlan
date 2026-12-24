#!/usr/bin/env python3
"""Offline replay of the component classifier over recorded PR file lists.

Input is a JSON document with a list of PRs, each carrying files in the shape
of the GitHub pull-request files API (``status``/``filename`` plus optional
``previous_filename``)::

    {"prs": [{"number": 299, "files": [
        {"status": "modified", "filename": "docs/guide.md"},
        {"status": "renamed", "previous_filename": "client/a.rs",
         "filename": "client/daemon/src/transport/a.rs"}
    ]}]}

The replay never calls GitHub and never executes repository code. It reports,
for every PR, the mapped components/checks, any unknown paths, every full
fallback and its reason, and a completeness check: every changed path must
either be mapped by a rule or force the complete check set. A path that is
neither mapped nor part of a full fallback would be a missed check.
"""

from __future__ import annotations

import argparse
import json
import sys
from pathlib import Path
from typing import Iterable, Mapping, Sequence

sys.path.insert(0, str(Path(__file__).resolve().parent))
import classify_changes as classifier  # noqa: E402

_STATUS_MAP = {
    "added": "A",
    "removed": "D",
    "deleted": "D",
    "modified": "M",
    "changed": "M",
    "renamed": "R",
    "copied": "C",
}


def changes_from_file_entries(entries: Iterable[Mapping[str, object]]) -> list[classifier.Change]:
    changes: list[classifier.Change] = []
    for entry in entries:
        if not isinstance(entry, Mapping):
            raise classifier.ChangeParseError("file entry must be an object")
        status = entry.get("status")
        filename = entry.get("filename")
        if not isinstance(status, str) or not isinstance(filename, str):
            raise classifier.ChangeParseError("file entry needs string status and filename")
        mapped = _STATUS_MAP.get(status.lower())
        if mapped is None:
            raise classifier.ChangeParseError(f"unsupported PR file status {status!r}")
        previous = entry.get("previous_filename")
        if mapped in {"R", "C"}:
            if not isinstance(previous, str) or not previous:
                raise classifier.ChangeParseError(f"{status} entry lacks previous_filename")
            classifier._validate_path(previous)
            classifier._validate_path(filename)
            changes.append(
                classifier.Change(status=f"{mapped}100", old_path=previous, new_path=filename, path=None)
            )
        else:
            classifier._validate_path(filename)
            old_path = filename if mapped == "D" else None
            new_path = filename if mapped == "A" else None
            changes.append(
                classifier.Change(status=mapped, old_path=old_path, new_path=new_path, path=filename)
            )
    return changes


def _extract_prs(payload: object) -> list[Mapping[str, object]]:
    if isinstance(payload, list):
        prs = payload
    elif isinstance(payload, Mapping) and isinstance(payload.get("prs"), list):
        prs = payload["prs"]
    else:
        raise ValueError("history JSON must be a list or an object with a 'prs' list")
    if not all(isinstance(pr, Mapping) for pr in prs):
        raise ValueError("every PR entry must be an object")
    return prs


def replay(component_map: classifier.ComponentMap, payload: object) -> dict[str, object]:
    prs = _extract_prs(payload)
    results: list[dict[str, object]] = []
    unknown_paths: set[str] = set()
    fallback_reasons: dict[str, int] = {}
    check_counts: dict[str, int] = {}
    component_counts: dict[str, int] = {}
    missed_paths: set[str] = set()
    total_files = 0
    for pr in prs:
        number = pr.get("number")
        files = pr.get("files")
        if not isinstance(files, list):
            raise ValueError(f"PR {number!r} has no files list")
        total_files += len(files)
        try:
            changes = changes_from_file_entries(files)
            plan = classifier.classify_change_list(
                changes,
                component_map,
                base=str(pr.get("base_sha") or "") or None,
                head=str(pr.get("head_sha") or "") or None,
            )
        except classifier.ChangeParseError as error:
            plan = classifier._fallback_plan(
                component_map,
                base=str(pr.get("base_sha") or "") or None,
                head=str(pr.get("head_sha") or "") or None,
                range_mode="direct",
                reason="diff_parse_error",
                max_paths=classifier.DEFAULT_MAX_PATHS,
            )
            plan["parse_error"] = str(error)
        unknown_paths.update(plan["unknown_paths"])
        if plan["fallback"]:
            reason = str(plan["fallback_reason"])
            fallback_reasons[reason] = fallback_reasons.get(reason, 0) + 1
        for check in plan["checks"]:
            check_counts[check] = check_counts.get(check, 0) + 1
        for component in plan["components"]:
            component_counts[component] = component_counts.get(component, 0) + 1
        # Completeness: every changed path in a non-fallback plan must have a rule.
        if not plan["fallback"]:
            mapped_paths: set[str] = set()
            for item in plan["changes"]:
                for path in (item.get("old_path"), item.get("new_path"), item.get("path")):
                    if isinstance(path, str) and path:
                        mapped_paths.add(path)
            for path in plan["changed_paths"]:
                if path not in mapped_paths:
                    missed_paths.add(str(path))
            for item in plan["changes"]:
                if not item["components"]:
                    for path in (item.get("old_path"), item.get("new_path"), item.get("path")):
                        if isinstance(path, str) and path:
                            missed_paths.add(path)
        results.append(
            {
                "number": number,
                "title": pr.get("title"),
                "files": len(files),
                "fallback": plan["fallback"],
                "fallback_reason": plan["fallback_reason"],
                "unknown_paths": plan["unknown_paths"],
                "components": plan["components"],
                "checks": plan["checks"],
                "parse_error": plan.get("parse_error"),
            }
        )
    return {
        "schema": 1,
        "summary": {
            "prs": len(results),
            "files": total_files,
            "unknown_paths": sorted(unknown_paths),
            "unknown_path_count": len(unknown_paths),
            "fallbacks": dict(sorted(fallback_reasons.items())),
            "fallback_pr_count": sum(1 for r in results if r["fallback"]),
            "missed_paths": sorted(missed_paths),
            "missed_path_count": len(missed_paths),
            "check_counts": dict(sorted(check_counts.items())),
            "component_counts": dict(sorted(component_counts.items())),
        },
        "prs": results,
    }


def main(argv: Sequence[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--history", type=Path, required=True)
    parser.add_argument(
        "--map",
        type=Path,
        default=Path(__file__).resolve().with_name("component_map.json"),
    )
    parser.add_argument("--output", type=Path)
    parser.add_argument("--fail-on-unknown", action="store_true")
    args = parser.parse_args(argv)
    try:
        component_map = classifier.load_component_map(args.map)
    except classifier.ComponentMapError as error:
        print(f"replay error: {error}", file=sys.stderr)
        return 2
    try:
        payload = json.loads(args.history.read_text(encoding="utf-8"))
        report = replay(component_map, payload)
    except (OSError, UnicodeError, json.JSONDecodeError, ValueError) as error:
        print(f"replay error: {error}", file=sys.stderr)
        return 2
    rendered = json.dumps(report, ensure_ascii=False, indent=2, sort_keys=True) + "\n"
    if args.output:
        args.output.write_text(rendered, encoding="utf-8")
    else:
        sys.stdout.write(rendered)
    summary = report["summary"]
    if summary["missed_path_count"]:
        print(
            f"replay error: {summary['missed_path_count']} path(s) were neither mapped nor covered by a full fallback",
            file=sys.stderr,
        )
        return 1
    if args.fail_on_unknown and summary["unknown_path_count"]:
        print(
            f"replay error: {summary['unknown_path_count']} unknown path(s)",
            file=sys.stderr,
        )
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
