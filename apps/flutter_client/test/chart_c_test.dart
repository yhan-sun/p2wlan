import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:p2wlan_flutter_client/app/app_localization.dart';
import 'package:p2wlan_flutter_client/app/app_strings.dart';
import 'package:p2wlan_flutter_client/app/app_theme.dart';
import 'package:p2wlan_flutter_client/app/navigation.dart';
import 'package:p2wlan_flutter_client/core/api/diagnostics_api.dart';
import 'package:p2wlan_flutter_client/core/capabilities/platform_capabilities.dart';
import 'package:p2wlan_flutter_client/core/models/diagnostics_models.dart';
import 'package:p2wlan_flutter_client/core/rooms/parallel_rooms.dart';
import 'package:p2wlan_flutter_client/core/security/secure_token_repository.dart';
import 'package:p2wlan_flutter_client/core/state/settings_store.dart';
import 'package:p2wlan_flutter_client/core/state/status_store.dart';
import 'package:p2wlan_flutter_client/core/traffic/traffic_history_store.dart';
import 'package:p2wlan_flutter_client/shared/widgets/traffic_history_scope.dart';

const _rootKey = ValueKey('chart-c-shell-root');
const _peerId = 'peer-macmini';
final _dir = Platform.environment['P2WLAN_CHART_C_DIR']?.trim();
final _desktop = PlatformCapabilities.fromPlatform('macos');

DiagnosticsSnapshot _chartSnapshot({
  int upload = 100000,
  int download = 200000,
  int revision = 1,
  int generation = 7,
}) {
  final raw = jsonDecode(
    File('test/fixtures/status_connected.json').readAsStringSync(),
  ) as Map<String, dynamic>;
  raw['network_id'] = 'default';
  raw['node_id'] = 'node-local-demo';
  raw['virtual_ip'] = '10.20.0.1';
  raw['process_id'] = 42;
  raw['runtime_incarnation'] = 1;
  raw['network_generation'] = generation;
  raw['revision'] = revision;
  raw['captured_revision'] = revision;
  raw['uptime_ms'] = 60000;
  final health = raw['health'] as Map<String, dynamic>;
  health['status'] = 'healthy';
  health['control_connected'] = true;
  health['device_lease_healthy'] = true;
  health['reauth_required'] = false;
  final template = jsonDecode(
    jsonEncode((raw['peers'] as List).first),
  ) as Map<String, dynamic>;
  template['node_id'] = _peerId;
  template['device_name'] = 'Mac mini';
  template['virtual_ip'] = '10.20.0.2';
  template['online'] = true;
  template['state'] = 'direct';
  template['active_path'] = 'direct';
  template['bytes_sent'] = upload;
  template['bytes_received'] = download;
  raw['peers'] = [template];
  raw['stats'] = {
    ...(raw['stats'] as Map<String, dynamic>),
    'total_peers': 1,
    'direct_connections': 1,
    'relay_connections': 0,
    'total_bytes_sent': upload,
    'total_bytes_received': download,
  };
  return DiagnosticsSnapshot.fromJson(raw);
}

class _ChartApi extends DiagnosticsApi {
  _ChartApi(this.snapshot);
  DiagnosticsSnapshot snapshot;

  @override
  Future<bool> fetchHealth(String diagnosticsUrl) async => true;

  @override
  Future<DiagnosticsSnapshot> fetchStatus(String diagnosticsUrl) async =>
      snapshot;

  @override
  Future<RoutesResponse> verifyRoutes(String diagnosticsUrl) async =>
      const RoutesResponse(
        contractVersion: 1,
        interfaceName: 'fixture',
        mtu: 1420,
        healthy: true,
        conflictCount: 0,
        entries: [],
      );
}

class _ChartStatus extends StatusStore {
  _ChartStatus(SettingsStore settings)
    : super(
        settingsStore: settings,
        diagnosticsApi: DiagnosticsApi(),
        enableEventPolling: false,
        enableFreshnessTimer: false,
      );
  DiagnosticsSnapshot? snapshotValue;
  bool healthValue = true;
  bool staleValue = false;
  int trafficRevision = 0;
  DateTime? sampledAt;
  DateTime? sampledFrom;
  Map<String, PeerTransferRate> rates = const {};

  void setTraffic(
    DateTime at,
    DateTime from,
    Map<String, PeerTransferRate> next, {
    bool notify = true,
  }) {
    sampledAt = at;
    sampledFrom = from;
    rates = next;
    trafficRevision += 1;
    if (notify) notifyListeners();
  }

  void clearRates({bool notify = true}) {
    rates = const {};
    trafficRevision += 1;
    if (notify) notifyListeners();
  }

  void setStale(bool stale) {
    staleValue = stale;
    notifyListeners();
  }

  void setSnapshot(DiagnosticsSnapshot? snapshot) {
    snapshotValue = snapshot;
    notifyListeners();
  }

  @override
  DiagnosticsSnapshot? get snapshot => snapshotValue;
  @override
  bool get healthReachable => healthValue;
  @override
  bool get daemonReachable => healthValue;
  @override
  bool get statusReachable => healthValue && snapshotValue != null;
  @override
  DateTime? get lastSuccessfulStatusAt =>
      snapshotValue == null || staleValue ? null : DateTime(2026, 12, 29, 10);
  @override
  bool get snapshotStale => staleValue;
  @override
  bool get daemonBusy => false;
  @override
  bool get daemonStarting => false;
  @override
  int get sessionRevision => 0;
  @override
  int get peerTrafficRevision => trafficRevision;
  @override
  DateTime? get peerTransferSampleAt => sampledAt;
  @override
  DateTime? get peerTransferIntervalStartAt => sampledFrom;
  @override
  Map<String, PeerTransferRate> get peerDirectionalTransferRates => rates;
  @override
  Map<String, int> get peerTransferRatesBytesPerSecond => {
    for (final entry in rates.entries)
      entry.key:
          entry.value.uploadBytesPerSecond + entry.value.downloadBytesPerSecond,
  };
  @override
  Future<void> refresh({bool silent = false}) async {}
}

class _Fixture {
  _Fixture(this.dir, this.settings, this.status, this.history);
  final Directory dir;
  final SettingsStore settings;
  final _ChartStatus status;
  final TrafficHistoryStore history;
  void dispose() {
    status.dispose();
    settings.dispose();
    history.dispose();
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  }
}

Future<_Fixture> _fixture(WidgetTester tester, {bool stale = false}) async {
  final result = await tester.runAsync(() async {
    final dir = Directory.systemTemp.createTempSync('p2wlan-chart-c-');
    final settings = SettingsStore(
      settingsFile: File('${dir.path}/settings.json'),
      tokenRepository: InMemorySecureTokenRepository(),
      resolveSystemLanguageCode: () => 'zh',
    );
    await settings.load();
    await settings.updateSettings(
      settings.settings.copyWith(
        controlServer: 'https://control.example.com',
        languageCode: 'zh',
        authToken: 'a.eyJ1c2VyX2lkIjoiZGVtbyJ9.b',
        accountEmail: 'demo@example.test',
        accountUsername: 'demo',
        deviceName: 'MacBook Air',
        onboardingCompleted: true,
      ),
    );
    final status = _ChartStatus(settings)
      ..snapshotValue = _chartSnapshot()
      ..staleValue = stale;
    final history = TrafficHistoryStore(persistent: false);
    await history.load();
    return _Fixture(dir, settings, status, history);
  });
  return result!;
}

Widget _hostFor({
  required SettingsStore settings,
  required StatusStore status,
  required TrafficHistoryStore history,
  bool dark = false,
}) {
  final theme =
      (dark
              ? AppTheme.darkThemeFor('zh', operatingSystem: 'macos')
              : AppTheme.lightThemeFor('zh', operatingSystem: 'macos'))
          .copyWith(platform: TargetPlatform.macOS);
  return MaterialApp(
    debugShowCheckedModeBanner: false,
    locale: appLocaleForLanguageCode('zh'),
    supportedLocales: appSupportedLocales,
    localizationsDelegates: appLocalizationsDelegates,
    theme: theme,
    darkTheme: theme,
    themeMode: dark ? ThemeMode.dark : ThemeMode.light,
    home: Builder(
      builder: (context) => MediaQuery(
        data: MediaQuery.of(context).copyWith(
          size: const Size(866, 575),
          textScaler: TextScaler.noScaling,
        ),
        child: AppStringsScope(
          strings: AppStrings.fromCode('zh'),
          child: TrafficHistoryScope(
            store: history,
            settings: settings.settings,
            onRefresh: () {},
            child: RepaintBoundary(
              key: _rootKey,
              child: P2WlanShell(
                key: UniqueKey(),
                settingsStore: settings,
                statusStore: status,
                capabilities: _desktop,
              ),
            ),
          ),
        ),
      ),
    ),
  );
}

Future<void> _pump(
  WidgetTester tester,
  _Fixture fixture, {
  bool dark = false,
}) async {
  tester.view.physicalSize = const Size(866, 575);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    _hostFor(
      settings: fixture.settings,
      status: fixture.status,
      history: fixture.history,
      dark: dark,
    ),
  );
  await tester.pumpAndSettle();
}

Future<void> _feed(
  WidgetTester tester,
  _ChartStatus status,
  DateTime at,
  DateTime from, {
  int upload = 0,
  int download = 256,
  bool notify = true,
}) async {
  status.setTraffic(at, from, {
    _peerId: PeerTransferRate(
      uploadBytesPerSecond: upload,
      downloadBytesPerSecond: download,
    ),
  }, notify: notify);
  await tester.pump(const Duration(milliseconds: 16));
}

List<dynamic> _points(WidgetTester tester) {
  final plot = find.byKey(const Key('home-activity-plot'));
  expect(plot, findsOneWidget);
  final painter = tester.widget<CustomPaint>(plot).painter as dynamic;
  return (painter.points as List).cast<dynamic>();
}

class _Raster {
  _Raster(this.width, this.height, this.bytes);
  final int width;
  final int height;
  final Uint8List bytes;

  int pixel(int x, int y) {
    final index = (y * width + x) * 4;
    return (bytes[index] << 24) |
        (bytes[index + 1] << 16) |
        (bytes[index + 2] << 8) |
        bytes[index + 3];
  }

  bool isWhite(int x, int y) {
    final value = pixel(x, y);
    final r = (value >> 24) & 0xff;
    final g = (value >> 16) & 0xff;
    final b = (value >> 8) & 0xff;
    return r >= 250 && g >= 250 && b >= 250;
  }

  bool anyNonWhite(int left, int right, int top, int bottom) {
    for (var y = top; y <= bottom; y++) {
      for (var x = left; x <= right; x++) {
        if (!isWhite(x, y)) return true;
      }
    }
    return false;
  }
}

Future<_Raster> _raster(WidgetTester tester, Size size) async {
  final plot = find.byKey(const Key('home-activity-plot'));
  final painter = tester.widget<CustomPaint>(plot).painter!;
  final bytes = await tester.runAsync(() async {
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder);
    canvas.drawRect(
      Offset.zero & size,
      Paint()..color = const Color(0xFFFFFFFF),
    );
    painter.paint(canvas, size);
    final image = await recorder.endRecording().toImage(
      size.width.ceil(),
      size.height.ceil(),
    );
    try {
      final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
      return data!.buffer.asUint8List();
    } finally {
      image.dispose();
    }
  });
  return _Raster(size.width.ceil(), size.height.ceil(), bytes!);
}

Future<Uint8List> _png(WidgetTester tester) async {
  await tester.pump();
  final boundary = tester.renderObject<RenderRepaintBoundary>(
    find.byKey(_rootKey),
  );
  final image = await tester.runAsync(() => boundary.toImage(pixelRatio: 2));
  final data = await tester.runAsync(
    () => image!.toByteData(format: ui.ImageByteFormat.png),
  );
  image?.dispose();
  return data!.buffer.asUint8List();
}

final _manifest = <Map<String, Object?>>[];

Future<void> _save(
  WidgetTester tester,
  String name, {
  required String scene,
  required bool dark,
  required String state,
  required List<dynamic> points,
}) async {
  final bytes = await _png(tester);
  final root = _dir!;
  await tester.runAsync(() async {
    final file = File('$root${Platform.pathSeparator}$name.png');
    await file.parent.create(recursive: true);
    await file.writeAsBytes(bytes, flush: true);
  });
  var contiguous = true;
  for (var i = 1; i < points.length; i++) {
    if (points[i].start != points[i - 1].at) contiguous = false;
  }
  _manifest.add({
    'file': '$name.png',
    'scene': scene,
    'theme': dark ? 'dark' : 'light',
    'language': 'zh-Hans',
    'logical_size': '866x575',
    'pixel_ratio': 2.0,
    'state': state,
    'entry': 'production P2WlanShell/DashboardPage/StatusStore',
    'data': 'synthetic low-flow status fixture; no real network/device',
    'points': points.length,
    'intervals_contiguous': contiguous,
    'bytes': bytes.length,
    'sha256': sha256.convert(bytes).toString(),
  });
}

class _MutableClock {
  _MutableClock(this.value);
  DateTime value;
}

class _RealStores {
  _RealStores(
    this.dir,
    this.settings,
    this.status,
    this.api,
    this.history,
    this.clock,
  );
  final Directory dir;
  final SettingsStore settings;
  final StatusStore status;
  final _ChartApi api;
  final TrafficHistoryStore history;
  final _MutableClock clock;

  void dispose() {
    status.dispose();
    settings.dispose();
    history.dispose();
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  }
}

Future<_RealStores> _realStores(
  WidgetTester tester, {
  required DateTime start,
}) async {
  final result = await tester.runAsync(() async {
    final dir = Directory.systemTemp.createTempSync('p2wlan-chart-real-');
    final settings = SettingsStore(
      settingsFile: File('${dir.path}/settings.json'),
      tokenRepository: InMemorySecureTokenRepository(),
      resolveSystemLanguageCode: () => 'zh',
    );
    await settings.load();
    await settings.updateSettings(
      settings.settings.copyWith(
        controlServer: 'https://control.example.com',
        languageCode: 'zh',
        authToken: 'a.eyJ1c2VyX2lkIjoiZGVtbyJ9.b',
        accountEmail: 'demo@example.test',
        accountUsername: 'demo',
        deviceName: 'MacBook Air',
        onboardingCompleted: true,
      ),
    );
    final api = _ChartApi(_chartSnapshot());
    final parallel = ParallelRooms(
      readSettings: () => settings.settings,
      runtimeFactory: (_) => throw UnimplementedError('synthetic fixture'),
      supported: false,
      refreshInterval: Duration.zero,
    );
    final history = TrafficHistoryStore(persistent: false);
    await history.load();
    final clock = _MutableClock(start);
    final stores = _RealStores(
      dir,
      settings,
      StatusStore(
        settingsStore: settings,
        diagnosticsApi: api,
        parallelRooms: parallel,
        enableEventPolling: false,
        enableFreshnessTimer: false,
        metricsUpdateInterval: const Duration(seconds: 1),
        now: () => clock.value,
      ),
      api,
      history,
      clock,
    );
    return stores;
  });
  return result!;
}

void _registerRegressionTests() {
  test('StatusStore signals each traffic interval without waking data listeners for unchanged snapshots', () async {
    final harness = await _sourceStores();
    addTearDown(harness.dispose);
    var dataNotifications = 0;
    var trafficSignals = 0;
    harness.status.addListener(() => dataNotifications++);
    harness.status.peerTrafficActivity.addListener(() => trafficSignals++);
    await harness.status.refresh(silent: true);
    final firstSampleAt = harness.status.peerTransferSampleAt;
    expect(firstSampleAt, isNotNull);
    expect(harness.status.peerTransferIntervalStartAt, isNull);

    harness.clock.value = harness.clock.value.add(const Duration(seconds: 1));
    await harness.status.refresh(silent: true);
    final rate = harness.status.peerDirectionalTransferRates[_peerId];
    expect(rate, isNotNull);
    expect(rate!.uploadBytesPerSecond, 0);
    expect(rate.downloadBytesPerSecond, 0);
    final secondSampleAt = harness.status.peerTransferSampleAt;
    expect(secondSampleAt, isNotNull);
    expect(secondSampleAt!.isAfter(firstSampleAt!), isTrue);
    expect(harness.status.peerTransferIntervalStartAt, firstSampleAt);

    final dataBefore = dataNotifications;
    final signalBefore = trafficSignals;
    harness.clock.value = harness.clock.value.add(const Duration(seconds: 1));
    await harness.status.refresh(silent: true);
    expect(
      harness
          .status
          .peerDirectionalTransferRates[_peerId]!
          .uploadBytesPerSecond,
      0,
    );
    expect(
      harness.status.peerTransferSampleAt!.isAfter(secondSampleAt),
      isTrue,
      reason: 'sampler advances for an idle low-flow interval',
    );
    expect(
      dataNotifications,
      dataBefore,
      reason: 'unchanged idle snapshots must not wake broad data listeners',
    );
    expect(
      trafficSignals,
      greaterThan(signalBefore),
      reason: 'chart signal must publish every measured interval',
    );
  });

  test('StatusStore notifies repeated equal 0.1 KB/s rate samples', () async {
    final harness = await _sourceStores();
    addTearDown(harness.dispose);
    var notifications = 0;
    harness.status.addListener(() => notifications++);
    await harness.status.refresh(silent: true);
    var upload = 100000;
    var download = 200000;
    for (var second = 1; second <= 5; second++) {
      upload += 102;
      download += 102;
      harness.api.snapshot = _chartSnapshot(upload: upload, download: download);
      harness.clock.value = harness.clock.value.add(const Duration(seconds: 1));
      final before = notifications;
      await harness.status.refresh(silent: true);
      final rate = harness.status.peerDirectionalTransferRates[_peerId]!;
      expect(rate.uploadBytesPerSecond, 102);
      expect(rate.downloadBytesPerSecond, 102);
      expect(notifications, greaterThan(before));
    }
  });
}

Future<_SourceHarness> _sourceStores() async {
  final dir = await Directory.systemTemp.createTemp('p2wlan-chart-source-');
  final settings = SettingsStore(
    settingsFile: File('${dir.path}/settings.json'),
    tokenRepository: InMemorySecureTokenRepository(),
  );
  await settings.load();
  final api = _ChartApi(_chartSnapshot());
  final parallel = ParallelRooms(
    readSettings: () => settings.settings,
    runtimeFactory: (_) => throw UnimplementedError('synthetic fixture'),
    supported: false,
    refreshInterval: Duration.zero,
  );
  final clock = _MutableClock(DateTime.utc(2026, 1, 1, 12));
  return _SourceHarness(
    dir,
    settings,
    StatusStore(
      settingsStore: settings,
      diagnosticsApi: api,
      parallelRooms: parallel,
      enableEventPolling: false,
      enableFreshnessTimer: false,
      metricsUpdateInterval: const Duration(seconds: 1),
      now: () => clock.value,
    ),
    api,
    clock,
  );
}

class _SourceHarness {
  _SourceHarness(this.dir, this.settings, this.status, this.api, this.clock);
  final Directory dir;
  final SettingsStore settings;
  final StatusStore status;
  final _ChartApi api;
  final _MutableClock clock;
  void dispose() {
    status.dispose();
    settings.dispose();
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  }
}

void _registerWidgetTests() {
  testWidgets('valid zero, equal rate and 0.1 KB/s samples are all retained', (
    tester,
  ) async {
    final fixture = await _fixture(tester);
    addTearDown(fixture.dispose);
    await _pump(tester, fixture);
    final base = DateTime.utc(2026, 1, 1, 12);
    for (var i = 0; i < 4; i++) {
      await _feed(
        tester,
        fixture.status,
        base.add(Duration(seconds: i + 1)),
        base.add(Duration(seconds: i)),
        upload: 0,
        download: 0,
      );
    }
    expect(_points(tester).length, 4);
    expect(
      find.byKey(const ValueKey('home-activity-state-measured')),
      findsOneWidget,
    );
    for (var i = 0; i < 4; i++) {
      await _feed(
        tester,
        fixture.status,
        base.add(Duration(seconds: 5 + i)),
        base.add(Duration(seconds: 4 + i)),
        upload: 102,
        download: 102,
      );
    }
    await tester.pumpAndSettle();
    final points = _points(tester);
    expect(points.length, 8);
    for (final point in points.take(4)) {
      expect(point.up, 0);
      expect(point.down, 0);
    }
    for (final point in points.skip(4)) {
      expect(point.up, 102);
      expect(point.down, 102);
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets('small backward timestamp jitter does not clear chart history', (
    tester,
  ) async {
    final fixture = await _fixture(tester);
    addTearDown(fixture.dispose);
    await _pump(tester, fixture);
    final base = DateTime.utc(2026, 1, 1, 12);
    for (var i = 0; i < 3; i++) {
      await _feed(
        tester,
        fixture.status,
        base.add(Duration(seconds: i + 1)),
        base.add(Duration(seconds: i)),
      );
    }
    expect(_points(tester).length, 3);
    final lastAt = base.add(const Duration(seconds: 3));
    final jitterAt = lastAt.subtract(const Duration(milliseconds: 5));
    await _feed(
      tester,
      fixture.status,
      jitterAt,
      lastAt.subtract(const Duration(seconds: 1)),
      upload: 999,
    );
    final after = _points(tester);
    expect(
      after.length,
      3,
      reason:
          'a 5ms out-of-order jitter sample is ignored, not a generation reset',
    );
    expect(after.last.at, lastAt);
    expect(after.last.up, 0);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'generation switch clears old points while stale keeps history without appending',
    (tester) async {
      final fixture = await _fixture(tester);
      addTearDown(fixture.dispose);
      await _pump(tester, fixture);
      final base = DateTime.utc(2026, 1, 1, 12);
      for (var i = 0; i < 3; i++) {
        await _feed(
          tester,
          fixture.status,
          base.add(Duration(seconds: i + 1)),
          base.add(Duration(seconds: i)),
        );
      }
      expect(_points(tester).length, 3);
      fixture.status.setStale(true);
      await _feed(
        tester,
        fixture.status,
        base.add(const Duration(seconds: 4)),
        base.add(const Duration(seconds: 3)),
        upload: 500,
      );
      expect(
        _points(tester).length,
        3,
        reason: 'stale sessions never append synthetic samples',
      );
      expect(
        find.byKey(const ValueKey('home-activity-state-stale')),
        findsOneWidget,
      );
      fixture.status
        ..setSnapshot(_chartSnapshot(generation: 8))
        ..setStale(false);
      await tester.pump();
      await _feed(
        tester,
        fixture.status,
        base.add(const Duration(seconds: 10)),
        base.add(const Duration(seconds: 9)),
        upload: 300,
      );
      await tester.pumpAndSettle();
      final points = _points(tester);
      expect(
        points.length,
        1,
        reason: 'a network generation switch starts a clean chart',
      );
      expect(points.single.up, 300);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'window sliding trims old samples and keeps the latest 60s range',
    (tester) async {
      final fixture = await _fixture(tester);
      addTearDown(fixture.dispose);
      await _pump(tester, fixture);
      final base = DateTime.utc(2026, 1, 1, 12);
      for (var i = 0; i < 70; i++) {
        await _feed(
          tester,
          fixture.status,
          base.add(Duration(seconds: i + 1)),
          base.add(Duration(seconds: i)),
          upload: 100,
          download: 200,
        );
      }
      await tester.pumpAndSettle();
      final points = _points(tester);
      expect(points.length, lessThanOrEqualTo(61));
      final end = base.add(const Duration(seconds: 70));
      expect(points.last.at, end);
      final cutoff = end.subtract(const Duration(seconds: 60));
      for (final point in points) {
        expect(point.at.isAfter(cutoff), isTrue);
      }
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'only the latest valid endpoint gets a marker and stays inside the plot',
    (tester) async {
      final fixture = await _fixture(tester);
      addTearDown(fixture.dispose);
      await _pump(tester, fixture);
      final base = DateTime.utc(2026, 1, 1, 12);
      final end = base.add(const Duration(seconds: 70));
      await _feed(
        tester,
        fixture.status,
        base.add(const Duration(seconds: 20)),
        base.add(const Duration(seconds: 10)),
        upload: 0,
        download: 256,
      );
      await _feed(
        tester,
        fixture.status,
        end,
        base.add(const Duration(seconds: 50)),
        upload: 0,
        download: 256,
      );
      await tester.pumpAndSettle();
      const plotSize = Size(480, 114);
      final raster = await _raster(tester, plotSize);
      // Earlier run end is at 10s into the 60s window, value 256 with axis ceiling 1024 (one quarter height).
      const inset = 7.0;
      const bottom = 114.0 - inset;
      final y = bottom - (bottom - inset) * 0.25;
      final x = inset + (480 - inset * 2) * (10 / 60);
      expect(
        raster.anyNonWhite(
          (x - 6).round(),
          (x + 6).round(),
          (y - 6).round(),
          (y - 4).round(),
        ),
        isFalse,
        reason: 'an earlier segment end must not carry a marker glow',
      );
      expect(
        raster.anyNonWhite(478, 479, (y - 4).round(), (y + 4).round()),
        isFalse,
        reason: 'curve and latest marker must stay inside the right inset',
      );
      expect(
        raster.anyNonWhite(
          (x - 1).round(),
          (x + 5).round(),
          (y - 1).round(),
          (y + 1).round(),
        ),
        isTrue,
        reason: 'the series itself stays intact across a genuine gap',
      );
    },
  );

  testWidgets(
    'jitter gap does not split a run into separate endpoint markers',
    (tester) async {
      final fixture = await _fixture(tester);
      addTearDown(fixture.dispose);
      await _pump(tester, fixture);
      final base = DateTime.utc(2026, 1, 1, 12);
      await _feed(
        tester,
        fixture.status,
        base.add(const Duration(seconds: 20)),
        base.add(const Duration(seconds: 10)),
        upload: 0,
        download: 256,
      );
      await _feed(
        tester,
        fixture.status,
        base.add(const Duration(seconds: 30, milliseconds: 4)),
        base.add(const Duration(seconds: 20, milliseconds: 4)),
        upload: 0,
        download: 256,
      );
      await tester.pumpAndSettle();
      const plotSize = Size(480, 114);
      final raster = await _raster(tester, plotSize);
      const inset = 7.0;
      const bottom = 114.0 - inset;
      final end = base.add(const Duration(seconds: 30, milliseconds: 4));
      final firstEnd = base.add(const Duration(seconds: 20));
      final y = bottom - (bottom - inset) * 0.25;
      final fraction =
          firstEnd
              .difference(end.subtract(const Duration(seconds: 60)))
              .inMicroseconds /
          const Duration(seconds: 60).inMicroseconds;
      final x = inset + (480 - inset * 2) * fraction;
      expect(
        raster.anyNonWhite(
          (x - 6).round(),
          (x + 6).round(),
          (y - 6).round(),
          (y - 4).round(),
        ),
        isFalse,
        reason:
            '4ms jitter must be treated as contiguous, not a marker boundary',
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('true missing sampling keeps a real gap and does not bridge it', (
    tester,
  ) async {
    final fixture = await _fixture(tester);
    addTearDown(fixture.dispose);
    await _pump(tester, fixture);
    final base = DateTime.utc(2026, 1, 1, 12);
    await _feed(
      tester,
      fixture.status,
      base.add(const Duration(seconds: 30)),
      base.add(const Duration(seconds: 20)),
      upload: 0,
      download: 256,
    );
    await _feed(
      tester,
      fixture.status,
      base.add(const Duration(seconds: 50)),
      base.add(const Duration(seconds: 43)),
      upload: 0,
      download: 256,
    );
    await tester.pumpAndSettle();
    const plotSize = Size(480, 114);
    final raster = await _raster(tester, plotSize);
    const inset = 7.0;
    const bottom = 114.0 - inset;
    final y = bottom - (bottom - inset) * 0.25;
    // Probe the middle of the genuine 13s gap at 36.5s (0.775 window fraction).
    final x = (inset + (480 - inset * 2) * 0.775).round();
    expect(
      raster.anyNonWhite(x - 3, x + 3, (y - 8).round(), (y + 8).round()),
      isFalse,
      reason: 'a true missing interval must stay blank, never bridged',
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'upload and download overlap both remain drawn without exception',
    (tester) async {
      final fixture = await _fixture(tester);
      addTearDown(fixture.dispose);
      await _pump(tester, fixture);
      final base = DateTime.utc(2026, 1, 1, 12);
      await _feed(
        tester,
        fixture.status,
        base.add(const Duration(seconds: 10)),
        base.add(const Duration(seconds: 0)),
        upload: 256,
        download: 0,
      );
      await tester.pumpAndSettle();
      final downOnly = await _raster(tester, const Size(480, 114));
      await _feed(
        tester,
        fixture.status,
        base.add(const Duration(seconds: 20)),
        base.add(const Duration(seconds: 10)),
        upload: 256,
        download: 256,
      );
      await tester.pumpAndSettle();
      final overlap = await _raster(tester, const Size(480, 114));
      var differs = false;
      for (var y = 0; y < overlap.height && !differs; y++) {
        for (var x = 0; x < overlap.width; x++) {
          if (overlap.pixel(x, y) != downOnly.pixel(x, y)) {
            differs = true;
            break;
          }
        }
      }
      expect(differs, isTrue);
      final points = _points(tester);
      expect(points.length, 2);
      expect(points.last.up, 256);
      expect(points.last.down, 256);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'traffic details uses the same gap, marker and clip-safe painter',
    (tester) async {
      final fixture = await _fixture(tester);
      addTearDown(fixture.dispose);
      await _pump(tester, fixture);
      final details = find.byKey(const Key('home-traffic-details'));
      await tester.ensureVisible(details);
      await tester.pumpAndSettle();
      await tester.tap(details);
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('traffic-details-back')), findsOneWidget);
      final base = DateTime.utc(2026, 1, 1, 12);
      for (var i = 0; i < 12; i++) {
        await _feed(
          tester,
          fixture.status,
          base.add(Duration(seconds: (i + 1) * 5)),
          base.add(Duration(seconds: i * 5)),
          upload: 102,
          download: 102,
        );
      }
      await tester.pumpAndSettle();
      final plot = find.byKey(const Key('home-activity-plot'));
      expect(plot, findsOneWidget);
      expect(tester.getSize(plot).height, 176);
      final points = _points(tester);
      expect(points.length, 12);
      expect(points.last.up, 102);
      expect(points.last.down, 102);
      final painter = tester.widget<CustomPaint>(plot).painter as dynamic;
      expect((painter.points as List).length, 12);
      expect(tester.takeException(), isNull);
    },
  );
}

Future<void> _captureChart(WidgetTester tester) async {
  debugDisableShadows = false;
  tester.view.physicalSize = const Size(866, 575);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  _manifest.clear();
  for (final dark in [false, true]) {
    final label = dark ? 'dark' : 'light';
    final start = DateTime.utc(2026, 1, 1, 12);
    final stores = await _realStores(tester, start: start);
    addTearDown(stores.dispose);
    await tester.runAsync(() async {
      await stores.status.refresh(silent: true);
    });
    await tester.pumpWidget(
      _hostFor(
        settings: stores.settings,
        status: stores.status,
        history: stores.history,
        dark: dark,
      ),
    );
    await tester.pumpAndSettle();
    var upload = 100000;
    var download = 200000;
    for (var second = 1; second <= 60; second++) {
      if (second % 5 == 0) {
        upload += 102;
        download += 102;
        stores.api.snapshot = _chartSnapshot(
          upload: upload,
          download: download,
        );
      }
      stores.clock.value = start.add(Duration(seconds: second));
      await tester.runAsync(() async {
        await stores.status.refresh(silent: true);
      });
      await tester.pump(const Duration(milliseconds: 16));
    }
    await tester.pumpAndSettle();
    final plot = find.byKey(const Key('home-activity-plot'));
    await tester.ensureVisible(plot);
    await tester.pumpAndSettle();
    final points = _points(tester);
    await _save(
      tester,
      'home_low_flow_60s_866x575_$label',
      scene: 'home low-flow 60s chart',
      dark: dark,
      state: 'measured 0.1KB/s bursts every 5s; zero intervals are valid',
      points: points,
    );
    final details = find.byKey(const Key('home-traffic-details'));
    await tester.ensureVisible(details);
    await tester.pumpAndSettle();
    await tester.tap(details);
    await tester.pumpAndSettle();
    for (var second = 61; second <= 120; second++) {
      if (second % 5 == 0) {
        upload += 102;
        download += 102;
        stores.api.snapshot = _chartSnapshot(
          upload: upload,
          download: download,
        );
      }
      stores.clock.value = start.add(Duration(seconds: second));
      await tester.runAsync(() async {
        await stores.status.refresh(silent: true);
      });
      await tester.pump(const Duration(milliseconds: 16));
    }
    await tester.pumpAndSettle();
    final detailPoints = _points(tester);
    await _save(
      tester,
      'details_low_flow_60s_866x575_$label',
      scene: 'traffic details low-flow 60s chart',
      dark: dark,
      state: 'measured details chart; same painter and sampling source',
      points: detailPoints,
    );
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  }
  await tester.runAsync(() async {
    final file = File('${_dir!}${Platform.pathSeparator}manifest.json');
    await file.parent.create(recursive: true);
    await file.writeAsString(
      const JsonEncoder.withIndent('  ').convert(_manifest),
      flush: true,
    );
  });
  debugDisableShadows = true;
}

void main() {
  setUpAll(_loadFonts);
  testWidgets(
    'live ribbon follows measured direction, stops at zero and stale',
    (tester) async {
      final f = await _fixture(tester);
      addTearDown(f.dispose);
      await _pump(tester, f);
      final ribbon = find.byKey(const Key('live-transfer-ribbon'));
      dynamic painter() => tester.widget<CustomPaint>(ribbon).painter;
      final base = DateTime.utc(2026);
      for (var i = 1; i <= 3; i++) {
        final up = i == 1 ? 90000 : 0;
        final down = i == 2 ? 1000 : 0;
        await _feed(
          tester,
          f.status,
          base.add(Duration(seconds: i)),
          base.add(Duration(seconds: i - 1)),
          upload: up,
          download: down,
        );
        await tester.pump(const Duration(milliseconds: 300));
        expect(ribbon, findsOneWidget);
        expect(painter().upload, up);
        expect(painter().download, down);
        expect(painter().pulse.isAnimating, i < 3);
        if (i == 1) {
          await tester.pump(const Duration(seconds: 1));
          expect(painter().pulse.isAnimating, isFalse);
        }
      }
      f.status.setStale(true);
      await tester.pump();
      expect(ribbon, findsNothing);
      await tester.pumpAndSettle();
    },
  );
  _registerRegressionTests();
  _registerWidgetTests();
  if (_dir == null || _dir!.isEmpty) {
    test('chart C capture is opt-in', () {}, skip: 'set P2WLAN_CHART_C_DIR');
  } else {
    testWidgets('capture chart C low-flow before/after', (tester) async {
      await _captureChart(tester);
    });
  }
}

Future<void> _loadFonts() async {
  final sdk = _materialFonts();
  Future<void> register(String family, List<File> files) async {
    final loader = FontLoader(family);
    for (final file in files) {
      if (file.existsSync()) {
        loader.addFont(
          file.readAsBytes().then(
            (b) => ByteData.sublistView(Uint8List.fromList(b)),
          ),
        );
      }
    }
    await loader.load();
  }

  final roboto = [
    File('$sdk/Roboto-Regular.ttf'),
    File('$sdk/Roboto-Medium.ttf'),
    File('$sdk/Roboto-Bold.ttf'),
  ];
  for (final family in const [
    'Roboto',
    'SF Pro Text',
    'Segoe UI',
    'Noto Sans',
  ]) {
    await register(family, roboto);
  }
  await register('MaterialIcons', [File('$sdk/MaterialIcons-Regular.otf')]);
  final cjk = [
    File('test/fonts/NotoSansSC-Regular.ttf'),
    File('test/fonts/NotoSansSC-SemiBold.ttf'),
  ];
  for (final family in const [
    'Noto Sans SC',
    'Noto Sans TC',
    'Noto Sans JP',
    'Noto Sans KR',
    'PingFang SC',
    'PingFang TC',
    'Hiragino Sans',
    'Apple SD Gothic Neo',
    'Microsoft YaHei UI',
    'Microsoft YaHei',
    'Arial',
    'sans-serif',
  ]) {
    await register(family, cjk);
  }
}

String _materialFonts() {
  final candidates = <String>[
    if (Platform.environment['FLUTTER_ROOT'] case final root?)
      '$root/bin/cache/artifacts/material_fonts',
    '${File(Platform.resolvedExecutable).parent.parent.parent.path}/artifacts/material_fonts',
  ];
  for (final candidate in candidates) {
    if (Directory(candidate).existsSync()) return candidate;
  }
  throw StateError('material_fonts not found');
}
