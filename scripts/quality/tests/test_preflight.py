"""Tests for the classifier-backed local preflight tool."""

import contextlib
import io
import json
import sys
import unittest
from pathlib import Path
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import classify_changes as classifier
import preflight


def change(path, status="M"):
    return classifier.Change(status, None, None, path)


class PreflightPlanTests(unittest.TestCase):
    def test_quick_plan_runs_only_base_commands(self):
        plan = preflight.build_plan("quick", base_ref="main", changes=[change("client/daemon/src/transport/session.rs")])
        self.assertEqual(plan["selected_checks"], [])
        argv_text = " ".join(" ".join(item["argv"]) for item in plan["commands"])
        self.assertIn("verify_repository.py", argv_text)
        self.assertIn("check_code_health.py", argv_text)
        self.assertIn("scripts/quality/tests", argv_text)
        for forbidden in ("cargo", "flutter", "go vet", "npm run", "actionlint"):
            self.assertNotIn(forbidden, argv_text)

    def test_changed_plan_reuses_component_classifier(self):
        plan = preflight.build_plan(
            "changed", base_ref="main",
            changes=[change("server/api/api.go")],
        )
        self.assertEqual(plan["checks"], ["go", "policy", "selfhost", "windows_server_bundle"])
        argv_text = " ".join(" ".join(item["argv"]) for item in plan["commands"])
        self.assertIn("go test", argv_text)
        self.assertIn("scripts.selfhost.test_contract", argv_text)
        self.assertNotIn("cargo fmt", argv_text)

    def test_changed_plan_for_flutter_rust_workflow_admin(self):
        cases = {
            "apps/flutter_client/lib/features/dashboard/dashboard_page.dart": ("flutter analyze", "flutter_analyze"),
            "client/daemon/src/transport/session.rs": ("cargo fmt --all --check", "rust"),
            ".github/workflows/ci.yml": ("actionlint", "workflow_lint"),
            "server/admin-ui/src/App.tsx": ("npm run build", "admin_ui"),
        }
        for path, (expected_command, expected_check) in cases.items():
            with self.subTest(path=path):
                plan = preflight.build_plan("changed", base_ref="main", changes=[change(path)])
                self.assertIn(expected_check, plan["checks"])
                argv_text = " ".join(" ".join(item["argv"]) for item in plan["commands"])
                self.assertIn(expected_command, argv_text)

    def test_unknown_path_falls_back_to_full_check_set(self):
        plan = preflight.build_plan(
            "changed", base_ref="main",
            changes=[change("new-unknown/a.rs", status="A")],
        )
        self.assertTrue(plan["fallback"])
        self.assertEqual(len(plan["checks"]), 33)
        argv_text = " ".join(" ".join(item["argv"]) for item in plan["commands"])
        self.assertIn("cargo fmt --all --check", argv_text)

    def test_plan_cli_prints_json_without_running_commands(self):
        stdout = io.StringIO()
        with patch.object(preflight.subprocess, "run", side_effect=AssertionError("must not execute")), \
                patch.object(preflight, "collect_changes", return_value=([change("docs/guides/client.md")], "main")):
            with contextlib.redirect_stdout(stdout):
                code = preflight.main(["--plan"])
        self.assertEqual(code, 0)
        plan = json.loads(stdout.getvalue())
        self.assertEqual(plan["mode"], "plan")
        self.assertEqual(plan["checks"], ["policy"])
        self.assertTrue(plan["commands"])

    def test_missing_tool_reports_solution_without_running(self):
        command = preflight.Command(
            "needs tool", ("missing-tool-xyz",), ".", ("missing-tool-xyz",),
            frozenset({"changed"}),
        )
        with patch.object(preflight.shutil, "which", return_value=None), \
                patch.object(preflight.subprocess, "run", side_effect=AssertionError("must not run")):
            code, failures = preflight.execute([command])
        self.assertEqual(code, 2)
        self.assertTrue(any("missing-tool-xyz" in item for item in failures))
        self.assertTrue(any("install" in item for item in failures))

    def test_full_plan_includes_all_check_commands_deduplicated(self):
        plan = preflight.build_plan("full", base_ref="main", changes=[])
        self.assertEqual(len(plan["commands"]), len({
            (tuple(item["argv"]), item["cwd"]) for item in plan["commands"]
        }))
        argv_text = " ".join(" ".join(item["argv"]) for item in plan["commands"])
        for expected in ("cargo fmt --all --check", "go test", "flutter analyze", "npm run typecheck",
                         "actionlint", "scripts.selfhost.test_contract"):
            self.assertIn(expected, argv_text)


if __name__ == "__main__":
    unittest.main(verbosity=2)
