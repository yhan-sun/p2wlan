import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:p2wlan_flutter_client/app/app_strings.dart';
import 'package:p2wlan_flutter_client/app/app_theme.dart';
import 'package:p2wlan_flutter_client/core/api/diagnostics_api.dart';
import 'package:p2wlan_flutter_client/core/capabilities/platform_capabilities.dart';
import 'package:p2wlan_flutter_client/core/models/diagnostics_models.dart';
import 'package:p2wlan_flutter_client/core/rooms/parallel_rooms.dart';
import 'package:p2wlan_flutter_client/core/security/secure_token_repository.dart';
import 'package:p2wlan_flutter_client/core/state/settings_store.dart';
import 'package:p2wlan_flutter_client/core/state/status_store.dart';
import 'package:p2wlan_flutter_client/features/dashboard/dashboard_page.dart';
import 'package:p2wlan_flutter_client/features/diagnostics/diagnostics_page.dart';

final _desktop = PlatformCapabilities.fromPlatform('macos');

void main() {
  testWidgets(
    'connection ribbon is one-shot and respects reduced motion/offscreen',
    (tester) async {
      final stores = await _fixture(tester);
      addTearDown(stores.dispose);
      await _pump(tester, stores: stores);
      final ribbon = find.byKey(const Key('home-connection-ribbon'));
      expect(ribbon, findsOneWidget);
      expect(tester.binding.hasScheduledFrame, isTrue);
      await tester.pumpAndSettle();
      expect(tester.binding.hasScheduledFrame, isFalse);
      await tester.pump(const Duration(seconds: 2));
      expect(
        tester.binding.hasScheduledFrame,
        isFalse,
        reason: 'no recurring decorative loop',
      );

      final reducedStores = await _fixture(tester);
      addTearDown(reducedStores.dispose);
      await _pump(tester, stores: reducedStores, reduceMotion: true);
      await tester.pumpAndSettle(
        const Duration(milliseconds: 100),
        EnginePhase.sendSemanticsUpdate,
        const Duration(seconds: 2),
      );
      expect(tester.binding.hasScheduledFrame, isFalse);
      await tester.pump(const Duration(milliseconds: 600));
      expect(tester.binding.hasScheduledFrame, isFalse);

      final offStores = await _fixture(tester);
      addTearDown(offStores.dispose);
      await _pump(tester, stores: offStores, tickerEnabled: false);
      await tester.pumpAndSettle(
        const Duration(milliseconds: 100),
        EnginePhase.sendSemanticsUpdate,
        const Duration(seconds: 2),
      );
      expect(tester.binding.hasScheduledFrame, isFalse);
      await tester.pump(const Duration(milliseconds: 600));
      expect(tester.binding.hasScheduledFrame, isFalse);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'traffic deck wraps real chart/summary widgets without replacing their contract',
    (tester) async {
      final stores = await _fixture(tester);
      addTearDown(stores.dispose);
      await _pump(tester, stores: stores);
      expect(find.byKey(const Key('home-traffic-card')), findsOneWidget);
      final panel = find.byKey(const Key('home-traffic-panel'));
      expect(panel, findsOneWidget);
      expect(
        find.ancestor(
          of: panel,
          matching: find.byKey(const Key('home-traffic-card')),
        ),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'diagnostics status emblem is decorative and hides on narrow/non-default scale',
    (tester) async {
      final stores = await _fixture(tester);
      addTearDown(stores.dispose);
      await _pumpDiagnostics(tester, stores: stores, width: 1280, height: 800);
      expect(find.byKey(const Key('diagnostics-status-mark')), findsOneWidget);
      expect(tester.takeException(), isNull);

      await _pumpDiagnostics(
        tester,
        stores: stores,
        width: 360,
        height: 800,
        scale: 2,
      );
      expect(find.byKey(const Key('diagnostics-status-mark')), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );
  testWidgets(
    'connection ring fits the card and narrow hostname drops the separator dot',
    (tester) async {
      final stores = await _fixture(tester);
      addTearDown(stores.dispose);
      await _pump(tester, stores: stores, size: const Size(390, 844));
      await tester.pumpAndSettle();
      final card = find.byKey(const Key('home-connection-card'));
      final ribbon = find.byKey(const Key('home-connection-ribbon'));
      expect(card, findsOneWidget);
      expect(ribbon, findsOneWidget);
      final cardRect = tester.getRect(card);
      final ringRect = tester.getRect(ribbon);
      expect(ringRect.left, greaterThanOrEqualTo(cardRect.left));
      expect(ringRect.right, lessThanOrEqualTo(cardRect.right));
      expect(ringRect.top, greaterThanOrEqualTo(cardRect.top));
      expect(ringRect.bottom, lessThanOrEqualTo(cardRect.bottom));
      expect(ringRect.width / ringRect.height, closeTo(450 / 205, .02));
      expect(find.text('·'), findsNothing);
      expect(find.text('demo-workstation'), findsOneWidget);
      final container = tester.widget<Container>(card);
      final decoration = container.decoration! as BoxDecoration;
      expect(decoration.boxShadow, isEmpty);

      await _pump(tester, stores: stores, size: const Size(1280, 800));
      await tester.pumpAndSettle();
      expect(find.text('·'), findsNothing);
      expect(find.text('demo-workstation'), findsOneWidget);
    },
  );

  testWidgets('traffic summary columns align across light zh and dark en', (
    tester,
  ) async {
    Future<List<Offset>> measure(String language, bool dark) async {
      final stores = await _fixture(tester, language: language);
      addTearDown(stores.dispose);
      await _pump(tester, stores: stores, dark: dark, language: language);
      await tester.pumpAndSettle();
      return [
        for (final id in ['upload', 'download', 'total'])
          tester.getTopLeft(find.byKey(ValueKey('home-traffic-current-$id'))),
      ];
    }

    final zh = await measure('zh-Hans', false);
    await tester.pumpWidget(const SizedBox.shrink());
    final en = await measure('en', true);
    for (var i = 0; i < zh.length; i++) {
      expect(en[i].dx, closeTo(zh[i].dx, 0.01));
      expect(en[i].dy, closeTo(zh[i].dy, 0.01));
    }
  });
}

class _Fixture {
  _Fixture(this.dir, this.settings, this.status);
  final Directory dir;
  final SettingsStore settings;
  final _VisualStatus status;
  void dispose() {
    status.dispose();
    settings.dispose();
    dir.deleteSync(recursive: true);
  }
}

Future<_Fixture> _fixture(
  WidgetTester tester, {
  String language = 'zh-Hans',
}) async {
  final snapshot = (await tester.runAsync(_loadSnapshot))!;
  final dir = Directory.systemTemp.createTempSync('p2wlan_c_visual_');
  final settings = SettingsStore(
    settingsFile: File('${dir.path}/settings.json'),
    tokenRepository: InMemorySecureTokenRepository(),
    resolveSystemLanguageCode: () => language,
  );
  await tester.runAsync(settings.load);
  await tester.runAsync(
    () => settings.updateSettings(
      settings.settings.copyWith(
        controlServer: 'https://control.example.com',
        languageCode: language,
        authToken: 'a.eyJ1c2VyX2lkIjoiZGVtbyJ9.b',
        deviceName: 'demo-workstation',
      ),
    ),
  );
  final parallel = ParallelRooms(
    readSettings: () => settings.settings,
    runtimeFactory: (_) => throw UnimplementedError('visual fixture'),
    supported: false,
    refreshInterval: Duration.zero,
  );
  final status = _VisualStatus(settings, parallel)..primary = snapshot;
  return _Fixture(dir, settings, status);
}

Future<void> _pump(
  WidgetTester tester, {
  required _Fixture stores,
  bool reduceMotion = false,
  bool tickerEnabled = true,
  Size size = const Size(1280, 800),
  bool dark = false,
  String language = 'zh-Hans',
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: AppTheme.lightTheme.copyWith(platform: TargetPlatform.macOS),
      darkTheme: AppTheme.darkTheme.copyWith(platform: TargetPlatform.macOS),
      themeMode: dark ? ThemeMode.dark : ThemeMode.light,
      home: Builder(
        builder: (context) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(size: size, disableAnimations: reduceMotion),
          child: TickerMode(
            enabled: tickerEnabled,
            child: AppStringsScope(
              strings: AppStrings.fromCode(language),
              child: Scaffold(
                body: DashboardPage(
                  settingsStore: stores.settings,
                  statusStore: stores.status,
                  capabilities: _desktop,
                ),
              ),
            ),
          ),
        ),
      ),
    ),
  );
}

Future<void> _pumpDiagnostics(
  WidgetTester tester, {
  required _Fixture stores,
  required double width,
  required double height,
  double scale = 1,
}) async {
  tester.view.physicalSize = Size(width, height);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: AppTheme.lightTheme.copyWith(platform: TargetPlatform.macOS),
      home: Builder(
        builder: (context) => MediaQuery(
          data: MediaQuery.of(context).copyWith(
            size: Size(width, height),
            textScaler: TextScaler.linear(scale),
          ),
          child: AppStringsScope(
            strings: AppStrings.fromCode('zh-Hans'),
            child: Scaffold(
              body: DiagnosticsPage(
                statusStore: stores.status,
                capabilities: _desktop,
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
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

  @override
  DiagnosticsSnapshot? get snapshot => primary;
  @override
  bool get healthReachable => primary != null;
  @override
  bool get daemonReachable => primary != null;
}

Future<DiagnosticsSnapshot> _loadSnapshot() async {
  final raw = jsonDecode(
    await File('test/fixtures/status_connected.json').readAsString(),
  ) as Map<String, dynamic>;
  return DiagnosticsSnapshot.fromJson(raw);
}
