"""Deterministic tests for the single plan-aware PR gate."""

import contextlib
import io
import json
import sys
import unittest
from pathlib import Path
from unittest.mock import Mock, patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import check_required_gates as gates

ROOT = Path(__file__).resolve().parents[3]
SHA = "c" * 40


def workflow(name):
    return (ROOT / ".github" / "workflows" / name).read_text(encoding="utf-8")


def job(name, conclusion="success", status="completed"):
    return gates.JobResult(name=name, status=status, conclusion=conclusion)


def run(workflow, jobs, *, event="pull_request", run_id=1):
    return gates.WorkflowRun(
        run_id=run_id,
        workflow_name=workflow,
        event=event,
        head_sha=SHA,
        status="completed",
        conclusion="success",
        run_attempt=1,
        created_at="2026-01-01T00:00:00Z",
        jobs=tuple(jobs),
    )


class MappingContractTests(unittest.TestCase):
    def test_every_classifier_check_has_a_bound_owner(self):
        mapping = json.loads((ROOT / "scripts/quality/component_map.json").read_text(encoding="utf-8"))
        self.assertEqual(set(gates.CHECK_GATES), set(mapping["checks"]))
        for check, metadata in mapping["checks"].items():
            workflow, job_name = gates.CHECK_GATES[check]
            self.assertEqual(workflow, metadata["workflow"], check)
            if job_name is not None and job_name in gates.GATE_WORKFLOWS:
                self.assertEqual(gates.GATE_WORKFLOWS[job_name], workflow, check)

    def test_job_and_workflow_modes_keep_fail_closed_states(self):
        ci = run("CI", [job("Rust Check")])
        self.assertIs(gates.classify_check("rust", [ci], head_sha=SHA).state, gates.GateState.PASS)
        failed = run("CI", [job("Rust Check", conclusion="failure")])
        self.assertIs(gates.classify_check("rust", [failed], head_sha=SHA).state, gates.GateState.FAIL)
        skipped = run("CI", [job("Rust Check", conclusion="skipped")])
        self.assertIs(gates.classify_check("rust", [skipped], head_sha=SHA).state, gates.GateState.SKIPPED)
        rekey = run("Rekey Reliability", [job("Rekey Regression (ubuntu-latest)")])
        self.assertIs(gates.classify_check("rekey", [rekey], head_sha=SHA).state, gates.GateState.PASS)
        rekey_skipped = run("Rekey Reliability", [job("Rekey Regression (ubuntu-latest)", conclusion="skipped")])
        self.assertIs(
            gates.classify_check("rekey", [rekey_skipped], head_sha=SHA).state,
            gates.GateState.SKIPPED,
        )
        self.assertIs(
            gates.classify_check("not-a-check", [rekey], head_sha=SHA).state,
            gates.GateState.API_ERROR,
        )


class PlanCliTests(unittest.TestCase):
    def _main(self, argv, client=None):
        out, err = io.StringIO(), io.StringIO()
        with contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
            with patch.object(gates, "_client", return_value=client) as factory:
                code = gates.main(argv)
        return code, out.getvalue(), err.getvalue(), factory

    def test_policy_only_plan_is_satisfied_without_api_call(self):
        factory = Mock(side_effect=AssertionError("API must not be queried"))
        with patch.object(gates, "_client", factory):
            code, out, err, _ = self._main([
                "--sha", SHA, "--plan-checks", "policy", "--plan-fallback", "false",
                "--satisfied-check", "policy",
            ])
        self.assertEqual(code, 0, err)
        self.assertIn("PASS planned gates", out)
        factory.assert_not_called()

    def test_plan_polls_only_planned_external_owner_workflows(self):
        client = Mock()
        client.runs_for.return_value = [run("CI", [job("Rust Check")])]
        code, out, err, _ = self._main([
            "--sha", SHA, "--plan-checks", "policy,rust", "--plan-fallback", "false",
            "--satisfied-check", "policy",
        ], client)
        self.assertEqual(code, 0, err)
        self.assertIn("PASS required gates", out)
        client.runs_for.assert_called_with(SHA, required_workflows=frozenset({"CI"}))

    def test_plan_failure_and_missing_block(self):
        for jobs in ([], [job("Rust Check", conclusion="failure")]):
            client = Mock()
            client.runs_for.return_value = [run("CI", jobs)] if jobs else []
            code, _out, err, _ = self._main([
                "--sha", SHA, "--plan-checks", "rust", "--plan-fallback", "false",
            ], client)
            self.assertEqual(code, 1, err)
            self.assertIn("FAIL required gates", err)

    def _full_entry_run(self, omit=None):
        jobs = []
        for caller, owner in gates.FULL_ENTRY_CALLS.items():
            for name in gates.RELEASE_REQUIRED_JOBS[owner]:
                full_name = f"{caller} / {name}"
                if full_name != omit:
                    jobs.append(job(full_name))
        return run(gates.FULL_ENTRY_WORKFLOW, jobs)

    def test_plan_full_matrix_requires_complete_controlled_entry(self):
        checks = ",".join(sorted(gates.FULL_ENTRY_CHECKS))
        client = Mock()
        client.runs_for.return_value = [self._full_entry_run()]
        code, out, err, _ = self._main([
            "--sha", SHA, "--plan-checks", checks, "--plan-fallback", "false",
            "--plan-full-matrix",
        ], client)
        self.assertEqual(code, 0, err)
        self.assertIn("PASS required gates", out)
        call = client.runs_for.call_args
        self.assertEqual(call.args[0], SHA)
        expected = {
            gates.CHECK_GATES[name][0] for name in gates.FULL_ENTRY_CHECKS
        } | {gates.FULL_ENTRY_WORKFLOW}
        self.assertEqual(call.kwargs["required_workflows"], frozenset(expected))

        # Missing a single concrete matrix job blocks.
        client = Mock()
        client.runs_for.return_value = [self._full_entry_run("openwrt-full / OpenWrt 25.12 x64")]
        code, _out, err, _ = self._main([
            "--sha", SHA, "--plan-checks", "openwrt", "--plan-fallback", "false",
            "--plan-full-matrix",
        ], client)
        self.assertEqual(code, 1, err)
        self.assertIn("missing", err.getvalue() if hasattr(err, "getvalue") else err)

        # A skipped matrix job blocks.
        skipped_jobs = [
            gates.JobResult(item.name, "completed", "skipped")
            if item.name == "business-mtu / Business MTU production path 5/5"
            else item
            for item in self._full_entry_run().jobs
        ]
        client = Mock()
        client.runs_for.return_value = [run(gates.FULL_ENTRY_WORKFLOW, skipped_jobs)]
        code, _out, err, _ = self._main([
            "--sha", SHA, "--plan-checks", "business_mtu", "--plan-fallback", "false",
            "--plan-full-matrix",
        ], client)
        self.assertEqual(code, 1, err)
        self.assertIn("skipped", err)

        # Non-pull_request entry runs are not accepted.
        client = Mock()
        manual = gates.WorkflowRun(
            run_id=9, workflow_name=gates.FULL_ENTRY_WORKFLOW, event="workflow_dispatch",
            head_sha=SHA, status="completed", conclusion="success", run_attempt=1,
            created_at="2026-01-01T00:00:00Z", jobs=self._full_entry_run().jobs,
        )
        client.runs_for.return_value = [manual]
        code, _out, err, _ = self._main([
            "--sha", SHA, "--plan-checks", "openwrt", "--plan-fallback", "false",
            "--plan-full-matrix",
        ], client)
        self.assertEqual(code, 1, err)

        # A normal owner workflow success cannot replace full entry evidence.
        normal = run("OpenWrt Packages", [job("OpenWrt 25.12 x64"), job("OpenWrt Packages Required")])
        client = Mock()
        client.runs_for.return_value = [normal]
        code, _out, err, _ = self._main([
            "--sha", SHA, "--plan-checks", "openwrt", "--plan-fallback", "false",
            "--plan-full-matrix",
        ], client)
        self.assertEqual(code, 1, err)

        # Without the full-matrix flag the ordinary owner workflow remains valid.
        client = Mock()
        client.runs_for.return_value = [normal]
        code, _out, err, _ = self._main([
            "--sha", SHA, "--plan-checks", "openwrt", "--plan-fallback", "false",
        ], client)
        self.assertEqual(code, 0, err)

    def _skipped_entry_run(self, run_id=2, created="2026-01-01T00:00:00Z"):
        # A labeled/unlabeled/synchronize event without ci:full runs the entry
        # workflow but all caller jobs skip; no reusable called jobs exist.
        skipped = [
            job(f"{caller}", conclusion="skipped") for caller in gates.FULL_ENTRY_CALLS
        ]
        return gates.WorkflowRun(
            run_id=run_id, workflow_name=gates.FULL_ENTRY_WORKFLOW,
            event="pull_request", head_sha=SHA, status="completed",
            conclusion="skipped", run_attempt=1, created_at=created,
            jobs=tuple(skipped),
        )

    def test_all_skipped_full_entry_noise_does_not_pollute_valid_matrix(self):
        base = self._full_entry_run()
        valid = gates.WorkflowRun(
            run_id=10, workflow_name=gates.FULL_ENTRY_WORKFLOW, event="pull_request",
            head_sha=SHA, status="completed", conclusion="success", run_attempt=1,
            created_at="2026-01-01T00:02:00Z", jobs=base.jobs,
        )
        older_noise = self._skipped_entry_run(run_id=2, created="2026-01-01T00:01:00Z")
        newer_noise = self._skipped_entry_run(run_id=20, created="2026-01-01T00:03:00Z")
        # Unrelated label / unlabeled synchronize noise both before and after
        # the valid full run must be ignored, not turn the result PENDING.
        for runs in ([older_noise, valid], [valid, newer_noise], [older_noise, valid, newer_noise]):
            with self.subTest(run_ids=[item.run_id for item in runs]):
                finding = gates.classify_check("openwrt", list(runs), head_sha=SHA, full_matrix=True)
                self.assertIs(finding.state, gates.GateState.PASS, finding)
        only_noise = gates.classify_check("openwrt", [newer_noise, older_noise], head_sha=SHA, full_matrix=True)
        self.assertIs(only_noise.state, gates.GateState.MISSING, only_noise)
        # A real full-entry run with skipped required matrix jobs still blocks.
        skipped_required = gates.WorkflowRun(
            run_id=30, workflow_name=gates.FULL_ENTRY_WORKFLOW, event="pull_request",
            head_sha=SHA, status="completed", conclusion="skipped", run_attempt=1,
            created_at="2026-01-01T00:04:00Z",
            jobs=tuple(
                gates.JobResult(item.name, "completed", "skipped")
                for item in base.jobs
            ),
        )
        blocked = gates.classify_check("openwrt", [valid, skipped_required], head_sha=SHA, full_matrix=True)
        self.assertIs(blocked.state, gates.GateState.SKIPPED, blocked)

    def test_plan_full_matrix_ignores_same_sha_skipped_entry_noise(self):
        base = self._full_entry_run()
        valid = gates.WorkflowRun(
            run_id=10, workflow_name=gates.FULL_ENTRY_WORKFLOW, event="pull_request",
            head_sha=SHA, status="completed", conclusion="success", run_attempt=1,
            created_at="2026-01-01T00:02:00Z", jobs=base.jobs,
        )
        client = Mock()
        client.runs_for.return_value = [
            valid,
            self._skipped_entry_run(run_id=20, created="2026-01-01T00:03:00Z"),
        ]
        code, out, err, _ = self._main([
            "--sha", SHA, "--plan-checks", "openwrt", "--plan-fallback", "false",
            "--plan-full-matrix", "--timeout-seconds", "0", "--poll-seconds", "1",
        ], client)
        self.assertEqual(code, 0, err)
        self.assertIn("PASS required gates", out)

    def _valid_full_run(self, *, run_id=10, head=SHA, created="2026-01-01T00:02:00Z"):
        base = self._full_entry_run()
        return gates.WorkflowRun(
            run_id=run_id, workflow_name=gates.FULL_ENTRY_WORKFLOW, event="pull_request",
            head_sha=head, status="completed", conclusion="success", run_attempt=1,
            created_at=created, jobs=base.jobs,
        )

    def test_if_requested_plan_without_full_run_stays_normal_plan(self):
        client = Mock()
        client.runs_for.return_value = []
        code, out, err, _ = self._main([
            "--sha", SHA, "--plan-checks", "policy", "--plan-fallback", "false",
            "--satisfied-check", "policy", "--plan-full-matrix-if-requested",
            "--timeout-seconds", "0", "--poll-seconds", "1",
        ], client)
        self.assertEqual(code, 0, err)
        self.assertIn("PASS required gates", out)
        self.assertNotIn("openwrt", out)
        client.runs_for.assert_called_once_with(SHA, required_workflows=frozenset({gates.FULL_ENTRY_WORKFLOW}))

    def test_if_requested_plan_uses_same_sha_real_full_and_ignores_noise(self):
        valid = self._valid_full_run(run_id=10)
        noise = self._skipped_entry_run(run_id=20, created="2026-01-01T00:03:00Z")
        client = Mock()
        client.runs_for.return_value = [noise, valid]
        code, out, err, _ = self._main([
            "--sha", SHA, "--plan-checks", "policy", "--plan-fallback", "false",
            "--satisfied-check", "policy", "--plan-full-matrix-if-requested",
            "--timeout-seconds", "0", "--poll-seconds", "1",
        ], client)
        self.assertEqual(code, 0, err)
        self.assertIn("openwrt: pass (full-entry", out)
        self.assertIn("ignored all-skipped non-entry runs: run 20", out)
        self.assertEqual(
            client.runs_for.call_args.kwargs["required_workflows"],
            frozenset({gates.FULL_ENTRY_WORKFLOW}),
        )

    def test_if_requested_plan_does_not_reuse_old_sha_full_evidence(self):
        old = self._valid_full_run(run_id=10, head="d" * 40)
        # API leaking an old-SHA run must not satisfy the new SHA or trigger
        # full-matrix requirements for the new commit.
        client = Mock()
        client.runs_for.return_value = [old]
        code, out, err, _ = self._main([
            "--sha", SHA, "--plan-checks", "policy", "--plan-fallback", "false",
            "--satisfied-check", "policy", "--plan-full-matrix-if-requested",
            "--timeout-seconds", "0", "--poll-seconds", "1",
        ], client)
        self.assertEqual(code, 0, err)
        self.assertNotIn("full-entry", out)
        self.assertNotIn("openwrt", out)
        self.assertEqual(gates._detect_full_request([old], SHA)[0], "none")

    def test_if_requested_old_full_evidence_cannot_satisfy_new_sha_normal_check(self):
        old = self._valid_full_run(run_id=10, head="d" * 40)
        client = Mock()
        client.runs_for.return_value = [old]
        code, _out, err, _ = self._main([
            "--sha", SHA, "--plan-checks", "openwrt", "--plan-fallback", "false",
            "--plan-full-matrix-if-requested", "--timeout-seconds", "0", "--poll-seconds", "1",
        ], client)
        self.assertEqual(code, 1, err)
        self.assertIn("missing", err)

    def test_if_requested_pending_inflight_without_jobs_waits_bounded(self):
        pending = gates.WorkflowRun(
            run_id=50, workflow_name=gates.FULL_ENTRY_WORKFLOW, event="pull_request",
            head_sha=SHA, status="in_progress", conclusion=None, run_attempt=1,
            created_at="2026-01-01T00:02:00Z", jobs=(),
        )
        client = Mock()
        client.runs_for.return_value = [pending]
        code, out, err, _ = self._main([
            "--sha", SHA, "--plan-checks", "policy", "--plan-fallback", "false",
            "--satisfied-check", "policy", "--plan-full-matrix-if-requested",
            "--timeout-seconds", "0", "--poll-seconds", "1",
        ], client)
        self.assertEqual(code, 1)
        self.assertIn("full request detection pending", out)
        self.assertIn("timed out", err)

    def test_ready_missing_planned_check_fails_fast_without_waiting(self):
        client = Mock()
        client.runs_for.return_value = []
        code, _out, err, _ = self._main([
            "--sha", SHA, "--plan-checks", "openwrt", "--plan-fallback", "false",
            "--plan-full-matrix-if-requested", "--timeout-seconds", "60", "--poll-seconds", "1",
        ], client)
        self.assertEqual(code, 1, err)
        self.assertIn("missing", err)
        self.assertNotIn("timed out", err)
        self.assertEqual(client.runs_for.call_count, 1)

    def test_normal_multiple_pushes_do_not_request_or_reuse_full_matrix(self):
        old = self._valid_full_run(run_id=10, head="d" * 40)
        for index, sha in enumerate(("1" * 40, "2" * 40, "3" * 40)):
            with self.subTest(push=index, sha=sha):
                client = Mock()
                client.runs_for.return_value = [old]
                code, out, err, _ = self._main([
                    "--sha", sha, "--plan-checks", "policy", "--plan-fallback", "false",
                    "--satisfied-check", "policy", "--plan-full-matrix-if-requested",
                    "--timeout-seconds", "0", "--poll-seconds", "1",
                ], client)
                self.assertEqual(code, 0, err)
                self.assertNotIn("full-entry", out)
                self.assertNotIn("openwrt", out)

    def test_ready_enforces_normal_planned_check_without_full_request(self):
        owner = gates.CHECK_GATES["openwrt"][0]
        normal = run(owner, [job("OpenWrt 25.12 x64"), job("OpenWrt Packages Required")])
        client = Mock()
        client.runs_for.return_value = [normal]
        code, out, err, _ = self._main([
            "--sha", SHA, "--plan-checks", "openwrt", "--plan-fallback", "false",
            "--plan-full-matrix-if-requested", "--timeout-seconds", "0", "--poll-seconds", "1",
        ], client)
        self.assertEqual(code, 0, err)
        self.assertIn("openwrt", out)
        self.assertNotIn("full-entry", out)

    def test_real_full_entry_failure_is_not_swallowed_by_noise_policy(self):
        base = self._full_entry_run()
        valid = self._valid_full_run(run_id=10)
        failed = gates.WorkflowRun(
            run_id=30, workflow_name=gates.FULL_ENTRY_WORKFLOW, event="pull_request",
            head_sha=SHA, status="completed", conclusion="failure", run_attempt=1,
            created_at="2026-01-01T00:04:00Z",
            jobs=tuple(
                gates.JobResult(item.name, "completed", "failure")
                if item.name == "openwrt-full / OpenWrt 25.12 x64"
                else item for item in base.jobs
            ),
        )
        finding = gates.classify_check("openwrt", [valid, failed], head_sha=SHA, full_matrix=True)
        self.assertIs(finding.state, gates.GateState.FAIL, finding)

    def test_explicit_full_matrix_adds_all_heavy_checks(self):
        client = Mock()
        client.runs_for.return_value = [self._valid_full_run()]
        code, out, err, _ = self._main([
            "--sha", SHA, "--plan-checks", "policy", "--plan-fallback", "false",
            "--satisfied-check", "policy", "--plan-full-matrix",
            "--timeout-seconds", "0", "--poll-seconds", "1",
        ], client)
        self.assertEqual(code, 0, err)
        for check in gates.FULL_ENTRY_CHECKS:
            self.assertIn(check, out)
        self.assertIn("full-entry", out)

    def test_fallback_plan_requires_every_check_owner(self):
        client = Mock()
        client.runs_for.side_effect = gates.GateRequestError("stop after scope check")
        code, _out, err, _ = self._main([
            "--sha", SHA, "--plan-checks", "", "--plan-fallback", "true",
            "--satisfied-check", "policy",
        ], client)
        self.assertEqual(code, 1)
        expected = frozenset(
            workflow for check, (workflow, _job) in gates.CHECK_GATES.items() if check != "policy"
        )
        client.runs_for.assert_called_once_with(SHA, required_workflows=expected)

    def test_invalid_plan_modes_fail_usage(self):
        for argv in (
            ["--sha", SHA, "--plan-checks", "nope", "--plan-fallback", "false"],
            ["--sha", SHA, "--plan-checks", "rust", "--plan-fallback", "false", "--satisfied-check", "policy"],
            ["--sha", SHA, "--plan-checks", "", "--plan-fallback", "false"],
            ["--sha", SHA, "--plan-checks", "policy", "--plan-fallback", "false", "--release"],
            ["--sha", SHA, "--plan-checks", "policy"],
            ["--sha", SHA, "--plan-full-matrix"],
            ["--sha", SHA, "--plan-checks", "policy", "--plan-fallback", "false",
             "--plan-full-matrix", "--release"],
        ):
            with self.subTest(argv=argv):
                code, _out, err, _ = self._main(argv)
                self.assertEqual(code, 2)
                self.assertIn("FAIL required gates", err)


class RepositoryPolicyWorkflowTests(unittest.TestCase):
    def test_required_job_is_single_plan_aware_gate(self):
        text = workflow("repository-policy.yml")
        required = text.split("  required:\n", 1)[1]
        self.assertIn("name: Repository Policy Required", required)
        self.assertIn("actions: read", required)
        self.assertIn("--plan-checks", required)
        self.assertIn("--plan-fallback", required)
        self.assertIn("--satisfied-check policy", required)
        self.assertIn("trusted-pr-gate", required)
        self.assertIn("check_required_gates.py", required)
        self.assertIn("github.event.pull_request.head.sha", required)

    def test_repository_policy_reconciles_explicit_full_and_ready(self):
        text = workflow("repository-policy.yml")
        trigger = text.split("  pull_request:\n", 1)[1].split("\n  workflow_dispatch:", 1)[0]
        for event_type in ("labeled", "unlabeled", "ready_for_review"):
            self.assertIn(event_type, trigger)
        self.assertIn("FULL_REQUEST_EXPLICIT:", text)
        self.assertIn("--plan-full-matrix-if-requested", text)
        self.assertIn("--plan-full-matrix", text)
        self.assertNotIn("CI_FULL:", text)
        self.assertNotIn("contains(github.event.pull_request.labels", text)
        self.assertIn("FULL_MATRIX:", text)
        enforce = text.split("Enforce planned component gates", 1)[1]
        self.assertIn("--plan-full-matrix", enforce)
        self.assertIn("--plan-full-matrix-if-requested", enforce)
        # Draft runs only the lightweight preflight; Ready enforces the plan.
        self.assertIn("if: github.event_name == 'pull_request' && github.event.pull_request.draft", text)
        self.assertIn("Lightweight Draft preflight", text)
        self.assertIn("if: github.event_name == 'pull_request' && !github.event.pull_request.draft", text)
        # Transitional base gate selection requires all new flags/controls.
        for flag in ("--plan-full-matrix", "--plan-full-matrix-if-requested", "--max-transient-errors"):
            self.assertIn(f'grep -q -- "{flag}"', text)

    def test_policy_job_retains_agents_basic_checks(self):
        policy = workflow("repository-policy.yml").split("  policy:\n", 1)[1].split("  required:\n", 1)[0]
        for marker in (
            "scripts/docs/verify_repository.py",
            "scripts/quality/check_code_health.py",
            "python3 -m unittest discover -s scripts/quality/tests",
            "scripts/install-server.sh",
            "scripts/security/credential_scan.py",
            "scripts/security/workflow_permissions.py",
        ):
            self.assertIn(marker, policy)

    def test_component_workflows_no_longer_poll_each_other(self):
        for name in (
            "business-mtu-budget-required.yml",
            "dplpmtud-required.yml",
            "path-state-machine-required.yml",
        ):
            text = workflow(name)
            self.assertNotIn("existing_required_gates", text, name)
            self.assertNotIn("lifecycle_and_topology_gates", text, name)
            self.assertNotIn("--require", text, name)
            self.assertNotIn("check_required_gates.py", text.split("jobs:\n", 1)[1], name)


if __name__ == "__main__":
    unittest.main()
