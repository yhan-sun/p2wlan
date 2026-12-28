part of '../dashboard_page.dart';

/// Overall virtual-network state derived ONLY from the daemon's own reachability
/// signals (health reachability, snapshot presence, staleness, health.status).
/// No inferred states.
enum _NetworkStatus {
  /// No health endpoint and no snapshot: the local daemon is not running (or
  /// entirely unreachable).
  stopped,

  /// Health is reachable but no snapshot is available (e.g. GET /status is
  /// failing): the daemon is running but its runtime state is unavailable.
  unavailable,

  healthy,
  degraded,
  stale,
}

_NetworkStatus _networkStatus(
  DiagnosticsSnapshot? snapshot, {
  required bool snapshotStale,
  required bool healthReachable,
}) {
  if (snapshotStale) return _NetworkStatus.stale;
  if (snapshot == null) {
    return healthReachable
        ? _NetworkStatus.unavailable
        : _NetworkStatus.stopped;
  }
  return snapshot.health.status.toLowerCase() == 'healthy'
      ? _NetworkStatus.healthy
      : _NetworkStatus.degraded;
}

StatusTone _networkStatusTone(_NetworkStatus status) => switch (status) {
  _NetworkStatus.stopped || _NetworkStatus.unavailable => StatusTone.neutral,
  _NetworkStatus.healthy => StatusTone.good,
  _NetworkStatus.degraded || _NetworkStatus.stale => StatusTone.warn,
};

String _networkStatusLabel(
  AppStrings strings,
  _NetworkStatus status,
  bool canControlLocalDaemon,
) => switch (status) {
  _NetworkStatus.stopped =>
    canControlLocalDaemon ? strings.notRunning : strings.unavailable,
  _NetworkStatus.unavailable => strings.statusUnavailableShort,
  _NetworkStatus.healthy => strings.statusNormal,
  _NetworkStatus.degraded => strings.degraded,
  _NetworkStatus.stale => strings.stale,
};

/// Connection counts derived from peer state only (path/online), never from
/// stats or daemon-side counters.
class _PeerCounts {
  const _PeerCounts({
    required this.online,
    required this.direct,
    required this.relay,
    required this.probing,
    required this.offline,
    required this.total,
  });

  final int online;
  final int direct;
  final int relay;
  final int probing;
  final int offline;
  final int total;
}

_PeerCounts _countPeers(List<PeerSnapshot> peers) {
  var online = 0;
  var direct = 0;
  var relay = 0;
  var probing = 0;
  var offline = 0;
  for (final peer in peers) {
    if (!peer.online || peer.path == 'offline') {
      offline += 1;
      continue;
    }
    online += 1;
    if (peer.isDirectVerified) {
      direct += 1;
    } else if (peer.isRelayVerified) {
      relay += 1;
    } else {
      probing += 1;
    }
  }
  return _PeerCounts(
    online: online,
    direct: direct,
    relay: relay,
    probing: probing,
    offline: offline,
    total: peers.length,
  );
}

/// Connected peers for the home overview in the shared online-first order.
/// Offline devices belong in the Devices section, not this compact Home
/// preview. The result is capped to keep the page quiet without allowing a
/// live path/latency update to reshuffle the visible rows.
List<PeerSnapshot> _topOverviewPeers(
  List<PeerSnapshot> peers, {
  int limit = 5,
}) {
  final visible = peers
      .where((peer) => peer.online && peer.path != 'offline')
      .toList(growable: false);
  if (visible.length <= limit) return visible;
  return visible.sublist(0, limit);
}

String _peerStatusLabel(
  AppStrings strings,
  PeerSnapshot peer, {
  bool current = true,
}) => peerPathLabel(strings, peerPathKind(peer, current: current));

/// Traffic rate presentation states, kept distinct from raw chart geometry.
enum _TrafficRateState { collecting, noSample, unavailable, stale, measured }

/// A rate is "measured" only when the scope is fresh and the published rate
/// covers every online peer. Missing data is classified from reliable state
/// rather than shown as zero or a generic "awaiting samples" label.
_TrafficRateState _trafficRateState({
  required NetworkScopeSnapshot scope,
  required StatusStore store,
  required PeerTransferRate? rate,
  required bool hasHistory,
}) {
  final snapshot = scope.snapshot;
  final stale =
      scope.state == NetworkDisplayState.stale ||
      store.snapshotStale ||
      store.statusSnapshotTimedOut ||
      (snapshot != null && !snapshot.hasFreshPeerSnapshot);
  if (stale) return _TrafficRateState.stale;
  if (!scope.isPrimary || !scope.isRunning || snapshot == null) {
    return _TrafficRateState.unavailable;
  }
  if (rate != null) return _TrafficRateState.measured;
  final onlinePeers = scope.peers.where((item) => item.online).toList();
  if (onlinePeers.isEmpty) return _TrafficRateState.unavailable;
  final baselineAt = store.peerTransferSampleAt;
  final intervalStart = store.peerTransferIntervalStartAt;
  if (baselineAt == null) return _TrafficRateState.collecting;
  if (intervalStart == null) {
    return hasHistory
        ? _TrafficRateState.noSample
        : _TrafficRateState.collecting;
  }
  return _TrafficRateState.noSample;
}

String _trafficRateStateMessage(AppStrings strings, _TrafficRateState state) =>
    switch (state) {
      _TrafficRateState.collecting => strings.homeTrafficCollecting,
      _TrafficRateState.noSample => strings.homeTrafficNoData,
      _TrafficRateState.unavailable =>
        strings.homeTrafficTemporarilyUnavailable,
      _TrafficRateState.stale => strings.homeTrafficStale,
      _TrafficRateState.measured => strings.homeTrafficMeasured,
    };

String? _dashboardIssueMessage({
  required AppStrings strings,
  required bool daemonAvailable,
  required bool snapshotStale,
  required bool statusReachable,
  required String? statusError,
  required bool healthReachable,
  required String? healthError,
  required String? error,
  required DiagnosticsSnapshot? snapshot,
  required bool startupCatalogSettling,
}) {
  // Stopped / offline / stale are first-class states handled by the hero
  // itself; the banner exists only for real network problems.
  if (startupCatalogSettling) return null;
  if (!daemonAvailable) return null;
  if (snapshotStale) return null;
  // A skipped status request is a consequence of failed health, not a
  // second problem. The raw HTTP details remain in Troubleshooting.
  if (!healthReachable && healthError != null) {
    return strings.issueCannotReachServiceDetail;
  }
  if (!statusReachable && statusError != null) {
    return strings.statusMessage(statusError) ?? statusError;
  }
  final status = _networkStatus(
    snapshot,
    snapshotStale: snapshotStale,
    healthReachable: healthReachable,
  );
  if (status != _NetworkStatus.healthy && error != null) {
    return strings.statusMessage(error) ?? error;
  }
  final health = snapshot?.health;
  if (health?.reauthRequired == true) return strings.issueReauthRequired;
  if (health != null && !health.controlConnected) {
    if (health.controlApiReachable && !health.deviceLeaseHealthy) {
      return strings.issueDeviceLeaseLost;
    }
    return strings.issueControlDisconnected;
  }
  final reason = health?.reason?.trim();
  if (reason != null && reason.isNotEmpty) return reason;
  return null;
}

({Color bg, Color border, Color text}) _tonePanelColors(
  BuildContext context,
  StatusTone tone,
) {
  final c = P2WlanColors.of(context);
  return switch (tone) {
    StatusTone.good => (
      bg: c.successSurface,
      border: c.successBorder,
      text: c.successText,
    ),
    StatusTone.warn => (
      bg: c.warningSurface,
      border: c.warningBorder,
      text: c.warningText,
    ),
    StatusTone.bad => (
      bg: c.dangerSurface,
      border: c.dangerBorder,
      text: c.dangerText,
    ),
    StatusTone.neutral => (
      bg: c.neutralSurface,
      border: c.neutralBorder,
      text: c.neutralText,
    ),
  };
}
