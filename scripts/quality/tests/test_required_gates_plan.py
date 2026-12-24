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
        ):
            with self.subTest(argv=argv):
                code, _out, err, _ = self._main(argv)
                self.assertEqual(code, 2)
                self.assertIn("FAIL required gates", err)


if __name__ == "__main__":
    unittest.main()
