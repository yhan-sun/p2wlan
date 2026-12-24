#!/usr/bin/env python3
"""Classify a commit/PR change set into P2WLAN CI components and checks.

The classifier is deliberately dependency-free (standard library only) and
fail-closed:

* The single path -> component -> check mapping lives in
  ``component_map.json`` and is validated before any path is classified.
* Rules are evaluated first-match in declared order, so more specific paths
  must be declared before broader directory rules.
* A path with no rule is an unknown path and the whole plan falls back to the
  complete check set (``fallback=true``).
* Rules that change classification/gate behaviour or other shared contracts
  map to ``full_required`` and also fall back to the complete check set.
* Missing/invalid base/head, an empty or truncated diff, a git failure, or an
  unparsable ``--name-status`` stream fall back to the complete check set.
* Mixed changes, added/deleted files, and renames union the checks of both
  the pre-rename and post-rename paths.
* Only a broken map (or invalid CLI usage) exits non-zero: without a valid map
  no safe fallback can be constructed, so callers must block rather than
  guess.

``always_checks`` (currently ``policy``: AGENTS.md low-cost checks, repository
contracts, quality/security policy tests) are included in every plan.
"""

from __future__ import annotations

import argparse
import json
import re
import subprocess
import sys
from dataclasses import dataclass
from pathlib import Path
from typing import Iterable, Mapping, Sequence

SCHEMA_VERSION = 1
DEFAULT_MAX_PATHS = 5000
ZERO_SHA = "0" * 40
_COMMIT_REF_RE = re.compile(r"^[A-Za-z0-9._/@+\-]{1,200}$")
_SEGMENT_RE = re.compile(r"^[^/]+(?:/[^/]+)*$")
_SINGLE_CHARS = set("ABCDMTUX")


class ComponentMapError(ValueError):
    """The mapping file itself is unusable; classification must block."""


class ChangeParseError(ValueError):
    """The git diff stream cannot be interpreted safely."""


@dataclass(frozen=True)
class Rule:
    rule_id: str
    matcher: object
    components: tuple[str, ...]
    pattern: str


@dataclass(frozen=True)
class Change:
    status: str
    old_path: str | None
    new_path: str | None
    path: str | None

    def paths(self) -> tuple[str, ...]:
        values = []
        if self.old_path:
            values.append(self.old_path)
        if self.new_path and self.new_path != self.old_path:
            values.append(self.new_path)
        if self.path and self.path not in values:
            values.append(self.path)
        return tuple(values)


@dataclass(frozen=True)
class ComponentMap:
    always_checks: tuple[str, ...]
    checks: tuple[str, ...]
    components: Mapping[str, tuple[str, ...]]
    rules: tuple[Rule, ...]

    def all_checks(self) -> list[str]:
        return sorted(self.checks)


def _fail(message: str) -> ComponentMapError:
    return ComponentMapError(message)


def _compile_pattern(pattern: str) -> tuple[str, object, str]:
    """Compile the small supported pattern language.

    Supported: literal paths, ``*`` within one path segment, and a trailing
    ``/**`` recursive directory prefix. Anything else is rejected so the map
    cannot silently rely on shell/gitignore expansion differences.
    """

    if not isinstance(pattern, str) or not pattern:
        raise _fail("pattern must be a non-empty string")
    if pattern.startswith("/") or "\\" in pattern or "\x00" in pattern:
        raise _fail(f"unsupported or unsafe pattern: {pattern!r}")
    if pattern.endswith("/**"):
        prefix = pattern[:-3]
        if not prefix or prefix.endswith("/") or "**" in prefix:
            raise _fail(f"unsupported recursive pattern: {pattern!r}")
        if not _SEGMENT_RE.fullmatch(prefix):
            raise _fail(f"unsupported recursive pattern: {pattern!r}")
        if any(ch in prefix for ch in "?[]{}!"):
            raise _fail(f"unsupported glob character in pattern: {pattern!r}")
        segment_re = "^" + "".join(
            "[^/]*" if ch == "*" else re.escape(ch) for ch in prefix
        ) + "/"
        rx = re.compile(segment_re)
        return pattern, (lambda value, rx=rx: rx.match(value) is not None), pattern
    if "**" in pattern:
        raise _fail(f"only a trailing /** is supported: {pattern!r}")
    if not _SEGMENT_RE.fullmatch(pattern):
        raise _fail(f"pattern must be a repo-relative path: {pattern!r}")
    if any(ch in pattern for ch in "?[]{}!"):
        raise _fail(f"unsupported glob character in pattern: {pattern!r}")
    if "*" in pattern:
        segments = pattern.split("/")
        if "*" in "/".join(segments[:-1]) or pattern.count("*") != 1:
            raise _fail(f"only one wildcard is supported, in the final segment: {pattern!r}")
        rx = re.compile(
            "^"
            + "".join("[^/]*" if ch == "*" else re.escape(ch) for ch in pattern)
            + "$"
        )
        return pattern, (lambda value, rx=rx: rx.fullmatch(value) is not None), pattern
    return pattern, (lambda value, literal=pattern: value == literal), pattern


def load_component_map(path: Path | str) -> ComponentMap:
    path = Path(path)
    try:
        raw = json.loads(path.read_text(encoding="utf-8"))
    except OSError as error:
        raise _fail(f"cannot read component map {path}: {error}") from error
    except (UnicodeError, json.JSONDecodeError) as error:
        raise _fail(f"invalid component map JSON {path}: {error}") from error
    if not isinstance(raw, dict):
        raise _fail("component map root must be an object")
    if raw.get("schema") != SCHEMA_VERSION:
        raise _fail(f"unsupported component map schema: {raw.get('schema')!r}")

    checks_raw = raw.get("checks")
    if not isinstance(checks_raw, dict) or not checks_raw:
        raise _fail("component map needs a non-empty checks object")
    checks: list[str] = []
    for name, meta in checks_raw.items():
        if not isinstance(name, str) or not name or not re.fullmatch(r"[a-z0-9_]+", name):
            raise _fail(f"invalid check id: {name!r}")
        if not isinstance(meta, dict) or not isinstance(meta.get("description"), str) or not meta["description"]:
            raise _fail(f"check {name!r} needs a description")
        owner = meta.get("workflow")
        if not isinstance(owner, str) or not owner:
            raise _fail(f"check {name!r} needs an owning workflow")
        checks.append(name)
    if len(checks) != len(set(checks)):
        raise _fail("duplicate check id")

    always_raw = raw.get("always_checks")
    if not isinstance(always_raw, list) or not all(isinstance(x, str) for x in always_raw):
        raise _fail("always_checks must be a list of check ids")
    unknown_always = [x for x in always_raw if x not in checks_raw]
    if unknown_always:
        raise _fail(f"always_checks references unknown checks: {unknown_always}")
    if len(set(always_raw)) != len(always_raw):
        raise _fail("always_checks contains duplicates")
    if not always_raw:
        raise _fail("always_checks must not be empty")

    components_raw = raw.get("components")
    if not isinstance(components_raw, dict) or not components_raw:
        raise _fail("component map needs a non-empty components object")
    components: dict[str, tuple[str, ...]] = {}
    for name, meta in components_raw.items():
        if not isinstance(name, str) or not name or not re.fullmatch(r"[a-z0-9_]+", name):
            raise _fail(f"invalid component id: {name!r}")
        if not isinstance(meta, dict) or not isinstance(meta.get("description"), str) or not meta["description"]:
            raise _fail(f"component {name!r} needs a description")
        ids = meta.get("checks")
        if not isinstance(ids, list) or not all(isinstance(x, str) for x in ids):
            raise _fail(f"component {name!r} needs a checks list")
        if len(set(ids)) != len(ids):
            raise _fail(f"component {name!r} repeats a check id")
        missing = [x for x in ids if x not in checks_raw]
        if missing:
            raise _fail(f"component {name!r} references unknown checks: {missing}")
        components[name] = tuple(ids)

    if "full_required" not in components:
        raise _fail("component map needs a full_required component")
    if set(components["full_required"]) != set(checks):
        raise _fail("full_required must contain every declared check")

    rules_raw = raw.get("rules")
    if not isinstance(rules_raw, list) or not rules_raw:
        raise _fail("component map needs a non-empty rules list")
    rules: list[Rule] = []
    seen_rules: set[str] = set()
    for index, item in enumerate(rules_raw):
        if not isinstance(item, dict):
            raise _fail(f"rule #{index} must be an object")
        rule_id = item.get("id")
        if not isinstance(rule_id, str) or not rule_id or rule_id in seen_rules:
            raise _fail(f"rule #{index} has a missing or duplicate id: {rule_id!r}")
        seen_rules.add(rule_id)
        patterns = item.get("patterns")
        if not isinstance(patterns, list) or not patterns:
            raise _fail(f"rule {rule_id!r} needs a non-empty patterns list")
        raw_components = item.get("components")
        if not isinstance(raw_components, list) or not raw_components:
            raise _fail(f"rule {rule_id!r} needs a non-empty components list")
        if len(set(raw_components)) != len(raw_components):
            raise _fail(f"rule {rule_id!r} repeats a component")
        unknown_components = [x for x in raw_components if x not in components]
        if unknown_components:
            raise _fail(f"rule {rule_id!r} references unknown components: {unknown_components}")
        for pattern in patterns:
            _, matcher, rendered = _compile_pattern(pattern)
            rules.append(
                Rule(
                    rule_id=rule_id,
                    matcher=matcher,
                    components=tuple(raw_components),
                    pattern=rendered,
                )
            )
    return ComponentMap(
        always_checks=tuple(always_raw),
        checks=tuple(checks),
        components=components,
        rules=tuple(rules),
    )


def _classify_path(path: str, component_map: ComponentMap) -> tuple[str | None, tuple[str, ...]]:
    for rule in component_map.rules:
        if rule.matcher(path):
            return rule.rule_id, rule.components
    return None, ()


def parse_name_status_z(raw: bytes) -> list[Change]:
    """Parse ``git diff --name-status -z`` (renames/copies included)."""

    try:
        text = raw.decode("utf-8")
    except UnicodeDecodeError as error:
        raise ChangeParseError("diff paths are not valid UTF-8") from error
    if text == "":
        return []
    if not text.endswith("\x00"):
        raise ChangeParseError("NUL-delimited diff must end with a NUL terminator")
    fields = text[:-1].split("\x00")
    changes: list[Change] = []
    index = 0
    while index < len(fields):
        status = fields[index]
        index += 1
        if not status:
            raise ChangeParseError("empty status token")
        code = status[0]
        if code in {"R", "C"}:
            if index + 1 >= len(fields):
                raise ChangeParseError(f"truncated {code} record")
            old_path, new_path = fields[index], fields[index + 1]
            index += 2
            _validate_path(old_path)
            _validate_path(new_path)
            changes.append(Change(status=status, old_path=old_path, new_path=new_path, path=None))
            continue
        if code in _SINGLE_CHARS:
            if index >= len(fields):
                raise ChangeParseError(f"truncated {status} record")
            path = fields[index]
            index += 1
            _validate_path(path)
            old_path = path if code == "D" else None
            new_path = path if code == "A" else None
            changes.append(Change(status=status, old_path=old_path, new_path=new_path, path=path))
            continue
        raise ChangeParseError(f"unsupported diff status {status!r}")
    return changes


def _validate_path(path: str) -> None:
    if not path or path.startswith("/") or "\x00" in path:
        raise ChangeParseError(f"invalid repo-relative path {path!r}")
    if any(part in {"", ".", ".."} for part in path.split("/")):
        raise ChangeParseError(f"invalid repo-relative path {path!r}")


def _plan_from_changes(
    changes: Sequence[Change],
    component_map: ComponentMap,
    *,
    base: str | None = None,
    head: str | None = None,
    range_mode: str = "merge-base",
    force_fallback_reason: str | None = None,
    max_paths: int = DEFAULT_MAX_PATHS,
) -> dict[str, object]:
    all_checks = component_map.all_checks()
    always = sorted(set(component_map.always_checks))
    fallback = force_fallback_reason is not None
    fallback_reason = force_fallback_reason
    unknown_paths: set[str] = set()
    used_components: set[str] = set()
    used_checks: set[str] = set(always)
    rendered_changes: list[dict[str, object]] = []
    changed_paths: set[str] = set()

    if len(changes) > max_paths:
        fallback = True
        fallback_reason = fallback_reason or "too_many_changes"
    if not changes and not fallback:
        fallback = True
        fallback_reason = "empty_changes"

    for change in changes:
        paths = change.paths()
        changed_paths.update(paths)
        change_components: set[str] = set()
        change_checks: set[str] = set()
        rules: list[str | None] = []
        for path in paths:
            rule_id, components = _classify_path(path, component_map)
            rules.append(rule_id)
            if rule_id is None:
                unknown_paths.add(path)
                fallback = True
                fallback_reason = fallback_reason or "unknown_path"
                continue
            change_components.update(components)
            for component in components:
                for check in component_map.components[component]:
                    change_checks.add(check)
        used_components.update(change_components)
        if change_components or change_checks:
            used_checks.update(change_checks)
        if "full_required" in change_components:
            fallback = True
            fallback_reason = fallback_reason or "full_required_rule"
            used_checks.update(all_checks)
        rendered_changes.append(
            {
                "status": change.status,
                "old_path": change.old_path,
                "new_path": change.new_path,
                "path": change.path,
                "rule": ",".join(sorted(r for r in rules if r)) or None,
                "components": sorted(change_components),
                "checks": sorted(change_checks),
            }
        )

    if fallback:
        used_checks.update(all_checks)
        # Unknown paths are recorded; components reflect mapped changes only.
        if fallback_reason == "unknown_path":
            used_components.add("unknown")
        elif fallback_reason == "full_required_rule":
            used_components.add("full_required")
    return {
        "schema": SCHEMA_VERSION,
        "base": base,
        "head": head,
        "range_mode": range_mode,
        "changes": rendered_changes,
        "changed_paths": sorted(changed_paths),
        "components": sorted(used_components),
        "checks": sorted(used_checks),
        "always_checks": always,
        "fallback": fallback,
        "fallback_reason": fallback_reason if fallback else None,
        "unknown_paths": sorted(unknown_paths),
        "max_paths": max_paths,
    }


def classify_change_list(
    changes: Sequence[Change],
    component_map: ComponentMap,
    *,
    base: str | None = None,
    head: str | None = None,
    range_mode: str = "merge-base",
    max_paths: int = DEFAULT_MAX_PATHS,
) -> dict[str, object]:
    return _plan_from_changes(
        changes,
        component_map,
        base=base,
        head=head,
        range_mode=range_mode,
        max_paths=max_paths,
    )


def _git(repo_root: Path, args: Sequence[str]) -> subprocess.CompletedProcess[bytes]:
    return subprocess.run(
        ["git", "-C", str(repo_root), *args],
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        check=False,
    )


def _resolve_commit(repo_root: Path, ref: str) -> str | None:
    if not isinstance(ref, str) or not ref or ref.startswith("-") or not _COMMIT_REF_RE.fullmatch(ref):
        return None
    if set(ref) == {"0"} and len(ref) == 40:
        return None
    result = _git(repo_root, ["rev-parse", "--verify", "--quiet", f"{ref}^{{commit}}"])
    if result.returncode != 0:
        return None
    value = result.stdout.decode("ascii", "replace").strip()
    if not re.fullmatch(r"[0-9a-f]{40}", value):
        return None
    return value


def _fallback_plan(
    component_map: ComponentMap,
    *,
    base: str | None,
    head: str | None,
    range_mode: str,
    reason: str,
    max_paths: int,
) -> dict[str, object]:
    return _plan_from_changes(
        [],
        component_map,
        base=base,
        head=head,
        range_mode=range_mode,
        force_fallback_reason=reason,
        max_paths=max_paths,
    )


def classify_git(
    component_map: ComponentMap,
    *,
    base: str | None,
    head: str | None,
    range_mode: str = "merge-base",
    repo_root: Path | str = ".",
    max_paths: int = DEFAULT_MAX_PATHS,
) -> dict[str, object]:
    repo_root = Path(repo_root)
    if range_mode not in {"merge-base", "direct"}:
        raise ValueError(f"unsupported range mode: {range_mode}")
    base_resolved = _resolve_commit(repo_root, base or "")
    if base_resolved is None:
        return _fallback_plan(
            component_map,
            base=base,
            head=head,
            range_mode=range_mode,
            reason="invalid_base",
            max_paths=max_paths,
        )
    head_resolved = _resolve_commit(repo_root, head or "")
    if head_resolved is None:
        return _fallback_plan(
            component_map,
            base=base,
            head=head,
            range_mode=range_mode,
            reason="invalid_head",
            max_paths=max_paths,
        )
    diff_base = base_resolved
    if range_mode == "merge-base":
        merge_base = _git(repo_root, ["merge-base", base_resolved, head_resolved])
        if merge_base.returncode != 0:
            return _fallback_plan(
                component_map,
                base=base_resolved,
                head=head_resolved,
                range_mode=range_mode,
                reason="merge_base_failed",
                max_paths=max_paths,
            )
        candidate = merge_base.stdout.decode("ascii", "replace").strip()
        if not re.fullmatch(r"[0-9a-f]{40}", candidate):
            return _fallback_plan(
                component_map,
                base=base_resolved,
                head=head_resolved,
                range_mode=range_mode,
                reason="merge_base_failed",
                max_paths=max_paths,
            )
        diff_base = candidate
    diff = _git(
        repo_root,
        [
            "diff",
            "--name-status",
            "-M",
            "-z",
            "--no-ext-diff",
            "--no-textconv",
            diff_base,
            head_resolved,
            "--",
        ],
    )
    if diff.returncode != 0:
        return _fallback_plan(
            component_map,
            base=base_resolved,
            head=head_resolved,
            range_mode=range_mode,
            reason="git_diff_error",
            max_paths=max_paths,
        )
    try:
        changes = parse_name_status_z(diff.stdout)
    except ChangeParseError:
        return _fallback_plan(
            component_map,
            base=base_resolved,
            head=head_resolved,
            range_mode=range_mode,
            reason="diff_parse_error",
            max_paths=max_paths,
        )
    return _plan_from_changes(
        changes,
        component_map,
        base=base_resolved,
        head=head_resolved,
        range_mode=range_mode,
        max_paths=max_paths,
    )


def classify_diff_bytes(
    component_map: ComponentMap,
    raw: bytes,
    *,
    base: str | None = None,
    head: str | None = None,
    range_mode: str = "direct",
    max_paths: int = DEFAULT_MAX_PATHS,
) -> dict[str, object]:
    try:
        changes = parse_name_status_z(raw)
    except ChangeParseError:
        return _fallback_plan(
            component_map,
            base=base,
            head=head,
            range_mode=range_mode,
            reason="diff_parse_error",
            max_paths=max_paths,
        )
    return _plan_from_changes(
        changes,
        component_map,
        base=base,
        head=head,
        range_mode=range_mode,
        max_paths=max_paths,
    )


def write_github_output(path: Path, plan: Mapping[str, object]) -> None:
    values = {
        "checks": ",".join(plan["checks"]),
        "components": ",".join(plan["components"]),
        "fallback": "true" if plan["fallback"] else "false",
        "fallback_reason": plan["fallback_reason"] or "",
        "changed_count": str(len(plan["changes"])),
        "unknown_count": str(len(plan["unknown_paths"])),
    }
    with path.open("a", encoding="utf-8") as handle:
        for key, value in values.items():
            handle.write(f"{key}={value}\n")


def _default_map_path() -> Path:
    return Path(__file__).resolve().with_name("component_map.json")


def main(argv: Sequence[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--map", type=Path, default=_default_map_path())
    parser.add_argument("--base")
    parser.add_argument("--head")
    parser.add_argument("--range-mode", choices=("merge-base", "direct"), default="merge-base")
    parser.add_argument("--repo-root", type=Path, default=Path("."))
    parser.add_argument("--diff-file", type=Path)
    parser.add_argument("--max-paths", type=int, default=DEFAULT_MAX_PATHS)
    parser.add_argument("--github-output", type=Path)
    args = parser.parse_args(argv)
    if args.max_paths < 1:
        print("classification error: --max-paths must be positive", file=sys.stderr)
        return 2
    try:
        component_map = load_component_map(args.map)
    except ComponentMapError as error:
        # No safe plan can be built without a valid map: block the caller.
        print(f"classification error: {error}", file=sys.stderr)
        return 2
    if args.diff_file is not None:
        if args.base or args.head:
            # Allow labels only; they are informational for an offline replay.
            pass
        try:
            raw = args.diff_file.read_bytes()
        except OSError as error:
            print(f"classification error: cannot read diff file: {error}", file=sys.stderr)
            return 2
        plan = classify_diff_bytes(
            component_map,
            raw,
            base=args.base,
            head=args.head,
            range_mode=args.range_mode,
            max_paths=args.max_paths,
        )
    else:
        if not args.base or not args.head:
            print("classification error: --base and --head are required without --diff-file", file=sys.stderr)
            return 2
        plan = classify_git(
            component_map,
            base=args.base,
            head=args.head,
            range_mode=args.range_mode,
            repo_root=args.repo_root,
            max_paths=args.max_paths,
        )
    rendered = json.dumps(plan, ensure_ascii=False, indent=2, sort_keys=True) + "\n"
    sys.stdout.write(rendered)
    if args.github_output is not None:
        write_github_output(args.github_output, plan)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
