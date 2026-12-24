"""Static and behavior contracts for release evidence and workflow changes."""

import json
import re
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
sys.path.insert(0, str(Path(__file__).resolve().parent))
import check_required_gates as gates
import ci_matrix_plan
import test_required_trigger_closure as triggers


def _workflow_files():
    result = {}
    for path in sorted((ROOT / ".github/workflows").glob("*.yml")):
        text = path.read_text(encoding="utf-8")
        match = re.search(r"(?m)^name: (.+)$", text)
        if match:
            result[match.group(1)] = (path, text)
    return result


class ReleaseRequirementContractTests(unittest.TestCase):
    def test_release_workflows_match_requirement_keys(self):
        files = _workflow_files()
        self.assertEqual(set(gates.RELEASE_REQUIRED_JOBS), set(gates.RELEASE_WORKFLOWS))
        for name in gates.RELEASE_WORKFLOWS:
            self.assertIn(name, files)

    def test_every_required_job_exists_in_workflow_definition(self):
        files = _workflow_files()
        dynamic = {
            "OpenWrt Packages": (
                "OpenWrt {}",
                [f"{series} {arch}" for series in ("24.10", "25.12") for arch in ("arm64", "x64")],
            ),
            "Self-hosted Server": (
                "Native selfhost ({})",
                ["ubuntu-22.04", "windows-latest"],
            ),
            "Business MTU Budget Required": (
                "Business MTU production path {}/5",
                [str(i) for i in range(1, 6)],
            ),
            "DPLPMTUD Required": (
                "DPLPMTUD acceptance ({})",
                [item["scenario"] for item in ci_matrix_plan.DPLPMTUD_SCENARIOS],
            ),
            "NAT Topology Gate": (
                "Relay blackhole topology {}/5",
                [str(i) for i in range(1, 6)],
            ),
            "Parallel Rooms": (
                "Parallel room lifecycle ({})",
                ["ubuntu-latest", "windows-latest", "macos-latest"],
            ),
            "Rekey Reliability": (
                "Rekey Regression ({})",
                ["ubuntu-latest", "macos-latest"],
            ),
        }
        for workflow in gates.RELEASE_WORKFLOWS:
            path, text = files[workflow]
            required = set(gates.RELEASE_REQUIRED_JOBS[workflow])
            dynamic_names = set()
            if workflow in dynamic:
                template, values = dynamic[workflow]
                dynamic_names = {template.format(value) for value in values}
                self.assertTrue(dynamic_names <= required, (workflow, dynamic_names - required))
                literals = {
                    "OpenWrt Packages": "OpenWrt ${{ matrix.series }} ${{ matrix.arch }}",
                    "Self-hosted Server": "Native selfhost (${{ matrix.os }})",
                    "Business MTU Budget Required": "Business MTU production path ${{ matrix.replica }}/5",
                    "DPLPMTUD Required": "DPLPMTUD acceptance (${{ matrix.scenario }})",
                    "NAT Topology Gate": "Relay blackhole topology ${{ matrix.run }}/5",
                    "Parallel Rooms": "Parallel room lifecycle (${{ matrix.os }})",
                    "Rekey Reliability": "Rekey Regression (${{ matrix.os }})",
                }
                self.assertIn(literals[workflow], text, path)
            for name in required - dynamic_names:
                self.assertIn(name, text, f"{workflow}: required job {name!r} missing from {path}")

    def test_dynamic_required_sets_match_workflow_matrices(self):
        files = _workflow_files()
        business = gates.RELEASE_REQUIRED_JOBS["Business MTU Budget Required"]
        business_matrix = ci_matrix_plan.PROFILES["business-mtu"]["full"]["replica"]
        self.assertEqual(business_matrix, [1, 2, 3, 4, 5])
        for replica in business_matrix:
            self.assertIn(f"Business MTU production path {replica}/5", business)

        dplpmtud = gates.RELEASE_REQUIRED_JOBS["DPLPMTUD Required"]
        scenarios = [item["scenario"] for item in ci_matrix_plan.DPLPMTUD_SCENARIOS]
        self.assertEqual(len(scenarios), 8)
        for scenario in scenarios:
            self.assertIn(f"DPLPMTUD acceptance ({scenario})", dplpmtud)

        nat = gates.RELEASE_REQUIRED_JOBS["NAT Topology Gate"]
        nat_runs = ci_matrix_plan.PROFILES["nat-topology"]["full"]["run"]
        self.assertEqual(nat_runs, [1, 2, 3, 4, 5])
        for run in nat_runs:
            self.assertIn(f"Relay blackhole topology {run}/5", nat)

        _, parallel_text = files["Parallel Rooms"]
        self.assertIn("os: [ubuntu-latest, windows-latest, macos-latest]", parallel_text)
        _, selfhost_text = files["Self-hosted Server"]
        self.assertIn("os: [ubuntu-22.04, windows-latest]", selfhost_text)
        _, openwrt_text = files["OpenWrt Packages"]
        self.assertIn("OpenWrt ${{ matrix.series }} ${{ matrix.arch }}", openwrt_text)
        for series in ("24.10", "25.12"):
            for arch in ("arm64", "x64"):
                self.assertIn(f'{{"series":"{series}","arch":"{arch}"}}', openwrt_text)
        _, rekey_text = files["Rekey Reliability"]
        self.assertIn(
            '[{"os":"ubuntu-latest"},{"os":"macos-latest"}]', rekey_text,
        )

    def test_auxiliary_jobs_are_not_unconditionally_required(self):
        forbidden = {
            "Classify changes",
            "Plan Flutter checks",
            "Plan NAT topology matrix",
            "Plan Business MTU matrix",
            "Plan DPLPMTUD matrix",
            "Observability fail-closed injection",
        }
        required = {
            name for names in gates.RELEASE_REQUIRED_JOBS.values() for name in names
        }
        self.assertEqual(required & forbidden, set())
        # The NAT schedule/conditional probe stays visible in the workflow.
        _, nat_text = _workflow_files()["NAT Topology Gate"]
        self.assertIn("Observability fail-closed injection", nat_text)
        self.assertIn("github.event_name == 'schedule'", nat_text)



class ReleaseMainPushClosureTests(unittest.TestCase):
    SAMPLES = {
        "docs": ["docs/guides/client.md", "README.md"],
        "flutter_ui": [
            "apps/flutter_client/lib/features/dashboard/dashboard_page.dart",
            "apps/flutter_client/lib/shared/widgets/nav.dart",
        ],
        "go": ["server/api/api.go", "server/go.mod"],
        "rust": ["client/daemon/src/transport/session.rs", "Cargo.lock"],
        "version": ["Cargo.toml", "Cargo.lock", "apps/flutter_client/pubspec.yaml"],
        "release_config": [
            ".github/workflows/release.yml",
            ".github/workflows/repository-policy.yml",
            "scripts/release/verify_release_set.py",
            "docs/reference/release-contract.md",
        ],
    }

    def _full_release_runs(self, sha):
        runs = []
        for index, workflow in enumerate(gates.RELEASE_WORKFLOWS, start=1):
            jobs = tuple(
                gates.JobResult(name, "completed", "success")
                for name in gates.RELEASE_REQUIRED_JOBS[workflow]
            )
            runs.append(gates.WorkflowRun(
                run_id=index,
                workflow_name=workflow,
                event="push",
                head_sha=sha,
                status="completed",
                conclusion="success",
                run_attempt=1,
                created_at=f"2026-01-01T00:00:{index:02d}Z",
                jobs=jobs,
                head_branch="main",
            ))
        return runs

    def test_release_push_triggers_are_unfiltered_for_every_release_workflow(self):
        files = _workflow_files()
        for workflow in gates.RELEASE_WORKFLOWS:
            path, text = files[workflow]
            trigger = triggers._event(text, "push")
            self.assertIsNone(trigger["paths"], f"{workflow} ({path})")
            self.assertIsNone(trigger["paths-ignore"], f"{workflow} ({path})")
            self.assertIn("main", trigger["branches"], f"{workflow} ({path})")
            for scenario, paths in self.SAMPLES.items():
                for sample in paths:
                    self.assertTrue(
                        triggers._triggers(trigger, sample),
                        f"{workflow} push must trigger for {scenario} path {sample}",
                    )

    def test_release_matrices_and_plans_are_full_on_push(self):
        for profile in ("business-mtu", "dplpmtud", "nat-topology"):
            matrix, mode, reason = ci_matrix_plan.choose_matrix(profile, "push", {}, ROOT)
            self.assertEqual(mode, "full", profile)
            self.assertEqual(reason, "event=push", profile)
            self.assertEqual(matrix, dict(ci_matrix_plan.PROFILES[profile]["full"]), profile)
        files = _workflow_files()
        _, openwrt = files["OpenWrt Packages"]
        self.assertIn("github.event_name == 'pull_request'", openwrt)
        for combo in ('{"series":"24.10","arch":"arm64"}', '{"series":"24.10","arch":"x64"}',
                      '{"series":"25.12","arch":"arm64"}', '{"series":"25.12","arch":"x64"}'):
            self.assertIn(combo, openwrt)
        _, rekey = files["Rekey Reliability"]
        self.assertIn('[{"os":"ubuntu-latest"},{"os":"macos-latest"}]', rekey)
        _, ci = files["CI"]
        self.assertIn("fallback_reason=non_pull_request_full", ci)
        _, flutter = files["Flutter Client"]
        self.assertIn('if [ "$EVENT_NAME" != "pull_request" ]', flutter)

    def test_release_dry_run_closure_for_main_push_samples(self):
        # Dry run only: synthesize complete push evidence for every release
        # workflow and verify exact-SHA authorization without creating a tag or
        # publishing anything. Trigger closure is checked per changed-path class.
        files = _workflow_files()
        for scenario, paths in self.SAMPLES.items():
            with self.subTest(scenario=scenario):
                for workflow in gates.RELEASE_WORKFLOWS:
                    _, text = files[workflow]
                    trigger = triggers._event(text, "push")
                    self.assertTrue(
                        all(triggers._triggers(trigger, path) for path in paths),
                        f"{workflow} missing evidence for {scenario}: {paths}",
                    )
                runs = self._full_release_runs("c" * 40)
                findings = [
                    gates.classify_workflow_gate(workflow, runs, head_sha="c" * 40)
                    for workflow in gates.RELEASE_WORKFLOWS
                ]
                self.assertTrue(gates.authorized(findings), scenario)
                # A missing any concrete job at the same SHA must fail closed.
                broken = self._full_release_runs("c" * 40)
                broken[0] = gates.WorkflowRun(
                    **{**broken[0].__dict__,
                       "jobs": tuple(broken[0].jobs[:-1])}
                )
                self.assertFalse(gates.authorized([
                    gates.classify_workflow_gate(workflow, broken, head_sha="c" * 40)
                    for workflow in gates.RELEASE_WORKFLOWS
                ]), scenario)


class WorkflowChangeValidationTests(unittest.TestCase):
    def test_policy_job_runs_consumer_contracts_for_workflow_changes(self):
        text = (ROOT / ".github/workflows/repository-policy.yml").read_text(encoding="utf-8")
        self.assertIn("unittest discover -s scripts/quality/tests", text)
        self.assertIn("unittest discover -s scripts/security/tests", text)
        self.assertIn("scripts.selfhost.test_contract", text)
        self.assertIn("unittest discover -s scripts/dplpmtud", text)
        self.assertIn("scripts.mobile_lifecycle.test_aggregate_evidence", text)
        self.assertIn("scripts.windows_lifecycle.test_aggregate_evidence", text)
        self.assertIn("scripts/release/test_release_set.py", text)
        self.assertIn("scripts/release/test_client_update.py", text)
        self.assertIn("scripts/security/workflow_permissions.py", text)
        self.assertIn("scripts/security/credential_scan.py", text)

    def test_repository_policy_polling_is_bounded_and_optimizes_inflight_api_usage(self):
        text = (ROOT / ".github/workflows/repository-policy.yml").read_text(encoding="utf-8")
        self.assertIn("--timeout-seconds 1800", text)
        self.assertIn("--timeout-seconds 3600", text)
        self.assertIn("--poll-seconds 20", text)
        self.assertIn("--max-transient-errors 3", text)
        self.assertNotIn("--timeout-seconds 5400", text)
        gate_text = (ROOT / "scripts/quality/check_required_gates.py").read_text(encoding="utf-8")
        self.assertIn('run.workflow_name == FULL_ENTRY_WORKFLOW', gate_text)
        self.assertIn("--max-transient-errors", gate_text)

    def test_ci_non_pr_events_force_full_validation(self):
        text = (ROOT / ".github/workflows/ci.yml").read_text(encoding="utf-8")
        self.assertIn('EVENT_NAME: ${{ github.event_name }}', text)
        self.assertIn('if [[ "${EVENT_NAME:-}" != "pull_request" ]]', text)
        self.assertIn("fallback_reason=non_pull_request_full", text)

    def test_classifier_invalid_map_fails_closed(self):
        with tempfile.NamedTemporaryFile("w", suffix=".json", delete=False) as handle:
            handle.write("{invalid")
            bad_map = handle.name
        result = subprocess.run(
            [
                sys.executable,
                str(ROOT / "scripts/quality/classify_changes.py"),
                "--map", bad_map,
                "--repo-root", str(ROOT),
                "--base", "HEAD",
                "--head", "HEAD",
            ],
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
            check=False,
        )
        self.assertNotEqual(result.returncode, 0)
        self.assertTrue(result.stderr)
        policy = (ROOT / ".github/workflows/repository-policy.yml").read_text(encoding="utf-8")
        self.assertIn("set -euo pipefail", policy)
        self.assertIn('python3 "$trusted/classify_changes.py"', policy)

    def test_ci_full_labeled_subscription_does_not_require_empty_commit(self):
        files = _workflow_files()
        _, entry = files["CI Full Verification"]
        trigger = triggers._event(entry, "pull_request")
        self.assertIsNone(trigger["paths"])
        self.assertIsNone(trigger["paths-ignore"])
        self.assertEqual(set(trigger["types"]), {"labeled", "unlabeled"})
        self.assertIn("github.event.label.name == 'ci:full'", entry)
        self.assertIn("github.event.action == 'labeled'", entry)
        self.assertNotIn("contains(github.event.pull_request.labels.*.name, 'ci:full')", entry)
        self.assertIn("request-guard:", entry)
        self.assertIn("scripts/quality/full_matrix_request.py", entry)
        self.assertIn("needs.request-guard.outputs.proceed == 'true'", entry)
        self.assertIn("cancel-in-progress: true", entry)
        self.assertIn("&& github.run_id || 'active'", entry)
        for name in (
            "Business MTU Budget Required",
            "DPLPMTUD Required",
            "NAT Topology Gate",
            "OpenWrt Packages",
            "Rekey Reliability",
        ):
            _, text = files[name]
            self.assertIn("workflow_call:", text, name)
            self.assertIn("full_matrix", text, name)
            self.assertNotIn("types: [opened, synchronize, reopened, labeled]", text, name)
            trigger = triggers._event(text, "pull_request")
            self.assertIn(trigger["types"], (None, ()), name)
        # Controlled entry passes force_full to the full-matrix workflows.
        plan = ci_matrix_plan.choose_matrix(
            "business-mtu", "pull_request",
            {"pull_request": {"labels": [{"name": "ci:full"}]}},
            ROOT, force_full=True,
        )
        self.assertEqual(plan[1], "full")
        self.assertEqual(plan[2], "force_full")
        # Repository Policy re-evaluates on label changes and appends the
        # controlled matrix checks while requiring the full entry evidence.
        policy = files["Repository Policy"][1]
        policy_trigger = triggers._event(policy, "pull_request")
        self.assertIn("labeled", policy_trigger["types"] or ())
        self.assertIn("unlabeled", policy_trigger["types"] or ())
        self.assertIn("ready_for_review", policy_trigger["types"] or ())
        self.assertIn("FULL_REQUEST_EXPLICIT:", policy)
        self.assertIn("--plan-full-matrix", policy)
        self.assertIn("--plan-full-matrix-if-requested", policy)
        self.assertNotIn("CI_FULL:", policy)
        self.assertIn("Lightweight Draft preflight", policy)
        self.assertIn("github.event.pull_request.draft", policy)
        # Unrelated labels use a unique concurrency group; removing ci:full
        # shares the active group and cancels superseded full runs.
        self.assertIn("github.event.label.name != 'ci:full'", entry)
        self.assertIn("github.run_id || 'active'", entry)

if __name__ == "__main__":
    unittest.main(verbosity=2)
