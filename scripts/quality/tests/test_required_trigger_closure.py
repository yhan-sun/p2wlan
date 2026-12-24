"""Check authoritative trigger coverage against the actual same-head gate graph.

The workflows use literal paths, recursive directory prefixes and PR-only
``paths-ignore`` lists for identified pure documentation. This test accepts
only that small filter language and fails on new YAML/filter syntax; it does
not approximate GitHub Actions with Python's different glob rules.
"""

import ast
import copy
import json
import re
import subprocess
import sys
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import classify_changes as classifier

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
        if field is None or field[1] not in {"branches", "paths", "paths-ignore", "types"}:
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
            if pattern.startswith("!"):
                if key == "paths":
                    raise ValueError("paths entries may not negate")
                _pattern(pattern[1:])
            else:
                _pattern(pattern)
    return {
        "paths": fields.get("paths"),
        "paths-ignore": fields.get("paths-ignore"),
        "types": fields.get("types"),
    }


def _pattern(pattern):
    recursive = pattern.endswith("/**")
    literal = pattern[:-3] if recursive else pattern
    if "*" in literal:
        # Only basename wildcards such as *.md or *distribution*.py are supported.
        segments = literal.split("/")
        if recursive or "*" in "/".join(segments[:-1]) or segments[-1] in {"*", ""}:
            raise ValueError(f"unsupported path filter: {pattern!r}")
        if not re.fullmatch(r"[A-Za-z0-9_./*-]+", literal):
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
        matched = False
        for item in trigger["paths"]:
            if _matches(path, item):
                matched = True
        return matched
    ignored = False
    for item in trigger["paths-ignore"]:
        negated = item.startswith("!")
        core = item[1:] if negated else item
        if _matches(path, core):
            ignored = not negated
    return not ignored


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


def _job_definitions(text):
    jobs = text.split("\njobs:\n", 1)[1]
    return re.findall(r"(?m)^  [a-z0-9_-]+:\s*$", jobs)


def _plan_closure_failures(workflows, paths):
    mapping = classifier.load_component_map(ROOT / "scripts/quality/component_map.json")
    raw = json.loads((ROOT / "scripts/quality/component_map.json").read_text(encoding="utf-8"))
    owner_by_check = {
        check: metadata["workflow"] for check, metadata in raw["checks"].items()
    }
    all_checks = set(raw["checks"])
    failures = []
    for path in paths:
        plan = classifier.classify_change_list(
            [classifier.Change("M", None, None, path)], mapping
        )
        checks = all_checks if plan["fallback"] else set(plan["checks"])
        for check in sorted(checks):
            owner = owner_by_check[check]
            triggered = _workflow_triggered_by(workflows[owner]["text"], [path])
            if triggered is not True:
                failures.append((owner, check, path, "no_pr_trigger" if triggered is None else "filtered_out"))
    return failures


class RequiredTriggerClosureTests(unittest.TestCase):
    def test_tracked_paths_trigger_every_planned_owner_workflow(self):
        workflows = _workflows()
        tracked = subprocess.check_output(
            ["git", "-C", str(ROOT), "ls-files"], text=True
        ).splitlines()
        failures = _plan_closure_failures(workflows, tracked)
        self.assertEqual(failures[:20], [])

    def test_rules_self_change_triggers_every_check_owner(self):
        workflows = _workflows()
        raw = json.loads((ROOT / "scripts/quality/component_map.json").read_text(encoding="utf-8"))
        owners = sorted({metadata["workflow"] for metadata in raw["checks"].values()})
        rule = next(item for item in raw["rules"] if item["id"] == "rules-self-change")
        for path in rule["patterns"]:
            triggered = [
                name for name in owners
                if _workflow_triggered_by(workflows[name]["text"], [path]) is True
            ]
            self.assertEqual(triggered, sorted(owners), path)

    def test_legacy_cross_workflow_polling_removed(self):
        for name, item in _workflows().items():
            self.assertNotIn("--require", item["text"], name)
            self.assertNotIn("existing_required_gates", item["text"], name)
            self.assertNotIn("lifecycle_and_topology_gates", item["text"], name)

    def test_workflow_only_change_uses_single_plan_gate(self):
        workflows = _workflows()
        triggered = sorted(
            name for name, item in workflows.items()
            if _workflow_triggered_by(item["text"], [".github/workflows/ci.yml"]) is True
        )
        self.assertEqual(triggered, ["Repository Policy", "Workflow Lint"])

    def test_missing_needed_trigger_pattern_is_detected(self):
        workflows = _workflows()
        mutated = copy.deepcopy(workflows)
        flutter = mutated["Flutter Client"]["text"]
        start = flutter.index('    paths-ignore: [')
        end = flutter.index('\n', start)
        line = flutter[start:end]
        mutated["Flutter Client"]["text"] = (
            flutter[:end - 1] + ", 'apps/flutter_client/**']" + flutter[end:]
        )
        self.assertNotEqual(mutated["Flutter Client"]["text"], flutter)
        failures = _plan_closure_failures(
            mutated, ["apps/flutter_client/lib/features/dashboard/dashboard_page.dart"]
        )
        self.assertTrue(any(owner == "Flutter Client" for owner, *_ in failures))

    def test_path_coverage_is_directional_and_recursive(self):
        self.assertTrue(_covers("client/relay/**", "client/**"))
        self.assertFalse(_covers("client/**", "client/relay/**"))
        self.assertFalse(_covers("client/relay/**", "client/relay/src/client.rs"))
        self.assertTrue(_covers("client/relay/src/client.rs", "client/relay/**"))
        self.assertFalse(_matches("client/relay-other/client.rs", "client/relay/**"))
        self.assertTrue(_matches("client/relay/a/b/client.rs", "client/relay/**"))

    def test_unsupported_trigger_filters_fail_closed(self):
        for pattern in ("client/*/src/**", "client/relay?.rs", "[ab].rs"):
            with self.subTest(pattern=pattern), self.assertRaises(ValueError):
                _pattern(pattern)
        with self.assertRaises(ValueError):
            _event("on:\n  pull_request:\n    branches: [main]\n    paths: ['client/**']\n    paths-ignore: ['docs/**']\n", "pull_request")
        negated = _event("on:\n  pull_request:\n    branches: [main]\n    paths-ignore: ['docs/**', '!docs/reference/networking.md']\n", "pull_request")
        self.assertFalse(_triggers(negated, "docs/guides/client.md"))
        self.assertTrue(_triggers(negated, "docs/reference/networking.md"))
        self.assertTrue(_triggers(negated, "new-unknown/a.rs"))

    def _owned_checks(self, workflow_name):
        mapping = json.loads((ROOT / "scripts/quality/component_map.json").read_text(encoding="utf-8"))
        return {
            check for check, metadata in mapping["checks"].items()
            if metadata["workflow"] == workflow_name
        }

    def _plan_checks(self, path):
        mapping = classifier.load_component_map(ROOT / "scripts/quality/component_map.json")
        plan = classifier.classify_change_list([
            classifier.Change("M", None, None, path)
        ], mapping)
        if plan["fallback"]:
            return None
        return set(plan["checks"])

    def test_paths_ignore_never_removes_a_required_check(self):
        workflows = _workflows()
        sample_paths = [
            ".github/workflows/ci.yml",
            "scripts/quality/check_required_gates.py",
            "client/daemon/src/transport/session.rs",
            "apps/flutter_client/lib/features/dashboard/dashboard_page.dart",
            "apps/flutter_client/lib/features/rooms/rooms_page.dart",
            "apps/flutter_client/lib/shared/widgets/nav.dart",
            "apps/flutter_client/lib/core/state/status_store.dart",
            "apps/flutter_client/pubspec.lock",
            "server/api/api.go",
            "server/api/room_handlers.go",
            "server/admin-ui/src/App.tsx",
            "Cargo.lock",
            "deploy/openwrt/Makefile",
            "contracts/dplpmtud_acceptance.json",
            "scripts/openwrt/build.py",
            "new-unknown-directory/src/file.rs",
        ]
        seen_ignore = False
        for name, item in workflows.items():
            if re.search(r"(?m)^  pull_request:[ \t]*$", item["text"]) is None:
                continue
            trigger = _event(item["text"], "pull_request")
            if trigger["paths-ignore"] is None:
                continue
            seen_ignore = True
            owned = self._owned_checks(name)
            self.assertTrue(owned, f"PR-filtered workflow {name} must own a classified check")
            for path in sample_paths:
                plan_checks = self._plan_checks(path)
                if plan_checks is None:
                    self.assertTrue(_triggers(trigger, path), f"fallback path {path} must trigger {name}")
                    continue
                if plan_checks & owned:
                    self.assertTrue(_triggers(trigger, path), f"{path} must trigger {name}")
        self.assertTrue(seen_ignore)

    def test_pure_flutter_ui_triggers_only_policy_and_flutter_client_within_target(self):
        workflows = _workflows()
        paths = [
            "apps/flutter_client/lib/features/dashboard/dashboard_page.dart",
            "apps/flutter_client/lib/shared/widgets/nav.dart",
        ]
        triggered = sorted(
            name for name, item in workflows.items()
            if _workflow_triggered_by(item["text"], paths) is True
        )
        self.assertEqual(triggered, ["Flutter Client", "Repository Policy"])
        job_count = sum(len(_job_definitions(workflows[name]["text"])) for name in triggered)
        self.assertEqual(job_count, 9)
        self.assertLessEqual(job_count, 10)
        self.assertGreaterEqual(job_count, 6)
        flutter = workflows["Flutter Client"]["text"]
        self.assertIn("needs: plan", flutter)
        for check in ("flutter_analyze", "flutter_android", "flutter_ios", "flutter_macos", "flutter_linux", "flutter_windows"):
            self.assertIn(f"',{check},'", flutter)

    def test_admin_ui_triggers_policy_and_ci_within_target(self):
        workflows = _workflows()
        triggered = sorted(
            name for name, item in workflows.items()
            if _workflow_triggered_by(item["text"], ["server/admin-ui/src/App.tsx"]) is True
        )
        self.assertEqual(triggered, ["CI", "Repository Policy"])
        job_count = sum(len(_job_definitions(workflows[name]["text"])) for name in triggered)
        self.assertLessEqual(job_count, 10)
        self.assertGreaterEqual(job_count, 4)

    def test_go_api_triggers_only_go_owners_within_target(self):
        workflows = _workflows()
        triggered = sorted(
            name for name, item in workflows.items()
            if _workflow_triggered_by(item["text"], ["server/api/api.go"]) is True
        )
        self.assertEqual(
            triggered,
            ["CI", "Repository Policy", "Self-hosted Server", "Windows Server Candidate"],
        )
        job_count = sum(len(_job_definitions(workflows[name]["text"])) for name in triggered)
        self.assertLessEqual(job_count, 12)
        self.assertGreaterEqual(job_count, 8)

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
            "Repository Policy", "CI", "OpenWrt Packages",
            "Rekey Reliability", "Room Connectivity", "Security Audit",
        } <= triggered)

    def test_fallback_paths_trigger_every_check_owner(self):
        workflows = _workflows()
        raw = json.loads((ROOT / "scripts/quality/component_map.json").read_text(encoding="utf-8"))
        owners = sorted({metadata["workflow"] for metadata in raw["checks"].values()})
        mapping = classifier.load_component_map(ROOT / "scripts/quality/component_map.json")
        for path in (
            "new-unknown/a.rs",
            "new-unknown/nested/deeper/file.txt",
            "unknown_root.txt",
            "scripts/unknown.py",
            "contracts/unknown.json",
            "contracts/new-contract-dir/unknown.json",
        ):
            with self.subTest(path=path):
                plan = classifier.classify_change_list(
                    [classifier.Change("A", None, None, path)], mapping
                )
                self.assertTrue(plan["fallback"], path)
                triggered = sorted(
                    name for name in owners
                    if _workflow_triggered_by(workflows[name]["text"], [path]) is True
                )
                self.assertEqual(triggered, owners, path)

    def test_rename_delete_and_mixed_component_changes_trigger_planned_owners(self):
        workflows = _workflows()
        mapping = classifier.load_component_map(ROOT / "scripts/quality/component_map.json")
        raw = json.loads((ROOT / "scripts/quality/component_map.json").read_text(encoding="utf-8"))
        owners_by_check = {
            check: metadata["workflow"] for check, metadata in raw["checks"].items()
        }
        objects = [
            classifier.Change("R", "client/daemon/src/transport/session.rs", "server/api/room_handlers.go", None),
            classifier.Change("D", None, None, "apps/flutter_client/lib/features/rooms/rooms_page.dart"),
            classifier.Change("M", None, None, "server/admin-ui/src/App.tsx"),
            classifier.Change("M", None, None, "contracts/dplpmtud_acceptance.json"),
            classifier.Change("M", None, None, "docs/guides/client.md"),
        ]
        plan = classifier.classify_change_list(objects, mapping)
        paths = [
            path for change in objects for path in change.paths()
        ]
        self.assertIn("client/daemon/src/transport/session.rs", paths)
        self.assertIn("server/api/room_handlers.go", paths)
        for check in plan["checks"]:
            owner = owners_by_check[check]
            triggered = _workflow_triggered_by(workflows[owner]["text"], paths)
            self.assertIs(triggered, True, (check, owner, paths))

    def test_generated_pr_triggers_are_current(self):
        sys.path.insert(0, str(ROOT / "scripts/quality"))
        import render_pr_triggers
        self.assertEqual(render_pr_triggers.render_all(check=True), [])

    def test_ci_full_labeled_event_is_subscribed_and_paths_not_blocked(self):
        workflows = _workflows()
        raw = json.loads((ROOT / "scripts/quality/component_map.json").read_text(encoding="utf-8"))
        full_workflows = {
            "Business MTU Budget Required": "client/daemon/src/transport/session.rs",
            "DPLPMTUD Required": "client/daemon/src/transport/session.rs",
            "NAT Topology Gate": "client/daemon/src/transport/session.rs",
            "OpenWrt Packages": "deploy/openwrt/Makefile",
            "Rekey Reliability": "client/daemon/src/transport/session.rs",
        }
        for name, sample in full_workflows.items():
            with self.subTest(workflow=name, path=sample):
                trigger = _event(workflows[name]["text"], "pull_request")
                self.assertIn("labeled", trigger["types"] or ())
                self.assertTrue(_triggers(trigger, sample))
        # Matrix planner treats labeled pull_request events with ci:full as full.
        import ci_matrix_plan
        event = {"pull_request": {"labels": [{"name": "ci:full"}]}}
        for profile in ("business-mtu", "dplpmtud", "nat-topology"):
            matrix, mode, reason = ci_matrix_plan.choose_matrix(
                profile, "pull_request", event, ROOT
            )
            self.assertEqual(mode, "full", profile)
            self.assertEqual(reason, "label=ci:full", profile)
            self.assertEqual(matrix, dict(ci_matrix_plan.PROFILES[profile]["full"]), profile)
        # Inline openwrt/rekey expressions mention ci:full and labeled types.
        for file_name in ("openwrt.yml", "rekey-reliability.yml"):
            text = (ROOT / ".github/workflows" / file_name).read_text(encoding="utf-8")
            self.assertIn("github.event.pull_request.labels.*.name", text)
            self.assertIn("ci:full", text)
            self.assertIn("labeled", _event(text, "pull_request")["types"] or ())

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
