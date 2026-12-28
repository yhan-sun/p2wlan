"""Static contract tests for CI-05 dedup and CI-06 matrix layering."""

from pathlib import Path
import re
import unittest

ROOT = Path(__file__).resolve().parents[3]
WORKFLOWS = ROOT / ".github/workflows"


def workflow(name: str) -> str:
    return (WORKFLOWS / name).read_text(encoding="utf-8")


class MatrixLayeringTests(unittest.TestCase):
    def test_heavy_workflows_have_nightly_schedule_and_plan_job(self):
        cases = {
            "business-mtu-budget-required.yml": ("business-mtu", "production_e2e"),
            "dplpmtud-required.yml": ("dplpmtud", "runtime_acceptance"),
            "nat-topology-gate.yml": ("nat-topology", "relay"),
        }
        for filename, (profile, matrix_job) in cases.items():
            with self.subTest(workflow=filename):
                text = workflow(filename)
                self.assertRegex(text, r"(?m)^  schedule:\n    - cron: ")
                self.assertIn("scripts/quality/ci_matrix_plan.py", text)
                self.assertIn(f"--profile {profile}", text)
                self.assertIn("matrix: ${{ fromJSON(needs.plan.outputs.matrix) }}", text)
                job = text.split(f"  {matrix_job}:\n", 1)[1].split("    steps:", 1)[0]
                self.assertIn("needs: plan" if matrix_job != "relay" else "needs: [plan, unit]", job)

    def test_flutter_client_conditions_are_attached_to_each_job(self):
        text = workflow("flutter-client.yml")
        jobs = {
            "analyze-test": "flutter_analyze",
            "android": "flutter_android",
            "ios": "flutter_ios",
            "macos": "flutter_macos",
            "linux": "flutter_linux",
            "windows": "flutter_windows",
        }
        for job, check in jobs.items():
            with self.subTest(job=job):
                section = text.split(f"  {job}:\n", 1)[1]
                section = re.split(r"(?m)^  [a-z0-9_-]+:\s*$", section, maxsplit=1)[0]
                self.assertIn("    needs: plan", section)
                self.assertIn(f"',{check},'", section)
                self.assertEqual(section.count("needs: plan"), 1)
                self.assertEqual(section.count("if: ${{"), 1)

    def test_openwrt_and_rekey_pr_representative_with_ci_full_and_nightly(self):
        for filename in ("openwrt.yml", "rekey-reliability.yml"):
            with self.subTest(workflow=filename):
                text = workflow(filename)
                self.assertRegex(text, r"(?m)^  schedule:\n    - cron: ")
                self.assertIn("github.event_name == 'pull_request'", text)
                self.assertIn("inputs.full_matrix", text)
                self.assertIn("workflow_call:", text)
                self.assertIn("fromJSON(", text)
                self.assertNotIn("pull_request.labels.*.name, 'ci:full'", text)

    def test_nat_and_security_schedules_remain_independent(self):
        nat = workflow("nat-topology-gate.yml")
        self.assertIn('group: nat-topology-${{ github.workflow }}-${{ github.event_name }}-', nat)
        security = workflow("security-audit-required.yml")
        self.assertIn('group: security-audit-${{ github.event_name }}-', security)
        self.assertIn("schedule:", security)


class DedupTests(unittest.TestCase):
    def test_central_rust_and_go_owners(self):
        ci = workflow("ci.yml")
        self.assertIn("cargo fmt --all --check", ci)
        self.assertIn("cargo clippy --workspace --all-targets --all-features -- -D warnings", ci)
        self.assertIn("go test -race ./... -count=1", ci)
        for filename in (
            "business-mtu-budget-required.yml",
            "dplpmtud-required.yml",
            "path-observability-required.yml",
            "path-state-machine-required.yml",
            "windows-lifecycle.yml",
            "mobile-lifecycle.yml",
        ):
            with self.subTest(workflow=filename):
                text = workflow(filename)
                self.assertNotIn("cargo fmt --all", text)
                self.assertNotIn("cargo clippy --workspace --all-targets --all-features", text)
        # Path State Machine no longer duplicates the full Linux Rust suite.
        self.assertNotIn("  rust_required:\n", workflow("path-state-machine-required.yml"))
        self.assertNotIn("Typed path observability regressions", workflow("path-state-machine-required.yml"))

    def test_duplicate_go_tests_removed_from_non_go_workflows(self):
        friend = workflow("friend-rooms.yml")
        self.assertNotRegex(friend, r"(?m)^  pull_request:")
        # Friend Rooms still runs on main push for release evidence.
        self.assertIn("  push:\n    branches: [main]", friend)
        self.assertNotIn("go vet ./...", friend)
        # Main-push release evidence keeps the room-server race test; PR coverage
        # is consolidated into the CI Go job's workspace race run.
        self.assertIn("go test -race ./... -count=1", friend)
        observability = workflow("path-observability-required.yml")
        self.assertNotIn("go vet ./...", observability)
        self.assertNotIn("go test ./...", observability)
        selfhost = workflow("selfhost.yml")
        self.assertNotIn("go vet ./...", selfhost)
        self.assertIn("if: runner.os == 'Windows'", selfhost)
        self.assertIn("go test ./... -count=1", selfhost)

    def test_windows_lifecycle_keeps_unique_lifecycle_tests_only(self):
        text = workflow("windows-lifecycle.yml")
        self.assertNotIn("flutter analyze", text)
        self.assertNotRegex(text, r"(?m)run: cargo fmt")
        self.assertIn("windows_lifecycle", text)
        self.assertIn("flutter test test/windows_production_lifecycle_integration_test.dart", text)

    def test_release_and_audit_workflows_stay_independent(self):
        release = workflow("release.yml")
        self.assertNotIn("concurrency:", release)
        audit = workflow("release-post-publish-audit.yml")
        self.assertIn("group: release-post-publish-audit-${{ github.event_name }}-", audit)
        self.assertIn("cancel-in-progress: ${{ github.event_name == 'pull_request' }}", audit)
        room = workflow("room-connectivity.yml")
        self.assertIn("group: room-connectivity-${{ github.event_name }}-", room)
        self.assertNotIn("cancel-in-progress: true", room)


if __name__ == "__main__":
    unittest.main()
