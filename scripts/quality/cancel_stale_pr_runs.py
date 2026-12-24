#!/usr/bin/env python3
"""Cancel superseded pull_request workflow runs for one PR head SHA.

Safety boundaries:
- read the PR from GitHub and use its current head SHA; a delayed cleanup event
  for an older head exits without action;
- only runs whose event is ``pull_request``, whose ``pull_requests`` metadata
  identifies this PR, that are queued/in-progress, and whose head SHA differs
  from the current PR head are selected;
- immediately before every cancel, re-read the PR and the run: the PR must
  still be open with the exact snapshot head, and the run must still be active,
  belong only to this PR, and retain the scanned old head SHA. Changed,
  inconsistent or unknown metadata is skipped; nothing is inferred;
- HTTP 409/422 from cancel is not assumed to mean completed: the run is
  re-read and only a verified inactive run may be recorded as already_inactive;
  a still-active or unverifiable run fails;
- never deletes workflow runs and never touches other PRs, main pushes,
  schedules, releases or manual dispatches;
- dry-run by default; ``--apply`` is required to issue POST cancel requests.
"""

from __future__ import annotations

import argparse
import http.client
import json
import os
import re
import sys
import urllib.error
import urllib.request
from typing import Any

API = "https://api.github.com"
ACTIVE_STATUSES = {"queued", "in_progress", "pending", "waiting", "requested"}
SHA_RE = re.compile(r"^[0-9a-f]{40}$")


class CleanupError(RuntimeError):
    pass


class CleanupHTTPError(CleanupError):
    def __init__(self, message: str, status_code: int):
        super().__init__(message)
        self.status_code = status_code


def _request(method: str, url: str, token: str, payload: dict | None = None) -> Any:
    body = None if payload is None else json.dumps(payload).encode("utf-8")
    request = urllib.request.Request(
        url,
        data=body,
        method=method,
        headers={
            "Authorization": f"Bearer {token}",
            "Accept": "application/vnd.github+json",
            "X-GitHub-Api-Version": "2022-11-28",
            "User-Agent": "p2wlan-stale-pr-run-cleanup",
            "Content-Type": "application/json",
        },
    )
    try:
        with urllib.request.urlopen(request, timeout=30) as response:
            raw = response.read()
            return json.loads(raw.decode("utf-8")) if raw else {}
    except urllib.error.HTTPError as error:
        raise CleanupHTTPError(f"{method} {url} failed with HTTP {error.code}", error.code) from error
    except (urllib.error.URLError, TimeoutError, json.JSONDecodeError,
            OSError, http.client.HTTPException) as error:
        raise CleanupError(f"{method} {url} failed: {error}") from error


def _paginate(url: str, key: str, token: str, *, max_pages: int = 10) -> list[dict]:
    items: list[dict] = []
    for page in range(1, max_pages + 1):
        sep = "&" if "?" in url else "?"
        payload = _request("GET", f"{url}{sep}per_page=100&page={page}", token)
        if not isinstance(payload, dict) or not isinstance(payload.get(key), list):
            raise CleanupError(f"GET {url} page {page} returned an invalid payload")
        chunk = payload[key]
        items.extend(chunk)
        if len(chunk) < 100:
            break
    return items


def _valid_sha(value: Any) -> bool:
    return isinstance(value, str) and bool(SHA_RE.fullmatch(value))


def _belongs_only_to_pr(run: dict, pr: int) -> bool:
    refs = run.get("pull_requests")
    if not isinstance(refs, list) or not refs:
        return False
    numbers = []
    for item in refs:
        if isinstance(item, dict) and type(item.get("number")) is int:
            numbers.append(item["number"])
    return bool(numbers) and set(numbers) == {pr}


def _run_identity_matches(run: Any, run_id: int, pr: int, old_head: str) -> bool:
    return (
        isinstance(run, dict)
        and type(run.get("id")) is int
        and run["id"] == run_id
        and run.get("event") == "pull_request"
        and run.get("head_sha") == old_head
        and _valid_sha(run.get("head_sha"))
        and _belongs_only_to_pr(run, pr)
    )


def _pull_snapshot(pull: Any, pr: int) -> tuple[str, str] | None:
    if not isinstance(pull, dict):
        return None
    number = pull.get("number")
    if number is not None and (type(number) is not int or number != pr):
        return None
    state = pull.get("state")
    head = pull.get("head")
    if not isinstance(state, str) or state not in {"open", "closed"}:
        return None
    if not isinstance(head, dict) or not _valid_sha(head.get("sha")):
        return None
    return state, head["sha"]


def select_stale_runs(runs: list[dict], *, pr: int, current_head: str) -> list[dict]:
    selected = []
    if not _valid_sha(current_head):
        return selected
    for run in runs:
        if not isinstance(run, dict):
            continue
        if run.get("event") != "pull_request":
            continue
        status = run.get("status")
        if status not in ACTIVE_STATUSES:
            continue
        head_sha = run.get("head_sha")
        if not _valid_sha(head_sha) or head_sha == current_head:
            continue
        if not _belongs_only_to_pr(run, pr):
            continue
        run_id = run.get("id")
        if type(run_id) is not int or run_id <= 0:
            continue
        selected.append(run)
    return selected


def _fresh_pr_head(repo: str, pr: int, token: str, snapshot_head: str) -> tuple[str | None, str | None]:
    try:
        pull = _request("GET", f"{API}/repos/{repo}/pulls/{pr}", token)
    except CleanupError:
        return None, "pr_metadata_unavailable"
    snapshot = _pull_snapshot(pull, pr)
    if snapshot is None:
        return None, "pr_metadata_unknown"
    state, current_head = snapshot
    if state != "open":
        return None, "pr_not_open"
    if current_head != snapshot_head:
        return None, "pr_head_changed"
    return current_head, None


def _fresh_active_run(repo: str, token: str, *, run_id: int, pr: int,
                      old_head: str) -> tuple[dict | None, str | None]:
    try:
        fresh = _request("GET", f"{API}/repos/{repo}/actions/runs/{run_id}", token)
    except CleanupError:
        return None, "run_metadata_unavailable"
    if not _run_identity_matches(fresh, run_id, pr, old_head):
        return None, "run_identity_changed"
    if not isinstance(fresh, dict) or fresh.get("status") not in ACTIVE_STATUSES:
        return None, "run_not_active"
    if fresh.get("conclusion") not in (None, ""):
        return None, "run_metadata_inconsistent"
    return fresh, None


def _cancel_with_recheck(repo: str, token: str, *, pr: int, snapshot_head: str,
                         scanned_run: dict, entry: dict) -> tuple[str, str | None, dict]:
    """Re-read PR and run immediately before cancel; skip on any change/unknown."""
    run_id = scanned_run["id"]
    old_head = scanned_run.get("head_sha")
    if not _valid_sha(old_head) or old_head == snapshot_head:
        return "skipped", "scan_identity_invalid", entry
    fresh_head, reason = _fresh_pr_head(repo, pr, token, snapshot_head)
    if reason is not None:
        return "skipped", reason, entry
    if fresh_head != snapshot_head:
        return "skipped", "pr_head_changed", entry
    _fresh_run, reason = _fresh_active_run(
        repo, token, run_id=run_id, pr=pr, old_head=old_head
    )
    if reason is not None:
        return "skipped", reason, entry
    try:
        _request("POST", f"{API}/repos/{repo}/actions/runs/{run_id}/cancel", token, {})
    except CleanupError as error:
        status = getattr(error, "status_code", None)
        if status not in (409, 422):
            raise
        # Do not interpret 409/422 as completion by itself. Verify that the
        # same run is now inactive and still matches the scanned identity.
        try:
            after = _request("GET", f"{API}/repos/{repo}/actions/runs/{run_id}", token)
        except CleanupError as verify_error:
            raise CleanupError(
                f"cancel returned HTTP {status} and run verification failed: {verify_error}"
            ) from error
        if not _run_identity_matches(after, run_id, pr, old_head):
            raise CleanupError(
                f"cancel returned HTTP {status} but run {run_id} identity could not be verified"
            ) from error
        after_status = after.get("status") if isinstance(after, dict) else None
        if not isinstance(after_status, str) or after_status != "completed":
            raise CleanupError(
                f"cancel returned HTTP {status} while run {run_id} remains active or has unknown status"
            )
        entry["action"] = "already_inactive"
        entry["fresh_status"] = after_status
        return "cancelled", None, entry
    entry["action"] = "cancel_requested"
    return "cancelled", None, entry


def cleanup(repo: str, pr: int, event_head_sha: str, token: str, *, apply: bool,
            max_pages: int = 10) -> dict:
    if not repo or "/" not in repo or pr <= 0 or not token:
        raise CleanupError("repo, PR number and token are required")
    pull = _request("GET", f"{API}/repos/{repo}/pulls/{pr}", token)
    snapshot = _pull_snapshot(pull, pr)
    if snapshot is None:
        raise CleanupError("pull request metadata is malformed")
    state, current_head = snapshot
    if state != "open":
        return {"result": "skipped", "reason": "pull_request_not_open", "cancelled": [], "skipped": []}
    if event_head_sha and event_head_sha != current_head:
        return {
            "result": "skipped",
            "reason": "cleanup_event_superseded",
            "current_head": current_head,
            "event_head": event_head_sha,
            "cancelled": [],
            "skipped": [],
        }
    runs = _paginate(
        f"{API}/repos/{repo}/actions/runs?event=pull_request",
        "workflow_runs", token, max_pages=max_pages,
    )
    selected = select_stale_runs(runs, pr=pr, current_head=current_head)
    cancelled = []
    skipped = []
    for run in selected:
        entry = {
            "run_id": run["id"],
            "workflow": run.get("name"),
            "head_sha": run.get("head_sha"),
            "status": run.get("status"),
        }
        if apply:
            outcome, reason, entry = _cancel_with_recheck(
                repo, token, pr=pr, snapshot_head=current_head,
                scanned_run=run, entry=entry,
            )
            if outcome == "skipped":
                entry["action"] = "skipped"
                entry["reason"] = reason
                skipped.append(entry)
            else:
                cancelled.append(entry)
        else:
            entry["action"] = "would_cancel"
            cancelled.append(entry)
    return {
        "result": "applied" if apply else "dry_run",
        "pr": pr,
        "current_head": current_head,
        "stale_count": len(cancelled),
        "cancelled": cancelled,
        "skipped": skipped,
    }


def _open_pulls(repo: str, token: str) -> list[dict]:
    pulls: list[dict] = []
    for page in range(1, 11):
        payload = _request("GET", f"{API}/repos/{repo}/pulls?state=open&per_page=100&page={page}", token)
        if not isinstance(payload, list):
            raise CleanupError("open pull request listing returned a non-list payload")
        pulls.extend(payload)
        if len(payload) < 100:
            break
    return pulls


def _cleanup_open_prs_from_list(repo: str, token: str, *, apply: bool, max_pages: int = 10) -> dict:
    pulls = _open_pulls(repo, token)
    heads: dict[int, str] = {}
    for pull in pulls:
        if not isinstance(pull, dict):
            continue
        number = pull.get("number")
        head = pull.get("head")
        if type(number) is not int or number <= 0 or not isinstance(head, dict):
            continue
        sha = head.get("sha")
        if not _valid_sha(sha) or pull.get("state") != "open":
            continue
        heads[number] = sha
    runs = _paginate(
        f"{API}/repos/{repo}/actions/runs?event=pull_request",
        "workflow_runs", token, max_pages=max_pages,
    )
    cancelled = []
    skipped = []
    for run in runs:
        if not isinstance(run, dict):
            continue
        if run.get("event") != "pull_request" or run.get("status") not in ACTIVE_STATUSES:
            continue
        refs = run.get("pull_requests")
        if not isinstance(refs, list) or len(refs) != 1 or not isinstance(refs[0], dict):
            continue
        pr_number = refs[0].get("number")
        if type(pr_number) is not int or pr_number not in heads:
            continue
        snapshot_head = heads[pr_number]
        run_id = run.get("id")
        old_head = run.get("head_sha")
        if not _valid_sha(old_head) or old_head == snapshot_head:
            continue
        if type(run_id) is not int or run_id <= 0:
            continue
        entry = {
            "pr": pr_number,
            "run_id": run_id,
            "workflow": run.get("name"),
            "head_sha": old_head,
            "current_head": snapshot_head,
            "status": run.get("status"),
        }
        if apply:
            outcome, reason, entry = _cancel_with_recheck(
                repo, token, pr=pr_number, snapshot_head=snapshot_head,
                scanned_run=run, entry=entry,
            )
            if outcome == "skipped":
                entry["action"] = "skipped"
                entry["reason"] = reason
                skipped.append(entry)
            else:
                cancelled.append(entry)
        else:
            entry["action"] = "would_cancel"
            cancelled.append(entry)
    return {
        "result": "applied" if apply else "dry_run",
        "open_prs": len(heads),
        "stale_count": len(cancelled),
        "cancelled": cancelled,
        "skipped": skipped,
    }

def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--repo", default=os.environ.get("GITHUB_REPOSITORY", ""))
    parser.add_argument("--pr", type=int, default=int(os.environ.get("PR_NUMBER", "0") or "0"))
    parser.add_argument("--head-sha", default=os.environ.get("HEAD_SHA", ""))
    parser.add_argument("--token", default=os.environ.get("GH_TOKEN") or os.environ.get("GITHUB_TOKEN", ""))
    parser.add_argument("--all-open-prs", action="store_true")
    parser.add_argument("--apply", action="store_true")
    args = parser.parse_args(argv)
    try:
        if args.all_open_prs:
            result = _cleanup_open_prs_from_list(
                args.repo, args.token, apply=args.apply
            )
        else:
            result = cleanup(
                args.repo, args.pr, args.head_sha, args.token, apply=args.apply
            )
    except CleanupError as error:
        print(f"stale PR run cleanup failed: {error}", file=sys.stderr)
        return 1
    print(json.dumps(result, ensure_ascii=False, sort_keys=True))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
