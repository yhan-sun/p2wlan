#!/usr/bin/env python3
"""Local preflight checks driven by the single component classifier map.

Modes:
  --plan     show changed paths, classifier checks and applicable commands (no execution)
  --quick    run repository-required base checks only (lightweight target < 60s)
  --changed  run base checks plus checks selected for local changes (format/static/tests/builds/contracts where supported)
  --full     run base checks plus every mapped check command

The plan path classification always comes from scripts/quality/classify_changes.py
and scripts/quality/component_map.json; preflight keeps no second path rule table.
Missing tools fail with an explicit install/PATH solution instead of being skipped.
"""

from __future__ import annotations

import argparse
import json
import shutil
import subprocess
import sys
from dataclasses import asdict, dataclass
from pathlib import Path
from typing import Iterable

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(Path(__file__).resolve().parent))
import classify_changes as classifier

TOOL_HINTS = {
    "python3": "install Python 3 and put python3 on PATH",
    "git": "install Git and put git on PATH",
    "bash": "install bash",
    "sh": "install a POSIX sh",
    "rustfmt": "rustup component add rustfmt (or export PATH=\"$HOME/.cargo/bin:$PATH\" if already installed)",
    "cargo": "install Rust via rustup and add ~/.cargo/bin to PATH",
    "go": "install Go and add its bin directory to PATH",
    "flutter": "install Flutter SDK and add flutter/bin to PATH",
    "node": "install Node.js (and add node to PATH)",
    "npm": "install npm (bundled with Node.js)",
    "actionlint": "install actionlint 1.7.x (e.g. go install github.com/rhysd/actionlint/cmd/actionlint@v1.7.12) and add it to PATH",
    "cargo-deny": "cargo install cargo-deny",
    "govulncheck": "go install golang.org/x/vuln/cmd/govulncheck@latest",
    "openssl": "install OpenSSL 3 and add openssl to PATH",
}


@dataclass(frozen=True)
class Command:
    name: str
    argv: tuple[str, ...]
    cwd: str
    requires: tuple[str, ...]
    modes: frozenset[str]


def _command(name, argv, *, cwd=".", requires=("python3",), modes=("changed", "full")):
    return Command(name, tuple(argv), cwd, tuple(requires), frozenset(modes))


def _base_commands(base_ref: str) -> list[Command]:
    commands = [
        _command("verify repository contracts", ["python3", "scripts/docs/verify_repository.py"],
                 modes=("quick", "changed", "full")),
        _command("code health ratchet",
                 ["python3", "scripts/quality/check_code_health.py", "--base-ref", base_ref],
                 requires=("python3", "git"), modes=("quick", "changed", "full")),
        _command("include format", ["python3", "scripts/quality/check_include_format.py"],
                 requires=("python3", "rustfmt"), modes=("quick", "changed", "full")),
        _command("quality tests",
                 ["python3", "-m", "unittest", "discover", "-s", "scripts/quality/tests", "-p", "test_*.py"],
                 requires=("python3", "rustfmt"), modes=("quick", "changed", "full")),
        _command("security policy tests",
                 ["python3", "-m", "unittest", "discover", "-s", "scripts/security/tests", "-p", "test_*.py"],
                 requires=("python3",), modes=("quick", "changed", "full")),
    ]
    for script in (
        "scripts/install-server.sh", "scripts/deploy-server.sh", "scripts/p2wlan-server",
        "scripts/bootstrap-server.sh", "scripts/install-server-docker.sh",
    ):
        commands.append(_command(
            f"bash syntax {script}", ["bash", "-n", script],
            requires=("bash",), modes=("quick", "changed", "full"),
        ))
    for script in ("scripts/install-linux-cli.sh", "scripts/install-openwrt.sh",
                   "deploy/openwrt/files/p2wlan.init"):
        commands.append(_command(
            f"sh syntax {script}", ["sh", "-n", script],
            requires=("sh",), modes=("quick", "changed", "full"),
        ))
    return commands


def _check_commands() -> dict[str, list[Command]]:
    commands: dict[str, list[Command]] = {}

    def add(checks: Iterable[str], command: Command):
        for check in checks:
            commands.setdefault(check, []).append(command)

    add(("rust", "rust_windows"), _command(
        "cargo fmt --check", ["cargo", "fmt", "--all", "--check"],
        requires=("cargo", "rustfmt"),
    ))
    add(("rust", "rust_windows"), _command(
        "cargo check workspace", ["cargo", "check", "--workspace", "--all-targets"],
        requires=("cargo", "rustfmt"),
    ))
    add(("rust", "rust_windows"), _command(
        "cargo test daemon library",
        ["cargo", "test", "-p", "p2wlan-daemon", "--lib", "--all-features"],
        requires=("cargo", "rustfmt"),
    ))
    add(("rust", "rust_windows"), _command(
        "cargo workspace tests (full)",
        ["python3", "scripts/quality/run_cargo_test.py", "--all-features"],
        requires=("cargo", "rustfmt", "python3"), modes=("full",),
    ))
    add(("go", "friend_rooms"), _command(
        "go vet", ["go", "vet", "./..."], cwd="server", requires=("go",),
    ))
    add(("go", "friend_rooms"), _command(
        "go test", ["go", "test", "./...", "-count=1"], cwd="server", requires=("go",),
    ))
    add(("go", "friend_rooms"), _command(
        "go build", ["go", "build", "./..."], cwd="server", requires=("go",),
    ))
    add(("admin_ui",), _command(
        "admin typecheck", ["npm", "run", "typecheck"], cwd="server/admin-ui",
        requires=("node", "npm"),
    ))
    add(("admin_ui",), _command(
        "admin tests", ["npm", "test"], cwd="server/admin-ui",
        requires=("node", "npm"),
    ))
    add(("admin_ui",), _command(
        "admin build", ["npm", "run", "build"], cwd="server/admin-ui",
        requires=("node", "npm"),
    ))
    add(("flutter_analyze",), _command(
        "flutter analyze", ["flutter", "analyze"], cwd="apps/flutter_client",
        requires=("flutter",),
    ))
    add(("flutter_analyze",), _command(
        "flutter test", ["flutter", "test"], cwd="apps/flutter_client",
        requires=("flutter",),
    ))
    for check, target in (
        ("flutter_android", ("flutter", "build", "apk", "--release")),
        ("flutter_ios", ("flutter", "build", "ios", "--release", "--no-codesign")),
        ("flutter_macos", ("flutter", "build", "macos", "--release")),
        ("flutter_linux", ("flutter", "build", "linux", "--release")),
        ("flutter_windows", ("flutter", "build", "windows", "--release")),
    ):
        add((check,), _command(
            f"{check} build", ["flutter", *target[1:]], cwd="apps/flutter_client",
            requires=("flutter",), modes=("full",),
        ))
        add((check,), _command(
            f"{check} analyze", ["flutter", "analyze"], cwd="apps/flutter_client",
            requires=("flutter",),
        ))
    add(("workflow_lint",), _command(
        "actionlint",
        ["actionlint", "-shellcheck=", "-pyflakes=",
         *[str(path.relative_to(ROOT)) for path in sorted((ROOT / ".github/workflows").glob("*.yml"))]],
        requires=("actionlint",),
    ))
    add(("dplpmtud",), _command(
        "dplpmtud evidence tests",
        ["python3", "-m", "unittest", "discover", "-s", "scripts/dplpmtud", "-p", "test_*.py"],
    ))
    add(("mobile_lifecycle",), _command(
        "mobile lifecycle evidence tests",
        ["python3", "-m", "unittest", "scripts.mobile_lifecycle.test_aggregate_evidence"],
    ))
    add(("windows_lifecycle",), _command(
        "windows lifecycle evidence tests",
        ["python3", "-m", "unittest", "scripts.windows_lifecycle.test_aggregate_evidence"],
    ))
    add(("selfhost",), _command(
        "selfhost contract tests",
        ["python3", "-m", "unittest", "scripts.selfhost.test_contract"],
    ))
    add(("release_contract", "security_release_assets"), _command(
        "release script contract tests",
        ["python3", "-m", "unittest", "scripts.release.test_release_set", "scripts.release.test_client_update"],
        requires=("python3", "openssl"),
    ))
    add(("security_deps_rust",), _command(
        "cargo deny", ["cargo", "deny", "check"],
        requires=("cargo", "cargo-deny"),
    ))
    add(("security_deps_go",), _command(
        "govulncheck", ["govulncheck", "./..."], cwd="server",
        requires=("go", "govulncheck"),
    ))
    add(("parallel_rooms",), _command(
        "parallel-rooms cleanup contract",
        ["python3", "scripts/parallel-rooms/test_linux_tun_cleanup_gate.py"],
    ))
    add(("nat_topology",), _command(
        "nat failure report tests",
        ["python3", "-m", "unittest", "discover", "-s", "scripts/nat-sim", "-p", "test_aggregate_failure_report.py"],
    ))
    add(("path_state_machine", "path_observability", "rekey", "business_mtu", "room_connectivity",
         "subnet_routing", "windows_pid_identity", "windows_server_bundle", "package_test",
         "openwrt", "windows_lifecycle"), _command(
        "python compile touched quality helpers",
        ["python3", "-m", "py_compile", "scripts/quality/classify_changes.py",
         "scripts/quality/check_required_gates.py", "scripts/quality/preflight.py"],
    ))
    add(("openwrt",), _command(
        "openwrt install syntax",
        ["sh", "-n", "scripts/install-openwrt.sh"],
        requires=("sh",),
    ))
    add(("openwrt",), _command(
        "openwrt init syntax",
        ["sh", "-n", "deploy/openwrt/files/p2wlan.init"],
        requires=("sh",),
    ))
    add(("security_deps_flutter",), _command(
        "flutter analyze dependency edits", ["flutter", "analyze"], cwd="apps/flutter_client",
        requires=("flutter",),
    ))
    return commands


def _git(*args: str) -> str | None:
    result = subprocess.run(
        ["git", "-C", str(ROOT), *args],
        stdout=subprocess.PIPE, stderr=subprocess.PIPE, check=False,
    )
    if result.returncode != 0:
        return None
    return result.stdout.decode("utf-8", "replace")


def _default_base_ref() -> str:
    for candidate in ("origin/main", "main"):
        if _git("rev-parse", "--verify", f"{candidate}^{{commit}}") is not None:
            return candidate
    return "HEAD"


def collect_changes(base_ref: str | None = None) -> tuple[list[classifier.Change], str]:
    base_ref = base_ref or _default_base_ref()
    merge_base = _git("merge-base", base_ref, "HEAD")
    if merge_base is None:
        merge_base = _git("rev-parse", "HEAD")
    if merge_base is None:
        return [], base_ref
    raw = _git("diff", "--name-status", "-z", "-M", merge_base.strip())
    changes: list[classifier.Change] = []
    if raw is not None:
        tokens = raw.split("\x00")
        if tokens and tokens[-1] == "":
            tokens = tokens[:-1]
        index = 0
        while index < len(tokens):
            status = tokens[index]
            index += 1
            if status.startswith(("R", "C")):
                if index + 1 >= len(tokens):
                    break
                old, new = tokens[index], tokens[index + 1]
                index += 2
                changes.append(classifier.Change(status[0], old, new, None))
            else:
                if index >= len(tokens):
                    break
                path = tokens[index]
                index += 1
                changes.append(classifier.Change(status[0], None, None, path))
    untracked = _git("ls-files", "--others", "--exclude-standard")
    if untracked:
        for path in untracked.splitlines():
            if path:
                changes.append(classifier.Change("A", None, None, path))
    return changes, base_ref


def classification(changes: list[classifier.Change]) -> dict:
    mapping = classifier.load_component_map(ROOT / "scripts/quality/component_map.json")
    if not changes:
        return {
            "checks": ["policy"],
            "components": [],
            "fallback": False,
            "fallback_reason": None,
            "changed_count": 0,
            "unknown_count": 0,
        }
    return classifier.classify_change_list(changes, mapping)


def build_plan(mode: str, *, base_ref: str | None = None,
               changes: list[classifier.Change] | None = None) -> dict:
    if changes is None:
        changes, resolved_base = collect_changes(base_ref)
    else:
        resolved_base = base_ref or _default_base_ref()
    result = classification(changes)
    checks = sorted(result.get("checks", []))
    mapping = _check_commands()
    if mode == "full":
        selected_checks = sorted(mapping)
    elif mode == "quick":
        selected_checks = []
    else:
        selected_checks = checks
    commands: list[Command] = []
    seen: set[tuple[tuple[str, ...], str]] = set()
    for check_command in [*(_base_commands(resolved_base)), *[
        command for check in selected_checks for command in mapping.get(check, ())
    ]]:
        if mode not in check_command.modes:
            continue
        key = (check_command.argv, check_command.cwd)
        if key in seen:
            continue
        seen.add(key)
        commands.append(check_command)
    return {
        "mode": mode,
        "base_ref": resolved_base,
        "changed_paths": [path for change in changes for path in change.paths()],
        "components": result.get("components", []),
        "checks": checks,
        "selected_checks": selected_checks,
        "fallback": bool(result.get("fallback")),
        "fallback_reason": result.get("fallback_reason"),
        "commands": [
            {
                "name": command.name,
                "argv": list(command.argv),
                "cwd": command.cwd,
                "requires": list(command.requires),
                "modes": sorted(command.modes),
            }
            for command in commands
        ],
    }


def missing_tools(commands: list[Command]) -> list[str]:
    missing = []
    for command in commands:
        for tool in command.requires:
            if shutil.which(tool) is None:
                missing.append(tool)
    return sorted(set(missing))


def execute(commands: list[Command]) -> tuple[int, list[str]]:
    missing = missing_tools(commands)
    if missing:
        failures = []
        for tool in missing:
            hint = TOOL_HINTS.get(tool, f"install {tool} and add it to PATH")
            failures.append(f"missing tool {tool}: {hint}")
        return 2, failures
    for command in commands:
        print(f"$ ({command.cwd}) {' '.join(command.argv)}", flush=True)
        result = subprocess.run(command.argv, cwd=ROOT / command.cwd, check=False)
        if result.returncode != 0:
            return result.returncode, [f"command failed ({result.returncode}): {command.name}: {' '.join(command.argv)}"]
    return 0, []


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    mode = parser.add_mutually_exclusive_group(required=True)
    mode.add_argument("--plan", action="store_true", help="print changed plan and candidate commands")
    mode.add_argument("--quick", action="store_true", help="run required base checks only")
    mode.add_argument("--changed", action="store_true", help="run base checks plus changes-specific checks")
    mode.add_argument("--full", action="store_true", help="run base checks plus all mapped checks")
    parser.add_argument("--base-ref", default=None, help="git base ref for changed classification (default: origin/main or main)")
    args = parser.parse_args(argv)
    selected_mode = "plan" if args.plan else "quick" if args.quick else "changed" if args.changed else "full"
    plan = build_plan("changed" if args.plan else selected_mode, base_ref=args.base_ref)
    if args.plan:
        plan["mode"] = "plan"
        print(json.dumps(plan, ensure_ascii=False, indent=2, sort_keys=True))
        return 0
    commands = [
        Command(item["name"], tuple(item["argv"]), item["cwd"],
                tuple(item["requires"]), frozenset(item["modes"]))
        for item in plan["commands"]
    ]
    code, failures = execute(commands)
    if failures:
        for line in failures:
            print(line, file=sys.stderr)
        return code
    print(f"preflight {selected_mode} passed: {len(commands)} command(s)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
