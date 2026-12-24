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
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import check_required_gates as gates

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
        "branches": fields.get("branches"),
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
    # The controlled full-verification entry is event/label-gated, not a
    # path-triggered check owner; tests exercise it explicitly.
    if "name: CI Full Verification" in text:
        return False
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
        # Flutter Client adds one lightweight Draft deferral marker definition;
        # pure UI still executes only plan + Analyze/Test on Draft.
        self.assertEqual(job_count, 10)
        self.assertLessEqual(job_count, 11)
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

    def test_ci_full_controlled_entry_and_label_behaviors(self):
        workflows = _workflows()
        files = ROOT / ".github/workflows"
        entry = workflows["CI Full Verification"]["text"]
        trigger = _event(entry, "pull_request")
        self.assertIsNone(trigger["paths"])
        self.assertIsNone(trigger["paths-ignore"])
        self.assertEqual(set(trigger["types"]), {"labeled", "unlabeled"})
        self.assertNotIn("synchronize", trigger["types"])
        self.assertNotIn("reopened", trigger["types"])
        self.assertIn("cancel-in-progress: true", entry)
        self.assertIn("github.event.label.name != 'ci:full'", entry)
        self.assertIn("&& github.run_id || 'active'", entry)
        self.assertIn("github.event.action == 'labeled'", entry)
        self.assertIn("github.event.label.name == 'ci:full'", entry)
        self.assertNotIn("contains(github.event.pull_request.labels.*.name, 'ci:full')", entry)
        self.assertIn("request-guard:", entry)
        self.assertIn("scripts/quality/full_matrix_request.py", entry)
        self.assertIn("needs.request-guard.outputs.proceed == 'true'", entry)
        for caller in gates.FULL_ENTRY_CALLS:
            section = entry.split(f"  {caller}:\n", 1)[1].split("\n\n", 1)[0]
            self.assertIn("full_matrix: true", section)
            self.assertIn("needs: request-guard", section)
            self.assertIn("needs.request-guard.outputs.proceed == 'true'", section)
            self.assertIn("github.event.action == 'labeled'", section)
            self.assertIn("github.event.label.name == 'ci:full'", section)
        self.assertIn("./.github/workflows/business-mtu-budget-required.yml", entry)
        self.assertIn("./.github/workflows/dplpmtud-required.yml", entry)
        self.assertIn("./.github/workflows/nat-topology-gate.yml", entry)
        self.assertIn("./.github/workflows/openwrt.yml", entry)
        self.assertIn("./.github/workflows/rekey-reliability.yml", entry)
        # Normal path-filtered workflows do not subscribe labeled and do not
        # duplicate label logic; the controlled entry owns ci:full.
        for name in ("Business MTU Budget Required", "DPLPMTUD Required",
                     "NAT Topology Gate", "OpenWrt Packages", "Rekey Reliability"):
            text = workflows[name]["text"]
            normal = _event(text, "pull_request")
            self.assertNotIn("labeled", normal["types"] or (), name)
            self.assertIn("workflow_call:", text, name)
            self.assertIn("full_matrix", text, name)
        # Pure docs/UI paths are still not path-triggered for heavy workflows,
        # while the no-path controlled entry is available for label events.
        for path in (
            "docs/guides/client.md",
            "apps/flutter_client/lib/features/dashboard/dashboard_page.dart",
        ):
            for name in ("Business MTU Budget Required", "DPLPMTUD Required",
                         "NAT Topology Gate", "OpenWrt Packages", "Rekey Reliability"):
                self.assertFalse(_workflow_triggered_by(workflows[name]["text"], [path]), (name, path))
        # Repository Policy subscribes explicit request/Ready and reconciles
        # SHA-bound full evidence without persistent-label requirements.
        policy_text = workflows["Repository Policy"]["text"]
        policy_trigger = _event(policy_text, "pull_request")
        self.assertIn("labeled", policy_trigger["types"] or ())
        self.assertIn("unlabeled", policy_trigger["types"] or ())
        self.assertIn("ready_for_review", policy_trigger["types"] or ())
        self.assertIn("FULL_REQUEST_EXPLICIT:", policy_text)
        self.assertIn("--plan-full-matrix", policy_text)
        self.assertIn("--plan-full-matrix-if-requested", policy_text)
        self.assertNotIn("CI_FULL:", policy_text)
        self.assertNotIn("contains(github.event.pull_request.labels", policy_text)

    def test_draft_triggers_components_with_flutter_slice_deferral_only(self):
        workflows = _workflows()
        owners = sorted({
            metadata["workflow"]
            for metadata in json.loads(
                (ROOT / "scripts/quality/component_map.json").read_text(encoding="utf-8")
            )["checks"].values()
        })
        for name in owners:
            if name == "Repository Policy":
                continue
            text = workflows[name]["text"]
            trigger = _event(text, "pull_request")
            if name == "Flutter Client":
                # Draft slice: Ready triggers rerun path-selected analysis and
                # deferred platforms; only the Draft deferral marker remains.
                self.assertEqual(
                    set(trigger["types"] or ()),
                    {"opened", "synchronize", "reopened", "ready_for_review"},
                )
                self.assertIn("Draft deferral marker", text)
                self.assertNotIn("Ready continuation marker", text)
                self.assertNotIn("ready-continuation-marker:", text)
                self.assertIn("github.event.pull_request.draft != true", text)
                self.assertNotIn("github.event.action != 'ready_for_review'", text)
                marker = text.split("  draft-deferral-marker:\n", 1)[1].split("  plan:", 1)[0]
                self.assertIn("needs: plan", marker)
                self.assertIn("needs.plan.outputs.fallback == 'true'", marker)
                self.assertIn("flutter_android", marker)
                continue
            if name == "Package Test Builds":
                self.assertEqual(
                    set(trigger["types"] or ()),
                    {"opened", "synchronize", "reopened", "ready_for_review"},
                )
                self.assertIn("Draft deferral marker", text)
                self.assertIn("github.event.pull_request.draft == true", text)
                self.assertIn("github.event.pull_request.draft != true", text)
                continue
            self.assertIn(trigger["types"], (None, ()), name)
            self.assertNotIn("github.event.pull_request.draft", text, name)
        # Repository Policy only defers its external aggregate step for Draft;
        # the policy job itself remains unconditional and runs all policy tests.
        policy_text = workflows["Repository Policy"]["text"]
        policy_job = policy_text.split("  policy:\n", 1)[1].split("  required:\n", 1)[0]
        self.assertNotIn("github.event.pull_request.draft", policy_job)
        required_job = policy_text.split("  required:\n", 1)[1]
        self.assertIn("github.event.pull_request.draft", required_job)
        # Other network heavy workflows remain untouched by the first slice.
        for name in ("Business MTU Budget Required", "DPLPMTUD Required",
                     "NAT Topology Gate", "OpenWrt Packages", "Rekey Reliability"):
            self.assertNotIn("github.event.pull_request.draft", workflows[name]["text"], name)

    def test_render_preserves_explicit_ready_for_review_types_and_flutter_slice(self):
        sys.path.insert(0, str(ROOT / "scripts/quality"))
        import render_pr_triggers
        text = (ROOT / ".github/workflows/flutter-client.yml").read_text(encoding="utf-8")
        trigger = _event(text, "pull_request")
        self.assertIn("ready_for_review", trigger["types"] or ())
        rendered = render_pr_triggers.render_text(
            text, "Flutter Client",
            render_pr_triggers.trigger_patterns("Flutter Client"),
        )
        self.assertIn("types: [opened, synchronize, reopened, ready_for_review]", rendered)
        self.assertIn("draft-deferral-marker:", text)
        self.assertNotIn("ready-continuation-marker:", text)
        # Analyze/test remains the lightweight Draft path and reruns on Ready
        # per plan; all five platform builds are Draft-deferred.
        jobs = text.split("\njobs:\n", 1)[1]
        marker = jobs.split("  draft-deferral-marker:\n", 1)[1].split("  plan:\n", 1)[0]
        self.assertIn("defaults:\n      run:\n        working-directory: .", marker)
        self.assertIn("working-directory: apps/flutter_client", text)
        analyze = jobs.split("  analyze-test:\n", 1)[1].split("\n  android:\n", 1)[0]
        self.assertNotIn("ready_for_review", analyze)
        self.assertNotIn("draft != true", analyze)
        self.assertIn("',flutter_analyze,'", analyze)
        for jid in ("android", "linux", "macos", "windows", "ios"):
            section = jobs.split(f"  {jid}:\n", 1)[1]
            section = re.split(r"(?m)^  [a-z0-9_-]+:\s*$", section, maxsplit=1)[0]
            self.assertIn("github.event.pull_request.draft != true", section, jid)
        # Main push and release paths are not Draft-filtered.
        push_trigger = _event(text, "push")
        self.assertIsNone(push_trigger.get("types") if isinstance(push_trigger, dict) else None)

    def test_package_test_draft_deferral_slice_contract(self):
        workflows = _workflows()
        text = workflows["Package Test Builds"]["text"]
        trigger = _event(text, "pull_request")
        self.assertEqual(
            set(trigger["types"] or ()),
            {"opened", "synchronize", "reopened", "ready_for_review"},
        )
        self.assertIsNone(trigger["paths"])
        # path filter stays generated from component_map; main/manual retained.
        self.assertIsNotNone(trigger["paths-ignore"])
        self.assertIn("  workflow_dispatch:", text)
        push = _event(text, "push")
        self.assertIn("main", push["branches"])
        self.assertIsNone(push.get("types") if isinstance(push, dict) else None)
        jobs = text.split("\njobs:\n", 1)[1]
        marker = jobs.split("  draft-deferral-marker:\n", 1)[1].split("  macos-arm64:", 1)[0]
        self.assertIn("github.event_name == 'pull_request'", marker)
        self.assertIn("github.event.pull_request.draft == true", marker)
        self.assertIn("runs-on: ubuntu-latest", marker)
        self.assertIn("timeout-minutes: 2", marker)
        self.assertNotIn("checkout", marker)
        macos = jobs.split("  macos-arm64:\n", 1)[1].split("  android-arm64:", 1)[0]
        android = jobs.split("  android-arm64:\n", 1)[1]
        for section, name in ((macos, "macOS arm64 test DMG"), (android, "Android arm64 test APK")):
            self.assertIn("github.event.pull_request.draft != true", section, name)
        self.assertNotIn("github.event.pull_request.draft", macos.split("steps:", 1)[1])
        self.assertNotIn("github.event.pull_request.draft", android.split("steps:", 1)[1])
        self.assertNotIn("  plan:", jobs)

    def test_ci_full_plan_matrix_gate_requires_full_entry(self):
        entry_jobs = []
        for caller, owner in gates.FULL_ENTRY_CALLS.items():
            entry_jobs.extend(
                job for job in (f"{caller} / {name}" for name in gates.RELEASE_REQUIRED_JOBS[owner])
            )
        run = gates.WorkflowRun(
            run_id=1, workflow_name=gates.FULL_ENTRY_WORKFLOW, event="pull_request",
            head_sha="a" * 40, status="completed", conclusion="success",
            run_attempt=1, created_at="2026-01-01T00:00:00Z",
            jobs=tuple(gates.JobResult(name, "completed", "success") for name in entry_jobs),
        )
        checks = sorted(gates.FULL_ENTRY_CHECKS)
        for check in checks:
            self.assertIs(
                gates.classify_check(check, [run], head_sha="a" * 40, full_matrix=True).state,
                gates.GateState.PASS,
                check,
            )
        partial = gates.WorkflowRun(
            **{**run.__dict__,
               "jobs": tuple(
                   item for item in run.jobs
                   if item.name != "openwrt-full / OpenWrt 25.12 x64"
               )}
        )
        self.assertIs(
            gates.classify_check("openwrt", [partial], head_sha="a" * 40, full_matrix=True).state,
            gates.GateState.MISSING,
        )
    def test_release_main_push_triggers_are_unfiltered_and_cover_all_paths(self):
        workflows, owners = _workflows(), _gate_owners()
        release = _release_workflows()
        samples = [
            "docs/guides/client.md",
            "README.md",
            "apps/flutter_client/lib/features/dashboard/dashboard_page.dart",
            "apps/flutter_client/lib/shared/widgets/nav.dart",
            "server/api/api.go",
            "server/go.mod",
            "client/daemon/src/transport/session.rs",
            "Cargo.toml",
            "Cargo.lock",
            "apps/flutter_client/pubspec.yaml",
            ".github/workflows/release.yml",
            "scripts/release/verify_release_set.py",
        ]
        for workflow in release:
            with self.subTest(workflow=workflow):
                trigger = _event(workflows[workflow]["text"], "push")
                self.assertIsNone(trigger["paths"], workflow)
                self.assertIsNone(trigger["paths-ignore"], workflow)
                self.assertIn("main", trigger["branches"])
                for sample in samples:
                    self.assertTrue(_triggers(trigger, sample), (workflow, sample))
        for owner in sorted(set(owners.values())):
            trigger = _event(workflows[owner]["text"], "push")
            self.assertIsNone(trigger["paths"], owner)
            self.assertIsNone(trigger["paths-ignore"], owner)
        self.assertEqual(len(release), 18)
        self.assertIn("Repository Policy", release)


if __name__ == "__main__":
    unittest.main()
