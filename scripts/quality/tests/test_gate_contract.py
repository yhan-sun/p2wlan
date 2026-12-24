"""Deterministic regression tests for the shared PR/release gate contract.

These tests pin the rules that must never regress:

* one run: only the selected ``run_attempt`` is authoritative;
* same SHA, multiple authoritative runs: failure/skipped/missing/API error always
  blocks even if another run passed; a completed success may coexist with
  historical cancelled runs (retained and reported) but never with a failure;
* PR and release gates share the authority/attempt/aggregation rules (release
  additionally requires authoritative push/pull_request runs and component
  gates/all jobs to pass);
* release gate can never be satisfied by a manual or scheduled success.
"""

import contextlib
import io
import sys
import unittest
from pathlib import Path
from unittest.mock import Mock, patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import check_required_gates as gates

ROOT = Path(__file__).resolve().parents[3]
SHA = "a" * 40
OTHER = "b" * 40


def job(name="CI Required", status="completed", conclusion="success"):
    return gates.JobResult(name=name, status=status, conclusion=conclusion)


UNSET = object()


def run(
    workflow="CI",
    event="push",
    jobs=(),
    *,
    run_id=1,
    attempt=1,
    created="2026-01-01T00:00:00Z",
    status="completed",
    conclusion="success",
    head_sha=SHA,
    head_branch=UNSET,
):
    if head_branch is UNSET:
        head_branch = "main" if event == "push" else "feature"
    return gates.WorkflowRun(
        run_id=run_id,
        workflow_name=workflow,
        event=event,
        head_sha=head_sha,
        status=status,
        conclusion=conclusion,
        run_attempt=attempt,
        created_at=created,
        jobs=tuple(jobs),
        head_branch=head_branch,
    )


def bound_gate_names(workflow):
    return [name for name, owner in gates.GATE_WORKFLOWS.items() if owner == workflow]


def passing_jobs_for(workflow):
    return [job(name) for name in gates.RELEASE_REQUIRED_JOBS[workflow]]


def release_runs(overrides=None):
    """One authoritative passing run for every required release workflow."""
    overrides = overrides or {}
    runs = []
    for index, workflow in enumerate(gates.RELEASE_WORKFLOWS, start=1):
        override = overrides.get(workflow, {})
        kwargs = {
            "run_id": index,
            "created": f"2026-01-01T00:00:{index:02d}Z",
        }
        kwargs.update(override)
        if "jobs" not in kwargs:
            kwargs["jobs"] = passing_jobs_for(workflow)
        runs.append(run(workflow=workflow, event=kwargs.pop("event", "push"), **kwargs))
    return runs


class CanceledHistoryTests(unittest.TestCase):
    def test_historical_cancelled_run_does_not_block_later_completed_success(self):
        runs = [
            run("CI", "push", [job("CI Required")], run_id=1, created="2026-01-01T00:00:00Z"),
            run(
                "CI", "push", [job("CI Required", conclusion="cancelled")],
                run_id=2, created="2026-01-02T00:00:00Z", conclusion="cancelled",
            ),
        ]
        finding = gates.classify_gate("CI Required", runs, head_sha=SHA)
        self.assertIs(finding.state, gates.GateState.PASS)
        self.assertTrue(gates.authorized([finding]))
        self.assertIn("run 2", finding.detail)
        self.assertIn("cancelled", finding.detail)
        self.assertIn("retained non-pass runs", finding.detail)

    def test_newer_success_supersedes_older_cancelled_only_as_non_verdict(self):
        runs = [
            run(
                "CI", "push", [job("CI Required", conclusion="cancelled")],
                run_id=1, created="2026-01-01T00:00:00Z", conclusion="cancelled",
            ),
            run("CI", "push", [job("CI Required")], run_id=2, created="2026-01-02T00:00:00Z"),
        ]
        finding = gates.classify_gate("CI Required", runs, head_sha=SHA)
        self.assertIs(finding.state, gates.GateState.PASS)
        self.assertIn("run 1", finding.detail)

    def test_cancelled_only_still_blocks(self):
        runs = [run("CI", "push", [job("CI Required", conclusion="cancelled")], conclusion="cancelled")]
        finding = gates.classify_gate("CI Required", runs, head_sha=SHA)
        self.assertIs(finding.state, gates.GateState.CANCELLED)
        self.assertFalse(gates.authorized([finding]))
        self.assertTrue(gates.blocking_findings([finding]))

    def test_failure_is_never_masked_by_older_or_newer_success(self):
        failing_old = run(
            "CI", "push", [job("CI Required", conclusion="failure")],
            run_id=1, created="2026-01-01T00:00:00Z", conclusion="failure",
        )
        passing_new = run(
            "CI", "push", [job("CI Required")],
            run_id=2, created="2026-01-02T00:00:00Z",
        )
        for runs in ([failing_old, passing_new], [passing_new, failing_old]):
            with self.subTest(run_ids=[r.run_id for r in runs]):
                finding = gates.classify_gate("CI Required", runs, head_sha=SHA)
                self.assertIs(finding.state, gates.GateState.FAIL)
                self.assertFalse(gates.authorized([finding]))
                self.assertIn("run 1", finding.detail)
                self.assertIn("run 2", finding.detail)

    def test_schedule_or_manual_cannot_mask_failure_or_cancellation(self):
        authoritative = run(
            "NAT Topology Gate", "push", [job("NAT Topology Required", conclusion="failure")],
            conclusion="failure", run_id=1,
        )
        schedule = run(
            "NAT Topology Gate", "schedule", [job("NAT Topology Required")],
            run_id=2, created="2026-01-02T00:00:00Z",
        )
        manual = run(
            "NAT Topology Gate", "workflow_dispatch", [job("NAT Topology Required")],
            run_id=3, created="2026-01-03T00:00:00Z",
        )
        finding = gates.classify_gate("NAT Topology Required", [authoritative, schedule, manual], head_sha=SHA)
        self.assertIs(finding.state, gates.GateState.FAIL)
        self.assertFalse(gates.authorized([finding]))


class StateDistinctionTests(unittest.TestCase):
    def test_skipped_is_distinct_and_blocks(self):
        runs = [run("CI", "push", [job("CI Required", conclusion="skipped")])]
        finding = gates.classify_gate("CI Required", runs, head_sha=SHA)
        self.assertIs(finding.state, gates.GateState.SKIPPED)
        self.assertFalse(gates.authorized([finding]))
        self.assertEqual([f.state for f in gates.blocking_findings([finding])], [gates.GateState.SKIPPED])

    def test_skipped_cannot_be_masked_by_passing_run(self):
        runs = [
            run("CI", "push", [job("CI Required")], run_id=1, created="2026-01-01T00:00:00Z"),
            run(
                "CI", "push", [job("CI Required", conclusion="skipped")],
                run_id=2, created="2026-01-02T00:00:00Z",
            ),
        ]
        finding = gates.classify_gate("CI Required", runs, head_sha=SHA)
        self.assertIs(finding.state, gates.GateState.SKIPPED)
        self.assertFalse(gates.authorized([finding]))

    def test_missing_job_cannot_be_masked_by_passing_run(self):
        runs = [
            run("CI", "push", [job("CI Required")], run_id=1, created="2026-01-01T00:00:00Z"),
            run("CI", "push", [job("Some Other Job")], run_id=2, created="2026-01-02T00:00:00Z"),
        ]
        finding = gates.classify_gate("CI Required", runs, head_sha=SHA)
        self.assertIs(finding.state, gates.GateState.MISSING)
        self.assertFalse(gates.authorized([finding]))

    def test_cancelled_run_with_failed_gate_job_is_failure(self):
        runs = [
            run(
                "CI", "push", [job("CI Required", conclusion="failure")],
                conclusion="cancelled",
            )
        ]
        finding = gates.classify_gate("CI Required", runs, head_sha=SHA)
        self.assertIs(finding.state, gates.GateState.FAIL)
        self.assertFalse(gates.authorized([finding]))

    def test_failed_workflow_with_passing_gate_job_is_failure(self):
        runs = [run("CI", "push", [job("CI Required")], conclusion="failure")]
        finding = gates.classify_gate("CI Required", runs, head_sha=SHA)
        self.assertIs(finding.state, gates.GateState.FAIL)
        self.assertFalse(gates.authorized([finding]))

    def test_duplicate_job_names_in_run_fail_closed(self):
        runs = [run("CI", "push", [job("CI Required"), job("CI Required")])]
        self.assertIs(
            gates.classify_gate("CI Required", runs, head_sha=SHA).state,
            gates.GateState.API_ERROR,
        )

    def test_newer_pending_run_is_awaited(self):
        runs = [
            run("CI", "push", [job("CI Required")], run_id=1, created="2026-01-01T00:00:00Z"),
            run(
                "CI", "push", [job("CI Required", status="in_progress", conclusion=None)],
                run_id=2, created="2026-01-02T00:00:00Z", status="in_progress", conclusion=None,
            ),
        ]
        finding = gates.classify_gate("CI Required", runs, head_sha=SHA)
        self.assertIs(finding.state, gates.GateState.PENDING)
        self.assertFalse(gates.authorized([finding]))

    def test_other_sha_and_other_workflow_are_ignored(self):
        runs = [
            run("CI", "push", [job("CI Required")], head_sha=OTHER),
            run("Path Observability", "push", [job("CI Required")]),
        ]
        finding = gates.classify_gate("CI Required", runs, head_sha=SHA)
        self.assertIs(finding.state, gates.GateState.MISSING)
        self.assertFalse(gates.authorized([finding]))


class ReleaseWorkflowGateTests(unittest.TestCase):
    def test_manual_and_schedule_success_do_not_satisfy_release_gate(self):
        for event in ("workflow_dispatch", "schedule"):
            with self.subTest(event=event):
                runs = [run("CI", event, [job("CI Required")])]
                finding = gates.classify_workflow_gate("CI", runs, head_sha=SHA)
                self.assertIs(finding.state, gates.GateState.MISSING)
                self.assertIn("non-authoritative", finding.detail)
                self.assertFalse(gates.authorized([finding]))

    def test_authoritative_success_satisfies_release_gate(self):
        runs = [run("CI", "push", passing_jobs_for("CI"))]
        finding = gates.classify_workflow_gate("CI", runs, head_sha=SHA)
        self.assertIs(finding.state, gates.GateState.PASS)
        self.assertTrue(gates.authorized([finding]))

    def test_pr_event_is_not_release_evidence(self):
        runs = [run("CI", "pull_request", passing_jobs_for("CI"))]
        finding = gates.classify_workflow_gate("CI", runs, head_sha=SHA)
        self.assertIs(finding.state, gates.GateState.MISSING)
        self.assertIn("push", finding.detail)
        # Ordinary PR/plan workflow checks still accept pull_request evidence.
        self.assertIs(
            gates.classify_workflow_check("CI", runs, head_sha=SHA).state,
            gates.GateState.PASS,
        )

    def test_workflow_success_with_skipped_component_gate_blocks(self):
        jobs = passing_jobs_for("Flutter Client")
        skipped = jobs[0]
        jobs[0] = gates.JobResult(skipped.name, "completed", "skipped")
        runs = [run("Flutter Client", "push", jobs)]
        finding = gates.classify_workflow_gate("Flutter Client", runs, head_sha=SHA)
        self.assertIs(finding.state, gates.GateState.SKIPPED)
        self.assertFalse(gates.authorized([finding]))

    def test_workflow_success_with_failed_component_gate_blocks(self):
        jobs = passing_jobs_for("Flutter Client")
        jobs[1] = gates.JobResult(jobs[1].name, "completed", "failure")
        runs = [run("Flutter Client", "push", jobs, conclusion="success")]
        finding = gates.classify_workflow_gate("Flutter Client", runs, head_sha=SHA)
        self.assertIs(finding.state, gates.GateState.FAIL)

    def test_workflow_failure_blocks_even_if_component_gates_passed(self):
        runs = [run("CI", "push", [job("CI Required")], conclusion="failure")]
        finding = gates.classify_workflow_gate("CI", runs, head_sha=SHA)
        self.assertIs(finding.state, gates.GateState.FAIL)

    def test_workflow_without_bound_gate_requires_release_components(self):
        self.assertEqual(bound_gate_names("Self-hosted Server"), [])
        ok = passing_jobs_for("Self-hosted Server")
        self.assertIs(
            gates.classify_workflow_gate("Self-hosted Server", [run("Self-hosted Server", "push", ok)], head_sha=SHA).state,
            gates.GateState.PASS,
        )
        skipped = [ok[0], gates.JobResult(ok[1].name, "completed", "skipped"), *ok[2:]]
        self.assertIs(
            gates.classify_workflow_gate("Self-hosted Server", [run("Self-hosted Server", "push", skipped)], head_sha=SHA).state,
            gates.GateState.SKIPPED,
        )
        failed = [ok[0], gates.JobResult(ok[1].name, "completed", "failure"), *ok[2:]]
        self.assertIs(
            gates.classify_workflow_gate("Self-hosted Server", [run("Self-hosted Server", "push", failed)], head_sha=SHA).state,
            gates.GateState.FAIL,
        )

    def test_workflow_without_bound_gate_completed_without_jobs_is_api_error(self):
        runs = [run("Self-hosted Server", "push", [])]
        finding = gates.classify_workflow_gate("Self-hosted Server", runs, head_sha=SHA)
        self.assertIs(finding.state, gates.GateState.API_ERROR)
        self.assertFalse(gates.authorized([finding]))

    def test_release_cancelled_history_retained_but_conflict_blocks(self):
        cancelled = run(
            "CI", "push", [job("CI Required", conclusion="cancelled")],
            conclusion="cancelled", run_id=1, created="2026-01-01T00:00:00Z",
        )
        passed = run(
            "CI", "push", passing_jobs_for("CI"), run_id=2, created="2026-01-02T00:00:00Z",
        )
        finding = gates.classify_workflow_gate("CI", [cancelled, passed], head_sha=SHA)
        self.assertIs(finding.state, gates.GateState.PASS)
        self.assertIn("run 1", finding.detail)
        self.assertIs(
            gates.classify_workflow_gate("CI", [cancelled], head_sha=SHA).state,
            gates.GateState.CANCELLED,
        )
        failed = run(
            "CI", "push", [job("CI Required", conclusion="failure")],
            conclusion="failure", run_id=3, created="2026-01-03T00:00:00Z",
        )
        self.assertIs(
            gates.classify_workflow_gate("CI", [passed, failed], head_sha=SHA).state,
            gates.GateState.FAIL,
        )

    def test_release_gate_requires_exact_sha(self):
        runs = [run("CI", "push", passing_jobs_for("CI"), head_sha=OTHER)]
        self.assertIs(
            gates.classify_workflow_gate("CI", runs, head_sha=SHA).state,
            gates.GateState.MISSING,
        )

    def test_all_eighteen_release_workflows_required(self):
        self.assertEqual(len(gates.RELEASE_WORKFLOWS), 18)
        self.assertEqual(len(set(gates.RELEASE_WORKFLOWS)), 18)
        workflow_names = set()
        for path in sorted((ROOT / ".github/workflows").glob("*.yml")):
            for line in path.read_text(encoding="utf-8").splitlines():
                if line.startswith("name:"):
                    workflow_names.add(line.split(":", 1)[1].strip())
                    break
        self.assertEqual(set(gates.RELEASE_WORKFLOWS) - workflow_names, set())
        # Every bound gate owner must be part of the release contract.
        self.assertTrue(set(gates.GATE_WORKFLOWS.values()) <= set(gates.RELEASE_WORKFLOWS))

    def test_release_cli_pass_and_failure_are_deterministic(self):
        client = Mock()
        client.runs_for.return_value = release_runs()
        with patch.object(gates, "_client", return_value=client), \
                contextlib.redirect_stdout(io.StringIO()) as out, \
                contextlib.redirect_stderr(io.StringIO()) as err:
            result = gates.main(["--release", "--sha", SHA])
        self.assertEqual(result, 0)
        self.assertIn("PASS release gates", out.getvalue())
        self.assertEqual(client.runs_for.call_args.args[0], SHA)
        self.assertEqual(client.runs_for.call_args.kwargs["required_workflows"], frozenset(gates.RELEASE_WORKFLOWS))

        client = Mock()
        flutter_jobs = passing_jobs_for("Flutter Client")
        overrides = {
            "Flutter Client": {
                "jobs": [
                    gates.JobResult("Analyze and Test", "completed", "failure"),
                    *flutter_jobs[1:],
                ]
            }
        }
        client.runs_for.return_value = release_runs(overrides)
        with patch.object(gates, "_client", return_value=client), \
                contextlib.redirect_stdout(io.StringIO()), \
                contextlib.redirect_stderr(io.StringIO()) as err:
            result = gates.main(["--release", "--sha", SHA])
        self.assertEqual(result, 1)
        self.assertIn("FAIL release gates", err.getvalue())
        self.assertIn("Flutter Client", err.getvalue())

    def test_release_cli_missing_workflow_fails_closed_without_polling(self):
        runs = [r for r in release_runs() if r.workflow_name != "Rekey Reliability"]
        client = Mock()
        client.runs_for.return_value = runs
        with patch.object(gates, "_client", return_value=client), \
                patch.object(gates.time, "sleep") as sleep, \
                contextlib.redirect_stdout(io.StringIO()), \
                contextlib.redirect_stderr(io.StringIO()) as err:
            result = gates.main(["--release", "--sha", SHA])
        self.assertEqual(result, 1)
        sleep.assert_not_called()
        self.assertIn("Rekey Reliability", err.getvalue())

    def test_release_cli_transport_error_never_passes(self):
        client = Mock()
        client.runs_for.side_effect = gates.GateRequestError("incomplete API response")
        with patch.object(gates, "_client", return_value=client), \
                contextlib.redirect_stdout(io.StringIO()), \
                contextlib.redirect_stderr(io.StringIO()) as err:
            result = gates.main(["--release", "--sha", SHA])
        self.assertEqual(result, 1)
        self.assertIn("api_error", err.getvalue())

    def test_release_mode_rejects_require_combination(self):
        self.assertEqual(gates.main(["--release", "--require", "CI Required", "--sha", SHA]), 2)


class ReleaseCandidateValidationTests(unittest.TestCase):
    """P0 counterexamples: PR aggregates/skips cannot authorize a release."""

    def _assert_blocked(self, workflow, runs, expected):
        finding = gates.classify_workflow_gate(workflow, runs, head_sha=SHA)
        self.assertIs(finding.state, expected, finding.detail)
        self.assertFalse(gates.authorized([finding]))

    def test_ci_skipped_components_with_passing_aggregate_block_pr_and_push(self):
        for event in ("pull_request", "push"):
            with self.subTest(event=event):
                jobs = [
                    job("CI Required"),
                    gates.JobResult("Rust Check", "completed", "skipped"),
                    gates.JobResult("Rust Check (Windows)", "completed", "skipped"),
                    gates.JobResult("Go Check", "completed", "skipped"),
                    gates.JobResult("Admin UI", "completed", "skipped"),
                ]
                expected = gates.GateState.SKIPPED if event == "push" else gates.GateState.MISSING
                self._assert_blocked("CI", [run("CI", event, jobs)], expected)

    def test_single_skipped_ci_component_blocks_release(self):
        jobs = passing_jobs_for("CI")
        jobs[1] = gates.JobResult(jobs[1].name, "completed", "skipped")
        self._assert_blocked("CI", [run("CI", "push", jobs)], gates.GateState.SKIPPED)

    def test_missing_component_blocks_release(self):
        jobs = [item for item in passing_jobs_for("CI") if item.name != "Go Check"]
        self._assert_blocked("CI", [run("CI", "push", jobs)], gates.GateState.MISSING)

    def test_wrong_event_sources_cannot_satisfy_release(self):
        for event in ("pull_request", "workflow_dispatch", "schedule", "repository_dispatch"):
            with self.subTest(event=event):
                self._assert_blocked(
                    "CI", [run("CI", event, passing_jobs_for("CI"))], gates.GateState.MISSING,
                )
        self._assert_blocked(
            "CI",
            [run("CI", "push", passing_jobs_for("CI"), head_branch="codex/experiment")],
            gates.GateState.MISSING,
        )
        self.assertIs(
            gates.classify_workflow_gate(
                "CI",
                [run("CI", "push", passing_jobs_for("CI"), head_branch="main")],
                head_sha=SHA,
            ).state,
            gates.GateState.PASS,
        )

    def test_missing_empty_or_invalid_head_branch_blocks_release(self):
        for branch in (None, "", "   ", " main", "main ", "main\n", 123):
            with self.subTest(branch=repr(branch)):
                self._assert_blocked(
                    "CI",
                    [run("CI", "push", passing_jobs_for("CI"), head_branch=branch)],
                    gates.GateState.API_ERROR,
                )
        # Invalid metadata blocks even if another trusted main success exists.
        self._assert_blocked(
            "CI",
            [
                run("CI", "push", passing_jobs_for("CI"), run_id=1, head_branch="main"),
                run("CI", "push", passing_jobs_for("CI"), run_id=2, head_branch=None),
            ],
            gates.GateState.API_ERROR,
        )

    def test_partial_matrices_block_release(self):
        cases = {
            "Business MTU Budget Required": "Business MTU production path 5/5",
            "DPLPMTUD Required": "DPLPMTUD acceptance (worker-leak)",
            "NAT Topology Gate": "Relay blackhole topology 5/5",
            "OpenWrt Packages": "OpenWrt 25.12 arm64",
            "Parallel Rooms": "Parallel room lifecycle (macos-latest)",
            "Rekey Reliability": "Rekey Regression (macos-latest)",
            "Self-hosted Server": "Native selfhost (windows-latest)",
        }
        for workflow, missing in cases.items():
            with self.subTest(workflow=workflow):
                jobs = [item for item in passing_jobs_for(workflow) if item.name != missing]
                self._assert_blocked(workflow, [run(workflow, "push", jobs)], gates.GateState.MISSING)

    def test_stale_or_partial_newer_push_run_blocks_older_success(self):
        passed = run(
            "CI", "push", passing_jobs_for("CI"), run_id=1,
            created="2026-01-01T00:00:00Z",
        )
        partial_jobs = [item for item in passing_jobs_for("CI") if item.name != "Rust Check"]
        partial = run(
            "CI", "push", partial_jobs, run_id=2, created="2026-01-02T00:00:00Z",
        )
        pending = run(
            "CI", "push", [job("CI Required")], run_id=3,
            created="2026-01-03T00:00:00Z", status="in_progress", conclusion=None,
        )
        failed = run(
            "CI", "push", passing_jobs_for("CI"), run_id=4,
            created="2026-01-04T00:00:00Z", conclusion="failure",
        )
        self._assert_blocked("CI", [passed, partial], gates.GateState.MISSING)
        self._assert_blocked("CI", [passed, pending], gates.GateState.PENDING)
        self._assert_blocked("CI", [passed, failed], gates.GateState.FAIL)

    def test_legal_not_applicable_auxiliary_jobs_may_be_skipped(self):
        jobs = passing_jobs_for("NAT Topology Gate") + [
            gates.JobResult("Plan NAT topology matrix", "completed", "skipped"),
            gates.JobResult("Observability fail-closed injection", "completed", "skipped"),
        ]
        finding = gates.classify_workflow_gate("NAT Topology Gate", [run("NAT Topology Gate", "push", jobs)], head_sha=SHA)
        self.assertIs(finding.state, gates.GateState.PASS, finding.detail)
        ci_jobs = passing_jobs_for("CI") + [gates.JobResult("Classify changes", "completed", "skipped")]
        finding = gates.classify_workflow_gate("CI", [run("CI", "push", ci_jobs)], head_sha=SHA)
        self.assertIs(finding.state, gates.GateState.PASS, finding.detail)

    def test_duplicate_required_job_names_fail_closed(self):
        jobs = passing_jobs_for("CI") + [job("Rust Check")]
        self._assert_blocked("CI", [run("CI", "push", jobs)], gates.GateState.API_ERROR)

    def test_every_release_workflow_has_concrete_required_jobs(self):
        for workflow in gates.RELEASE_WORKFLOWS:
            with self.subTest(workflow=workflow):
                required = gates.RELEASE_REQUIRED_JOBS.get(workflow)
                self.assertTrue(required)
                self.assertEqual(len(required), len(set(required)))


class ReleaseWorkflowContractTests(unittest.TestCase):
    def test_release_workflow_uses_shared_script_not_inline_jq(self):
        text = (ROOT / ".github/workflows/release.yml").read_text(encoding="utf-8")
        self.assertIn("scripts/quality/check_required_gates.py", text)
        self.assertIn("--release --sha", text)
        self.assertIn("P2WLAN_RELEASE_SHA: ${{ github.sha }}", text)
        self.assertNotIn("required=(", text)
        self.assertNotIn("missing successful required workflow for release SHA", text)

    def test_release_contract_documents_shared_gate_rules(self):
        text = (ROOT / "docs/reference/release-contract.md").read_text(encoding="utf-8")
        self.assertIn("scripts/quality/check_required_gates.py", text)
        self.assertIn("权威", text)
        self.assertIn("取消", text)


class PackageTestDraftDeferralTests(unittest.TestCase):
    BUILDS = ("macOS arm64 test DMG", "Android arm64 test APK")

    @staticmethod
    def _run(run_id, head, jobs, *, event="pull_request", conclusion="success", created=None):
        return gates.WorkflowRun(
            run_id=run_id, workflow_name="Package Test Builds", event=event, head_sha=head,
            status="completed", conclusion=conclusion, run_attempt=1,
            created_at=created or f"2026-12-24T00:0{run_id}:00Z",
            jobs=tuple(jobs),
        )

    def _draft_verified(self, run_id=1):
        jobs = [gates.JobResult("Package Test Draft deferral marker", "completed", "success")]
        jobs.extend(gates.JobResult(name, "completed", "skipped") for name in self.BUILDS)
        return self._run(run_id, SHA, jobs)

    def _draft_cancelled(self, run_id=1):
        jobs = [gates.JobResult("Package Test Draft deferral marker", "completed", "skipped")]
        jobs.extend(gates.JobResult(name, "completed", "skipped") for name in self.BUILDS)
        return self._run(run_id, SHA, jobs, conclusion="cancelled")

    def _ready(self, run_id=2, *, results=None):
        results = results or {"macOS arm64 test DMG": "success",
                              "Android arm64 test APK": "success"}
        jobs = [gates.JobResult("Package Test Draft deferral marker", "completed", "skipped")]
        jobs.extend(gates.JobResult(name, "completed", result) for name, result in results.items())
        return self._run(run_id, SHA, jobs)

    def test_fast_ready_after_draft_cancel_passes_with_both_builds(self):
        cancelled = self._draft_cancelled()
        ready = self._ready()
        finding = gates.classify_check("package_test", [cancelled, ready], head_sha=SHA)
        self.assertIs(finding.state, gates.GateState.PASS, finding)
        self.assertIn("run 1", finding.detail)
        self.assertTrue(gates.authorized([finding]))

    def test_draft_marker_alone_never_fakes_packaging_success(self):
        draft = self._draft_verified()
        finding = gates.classify_check("package_test", [draft], head_sha=SHA)
        self.assertIs(finding.state, gates.GateState.MISSING, finding)
        self.assertFalse(gates.authorized([finding]))

    def test_draft_verified_deferral_reused_only_with_ready_build_success(self):
        draft = self._draft_verified()
        ready = self._ready()
        finding = gates.classify_check("package_test", [draft, ready], head_sha=SHA)
        self.assertIs(finding.state, gates.GateState.PASS, finding)
        self.assertIn("ignored verified Draft-deferred skipped runs: run 1", finding.detail)

    def test_ready_without_history_new_push_main_and_old_sha(self):
        ready = self._ready()
        self.assertIs(gates.classify_check("package_test", [ready], head_sha=SHA).state,
                      gates.GateState.PASS)
        new_sha = "c" * 40
        new_ready = self._ready(run_id=5)
        new_ready = gates.WorkflowRun(
            run_id=5, workflow_name="Package Test Builds", event="pull_request",
            head_sha=new_sha, status="completed", conclusion="success", run_attempt=1,
            created_at="2026-12-24T00:05:00Z", jobs=new_ready.jobs,
        )
        self.assertIs(gates.classify_check("package_test", [new_ready], head_sha=new_sha).state,
                      gates.GateState.PASS)
        main = self._ready(run_id=6)
        main = gates.WorkflowRun(
            run_id=6, workflow_name="Package Test Builds", event="push", head_sha=new_sha,
            status="completed", conclusion="success", run_attempt=1,
            created_at="2026-12-24T00:06:00Z", jobs=main.jobs,
        )
        self.assertIs(gates.classify_check("package_test", [main], head_sha=new_sha).state,
                      gates.GateState.PASS)
        # Old-SHA success is not reused for a new SHA.
        self.assertIs(gates.classify_check("package_test", [ready], head_sha=new_sha).state,
                      gates.GateState.MISSING)

    def test_partial_failure_real_skipped_unmarked_and_marker_failure(self):
        draft = self._draft_verified()
        partial = self._ready(run_id=7, results={
            "macOS arm64 test DMG": "failure", "Android arm64 test APK": "success"})
        self.assertIs(
            gates.classify_check("package_test", [draft, partial], head_sha=SHA).state,
            gates.GateState.FAIL,
        )
        skipped_one = self._ready(run_id=8, results={
            "macOS arm64 test DMG": "skipped", "Android arm64 test APK": "success"})
        self.assertIs(
            gates.classify_check("package_test", [draft, skipped_one], head_sha=SHA).state,
            gates.GateState.SKIPPED,
        )
        # Marker success plus one skipped and one success is not a pure deferral;
        # marker success cannot fake packaging or mask the skipped build.
        fake = self._run(9, SHA, [
            gates.JobResult("Package Test Draft deferral marker", "completed", "success"),
            gates.JobResult("macOS arm64 test DMG", "completed", "skipped"),
            gates.JobResult("Android arm64 test APK", "completed", "success"),
        ])
        self.assertIsNot(
            gates.classify_check("package_test", [fake], head_sha=SHA).state,
            gates.GateState.PASS,
        )
        unmarked = self._run(10, SHA, [
            gates.JobResult("Package Test Draft deferral marker", "completed", "skipped"),
            *[gates.JobResult(name, "completed", "skipped") for name in self.BUILDS],
        ])
        ready = self._ready(run_id=11)
        self.assertIs(
            gates.classify_check("package_test", [unmarked, ready], head_sha=SHA).state,
            gates.GateState.SKIPPED,
        )
        marker_failed = self._run(12, SHA, [
            gates.JobResult("Package Test Draft deferral marker", "completed", "failure"),
            *[gates.JobResult(name, "completed", "skipped") for name in self.BUILDS],
        ], conclusion="failure")
        self.assertIs(
            gates.classify_check("package_test", [marker_failed, ready], head_sha=SHA).state,
            gates.GateState.FAIL,
        )


class DraftReadyDeferralTests(unittest.TestCase):
    PLATFORM_JOBS = (
        "Android arm64 CI test APK", "iOS Compile", "Linux x64 Release Bundle",
        "macOS Release Apps", "Windows x64 Release Bundle",
    )
    PLATFORM_CHECKS = (
        "flutter_android", "flutter_ios", "flutter_linux", "flutter_macos", "flutter_windows",
    )

    @staticmethod
    def _run(run_id, head, jobs, *, event="pull_request", conclusion="success", created=None):
        return gates.WorkflowRun(
            run_id=run_id, workflow_name="Flutter Client", event=event, head_sha=head,
            status="completed", conclusion=conclusion, run_attempt=1,
            created_at=created or f"2026-12-24T00:0{run_id}:00Z",
            jobs=tuple(jobs),
        )

    def _draft_run(self, run_id=1):
        jobs = [
            gates.JobResult("Plan Flutter checks", "completed", "success"),
            gates.JobResult("Draft deferral marker", "completed", "success"),
            gates.JobResult("Analyze and Test", "completed", "success"),
        ]
        jobs.extend(gates.JobResult(name, "completed", "skipped") for name in self.PLATFORM_JOBS)
        return self._run(run_id, SHA, jobs)

    def _draft_cancelled_run(self, run_id=1):
        jobs = [
            gates.JobResult("Plan Flutter checks", "completed", "success"),
            gates.JobResult("Draft deferral marker", "completed", "skipped"),
            gates.JobResult("Analyze and Test", "completed", "cancelled"),
        ]
        jobs.extend(gates.JobResult(name, "completed", "skipped") for name in self.PLATFORM_JOBS)
        return self._run(run_id, SHA, jobs, conclusion="cancelled")

    def _ready_run(self, run_id=2, *, analyze_conclusion="success",
                   platform_conclusion="success"):
        jobs = [
            gates.JobResult("Plan Flutter checks", "completed", "success"),
            gates.JobResult("Draft deferral marker", "completed", "skipped"),
            gates.JobResult("Analyze and Test", "completed", analyze_conclusion),
        ]
        jobs.extend(
            gates.JobResult(name, "completed", platform_conclusion) for name in self.PLATFORM_JOBS
        )
        return self._run(run_id, SHA, jobs)

    def test_fast_ready_after_draft_cancel_reruns_analyze_and_platforms(self):
        cancelled = self._draft_cancelled_run()
        ready = self._ready_run()
        for check in (*self.PLATFORM_CHECKS, "flutter_analyze"):
            with self.subTest(check=check):
                finding = gates.classify_check(check, [cancelled, ready], head_sha=SHA)
                self.assertIs(finding.state, gates.GateState.PASS, finding)
                self.assertIn("run 1", finding.detail)
        self.assertTrue(gates.authorized([
            gates.classify_check(name, [cancelled, ready], head_sha=SHA)
            for name in (*self.PLATFORM_CHECKS, "flutter_analyze")
        ]))

    def test_ready_without_history_runs_analyze_and_platforms(self):
        ready = self._ready_run()
        for check in (*self.PLATFORM_CHECKS, "flutter_analyze"):
            with self.subTest(check=check):
                finding = gates.classify_check(check, [ready], head_sha=SHA)
                self.assertIs(finding.state, gates.GateState.PASS, finding)

    def test_draft_to_ready_reruns_analyze_and_completes_deferred_platforms(self):
        draft = self._draft_run()
        ready = self._ready_run()
        for check in self.PLATFORM_CHECKS:
            with self.subTest(check=check):
                finding = gates.classify_check(check, [draft, ready], head_sha=SHA)
                self.assertIs(finding.state, gates.GateState.PASS, finding)
                self.assertIn("ignored verified Draft-deferred skipped runs: run 1", finding.detail)
        analyze = gates.classify_check("flutter_analyze", [draft, ready], head_sha=SHA)
        self.assertIs(analyze.state, gates.GateState.PASS, analyze)
        self.assertNotIn("Ready-continuation", analyze.detail)

    def test_platform_path_uses_verified_draft_deferral_only(self):
        draft = self._run(3, SHA, [
            gates.JobResult("Draft deferral marker", "completed", "success"),
            gates.JobResult("Android arm64 CI test APK", "completed", "skipped"),
        ])
        ready = self._run(4, SHA, [
            gates.JobResult("Draft deferral marker", "completed", "skipped"),
            gates.JobResult("Android arm64 CI test APK", "completed", "success"),
        ])
        finding = gates.classify_check("flutter_android", [draft, ready], head_sha=SHA)
        self.assertIs(finding.state, gates.GateState.PASS, finding)
        self.assertIn("ignored verified Draft-deferred skipped runs: run 3", finding.detail)

    def test_skipped_jobs_alone_never_authorize_a_pass(self):
        draft = self._draft_run()
        for check in self.PLATFORM_CHECKS:
            finding = gates.classify_check(check, [draft], head_sha=SHA)
            self.assertIs(finding.state, gates.GateState.MISSING, finding)
        # Ready skipping Analyze is no longer a special case and blocks.
        ready_skipped_analyze = self._ready_run(run_id=5, analyze_conclusion="skipped")
        finding = gates.classify_check("flutter_analyze", [ready_skipped_analyze], head_sha=SHA)
        self.assertIs(finding.state, gates.GateState.SKIPPED, finding)
        # Ready skipping a platform job is not Draft-deferred proof.
        ready_skipped_platform = self._ready_run(run_id=6, platform_conclusion="skipped")
        finding = gates.classify_check("flutter_android", [ready_skipped_platform], head_sha=SHA)
        self.assertIs(finding.state, gates.GateState.SKIPPED, finding)

    def test_unmarked_or_failed_draft_marker_blocks(self):
        ready = self._ready_run()
        unmarked = self._run(7, SHA, [
            gates.JobResult("Draft deferral marker", "completed", "skipped"),
            *[gates.JobResult(name, "completed", "skipped") for name in self.PLATFORM_JOBS],
        ])
        finding = gates.classify_check("flutter_android", [unmarked, ready], head_sha=SHA)
        self.assertIs(finding.state, gates.GateState.SKIPPED, finding)
        failed_marker = self._run(8, SHA, [
            gates.JobResult("Draft deferral marker", "completed", "failure"),
            *[gates.JobResult(name, "completed", "skipped") for name in self.PLATFORM_JOBS],
        ], conclusion="failure")
        finding = gates.classify_check("flutter_android", [failed_marker, ready], head_sha=SHA)
        self.assertIs(finding.state, gates.GateState.FAIL, finding)

    def test_real_failure_and_cancel_semantics_not_swallowed(self):
        draft = self._draft_run()
        ready_failed_platform = self._ready_run(run_id=9, platform_conclusion="failure")
        self.assertIs(
            gates.classify_check("flutter_android", [draft, ready_failed_platform], head_sha=SHA).state,
            gates.GateState.FAIL,
        )
        draft_failed_analyze = self._run(10, SHA, [
            gates.JobResult("Draft deferral marker", "completed", "success"),
            gates.JobResult("Analyze and Test", "completed", "failure"),
        ], conclusion="failure")
        ready = self._ready_run(run_id=11)
        self.assertIs(
            gates.classify_check("flutter_analyze", [draft_failed_analyze, ready], head_sha=SHA).state,
            gates.GateState.FAIL,
        )
        cancelled = self._run(12, SHA, [
            gates.JobResult("Analyze and Test", "completed", "cancelled"),
            gates.JobResult("Android arm64 CI test APK", "completed", "cancelled"),
        ], conclusion="cancelled")
        self.assertIsNot(
            gates.classify_check("flutter_android", [draft, cancelled], head_sha=SHA).state,
            gates.GateState.PASS,
        )

    def test_ready_new_push_pure_ui_and_main_push(self):
        # Pure UI Ready run: plan selects only flutter_analyze; Analyze runs.
        pure_ui = self._run(13, SHA, [
            gates.JobResult("Draft deferral marker", "completed", "skipped"),
            gates.JobResult("Analyze and Test", "completed", "success"),
        ])
        self.assertIs(
            gates.classify_check("flutter_analyze", [pure_ui], head_sha=SHA).state,
            gates.GateState.PASS,
        )
        new_sha = "c" * 40
        ready_push = self._run(14, new_sha, [
            gates.JobResult("Draft deferral marker", "completed", "skipped"),
            gates.JobResult("Analyze and Test", "completed", "success"),
            *[gates.JobResult(name, "completed", "success") for name in self.PLATFORM_JOBS],
        ])
        for check in (*self.PLATFORM_CHECKS, "flutter_analyze"):
            self.assertIs(
                gates.classify_check(check, [ready_push], head_sha=new_sha).state,
                gates.GateState.PASS,
            )
        main = self._run(15, new_sha, [
            gates.JobResult("Analyze and Test", "completed", "success"),
            *[gates.JobResult(name, "completed", "success") for name in self.PLATFORM_JOBS],
        ], event="push")
        self.assertIs(
            gates.classify_check("flutter_android", [main], head_sha=new_sha).state,
            gates.GateState.PASS,
        )


if __name__ == "__main__":
    unittest.main()
