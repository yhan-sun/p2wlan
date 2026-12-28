#!/usr/bin/env python3
"""Guard the controlled full-matrix entry against duplicate same-SHA runs.

The explicit request is adding the ``ci:full`` label to a pull request. Each
request is bound to the pull request head SHA of that event. If a complete
full-matrix verification already succeeded for the exact same SHA, a second
explicit label event must not launch the heavy matrices again; the existing
same-SHA evidence remains authoritative. Failed/cancelled prior attempts may
be explicitly re-requested, but no automatic retry loop exists.

Only read-only GitHub API calls are made. No workflow run is cancelled or
deleted here.
"""

from __future__ import annotations

import argparse
import json
import os
import sys
import urllib.error
import urllib.request
from typing import Any

import check_required_gates as gates

API = "https://api.github.com"
CALLED_PREFIXES = tuple(f"{caller} / " for caller in gates.FULL_ENTRY_CALLS)


class RequestGuardError(RuntimeError):
    pass


def _request(url: str, token: str) -> Any:
    request = urllib.request.Request(
        url,
        headers={
            "Authorization": f"Bearer {token}",
            "Accept": "application/vnd.github+json",
            "X-GitHub-Api-Version": "2022-11-28",
            "User-Agent": "p2wlan-full-matrix-request",
        },
    )
    try:
        with urllib.request.urlopen(request, timeout=30) as response:
            return json.loads(response.read().decode("utf-8"))
    except (urllib.error.HTTPError, urllib.error.URLError, TimeoutError,
            OSError, json.JSONDecodeError) as error:
        raise RequestGuardError(f"GET {url} failed: {error}") from error


def _has_called_jobs(jobs: list[dict]) -> bool:
    for job in jobs:
        name = job.get("name")
        if isinstance(name, str) and any(name.startswith(prefix) for prefix in CALLED_PREFIXES):
            return True
    return False


def _run_from_api(raw: dict, jobs: list[dict]) -> gates.WorkflowRun:
    parsed_jobs = []
    for job in jobs:
        name = job.get("name")
        status = job.get("status")
        conclusion = job.get("conclusion")
        if not isinstance(name, str) or not isinstance(status, str):
            raise RequestGuardError("job metadata is malformed")
        if conclusion is not None and not isinstance(conclusion, str):
            raise RequestGuardError("job conclusion metadata is malformed")
        parsed_jobs.append(gates.JobResult(name, status, conclusion))
    return gates.WorkflowRun(
        run_id=raw["id"],
        workflow_name=gates.FULL_ENTRY_WORKFLOW,
        event=raw["event"],
        head_sha=raw["head_sha"],
        status=raw["status"],
        conclusion=raw.get("conclusion"),
        run_attempt=raw.get("run_attempt", 1),
        created_at=raw.get("created_at", ""),
        jobs=tuple(parsed_jobs),
    )


def _is_complete_prior_success(raw: dict, jobs: list[dict]) -> bool:
    if raw.get("status") != "completed" or raw.get("conclusion") != "success":
        return False
    if not _has_called_jobs(jobs):
        return False
    run = _run_from_api(raw, jobs)
    for owner in gates.FULL_ENTRY_CALLS.values():
        state, _detail = gates._full_entry_run_state(run, owner)
        if state is not gates.GateState.PASS:
            return False
    return True


def _paginate(url: str, key: str, token: str, *, max_pages: int = 10) -> list[dict]:
    items: list[dict] = []
    for page in range(1, max_pages + 1):
        sep = "&" if "?" in url else "?"
        payload = _request(f"{url}{sep}per_page=100&page={page}", token)
        if not isinstance(payload, dict) or not isinstance(payload.get(key), list):
            raise RequestGuardError("GitHub API pagination payload is malformed")
        chunk = payload[key]
        items.extend(chunk)
        if len(chunk) < 100:
            break
    return items


def guard(repo: str, sha: str, token: str, *, exclude_run_id: int | None = None,
          max_pages: int = 10) -> dict:
    if not repo or "/" not in repo or not token:
        raise RequestGuardError("repo and token are required")
    if not isinstance(sha, str) or len(sha) != 40:
        raise RequestGuardError("head SHA is required")
    runs = _paginate(
        f"{API}/repos/{repo}/actions/runs?head_sha={sha}&event=pull_request",
        "workflow_runs", token, max_pages=max_pages,
    )
    for raw in runs:
        if not isinstance(raw, dict):
            raise RequestGuardError("run metadata is malformed")
        if raw.get("head_sha") != sha:
            raise RequestGuardError("runs query returned a different head SHA")
        run_id = raw.get("id")
        if type(run_id) is not int or run_id <= 0:
            raise RequestGuardError("run metadata has no valid id")
        if run_id == exclude_run_id:
            continue
        if raw.get("name") != gates.FULL_ENTRY_WORKFLOW or raw.get("event") != "pull_request":
            continue
        if raw.get("status") != "completed" or raw.get("conclusion") != "success":
            # Failed/cancelled attempts may be explicitly re-requested; noise
            # skipped runs are not full-matrix evidence.
            continue
        jobs = _paginate(
            f"{API}/repos/{repo}/actions/runs/{run_id}/jobs",
            "jobs", token,
        )
        if _is_complete_prior_success(raw, jobs):
            return {
                "proceed": False,
                "reason": f"prior_complete_full_matrix_run:{run_id}",
                "prior_run_id": run_id,
                "head_sha": sha,
            }
    return {
        "proceed": True,
        "reason": "no_prior_complete_full_matrix_run",
        "prior_run_id": None,
        "head_sha": sha,
    }


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--repo", default=os.environ.get("GITHUB_REPOSITORY", ""))
    parser.add_argument("--sha", default=os.environ.get("HEAD_SHA", ""))
    parser.add_argument("--token", default=os.environ.get("GH_TOKEN") or os.environ.get("GITHUB_TOKEN", ""))
    parser.add_argument("--exclude-run-id", type=int, default=0)
    parser.add_argument("--github-output", default="")
    args = parser.parse_args(argv)
    try:
        result = guard(
            args.repo, args.sha, args.token,
            exclude_run_id=args.exclude_run_id or None,
        )
    except RequestGuardError as error:
        print(f"full matrix request guard failed: {error}", file=sys.stderr)
        return 1
    print(json.dumps(result, ensure_ascii=False, sort_keys=True))
    if args.github_output:
        with open(args.github_output, "a", encoding="utf-8") as handle:
            handle.write(f"proceed={'true' if result['proceed'] else 'false'}\n")
            handle.write(f"reason={result['reason']}\n")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
