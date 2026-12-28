import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:p2wlan_flutter_client/app/app_strings.dart';
import 'package:p2wlan_flutter_client/core/api/diagnostics_api.dart';
import 'package:p2wlan_flutter_client/core/models/diagnostics_models.dart';
import 'package:p2wlan_flutter_client/core/presentation/network_overview.dart';
import 'package:p2wlan_flutter_client/core/rooms/parallel_rooms.dart';
import 'package:p2wlan_flutter_client/core/state/settings_store.dart';
import 'package:p2wlan_flutter_client/core/state/status_store.dart';
import 'package:p2wlan_flutter_client/features/diagnostics/diagnostics_model.dart';

DiagnosticsSnapshot _snapshot({
  int latency = 12,
  int bytes = 1024,
  int uptimeMs = 5000,
}) => DiagnosticsSnapshot.fromJson({
  'network_id': 'net-ui06',
  'node_id': 'local-ui06',
  'virtual_ip': '10.30.0.2',
  'process_id': 77,
  'runtime_incarnation': 1,
  'network_generation': 1,
  'revision': 4,
  'captured_revision': 4,
  'uptime_ms': uptimeMs,
  'health': {
    'status': 'healthy',
    'control_connected': true,
    'device_lease_healthy': true,
  },
  'stats': {
    'total_peers': 1,
    'total_bytes_sent': bytes,
    'total_bytes_received': bytes * 2,
  },
  'peers': [
    {
      'node_id': 'peer-ui06',
      'device_name': 'UI06 peer',
      'virtual_ip': '10.30.0.3',
      'online': true,
      'bytes_sent': bytes,
      'bytes_received': bytes * 2,
      'state': 'direct',
      'active_path': 'direct',
      'direct': {'latency_ms': latency, 'last_success_age_ms': 0},
    },
  ],
});

class _Api extends DiagnosticsApi {
  _Api(this.snapshot);
  DiagnosticsSnapshot snapshot;
  int statusCalls = 0;
  Completer<SpeedTestResult>? speedCompleter;

  @override
  DiagnosticsApiException? healthFailureFor(String diagnosticsUrl) => null;
  @override
  Future<bool> fetchHealth(String diagnosticsUrl) async => true;
  @override
  Future<DiagnosticsSnapshot> fetchStatus(String diagnosticsUrl) async {
    statusCalls++;
    return snapshot;
  }

  @override
  Future<SpeedTestResult> runSpeedTest(
    String diagnosticsUrl, {
    required String peerVirtualIp,
    Duration duration = const Duration(seconds: 10),
  }) async {
    final pending = speedCompleter;
    if (pending != null) return pending.future;
    return SpeedTestResult(
      peerVirtualIp: peerVirtualIp,
      durationMs: 1000,
      downloadMbps: 10,
      uploadMbps: 5,
      downloadBytes: 1000,
      uploadBytes: 500,
    );
  }

  @override
  void cancelSpeedTest() {}
}

StatusStore _store(_Api api, {Duration? autoRefreshInterval}) => StatusStore(
  settingsStore: SettingsStore(),
  diagnosticsApi: api,
  parallelRooms: ParallelRooms(
    readSettings: () => SettingsStore().settings,
    runtimeFactory: (_) => throw UnimplementedError(),
    supported: false,
    refreshInterval: Duration.zero,
  ),
  autoRefreshInterval: autoRefreshInterval ?? const Duration(seconds: 1),
  enableEventPolling: false,
  enableFreshnessTimer: false,
  routeVerificationInterval: const Duration(days: 1),
);

void main() {
  test(
    'unchanged refresh updates activity without notifying data listeners',
    () async {
      final api = _Api(_snapshot());
      final store = _store(api);
      addTearDown(store.dispose);
      var dataNotifications = 0;
      var activityNotifications = 0;
      store.addListener(() => dataNotifications++);
      store.refreshActivity.addListener(() => activityNotifications++);

      await store.refresh();
      expect(api.statusCalls, 1);
      expect(dataNotifications, 1);
      expect(activityNotifications, 2, reason: 'visible on then off');
      expect(store.refreshActivityVisible, isFalse);

      // The next sample publishes the first zero-traffic rate interval.
      await store.refresh();
      expect(api.statusCalls, 2);
      expect(dataNotifications, 2);

      // Same content on subsequent refreshes: activity only, no data notify.
      final before = dataNotifications;
      final activityBefore = activityNotifications;
      await store.refresh();
      expect(api.statusCalls, 3);
      expect(dataNotifications, before);
      expect(activityNotifications, activityBefore + 2);

      // A changed snapshot (new latency/bytes) still notifies data listeners.
      api.snapshot = _snapshot(latency: 35, bytes: 4096);
      await store.refresh();
      expect(dataNotifications, before + 1);
      expect(store.snapshot!.peers.first.latencyMs, 35);
    },
  );

  test('speed test activity never notifies snapshot data listeners', () async {
    final api = _Api(_snapshot());
    final store = _store(api);
    addTearDown(store.dispose);
    await store.refresh();
    var dataNotifications = 0;
    var speedNotifications = 0;
    store.addListener(() => dataNotifications++);
    store.speedTestActivity.addListener(() => speedNotifications++);

    api.speedCompleter = Completer<SpeedTestResult>();
    final running = store.runSpeedTest(store.snapshot!.peers.first);
    expect(store.speedTestRunning, isTrue);
    expect(speedNotifications, 1);
    expect(dataNotifications, 0);

    api.speedCompleter!.complete(
      SpeedTestResult(
        peerVirtualIp: '10.30.0.3',
        durationMs: 1000,
        downloadMbps: 20,
        uploadMbps: 10,
        downloadBytes: 1000,
        uploadBytes: 500,
      ),
    );
    await running;
    expect(store.speedTestRunning, isFalse);
    expect(speedNotifications, 2);
    expect(dataNotifications, 0);
  });

  test('automatic status polling continues while a speed test runs', () async {
    final api = _Api(_snapshot());
    final store = _store(
      api,
      autoRefreshInterval: const Duration(milliseconds: 20),
    );
    addTearDown(store.dispose);
    store.setAutoRefresh(enabled: true);
    final initial = api.statusCalls;
    await _waitFor(() => api.statusCalls >= initial + 2);
    expect(api.statusCalls, greaterThanOrEqualTo(initial + 2));

    api.speedCompleter = Completer<SpeedTestResult>();
    final running = store.runSpeedTest(store.snapshot!.peers.first);
    await Future<void>.delayed(const Duration(milliseconds: 15));
    final runningAt = api.statusCalls;
    await Future<void>.delayed(const Duration(milliseconds: 90));
    expect(
      api.statusCalls,
      greaterThan(runningAt),
      reason: 'critical status polling must not freeze during a speed test',
    );

    api.snapshot = _snapshot(latency: 55, bytes: 4096);
    await _waitFor(() => store.snapshot?.peers.first.latencyMs == 55);
    expect(store.speedTestRunning, isTrue);

    api.speedCompleter!.complete(
      SpeedTestResult(
        peerVirtualIp: '10.30.0.3',
        durationMs: 10000,
        downloadMbps: 20,
        uploadMbps: 10,
        downloadBytes: 1000,
        uploadBytes: 500,
      ),
    );
    await running;
    expect(store.speedTestRunning, isFalse);
  });

  test('uptime-only heartbeat updates the snapshot without notifying data listeners', () async {
    final api = _Api(_snapshot());
    final store = _store(api);
    addTearDown(store.dispose);
    await store.refresh();
    await store.refresh();
    var dataNotifications = 0;
    store.addListener(() => dataNotifications++);
    api.snapshot = _snapshot(uptimeMs: 6000);
    await store.refresh();
    expect(store.snapshot!.uptimeMs, 6000);
    expect(dataNotifications, 0);
  });

  test(
    'NetworkOverview projection is memoized and invalidated on data change',
    () async {
      final api = _Api(_snapshot());
      final store = _store(api);
      addTearDown(store.dispose);
      await store.refresh();
      final first = NetworkOverview.read(store);
      final second = NetworkOverview.read(store);
      expect(identical(first, second), isTrue);
      expect(first.scopes.single.peers.length, 1);

      // Unrelated listener notifications do not invalidate the projection.
      store.notifyListeners();
      expect(identical(NetworkOverview.read(store), first), isTrue);

      api.snapshot = _snapshot(latency: 44, bytes: 2048);
      await store.refresh();
      final third = NetworkOverview.read(store);
      expect(identical(third, first), isFalse);
      expect(third.scopes.single.snapshot!.peers.first.latencyMs, 44);
    },
  );

  test('DiagnosticsModelCache reuses the model until inputs change', () {
    final strings = AppStrings.fromCode('en');
    final snapshot = _snapshot();
    final cache = DiagnosticsModelCache();
    final first = cache.resolve(
      strings: strings,
      healthReachable: true,
      statusReachable: true,
      snapshotStale: false,
      snapshot: snapshot,
    );
    final second = cache.resolve(
      strings: strings,
      healthReachable: true,
      statusReachable: true,
      snapshotStale: false,
      snapshot: snapshot,
    );
    expect(identical(first, second), isTrue);
    final stale = cache.resolve(
      strings: strings,
      healthReachable: true,
      statusReachable: true,
      snapshotStale: true,
      snapshot: snapshot,
    );
    expect(identical(stale, first), isFalse);
    expect(stale.overall, DiagnosticOverall.stale);
    final localized = cache.resolve(
      strings: AppStrings.fromCode('zh-Hans'),
      healthReachable: true,
      statusReachable: true,
      snapshotStale: true,
      snapshot: snapshot,
    );
    expect(identical(localized, stale), isFalse);
  });
}

Future<void> _waitFor(bool Function() condition) async {
  final deadline = DateTime.now().add(const Duration(seconds: 2));
  while (!condition()) {
    if (DateTime.now().isAfter(deadline)) {
      fail('condition was not reached before timeout');
    }
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}
