import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:p2wlan_flutter_client/app/app_strings.dart';
import 'package:p2wlan_flutter_client/app/app_theme.dart';
import 'package:p2wlan_flutter_client/app/navigation.dart';
import 'package:p2wlan_flutter_client/core/api/diagnostics_api.dart';
import 'package:p2wlan_flutter_client/core/capabilities/platform_capabilities.dart';
import 'package:p2wlan_flutter_client/core/models/diagnostics_models.dart';
import 'package:p2wlan_flutter_client/core/security/secure_token_repository.dart';
import 'package:p2wlan_flutter_client/core/state/settings_store.dart';
import 'package:p2wlan_flutter_client/core/state/status_store.dart';
import 'package:p2wlan_flutter_client/shared/widgets/p2wlan_brand.dart';
import 'package:p2wlan_flutter_client/shared/widgets/p2wlan_connection_visual.dart';

const _rootKey = ValueKey('c-mobile-shell-root');
final _mobile = PlatformCapabilities.fromPlatform('android');
final _evidenceDir = Platform.environment['P2WLAN_UI_C_MOBILE_DIR']?.trim();

DiagnosticsSnapshot _snapshot({String health = 'healthy', String? virtualIp}) {
  final raw = jsonDecode(
    File('test/fixtures/status_connected.json').readAsStringSync(),
  ) as Map<String, dynamic>;
  (raw['health'] as Map<String, dynamic>)['status'] = health;
  if (virtualIp != null) raw['virtual_ip'] = virtualIp;
  return DiagnosticsSnapshot.fromJson(raw);
}

class _MobileStatus extends StatusStore {
  _MobileStatus(SettingsStore settings)
    : super(
        settingsStore: settings,
        diagnosticsApi: DiagnosticsApi(),
        enableEventPolling: false,
        enableFreshnessTimer: false,
      );

  DiagnosticsSnapshot? snapshotValue;
  bool reachableValue = true;
  bool staleValue = false;
  bool busyValue = false;
  bool startingValue = false;

  void set({
    DiagnosticsSnapshot? snapshot,
    bool? reachable,
    bool? stale,
    bool? busy,
    bool? starting,
  }) {
    snapshotValue = snapshot;
    if (reachable != null) reachableValue = reachable;
    if (stale != null) staleValue = stale;
    if (busy != null) busyValue = busy;
    if (starting != null) startingValue = starting;
    notifyListeners();
  }

  @override
  DiagnosticsSnapshot? get snapshot => snapshotValue;
  @override
  bool get healthReachable => reachableValue;
  @override
  bool get daemonReachable => reachableValue;
  @override
  bool get statusReachable => reachableValue && snapshotValue != null;
  @override
  bool get snapshotStale => staleValue;
  @override
  bool get daemonBusy => busyValue;
  @override
  bool get daemonStarting => startingValue;
  @override
  int get sessionRevision => 0;
  @override
  DateTime? get lastSuccessfulStatusAt => DateTime.utc(2026, 12, 27, 12);
  @override
  Future<void> refresh({bool silent = false}) async {}
}

class _MobileFixture {
  _MobileFixture(this.dir, this.settings, this.status);
  final Directory dir;
  final SettingsStore settings;
  final _MobileStatus status;
  void dispose() {
    status.dispose();
    settings.dispose();
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  }
}

Future<_MobileFixture> _fixture(
  WidgetTester tester, {
  required String language,
  DiagnosticsSnapshot? snapshot,
  bool reachable = true,
  bool stale = false,
  bool busy = false,
  bool starting = false,
}) async {
  final result = await tester.runAsync(() async {
    final dir = Directory.systemTemp.createTempSync('p2wlan-c-mobile-');
    final settings = SettingsStore(
      settingsFile: File('${dir.path}/settings.json'),
      tokenRepository: InMemorySecureTokenRepository(),
      resolveSystemLanguageCode: () => language,
    );
    await settings.load();
    await settings.updateSettings(
      settings.settings.copyWith(
        controlServer: 'https://control.example.com',
        languageCode: language,
        authToken: 'ui-c-mobile-fixture-token',
        accountEmail: 'demo@example.test',
        accountUsername: 'demo',
        deviceName: 'demo-workstation',
        onboardingCompleted: true,
      ),
    );
    final status = _MobileStatus(settings)
      ..snapshotValue = snapshot
      ..reachableValue = reachable
      ..staleValue = stale
      ..busyValue = busy
      ..startingValue = starting;
    return _MobileFixture(dir, settings, status);
  });
  return result!;
}

Widget _host(
  _MobileFixture fixture, {
  required bool dark,
  required String language,
  double textScale = 1,
  bool disableAnimations = false,
  bool tickerEnabled = true,
}) {
  final light = AppTheme.lightThemeFor(
    language,
    operatingSystem: 'android',
  ).copyWith(platform: TargetPlatform.android);
  final darkTheme = AppTheme.darkThemeFor(
    language,
    operatingSystem: 'android',
  ).copyWith(platform: TargetPlatform.android);
  return MaterialApp(
    debugShowCheckedModeBanner: false,
    theme: light,
    darkTheme: darkTheme,
    themeMode: dark ? ThemeMode.dark : ThemeMode.light,
    home: Builder(
      builder: (context) {
        return MediaQuery(
          data: MediaQuery.of(context).copyWith(
            size: const Size(390, 844),
            textScaler: TextScaler.linear(textScale),
            disableAnimations: disableAnimations,
          ),
          child: TickerMode(
            enabled: tickerEnabled,
            child: AppStringsScope(
              strings: AppStrings.fromCode(language),
              child: RepaintBoundary(
                key: _rootKey,
                child: P2WlanShell(
                  settingsStore: fixture.settings,
                  statusStore: fixture.status,
                  capabilities: _mobile,
                ),
              ),
            ),
          ),
        );
      },
    ),
  );
}

Future<void> _pumpShell(
  WidgetTester tester,
  _MobileFixture fixture, {
  bool dark = false,
  String language = 'zh-Hans',
  Size size = const Size(390, 844),
  double textScale = 1,
  bool disableAnimations = false,
  bool tickerEnabled = true,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    _host(
      fixture,
      dark: dark,
      language: language,
      textScale: textScale,
      disableAnimations: disableAnimations,
      tickerEnabled: tickerEnabled,
    ),
  );
  await tester.pump();
  if (fixture.status.startingValue || fixture.status.busyValue) {
    // Connecting keeps a real progress indicator; wait on fixed frames until
    // the test drives the actual transition to connected.
    await tester.pump(const Duration(milliseconds: 100));
  } else {
    await tester.pumpAndSettle();
  }
}

void _enableAndroid() {
  debugDefaultTargetPlatformOverride = TargetPlatform.android;
  debugDisableShadows = false;
}

void _disableAndroid() {
  debugDisableShadows = true;
  debugDefaultTargetPlatformOverride = null;
}

Finder get _ribbon => find.byKey(const Key('home-connection-ribbon'));
Finder get _ribbonCanvas =>
    find.byKey(const Key('home-connection-ribbon-canvas'));
Finder get _heroCard => find.byKey(const Key('home-hero-card'));
Finder get _heading => find.byKey(const Key('home-connection-heading'));

double _heroHeight(WidgetTester tester) => tester.getRect(_heroCard).height;

bool _heroSideBySide(WidgetTester tester) =>
    tester.getRect(_ribbon).bottom > tester.getRect(_heading).top;

bool _heroStacked(WidgetTester tester) =>
    tester.getRect(_ribbon).bottom <= tester.getRect(_heading).top;

String _heroLayout(WidgetTester tester) {
  final heading = _heading.evaluate().isNotEmpty
      ? _heading
      : find.descendant(of: _heroCard, matching: find.byType(Text)).first;
  final ring = tester.getRect(_ribbon);
  final content = tester.getRect(heading);
  return ring.bottom > content.top ? 'side_by_side' : 'stacked';
}

void _expectCopyAction(WidgetTester tester) {
  final copy = find.byKey(const Key('home-virtual-ip'));
  expect(copy, findsOneWidget);
  final widget = tester.widget(copy);
  expect(
    widget is InkWell && widget.onTap != null,
    isTrue,
    reason: 'virtual IP copy operation must remain enabled',
  );
}

void _expectNoRingObstruction(WidgetTester tester) {
  final ring = tester.getRect(_ribbon);
  expect(ring.left, greaterThanOrEqualTo(0));
  expect(ring.right, lessThanOrEqualTo(390));
  expect(ring.top, greaterThanOrEqualTo(0));
  expect(ring.bottom, lessThanOrEqualTo(844));
  for (final key in const [
    Key('home-connection-heading'),
    Key('home-virtual-ip'),
    Key('dashboard-stop-button'),
  ]) {
    final finder = find.byKey(key);
    if (finder.evaluate().isEmpty) continue;
    final rect = tester.getRect(finder);
    expect(
      ring.overlaps(rect),
      isFalse,
      reason: 'double ring must not obscure $key ($ring vs $rect)',
    );
  }
}

Future<Uint8List> _capturePng(WidgetTester tester) async {
  await tester.pump();
  final boundary = tester.renderObject<RenderRepaintBoundary>(
    find.byKey(_rootKey),
  );
  final image = await tester.runAsync(() => boundary.toImage(pixelRatio: 1));
  final bytes = await tester.runAsync(
    () => image!.toByteData(format: ui.ImageByteFormat.png),
  );
  image?.dispose();
  return bytes!.buffer.asUint8List();
}

Future<void> _saveFrame(
  WidgetTester tester,
  String name,
  Map<String, Object> meta,
  List<Map<String, Object>> manifest,
) async {
  final bytes = await _capturePng(tester);
  await tester.runAsync(() async {
    final file = File('${_evidenceDir!}${Platform.pathSeparator}$name');
    await file.parent.create(recursive: true);
    await file.writeAsBytes(bytes, flush: true);
  });
  manifest.add({'name': name, 'bytes': bytes.length, ...meta});
}

bool _bytesEqual(Uint8List a, Uint8List b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

void main() {
  setUpAll(_loadFonts);

  testWidgets(
    'real mobile shell home renders shared double ring and one-shot handshake',
    (tester) async {
      _enableAndroid();
      final connected = await tester.runAsync(() async => _snapshot());
      final fixture = await _fixture(
        tester,
        language: 'zh-Hans',
        starting: true,
        busy: true,
        reachable: false,
      );
      addTearDown(fixture.dispose);
      await _pumpShell(tester, fixture);
      expect(tester.takeException(), isNull);
      expect(_ribbon, findsOneWidget);
      expect(_ribbonCanvas, findsOneWidget);
      expect(find.byType(P2WlanConnectionVisual), findsOneWidget);
      expect(
        tester
            .widget<P2WlanConnectionVisual>(find.byType(P2WlanConnectionVisual))
            .phase,
        P2WlanDoubleRingState.connecting,
      );
      expect(find.byType(P2WlanHandshakeTrace), findsNothing);
      _expectNoRingObstruction(tester);

      fixture.status.set(
        snapshot: connected,
        reachable: true,
        busy: false,
        starting: false,
      );
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(
        tester
            .widget<P2WlanConnectionVisual>(find.byType(P2WlanConnectionVisual))
            .phase,
        P2WlanDoubleRingState.connected,
      );
      expect(find.byType(P2WlanHandshakeTrace), findsOneWidget);
      await tester.pump(const Duration(milliseconds: 120));
      expect(find.byType(P2WlanHandshakeTrace), findsOneWidget);
      await tester.pumpAndSettle(
        const Duration(milliseconds: 100),
        EnginePhase.sendSemanticsUpdate,
        const Duration(seconds: 3),
      );
      expect(find.byType(P2WlanHandshakeTrace), findsNothing);
      expect(tester.binding.hasScheduledFrame, isFalse);
      await tester.pump(const Duration(seconds: 2));
      expect(
        tester.binding.hasScheduledFrame,
        isFalse,
        reason: 'mobile handshake must not leave a decorative loop',
      );
      _expectNoRingObstruction(tester);
      final stop = find.byKey(const Key('dashboard-stop-button'));
      expect(stop, findsOneWidget);
      final stopWidget = tester.widget(stop);
      expect(
        stopWidget is ButtonStyleButton ? stopWidget.onPressed : null,
        isNotNull,
        reason: 'mobile stop action must stay enabled',
      );
      expect(
        _heroHeight(tester),
        lessThanOrEqualTo(230),
        reason:
            'normal 390 zh hero must not grow by the old dedicated ring band',
      );
      expect(
        _heroSideBySide(tester),
        isTrue,
        reason: 'normal 390 ring must sit beside status/IP',
      );
      _expectCopyAction(tester);
      expect(tester.takeException(), isNull);
      _disableAndroid();
    },
  );

  testWidgets(
    'mobile home ring stays side-by-side at normal 390 and stacks at 200%/long IP across five languages',
    (tester) async {
      _enableAndroid();
      final connected = await tester.runAsync(() async => _snapshot());
      final longIpSnapshot = await tester.runAsync(
        () async =>
            _snapshot(virtualIp: 'fd00:1234:5678:9abc:def0:1234:5678:9abc'),
      );
      const languages = ['zh-Hans', 'zh-Hant', 'ja', 'ko', 'en'];
      for (final dark in [false, true]) {
        for (final language in languages) {
          final fixture = await _fixture(
            tester,
            language: language,
            snapshot: connected,
          );
          addTearDown(fixture.dispose);
          await tester.pumpWidget(const SizedBox.shrink());
          await _pumpShell(tester, fixture, dark: dark, language: language);
          expect(
            tester.takeException(),
            isNull,
            reason: '$language dark=$dark normal 390',
          );
          expect(_ribbon, findsOneWidget, reason: '$language dark=$dark');
          expect(
            find.byType(P2WlanConnectionVisual),
            findsOneWidget,
            reason: '$language dark=$dark',
          );
          _expectNoRingObstruction(tester);
          _expectCopyAction(tester);
          expect(
            _heroSideBySide(tester),
            isTrue,
            reason:
                '$language dark=$dark: ring must be beside status/IP at 390',
          );
          expect(
            _heroHeight(tester),
            lessThanOrEqualTo(language == 'ja' ? 265 : 240),
            reason: '$language dark=$dark hero height regression',
          );
          final stop = find.byKey(const Key('dashboard-stop-button'));
          expect(stop, findsOneWidget);
          final stopWidget = tester.widget(stop);
          expect(
            stopWidget is ButtonStyleButton ? stopWidget.onPressed : null,
            isNotNull,
            reason: '$language dark=$dark stop action must stay enabled',
          );
        }
      }
      for (final dark in [false, true]) {
        for (final language in languages) {
          final fixture = await _fixture(
            tester,
            language: language,
            snapshot: connected,
          );
          addTearDown(fixture.dispose);
          await tester.pumpWidget(const SizedBox.shrink());
          await _pumpShell(
            tester,
            fixture,
            dark: dark,
            language: language,
            textScale: 2,
          );
          expect(
            tester.takeException(),
            isNull,
            reason: '$language dark=$dark 200%',
          );
          expect(_ribbon, findsOneWidget, reason: '$language dark=$dark');
          expect(
            find.byType(P2WlanConnectionVisual),
            findsOneWidget,
            reason: '$language dark=$dark',
          );
          _expectNoRingObstruction(tester);
          _expectCopyAction(tester);
          expect(
            _heroStacked(tester),
            isTrue,
            reason: '$language dark=$dark 200% must use the stacked band',
          );
          final stop = find.byKey(const Key('dashboard-stop-button'));
          expect(stop, findsOneWidget);
          expect(tester.getRect(stop).height, greaterThanOrEqualTo(44));
          expect(
            find.byKey(const Key('home-virtual-ip')),
            findsOneWidget,
            reason: 'virtual IP must remain reachable at 200%',
          );
        }
      }
      final longFixture = await _fixture(
        tester,
        language: 'zh-Hans',
        snapshot: longIpSnapshot,
      );
      addTearDown(longFixture.dispose);
      await tester.pumpWidget(const SizedBox.shrink());
      await _pumpShell(tester, longFixture);
      expect(tester.takeException(), isNull);
      expect(_ribbon, findsOneWidget);
      _expectNoRingObstruction(tester);
      _expectCopyAction(tester);
      expect(
        _heroStacked(tester),
        isTrue,
        reason: 'long IPv6 value must fall back to a dedicated ring band',
      );
      expect(tester.takeException(), isNull);
      _disableAndroid();
    },
  );

  testWidgets(
    'mobile home ring preserves stale/offline phases and reduced motion/ticker static',
    (tester) async {
      _enableAndroid();
      final connected = await tester.runAsync(() async => _snapshot());
      final degraded = await tester.runAsync(
        () async => _snapshot(health: 'degraded'),
      );
      final fixture = await _fixture(
        tester,
        language: 'en',
        snapshot: connected,
      );
      addTearDown(fixture.dispose);
      await _pumpShell(tester, fixture, language: 'en');
      expect(
        tester
            .widget<P2WlanConnectionVisual>(find.byType(P2WlanConnectionVisual))
            .phase,
        P2WlanDoubleRingState.connected,
      );

      fixture.status.set(snapshot: degraded);
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<P2WlanConnectionVisual>(find.byType(P2WlanConnectionVisual))
            .phase,
        P2WlanDoubleRingState.degraded,
      );

      fixture.status.set(stale: true);
      await tester.pumpAndSettle();
      expect(_ribbon, findsOneWidget);
      expect(
        tester.widget(_ribbonCanvas),
        isA<CustomPaint>(),
        reason: 'stale keeps C static dashed fallback',
      );
      expect(
        find.descendant(
          of: _ribbon,
          matching: find.byType(P2WlanConnectionVisual),
        ),
        findsNothing,
      );

      fixture.status.set(snapshot: null, reachable: false, stale: false);
      await tester.pumpAndSettle();
      expect(_ribbon, findsOneWidget);
      expect(
        tester
            .widget<P2WlanConnectionVisual>(find.byType(P2WlanConnectionVisual))
            .phase,
        P2WlanDoubleRingState.offline,
      );

      final reducedFixture = await _fixture(
        tester,
        language: 'zh-Hans',
        starting: true,
        busy: true,
        reachable: false,
      );
      addTearDown(reducedFixture.dispose);
      await tester.pumpWidget(const SizedBox.shrink());
      await _pumpShell(tester, reducedFixture, disableAnimations: true);
      reducedFixture.status.set(
        snapshot: connected,
        reachable: true,
        busy: false,
        starting: false,
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 380));
      expect(find.byType(P2WlanHandshakeTrace), findsNothing);
      expect(tester.binding.hasScheduledFrame, isFalse);
      await tester.pump(const Duration(milliseconds: 600));
      expect(tester.binding.hasScheduledFrame, isFalse);

      final offscreenFixture = await _fixture(
        tester,
        language: 'zh-Hans',
        starting: true,
        busy: true,
        reachable: false,
      );
      addTearDown(offscreenFixture.dispose);
      await tester.pumpWidget(const SizedBox.shrink());
      await _pumpShell(tester, offscreenFixture, tickerEnabled: false);
      offscreenFixture.status.set(
        snapshot: connected,
        reachable: true,
        busy: false,
        starting: false,
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 380));
      expect(find.byType(P2WlanHandshakeTrace), findsNothing);
      expect(tester.binding.hasScheduledFrame, isFalse);
      await tester.pump(const Duration(milliseconds: 600));
      expect(tester.binding.hasScheduledFrame, isFalse);
      expect(tester.takeException(), isNull);
      _disableAndroid();
    },
  );

  if (_evidenceDir == null || _evidenceDir?.isEmpty == true) {
    test(
      'mobile shell visual evidence capture is opt-in',
      () {},
      skip: 'set P2WLAN_UI_C_MOBILE_DIR',
    );
  } else {
    testWidgets('capture real mobile shell visual evidence', (tester) async {
      _enableAndroid();
      final manifest = <Map<String, Object>>[];
      final connected = await tester.runAsync(() async => _snapshot());
      final staleSnapshot = await tester.runAsync(() async => _snapshot());
      const languageTags = [
        ('zh-Hans', 'zh'),
        ('zh-Hant', 'zh_hant'),
        ('ja', 'ja'),
        ('ko', 'ko'),
        ('en', 'en'),
      ];
      for (final dark in [false, true]) {
        for (final (language, tag) in languageTags) {
          final name =
              'shell_home_mobile_${dark ? 'dark' : 'light'}_${tag}_390.png';
          final fixture = await _fixture(
            tester,
            language: language,
            snapshot: connected,
          );
          addTearDown(fixture.dispose);
          await tester.pumpWidget(const SizedBox.shrink());
          await _pumpShell(tester, fixture, dark: dark, language: language);
          expect(tester.takeException(), isNull, reason: name);
          await _saveFrame(tester, name, {
            'kind': 'static',
            'width': 390,
            'height': 844,
            'dark': dark,
            'language': language,
            'text_scale': 1.0,
            'state': 'connected',
            'ring_layout': _heroSideBySide(tester) ? 'side_by_side' : 'stacked',
            'hero_height': _heroHeight(tester),
            'entry': 'P2WlanShell/android-home',
          }, manifest);
        }
      }
      for (final item in const [
        (
          name: 'shell_home_mobile_light_zh_390_200.png',
          dark: false,
          language: 'zh-Hans',
        ),
        (
          name: 'shell_home_mobile_dark_en_390_200.png',
          dark: true,
          language: 'en',
        ),
      ]) {
        final fixture = await _fixture(
          tester,
          language: item.language,
          snapshot: connected,
        );
        addTearDown(fixture.dispose);
        await tester.pumpWidget(const SizedBox.shrink());
        await _pumpShell(
          tester,
          fixture,
          dark: item.dark,
          language: item.language,
          textScale: 2.0,
        );
        expect(tester.takeException(), isNull, reason: item.name);
        await _saveFrame(tester, item.name, {
          'kind': 'static',
          'width': 390,
          'height': 844,
          'dark': item.dark,
          'language': item.language,
          'text_scale': 2.0,
          'state': 'connected',
          'ring_layout': _heroLayout(tester),
          'hero_height': _heroHeight(tester),
          'entry': 'P2WlanShell/android-home',
        }, manifest);
      }
      final longIp = await tester.runAsync(
        () async =>
            _snapshot(virtualIp: 'fd00:1234:5678:9abc:def0:1234:5678:9abc'),
      );
      final longIpFixture = await _fixture(
        tester,
        language: 'zh-Hans',
        snapshot: longIp,
      );
      addTearDown(longIpFixture.dispose);
      await tester.pumpWidget(const SizedBox.shrink());
      await _pumpShell(tester, longIpFixture);
      expect(tester.takeException(), isNull, reason: 'long_ip');
      await _saveFrame(tester, 'shell_home_mobile_light_zh_long_ip_390.png', {
        'kind': 'static',
        'width': 390,
        'height': 844,
        'dark': false,
        'language': 'zh-Hans',
        'text_scale': 1.0,
        'state': 'connected_long_ip',
        'ring_layout': _heroLayout(tester),
        'hero_height': _heroHeight(tester),
        'virtual_ip': 'fd00:1234:5678:9abc:def0:1234:5678:9abc',
        'entry': 'P2WlanShell/android-home',
      }, manifest);

      // State transition frames from connecting -> connected in the real shell.
      final motionFixture = await _fixture(
        tester,
        language: 'zh-Hans',
        starting: true,
        busy: true,
        reachable: false,
      );
      addTearDown(motionFixture.dispose);
      await tester.pumpWidget(const SizedBox.shrink());
      await _pumpShell(tester, motionFixture);
      var elapsed = 0;
      await _saveFrame(tester, 'mobile-connecting-0000.png', {
        'kind': 'motion',
        'phase': 'connecting',
        'simulated_ms': 0,
      }, manifest);
      motionFixture.status.set(
        snapshot: connected,
        reachable: true,
        busy: false,
        starting: false,
      );
      await tester.pump();
      await _saveFrame(tester, 'mobile-enter-0000.png', {
        'kind': 'motion',
        'phase': 'enter',
        'simulated_ms': elapsed,
      }, manifest);
      for (final step in [80, 100, 140, 200, 280, 200]) {
        await tester.pump(Duration(milliseconds: step));
        elapsed += step;
        await _saveFrame(
          tester,
          'mobile-enter-${elapsed.toString().padLeft(4, '0')}.png',
          {'kind': 'motion', 'phase': 'enter', 'simulated_ms': elapsed},
          manifest,
        );
      }
      await tester.pumpAndSettle(
        const Duration(milliseconds: 100),
        EnginePhase.sendSemanticsUpdate,
        const Duration(seconds: 3),
      );
      await _saveFrame(tester, 'mobile-enter-settled.png', {
        'kind': 'motion',
        'phase': 'enter',
        'simulated_ms': elapsed + 300,
      }, manifest);

      // Stale and offline static states on the same shell entry.
      final staleFixture = await _fixture(
        tester,
        language: 'zh-Hans',
        snapshot: staleSnapshot,
        stale: true,
      );
      addTearDown(staleFixture.dispose);
      await tester.pumpWidget(const SizedBox.shrink());
      await _pumpShell(tester, staleFixture);
      await _saveFrame(tester, 'shell_home_mobile_stale_light_zh_390.png', {
        'kind': 'static',
        'width': 390,
        'height': 844,
        'dark': false,
        'language': 'zh-Hans',
        'text_scale': 1.0,
        'state': 'stale',
        'ring_layout': _heroLayout(tester),
        'hero_height': _heroHeight(tester),
        'entry': 'P2WlanShell/android-home',
      }, manifest);
      final offlineFixture = await _fixture(
        tester,
        language: 'zh-Hans',
        reachable: false,
      );
      addTearDown(offlineFixture.dispose);
      await tester.pumpWidget(const SizedBox.shrink());
      await _pumpShell(tester, offlineFixture);
      await _saveFrame(tester, 'shell_home_mobile_offline_light_zh_390.png', {
        'kind': 'static',
        'width': 390,
        'height': 844,
        'dark': false,
        'language': 'zh-Hans',
        'text_scale': 1.0,
        'state': 'offline',
        'ring_layout': _heroLayout(tester),
        'hero_height': _heroHeight(tester),
        'entry': 'P2WlanShell/android-home',
      }, manifest);

      // Reduced motion must stay static through transitioning->connected.
      final reducedFixture = await _fixture(
        tester,
        language: 'zh-Hans',
        starting: true,
        busy: true,
        reachable: false,
      );
      addTearDown(reducedFixture.dispose);
      await tester.pumpWidget(const SizedBox.shrink());
      await _pumpShell(tester, reducedFixture, disableAnimations: true);
      reducedFixture.status.set(
        snapshot: connected,
        reachable: true,
        busy: false,
        starting: false,
      );
      await tester.pump();
      await tester.pumpAndSettle(
        const Duration(milliseconds: 100),
        EnginePhase.sendSemanticsUpdate,
        const Duration(seconds: 2),
      );
      final reducedStart = await _capturePng(tester);
      await _saveFrame(tester, 'mobile-reduced-0000.png', {
        'kind': 'motion',
        'phase': 'reduced',
        'simulated_ms': 0,
      }, manifest);
      await tester.pump(const Duration(milliseconds: 600));
      final reducedLater = await _capturePng(tester);
      await _saveFrame(tester, 'mobile-reduced-0600.png', {
        'kind': 'motion',
        'phase': 'reduced',
        'simulated_ms': 600,
      }, manifest);
      expect(_bytesEqual(reducedStart, reducedLater), isTrue);
      expect(tester.takeException(), isNull);
      await tester.runAsync(() async {
        final file = File(
          '${_evidenceDir!}${Platform.pathSeparator}mobile-manifest.json',
        );
        await file.writeAsString(
          const JsonEncoder.withIndent('  ').convert({
            'clock': 'deterministic_flutter_test_pump_simulated_ms',
            'viewport': '390x844',
            'entry': 'P2WlanShell Android real mobile home route',
            'note': 'Actual production P2WlanShell mobile home frames with site fixtures; not wall-clock performance and not a real network/device proof.',
            'frames': manifest,
          }),
        );
      });
      _disableAndroid();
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
  for (final c in candidates) {
    if (Directory(c).existsSync()) return c;
  }
  throw StateError('material_fonts not found');
}
