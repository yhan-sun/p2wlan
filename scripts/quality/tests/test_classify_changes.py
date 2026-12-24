import contextlib
import io
import json
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import classify_changes as cc
import replay_classification as replay

ROOT = Path(__file__).resolve().parents[3]
MAP_PATH = ROOT / "scripts/quality/component_map.json"


def load_map():
    return cc.load_component_map(MAP_PATH)


def plan_for_paths(*paths, status="M"):
    changes = [
        cc.Change(status=status, old_path=path if status == "D" else None,
                  new_path=path if status == "A" else None,
                  path=path if status not in {"A", "D", "R", "C"} else (path if status in {"A", "D"} else None))
        for path in paths
    ]
    return cc.classify_change_list(changes, load_map())


def diff_z(*records):
    parts = []
    for record in records:
        parts.extend(record)
    return ("\x00".join(parts) + "\x00").encode("utf-8")


class MapValidityTests(unittest.TestCase):
    def test_map_loads_and_full_required_covers_all_checks(self):
        mapping = load_map()
        self.assertIn("policy", mapping.always_checks)
        self.assertEqual(
            set(mapping.components["full_required"]), set(mapping.checks)
        )

    def test_every_check_owner_is_a_real_workflow(self):
        mapping = load_map()
        names = set()
        for path in sorted((ROOT / ".github/workflows").glob("*.yml")):
            text = path.read_text(encoding="utf-8")
            for line in text.splitlines():
                if line.startswith("name:"):
                    names.add(line[len("name:"):].strip())
                    break
        raw = json.loads(MAP_PATH.read_text(encoding="utf-8"))
        missing = [
            (check, meta["workflow"])
            for check, meta in raw["checks"].items()
            if meta["workflow"] not in names
        ]
        self.assertEqual(missing, [])

    def test_every_tracked_path_matches_a_rule(self):
        mapping = load_map()
        tracked = subprocess.check_output(
            ["git", "-C", str(ROOT), "ls-files"], text=True
        ).splitlines()
        self.assertTrue(tracked)
        unmatched = []
        for path in tracked:
            rule_id, components = cc._classify_path(path, mapping)
            if rule_id is None:
                unmatched.append(path)
        self.assertEqual(unmatched, [])

    def test_rules_self_change_falls_back_to_full(self):
        mapping = load_map()
        for path in (
            "scripts/quality/classify_changes.py",
            "scripts/quality/component_map.json",
            "scripts/quality/check_required_gates.py",
        ):
            plan = plan_for_paths(path)
            self.assertTrue(plan["fallback"], path)
            self.assertEqual(plan["fallback_reason"], "full_required_rule")
            self.assertEqual(set(plan["checks"]), set(mapping.checks))

    def test_unsupported_patterns_rejected(self):
        base = json.loads(MAP_PATH.read_text(encoding="utf-8"))
        for pattern in ("!docs/**", "docs/*/a", "a/**/b", "/docs/a", "docs/a?b", "docs/[ab]"):
            with self.subTest(pattern=pattern):
                data = json.loads(json.dumps(base))
                data["rules"][0]["patterns"] = [pattern]
                with tempfile.TemporaryDirectory() as temp:
                    map_path = Path(temp) / "map.json"
                    map_path.write_text(json.dumps(data), encoding="utf-8")
                    with self.assertRaises(cc.ComponentMapError):
                        cc.load_component_map(map_path)

    def test_broken_map_is_rejected(self):
        base = json.loads(MAP_PATH.read_text(encoding="utf-8"))
        cases = []
        case = json.loads(json.dumps(base)); case["schema"] = 2; cases.append(case)
        case = json.loads(json.dumps(base)); case["always_checks"] = ["nope"]; cases.append(case)
        case = json.loads(json.dumps(base)); case["components"]["full_required"]["checks"] = ["policy"]; cases.append(case)
        case = json.loads(json.dumps(base)); case["rules"][1]["components"] = ["missing_component"]; cases.append(case)
        for data in cases:
            with tempfile.TemporaryDirectory() as temp:
                map_path = Path(temp) / "map.json"
                map_path.write_text(json.dumps(data), encoding="utf-8")
                with self.assertRaises(cc.ComponentMapError):
                    cc.load_component_map(map_path)


class ClassificationSemanticsTests(unittest.TestCase):
    def test_docs_only_runs_only_policy(self):
        plan = plan_for_paths("docs/guides/client.md", "README.md")
        self.assertFalse(plan["fallback"])
        self.assertEqual(plan["checks"], ["policy"])
        self.assertEqual(plan["components"], ["docs"])

    def test_network_doc_is_a_real_doc_not_an_mtu_build_input(self):
        plan = plan_for_paths("docs/reference/networking.md")
        self.assertEqual(plan["checks"], ["policy"])

    def test_release_contract_doc_adds_contract_check(self):
        plan = plan_for_paths("docs/reference/release-contract.md")
        self.assertFalse(plan["fallback"])
        self.assertIn("release_contract", plan["checks"])
        self.assertIn("policy", plan["checks"])

    def test_pure_flutter_ui_skips_platform_builds_and_lifecycle(self):
        checks = set(plan_for_paths("apps/flutter_client/lib/features/dashboard/dashboard_page.dart")["checks"])
        self.assertIn("flutter_analyze", checks)
        self.assertIn("policy", checks)
        for skipped in (
            "flutter_android", "flutter_ios", "flutter_macos", "flutter_linux",
            "flutter_windows", "package_test", "mobile_lifecycle",
            "windows_lifecycle", "path_observability", "openwrt",
            "security_deps_flutter",
        ):
            self.assertNotIn(skipped, checks)

    def test_flutter_state_or_lifecycle_is_not_pure_ui(self):
        state_checks = set(plan_for_paths("apps/flutter_client/lib/core/daemon/controller.dart")["checks"])
        self.assertIn("flutter_analyze", state_checks)
        self.assertIn("windows_pid_identity", state_checks)
        self.assertIn("windows_lifecycle", state_checks)
        self.assertIn("mobile_lifecycle", state_checks)
        lifecycle_checks = set(plan_for_paths("apps/flutter_client/lib/core/lifecycle/coordinator.dart")["checks"])
        self.assertIn("mobile_lifecycle", lifecycle_checks)
        self.assertIn("windows_lifecycle", lifecycle_checks)
        self.assertNotIn("flutter_android", lifecycle_checks)

    def test_flutter_native_platform_only_its_platform(self):
        android = set(plan_for_paths("apps/flutter_client/android/app/build.gradle")["checks"])
        self.assertIn("flutter_android", android)
        self.assertIn("mobile_lifecycle", android)
        self.assertIn("package_test", android)
        for skipped in ("flutter_ios", "flutter_macos", "flutter_linux", "flutter_windows"):
            self.assertNotIn(skipped, android)
        ios = set(plan_for_paths("apps/flutter_client/ios/Runner/Info.plist")["checks"])
        self.assertIn("flutter_ios", ios)
        self.assertNotIn("flutter_android", ios)
        self.assertNotIn("package_test", ios)

    def test_flutter_dependencies_trigger_all_platforms_and_security_audit(self):
        checks = set(plan_for_paths("apps/flutter_client/pubspec.lock")["checks"])
        for expected in (
            "flutter_analyze", "flutter_android", "flutter_ios", "flutter_macos",
            "flutter_linux", "flutter_windows", "package_test", "mobile_lifecycle",
            "security_deps_flutter", "policy",
        ):
            self.assertIn(expected, checks)

    def test_go_server_change_skips_rust_and_flutter(self):
        checks = set(plan_for_paths("server/api/api.go")["checks"])
        self.assertIn("go", checks)
        self.assertIn("policy", checks)
        for skipped in (
            "rust", "rust_windows", "flutter_analyze", "flutter_android",
            "flutter_windows", "windows_lifecycle", "mobile_lifecycle",
            "security_deps_go",
        ):
            self.assertNotIn(skipped, checks)

    def test_admin_ui_change_requires_admin_and_go(self):
        checks = set(plan_for_paths("server/admin-ui/src/App.tsx")["checks"])
        self.assertIn("admin_ui", checks)
        self.assertIn("go", checks)
        self.assertNotIn("rust", checks)
        self.assertNotIn("flutter_analyze", checks)

    def test_go_dependency_change_triggers_audit(self):
        checks = set(plan_for_paths("server/go.sum")["checks"])
        self.assertIn("go", checks)
        self.assertIn("security_deps_go", checks)

    def test_cargo_lock_shared_consumer_contracts(self):
        checks = set(plan_for_paths("Cargo.lock")["checks"])
        for expected in ("rust", "rust_windows", "security_deps_rust", "openwrt", "policy"):
            self.assertIn(expected, checks)

    def test_daemon_dplpmtud_is_targeted(self):
        checks = set(plan_for_paths("client/daemon/src/dplpmtud/state_machine.rs")["checks"])
        self.assertIn("dplpmtud", checks)
        self.assertIn("business_mtu", checks)
        self.assertIn("rust", checks)
        for skipped in (
            "flutter_analyze", "flutter_android", "openwrt", "package_test",
            "windows_lifecycle", "mobile_lifecycle", "parallel_rooms",
            "security_deps_rust",
        ):
            self.assertNotIn(skipped, checks)

    def test_daemon_transport_is_targeted_to_daemon_checks(self):
        checks = set(plan_for_paths("client/daemon/src/transport/session.rs")["checks"])
        for expected in (
            "rust", "rust_windows", "business_mtu", "dplpmtud",
            "path_state_machine", "path_observability", "nat_topology",
            "rekey", "policy",
        ):
            self.assertIn(expected, checks)
        for skipped in (
            "flutter_analyze", "flutter_android", "flutter_macos",
            "package_test", "openwrt", "windows_lifecycle",
            "mobile_lifecycle", "parallel_rooms", "room_connectivity",
            "subnet_routing", "security_deps_rust", "selfhost",
        ):
            self.assertNotIn(skipped, checks)

    def test_daemon_unknown_file_uses_conservative_daemon_rule(self):
        checks = set(plan_for_paths("client/daemon/src/some_new_module.rs")["checks"])
        self.assertFalse(plan_for_paths("client/daemon/src/some_new_module.rs")["fallback"])
        self.assertTrue(
            {"rust", "rust_windows", "business_mtu", "dplpmtud", "path_state_machine",
             "path_observability", "nat_topology", "rekey", "windows_lifecycle",
             "mobile_lifecycle", "room_connectivity", "subnet_routing"} <= checks
        )

    def test_mixed_changes_union_checks(self):
        plan = plan_for_paths(
            "docs/guide.md",
            "client/daemon/src/transport/session.rs",
            "server/api/api.go",
        )
        checks = set(plan["checks"])
        self.assertIn("rust", checks)
        self.assertIn("go", checks)
        self.assertIn("dplpmtud", checks)
        self.assertIn("policy", checks)
        self.assertFalse(plan["fallback"])

    def test_unknown_directory_falls_back_to_full(self):
        mapping = load_map()
        plan = plan_for_paths("new-component/src/thing.rs")
        self.assertTrue(plan["fallback"])
        self.assertEqual(plan["fallback_reason"], "unknown_path")
        self.assertEqual(plan["unknown_paths"], ["new-component/src/thing.rs"])
        self.assertEqual(set(plan["checks"]), set(mapping.checks))
        self.assertIn("unknown", plan["components"])

    def test_unknown_file_within_known_deep_tree_falls_back(self):
        plan = plan_for_paths("scripts/new-tool/do_thing.sh")
        self.assertTrue(plan["fallback"])
        self.assertEqual(plan["fallback_reason"], "unknown_path")

    def test_empty_change_set_falls_back(self):
        plan = cc.classify_change_list([], load_map())
        self.assertTrue(plan["fallback"])
        self.assertEqual(plan["fallback_reason"], "empty_changes")

    def test_max_paths_exceeded_falls_back(self):
        changes = [
            cc.Change(status="M", old_path=None, new_path=None, path="docs/a.md")
            for _ in range(3)
        ]
        plan = cc.classify_change_list(changes, load_map(), max_paths=2)
        self.assertTrue(plan["fallback"])
        self.assertEqual(plan["fallback_reason"], "too_many_changes")


class DiffParsingTests(unittest.TestCase):
    def test_name_status_z_add_delete_modify(self):
        raw = diff_z(
            ("A", "docs/new file.md"),
            ("D", "client/daemon/src/old.rs"),
            ("M", "server/api/中文 文件.go"),
        )
        changes = cc.parse_name_status_z(raw)
        self.assertEqual([c.status for c in changes], ["A", "D", "M"])
        plan = cc.classify_change_list(changes, load_map())
        self.assertFalse(plan["fallback"])
        self.assertIn("rust", plan["checks"])
        self.assertIn("go", plan["checks"])
        self.assertIn("policy", plan["checks"])
        self.assertIn("server/api/中文 文件.go", plan["changed_paths"])
        # Deletion is classified by its old path, not ignored.
        deleted = [c for c in plan["changes"] if c["status"] == "D"][0]
        self.assertIn("rust", deleted["checks"])

    def test_rename_classifies_both_old_and_new_paths(self):
        raw = diff_z(
            ("R100", "docs/旧 文档.md", "client/daemon/src/transport/新 模块.rs"),
        )
        changes = cc.parse_name_status_z(raw)
        self.assertEqual(len(changes), 1)
        plan = cc.classify_change_list(changes, load_map())
        self.assertFalse(plan["fallback"])
        self.assertIn("policy", plan["checks"])
        self.assertIn("rust", plan["checks"])
        self.assertIn("dplpmtud", plan["checks"])
        self.assertEqual(
            plan["components"],
            sorted(["docs", "transport_core"]),
        )
        self.assertEqual(
            set(plan["changed_paths"]),
            {"docs/旧 文档.md", "client/daemon/src/transport/新 模块.rs"},
        )

    def test_rename_to_unknown_directory_falls_back_full(self):
        raw = diff_z(("R100", "docs/a.md", "mystery/new.rs"))
        plan = cc.classify_diff_bytes(load_map(), raw)
        self.assertTrue(plan["fallback"])
        self.assertEqual(plan["fallback_reason"], "unknown_path")
        self.assertEqual(plan["unknown_paths"], ["mystery/new.rs"])

    def test_copy_status_classifies_both_paths(self):
        raw = diff_z(("C090", "docs/a.md", "scripts/quality/classify_changes.py"))
        plan = cc.classify_diff_bytes(load_map(), raw)
        self.assertTrue(plan["fallback"])
        self.assertEqual(plan["fallback_reason"], "full_required_rule")

    def test_truncated_or_malformed_stream_raises(self):
        for raw in (b"A\x00docs/a.md", b"R100\x00docs/a.md\x00", b"Z\x00docs/a.md\x00", b""):
            with self.subTest(raw=raw):
                if raw == b"":
                    self.assertEqual(cc.parse_name_status_z(raw), [])
                else:
                    with self.assertRaises(cc.ChangeParseError):
                        cc.parse_name_status_z(raw)

    def test_invalid_paths_and_non_utf8_rejected(self):
        for raw in (b"A\x00/etc/passwd\x00", b"A\x00../escape\x00", b"A\x00docs//a\x00", b"A\x00\xff\x00"):
            with self.subTest(raw=raw), self.assertRaises(cc.ChangeParseError):
                cc.parse_name_status_z(raw)

    def test_classify_diff_bytes_failure_falls_back_full(self):
        mapping = load_map()
        for raw in (b"Z\x00docs/a.md\x00", b"A\x00docs/a.md"):
            plan = cc.classify_diff_bytes(mapping, raw)
            self.assertTrue(plan["fallback"])
            self.assertEqual(plan["fallback_reason"], "diff_parse_error")
            self.assertEqual(set(plan["checks"]), set(mapping.checks))


class GitIntegrationAndCliTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.repo = Path(self.temp.name)
        subprocess.run(["git", "init", "-q"], cwd=self.repo, check=True)
        subprocess.run(["git", "config", "user.email", "ci@example.invalid"], cwd=self.repo, check=True)
        subprocess.run(["git", "config", "user.name", "CI Test"], cwd=self.repo, check=True)
        subprocess.run(["git", "config", "commit.gpgsign", "false"], cwd=self.repo, check=True)
        subprocess.run(["git", "config", "tag.gpgsign", "false"], cwd=self.repo, check=True)
        self._write("docs/a.md", "one\n")
        self._write("client/daemon/src/transport/a.rs", "fn a() {}\n")
        self._commit("base")

    def tearDown(self):
        self.temp.cleanup()

    def _write(self, relative, content):
        path = self.repo / relative
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(content, encoding="utf-8")

    def _commit(self, message):
        subprocess.run(["git", "add", "-A"], cwd=self.repo, check=True)
        subprocess.run(["git", "commit", "-q", "-m", message], cwd=self.repo, check=True)
        return subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=self.repo, text=True).strip()

    def test_git_classify_detects_rename_and_both_components(self):
        base = subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=self.repo, text=True).strip()
        (self.repo / "client/daemon/src/transport/a.rs").rename(
            self.repo / "docs/renamed.rs"
        )
        head = self._commit("rename")
        plan = cc.classify_git(load_map(), base=base, head=head, repo_root=self.repo)
        self.assertFalse(plan["fallback"])
        self.assertIn("rust", plan["checks"])
        self.assertIn("dplpmtud", plan["checks"])
        self.assertIn("docs", plan["components"])

    def test_git_classify_missing_base_falls_back(self):
        mapping = load_map()
        head = subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=self.repo, text=True).strip()
        for base in ("0" * 40, "deadbeef" * 5, "-bad"):
            plan = cc.classify_git(mapping, base=base, head=head, repo_root=self.repo)
            self.assertTrue(plan["fallback"])
            self.assertEqual(plan["fallback_reason"], "invalid_base")
            self.assertEqual(set(plan["checks"]), set(mapping.checks))

    def test_git_classify_empty_diff_falls_back(self):
        head = subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=self.repo, text=True).strip()
        plan = cc.classify_git(load_map(), base=head, head=head, repo_root=self.repo)
        self.assertTrue(plan["fallback"])
        self.assertEqual(plan["fallback_reason"], "empty_changes")

    def test_cli_diff_file_and_github_output(self):
        diff_path = self.repo / "diff.z"
        diff_path.write_bytes(diff_z(("M", "docs/a.md"), ("A", "server/api/x.go")))
        output_path = self.repo / "github-output.txt"
        stdout = io.StringIO()
        with contextlib.redirect_stdout(stdout):
            rc = cc.main([
                "--diff-file", str(diff_path),
                "--github-output", str(output_path),
            ])
        self.assertEqual(rc, 0)
        plan = json.loads(stdout.getvalue())
        self.assertIn("go", plan["checks"])
        self.assertIn("policy", plan["checks"])
        output = output_path.read_text(encoding="utf-8")
        self.assertIn("fallback=false", output)
        self.assertIn("changed_count=2", output)
        self.assertIn("checks=", output)

    def test_cli_missing_base_is_safe_fallback_not_crash(self):
        stdout = io.StringIO()
        with contextlib.redirect_stdout(stdout), contextlib.redirect_stderr(io.StringIO()):
            rc = cc.main([
                "--repo-root", str(self.repo),
                "--base", "f" * 40,
                "--head", "e" * 40,
            ])
        self.assertEqual(rc, 0)
        plan = json.loads(stdout.getvalue())
        self.assertTrue(plan["fallback"])
        self.assertEqual(plan["fallback_reason"], "invalid_base")

    def test_cli_broken_map_blocks_with_nonzero(self):
        broken = self.repo / "broken.json"
        broken.write_text("{}", encoding="utf-8")
        stderr = io.StringIO()
        with contextlib.redirect_stderr(stderr), contextlib.redirect_stdout(io.StringIO()):
            rc = cc.main(["--map", str(broken), "--base", "a" * 40, "--head", "b" * 40])
        self.assertEqual(rc, 2)
        self.assertIn("classification error", stderr.getvalue())


class ReplayTests(unittest.TestCase):
    def test_replay_covers_add_delete_rename_mixed_and_unknown(self):
        mapping = load_map()
        payload = {
            "prs": [
                {
                    "number": 1,
                    "title": "docs",
                    "files": [{"status": "modified", "filename": "docs/guide.md"}],
                },
                {
                    "number": 2,
                    "title": "mixed rename",
                    "files": [
                        {"status": "renamed", "previous_filename": "client/daemon/src/transport/a.rs",
                         "filename": "apps/flutter_client/lib/features/a.dart"},
                        {"status": "removed", "filename": "server/api/old.go"},
                        {"status": "added", "filename": "apps/flutter_client/test/room_connectivity_test.dart"},
                    ],
                },
                {
                    "number": 3,
                    "title": "unknown",
                    "files": [{"status": "added", "filename": "mystery/unknown.txt"}],
                },
            ]
        }
        report = replay.replay(mapping, payload)
        summary = report["summary"]
        self.assertEqual(summary["prs"], 3)
        self.assertEqual(summary["missed_path_count"], 0)
        self.assertEqual(summary["unknown_paths"], ["mystery/unknown.txt"])
        self.assertEqual(summary["fallback_pr_count"], 1)
        self.assertEqual(summary["fallbacks"], {"unknown_path": 1})
        mixed = [r for r in report["prs"] if r["number"] == 2][0]
        self.assertIn("transport_core", mixed["components"])
        self.assertIn("flutter_ui", mixed["components"])
        self.assertIn("go_server", mixed["components"])
        self.assertIn("room_connectivity", mixed["checks"])
        self.assertIn("rust", mixed["checks"])

    def test_replay_cli_fail_on_unknown(self):
        mapping = load_map()
        with tempfile.TemporaryDirectory() as temp:
            history = Path(temp) / "history.json"
            history.write_text(json.dumps({"prs": [{"number": 9, "files": [{"status": "modified", "filename": "mystery/x"}]}]}), encoding="utf-8")
            stderr = io.StringIO()
            with contextlib.redirect_stdout(io.StringIO()), contextlib.redirect_stderr(stderr):
                rc = replay.main(["--history", str(history), "--fail-on-unknown"])
            self.assertEqual(rc, 1)
            self.assertIn("unknown path", stderr.getvalue())
            with contextlib.redirect_stdout(io.StringIO()), contextlib.redirect_stderr(io.StringIO()):
                rc = replay.main(["--history", str(history)])
            self.assertEqual(rc, 0)


if __name__ == "__main__":
    unittest.main()
