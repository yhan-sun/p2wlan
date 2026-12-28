import contextlib
import io
import json
import shutil
import subprocess
import sys
import tempfile
import unittest
from argparse import Namespace
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import ci_matrix_plan as plan

NAT_SIM = Path(__file__).resolve().parents[2] / "nat-sim"
sys.path.insert(0, str(NAT_SIM))
import collect_evidence as nat_collect
import select_attempt_evidence as nat_select


def nat_status(process_id, expected_path="relay", revision=4):
    peer = {
        "node_id": "node-b",
        "online": True,
        "relay_confirmed_endpoint": "relay.test" if expected_path == "relay" else None,
        "relay_confirmed_generation": 1 if expected_path == "relay" else None,
        "relay_confirmed_connection_id": 12 if expected_path == "relay" else None,
        "relay_first_business_sent_generation": 1 if expected_path == "relay" else None,
        "relay_first_business_received_generation": 1 if expected_path == "relay" else None,
        "relay_first_business_exchange_generation": 1 if expected_path == "relay" else None,
    }
    summary = {
        "schema_version": 2,
        "peer_id": "node-b",
        "path": expected_path,
        "network_generation": 1,
        "first_usable_at_ms": 20,
        "transition_revision": 3,
        "relay_ready_at_ms": 10,
        "first_usable_delta_ms": 10,
        "direct_first_remaining_ms_at_relay_ready": 2500,
        "business_sent": True,
        "business_received": True,
        "business_exchange": True,
        "relay_id": "relay.test" if expected_path == "relay" else None,
        "relay_connection_id": 12 if expected_path == "relay" else None,
        "source": "authoritative_business_ingress_commit",
    }
    return {
        "process_id": process_id,
        "node_id": "node-a",
        "network_generation": 1,
        "uptime_ms": 30,
        "revision": revision,
        "captured_revision": revision,
        "captured_at_ms": 30,
        "peer_snapshot_stale": False,
        "relay_connected": expected_path == "relay",
        "connection_timeline": {
            "correlation_id": "node-a-1",
            "events": [
                {
                    "event": "relay_transport_ready_peer",
                    "at_ms": 10,
                    "peer_id": "node-b",
                    "connection_generation": 1,
                    "direct_first_remaining_ms": 2500,
                },
                {
                    "event": "first_usable_path",
                    "at_ms": 20,
                    "path": expected_path,
                    "peer_id": "node-b",
                    "connection_generation": 1,
                },
            ],
            "first_usable_summaries": [summary],
        },
        "peers": [peer],
        "stats": {"outbound_drops": {}, "outbound_loss_events": []},
        "health": {
            "critical_tasks": [
                {"critical": True, "running": True, "finished": False, "error": None}
            ]
        },
    }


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
        self.assertEqual((mode, nat), ("pr", {"run": [1, 2, 3, 4, 5]}))

    def _write_nat_artifact(self, root, run_id, topology, replica, source, workflow):
        expected_path = "relay" if topology == "relay-blackhole" else "direct"
        if topology == "direct-cold-start":
            name = f"nat-topology-direct-{run_id}-1"
        else:
            name = f"nat-topology-relay-{run_id}-1-{replica}-of-5"
        output = root / name / "round-1"
        output.mkdir(parents=True)
        work = root / f"_fixture-{topology}-{replica}"
        work.mkdir(parents=True)
        baseline = nat_status(1234, expected_path, revision=1)
        baseline["captured_at_ms"] = 5
        baseline["uptime_ms"] = 5
        final = nat_status(1234, expected_path)
        log = work / "nat.log"
        log_text = "overlay_payload_verified\noverlay_burst_complete\n"
        if expected_path == "direct":
            log_text = "direct_promoted\n" + log_text
        log.write_text(log_text, encoding="utf-8")
        paths = {}
        for label, value in (
            ("baseline_a", baseline), ("baseline_b", baseline),
            ("final_a", final), ("final_b", final),
        ):
            path = work / f"{label}.json"
            path.write_text(json.dumps(value), encoding="utf-8")
            paths[label] = str(path)
        record = nat_collect.build_record(Namespace(
            topology=topology,
            replica=replica,
            round=1,
            source_head_sha=source,
            workflow_sha=workflow,
            baseline_a=paths["baseline_a"],
            baseline_b=paths["baseline_b"],
            final_a=paths["final_a"],
            final_b=paths["final_b"],
            log_a=str(log),
            log_b=str(log),
            expected_path=expected_path,
            overlay_burst=64 if expected_path == "relay" else 0,
            allow_replay_rejects=False,
        ))
        self.assertEqual(record["result"], "pass", record.get("decision"))
        (output / "nat-evidence.json").write_text(json.dumps(record), encoding="utf-8")
        (output / "nat-attempts.json").write_text(json.dumps({
            "schema_version": 1,
            "scenario_id": record["scenario_id"],
            "source_head_sha": source,
            "workflow_sha": workflow,
            "attempts": [{
                "attempt": 1,
                "exit_code": 0,
                "business_validation_started": True,
                "reason_codes": [],
                "evidence_path": "nat-evidence.json",
                "readiness_paths": [],
                "classification": {"retryable": False, "reason": "accepted"},
                "infrastructure_evidence": None,
            }],
            "final_adjudication": {
                "result": "pass", "attempt": 1, "reason_code": None,
            },
        }), encoding="utf-8")

    def test_nat_pr_plan_select_aggregate_requires_all_five_relays(self):
        head = self._commit("docs/nat-plan.md", "docs\n", "NAT unrelated docs change")
        matrix, mode, reason = plan.choose_matrix(
            "nat-topology", "pull_request", self._event(head), self.repo
        )
        self.assertEqual((mode, reason), ("pr", "pull_request_representative"))
        self.assertEqual(matrix, {"run": [1, 2, 3, 4, 5]})
        run_id = 424242
        source, workflow = "a" * 40, "b" * 40
        with tempfile.TemporaryDirectory() as directory:
            base = Path(directory)
            artifacts = base / "artifacts"
            artifacts.mkdir()
            self._write_nat_artifact(
                artifacts, run_id, "direct-cold-start", 1, source, workflow
            )
            for replica in matrix["run"]:
                self._write_nat_artifact(
                    artifacts, run_id, "relay-blackhole", replica, source, workflow
                )
            selected = base / "selected"
            chosen = nat_select.lay_out(artifacts, selected, run_id)
            self.assertEqual(set(chosen), set(nat_select.expected_scenarios()))
            self.assertEqual(len(list((selected / "relay").iterdir())), 5)
            aggregate_path = base / "aggregate.json"
            completed = subprocess.run(
                [
                    sys.executable, str(NAT_SIM / "aggregate_evidence.py"),
                    "--input-root", str(selected),
                    "--source-head-sha", source,
                    "--workflow-sha", workflow,
                    "--github-run-id", str(run_id),
                    "--github-run-attempt", "1",
                    "--output", str(aggregate_path),
                ],
                capture_output=True, text=True, check=False,
            )
            self.assertEqual(completed.returncode, 0, completed.stdout + completed.stderr)
            aggregate_result = json.loads(aggregate_path.read_text(encoding="utf-8"))
            self.assertEqual(aggregate_result["result"], "pass")
            self.assertEqual(aggregate_result["attempt_stats"]["scenario_count"], 6)
            self.assertEqual(aggregate_result["executed_scenario_count"], 6)

            one_replica = base / "one-replica"
            one_replica.mkdir()
            self._write_nat_artifact(
                one_replica, run_id, "direct-cold-start", 1, source, workflow
            )
            self._write_nat_artifact(
                one_replica, run_id, "relay-blackhole", 1, source, workflow
            )
            with self.assertRaisesRegex(
                nat_select.SelectionError,
                "nat_evidence_missing:relay-blackhole-2,relay-blackhole-3,relay-blackhole-4,relay-blackhole-5",
            ):
                nat_select.lay_out(one_replica, base / "one-selected", run_id)

            incomplete = base / "incomplete"
            shutil.copytree(selected, incomplete)
            shutil.rmtree(next((incomplete / "relay").glob("*-3-of-5")))
            incomplete_path = base / "incomplete.json"
            failed = subprocess.run(
                [
                    sys.executable, str(NAT_SIM / "aggregate_evidence.py"),
                    "--input-root", str(incomplete),
                    "--source-head-sha", source,
                    "--workflow-sha", workflow,
                    "--github-run-id", str(run_id),
                    "--github-run-attempt", "1",
                    "--output", str(incomplete_path),
                ],
                capture_output=True, text=True, check=False,
            )
            self.assertNotEqual(failed.returncode, 0)
            incomplete_result = json.loads(incomplete_path.read_text(encoding="utf-8"))
            self.assertNotEqual(incomplete_result["result"], "pass")
            self.assertIn("missing_scenario", json.dumps(incomplete_result))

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
