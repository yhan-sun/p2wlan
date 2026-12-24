import contextlib
import io
import json
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import ci_matrix_plan as plan


class MatrixPlanTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.repo = Path(self.temp.name)
        subprocess.run(["git", "init", "-q"], cwd=self.repo, check=True)
        subprocess.run(["git", "config", "user.email", "ci@example.invalid"], cwd=self.repo, check=True)
        subprocess.run(["git", "config", "user.name", "CI Test"], cwd=self.repo, check=True)
        subprocess.run(["git", "config", "commit.gpgsign", "false"], cwd=self.repo, check=True)
        self.base = self._commit("docs/a.md", "one\n", "base")

    def tearDown(self):
        self.temp.cleanup()

    def _commit(self, relative, content, message):
        path = self.repo / relative
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(content, encoding="utf-8")
        subprocess.run(["git", "add", "-A"], cwd=self.repo, check=True)
        subprocess.run(["git", "commit", "-q", "-m", message], cwd=self.repo, check=True)
        return subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=self.repo, text=True).strip()

    def _event(self, head, *, labels=(), event_name="pull_request"):
        return {
            "event_name": event_name,
            "pull_request": {
                "base": {"sha": self.base},
                "head": {"sha": head},
                "labels": [{"name": name} for name in labels],
            },
        }

    def test_push_schedule_dispatch_always_full(self):
        for event_name in ("push", "schedule", "workflow_dispatch", "workflow_call"):
            with self.subTest(event=event_name):
                matrix, mode, reason = plan.choose_matrix("business-mtu", event_name, {}, self.repo)
                self.assertEqual(mode, "full")
                self.assertEqual(matrix, {"replica": [1, 2, 3, 4, 5]})
                self.assertIn(event_name, reason)

    def test_pr_representative_matrix(self):
        head = self._commit("docs/guide.md", "docs\n", "docs change")
        business, mode, _ = plan.choose_matrix("business-mtu", "pull_request", self._event(head), self.repo)
        self.assertEqual((mode, business), ("pr", {"replica": [1]}))
        dplan, mode, _ = plan.choose_matrix("dplpmtud", "pull_request", self._event(head), self.repo)
        self.assertEqual(mode, "pr")
        scenarios = [item["scenario"] for item in dplan["include"]]
        self.assertEqual(scenarios, ["blackhole", "downward-1392-to-1280"])
        nat, mode, _ = plan.choose_matrix("nat-topology", "pull_request", self._event(head), self.repo)
        self.assertEqual((mode, nat), ("pr", {"run": [1]}))

    def test_full_matrix_selection(self):
        self.assertEqual(len(plan.PROFILES["dplpmtud"]["full"]["include"]), 8)
        head = self._commit("docs/guide.md", "docs\n", "docs change")
        for profile in ("dplpmtud", "nat-topology"):
            matrix, mode, reason = plan.choose_matrix(
                profile, "pull_request", self._event(head, labels=["ci:full"]),
                self.repo, force_full=True,
            )
            self.assertEqual(mode, "full")
            self.assertEqual(reason, "force_full")
            if profile == "dplpmtud":
                self.assertEqual(len(matrix["include"]), 8)
            else:
                self.assertEqual(matrix, {"run": [1, 2, 3, 4, 5]})
            # The label alone no longer changes path-filtered normal runs;
            # only the controlled full entry passes force_full.
            _m, label_mode, _r = plan.choose_matrix(
                profile, "pull_request", self._event(head, labels=["ci:full"]), self.repo
            )
            self.assertEqual(label_mode, "pr")

    def test_high_risk_paths_require_full_matrix(self):
        for profile, relative in (
            ("business-mtu", "client/daemon/src/business_mtu.rs"),
            ("dplpmtud", "client/daemon/src/dplpmtud/runtime.rs"),
            ("nat-topology", "client/nat/src/punch.rs"),
        ):
            with self.subTest(profile=profile, path=relative):
                subprocess.run(["git", "reset", "--hard", self.base], cwd=self.repo, check=True, capture_output=True)
                head = self._commit(relative, "// change\n", "high risk")
                matrix, mode, reason = plan.choose_matrix(profile, "pull_request", self._event(head), self.repo)
                self.assertEqual(mode, "full")
                self.assertIn("high_risk_path", reason)

    def test_daemon_transport_is_high_risk_for_nat_but_not_dplpmtud_pr(self):
        head = self._commit("client/daemon/src/transport/session.rs", "// change\n", "transport")
        nat, mode, _ = plan.choose_matrix("nat-topology", "pull_request", self._event(head), self.repo)
        self.assertEqual(mode, "full")
        dp, mode, _ = plan.choose_matrix("dplpmtud", "pull_request", self._event(head), self.repo)
        self.assertEqual(mode, "pr")
        business, mode, _ = plan.choose_matrix("business-mtu", "pull_request", self._event(head), self.repo)
        self.assertEqual(mode, "pr")

    def test_missing_or_invalid_git_state_falls_back_full(self):
        self.assertEqual(plan.choose_matrix("business-mtu", "pull_request", {}, self.repo)[1], "full")
        bad = {"pull_request": {"base": {"sha": "f" * 40}, "head": {"sha": "e" * 40}, "labels": []}}
        self.assertEqual(plan.choose_matrix("dplpmtud", "pull_request", bad, self.repo)[1], "full")

    def test_labels_are_not_interpolated_into_matrix_selection(self):
        head = self._commit("docs/guide.md", "docs\n", "docs change")
        event = self._event(head, labels=["ci:full-please", "CI:FULL", "ci:full $(touch /tmp/x)"])
        matrix, mode, _ = plan.choose_matrix("business-mtu", "pull_request", event, self.repo)
        self.assertEqual(mode, "pr")
        self.assertEqual(matrix, {"replica": [1]})
        matrix, mode, reason = plan.choose_matrix(
            "business-mtu", "pull_request", event, self.repo, force_full=True
        )
        self.assertEqual((mode, reason), ("full", "force_full"))
        self.assertEqual(matrix, {"replica": [1, 2, 3, 4, 5]})

    def test_cli_outputs_github_output_and_never_interpolates_labels(self):
        head = self._commit("client/daemon/src/business_mtu.rs", "// change\n", "high risk")
        event_path = self.repo / "event.json"
        event_path.write_text(json.dumps(self._event(head)), encoding="utf-8")
        output = self.repo / "github-output.txt"
        stdout = io.StringIO()
        with contextlib.redirect_stdout(stdout):
            rc = plan.main([
                "--profile", "business-mtu",
                "--event-name", "pull_request",
                "--event-path", str(event_path),
                "--repo-root", str(self.repo),
                "--github-output", str(output),
            ])
        self.assertEqual(rc, 0)
        self.assertEqual(json.loads(stdout.getvalue())["mode"], "full")
        text = output.read_text(encoding="utf-8")
        self.assertIn('matrix={"replica":[1,2,3,4,5]}', text)
        self.assertIn("mode=full", text)
        self.assertIn("high_risk_path=", text)
        with contextlib.redirect_stdout(io.StringIO()):
            rc = plan.main([
                "--profile", "business-mtu",
                "--event-name", "pull_request",
                "--event-path", str(event_path),
                "--repo-root", str(self.repo),
                "--force-full",
            ])
        self.assertEqual(rc, 0)


if __name__ == "__main__":
    unittest.main()
