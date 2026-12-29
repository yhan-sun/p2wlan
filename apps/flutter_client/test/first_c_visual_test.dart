import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;
import 'dart:ui' show Tristate;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:crypto/crypto.dart';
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
import 'package:p2wlan_flutter_client/core/traffic/traffic_history_store.dart';
import 'package:p2wlan_flutter_client/features/dashboard/first_hover.dart';
import 'package:p2wlan_flutter_client/features/dashboard/first_design_copy.dart';
import 'package:p2wlan_flutter_client/core/presentation/network_overview.dart';
import 'package:p2wlan_flutter_client/shared/widgets/traffic_history_scope.dart';

const _rootKey = ValueKey('first-c-shell-root');
final _dir = Platform.environment['P2WLAN_FIRST_C_DIR']?.trim();
final _polishDir = Platform.environment['P2WLAN_POLISH_C_DIR']?.trim();
final _detailDir = Platform.environment['P2WLAN_DETAIL_C_DIR']?.trim();
final _focusDir = Platform.environment['P2WLAN_FOCUS_C_DIR']?.trim();
final _desktop = PlatformCapabilities.fromPlatform('macos');

DiagnosticsSnapshot _snapshot({
  bool zero = false,
  bool longNames = false,
  bool abnormal = false,
  bool subnet = false,
  String virtualIp = '10.20.0.1',
}) {
  final raw = jsonDecode(
    File('test/fixtures/status_connected.json').readAsStringSync(),
  ) as Map<String, dynamic>;
  raw['network_id'] = 'default';
  raw['node_id'] = 'node-local-demo';
  raw['virtual_ip'] = virtualIp;
  final health = raw['health'] as Map<String, dynamic>;
  health['status'] = 'healthy';
  health['control_connected'] = !abnormal;
  health['device_lease_healthy'] = true;
  health['reauth_required'] = false;
  final template =
      jsonDecode(jsonEncode((raw['peers'] as List)[0])) as Map<String, dynamic>;
  final relayTemplate =
      jsonDecode(jsonEncode((raw['peers'] as List)[1])) as Map<String, dynamic>;
  Map<String, dynamic> peer(
    Map<String, dynamic> base, {
    required String id,
    required String name,
    required String ip,
    required bool direct,
    required int latency,
  }) {
    final p = jsonDecode(jsonEncode(base)) as Map<String, dynamic>;
    p['node_id'] = id;
    p['device_name'] = name;
    p['virtual_ip'] = ip;
    p['online'] = true;
    p['last_seen'] = DateTime.now().millisecondsSinceEpoch;
    p['state'] = direct ? 'direct' : 'relay';
    p['active_path'] = direct ? 'direct' : 'relay';
    p['is_relay'] = !direct;
    p['is_public_udp_direct'] = direct;
    p['warning'] = null;
    for (final key in ['direct', 'relay']) {
      final m = p[key] as Map<String, dynamic>;
      m['last_error'] = null;
      m['consecutive_failures'] = 0;
      m['latency_ms'] =
          (direct && key == 'direct') || (!direct && key == 'relay')
          ? latency
          : null;
    }
    return p;
  }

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
  } else {
    final peers = [
      peer(
        template,
        id: 'peer-macmini',
        name: longNames
            ? 'Engineering-Workstation-Ultra-Long-Name-North-Wing-01'
            : 'Mac mini',
        ip: '10.20.0.2',
        direct: true,
        latency: 12,
      ),
      peer(
        template,
        id: 'peer-studio',
        name: longNames
            ? 'Home-NAS-Backup-Archive-With-Very-Long-Label-02'
            : 'Studio PC',
        ip: '10.20.0.4',
        direct: true,
        latency: 24,
      ),
      peer(
        relayTemplate,
        id: 'peer-pixel',
        name: 'Pixel 9',
        ip: '10.20.0.7',
        direct: false,
        latency: 48,
      ),
      if (subnet)
        peer(
          template,
          id: 'peer-gateway',
          name: '家庭网关',
          ip: '10.20.0.8',
          direct: true,
          latency: 9,
        ),
    ];
    raw['peers'] = peers;
    raw['stats'] = {
      ...(raw['stats'] as Map<String, dynamic>),
      'total_peers': peers.length,
      'direct_connections': subnet ? 3 : 2,
      'relay_connections': 1,
      'total_bytes_sent': 384 * 1024 * 1024,
      'total_bytes_received': 2 * 1024 * 1024 * 1024,
    };
    if (subnet) {
      raw['subnet_routing'] = {
        'state': 'active',
        'role': 'client',
        'prefix': '192.168.50.0/24',
        'gateway_device_id': 'peer-gateway',
        'remaining_seconds': 20,
      };
    }
  }
  return DiagnosticsSnapshot.fromJson(raw);
}

class _FirstStatus extends StatusStore {
  _FirstStatus(SettingsStore settings)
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
    Map<String, PeerTransferRate> next,
  ) {
    sampledAt = at;
    sampledFrom = from;
    rates = next;
    trafficRevision += 1;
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
  DateTime? get lastSuccessfulStatusAt => snapshotValue == null || staleValue
      ? null
      : DateTime(2026, 12, 28, 10, 24);
  @override
  bool get snapshotStale => staleValue;
  @override
  bool get daemonBusy => false;
  @override
  bool get daemonStarting => false;
  @override
  int get sessionRevision => 0;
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
  final _FirstStatus status;
  final TrafficHistoryStore history;
  void dispose() {
    status.dispose();
    settings.dispose();
    history.dispose();
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  }
}

Future<_Fixture> _fixture(
  WidgetTester tester, {
  required String language,
  DiagnosticsSnapshot? snapshot,
  bool reachable = true,
  bool longDeviceName = false,
}) async {
  final result = await tester.runAsync(() async {
    final dir = Directory.systemTemp.createTempSync('p2wlan-c-first-');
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
        authToken: 'a.eyJ1c2VyX2lkIjoiZGVtbyJ9.b',
        accountEmail: 'demo@example.test',
        accountUsername: 'demo',
        deviceName: longDeviceName
            ? 'Engineering-Workstation-Ultra-Long-Name-North-Wing-01'
            : 'MacBook Air',
        onboardingCompleted: true,
      ),
    );
    final status = _FirstStatus(settings)
      ..snapshotValue = snapshot
      ..healthValue = reachable;
    final history = TrafficHistoryStore(persistent: false);
    await history.load();
    if (snapshot != null) {
      Future<void> observeBytes(int upload, int download, int revision) async {
        final raw =
            jsonDecode(jsonEncode(snapshot.raw)) as Map<String, dynamic>;
        raw['network_id'] = 'default';
        raw['node_id'] = 'node-local-demo';
        raw['revision'] = revision;
        raw['captured_revision'] = revision;
        raw['peer_snapshot_stale'] = false;
        (raw['health'] as Map<String, dynamic>)['device_lease_healthy'] = true;
        final peers = raw['peers'] as List<dynamic>;
        (raw['stats'] as Map<String, dynamic>)['total_peers'] = peers.length;
        if (peers.isNotEmpty) {
          for (var i = 0; i < peers.length; i++) {
            final p = peers[i] as Map<String, dynamic>;
            p['bytes_sent'] =
                upload ~/ peers.length + (i == 0 ? upload % peers.length : 0);
            p['bytes_received'] =
                download ~/ peers.length +
                (i == 0 ? download % peers.length : 0);
          }
        }
        final snap = DiagnosticsSnapshot.fromJson(raw);
        final temp = _FirstStatus(settings)..snapshotValue = snap;
        history.observe(
          settings: settings.settings,
          scopes: NetworkOverview.read(temp).scopes,
        );
        temp.dispose();
      }

      await observeBytes(0, 0, 1);
      await observeBytes(12340000000, 36280000000, 2);
    }
    return _Fixture(dir, settings, status, history);
  });
  return result!;
}

Widget _host(
  _Fixture fixture, {
  required bool dark,
  required String language,
  required Size size,
  String platform = 'macos',
  double textScale = 1,
  bool disableAnimations = false,
}) {
  final theme =
      (dark
              ? AppTheme.darkThemeFor(language, operatingSystem: platform)
              : AppTheme.lightThemeFor(language, operatingSystem: platform))
          .copyWith(
            platform: platform == 'android'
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
        child: AppStringsScope(
          strings: AppStrings.fromCode(language),
          child: TrafficHistoryScope(
            store: fixture.history,
            settings: fixture.settings.settings,
            onRefresh: () {},
            child: RepaintBoundary(
              key: _rootKey,
              child: P2WlanShell(
                key: UniqueKey(),
                settingsStore: fixture.settings,
                statusStore: fixture.status,
                capabilities: platform == 'android'
                    ? PlatformCapabilities.fromPlatform('android')
                    : _desktop,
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
  required bool dark,
  required String language,
  required Size size,
  String platform = 'macos',
  double textScale = 1,
  bool disableAnimations = false,
}) async {
  debugDefaultTargetPlatformOverride = platform == 'android'
      ? TargetPlatform.android
      : TargetPlatform.macOS;
  debugDisableShadows = false;
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    _host(
      fixture,
      dark: dark,
      language: language,
      size: size,
      platform: platform,
      textScale: textScale,
      disableAnimations: disableAnimations,
    ),
  );
  await tester.pumpAndSettle();
}

void _restore() {
  debugDisableShadows = true;
  debugDefaultTargetPlatformOverride = null;
}

Future<Uint8List> _png(WidgetTester tester) async {
  await tester.pump();
  final boundary = tester.renderObject<RenderRepaintBoundary>(
    find.byKey(_rootKey),
  );
  final image = await tester.runAsync(() => boundary.toImage(pixelRatio: 2));
  final bytes = await tester.runAsync(
    () => image!.toByteData(format: ui.ImageByteFormat.png),
  );
  image?.dispose();
  return bytes!.buffer.asUint8List();
}

final _manifest = <Map<String, Object?>>[];
final _polishManifest = <Map<String, Object?>>[];
final _detailManifest = <Map<String, Object?>>[];
final _focusManifest = <Map<String, Object?>>[];

Future<void> _save(
  WidgetTester tester,
  String name, {
  required String scene,
  required bool dark,
  required String language,
  required Size size,
  required String platform,
  required double textScale,
  required String state,
  bool reducedMotion = false,
  String? root,
  List<Map<String, Object?>>? manifest,
}) async {
  final bytes = await _png(tester);
  final filePath = name.endsWith('.png') ? name : '$name.png';
  final outputRoot = root ?? _dir!;
  await tester.runAsync(() async {
    final file = File('$outputRoot${Platform.pathSeparator}$filePath');
    await file.parent.create(recursive: true);
    await file.writeAsBytes(bytes, flush: true);
  });
  (manifest ?? _manifest).add({
    'file': filePath,
    'scene': scene,
    'theme': dark ? 'dark' : 'light',
    'language': language,
    'logical_size': '${size.width.toInt()}x${size.height.toInt()}',
    'pixel_ratio': 2.0,
    'text_scale': textScale,
    'platform': platform,
    'state': state,
    'reduced_motion': reducedMotion,
    'entry': 'production P2WlanShell/DashboardPage/DiagnosticsPage',
    'data': 'synthetic desensitized fixture only',
    'bytes': bytes.length,
    'sha256': sha256.convert(bytes).toString(),
  });
}

Future<void> _seedTraffic(WidgetTester tester, _FirstStatus status) async {
  final base = DateTime.utc(2026, 1, 1, 12);
  for (var index = 0; index < 12; index++) {
    final wave = index / 11;
    status.setTraffic(
      base.add(Duration(seconds: (index + 1) * 5)),
      base.add(Duration(seconds: index * 5)),
      {
        'peer-macmini': PeerTransferRate(
          uploadBytesPerSecond: (18000 + 9000 * math.sin(wave * math.pi))
              .round(),
          downloadBytesPerSecond:
              (42000 + 24000 * math.cos(wave * math.pi * 1.35)).round(),
        ),
        'peer-studio': PeerTransferRate(
          uploadBytesPerSecond: (3000 + 2200 * wave).round(),
          downloadBytesPerSecond: (7000 + 5000 * wave).round(),
        ),
        'peer-pixel': PeerTransferRate(
          uploadBytesPerSecond: (500 + 700 * wave).round(),
          downloadBytesPerSecond: (1500 + 1700 * wave).round(),
        ),
      },
    );
    await tester.pump(const Duration(milliseconds: 16));
  }
  await tester.pumpAndSettle();
}

Future<void> _openDiagnostics(WidgetTester tester) async {
  await tester.tap(find.byKey(const Key('desktop-sidebar-status')));
  await tester.pumpAndSettle();
}

Future<void> _openTraffic(WidgetTester tester) async {
  final details = find.byKey(const Key('home-traffic-details'));
  await tester.ensureVisible(details);
  await tester.pumpAndSettle();
  await tester.tap(details);
  await tester.pumpAndSettle();
}

Future<void> _openSubnet(WidgetTester tester) async {
  final advanced = find.byKey(const Key('diagnostics-advanced'));
  await tester.ensureVisible(advanced);
  await tester.pump(const Duration(milliseconds: 300));
  await tester.tap(advanced);
  await tester.pump(const Duration(milliseconds: 900));
  final open = find.byKey(const Key('diagnostics-subnet-page-open'));
  await tester.ensureVisible(open);
  await tester.pump(const Duration(milliseconds: 300));
  await tester.tap(open);
  await tester.pump(const Duration(milliseconds: 700));
}

Future<int> _pixelAt(WidgetTester tester, Offset point) async {
  final boundary = tester.renderObject<RenderRepaintBoundary>(
    find.byKey(_rootKey),
  );
  final value = await tester.runAsync(() async {
    final image = await boundary.toImage();
    try {
      final bytes = (await image.toByteData(
        format: ui.ImageByteFormat.rawRgba,
      ))!;
      final x = point.dx.floor().clamp(0, image.width - 1);
      final y = point.dy.floor().clamp(0, image.height - 1);
      return bytes.getUint32((y * image.width + x) * 4);
    } finally {
      image.dispose();
    }
  });
  return value!;
}

void _polishInteractionTests() {
  testWidgets('first hover rows ease 130ms, reverse and stay aligned', (
    tester,
  ) async {
    final fixture = await _fixture(
      tester,
      language: 'zh-Hans',
      snapshot: _snapshot(subnet: true),
    );
    addTearDown(fixture.dispose);
    await _pump(
      tester,
      fixture,
      dark: false,
      language: 'zh-Hans',
      size: const Size(1080, 752),
    );
    await _openDiagnostics(tester);
    final rowA = find.byKey(const Key('diagnostics-recent-logs-row'));
    final rowB = find.byKey(const Key('diagnostics-advanced'));
    await tester.ensureVisible(rowB);
    await tester.pumpAndSettle();
    final rectA = tester.getRect(rowA);
    final rectB = tester.getRect(rowB);
    final pointA = Offset(rectA.left + 4, rectA.top + 4);
    final pointB = Offset(rectB.left + 4, rectB.top + 4);
    final idleA = await _pixelAt(tester, pointA);
    final idleB = await _pixelAt(tester, pointB);

    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    addTearDown(mouse.removePointer);
    await mouse.addPointer(location: const Offset(2, 2));
    await tester.pump();

    // Enter: 65ms is visibly between idle and the settled surface.
    await mouse.moveTo(pointA);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 65));
    final midA = await _pixelAt(tester, pointA);
    expect(midA, isNot(idleA), reason: 'hover must start before 130ms');
    await tester.pump(const Duration(milliseconds: 65));
    final fullA = await _pixelAt(tester, pointA);
    expect(fullA, isNot(idleA));
    expect(midA, isNot(fullA), reason: 'fade should interpolate, not snap');
    expect(tester.getRect(rowA), rectA, reason: 'hover must not shift layout');

    // Leave reverses from the current value; 40ms is still mid-fade.
    await mouse.moveTo(const Offset(2, 2));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 40));
    final leaveMid = await _pixelAt(tester, pointA);
    expect(leaveMid, isNot(idleA));
    expect(leaveMid, isNot(fullA));
    await tester.pump(const Duration(milliseconds: 120));
    expect(await _pixelAt(tester, pointA), idleA);

    // Retarget mid-fade: enter 50ms, leave 30ms, re-enter 20ms.
    await mouse.moveTo(pointA);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    final firstRise = await _pixelAt(tester, pointA);
    await mouse.moveTo(const Offset(2, 2));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 30));
    final partlyFallen = await _pixelAt(tester, pointA);
    expect(partlyFallen, isNot(idleA));
    expect(partlyFallen, isNot(firstRise));
    await mouse.moveTo(pointA);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 20));
    final resumed = await _pixelAt(tester, pointA);
    expect(resumed, isNot(idleA));
    await tester.pumpAndSettle();
    expect(await _pixelAt(tester, pointA), fullA);

    // Rapid cross-row: leave A and enter B in one pointer move.
    await mouse.moveTo(const Offset(2, 2));
    await tester.pumpAndSettle();
    await mouse.moveTo(pointA);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    await mouse.moveTo(pointB);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 30));
    final crossA = await _pixelAt(tester, pointA);
    final crossB = await _pixelAt(tester, pointB);
    expect(crossA, isNot(idleA), reason: 'outgoing row still fading');
    expect(crossB, isNot(idleB), reason: 'incoming row already fading');
    expect(tester.getRect(rowA), rectA, reason: 'crossing must not jump');
    expect(tester.getRect(rowB), rectB, reason: 'crossing must not jump');
    await tester.pumpAndSettle();
    expect(await _pixelAt(tester, pointA), idleA);
    final steadyB = await _pixelAt(tester, pointB);
    expect(steadyB, isNot(idleB));
    expect(tester.takeException(), isNull);

    // Semantics, focusability and keyboard activation remain intact.
    final handle = tester.ensureSemantics();
    try {
      expect(
        tester.getSemantics(rowB),
        isSemantics(isButton: true, isFocusable: true, hasTapAction: true),
      );
    } finally {
      handle.dispose();
    }
    final rowWidget = tester.widget<FirstHoverRow>(rowB);
    final focusNode = rowWidget.focusNode!;
    focusNode.requestFocus();
    await tester.pump();
    expect(focusNode.hasFocus, isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump(const Duration(milliseconds: 500));
    expect(
      find.byKey(const Key('diagnostics-subnet-page-open')),
      findsOneWidget,
    );
    final inkWells = tester.widgetList<InkWell>(
      find.descendant(of: rowA, matching: find.byType(InkWell)),
    );
    for (final ink in inkWells) {
      expect(ink.splashFactory, NoSplash.splashFactory);
      expect(
        ink.overlayColor?.resolve({WidgetState.hovered}),
        Colors.transparent,
      );
    }
    await mouse.moveTo(const Offset(2, 2));
    await tester.pump(const Duration(milliseconds: 300));
    expect(tester.takeException(), isNull);
    _restore();
  });

  testWidgets('first hover respects reduced motion and narrow long copy', (
    tester,
  ) async {
    // Reduced motion: hover surface reaches final value without a tween.
    final reduced = await _fixture(
      tester,
      language: 'zh-Hans',
      snapshot: _snapshot(),
    );
    addTearDown(reduced.dispose);
    await _pump(
      tester,
      reduced,
      dark: false,
      language: 'zh-Hans',
      size: const Size(1080, 752),
      disableAnimations: true,
    );
    final homeRow = find.byKey(const Key('home-connection-details'));
    await tester.ensureVisible(homeRow);
    await tester.pumpAndSettle();
    final homeRect = tester.getRect(homeRow);
    final homePoint = Offset(homeRect.left + 8, homeRect.top + 4);
    final homeIdle = await _pixelAt(tester, homePoint);
    final homeMouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await homeMouse.addPointer(location: const Offset(2, 2));
    await homeMouse.moveTo(homePoint);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 16));
    final immediate = await _pixelAt(tester, homePoint);
    expect(immediate, isNot(homeIdle));
    await tester.pump(const Duration(milliseconds: 300));
    expect(await _pixelAt(tester, homePoint), immediate);
    await homeMouse.moveTo(const Offset(2, 2));
    await tester.pump(const Duration(milliseconds: 16));
    expect(await _pixelAt(tester, homePoint), homeIdle);
    await homeMouse.removePointer();
    _restore();

    // Narrow 866x575 dark + long English copy overlays within the viewport.
    final narrow = await _fixture(
      tester,
      language: 'en',
      snapshot: _snapshot(longNames: true),
    );
    addTearDown(narrow.dispose);
    await _pump(
      tester,
      narrow,
      dark: true,
      language: 'en',
      size: const Size(866, 575),
    );
    await _openDiagnostics(tester);
    final row = find.byKey(const Key('diagnostics-recent-logs-row'));
    await tester.ensureVisible(row);
    await tester.pumpAndSettle();
    final rect = tester.getRect(row);
    expect(rect.left - 8, greaterThanOrEqualTo(0));
    expect(rect.right + 8, lessThanOrEqualTo(866));
    final point = Offset(rect.left + 4, rect.top + 4);
    final idle = await _pixelAt(tester, point);
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: const Offset(2, 2));
    await mouse.moveTo(point);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 65));
    expect(await _pixelAt(tester, point), isNot(idle));
    await tester.pump(const Duration(milliseconds: 65));
    final full = await _pixelAt(tester, point);
    await mouse.moveTo(const Offset(2, 2));
    await tester.pumpAndSettle();
    expect(await _pixelAt(tester, point), idle);
    expect(full, isNot(idle));
    await mouse.removePointer();
    expect(tester.takeException(), isNull);
    _restore();
  });
}

Future<void> _polishCaptureTests(WidgetTester tester) async {
  _polishManifest.clear();
  Future<void> capture({
    required String name,
    required String kind,
    required bool dark,
    required String language,
    required Size size,
    double textScale = 1,
    bool longNames = false,
    bool reducedMotion = false,
    String? seedTraffic,
  }) async {
    final snapshot = switch (kind) {
      'home-zero' => _snapshot(zero: true, longNames: longNames),
      'diag-bad' => _snapshot(abnormal: true),
      'subnet' => _snapshot(subnet: true),
      _ => _snapshot(longNames: longNames),
    };
    final fixture = await _fixture(
      tester,
      language: language,
      snapshot: kind == 'home-off' ? null : snapshot,
      reachable: kind != 'home-off',
      longDeviceName: longNames,
    );
    addTearDown(fixture.dispose);
    await _pump(
      tester,
      fixture,
      dark: dark,
      language: language,
      size: size,
      textScale: textScale,
      disableAnimations: reducedMotion,
    );
    if (kind == 'home') await _seedTraffic(tester, fixture.status);
    if (kind == 'traffic') {
      await _openTraffic(tester);
      await _seedTraffic(tester, fixture.status);
    }
    if (kind == 'diag' || kind == 'diag-bad') await _openDiagnostics(tester);
    if (kind == 'subnet') {
      await _openDiagnostics(tester);
      await _openSubnet(tester);
    }
    expect(tester.takeException(), isNull, reason: name);
    await _save(
      tester,
      name,
      scene: '$kind polish-c aligned production route',
      dark: dark,
      language: language,
      size: size,
      platform: 'macos',
      textScale: textScale,
      state: kind,
      reducedMotion: reducedMotion,
      root: _polishDir,
      manifest: _polishManifest,
    );
    _restore();
  }

  Future<void> captureHover({
    required String name,
    required String view,
    required bool dark,
    required String language,
    required Size size,
    double textScale = 1,
    bool longNames = false,
    bool crossRow = false,
  }) async {
    final fixture = await _fixture(
      tester,
      language: language,
      snapshot: _snapshot(longNames: longNames),
      longDeviceName: longNames,
    );
    addTearDown(fixture.dispose);
    await _pump(
      tester,
      fixture,
      dark: dark,
      language: language,
      size: size,
      textScale: textScale,
    );
    if (view == 'diag') await _openDiagnostics(tester);
    final keyA = view == 'home'
        ? const Key('home-connection-details')
        : const Key('diagnostics-recent-logs-row');
    final keyB = const Key('diagnostics-advanced');
    final rowA = find.byKey(keyA);
    await tester.ensureVisible(rowA);
    await tester.pumpAndSettle();
    if (crossRow) {
      await tester.ensureVisible(find.byKey(keyB));
      await tester.pumpAndSettle();
    }
    final rectA = tester.getRect(rowA);
    final pointA = Offset(rectA.left + 12, rectA.top + 6);
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: const Offset(2, 2));
    await tester.pump();
    Future<void> snap(String suffix, String state) => _save(
      tester,
      '$name-$suffix',
      scene: '$view hover sequence on synthetic fixture',
      dark: dark,
      language: language,
      size: size,
      platform: 'macos',
      textScale: textScale,
      state: state,
      root: _polishDir,
      manifest: _polishManifest,
    );
    await snap('idle', 'hover-idle');
    await mouse.moveTo(pointA);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 65));
    await snap('enter-mid65ms', 'hover-enter-65ms');
    await tester.pump(const Duration(milliseconds: 65));
    await snap('enter-full130ms', 'hover-enter-130ms');
    await mouse.moveTo(const Offset(2, 2));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 40));
    await snap('leave-mid40ms', 'hover-leave-40ms');
    await tester.pump(const Duration(milliseconds: 120));
    await snap('leave-settled', 'hover-leave-settled');
    if (crossRow) {
      final rectB = tester.getRect(find.byKey(keyB));
      final pointB = Offset(rectB.left + 12, rectB.top + 6);
      await mouse.moveTo(pointA);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      await mouse.moveTo(pointB);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 30));
      await snap('cross-mid30ms', 'hover-quick-cross-row-30ms');
      await tester.pump(const Duration(milliseconds: 100));
      await snap('cross-settled', 'hover-quick-cross-row-settled');
    }
    await mouse.moveTo(const Offset(2, 2));
    await tester.pumpAndSettle();
    await mouse.removePointer();
    expect(tester.takeException(), isNull, reason: name);
    _restore();
  }

  for (final dark in [false, true]) {
    final theme = dark ? 'dark' : 'light';
    for (final entry in const [
      ('01', 'home'),
      ('13', 'traffic'),
      ('14', 'diag'),
      ('15', 'diag-bad'),
      ('24', 'home-zero'),
      ('29', 'home-off'),
      ('33', 'subnet'),
    ]) {
      await capture(
        name: '$theme/${entry.$1}',
        kind: entry.$2,
        dark: dark,
        language: 'zh-Hans',
        size: const Size(1080, 752),
      );
    }
  }
  await capture(
    name: 'extra/01-866x575-zh-light',
    kind: 'home',
    dark: false,
    language: 'zh-Hans',
    size: const Size(866, 575),
  );
  await capture(
    name: 'extra/14-866x575-zh-dark',
    kind: 'diag',
    dark: true,
    language: 'zh-Hans',
    size: const Size(866, 575),
  );
  await capture(
    name: 'extra/01-866x575-en-long-names-dark',
    kind: 'home',
    dark: true,
    language: 'en',
    size: const Size(866, 575),
    longNames: true,
  );
  await capture(
    name: 'extra/01-200pct-zh-light',
    kind: 'home',
    dark: false,
    language: 'zh-Hans',
    size: const Size(1080, 752),
    textScale: 2,
    longNames: true,
  );
  await capture(
    name: 'extra/14-200pct-en-dark',
    kind: 'diag',
    dark: true,
    language: 'en',
    size: const Size(1080, 752),
    textScale: 2,
    longNames: true,
  );
  await captureHover(
    name: 'hover/light-diag-rows',
    view: 'diag',
    dark: false,
    language: 'zh-Hans',
    size: const Size(1080, 752),
    crossRow: true,
  );
  await captureHover(
    name: 'hover/dark-diag-rows',
    view: 'diag',
    dark: true,
    language: 'zh-Hans',
    size: const Size(1080, 752),
    crossRow: true,
  );
  await captureHover(
    name: 'hover/light-home-header',
    view: 'home',
    dark: false,
    language: 'zh-Hans',
    size: const Size(1080, 752),
  );
  await captureHover(
    name: 'hover/dark-home-header',
    view: 'home',
    dark: true,
    language: 'zh-Hans',
    size: const Size(1080, 752),
  );
  await captureHover(
    name: 'hover/narrow-866x575-dark-en-long',
    view: 'diag',
    dark: true,
    language: 'en',
    size: const Size(866, 575),
    longNames: true,
  );
  await captureHover(
    name: 'hover/200pct-1080x752-light',
    view: 'diag',
    dark: false,
    language: 'zh-Hans',
    size: const Size(1080, 752),
    textScale: 2,
  );
  await tester.runAsync(() async {
    final file = File('${_polishDir!}${Platform.pathSeparator}manifest.json');
    await file.writeAsString(
      const JsonEncoder.withIndent('  ').convert({
        'generated_for': 'P2WLAN-First-20261228 polish-c evidence; synthetic fixtures only; no reference images copied; production Flutter routes',
        'images': _polishManifest,
      }),
      flush: true,
    );
  });
}

void _firstDesignTests() {
  testWidgets('first home uses fade card, 132 ring and design hierarchy', (
    tester,
  ) async {
    final fixture = await _fixture(
      tester,
      language: 'zh-Hans',
      snapshot: _snapshot(),
    );
    addTearDown(fixture.dispose);
    await _pump(
      tester,
      fixture,
      dark: false,
      language: 'zh-Hans',
      size: const Size(1080, 752),
    );
    expect(tester.takeException(), isNull);
    final card = find.byKey(const Key('home-connection-card'));
    final cardRect = tester.getRect(card);
    expect(cardRect.height, inInclusiveRange(84, 92));
    final decoration =
        (tester.widget<Container>(card).decoration! as BoxDecoration);
    expect(decoration.gradient, isNotNull);
    expect(decoration.borderRadius, BorderRadius.circular(16));
    expect(decoration.boxShadow, isEmpty);
    expect(find.byKey(const Key('home-connection-solid-dot')), findsOneWidget);
    expect(
      tester.getSize(find.byKey(const Key('home-connection-solid-dot'))),
      const Size.square(7),
    );
    final ring = tester.getRect(
      find.byKey(const Key('home-connection-ribbon')),
    );
    expect(ring.width, closeTo(132, 2));
    final title = tester.getRect(
      find.byKey(const Key('home-current-network-title')),
    );
    final heading = tester.getRect(
      find.byKey(const Key('home-connection-heading')),
    );
    expect((title.center.dy - heading.center.dy).abs(), lessThanOrEqualTo(2));
    expect(
      tester.getRect(find.byKey(const Key('home-virtual-ip'))).right,
      lessThan(cardRect.right),
    );
    expect(find.text('本机已连接'), findsOneWidget);
    expect(find.text('3 条路径已确认'), findsOneWidget);
    expect(find.text('控制服务器正常'), findsOneWidget);
    expect(find.text('实时流量'), findsOneWidget);
    expect(find.byKey(const Key('home-traffic-details')), findsOneWidget);
    expect(find.byKey(const Key('dashboard-stop-button')), findsOneWidget);
    expect(find.byKey(const Key('home-offline-troubleshooting')), findsNothing);
    _restore();
  });

  testWidgets('first home zero and stopped keep unknown/empty semantics', (
    tester,
  ) async {
    final zero = await _fixture(
      tester,
      language: 'zh-Hans',
      snapshot: _snapshot(zero: true),
    );
    addTearDown(zero.dispose);
    await _pump(
      tester,
      zero,
      dark: false,
      language: 'zh-Hans',
      size: const Size(1080, 752),
    );
    expect(find.text('暂无其他设备在线'), findsOneWidget);
    expect(find.text('等待速率样本'), findsOneWidget);
    expect(find.byKey(const Key('home-activity-plot')), findsNothing);
    expect(find.textContaining('上传 0 B'), findsOneWidget);
    expect(find.textContaining('下载 0 B'), findsOneWidget);
    expect(tester.takeException(), isNull);
    _restore();

    final stopped = await _fixture(
      tester,
      language: 'zh-Hans',
      snapshot: null,
      reachable: false,
    );
    addTearDown(stopped.dispose);
    await _pump(
      tester,
      stopped,
      dark: false,
      language: 'zh-Hans',
      size: const Size(1080, 752),
    );
    expect(
      find.byKey(const Key('home-offline-connection-card')),
      findsOneWidget,
    );
    expect(find.text('本机网络已停止'), findsOneWidget);
    expect(find.text('启动主网络'), findsOneWidget);
    expect(find.text('启动主网络后查看设备'), findsOneWidget);
    expect(find.byKey(const Key('home-traffic-card')), findsNothing);
    expect(find.byKey(const Key('dashboard-stop-button')), findsNothing);
    expect(tester.takeException(), isNull);
    _restore();
  });

  testWidgets('first diagnostics healthy/abnormal checks and actions', (
    tester,
  ) async {
    final healthy = await _fixture(
      tester,
      language: 'zh-Hans',
      snapshot: _snapshot(),
    );
    addTearDown(healthy.dispose);
    await _pump(
      tester,
      healthy,
      dark: false,
      language: 'zh-Hans',
      size: const Size(1080, 752),
    );
    await _openDiagnostics(tester);
    expect(find.text('网络运行正常'), findsOneWidget);
    expect(find.text('连接检查'), findsOneWidget);
    expect(find.text('运行中'), findsOneWidget);
    expect(find.text('正常'), findsOneWidget);
    expect(find.text('已就绪'), findsOneWidget);
    expect(find.text('2 条直连  1 条中继'), findsOneWidget);
    expect(find.byKey(const Key('diagnostics-status-mark')), findsOneWidget);
    expect(find.byKey(const Key('diagnostics-copy-summary')), findsOneWidget);
    expect(find.byKey(const Key('diagnostics-advanced')), findsOneWidget);
    expect(find.text('Runtime details'), findsNothing);
    expect(tester.takeException(), isNull);
    _restore();

    final bad = await _fixture(
      tester,
      language: 'zh-Hans',
      snapshot: _snapshot(abnormal: true),
    );
    addTearDown(bad.dispose);
    await _pump(
      tester,
      bad,
      dark: true,
      language: 'zh-Hans',
      size: const Size(1080, 752),
    );
    await _openDiagnostics(tester);
    expect(find.text('无法连接控制服务器'), findsOneWidget);
    expect(find.text('设备目录可能已过期，请检查服务器地址和本机网络。'), findsOneWidget);
    expect(find.text('不可达'), findsOneWidget);
    expect(find.text('等待更新'), findsOneWidget);
    expect(find.byKey(const Key('diagnostics-check-settings')), findsOneWidget);
    expect(
      find.byKey(const Key('diagnostics-check-device-paths')),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
    _restore();
  });

  testWidgets('first traffic details and subnet page route and return', (
    tester,
  ) async {
    final fixture = await _fixture(
      tester,
      language: 'zh-Hans',
      snapshot: _snapshot(),
    );
    addTearDown(fixture.dispose);
    await _pump(
      tester,
      fixture,
      dark: false,
      language: 'zh-Hans',
      size: const Size(1080, 752),
    );
    await _openTraffic(tester);
    expect(find.byKey(const Key('traffic-details-back')), findsOneWidget);
    // B shell hosts the subpage title and scope selector in its title bar;
    // the page body must not repeat a second selector row.
    final trafficHeaderActions = find.byKey(const Key('shell-header-actions'));
    expect(trafficHeaderActions, findsOneWidget);
    expect(
      find.descendant(of: trafficHeaderActions, matching: find.text('主网络')),
      findsOneWidget,
    );
    expect(find.text('流量详情'), findsOneWidget);
    expect(find.byKey(const Key('traffic-current-upload')), findsOneWidget);
    expect(find.byKey(const Key('traffic-current-download')), findsOneWidget);
    expect(find.byKey(const Key('traffic-current-total')), findsOneWidget);
    expect(find.byKey(const Key('traffic-history-total')), findsOneWidget);
    expect(find.byKey(const Key('traffic-details-back')), findsOneWidget);
    await tester.tap(find.byKey(const Key('traffic-details-back')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('home-current-network-title')), findsOneWidget);
    expect(tester.takeException(), isNull);
    _restore();

    final sub = await _fixture(
      tester,
      language: 'zh-Hans',
      snapshot: _snapshot(subnet: true),
    );
    addTearDown(sub.dispose);
    await _pump(
      tester,
      sub,
      dark: false,
      language: 'zh-Hans',
      size: const Size(1080, 752),
    );
    await _openDiagnostics(tester);
    await _openSubnet(tester);
    await tester.pumpAndSettle();
    // B shell owns the subnet refresh action and omits the body duplicate.
    final subnetHeaderActions = find.byKey(const Key('shell-header-actions'));
    expect(subnetHeaderActions, findsOneWidget);
    expect(
      find.descendant(
        of: subnetHeaderActions,
        matching: find.byKey(const Key('diagnostics-subnet-refresh')),
      ),
      findsOneWidget,
    );
    expect(find.byKey(const Key('diagnostics-subnet-refresh')), findsOneWidget);
    expect(find.text('子网访问'), findsOneWidget);
    expect(find.text('个人网络'), findsOneWidget);
    expect(find.text('已生效'), findsWidgets);
    expect(find.text('192.168.50.0/24'), findsOneWidget);
    expect(find.text('家庭网关'), findsOneWidget);
    expect(find.text('路由与租约'), findsOneWidget);
    expect(find.textContaining('尚未验证端到端可达性'), findsOneWidget);
    await tester.tap(find.byKey(const Key('diagnostics-subnet-back')));
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.byKey(const Key('diagnostics-system-status')), findsOneWidget);
    expect(tester.takeException(), isNull);
    _restore();
  });

  testWidgets('first layouts hold at 200 percent, narrow, five languages', (
    tester,
  ) async {
    for (final language in const ['zh-Hans', 'zh-Hant', 'en', 'ja', 'ko']) {
      final fixture = await _fixture(
        tester,
        language: language,
        snapshot: _snapshot(),
      );
      addTearDown(fixture.dispose);
      await _pump(
        tester,
        fixture,
        dark: false,
        language: language,
        size: const Size(680, 500),
      );
      expect(find.byKey(const Key('home-connection-card')), findsOneWidget);
      expect(tester.takeException(), isNull, reason: language);
      _restore();
    }
    final big = await _fixture(
      tester,
      language: 'zh-Hans',
      snapshot: _snapshot(longNames: true),
    );
    addTearDown(big.dispose);
    await _pump(
      tester,
      big,
      dark: false,
      language: 'zh-Hans',
      size: const Size(1080, 752),
      textScale: 2,
    );
    expect(find.byKey(const Key('home-connection-card')), findsOneWidget);
    final card = tester.getRect(find.byKey(const Key('home-connection-card')));
    final ring = tester.getRect(
      find.byKey(const Key('home-connection-ribbon')),
    );
    expect(ring.left, greaterThanOrEqualTo(card.left));
    expect(ring.right, lessThanOrEqualTo(card.right));
    expect(tester.takeException(), isNull);
    _restore();
  });
}

Future<void> _detailCaptureTests(WidgetTester tester) async {
  _detailManifest.clear();
  Object? rectOf(WidgetTester tester, Finder finder) {
    if (finder.evaluate().isEmpty) return null;
    final r = tester.getRect(finder.first);
    return {
      'left': r.left,
      'top': r.top,
      'right': r.right,
      'bottom': r.bottom,
      'width': r.width,
      'height': r.height,
    };
  }

  Future<void> capture({
    required String name,
    required String kind,
    required bool dark,
    required String language,
    required Size size,
    double textScale = 1,
    bool longNames = false,
    String platform = 'macos',
  }) async {
    final snapshot = switch (kind) {
      'zero' => _snapshot(zero: true, longNames: longNames),
      'long' => _snapshot(longNames: true),
      'off' => null,
      _ => _snapshot(longNames: longNames),
    };
    final fixture = await _fixture(
      tester,
      language: language,
      snapshot: snapshot,
      reachable: kind != 'off',
      longDeviceName: longNames,
    );
    addTearDown(fixture.dispose);
    await _pump(
      tester,
      fixture,
      dark: dark,
      language: language,
      size: size,
      textScale: textScale,
      platform: platform,
    );
    if (kind == 'diag') {
      final sidebar = find.byKey(const Key('desktop-sidebar-status'));
      if (sidebar.evaluate().isNotEmpty) {
        await tester.tap(sidebar);
      } else {
        await tester.tap(find.byKey(const Key('shell-desktop-diagnostics')));
      }
      await tester.pumpAndSettle();
    }
    expect(tester.takeException(), isNull, reason: name);
    await _save(
      tester,
      name,
      scene: 'detail-c $kind home/diagnostics production P2WlanShell route',
      dark: dark,
      language: language,
      size: size,
      platform: platform,
      textScale: textScale,
      state: kind,
      root: _detailDir,
      manifest: _detailManifest,
    );
    final entry = _detailManifest.last;
    final metrics = <String, Object?>{};
    for (final key in const [
      'home-connection-card',
      'home-offline-connection-card',
      'home-current-network-title',
      'home-connection-heading',
      'home-device-name',
      'home-virtual-ip',
      'dashboard-stop-button',
      'home-connection-ribbon',
      'home-device-summary-title',
      'home-device-empty',
      'home-traffic-card',
      'home-activity-pending',
      'home-device-section-title',
    ]) {
      final value = rectOf(tester, find.byKey(Key(key)));
      if (value != null) metrics[key] = value;
    }
    final row = rectOf(
      tester,
      find.byWidgetPredicate(
        (widget) =>
            widget.key != null &&
            widget.key.toString().contains('home-device-row-'),
      ),
    );
    if (row != null) metrics['home-device-row-first'] = row;
    metrics['viewport_width'] = size.width;
    metrics['viewport_height'] = size.height;
    metrics['text_scale'] = textScale;
    entry['metrics'] = metrics;
    _restore();
  }

  await capture(
    name: '01_680x500_zh_light_200.png',
    kind: 'home',
    dark: false,
    language: 'zh-Hans',
    size: const Size(680, 500),
    textScale: 2,
  );
  await capture(
    name: '01_680x500_zh_dark_200.png',
    kind: 'home',
    dark: true,
    language: 'zh-Hans',
    size: const Size(680, 500),
    textScale: 2,
  );
  await capture(
    name: '01_680x500_en_light_200_long.png',
    kind: 'long',
    dark: false,
    language: 'en',
    size: const Size(680, 500),
    textScale: 2,
    longNames: true,
  );
  await capture(
    name: '01_680x500_zh_light.png',
    kind: 'home',
    dark: false,
    language: 'zh-Hans',
    size: const Size(680, 500),
  );
  await capture(
    name: '01_866x575_zh_light_200.png',
    kind: 'home',
    dark: false,
    language: 'zh-Hans',
    size: const Size(866, 575),
    textScale: 2,
  );
  await capture(
    name: '01_866x575_en_dark_long.png',
    kind: 'long',
    dark: true,
    language: 'en',
    size: const Size(866, 575),
    longNames: true,
  );
  await capture(
    name: '01_1080x752_zh_light.png',
    kind: 'home',
    dark: false,
    language: 'zh-Hans',
    size: const Size(1080, 752),
  );
  await capture(
    name: '01_1080x752_zh_dark.png',
    kind: 'home',
    dark: true,
    language: 'zh-Hans',
    size: const Size(1080, 752),
  );
  await capture(
    name: '24_680x500_zh_light_200.png',
    kind: 'zero',
    dark: false,
    language: 'zh-Hans',
    size: const Size(680, 500),
    textScale: 2,
  );
  await capture(
    name: '24_1080x752_zh_light.png',
    kind: 'zero',
    dark: false,
    language: 'zh-Hans',
    size: const Size(1080, 752),
  );
  await capture(
    name: '29_680x500_zh_light_200.png',
    kind: 'off',
    dark: false,
    language: 'zh-Hans',
    size: const Size(680, 500),
    textScale: 2,
  );
  await capture(
    name: '29_1080x752_zh_light.png',
    kind: 'off',
    dark: false,
    language: 'zh-Hans',
    size: const Size(1080, 752),
  );
  await capture(
    name: '14_680x500_zh_light_200.png',
    kind: 'diag',
    dark: false,
    language: 'zh-Hans',
    size: const Size(680, 500),
    textScale: 2,
  );
  await capture(
    name: '01_390x844_zh_light_mobile.png',
    kind: 'home',
    dark: false,
    language: 'zh-Hans',
    size: const Size(390, 844),
    platform: 'android',
  );
  await capture(
    name: '01_390x844_en_dark_200_mobile.png',
    kind: 'home',
    dark: true,
    language: 'en',
    size: const Size(390, 844),
    textScale: 2,
    platform: 'android',
  );
  await tester.runAsync(() async {
    final file = File('${_detailDir!}${Platform.pathSeparator}manifest.json');
    await file.writeAsString(
      const JsonEncoder.withIndent('  ').convert({
        'generated_for': 'P2WLAN-First-20261228 detail/C evidence; synthetic fixtures only; production Flutter routes',
        'images': _detailManifest,
      }),
      flush: true,
    );
  });
}

void _detailHomeTests() {
  Rect rectOf(WidgetTester tester, String key) =>
      tester.getRect(find.byKey(Key(key)));

  Finder firstDeviceRow() => find.byWidgetPredicate(
    (widget) =>
        widget.key != null &&
        widget.key.toString().contains('home-device-row-'),
  );

  testWidgets(
    'detail home narrow 200 percent shares ribbon/action row and keeps first device',
    (tester) async {
      for (final item in const [
        (size: Size(680, 500), language: 'zh-Hans', dark: false, long: false),
        (size: Size(680, 500), language: 'zh-Hans', dark: true, long: false),
        (size: Size(866, 575), language: 'zh-Hans', dark: false, long: false),
        (size: Size(680, 500), language: 'en', dark: false, long: true),
      ]) {
        final fixture = await _fixture(
          tester,
          language: item.language,
          snapshot: _snapshot(longNames: item.long),
          longDeviceName: item.long,
        );
        addTearDown(fixture.dispose);
        await _pump(
          tester,
          fixture,
          dark: item.dark,
          language: item.language,
          size: item.size,
          textScale: 2,
        );
        expect(tester.takeException(), isNull, reason: '$item');
        final hero = rectOf(tester, 'home-connection-card');
        final ring = rectOf(tester, 'home-connection-ribbon');
        final stop = rectOf(tester, 'dashboard-stop-button');
        final devTitle = rectOf(tester, 'home-device-summary-title');
        expect(stop.height, greaterThanOrEqualTo(44));
        expect(stop.width, greaterThanOrEqualTo(64));
        expect(ring.width, inInclusiveRange(120, 150));
        expect(ring.width / ring.height, closeTo(450 / 205, .02));
        expect(ring.overlaps(stop), isFalse);
        expect(
          (ring.center.dy - stop.center.dy).abs(),
          lessThanOrEqualTo(2),
          reason: 'ribbon must share the action row instead of its own row',
        );
        expect(ring.left, greaterThanOrEqualTo(hero.left));
        expect(ring.right, lessThanOrEqualTo(hero.right));
        expect(stop.left, greaterThanOrEqualTo(hero.left));
        expect(stop.right, lessThanOrEqualTo(hero.right));
        for (final key in const [
          'home-current-network-title',
          'home-connection-heading',
          'home-device-name',
          'home-virtual-ip',
        ]) {
          final rect = rectOf(tester, key);
          expect(rect.overlaps(ring), isFalse, reason: '$key vs ring');
          expect(rect.overlaps(stop), isFalse, reason: '$key vs stop');
          expect(rect.left, greaterThanOrEqualTo(hero.left));
          expect(rect.right, lessThanOrEqualTo(hero.right));
        }
        if (item.long) {
          expect(hero.height, lessThan(280));
          expect(devTitle.bottom, lessThan(item.size.height));
        } else {
          expect(hero.height, lessThan(200));
          expect(devTitle.bottom, lessThan(item.size.height - 50));
          final row = tester.getRect(firstDeviceRow().first);
          expect(row.top, lessThan(item.size.height - 24));
        }
        _restore();
      }

      // Normal windows keep the original inline ring and compact card height.
      final normal = await _fixture(
        tester,
        language: 'zh-Hans',
        snapshot: _snapshot(),
      );
      addTearDown(normal.dispose);
      await _pump(
        tester,
        normal,
        dark: false,
        language: 'zh-Hans',
        size: const Size(1080, 752),
      );
      expect(tester.takeException(), isNull);
      final hero = rectOf(tester, 'home-connection-card');
      final ring = rectOf(tester, 'home-connection-ribbon');
      final stop = rectOf(tester, 'dashboard-stop-button');
      expect(hero.height, inInclusiveRange(84, 92));
      expect(ring.width, closeTo(132, 2));
      expect((ring.center.dy - stop.center.dy).abs(), lessThanOrEqualTo(2));
      _restore();
    },
  );

  testWidgets(
    'detail home zero, collecting samples and stopped have no duplicate hints',
    (tester) async {
      Future<void> expectZero({
        required Size size,
        required double scale,
      }) async {
        final zero = await _fixture(
          tester,
          language: 'zh-Hans',
          snapshot: _snapshot(zero: true),
        );
        addTearDown(zero.dispose);
        await _pump(
          tester,
          zero,
          dark: false,
          language: 'zh-Hans',
          size: size,
          textScale: scale,
        );
        expect(tester.takeException(), isNull);
        expect(
          tester.widget<Text>(find.byKey(const Key('home-device-empty'))).data,
          '暂无其他设备在线',
        );
        expect(
          find.text(firstCopy(AppStrings.fromCode('zh'), 'emptyDevicesBody')),
          findsOneWidget,
        );
        expect(find.byKey(const Key('home-view-all-devices')), findsOneWidget);
        expect(
          find.byKey(const Key('home-device-summary-detail')),
          findsNothing,
        );
        expect(find.text('等待速率样本'), findsOneWidget);
        expect(find.byKey(const Key('home-activity-pending')), findsOneWidget);
        expect(find.byKey(const Key('home-activity-plot')), findsNothing);
        expect(find.textContaining('上传 0 B'), findsOneWidget);
        expect(find.textContaining('下载 0 B'), findsOneWidget);
        expect(find.text('启动主网络后查看设备'), findsNothing);
        expect(find.text('本机网络已停止'), findsNothing);
        expect(
          find.byKey(const Key('home-offline-connection-card')),
          findsNothing,
        );
        expect(
          find.byKey(const Key('home-offline-troubleshooting')),
          findsNothing,
        );
        _restore();
      }

      await expectZero(size: const Size(1080, 752), scale: 1);
      await expectZero(size: const Size(680, 500), scale: 2);

      // Connected peers with a snapshot but no rate samples: collecting, not
      // the zero-peer waiting copy and not the stopped placeholder.
      final collecting = await _fixture(
        tester,
        language: 'zh-Hans',
        snapshot: _snapshot(),
      );
      addTearDown(collecting.dispose);
      await _pump(
        tester,
        collecting,
        dark: false,
        language: 'zh-Hans',
        size: const Size(1080, 752),
      );
      expect(tester.takeException(), isNull);
      final pending = tester.widget<Text>(
        find.byKey(const Key('home-activity-pending')),
      );
      expect(pending.data, isNotNull);
      expect(pending.data, isNot('等待速率样本'));
      expect(find.text('等待速率样本'), findsNothing);
      expect(find.text('暂无其他设备在线'), findsNothing);
      expect(find.byKey(const Key('home-activity-plot')), findsNothing);
      expect(firstDeviceRow(), findsWidgets);
      _restore();

      for (final item in const [
        (size: Size(1080, 752), scale: 1.0),
        (size: Size(680, 500), scale: 2.0),
      ]) {
        final stopped = await _fixture(
          tester,
          language: 'zh-Hans',
          snapshot: null,
          reachable: false,
        );
        addTearDown(stopped.dispose);
        await _pump(
          tester,
          stopped,
          dark: false,
          language: 'zh-Hans',
          size: item.size,
          textScale: item.scale,
        );
        expect(tester.takeException(), isNull);
        expect(
          find.byKey(const Key('home-offline-connection-card')),
          findsOneWidget,
        );
        expect(find.text('本机网络已停止'), findsOneWidget);
        expect(find.text('启动主网络'), findsOneWidget);
        expect(find.text('启动主网络后查看设备'), findsOneWidget);
        expect(
          find.text(firstCopy(AppStrings.fromCode('zh'), 'stoppedDevicesBody')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('home-stopped-open-settings')),
          findsOneWidget,
        );
        expect(find.byKey(const Key('home-traffic-card')), findsNothing);
        expect(find.byKey(const Key('home-activity-pending')), findsNothing);
        expect(find.text('等待速率样本'), findsNothing);
        expect(find.text('暂无其他设备在线'), findsNothing);
        expect(
          find.byKey(const Key('home-offline-troubleshooting')),
          findsNothing,
        );
        expect(find.byKey(const Key('dashboard-stop-button')), findsNothing);
        _restore();
      }
    },
  );
}

bool _rowHasFocusBorder(WidgetTester tester, Finder row) {
  for (final element
      in find
          .descendant(of: row, matching: find.byType(AnimatedContainer))
          .evaluate()) {
    final widget = element.widget as AnimatedContainer;
    final decoration = widget.decoration;
    if (decoration is BoxDecoration && decoration.border is Border) {
      final border = decoration.border! as Border;
      if (border.top.style != BorderStyle.none &&
          border.top.width > 0 &&
          border.top.color.a > 0) {
        return true;
      }
    }
  }
  return false;
}

FocusNode _nestedFocusNode(WidgetTester tester, Finder target) {
  final nestedFocus = find
      .descendant(of: target, matching: find.byType(Focus))
      .first;
  final inner = find
      .descendant(of: nestedFocus, matching: find.byType(MouseRegion))
      .first;
  final node = Focus.of(tester.element(inner));
  expect(node.canRequestFocus, isTrue, reason: 'focusable nested target');
  return node;
}

Future<void> _focusCaptureTests(WidgetTester tester) async {
  _focusManifest.clear();
  for (final dark in [false, true]) {
    final label = dark ? 'dark' : 'light';
    final fixture = await _fixture(
      tester,
      language: 'zh-Hans',
      snapshot: _snapshot(),
    );
    addTearDown(fixture.dispose);
    await _pump(
      tester,
      fixture,
      dark: dark,
      language: 'zh-Hans',
      size: const Size(866, 575),
    );
    final rowFinder = find
        .byWidgetPredicate(
          (widget) =>
              widget.key != null &&
              widget.key.toString().contains('home-device-row-'),
        )
        .first;
    final rowInk = tester.widget<InkWell>(rowFinder);
    rowInk.focusNode!.requestFocus();
    await tester.pumpAndSettle();
    expect(rowInk.focusNode!.hasPrimaryFocus, isTrue);
    await _save(
      tester,
      'home_row_focus_866x575_$label.png',
      scene: 'Home device row primary focus (actual keyboard focus)',
      dark: dark,
      language: 'zh-Hans',
      size: const Size(866, 575),
      platform: 'macos',
      textScale: 1,
      state: 'home_row_primary_focus',
      root: _focusDir,
      manifest: _focusManifest,
    );
    _focusManifest.last['focus'] = {
      'target': 'home-device-row',
      'primary': true,
      'row_focus_border': _rowHasFocusBorder(tester, rowFinder),
    };

    final copyFinder = find.byKey(const Key('node-quick-copy-peer-macmini'));
    expect(copyFinder, findsOneWidget);
    final copyNode = _nestedFocusNode(tester, copyFinder);
    copyNode.requestFocus();
    await tester.pumpAndSettle();
    expect(copyNode.hasPrimaryFocus, isTrue);
    expect(rowInk.focusNode!.hasPrimaryFocus, isFalse);
    expect(rowInk.focusNode!.hasFocus, isTrue);
    await _save(
      tester,
      'home_row_child_focus_866x575_$label.png',
      scene: 'Home device row nested copy button primary focus',
      dark: dark,
      language: 'zh-Hans',
      size: const Size(866, 575),
      platform: 'macos',
      textScale: 1,
      state: 'home_row_child_focus',
      root: _focusDir,
      manifest: _focusManifest,
    );
    final rowBorderWithChild = _rowHasFocusBorder(tester, rowFinder);
    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pumpAndSettle();
    final rowBorderAfterBlur = _rowHasFocusBorder(tester, rowFinder);
    _focusManifest.last['focus'] = {
      'target': 'node-quick-copy-peer-macmini',
      'primary': true,
      'row_focus_border': rowBorderWithChild,
      'child_visible': copyFinder.evaluate().isNotEmpty,
      'row_focus_border_after_blur': rowBorderAfterBlur,
    };
    _restore();

    final sidebarFixture = await _fixture(
      tester,
      language: 'zh-Hans',
      snapshot: _snapshot(),
    );
    addTearDown(sidebarFixture.dispose);
    await _pump(
      tester,
      sidebarFixture,
      dark: dark,
      language: 'zh-Hans',
      size: const Size(866, 575),
    );
    final sidebarItem = find.byKey(const ValueKey('sidebar-home'));
    final sidebarInk = find
        .descendant(of: sidebarItem, matching: find.byType(InkWell))
        .first;
    final sidebarNode = tester.widget<InkWell>(sidebarInk).focusNode!;
    sidebarNode.requestFocus();
    await tester.pumpAndSettle();
    expect(sidebarNode.hasPrimaryFocus, isTrue);
    await _save(
      tester,
      'sidebar_home_focus_866x575_$label.png',
      scene: 'Selected sidebar home item primary focus',
      dark: dark,
      language: 'zh-Hans',
      size: const Size(866, 575),
      platform: 'macos',
      textScale: 1,
      state: 'sidebar_home_focus',
      root: _focusDir,
      manifest: _focusManifest,
    );
    _focusManifest.last['focus'] = {'target': 'sidebar-home', 'primary': true};
    _restore();

    final diagFixture = await _fixture(
      tester,
      language: 'zh-Hans',
      snapshot: _snapshot(),
    );
    addTearDown(diagFixture.dispose);
    await _pump(
      tester,
      diagFixture,
      dark: dark,
      language: 'zh-Hans',
      size: const Size(866, 575),
    );
    await tester.tap(find.byKey(const Key('shell-desktop-diagnostics')));
    await tester.pumpAndSettle();
    final advanced = find.byKey(const Key('diagnostics-advanced'));
    await tester.ensureVisible(advanced);
    await tester.pumpAndSettle();
    final advancedInk = find
        .descendant(of: advanced, matching: find.byType(InkWell))
        .first;
    final advancedNode = tester.widget<InkWell>(advancedInk).focusNode!;
    advancedNode.requestFocus();
    await tester.pumpAndSettle();
    expect(advancedNode.hasPrimaryFocus, isTrue);
    await _save(
      tester,
      'diagnostics_advanced_focus_866x575_$label.png',
      scene: 'Diagnostics advanced disclosure row primary focus',
      dark: dark,
      language: 'zh-Hans',
      size: const Size(866, 575),
      platform: 'macos',
      textScale: 1,
      state: 'diagnostics_advanced_focus',
      root: _focusDir,
      manifest: _focusManifest,
    );
    _focusManifest.last['focus'] = {
      'target': 'diagnostics-advanced',
      'primary': true,
    };
    _restore();
  }
  for (final dark in [false, true]) {
    final label = dark ? 'dark' : 'light';
    final fixture = await _fixture(
      tester,
      language: 'zh-Hans',
      snapshot: _snapshot(),
    );
    addTearDown(fixture.dispose);
    await _pump(
      tester,
      fixture,
      dark: dark,
      language: 'zh-Hans',
      size: const Size(680, 500),
      textScale: 2,
    );
    final rowFinder = find
        .byWidgetPredicate(
          (widget) =>
              widget.key != null &&
              widget.key.toString().contains('home-device-row-'),
        )
        .first;
    await tester.ensureVisible(rowFinder);
    await tester.pumpAndSettle();
    final rowInk = tester.widget<InkWell>(rowFinder);
    rowInk.focusNode!.requestFocus();
    await tester.pumpAndSettle();
    expect(rowInk.focusNode!.hasPrimaryFocus, isTrue);
    await _save(
      tester,
      'narrow_680x500_zh_200_row_focus_$label.png',
      scene: 'Home device row primary focus at 680x500 200 percent',
      dark: dark,
      language: 'zh-Hans',
      size: const Size(680, 500),
      platform: 'macos',
      textScale: 2,
      state: 'narrow_home_row_primary_focus',
      root: _focusDir,
      manifest: _focusManifest,
    );
    _focusManifest.last['focus'] = {
      'target': 'home-device-row',
      'primary': true,
      'row_focus_border': _rowHasFocusBorder(tester, rowFinder),
    };
    final copyFinder = find.byKey(const Key('node-quick-copy-peer-macmini'));
    expect(copyFinder, findsOneWidget);
    await tester.ensureVisible(copyFinder);
    await tester.pumpAndSettle();
    final copyNode = _nestedFocusNode(tester, copyFinder);
    copyNode.requestFocus();
    await tester.pumpAndSettle();
    expect(copyNode.hasPrimaryFocus, isTrue);
    expect(rowInk.focusNode!.hasPrimaryFocus, isFalse);
    final rowBorderWithChild = _rowHasFocusBorder(tester, rowFinder);
    await _save(
      tester,
      'narrow_680x500_zh_200_child_focus_$label.png',
      scene: 'Home device row nested copy focus at 680x500 200 percent',
      dark: dark,
      language: 'zh-Hans',
      size: const Size(680, 500),
      platform: 'macos',
      textScale: 2,
      state: 'narrow_home_row_child_focus',
      root: _focusDir,
      manifest: _focusManifest,
    );
    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pumpAndSettle();
    _focusManifest.last['focus'] = {
      'target': 'node-quick-copy-peer-macmini',
      'primary': true,
      'row_focus_border': rowBorderWithChild,
      'child_visible': true,
      'row_focus_border_after_blur': _rowHasFocusBorder(tester, rowFinder),
    };
    _restore();
  }
  await tester.runAsync(() async {
    final file = File('${_focusDir!}${Platform.pathSeparator}manifest.json');
    await file.writeAsString(
      const JsonEncoder.withIndent('  ').convert({
        'generated_for': 'P2WLAN-Focus-20261229 C evidence; synthetic fixtures only; production Flutter routes',
        'images': _focusManifest,
      }),
      flush: true,
    );
  });
}

void _focusTests() {
  Finder firstHomeRow() => find
      .byWidgetPredicate(
        (widget) =>
            widget.key != null &&
            widget.key.toString().contains('home-device-row-'),
      )
      .first;

  for (final dark in [false, true]) {
    testWidgets(
      'focus C home row Tab reverse child focus and blur clear ring dark=$dark',
      (tester) async {
        final fixture = await _fixture(
          tester,
          language: 'zh-Hans',
          snapshot: _snapshot(),
        );
        addTearDown(fixture.dispose);
        await _pump(
          tester,
          fixture,
          dark: dark,
          language: 'zh-Hans',
          size: const Size(866, 575),
        );
        final row = firstHomeRow();
        final rowFocus = tester.widget<InkWell>(row).focusNode!;
        rowFocus.requestFocus();
        await tester.pumpAndSettle();
        expect(rowFocus.hasPrimaryFocus, isTrue);
        expect(_rowHasFocusBorder(tester, row), isTrue);

        // Tab moves into the row's nested action; the parent ring clears and
        // the quick action stays mounted rather than disappearing mid-focus.
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pumpAndSettle();
        final nested = FocusManager.instance.primaryFocus;
        expect(nested, isNotNull);
        expect(identical(nested, rowFocus), isFalse);
        expect(rowFocus.hasPrimaryFocus, isFalse);
        expect(rowFocus.hasFocus, isTrue);
        expect(_rowHasFocusBorder(tester, row), isFalse);
        final copy = find.byKey(const Key('node-quick-copy-peer-macmini'));
        expect(copy, findsOneWidget);

        // Reverse Tab returns to the row with exactly one parent ring.
        await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
        await tester.pumpAndSettle();
        expect(rowFocus.hasPrimaryFocus, isTrue);
        expect(_rowHasFocusBorder(tester, row), isTrue);

        // Direct copy focus keeps the row selected/visible but owns the only
        // visible focus feedback.
        final copyNode = _nestedFocusNode(tester, copy);
        copyNode.requestFocus();
        await tester.pumpAndSettle();
        expect(copyNode.hasPrimaryFocus, isTrue);
        expect(rowFocus.hasPrimaryFocus, isFalse);
        expect(rowFocus.hasFocus, isTrue);
        expect(_rowHasFocusBorder(tester, row), isFalse);
        expect(copy, findsOneWidget);

        // Blur must not leave the parent ring behind, including after the
        // parent -> child transition.
        FocusManager.instance.primaryFocus?.unfocus();
        await tester.pumpAndSettle();
        expect(rowFocus.hasFocus, isFalse);
        expect(_rowHasFocusBorder(tester, row), isFalse);

        // Menu child focus follows the same single-ring contract.
        rowFocus.requestFocus();
        await tester.pumpAndSettle();
        final menu = find.byKey(const Key('node-actions-peer-macmini'));
        final menuNode = _nestedFocusNode(tester, menu);
        menuNode.requestFocus();
        await tester.pumpAndSettle();
        expect(menuNode.hasPrimaryFocus, isTrue);
        expect(_rowHasFocusBorder(tester, row), isFalse);
        expect(tester.takeException(), isNull);
        _restore();
      },
    );

    testWidgets(
      'focus C home row nested focus survives 680x500 200 percent dark=$dark',
      (tester) async {
        final fixture = await _fixture(
          tester,
          language: 'zh-Hans',
          snapshot: _snapshot(),
        );
        addTearDown(fixture.dispose);
        await _pump(
          tester,
          fixture,
          dark: dark,
          language: 'zh-Hans',
          size: const Size(680, 500),
          textScale: 2,
        );
        final row = firstHomeRow();
        await tester.ensureVisible(row);
        await tester.pumpAndSettle();
        final rowFocus = tester.widget<InkWell>(row).focusNode!;
        rowFocus.requestFocus();
        await tester.pumpAndSettle();
        expect(rowFocus.hasPrimaryFocus, isTrue);
        expect(_rowHasFocusBorder(tester, row), isTrue);
        final copy = find.byKey(const Key('node-quick-copy-peer-macmini'));
        expect(copy, findsOneWidget);
        await tester.ensureVisible(copy);
        await tester.pumpAndSettle();
        final copyNode = _nestedFocusNode(tester, copy);
        copyNode.requestFocus();
        await tester.pumpAndSettle();
        expect(copyNode.hasPrimaryFocus, isTrue);
        expect(rowFocus.hasPrimaryFocus, isFalse);
        expect(_rowHasFocusBorder(tester, row), isFalse);
        FocusManager.instance.primaryFocus?.unfocus();
        await tester.pumpAndSettle();
        expect(rowFocus.hasFocus, isFalse);
        expect(_rowHasFocusBorder(tester, row), isFalse);
        expect(tester.takeException(), isNull);
        _restore();
      },
    );

    testWidgets(
      'focus C home abnormal error state keeps nested focus single dark=$dark',
      (tester) async {
        final fixture = await _fixture(
          tester,
          language: 'zh-Hans',
          snapshot: _snapshot(abnormal: true),
        );
        addTearDown(fixture.dispose);
        await _pump(
          tester,
          fixture,
          dark: dark,
          language: 'zh-Hans',
          size: const Size(866, 575),
        );
        final row = firstHomeRow();
        final rowFocus = tester.widget<InkWell>(row).focusNode!;
        rowFocus.requestFocus();
        await tester.pumpAndSettle();
        expect(rowFocus.hasPrimaryFocus, isTrue);
        expect(_rowHasFocusBorder(tester, row), isTrue);
        final copy = find.byKey(const Key('node-quick-copy-peer-macmini'));
        final copyNode = _nestedFocusNode(tester, copy);
        copyNode.requestFocus();
        await tester.pumpAndSettle();
        expect(copyNode.hasPrimaryFocus, isTrue);
        expect(_rowHasFocusBorder(tester, row), isFalse);
        FocusManager.instance.primaryFocus?.unfocus();
        await tester.pumpAndSettle();
        expect(_rowHasFocusBorder(tester, row), isFalse);
        expect(tester.takeException(), isNull);
        _restore();
      },
    );
  }

  testWidgets(
    'focus C sidebar selected semantics and diagnostics row stay single-ring',
    (tester) async {
      final handle = tester.ensureSemantics();
      try {
        final fixture = await _fixture(
          tester,
          language: 'zh-Hans',
          snapshot: _snapshot(),
        );
        addTearDown(fixture.dispose);
        await _pump(
          tester,
          fixture,
          dark: false,
          language: 'zh-Hans',
          size: const Size(866, 575),
        );
        final sidebar = find.byKey(const ValueKey('sidebar-home'));
        final sidebarInk = find
            .descendant(of: sidebar, matching: find.byType(InkWell))
            .first;
        final sidebarFocus = tester.widget<InkWell>(sidebarInk).focusNode!;
        final initial = tester
            .getSemantics(find.bySemanticsLabel('首页'))
            .getSemanticsData();
        expect(initial.flagsCollection.isSelected, Tristate.isTrue);
        expect(initial.flagsCollection.isButton, isTrue);
        sidebarFocus.requestFocus();
        await tester.pumpAndSettle();
        expect(sidebarFocus.hasPrimaryFocus, isTrue);
        final sidebarContainer = find
            .descendant(of: sidebar, matching: find.byType(Container))
            .first;
        expect(
          tester.widget<Container>(sidebarContainer).foregroundDecoration,
          isNotNull,
        );
        final focused = tester
            .getSemantics(find.bySemanticsLabel('首页'))
            .getSemanticsData();
        expect(focused.flagsCollection.isSelected, Tristate.isTrue);
        sidebarFocus.unfocus();
        await tester.pumpAndSettle();
        expect(
          tester.widget<Container>(sidebarContainer).foregroundDecoration,
          isNull,
        );
        final blurred = tester
            .getSemantics(find.bySemanticsLabel('首页'))
            .getSemanticsData();
        expect(blurred.flagsCollection.isSelected, Tristate.isTrue);

        await tester.tap(find.byKey(const Key('shell-desktop-diagnostics')));
        await tester.pumpAndSettle();
        final advanced = find.byKey(const Key('diagnostics-advanced'));
        await tester.ensureVisible(advanced);
        await tester.pumpAndSettle();
        final advancedInk = find
            .descendant(of: advanced, matching: find.byType(InkWell))
            .first;
        final advancedFocus = tester.widget<InkWell>(advancedInk).focusNode!;
        final theme = Theme.of(tester.element(advanced));
        bool hasRowRing() => find
            .descendant(of: advanced, matching: find.byType(DecoratedBox))
            .evaluate()
            .any((element) {
              final decoration = (element.widget as DecoratedBox).decoration;
              if (decoration is! BoxDecoration) return false;
              final border = decoration.border;
              return border is Border &&
                  border.top.width > 0 &&
                  border.top.color == theme.colorScheme.primary;
            });
        expect(hasRowRing(), isFalse);
        advancedFocus.requestFocus();
        await tester.pumpAndSettle();
        expect(advancedFocus.hasPrimaryFocus, isTrue);
        expect(hasRowRing(), isTrue);
        advancedFocus.unfocus();
        await tester.pumpAndSettle();
        expect(hasRowRing(), isFalse);
        expect(tester.takeException(), isNull);
        _restore();
      } finally {
        handle.dispose();
      }
    },
  );
}

void main() {
  setUpAll(_loadFonts);
  _firstDesignTests();
  _polishInteractionTests();
  _detailHomeTests();
  _focusTests();
  if (_focusDir != null && _focusDir!.isNotEmpty) {
    testWidgets('capture focus-c actual-focused home/sidebar/diagnostics', (
      tester,
    ) async {
      await _focusCaptureTests(tester);
    });
  }
  if (_detailDir != null && _detailDir!.isNotEmpty) {
    testWidgets('capture detail-c home before/after matrix', (tester) async {
      await _detailCaptureTests(tester);
    });
  }
  if (_polishDir != null && _polishDir!.isNotEmpty) {
    testWidgets('capture polish-c aligned and hover screenshots', (
      tester,
    ) async {
      await _polishCaptureTests(tester);
    });
  }
  if (_dir == null || _dir!.isEmpty) {
    test(
      'first C visual capture is opt-in',
      () {},
      skip: 'set P2WLAN_FIRST_C_DIR',
    );
    return;
  }
  testWidgets('capture first C shell screenshots', (tester) async {
    _manifest.clear();
    Future<void> capture({
      required String name,
      required String kind,
      required bool dark,
      required String language,
      required Size size,
      String platform = 'macos',
      double textScale = 1,
      bool longNames = false,
      bool longIp = false,
      bool reducedMotion = false,
      String? seedTraffic,
    }) async {
      final snapshot = switch (kind) {
        'home-zero' => _snapshot(zero: true, longNames: longNames),
        'diag-bad' => _snapshot(abnormal: true),
        'subnet' => _snapshot(subnet: true),
        'stale' => _snapshot(),
        _ => _snapshot(
          longNames: longNames,
          virtualIp: longIp
              ? 'fd00:1234:5678:9abc:def0:1234:5678:9abc'
              : '10.20.0.1',
        ),
      };
      final fixture = await _fixture(
        tester,
        language: language,
        snapshot: kind == 'home-off' ? null : snapshot,
        reachable: kind != 'home-off',
        longDeviceName: longNames,
      );
      addTearDown(fixture.dispose);
      if (kind == 'stale') fixture.status.staleValue = true;
      await _pump(
        tester,
        fixture,
        dark: dark,
        language: language,
        size: size,
        platform: platform,
        textScale: textScale,
        disableAnimations: reducedMotion,
      );
      if (seedTraffic == 'home' ||
          kind == 'home' ||
          kind == 'home-mobile' ||
          kind == 'home-long') {
        await _seedTraffic(tester, fixture.status);
      }
      if (kind == 'traffic') {
        await _openTraffic(tester);
        if (seedTraffic == 'details') {
          await _seedTraffic(tester, fixture.status);
        }
      }
      if (kind == 'traffic-pending') {
        await _openTraffic(tester);
      }
      if (kind == 'diag' || kind == 'diag-bad') await _openDiagnostics(tester);
      if (kind == 'subnet') {
        await _openDiagnostics(tester);
        await _openSubnet(tester);
      }
      expect(tester.takeException(), isNull, reason: name);
      await _save(
        tester,
        name,
        scene: switch (kind) {
          'home' ||
          'home-mobile' ||
          'home-long' => '01 home connected with three synthetic peers',
          'home-zero' =>
            '24 home connected with zero peers and no traffic samples',
          'home-off' => '29 home stopped state',
          'traffic' => '13 traffic details with current + history + 60s chart',
          'traffic-pending' => '13 traffic details awaiting samples',
          'diag' => '14 troubleshooting healthy',
          'diag-bad' => '15 troubleshooting control-server abnormal',
          'subnet' => '33 subnet access page active',
          'stale' => '01 home stale snapshot',
          _ => kind,
        },
        dark: dark,
        language: language,
        size: size,
        platform: platform,
        textScale: textScale,
        state: kind,
        reducedMotion: reducedMotion,
      );
      _restore();
    }

    // Core light/dark review key views: 1080x752 logical, 2x output, zh-Hans.
    for (final dark in [false, true]) {
      final theme = dark ? 'dark' : 'light';
      await capture(
        name: '$theme/01',
        kind: 'home',
        dark: dark,
        language: 'zh-Hans',
        size: const Size(1080, 752),
      );
      await capture(
        name: '$theme/13',
        kind: 'traffic',
        dark: dark,
        language: 'zh-Hans',
        size: const Size(1080, 752),
        seedTraffic: 'details',
      );
      await capture(
        name: '$theme/14',
        kind: 'diag',
        dark: dark,
        language: 'zh-Hans',
        size: const Size(1080, 752),
      );
      await capture(
        name: '$theme/15',
        kind: 'diag-bad',
        dark: dark,
        language: 'zh-Hans',
        size: const Size(1080, 752),
      );
      await capture(
        name: '$theme/24',
        kind: 'home-zero',
        dark: dark,
        language: 'zh-Hans',
        size: const Size(1080, 752),
      );
      await capture(
        name: '$theme/29',
        kind: 'home-off',
        dark: dark,
        language: 'zh-Hans',
        size: const Size(1080, 752),
      );
      await capture(
        name: '$theme/33',
        kind: 'subnet',
        dark: dark,
        language: 'zh-Hans',
        size: const Size(1080, 752),
      );
    }
    // Narrow, long names/IP, 200% text, five languages, states, reduced motion.
    await capture(
      name: 'extra/01-narrow-680x500-zh-light',
      kind: 'home',
      dark: false,
      language: 'zh-Hans',
      size: const Size(680, 500),
    );
    await capture(
      name: 'extra/01-narrow-680x500-en-dark',
      kind: 'home',
      dark: true,
      language: 'en',
      size: const Size(680, 500),
    );
    await capture(
      name: 'extra/01-long-names-1080x752-zh-light',
      kind: 'home',
      dark: false,
      language: 'zh-Hans',
      size: const Size(1080, 752),
      longNames: true,
      longIp: true,
    );
    await capture(
      name: 'extra/01-200pct-1080x752-zh-light',
      kind: 'home',
      dark: false,
      language: 'zh-Hans',
      size: const Size(1080, 752),
      textScale: 2,
      longNames: true,
    );
    for (final language in const ['en', 'zh-Hant', 'ja', 'ko']) {
      await capture(
        name: 'extra/01-${language.toLowerCase()}-1080x752-light',
        kind: 'home',
        dark: false,
        language: language,
        size: const Size(1080, 752),
      );
    }
    await capture(
      name: 'extra/01-mobile-390x844-zh-light',
      kind: 'home-mobile',
      dark: false,
      language: 'zh-Hans',
      size: const Size(390, 844),
      platform: 'android',
    );
    await capture(
      name: 'extra/01-mobile-390x844-en-dark',
      kind: 'home-mobile',
      dark: true,
      language: 'en',
      size: const Size(390, 844),
      platform: 'android',
    );
    await capture(
      name: 'extra/01-reduced-motion-1080x752-zh-dark',
      kind: 'home',
      dark: true,
      language: 'zh-Hans',
      size: const Size(1080, 752),
      reducedMotion: true,
    );
    await capture(
      name: 'extra/01-stale-1080x752-zh-light',
      kind: 'stale',
      dark: false,
      language: 'zh-Hans',
      size: const Size(1080, 752),
    );
    await capture(
      name: 'extra/13-pending-1080x752-zh-light',
      kind: 'traffic-pending',
      dark: false,
      language: 'zh-Hans',
      size: const Size(1080, 752),
    );
    await capture(
      name: 'extra/14-en-1080x752-light',
      kind: 'diag',
      dark: false,
      language: 'en',
      size: const Size(1080, 752),
    );
    await capture(
      name: 'extra/14-ja-1080x752-dark',
      kind: 'diag',
      dark: true,
      language: 'ja',
      size: const Size(1080, 752),
    );
    await capture(
      name: 'extra/15-en-1080x752-light',
      kind: 'diag-bad',
      dark: false,
      language: 'en',
      size: const Size(1080, 752),
    );
    await capture(
      name: 'extra/14-200pct-1080x752-zh-light',
      kind: 'diag',
      dark: false,
      language: 'zh-Hans',
      size: const Size(1080, 752),
      textScale: 2,
    );
    await capture(
      name: 'extra/13-200pct-1080x752-zh-light',
      kind: 'traffic',
      dark: false,
      language: 'zh-Hans',
      size: const Size(1080, 752),
      textScale: 2,
      seedTraffic: 'details',
    );
    await capture(
      name: 'extra/33-200pct-1080x752-zh-light',
      kind: 'subnet',
      dark: false,
      language: 'zh-Hans',
      size: const Size(1080, 752),
      textScale: 2,
    );
    await tester.runAsync(() async {
      final file = File('${_dir!}${Platform.pathSeparator}manifest.json');
      await file.writeAsString(
        const JsonEncoder.withIndent('  ').convert({
          'generated_for': 'P2WLAN-First-20261228 C production-route visual evidence; synthetic fixtures only; no reference images copied',
          'images': _manifest,
        }),
        flush: true,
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
