"""Regression contracts for release/selfhost pure verifier/test PR trigger whitelist.

These tests exercise the real repository classifier, component map, generated
workflow path filters, and required-gate owner mapping. They use repository
relative paths only and do not depend on external replay fixtures.
"""

from __future__ import annotations

import fnmatch
import json
import re
import sys
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
sys.path.insert(0, str(Path(__file__).resolve().parent))
import classify_changes as classifier
import check_required_gates as gates
import ci_matrix_plan
import render_pr_triggers
import test_required_trigger_closure as triggers

RELEASE_PURE = [
    "scripts/release/verify_release_set.py",
    "scripts/release/test_release_set.py",
    "scripts/release/test_client_update.py",
    "scripts/release/verify_published_release.py",
    "scripts/release/test_verify_published_release.py",
]
RELEASE_DIST = [
    "scripts/release/test_prepare_distribution.py",
    "scripts/release/test_refresh_distribution_index.py",
    "scripts/release/test_sign_distribution_index.py",
    "scripts/release/test_mirror_distribution_assets.py",
]
SELFHOST_VERIFIER = [
    "scripts/selfhost/verify_published_server.py",
    "scripts/selfhost/test_verify_published_server.py",
    "scripts/selfhost/test_server_source.py",
]
ALL_WHITELIST = RELEASE_PURE + RELEASE_DIST + SELFHOST_VERIFIER
EXPECTED_CHECKS = {
    **{path: ["policy", "release_contract"] for path in RELEASE_PURE},
    **{path: ["policy", "release_contract", "selfhost"] for path in RELEASE_DIST},
    **{path: ["policy", "selfhost"] for path in SELFHOST_VERIFIER},
}

RAW_MAP = json.loads((ROOT / "scripts/quality/component_map.json").read_text(encoding="utf-8"))
COMPONENT_MAP = classifier.load_component_map(ROOT / "scripts/quality/component_map.json")
WORKFLOWS = triggers._workflows()
ALL_CHECKS = COMPONENT_MAP.all_checks()
RULE_PATTERNS = [pattern for rule in RAW_MAP["rules"] for pattern in rule["patterns"]]
CHECK_WORKFLOW = {check: metadata["workflow"] for check, metadata in RAW_MAP["checks"].items()}


def workflow_text(name: str) -> str:
    return WORKFLOWS[name]["text"]


def plan_for_entries(entries):
    return classifier.classify_change_list(entries, COMPONENT_MAP)


def plan_for_path(path: str, *, status: str = "M", old_path: str | None = None,
                  new_path: str | None = None):
    if status == "M":
        change = classifier.Change(status="M", old_path=None, new_path=None, path=path)
    elif status == "A":
        change = classifier.Change(status="A", old_path=None, new_path=path, path=path)
    elif status == "D":
        change = classifier.Change(status="D", old_path=path, new_path=None, path=None)
    elif status == "R":
        change = classifier.Change(status="R100", old_path=old_path, new_path=new_path, path=None)
    else:
        raise ValueError(status)
    return plan_for_entries([change])


def owner_workflows(checks) -> set[str]:
    return {gates.CHECK_GATES[check][0] for check in checks if check in gates.CHECK_GATES}


def pr_triggered(paths, *, ready_for_review: bool = False) -> set[str]:
    result = set()
    for name, item in WORKFLOWS.items():
        if name == "CI Full Verification":
            continue
        try:
            trigger = triggers._event(item["text"], "pull_request")
        except ValueError:
            continue
        if ready_for_review:
            types = trigger["types"]
            if types is None or "ready_for_review" not in types:
                continue
        if any(triggers._triggers(trigger, path) for path in paths):
            result.add(name)
    return result


def job_block(workflow_name: str, job_id: str) -> str:
    text = workflow_text(workflow_name)
    jobs_section = text.split("\njobs:\n", 1)[1]
    match = re.search(
        rf"(?ms)^  {re.escape(job_id)}:\n(.*?)(?=^  [A-Za-z0-9_-]+:\n|\Z)",
        jobs_section,
    )
    if match is None:
        raise AssertionError(f"{workflow_name}: missing job {job_id}")
    return match.group(1)


def job_has_no_pr_skip_condition(workflow_name: str, job_id: str) -> None:
    block = job_block(workflow_name, job_id)
    match = re.search(r"(?m)^    if: (.+)$", block)
    if match is not None:
        condition = match.group(1)
        if "pull_request" not in condition and "push" not in condition:
            raise AssertionError(f"{workflow_name}:{job_id} has unrelated if: {condition}")
        if "false" in condition:
            raise AssertionError(f"{workflow_name}:{job_id} has false if: {condition}")
    for forbidden in ("github.event.pull_request.draft == true", "github.event_name == 'schedule'"):
        if forbidden in block:
            raise AssertionError(f"{workflow_name}:{job_id} can be skipped: {forbidden}")


class ReleaseWhitelistClassificationTests(unittest.TestCase):
    def test_exact_whitelist_classification_is_minimal_and_not_fallback(self):
        for path in ALL_WHITELIST:
            with self.subTest(path=path):
                plan = plan_for_path(path)
                self.assertFalse(plan["fallback"], plan["fallback_reason"])
                self.assertEqual(plan["checks"], EXPECTED_CHECKS[path])
                self.assertEqual(plan["unknown_paths"], [])

    def test_whitelist_pr_triggers_only_planned_owner_workflows(self):
        for path in ALL_WHITELIST:
            with self.subTest(path=path):
                plan = plan_for_path(path)
                expected = owner_workflows(plan["checks"])
                actual = pr_triggered([path])
                self.assertEqual(actual, expected)
                self.assertNotIn("Flutter Client", actual)
                self.assertNotIn("Package Test Builds", actual)
                self.assertNotIn("Windows Server Candidate", actual)

    def test_mixed_whitelist_pr_triggers_exact_owners_without_heavy_workflows(self):
        plan = plan_for_path(ALL_WHITELIST[0])
        # Classify all files in one change set to check the union rather than one file.
        entries = [classifier.Change(status="M", old_path=None, new_path=None, path=path)
                   for path in ALL_WHITELIST]
        plan = plan_for_entries(entries)
        self.assertFalse(plan["fallback"])
        self.assertEqual(plan["checks"], ["policy", "release_contract", "selfhost"])
        expected = owner_workflows(plan["checks"])
        self.assertEqual(expected,
                         {"Repository Policy", "Release Post-publish Audit", "Self-hosted Server"})
        self.assertEqual(pr_triggered(ALL_WHITELIST), expected)

    def test_shared_build_signing_packaging_scripts_remain_broad(self):
        broad_release = [
            "scripts/release/verify_release_identity.py",
            "scripts/release/client_update.py",
            "scripts/release/release_assets.py",
            "scripts/release/write_artifact_metadata.py",
            "scripts/release/prepare_distribution.py",
            "scripts/release/sign_distribution_index.py",
            "scripts/release/build_flutter_client.sh",
        ]
        for path in broad_release:
            with self.subTest(path=path):
                plan = plan_for_path(path)
                self.assertIn("release_contract", plan["checks"])
                self.assertIn("flutter_android", plan["checks"])
                self.assertIn("package_test", plan["checks"])
        broad_selfhost = [
            "scripts/selfhost/package_server_source.py",
            "scripts/selfhost/package_windows_server.py",
            "scripts/selfhost/test_windows_server_package.py",
            "scripts/selfhost/smoke.go",
        ]
        for path in broad_selfhost:
            with self.subTest(path=path):
                plan = plan_for_path(path)
                self.assertIn("selfhost", plan["checks"])
                self.assertIn("windows_server_bundle", plan["checks"])

    def test_shared_desktop_transport_fixture_triggers_both_contract_ends(self):
        fixture = "contracts/fixtures/desktop_transport_launch.json"
        plan = plan_for_path(fixture)
        self.assertFalse(plan["fallback"], plan["fallback_reason"])
        self.assertIn("rust", plan["checks"])
        self.assertIn("flutter_analyze", plan["checks"])
        self.assertNotIn("flutter_android", plan["checks"])
        actual = pr_triggered([fixture])
        self.assertEqual(actual, {"CI", "Flutter Client", "Repository Policy"})
        flutter_job = job_block("Flutter Client", "analyze-test")
        self.assertIn("flutter_analyze", flutter_job)
        self.assertIn("flutter test", flutter_job)
        rust_job = job_block("CI", "rust")
        self.assertIn("run_cargo_test.py", rust_job)


class ReleaseWhitelistExecutionTests(unittest.TestCase):
    def test_each_release_whitelist_file_has_non_skipped_test_job(self):
        policy = job_block("Repository Policy", "policy")
        contract = job_block("Release Post-publish Audit", "contract-tests")
        job_has_no_pr_skip_condition("Repository Policy", "policy")
        job_has_no_pr_skip_condition("Release Post-publish Audit", "contract-tests")
        self.assertIn("python3 scripts/release/test_release_set.py", policy)
        self.assertIn("python3 scripts/release/test_client_update.py", policy)
        self.assertIn("scripts/release/verify_release_set.py", policy)
        self.assertIn("python3 scripts/release/test_verify_published_release.py", contract)
        self.assertIn("verify_release_set.py",
                      (ROOT / "scripts/release/test_release_set.py").read_text(encoding="utf-8"))
        self.assertIn("verify_published_release.py",
                      (ROOT / "scripts/release/test_verify_published_release.py").read_text(encoding="utf-8"))
        for path in RELEASE_PURE:
            with self.subTest(path=path):
                plan = plan_for_path(path)
                triggered = pr_triggered([path])
                self.assertTrue({"Repository Policy", "Release Post-publish Audit"} <= triggered)

    def test_distribution_tests_run_on_non_skipped_linux_native_job(self):
        native = job_block("Self-hosted Server", "native")
        job_has_no_pr_skip_condition("Self-hosted Server", "native")
        self.assertIn("os: [ubuntu-22.04, windows-latest]", native)
        self.assertIn("if: runner.os == 'Linux'", native)
        self.assertIn("python3 -m unittest discover -s scripts/release -p 'test_*distribution*.py'", native)
        for path in RELEASE_DIST:
            with self.subTest(path=path):
                name = Path(path).name
                self.assertTrue(fnmatch.fnmatch(name, "test_*distribution*.py"), name)
                triggered = pr_triggered([path])
                self.assertIn("Self-hosted Server", triggered)

    def test_selfhost_verifier_tests_run_on_non_skipped_linux_native_job(self):
        native = job_block("Self-hosted Server", "native")
        job_has_no_pr_skip_condition("Self-hosted Server", "native")
        self.assertIn("if: runner.os == 'Linux'", native)
        self.assertIn("python3 -m unittest discover -s scripts/selfhost -p 'test_*.py'", native)
        self.assertIn("verify_published_server.py",
                      (ROOT / "scripts/selfhost/test_verify_published_server.py").read_text(encoding="utf-8"))
        self.assertIn("package_server_source.py",
                      (ROOT / "scripts/selfhost/test_server_source.py").read_text(encoding="utf-8"))
        windows_bundle_jobs = workflow_text("Windows Server Candidate").split("\njobs:\n", 1)[1]
        self.assertNotIn("verify_published_server.py", windows_bundle_jobs)
        self.assertNotIn("test_server_source.py", windows_bundle_jobs)
        for path in SELFHOST_VERIFIER:
            with self.subTest(path=path):
                if Path(path).name.startswith("test_"):
                    self.assertTrue(fnmatch.fnmatch(Path(path).name, "test_*.py"), path)
                else:
                    self.assertEqual(Path(path).name, "verify_published_server.py")
                    self.assertIn(
                        "verify_published_server.py",
                        (ROOT / "scripts/selfhost/test_verify_published_server.py").read_text(
                            encoding="utf-8",
                        ),
                    )
                triggered = pr_triggered([path])
                self.assertEqual(triggered, {"Repository Policy", "Self-hosted Server"})

    def test_all_whitelist_files_tested_in_retained_owner_workflow(self):
        for path in ALL_WHITELIST:
            with self.subTest(path=path):
                triggered = pr_triggered([path])
                owners = owner_workflows(EXPECTED_CHECKS[path])
                self.assertEqual(triggered, owners)
                self.assertTrue(triggered)


class ReleaseWhitelistConservatismTests(unittest.TestCase):
    def test_unknown_new_renamed_deleted_and_workflow_changes_remain_conservative(self):
        rename_release = plan_for_path(
            "scripts/release/new_verifier.py", status="R",
            old_path="scripts/release/verify_release_set.py",
            new_path="scripts/release/new_verifier.py",
        )
        self.assertFalse(rename_release["fallback"])
        self.assertIn("flutter_android", rename_release["checks"])
        self.assertIn("package_test", rename_release["checks"])
        self.assertTrue({"Flutter Client", "Package Test Builds"} <= pr_triggered(
            ["scripts/release/new_verifier.py", "scripts/release/verify_release_set.py"]))

        rename_unknown = plan_for_path(
            "scripts/newarea/verify_release_set.py", status="R",
            old_path="scripts/release/verify_release_set.py",
            new_path="scripts/newarea/verify_release_set.py",
        )
        self.assertTrue(rename_unknown["fallback"])
        self.assertEqual(rename_unknown["checks"], ALL_CHECKS)

        unknown = plan_for_path("tools/unknown.file", status="A")
        self.assertTrue(unknown["fallback"])
        self.assertEqual(unknown["checks"], ALL_CHECKS)
        all_owner_workflows = owner_workflows(ALL_CHECKS)
        self.assertEqual(pr_triggered(["tools/unknown.file"]), all_owner_workflows)

        new_release = plan_for_path("scripts/release/new_verifier.py", status="A")
        self.assertIn("flutter_android", new_release["checks"])
        self.assertIn("package_test", new_release["checks"])
        new_selfhost = plan_for_path("scripts/selfhost/new_verifier.py", status="A")
        self.assertIn("windows_server_bundle", new_selfhost["checks"])
        self.assertEqual(new_selfhost["checks"], ["policy", "selfhost", "windows_server_bundle"])

        deleted_release = plan_for_path("scripts/release/verify_release_set.py", status="D")
        self.assertEqual(deleted_release["checks"], ["policy", "release_contract"])
        self.assertEqual(pr_triggered(["scripts/release/verify_release_set.py"]),
                         {"Repository Policy", "Release Post-publish Audit"})
        deleted_selfhost = plan_for_path("scripts/selfhost/verify_published_server.py", status="D")
        self.assertEqual(deleted_selfhost["checks"], ["policy", "selfhost"])
        self.assertEqual(pr_triggered(["scripts/selfhost/verify_published_server.py"]),
                         {"Repository Policy", "Self-hosted Server"})

        workflow_change = plan_for_path(".github/workflows/release-post-publish-audit.yml")
        self.assertFalse(workflow_change["fallback"])
        self.assertEqual(workflow_change["checks"], ["policy", "workflow_lint"])
        self.assertEqual(pr_triggered([".github/workflows/release-post-publish-audit.yml"]),
                         {"Repository Policy", "Workflow Lint"})

    def test_classification_failure_falls_back_full_or_blocks(self):
        for raw in (
            b"M\0scripts/release/verify_release_set.py",
            b"",
            b"M\0scripts/release/verify_release_set.py\0R\0oldonly",
        ):
            with self.subTest(raw=raw):
                plan = classifier.classify_diff_bytes(
                    COMPONENT_MAP, raw, base="a" * 40, head="b" * 40,
                    range_mode="direct", max_paths=5000,
                )
                self.assertTrue(plan["fallback"])
                self.assertEqual(plan["checks"], ALL_CHECKS)
        with tempfile.NamedTemporaryFile("w", suffix=".json", delete=False) as handle:
            handle.write("{invalid")
            bad_map = handle.name
        with self.assertRaises(classifier.ComponentMapError):
            classifier.load_component_map(Path(bad_map))

    def test_draft_ready_ci_full_push_and_release_do_not_shrink(self):
        for path in ALL_WHITELIST:
            with self.subTest(path=path):
                opened = pr_triggered([path])
                ready = pr_triggered([path], ready_for_review=True)
                self.assertTrue(opened)
                self.assertIn("Repository Policy", ready)
                self.assertNotIn("Flutter Client", ready)
                self.assertNotIn("Package Test Builds", ready)
                self.assertNotIn("Windows Server Candidate", ready)
        repo_policy_trigger = triggers._event(workflow_text("Repository Policy"), "pull_request")
        self.assertIn("ready_for_review", repo_policy_trigger["types"])
        flutter_trigger = triggers._event(workflow_text("Flutter Client"), "pull_request")
        package_trigger = triggers._event(workflow_text("Package Test Builds"), "pull_request")
        self.assertIn("ready_for_review", flutter_trigger["types"])
        self.assertIn("ready_for_review", package_trigger["types"])

        ci_full = workflow_text("CI Full Verification")
        ci_full_trigger = triggers._event(ci_full, "pull_request")
        self.assertEqual(set(ci_full_trigger["types"]), {"labeled", "unlabeled"})
        for caller in ("business-mtu", "dplpmtud", "nat-topology", "openwrt-full", "rekey"):
            self.assertIn(caller, ci_full)
        self.assertEqual(ci_full.count("full_matrix: true"), 5)
        for profile in ("business-mtu", "dplpmtud", "nat-topology"):
            matrix, mode, reason = ci_matrix_plan.choose_matrix(profile, "push", {}, ROOT)
            self.assertEqual(mode, "full", profile)
            self.assertEqual(reason, "event=push", profile)
            self.assertEqual(matrix, dict(ci_matrix_plan.PROFILES[profile]["full"]), profile)

        for workflow in gates.RELEASE_WORKFLOWS:
            with self.subTest(workflow=workflow):
                trigger = triggers._event(workflow_text(workflow), "push")
                self.assertIsNone(trigger["paths"], workflow)
                self.assertIsNone(trigger["paths-ignore"], workflow)
                self.assertIn("main", trigger["branches"])
                for path in ALL_WHITELIST + ["tools/unknown.file", "scripts/release/new_verifier.py"]:
                    self.assertTrue(triggers._triggers(trigger, path), (workflow, path))

        audit_push = triggers._event(workflow_text("Release Post-publish Audit"), "push")
        self.assertEqual(audit_push["paths"], (
            "scripts/release/verify_published_release.py",
            "scripts/release/release_assets.py",
            "scripts/release/client_update.py",
            "scripts/release/test_verify_published_release.py",
            ".github/workflows/release-post-publish-audit.yml",
            "docs/reference/release-contract.md",
        ))
        audit_release = workflow_text("Release Post-publish Audit")
        self.assertIn("  release:\n    types: [published]", audit_release)
        self.assertIn("workflow_call:", audit_release)
        self.assertIn("workflow_dispatch:", audit_release)
        release_worker = workflow_text("Release")
        self.assertIn('tags:\n      - "v*"', release_worker)
        self.assertIn("workflow_dispatch:", release_worker)

    def test_generated_paths_ignore_order_and_idempotency(self):
        self.assertEqual(render_pr_triggers.render_all(check=True), [])
        self.assertEqual(len(RULE_PATTERNS), len(set(RULE_PATTERNS)))
        for name, item in sorted(WORKFLOWS.items()):
            if name in ("Repository Policy", "CI Full Verification"):
                continue
            try:
                trigger = triggers._event(item["text"], "pull_request")
            except ValueError:
                continue
            entries = trigger["paths-ignore"]
            if entries is None:
                continue
            with self.subTest(workflow=name):
                self.assertEqual(len(entries), len(RULE_PATTERNS))
                self.assertEqual(len(entries), len(set(entries)))
                for specific in ALL_WHITELIST:
                    if specific not in entries:
                        continue
                    broad = ("scripts/release/**" if specific.startswith("scripts/release/")
                             else "scripts/selfhost/**")
                    if broad in entries:
                        self.assertLess(entries.index(broad), entries.index(specific),
                                        (name, broad, specific))
                owned = {check for check, workflow in CHECK_WORKFLOW.items()
                         if workflow == name}
                for path in ALL_WHITELIST:
                    plan = plan_for_path(path)
                    needed = bool(set(plan["checks"]) & owned)
                    self.assertEqual(triggers._triggers(trigger, path), needed,
                                     (name, path, entries.index(path) if path in entries else None))
                for path in ("scripts/release/other_shared.py", "scripts/selfhost/other_shared.py"):
                    plan = plan_for_path(path)
                    needed = bool(set(plan["checks"]) & owned)
                    self.assertEqual(triggers._triggers(trigger, path), needed, (name, path))


if __name__ == "__main__":
    unittest.main()
