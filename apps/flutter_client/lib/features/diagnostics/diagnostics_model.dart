/// Presentation layer for the Diagnostics page.
///
/// This file is deliberately UI-free: it derives the user-facing overall
/// state, health checks, and actionable issues from the raw `StatusStore`
/// facts. Widgets only render these values; unit tests can assert semantics
/// directly.
library;

import '../../app/app_strings.dart';
import '../../core/models/diagnostics_models.dart';
import '../../core/security/redactor.dart';

class DiagnosticsModelCache {
  Object? _key;
  DiagnosticsModel? _value;

  DiagnosticsModel resolve({
    required AppStrings strings,
    required bool healthReachable,
    required bool statusReachable,
    required bool snapshotStale,
    required DiagnosticsSnapshot? snapshot,
  }) {
    final key = (
      snapshot,
      healthReachable,
      statusReachable,
      snapshotStale,
      strings.appLanguage.code,
    );
    if (_key == key && _value != null) return _value!;
    final model = buildDiagnosticsModel(
      strings: strings,
      healthReachable: healthReachable,
      statusReachable: statusReachable,
      snapshotStale: snapshotStale,
      snapshot: snapshot,
    );
    _key = key;
    _value = model;
    return model;
  }
}

enum DiagnosticSeverity { good, warning, bad, neutral }

/// Lightweight presentation-level issue category. Drives the *safe* action a
/// user issue can offer (recheck, open devices, open settings) without
/// inventing an "auto fix" that has no real backend operation behind it.
enum DiagnosticIssueKind {
  /// Snapshot older than the freshness window → recheck.
  stale,

  /// Health endpoint unreachable, no snapshot → recheck.
  serviceUnavailable,

  /// Health reachable but status unavailable → recheck.
  statusUnavailable,

  /// Control plane requires a fresh credential → open settings.
  reauthRequired,

  /// Service reports a non-healthy status → explanation only.
  serviceHealth,

  /// A critical background task is failing → explanation only.
  criticalTask,

  /// Control plane disconnected → explanation only.
  controlDisconnected,

  /// Relay path failing → explanation only.
  relay,

  /// One or more peer paths need review → open devices.
  peerPath,
}

class DiagnosticCheck {
  const DiagnosticCheck({
    required this.title,
    required this.value,
    required this.severity,
    this.detail,
  });

  final String title;
  final String value;
  final DiagnosticSeverity severity;
  final String? detail;
}

class DiagnosticIssue {
  const DiagnosticIssue({
    required this.title,
    required this.detail,
    required this.severity,
    this.kind = DiagnosticIssueKind.serviceHealth,
    this.technicalDetail,
  });

  final String title;
  final String detail;
  final DiagnosticSeverity severity;

  /// Presentation category that selects a safe, real action (or none).
  final DiagnosticIssueKind kind;

  /// Redacted technical detail, shown only in the advanced section.
  final String? technicalDetail;
}

enum DiagnosticOverall { healthy, idle, probing, attention, unavailable, stale }

/// Only active, daemon-confirmed links contribute samples. A transport
/// registration, candidate RTT, or roster entry is not a measured peer path.
class DiagnosticLinks {
  const DiagnosticLinks._(
    this.online,
    this.direct,
    this.relay,
    this.medianRtt,
    this.medianJitter,
    this.samples,
  );

  final int online;
  final int direct;
  final int relay;
  final num? medianRtt;
  final num? medianJitter;
  final int samples;
  int get confirmed => direct + relay;

  static DiagnosticLinks? fromSnapshot(DiagnosticsSnapshot? snapshot) {
    if (snapshot == null ||
        !snapshot.hasFreshPeerSnapshot ||
        snapshot.raw['peers'] is! List) {
      return null;
    }
    var online = 0, direct = 0, relay = 0;
    final samples = <int>[];
    final jitter = <int>[];
    for (final peer in snapshot.peers) {
      if (!peer.online) continue;
      online++;
      if (peer.isDirectVerified) {
        direct++;
      } else if (peer.isRelayVerified) {
        relay++;
      } else {
        continue;
      }
      final measured = peer.latencyMs;
      if (measured == null || measured < 0) continue;
      samples.add(measured);
      if (peer.jitterMs case final value? when value >= 0) jitter.add(value);
    }
    num? median(List<int> values) {
      if (values.isEmpty) return null;
      values.sort();
      final count = values.length;
      return (values[(count - 1) ~/ 2] + values[count ~/ 2]) / 2;
    }

    return DiagnosticLinks._(
      online,
      direct,
      relay,
      median(samples),
      median(jitter),
      samples.length,
    );
  }
}

class DiagnosticsModel {
  const DiagnosticsModel({
    required this.overall,
    required this.title,
    required this.detail,
    required this.checks,
    this.links,
    required this.issues,
  });

  final DiagnosticOverall overall;
  final String title;
  final String detail;
  final List<DiagnosticCheck> checks;
  final DiagnosticLinks? links;
  final List<DiagnosticIssue> issues;

  /// A stale snapshot can coexist with a known blocking condition. Lead with
  /// the most severe issue; keep the other evidence available underneath.
  DiagnosticIssue? get primaryIssue {
    if (overall != DiagnosticOverall.attention) return null;
    return issues
            .where((issue) => issue.severity == DiagnosticSeverity.bad)
            .firstOrNull ??
        issues.firstOrNull;
  }
}

/// Builds the complete user-facing diagnostics model from store facts.
///
/// State rules (never inferred from virtual IP / peer counts / relay alone),
/// evaluated in priority order:
///  - unavailable: no snapshot and the health endpoint is unreachable;
///  - attention (bad): any bad actionable issue (reauth, fatal task, ...)
///    outranks staleness so it is never hidden behind a stale banner;
///  - stale: an existing snapshot is older than the freshness window;
///  - attention: any remaining actionable issue (control plane disconnected,
///    status unavailable, path warnings, ...);
///  - idle/probing: no peers or no verified links yet;
///  - healthy: local checks passed and at least one link is confirmed.
DiagnosticsModel buildDiagnosticsModel({
  required AppStrings strings,
  required bool healthReachable,
  required bool statusReachable,
  required bool snapshotStale,
  required DiagnosticsSnapshot? snapshot,
}) {
  final stale =
      snapshotStale ||
      (snapshot != null &&
          (!snapshot.hasFreshPeerSnapshot ||
              !healthReachable ||
              !statusReachable));
  final links = stale ? null : DiagnosticLinks.fromSnapshot(snapshot);
  final checks = _buildChecks(
    strings: strings,
    healthReachable: healthReachable,
    snapshot: snapshot,
    links: links,
  );
  final issues = _buildIssues(
    strings: strings,
    healthReachable: healthReachable,
    statusReachable: statusReachable,
    snapshotStale: stale,
    snapshot: snapshot,
  );

  final DiagnosticOverall overall;
  if (!healthReachable && snapshot == null) {
    overall = DiagnosticOverall.unavailable;
  } else if (issues.any((issue) => issue.severity == DiagnosticSeverity.bad)) {
    // Actionable bad issues outrank staleness: reauth / fatal task etc. must
    // surface as "needs attention", never be hidden behind a stale banner.
    overall = DiagnosticOverall.attention;
  } else if (stale && snapshot != null) {
    overall = DiagnosticOverall.stale;
  } else if (issues.isNotEmpty) {
    overall = DiagnosticOverall.attention;
  } else if (links == null || links.online == 0) {
    overall = DiagnosticOverall.idle;
  } else if (links.confirmed == 0) {
    overall = DiagnosticOverall.probing;
  } else {
    overall = DiagnosticOverall.healthy;
  }

  final (title, detail) = switch (overall) {
    DiagnosticOverall.idle => (
      links == null
          ? strings.issueStatusUnavailableTitle
          : strings.noDevicesOnline,
      links == null
          ? strings.issueStatusUnavailableDetail
          : strings.noDevicesOnlineDetail,
    ),
    DiagnosticOverall.probing => (
      strings.connectionInProgressTitle,
      strings.connectionInProgressBody,
    ),
    DiagnosticOverall.healthy => (
      strings.overviewHealthyTitle,
      strings.overviewHealthyDetail,
    ),
    DiagnosticOverall.attention => (
      strings.overviewAttentionTitle,
      strings.overviewAttentionDetail,
    ),
    DiagnosticOverall.unavailable => (
      strings.overviewUnavailableTitle,
      strings.overviewUnavailableDetail,
    ),
    DiagnosticOverall.stale => (
      strings.overviewStaleTitle,
      strings.overviewStaleDetail,
    ),
  };

  return DiagnosticsModel(
    overall: overall,
    links: links,
    title: title,
    detail: detail,
    checks: stale && snapshot != null
        ? [
            for (final check in checks)
              DiagnosticCheck(
                title: check.title,
                value: strings.diagnosticsPreviousStateValue(check.value),
                severity: DiagnosticSeverity.neutral,
              ),
          ]
        : checks,
    issues: issues,
  );
}

List<DiagnosticCheck> _buildChecks({
  required AppStrings strings,
  required DiagnosticLinks? links,
  required bool healthReachable,
  required DiagnosticsSnapshot? snapshot,
}) {
  if (snapshot == null && !healthReachable) return const [];

  // Without a status snapshot we only know the health endpoint is reachable,
  // which is a fact, not "running normally": label it as such.
  final health = snapshot?.health;
  final serviceCheck = health == null
      ? DiagnosticCheck(
          title: strings.p2wlanService,
          value: !healthReachable ? strings.unavailable : strings.reachable,
          severity: !healthReachable
              ? DiagnosticSeverity.bad
              : DiagnosticSeverity.neutral,
        )
      : health.status.toLowerCase() == 'healthy'
      ? DiagnosticCheck(
          title: strings.p2wlanService,
          value: strings.runningNormally,
          severity: DiagnosticSeverity.good,
        )
      : DiagnosticCheck(
          title: strings.p2wlanService,
          value: strings.needsAction,
          severity: _fatalServiceStatus(health.status)
              ? DiagnosticSeverity.bad
              : DiagnosticSeverity.warning,
        );

  // Do not fabricate a control/device report when only /health responded.
  if (snapshot == null) return [serviceCheck];

  final controlCheck = health!.reauthRequired
      ? DiagnosticCheck(
          title: strings.controlService,
          value: strings.issueReauthTitle,
          severity: DiagnosticSeverity.bad,
        )
      : health.controlConnected
      ? DiagnosticCheck(
          title: strings.controlService,
          value: strings.connected,
          severity: DiagnosticSeverity.good,
        )
      : DiagnosticCheck(
          title: strings.controlService,
          value: strings.notConnected,
          severity: DiagnosticSeverity.warning,
        );

  final peers = snapshot.peers;
  final online = links?.online ?? peers.where((peer) => peer.online).length;
  final pathWarnings = peers.where((peer) => peer.lastError != null).length;
  final devicesCheck = snapshot.raw['peers'] is! List
      ? DiagnosticCheck(
          title: strings.deviceConnections,
          value: '—',
          severity: DiagnosticSeverity.neutral,
        )
      : online == 0 && pathWarnings == 0
      ? DiagnosticCheck(
          title: strings.deviceConnections,
          value: strings.noOnlineDevices,
          severity: DiagnosticSeverity.neutral,
        )
      : pathWarnings > 0
      ? DiagnosticCheck(
          title: strings.deviceConnections,
          value: strings.devicesOnlineNeedsCheck(online, pathWarnings),
          severity: DiagnosticSeverity.warning,
        )
      : links != null && links.confirmed < online
      ? DiagnosticCheck(
          title: strings.deviceConnections,
          value: strings.homeConfirmedLinksRatio(links.confirmed, online),
          severity: DiagnosticSeverity.neutral,
        )
      : DiagnosticCheck(
          title: strings.deviceConnections,
          value: strings.devicesOnlineOk(online),
          severity: DiagnosticSeverity.good,
        );

  return [serviceCheck, controlCheck, devicesCheck];
}

List<DiagnosticIssue> _buildIssues({
  required AppStrings strings,
  required bool healthReachable,
  required bool statusReachable,
  required bool snapshotStale,
  required DiagnosticsSnapshot? snapshot,
}) {
  final issues = <DiagnosticIssue>[];

  if (snapshotStale && snapshot != null) {
    issues.add(
      DiagnosticIssue(
        title: strings.issueStaleDetail,
        detail: strings.staleSnapshotMessage,
        severity: DiagnosticSeverity.warning,
        kind: DiagnosticIssueKind.stale,
      ),
    );
  }

  if (!healthReachable && snapshot == null) {
    issues.add(
      DiagnosticIssue(
        title: strings.issueCannotReachService,
        detail: strings.issueCannotReachServiceDetail,
        severity: DiagnosticSeverity.bad,
        kind: DiagnosticIssueKind.serviceUnavailable,
      ),
    );
    return issues;
  }

  if (healthReachable && snapshot == null) {
    issues.add(
      DiagnosticIssue(
        title: strings.issueStatusUnavailableTitle,
        detail: strings.issueStatusUnavailableDetail,
        severity: DiagnosticSeverity.warning,
        kind: DiagnosticIssueKind.statusUnavailable,
      ),
    );
    return issues;
  }

  final health = snapshot!.health;

  if (health.reauthRequired) {
    issues.add(
      DiagnosticIssue(
        title: strings.issueReauthTitle,
        detail: strings.issueReauthDetail,
        severity: DiagnosticSeverity.bad,
        kind: DiagnosticIssueKind.reauthRequired,
        technicalDetail: _redactedReason(health),
      ),
    );
  }

  final serviceStatus = health.status.trim().toLowerCase();
  if (serviceStatus != 'healthy' && serviceStatus.isNotEmpty) {
    issues.add(
      DiagnosticIssue(
        title: strings.issueServiceStatusTitle,
        detail: strings.issueServiceStatusDetail,
        severity: _fatalServiceStatus(health.status)
            ? DiagnosticSeverity.bad
            : DiagnosticSeverity.warning,
        kind: DiagnosticIssueKind.serviceHealth,
        technicalDetail: _redactedReason(health),
      ),
    );
  }

  final failedTasks = health.criticalTasks
      .where((task) => task.error != null)
      .toList();
  if (failedTasks.isNotEmpty) {
    issues.add(
      DiagnosticIssue(
        title: strings.issueCriticalTaskTitle,
        detail: strings.issueCriticalTaskDetail,
        severity: DiagnosticSeverity.bad,
        kind: DiagnosticIssueKind.criticalTask,
        technicalDetail: failedTasks
            .map((task) => '${task.name}: ${redactSensitive(task.error!)}')
            .join('\n'),
      ),
    );
  }

  if (!health.controlConnected) {
    issues.add(
      DiagnosticIssue(
        title: strings.issueControlServerTitle,
        detail: strings.issueControlServerDetail,
        severity: DiagnosticSeverity.warning,
        kind: DiagnosticIssueKind.controlDisconnected,
      ),
    );
  }

  // Relay selection history is not a current fault while the relay transport
  // is connected, and stale snapshots are already represented by the stale
  // issue instead of replaying point-in-time path errors as current.
  final relayError = snapshot.relaySelection.lastError?.trim();
  if (!snapshotStale &&
      !snapshot.relayConnected &&
      relayError != null &&
      relayError.isNotEmpty) {
    issues.add(
      DiagnosticIssue(
        title: strings.issueRelayTitle,
        detail: strings.issueRelayDetail,
        severity: DiagnosticSeverity.warning,
        kind: DiagnosticIssueKind.relay,
        technicalDetail: redactSensitive(relayError),
      ),
    );
  }

  final pathWarnings = snapshot.peers
      .where((peer) => peer.lastError != null)
      .length;
  if (!snapshotStale && pathWarnings > 0) {
    issues.add(
      DiagnosticIssue(
        title: strings.devicesNeedPathReview(pathWarnings),
        detail: strings.issuePeerPathsDetail,
        severity: DiagnosticSeverity.warning,
        kind: DiagnosticIssueKind.peerPath,
      ),
    );
  }

  return issues;
}

bool _fatalServiceStatus(String status) {
  final normalized = status.trim().toLowerCase();
  return normalized == 'fatal' ||
      normalized == 'error' ||
      normalized == 'unhealthy' ||
      normalized == 'failed';
}

String? _redactedReason(HealthSnapshot health) {
  final reason = health.reason?.trim();
  if (reason == null || reason.isEmpty) return null;
  return redactSensitive(reason);
}
