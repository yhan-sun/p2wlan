import '../app/app_strings.dart';
import '../core/presentation/network_overview.dart';
import 'widgets/status_badge.dart';

String networkScopeLabel(AppStrings strings, NetworkScopeSnapshot scope) =>
    scope.name ?? strings.homeCurrentNetwork;

bool networkScopeNeedsAttention(NetworkScopeSnapshot scope) =>
    switch (scope.state) {
      NetworkDisplayState.attention ||
      NetworkDisplayState.stale ||
      NetworkDisplayState.unavailable ||
      NetworkDisplayState.failed => true,
      _ => false,
    };

String networkDisplayStateLabel(
  AppStrings strings,
  NetworkDisplayState state,
) => switch (state) {
  NetworkDisplayState.stopped => strings.notRunning,
  NetworkDisplayState.starting => strings.componentStatusConnecting,
  NetworkDisplayState.running => strings.scopeRunning,
  NetworkDisplayState.attention => strings.needsAttention,
  NetworkDisplayState.stale => strings.stale,
  NetworkDisplayState.unavailable => strings.statusUnavailableShort,
  NetworkDisplayState.stopping => strings.scopeDisconnecting,
  NetworkDisplayState.failed => strings.scopeConnectionFailed,
};

StatusTone networkDisplayStateTone(NetworkDisplayState state) =>
    switch (state) {
      NetworkDisplayState.running => StatusTone.good,
      NetworkDisplayState.attention ||
      NetworkDisplayState.stale ||
      NetworkDisplayState.unavailable => StatusTone.warn,
      NetworkDisplayState.failed => StatusTone.bad,
      _ => StatusTone.neutral,
    };

(StatusTone, String, String) networkOverviewStatus(
  AppStrings strings,
  NetworkOverview overview,
) {
  if (overview.hasRooms) {
    final attention = overview.rooms.where(networkScopeNeedsAttention).length;
    final healthy = overview.rooms
        .where((scope) => scope.state == NetworkDisplayState.running)
        .length;
    if (overview.runningRooms > 0) {
      return (
        overview.needsAttention ? StatusTone.warn : StatusTone.good,
        attention > 0
            ? strings.scopeRoomsStatusMixed(healthy, attention)
            : strings.shellStatusRoomsConnected,
        strings.shellStatusActiveRooms(overview.runningRooms),
      );
    }
    if (overview.hasRunningNetwork) {
      final stopping = overview.rooms.any(
        (scope) => scope.state == NetworkDisplayState.stopping,
      );
      return (
        overview.needsAttention ? StatusTone.warn : StatusTone.good,
        overview.needsAttention
            ? strings.shellStatusAttention
            : strings.shellStatusHealthy,
        stopping
            ? strings.scopeLocalRunningRoomsDisconnecting
            : overview.isStarting
            ? strings.scopeLocalRunningRoomsConnecting
            : strings.scopeLocalRunningCheckRooms,
      );
    }
    if (overview.isStarting) {
      return (
        StatusTone.neutral,
        strings.componentStatusConnecting,
        strings.scopePreparingRoomNetworks,
      );
    }
    if (overview.needsAttention) {
      return (
        StatusTone.warn,
        strings.shellStatusAttention,
        strings.needsAttention,
      );
    }
    return (
      StatusTone.neutral,
      strings.scopeDisconnecting,
      strings.scopeStoppingRoomNetworks,
    );
  }
  final primary = overview.scopes.first;
  if (primary.state == NetworkDisplayState.running) {
    final health = primary.snapshot?.health;
    final controlHealthy =
        health == null ||
        (health.controlConnected &&
            health.controlApiReachable &&
            health.deviceLeaseHealthy &&
            !health.reauthRequired);
    if (controlHealthy) {
      return (
        StatusTone.good,
        strings.shellStatusHealthy,
        strings.shellPeersOnline(overview.onlineCount),
      );
    }
    return (
      StatusTone.warn,
      strings.shellStatusAttention,
      strings.needsAttention,
    );
  }
  return switch (primary.state) {
    NetworkDisplayState.stale => (
      StatusTone.warn,
      strings.stale,
      strings.shellStatusStaleDetail,
    ),
    NetworkDisplayState.starting => (
      StatusTone.neutral,
      strings.componentStatusConnecting,
      strings.scopePreparingLocalNetwork,
    ),
    NetworkDisplayState.stopped => (
      StatusTone.neutral,
      strings.shellStatusOffline,
      strings.shellStatusOfflineDetail,
    ),
    _ => (
      StatusTone.warn,
      strings.shellStatusAttention,
      strings.needsAttention,
    ),
  };
}
