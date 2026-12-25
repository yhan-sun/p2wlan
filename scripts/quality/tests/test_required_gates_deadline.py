"""Deterministic deadline/retry/rate-limit regressions for check_required_gates.

Uses a fake monotonic clock and mocked urllib; never sleeps or calls the network.
"""

import contextlib
import io
import json
import sys
import time
import unittest
import urllib.error
from pathlib import Path
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import check_required_gates as gates

SHA = "a" * 40


class Clock:
    def __init__(self, start=100.0):
        self.start = start
        self.now = start
        self.sleeps = []
        self.request_starts = []
        self.request_timeouts = []

    def monotonic(self):
        return self.now

    def sleep(self, seconds):
        if seconds < 0:
            raise ValueError("sleep length must be non-negative")
        self.sleeps.append(seconds)
        self.now += seconds


def runs_body(runs):
    return json.dumps({"total_count": len(runs), "workflow_runs": runs}).encode()


def jobs_body(jobs):
    return json.dumps({"total_count": len(jobs), "jobs": jobs}).encode()


def run_entry(*, run_id=7, status="completed", conclusion="success", attempt=1):
    return {
        "id": run_id, "name": "CI", "event": "push", "head_sha": SHA,
        "head_branch": "main", "status": status, "conclusion": conclusion,
        "run_attempt": attempt, "created_at": "2026-12-24T00:00:00Z",
    }


def job_entry(name="CI Required", *, status="completed", conclusion="success"):
    return {"id": 700, "run_id": 7, "run_attempt": 1, "head_sha": SHA,
            "name": name, "status": status, "conclusion": conclusion}


class DeadlineTransportTests(unittest.TestCase):
    def _main(self, clock, urlopen, *, timeout_seconds, poll_seconds=1, argv=None):
        args = argv or ["--sha", SHA, "--require", "CI Required",
                        "--timeout-seconds", str(timeout_seconds),
                        "--poll-seconds", str(poll_seconds)]
        out, err = io.StringIO(), io.StringIO()
        with patch.dict("os.environ", {"GH_TOKEN": "fixture", "GITHUB_REPOSITORY": "owner/repo"}, clear=False), \
                patch.object(time, "monotonic", clock.monotonic), \
                patch.object(time, "sleep", clock.sleep), \
                patch.object(gates.urllib.request, "urlopen", urlopen), \
                contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
            rc = gates.main(args)
        return rc, out.getvalue(), err.getvalue()

    def _assert_deadline_bounded(self, clock, timeout_seconds):
        elapsed = clock.now - clock.start
        deadline = clock.start + timeout_seconds
        self.assertLessEqual(elapsed, timeout_seconds + 0.01)
        self.assertEqual([start for start in clock.request_starts if start >= deadline], [])

    def test_persistent_network_timeout_stops_within_deadline_no_late_retry(self):
        clock = Clock()

        def urlopen(request, timeout=30):
            clock.request_starts.append(clock.now)
            clock.request_timeouts.append(timeout)
            clock.now += timeout
            raise urllib.error.URLError(TimeoutError("fixture socket timeout"))

        rc, _out, err = self._main(clock, urlopen, timeout_seconds=5)
        self.assertEqual(rc, 1)
        self.assertEqual(len(clock.request_starts), 1)
        self.assertLessEqual(clock.request_timeouts[0], 5)
        self._assert_deadline_bounded(clock, 5)
        self.assertIn("timed out", err)

    def test_poll_sleep_does_not_overshoot_or_start_late_request(self):
        clock = Clock()

        def urlopen(request, timeout=30):
            clock.request_starts.append(clock.now)
            clock.request_timeouts.append(timeout)
            clock.now += 0.05
            return io.BytesIO(runs_body([run_entry(status="in_progress", conclusion=None)]))

        rc, _out, err = self._main(clock, urlopen, timeout_seconds=1, poll_seconds=2)
        self.assertEqual(rc, 1)
        self.assertEqual(len(clock.request_starts), 1)
        self._assert_deadline_bounded(clock, 1)
        self.assertIn("timed out", err)

    def test_pagination_stops_when_page_consumes_remaining_deadline(self):
        clock = Clock()
        calls = []

        def urlopen(request, timeout=30):
            calls.append((request.full_url, timeout))
            clock.now += timeout
            entries = [{
                "id": 1000 + i, "name": "Other", "event": "push", "head_sha": SHA,
                "head_branch": "main", "status": "completed", "conclusion": "success",
                "run_attempt": 1, "created_at": "2026-12-24T00:00:00Z",
            } for i in range(100)]
            return io.BytesIO(runs_body(entries))

        client = gates.GitHubClient("owner/repo", "token", deadline=clock.start + 2)
        with patch.object(time, "monotonic", clock.monotonic), \
                patch.object(time, "sleep", clock.sleep), \
                patch.object(gates.urllib.request, "urlopen", urlopen):
            with self.assertRaises(gates.GateDeadlineError):
                client._paginate("/fixture", "workflow_runs", {})
        self.assertEqual(len(calls), 1)
        self.assertIn("page=1", calls[0][0])

    def test_request_timeout_is_capped_by_remaining_budget(self):
        clock = Clock()
        calls = []

        def urlopen(request, timeout=30):
            calls.append(timeout)
            return io.BytesIO(runs_body([]))

        client = gates.GitHubClient("owner/repo", "token", deadline=clock.start + 2)
        with patch.object(time, "monotonic", clock.monotonic), \
                patch.object(time, "sleep", clock.sleep), \
                patch.object(gates.urllib.request, "urlopen", urlopen):
            self.assertEqual(client._paginate("/fixture", "workflow_runs", {}), [])
        self.assertEqual(len(calls), 1)
        self.assertGreater(calls[0], 0)
        self.assertLessEqual(calls[0], 2)


class RetryPolicyTests(unittest.TestCase):
    def _assert_deadline_bounded(self, clock, timeout_seconds):
        elapsed = clock.now - clock.start
        deadline = clock.start + timeout_seconds
        self.assertLessEqual(elapsed, timeout_seconds + 0.01)
        self.assertEqual([start for start in clock.request_starts if start >= deadline], [])

    def _client(self, outcomes, *, retries=3):
        requested = []

        def urlopen(request, timeout=30):
            requested.append(timeout)
            outcome = outcomes.pop(0)
            if isinstance(outcome, BaseException):
                raise outcome
            return io.BytesIO(outcome)

        client = gates.GitHubClient("owner/repo", "token", retries=retries)
        return client, requested, urlopen

    def test_persistent_429_is_transient_deferred_without_inner_retry_sleep(self):
        error = urllib.error.HTTPError("https://api.github.test/x", 429, "rate limit", {"Retry-After": "3"}, io.BytesIO(b"{}"))
        client, requested, urlopen = self._client([error, error, error])
        with patch.object(gates.urllib.request, "urlopen", urlopen), patch.object(time, "sleep") as sleep:
            with self.assertRaises(gates.GateTransientRequestError):
                client._paginate("/fixture", "workflow_runs", {})
        self.assertEqual(len(requested), 1)
        sleep.assert_not_called()

    def test_permanent_http_and_malformed_json_fail_fast_without_retry_or_sleep(self):
        for label, outcome in [
            ("403", urllib.error.HTTPError("https://api.github.test/x", 403, "forbidden", {}, io.BytesIO(b"{}"))),
            ("malformed", b"{invalid"),
            ("non_object", b"[]"),
        ]:
            with self.subTest(label=label):
                client, requested, urlopen = self._client([outcome, outcome, outcome])
                with patch.object(gates.urllib.request, "urlopen", urlopen), patch.object(time, "sleep") as sleep:
                    with self.assertRaises(gates.GateRequestError) as ctx:
                        client._paginate("/fixture", "workflow_runs", {})
                self.assertNotIsInstance(ctx.exception, gates.GateTransientRequestError)
                self.assertEqual(len(requested), 1)
                sleep.assert_not_called()

    def test_persistent_5xx_keeps_bounded_retry_backoff_within_budget(self):
        errors = [urllib.error.HTTPError("https://api.github.test/x", 502, "bad gateway", {}, io.BytesIO(b"{}")) for _ in range(3)]
        client, requested, urlopen = self._client(errors)
        with patch.object(gates.urllib.request, "urlopen", urlopen), patch.object(time, "sleep") as sleep:
            with self.assertRaises(gates.GateTransientRequestError):
                client._paginate("/fixture", "workflow_runs", {})
        self.assertEqual(len(requested), 3)
        self.assertEqual([call.args[0] for call in sleep.call_args_list], [2, 4])

    def test_5xx_recovery_still_succeeds(self):
        outcomes = [
            urllib.error.HTTPError("https://api.github.test/x", 502, "bad gateway", {}, io.BytesIO(b"{}")),
            urllib.error.HTTPError("https://api.github.test/x", 502, "bad gateway", {}, io.BytesIO(b"{}")),
            runs_body([]),
        ]
        client, requested, urlopen = self._client(outcomes)
        with patch.object(gates.urllib.request, "urlopen", urlopen), patch.object(time, "sleep") as sleep:
            self.assertEqual(client._paginate("/fixture", "workflow_runs", {}), [])
        self.assertEqual(len(requested), 3)
        self.assertEqual([call.args[0] for call in sleep.call_args_list], [2, 4])

    def test_persistent_429_outer_wait_is_bounded_and_never_passes_or_starts_late_request(self):
        clock = Clock()

        def urlopen(request, timeout=30):
            clock.request_starts.append(clock.now)
            clock.request_timeouts.append(timeout)
            clock.now += 0.05
            raise urllib.error.HTTPError("https://api.github.test/x", 429, "rate limit", {"Retry-After": "3"}, io.BytesIO(b"{}"))

        out, err = io.StringIO(), io.StringIO()
        with patch.dict("os.environ", {"GH_TOKEN": "fixture", "GITHUB_REPOSITORY": "owner/repo"}, clear=False), \
                patch.object(time, "monotonic", clock.monotonic), \
                patch.object(time, "sleep", clock.sleep), \
                patch.object(gates.urllib.request, "urlopen", urlopen), \
                contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
            rc = gates.main(["--sha", SHA, "--require", "CI Required",
                             "--timeout-seconds", "5", "--poll-seconds", "1"])
        self.assertEqual(rc, 1)
        self._assert_deadline_bounded(clock, 5)
        self.assertLessEqual(max(clock.sleeps or [0]), 1)
        self.assertIn("429", err.getvalue() + out.getvalue())


if __name__ == "__main__":
    unittest.main()
