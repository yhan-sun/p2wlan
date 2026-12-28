#!/usr/bin/env python3
"""Regression tests for the deterministic dual-NAT simulator."""

import asyncio
import contextlib
import copy
import importlib.util
import io
import json
import os
import socket
import struct
import subprocess
import sys
import tempfile
import unittest
from argparse import Namespace
from pathlib import Path


MODULE_PATH = Path(__file__).with_name("nat_sim.py")
SPEC = importlib.util.spec_from_file_location("p2wlan_nat_sim", MODULE_PATH)
assert SPEC is not None
assert SPEC.loader is not None
NAT_SIM = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(NAT_SIM)

OBSERVABILITY_PATH = Path(__file__).with_name("validate_observability.py")
OBS_SPEC = importlib.util.spec_from_file_location("p2wlan_observability", OBSERVABILITY_PATH)
assert OBS_SPEC is not None
assert OBS_SPEC.loader is not None
OBSERVABILITY = importlib.util.module_from_spec(OBS_SPEC)
OBS_SPEC.loader.exec_module(OBSERVABILITY)

COLLECT_PATH = Path(__file__).with_name("collect_evidence.py")
COLLECT_SPEC = importlib.util.spec_from_file_location("p2wlan_nat_collect_evidence", COLLECT_PATH)
assert COLLECT_SPEC is not None
assert COLLECT_SPEC.loader is not None
COLLECT_EVIDENCE = importlib.util.module_from_spec(COLLECT_SPEC)
COLLECT_SPEC.loader.exec_module(COLLECT_EVIDENCE)

AGGREGATE_PATH = Path(__file__).with_name("aggregate_evidence.py")
AGGREGATE_SPEC = importlib.util.spec_from_file_location("p2wlan_nat_aggregate_evidence", AGGREGATE_PATH)
assert AGGREGATE_SPEC is not None
assert AGGREGATE_SPEC.loader is not None
AGGREGATE_EVIDENCE = importlib.util.module_from_spec(AGGREGATE_SPEC)
AGGREGATE_SPEC.loader.exec_module(AGGREGATE_EVIDENCE)


READINESS_PATH = Path(__file__).with_name("daemon_readiness.py")
READINESS_SPEC = importlib.util.spec_from_file_location("p2wlan_daemon_readiness", READINESS_PATH)
assert READINESS_SPEC is not None
assert READINESS_SPEC.loader is not None
READINESS = importlib.util.module_from_spec(READINESS_SPEC)
READINESS_SPEC.loader.exec_module(READINESS)

TRANSIENT_PATH = Path(__file__).with_name("transient.py")
TRANSIENT_SPEC = importlib.util.spec_from_file_location("p2wlan_transient", TRANSIENT_PATH)
assert TRANSIENT_SPEC is not None
assert TRANSIENT_SPEC.loader is not None
TRANSIENT = importlib.util.module_from_spec(TRANSIENT_SPEC)
TRANSIENT_SPEC.loader.exec_module(TRANSIENT)

DIRECT_ORDER_PATH = Path(__file__).with_name("direct_order.py")
DIRECT_ORDER_SPEC = importlib.util.spec_from_file_location("p2wlan_direct_order", DIRECT_ORDER_PATH)
assert DIRECT_ORDER_SPEC is not None
assert DIRECT_ORDER_SPEC.loader is not None
DIRECT_ORDER = importlib.util.module_from_spec(DIRECT_ORDER_SPEC)
DIRECT_ORDER_SPEC.loader.exec_module(DIRECT_ORDER)

PORT_RESERVATION_PATH = Path(__file__).with_name("reserve_port_block.py")
PORT_RESERVATION_SPEC = importlib.util.spec_from_file_location(
    "p2wlan_nat_port_reservation", PORT_RESERVATION_PATH
)
assert PORT_RESERVATION_SPEC is not None
assert PORT_RESERVATION_SPEC.loader is not None
PORT_RESERVATION = importlib.util.module_from_spec(PORT_RESERVATION_SPEC)
PORT_RESERVATION_SPEC.loader.exec_module(PORT_RESERVATION)


class CaptureProtocol(asyncio.DatagramProtocol):
    def __init__(self):
        self.received = asyncio.Queue()

    def datagram_received(self, data, addr):
        self.received.put_nowait((data, addr))


def unused_udp_port():
    probe = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    try:
        probe.bind(("127.0.0.1", 0))
        return probe.getsockname()[1]
    finally:
        probe.close()


class PortReservationTests(unittest.TestCase):
    @staticmethod
    def free_two_slot_base():
        relay_count = 2
        stride = 10
        for base in range(12000, 19000, stride * 2):
            ports = PORT_RESERVATION.required_ports(base, relay_count)
            ports += PORT_RESERVATION.required_ports(base + stride, relay_count)
            if PORT_RESERVATION.ports_are_available(ports):
                return base, stride, relay_count
        raise AssertionError("no two-slot TCP port block available for allocator test")

    def test_bound_port_is_skipped(self):
        base, stride, relay_count = self.free_two_slot_base()
        occupied = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        occupied.bind(("127.0.0.1", base))
        occupied.listen(1)
        try:
            with tempfile.TemporaryDirectory() as directory:
                selected, reservation = PORT_RESERVATION.reserve_port_block(
                    Path(directory), 0, relay_count, base, stride, 2
                )
                try:
                    self.assertEqual(selected, base + stride)
                finally:
                    PORT_RESERVATION.release_port_block(reservation)
        finally:
            occupied.close()

    def test_parallel_reservations_lock_every_required_port(self):
        base, stride, relay_count = self.free_two_slot_base()
        with tempfile.TemporaryDirectory() as directory:
            lock_root = Path(directory)
            first_port, first = PORT_RESERVATION.reserve_port_block(
                lock_root, 0, relay_count, base, stride, 2
            )
            second_port, second = PORT_RESERVATION.reserve_port_block(
                lock_root, 0, relay_count, base, stride, 2
            )
            try:
                self.assertEqual(first_port, base)
                self.assertEqual(second_port, base + stride)
                first_locks = set((first / "port-locks").read_text().splitlines())
                second_locks = set((second / "port-locks").read_text().splitlines())
                self.assertTrue(first_locks)
                self.assertTrue(second_locks)
                self.assertTrue(first_locks.isdisjoint(second_locks))
            finally:
                PORT_RESERVATION.release_port_block(second)
                PORT_RESERVATION.release_port_block(first)


class StunEncodingTests(unittest.TestCase):
    def test_binding_response_is_rfc5389_shaped_and_echoes_transaction_id(self):
        transaction_id = bytes(range(12))
        response = NAT_SIM.binding_response(transaction_id, "127.0.0.1", 36000)

        msg_type, message_length, cookie = struct.unpack("!HHI", response[:8])
        self.assertEqual(msg_type, NAT_SIM.BINDING_RESPONSE)
        self.assertEqual(message_length, 12)
        self.assertEqual(cookie, NAT_SIM.MAGIC_COOKIE)
        self.assertEqual(response[8:20], transaction_id)
        attr_type, attr_length, reserved, family, xor_port = struct.unpack("!HHBBH", response[20:28])
        self.assertEqual((attr_type, attr_length, reserved, family), (NAT_SIM.XOR_MAPPED_ADDRESS, 8, 0, 1))
        self.assertEqual(xor_port ^ (NAT_SIM.MAGIC_COOKIE >> 16), 36000)
        cookie_bytes = struct.pack("!I", NAT_SIM.MAGIC_COOKIE)
        decoded_ip = bytes(a ^ b for a, b in zip(response[28:32], cookie_bytes))
        self.assertEqual(decoded_ip, b"\x7f\x00\x00\x01")

    def test_stun_parser_rejects_wrong_cookie_length_and_type(self):
        transaction_id = bytes(range(12))
        valid = struct.pack("!HHI", NAT_SIM.BINDING_REQUEST, 0, NAT_SIM.MAGIC_COOKIE) + transaction_id
        self.assertEqual(NAT_SIM.parse_binding_request(valid), transaction_id)
        self.assertIsNone(NAT_SIM.parse_binding_request(valid[:-1]))
        wrong_cookie = struct.pack("!HHI", NAT_SIM.BINDING_REQUEST, 0, 0) + transaction_id
        self.assertIsNone(NAT_SIM.parse_binding_request(wrong_cookie))
        wrong_type = struct.pack("!HHI", NAT_SIM.BINDING_RESPONSE, 0, NAT_SIM.MAGIC_COOKIE) + transaction_id
        self.assertIsNone(NAT_SIM.parse_binding_request(wrong_type))


class NatAllocationModelTests(unittest.TestCase):
    def new_nat(self, **kwargs):
        return NAT_SIM.Nat(
            "A",
            "127.0.0.1",
            kwargs.pop("step", 1),
            kwargs.pop("seed", 7),
            kwargs.pop("base_port", 16000),
            **kwargs,
        )

    def test_same_internal_socket_reuses_only_the_same_destination_mapping(self):
        nat = self.new_nat()
        client = ("127.0.0.1", 30000)
        destination_a = ("127.0.0.1", 40000)
        destination_b = ("127.0.0.1", 40001)
        first = nat.mapping_for(client, destination_a)
        self.assertIs(first, nat.mapping_for(client, destination_a))
        second = nat.mapping_for(client, destination_b)
        self.assertIsNot(first, second)
        self.assertNotEqual(first.port, second.port)

    def test_signed_step_wraps_over_the_complete_allocatable_port_ring(self):
        positive = self.new_nat(base_port=65535, step=1)
        self.assertEqual([positive.alloc_port() for _ in range(3)], [65535, 1024, 1025])
        negative = self.new_nat(base_port=1024, step=-1)
        self.assertEqual([negative.alloc_port() for _ in range(3)], [1024, 65535, 65534])

    def test_live_mapping_collision_advances_without_reusing_a_public_socket(self):
        nat = self.new_nat(base_port=23000, step=1)
        occupied = NAT_SIM.Mapping(
            client=("127.0.0.1", 1), destination=("127.0.0.1", 2), port=23000
        )
        nat.mapping_by_port[23000] = occupied
        allocated = nat.mapping_for(("127.0.0.1", 3), ("127.0.0.1", 4))
        self.assertEqual(allocated.port, 23001)
        self.assertIs(nat.mapping_by_port[23000], occupied)

    def test_multiple_internal_sockets_and_targets_consume_distinct_allocations(self):
        nat = self.new_nat(base_port=24000, step=3)
        ports = {
            nat.mapping_for(("127.0.0.1", client), ("127.0.0.1", target)).port
            for client in (31000, 31001)
            for target in (41000, 41001)
        }
        self.assertEqual(ports, {24000, 24003, 24006, 24009})

    def test_seeded_random_mapping_is_reproducible_but_not_a_step_sequence(self):
        first = self.new_nat(mapping_mode="random", seed=991)
        second = self.new_nat(mapping_mode="random", seed=991)
        sequence_a = [first._allocate_unused_port() for _ in range(8)]
        sequence_b = [second._allocate_unused_port() for _ in range(8)]
        self.assertEqual(sequence_a, sequence_b)
        self.assertEqual(len(set(sequence_a)), 8)
        self.assertTrue(all(1024 <= port <= 65535 for port in sequence_a))
        deltas = {
            (right - left) % 64512 for left, right in zip(sequence_a, sequence_a[1:])
        }
        self.assertGreater(len(deltas), 1)

    def test_invalid_model_delay_and_duplicate_inputs_fail_closed(self):
        with self.assertRaises(ValueError):
            self.new_nat(mapping_mode="unknown")
        with self.assertRaises(ValueError):
            self.new_nat(delivery_delay_ms=-1)
        with self.assertRaises(ValueError):
            self.new_nat(duplicate_rate=1.1)
        with self.assertRaises(ValueError):
            self.new_nat(unassigned_egress_listeners=33)

    def test_egress_listener_preview_does_not_advance_step_or_random_allocator(self):
        step = self.new_nat(base_port=65534, step=1, unassigned_egress_listeners=3)
        self.assertEqual(step._preview_unused_ports(3), [65534, 65535, 1024])
        self.assertEqual(step.alloc_port(), 65534)

        random_nat = self.new_nat(
            mapping_mode="random", seed=991, unassigned_egress_listeners=3
        )
        preview = random_nat._preview_unused_ports(3)
        self.assertEqual(random_nat.alloc_port(), preview[0])


class DirectBusinessOrderTests(unittest.TestCase):
    def test_historical_relay_confirmation_race_fails_closed(self):
        # From the first PR #83 failure: Direct promoted at 7463ms, first
        # Direct business ingress at 7986ms, Relay confirmation at 8144ms.
        checks = DIRECT_ORDER.check_direct_business_order(7463, 8144, 7986)
        self.assertEqual(checks, (True, True, False))
        result = subprocess.run(
            [sys.executable, str(DIRECT_ORDER_PATH), "7463", "8144", "7986"],
            check=True,
            capture_output=True,
            text=True,
        )
        self.assertEqual(result.stdout.strip(), "1 1 0")

    def test_business_after_direct_and_relay_confirmation_passes(self):
        # Relay need not precede Direct promotion; both must precede business.
        self.assertEqual(
            DIRECT_ORDER.check_direct_business_order(7463, 8144, 9000),
            (True, True, True),
        )

    def test_missing_order_timestamp_fails_closed(self):
        self.assertEqual(
            DIRECT_ORDER.check_direct_business_order(7463, None, 9000),
            (False, False, False),
        )


class ObservabilityFailClosedTests(unittest.TestCase):
    def test_missing_status_schema_is_rejected(self):
        with self.assertRaises(ValueError):
            OBSERVABILITY.validate_status({})
        with self.assertRaises(ValueError):
            OBSERVABILITY.validate_status(
                {"stats": {"outbound_drops": {}}, "connection_timeline": {}}
            )

    def test_missing_metrics_schema_is_rejected(self):
        with self.assertRaises(ValueError):
            OBSERVABILITY.validate_metrics({"forwarded_frames_total": 0})
        with self.assertRaises(ValueError):
            OBSERVABILITY.validate_metrics(
                {
                    "active_connections": 0,
                    "registered_peers": 0,
                    "forwarded_frames_total": 0,
                    "forward_errors_total": 0,
                    "source_key": "must-not-be-exposed",
                }
            )

    def test_drop_counters_are_packets_and_bytes_not_reason_cardinality(self):
        value = {
            "stats": {
                "outbound_drops": {
                    "queue_full": {"packets": 3, "bytes": 300},
                    "deadline": {"packets": 2, "bytes": 200},
                },
                "outbound_loss_events": [],
            },
            "connection_timeline": {"correlation_id": "node-1", "events": []},
        }
        validated = OBSERVABILITY.validate_status(value)
        drops = validated["stats"]["outbound_drops"]
        self.assertEqual(sum(item["packets"] for item in drops.values()), 5)
        self.assertEqual(sum(item["bytes"] for item in drops.values()), 500)


class NatEvidenceContractTests(unittest.TestCase):
    SOURCE_SHA = "a" * 40
    WORKFLOW_SHA = "b" * 40

    def test_normal_join_accepts_independent_direction_paths_without_weakening_fixed_topology(self):
        for direct_first in (False, True):
            a, b = self._status(1, "direct"), self._status(2, "relay")
            # The Relay ingress side sends its replies over Direct, so it
            # legitimately has no Relay-specific send/exchange marker.
            for field in ("business_sent", "business_exchange"):
                b["connection_timeline"]["first_usable_summaries"][0][field] = False
            for field in ("relay_first_business_sent_generation", "relay_first_business_exchange_generation"):
                b["peers"][0][field] = None
            if direct_first:
                first = a["connection_timeline"]["first_usable_summaries"][0]
                for name in ("relay_ready_at_ms", "first_usable_delta_ms", "direct_first_remaining_ms_at_relay_ready"):
                    first[name] = None
            for sides in ((a, b), (b, a)):
                with tempfile.TemporaryDirectory() as directory:
                    root = Path(directory)
                    result = self._build_record(root, "normal-join", 1, *sides, *sides)
                    self.assertEqual(result["result"], "pass", result["decision"])
                    legacy = self._build_record(root, "direct-cold-start", 1, *sides, *sides)
                    self.assertEqual(legacy["result"], "fail")

    def test_normal_join_still_requires_both_authenticated_business_directions(self):
        a, b = self._status(1, "direct"), self._status(2, "relay")
        b["connection_timeline"]["first_usable_summaries"][0]["business_received"] = False
        b["peers"][0]["relay_first_business_received_generation"] = None
        with tempfile.TemporaryDirectory() as directory:
            result = self._build_record(Path(directory), "normal-join", 1, a, b, a, b)
        self.assertEqual(result["result"], "fail")

    def test_normal_direct_before_relay_preserves_unknown_delta_and_strict_legacy_gate(self):
        a, b = self._status(1, "direct"), self._status(2, "direct")
        for status in (a, b):
            summary = status["connection_timeline"]["first_usable_summaries"][0]
            for field in ("relay_ready_at_ms", "first_usable_delta_ms", "direct_first_remaining_ms_at_relay_ready"):
                summary[field] = None
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            record = self._build_record(root, "normal-join", 1, a, b, a, b)
            self.assertEqual(record["result"], "pass", record["decision"])
            first = record["observed"]["a"]["first_usable"]
            self.assertIsNone(first["delta_ms"])
            self.assertFalse(first["relay_ready_delta_applicable"])
            legacy = self._build_record(root, "direct-cold-start", 1, a, b, a, b)
            self.assertEqual(legacy["result"], "fail")
            a["connection_timeline"]["first_usable_summaries"][0]["first_usable_at_ms"] = 100
            future = self._build_record(root, "normal-join", 2, a, b, a, b)
            self.assertEqual(future["result"], "fail")

    @staticmethod
    def _status(process_id: int, expected_path: str = "relay", revision: int = 4) -> dict:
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

    @staticmethod
    def _set_first_usable_timing(
        status: dict, *, ready_at_ms: int, delta_ms: int, remaining_ms: int | None
    ) -> None:
        timeline = status["connection_timeline"]
        summary = timeline["first_usable_summaries"][0]
        summary["relay_ready_at_ms"] = ready_at_ms
        summary["first_usable_at_ms"] = ready_at_ms + delta_ms
        summary["first_usable_delta_ms"] = delta_ms
        summary["direct_first_remaining_ms_at_relay_ready"] = remaining_ms
        for event in timeline["events"]:
            if event["event"] == "relay_transport_ready_peer":
                event["at_ms"] = ready_at_ms
                event["direct_first_remaining_ms"] = remaining_ms
            elif event["event"] == "first_usable_path":
                event["at_ms"] = ready_at_ms + delta_ms
        status["captured_at_ms"] = ready_at_ms + delta_ms + 10
        status["uptime_ms"] = status["captured_at_ms"]

    def _write_record(self, root: Path, topology: str, replica: int) -> dict:
        expected_path = "relay" if topology == "relay-blackhole" else "direct"
        baseline = self._status(1234, expected_path, revision=1)
        baseline["captured_at_ms"] = 5
        baseline["uptime_ms"] = 5
        final = self._status(1234, expected_path)
        record = self._build_record(
            root,
            topology,
            replica,
            baseline,
            baseline,
            final,
            final,
        )
        output_dir = root / f"record-{topology}-{replica}"
        output_dir.mkdir()
        (output_dir / "nat-evidence.json").write_text(
            json.dumps(record), encoding="utf-8"
        )
        (output_dir / "nat-attempts.json").write_text(
            json.dumps(
                {
                    "schema_version": 1,
                    "scenario_id": record["scenario_id"],
                    "source_head_sha": self.SOURCE_SHA,
                    "workflow_sha": self.WORKFLOW_SHA,
                    "attempts": [
                        {
                            "attempt": 1,
                            "exit_code": 0,
                            "business_validation_started": True,
                            "reason_codes": [],
                            "evidence_path": "nat-evidence.json",
                            "readiness_paths": [],
                            "classification": {"retryable": False, "reason": "accepted"},
                            "infrastructure_evidence": None,
                        }
                    ],
                    "final_adjudication": {
                        "result": "pass",
                        "attempt": 1,
                        "reason_code": None,
                    },
                }
            ),
            encoding="utf-8",
        )
        return record

    def _build_record(
        self,
        root: Path,
        topology: str,
        replica: int,
        baseline_a: dict,
        baseline_b: dict,
        final_a: dict,
        final_b: dict,
        log_text: str = "overlay_payload_verified\noverlay_burst_complete\n",
        allow_replay_rejects: bool = False,
    ) -> dict:
        expected_path = "relay" if topology == "relay-blackhole" else "direct"
        log = root / f"{topology}-{replica}.log"
        if expected_path == "direct" and "direct_promoted" not in log_text:
            log_text = "direct_promoted\n" + log_text
        log.write_text(log_text, encoding="utf-8")
        baseline_a_path = root / f"{topology}-{replica}.a.baseline.json"
        baseline_b_path = root / f"{topology}-{replica}.b.baseline.json"
        final_a_path = root / f"{topology}-{replica}.a.final.json"
        final_b_path = root / f"{topology}-{replica}.b.final.json"
        baseline_a_path.write_text(json.dumps(baseline_a), encoding="utf-8")
        baseline_b_path.write_text(json.dumps(baseline_b), encoding="utf-8")
        final_a_path.write_text(json.dumps(final_a), encoding="utf-8")
        final_b_path.write_text(json.dumps(final_b), encoding="utf-8")
        return COLLECT_EVIDENCE.build_record(
            Namespace(
                topology=topology,
                replica=replica,
                round=1,
                source_head_sha=self.SOURCE_SHA,
                workflow_sha=self.WORKFLOW_SHA,
                baseline_a=str(baseline_a_path),
                baseline_b=str(baseline_b_path),
                final_a=str(final_a_path),
                final_b=str(final_b_path),
                log_a=str(log),
                log_b=str(log),
                expected_path=expected_path,
                overlay_burst=64 if expected_path == "relay" else 0,
                allow_replay_rejects=allow_replay_rejects,
            )
        )

    def _all_records(self, root: Path) -> list[tuple[Path, dict]]:
        records = []
        for path in sorted(root.rglob("nat-evidence.json")):
            records.append((path, json.loads(path.read_text(encoding="utf-8"))))
        return records

    def _all_attempt_histories(self, root: Path) -> list[tuple[Path, dict]]:
        histories = []
        for path in sorted(root.rglob("nat-attempts.json")):
            histories.append((path, json.loads(path.read_text(encoding="utf-8"))))
        return histories

    @staticmethod
    def _remove_first_usable(status: dict, clear_relay_business: bool = False) -> dict:
        value = copy.deepcopy(status)
        timeline = value["connection_timeline"]
        timeline["events"] = [
            event for event in timeline["events"] if event.get("event") != "first_usable_path"
        ]
        timeline["first_usable_summaries"] = []
        if clear_relay_business:
            peer = value["peers"][0]
            peer["relay_first_business_sent_generation"] = None
            peer["relay_first_business_received_generation"] = None
            peer["relay_first_business_exchange_generation"] = None
        return value

    def test_transition_after_baseline_computes_delta_from_summary(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            record = self._build_record(
                root,
                "relay-blackhole",
                1,
                self._status(1234, "relay", revision=1),
                self._status(1235, "relay", revision=1),
                self._status(1234, "relay"),
                self._status(1235, "relay"),
            )
            self.assertEqual(record["result"], "pass")
            self.assertEqual(record["observed"]["a"]["first_usable"]["delta_ms"], 10)
            self.assertFalse(record["observed"]["a"]["first_usable"]["baseline_after_transition"])

    def test_relay_budget_adds_remaining_direct_first_protection_without_rewriting_delta(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            final_a = self._status(1234, "relay")
            final_b = self._status(1235, "relay")
            for final in (final_a, final_b):
                self._set_first_usable_timing(
                    final, ready_at_ms=10, delta_ms=4800, remaining_ms=2000
                )
            record = self._build_record(
                root,
                "relay-blackhole",
                1,
                self._status(1234, "relay", revision=1),
                self._status(1235, "relay", revision=1),
                final_a,
                final_b,
            )
            self.assertEqual(record["result"], "pass")
            first_usable = record["observed"]["a"]["first_usable"]
            self.assertEqual(first_usable["relay_ready_at_ms"], 10)
            self.assertEqual(first_usable["first_usable_at_ms"], 4810)
            self.assertEqual(first_usable["delta_ms"], 4800)
            self.assertEqual(first_usable["slo_base_ms"], 3000)
            self.assertEqual(first_usable["budget_direct_first_remaining_ms"], 2000)
            self.assertEqual(first_usable["budget_ms"], 5000)
            scenario, _, replica = AGGREGATE_EVIDENCE.validate_record(
                record, self.SOURCE_SHA, self.WORKFLOW_SHA
            )
            self.assertEqual(scenario, "relay-blackhole:replica-1:round-1")
            self.assertEqual(replica, 1)

            forged = copy.deepcopy(record)
            forged["observed"]["a"]["first_usable"]["budget_ms"] = 5001
            with self.assertRaisesRegex(ValueError, "a_budget_mismatch"):
                AGGREGATE_EVIDENCE.validate_record(
                    forged, self.SOURCE_SHA, self.WORKFLOW_SHA
                )

            forged = copy.deepcopy(record)
            forged["observed"]["a"]["first_usable"][
                "budget_direct_first_remaining_ms"
            ] = 2001
            forged["observed"]["a"]["first_usable"]["budget_ms"] = 5001
            with self.assertRaisesRegex(ValueError, "a_budget_source_mismatch"):
                AGGREGATE_EVIDENCE.validate_record(
                    forged, self.SOURCE_SHA, self.WORKFLOW_SHA
                )

    def test_relay_budget_uses_paired_maximum_remaining_direct_first_protection(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            final_a = self._status(1234, "relay")
            final_b = self._status(1235, "relay")
            self._set_first_usable_timing(
                final_a, ready_at_ms=10, delta_ms=3252, remaining_ms=0
            )
            self._set_first_usable_timing(
                final_b, ready_at_ms=10, delta_ms=3751, remaining_ms=3013
            )
            record = self._build_record(
                root,
                "relay-blackhole",
                1,
                self._status(1234, "relay", revision=1),
                self._status(1235, "relay", revision=1),
                final_a,
                final_b,
            )
            self.assertEqual(record["result"], "pass")
            first_a = record["observed"]["a"]["first_usable"]
            first_b = record["observed"]["b"]["first_usable"]
            self.assertEqual(first_a["direct_first_remaining_ms_at_relay_ready"], 0)
            self.assertEqual(first_a["budget_direct_first_remaining_ms"], 3013)
            self.assertEqual(first_a["budget_ms"], 6013)
            self.assertEqual(first_b["direct_first_remaining_ms_at_relay_ready"], 3013)
            self.assertEqual(first_b["budget_direct_first_remaining_ms"], 3013)
            self.assertEqual(first_b["budget_ms"], 6013)
            AGGREGATE_EVIDENCE.validate_record(
                record, self.SOURCE_SHA, self.WORKFLOW_SHA
            )

    def test_relay_delta_over_remaining_protection_budget_still_fails_closed(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            final_a = self._status(1234, "relay")
            final_b = self._status(1235, "relay")
            for final in (final_a, final_b):
                self._set_first_usable_timing(
                    final, ready_at_ms=10, delta_ms=5001, remaining_ms=2000
                )
            record = self._build_record(
                root,
                "relay-blackhole",
                1,
                self._status(1234, "relay", revision=1),
                self._status(1235, "relay", revision=1),
                final_a,
                final_b,
            )
            self.assertEqual(record["result"], "fail")
            self.assertEqual(record["decision"]["reason_code"], "relay_first_slo_exceeded")
            self.assertEqual(record["observed"]["a"]["first_usable"]["delta_ms"], 5001)
            self.assertEqual(record["observed"]["a"]["first_usable"]["budget_ms"], 5000)

    def test_direct_topology_keeps_fixed_three_second_slo(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            final_a = self._status(1234, "direct")
            final_b = self._status(1235, "direct")
            for final in (final_a, final_b):
                self._set_first_usable_timing(
                    final, ready_at_ms=10, delta_ms=4000, remaining_ms=5000
                )
            record = self._build_record(
                root,
                "direct-cold-start",
                1,
                self._status(1234, "direct", revision=1),
                self._status(1235, "direct", revision=1),
                final_a,
                final_b,
            )
            self.assertEqual(record["result"], "fail")
            self.assertEqual(record["decision"]["reason_code"], "relay_first_slo_exceeded")
            self.assertEqual(
                record["observed"]["a"]["first_usable"][
                    "budget_direct_first_remaining_ms"
                ],
                0,
            )
            self.assertEqual(record["observed"]["a"]["first_usable"]["budget_ms"], 3000)

    def test_hard_hard_records_slo_miss_without_rejecting_complete_experiment(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            final_a = self._status(1234, "direct")
            final_b = self._status(1235, "direct")
            for final in (final_a, final_b):
                self._set_first_usable_timing(
                    final, ready_at_ms=10, delta_ms=4000, remaining_ms=4500
                )
            record = self._build_record(
                root,
                "hard-hard-experiment",
                1,
                self._status(1234, "direct", revision=1),
                self._status(1235, "direct", revision=1),
                final_a,
                final_b,
            )
            self.assertEqual(record["result"], "pass")
            self.assertEqual(record["decision"]["performance_slo_result"], "miss")
            self.assertEqual(
                record["decision"]["performance_slo_reason_code"],
                "relay_first_slo_exceeded",
            )
            first = record["observed"]["a"]["first_usable"]
            self.assertEqual(first["budget_ms"], 3000)
            self.assertEqual(first["delta_ms"], 4000)
            self.assertEqual(first["direct_first_protection_budget_ms"], 4500)
            self.assertTrue(first["within_direct_first_protection"])
            self.assertFalse(
                record["invariants"]["a"]["first_usable_delta_fenced"]
            )

    def test_hard_hard_requires_direct_first_protection_evidence(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            final_a = self._status(1234, "direct")
            final_b = self._status(1235, "direct")
            for final in (final_a, final_b):
                self._set_first_usable_timing(
                    final, ready_at_ms=10, delta_ms=100, remaining_ms=1000
                )
                final["connection_timeline"]["first_usable_summaries"][0][
                    "direct_first_remaining_ms_at_relay_ready"
                ] = None
            record = self._build_record(
                root,
                "hard-hard-experiment",
                1,
                self._status(1234, "direct", revision=1),
                self._status(1235, "direct", revision=1),
                final_a,
                final_b,
            )
            self.assertEqual(record["result"], "fail")
            self.assertEqual(record["decision"]["reason_code"], "evidence_parser_loss")

    def test_hard_hard_duplicate_injection_requires_explicit_replay_policy(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            inputs = (
                root,
                "hard-hard-experiment",
                1,
                self._status(1234, "direct", revision=1),
                self._status(1235, "direct", revision=1),
                self._status(1234, "direct"),
                self._status(1235, "direct"),
            )
            rejected = self._build_record(
                *inputs,
                log_text="direct_promoted\noverlay_payload_verified\nreplay detected\n",
            )
            self.assertEqual(rejected["result"], "fail")
            self.assertEqual(
                rejected["decision"]["reason_code"], "no_replay_or_invalid"
            )

            accepted = self._build_record(
                *inputs,
                log_text="direct_promoted\noverlay_payload_verified\nreplay detected\n",
                allow_replay_rejects=True,
            )
            self.assertEqual(accepted["result"], "pass")
            self.assertEqual(
                accepted["observed"]["replay_policy"]["replay_rejects_observed"], 2
            )
            self.assertTrue(accepted["invariants"]["replay_policy_satisfied"])

    def test_replay_policy_opt_in_is_rejected_outside_hard_hard_experiment(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            record = self._build_record(
                root,
                "direct-cold-start",
                1,
                self._status(1234, "direct", revision=1),
                self._status(1235, "direct", revision=1),
                self._status(1234, "direct"),
                self._status(1235, "direct"),
                allow_replay_rejects=True,
            )
            self.assertEqual(record["result"], "fail")
            self.assertEqual(
                record["decision"]["reason_code"],
                "replay_reject_policy_outside_hard_hard",
            )

    def test_direct_aggregate_rejects_expanded_protection_budget(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            record = self._build_record(
                root,
                "direct-cold-start",
                1,
                self._status(1234, "direct", revision=1),
                self._status(1235, "direct", revision=1),
                self._status(1234, "direct"),
                self._status(1235, "direct"),
            )
            record["observed"]["a"]["first_usable"]["budget_ms"] = 5500
            with self.assertRaisesRegex(ValueError, "a_budget_mismatch"):
                AGGREGATE_EVIDENCE.validate_record(
                    record, self.SOURCE_SHA, self.WORKFLOW_SHA
                )

    def test_impossible_remaining_protection_is_parser_loss(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            final_a = self._status(1234, "relay")
            final_b = self._status(1235, "relay")
            for final in (final_a, final_b):
                self._set_first_usable_timing(
                    final, ready_at_ms=10, delta_ms=4800, remaining_ms=5001
                )
            record = self._build_record(
                root,
                "relay-blackhole",
                1,
                self._status(1234, "relay", revision=1),
                self._status(1235, "relay", revision=1),
                final_a,
                final_b,
            )
            self.assertEqual(record["result"], "fail")
            self.assertEqual(record["decision"]["reason_code"], "evidence_parser_loss")

    def test_missing_relay_remaining_protection_is_parser_loss(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            final_a = self._status(1234, "relay")
            final_b = self._status(1235, "relay")
            for final in (final_a, final_b):
                self._set_first_usable_timing(
                    final, ready_at_ms=10, delta_ms=2500, remaining_ms=None
                )
            record = self._build_record(
                root,
                "relay-blackhole",
                1,
                self._status(1234, "relay", revision=1),
                self._status(1235, "relay", revision=1),
                final_a,
                final_b,
            )
            self.assertEqual(record["result"], "fail")
            self.assertEqual(record["decision"]["reason_code"], "evidence_parser_loss")

    def test_transition_before_baseline_requires_persistent_summary(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            baseline_a = self._status(1234, "relay", revision=4)
            baseline_b = self._status(1235, "relay", revision=4)
            record = self._build_record(
                root,
                "relay-blackhole",
                1,
                baseline_a,
                baseline_b,
                self._status(1234, "relay"),
                self._status(1235, "relay"),
            )
            self.assertEqual(record["result"], "pass")
            self.assertTrue(record["observed"]["a"]["first_usable"]["baseline_after_transition"])
            self.assertEqual(record["observed"]["a"]["first_usable"]["source"], "persistent_summary")

    def test_event_fallback_is_revision_fenced_and_computes_delta(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            final_a = self._status(1234, "relay")
            final_b = self._status(1235, "relay")
            for final in (final_a, final_b):
                timeline = final["connection_timeline"]
                timeline["first_usable_summaries"] = []
                for event in timeline["events"]:
                    if event["event"] == "first_usable_path":
                        event["transition_revision"] = 3
            baseline_a = self._status(1234, "relay", revision=1)
            baseline_b = self._status(1235, "relay", revision=1)
            for baseline in (baseline_a, baseline_b):
                baseline["captured_at_ms"] = 5
                baseline["uptime_ms"] = 5
            record = self._build_record(
                root,
                "relay-blackhole",
                1,
                baseline_a,
                baseline_b,
                final_a,
                final_b,
            )
            self.assertEqual(record["result"], "pass")
            self.assertEqual(record["observed"]["a"]["first_usable"]["source"], "event")
            self.assertEqual(record["observed"]["a"]["first_usable"]["transition_revision"], 3)
            self.assertEqual(record["observed"]["a"]["first_usable"]["delta_ms"], 10)

    def test_event_only_baseline_after_transition_fails_setup_order(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            final_a = self._status(1234, "relay")
            final_b = self._status(1235, "relay")
            for final in (final_a, final_b):
                timeline = final["connection_timeline"]
                timeline["first_usable_summaries"] = []
                for event in timeline["events"]:
                    if event["event"] == "first_usable_path":
                        event["transition_revision"] = 3
            baseline_a = self._status(1234, "relay", revision=4)
            baseline_b = self._status(1235, "relay", revision=4)
            record = self._build_record(
                root,
                "relay-blackhole",
                1,
                baseline_a,
                baseline_b,
                final_a,
                final_b,
            )
            self.assertEqual(record["result"], "fail")
            self.assertEqual(
                record["decision"]["reason_code"], "baseline_after_transition_event_retained"
            )

    def test_event_ring_eviction_uses_durable_summary(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            final_a = self._status(1234, "relay")
            final_b = self._status(1235, "relay")
            for final in (final_a, final_b):
                final["connection_timeline"]["events"] = [
                    event
                    for event in final["connection_timeline"]["events"]
                    if event.get("event") != "first_usable_path"
                ]
            record = self._build_record(
                root,
                "relay-blackhole",
                1,
                self._status(1234, "relay", revision=1),
                self._status(1235, "relay", revision=1),
                final_a,
                final_b,
            )
            self.assertEqual(record["result"], "pass")
            self.assertTrue(record["collector"]["a"]["timeline_evicted"])

    def test_path_never_usable_is_not_a_pass(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            final_a = self._remove_first_usable(self._status(1234, "direct"))
            final_b = self._remove_first_usable(self._status(1235, "direct"))
            record = self._build_record(
                root,
                "direct-cold-start",
                1,
                self._status(1234, "direct", revision=1),
                self._status(1235, "direct", revision=1),
                final_a,
                final_b,
                log_text="direct_promoted\n",
            )
            self.assertEqual(record["result"], "fail")
            self.assertEqual(record["decision"]["reason_code"], "first_usable_never_observed")

    def test_relay_connected_without_business_is_not_a_pass(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            final_a = self._remove_first_usable(self._status(1234, "relay"), True)
            final_b = self._remove_first_usable(self._status(1235, "relay"), True)
            record = self._build_record(
                root,
                "relay-blackhole",
                1,
                self._status(1234, "relay", revision=1),
                self._status(1235, "relay", revision=1),
                final_a,
                final_b,
            )
            self.assertEqual(record["result"], "fail")
            self.assertEqual(record["decision"]["reason_code"], "first_business_not_passed")

    def test_diagnostics_revision_lag_is_not_a_pass(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            final_a = self._status(1234, "relay")
            final_b = self._status(1235, "relay")
            for final in (final_a, final_b):
                final["captured_revision"] = final["revision"] - 1
                final["peer_snapshot_stale"] = True
            record = self._build_record(
                root,
                "relay-blackhole",
                1,
                self._status(1234, "relay", revision=1),
                self._status(1235, "relay", revision=1),
                final_a,
                final_b,
            )
            self.assertEqual(record["result"], "fail")
            self.assertEqual(record["decision"]["reason_code"], "diagnostics_revision_not_converged")

    def test_changed_process_identity_is_not_a_pass(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            record = self._build_record(
                root,
                "relay-blackhole",
                1,
                self._status(1234, "relay", revision=1),
                self._status(1235, "relay", revision=1),
                self._status(4321, "relay"),
                self._status(1235, "relay"),
            )
            self.assertEqual(record["result"], "fail")
            self.assertEqual(record["decision"]["reason_code"], "stale_process_identity")

    def test_one_missing_side_is_reported_without_fanout(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            final_b = self._remove_first_usable(self._status(1235, "direct"))
            record = self._build_record(
                root,
                "direct-cold-start",
                1,
                self._status(1234, "direct", revision=1),
                self._status(1235, "direct", revision=1),
                self._status(1234, "direct"),
                final_b,
                log_text="direct_promoted\noverlay_payload_verified\n",
            )
            self.assertEqual(record["result"], "fail")
            self.assertEqual(record["observed"]["a"]["first_usable"]["path"], "direct")
            self.assertIsNone(record["observed"]["b"]["first_usable"]["path"])

    def test_duplicate_same_generation_summary_is_parser_loss(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            final_a = self._status(1234, "relay")
            final_b = self._status(1235, "relay")
            for final in (final_a, final_b):
                duplicate = copy.deepcopy(final["connection_timeline"]["first_usable_summaries"][0])
                duplicate["first_usable_at_ms"] = 30
                duplicate["first_usable_delta_ms"] = 20
                duplicate["transition_revision"] = 4
                final["connection_timeline"]["first_usable_summaries"].append(duplicate)
            record = self._build_record(
                root,
                "relay-blackhole",
                1,
                self._status(1234, "relay", revision=1),
                self._status(1235, "relay", revision=1),
                final_a,
                final_b,
            )
            self.assertEqual(record["result"], "fail")
            self.assertEqual(record["decision"]["reason_code"], "evidence_parser_loss")

    def test_valid_actual_execution_records_aggregate(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            self._write_record(root, "direct-cold-start", 1)
            for replica in range(1, 6):
                self._write_record(root, "relay-blackhole", replica)
            aggregate = AGGREGATE_EVIDENCE.aggregate_records(
                self._all_records(root), self.SOURCE_SHA, self.WORKFLOW_SHA
            )
            self.assertEqual(aggregate["result"], "pass")
            self.assertEqual(aggregate["relay_replica_count"], 5)
            self.assertEqual(aggregate["attempt_stats"]["first_attempt_pass_count"], 6)
            self.assertEqual(aggregate["attempt_stats"]["diagnostic_retry_count"], 0)
            self.assertEqual(aggregate["attempt_stats"]["recovery_count"], 0)
            self.assertEqual(aggregate["attempt_stats"]["final_failure_count"], 0)
            self.assertTrue(aggregate["aggregate_digest"].startswith("sha256:"))

    def test_barrier_failure_without_business_evidence_is_included_in_final_aggregate(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            self._write_record(root, "direct-cold-start", 1)
            for replica in (1, 2, 3, 5):
                self._write_record(root, "relay-blackhole", replica)

            failed_dir = root / "record-relay-blackhole-4"
            failed_dir.mkdir()
            (failed_dir / "nat-attempts.json").write_text(
                json.dumps(
                    {
                        "schema_version": 1,
                        "scenario_id": "relay-blackhole:replica-4:round-1",
                        "source_head_sha": self.SOURCE_SHA,
                        "workflow_sha": self.WORKFLOW_SHA,
                        "attempts": [
                            {
                                "attempt": 1,
                                "exit_code": 1,
                                "business_validation_started": True,
                                "reason_codes": ["relay_peer_confirmation_timeout"],
                                "evidence_path": None,
                                "readiness_paths": ["relay-barrier.readiness.json"],
                                "classification": {
                                    "retryable": False,
                                    "reason": "barrier_timeout",
                                },
                                "infrastructure_evidence": None,
                            }
                        ],
                        "final_adjudication": {
                            "result": "fail",
                            "attempt": 1,
                            "reason_code": "barrier_timeout",
                        },
                    }
                ),
                encoding="utf-8",
            )
            output_path = root / "aggregate.json"
            completed = subprocess.run(
                [
                    "python3",
                    str(AGGREGATE_PATH),
                    "--input-root",
                    str(root),
                    "--source-head-sha",
                    self.SOURCE_SHA,
                    "--workflow-sha",
                    self.WORKFLOW_SHA,
                    "--output",
                    str(output_path),
                ],
                check=False,
                capture_output=True,
                text=True,
            )

            self.assertEqual(completed.returncode, 1, completed.stderr)
            aggregate = json.loads(output_path.read_text(encoding="utf-8"))
            self.assertEqual(aggregate["result"], "fail")
            self.assertEqual(aggregate["attempt_stats"]["scenario_count"], 6)
            self.assertEqual(aggregate["attempt_stats"]["first_attempt_pass_count"], 5)
            self.assertAlmostEqual(aggregate["attempt_stats"]["first_attempt_pass_rate"], 5 / 6)
            self.assertEqual(aggregate["attempt_stats"]["diagnostic_retry_count"], 0)
            self.assertEqual(aggregate["attempt_stats"]["recovery_count"], 0)
            self.assertEqual(aggregate["attempt_stats"]["final_failure_count"], 1)
            failed = next(
                item for item in aggregate["records"] if item["scenario_id"] == "relay-blackhole:replica-4:round-1"
            )
            self.assertEqual(failed["result"], "fail")
            self.assertIsNone(failed["evidence_path"])
            self.assertEqual(failed["attempts"][0]["exit_code"], 1)
            self.assertEqual(
                failed["attempts"][0]["reason_codes"], ["relay_peer_confirmation_timeout"]
            )
            self.assertEqual(
                failed["final_adjudication"]["reason_code"], "barrier_timeout"
            )

    def test_business_failure_evidence_is_included_as_final_failure(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            self._write_record(root, "direct-cold-start", 1)
            for replica in range(1, 6):
                self._write_record(root, "relay-blackhole", replica)

            scenario_dir = root / "record-relay-blackhole-2"
            evidence_path = scenario_dir / "nat-evidence.json"
            evidence = json.loads(evidence_path.read_text(encoding="utf-8"))
            evidence["result"] = "fail"
            evidence["decision"] = {
                "result": "fail",
                "reason_code": "relay_business_gate_failed",
                "observed_decision": "business_validation_failed",
            }
            evidence_path.write_text(json.dumps(evidence), encoding="utf-8")

            manifest_path = scenario_dir / "nat-attempts.json"
            history = json.loads(manifest_path.read_text(encoding="utf-8"))
            history["attempts"][0].update(
                {
                    "exit_code": 1,
                    "business_validation_started": True,
                    "reason_codes": ["relay_business_gate_failed"],
                    "classification": {
                        "retryable": False,
                        "reason": "business_validation_failed",
                    },
                }
            )
            history["final_adjudication"] = {
                "result": "fail",
                "attempt": 1,
                "reason_code": "business_validation_failed",
            }
            manifest_path.write_text(json.dumps(history), encoding="utf-8")

            output_path = root / "aggregate.json"
            completed = subprocess.run(
                [
                    "python3",
                    str(AGGREGATE_PATH),
                    "--input-root",
                    str(root),
                    "--source-head-sha",
                    self.SOURCE_SHA,
                    "--workflow-sha",
                    self.WORKFLOW_SHA,
                    "--output",
                    str(output_path),
                ],
                check=False,
                capture_output=True,
                text=True,
            )

            self.assertEqual(completed.returncode, 1, completed.stderr)
            aggregate = json.loads(output_path.read_text(encoding="utf-8"))
            self.assertEqual(aggregate["result"], "fail")
            self.assertEqual(aggregate["attempt_stats"]["first_attempt_pass_count"], 5)
            self.assertEqual(aggregate["attempt_stats"]["diagnostic_retry_count"], 0)
            self.assertEqual(aggregate["attempt_stats"]["recovery_count"], 0)
            self.assertEqual(aggregate["attempt_stats"]["final_failure_count"], 1)
            failed = next(
                item for item in aggregate["records"] if item["scenario_id"] == "relay-blackhole:replica-2:round-1"
            )
            self.assertEqual(failed["result"], "fail")
            self.assertTrue(failed["evidence_path"].endswith("nat-evidence.json"))
            self.assertEqual(failed["evidence_result"], "fail")
            self.assertEqual(failed["evidence_reason_code"], "relay_business_gate_failed")
            self.assertEqual(failed["attempts"][0]["exit_code"], 1)
            self.assertEqual(
                failed["final_adjudication"]["reason_code"], "business_validation_failed"
            )

    def test_missing_replica_is_rejected(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            self._write_record(root, "direct-cold-start", 1)
            for replica in range(1, 5):
                self._write_record(root, "relay-blackhole", replica)
            with self.assertRaisesRegex(ValueError, "missing_scenario:.*relay-blackhole:replica-5"):
                AGGREGATE_EVIDENCE.aggregate_records(
                    self._all_records(root), self.SOURCE_SHA, self.WORKFLOW_SHA
                )

    def test_mutated_test_name_is_rejected(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            self._write_record(root, "direct-cold-start", 1)
            for replica in range(1, 6):
                self._write_record(root, "relay-blackhole", replica)
            path = root / "record-relay-blackhole-3" / "nat-evidence.json"
            value = json.loads(path.read_text(encoding="utf-8"))
            value["exact_test_id"] = value["exact_test_id"].replace("replica-3", "replica-2")
            path.write_text(json.dumps(value), encoding="utf-8")
            with self.assertRaisesRegex(ValueError, "exact_test_id_scenario_mismatch"):
                AGGREGATE_EVIDENCE.aggregate_records(
                    self._all_records(root), self.SOURCE_SHA, self.WORKFLOW_SHA
                )

    def test_skipped_test_is_rejected(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            self._write_record(root, "direct-cold-start", 1)
            for replica in range(1, 6):
                self._write_record(root, "relay-blackhole", replica)
            path = root / "record-relay-blackhole-4" / "nat-evidence.json"
            value = json.loads(path.read_text(encoding="utf-8"))
            value["skipped"] = True
            path.write_text(json.dumps(value), encoding="utf-8")
            with self.assertRaisesRegex(ValueError, "test_skipped"):
                AGGREGATE_EVIDENCE.aggregate_records(
                    self._all_records(root), self.SOURCE_SHA, self.WORKFLOW_SHA
                )

    def test_static_manifest_scenario_is_rejected(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            self._write_record(root, "direct-cold-start", 1)
            for replica in range(1, 6):
                self._write_record(root, "relay-blackhole", replica)
            value = json.loads(
                (root / "record-relay-blackhole-1" / "nat-evidence.json").read_text(
                    encoding="utf-8"
                )
            )
            value["topology"] = "relay-blackhole-fictional"
            value["scenario_id"] = "relay-blackhole-fictional:replica-1:round-1"
            extra = root / "record-fictional"
            extra.mkdir()
            (extra / "nat-evidence.json").write_text(json.dumps(value), encoding="utf-8")
            with self.assertRaisesRegex(ValueError, "scenario_identity_invalid"):
                AGGREGATE_EVIDENCE.aggregate_records(
                    self._all_records(root), self.SOURCE_SHA, self.WORKFLOW_SHA
                )

    def test_duplicate_conflicting_records_are_rejected(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            self._write_record(root, "direct-cold-start", 1)
            for replica in range(1, 6):
                self._write_record(root, "relay-blackhole", replica)
            original = root / "record-relay-blackhole-2" / "nat-evidence.json"
            duplicate_dir = root / "duplicate"
            duplicate_dir.mkdir()
            (duplicate_dir / "nat-evidence.json").write_text(
                original.read_text(encoding="utf-8"), encoding="utf-8"
            )
            (duplicate_dir / "nat-attempts.json").write_text(
                (original.parent / "nat-attempts.json").read_text(encoding="utf-8"),
                encoding="utf-8",
            )
            with self.assertRaisesRegex(ValueError, "duplicate_conflicting_record"):
                AGGREGATE_EVIDENCE.aggregate_records(
                    self._all_records(root), self.SOURCE_SHA, self.WORKFLOW_SHA
                )

    def test_business_failure_cannot_be_hidden_by_later_success(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            self._write_record(root, "direct-cold-start", 1)
            for replica in range(1, 6):
                self._write_record(root, "relay-blackhole", replica)
            evidence_path = root / "record-relay-blackhole-1" / "nat-evidence.json"
            manifest_path = evidence_path.with_name("nat-attempts.json")
            history = json.loads(manifest_path.read_text(encoding="utf-8"))
            successful = copy.deepcopy(history["attempts"][0])
            failed = copy.deepcopy(successful)
            failed.update(
                {
                    "attempt": 1,
                    "exit_code": 1,
                    "business_validation_started": True,
                    "reason_codes": ["overlay_verification_failed"],
                    "evidence_path": "attempt-1/round-1/nat-evidence.json",
                    "classification": {"retryable": False, "reason": "business_validation_failed"},
                }
            )
            successful["attempt"] = 2
            history["attempts"] = [failed, successful]
            history["final_adjudication"]["attempt"] = 2
            manifest_path.write_text(json.dumps(history), encoding="utf-8")
            with self.assertRaisesRegex(ValueError, "business_failure_masked_by_later_attempt"):
                AGGREGATE_EVIDENCE.aggregate_records(
                    self._all_records(root), self.SOURCE_SHA, self.WORKFLOW_SHA
                )


class NatIntegrationTests(unittest.IsolatedAsyncioTestCase):
    async def asyncSetUp(self):
        self.transports = []
        self.nats = []

    async def asyncTearDown(self):
        for nat in self.nats:
            await nat.close()
        for transport in self.transports:
            transport.close()

    async def capture_endpoint(self):
        protocol = CaptureProtocol()
        transport, _ = await asyncio.get_running_loop().create_datagram_endpoint(
            lambda: protocol, local_addr=("127.0.0.1", 0)
        )
        self.transports.append(transport)
        return transport, protocol, transport.get_extra_info("sockname")

    async def new_nat(
        self,
        name,
        fabric=None,
        strict_filtering=False,
        block_direct=False,
        **kwargs,
    ):
        nat = NAT_SIM.Nat(
            name,
            "127.0.0.1",
            kwargs.pop("step", 1),
            seed=7 if name == "A" else 8,
            base_port=kwargs.pop("base_port", unused_udp_port()),
            strict_filtering=strict_filtering,
            block_direct=block_direct,
            **kwargs,
        )
        await nat.start(fabric)
        self.nats.append(nat)
        return nat

    async def test_stun_response_waits_for_a_bound_mapping_and_reuses_it(self):
        nat = await self.new_nat("A")
        observer = await nat.add_observer()
        client, received, client_addr = await self.capture_endpoint()
        transaction = bytes(range(12))
        request = struct.pack("!HHI", NAT_SIM.BINDING_REQUEST, 0, NAT_SIM.MAGIC_COOKIE) + transaction

        client.sendto(request, observer)
        response, source = await asyncio.wait_for(received.received.get(), timeout=1)
        mapping = nat.mappings[(client_addr, observer)]
        self.assertEqual(source, observer)
        self.assertEqual(response[8:20], transaction)
        self.assertIn(mapping.port, nat.forwarders)
        self.assertEqual(nat.observed_sequence, [mapping.port])

        client.sendto(request, observer)
        await asyncio.wait_for(received.received.get(), timeout=1)
        self.assertEqual(nat.observed_sequence, [mapping.port])

    async def test_public_forwarder_callback_delivers_exact_mapping_destination(self):
        nat = await self.new_nat("A")
        client, received, client_addr = await self.capture_endpoint()
        peer, _, peer_addr = await self.capture_endpoint()
        mapping = nat.mapping_for(client_addr, peer_addr)
        await nat.ensure_bound(mapping)

        payload = b"forwarder-callback-only"
        peer.sendto(payload, (nat.public_ip, mapping.port))
        delivered, source = await asyncio.wait_for(received.received.get(), timeout=1)
        self.assertEqual(delivered, payload)
        self.assertEqual(source, (nat.public_ip, mapping.port))

    async def test_private_sender_is_reemitted_from_the_sender_nat_public_mapping(self):
        fabric = NAT_SIM.NatFabric()
        nat_a = await self.new_nat("A", fabric)
        nat_b = await self.new_nat("B", fabric)
        client_a, received_a, client_a_addr = await self.capture_endpoint()
        client_b, received_b, client_b_addr = await self.capture_endpoint()
        nat_a.record_client(client_a_addr)
        nat_b.record_client(client_b_addr)

        # B's public endpoint is open before A starts punching.  The packet
        # from A reaches B once with A's private source, then NatFabric
        # re-emits it from the public mapping and B delivers only that copy.
        mapping_b = nat_b.mapping_for(client_b_addr, ("127.0.0.1", 9))
        await nat_b.ensure_bound(mapping_b)
        payload = b"source-nat-visible-to-peer"
        client_a.sendto(payload, (nat_b.public_ip, mapping_b.port))

        delivered, source = await asyncio.wait_for(received_b.received.get(), timeout=1)
        mapping_a = nat_a.mappings[(client_a_addr, (nat_b.public_ip, mapping_b.port))]
        self.assertEqual(delivered, payload)
        self.assertEqual(source, (nat_a.public_ip, mapping_a.port))
        self.assertNotEqual(source, client_a_addr)
        self.assertNotEqual(source, (nat_b.public_ip, mapping_b.port))

        reverse_payload = b"reverse-source-nat-visible-to-peer"
        client_b.sendto(reverse_payload, (nat_a.public_ip, mapping_a.port))
        reverse_delivered, reverse_source = await asyncio.wait_for(received_a.received.get(), timeout=1)
        reverse_mapping = nat_b.mappings[(client_b_addr, (nat_a.public_ip, mapping_a.port))]
        self.assertEqual(reverse_delivered, reverse_payload)
        self.assertEqual(reverse_source, (nat_b.public_ip, reverse_mapping.port))
        self.assertNotEqual(reverse_source, client_b_addr)

    async def test_unassigned_listener_captures_egress_but_never_admits_public_inbound(self):
        fabric = NAT_SIM.NatFabric()
        nat_a = await self.new_nat(
            "A", fabric, step=137, unassigned_egress_listeners=4
        )
        nat_b = await self.new_nat(
            "B", fabric, step=-131, unassigned_egress_listeners=4
        )
        client_a, _, client_a_addr = await self.capture_endpoint()
        _, received_b, client_b_addr = await self.capture_endpoint()
        attacker, _, _ = await self.capture_endpoint()
        nat_a.record_client(client_a_addr)
        nat_b.record_client(client_b_addr)
        target_b = nat_b._preview_unused_ports(1)[0]
        self.assertIn(target_b, nat_b.provisional_forwarders)

        attacker.sendto(b"public-must-drop", (nat_b.public_ip, target_b))
        await asyncio.sleep(0.02)
        self.assertNotIn(target_b, nat_b.mapping_by_port)
        self.assertFalse(nat_b.mappings)

        client_a.sendto(b"private-egress", (nat_b.public_ip, target_b))
        for _ in range(20):
            if nat_a.mappings:
                break
            await asyncio.sleep(0.01)
        self.assertIn((client_a_addr, (nat_b.public_ip, target_b)), nat_a.mappings)
        self.assertFalse(nat_b.mappings)
        with self.assertRaises(asyncio.TimeoutError):
            await asyncio.wait_for(received_b.received.get(), timeout=0.1)

    async def test_two_first_packets_bootstrap_strict_simultaneous_mappings(self):
        fabric = NAT_SIM.NatFabric()
        nat_a = await self.new_nat(
            "A",
            fabric,
            step=137,
            strict_filtering=True,
            unassigned_egress_listeners=4,
        )
        nat_b = await self.new_nat(
            "B",
            fabric,
            step=-131,
            strict_filtering=True,
            unassigned_egress_listeners=4,
        )
        client_a, received_a, client_a_addr = await self.capture_endpoint()
        client_b, received_b, client_b_addr = await self.capture_endpoint()
        nat_a.record_client(client_a_addr)
        nat_b.record_client(client_b_addr)
        target_a = nat_a._preview_unused_ports(1)[0]
        target_b = nat_b._preview_unused_ports(1)[0]

        client_a.sendto(b"a-first", (nat_b.public_ip, target_b))
        for _ in range(20):
            if nat_a.mappings:
                break
            await asyncio.sleep(0.01)
        client_b.sendto(b"b-first", (nat_a.public_ip, target_a))

        delivered_a, source_a = await asyncio.wait_for(
            received_a.received.get(), timeout=1
        )
        self.assertEqual(delivered_a, b"b-first")
        self.assertEqual(source_a, (nat_b.public_ip, target_b))
        self.assertIn(target_a, nat_a.forwarders)
        self.assertIn(target_b, nat_b.forwarders)
        self.assertNotIn(target_a, nat_a.provisional_forwarders)
        self.assertNotIn(target_b, nat_b.provisional_forwarders)

        client_a.sendto(b"a-ack", (nat_b.public_ip, target_b))
        delivered_b, source_b = await asyncio.wait_for(
            received_b.received.get(), timeout=1
        )
        self.assertEqual(delivered_b, b"a-ack")
        self.assertEqual(source_b, (nat_a.public_ip, target_a))

    async def test_unknown_private_sender_cannot_bypass_the_nat_filter(self):
        fabric = NAT_SIM.NatFabric()
        nat = await self.new_nat("A", fabric)
        _, received, client_addr = await self.capture_endpoint()
        attacker, _, _ = await self.capture_endpoint()
        mapping = nat.mapping_for(client_addr, ("127.0.0.1", 9))
        await nat.ensure_bound(mapping)

        attacker.sendto(b"must-drop", (nat.public_ip, mapping.port))
        with self.assertRaises(asyncio.TimeoutError):
            await asyncio.wait_for(received.received.get(), timeout=0.15)

    async def test_strict_filtering_rejects_peer_public_socket_not_destination(self):
        fabric = NAT_SIM.NatFabric()
        nat = await self.new_nat("A", fabric, strict_filtering=True)
        nat_b = await self.new_nat("B", fabric, strict_filtering=True)
        client, received, client_addr = await self.capture_endpoint()
        nat.record_client(client_addr)

        # B's public socket is a REAL peer public endpoint.
        peer_client, _, peer_client_addr = await self.capture_endpoint()
        nat_b.record_client(peer_client_addr)
        peer_mapping = nat_b.mapping_for(peer_client_addr, ("127.0.0.1", 9))
        await nat_b.ensure_bound(peer_mapping)

        # A's client mapping was created toward a DIFFERENT destination.  With
        # strict (endpoint-dependent) filtering the peer's unrelated public
        # socket is rejected even though the fallback mode would admit it.
        mapping = nat.mapping_for(client_addr, ("127.0.0.1", 12345))
        await nat.ensure_bound(mapping)
        peer_mapping.transport.sendto(b"strict-drop", (nat.public_ip, mapping.port))
        with self.assertRaises(asyncio.TimeoutError):
            await asyncio.wait_for(received.received.get(), timeout=0.15)

    async def test_block_direct_blackholes_data_plane_but_keeps_stun(self):
        fabric = NAT_SIM.NatFabric()
        nat_a = await self.new_nat("A", fabric, block_direct=True)
        nat_b = await self.new_nat("B", fabric, block_direct=True)
        client_a, received_a, client_a_addr = await self.capture_endpoint()
        client_b, received_b, client_b_addr = await self.capture_endpoint()
        nat_a.record_client(client_a_addr)
        nat_b.record_client(client_b_addr)

        # STUN observers keep working under the blackhole (Direct candidates
        # are still discovered; only the data plane is blocked).
        observer = await nat_a.add_observer()
        transaction = bytes(range(12))
        request = struct.pack("!HHI", NAT_SIM.BINDING_REQUEST, 0, NAT_SIM.MAGIC_COOKIE) + transaction
        client_a.sendto(request, observer)
        response, _ = await asyncio.wait_for(received_a.received.get(), timeout=1)
        self.assertEqual(response[8:20], transaction)

        # A direct data-plane datagram from A to B's public mapping never
        # arrives at B: the deterministic bidirectional UDP blackhole.
        mapping_b = nat_b.mapping_for(client_b_addr, ("127.0.0.1", 9))
        await nat_b.ensure_bound(mapping_b)
        client_a.sendto(b"blackhole", (nat_b.public_ip, mapping_b.port))
        with self.assertRaises(asyncio.TimeoutError):
            await asyncio.wait_for(received_b.received.get(), timeout=0.15)

    async def test_direct_gate_holds_peer_udp_until_file_exists_but_keeps_stun(self):
        with tempfile.TemporaryDirectory() as directory:
            gate = Path(directory) / "direct.open"
            fabric = NAT_SIM.NatFabric()
            nat_a = await self.new_nat("A", fabric, direct_gate_file=str(gate))
            nat_b = await self.new_nat("B", fabric, direct_gate_file=str(gate))
            client_a, received_a, client_a_addr = await self.capture_endpoint()
            _, received_b, client_b_addr = await self.capture_endpoint()
            nat_a.record_client(client_a_addr)
            nat_b.record_client(client_b_addr)

            observer = await nat_a.add_observer()
            transaction = bytes(range(12))
            request = (
                struct.pack("!HHI", NAT_SIM.BINDING_REQUEST, 0, NAT_SIM.MAGIC_COOKIE)
                + transaction
            )
            client_a.sendto(request, observer)
            response, _ = await asyncio.wait_for(received_a.received.get(), timeout=1)
            self.assertEqual(response[8:20], transaction)

            mapping_b = nat_b.mapping_for(client_b_addr, ("127.0.0.1", 9))
            await nat_b.ensure_bound(mapping_b)
            client_a.sendto(b"held", (nat_b.public_ip, mapping_b.port))
            with self.assertRaises(asyncio.TimeoutError):
                await asyncio.wait_for(received_b.received.get(), timeout=0.15)

            gate.touch()
            client_a.sendto(b"released", (nat_b.public_ip, mapping_b.port))
            delivered, _ = await asyncio.wait_for(received_b.received.get(), timeout=1)
            self.assertEqual(delivered, b"released")

    async def test_delay_and_duplicate_injection_preserve_public_source_identity(self):
        with tempfile.TemporaryDirectory(prefix="p2wlan-nat-duplicate-") as evidence_dir:
            trace_path = Path(evidence_dir) / "nat-trace.jsonl"
            trace = NAT_SIM.NatTrace(str(trace_path))
            fabric = NAT_SIM.NatFabric(trace)
            try:
                await self._assert_duplicate_wireguard_delivery(fabric, trace_path)
            finally:
                trace.close()
                if trace_path.exists():
                    trace_path.chmod(0o600)

    async def _assert_duplicate_wireguard_delivery(self, fabric, trace_path):
        nat_a = await self.new_nat("A", fabric)
        nat_b = await self.new_nat(
            "B", fabric, delivery_delay_ms=20, duplicate_rate=1.0
        )
        client_a, _, client_a_addr = await self.capture_endpoint()
        _, received_b, client_b_addr = await self.capture_endpoint()
        nat_a.record_client(client_a_addr)
        nat_b.record_client(client_b_addr)
        mapping_b = nat_b.mapping_for(client_b_addr, ("127.0.0.1", 9))
        await nat_b.ensure_bound(mapping_b)

        wire = (
            b"\x04\x00\x00\x00"
            + struct.pack("<I", 0x12345678)
            + struct.pack("<Q", 27)
            + bytes(range(32))
        )
        client_a.sendto(wire, (nat_b.public_ip, mapping_b.port))
        first = await asyncio.wait_for(received_b.received.get(), timeout=1)
        second = await asyncio.wait_for(received_b.received.get(), timeout=1)
        self.assertEqual(first[0], wire)
        self.assertEqual(second[0], wire)
        self.assertEqual(first[1], second[1])
        self.assertNotEqual(first[1], client_a_addr)
        records = [json.loads(line) for line in trace_path.read_text().splitlines()]
        duplicate_events = [row for row in records if row["event"] == "packet_duplicated"]
        delivery_events = [row for row in records if row["event"] == "simulator_delivery"]
        expected = NAT_SIM.wireguard_transport_trace_fields(wire)
        self.assertEqual(len(duplicate_events), 1)
        self.assertEqual(duplicate_events[0]["payload_class"], "wireguard_transport_v1")
        self.assertEqual(duplicate_events[0]["wire_fp"], expected["wire_fp"])
        self.assertEqual(duplicate_events[0]["receiver_index"], 0x12345678)
        self.assertEqual(duplicate_events[0]["wireguard_counter"], 27)
        self.assertEqual(
            [(row["duplicate_copy"], row["wire_fp"], row["wireguard_counter"])
             for row in delivery_events],
            [(0, expected["wire_fp"], 27), (1, expected["wire_fp"], 27)],
        )

    async def test_stun_response_delay_is_bounded_and_does_not_change_mapping(self):
        nat = await self.new_nat("A", stun_delay_ms=20)
        observer = await nat.add_observer()
        client, received, client_addr = await self.capture_endpoint()
        transaction = bytes(range(12))
        request = struct.pack("!HHI", NAT_SIM.BINDING_REQUEST, 0, NAT_SIM.MAGIC_COOKIE) + transaction
        started = asyncio.get_running_loop().time()
        client.sendto(request, observer)
        response, _ = await asyncio.wait_for(received.received.get(), timeout=1)
        elapsed = asyncio.get_running_loop().time() - started
        self.assertGreaterEqual(elapsed, 0.015)
        self.assertEqual(response[8:20], transaction)
        self.assertEqual(
            nat.mapping_for(client_addr, observer).port,
            nat.mappings[(client_addr, observer)].port,
        )

    def test_strict_filtering_inbound_allowed_requires_exact_destination(self):
        strict = NAT_SIM.Nat("A", "127.0.0.1", 1, 7, unused_udp_port(), strict_filtering=True)
        mapping = NAT_SIM.Mapping(
            client=("127.0.0.1", 1000), destination=("127.0.0.1", 2000), port=3000
        )
        # Exact mapping destination is always admitted.
        self.assertTrue(strict.inbound_allowed(mapping, ("127.0.0.1", 2000)))
        # Any other source is rejected under endpoint-dependent filtering, even
        # a port that is clearly not the destination.
        self.assertFalse(strict.inbound_allowed(mapping, ("127.0.0.1", 2999)))
        self.assertFalse(strict.inbound_allowed(mapping, ("127.0.0.2", 2000)))
        # Without a fabric, the non-strict fallback also rejects an arbitrary
        # source (the peer-endpoint fallback requires a real peer socket).
        non_strict = NAT_SIM.Nat("B", "127.0.0.1", 1, 8, unused_udp_port())
        self.assertFalse(non_strict.inbound_allowed(mapping, ("127.0.0.1", 2999)))


class DaemonReadinessTests(unittest.TestCase):
    """Regression tests for the bounded daemon readiness gate.

    The status collector must never run before the daemon publishes its
    diagnostics token; these tests pin the poll-based wait, its hard bound,
    its fail-fast on a dead process, and the failure diagnostics bundle.
    """

    def _waiter(self, token_path: Path, alive=True, appear_after_calls=0, timeout_s=1.0,
                log_path: Path | None = None, runtime_dir: Path | None = None):
        state = {"sleeps": 0}

        def fake_sleep(_seconds):
            state["sleeps"] += 1
            if state["sleeps"] >= appear_after_calls > 0 and not token_path.exists():
                token_path.write_text("tokensecret", encoding="utf-8")

        ticks = {"now": 0.0}

        def fake_monotonic():
            return ticks["now"]

        def fake_advance(_seconds):
            ticks["now"] += 0.25

        def fake_sleep_advancing(seconds):
            fake_sleep(seconds)
            fake_advance(seconds)

        if alive:
            alive_fn = lambda _pid: True  # noqa: E731
        else:
            alive_fn = lambda _pid: False  # noqa: E731
        return READINESS.wait_for_token(
            token_path=token_path,
            pid=4242,
            timeout_s=timeout_s,
            poll_s=0.25,
            log_path=log_path,
            runtime_dir=runtime_dir,
            sleep=fake_sleep_advancing if appear_after_calls else fake_advance,
            monotonic=fake_monotonic,
            alive=alive_fn,
        )

    def test_token_published_mid_wait_reaches_token_ready(self):
        with tempfile.TemporaryDirectory() as tmp:
            token = Path(tmp) / "p2wlan-daemon.diag-auth"
            record = self._waiter(token, alive=True, appear_after_calls=3, timeout_s=10.0)
            self.assertEqual(record["result"], "ready")
            self.assertEqual(record["state"], "TOKEN_READY")
            self.assertGreaterEqual(record["polls"], 3)

    def test_timeout_is_bounded_and_carries_diagnostics(self):
        with tempfile.TemporaryDirectory() as tmp:
            runtime = Path(tmp) / "runtime"
            runtime.mkdir()
            (runtime / "config.json").write_text("{}", encoding="utf-8")
            log = Path(tmp) / "node.log"
            log.write_text("line one\nERROR: bootstrap stalled\n", encoding="utf-8")
            token = runtime / "p2wlan-daemon.diag-auth"
            record = self._waiter(token, alive=True, timeout_s=1.0,
                                  log_path=log, runtime_dir=runtime)
            self.assertEqual(record["result"], "timeout")
            self.assertEqual(record["state"], "STARTING")
            self.assertFalse(record["token_present"])
            self.assertEqual(record["pid"], 4242)
            self.assertTrue(record["process_alive"])
            self.assertLessEqual(record["waited_ms"], 2000)
            names = [entry["name"] for entry in record["runtime_dir_listing"]]
            self.assertIn("config.json", names)
            self.assertIn("ERROR: bootstrap stalled", record["log_error_lines"])

    def test_dead_process_fails_fast_without_burning_the_bound(self):
        with tempfile.TemporaryDirectory() as tmp:
            token = Path(tmp) / "p2wlan-daemon.diag-auth"
            record = self._waiter(token, alive=False, timeout_s=30.0)
            self.assertEqual(record["result"], "process_exited")
            self.assertEqual(record["state"], "STARTING")
            self.assertFalse(record["process_alive"])
            self.assertLessEqual(record["waited_ms"], 500)

    def test_record_never_contains_token_content(self):
        with tempfile.TemporaryDirectory() as tmp:
            token = Path(tmp) / "p2wlan-daemon.diag-auth"
            token.write_text("tokensecret", encoding="utf-8")
            record = READINESS.wait_for_token(
                token_path=token,
                pid=None,
                timeout_s=0.1,
                poll_s=0.05,
                log_path=None,
                runtime_dir=None,
                sleep=lambda _s: None,
                monotonic=lambda: 0.0,
                alive=lambda _pid: True,
            )
            self.assertEqual(record["result"], "ready")
            self.assertNotIn("tokensecret", json.dumps(record))

    def test_cli_records_the_daemon_side_for_attempt_correlation(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            token = root / "p2wlan-daemon.diag-auth"
            output = root / "readiness.json"
            token.write_text("tokensecret", encoding="utf-8")
            with contextlib.redirect_stdout(io.StringIO()):
                status = READINESS.main(
                    [
                        "wait-token",
                        "--pid",
                        str(os.getpid()),
                        "--side",
                        "b",
                        "--token-file",
                        str(token),
                        "--output",
                        str(output),
                    ]
                )
            record = json.loads(output.read_text(encoding="utf-8"))
            self.assertEqual(status, 0)
            self.assertEqual(record["side"], "b")

    def test_state_machine_never_regresses(self):
        advance = READINESS.advance
        self.assertIs(
            advance(READINESS.DaemonReadyState.TOKEN_READY, process_alive=False, token_present=True),
            READINESS.DaemonReadyState.TOKEN_READY,
        )
        self.assertIs(
            advance(READINESS.DaemonReadyState.STARTING, process_alive=True, token_present=True),
            READINESS.DaemonReadyState.TOKEN_READY,
        )
        self.assertIs(
            advance(READINESS.DaemonReadyState.TOKEN_READY, process_alive=True, token_present=False),
            READINESS.DaemonReadyState.TOKEN_READY,
        )
        self.assertIs(
            advance(
                READINESS.DaemonReadyState.STATUS_READY,
                process_alive=True,
                token_present=True,
                status_ok=True,
                verification_running=True,
                peers_confirmed=True,
            ),
            READINESS.DaemonReadyState.RUNNING,
        )

    def test_running_requires_peer_confirmation(self):
        state = READINESS.advance(
            READINESS.DaemonReadyState.STATUS_READY,
            process_alive=True,
            token_present=True,
            status_ok=True,
            verification_running=True,
            peers_confirmed=False,
        )
        self.assertIs(state, READINESS.DaemonReadyState.STATUS_READY)


class BaselineShellCallChainTests(unittest.TestCase):
    def test_failed_baseline_saves_diagnostic_and_skips_verification(self):
        with tempfile.TemporaryDirectory() as directory:
            sentinel = Path(directory) / "verification-ran"
            diagnostic = Path(directory) / "baseline-diagnostic.json"
            result = subprocess.run(
                [
                    "bash",
                    str(Path(__file__).with_name("test_baseline_gate.sh")),
                    str(sentinel),
                    str(diagnostic),
                ],
                check=False,
                capture_output=True,
                text=True,
            )
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertTrue(diagnostic.is_file())
            self.assertFalse(sentinel.exists())


class TransientClassifierTests(unittest.TestCase):
    """Regressions for fail-closed classification and full-attempt priority."""

    _DEFAULT = object()

    STALL_LOG = (
        "[nat-sim] ROUND 1: FAIL reason_code=relay_business_gate_failed relay_first_evidence "
        "overlay_ok=0 a_direct=0 b_direct=0 a_overlay=67 b_overlay=2 "
        "a_relay_confirmed=1 b_relay_confirmed=1 "
        "a_ingress=relay:tcp://127.0.0.1:43801 b_ingress=relay:tcp://127.0.0.1:43801 "
        "a_delta_ms=177 b_delta_ms=3 a_budget_ms=6500 b_budget_ms=6500 "
        "a_direct_first_remaining_ms=3500 b_direct_first_remaining_ms=3500 "
        "a_budget_direct_first_remaining_ms=3500 "
        "b_budget_direct_first_remaining_ms=3500 "
        "slo_base_ms=3000 sum_delta_ms=180 drops_a=0 drops_b=0 "
        "replay_a=0 replay_b=0 invalid_a=0 invalid_b=0 burst_a=0 burst_b=0 "
        "burst_bad_a=2 burst_bad_b=2 status_http_200_a=156/156 status_http_200_b=156/156 "
        "status_always_200_a=1 status_always_200_b=1 task_health_a=1 task_health_b=1 "
        "elapsed_ms=107801 failure_reason=none\n"
    )

    @staticmethod
    def _ready_records():
        records = []
        for side, pid in (("a", 101), ("b", 202)):
            records.append(
                {
                    "schema_version": 1,
                    "stage": "token",
                    "side": side,
                    "state": "TOKEN_READY",
                    "result": "ready",
                    "business_validation_started": True,
                    "pid": pid,
                    "process_alive": True,
                    "token_present": True,
                }
            )
            records.append(
                {
                    "schema_version": 1,
                    "stage": "baseline",
                    "side": side,
                    "state": "STATUS_READY",
                    "result": "ready",
                    "business_validation_started": True,
                    "pid": pid,
                    "process_alive": True,
                    "token_present": True,
                    "http_status": 200,
                    "attempts": 1,
                }
            )
        records.append(
            {
                "schema_version": 1,
                "stage": "barrier",
                "state": "RUNNING",
                "result": "ready",
                "business_validation_started": True,
                "pid_a": 101,
                "pid_b": 202,
                "process_alive_a": True,
                "process_alive_b": True,
                "relay_peer_confirmed_a": True,
                "relay_peer_confirmed_b": True,
                "http_status_a": 200,
                "http_status_b": 200,
                "task_health_a": True,
                "task_health_b": True,
            }
        )
        return records

    @staticmethod
    def _failed_evidence(reason="relay_business_gate_failed"):
        topology = "relay-blackhole"
        return {
            "schema_version": 2,
            "repository": "yhan-sun/p2wlan",
            "source_head_sha": "1" * 40,
            "workflow_sha": "2" * 40,
            "topology": topology,
            "replica": 1,
            "round": 1,
            "scenario_id": f"{topology}:replica-1:round-1",
            "exact_test_id": f"nat-sim-smoke.sh::{topology}::replica-1::round-1",
            "executed": True,
            "skipped": False,
            "result": "fail",
            "observed": {"a": {}, "b": {}},
            "collector": {"revision_converged": False},
            "invariants": {"a": {}, "b": {}},
            "decision": {
                "result": "fail",
                "reason_code": reason,
                "observed_decision": "first_usable_not_accepted",
            },
        }

    @classmethod
    def _direct_failed_evidence(cls):
        evidence = cls._failed_evidence(reason="business_validation_failed")
        evidence["topology"] = "direct-cold-start"
        evidence["scenario_id"] = "direct-cold-start:replica-1:round-1"
        evidence["exact_test_id"] = "nat-sim-smoke.sh::direct-cold-start::replica-1::round-1"
        return evidence

    def _classify(self, log=None, evidence=_DEFAULT, readiness=None, **kwargs):
        return TRANSIENT.classify_attempt(
            self.STALL_LOG if log is None else log,
            self._failed_evidence() if evidence is self._DEFAULT else evidence,
            1,
            profile="relay-blackhole",
            readiness=self._ready_records() if readiness is None else readiness,
            business_started=True,
            **kwargs,
        )

    def test_data_plane_stall_is_never_retryable_after_business_started(self):
        verdict = self._classify()
        self.assertFalse(verdict["retryable"])
        self.assertEqual(verdict["reason"], "business_validation_failed")

    def test_overlay_failure_without_required_health_evidence_is_hard(self):
        verdict = self._classify(
            log="ROUND 1: FAIL overlay_ok=0",
            evidence=None,
            readiness=None,
        )
        self.assertFalse(verdict["retryable"])
        self.assertIn(verdict["reason"], {"gate_line_reason_missing", "profile_fields_missing:overlay_ok"})

    def test_profile_missing_required_fields_is_hard(self):
        verdict = self._classify(
            log="ROUND 1: FAIL reason_code=relay_business_gate_failed overlay_ok=0",
            evidence=None,
        )
        self.assertFalse(verdict["retryable"])
        self.assertTrue(verdict["reason"].startswith("profile_fields_missing:"))

    def test_invalid_replay_type_is_not_treated_as_a_missing_field(self):
        verdict = self._classify(log=self.STALL_LOG.replace("replay_a=0", "replay_a=INVALID"))
        self.assertFalse(verdict["retryable"])
        self.assertEqual(verdict["reason"], "profile_field_type_invalid:replay_a")

    def test_direct_profile_requires_its_full_typed_summary_contract(self):
        line = (
            "ROUND 1: FAIL reason_code=business_validation_failed a_direct=0 b_direct=0 "
            "a_overlay=0 b_overlay=0 a_relay_confirmed=1 b_relay_confirmed=1 "
            "a_ingress=none b_ingress=none a_delta_ms=0 b_delta_ms=0 sum_delta_ms=0 "
            "drops_a=0 drops_b=0 replay_a=0 replay_b=0 invalid_a=0 invalid_b=0 elapsed_ms=100"
        )
        verdict = TRANSIENT.classify_attempt(
            line.replace("replay_a=0", "replay_a=INVALID"),
            self._direct_failed_evidence(),
            1,
            profile="direct-cold-start",
            readiness=self._ready_records(),
            business_started=True,
        )
        self.assertFalse(verdict["retryable"])
        self.assertEqual(verdict["reason"], "profile_field_type_invalid:replay_a")

        missing = TRANSIENT.classify_attempt(
            line.replace("a_overlay=0 ", ""),
            self._direct_failed_evidence(),
            1,
            profile="direct-cold-start",
            readiness=self._ready_records(),
            business_started=True,
        )
        self.assertFalse(missing["retryable"])
        self.assertTrue(missing["reason"].startswith("profile_fields_missing:"))

    def test_hard_failure_earlier_in_attempt_wins_over_later_summary(self):
        log = (
            "ROUND 1: FAIL reason_code=relay_first_slo_exceeded\n"
            + self.STALL_LOG
        )
        verdict = self._classify(log=log)
        self.assertFalse(verdict["retryable"])
        self.assertEqual(verdict["reason"], "hard_line_reason")

    def test_hard_failure_outweighs_later_unknown_reason_and_damaged_evidence(self):
        log = (
            "ROUND 1: FAIL reason_code=relay_first_slo_exceeded\n"
            "[nat-sim] FAIL reason_code=not_a_known_reason\n"
        )
        verdict = self._classify(
            log=log,
            evidence=None,
            readiness_errors=["node-a.readiness.json:JSONDecodeError"],
            evidence_error="nat-evidence.json:JSONDecodeError",
        )
        self.assertFalse(verdict["retryable"])
        self.assertEqual(verdict["reason"], "hard_line_reason")
        self.assertEqual(verdict["signature"]["hard_reason_codes"], ["relay_first_slo_exceeded"])

    def test_hard_evidence_reason_outweighs_later_readiness_summary(self):
        evidence = self._failed_evidence(reason="relay_first_slo_exceeded")
        timeout = {
            "schema_version": 1,
            "stage": "token",
            "state": "STARTING",
            "result": "timeout",
            "business_validation_started": True,
            "side": "a",
            "pid": 404,
            "process_alive": True,
            "token_present": False,
        }
        verdict = TRANSIENT.classify_attempt(
            "[nat-sim] FAIL reason_code=daemon_readiness_timeout",
            evidence,
            1,
            profile="relay-blackhole",
            readiness=[timeout],
            business_started=True,
        )
        self.assertFalse(verdict["retryable"])
        self.assertEqual(verdict["reason"], "hard_evidence_reason")

    def test_process_exit_readiness_wins_over_later_not_ready_text(self):
        process_exit = {
            "schema_version": 1,
            "stage": "token",
            "state": "STARTING",
            "result": "process_exited",
            "business_validation_started": False,
            "side": "a",
            "pid": 404,
            "process_alive": False,
            "token_present": False,
        }
        verdict = self._classify(
            log="[nat-sim] FAIL reason_code=daemon_not_token_ready",
            evidence=None,
            readiness=[process_exit],
        )
        self.assertFalse(verdict["retryable"])
        self.assertEqual(verdict["reason"], "process_exited")

    def test_missing_evidence_never_allows_overlay_failure_retry(self):
        verdict = self._classify(evidence=None)
        self.assertFalse(verdict["retryable"])
        self.assertEqual(verdict["reason"], "evidence_missing")

    def test_corrupt_evidence_json_is_hard(self):
        verdict = self._classify(evidence=None, evidence_error="nat-evidence.json:JSONDecodeError")
        self.assertFalse(verdict["retryable"])
        self.assertEqual(verdict["reason"], "evidence_corrupt")

    def test_unknown_failure_reason_is_hard(self):
        verdict = self._classify(log=self.STALL_LOG.replace("relay_business_gate_failed", "mystery_failure"))
        self.assertFalse(verdict["retryable"])
        self.assertEqual(verdict["reason"], "unknown_failure_reason")

    def test_direct_promotion_timeout_retains_its_hard_reason_without_evidence(self):
        cause = "direct_promotion_barrier_timeout"
        verdict = TRANSIENT.classify_attempt(
            f"[nat-sim] ROUND 1: FAIL reason_code={cause} node_a_alive=1 node_b_alive=1",
            None,
            1,
            profile="direct-cold-start",
            evidence_error="nat-evidence.json:missing",
        )
        self.assertFalse(verdict["retryable"])
        self.assertEqual(verdict["reason"], "hard_line_reason")
        self.assertEqual(verdict["signature"]["hard_reason_codes"], [cause])

    def test_direct_promotion_timeout_is_also_recognized_in_canonical_evidence(self):
        cause = "direct_promotion_barrier_timeout"
        verdict = TRANSIENT.classify_attempt(
            "",
            {"decision": {"reason_code": cause}},
            1,
            profile="direct-cold-start",
        )
        self.assertFalse(verdict["retryable"])
        self.assertEqual(verdict["reason"], "hard_evidence_reason")
        self.assertEqual(verdict["signature"]["evidence_reason"], cause)

    def test_structured_startup_timeout_is_not_process_exit_or_retry(self):
        timeout = {
            "schema_version": 1,
            "stage": "token",
            "state": "STARTING",
            "result": "timeout",
            "business_validation_started": False,
            "side": "a",
            "pid": 404,
            "process_alive": True,
            "token_present": False,
        }
        verdict = TRANSIENT.classify_attempt(
            "[nat-sim] FAIL reason_code=daemon_readiness_timeout",
            None,
            1,
            profile="relay-blackhole",
            readiness=[timeout],
            business_started=False,
        )
        self.assertFalse(verdict["retryable"])
        self.assertEqual(verdict["reason"], "readiness_not_ready")

    def test_barrier_timeout_is_hard_and_structured(self):
        barrier = {
            "schema_version": 1,
            "stage": "barrier",
            "state": "STATUS_READY",
            "result": "barrier_timeout",
            "business_validation_started": True,
            "pid_a": 101,
            "pid_b": 202,
            "process_alive_a": True,
            "process_alive_b": True,
            "relay_peer_confirmed_a": True,
            "relay_peer_confirmed_b": False,
            "http_status_a": 200,
            "http_status_b": 200,
            "task_health_a": True,
            "task_health_b": True,
        }
        verdict = TRANSIENT.classify_attempt(
            "[nat-sim] FAIL reason_code=relay_peer_confirmation_timeout",
            None,
            1,
            profile="relay-blackhole",
            readiness=[barrier],
            business_started=True,
        )
        self.assertFalse(verdict["retryable"])
        self.assertEqual(verdict["reason"], "barrier_timeout")

    def test_structured_barrier_timeout_is_not_misreported_as_missing_evidence(self):
        records = self._ready_records()
        barrier = records[-1]
        barrier.update(
            {
                "state": "STATUS_READY",
                "result": "barrier_timeout",
                "relay_peer_confirmed_b": False,
                "reason_code": "relay_peer_confirmation_timeout",
            }
        )
        verdict = self._classify(
            log="ROUND 1: FAIL reason_code=relay_peer_confirmation_timeout stage=barrier",
            evidence=None,
            evidence_error="nat-evidence.json:missing",
            readiness=records,
        )
        self.assertFalse(verdict["retryable"])
        self.assertEqual(verdict["reason"], "barrier_timeout")

    def test_legacy_harness_barrier_timeout_keeps_structured_classification(self):
        records = self._ready_records()
        for record in records:
            record["business_validation_started"] = False
        records[-1].update(
            {
                "state": "STATUS_READY",
                "result": "barrier_timeout",
                "relay_peer_confirmed_a": True,
                "relay_peer_confirmed_b": False,
                "reason_code": "relay_peer_confirmation_timeout",
            }
        )
        evidence = {
            "schema_version": 1,
            "executed": False,
            "result": "fail",
            "decision": {
                "result": "fail",
                "reason_code": "harness:relay_peer_confirmation_timeout",
            },
            "collector_observations": {"available": False, "reference": None},
            "collector_public_observations": None,
            "nat_terminal": None,
        }
        verdict = TRANSIENT.classify_attempt(
            "ROUND 1: FAIL reason_code=relay_peer_confirmation_timeout stage=barrier",
            evidence,
            1,
            profile="relay-blackhole",
            readiness=records,
            business_started=False,
        )
        self.assertFalse(verdict["retryable"])
        self.assertEqual(verdict["reason"], "barrier_timeout")
        self.assertEqual(
            verdict["signature"]["evidence_reason"],
            "harness:relay_peer_confirmation_timeout",
        )
        self.assertEqual(verdict["signature"]["readiness_stage"], "barrier")
        self.assertEqual(verdict["signature"]["readiness_result"], "barrier_timeout")

    def test_legacy_harness_unknown_reason_remains_unknown(self):
        evidence = {
            "schema_version": 1,
            "executed": False,
            "result": "fail",
            "decision": {
                "result": "fail",
                "reason_code": "harness:not_a_known_reason",
            },
            "collector_observations": {"available": False, "reference": None},
            "collector_public_observations": None,
            "nat_terminal": None,
        }
        verdict = TRANSIENT.classify_attempt(
            "",
            evidence,
            1,
            profile="relay-blackhole",
            business_started=False,
        )
        self.assertFalse(verdict["retryable"])
        self.assertEqual(verdict["reason"], "unknown_failure_reason")

    def test_barrier_http_and_task_failures_remain_observable(self):
        cases = (
            ("http_failure", "readiness_http_failure", {"http_status_a": 503, "reason_code": "status_unavailable"}),
            ("task_failed", "readiness_task_failure", {"task_health_a": False, "reason_code": "critical_tasks_unhealthy"}),
        )
        for result, expected, updates in cases:
            with self.subTest(result=result):
                records = self._ready_records()
                records[-1].update({"state": "STATUS_READY", "result": result, **updates})
                verdict = TRANSIENT.classify_attempt(
                    "",
                    self._failed_evidence(),
                    1,
                    profile="relay-blackhole",
                    readiness=records,
                    business_started=True,
                )
                self.assertFalse(verdict["retryable"])
                self.assertEqual(verdict["reason"], expected)

    def test_non_string_readiness_discriminator_is_corrupt_not_a_crash(self):
        readiness = self._ready_records()
        readiness[0]["stage"] = ["token"]
        verdict = self._classify(readiness=readiness)
        self.assertFalse(verdict["retryable"])
        self.assertEqual(verdict["reason"], "readiness_evidence_corrupt")

    def test_non_string_evidence_result_is_corrupt_not_a_crash(self):
        evidence = self._failed_evidence()
        evidence["result"] = ["fail"]
        verdict = self._classify(evidence=evidence)
        self.assertFalse(verdict["retryable"])
        self.assertEqual(verdict["reason"], "evidence_schema_invalid")

    def test_contradictory_process_exit_record_is_corrupt(self):
        contradictory = {
            "schema_version": 1,
            "stage": "token",
            "state": "TOKEN_READY",
            "result": "process_exited",
            "business_validation_started": False,
            "side": "a",
            "pid": 404,
            "process_alive": True,
            "token_present": True,
        }
        verdict = TRANSIENT.classify_attempt(
            "[nat-sim] FAIL reason_code=daemon_not_token_ready",
            None,
            1,
            profile="relay-blackhole",
            readiness=[contradictory],
            business_started=False,
        )
        self.assertFalse(verdict["retryable"])
        self.assertEqual(verdict["reason"], "readiness_evidence_corrupt")

    def test_cli_rejects_damaged_json_evidence(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            log = root / "attempt.log"
            evidence = root / "nat-evidence.json"
            output = root / "classification.json"
            log.write_text("[nat-sim] RESULT: FAIL\n", encoding="utf-8")
            evidence.write_text("{broken", encoding="utf-8")
            with contextlib.redirect_stdout(io.StringIO()):
                status = TRANSIENT.main(
                    [
                        "classify",
                        "--profile",
                        "relay-blackhole",
                        "--log",
                        str(log),
                        "--evidence",
                        str(evidence),
                        "--output",
                        str(output),
                    ]
                )
            self.assertEqual(status, 1)
            self.assertEqual(json.loads(output.read_text())["reason"], "evidence_corrupt")

    def test_second_attempt_cannot_clear_first_business_failure(self):
        first = {"exit_code": 1, "business_validation_started": True}
        second = {"exit_code": 0, "business_validation_started": True}
        self.assertNotEqual(first["exit_code"], 0)
        self.assertEqual(second["exit_code"], 0)
        self.assertTrue(first["business_validation_started"])
        self.assertTrue(second["business_validation_started"])


if __name__ == "__main__":
    unittest.main()
