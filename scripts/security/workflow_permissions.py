#!/usr/bin/env python3
"""Fail-closed audit of GitHub Actions permission and secret ownership."""

from __future__ import annotations

import argparse
import json
import platform
import re
from dataclasses import asdict, dataclass
from pathlib import Path
from typing import Iterable

from report_common import make_report

VALID_LEVELS = {"read", "write", "none"}
WRITE_ALLOWLIST = {"release.yml": {"contents"}, "build-server.yml": {"contents"}}
WRITE_ALLOWLIST_REASONS = {
    ".github/workflows/release.yml": {
        "contents": "create and populate the GitHub Release for an immutable v* tag"
    },
    ".github/workflows/build-server.yml": {
        "contents": "create and populate the GitHub Release for an immutable server-v* tag"
    }
}
DISTRIBUTION_WRITE_SCOPE = (".github/workflows/distribution-mirror.yml", "job:publish", "contents")
SCOPED_WRITE_ALLOWLIST = {
    (".github/workflows/build-server.yml", "job:image", "packages"):
        "publish the server image bound to an immutable server-v* tag and source SHA",
    DISTRIBUTION_WRITE_SCOPE:
        "upload verified distribution-index-v1 assets only from the gated main-branch publish job",
    (".github/workflows/stale-run-cleanup.yml", "job:cleanup", "actions"):
        "cancel superseded same-PR pull_request runs for older head SHA only from the trusted default-branch scheduled/dispatched workflow; no run deletion and no other PR/main/release/schedule cancellation",
}
PRODUCTION_SECRET_NAMES = {
    "P2WLAN_CLIENT_UPDATE_PRIVATE_KEY",
    "ANDROID_KEYSTORE_BASE64",
    "ANDROID_KEYSTORE_PASSWORD",
    "ANDROID_KEY_ALIAS",
    "ANDROID_KEY_PASSWORD",
    "APPLE_CERTIFICATE_BASE64",
    "APPLE_CERTIFICATE_PASSWORD",
    "APPLE_NOTARIZATION_PASSWORD",
    "WINDOWS_SIGNING_CERTIFICATE_BASE64",
    "WINDOWS_SIGNING_CERTIFICATE_PASSWORD",
}
SECRET_REFERENCE_RE = re.compile(
    r"\$\{\{\s*secrets\.([A-Za-z0-9_]+)\s*\}\}"
)
ACTION_REFERENCE_RE = re.compile(
    r"^\s*(?:-\s*)?uses:\s*([^\s#]+)\s*$"
)
ACTION_SHA_RE = re.compile(r"^[^@]+@[0-9a-fA-F]{40}$")
UNTRUSTED_SHELL_EXPRESSION_RE = re.compile(
    r"\$\{\{\s*(?:github\.event\.|inputs\.)"
)
REMOTE_SHELL_PIPE_RE = re.compile(r"\b(?:curl|wget)\b[^\n|]*\|\s*(?:ba)?sh\b")


@dataclass(frozen=True)
class PermissionBlock:
    scope: str
    permissions: dict[str, str]
    scalar: str | None = None


@dataclass(frozen=True)
class Finding:
    path: str
    scope: str
    code: str
    message: str


def _meaningful_lines(text: str) -> list[tuple[int, int, str]]:
    result: list[tuple[int, int, str]] = []
    for number, raw in enumerate(text.splitlines(), 1):
        if not raw.strip() or raw.lstrip().startswith("#"):
            continue
        indent = len(raw) - len(raw.lstrip(" "))
        result.append((number, indent, raw.strip()))
    return result


def _parse_mapping(
    lines: list[tuple[int, int, str]], start: int, parent_indent: int
) -> tuple[dict[str, str], int]:
    values: dict[str, str] = {}
    index = start
    while index < len(lines):
        _number, indent, content = lines[index]
        if indent <= parent_indent:
            break
        if indent == parent_indent + 2:
            match = re.fullmatch(
                r"([A-Za-z0-9_-]+):\s*([A-Za-z-]+)", content
            )
            if match:
                values[match.group(1)] = match.group(2).lower()
        index += 1
    return values, index


def parse_permission_blocks(text: str) -> list[PermissionBlock]:
    lines = _meaningful_lines(text)
    blocks: list[PermissionBlock] = []
    current_job: str | None = None
    inside_jobs = False
    index = 0
    while index < len(lines):
        _number, indent, content = lines[index]
        if indent == 0:
            inside_jobs = content == "jobs:"
            current_job = None
        elif inside_jobs and indent == 2:
            match = re.fullmatch(r"([A-Za-z0-9_-]+):", content)
            if match:
                current_job = match.group(1)

        match = re.fullmatch(r"permissions:\s*(.*)", content)
        if match and (
            indent == 0 or (inside_jobs and indent == 4 and current_job)
        ):
            scope = "workflow" if indent == 0 else f"job:{current_job}"
            scalar = match.group(1).strip().lower() or None
            if scalar is None:
                values, next_index = _parse_mapping(lines, index + 1, indent)
                blocks.append(PermissionBlock(scope, values))
                index = next_index
                continue
            blocks.append(PermissionBlock(scope, {}, scalar))
        index += 1
    return blocks


def _top_level_event(text: str, event: str) -> bool:
    lines = _meaningful_lines(text)
    in_on = False
    for _number, indent, content in lines:
        if indent == 0:
            in_on = content == "on:"
            continue
        if in_on and indent == 2 and content.split(":", 1)[0] == event:
            return True
    compact = re.search(r"(?m)^on:\s*\[(?P<events>[^]]+)]\s*$", text)
    return bool(
        compact
        and event
        in {part.strip() for part in compact.group("events").split(",")}
    )


def _has_release_only_trigger(text: str) -> bool:
    if _top_level_event(text, "release"):
        return True
    lines = _meaningful_lines(text)
    in_on = False
    in_push = False
    for _number, indent, content in lines:
        if indent == 0:
            in_on = content == "on:"
            in_push = False
            continue
        if not in_on:
            continue
        if indent == 2:
            in_push = content.split(":", 1)[0] == "push"
            continue
        if in_push and indent == 4 and content.split(":", 1)[0] == "tags":
            return True
    return False


def _plain_fields(
    lines: list[tuple[int, int, str]], indent: int
) -> dict[str, tuple[str, list[tuple[int, int, str]]]]:
    """Recognize only the explicit block mapping used by the privileged job.

    This is deliberately not a general YAML parser. Reject ambiguous keys,
    duplicates, aliases and compact alternatives in inspected fields rather
    than guessing their meaning without a YAML dependency.
    """
    result: dict[str, tuple[str, list[tuple[int, int, str]]]] = {}
    key: str | None = None
    for line in lines:
        _number, level, content = line
        if level < indent:
            raise ValueError("unexpected mapping indentation")
        if level == indent:
            match = re.fullmatch(r"([A-Za-z0-9_-]+):\s*(.*)", content)
            if not match or match[1] in result:
                raise ValueError("ambiguous or duplicate mapping key")
            key = match[1]
            result[key] = (match[2], [])
        elif key is None:
            raise ValueError("mapping child has no parent")
        else:
            result[key][1].append(line)
    return result


def _block_fields(fields, key: str, indent: int):
    value, children = fields[key]
    if value or not children:
        raise ValueError(f"{key} must be an explicit block mapping")
    return _plain_fields(children, indent)


def _plain_steps(lines: list[tuple[int, int, str]]):
    groups: list[list[tuple[int, int, str]]] = []
    for number, indent, content in lines:
        if indent == 6 and content.startswith("- "):
            groups.append([(number, 8, content[2:])])
        elif indent < 8 or not groups:
            raise ValueError("ambiguous publish step")
        else:
            groups[-1].append((number, indent, content))
    return [_plain_fields(group, 8) for group in groups]


def _distribution_write_boundary(text: str) -> str | None:
    """The exceptional write token is tied to a reviewed publish boundary."""
    expected_condition = (
        "always() && !cancelled() && github.ref == 'refs/heads/main' && github.event.repository.private == false && "
        "((github.event_name == 'workflow_dispatch' && inputs.publish && needs.prepare.result == 'success') || "
        "(github.event_name == 'schedule' && vars.P2WLAN_DISTRIBUTION_REFRESH_ENABLED == 'true'))"
    )
    expected_environment = (
        "${{ github.event_name == 'schedule' && 'distribution-index-refresh' || 'distribution-mirror' }}"
    )
    try:
        top = _plain_fields(_meaningful_lines(text), 0)
        events = _block_fields(top, "on", 2)
        if set(events) != {"schedule", "workflow_dispatch"} or any(value for value, _ in events.values()):
            return "only explicit schedule and workflow_dispatch triggers are permitted"
        manual = _block_fields(events, "workflow_dispatch", 4)
        inputs = _block_fields(manual, "inputs", 6)
        publish_input = _block_fields(inputs, "publish", 8)
        if publish_input.get("type") != ("boolean", []) or publish_input.get("default") != ("false", []):
            return "manual publication must be an explicit boolean opt-in defaulting to false"
        if _block_fields(top, "permissions", 2) != {"contents": ("read", [])}:
            return "workflow-level permissions must remain contents: read"
        jobs = _block_fields(top, "jobs", 2)
        publish = _block_fields(jobs, "publish", 4)
        if _block_fields(publish, "permissions", 6) != {"contents": ("write", [])}:
            return "publish may request only contents: write"
        condition, condition_lines = publish["if"]
        if condition == ">-":
            condition = " ".join(line[2] for line in condition_lines)
        elif condition_lines:
            return "publish condition is ambiguous"
        if condition != expected_condition or publish.get("needs") != ("prepare", []):
            return "publish must retain the exact main/public/manual-opt-in/prepare-success or scheduled-refresh guard"
        if publish.get("environment") != (expected_environment, []):
            return "publish must use the dedicated manual and scheduled deployment environments"
        value, step_lines = publish["steps"]
        if value:
            return "publish steps must use an explicit list"
        steps = _plain_steps(step_lines)
        # Require exactly one pinned checkout of the triggering source, without
        # a ref/repository override or persisted write credentials.
        checkout = [
            step for step in steps
            if step.get("uses", ("", []))[0].strip("'\"").lower().startswith("actions/checkout@")
        ]
        if (
            len(checkout) != 1 or checkout[0] is not steps[0]
            or set(checkout[0]) != {"uses", "with"}
            or not re.fullmatch(r"actions/checkout@[0-9a-fA-F]{40}", checkout[0]["uses"][0])
            or checkout[0]["uses"][1]
            or _block_fields(checkout[0], "with", 10) != {"persist-credentials": ("false", [])}
        ):
            return "publish requires one pinned initial checkout with only persist-credentials: false"
    except (KeyError, ValueError, IndexError):
        return "distribution publish boundary is missing or ambiguous"
    return None


def audit_workflow(
    path: Path, root: Path
) -> tuple[list[PermissionBlock], list[Finding]]:
    relative = path.relative_to(root).as_posix()
    text = path.read_text(encoding="utf-8")
    blocks = parse_permission_blocks(text)
    findings: list[Finding] = []
    workflow_blocks = [block for block in blocks if block.scope == "workflow"]
    if len(workflow_blocks) != 1:
        findings.append(
            Finding(
                relative,
                "workflow",
                "workflow_permissions_missing_or_ambiguous",
                "expected exactly one workflow-level permissions block, "
                f"found {len(workflow_blocks)}",
            )
        )

    if _top_level_event(text, "pull_request_target"):
        findings.append(
            Finding(
                relative,
                "workflow",
                "pull_request_target_forbidden",
                "pull_request_target combines base privilege with untrusted changes",
            )
        )

    run_indent: int | None = None
    for number, raw in enumerate(text.splitlines(), 1):
        stripped = raw.strip()
        if not stripped or stripped.startswith("#"):
            continue
        indent = len(raw) - len(raw.lstrip(" "))
        run_match = re.match(r"(?:-\s*)?run:\s*(.*)", stripped)
        direct_run = run_match is not None
        if run_match and run_match.group(1).strip() in {"", "|", ">", "|-", ">-", "|+", ">+"}:
            run_indent = indent
        elif run_indent is not None and indent <= run_indent:
            run_indent = None
        in_run = run_indent is not None and indent > run_indent
        action_match = ACTION_REFERENCE_RE.match(raw)
        if action_match:
            action = action_match.group(1)
            if not action.startswith(("./", "docker://")) and not ACTION_SHA_RE.fullmatch(action):
                findings.append(
                    Finding(
                        relative,
                        f"line:{number}",
                        "floating_action_reference",
                        f"third-party action must be pinned to a full commit SHA: {action}",
                    )
                )
        if (in_run or direct_run) and UNTRUSTED_SHELL_EXPRESSION_RE.search(raw):
            findings.append(
                Finding(
                    relative,
                    f"line:{number}",
                    "untrusted_shell_interpolation",
                    "untrusted event/input data must enter shell commands through a validated env value",
                )
            )
        if (in_run or direct_run) and REMOTE_SHELL_PIPE_RE.search(raw):
            findings.append(
                Finding(
                    relative,
                    f"line:{number}",
                    "remote_shell_pipe",
                    "do not execute a remotely fetched script through a shell pipe",
                )
            )

    secret_names = sorted(set(SECRET_REFERENCE_RE.findall(text)))
    production_names = [
        name for name in secret_names if name in PRODUCTION_SECRET_NAMES
    ]
    if production_names:
        if path.name != "release.yml":
            findings.append(
                Finding(
                    relative,
                    "workflow",
                    "production_secret_outside_release_workflow",
                    "production signing/release secrets are restricted to "
                    "release.yml: " + ", ".join(production_names),
                )
            )
        elif not _has_release_only_trigger(text):
            findings.append(
                Finding(
                    relative,
                    "workflow",
                    "production_secret_without_release_trigger",
                    "release.yml has no release event or push.tags filter",
                )
            )

    for block in blocks:
        if block.scalar:
            if block.scalar == "{}":
                continue
            findings.append(
                Finding(
                    relative,
                    block.scope,
                    "scalar_permissions_forbidden",
                    f"permission scalar {block.scalar!r} is not explicit",
                )
            )
            continue
        if not block.permissions:
            findings.append(
                Finding(
                    relative,
                    block.scope,
                    "empty_permissions_block",
                    "permissions block has no explicit entries",
                )
            )
            continue
        for name, level in sorted(block.permissions.items()):
            if level not in VALID_LEVELS:
                findings.append(
                    Finding(
                        relative,
                        block.scope,
                        "invalid_permission_level",
                        f"{name} uses unsupported level {level!r}",
                    )
                )
                continue
            if level != "write":
                continue
            if (name not in WRITE_ALLOWLIST.get(path.name, set())
                    and (relative, block.scope, name) not in SCOPED_WRITE_ALLOWLIST):
                findings.append(
                    Finding(
                        relative,
                        block.scope,
                        "write_permission_not_allowlisted",
                        f"{name}: write is not allowed in {path.name}",
                    )
                )
            if (relative, block.scope, name) == DISTRIBUTION_WRITE_SCOPE:
                boundary_error = _distribution_write_boundary(text)
                if boundary_error:
                    findings.append(Finding(
                        relative, block.scope, "distribution_write_boundary_invalid", boundary_error
                    ))
            if _top_level_event(text, "pull_request") or _top_level_event(
                text, "pull_request_target"
            ):
                findings.append(
                    Finding(
                        relative,
                        block.scope,
                        "write_permission_on_pr_event",
                        f"{name}: write must not be available to PR events",
                    )
                )
    return blocks, findings


def workflow_paths(root: Path) -> Iterable[Path]:
    workflow_root = root / ".github" / "workflows"
    yield from sorted(
        [*workflow_root.glob("*.yml"), *workflow_root.glob("*.yaml")]
    )


def run(
    root: Path,
    head_sha: str | None = None,
    *,
    repository: str | None = None,
    workflow_sha: str | None = None,
) -> dict[str, object]:
    all_blocks: dict[str, list[dict[str, object]]] = {}
    all_findings: list[Finding] = []
    paths = list(workflow_paths(root))
    if not paths:
        all_findings.append(
            Finding(
                ".github/workflows",
                "workflow",
                "workflow_scope_empty",
                "no GitHub Actions workflow files were found",
            )
        )
    for path in paths:
        blocks, findings = audit_workflow(path, root)
        all_blocks[path.relative_to(root).as_posix()] = [
            asdict(block) for block in blocks
        ]
        all_findings.extend(findings)
    action_count = sum(
        1
        for path in paths
        for line in path.read_text(encoding="utf-8").splitlines()
        if ACTION_REFERENCE_RE.match(line)
    )
    return make_report(
        component="workflow_permission_audit",
        head_sha=head_sha,
        workflow_sha=workflow_sha,
        repository=repository,
        result="pass" if not all_findings else "fail",
        findings=[asdict(finding) for finding in all_findings],
        tool="workflow_permissions.py",
        tools={"python": platform.python_version()},
        command=["workflow_permissions.py", "--root", root.as_posix()],
        evidence_summary={
            "workflow_count": len(paths),
            "action_reference_count": action_count,
            "finding_count": len(all_findings),
        },
        workflow_count=len(paths),
        write_allowlist={
            key: sorted(value) for key, value in WRITE_ALLOWLIST.items()
        },
        allowlisted_exceptions=[
            {"path": path, "permission": permission, "reason": reason}
            for path, permissions in sorted(WRITE_ALLOWLIST_REASONS.items())
            for permission, reason in sorted(permissions.items())
        ] + [
            {"path": path, "scope": scope, "permission": permission, "reason": reason}
            for (path, scope, permission), reason in sorted(SCOPED_WRITE_ALLOWLIST.items())
        ],
        production_secret_names=sorted(PRODUCTION_SECRET_NAMES),
        workflows=all_blocks,
        action_reference_count=action_count,
    )


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--root", type=Path, default=Path.cwd())
    parser.add_argument("--output", type=Path)
    parser.add_argument("--head-sha")
    parser.add_argument("--workflow-sha")
    parser.add_argument("--repository")
    args = parser.parse_args()
    evidence = run(
        args.root.resolve(),
        args.head_sha,
        repository=args.repository,
        workflow_sha=args.workflow_sha,
    )
    rendered = json.dumps(evidence, indent=2, sort_keys=True) + "\n"
    if args.output:
        args.output.parent.mkdir(parents=True, exist_ok=True)
        args.output.write_text(rendered, encoding="utf-8")
    print(rendered, end="")
    return 0 if evidence["result"] == "pass" else 1


if __name__ == "__main__":
    raise SystemExit(main())
