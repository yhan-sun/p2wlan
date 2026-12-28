#!/usr/bin/env python3
"""Compute layered PR/event matrices for heavy validation workflows.

Ordinary pull requests run a small representative matrix; full matrices run on
main pushes, nightly schedules, workflow dispatch, ``release`` candidates, or
when the PR carries the controlled ``ci:full`` label. Related high-risk paths
(MTU/DPLPMTUD/NAT definitions) also require the full matrix. NAT topology is
special: PR mode still runs all five relay-blackhole replicas because its
select/aggregate evidence contract requires the complete direct plus five
relay evidence set and fails closed when any replica is missing. Missing or
invalid event/git state falls back to the full matrix conservatively.
"""

from __future__ import annotations

import argparse
import json
import os
import re
import subprocess
import sys
from pathlib import Path
from typing import Mapping, Sequence

DPLPMTUD_SCENARIOS = (
    {"scenario": "blackhole", "test": "dplpmtud::runtime::tests::encrypted_udp_blackhole_converges_without_path_failure_or_worker_leak"},
    {"scenario": "base-confirmation", "test": "dplpmtud::state_machine::tests::base_requires_a_positive_probe_before_any_confirmed_budget"},
    {"scenario": "downward-1392-to-1280", "test": "dplpmtud::runtime::tests::runtime_downward_recovery_withholds_budget_until_fresh_base_ack"},
    {"scenario": "below-base-1392-to-1100", "test": "dplpmtud::runtime::tests::same_identity_below_base_failure_enters_error_without_budget"},
    {"scenario": "cancel-close-budget", "test": "dplpmtud::runtime::tests::cancel_close_generation_and_relay_budget_invalidation_acceptance"},
    {"scenario": "budget-revision-aba", "test": "dplpmtud::runtime::tests::budget_revision_is_monotonic_and_closes_identity_aba"},
    {"scenario": "local-emsgsize", "test": "dplpmtud::state_machine::tests::local_emsgsize_shrinks_upper_bound_without_reopening_full_ceiling"},
    {"scenario": "worker-leak", "test": "dplpmtud::runtime::tests::close_and_peer_left_remove_all_worker_ownership"},
)
DPLPMTUD_PR_SCENARIOS = ("blackhole", "downward-1392-to-1280")

PROFILES: Mapping[str, Mapping[str, object]] = {
    "business-mtu": {
        "full": {"replica": [1, 2, 3, 4, 5]},
        "pr": {"replica": [1]},
        "high_risk": (
            "client/daemon/src/business_mtu.rs",
            "client/daemon/src/business_evidence/**",
            "client/daemon/src/dplpmtud/**",
            "scripts/dplpmtud/**",
            "contracts/dplpmtud_acceptance.json",
            "scripts/mtu-smoke.sh",
        ),
    },
    "dplpmtud": {
        "full": {"include": [dict(item) for item in DPLPMTUD_SCENARIOS]},
        "pr": {
            "include": [
                dict(item) for item in DPLPMTUD_SCENARIOS
                if item["scenario"] in DPLPMTUD_PR_SCENARIOS
            ]
        },
        "high_risk": (
            "client/daemon/src/dplpmtud/**",
            "client/daemon/src/dplpmtud.rs",
            "client/daemon/src/business_mtu.rs",
            "client/daemon/src/business_evidence/**",
            "scripts/dplpmtud/**",
            "contracts/dplpmtud_acceptance.json",
            "scripts/mtu-smoke.sh",
        ),
    },
    "nat-topology": {
        "full": {"run": [1, 2, 3, 4, 5]},
        # The required aggregate consumes direct plus all five relay replicas;
        # a representative one-replica PR matrix would fail closed.
        "pr": {"run": [1, 2, 3, 4, 5]},
        "high_risk": (
            "client/nat/**",
            "scripts/nat-sim/**",
            "server/relay/**",
            "client/daemon/src/relay/**",
            "client/daemon/src/relay.rs",
            "client/daemon/src/udp/**",
            "client/daemon/src/transport/**",
        ),
    },
}


def _matches(path: str, pattern: str) -> bool:
    if pattern.endswith("/**"):
        return path.startswith(pattern[:-3] + "/")
    if "*" in pattern:
        rx = "^" + "".join("[^/]*" if ch == "*" else re.escape(ch) for ch in pattern) + "$"
        return re.fullmatch(rx, path) is not None
    return path == pattern


def _labels(event: Mapping[str, object]) -> list[str]:
    pull_request = event.get("pull_request")
    if not isinstance(pull_request, Mapping):
        return []
    labels = pull_request.get("labels")
    if not isinstance(labels, list):
        return []
    names = []
    for label in labels:
        if isinstance(label, Mapping) and isinstance(label.get("name"), str):
            names.append(label["name"])
    return names


def _pull_request_shas(event: Mapping[str, object]) -> tuple[str | None, str | None]:
    pull_request = event.get("pull_request")
    if not isinstance(pull_request, Mapping):
        return None, None
    base = pull_request.get("base")
    head = pull_request.get("head")
    base_sha = base.get("sha") if isinstance(base, Mapping) else None
    head_sha = head.get("sha") if isinstance(head, Mapping) else None
    if isinstance(base_sha, str) and isinstance(head_sha, str):
        return base_sha, head_sha
    return None, None


def _changed_paths(repo_root: Path, base_sha: str, head_sha: str) -> list[str] | None:
    sha_re = re.compile(r"^[0-9a-f]{40}$")
    if not sha_re.fullmatch(base_sha) or not sha_re.fullmatch(head_sha):
        return None
    merge_base = subprocess.run(
        ["git", "-C", str(repo_root), "merge-base", base_sha, head_sha],
        stdout=subprocess.PIPE, stderr=subprocess.PIPE, check=False,
    )
    if merge_base.returncode != 0:
        return None
    base = merge_base.stdout.decode("ascii", "replace").strip()
    if not sha_re.fullmatch(base):
        return None
    diff = subprocess.run(
        ["git", "-C", str(repo_root), "diff", "--name-only", "-z", "--no-ext-diff", "--no-textconv", base, head_sha, "--"],
        stdout=subprocess.PIPE, stderr=subprocess.PIPE, check=False,
    )
    if diff.returncode != 0:
        return None
    try:
        text = diff.stdout.decode("utf-8")
    except UnicodeDecodeError:
        return None
    if not text:
        return []
    return [item for item in text.split("\x00") if item]


def choose_matrix(
    profile: str,
    event_name: str,
    event: Mapping[str, object],
    repo_root: Path,
    *,
    force_full: bool = False,
) -> tuple[dict[str, object], str, str]:
    """Return (matrix, mode, reason). Any uncertainty selects the full matrix."""
    if profile not in PROFILES:
        raise ValueError(f"unknown matrix profile: {profile}")
    spec = PROFILES[profile]
    full = dict(spec["full"])  # type: ignore[arg-type]
    pr = dict(spec["pr"])  # type: ignore[arg-type]
    if force_full:
        return full, "full", "force_full"
    if event_name != "pull_request":
        return full, "full", f"event={event_name}"
    base_sha, head_sha = _pull_request_shas(event)
    if not base_sha or not head_sha:
        return full, "full", "missing_pull_request_shas"
    paths = _changed_paths(repo_root, base_sha, head_sha)
    if paths is None:
        return full, "full", "git_diff_unavailable"
    high_risk = tuple(spec["high_risk"])  # type: ignore[arg-type]
    risky = sorted({path for path in paths for pattern in high_risk if _matches(path, pattern)})
    if risky:
        return full, "full", f"high_risk_path={risky[0]}"
    return pr, "pr", "pull_request_representative"


def write_github_output(path: Path, matrix: Mapping[str, object], mode: str, reason: str) -> None:
    compressed = json.dumps(matrix, separators=(",", ":"), sort_keys=True)
    with path.open("a", encoding="utf-8") as handle:
        handle.write(f"matrix={compressed}\n")
        handle.write(f"mode={mode}\n")
        handle.write(f"reason={reason}\n")


def main(argv: Sequence[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--profile", required=True, choices=sorted(PROFILES))
    parser.add_argument("--event-name", default=os.environ.get("GITHUB_EVENT_NAME", ""))
    parser.add_argument("--event-path", default=os.environ.get("GITHUB_EVENT_PATH", ""))
    parser.add_argument("--repo-root", type=Path, default=Path("."))
    parser.add_argument("--github-output", type=Path)
    parser.add_argument("--force-full", action="store_true")
    args = parser.parse_args(argv)
    event: Mapping[str, object] = {}
    if args.event_path:
        try:
            raw = json.loads(Path(args.event_path).read_text(encoding="utf-8"))
            if isinstance(raw, Mapping):
                event = raw
        except (OSError, UnicodeError, json.JSONDecodeError):
            event = {}
    matrix, mode, reason = choose_matrix(
        args.profile, args.event_name, event, args.repo_root, force_full=args.force_full
    )
    rendered = {"profile": args.profile, "mode": mode, "reason": reason, "matrix": matrix}
    print(json.dumps(rendered, ensure_ascii=False, sort_keys=True))
    if args.github_output is not None:
        write_github_output(args.github_output, matrix, mode, reason)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
