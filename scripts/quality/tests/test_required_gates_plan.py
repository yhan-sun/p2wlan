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

    def test_repository_policy_reconciles_ci_full_label(self):
        text = workflow("repository-policy.yml")
        trigger = text.split("  pull_request:\n", 1)[1].split("\n  workflow_dispatch:", 1)[0]
        self.assertIn("labeled", trigger)
        self.assertIn("unlabeled", trigger)
        self.assertIn("CI_FULL:", text)
        self.assertIn("--plan-full-matrix", text)
        for check in gates.FULL_ENTRY_CHECKS:
            self.assertIn(check, text)
        self.assertIn("FULL_MATRIX:", text)
        self.assertIn("--plan-full-matrix", text.split("Enforce planned component gates", 1)[1])
        # Transitional base gate selection must not pass the new flag to an old
        # base script that only supports --plan-checks.
        self.assertIn('grep -q -- "--plan-full-matrix"', text)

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
