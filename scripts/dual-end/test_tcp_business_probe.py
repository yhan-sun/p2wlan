#!/usr/bin/env python3
"""Real local TCP controls; no kernel TUN or remote-device claim."""
import copy
import errno
import json
from pathlib import Path
import socket
import struct
import tempfile
import threading
import time
import unittest
from unittest.mock import patch

import tcp_business_probe as tool
from udp_business_probe import Config, UNVERIFIED


class FakeFacts:
    """Deterministic observer events for schedule/anchor ordering checks."""

    def __init__(self):
        self.events = []
        self.started = None

    def start(self, started, duration):
        self.assert_unset = self.started is None
        if not self.assert_unset:
            raise AssertionError("duplicate facts start")
        self.started = started
        self.events.append(("start", started))

    def socket(self, sock, target):
        self.events.append(("socket", time.monotonic_ns()))

    def send(self, sock, data, *, sequence, sent, deadline, frame, offset=0, target=None):
        self.events.append(("send", sequence, sent))
        return sock.send(data) if target is None else sock.sendto(data, target)

    def finish(self, reason):
        self.events.append(("finish", reason))
        return {}


class TcpControls(unittest.TestCase):
    def test_early_sleep_wakeup_waits_original_target_and_total_deadline(self):
        for planned, end in [(10_000_000, 50_000_000), (50_000_000, 10_000_000)]:
            now = [0]
            sleeps = []

            def early_sleep(seconds):
                sleeps.append(seconds)
                now[0] += 6_000_000 if len(sleeps) == 1 else 4_000_000

            with self.subTest(planned=planned, end=end), patch.object(tool.time, "monotonic_ns", side_effect=lambda: now[0]), patch.object(tool.time, "sleep", side_effect=early_sleep):
                tool.wait_scheduled(planned, end)
            self.assertEqual(sleeps, [.01, .004])
            self.assertEqual(now[0], min(planned, end))

    def fixture(self, count=2, timeout_ms=200, interval_ms=20, duration_ms=1000):
        client = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        listener = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        client.bind(("127.0.0.1", 0))
        listener.bind(("127.0.0.1", 0))
        a, b = client.getsockname(), listener.getsockname()
        probe = Config(a, b, "11" * 16, "22" * 16, count, interval_ms, timeout_ms, duration_ms, 16)
        echo = Config(b, a, probe.run_nonce, probe.round_nonce, count, interval_ms, timeout_ms, duration_ms, 16)
        return client, listener, probe, echo

    def test_actual_one_connection_two_matching_responses_and_socket_cleanup(self):
        client, listener, probe, echo = self.fixture()
        ready = threading.Event()
        result = {}
        worker = threading.Thread(target=lambda: result.update(echo=tool.run_echo(echo, listener, ready.set)))
        worker.start()
        try:
            self.assertTrue(ready.wait(1))
            report = tool.run_probe(probe, client)
        finally:
            client.close()
            worker.join(2)
            listener.close()
        self.assertFalse(worker.is_alive())
        records = tool.validate_probe(report)
        self.assertEqual(
            [r["status"] for r in records], ["success", "success"],
            msg=json.dumps({"original_probe_report": report,
                            "original_echo_report": result.get("echo"),
                            "echo_worker_alive_after_join": worker.is_alive()},
                           sort_keys=True),
        )
        self.assertEqual(result["echo"]["responses_sent"], 2)
        self.assertEqual(result["echo"]["accepted_connections"], 1)
        self.assertNotIn("connection_attempts", result["echo"])
        self.assertEqual(report["connection_attempts"], 1)
        self.assertEqual(report["evidence"], UNVERIFIED)

    def test_normal_path_without_barrier_keeps_original_short_schedule(self):
        client, listener, probe, echo = self.fixture(
            count=2, timeout_ms=100, interval_ms=20, duration_ms=200)
        ready = threading.Event()
        result = {}
        worker = threading.Thread(target=lambda: result.update(echo=tool.run_echo(echo, listener, ready.set)))
        worker.start()
        calls = []
        original_wait = tool.wait_scheduled

        def record_wait(planned, end):
            calls.append((planned, end))
            original_wait(planned, end)

        try:
            self.assertTrue(ready.wait(1))
            with patch.object(tool, "wait_scheduled", side_effect=record_wait):
                report = tool.run_probe(probe, client)
        finally:
            client.close()
            worker.join(2)
            listener.close()
        self.assertFalse(worker.is_alive())
        records = tool.validate_probe(report)
        self.assertEqual([r["status"] for r in records], ["success", "success"])
        # Exactly one scheduling wait per original request: no extra generic
        # pre-request delay inserted before the first packet.
        self.assertEqual(len(calls), len(records))
        self.assertLess(report["requests"][0]["sent_offset_ns"], 100_000_000)
        self.assertGreaterEqual(report["requests"][1]["sent_offset_ns"], 20_000_000)

    def test_accept_barrier_delays_schedule_start_and_preserves_first_packet_and_interval(self):
        with tempfile.TemporaryDirectory() as directory:
            barrier = Path(directory) / "accept-barrier"
            client, listener, probe, echo = self.fixture(
                count=2, timeout_ms=500, interval_ms=500, duration_ms=1000)
            ready = threading.Event()
            result = {}
            original_publish = tool.publish_accept_barrier

            def delayed_publish(path):
                time.sleep(.3)
                original_publish(path)

            worker = threading.Thread(
                target=lambda: result.update(echo=tool.run_echo(
                    echo, listener, ready.set, accept_barrier=barrier)))
            worker.start()
            try:
                self.assertTrue(ready.wait(1))
                with patch.object(tool, "publish_accept_barrier", side_effect=delayed_publish):
                    report = tool.run_probe(probe, client, accept_barrier=barrier)
            finally:
                client.close()
                worker.join(3)
                listener.close()
            self.assertFalse(worker.is_alive())
            self.assertTrue(barrier.is_file())
            records = tool.validate_probe(report)
            self.assertEqual([r["status"] for r in records], ["success", "success"])
            # The 300ms barrier delay happened before the request clock started:
            # the first packet is not shifted by that delay, and the second
            # request keeps the original 500ms interval rather than catching up.
            self.assertLess(report["requests"][0]["sent_offset_ns"], 200_000_000)
            self.assertGreaterEqual(report["requests"][1]["sent_offset_ns"], 500_000_000)

    def test_accept_barrier_short_single_request_deadline_is_not_consumed(self):
        with tempfile.TemporaryDirectory() as directory:
            barrier = Path(directory) / "accept-barrier"
            client, listener, probe, echo = self.fixture(
                count=1, timeout_ms=100, interval_ms=10, duration_ms=100)
            ready = threading.Event()
            result = {}
            worker = threading.Thread(
                target=lambda: result.update(echo=tool.run_echo(
                    echo, listener, ready.set, accept_barrier=barrier)))
            worker.start()
            try:
                self.assertTrue(ready.wait(1))
                report = tool.run_probe(probe, client, accept_barrier=barrier)
            finally:
                client.close()
                worker.join(2)
                listener.close()
            self.assertFalse(worker.is_alive())
            records = tool.validate_probe(report)
            self.assertEqual([r["status"] for r in records], ["success"])
            self.assertLess(report["requests"][0]["sent_offset_ns"], 100_000_000)

    def test_missing_accept_barrier_fails_bounded_without_sending_requests(self):
        with tempfile.TemporaryDirectory() as directory:
            barrier = Path(directory) / "missing-accept-barrier"
            client, listener, probe, _ = self.fixture(
                count=2, timeout_ms=50, interval_ms=20, duration_ms=100)
            listener.listen(1)
            received = []
            def peer():
                connection, _ = listener.accept()
                with connection:
                    connection.settimeout(.5)
                    try:
                        received.append(connection.recv(4096))
                    except OSError:
                        pass
            worker = threading.Thread(target=peer)
            worker.start()
            started = time.monotonic()
            facts = FakeFacts()
            try:
                with patch.object(tool, "prepare_write_facts", return_value=facts):
                    report = tool.run_probe(probe, client, write_facts_fd=0,
                                            accept_barrier=barrier)
            finally:
                client.close()
                worker.join(2)
                listener.close()
            self.assertFalse(worker.is_alive())
            elapsed = time.monotonic() - started
            self.assertLess(elapsed, 1.0)
            self.assertEqual(report["termination_reason"], "accept_barrier_deadline")
            self.assertEqual([r["status"] for r in report["requests"]], ["not_sent", "not_sent"])
            self.assertEqual(received, [b""])
            self.assertEqual([event[0] for event in facts.events], ["start", "finish"])
            self.assertEqual(facts.events[1][1], "accept_barrier_deadline")
            tool.validate_probe(report)

    def test_accept_barrier_late_file_after_deadline_is_rejected(self):
        with tempfile.TemporaryDirectory() as directory:
            barrier = Path(directory) / "accept-barrier"
            now = [0]
            def sleepy(_seconds):
                now[0] = 101_000_000
                barrier.write_bytes(tool.ACCEPT_BARRIER_BYTES)
            with patch.object(tool.time, "monotonic_ns", side_effect=lambda: now[0]), \
                    patch.object(tool.time, "sleep", side_effect=sleepy):
                with self.assertRaises(tool.AcceptBarrierTimeout):
                    tool.wait_accept_barrier(barrier, 100_000_000)

    def test_accept_barrier_deadline_checked_before_and_after_read(self):
        with tempfile.TemporaryDirectory() as directory:
            barrier = Path(directory) / "accept-barrier"
            barrier.write_bytes(tool.ACCEPT_BARRIER_BYTES)
            with patch.object(tool.time, "monotonic_ns",
                              side_effect=[0, 0, 101_000_000]):
                with self.assertRaises(tool.AcceptBarrierTimeout):
                    tool.wait_accept_barrier(barrier, 100_000_000)

    def test_tcp_failure_before_barrier_still_emits_facts_start_before_finish(self):
        with tempfile.TemporaryDirectory() as directory:
            barrier = Path(directory) / "accept-barrier"
            client, listener, probe, _ = self.fixture(count=2, timeout_ms=100, duration_ms=200)
            listener.close()
            facts = FakeFacts()
            try:
                with patch.object(tool, "prepare_write_facts", return_value=facts):
                    report = tool.run_probe(probe, client, write_facts_fd=0,
                                            accept_barrier=barrier)
            finally:
                client.close()
            self.assertEqual(report["termination_reason"], "connect_failed")
            self.assertEqual([event[0] for event in facts.events], ["start", "finish"])
            self.assertEqual(facts.events[1][1], "connect_failed")

    def test_accept_barrier_rebases_schedule_and_facts_start_anchor(self):
        with tempfile.TemporaryDirectory() as directory:
            barrier = Path(directory) / "accept-barrier"
            client, listener, probe, echo = self.fixture(
                count=2, timeout_ms=200, interval_ms=50, duration_ms=400)
            ready = threading.Event()
            result = {}
            facts = FakeFacts()
            worker = threading.Thread(
                target=lambda: result.update(echo=tool.run_echo(
                    echo, listener, ready.set, accept_barrier=barrier)))
            worker.start()
            try:
                self.assertTrue(ready.wait(1))
                with patch.object(tool, "prepare_write_facts", return_value=facts):
                    report = tool.run_probe(probe, client, write_facts_fd=0,
                                            accept_barrier=barrier)
            finally:
                client.close()
                worker.join(2)
                listener.close()
            self.assertFalse(worker.is_alive())
            records = tool.validate_probe(report)
            self.assertEqual([r["status"] for r in records], ["success", "success"])
            self.assertTrue(barrier.is_file())
            events = [event[0] for event in facts.events]
            self.assertEqual(events[0], "start")
            self.assertIn("socket", events)
            self.assertEqual(events[-1], "finish")
            self.assertLess(events.index("start"), events.index("socket"))
            self.assertLess(events.index("socket"), events.index("send"))
            sent = {event[1]: event[2] for event in facts.events if event[0] == "send"}
            for record in records:
                self.assertEqual(
                    facts.started + record["sent_offset_ns"], sent[record["sequence"]])

    def test_wrong_request_response_cannot_credit_and_no_reconnect(self):
        client, listener, probe, _ = self.fixture()
        listener.listen(1)
        def peer():
            connection, _ = listener.accept()
            with connection:
                frame = tool.decode(tool.read_frame(connection, time.monotonic_ns() + 1_000_000_000))
                wrong = tool.encode(probe, frame[3], "33" * 16, tool.RESPONSE)
                tool.write_frame(connection, wrong, time.monotonic_ns() + 1_000_000_000)
                time.sleep(.3)
        worker = threading.Thread(target=peer)
        worker.start()
        try:
            report = tool.run_probe(probe, client)
        finally:
            client.close()
            worker.join(2)
            listener.close()
        self.assertFalse(worker.is_alive())
        self.assertEqual([r["status"] for r in tool.validate_probe(report)], ["timeout", "not_sent"])
        self.assertEqual(report["invalid_frames"], 1)
        self.assertEqual(report["connection_attempts"], 1)

    def test_actual_connection_refusal_keeps_every_original_request(self):
        client, listener, probe, _ = self.fixture(count=3)
        listener.close()
        try:
            report = tool.run_probe(probe, client)
        finally:
            client.close()
        self.assertEqual([r["status"] for r in tool.validate_probe(report)], ["not_sent"] * 3)
        self.assertEqual(report["termination_reason"], "connect_failed")
        self.assertEqual(report["socket_error_errno"], errno.ECONNREFUSED)
        self.assertEqual(report["connection_attempts"], 1)

    def test_actual_bind_failure_does_not_invent_a_connect_attempt(self):
        occupied, listener, probe, _ = self.fixture()
        try:
            report = tool.run_probe(probe)
        finally:
            occupied.close()
            listener.close()
        self.assertEqual(report["termination_reason"], "bind_failed")
        self.assertEqual(report["socket_error_errno"], errno.EADDRINUSE)
        self.assertEqual(report["connection_attempts"], 0)
        self.assertEqual([r["status"] for r in tool.validate_probe(report)], ["not_sent"] * probe.count)

    def test_actual_echo_bind_failure_has_no_accept_connect_or_send_cost(self):
        client, occupied, _, echo = self.fixture()
        try:
            report = tool.run_echo(echo)
        finally:
            client.close()
            occupied.close()
        self.assertEqual(report["termination_reason"], "bind_failed")
        self.assertEqual(report["socket_error_errno"], errno.EADDRINUSE)
        self.assertEqual(report["accepted_connections"], 0)
        self.assertNotIn("connection_attempts", report)
        self.assertEqual((report["send_errors"], report["responses_sent"]), (0, 0))

    def test_actual_partial_reads_keep_one_absolute_deadline(self):
        left, right = socket.socketpair()
        frame = b"x" * tool.HEADER.size
        def peer():
            for part in (struct.pack("!I", len(frame))[:2], struct.pack("!I", len(frame))[2:], frame[:3], frame[3:]):
                right.sendall(part)
                time.sleep(.005)
            right.close()
        worker = threading.Thread(target=peer)
        worker.start()
        try:
            observed = tool.read_frame(left, time.monotonic_ns() + 200_000_000)
        finally:
            left.close()
            worker.join(1)
        self.assertFalse(worker.is_alive())
        self.assertEqual(observed, frame)

    def test_oversize_prefix_rejected_before_unbounded_read(self):
        left, right = socket.socketpair()
        right.sendall(struct.pack("!I", tool.MAX_FRAME + 1))
        try:
            with self.assertRaises(ValueError):
                tool.read_frame(left, time.monotonic_ns() + 200_000_000)
        finally:
            left.close()
            right.close()

    def test_actual_write_backpressure_obeys_shared_absolute_deadline(self):
        left, right = socket.socketpair()
        left.setblocking(False)
        try:
            while True:
                try:
                    left.send(b"x" * 4096)
                except BlockingIOError:
                    break
            started = time.monotonic()
            with self.assertRaises(TimeoutError):
                tool.write_frame(left, b"x" * tool.HEADER.size, time.monotonic_ns() + 100_000_000)
            self.assertLess(time.monotonic() - started, .5)
        finally:
            left.close()
            right.close()

    def test_validator_rejects_fake_attribution_and_changed_denominator(self):
        client, listener, probe, _ = self.fixture()
        listener.close()
        try:
            report = tool.run_probe(probe, client)
        finally:
            client.close()
        for mutate in (lambda r: r["evidence"].update(real_tun_verified=True),
                       lambda r: r["requests"].pop(),
                       lambda r: r.update(connection_attempts=2),
                       lambda r: r.update(socket_error_errno="ECONNREFUSED"),
                       lambda r: r["requests"][0].update(errno=True)):
            invalid = copy.deepcopy(report)
            mutate(invalid)
            with self.assertRaises(ValueError):
                tool.validate_probe(invalid)

    def test_legacy_errno_absence_and_unknown_null_remain_valid(self):
        client, listener, probe, _ = self.fixture()
        listener.close()
        try:
            report = tool.run_probe(probe, client)
        finally:
            client.close()
        legacy = copy.deepcopy(report)
        legacy.pop("socket_error_errno")
        tool.validate_probe(legacy)
        unknown = copy.deepcopy(legacy)
        unknown["socket_error_errno"] = None
        unknown["requests"][0]["errno"] = None
        tool.validate_probe(unknown)


if __name__ == "__main__":
    unittest.main()
