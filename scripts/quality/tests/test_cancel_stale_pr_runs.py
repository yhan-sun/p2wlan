"""Tests for superseded PR run cleanup and workflow concurrency policy."""

import contextlib
import io
import re
import sys
import unittest
from pathlib import Path
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import cancel_stale_pr_runs as cleanup

HEAD = "a" * 40
OLD = "b" * 40


def run(run_id, *, pr=341, head=OLD, status="queued", event="pull_request", name="CI"):
    return {
        "id": run_id,
        "name": name,
        "event": event,
        "status": status,
        "head_sha": head,
        "pull_requests": [{"number": pr}],
    }


class StaleRunCleanupTests(unittest.TestCase):
    def _fake_request(self, runs, *, pull_head=HEAD, state="open"):
        calls = []

        def request(method, url, token, payload=None):
            calls.append((method, url, payload))
            if url.endswith("/pulls/341"):
                return {"number": 341, "state": state, "head": {"sha": pull_head}}
            if "/actions/runs?" in url:
                return {"workflow_runs": runs}
            if method == "GET" and "/actions/runs/" in url:
                run_id = int(url.rsplit("/", 1)[1])
                for item in runs:
                    if item.get("id") == run_id:
                        return item
                raise AssertionError(("unknown run", url))
            if method == "POST" and url.endswith("/cancel"):
                return {}
            raise AssertionError((method, url))

        return request, calls

    def test_select_only_stale_same_pr_active_pull_request_runs(self):
        runs = [
            run(1, status="queued"),
            run(2, status="in_progress"),
            run(3, status="completed"),
            run(4, head=HEAD),
            run(5, pr=999),
            run(6, event="push"),
            run(7, event="schedule"),
            run(8, event="pull_request_target", name="Stale PR Run Cleanup"),
            {"id": 9, "event": "pull_request", "status": "queued", "head_sha": OLD},
            {**run(10), "pull_requests": [{"number": 341}, {"number": 342}]},
        ]
        selected = cleanup.select_stale_runs(runs, pr=341, current_head=HEAD)
        self.assertEqual([item["id"] for item in selected], [1, 2])

    def test_single_pr_race_new_push_run_is_not_cancelled(self):
        # PR head was A when scanned; before cancel a new push B arrives and
        # GitHub now lists the current B run as queued.  The stale snapshot
        # must not turn the new current run into a cancel target.
        new = "d" * 40
        pr_reads = 0
        calls = []

        def request(method, url, token, payload=None):
            nonlocal pr_reads
            calls.append((method, url, payload))
            if url.endswith("/pulls/341"):
                pr_reads += 1
                return {"state": "open", "head": {"sha": HEAD if pr_reads == 1 else new}}
            if "/actions/runs?" in url:
                return {"workflow_runs": [run(1, pr=341, head=new, status="queued")]}
            if method == "GET" and url.endswith("/actions/runs/1"):
                return run(1, pr=341, head=new, status="queued")
            if method == "POST" and url.endswith("/cancel"):
                return {}
            raise AssertionError((method, url))

        with patch.object(cleanup, "_request", side_effect=request):
            result = cleanup.cleanup("owner/repo", 341, HEAD, "token", apply=True)
        self.assertNotIn("POST", {method for method, _url, _payload in calls})
        self.assertEqual(result["cancelled"], [])
        self.assertEqual([item["run_id"] for item in result.get("skipped", [])], [1])

    def test_all_open_prs_race_new_push_run_is_not_cancelled(self):
        new = "d" * 40
        pr_reads = {}
        calls = []

        def request(method, url, token, payload=None):
            calls.append((method, url, payload))
            if "/pulls?" in url:
                return [{"number": 341, "state": "open", "head": {"sha": HEAD}}]
            if url.endswith("/pulls/341"):
                # The list snapshot above saw A; the per-cancel re-read sees
                # the newly pushed head B.
                return {"number": 341, "state": "open", "head": {"sha": new}}
            if "/actions/runs?" in url:
                return {"workflow_runs": [run(1, pr=341, head=new, status="queued")]}
            if method == "GET" and url.endswith("/actions/runs/1"):
                return run(1, pr=341, head=new, status="queued")
            if method == "POST" and url.endswith("/cancel"):
                return {}
            raise AssertionError((method, url))

        with patch.object(cleanup, "_request", side_effect=request):
            result = cleanup._cleanup_open_prs_from_list("owner/repo", "token", apply=True)
        self.assertNotIn("POST", {method for method, _url, _payload in calls})
        self.assertEqual(result["cancelled"], [])
        self.assertEqual([item["run_id"] for item in result.get("skipped", [])], [1])

    def test_single_pr_apply_rechecks_pr_and_run_before_post(self):
        runs = [run(1)]
        request, calls = self._fake_request(runs)
        with patch.object(cleanup, "_request", side_effect=request):
            result = cleanup.cleanup("owner/repo", 341, HEAD, "token", apply=True)
        self.assertEqual([c["action"] for c in result["cancelled"]], ["cancel_requested"])
        # initial PR GET + fresh PR GET + fresh run GET must precede POST.
        pr_gets = [i for i, (m, u, _p) in enumerate(calls)
                   if m == "GET" and u.endswith("/pulls/341")]
        fresh_run_get = [i for i, (m, u, _p) in enumerate(calls)
                         if m == "GET" and u.endswith("/actions/runs/1")]
        posts = [i for i, (m, _u, _p) in enumerate(calls) if m == "POST"]
        self.assertGreaterEqual(len(pr_gets), 2)
        self.assertLess(max(pr_gets), posts[0])
        self.assertEqual(len(fresh_run_get), 1)
        self.assertLess(fresh_run_get[0], posts[0])

    def test_metadata_change_or_unknown_skips_without_post(self):
        cases = {
            "pr_not_open": ("closed", HEAD, "completed", OLD),
            "pr_head_changed": ("open", "e" * 40, "completed", OLD),
            "pr_metadata_unknown": ("open", None, "completed", OLD),
            "pr_metadata_unavailable": ("error", HEAD, "completed", OLD),
            "run_not_active": ("open", HEAD, "completed", OLD),
            "run_identity_changed": ("open", HEAD, "queued", "f" * 40),
            "run_metadata_unavailable": ("open", HEAD, "error", OLD),
        }
        for expected_reason, (pr_state, pull_head, run_status, fresh_head) in cases.items():
            with self.subTest(reason=expected_reason):
                calls = []
                pr_reads = 0

                def request(method, url, token, payload=None, *, pr_state=pr_state,
                            pull_head=pull_head, run_status=run_status, fresh_head=fresh_head):
                    nonlocal pr_reads
                    calls.append((method, url, payload))
                    if url.endswith("/pulls/341"):
                        pr_reads += 1
                        # Initial scan always observes an open PR at HEAD;
                        # only the per-cancel re-read simulates the metadata change.
                        if pr_reads == 1:
                            return {"number": 341, "state": "open", "head": {"sha": HEAD}}
                        if pr_state == "error":
                            raise cleanup.CleanupHTTPError("HTTP 500", 500)
                        return ({"number": 341, "state": pr_state,
                                 "head": {"sha": pull_head}}
                                if pull_head is not None else
                                {"number": 341, "state": pr_state, "head": {}})
                    if "/actions/runs?" in url:
                        return {"workflow_runs": [run(1)]}
                    if method == "GET" and url.endswith("/actions/runs/1"):
                        if run_status == "error":
                            raise cleanup.CleanupHTTPError("HTTP 500", 500)
                        return run(1, head=fresh_head, status=run_status)
                    if method == "POST":
                        return {}
                    raise AssertionError((method, url))

                with patch.object(cleanup, "_request", side_effect=request):
                    result = cleanup.cleanup("owner/repo", 341, HEAD, "token", apply=True)
                self.assertEqual([item["run_id"] for item in result["cancelled"]], [])
                self.assertEqual([item["run_id"] for item in result["skipped"]], [1])
                self.assertEqual(result["skipped"][0]["reason"], expected_reason)
                self.assertNotIn("POST", {m for m, _u, _p in calls})

    def test_fresh_run_must_still_belong_only_to_same_pr_and_event(self):
        variants = [
            {**run(1), "pull_requests": [{"number": 342}]},
            {**run(1), "pull_requests": [{"number": 341}, {"number": 342}]},
            {**run(1), "pull_requests": []},
            {**run(1), "event": "push"},
            {**run(1), "id": 99},
        ]
        for fresh_run in variants:
            with self.subTest(fresh_run=fresh_run):
                calls = []

                def request(method, url, token, payload=None, *, fresh_run=fresh_run):
                    calls.append((method, url, payload))
                    if url.endswith("/pulls/341"):
                        return {"number": 341, "state": "open", "head": {"sha": HEAD}}
                    if "/actions/runs?" in url:
                        return {"workflow_runs": [run(1)]}
                    if method == "GET" and url.endswith("/actions/runs/1"):
                        return fresh_run
                    if method == "POST":
                        return {}
                    raise AssertionError((method, url))

                with patch.object(cleanup, "_request", side_effect=request):
                    result = cleanup.cleanup("owner/repo", 341, HEAD, "token", apply=True)
                self.assertEqual(result["cancelled"], [])
                self.assertEqual(result["skipped"][0]["reason"], "run_identity_changed")
                self.assertNotIn("POST", {m for m, _u, _p in calls})

    def test_http_409_or_422_is_not_assumed_completed(self):
        for status in (409, 422):
            with self.subTest(http_status=status):
                calls = []

                def request(method, url, token, payload=None, *, status=status):
                    calls.append((method, url, payload))
                    if url.endswith("/pulls/341"):
                        return {"number": 341, "state": "open", "head": {"sha": HEAD}}
                    if "/actions/runs?" in url:
                        return {"workflow_runs": [run(1)]}
                    if method == "GET" and url.endswith("/actions/runs/1"):
                        # Verification after 409/422 still sees active run.
                        return run(1, status="in_progress")
                    if method == "POST" and url.endswith("/cancel"):
                        raise cleanup.CleanupHTTPError(f"cancel HTTP {status}", status)
                    raise AssertionError((method, url))

                with patch.object(cleanup, "_request", side_effect=request):
                    with self.assertRaises(cleanup.CleanupError):
                        cleanup.cleanup("owner/repo", 341, HEAD, "token", apply=True)

    def test_http_409_verified_inactive_is_already_inactive(self):
        calls = []
        run_reads = 0

        def request(method, url, token, payload=None):
            nonlocal run_reads
            calls.append((method, url, payload))
            if url.endswith("/pulls/341"):
                return {"number": 341, "state": "open", "head": {"sha": HEAD}}
            if "/actions/runs?" in url:
                return {"workflow_runs": [run(1)]}
            if method == "GET" and url.endswith("/actions/runs/1"):
                run_reads += 1
                if run_reads == 1:
                    return run(1, status="queued")
                return run(1, status="completed")
            if method == "POST" and url.endswith("/cancel"):
                raise cleanup.CleanupHTTPError("cancel HTTP 409", 409)
            raise AssertionError((method, url))

        with patch.object(cleanup, "_request", side_effect=request):
            result = cleanup.cleanup("owner/repo", 341, HEAD, "token", apply=True)
        self.assertEqual(result["cancelled"][0]["action"], "already_inactive")
        self.assertEqual(result["cancelled"][0]["fresh_status"], "completed")

    def test_dry_run_never_posts_or_deletes(self):
        runs = [run(1), run(2, status="in_progress")]
        request, calls = self._fake_request(runs)
        with patch.object(cleanup, "_request", side_effect=request):
            result = cleanup.cleanup("owner/repo", 341, HEAD, "token", apply=False)
        self.assertEqual(result["result"], "dry_run")
        self.assertEqual([item["action"] for item in result["cancelled"]], ["would_cancel", "would_cancel"])
        self.assertEqual({method for method, _url, _payload in calls}, {"GET"})

    def test_apply_cancels_only_stale_runs_and_never_deletes(self):
        runs = [run(1), run(2), run(3, head=HEAD), run(4, pr=342)]
        request, calls = self._fake_request(runs)
        with patch.object(cleanup, "_request", side_effect=request):
            result = cleanup.cleanup("owner/repo", 341, HEAD, "token", apply=True)
        self.assertEqual(result["result"], "applied")
        self.assertEqual([item["run_id"] for item in result["cancelled"]], [1, 2])
        posts = [(url, payload) for method, url, payload in calls if method == "POST"]
        self.assertEqual(
            [url for url, _ in posts],
            [
                f"{cleanup.API}/repos/owner/repo/actions/runs/1/cancel",
                f"{cleanup.API}/repos/owner/repo/actions/runs/2/cancel",
            ],
        )
        self.assertNotIn("DELETE", {method for method, _url, _payload in calls})

    def test_delayed_cleanup_event_skips_newer_head(self):
        request, calls = self._fake_request([run(1)])
        with patch.object(cleanup, "_request", side_effect=request):
            result = cleanup.cleanup("owner/repo", 341, OLD, "token", apply=True)
        self.assertEqual(result["result"], "skipped")
        self.assertEqual(result["reason"], "cleanup_event_superseded")
        self.assertNotIn("POST", {method for method, _url, _payload in calls})

    def test_cli_requires_no_delete_and_reports_http_failure(self):
        with patch.object(cleanup, "cleanup", side_effect=cleanup.CleanupError("HTTP 403")):
            with contextlib.redirect_stderr(io.StringIO()) as err:
                self.assertEqual(cleanup.main(["--repo", "o/r", "--pr", "341", "--head-sha", HEAD, "--token", "x"]), 1)
        self.assertIn("HTTP 403", err.getvalue())

    def test_workflow_permissions_are_scoped_to_trusted_scheduled_job(self):
        text = (ROOT / ".github/workflows/stale-run-cleanup.yml").read_text(encoding="utf-8")
        self.assertIn("  schedule:", text)
        self.assertIn("  workflow_dispatch:", text)
        self.assertNotIn("pull_request_target:", text)
        self.assertNotIn("pull_request:", text)
        # Trusted main only, including manual workflow_dispatch from a branch.
        self.assertIn("if: github.ref == 'refs/heads/main'", text)
        self.assertIn("ref: refs/heads/main", text)
        self.assertIn(
            "    permissions:\n      contents: read\n      actions: write\n      pull-requests: read",
            text,
        )
        self.assertIn("--all-open-prs --apply", text)
        self.assertNotIn("delete", text.lower())
        self.assertNotIn("${{ github.event.pull_request", text)

    def test_all_open_pr_cleanup_only_cancels_superseded_same_pr_runs(self):
        open_pulls = [
            {"number": 341, "state": "open", "head": {"sha": HEAD}},
            {"number": 330, "state": "open", "head": {"sha": "c" * 40}},
        ]
        runs = [
            run(1, pr=341, head=OLD, status="queued"),
            run(2, pr=341, head=HEAD, status="in_progress"),
            run(3, pr=330, head=OLD, status="queued"),
            run(4, pr=330, head="c" * 40, status="queued"),
            run(5, pr=999, head=OLD, status="queued"),
            run(6, pr=341, head=OLD, event="push", status="queued"),
            run(7, pr=341, head=OLD, status="completed"),
        ]
        calls = []

        by_pr = {item["number"]: item for item in open_pulls}
        by_run = {item["id"]: item for item in runs}

        def request(method, url, token, payload=None):
            calls.append((method, url, payload))
            if "/pulls?" in url:
                return open_pulls
            if method == "GET" and "/pulls/" in url:
                pr = int(url.rsplit("/", 1)[1])
                return {"number": pr, "state": "open",
                        "head": {"sha": by_pr[pr]["head"]["sha"]}}
            if "/actions/runs?" in url:
                return {"workflow_runs": runs}
            if method == "GET" and "/actions/runs/" in url:
                run_id = int(url.rsplit("/", 1)[1])
                return by_run[run_id]
            if method == "POST" and url.endswith("/cancel"):
                return {}
            raise AssertionError((method, url))

        with patch.object(cleanup, "_request", side_effect=request):
            result = cleanup._cleanup_open_prs_from_list(
                "owner/repo", "token", apply=True
            )
        self.assertEqual([item["run_id"] for item in result["cancelled"]], [1, 3])
        self.assertNotIn("DELETE", {method for method, _url, _payload in calls})
        # Both cancellation paths use the shared pre-cancel recheck.
        self.assertEqual(
            sum(1 for method, url, _p in calls if method == "GET" and url.endswith("/pulls/341")),
            1,
        )
        self.assertEqual(
            sum(1 for method, url, _p in calls if method == "GET" and url.endswith("/actions/runs/1")),
            1,
        )
        self.assertEqual(
            [url for method, url, _payload in calls if method == "POST"],
            [
                f"{cleanup.API}/repos/owner/repo/actions/runs/1/cancel",
                f"{cleanup.API}/repos/owner/repo/actions/runs/3/cancel",
            ],
        )


class ConcurrencyPolicyTests(unittest.TestCase):
    def _workflows(self):
        result = {}
        for path in sorted((ROOT / ".github/workflows").glob("*.yml")):
            result[path.name] = path.read_text(encoding="utf-8")
        return result

    def _has_pr(self, text):
        return re.search(r"(?m)^  pull_request:[ \t]*$", text) is not None

    def _events(self, text):
        section = re.search(r"(?ms)^on:\n(.*?)(?=^[A-Za-z_][\w-]*:|\Z)", text)
        if section is None:
            return set()
        return set(re.findall(r"(?m)^  ([A-Za-z_][\w-]*):", section.group(1)))

    def _concurrency(self, text):
        match = re.search(r"(?ms)^concurrency:\n((?:[ ]+.*\n)+)", text)
        if match is None:
            return None
        block = match.group(1)
        group = re.search(r"(?m)^\s+group:\s*(.+)$", block)
        cancel = re.search(r"(?m)^\s+cancel-in-progress:\s*(.+)$", block)
        return (group.group(1).strip() if group else None, cancel.group(1).strip() if cancel else None)

    def test_every_pull_request_workflow_cancels_superseded_pr_runs_only(self):
        for name, text in self._workflows().items():
            if not self._has_pr(text):
                continue
            with self.subTest(workflow=name):
                concurrency = self._concurrency(text)
                self.assertIsNotNone(concurrency, name)
                group, cancel = concurrency
                self.assertIsNotNone(group, name)
                self.assertTrue(
                    "github.event.pull_request.number" in group or "github.ref" in group,
                    (name, group),
                )
                events = self._events(text)
                if len(events) > 1:
                    self.assertIn("github.event_name", group, (name, group))
                if events == {"pull_request"}:
                    self.assertEqual(cancel, "true", (name, cancel))
                else:
                    self.assertIn("github.event_name == 'pull_request'", cancel, (name, cancel))
                self.assertNotIn("== 'push'", cancel, name)
                self.assertNotIn("== 'schedule'", cancel, name)

    def test_main_release_and_schedule_workflows_keep_independent_groups(self):
        workflows = self._workflows()
        # Release publication must never be superseded by a concurrent tag run.
        self.assertIsNone(self._concurrency(workflows["release.yml"]))
        for name, text in workflows.items():
            events = self._events(text)
            if not ({"schedule", "release"} & events):
                continue
            with self.subTest(workflow=name):
                concurrency = self._concurrency(text)
                if concurrency is None:
                    continue
                group, cancel = concurrency
                if events & {"pull_request", "push"}:
                    self.assertIn("github.event_name", group, (name, group))
                self.assertNotEqual(cancel, "true", (name, cancel))
        # Schedule-only distribution jobs remain serialized without cancel.
        for name in ("distribution-mirror.yml", "sync-server-image.yml"):
            group, cancel = self._concurrency(workflows[name])
            self.assertNotIn("github.event.pull_request", group)
            self.assertIn(cancel, ("false", "False"))


if __name__ == "__main__":
    unittest.main(verbosity=2)
