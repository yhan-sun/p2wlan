import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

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
import 'package:p2wlan_flutter_client/core/security/secure_token_repository.dart';
import 'package:p2wlan_flutter_client/core/state/settings_store.dart';
import 'package:p2wlan_flutter_client/core/state/status_store.dart';
import 'package:p2wlan_flutter_client/shared/widgets/p2wlan_brand.dart';
import 'package:p2wlan_flutter_client/shared/widgets/p2wlan_connection_visual.dart';

const _rootKey = ValueKey('c-compact-shell-root');
final _dir = Platform.environment['P2WLAN_COMPACT_C_DIR']?.trim();
final _desktop = PlatformCapabilities.fromPlatform('macos');
final _mobile = PlatformCapabilities.fromPlatform('android');

DiagnosticsSnapshot _snapshot({
  bool zero = false,
  bool longNames = false,
  String virtualIp = '10.20.0.10',
  String health = 'healthy',
}) {
  final raw = jsonDecode(
    File('test/fixtures/status_connected.json').readAsStringSync(),
  ) as Map<String, dynamic>;
  raw['network_id'] = 'default';
  raw['node_id'] = 'node-local-demo';
  raw['virtual_ip'] = virtualIp;
  (raw['health'] as Map<String, dynamic>)['status'] = health;
  final peers = raw['peers'] as List<dynamic>;
  if (zero) {
    raw['peers'] = [];
    raw['stats'] = {
      ...(raw['stats'] as Map<String, dynamic>),
      'total_peers': 0,
      'direct_connections': 0,
      'relay_connections': 0,
      'total_bytes_sent': 0,
      'total_bytes_received': 0,
    };
  } else if (longNames) {
    for (var i = 0; i < peers.length; i++) {
      (peers[i] as Map<String, dynamic>)['device_name'] = i == 0
          ? 'Engineering-Workstation-Ultra-Long-Name-North-Wing-01'
          : 'Home-NAS-Backup-Archive-With-Very-Long-Label-02';
    }
  }
  return DiagnosticsSnapshot.fromJson(raw);
}

class _CompactStatus extends StatusStore {
  _CompactStatus(SettingsStore settings)
    : super(
        settingsStore: settings,
        diagnosticsApi: DiagnosticsApi(),
        enableEventPolling: false,
        enableFreshnessTimer: false,
      );

  DiagnosticsSnapshot? snapshotValue;
  bool healthValue = true;
  bool staleValue = false;
  bool busyValue = false;
  bool startingValue = false;
  int trafficRevision = 0;
  DateTime? sampledAt;
  DateTime? sampledFrom;
  Map<String, PeerTransferRate> rates = const {};

  void set({
    DiagnosticsSnapshot? snapshot,
    bool? reachable,
    bool? stale,
    bool? busy,
    bool? starting,
  }) {
    if (snapshot != null) snapshotValue = snapshot;
    if (reachable != null) healthValue = reachable;
    if (stale != null) staleValue = stale;
    if (busy != null) busyValue = busy;
    if (starting != null) startingValue = starting;
    notifyListeners();
  }

  void setTraffic(
    DateTime at,
    DateTime from,
    Map<String, PeerTransferRate> next,
  ) {
    sampledAt = at;
    sampledFrom = from;
    rates = next;
    trafficRevision++;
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
  _Fixture(this.dir, this.settings, this.status);
  final Directory dir;
  final SettingsStore settings;
  final _CompactStatus status;
  void dispose() {
    status.dispose();
    settings.dispose();
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  }
}

Future<_Fixture> _fixture(
  WidgetTester tester, {
  required String language,
  DiagnosticsSnapshot? snapshot,
  bool longDeviceName = false,
  bool reachable = true,
  bool stale = false,
  bool busy = false,
  bool starting = false,
}) async {
  final result = await tester.runAsync(() async {
    final dir = Directory.systemTemp.createTempSync('p2wlan-c-compact-');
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
        authToken: 'demo-fixture-token',
        accountEmail: 'demo@example.test',
        accountUsername: 'demo',
        deviceName: longDeviceName
            ? 'Engineering-Workstation-Ultra-Long-Name-North-Wing-01'
            : 'demo-workstation',
        onboardingCompleted: true,
      ),
    );
    final status = _CompactStatus(settings)
      ..snapshotValue = snapshot
      ..healthValue = reachable
      ..staleValue = stale
      ..busyValue = busy
      ..startingValue = starting;
    return _Fixture(dir, settings, status);
  });
  return result!;
}

Widget _host(
  _Fixture fixture, {
  required String platformOs,
  required bool dark,
  required String language,
  required Size size,
  double textScale = 1,
  bool disableAnimations = false,
  bool tickerEnabled = true,
}) {
  final theme =
      (dark
              ? AppTheme.darkThemeFor(language, operatingSystem: platformOs)
              : AppTheme.lightThemeFor(language, operatingSystem: platformOs))
          .copyWith(
            platform: platformOs == 'android'
                ? TargetPlatform.android
                : TargetPlatform.macOS,
          );
  return MaterialApp(
    debugShowCheckedModeBanner: false,
    locale: appLocaleForLanguageCode(language),
    supportedLocales: appSupportedLocales,
    localizationsDelegates: appLocalizationsDelegates,
    theme: theme,
    darkTheme: theme,
    themeMode: dark ? ThemeMode.dark : ThemeMode.light,
    home: Builder(
      builder: (context) => MediaQuery(
        data: MediaQuery.of(context).copyWith(
          size: size,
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
                capabilities: platformOs == 'android' ? _mobile : _desktop,
              ),
            ),
          ),
        ),
      ),
    ),
  );
}

Future<void> _pumpShell(
  WidgetTester tester,
  _Fixture fixture, {
  required String platformOs,
  required bool dark,
  required String language,
  required Size size,
  double textScale = 1,
  bool disableAnimations = false,
  bool tickerEnabled = true,
}) async {
  if (platformOs == 'android') {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
  } else {
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
  }
  debugDisableShadows = false;
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    _host(
      fixture,
      platformOs: platformOs,
      dark: dark,
      language: language,
      size: size,
      textScale: textScale,
      disableAnimations: disableAnimations,
      tickerEnabled: tickerEnabled,
    ),
  );
  await tester.pump();
  if (fixture.status.busyValue || fixture.status.startingValue) {
    await tester.pump(const Duration(milliseconds: 100));
  } else {
    await tester.pumpAndSettle();
  }
}

void _restorePlatform() {
  debugDisableShadows = true;
  debugDefaultTargetPlatformOverride = null;
}

Future<Uint8List> _capturePng(
  WidgetTester tester, {
  double pixelRatio = 1,
}) async {
  await tester.pump();
  final boundary = tester.renderObject<RenderRepaintBoundary>(
    find.byKey(_rootKey),
  );
  final image = await tester.runAsync(
    () => boundary.toImage(pixelRatio: pixelRatio),
  );
  final bytes = await tester.runAsync(
    () => image!.toByteData(format: ui.ImageByteFormat.png),
  );
  image?.dispose();
  return bytes!.buffer.asUint8List();
}

Rect? _firstRect(WidgetTester tester, List<Key> keys) {
  for (final key in keys) {
    final finder = find.byKey(key);
    if (finder.evaluate().isNotEmpty) return tester.getRect(finder.first);
  }
  return null;
}

Future<void> _save(
  WidgetTester tester,
  String name,
  Map<String, Object> meta,
  List<Map<String, Object>> manifest, {
  double pixelRatio = 1,
}) async {
  final bytes = await _capturePng(tester, pixelRatio: pixelRatio);
  await tester.runAsync(() async {
    final file = File('${_dir!}${Platform.pathSeparator}$name');
    await file.parent.create(recursive: true);
    await file.writeAsBytes(bytes, flush: true);
  });
  manifest.add({'name': name, 'bytes': bytes.length, ...meta});
}

Map<String, PeerTransferRate> _ratesAt(int index, int total) {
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

Future<void> _seedTraffic(WidgetTester tester, _CompactStatus status) async {
  final base = DateTime.utc(2026, 1, 1, 12);
  for (var index = 0; index < 12; index++) {
    status.setTraffic(
      base.add(Duration(seconds: (index + 1) * 5)),
      base.add(Duration(seconds: index * 5)),
      _ratesAt(index, 12),
    );
    await tester.pump(const Duration(milliseconds: 16));
  }
  await tester.pumpAndSettle();
}

void main() {
  setUpAll(_loadFonts);
  testWidgets(
    'first desktop home uses compact fade card, aligned, and within height budget',
    (tester) async {
      final snapshot = _snapshot(zero: true);
      for (final size in const [
        Size(1080, 752),
        Size(1280, 800),
        Size(680, 500),
      ]) {
        for (final language in const ['zh-Hans', 'en']) {
          final fixture = await _fixture(
            tester,
            language: language,
            snapshot: snapshot,
          );
          addTearDown(fixture.dispose);
          await _pumpShell(
            tester,
            fixture,
            platformOs: 'macos',
            dark: false,
            language: language,
            size: size,
          );
          expect(tester.takeException(), isNull);
          final hero = tester.getRect(
            find.byKey(const Key('home-connection-card')),
          );
          if (size.width >= 1080) {
            expect(hero.height, inInclusiveRange(80, 100));
          } else {
            expect(hero.height, inInclusiveRange(70, 110));
          }
          final ring = tester.getRect(
            find.byKey(const Key('home-connection-ribbon')),
          );
          expect(ring.width, inInclusiveRange(120, 150));
          expect(ring.width / ring.height, closeTo(450 / 205, .02));
          expect(ring.left, greaterThanOrEqualTo(hero.left));
          expect(ring.right, lessThanOrEqualTo(hero.right));
          final card = tester.widget<Container>(
            find.byKey(const Key('home-connection-card')),
          );
          final decoration = card.decoration! as BoxDecoration;
          expect(decoration.gradient, isNotNull);
          expect(decoration.border, isNull);
          expect(decoration.color, isNull);
          expect(decoration.boxShadow, isEmpty);
          expect(decoration.borderRadius, BorderRadius.circular(16));
          final title = tester.getRect(
            find.byKey(const Key('home-current-network-title')),
          );
          final heading = tester.getRect(
            find.byKey(const Key('home-connection-heading')),
          );
          expect(
            (title.center.dy - heading.center.dy).abs(),
            lessThanOrEqualTo(2),
            reason: 'network name and status share one row',
          );
          final ip = find.byKey(const Key('home-virtual-ip'));
          final hostname = find.byKey(const Key('home-device-name'));
          expect(ip, findsOneWidget);
          expect(hostname, findsOneWidget);
          final ipWidget = tester.widget(ip);
          expect(
            ipWidget is InkWell && ipWidget.onTap != null,
            isTrue,
            reason: 'copy action stays enabled',
          );
          final ipRect = tester.getRect(ip);
          final hostRect = tester.getRect(hostname);
          expect(
            (ipRect.center.dy - hostRect.center.dy).abs(),
            lessThanOrEqualTo(2),
            reason: 'IP copy and hostname stay aligned',
          );
          final stopFinder = find.byKey(const Key('dashboard-stop-button'));
          final stopRect = tester.getRect(stopFinder);
          expect(stopRect.height, greaterThanOrEqualTo(44));
          expect(stopRect.width, greaterThanOrEqualTo(64));
          for (final target in [title, heading, ipRect, hostRect, stopRect]) {
            expect(
              target.overlaps(ring),
              isFalse,
              reason: 'ring must not cover content or actions at $size',
            );
          }
          expect(
            tester
                .getRect(find.byKey(const Key('home-device-summary-title')))
                .bottom,
            lessThanOrEqualTo(size.height),
            reason: 'devices remain in the first viewport',
          );
          _restorePlatform();
        }
      }
    },
  );

  testWidgets(
    'compact desktop and mobile remain usable at 200% and on mobile offline',
    (tester) async {
      final snapshot = _snapshot(zero: true);
      for (final item in const [
        (size: Size(1080, 752), platform: 'macos', scale: 2.0, dark: false),
        (size: Size(390, 844), platform: 'android', scale: 2.0, dark: true),
      ]) {
        final fixture = await _fixture(
          tester,
          language: 'zh-Hans',
          snapshot: snapshot,
        );
        addTearDown(fixture.dispose);
        await _pumpShell(
          tester,
          fixture,
          platformOs: item.platform,
          dark: item.dark,
          language: 'zh-Hans',
          size: item.size,
          textScale: item.scale,
        );
        expect(tester.takeException(), isNull);
        final ring = tester.getRect(
          find.byKey(const Key('home-connection-ribbon')),
        );
        expect(ring.width, inInclusiveRange(120, 150));
        final heading = tester.getRect(
          find.byKey(const Key('home-connection-heading')),
        );
        final ip = tester.getRect(find.byKey(const Key('home-virtual-ip')));
        final stop = tester.getRect(
          find.byKey(const Key('dashboard-stop-button')),
        );
        expect(stop.height, greaterThanOrEqualTo(44));
        for (final target in [heading, ip, stop]) {
          expect(target.overlaps(ring), isFalse);
        }
        _restorePlatform();
      }
      final mobile = await _fixture(
        tester,
        language: 'zh-Hans',
        snapshot: null,
        reachable: false,
      );
      addTearDown(mobile.dispose);
      await _pumpShell(
        tester,
        mobile,
        platformOs: 'android',
        dark: false,
        language: 'zh-Hans',
        size: const Size(390, 844),
      );
      expect(tester.takeException(), isNull);
      final hero = tester.getRect(find.byKey(const Key('home-hero-card')));
      expect(hero.height, lessThanOrEqualTo(230));
      final card = tester.widget<Container>(
        find.byKey(const Key('home-hero-card')),
      );
      final decoration = card.decoration! as BoxDecoration;
      expect(decoration.gradient, isNull);
      expect(decoration.border, isNull);
      expect(decoration.color, isNull);
      expect(find.byKey(const Key('home-connection-ribbon')), findsOneWidget);
      _restorePlatform();
    },
  );

  if (_dir == null || _dir?.isEmpty == true) {
    test(
      'compact visual evidence capture is opt-in',
      () {},
      skip: 'set P2WLAN_COMPACT_C_DIR',
    );
    return;
  }

  testWidgets('capture compact C static screenshots', (tester) async {
    final manifest = <Map<String, Object>>[];
    const languages = ['zh-Hans', 'zh-Hant', 'ja', 'ko', 'en'];
    final cases =
        <
          ({
            String name,
            Size size,
            String language,
            bool dark,
            double scale,
            String platform,
            String state,
            bool zero,
            bool longNames,
            bool data,
          })
        >[
          (
            name: '1080x752-light-zh-zero.png',
            size: const Size(1080, 752),
            language: 'zh-Hans',
            dark: false,
            scale: 1,
            platform: 'macos',
            state: 'connected-zero',
            zero: true,
            longNames: false,
            data: false,
          ),
          (
            name: '1280x800-light-zh-data.png',
            size: const Size(1280, 800),
            language: 'zh-Hans',
            dark: false,
            scale: 1,
            platform: 'macos',
            state: 'connected-data',
            zero: false,
            longNames: false,
            data: true,
          ),
          (
            name: '1080x752-dark-en-zero.png',
            size: const Size(1080, 752),
            language: 'en',
            dark: true,
            scale: 1,
            platform: 'macos',
            state: 'connected-zero',
            zero: true,
            longNames: false,
            data: false,
          ),
          (
            name: '1280x800-dark-en-data.png',
            size: const Size(1280, 800),
            language: 'en',
            dark: true,
            scale: 1,
            platform: 'macos',
            state: 'connected-data',
            zero: false,
            longNames: false,
            data: true,
          ),
          (
            name: '680x500-light-en-min.png',
            size: const Size(680, 500),
            language: 'en',
            dark: false,
            scale: 1,
            platform: 'macos',
            state: 'connected-data',
            zero: false,
            longNames: false,
            data: true,
          ),
          (
            name: '390x844-light-zh-mobile.png',
            size: const Size(390, 844),
            language: 'zh-Hans',
            dark: false,
            scale: 1,
            platform: 'android',
            state: 'connected-data',
            zero: false,
            longNames: false,
            data: true,
          ),
          (
            name: '390x844-dark-en-mobile.png',
            size: const Size(390, 844),
            language: 'en',
            dark: true,
            scale: 1,
            platform: 'android',
            state: 'connected-data',
            zero: false,
            longNames: false,
            data: true,
          ),
          (
            name: '1280x800-light-en-long-names.png',
            size: const Size(1280, 800),
            language: 'en',
            dark: false,
            scale: 1,
            platform: 'macos',
            state: 'connected-long',
            zero: false,
            longNames: true,
            data: true,
          ),
          (
            name: '1080x752-light-zh-long-ip.png',
            size: const Size(1080, 752),
            language: 'zh-Hans',
            dark: false,
            scale: 1,
            platform: 'macos',
            state: 'connected-long-ip',
            zero: false,
            longNames: false,
            data: false,
          ),
          (
            name: '1080x752-light-zh-200.png',
            size: const Size(1080, 752),
            language: 'zh-Hans',
            dark: false,
            scale: 2,
            platform: 'macos',
            state: 'connected-zero',
            zero: true,
            longNames: false,
            data: false,
          ),
          (
            name: '390x844-light-zh-mobile-200.png',
            size: const Size(390, 844),
            language: 'zh-Hans',
            dark: false,
            scale: 2,
            platform: 'android',
            state: 'connected-data',
            zero: false,
            longNames: false,
            data: true,
          ),
          (
            name: '1080x752-light-zh-offline.png',
            size: const Size(1080, 752),
            language: 'zh-Hans',
            dark: false,
            scale: 1,
            platform: 'macos',
            state: 'offline',
            zero: true,
            longNames: false,
            data: false,
          ),
          (
            name: '1080x752-light-zh-stale.png',
            size: const Size(1080, 752),
            language: 'zh-Hans',
            dark: false,
            scale: 1,
            platform: 'macos',
            state: 'stale',
            zero: false,
            longNames: false,
            data: false,
          ),
          for (final language in languages)
            if (language != 'zh-Hans')
              (
                name: '1080x752-light-${language.toLowerCase()}.png',
                size: const Size(1080, 752),
                language: language,
                dark: false,
                scale: 1,
                platform: 'macos',
                state: 'connected-zero',
                zero: true,
                longNames: false,
                data: false,
              ),
          (
            name: '680x500-light-zh-200.png',
            size: const Size(680, 500),
            language: 'zh-Hans',
            dark: false,
            scale: 2,
            platform: 'macos',
            state: 'connected-zero',
            zero: true,
            longNames: false,
            data: false,
          ),
          (
            name: '390x844-light-zh-mobile-offline.png',
            size: const Size(390, 844),
            language: 'zh-Hans',
            dark: false,
            scale: 1,
            platform: 'android',
            state: 'offline',
            zero: true,
            longNames: false,
            data: false,
          ),
        ];
    for (final item in cases) {
      final snapshot = item.state == 'offline'
          ? null
          : item.state == 'connected-long-ip'
          ? _snapshot(virtualIp: 'fd00:1234:5678:9abc:def0:1234:5678:9abc')
          : _snapshot(zero: item.zero, longNames: item.longNames);
      final fixture = await _fixture(
        tester,
        language: item.language,
        snapshot: snapshot,
        longDeviceName: item.longNames,
        reachable: item.state != 'offline',
        stale: item.state == 'stale',
      );
      addTearDown(fixture.dispose);
      await _pumpShell(
        tester,
        fixture,
        platformOs: item.platform,
        dark: item.dark,
        language: item.language,
        size: item.size,
        textScale: item.scale,
      );
      if (item.data) {
        await _seedTraffic(tester, fixture.status);
      }
      expect(tester.takeException(), isNull, reason: item.name);
      final heroRect = _firstRect(tester, [
        const Key('home-hero-card'),
        const Key('home-connection-card'),
        const Key('home-offline-connection-card'),
      ]);
      final ringRect = _firstRect(tester, [
        const Key('home-connection-ribbon'),
      ]);
      await _save(
        tester,
        item.name,
        {
          'logical_width': item.size.width,
          'logical_height': item.size.height,
          'pixel_ratio': item.name.startsWith('1080x752-light-zh-zero') ? 2 : 1,
          'dark': item.dark,
          'language': item.language,
          'text_scale': item.scale,
          'platform': item.platform,
          'state': item.state,
          'entry': 'P2WlanShell',
          'data': 'synthetic fixture only',
          if (heroRect != null) 'hero_height': heroRect.height,
          if (ringRect != null) 'ring_width': ringRect.width,
          if (ringRect != null) 'ring_height': ringRect.height,
        },
        manifest,
        pixelRatio: item.name.startsWith('1080x752-light-zh-zero') ? 2 : 1,
      );
      _restorePlatform();
    }
    await tester.runAsync(() async {
      final file = File('${_dir!}${Platform.pathSeparator}manifest.json');
      await file.writeAsString(
        const JsonEncoder.withIndent('  ').convert({
          'group': 'C',
          'baseline': 'ce34d471d61cea79e1ec520ed88982ddcb17d921',
          'route': 'P2WlanShell production shell + DashboardPage home',
          'frames': manifest,
        }),
      );
    });
  });

  testWidgets('capture compact C motion frames', (tester) async {
    final entries = <Map<String, Object?>>[];
    Future<Uint8List> capture(
      String name,
      int simulatedMs,
      String phase, {
      Map<String, Object>? extra,
    }) async {
      final bytes = await _capturePng(tester, pixelRatio: 1);
      await tester.runAsync(() async {
        final file = File('${_dir!}${Platform.pathSeparator}$name');
        await file.parent.create(recursive: true);
        await file.writeAsBytes(bytes, flush: true);
      });
      entries.add({
        'name': name,
        'simulated_ms': simulatedMs,
        'phase': phase,
        'handshake_trace': find
            .byType(P2WlanHandshakeTrace)
            .evaluate()
            .isNotEmpty,
        'visual_phase': find.byType(P2WlanConnectionVisual).evaluate().isEmpty
            ? null
            : tester
                  .widget<P2WlanConnectionVisual>(
                    find.byType(P2WlanConnectionVisual),
                  )
                  .phase
                  .name,
        ...?extra,
      });
      return bytes;
    }

    final fixture = await _fixture(
      tester,
      language: 'zh-Hans',
      snapshot: _snapshot(zero: true),
      busy: true,
    );
    addTearDown(fixture.dispose);
    await _pumpShell(
      tester,
      fixture,
      platformOs: 'macos',
      dark: false,
      language: 'zh-Hans',
      size: const Size(1080, 752),
    );
    await capture('connecting-0000.png', 0, 'connecting');
    await tester.pump(const Duration(milliseconds: 80));
    await capture('connecting-0080.png', 80, 'connecting');
    fixture.status.set(busy: false);
    await tester.pump();
    var elapsed = 0;
    await capture('enter-0000.png', elapsed, 'enter');
    for (final step in [80, 100, 140, 200, 280]) {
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
    fixture.status.set(busy: true);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 40));
    await capture('interrupt-0000.png', 0, 'interrupt');
    fixture.status.set(busy: false);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 120));
    fixture.status.set(busy: true);
    await tester.pump();
    await capture('interrupt-0120.png', 120, 'interrupt');
    await tester.pump(const Duration(milliseconds: 90));
    await capture('interrupt-0210.png', 210, 'interrupt');
    await tester.pump(const Duration(milliseconds: 220));
    await capture('interrupt-settled.png', 430, 'interrupt');
    fixture.status.set(busy: false);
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
    _restorePlatform();

    final reduced = await _fixture(
      tester,
      language: 'zh-Hans',
      snapshot: _snapshot(zero: true),
      busy: true,
    );
    addTearDown(reduced.dispose);
    await _pumpShell(
      tester,
      reduced,
      platformOs: 'macos',
      dark: false,
      language: 'zh-Hans',
      size: const Size(1080, 752),
      disableAnimations: true,
    );
    reduced.status.set(busy: false);
    await tester.pump();
    final reduced0 = await capture('reduced-0000.png', 0, 'reduced');
    await tester.pump(const Duration(milliseconds: 600));
    final reduced600 = await capture('reduced-0600.png', 600, 'reduced');
    expect(reduced0, reduced600);
    _restorePlatform();
    await tester.runAsync(() async {
      final file = File(
        '${_dir!}${Platform.pathSeparator}motion-manifest.json',
      );
      await file.writeAsString(
        const JsonEncoder.withIndent('  ').convert({
          'group': 'C',
          'baseline': 'ce34d471d61cea79e1ec520ed88982ddcb17d921',
          'route': 'P2WlanShell desktop 1080x752 production home',
          'frames': entries,
        }),
      );
    });
  });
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
