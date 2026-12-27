import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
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
import 'package:p2wlan_flutter_client/features/diagnostics/diagnostics_page.dart';

/// Opt-in C-group visual evidence rendered from real production widgets with
/// simulated fixtures. Run with `P2WLAN_UI_C_SCREENSHOT_DIR=<dir>`.
const _rootKey = ValueKey('c-visual-root');
const _roomToken = 'a.eyJ1c2VyX2lkIjoib3duZXIifQ.b';
final _desktop = PlatformCapabilities.fromPlatform('macos');
final _mobile = PlatformCapabilities.fromPlatform('android');
final _dir = Platform.environment['P2WLAN_UI_C_SCREENSHOT_DIR']?.trim();
final _motionDir = Platform.environment['P2WLAN_UI_C_MOTION_DIR']?.trim();

void main() {
  setUpAll(_loadFonts);
  if (_dir == null || _dir?.isEmpty == true) {
    test(
      'visual evidence capture is opt-in',
      () {},
      skip: 'set P2WLAN_UI_C_SCREENSHOT_DIR',
    );
  } else {
    testWidgets('capture C screenshots', (tester) async {
      final cases =
          <
            ({
              String name,
              Size size,
              String language,
              bool dark,
              double scale,
              String kind,
              bool longNames,
            })
          >[
            (
              name: 'dashboard-desktop-light-zh',
              size: const Size(1280, 800),
              language: 'zh-Hans',
              dark: false,
              scale: 1,
              kind: 'connected',
              longNames: false,
            ),
            (
              name: 'dashboard-desktop-dark-en',
              size: const Size(1280, 800),
              language: 'en',
              dark: true,
              scale: 1,
              kind: 'connected',
              longNames: false,
            ),
            (
              name: 'dashboard-desktop-1440-light-en',
              size: const Size(1440, 900),
              language: 'en',
              dark: false,
              scale: 1,
              kind: 'connected',
              longNames: false,
            ),
            (
              name: 'dashboard-desktop-1024-dark-zh',
              size: const Size(1024, 768),
              language: 'zh-Hans',
              dark: true,
              scale: 1,
              kind: 'connected',
              longNames: false,
            ),
            (
              name: 'dashboard-desktop-800-light-en',
              size: const Size(800, 600),
              language: 'en',
              dark: false,
              scale: 1,
              kind: 'connected',
              longNames: false,
            ),
            (
              name: 'dashboard-min-680-light-en-offline',
              size: const Size(680, 500),
              language: 'en',
              dark: false,
              scale: 1,
              kind: 'unreachable',
              longNames: false,
            ),
            (
              name: 'dashboard-min-680-dark-zh-offline',
              size: const Size(680, 500),
              language: 'zh-Hans',
              dark: true,
              scale: 1,
              kind: 'unreachable',
              longNames: false,
            ),
            (
              name: 'dashboard-mobile-390-light-zh',
              size: const Size(390, 844),
              language: 'zh-Hans',
              dark: false,
              scale: 1,
              kind: 'mobile',
              longNames: false,
            ),
            (
              name: 'dashboard-mobile-390-dark-en',
              size: const Size(390, 844),
              language: 'en',
              dark: true,
              scale: 1,
              kind: 'mobile',
              longNames: false,
            ),
            (
              name: 'dashboard-desktop-200-light-zh',
              size: const Size(1280, 1320),
              language: 'zh-Hans',
              dark: false,
              scale: 2,
              kind: 'connected',
              longNames: false,
            ),
            (
              name: 'dashboard-desktop-long-dark-en',
              size: const Size(1280, 800),
              language: 'en',
              dark: true,
              scale: 1,
              kind: 'connected',
              longNames: true,
            ),
            (
              name: 'dashboard-desktop-light-zh-hant',
              size: const Size(1024, 768),
              language: 'zh-Hant',
              dark: false,
              scale: 1,
              kind: 'connected',
              longNames: false,
            ),
            (
              name: 'dashboard-desktop-dark-ja',
              size: const Size(1024, 768),
              language: 'ja',
              dark: true,
              scale: 1,
              kind: 'connected',
              longNames: false,
            ),
            (
              name: 'dashboard-desktop-light-ko',
              size: const Size(1024, 768),
              language: 'ko',
              dark: false,
              scale: 1,
              kind: 'connected',
              longNames: false,
            ),
            (
              name: 'dashboard-traffic-desktop-light-zh',
              size: const Size(1280, 800),
              language: 'zh-Hans',
              dark: false,
              scale: 1,
              kind: 'traffic',
              longNames: false,
            ),
            (
              name: 'dashboard-traffic-desktop-dark-en',
              size: const Size(1280, 800),
              language: 'en',
              dark: true,
              scale: 1,
              kind: 'traffic',
              longNames: false,
            ),
            (
              name: 'dashboard-traffic-mobile-light-zh',
              size: const Size(390, 844),
              language: 'zh-Hans',
              dark: false,
              scale: 1,
              kind: 'traffic-mobile',
              longNames: false,
            ),
            (
              name: 'diagnostics-desktop-light-zh',
              size: const Size(1280, 800),
              language: 'zh-Hans',
              dark: false,
              scale: 1,
              kind: 'diagnostics',
              longNames: false,
            ),
            (
              name: 'diagnostics-min-dark-en-unreachable',
              size: const Size(680, 500),
              language: 'en',
              dark: true,
              scale: 1,
              kind: 'diagnostics-unreachable',
              longNames: false,
            ),
            (
              name: 'diagnostics-mobile-light-en',
              size: const Size(390, 844),
              language: 'en',
              dark: false,
              scale: 1,
              kind: 'diagnostics-mobile',
              longNames: false,
            ),
          ];
      for (final item in cases) {
        final isTraffic =
            item.kind == 'traffic' || item.kind == 'traffic-mobile';
        final stores = isTraffic
            ? await _trafficStores(tester, language: item.language)
            : await _stores(
                tester,
                language: item.language,
                health:
                    item.kind != 'unreachable' &&
                    item.kind != 'diagnostics-unreachable',
                longNames: item.longNames,
              );
        addTearDown(stores.dispose);
        tester.view.physicalSize = item.size;
        tester.view.devicePixelRatio = 1;
        final Widget child;
        if (item.kind.startsWith('diagnostics')) {
          final caps = item.kind == 'diagnostics-mobile' ? _mobile : _desktop;
          child = DiagnosticsPage(
            statusStore: stores.statusStore,
            capabilities: caps,
          );
        } else {
          final caps = item.kind == 'mobile' || item.kind == 'traffic-mobile'
              ? _mobile
              : _desktop;
          child = DashboardPage(
            settingsStore: stores.settingsStore,
            statusStore: stores.statusStore,
            capabilities: caps,
          );
        }
        await tester.pumpWidget(
          RepaintBoundary(
            key: _rootKey,
            child: MaterialApp(
              debugShowCheckedModeBanner: false,
              theme: AppTheme.lightTheme.copyWith(
                platform: TargetPlatform.macOS,
              ),
              darkTheme: AppTheme.darkTheme.copyWith(
                platform: TargetPlatform.macOS,
              ),
              themeMode: item.dark ? ThemeMode.dark : ThemeMode.light,
              home: Builder(
                builder: (context) {
                  final media = MediaQuery.of(context);
                  return MediaQuery(
                    data: media.copyWith(
                      size: item.size,
                      textScaler: TextScaler.linear(item.scale),
                    ),
                    child: AppStringsScope(
                      strings: AppStrings.fromCode(item.language),
                      child: Scaffold(body: child),
                    ),
                  );
                },
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        if (isTraffic) {
          await _seedTraffic(tester, stores.statusStore as _VisualStatus);
          await tester.pumpAndSettle();
        }
        expect(tester.takeException(), isNull, reason: item.name);
        await _save(tester, '${item.name}.png');
      }
    });
  }

  if (_motionDir == null || _motionDir?.isEmpty == true) {
    test(
      'motion evidence capture is opt-in',
      () {},
      skip: 'set P2WLAN_UI_C_MOTION_DIR',
    );
  } else {
    testWidgets('capture C motion frames', (tester) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final entries = <Map<String, Object>>[];

      Future<Uint8List> capture(
        String name,
        int simulatedMs,
        String phase, {
        Map<String, Object>? extra,
      }) async {
        final bytes = await _capturePng(tester, _rootKey);
        await tester.runAsync(() async {
          final file = File('${_motionDir!}${Platform.pathSeparator}$name');
          await file.parent.create(recursive: true);
          await file.writeAsBytes(bytes, flush: true);
        });
        entries.add({
          'name': name,
          'simulated_ms': simulatedMs,
          'phase': phase,
          ...?extra,
        });
        return bytes;
      }

      // 1) Offline static + connecting -> connected via shared double-ring.
      final stores = await _trafficStores(tester, language: 'zh-Hans');
      addTearDown(stores.dispose);
      final status = stores.statusStore as _VisualStatus;
      final snapshot = status.primary!;
      status
        ..daemonBusyValue = false
        ..setPrimary(null);
      await _pumpMotionApp(
        tester,
        stores: stores,
        status: status,
        reduceMotion: false,
        tickerEnabled: true,
      );
      await tester.pumpAndSettle(
        const Duration(milliseconds: 100),
        EnginePhase.sendSemanticsUpdate,
        const Duration(seconds: 2),
      );
      final offlineStart = await capture('offline-0000.png', 0, 'offline');
      await tester.pump(const Duration(milliseconds: 600));
      final offlineLater = await capture('offline-0600.png', 600, 'offline');
      expect(
        _bytesEqual(offlineStart, offlineLater),
        isTrue,
        reason: 'offline state must stay static',
      );

      status.setDaemonBusy(true);
      status.setPrimary(snapshot);
      await tester.pump();
      await capture('connecting-0000.png', 0, 'connecting');
      await tester.pump(const Duration(milliseconds: 80));
      await capture('connecting-0080.png', 80, 'connecting');

      // Entering connected starts the shared one-shot 760ms handshake.
      status.setDaemonBusy(false);
      await tester.pump();
      var elapsed = 0;
      await capture('enter-0000.png', elapsed, 'enter');
      for (final step in [80, 100, 140, 200, 280, 200]) {
        await tester.pump(Duration(milliseconds: step));
        elapsed += step;
        await capture(
          'enter-${elapsed.toString().padLeft(4, '0')}.png',
          elapsed,
          'enter',
        );
      }
      await tester.pumpAndSettle(
        const Duration(milliseconds: 100),
        EnginePhase.sendSemanticsUpdate,
        const Duration(seconds: 3),
      );
      await capture('enter-settled.png', elapsed + 300, 'enter');

      // 2) Cancel an in-flight handshake, settle offline, then re-enter.
      status.setDaemonBusy(true);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 40));
      status.setDaemonBusy(false);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 150));
      await capture('cancel-0000.png', 150, 'cancel');
      status.setDaemonBusy(true);
      await tester.pump();
      await capture('cancel-0120.png', 120, 'cancel');
      await tester.pump(const Duration(milliseconds: 90));
      await capture('cancel-0210.png', 210, 'cancel');
      // Connecting shows the existing spinner; wait a fixed window instead of
      // pumpAndSettle while that spinner is intentionally active.
      await tester.pump(const Duration(milliseconds: 500));
      await capture('cancel-settled.png', 400, 'cancel');
      status.setDaemonBusy(false);
      await tester.pump();
      await capture('reenter-0000.png', 0, 'reenter');
      await tester.pump(const Duration(milliseconds: 180));
      await capture('reenter-0180.png', 180, 'reenter');
      await tester.pumpAndSettle(
        const Duration(milliseconds: 100),
        EnginePhase.sendSemanticsUpdate,
        const Duration(seconds: 3),
      );
      await capture('reenter-settled.png', 500, 'reenter');

      // 3) Real measured traffic samples drive the production chart frames.
      final trafficStores = await _trafficStores(tester, language: 'zh-Hans');
      addTearDown(trafficStores.dispose);
      final trafficStatus = trafficStores.statusStore as _VisualStatus;
      await _pumpMotionApp(
        tester,
        stores: trafficStores,
        status: trafficStatus,
        reduceMotion: false,
        tickerEnabled: true,
      );
      await tester.pumpAndSettle(
        const Duration(milliseconds: 100),
        EnginePhase.sendSemanticsUpdate,
        const Duration(seconds: 2),
      );
      await capture(
        'traffic-0000.png',
        0,
        'traffic',
        extra: const {'update': 0, 'state': 'collecting'},
      );
      final base = DateTime.utc(2026, 1, 1, 12);
      var trafficMs = 200;
      for (var index = 0; index < 12; index++) {
        final end = base.add(Duration(seconds: (index + 1) * 5));
        final start = base.add(Duration(seconds: index * 5));
        final rates = _trafficRatesAt(index, 12);
        trafficStatus
          ..sampledAt = end
          ..sampledFrom = start
          ..rates = rates;
        trafficStatus.bumpTraffic();
        await tester.pump();
        final up = rates.values.fold<int>(
          0,
          (sum, rate) => sum + rate.uploadBytesPerSecond,
        );
        final down = rates.values.fold<int>(
          0,
          (sum, rate) => sum + rate.downloadBytesPerSecond,
        );
        final meta = <String, Object>{
          'update': index + 1,
          'up_bps': up,
          'down_bps': down,
          'source': 'injected_measured_fixture_samples',
        };
        await capture(
          'traffic-u${index + 1}-000.png',
          trafficMs,
          'traffic',
          extra: meta,
        );
        await tester.pump(const Duration(milliseconds: 90));
        await capture(
          'traffic-u${index + 1}-090.png',
          trafficMs + 90,
          'traffic',
          extra: meta,
        );
        await tester.pumpAndSettle(
          const Duration(milliseconds: 100),
          EnginePhase.sendSemanticsUpdate,
          const Duration(seconds: 2),
        );
        trafficMs += 300;
      }
      await capture(
        'traffic-settled.png',
        trafficMs,
        'traffic',
        extra: const {'update': 12, 'state': 'settled'},
      );

      // 4) Reduced motion: connecting -> connected must stay static.
      final reducedStores = await _trafficStores(tester, language: 'zh-Hans');
      addTearDown(reducedStores.dispose);
      final reducedStatus = reducedStores.statusStore as _VisualStatus;
      reducedStatus.daemonBusyValue = true;
      await _pumpMotionApp(
        tester,
        stores: reducedStores,
        status: reducedStatus,
        reduceMotion: true,
        tickerEnabled: true,
      );
      await tester.pumpAndSettle(
        const Duration(milliseconds: 100),
        EnginePhase.sendSemanticsUpdate,
        const Duration(seconds: 2),
      );
      reducedStatus.setDaemonBusy(false);
      await tester.pump();
      await tester.pumpAndSettle(
        const Duration(milliseconds: 100),
        EnginePhase.sendSemanticsUpdate,
        const Duration(seconds: 2),
      );
      final reducedStart = await capture('reduced-0000.png', 0, 'reduced');
      await tester.pump(const Duration(milliseconds: 600));
      final reducedLater = await capture('reduced-0600.png', 600, 'reduced');
      expect(
        _bytesEqual(reducedStart, reducedLater),
        isTrue,
        reason: 'reduced motion must not animate the handshake',
      );

      // 5) Offscreen/background TickerMode must also stay static.
      final offscreenStores = await _trafficStores(tester, language: 'zh-Hans');
      addTearDown(offscreenStores.dispose);
      final offscreenStatus = offscreenStores.statusStore as _VisualStatus;
      offscreenStatus.daemonBusyValue = true;
      await _pumpMotionApp(
        tester,
        stores: offscreenStores,
        status: offscreenStatus,
        reduceMotion: false,
        tickerEnabled: false,
      );
      await tester.pumpAndSettle(
        const Duration(milliseconds: 100),
        EnginePhase.sendSemanticsUpdate,
        const Duration(seconds: 2),
      );
      offscreenStatus.setDaemonBusy(false);
      await tester.pump();
      await tester.pumpAndSettle(
        const Duration(milliseconds: 100),
        EnginePhase.sendSemanticsUpdate,
        const Duration(seconds: 2),
      );
      final offStart = await capture('ticker-off-0000.png', 0, 'ticker-off');
      await tester.pump(const Duration(milliseconds: 600));
      final offLater = await capture('ticker-off-0600.png', 600, 'ticker-off');
      expect(
        _bytesEqual(offStart, offLater),
        isTrue,
        reason: 'disabled TickerMode must not animate offscreen',
      );

      await tester.runAsync(() async {
        final file = File(
          '${_motionDir!}${Platform.pathSeparator}motion-manifest.json',
        );
        await file.writeAsString(
          const JsonEncoder.withIndent('  ').convert({
            'clock': 'deterministic_flutter_test_pump_simulated_ms',
            'theme': 'light',
            'language': 'zh-Hans',
            'viewport': '1280x800',
            'note': 'Actual production DashboardPage frames driven by shared P2WlanConnectionVisual; traffic frames are production chart renders from injected measured fixture samples. Simulated timestamps, not wall-clock performance measurements.',
            'shared_visual': [
              'P2WlanConnectionVisual',
              'P2WlanDoubleRing',
              'P2WlanHandshakeTrace',
            ],
            'frames': entries,
          }),
        );
      });
    });
  }
}

Future<void> _save(WidgetTester tester, String name) async {
  final bytes = await _capturePng(tester, _rootKey);
  await tester.runAsync(() async {
    final file = File('${_dir!}${Platform.pathSeparator}$name');
    await file.parent.create(recursive: true);
    await file.writeAsBytes(bytes, flush: true);
  });
}

Map<String, PeerTransferRate> _trafficRatesAt(int index, int total) {
  final wave = index / (total - 1);
  return {
    'peer-direct-001': PeerTransferRate(
      uploadBytesPerSecond: (18000 + 9000 * math.sin(wave * math.pi)).round(),
      downloadBytesPerSecond: (42000 + 24000 * math.cos(wave * math.pi * 1.35))
          .round(),
    ),
    'peer-relay-002': PeerTransferRate(
      uploadBytesPerSecond: (3000 + 2200 * wave).round(),
      downloadBytesPerSecond: (7000 + 5000 * wave).round(),
    ),
  };
}

Future<void> _seedTraffic(WidgetTester tester, _VisualStatus status) async {
  final base = DateTime.utc(2026, 1, 1, 12);
  for (var index = 0; index < 12; index++) {
    final end = base.add(Duration(seconds: (index + 1) * 5));
    final start = base.add(Duration(seconds: index * 5));
    status
      ..sampledAt = end
      ..sampledFrom = start
      ..rates = _trafficRatesAt(index, 12);
    status.bumpTraffic();
    await tester.pump(const Duration(milliseconds: 16));
  }
  await tester.pumpAndSettle();
}

Future<_Stores> _trafficStores(
  WidgetTester tester, {
  required String language,
}) async {
  final snapshot = await tester.runAsync(_loadSnapshot);
  final tempDir = Directory.systemTemp.createTempSync(
    'p2wlan_c_visual_traffic_',
  );
  final settingsStore = SettingsStore(
    settingsFile: File('${tempDir.path}/settings.json'),
    tokenRepository: InMemorySecureTokenRepository(),
    resolveSystemLanguageCode: () => language,
  );
  await tester.runAsync(settingsStore.load);
  await tester.runAsync(
    () => settingsStore.updateSettings(
      settingsStore.settings.copyWith(
        controlServer: 'https://control.example.com',
        languageCode: language,
        authToken: _roomToken,
        deviceName: 'demo-workstation',
      ),
    ),
  );
  final parallel = ParallelRooms(
    readSettings: () => settingsStore.settings,
    runtimeFactory: (_) => throw UnimplementedError('visual fixture'),
    supported: false,
    refreshInterval: Duration.zero,
  );
  final status = _VisualStatus(settingsStore, parallel)..setPrimary(snapshot!);
  return _Stores(tempDir, settingsStore, status);
}

class _VisualStatus extends StatusStore {
  _VisualStatus(SettingsStore settings, ParallelRooms rooms)
    : super(
        settingsStore: settings,
        parallelRooms: rooms,
        diagnosticsApi: DiagnosticsApi(),
        enableEventPolling: false,
        enableFreshnessTimer: false,
      );

  DiagnosticsSnapshot? primary;
  bool daemonBusyValue = false;
  int sessionRevisionValue = 0;
  int trafficRevision = 0;
  DateTime? sampledAt;
  DateTime? sampledFrom;
  Map<String, PeerTransferRate> rates = const {};

  void setPrimary(DiagnosticsSnapshot? snapshot) {
    primary = snapshot;
    notifyListeners();
  }

  void setDaemonBusy(bool value) {
    daemonBusyValue = value;
    notifyListeners();
  }

  void bumpTraffic() {
    trafficRevision += 1;
    notifyListeners();
  }

  @override
  int get sessionRevision => sessionRevisionValue;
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
  DiagnosticsSnapshot? get snapshot => primary;
  @override
  bool get healthReachable => primary != null;
  @override
  bool get daemonReachable => primary != null;
  @override
  bool get daemonBusy => daemonBusyValue;
  @override
  bool get daemonStarting => daemonBusyValue;
}

Future<void> _pumpMotionApp(
  WidgetTester tester, {
  required _Stores stores,
  required _VisualStatus status,
  required bool reduceMotion,
  required bool tickerEnabled,
}) async {
  await tester.pumpWidget(
    RepaintBoundary(
      key: _rootKey,
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: AppTheme.lightTheme.copyWith(platform: TargetPlatform.macOS),
        home: Builder(
          builder: (context) {
            return MediaQuery(
              data: MediaQuery.of(context).copyWith(
                size: const Size(1280, 800),
                textScaler: TextScaler.noScaling,
                disableAnimations: reduceMotion,
              ),
              child: TickerMode(
                enabled: tickerEnabled,
                child: AppStringsScope(
                  strings: AppStrings.fromCode('zh-Hans'),
                  child: Scaffold(
                    body: DashboardPage(
                      settingsStore: stores.settingsStore,
                      statusStore: status,
                      capabilities: _desktop,
                    ),
                  ),
                ),
              ),
            );
          },
        ),
      ),
    ),
  );
}

bool _bytesEqual(Uint8List left, Uint8List right) {
  if (left.length != right.length) return false;
  for (var i = 0; i < left.length; i++) {
    if (left[i] != right[i]) return false;
  }
  return true;
}

Future<Uint8List> _capturePng(WidgetTester tester, Key key) async {
  await tester.pump();
  final boundary = tester.renderObject<RenderRepaintBoundary>(find.byKey(key));
  final image = await tester.runAsync(() => boundary.toImage(pixelRatio: 1));
  final bytes = await tester.runAsync(
    () => image!.toByteData(format: ui.ImageByteFormat.png),
  );
  image?.dispose();
  return bytes!.buffer.asUint8List();
}

class _Stores {
  _Stores(this.tempDir, this.settingsStore, this.statusStore);
  final Directory tempDir;
  final SettingsStore settingsStore;
  final StatusStore statusStore;
  void dispose() {
    statusStore.dispose();
    settingsStore.dispose();
    if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
  }
}

Future<_Stores> _stores(
  WidgetTester tester, {
  required String language,
  required bool health,
  required bool longNames,
}) async {
  final base = await tester.runAsync(_loadSnapshot);
  var raw = base!.raw;
  if (longNames) {
    raw = jsonDecode(jsonEncode(raw)) as Map<String, dynamic>;
    final peers = raw['peers'] as List<dynamic>;
    for (var i = 0; i < peers.length; i++) {
      final peer = peers[i] as Map<String, dynamic>;
      peer['device_name'] = i == 0
          ? 'Engineering-Workstation-Ultra-Long-Name-North-Wing-01'
          : 'Home-NAS-Backup-Archive-With-Very-Long-Label-02';
    }
  }
  final snapshot = DiagnosticsSnapshot.fromJson(raw);
  final tempDir = Directory.systemTemp.createTempSync('p2wlan_c_visual_');
  final settingsStore = SettingsStore(
    settingsFile: File('${tempDir.path}/settings.json'),
    tokenRepository: InMemorySecureTokenRepository(),
    resolveSystemLanguageCode: () => language,
  );
  await tester.runAsync(settingsStore.load);
  await tester.runAsync(
    () => settingsStore.updateSettings(
      settingsStore.settings.copyWith(
        controlServer: 'https://control.example.com',
        languageCode: language,
        authToken: _roomToken,
        deviceName: longNames
            ? 'Engineering-Workstation-Ultra-Long-Name-North-Wing-01'
            : 'demo-workstation',
      ),
    ),
  );
  final api = _FakeApi(health: health, snapshot: snapshot);
  final parallel = ParallelRooms(
    readSettings: () => settingsStore.settings,
    runtimeFactory: (_) => throw UnimplementedError('visual fixture'),
    supported: false,
    refreshInterval: Duration.zero,
  );
  final statusStore = StatusStore(
    settingsStore: settingsStore,
    diagnosticsApi: api,
    daemonController: _FakeDaemon(api),
    parallelRooms: parallel,
    autoRefreshInterval: const Duration(minutes: 5),
    enableFreshnessTimer: false,
  );
  await tester.runAsync(statusStore.refresh);
  return _Stores(tempDir, settingsStore, statusStore);
}

Future<DiagnosticsSnapshot> _loadSnapshot() async {
  final raw = await File('test/fixtures/status_connected.json').readAsString();
  return DiagnosticsSnapshot.fromJson(jsonDecode(raw) as Map<String, dynamic>);
}

class _FakeApi extends DiagnosticsApi {
  _FakeApi({required this.health, required this.snapshot});
  final bool health;
  final DiagnosticsSnapshot snapshot;
  @override
  Future<bool> fetchHealth(String diagnosticsUrl) async => health;
  @override
  Future<DiagnosticsSnapshot> fetchStatus(String diagnosticsUrl) async {
    if (!health) {
      throw const DiagnosticsApiException('fixture status unavailable');
    }
    return snapshot;
  }

  @override
  void close() {}
}

class _FakeDaemon extends DaemonController {
  _FakeDaemon(DiagnosticsApi api) : super(diagnosticsApi: api);
  @override
  Future<DaemonCommandResult> startIfStopped(
    AppSettings settings, {
    int? vpnSettingsRevision,
    bool interactive = true,
    bool Function()? launchAllowed,
  }) async => const DaemonCommandResult(ok: true, message: 'fixture');
  @override
  Future<DaemonCommandResult> start(
    AppSettings settings, {
    int? vpnSettingsRevision,
  }) async => const DaemonCommandResult(ok: true, message: 'fixture');
  @override
  Future<DaemonCommandResult> stop(String diagnosticsUrl) async =>
      const DaemonCommandResult(ok: true, message: 'fixture');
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
  for (final c in candidates) {
    if (Directory(c).existsSync()) {
      return c;
    }
  }
  throw StateError('material_fonts not found');
}
