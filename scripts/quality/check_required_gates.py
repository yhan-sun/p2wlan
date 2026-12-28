#!/usr/bin/env python3
"""Decide whether the required cross-workflow gates passed for one exact commit.

This is the merge-authorization gate. It exists because the previous inline
``github-script`` aggregators could not express the difference between "the
gate passed", "the gate never ran", "the query failed" and "a scheduled run
overwrote a cancelled commit validation", and treated all four as silence.

Rules this module enforces:

* A required gate is bound to the **workflow that owns it** as well as to the
  job name, so a same-named check from an unrelated workflow cannot satisfy it.
* ``push``/``pull_request`` runs are the authoritative evidence for a commit.
  ``schedule``/``workflow_dispatch`` runs of the same workflow may add evidence
  but must never mask an authoritative failure or cancellation.
* Every gate ends in exactly one of ``pass``, ``fail``, ``cancelled``,
  ``skipped``, ``missing``, ``api_error`` or ``pending``. Only ``pass``
  authorizes a merge. ``skipped`` is not success: an unverified skipped job is
  reported separately from failure/cancellation and still blocks.
* Within one run only the explicitly selected ``run_attempt`` is examined.
  Across authoritative runs for the same immutable SHA, any fail, skipped,
  missing/duplicate job or API error blocks even when another run passed;
  conflicting runs are shown in the finding detail. A completed success may
  stand alongside historical cancelled runs (records are never deleted and the
  retained cancelled runs are listed), but a newer pending run is awaited and
  a failure can never be masked by an older success.
* The release candidate gate uses :func:`classify_workflow_gate` with stricter
  evidence than ordinary PR/plan checks (:func:`classify_workflow_check`):
  only exact-SHA ``push`` runs from ``main`` count, and every concrete
  component/matrix job listed in ``RELEASE_REQUIRED_JOBS`` must complete with
  success. Trimmed PR successes, skipped required jobs, partial matrices,
  scheduled/manual runs and non-main pushes cannot satisfy release evidence;
  only explicitly auxiliary/conditional not-applicable jobs may be skipped
  while the workflow conclusion remains success.
* A failed request, an unreadable response, a response missing required fields
  or an unfinished pagination walk produces ``api_error`` -- never success.
  Temporary transport failures can await a complete fresh query within the
  original polling deadline; authentication and malformed responses fail closed.
"""

from __future__ import annotations

import argparse
import errno
import json
import os
import socket
import sys
import time
import urllib.error
import urllib.parse
import urllib.request
from dataclasses import dataclass, field, replace
from enum import Enum
from typing import Iterable, Mapping, Sequence


class GateState(str, Enum):
    PASS = "pass"
    FAIL = "fail"
    CANCELLED = "cancelled"
    SKIPPED = "skipped"
    MISSING = "missing"
    API_ERROR = "api_error"
    PENDING = "pending"

    @property
    def terminal(self) -> bool:
        return self is not GateState.PENDING


TERMINAL_FAILURES = frozenset(
    {"failure", "timed_out", "startup_failure", "action_required", "stale"}
)
AUTHORITATIVE_EVENTS = frozenset({"pull_request", "push"})

# A required job name is only meaningful together with the workflow that
# publishes it. Keeping the pair here means a rename in either place fails
# loudly instead of silently matching an unrelated check.
GATE_WORKFLOWS: Mapping[str, str] = {
    "OpenWrt Packages Required": "OpenWrt Packages",
    "Business MTU Budget Required": "Business MTU Budget Required",
    "Path State Machine Required": "Path State Machine",
    "NAT Topology Required": "NAT Topology Gate",
    "Windows Lifecycle Required": "Windows Lifecycle",
    "Mobile Lifecycle Required": "Mobile Lifecycle",
    "Path Observability Required": "Path Observability",
    "Security Audit Required": "Security Audit",
    "CI Required": "CI",
    "DPLPMTUD Required": "DPLPMTUD Required",
    "Analyze and Test": "Flutter Client",
    "Android arm64 CI test APK": "Flutter Client",
    "iOS Compile": "Flutter Client",
    "Linux x64 Release Bundle": "Flutter Client",
    "macOS Release Apps": "Flutter Client",
    "Windows x64 Release Bundle": "Flutter Client",
    "macOS arm64 test DMG": "Package Test Builds",
    "Android arm64 test APK": "Package Test Builds",
    "Repository Policy Required": "Repository Policy",
}

# Logical classifier check -> (owner workflow, bound job name or None for a
# workflow-wide check). Every component_map check must have an entry so the
# single plan-aware PR gate can evaluate exactly the planned checks.
CHECK_GATES: Mapping[str, tuple[str, str | None]] = {
    "policy": ("Repository Policy", "Repository Policy Required"),
    "workflow_lint": ("Workflow Lint", "Actionlint"),
    "rust": ("CI", "Rust Check"),
    "rust_windows": ("CI", "Rust Check (Windows)"),
    "go": ("CI", "Go Check"),
    "admin_ui": ("CI", "Admin UI"),
    "business_mtu": ("Business MTU Budget Required", "Business MTU Budget Required"),
    "dplpmtud": ("DPLPMTUD Required", "DPLPMTUD Required"),
    "path_state_machine": ("Path State Machine", "Path State Machine Required"),
    "nat_topology": ("NAT Topology Gate", "NAT Topology Required"),
    "path_observability": ("Path Observability", "Path Observability Required"),
    "rekey": ("Rekey Reliability", None),
    "windows_lifecycle": ("Windows Lifecycle", "Windows Lifecycle Required"),
    "mobile_lifecycle": ("Mobile Lifecycle", "Mobile Lifecycle Required"),
    "windows_pid_identity": ("Windows PID Identity", None),
    "subnet_routing": ("Subnet Routing", None),
    "parallel_rooms": ("Parallel Rooms", "Parallel Rooms Required"),
    "room_connectivity": ("Room Connectivity", None),
    "selfhost": ("Self-hosted Server", None),
    "windows_server_bundle": ("Windows Server Candidate", None),
    "openwrt": ("OpenWrt Packages", "OpenWrt Packages Required"),
    "flutter_analyze": ("Flutter Client", "Analyze and Test"),
    "flutter_android": ("Flutter Client", "Android arm64 CI test APK"),
    "flutter_ios": ("Flutter Client", "iOS Compile"),
    "flutter_macos": ("Flutter Client", "macOS Release Apps"),
    "flutter_linux": ("Flutter Client", "Linux x64 Release Bundle"),
    "flutter_windows": ("Flutter Client", "Windows x64 Release Bundle"),
    "package_test": ("Package Test Builds", None),
    "security_deps_rust": ("Security Audit", "Rust advisory license ban and source audit"),
    "security_deps_go": ("Security Audit", "Go vulnerability and module audit"),
    "security_deps_flutter": ("Security Audit", "Flutter dependency source and maintenance audit"),
    "security_release_assets": ("Security Audit", "Published release checksum and plaintext audit"),
    "release_contract": ("Release Post-publish Audit", "Published release audit contract tests"),
}

# Release gate contract: every release requires these workflow identities at the
# exact immutable source SHA. The release workflow calls this script with
# ``--release``; keep the list here as the single shared source of truth.
RELEASE_WORKFLOWS: tuple[str, ...] = (
    "Repository Policy",
    "CI",
    "Flutter Client",
    "Package Test Builds",
    "OpenWrt Packages",
    "Windows Lifecycle",
    "Mobile Lifecycle",
    "Self-hosted Server",
    "Security Audit",
    "NAT Topology Gate",
    "Path State Machine",
    "Path Observability",
    "DPLPMTUD Required",
    "Business MTU Budget Required",
    "Friend Rooms",
    "Parallel Rooms",
    "Room Connectivity",
    "Rekey Reliability",
)

# Release candidates must prove the complete component/matrix set, not just an
# aggregate PR gate.  Job names include GitHub's matrix expansion so a trimmed
# PR run or a partially executed matrix cannot satisfy release evidence.
# Auxiliary/conditional jobs (for example the NAT fail-closed schedule probe or
# workflow plan jobs) are intentionally omitted; require workflow conclusion
# success plus every concrete job listed here.
RELEASE_REQUIRED_JOBS: Mapping[str, tuple[str, ...]] = {
    "Repository Policy": (
        "Repository Policy",
        "Repository Policy Required",
    ),
    "CI": (
        "Rust Check",
        "Rust Check (Windows)",
        "Go Check",
        "Admin UI",
        "CI Required",
    ),
    "Flutter Client": (
        "Analyze and Test",
        "Android arm64 CI test APK",
        "Linux x64 Release Bundle",
        "macOS Release Apps",
        "Windows x64 Release Bundle",
        "iOS Compile",
    ),
    "Package Test Builds": (
        "macOS arm64 test DMG",
        "Android arm64 test APK",
    ),
    "OpenWrt Packages": (
        "OpenWrt 24.10 arm64",
        "OpenWrt 24.10 x64",
        "OpenWrt 25.12 arm64",
        "OpenWrt 25.12 x64",
        "OpenWrt Packages Required",
    ),
    "Windows Lifecycle": (
        "Windows Lifecycle Required",
    ),
    "Mobile Lifecycle": (
        "Flutter mobile lifecycle contracts",
        "Android JVM mobile lifecycle contracts",
        "Rust mobile lifecycle contracts",
        "Android package contract",
        "Mobile Lifecycle Required",
    ),
    "Self-hosted Server": (
        "Native selfhost (ubuntu-22.04)",
        "Native selfhost (windows-latest)",
        "OCI mirror digest and native pull",
        "Docker selfhost and static server compatibility",
    ),
    "Security Audit": (
        "Workflow permissions and credential transport",
        "Rust advisory license ban and source audit",
        "Go vulnerability and module audit",
        "Flutter dependency source and maintenance audit",
        "Published release checksum and plaintext audit",
        "Security Audit Required",
    ),
    "NAT Topology Gate": (
        "macOS cross-process deadline controls",
        "NAT simulator unit tests",
        "Direct cold-start topology",
        "Relay blackhole topology 1/5",
        "Relay blackhole topology 2/5",
        "Relay blackhole topology 3/5",
        "Relay blackhole topology 4/5",
        "Relay blackhole topology 5/5",
        "NAT Topology Required",
    ),
    "Path State Machine": (
        "Path state machine Windows tests",
        "Path State Machine Required",
    ),
    "Path Observability": (
        "Path observability Linux checks",
        "Path observability Windows checks",
        "Flutter CLI contracts",
        "Path Observability Required",
    ),
    "DPLPMTUD Required": (
        "DPLPMTUD contract and evidence tests",
        "DPLPMTUD Linux checks",
        "DPLPMTUD acceptance (blackhole)",
        "DPLPMTUD acceptance (base-confirmation)",
        "DPLPMTUD acceptance (downward-1392-to-1280)",
        "DPLPMTUD acceptance (below-base-1392-to-1100)",
        "DPLPMTUD acceptance (cancel-close-budget)",
        "DPLPMTUD acceptance (budget-revision-aba)",
        "DPLPMTUD acceptance (local-emsgsize)",
        "DPLPMTUD acceptance (worker-leak)",
        "DPLPMTUD live dataplane evidence",
        "DPLPMTUD Windows tests",
        "DPLPMTUD evidence aggregate",
        "DPLPMTUD Required",
    ),
    "Business MTU Budget Required": (
        "Business MTU Linux validation",
        "Business MTU production path 1/5",
        "Business MTU production path 2/5",
        "Business MTU production path 3/5",
        "Business MTU production path 4/5",
        "Business MTU production path 5/5",
        "Business MTU Windows validation",
        "Business MTU Budget Required",
    ),
    "Friend Rooms": (
        "Room server race and vet",
    ),
    "Parallel Rooms": (
        "Parallel room lifecycle (ubuntu-latest)",
        "Parallel room lifecycle (windows-latest)",
        "Parallel room lifecycle (macos-latest)",
        "Parallel rooms real TUN (Linux)",
        "Parallel Rooms Required",
    ),
    "Room Connectivity": (
        "Room ICMP firewall (Windows)",
        "Room data and identity regressions",
    ),
    "Rekey Reliability": (
        "Rekey Regression (ubuntu-latest)",
        "Rekey Regression (macos-latest)",
    ),
}

# Release evidence is accepted only from the main push validation event.
RELEASE_AUTHORITATIVE_EVENTS: frozenset[str] = frozenset({"push"})
RELEASE_TRUSTED_BRANCH = "main"

# Controlled label-triggered full-matrix entry (ci-full.yml).  Its reusable
# workflow call jobs appear in the GitHub API as "<caller_job_id> / <job name>";
# plan-mode ci:full reconciliation requires every concrete full-matrix job.
FULL_ENTRY_WORKFLOW = "CI Full Verification"
FULL_ENTRY_CALLS: Mapping[str, str] = {
    "business-mtu": "Business MTU Budget Required",
    "dplpmtud": "DPLPMTUD Required",
    "nat-topology": "NAT Topology Gate",
    "openwrt-full": "OpenWrt Packages",
    "rekey": "Rekey Reliability",
}
FULL_ENTRY_CHECKS: frozenset[str] = frozenset({
    "business_mtu", "dplpmtud", "nat_topology", "openwrt", "rekey",
})

# States that block regardless of any passing run for the same SHA.
_BLOCKING_PRIORITY: tuple[GateState, ...] = (
    GateState.FAIL,
    GateState.API_ERROR,
    GateState.MISSING,
    GateState.SKIPPED,
)


class GateRequestError(RuntimeError):
    """The query could not be completed; the caller must not read this as success."""


class GateTransientRequestError(GateRequestError):
    """Temporary metadata transport failure; no result may authorize a merge."""


class GateDeadlineError(GateRequestError):
    """The global command deadline was reached while querying metadata."""


def _transient_transport(error: Exception) -> bool:
    if isinstance(error, urllib.error.HTTPError):
        return error.code in {429, 500, 502, 503, 504}
    reason = error.reason if isinstance(error, urllib.error.URLError) else error
    return isinstance(reason, TimeoutError) or (
        isinstance(reason, OSError)
        and reason.errno in {errno.ETIMEDOUT, errno.ECONNRESET, errno.ECONNABORTED,
                             errno.ECONNREFUSED, errno.ENETUNREACH, errno.EHOSTUNREACH,
                             socket.EAI_AGAIN}
    )


class GateVisibilityError(GateRequestError):
    """A known authoritative run set is temporarily absent from current metadata."""


@dataclass(frozen=True)
class JobResult:
    name: str
    status: str
    conclusion: str | None


@dataclass(frozen=True)
class WorkflowRun:
    run_id: int
    workflow_name: str
    event: str
    head_sha: str
    status: str
    conclusion: str | None
    run_attempt: int
    created_at: str
    jobs: tuple[JobResult, ...] = ()
    head_branch: str | None = None

    @property
    def authoritative(self) -> bool:
        return self.event in AUTHORITATIVE_EVENTS

    def sort_key(self) -> tuple[str, int]:
        return (self.created_at or "", self.run_id)


@dataclass
class GateFinding:
    job_name: str
    workflow_name: str
    state: GateState
    detail: str

    def render(self) -> str:
        return f"{self.job_name}: {self.state.value} ({self.detail})"


def _job_state(job: JobResult) -> GateState:
    if job.status != "completed":
        return GateState.PENDING
    if job.conclusion == "success":
        return GateState.PASS
    if job.conclusion == "cancelled":
        return GateState.CANCELLED
    if job.conclusion in TERMINAL_FAILURES:
        return GateState.FAIL
    if job.conclusion == "skipped":
        return GateState.SKIPPED
    if job.conclusion is None:
        return GateState.PENDING
    return GateState.FAIL


def _run_state(run: WorkflowRun, job_name: str) -> tuple[GateState, str]:
    jobs = [job for job in run.jobs if job.name == job_name]
    attempt = f"attempt={run.run_attempt}"
    if len(jobs) > 1:
        # GitHub does not normally repeat a job name inside one run; if it does,
        # fail closed rather than choosing one of the duplicates.
        return GateState.API_ERROR, f"run {run.run_id} reports {len(jobs)} jobs named {job_name!r}"
    if not jobs:
        if run.status == "completed":
            if run.conclusion == "cancelled":
                return GateState.CANCELLED, f"run {run.run_id} {run.event} {attempt} was cancelled before publishing the job"
            return GateState.MISSING, f"run {run.run_id} {run.event} {attempt} has no job {job_name!r}"
        return GateState.PENDING, f"run {run.run_id} {run.event} {attempt} has not published the job yet"
    job = jobs[0]
    state = _job_state(job)
    job_detail = f"run {run.run_id} {run.event} {attempt} job {job.status}/{job.conclusion or 'pending'}"
    # A failed gate job always wins, even when another job cancelled the run.
    if state is GateState.FAIL:
        return state, job_detail
    if run.status == "completed":
        if run.conclusion == "cancelled":
            return GateState.CANCELLED, f"run {run.run_id} {run.event} {attempt} was cancelled; {job_detail}"
        if run.conclusion in TERMINAL_FAILURES:
            # The workflow failed even though this job succeeded: fail closed.
            return GateState.FAIL, f"run {run.run_id} {run.event} {attempt} failed; {job_detail}"
    return state, job_detail


def _required_jobs_run_state(
    run: WorkflowRun,
    required_names: tuple[str, ...],
    *,
    context: str,
) -> tuple[GateState, str]:
    """Require complete concrete component/matrix jobs plus workflow success."""
    attempt = f"run {run.run_id} {run.event} attempt={run.run_attempt}"
    jobs = list(run.jobs)
    by_name: dict[str, list[JobResult]] = {}
    for job in jobs:
        by_name.setdefault(job.name, []).append(job)
    if run.status != "completed":
        for name in required_names:
            for job in by_name.get(name, ()):
                if _job_state(job) is GateState.FAIL:
                    return GateState.FAIL, f"{attempt} {context} required job {name!r} already failed while in flight"
        return GateState.PENDING, f"{attempt} is {run.status}"
    if run.conclusion == "cancelled":
        for name in required_names:
            if any(_job_state(job) is GateState.FAIL for job in by_name.get(name, ())):
                return GateState.FAIL, f"{attempt} was cancelled after {context} required job {name!r} failed"
        return GateState.CANCELLED, f"{attempt} was cancelled"
    if run.conclusion == "skipped":
        return GateState.SKIPPED, f"{attempt} workflow conclusion skipped"
    if run.conclusion in TERMINAL_FAILURES:
        return GateState.FAIL, f"{attempt} workflow conclusion {run.conclusion}"
    if run.conclusion != "success":
        return GateState.PENDING, f"{attempt} workflow conclusion {run.conclusion or 'pending'}"
    if not jobs:
        return GateState.API_ERROR, f"{attempt} completed successfully but published no jobs"
    if len({job.name for job in jobs}) != len(jobs):
        return GateState.API_ERROR, f"{attempt} reports duplicate job names"
    states: list[tuple[GateState, str]] = []
    for name in required_names:
        matches = by_name.get(name, [])
        if not matches:
            states.append((GateState.MISSING, f"{attempt} missing {context} required job {name!r}"))
            continue
        job = matches[0]
        state = _job_state(job)
        detail = f"{attempt} {context} required job {name!r} is {job.status}/{job.conclusion or 'pending'}"
        if state is not GateState.PASS:
            states.append((state, detail))
    for severity in _BLOCKING_PRIORITY:
        for state, detail in states:
            if state is severity:
                return severity, detail
    for state, detail in states:
        if state is GateState.PENDING:
            return GateState.PENDING, detail
        if state is not GateState.PASS:
            return state, detail
    return (
        GateState.PASS,
        f"{attempt} workflow success and all {len(required_names)} {context} required job(s) passed",
    )


def _release_workflow_run_state(run: WorkflowRun, workflow_name: str) -> tuple[GateState, str]:
    """Classify one run as complete release-candidate evidence.

    Ordinary PR runs may legitimately skip components that the path classifier
    did not select.  Release evidence must instead prove every concrete
    component/matrix job in RELEASE_REQUIRED_JOBS executed successfully.  Other
    auxiliary jobs may be skipped without blocking.
    """
    required = RELEASE_REQUIRED_JOBS.get(workflow_name)
    if required is None:
        return GateState.API_ERROR, f"{workflow_name!r} has no release requirement definition"
    return _required_jobs_run_state(
        run, required, context=f"release {workflow_name!r}"
    )


def _full_entry_required_names(workflow_name: str) -> tuple[str, tuple[str, ...]] | None:
    caller = next(
        (job_id for job_id, owner in FULL_ENTRY_CALLS.items() if owner == workflow_name),
        None,
    )
    if caller is None:
        return None
    required = tuple(
        f"{caller} / {name}" for name in RELEASE_REQUIRED_JOBS.get(workflow_name, ())
    )
    if not required:
        return None
    return caller, required


def _full_entry_is_skipped_non_entry_noise(run: WorkflowRun, workflow_name: str) -> bool:
    """Ignore an all-skipped workflow run that never invoked the reusable workflows.

    ``ci-full.yml`` triggers on labeled/unlabeled/synchronize/reopened even when
    ``ci:full`` is absent or unchanged; all caller jobs then skip and GitHub
    reports a completed ``skipped`` run with only caller jobs (or no jobs).
    Those runs are event noise, not full-matrix evidence, and must neither block
    nor turn a valid same-SHA full-entry run into PENDING. If the reusable
    workflow actually ran, its ``<caller> / <job>`` names exist (even skipped)
    and the run remains fail-closed evidence.
    """
    if run.status != "completed" or run.conclusion != "skipped":
        return False
    resolved = _full_entry_required_names(workflow_name)
    if resolved is None:
        return False
    caller, required = resolved
    required_set = set(required)
    prefix = f"{caller} / "
    for job in run.jobs:
        if job.name in required_set or job.name.startswith(prefix):
            return False
    return True


def _full_entry_run_has_called_jobs(run: WorkflowRun) -> bool:
    prefixes = tuple(f"{caller} / " for caller in FULL_ENTRY_CALLS)
    return any(job.name.startswith(prefixes) for job in run.jobs)


def _full_entry_run_is_noise(run: WorkflowRun) -> bool:
    owners = set(FULL_ENTRY_CALLS.values())
    return all(
        _full_entry_is_skipped_non_entry_noise(run, owner) for owner in owners
    )


FULL_ENTRY_GUARD_JOB_NAMES = frozenset({"Guard full request for SHA", "request-guard"})


def _full_entry_run_complete_success(run: WorkflowRun) -> bool:
    """True only when every concrete full-matrix owner requirement passes."""
    if run.status != "completed" or run.conclusion != "success":
        return False
    owners = set(FULL_ENTRY_CALLS.values())
    for owner in owners:
        state, _detail = _full_entry_run_state(run, owner)
        if state is not GateState.PASS:
            return False
    return True


def _full_entry_run_is_verified_dedup_skip(run: WorkflowRun) -> bool:
    """Prove the request guard intentionally skipped all heavy matrices.

    Shape: completed workflow success with exactly the guard job successful,
    every caller job present and skipped, and no ``<caller> / <job>`` called
    reusable jobs (those would mean the matrix actually ran).  This proof is
    only usable for reuse when a same-SHA complete successful matrix run also
    exists; missing/failed/cancelled/actually-called-skipped runs stay blocking.
    """
    if run.status != "completed" or run.conclusion != "success":
        return False
    callers = set(FULL_ENTRY_CALLS)
    seen_callers: set[str] = set()
    guard_success = False
    for job in run.jobs:
        if job.name in FULL_ENTRY_GUARD_JOB_NAMES:
            if job.status != "completed" or job.conclusion != "success" or guard_success:
                return False
            guard_success = True
            continue
        if job.name in callers:
            if job.status != "completed" or job.conclusion != "skipped":
                return False
            seen_callers.add(job.name)
            continue
        # Any called reusable job (including skipped/failed) or unexpected job
        # means this is not a pure dedup guard skip.
        return False
    return guard_success and seen_callers == callers


def _detect_full_request(runs: Sequence[WorkflowRun], head_sha: str | None) -> tuple[str, str]:
    """Detect SHA-bound explicit full-request evidence from controlled entry runs.

    Returns (state, detail):
    - requested: a non-noise CI Full Verification run exists for this exact SHA
      (completed non-skipped/noise or in-flight with called jobs);
    - pending: an in-flight entry run exists but has not published called jobs
      yet, so request/noise cannot be distinguished safely;
    - none: no entry run for this SHA, or only all-skipped non-entry noise.
    Old-SHA runs never match because head_sha is filtered exactly.
    """
    eligible = [
        run for run in runs
        if run.workflow_name == FULL_ENTRY_WORKFLOW
        and run.event == "pull_request"
        and (head_sha is None or run.head_sha == head_sha)
    ]
    if not eligible:
        return "none", f"no {FULL_ENTRY_WORKFLOW!r} request run at {head_sha}"
    requested: list[WorkflowRun] = []
    unknown: list[WorkflowRun] = []
    for run in eligible:
        if run.status == "completed":
            if not _full_entry_run_is_noise(run):
                requested.append(run)
        elif _full_entry_run_has_called_jobs(run):
            requested.append(run)
        else:
            unknown.append(run)
    if requested:
        run = requested[0]
        return "requested", (
            f"full request evidence at {head_sha}: run {run.run_id} "
            f"{run.status}/{run.conclusion or 'pending'}"
        )
    if unknown:
        run = unknown[0]
        return "pending", (
            f"full request detection pending at {head_sha}: run {run.run_id} "
            f"is {run.status} without called jobs yet"
        )
    return "none", f"no explicit full request evidence at {head_sha}"


def _full_entry_run_state(run: WorkflowRun, workflow_name: str) -> tuple[GateState, str]:
    resolved = _full_entry_required_names(workflow_name)
    if resolved is None:
        return GateState.API_ERROR, f"{workflow_name!r} has no controlled full verification entry job"
    _caller, required = resolved
    return _required_jobs_run_state(
        run, required, context=f"full verification {workflow_name!r}"
    )

def _workflow_run_state(run: WorkflowRun, workflow_name: str) -> tuple[GateState, str]:
    """Classify one run for ordinary PR/plan workflow checks.

    Job-bound checks use their aggregate gate; un-bound workflow checks require
    every published job in the run to pass.  Release validation uses
    ``_release_workflow_run_state`` instead.
    """
    attempt = f"run {run.run_id} attempt={run.run_attempt}"
    bound_gates = [gate for gate, owner in GATE_WORKFLOWS.items() if owner == workflow_name]
    if run.status != "completed":
        if bound_gates:
            states = [_run_state(run, gate)[0] for gate in bound_gates]
            if any(state is GateState.FAIL for state in states):
                return GateState.FAIL, f"{attempt} has a failed component gate while in flight"
        return GateState.PENDING, f"{attempt} is {run.status}"
    if bound_gates:
        states: list[tuple[GateState, str]] = [(state, detail) for state, detail in (_run_state(run, gate) for gate in bound_gates)]
        for severity in _BLOCKING_PRIORITY:
            for state, detail in states:
                if state is severity:
                    return severity, f"{attempt} component gate {detail}"
        if run.conclusion == "cancelled":
            return GateState.CANCELLED, f"{attempt} was cancelled"
        if run.conclusion in TERMINAL_FAILURES:
            return GateState.FAIL, f"{attempt} workflow conclusion {run.conclusion}"
        if run.conclusion != "success":
            return GateState.PENDING if run.conclusion is None else GateState.FAIL, f"{attempt} workflow conclusion {run.conclusion or 'pending'}"
        for state in (s for s, _ in states):
            if state is GateState.PENDING:
                return GateState.PENDING, f"{attempt} has an unfinished component gate"
            if state is not GateState.PASS:
                return state, f"{attempt} has component gate state {state.value}"
        return GateState.PASS, f"{attempt} workflow success and {len(bound_gates)} component gate(s) passed"

    jobs = list(run.jobs)
    if run.conclusion == "cancelled":
        for job in jobs:
            if _job_state(job) is GateState.FAIL:
                return GateState.FAIL, f"{attempt} was cancelled with a failed job {job.name!r}"
        return GateState.CANCELLED, f"{attempt} was cancelled"
    if run.conclusion in TERMINAL_FAILURES:
        return GateState.FAIL, f"{attempt} workflow conclusion {run.conclusion}"
    if run.conclusion != "success":
        return GateState.PENDING if run.conclusion is None else GateState.FAIL, f"{attempt} workflow conclusion {run.conclusion or 'pending'}"
    if not jobs:
        return GateState.API_ERROR, f"{attempt} completed successfully but published no jobs"
    if len({job.name for job in jobs}) != len(jobs):
        return GateState.API_ERROR, f"{attempt} reports duplicate job names"
    for job in jobs:
        state = _job_state(job)
        if state is not GateState.PASS:
            return state, f"{attempt} job {job.name!r} is {job.status}/{job.conclusion or 'pending'}"
    return GateState.PASS, f"{attempt} workflow success and all {len(jobs)} job(s) passed"

def _aggregate_run_states(
    gate_name: str,
    workflow_name: str,
    evaluated: Sequence[tuple[GateState, str, WorkflowRun]],
    provenance: str,
) -> GateFinding:
    """Aggregate all authoritative run states for one gate/workflow identity.

    ``evaluated`` is ordered newest-first by ``WorkflowRun.sort_key``.
    """
    retained = [
        f"run {run.run_id} {run.event} attempt={run.run_attempt} {state.value}"
        for state, _detail, run in evaluated
        if state is not GateState.PASS
    ]
    retained_detail = ""
    if retained:
        shown = ", ".join(retained[:4])
        if len(retained) > 4:
            shown += f", +{len(retained) - 4} more"
        retained_detail = f"; retained non-pass runs: {shown}"

    for severity in _BLOCKING_PRIORITY:
        matches = [item for item in evaluated if item[0] is severity]
        if matches:
            _state, detail, _run = matches[0]
            passes = [
                f"run {run.run_id} {run.event} attempt={run.run_attempt} pass"
                for state, _d, run in evaluated
                if state is GateState.PASS
            ]
            conflict_detail = ""
            if passes:
                shown_passes = ", ".join(passes[:4])
                if len(passes) > 4:
                    shown_passes += f", +{len(passes) - 4} more"
                conflict_detail = f"; conflicting passing runs present: {shown_passes}"
            return GateFinding(
                gate_name,
                workflow_name,
                severity,
                f"{provenance}; {detail}{retained_detail}{conflict_detail}",
            )

    passes = [item for item in evaluated if item[0] is GateState.PASS]
    newest_state, newest_detail, newest_run = evaluated[0]
    if newest_state is GateState.PENDING:
        return GateFinding(gate_name, workflow_name, GateState.PENDING, f"{provenance}; {newest_detail}{retained_detail}")
    if newest_state is GateState.PASS:
        return GateFinding(gate_name, workflow_name, GateState.PASS, f"{provenance}; {newest_detail}{retained_detail}")
    # Newest run is cancelled. Historical cancelled attempts never delete
    # records and never mask a completed authoritative success for the same
    # immutable SHA; only when no completed success exists does cancellation block.
    if passes:
        _state, detail, _run = passes[0]
        return GateFinding(gate_name, workflow_name, GateState.PASS, f"{provenance}; {detail}{retained_detail}")
    return GateFinding(gate_name, workflow_name, GateState.CANCELLED, f"{provenance}; {newest_detail}{retained_detail}")


def classify_gate(
    job_name: str, runs: Sequence[WorkflowRun], *, head_sha: str | None = None
) -> GateFinding:
    """Classify one required gate from the runs observed for the target commit."""
    workflow_name = GATE_WORKFLOWS.get(job_name)
    if workflow_name is None:
        return GateFinding(job_name, "<unknown>", GateState.API_ERROR, "no workflow is bound to this gate name")
    return _classify_job_gate(job_name, workflow_name, runs, head_sha=head_sha)


DRAFT_DEFERRAL_MARKER = "Draft deferral marker"
PACKAGE_TEST_DRAFT_DEFERRAL_MARKER = "Package Test Draft deferral marker"
DRAFT_DEFERRED_JOBS: Mapping[str, frozenset[str]] = {
    "Flutter Client": frozenset({
        "Android arm64 CI test APK",
        "iOS Compile",
        "Linux x64 Release Bundle",
        "macOS Release Apps",
        "Windows x64 Release Bundle",
    }),
}

# Workflow-level checks with no single bound job (package_test): the proof must
# include every concrete deferred build job skipped plus a successful Draft
# marker. Ignoring such a run never creates PASS evidence; without another
# complete successful run the candidate set empties and MISSING blocks.
DRAFT_DEFERRED_WORKFLOW_JOBS: Mapping[str, frozenset[str]] = {
    "Package Test Builds": frozenset({
        "macOS arm64 test DMG",
        "Android arm64 test APK",
    }),
}


def _marker_job_success(run: WorkflowRun, marker_name: str) -> bool:
    matches = [job for job in run.jobs if job.name == marker_name]
    return (
        len(matches) == 1
        and matches[0].status == "completed"
        and matches[0].conclusion == "success"
    )


def _is_verified_draft_deferral_skip(
    run: WorkflowRun, workflow_name: str, job_name: str
) -> bool:
    return (
        job_name in DRAFT_DEFERRED_JOBS.get(workflow_name, frozenset())
        and _marker_job_success(run, DRAFT_DEFERRAL_MARKER)
    )


def _is_verified_draft_deferred_workflow_run(
    run: WorkflowRun, workflow_name: str
) -> bool:
    expected = DRAFT_DEFERRED_WORKFLOW_JOBS.get(workflow_name)
    if expected is None:
        return False
    if run.status != "completed" or run.conclusion != "success":
        return False
    if not _marker_job_success(run, PACKAGE_TEST_DRAFT_DEFERRAL_MARKER):
        return False
    seen: set[str] = set()
    for job in run.jobs:
        if job.name == PACKAGE_TEST_DRAFT_DEFERRAL_MARKER:
            continue
        if job.name not in expected or job.name in seen:
            return False
        if job.status != "completed" or job.conclusion != "skipped":
            return False
        seen.add(job.name)
    return seen == set(expected)


def _append_verified_skip_warnings(
    finding: GateFinding, ignored_draft: Sequence[WorkflowRun]
) -> GateFinding:
    if not ignored_draft:
        return finding
    shown = ", ".join(f"run {run.run_id}" for run in ignored_draft[:4])
    if len(ignored_draft) > 4:
        shown += f", +{len(ignored_draft) - 4} more"
    return GateFinding(
        finding.job_name, finding.workflow_name, finding.state,
        f"{finding.detail}; ignored verified Draft-deferred skipped runs: {shown}",
    )


def _classify_job_gate(
    job_name: str,
    workflow_name: str,
    runs: Sequence[WorkflowRun],
    *,
    head_sha: str | None = None,
) -> GateFinding:
    candidates = [
        run
        for run in runs
        if run.workflow_name == workflow_name and (head_sha is None or run.head_sha == head_sha)
    ]
    if not candidates:
        return GateFinding(
            job_name,
            workflow_name,
            GateState.MISSING,
            f"no {workflow_name!r} run observed for {head_sha}",
        )

    authoritative = [run for run in candidates if run.authoritative]
    # A scheduled or manually dispatched run may only be consulted when the
    # commit has no authoritative validation at all.
    source = authoritative if authoritative else candidates
    provenance = "authoritative" if authoritative else f"{source[0].event}-only"
    evaluated = []
    ignored_draft: list[WorkflowRun] = []
    for run in source:
        state, detail = _run_state(run, job_name)
        if state is GateState.SKIPPED:
            # Only a skipped job inside a run carrying the successful Draft
            # deferral marker and on the explicit platform allow-list is
            # removed from evidence. A skipped run alone never becomes PASS:
            # if no other evidence remains, candidate list empties and
            # MISSING blocks. Ready never skips Analyze and Test, so there is
            # no Ready-skip reuse exception.
            if _is_verified_draft_deferral_skip(run, workflow_name, job_name):
                ignored_draft.append(run)
                continue
        evaluated.append((state, detail, run))
    if not evaluated:
        detail = (
            f"no authoritative non-skipped {workflow_name!r} run for {head_sha} "
            "after verified Draft-deferred skip filtering"
        )
        finding = GateFinding(job_name, workflow_name, GateState.MISSING, detail)
        return _append_verified_skip_warnings(finding, ignored_draft)
    evaluated.sort(key=lambda item: item[2].sort_key(), reverse=True)
    finding = _aggregate_run_states(job_name, workflow_name, evaluated, provenance)
    return _append_verified_skip_warnings(finding, ignored_draft)


def classify_workflow_check(
    workflow_name: str, runs: Sequence[WorkflowRun], *, head_sha: str | None = None
) -> GateFinding:
    """Ordinary PR/plan workflow check (pull_request or push evidence)."""
    candidates = [
        run
        for run in runs
        if run.workflow_name == workflow_name and (head_sha is None or run.head_sha == head_sha)
    ]
    authoritative = [run for run in candidates if run.authoritative]
    if not authoritative:
        detail = f"no authoritative push/pull_request run observed for {head_sha}"
        if candidates:
            detail += f" ({len(candidates)} non-authoritative run(s) ignored)"
        return GateFinding(workflow_name, workflow_name, GateState.MISSING, detail)
    evaluated = []
    ignored_draft: list[WorkflowRun] = []
    for run in authoritative:
        state, detail = _workflow_run_state(run, workflow_name)
        if state is GateState.SKIPPED and _is_verified_draft_deferred_workflow_run(
            run, workflow_name
        ):
            ignored_draft.append(run)
            continue
        evaluated.append((state, detail, run))
    if not evaluated:
        detail = (
            f"no authoritative non-skipped {workflow_name!r} run for {head_sha} "
            "after verified Draft-deferred skip filtering"
        )
        finding = GateFinding(workflow_name, workflow_name, GateState.MISSING, detail)
        return _append_verified_skip_warnings(finding, ignored_draft)
    evaluated.sort(key=lambda item: item[2].sort_key(), reverse=True)
    finding = _aggregate_run_states(workflow_name, workflow_name, evaluated, "authoritative")
    return _append_verified_skip_warnings(finding, ignored_draft)


def classify_workflow_gate(
    workflow_name: str, runs: Sequence[WorkflowRun], *, head_sha: str | None = None
) -> GateFinding:
    """Release-candidate workflow gate.

    Only trusted main ``push`` runs at the exact SHA count, and every concrete
    component/matrix job in RELEASE_REQUIRED_JOBS must have executed and passed.
    Trimmed PR runs, manual/scheduled runs, partial matrices and stale/partial
    success evidence can never satisfy release validation.
    """
    candidates = [
        run
        for run in runs
        if run.workflow_name == workflow_name and (head_sha is None or run.head_sha == head_sha)
    ]
    push_candidates = [
        run for run in candidates if run.event in RELEASE_AUTHORITATIVE_EVENTS
    ]
    invalid_branch = [
        run for run in push_candidates
        if not isinstance(run.head_branch, str)
        or not run.head_branch
        or run.head_branch.strip() != run.head_branch
    ]
    if invalid_branch:
        return GateFinding(
            workflow_name,
            workflow_name,
            GateState.API_ERROR,
            f"push run for {head_sha} has missing, empty or invalid head_branch metadata; "
            "release evidence requires explicit main branch identity",
        )
    authoritative = [
        run for run in push_candidates if run.head_branch == RELEASE_TRUSTED_BRANCH
    ]
    if not authoritative:
        detail = f"no authoritative push run from {RELEASE_TRUSTED_BRANCH} observed for {head_sha}"
        if candidates:
            detail += f" ({len(candidates)} non-authoritative or non-main run(s) ignored)"
        return GateFinding(workflow_name, workflow_name, GateState.MISSING, detail)
    evaluated = sorted(
        ((*_release_workflow_run_state(run, workflow_name), run) for run in authoritative),
        key=lambda item: item[2].sort_key(),
        reverse=True,
    )
    return _aggregate_run_states(workflow_name, workflow_name, evaluated, "push-authoritative")


def classify_full_entry_matrix(
    check_name: str,
    owner_workflow: str,
    runs: Sequence[WorkflowRun],
    *,
    head_sha: str | None = None,
) -> GateFinding:
    """Classify a full-matrix check from the controlled ci:full entry run."""
    eligible = [
        run for run in runs
        if run.workflow_name == FULL_ENTRY_WORKFLOW
        and run.event == "pull_request"
        and (head_sha is None or run.head_sha == head_sha)
    ]
    complete_success = [run for run in eligible if _full_entry_run_complete_success(run)]
    ignored: list[WorkflowRun] = []
    ignored_dedup: list[WorkflowRun] = []
    candidates: list[WorkflowRun] = []
    for run in eligible:
        if _full_entry_is_skipped_non_entry_noise(run, owner_workflow):
            ignored.append(run)
            continue
        if complete_success and _full_entry_run_is_verified_dedup_skip(run):
            ignored_dedup.append(run)
            continue
        candidates.append(run)
    if not candidates:
        detail = f"no authoritative pull_request {FULL_ENTRY_WORKFLOW!r} run observed for {head_sha}"
        if ignored:
            detail += f"; ignored {len(ignored)} all-skipped non-entry run(s): " + ", ".join(
                f"run {run.run_id}" for run in ignored[:4]
            )
        if ignored_dedup:
            detail += f"; ignored {len(ignored_dedup)} verified dedup run(s): " + ", ".join(
                f"run {run.run_id}" for run in ignored_dedup[:4]
            )
        return GateFinding(check_name, owner_workflow, GateState.MISSING, detail)
    evaluated = sorted(
        ((*_full_entry_run_state(run, owner_workflow), run) for run in candidates),
        key=lambda item: item[2].sort_key(),
        reverse=True,
    )
    finding = _aggregate_run_states(check_name, owner_workflow, evaluated, "full-entry")
    if ignored or ignored_dedup:
        extra = []
        if ignored:
            shown = ", ".join(f"run {run.run_id}" for run in ignored[:4])
            if len(ignored) > 4:
                shown += f", +{len(ignored) - 4} more"
            extra.append(f"ignored all-skipped non-entry runs: {shown}")
        if ignored_dedup:
            shown = ", ".join(f"run {run.run_id}" for run in ignored_dedup[:4])
            if len(ignored_dedup) > 4:
                shown += f", +{len(ignored_dedup) - 4} more"
            extra.append(f"ignored verified dedup runs: {shown}")
        finding = GateFinding(
            finding.job_name,
            finding.workflow_name,
            finding.state,
            f"{finding.detail}; " + "; ".join(extra),
        )
    return finding


def classify_check(
    check_name: str,
    runs: Sequence[WorkflowRun],
    *,
    head_sha: str | None = None,
    full_matrix: bool = False,
) -> GateFinding:
    """Classify one logical classifier check through its owning workflow gate."""
    spec = CHECK_GATES.get(check_name)
    if spec is None:
        return GateFinding(
            check_name, "<unknown>", GateState.API_ERROR,
            "no workflow gate is bound to this classifier check",
        )
    workflow_name, job_name = spec
    if full_matrix and check_name in FULL_ENTRY_CHECKS:
        return classify_full_entry_matrix(
            check_name, workflow_name, runs, head_sha=head_sha
        )
    if job_name is not None:
        finding = _classify_job_gate(job_name, workflow_name, runs, head_sha=head_sha)
        return GateFinding(check_name, workflow_name, finding.state, finding.detail)
    finding = classify_workflow_check(workflow_name, runs, head_sha=head_sha)
    return GateFinding(check_name, workflow_name, finding.state, finding.detail)


def evaluate(
    gates: Iterable[str], runs: Sequence[WorkflowRun], *, head_sha: str | None = None
) -> list[GateFinding]:
    return [classify_gate(name, runs, head_sha=head_sha) for name in gates]


def blocking_findings(findings: Sequence[GateFinding]) -> list[GateFinding]:
    """Gates that already failed; a pass and a pending gate are not blockers.

    Only a terminal non-pass state stops the wait. Treating a pass as a blocker
    would abort on the first gate that finishes instead of waiting for the rest.
    """
    return [
        finding
        for finding in findings
        if finding.state not in (GateState.PENDING, GateState.PASS)
    ]


def authorized(findings: Sequence[GateFinding]) -> bool:
    """Only a fully terminal, fully passing set of gates authorizes a merge."""
    return bool(findings) and all(finding.state is GateState.PASS for finding in findings)


# --------------------------------------------------------------------------
# GitHub API access
# --------------------------------------------------------------------------

MAX_PAGES = 20  # 20 * 100 = 2000 runs/jobs; more than any real commit produces.


class GitHubClient:
    def __init__(
        self,
        repo: str,
        token: str,
        *,
        api: str = "https://api.github.com",
        retries: int = 3,
        deadline: float | None = None,
    ):
        self.repo = repo
        self.token = token
        self.api = api.rstrip("/")
        self.retries = retries
        self.deadline = deadline
        self._job_cache: dict[tuple[int, int], tuple[JobResult, ...]] = {}
        self._visibility_scope: tuple[str, frozenset[str] | None] | None = None
        self._observed_run_keys: frozenset[tuple[int, str, str]] = frozenset()

    def _remaining_budget(self) -> float | None:
        deadline = getattr(self, "deadline", None)
        if deadline is None:
            return None
        return deadline - time.monotonic()

    def _paginate(self, path: str, key: str, params: Mapping[str, str]) -> list[dict]:
        items: list[dict] = []
        page = 1
        while True:
            remaining = self._remaining_budget()
            if remaining is not None and remaining <= 0:
                raise GateDeadlineError(f"deadline reached before GET {path} page {page}")
            query = dict(params, per_page="100", page=str(page))
            url = f"{self.api}{path}?{urllib.parse.urlencode(query)}"
            request = urllib.request.Request(
                url,
                headers={
                    "Authorization": f"Bearer {self.token}",
                    "Accept": "application/vnd.github+json",
                    "X-GitHub-Api-Version": "2022-11-28",
                    "User-Agent": "p2wlan-required-gates",
                },
            )
            last_error: Exception | None = None
            payload = None
            succeeded = False
            for attempt in range(self.retries):
                remaining = self._remaining_budget()
                if remaining is not None and remaining <= 0:
                    raise GateDeadlineError(
                        f"deadline reached before GET {path} page {page} attempt {attempt + 1}"
                    )
                request_timeout = 30 if remaining is None else min(30.0, remaining)
                try:
                    with urllib.request.urlopen(request, timeout=request_timeout) as response:
                        payload = json.loads(response.read().decode("utf-8"))
                    succeeded = True
                    break
                except (urllib.error.URLError, urllib.error.HTTPError, TimeoutError, json.JSONDecodeError) as error:
                    last_error = error
                    if not _transient_transport(error):
                        raise GateRequestError(
                            f"GET {path} page {page} failed with permanent error: {error}"
                        ) from error
                    if isinstance(error, urllib.error.HTTPError) and error.code == 429:
                        # A secondary rate limit is temporary, but hammering it
                        # with inner retries only burns the remaining API budget.
                        # Defer to the caller's bounded poll wait instead.
                        remaining = self._remaining_budget()
                        if remaining is not None and remaining <= 0:
                            raise GateDeadlineError(
                                f"deadline reached after HTTP 429 on GET {path} page {page}"
                            ) from error
                        raise GateTransientRequestError(
                            f"GET {path} page {page} rate limited (HTTP 429): {error}"
                        ) from error
                    if attempt + 1 < self.retries:
                        delay = 2 * (attempt + 1)
                        remaining = self._remaining_budget()
                        if remaining is not None:
                            if remaining <= 0:
                                raise GateDeadlineError(
                                    f"deadline reached during GET {path} page {page} retry"
                                ) from error
                            if remaining <= delay:
                                raise GateDeadlineError(
                                    f"deadline leaves no time for {delay}s retry backoff on GET {path} page {page}"
                                ) from error
                        time.sleep(delay)
            if not succeeded:
                remaining = self._remaining_budget()
                if remaining is not None and remaining <= 0:
                    raise GateDeadlineError(
                        f"deadline reached after failed GET {path} page {page}: {last_error}"
                    )
                if last_error is None:
                    raise GateRequestError(f"GET {path} page {page} made no attempts")
                raise GateTransientRequestError(
                    f"GET {path} page {page} failed after {self.retries} attempts: {last_error}"
                )

            if not isinstance(payload, dict):
                raise GateRequestError(f"GET {path} page {page} returned a non-object body")
            if key not in payload:
                raise GateRequestError(f"GET {path} page {page} is missing the {key!r} field")
            chunk = payload[key]
            if not isinstance(chunk, list):
                raise GateRequestError(f"GET {path} page {page} returned {key!r} as {type(chunk).__name__}")
            items.extend(chunk)
            if len(chunk) < 100:
                return items
            page += 1
            if page > MAX_PAGES:
                raise GateRequestError(f"GET {path} did not finish paginating within {MAX_PAGES} pages")

    def jobs(self, run_id: int, *, final: bool, run_attempt: int = 1) -> tuple[JobResult, ...]:
        # A job list is only stable once the run is completed: caching the jobs
        # of an in-flight run freezes the "job not published yet" state and
        # later reports a finished run as missing that gate.
        key = (run_id, run_attempt)
        if final and key in self._job_cache:
            return self._job_cache[key]
        raw = self._paginate(
            f"/repos/{self.repo}/actions/runs/{run_id}/attempts/{run_attempt}/jobs", "jobs", {}
        )
        parsed: list[JobResult] = []
        for job in raw:
            if not isinstance(job, dict):
                raise GateRequestError(f"run {run_id} returned a non-object job")
            name = job.get("name")
            status = job.get("status")
            if not isinstance(name, str) or not isinstance(status, str):
                raise GateRequestError(f"run {run_id} returned a job without name/status")
            conclusion = job.get("conclusion")
            if conclusion is not None and not isinstance(conclusion, str):
                raise GateRequestError(f"run {run_id} returned an invalid job conclusion")
            parsed.append(JobResult(name=name, status=status, conclusion=conclusion))
        # A completed run's API snapshot may still expose unfinished jobs.
        # Retain no pending/empty result as a completed attempt's authority.
        if final and parsed and all(
            job.status == "completed" and job.conclusion is not None for job in parsed
        ):
            self._job_cache[key] = tuple(parsed)
        return tuple(parsed)

    def _run_metadata_for(self, head_sha: str) -> list[WorkflowRun]:
        raw = self._paginate(
            f"/repos/{self.repo}/actions/runs", "workflow_runs", {"head_sha": head_sha}
        )
        runs: list[WorkflowRun] = []
        for run in raw:
            if not isinstance(run, dict):
                raise GateRequestError("runs query returned a non-object run")
            if run.get("head_sha") != head_sha:
                # The head_sha filter is authoritative; anything else means the
                # response cannot be trusted for this commit.
                raise GateRequestError(
                    f"runs query for {head_sha} returned head_sha={run.get('head_sha')!r}"
                )
            try:
                run_id = run["id"]
                workflow_name = run["name"]
                event = run["event"]
                status = run["status"]
                created_at = run["created_at"]
                run_attempt = run["run_attempt"]
            except (KeyError, TypeError, ValueError) as error:
                raise GateRequestError(f"run entry is missing a required field: {error}") from error
            if (
                type(run_id) is not int or run_id <= 0
                or type(run_attempt) is not int or run_attempt <= 0
            ):
                raise GateRequestError("run entry has no positive integer id/attempt")
            if not all(
                isinstance(value, str) and value
                for value in (workflow_name, event, status, created_at)
            ):
                raise GateRequestError("run entry has invalid workflow/event/status/created_at metadata")
            conclusion = run.get("conclusion")
            if conclusion is not None and not isinstance(conclusion, str):
                raise GateRequestError("run entry has invalid conclusion metadata")
            if "head_branch" not in run:
                raise GateRequestError("run entry is missing head_branch metadata")
            head_branch = run.get("head_branch")
            if (
                not isinstance(head_branch, str)
                or not head_branch
                or head_branch.strip() != head_branch
            ):
                raise GateRequestError("run entry has missing, empty or invalid head_branch metadata")
            runs.append(
                WorkflowRun(
                    run_id=run_id,
                    workflow_name=workflow_name,
                    event=event,
                    head_sha=head_sha,
                    status=status,
                    conclusion=conclusion,
                    run_attempt=run_attempt,
                    created_at=created_at,
                    head_branch=head_branch,
                )
            )
        return runs

    def runs_for(
        self, head_sha: str, *, required_workflows: Iterable[str] | None = None
    ) -> list[WorkflowRun]:
        try:
            wanted = None if required_workflows is None else frozenset(required_workflows)
            scope = (head_sha, wanted)
            if scope != self._visibility_scope:
                self._visibility_scope = scope
                self._observed_run_keys = frozenset()
            for attempt in range(self.retries):
                runs = self._run_metadata_for(head_sha)
                current = frozenset(
                    (run.run_id, run.workflow_name, run.event)
                    for run in runs
                    if run.authoritative and (wanted is None or run.workflow_name in wanted)
                )
                missing = self._observed_run_keys - current
                if not missing:
                    # Only identities are retained, never a prior pass/pending result.
                    # Pagination already bounds this set to MAX_PAGES * 100 entries.
                    self._observed_run_keys = current
                    break
                if attempt + 1 == self.retries:
                    raise GateVisibilityError(
                        f"run visibility regressed after {self.retries} metadata reads: "
                        f"{len(missing)} previously observed authoritative runs disappeared"
                    )
            else:
                raise GateRequestError("no run metadata read was attempted")
            # Validate every head-filtered metadata page before omitting unrelated
            # jobs. In-flight runs need no job list to classify as pending; waiting
            # on their completed snapshot cuts polling from one jobs API request
            # per workflow per poll to one metadata request per poll plus one
            # cached job request per completed workflow. Compatibility callers
            # without a scope still read all jobs.
            return [
                replace(run, jobs=self.jobs(
                    run.run_id, final=run.status == "completed", run_attempt=run.run_attempt
                ))
                if wanted is None
                or (
                    run.workflow_name in wanted
                    and (
                        run.status == "completed"
                        or run.workflow_name == FULL_ENTRY_WORKFLOW
                    )
                )
                else run
                for run in runs
            ]
        except GateTransientRequestError:
            self._job_cache.clear()
            raise


def _client() -> GitHubClient:
    token = os.environ.get("GH_TOKEN") or os.environ.get("GITHUB_TOKEN")
    repo = os.environ.get("GITHUB_REPOSITORY")
    if not token:
        raise GateRequestError("GH_TOKEN/GITHUB_TOKEN is not set")
    if not repo or "/" not in repo:
        raise GateRequestError("GITHUB_REPOSITORY is not set to owner/repo")
    return GitHubClient(repo, token)


def main(argv: Sequence[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--sha", default=os.environ.get("P2WLAN_EXACT_HEAD") or os.environ.get("GITHUB_SHA"))
    parser.add_argument("--require", action="append", default=[], metavar="JOB_NAME")
    parser.add_argument("--release", action="store_true", help="evaluate the shared release workflow gate once")
    parser.add_argument("--plan-checks", metavar="CHECKS", default=None,
                        help="comma-separated classifier check ids for plan-aware PR gate")
    parser.add_argument("--plan-fallback", choices=("true", "false"), default=None)
    parser.add_argument("--satisfied-check", action="append", default=[], metavar="CHECK",
                        help="planned check satisfied by the caller workflow itself")
    parser.add_argument("--plan-full-matrix", action="store_true",
                        help="require controlled full-verification evidence for ci:full matrix checks")
    parser.add_argument("--plan-full-matrix-if-requested", action="store_true",
                        help="require full-matrix evidence only when a SHA-bound explicit request run exists")
    parser.add_argument("--timeout-seconds", type=int, default=1800)
    parser.add_argument("--poll-seconds", type=int, default=20)
    parser.add_argument("--max-transient-errors", type=int, default=3)
    args = parser.parse_args(argv)

    if not args.sha:
        print("FAIL required gates: no target SHA was provided", file=sys.stderr)
        return 2
    plan_mode = args.plan_checks is not None
    if args.release and args.require:
        print("FAIL required gates: --release cannot be combined with --require", file=sys.stderr)
        return 2
    if plan_mode and (args.release or args.require):
        print("FAIL required gates: --plan-checks cannot be combined with --release or --require", file=sys.stderr)
        return 2
    if plan_mode and args.plan_fallback is None:
        print("FAIL required gates: --plan-checks requires --plan-fallback true|false", file=sys.stderr)
        return 2
    if args.plan_full_matrix and not plan_mode:
        print("FAIL required gates: --plan-full-matrix requires --plan-checks plan mode", file=sys.stderr)
        return 2
    if args.plan_full_matrix_if_requested and not plan_mode:
        print("FAIL required gates: --plan-full-matrix-if-requested requires --plan-checks plan mode", file=sys.stderr)
        return 2
    if args.plan_full_matrix and args.plan_full_matrix_if_requested:
        print("FAIL required gates: --plan-full-matrix cannot combine with --plan-full-matrix-if-requested", file=sys.stderr)
        return 2
    if args.max_transient_errors < 0:
        print("FAIL required gates: --max-transient-errors must be non-negative", file=sys.stderr)
        return 2
    if not args.release and not args.require and not plan_mode:
        print("FAIL required gates: no --require gate, --plan-checks or --release mode was provided", file=sys.stderr)
        return 2
    if args.require:
        unknown = [name for name in args.require if name not in GATE_WORKFLOWS]
        if unknown:
            print(
                "FAIL required gates: these gate names have no bound workflow: " + ", ".join(unknown),
                file=sys.stderr,
            )
            return 2
    plan_checks: list[str] = []
    satisfied: list[GateFinding] = []
    if plan_mode:
        if args.plan_fallback == "true":
            plan_checks = list(CHECK_GATES)
        else:
            plan_checks = [item for item in args.plan_checks.split(",") if item]
            if not plan_checks:
                print("FAIL required gates: empty plan checks without fallback", file=sys.stderr)
                return 2
        unknown_checks = [name for name in plan_checks if name not in CHECK_GATES]
        if unknown_checks:
            print(
                "FAIL required gates: these classifier checks have no bound gate: " + ", ".join(unknown_checks),
                file=sys.stderr,
            )
            return 2
        for name in args.satisfied_check:
            if name not in plan_checks:
                print(
                    f"FAIL required gates: satisfied check {name!r} is not part of the required plan",
                    file=sys.stderr,
                )
                return 2
            satisfied.append(GateFinding(name, CHECK_GATES[name][0], GateState.PASS, "satisfied by caller workflow"))
        if args.plan_full_matrix:
            plan_checks = sorted(set(plan_checks) | FULL_ENTRY_CHECKS)
        external_checks = [name for name in plan_checks if name not in set(args.satisfied_check)]
    else:
        external_checks = []
    if args.release:
        required_workflows = frozenset(RELEASE_WORKFLOWS)
    elif args.require:
        required_workflows = frozenset(GATE_WORKFLOWS[name] for name in args.require)
    else:
        owner_workflows = {CHECK_GATES[name][0] for name in external_checks}
        if args.plan_full_matrix or args.plan_full_matrix_if_requested:
            owner_workflows.add(FULL_ENTRY_WORKFLOW)
        required_workflows = frozenset(owner_workflows)

    if (plan_mode and not external_checks
            and not args.plan_full_matrix and not args.plan_full_matrix_if_requested):
        print(f"PASS planned gates for {args.sha}: " + ", ".join(finding.job_name for finding in satisfied))
        return 0

    try:
        client = _client()
    except GateRequestError as error:
        print(f"FAIL required gates: {error}", file=sys.stderr)
        return 1

    if args.release:
        try:
            runs = client.runs_for(args.sha, required_workflows=required_workflows)
        except GateVisibilityError as error:
            print(f"FAIL required release gates for {args.sha}: api_error: {error}", file=sys.stderr)
            return 1
        except GateRequestError as error:
            print(f"FAIL required release gates for {args.sha}: api_error: {error}", file=sys.stderr)
            return 1
        findings = [
            classify_workflow_gate(name, runs, head_sha=args.sha) for name in RELEASE_WORKFLOWS
        ]
        for finding in findings:
            print(f"release gate {finding.render()}")
        if authorized(findings):
            print(f"PASS release gates for {args.sha}: {len(findings)} workflows")
            return 0
        print(f"FAIL release gates for {args.sha}", file=sys.stderr)
        for finding in findings:
            if finding.state is not GateState.PASS:
                print(f"- {finding.render()}", file=sys.stderr)
        return 1

    deadline = time.monotonic() + args.timeout_seconds
    client.deadline = deadline
    last_line = ""
    transient_errors = 0
    last_error: Exception | None = None
    last_findings: list[GateFinding] | None = None
    after_sleep = False
    while True:
        if after_sleep:
            if time.monotonic() >= deadline:
                if last_findings is not None:
                    print(f"FAIL required gates for {args.sha}: timed out waiting", file=sys.stderr)
                    for finding in last_findings:
                        print(f"- {finding.render()}", file=sys.stderr)
                else:
                    print(
                        f"FAIL required gates for {args.sha}: api_error: {last_error} (deadline reached)",
                        file=sys.stderr,
                    )
                return 1
            after_sleep = False
        try:
            runs = client.runs_for(args.sha, required_workflows=required_workflows)
            transient_errors = 0
            if plan_mode:
                request_state = "none"
                request_detail = ""
                if args.plan_full_matrix:
                    request_state = "requested"
                elif args.plan_full_matrix_if_requested:
                    request_state, request_detail = _detect_full_request(runs, args.sha)
                if args.plan_full_matrix or (
                    args.plan_full_matrix_if_requested and request_state in ("requested", "pending")
                ):
                    checks_to_eval = sorted(set(external_checks) | FULL_ENTRY_CHECKS)
                else:
                    checks_to_eval = list(external_checks)
                findings = []
                for name in checks_to_eval:
                    if (args.plan_full_matrix_if_requested and request_state == "pending"
                            and name in FULL_ENTRY_CHECKS):
                        findings.append(
                            GateFinding(name, CHECK_GATES[name][0], GateState.PENDING, request_detail)
                        )
                    else:
                        findings.append(classify_check(
                            name, runs, head_sha=args.sha,
                            full_matrix=(
                                args.plan_full_matrix
                                or (args.plan_full_matrix_if_requested and request_state == "requested")
                            ),
                        ))
                findings += satisfied
            else:
                findings = evaluate(args.require, runs, head_sha=args.sha)
        except GateDeadlineError as error:
            print(f"FAIL required gates for {args.sha}: timed out: {error}", file=sys.stderr)
            return 1
        except (GateVisibilityError, GateTransientRequestError) as error:
            # No previous finding is reused. Bounded fresh metadata attempts;
            # persistent API/visibility failures terminate explicitly rather
            # than polling until the full deadline or rerunning any producer.
            transient_errors += 1
            print(f"required gate metadata pending for {args.sha}: {error}")
            if transient_errors > args.max_transient_errors:
                print(
                    f"FAIL required gates for {args.sha}: api_error: {error} "
                    f"(transient metadata errors exceeded {args.max_transient_errors})",
                    file=sys.stderr,
                )
                return 1
            now = time.monotonic()
            if now >= deadline:
                print(f"FAIL required gates for {args.sha}: api_error: {error}", file=sys.stderr)
                return 1
            last_error = error
            last_findings = None
            time.sleep(min(args.poll_seconds, deadline - now))
            after_sleep = True
            continue
        except GateRequestError as error:
            # A query that cannot be completed is an API error, not a pass.
            print(f"FAIL required gates for {args.sha}: api_error: {error}", file=sys.stderr)
            return 1

        last_findings = list(findings)
        last_error = None
        line = " | ".join(finding.render() for finding in findings)
        if line != last_line:
            print(f"required gate status for {args.sha}: {line}")
            last_line = line

        if authorized(findings):
            print(f"PASS required gates for {args.sha}: {len(findings)} gates")
            return 0

        blocking = blocking_findings(findings)
        if blocking:
            print(f"FAIL required gates for {args.sha}", file=sys.stderr)
            for finding in blocking:
                print(f"- {finding.render()}", file=sys.stderr)
            return 1

        now = time.monotonic()
        if now >= deadline:
            print(f"FAIL required gates for {args.sha}: timed out waiting", file=sys.stderr)
            for finding in findings:
                print(f"- {finding.render()}", file=sys.stderr)
            return 1
        time.sleep(min(args.poll_seconds, deadline - now))
        after_sleep = True


if __name__ == "__main__":
    raise SystemExit(main())
