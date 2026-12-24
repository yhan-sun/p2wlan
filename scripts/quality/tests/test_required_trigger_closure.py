"""Check authoritative trigger coverage against the actual same-head gate graph.

The workflows use literal paths, recursive directory prefixes and PR-only
``paths-ignore`` lists for identified pure documentation. This test accepts
only that small filter language and fails on new YAML/filter syntax; it does
not approximate GitHub Actions with Python's different glob rules.
"""

import ast
import copy
import re
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[3]
DOC_IGNORE_ALLOWED = frozenset({
    "docs/**", "README.md", "README.en.md", "AGENTS.md", "CONTRIBUTING.md",
    "PRIVACY.md", "SECURITY.md", "LICENSE", "skills/**", "assets/readme/**",
    "*.md",
})


def _scalar(value):
    value = value.strip()
    if value[:1] in {"'", '"'}:
        parsed = ast.literal_eval(value)
        if not isinstance(parsed, str):
            raise ValueError("trigger entries must be strings")
        return parsed
    if not re.fullmatch(r"[A-Za-z0-9_./*\-]+", value):
        raise ValueError(f"unsupported trigger scalar: {value!r}")
    return value


def _event(text, event):
    header = re.search(r"(?ms)^on:\n(.*?)(?=^[A-Za-z_][\w-]*:|\Z)", text)
    if header is None:
        raise ValueError("workflow has no block-style on section")
    match = re.search(rf"(?m)^  {event}:[ \t]*$", header[1])
    if match is None:
        raise ValueError(f"workflow has no block-style {event} event")
    rest = header[1][match.end():]
    end = re.search(r"(?m)^  [A-Za-z_][\w-]*:", rest)
    block = rest[:end.start()] if end else rest
    fields = {}
    lines = block.splitlines()
    index = 0
    while index < len(lines):
        line = lines[index]
        index += 1
        if not line.strip() or line.lstrip().startswith("#"):
            continue
        field = re.fullmatch(r"    ([\w-]+):[ \t]*(.*)", line)
        if field is None or field[1] not in {"branches", "paths", "paths-ignore"}:
            raise ValueError(f"unsupported {event} trigger line: {line!r}")
        key, inline = field.groups()
        if key in fields:
            raise ValueError(f"duplicate {key} trigger field")
        values = []
        if inline:
            if not inline.startswith("[") or not inline.endswith("]"):
                raise ValueError("trigger fields need a literal list")
            values = [_scalar(item) for item in inline[1:-1].split(",")]
        else:
            while index < len(lines):
                item = lines[index]
                if not item.strip() or item.lstrip().startswith("#"):
                    index += 1
                    continue
                value = re.fullmatch(r"      - (.+)", item)
                if value is None:
                    break
                values.append(_scalar(value[1]))
                index += 1
        if not values or len(values) != len(set(values)):
            raise ValueError(f"empty or duplicate {key} trigger list")
        fields[key] = tuple(values)
    if "branches" not in fields or "main" not in fields["branches"]:
        raise ValueError(f"{event} is not enabled on main")
    if "paths" in fields and "paths-ignore" in fields:
        raise ValueError("a GitHub trigger cannot define both paths and paths-ignore")
    for key in ("paths", "paths-ignore"):
        for pattern in fields.get(key, ()):
            _pattern(pattern)
    return {"paths": fields.get("paths"), "paths-ignore": fields.get("paths-ignore")}


def _pattern(pattern):
    recursive = pattern.endswith("/**")
    literal = pattern[:-3] if recursive else pattern
    if "*" in literal:
        # Only a single-segment basename wildcard such as *.md is supported.
        segments = literal.split("/")
        if recursive or "*" in "/".join(segments[:-1]) or literal.count("*") != 1:
            raise ValueError(f"unsupported path filter: {pattern!r}")
        if not re.fullmatch(r"[A-Za-z0-9_./*-]+", literal) or segments[-1] in {"*", ""}:
            raise ValueError(f"unsupported path filter: {pattern!r}")
        return literal, recursive
    if not literal or not re.fullmatch(r"[A-Za-z0-9_./-]+", literal):
        raise ValueError(f"unsupported path filter: {pattern!r}")
    return literal, recursive


def _matches(path, pattern):
    if pattern.endswith("/**"):
        prefix = pattern[:-3]
        return path.startswith(prefix + "/")
    if "*" in pattern:
        rx = "^" + "".join("[^/]*" if ch == "*" else re.escape(ch) for ch in pattern) + "$"
        return re.fullmatch(rx, path) is not None
    return path == pattern


def _covers(upstream, downstream):
    """Return True if ``downstream`` matches every path matched by ``upstream``."""
    source, recursive = _pattern(upstream)
    target, target_recursive = _pattern(downstream)
    if "*" in target:
        return False
    if target_recursive:
        return (recursive and source == target) or source.startswith(target + "/")
    return not recursive and source == target


def _witnesses(pattern):
    if "*" in pattern:
        return (pattern,)
    prefix, recursive = _pattern(pattern)
    if recursive:
        return (prefix + "/trigger.rs", prefix + "/nested/deep/trigger.rs")
    return (prefix,)


def _triggers(trigger, path):
    if trigger["paths"] is None and trigger["paths-ignore"] is None:
        return True
    if trigger["paths"] is not None:
        return any(_matches(path, item) for item in trigger["paths"])
    return not any(_matches(path, item) for item in trigger["paths-ignore"])


def _gate_owners():
    source = ROOT / "scripts/quality/check_required_gates.py"
    tree = ast.parse(source.read_text())
    nodes = [
        node for node in tree.body
        if isinstance(node, ast.AnnAssign)
        and isinstance(node.target, ast.Name)
        and node.target.id == "GATE_WORKFLOWS"
    ]
    if len(nodes) != 1:
        raise ValueError("the required gate owner map must be one literal")
    owners = ast.literal_eval(nodes[0].value)
    if not isinstance(owners, dict) or not owners or not all(
        isinstance(key, str) and isinstance(value, str)
        for key, value in owners.items()
    ):
        raise ValueError("invalid required gate owner map")
    return owners


def _release_workflows():
    source = ROOT / "scripts/quality/check_required_gates.py"
    tree = ast.parse(source.read_text())
    nodes = [
        node for node in tree.body
        if isinstance(node, ast.AnnAssign)
        and isinstance(node.target, ast.Name)
        and node.target.id == "RELEASE_WORKFLOWS"
    ]
    if len(nodes) != 1:
        raise ValueError("the release workflow list must be one literal")
    values = ast.literal_eval(nodes[0].value)
    if not isinstance(values, (list, tuple)) or not values or not all(isinstance(x, str) for x in values):
        raise ValueError("invalid release workflow list")
    return tuple(values)


def _workflows():
    result = {}
    for path in sorted((ROOT / ".github/workflows").glob("*.yml")):
        text = path.read_text()
        names = re.findall(r"^name: (.+)$", text, re.MULTILINE)
        if len(names) != 1 or names[0] in result:
            raise ValueError(f"missing or duplicate workflow name: {path}")
        required = re.findall(r'--require\s+"([^"\n]+)"', text)
        if len(required) != len(re.findall(r"--require\b", text)):
            raise ValueError(f"nonliteral required gate list: {path}")
        if len(required) != len(set(required)):
            raise ValueError(f"duplicate required gate: {path}")
        result[names[0]] = {"path": path, "text": text, "required": tuple(required)}
    return result


def _dependency_failures(workflows, owners):
    failures = []
    for consumer, source in workflows.items():
        if not source["required"]:
            continue
        upstream = _event(source["text"], "pull_request")
        if upstream["paths"] is None or upstream["paths-ignore"] is not None:
            raise ValueError(f"unfiltered prerequisite consumer needs an explicit policy: {consumer}")
        for gate in source["required"]:
            owner = owners[gate]
            target = workflows[owner]
            for event in ("pull_request", "push"):
                downstream = _event(target["text"], event)
                for pattern in upstream["paths"]:
                    if downstream["paths"] is None and downstream["paths-ignore"] is None:
                        continue
                    if downstream["paths"] is not None:
                        if not any(_covers(pattern, item) for item in downstream["paths"]):
                            failures.append((consumer, owner, event, pattern))
                    else:
                        for ignored in downstream["paths-ignore"]:
                            if _covers(ignored, pattern):
                                failures.append((consumer, owner, event, pattern))
                    for witness in _witnesses(pattern):
                        if not _triggers(downstream, witness):
                            failures.append((consumer, owner, event, witness))
    return failures


def _workflow_triggered_by(text, paths, event="pull_request"):
    if re.search(rf"(?m)^  {event}:[ \t]*$", text) is None:
        return None
    trigger = _event(text, event)
    return any(_triggers(trigger, path) for path in paths)


class RequiredTriggerClosureTests(unittest.TestCase):
    def test_prerequisite_path_languages_are_closed(self):
        self.assertEqual(_dependency_failures(_workflows(), _gate_owners()), [])

    def test_required_lists_keep_the_original_gate_counts(self):
        actual = {name: len(value["required"]) for name, value in _workflows().items() if value["required"]}
        self.assertEqual(actual, {
            "Business MTU Budget Required": 15,
            "DPLPMTUD Required": 18,
            "Path State Machine": 4,
        })

    def test_dependency_graph_has_real_owners_and_no_cycles(self):
        workflows, owners = _workflows(), _gate_owners()
        self.assertTrue(set(owners.values()) <= workflows.keys())
        graph = {name: {owners[gate] for gate in item["required"]} for name, item in workflows.items()}
        def visit(name, ancestors):
            self.assertNotIn(name, ancestors, f"same-head prerequisite cycle through {name}")
            for target in graph[name]:
                visit(target, ancestors | {name})
        for name in graph:
            visit(name, set())

    def test_workflow_only_changes_trigger_all_filtered_gate_owners(self):
        workflows, owners = _workflows(), _gate_owners()
        for owner in sorted(set(owners.values())):
            for event in ("pull_request", "push"):
                trigger = _event(workflows[owner]["text"], event)
                for changed in workflows.values():
                    relative = changed["path"].relative_to(ROOT).as_posix()
                    with self.subTest(owner=owner, event=event, changed=relative):
                        self.assertTrue(_triggers(trigger, relative))

    def test_quality_changes_trigger_all_filtered_gate_owners(self):
        workflows, owners = _workflows(), _gate_owners()
        for owner in sorted(set(owners.values())):
            for event in ("pull_request", "push"):
                trigger = _event(workflows[owner]["text"], event)
                for path in (ROOT / "scripts/quality").rglob("*.py"):
                    relative = path.relative_to(ROOT).as_posix()
                    with self.subTest(owner=owner, event=event, changed=relative):
                        self.assertTrue(_triggers(trigger, relative))

    def test_missing_relay_trigger_is_a_dependency_violation(self):
        workflows, owners = _workflows(), _gate_owners()
        mutated = copy.deepcopy(workflows)
        flutter = mutated["Flutter Client"]["text"]
        # Removing the actual recursive Relay entry recreates the PR199 gap.
        flutter = re.sub(r'^      - "client/relay/\*\*"\n', "", flutter, flags=re.MULTILINE)
        self.assertNotEqual(flutter, mutated["Flutter Client"]["text"])
        mutated["Flutter Client"]["text"] = flutter
        findings = _dependency_failures(mutated, owners)
        self.assertIn(("DPLPMTUD Required", "Flutter Client", "pull_request", "client/relay/**"), findings)

    def test_path_coverage_is_directional_and_recursive(self):
        self.assertTrue(_covers("client/relay/**", "client/**"))
        self.assertFalse(_covers("client/**", "client/relay/**"))
        self.assertFalse(_covers("client/relay/**", "client/relay/src/client.rs"))
        self.assertTrue(_covers("client/relay/src/client.rs", "client/relay/**"))
        self.assertFalse(_matches("client/relay-other/client.rs", "client/relay/**"))
        self.assertTrue(_matches("client/relay/a/b/client.rs", "client/relay/**"))

    def test_unsupported_trigger_filters_fail_closed(self):
        for pattern in ("!client/relay/**", "client/*/src/**", "client/relay?.rs", "[ab].rs"):
            with self.subTest(pattern=pattern), self.assertRaises(ValueError):
                _pattern(pattern)
        with self.assertRaises(ValueError):
            _event("on:\n  pull_request:\n    branches: [main]\n    paths: ['client/**']\n    paths-ignore: ['docs/**']\n", "pull_request")
        with self.assertRaises(ValueError):
            _event("on:\n  pull_request:\n    branches: [main]\n    paths-ignore:\n      - '!client/**'\n", "pull_request")

    def test_paths_ignore_only_excludes_documents_and_never_build_inputs(self):
        workflows = _workflows()
        build_inputs = [
            ".github/workflows/ci.yml",
            "scripts/quality/check_required_gates.py",
            "client/daemon/src/transport/session.rs",
            "apps/flutter_client/lib/features/home.dart",
            "apps/flutter_client/lib/core/state/status_store.dart",
            "apps/flutter_client/pubspec.lock",
            "server/api/api.go",
            "server/admin-ui/src/App.tsx",
            "Cargo.lock",
            "deploy/openwrt/Makefile",
            "contracts/dplpmtud_acceptance.json",
            "scripts/openwrt/build.py",
        ]
        seen_ignore = False
        for name, item in workflows.items():
            if re.search(r"(?m)^  pull_request:[ \t]*$", item["text"]) is None:
                continue
            trigger = _event(item["text"], "pull_request")
            if trigger["paths-ignore"] is None:
                continue
            seen_ignore = True
            self.assertTrue(set(trigger["paths-ignore"]) <= DOC_IGNORE_ALLOWED, name)
            for path in build_inputs:
                with self.subTest(workflow=name, path=path):
                    self.assertTrue(_triggers(trigger, path), f"{path} must not be ignored by {name}")
        self.assertTrue(seen_ignore)

    def test_docs_only_pr_triggers_only_repository_policy(self):
        workflows = _workflows()
        triggered = [
            name for name, item in workflows.items()
            if _workflow_triggered_by(item["text"], ["docs/guides/client.md", "README.md"]) is True
        ]
        self.assertEqual(sorted(triggered), ["Repository Policy"])
        policy = workflows["Repository Policy"]["text"]
        self.assertIn("verify_repository.py", policy)
        self.assertIn("check_code_health.py", policy)
        self.assertIn("unittest discover -s scripts/quality/tests", policy)
        self.assertIn("for script in scripts/bootstrap-server.sh", policy)
        # Exactly two always-triggered jobs: policy checks + stable aggregate.
        self.assertEqual(len(re.findall(r"(?m)^  [a-z_]+:\n    name:", policy)), 2)

    def test_unknown_directory_still_triggers_conservative_full_workflows(self):
        workflows = _workflows()
        unknown = ["mystery-new-directory/src/file.txt"]
        triggered = {
            name for name, item in workflows.items()
            if _workflow_triggered_by(item["text"], unknown) is True
        }
        self.assertTrue({
            "Repository Policy", "CI", "Friend Rooms", "OpenWrt Packages",
            "Parallel Rooms", "Rekey Reliability", "Room Connectivity", "Security Audit",
        } <= triggered)

    def test_main_push_triggers_remain_unchanged_and_unfiltered_where_before(self):
        workflows, owners = _workflows(), _gate_owners()
        for owner in sorted(set(owners.values())):
            trigger = _event(workflows[owner]["text"], "push")
            self.assertIsNone(trigger["paths-ignore"], owner)
        # Removed PR-only doc triggers must still be present on the push paths.
        expected_push_docs = {
            ".github/workflows/business-mtu-budget-required.yml": {"docs/reference/networking.md"},
            ".github/workflows/dplpmtud-required.yml": {"docs/reference/networking.md"},
            ".github/workflows/flutter-client.yml": {"docs/reference/networking.md"},
            ".github/workflows/mobile-lifecycle.yml": {
                "docs/explanation/connection-lifecycle.md",
                "docs/reference/networking.md",
            },
            ".github/workflows/nat-topology-gate.yml": {"docs/reference/networking.md"},
            ".github/workflows/package-test.yml": {"docs/reference/networking.md"},
            ".github/workflows/path-observability-required.yml": {"docs/reference/networking.md"},
            ".github/workflows/path-state-machine-required.yml": None,  # unfiltered on push
            ".github/workflows/windows-lifecycle.yml": {"docs/reference/networking.md"},
        }
        for path, docs in expected_push_docs.items():
            trigger = _event((ROOT / path).read_text(), "push")
            if docs is None:
                self.assertIsNone(trigger["paths"])
                continue
            self.assertIsNotNone(trigger["paths"], path)
            for doc in docs:
                self.assertIn(doc, trigger["paths"], path)
        self.assertEqual(len(_release_workflows()), 18)
        self.assertIn("Repository Policy", _release_workflows())


if __name__ == "__main__":
    unittest.main()
