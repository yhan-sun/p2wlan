import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:p2wlan_flutter_client/app/app_strings.dart';
import 'package:p2wlan_flutter_client/app/app_theme.dart';
import 'package:p2wlan_flutter_client/core/api/diagnostics_api.dart';
import 'package:p2wlan_flutter_client/core/capabilities/platform_capabilities.dart';
import 'package:p2wlan_flutter_client/core/models/diagnostics_models.dart';
import 'package:p2wlan_flutter_client/core/presentation/network_overview.dart';
import 'package:p2wlan_flutter_client/core/daemon/daemon_controller.dart';
import 'package:p2wlan_flutter_client/core/rooms/parallel_rooms.dart';
import 'package:p2wlan_flutter_client/core/security/secure_token_repository.dart';
import 'package:p2wlan_flutter_client/core/state/settings_store.dart';
import 'package:p2wlan_flutter_client/core/state/status_store.dart';
import 'package:p2wlan_flutter_client/features/dashboard/dashboard_page.dart';
import 'package:p2wlan_flutter_client/features/diagnostics/diagnostics_model.dart';

class _FakeApi extends DiagnosticsApi {
  _FakeApi(this.snapshot);
  DiagnosticsSnapshot snapshot;
  Completer<SpeedTestResult>? speedCompleter;
  int statusCalls = 0;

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
    final completer = speedCompleter;
    if (completer != null) return completer.future;
    return SpeedTestResult(
      peerVirtualIp: peerVirtualIp,
      durationMs: 1000,
      downloadMbps: 50,
      uploadMbps: 20,
      downloadBytes: 1000,
      uploadBytes: 500,
    );
  }

  @override
  void cancelSpeedTest() {}

  @override
  Future<RoutesResponse> verifyRoutes(String diagnosticsUrl) async =>
      const RoutesResponse(
        contractVersion: 1,
        interfaceName: 'tun0',
        mtu: 1400,
        healthy: true,
        conflictCount: 0,
        entries: [],
      );
}

DiagnosticsSnapshot _snapshot({int latency = 12, int bytes = 1024}) =>
    DiagnosticsSnapshot.fromJson({
      'network_id': 'net-bench',
      'node_id': 'local-bench',
      'virtual_ip': '10.22.0.2',
      'process_id': 4242,
      'runtime_incarnation': 1,
      'network_generation': 1,
      'revision': 10,
      'captured_revision': 10,
      'uptime_ms': 10000,
      'health': {
        'status': 'healthy',
        'control_connected': true,
        'device_lease_healthy': true,
      },
      'stats': {
        'total_peers': 2,
        'total_bytes_sent': bytes * 2,
        'total_bytes_received': bytes * 4,
      },
      'peers': [
        {
          'node_id': 'peer-a',
          'device_name': 'Bench laptop',
          'virtual_ip': '10.22.0.3',
          'online': true,
          'bytes_sent': bytes,
          'bytes_received': bytes * 2,
          'state': 'direct',
          'active_path': 'direct',
          'direct': {'latency_ms': latency, 'last_success_age_ms': 0},
        },
        {
          'node_id': 'peer-b',
          'device_name': 'Bench phone',
          'virtual_ip': '10.22.0.4',
          'online': true,
          'bytes_sent': bytes,
          'bytes_received': bytes * 2,
          'state': 'relay',
          'active_path': 'relay',
          'relay': {'latency_ms': 80, 'last_success_age_ms': 0},
        },
      ],
    });

void _emit(String name, Object value) {
  // ignore: avoid_print
  print('BENCH $name=$value');
}

void main() {
  testWidgets('UI-06 benchmark harness', (tester) async {
    tester.view.physicalSize = const Size(1280, 860);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    debugOnRebuildDirtyWidget = null;
    addTearDown(() => debugOnRebuildDirtyWidget = null);

    final tempDir = (await tester.runAsync(
      () => Directory.systemTemp.createTemp('p2wlan-bench-'),
    ))!;
    addTearDown(() {
      if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
    });
    final settings = SettingsStore(
      settingsFile: File('${tempDir.path}/settings.json'),
      tokenRepository: InMemorySecureTokenRepository(),
    );
    await tester.runAsync(() async {
      await settings.load();
      await settings.updateSettings(
        settings.settings.copyWith(
          diagnosticsUrl: 'http://127.0.0.1:39277',
          languageCode: 'en',
        ),
      );
    });
    addTearDown(settings.dispose);
    final rooms = ParallelRooms(
      readSettings: () => settings.settings,
      runtimeFactory: _NoopRoomRuntime.new,
      supported: false,
      refreshInterval: Duration.zero,
    );
    final api = _FakeApi(_snapshot());
    final store = StatusStore(
      settingsStore: settings,
      diagnosticsApi: api,
      parallelRooms: rooms,
      autoRefreshInterval: const Duration(seconds: 1),
      enableEventPolling: false,
      enableFreshnessTimer: false,
      routeVerificationInterval: const Duration(days: 1),
    );
    addTearDown(() {
      store.dispose();
      rooms.dispose();
    });
    await tester.runAsync(() async {
      await store.refresh();
    });
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.lightTheme.copyWith(platform: TargetPlatform.macOS),
        home: AppStringsScope(
          strings: AppStrings.fromCode('en'),
          child: Scaffold(
            body: DashboardPage(
              settingsStore: settings,
              statusStore: store,
              capabilities: PlatformCapabilities.fromPlatform('macos'),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    expect(tester.takeException(), isNull);

    final map = <String, int>{};
    void startCount() {
      map.clear();
      debugOnRebuildDirtyWidget = (element, builtOnce) {
        final name = element.widget.runtimeType.toString();
        map[name] = (map[name] ?? 0) + 1;
      };
    }

    void stopCount() => debugOnRebuildDirtyWidget = null;

    // Warm the overview cache and measure projection construction.
    NetworkOverview.read(store);
    final overviewWatch = Stopwatch()..start();
    for (var i = 0; i < 500; i++) {
      NetworkOverview.read(store);
    }
    overviewWatch.stop();
    _emit('overview_read_500_us', overviewWatch.elapsedMicroseconds);
    _emit(
      'overview_read_avg_us',
      (overviewWatch.elapsedMicroseconds / 500).toStringAsFixed(2),
    );

    // Refresh activity with unchanged snapshot.
    startCount();
    const refreshIterations = 10;
    for (var i = 0; i < refreshIterations; i++) {
      await tester.runAsync(() async {
        await store.refresh();
      });
      await tester.pump();
    }
    stopCount();
    _emit(
      'refresh_unchanged_dashboard_builds',
      (map['DashboardPage'] ?? 0) + (map['_DesktopHome'] ?? 0),
    );
    _emit('refresh_unchanged_rebuild_types', map.keys.join(','));
    _emit(
      'refresh_unchanged_rebuilds_total',
      map.values.fold<int>(0, (a, b) => a + b),
    );

    // Data-changing refresh: time the UI frame (pump) separately from I/O.
    startCount();
    final frameSamples = <int>[];
    for (var i = 0; i < 25; i++) {
      api.snapshot = _snapshot(latency: 12 + i, bytes: 1024 + i * 16);
      await tester.runAsync(() async {
        await store.refresh();
      });
      final watch = Stopwatch()..start();
      await tester.pump();
      watch.stop();
      if (i >= 5) frameSamples.add(watch.elapsedMicroseconds);
    }
    stopCount();
    frameSamples.sort();
    _emit(
      'data_update_frame_median_us',
      frameSamples[frameSamples.length ~/ 2],
    );
    _emit(
      'data_update_frame_p95_us',
      frameSamples[(frameSamples.length * 0.95).floor().clamp(
        0,
        frameSamples.length - 1,
      )],
    );
    _emit(
      'data_update_rebuilds_total',
      map.values.fold<int>(0, (a, b) => a + b),
    );
    _emit('data_update_activity_builds', map['_NetworkActivity'] ?? 0);

    // Diagnostics model build cost (uncached baseline metric).
    final modelWatch = Stopwatch()..start();
    final strings = AppStrings.fromCode('en');
    final sample = api.snapshot;
    for (var i = 0; i < 300; i++) {
      buildDiagnosticsModel(
        strings: strings,
        healthReachable: true,
        statusReachable: true,
        snapshotStale: false,
        snapshot: sample,
      );
    }
    modelWatch.stop();
    _emit(
      'diagnostics_model_build_avg_us',
      (modelWatch.elapsedMicroseconds / 300).toStringAsFixed(2),
    );

    // Speed-test lifecycle rebuilds (home data listeners must stay quiet).
    map.clear();
    debugOnRebuildDirtyWidget = (element, builtOnce) {
      final name = element.widget.runtimeType.toString();
      map[name] = (map[name] ?? 0) + 1;
    };
    api.speedCompleter = Completer<SpeedTestResult>();
    final speedFuture = store.runSpeedTest(sample.peers.first);
    await tester.pump();
    final startRebuilds = map.values.fold<int>(0, (a, b) => a + b);
    map.clear();
    api.speedCompleter!.complete(
      SpeedTestResult(
        peerVirtualIp: '10.22.0.3',
        durationMs: 1000,
        downloadMbps: 50,
        uploadMbps: 20,
        downloadBytes: 1000,
        uploadBytes: 500,
      ),
    );
    await tester.runAsync(() async {
      await speedFuture;
    });
    await tester.pump();
    stopCount();
    final completeRebuilds = map.values.fold<int>(0, (a, b) => a + b);
    _emit('speed_test_start_rebuilds', startRebuilds);
    _emit('speed_test_complete_rebuilds', completeRebuilds);
    _emit('speed_test_complete_types', map.keys.join(','));

    // Parsing cost: /status response decode path used on every poll.
    final raw = jsonEncode(sample.raw);
    final parseWatch = Stopwatch()..start();
    for (var i = 0; i < 100; i++) {
      final decoded = jsonDecode(raw) as Map<String, dynamic>;
      StatusResponse.fromJson(decoded);
    }
    parseWatch.stop();
    _emit(
      'status_parse_avg_us',
      (parseWatch.elapsedMicroseconds / 100).toStringAsFixed(1),
    );
  });
}

class _NoopRoomRuntime implements RoomRuntime {
  _NoopRoomRuntime(this.plan);
  final ParallelRoomPlan plan;
  @override
  Future<bool> exists() async => false;
  @override
  Future<DaemonCommandResult> start() async =>
      const DaemonCommandResult(ok: true, message: '');
  @override
  Future<DaemonCommandResult> stop() async =>
      const DaemonCommandResult(ok: true, message: '');
  @override
  Future<DiagnosticsSnapshot> status() async => _snapshot();
  @override
  void close() {}
}
