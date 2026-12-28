import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:p2wlan_flutter_client/app/app_strings.dart';
import 'package:p2wlan_flutter_client/app/app_theme.dart';
import 'package:p2wlan_flutter_client/core/api/diagnostics_api.dart';
import 'package:p2wlan_flutter_client/core/capabilities/platform_capabilities.dart';
import 'package:p2wlan_flutter_client/core/daemon/daemon_controller.dart';
import 'package:p2wlan_flutter_client/core/models/diagnostics_models.dart';
import 'package:p2wlan_flutter_client/core/rooms/parallel_rooms.dart';
import 'package:p2wlan_flutter_client/core/security/secure_token_repository.dart';
import 'package:p2wlan_flutter_client/core/state/settings_store.dart';
import 'package:p2wlan_flutter_client/core/state/status_store.dart';
import 'package:p2wlan_flutter_client/features/dashboard/dashboard_page.dart';

class _FakeApi extends DiagnosticsApi {
  _FakeApi(this.snapshot);
  DiagnosticsSnapshot snapshot;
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

DiagnosticsSnapshot _snapshot(
  int peers, {
  int revision = 10,
  int? updateIndex,
  int bytesOffset = 0,
  bool updateAll = false,
  int? uptimeMs,
}) {
  final now = DateTime.now().microsecondsSinceEpoch;
  final peerList = <Map<String, dynamic>>[];
  for (var i = 0; i < peers; i++) {
    final updated = updateAll || updateIndex == i;
    final latency = 12 + (i % 40) + (updated ? 7 : 0);
    final bytes = 1024 + i * 64 + (updated ? bytesOffset + 2048 : 0);
    peerList.add({
      'node_id': 'peer-$i',
      'device_name': 'Bench device $i',
      'virtual_ip': '10.22.${i ~/ 240 + 1}.${i % 240 + 2}',
      'online': true,
      'bytes_sent': bytes,
      'bytes_received': bytes * 2,
      'state': 'direct',
      'active_path': 'direct',
      'direct': {
        'latency_ms': latency,
        'last_success_age_ms': 0,
        'rtt_ewma_ms': latency,
        'jitter_ms': 2,
      },
    });
  }
  return DiagnosticsSnapshot.fromJson({
    'network_id': 'net-bench',
    'node_id': 'local-bench',
    'virtual_ip': '10.22.0.2',
    'process_id': 4242,
    'runtime_incarnation': 1,
    'network_generation': 1,
    'revision': revision,
    'captured_revision': revision,
    'uptime_ms': uptimeMs ?? (10000 + revision),
    'captured_at_ms': now,
    'health': {
      'status': 'healthy',
      'control_connected': true,
      'device_lease_healthy': true,
    },
    'stats': {
      'total_peers': peers,
      'total_bytes_sent': peers * 4096 + bytesOffset,
      'total_bytes_received': peers * 8192 + bytesOffset * 2,
    },
    'peers': peerList,
  });
}

void _emit(String name, Object value) {
  // ignore: avoid_print
  print('BENCH2 $name=$value');
}

int _percentile(List<int> values, double p) {
  if (values.isEmpty) return 0;
  final sorted = [...values]..sort();
  final index = ((sorted.length - 1) * p).round();
  return sorted[index];
}

double _cpuSeconds() {
  try {
    final result = Process.runSync('ps', ['-o', 'time=', '-p', '$pid']);
    final text = (result.stdout as String).trim();
    final parts = text.split(':');
    if (parts.isEmpty) return 0;
    var seconds = 0.0;
    for (final part in parts) {
      seconds = seconds * 60 + double.parse(part);
    }
    return seconds;
  } catch (_) {
    return 0;
  }
}

void main() {
  for (final deviceCount in [10, 50, 120, 500]) {
    testWidgets('round2 benchmark $deviceCount devices', (tester) async {
      tester.view.physicalSize = const Size(1280, 860);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final tempDir = (await tester.runAsync(
        () => Directory.systemTemp.createTemp('p2wlan-r2-bench-'),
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
      final api = _FakeApi(_snapshot(deviceCount));
      final store = StatusStore(
        settingsStore: settings,
        diagnosticsApi: api,
        parallelRooms: rooms,
        autoRefreshInterval: const Duration(milliseconds: 20),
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
      await tester.pump(const Duration(milliseconds: 350));
      expect(tester.takeException(), isNull);

      // Warm the first rate interval so steady-state scenarios measure the
      // stable path rather than the one-time baseline publication.
      await tester.runAsync(() async {
        await store.refresh();
      });
      await tester.pump();

      final rssStart = ProcessInfo.currentRss;
      final cpuStart = _cpuSeconds();
      final wallStart = Stopwatch()..start();
      final map = <String, int>{};
      void startCount() {
        map.clear();
        debugOnRebuildDirtyWidget = (element, builtOnce) {
          final name = element.widget.runtimeType.toString();
          map[name] = (map[name] ?? 0) + 1;
        };
      }

      void stopCount() => debugOnRebuildDirtyWidget = null;

      Future<List<int>> measure(
        int iterations,
        void Function(int index) prepare,
        Future<void> Function() action,
      ) async {
        startCount();
        final samples = <int>[];
        for (var i = 0; i < iterations; i++) {
          prepare(i);
          await action();
          final watch = Stopwatch()..start();
          await tester.pump();
          watch.stop();
          samples.add(watch.elapsedMicroseconds);
        }
        stopCount();
        return samples;
      }

      Future<void> refreshWith(WidgetTester tester) async {
        await tester.runAsync(() async {
          await store.refresh();
        });
      }

      Future<void> explicitRefresh() => refreshWith(tester);

      // Static: same snapshot object for 20 silent refresh cycles.
      final staticSamples = await measure(20, (_) {}, explicitRefresh);
      void emitScenario(String scenario, List<int> samples, int iterations) {
        _emit('$deviceCount.$scenario.p50_us', _percentile(samples, 0.50));
        _emit('$deviceCount.$scenario.p95_us', _percentile(samples, 0.95));
        _emit('$deviceCount.$scenario.p99_us', _percentile(samples, 0.99));
        _emit(
          '$deviceCount.$scenario.total_builds',
          map.values.fold<int>(0, (a, b) => a + b),
        );
        _emit(
          '$deviceCount.$scenario.home_builds',
          (map['_DesktopHome'] ?? 0) + (map['DashboardPage'] ?? 0),
        );
        _emit(
          '$deviceCount.$scenario.activity_builds',
          map['_NetworkActivity'] ?? 0,
        );
        _emit(
          '$deviceCount.$scenario.rebuild_types',
          map.entries.map((e) => '${e.key}:${e.value}').join(','),
        );
        _emit('$deviceCount.$scenario.iterations', iterations);
      }

      emitScenario('static', staticSamples, 20);

      // Idle heartbeat: daemon uptime advances while content stays identical.
      final heartbeatSamples = await measure(20, (i) {
        api.snapshot = _snapshot(deviceCount, uptimeMs: 50000 + i * 1000);
      }, explicitRefresh);
      emitScenario('heartbeat', heartbeatSamples, 20);

      // Single device change: only peer 10 changes each refresh.
      final singleSamples = await measure(20, (i) {
        api.snapshot = _snapshot(
          deviceCount,
          revision: 20 + i,
          updateIndex: deviceCount > 10 ? 10 : deviceCount - 1,
          bytesOffset: (i + 1) * 16,
        );
      }, explicitRefresh);
      emitScenario('single', singleSamples, 20);

      // Batch change: every peer changes each refresh.
      final batchSamples = await measure(10, (i) {
        api.snapshot = _snapshot(
          deviceCount,
          revision: 100 + i,
          updateAll: true,
          bytesOffset: (i + 1) * 32,
        );
      }, explicitRefresh);
      emitScenario('batch', batchSamples, 10);

      // Continuous auto refresh: 30 ticks at 20ms with mixed changes.
      api.snapshot = _snapshot(deviceCount, revision: 200);
      await refreshWith(tester);
      await tester.pump();
      store.setAutoRefresh(enabled: true);
      startCount();
      final continuousSamples = <int>[];
      final callsBefore = api.statusCalls;
      for (var i = 0; i < 30; i++) {
        api.snapshot = _snapshot(
          deviceCount,
          revision: 201 + i,
          updateIndex: i.isEven
              ? (deviceCount > 10 ? 10 : deviceCount - 1)
              : null,
          updateAll: i % 5 == 4,
          bytesOffset: (i + 1) * 24,
        );
        final watch = Stopwatch()..start();
        await tester.pump(const Duration(milliseconds: 20));
        watch.stop();
        continuousSamples.add(watch.elapsedMicroseconds);
      }
      store.setAutoRefresh(enabled: false);
      await tester.pump(const Duration(milliseconds: 80));
      stopCount();
      emitScenario('continuous', continuousSamples, 30);
      _emit(
        '$deviceCount.continuous.status_calls',
        api.statusCalls - callsBefore,
      );

      wallStart.stop();
      final rssEnd = ProcessInfo.currentRss;
      final cpuEnd = _cpuSeconds();
      _emit('$deviceCount.rss_delta_bytes', rssEnd - rssStart);
      _emit('$deviceCount.rss_end_bytes', rssEnd);
      _emit(
        '$deviceCount.cpu_percent',
        ((cpuEnd - cpuStart) / wallStart.elapsedMicroseconds * 1000000 * 100)
            .toStringAsFixed(2),
      );
      _emit('$deviceCount.wall_ms', wallStart.elapsedMilliseconds);
    });
  }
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
  Future<DiagnosticsSnapshot> status() async => _snapshot(1);
  @override
  void close() {}
}
