#!/usr/bin/env python3
"""Cancel superseded pull_request workflow runs for one PR head SHA.

Safety boundaries:
- read the PR from GitHub and use its current head SHA; a delayed cleanup event
  for an older head exits without action;
- only runs whose event is ``pull_request``, whose ``pull_requests`` metadata
  identifies this PR, that are queued/in-progress, and whose head SHA differs
  from the current PR head are cancelled;
- never deletes workflow runs and never touches other PRs, main pushes,
  schedules, releases or manual dispatches;
- dry-run by default; ``--apply`` is required to issue POST cancel requests.
"""

from __future__ import annotations

import argparse
import json
import os
import sys
import urllib.error
import urllib.parse
import urllib.request
from typing import Any

API = "https://api.github.com"
ACTIVE_STATUSES = {"queued", "in_progress", "pending", "waiting", "requested"}


class CleanupError(RuntimeError):
    pass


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
        raise CleanupError(f"{method} {url} failed with HTTP {error.code}") from error
    except (urllib.error.URLError, TimeoutError, json.JSONDecodeError) as error:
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


def _belongs_only_to_pr(run: dict, pr: int) -> bool:
    refs = run.get("pull_requests")
    if not isinstance(refs, list) or not refs:
        return False
    numbers = []
    for item in refs:
        if isinstance(item, dict) and isinstance(item.get("number"), int):
            numbers.append(item["number"])
    return bool(numbers) and set(numbers) == {pr}


def select_stale_runs(runs: list[dict], *, pr: int, current_head: str) -> list[dict]:
    selected = []
    for run in runs:
        if not isinstance(run, dict):
            continue
        if run.get("event") != "pull_request":
            continue
        status = run.get("status")
        if status not in ACTIVE_STATUSES:
            continue
        head_sha = run.get("head_sha")
        if not isinstance(head_sha, str) or not head_sha or head_sha == current_head:
            continue
        if not _belongs_only_to_pr(run, pr):
            continue
        run_id = run.get("id")
        if type(run_id) is not int or run_id <= 0:
            continue
        selected.append(run)
    return selected


def cleanup(repo: str, pr: int, event_head_sha: str, token: str, *, apply: bool,
            max_pages: int = 10) -> dict:
    if not repo or "/" not in repo or pr <= 0 or not token:
        raise CleanupError("repo, PR number and token are required")
    pull = _request("GET", f"{API}/repos/{repo}/pulls/{pr}", token)
    if not isinstance(pull, dict) or not isinstance(pull.get("head"), dict):
        raise CleanupError("pull request metadata is malformed")
    if pull.get("state") != "open":
        return {"result": "skipped", "reason": "pull_request_not_open", "cancelled": []}
    current_head = pull["head"].get("sha")
    if not isinstance(current_head, str) or len(current_head) != 40:
        raise CleanupError("pull request head SHA is missing")
    if event_head_sha and event_head_sha != current_head:
        return {
            "result": "skipped",
            "reason": "cleanup_event_superseded",
            "current_head": current_head,
            "event_head": event_head_sha,
            "cancelled": [],
        }
    runs = _paginate(
        f"{API}/repos/{repo}/actions/runs?event=pull_request",
        "workflow_runs", token, max_pages=max_pages,
    )
    selected = select_stale_runs(runs, pr=pr, current_head=current_head)
    cancelled = []
    for run in selected:
        entry = {
            "run_id": run["id"],
            "workflow": run.get("name"),
            "head_sha": run.get("head_sha"),
            "status": run.get("status"),
        }
        if apply:
            try:
                _request(
                    "POST",
                    f"{API}/repos/{repo}/actions/runs/{run['id']}/cancel",
                    token,
                    {},
                )
                entry["action"] = "cancel_requested"
            except CleanupError as error:
                # A run that completed between listing and cancel is already
                # safe; other API failures stay visible to the caller.
                if "HTTP 409" in str(error) or "HTTP 422" in str(error):
                    entry["action"] = "already_completed"
                else:
                    raise
        else:
            entry["action"] = "would_cancel"
        cancelled.append(entry)
    return {
        "result": "applied" if apply else "dry_run",
        "pr": pr,
        "current_head": current_head,
        "stale_count": len(cancelled),
        "cancelled": cancelled,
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
    heads = {}
    for pull in pulls:
        if not isinstance(pull, dict):
            continue
        number = pull.get("number")
        head = pull.get("head")
        if type(number) is int and number > 0 and isinstance(head, dict):
            sha = head.get("sha")
            if isinstance(sha, str) and len(sha) == 40:
                heads[number] = sha
    runs = _paginate(
        f"{API}/repos/{repo}/actions/runs?event=pull_request",
        "workflow_runs", token, max_pages=max_pages,
    )
    cancelled = []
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
        head_sha = run.get("head_sha")
        run_id = run.get("id")
        if not isinstance(head_sha, str) or not head_sha or head_sha == heads[pr_number]:
            continue
        if type(run_id) is not int or run_id <= 0:
            continue
        entry = {
            "pr": pr_number,
            "run_id": run_id,
            "workflow": run.get("name"),
            "head_sha": head_sha,
            "current_head": heads[pr_number],
            "status": run.get("status"),
        }
        if apply:
            try:
                _request("POST", f"{API}/repos/{repo}/actions/runs/{run_id}/cancel", token, {})
                entry["action"] = "cancel_requested"
            except CleanupError as error:
                if "HTTP 409" in str(error) or "HTTP 422" in str(error):
                    entry["action"] = "already_completed"
                else:
                    raise
        else:
            entry["action"] = "would_cancel"
        cancelled.append(entry)
    return {
        "result": "applied" if apply else "dry_run",
        "open_prs": len(heads),
        "stale_count": len(cancelled),
        "cancelled": cancelled,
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
