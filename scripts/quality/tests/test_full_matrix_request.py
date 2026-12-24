"""Tests for the explicit single-SHA full-matrix request guard."""

import contextlib
import io
import sys
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import check_required_gates as gates
import full_matrix_request as request_guard

SHA = "a" * 40
OTHER = "b" * 40


def raw_run(run_id, *, sha=SHA, status="completed", conclusion="success"):
    return {
        "id": run_id,
        "name": gates.FULL_ENTRY_WORKFLOW,
        "event": "pull_request",
        "head_sha": sha,
        "status": status,
        "conclusion": conclusion,
        "run_attempt": 1,
        "created_at": "2026-12-24T00:00:00Z",
    }


def complete_jobs():
    jobs = []
    for caller, owner in gates.FULL_ENTRY_CALLS.items():
        for name in gates.RELEASE_REQUIRED_JOBS[owner]:
            jobs.append({"name": f"{caller} / {name}", "status": "completed", "conclusion": "success"})
    return jobs


class FullMatrixRequestGuardTests(unittest.TestCase):
    def _fake(self, runs, jobs_by_run=None):
        calls = []
        jobs_by_run = jobs_by_run or {}

        def request(url, token):
            calls.append(url)
            if "/actions/runs?" in url:
                return {"workflow_runs": runs}
            if "/jobs?" in url:
                run_id = int(url.split("/actions/runs/", 1)[1].split("/", 1)[0])
                return {"jobs": jobs_by_run.get(run_id, [])}
            raise AssertionError(url)

        return request, calls

    def test_no_prior_success_or_only_skipped_noise_proceeds(self):
        noise = raw_run(1, conclusion="skipped")
        other = {**raw_run(2), "name": "CI", "conclusion": "success"}
        request, calls = self._fake(
            [noise, other],
            {1: [{"name": "business-mtu", "status": "completed", "conclusion": "skipped"}]},
        )
        with patch.object(request_guard, "_request", side_effect=request):
            result = request_guard.guard("owner/repo", SHA, "token")
        self.assertTrue(result["proceed"])
        self.assertEqual(result["reason"], "no_prior_complete_full_matrix_run")
        self.assertIn(f"head_sha={SHA}", calls[0])

    def test_prior_complete_success_same_sha_skips_duplicate_matrix(self):
        runs = [raw_run(10)]
        request, calls = self._fake(runs, {10: complete_jobs()})
        with patch.object(request_guard, "_request", side_effect=request):
            result = request_guard.guard("owner/repo", SHA, "token", exclude_run_id=11)
        self.assertFalse(result["proceed"])
        self.assertEqual(result["reason"], "prior_complete_full_matrix_run:10")
        self.assertEqual(result["prior_run_id"], 10)
        self.assertTrue(any("/actions/runs/10/jobs?" in url for url in calls))

    def test_current_run_is_excluded_from_prior_check(self):
        runs = [raw_run(10)]
        request, _ = self._fake(runs, {10: complete_jobs()})
        with patch.object(request_guard, "_request", side_effect=request):
            result = request_guard.guard("owner/repo", SHA, "token", exclude_run_id=10)
        self.assertTrue(result["proceed"])

    def test_prior_failed_or_incomplete_success_allows_explicit_retry(self):
        bad_jobs = complete_jobs()[:-1]
        for conclusion, jobs in (("failure", complete_jobs()), ("cancelled", complete_jobs()),
                                 ("success", bad_jobs)):
            with self.subTest(conclusion=conclusion, jobs=len(jobs)):
                runs = [raw_run(20, conclusion=conclusion)]
                request, _ = self._fake(runs, {20: jobs})
                with patch.object(request_guard, "_request", side_effect=request):
                    result = request_guard.guard("owner/repo", SHA, "token")
                self.assertTrue(result["proceed"])

    def test_other_sha_metadata_and_api_errors_fail_closed(self):
        request, _ = self._fake([raw_run(30, sha=OTHER)])
        with patch.object(request_guard, "_request", side_effect=request):
            with self.assertRaises(request_guard.RequestGuardError):
                request_guard.guard("owner/repo", SHA, "token")
        with patch.object(request_guard, "_request", side_effect=request_guard.RequestGuardError("boom")):
            with self.assertRaises(request_guard.RequestGuardError):
                request_guard.guard("owner/repo", SHA, "token")

    def _dedup_jobs(self, *, guard_conclusion="success", caller_conclusion="skipped",
                    omit_caller=None):
        jobs = [{
            "name": "Guard full request for SHA",
            "status": "completed",
            "conclusion": guard_conclusion,
        }]
        for caller in gates.FULL_ENTRY_CALLS:
            if caller == omit_caller:
                continue
            jobs.append({
                "name": caller,
                "status": "completed",
                "conclusion": caller_conclusion,
            })
        return jobs

    def test_joint_dedup_guard_skip_reuses_only_with_complete_success(self):
        complete = request_guard._run_from_api(raw_run(1), complete_jobs())
        dedup = request_guard._run_from_api(
            raw_run(2, conclusion="success"), self._dedup_jobs()
        )
        for check in sorted(gates.FULL_ENTRY_CHECKS):
            owner = gates.CHECK_GATES[check][0]
            with self.subTest(check=check):
                finding = gates.classify_full_entry_matrix(
                    check, owner, [complete, dedup], head_sha=SHA
                )
                self.assertIs(finding.state, gates.GateState.PASS, finding)
                self.assertIn("verified dedup runs: run 2", finding.detail)
        # Without the same-SHA complete success, the guard-skipped run cannot
        # prove any matrix group and must not authorize a pass.
        for check in sorted(gates.FULL_ENTRY_CHECKS):
            owner = gates.CHECK_GATES[check][0]
            with self.subTest(check=check, without_complete=True):
                finding = gates.classify_full_entry_matrix(
                    check, owner, [dedup], head_sha=SHA
                )
                self.assertIs(finding.state, gates.GateState.MISSING, finding)

    def test_joint_real_missing_failure_cancel_and_called_skip_not_waived(self):
        complete = request_guard._run_from_api(raw_run(1), complete_jobs())
        # Missing one caller guard-skip job is real missing, not provable dedup.
        missing = request_guard._run_from_api(
            raw_run(2, conclusion="success"),
            self._dedup_jobs(omit_caller="openwrt-full"),
        )
        # Guard failed: not a dedup skip.
        guard_failed = request_guard._run_from_api(
            raw_run(3, conclusion="failure"),
            self._dedup_jobs(guard_conclusion="failure"),
        )
        # A caller job actually failed: not a dedup skip.
        caller_failed = request_guard._run_from_api(
            raw_run(4, conclusion="failure"),
            self._dedup_jobs(caller_conclusion="failure"),
        )
        # Actual called reusable job skipped must still block.
        run_with_called_skip = request_guard._run_from_api(
            raw_run(5, conclusion="skipped"),
            [
                {"name": "Guard full request for SHA", "status": "completed", "conclusion": "success"},
                {"name": "openwrt-full / OpenWrt 25.12 x64",
                 "status": "completed", "conclusion": "skipped"},
            ],
        )
        # Real failure must never be masked by the complete success or guard skip.
        real_failure = request_guard._run_from_api(
            raw_run(6, conclusion="failure"),
            [
                {"name": "openwrt-full / OpenWrt 25.12 x64",
                 "status": "completed", "conclusion": "failure"},
            ],
        )
        guard_cancelled = request_guard._run_from_api(
            raw_run(7, conclusion="cancelled"),
            self._dedup_jobs(guard_conclusion="cancelled"),
        )
        cases = [
            ("missing", [complete, missing], gates.GateState.MISSING),
            ("guard_failed", [complete, guard_failed], gates.GateState.FAIL),
            ("caller_failed", [complete, caller_failed], gates.GateState.FAIL),
            ("called_skip", [complete, run_with_called_skip], gates.GateState.SKIPPED),
            ("real_failure", [complete, real_failure], gates.GateState.FAIL),
        ]
        for name, runs, expected in cases:
            with self.subTest(case=name):
                finding = gates.classify_full_entry_matrix(
                    "openwrt", gates.CHECK_GATES["openwrt"][0], runs, head_sha=SHA
                )
                self.assertIs(finding.state, expected, finding)
        # Without any complete same-SHA success, canceled/failure/missing/called
        # skipped shapes never authorize a pass.
        for name, bad in (
            ("missing", missing), ("guard_cancelled", guard_cancelled),
            ("guard_failed", guard_failed), ("called_skip", run_with_called_skip),
            ("real_failure", real_failure),
        ):
            with self.subTest(case=name, without_complete=True):
                finding = gates.classify_full_entry_matrix(
                    "openwrt", gates.CHECK_GATES["openwrt"][0], [bad], head_sha=SHA
                )
                self.assertIsNot(finding.state, gates.GateState.PASS, finding)
                self.assertFalse(gates.authorized([finding]))

    def test_joint_real_failure_then_explicit_retry_and_old_cancel_new_success(self):
        failed = request_guard._run_from_api(
            raw_run(1, conclusion="failure"),
            [{"name": "openwrt-full / OpenWrt 25.12 x64",
              "status": "completed", "conclusion": "failure"}],
        )
        cancelled = request_guard._run_from_api(
            raw_run(2, conclusion="cancelled"),
            [{"name": "openwrt-full / OpenWrt 25.12 x64",
              "status": "completed", "conclusion": "cancelled"}],
        )
        complete = request_guard._run_from_api(
            raw_run(3, conclusion="success"), complete_jobs()
        )
        owner = gates.CHECK_GATES["openwrt"][0]
        # Real failure never passes and is not waived by a later retry success;
        # guard still permits the explicit retry to start.
        request, _ = self._fake([raw_run(1, conclusion="failure")], {1: failed.jobs})
        with patch.object(request_guard, "_request", side_effect=request):
            guard_result = request_guard.guard("owner/repo", SHA, "token")
        self.assertTrue(guard_result["proceed"])
        failed_finding = gates.classify_full_entry_matrix(
            "openwrt", owner, [failed, complete], head_sha=SHA
        )
        self.assertIs(failed_finding.state, gates.GateState.FAIL, failed_finding)
        # Old cancelled evidence does not block a complete same-SHA success,
        # and guard also permits explicit re-request after cancellation.
        cancel_guard_request, _ = self._fake([raw_run(2, conclusion="cancelled")], {2: cancelled.jobs})
        with patch.object(request_guard, "_request", side_effect=cancel_guard_request):
            guard_result = request_guard.guard("owner/repo", SHA, "token")
        self.assertTrue(guard_result["proceed"])
        cancel_finding = gates.classify_full_entry_matrix(
            "openwrt", owner, [cancelled, complete], head_sha=SHA
        )
        self.assertIs(cancel_finding.state, gates.GateState.PASS, cancel_finding)
        self.assertIn("run 2", cancel_finding.detail)

    def test_cli_writes_github_output_and_never_deletes(self):
        runs = [raw_run(40)]
        request, calls = self._fake(runs, {40: complete_jobs()})
        with tempfile.NamedTemporaryFile("r+", suffix=".txt", delete=False) as handle:
            output_path = handle.name
        stdout = io.StringIO()
        with patch.object(request_guard, "_request", side_effect=request), \
                contextlib.redirect_stdout(stdout):
            code = request_guard.main([
                "--repo", "owner/repo", "--sha", SHA, "--token", "x",
                "--exclude-run-id", "41", "--github-output", output_path,
            ])
        self.assertEqual(code, 0)
        text = Path(output_path).read_text(encoding="utf-8")
        Path(output_path).unlink()
        self.assertIn("proceed=false", text)
        self.assertIn("reason=prior_complete_full_matrix_run:40", text)
        self.assertFalse(any(call.lower().find("delete") >= 0 for call in calls))
        self.assertNotIn("POST", stdout.getvalue())


if __name__ == "__main__":
    unittest.main(verbosity=2)
