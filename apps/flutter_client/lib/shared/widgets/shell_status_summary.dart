import '../../app/app_strings.dart';
import '../../core/rooms/parallel_rooms.dart';
import '../../core/state/status_store.dart';
import 'status_badge.dart';

/// Derives the shared shell navigation footer status across compact and expanded layouts.
(StatusTone, String, String) shellFooterStatus(
  AppStrings strings,
  StatusStore store,
) {
  final rooms = store.parallelRooms.sessions.values;
  final connected = rooms
      .where((room) => room.phase == RoomConnectionPhase.running)
      .length;
  if (connected > 0 && (!store.daemonReachable || store.snapshot == null)) {
    final attention = rooms.any(
      (room) => room.phase != RoomConnectionPhase.running,
    );
    return (
      attention ? StatusTone.warn : StatusTone.good,
      strings.shellStatusRoomsConnected,
      strings.shellStatusActiveRooms(connected),
    );
  }
  if (!store.daemonReachable || store.snapshot == null) {
    return (
      StatusTone.neutral,
      strings.shellStatusOffline,
      strings.shellStatusOfflineDetail,
    );
  }
  if (store.snapshotStale) {
    return (StatusTone.warn, strings.stale, strings.shellStatusStaleDetail);
  }
  final health = store.snapshot!.health.status.toLowerCase();
  if (health == 'healthy') {
    final online = store.snapshot!.peers.where((p) => p.online).length;
    return (
      StatusTone.good,
      strings.shellStatusHealthy,
      strings.shellPeersOnline(online),
    );
  }
  return (
    StatusTone.warn,
    strings.shellStatusAttention,
    strings.needsAttention,
  );
}
