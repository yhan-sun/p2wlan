import 'dart:convert';
import 'dart:io';

import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:p2wlan_flutter_client/app/app_strings.dart';
import 'package:p2wlan_flutter_client/app/app_theme.dart';
import 'package:p2wlan_flutter_client/app/p2wlan_colors.dart';
import 'package:p2wlan_flutter_client/core/api/diagnostics_api.dart';
import 'package:p2wlan_flutter_client/core/api/wake_api.dart';
import 'package:p2wlan_flutter_client/core/capabilities/platform_capabilities.dart';
import 'package:p2wlan_flutter_client/core/models/diagnostics_models.dart';
import 'package:p2wlan_flutter_client/core/security/secure_token_repository.dart';
import 'package:p2wlan_flutter_client/core/state/settings_store.dart';
import 'package:p2wlan_flutter_client/core/state/status_store.dart';
import 'package:p2wlan_flutter_client/features/nodes/nodes/dual_ring_art.dart';
import 'package:p2wlan_flutter_client/features/nodes/nodes_page.dart';
import 'package:p2wlan_flutter_client/features/wake/wake_dialog.dart';
import 'package:p2wlan_flutter_client/features/wake/wake_strings.dart';
import 'package:p2wlan_flutter_client/shared/widgets/desktop_device_row.dart';
import 'package:p2wlan_flutter_client/shared/widgets/desktop_icon.dart';

class _FirstAStatus extends StatusStore {
  _FirstAStatus(SettingsStore settings, this.value)
    : super(
        settingsStore: settings,
        diagnosticsApi: DiagnosticsApi(),
        enableEventPolling: false,
        enableFreshnessTimer: false,
      );

  final DiagnosticsSnapshot value;
  SpeedTestResult? result;
  bool running = false;
  int runId = 0;
  int cancelCalls = 0;

  @override
  DiagnosticsSnapshot? get snapshot => value;
  @override
  bool get speedTestRunning => running;
  @override
  int get speedTestRunId => runId;
  @override
  Duration get speedTestElapsed => Duration.zero;
  @override
  bool speedTestMatches(PeerSnapshot peer) =>
      running && peer.nodeId == 'peer-mac-mini';
  @override
  Future<void> runSpeedTest(PeerSnapshot peer) async {
    runId += 1;
    running = true;
    notifyListeners();
  }

  @override
  void cancelSpeedTest() {
    cancelCalls += 1;
    running = false;
    runId += 1;
    notifyListeners();
  }

  @override
  bool get healthReachable => true;
  @override
  bool get daemonReachable => true;
  @override
  bool get statusReachable => true;
  @override
  int get sessionRevision => 0;
  @override
  DateTime? get lastSuccessfulStatusAt => DateTime.utc(2026, 12, 28, 12);
  @override
  bool get snapshotStale => false;
  @override
  Future<void> refresh({bool silent = false}) async {}
  @override
  SpeedTestResult? speedTestResultFor(PeerSnapshot peer) =>
      running ? null : result;
  @override
  String? speedTestErrorFor(PeerSnapshot peer) => null;
}

Map<String, dynamic> _base() =>
    jsonDecode(File('test/fixtures/status_connected.json').readAsStringSync())
        as Map<String, dynamic>;

DiagnosticsSnapshot _fiveSnapshot() {
  final map = _base();
  map['virtual_ip'] = '10.20.0.1';
  final peers = (map['peers'] as List).cast<Map<String, dynamic>>();
  final direct = jsonDecode(jsonEncode(peers[0])) as Map<String, dynamic>;
  Map<String, dynamic> online(
    String id,
    String name,
    String ip,
    String platform,
    int latency,
  ) {
    final p = jsonDecode(jsonEncode(direct)) as Map<String, dynamic>;
    p['node_id'] = id;
    p['device_name'] = name;
    p['virtual_ip'] = ip;
    p['platform'] = platform;
    p['online'] = true;
    p['state'] = 'direct';
    p['active_path'] = 'direct';
    p['direct'] = {
      ...(p['direct'] as Map<String, dynamic>),
      'latency_ms': latency,
      'rtt_ewma_ms': latency,
      'last_success_age_ms': 1000,
    };
    return p;
  }

  Map<String, dynamic> offline(String id, String name, String ip) {
    final p = jsonDecode(jsonEncode(direct)) as Map<String, dynamic>;
    p['node_id'] = id;
    p['device_name'] = name;
    p['virtual_ip'] = ip;
    p['online'] = false;
    p['state'] = 'closed';
    p['active_path'] = null;
    p['is_relay'] = false;
    p['last_seen'] = DateTime.now()
        .subtract(const Duration(hours: 3))
        .millisecondsSinceEpoch;
    return p;
  }

  map['peers'] = [
    online('peer-mac-mini', 'Mac mini', '10.20.0.2', 'macOS', 12),
    online('peer-studio-pc', 'Studio PC', '10.20.0.4', 'Windows', 24),
    online('peer-pixel-9', 'Pixel 9', '10.20.0.7', 'Android', 48),
    offline('peer-thinkpad-x1', 'ThinkPad X1', '10.20.0.8'),
    offline('peer-home-nas', '家庭 NAS', '10.20.0.9'),
  ];
  map['stats'] = {
    'total_peers': 5,
    'direct_connections': 2,
    'relay_connections': 1,
    'total_bytes_sent': 1000,
    'total_bytes_received': 2000,
  };
  return DiagnosticsSnapshot.fromJson(map);
}

DiagnosticsSnapshot _zeroSnapshot() {
  final map = _base();
  map['virtual_ip'] = '10.20.0.1';
  map['peers'] = <Object?>[];
  map['stats'] = {
    'total_peers': 0,
    'direct_connections': 0,
    'relay_connections': 0,
    'total_bytes_sent': 0,
    'total_bytes_received': 0,
  };
  return DiagnosticsSnapshot.fromJson(map);
}

class _FirstAFixture {
  _FirstAFixture(this.dir, this.settings, this.status);
  final Directory dir;
  final SettingsStore settings;
  final _FirstAStatus status;
  void dispose() {
    status.dispose();
    settings.dispose();
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  }
}

Future<_FirstAFixture> _fixture(
  WidgetTester tester, {
  required bool zero,
  SpeedTestResult? result,
}) async {
  final value = await tester.runAsync(() async {
    final dir = Directory.systemTemp.createTempSync('p2wlan_first_a_test_');
    final settings = SettingsStore(
      settingsFile: File('${dir.path}/settings.json'),
      tokenRepository: InMemorySecureTokenRepository(),
      resolveSystemLanguageCode: () => 'zh-Hans',
    );
    await settings.load();
    await settings.updateSettings(
      settings.settings.copyWith(
        controlServer: 'https://control.example.com',
        languageCode: 'zh-Hans',
        authToken: 'fixture-token',
        accountEmail: 'demo@example.test',
        deviceName: 'MacBook Air',
        virtualIp: '10.20.0.1',
        onboardingCompleted: true,
      ),
    );
    final status = _FirstAStatus(
      settings,
      zero ? _zeroSnapshot() : _fiveSnapshot(),
    );
    status.result = result;
    return _FirstAFixture(dir, settings, status);
  });
  return value!;
}

Widget _host(
  _FirstAFixture fixture, {
  bool disableAnimations = false,
  Size size = const Size(1280, 900),
  double textScale = 1,
  String platform = 'macos',
}) => MaterialApp(
  theme: AppTheme.lightThemeFor(
    'zh-Hans',
    operatingSystem: platform == 'android' ? 'android' : 'macos',
  ),
  home: Builder(
    builder: (context) => MediaQuery(
      data: MediaQuery.of(context).copyWith(
        size: size,
        textScaler: TextScaler.linear(textScale),
        disableAnimations: disableAnimations,
      ),
      child: AppStringsScope(
        strings: AppStrings.fromCode('zh-Hans'),
        child: Scaffold(
          body: NodesPage(
            settingsStore: fixture.settings,
            statusStore: fixture.status,
            capabilities: PlatformCapabilities.fromPlatform(platform),
          ),
        ),
      ),
    ),
  ),
);

Future<void> _pump(
  WidgetTester tester,
  _FirstAFixture fixture, {
  Size size = const Size(1280, 900),
  bool disableAnimations = false,
  double textScale = 1,
  String platform = 'macos',
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(
    _host(
      fixture,
      disableAnimations: disableAnimations,
      size: size,
      textScale: textScale,
      platform: platform,
    ),
  );
  await tester.pumpAndSettle();
}

bool _focusWithin(WidgetTester tester, Finder ancestor) {
  final focused = FocusManager.instance.primaryFocus;
  if (focused == null) return false;
  final context = focused.context;
  if (context == null) return false;
  return find
      .descendant(
        of: ancestor,
        matching: find.byElementPredicate((e) => e == context),
      )
      .evaluate()
      .isNotEmpty;
}

Color? _animatedBorderColor(WidgetTester tester, Finder row) {
  for (final box in tester.widgetList<AnimatedContainer>(
    find.ancestor(of: row, matching: find.byType(AnimatedContainer)),
  )) {
    final decoration = box.decoration;
    if (decoration is BoxDecoration &&
        decoration.borderRadius == BorderRadius.circular(8)) {
      final border = decoration.border;
      if (border is Border) return border.top.color;
    }
  }
  return null;
}

Finder _searchFocusBorder(WidgetTester tester, Finder search) {
  final colors = P2WlanColors.of(tester.element(search));
  final stack = find.ancestor(of: search, matching: find.byType(Stack)).first;
  return find.descendant(
    of: stack,
    matching: find.byWidgetPredicate(
      (widget) =>
          widget is DecoratedBox &&
          widget.decoration is BoxDecoration &&
          (widget.decoration as BoxDecoration).border is Border &&
          ((widget.decoration as BoxDecoration).border! as Border).top.color ==
              colors.focus &&
          (widget.decoration as BoxDecoration).borderRadius ==
              BorderRadius.circular(9),
    ),
  );
}

class _FirstAWakeApi implements WakeApi {
  _FirstAWakeApi(this.value);
  final WakeStatus value;

  @override
  Future<WakeStatus> status(WakeTarget target) async => value;
  @override
  Future<WakeJob> trigger(WakeTarget target, {String? agentId}) async =>
      WakeJob('job', WakeJobState.sent, '', agentId: agentId);
  @override
  Future<WakeJob> job(String id) async =>
      const WakeJob('job', WakeJobState.sent, '');
  @override
  void close() {}
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Color? _rowDecorationColor(WidgetTester tester, Key rowKey) {
  final row = find.byKey(rowKey);
  for (final box in tester.widgetList<DecoratedBox>(
    find.descendant(of: row, matching: find.byType(DecoratedBox)),
  )) {
    final decoration = box.decoration;
    if (decoration is BoxDecoration &&
        decoration.borderRadius == BorderRadius.circular(8) &&
        decoration.color != null) {
      return decoration.color;
    }
  }
  return null;
}

void main() {
  testWidgets('first A devices use the dense unframed directory geometry', (
    tester,
  ) async {
    final fixture = await _fixture(tester, zero: false);
    addTearDown(fixture.dispose);
    await _pump(tester, fixture);

    expect(tester.getSize(find.byKey(const Key('nodes-local-row'))).height, 66);
    final header = find.byType(DesktopDeviceListHeader);
    expect(header, findsOneWidget);
    expect(tester.getSize(header).height, 35);
    final row = find.byKey(const Key('node-row-peer-mac-mini'));
    expect(row, findsOneWidget);
    expect(tester.getSize(row).height, 63);
    expect(find.text('RTT'), findsOneWidget);
    expect(find.text('最后在线'), findsOneWidget);
    expect(find.byType(DualRingRibbon), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'first A real empty removes toolbar while filtered empty keeps counts',
    (tester) async {
      final empty = await _fixture(tester, zero: true);
      addTearDown(empty.dispose);
      await _pump(tester, empty);
      expect(find.byKey(const Key('nodes-local-row')), findsOneWidget);
      expect(find.byKey(const Key('nodes-search-field')), findsNothing);
      expect(find.byKey(const Key('nodes-filter-all')), findsNothing);
      expect(find.text('其他设备'), findsOneWidget);
      expect(find.byKey(const Key('nodes-summary')), findsNothing);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());

      final five = await _fixture(tester, zero: false);
      addTearDown(five.dispose);
      await _pump(tester, five);
      await tester.enterText(
        find.byKey(const Key('nodes-search-field')),
        'zz-no-match',
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('nodes-search-field')), findsOneWidget);
      expect(find.byKey(const Key('nodes-filter-all')), findsOneWidget);
      final summary = tester.widget<Text>(
        find.byKey(const Key('nodes-summary')),
      );
      expect(summary.data, contains('3'));
      expect(summary.data, contains('2'));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'first A offline filter keeps total counts and hides online rows',
    (tester) async {
      final fixture = await _fixture(tester, zero: false);
      addTearDown(fixture.dispose);
      await _pump(tester, fixture);
      await tester.tap(find.byKey(const Key('nodes-filter-offline')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('node-row-peer-mac-mini')), findsNothing);
      expect(
        find.byKey(const Key('node-row-peer-thinkpad-x1')),
        findsOneWidget,
      );
      expect(find.byKey(const Key('node-row-peer-home-nas')), findsOneWidget);
      expect(find.byKey(const Key('nodes-local-row')), findsOneWidget);
      final summary = tester.widget<Text>(
        find.byKey(const Key('nodes-summary')),
      );
      expect(summary.data, contains('3'));
      expect(summary.data, contains('2'));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('first A speed test uses soft frame without a dual ring', (
    tester,
  ) async {
    final fixture = await _fixture(
      tester,
      zero: false,
      result: SpeedTestResult(
        peerVirtualIp: '10.20.0.2',
        durationMs: 10000,
        downloadMbps: 93.7,
        uploadMbps: 82.3,
        downloadBytes: 117125000,
        uploadBytes: 102875000,
      ),
    );
    addTearDown(fixture.dispose);
    await _pump(tester, fixture);
    await tester.tap(find.byKey(const Key('node-row-peer-mac-mini')));
    await tester.pumpAndSettle();
    final action = find.byKey(const Key('node-detail-speedtest-peer-mac-mini'));
    await tester.ensureVisible(action);
    await tester.pumpAndSettle();
    await tester.tap(action);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('node-speedtest-dialog')), findsOneWidget);
    expect(find.byKey(const Key('node-speedtest-close')), findsOneWidget);
    expect(find.byKey(const Key('node-speedtest-cancel')), findsNothing);
    expect(find.byKey(const Key('node-speedtest-start')), findsOneWidget);
    expect(find.byType(DualRingRibbon), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('first A wake modal shows target proxy and online state', (
    tester,
  ) async {
    final fixture = await _fixture(tester, zero: false);
    addTearDown(fixture.dispose);
    final strings = WakeStrings(true);
    await tester.pumpWidget(
      MaterialApp(
        home: WakeDialog(
          settingsStore: fixture.settings,
          strings: strings,
          target: const WakeTarget.device('peer-thinkpad-x1', 'ThinkPad X1'),
          api: _FirstAWakeApi(
            const WakeStatus(
              online: false,
              hasMac: true,
              agents: [WakeAgent('mac-mini-agent', 'Mac mini')],
              preferredAgentId: 'mac-mini-agent',
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('ThinkPad X1'), findsWidgets);
    expect(find.text('Mac mini'), findsWidgets);
    expect(find.text(strings.description), findsOneWidget);
    expect(find.text(strings.targetDevice), findsOneWidget);
    expect(find.text(strings.wakeAgentLabel), findsOneWidget);
    expect(find.text(strings.note), findsOneWidget);
    expect(find.text(strings.agentOnline), findsOneWidget);
    expect(find.widgetWithText(FilledButton, strings.confirm), findsOneWidget);
    expect(find.byType(DualRingRibbon), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'first A polish: device rows fade 130ms reversibly without jump',
    (tester) async {
      final fixture = await _fixture(tester, zero: false);
      addTearDown(fixture.dispose);
      await _pump(tester, fixture);
      const rowKey = Key('node-row-peer-mac-mini');
      final row = find.byKey(rowKey);
      final initialRect = tester.getRect(row);
      final ink = tester.widget<InkWell>(row);
      expect(ink.borderRadius, BorderRadius.circular(8));
      expect(ink.splashFactory, NoSplash.splashFactory);
      final animations = tester.widgetList<AnimatedContainer>(
        find.descendant(of: row, matching: find.byType(AnimatedContainer)),
      );
      expect(
        animations.any(
          (widget) =>
              widget.duration == const Duration(milliseconds: 130) &&
              widget.curve == Curves.easeOutCubic,
        ),
        isTrue,
      );
      final rest = _rowDecorationColor(tester, rowKey);
      expect(rest, isNotNull);
      expect(rest!.a, 0);

      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      addTearDown(mouse.removePointer);
      await mouse.addPointer(location: const Offset(2, 2));
      await mouse.moveTo(initialRect.center);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 65));
      final mid = _rowDecorationColor(tester, rowKey)!;
      expect(mid.a, greaterThan(rest.a));
      await tester.pump(const Duration(milliseconds: 70));
      final settled = _rowDecorationColor(tester, rowKey)!;
      expect(settled.a, greaterThanOrEqualTo(mid.a));
      expect(tester.getRect(row), initialRect);
      expect(
        find.descendant(
          of: row,
          matching: find.byKey(const Key('node-quick-copy-peer-mac-mini')),
        ),
        findsOneWidget,
      );

      // Rapid cross-row movement reverses in place without changing geometry.
      await mouse.moveTo(tester.getCenter(row));
      await tester.pump(const Duration(milliseconds: 20));
      await tester.pump(const Duration(milliseconds: 20));
      expect(tester.getRect(row), initialRect);
      await mouse.moveTo(const Offset(2, 2));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 65));
      final leaving = _rowDecorationColor(tester, rowKey)!;
      expect(leaving.a, greaterThan(0));
      await tester.pump(const Duration(milliseconds: 70));
      expect(_rowDecorationColor(tester, rowKey)!.a, 0);
      expect(tester.getRect(row), initialRect);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();

      // Reduced motion settles immediately with no timed tween.
      final motion = await _fixture(tester, zero: false);
      addTearDown(motion.dispose);
      await _pump(tester, motion, disableAnimations: true);
      final motionRow = find.byKey(rowKey);
      final motionAnimations = tester.widgetList<AnimatedContainer>(
        find.descendant(
          of: motionRow,
          matching: find.byType(AnimatedContainer),
        ),
      );
      expect(
        motionAnimations.every((widget) => widget.duration == Duration.zero),
        isTrue,
      );
    },
  );

  testWidgets('first A polish: 05 compact card and split rows fit first view', (
    tester,
  ) async {
    final fixture = await _fixture(tester, zero: false);
    addTearDown(fixture.dispose);
    await _pump(tester, fixture, size: const Size(1080, 752));
    final row = find.byKey(const Key('node-row-peer-mac-mini'));
    await tester.tap(row);
    await tester.pumpAndSettle();
    final pane = find.byKey(const Key('nodes-detail-pane'));
    expect(pane, findsOneWidget);
    expect(tester.getSize(pane).height, lessThanOrEqualTo(367));
    expect(tester.getSize(row).height, 64);
    final speed = find.byKey(const Key('node-detail-speedtest-peer-mac-mini'));
    expect(speed.hitTestable(), findsOneWidget);
    expect(
      tester.getRect(speed).bottom,
      lessThanOrEqualTo(tester.getRect(pane).bottom - 4),
    );
    expect(find.byKey(const Key('peer-detail-network-card')), findsOneWidget);
    expect(find.text('抖动'), findsWidgets);
    expect(find.text('丢包'), findsOneWidget);
    final endpoint = find.byKey(
      const Key('node-detail-copy-endpoint-peer-mac-mini'),
    );
    expect(endpoint, findsOneWidget);
    await tester.ensureVisible(endpoint);
    await tester.pumpAndSettle();
    expect(endpoint.hitTestable(), findsOneWidget);
    expect(find.byKey(const Key('nodes-advanced-toggle')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'detail A: completed speed summary groups TCP pair and explicit transfer directions',
    (tester) async {
      final fixture = await _fixture(
        tester,
        zero: false,
        result: SpeedTestResult.fromJson({
          'peer_virtual_ip': '10.20.0.2',
          'duration_ms': 10000,
          'download_mbps': 93.7,
          'upload_mbps': 82.3,
          'download_bytes': 117125000,
          'upload_bytes': 102875000,
          'download_connect_ms': 13,
          'upload_connect_ms': 19,
          'wall_elapsed_ms': 10321,
          'receive_loss': {'expected_packets': 400, 'missing_packets': 1},
        }),
      );
      addTearDown(fixture.dispose);
      await _pump(tester, fixture, size: const Size(1080, 752));
      await tester.tap(find.byKey(const Key('node-row-peer-mac-mini')));
      await tester.pumpAndSettle();
      final speed = find.byKey(
        const Key('node-detail-speedtest-peer-mac-mini'),
      );
      await tester.ensureVisible(speed);
      await tester.pumpAndSettle();
      await tester.tap(speed);
      await tester.pumpAndSettle();

      expect(
        find.byKey(const Key('node-speedtest-group-connection')),
        findsOneWidget,
      );
      expect(
        find.byKey(const Key('node-speedtest-group-transfer')),
        findsOneWidget,
      );
      final tcpDownload = find.byKey(
        const Key('node-speedtest-metric-tcp-download'),
      );
      final tcpUpload = find.byKey(
        const Key('node-speedtest-metric-tcp-upload'),
      );
      expect(tcpDownload, findsOneWidget);
      expect(tcpUpload, findsOneWidget);
      expect(
        tester.getRect(tcpDownload).center.dy,
        closeTo(tester.getRect(tcpUpload).center.dy, 1),
      );
      expect(
        tester.getRect(tcpDownload).left,
        lessThan(tester.getRect(tcpUpload).left),
      );
      final uploadBytes = find.byKey(
        const Key('node-speedtest-metric-upload-bytes'),
      );
      final downloadBytes = find.byKey(
        const Key('node-speedtest-metric-download-bytes'),
      );
      expect(uploadBytes, findsOneWidget);
      expect(downloadBytes, findsOneWidget);
      expect(
        tester.getRect(uploadBytes).center.dy,
        closeTo(tester.getRect(downloadBytes).center.dy, 1),
      );
      expect(
        tester.getRect(uploadBytes).left,
        lessThan(tester.getRect(downloadBytes).left),
      );
      expect(find.text('传输数据'), findsOneWidget);
      expect(find.text('上行'), findsOneWidget);
      expect(find.text('下行'), findsOneWidget);
      expect(find.text('98.1 MB'), findsOneWidget);
      expect(find.text('111.7 MB'), findsOneWidget);
      expect(find.textContaining('111.7 MB / 98.1 MB'), findsNothing);
      expect(find.text('本次测速已完成；实时采样曲线未在此处保留，上方显示最终均速。'), findsOneWidget);
      expect(find.textContaining('没有采到实时数据'), findsNothing);
      expect(find.byKey(const Key('node-speedtest-close')), findsOneWidget);
      expect(find.byKey(const Key('node-speedtest-cancel')), findsNothing);
      expect(find.widgetWithText(TextButton, '关闭'), findsOneWidget);
      expect(fixture.status.cancelCalls, 0);
      expect(tester.takeException(), isNull);

      await tester.tap(find.byKey(const Key('node-speedtest-close')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('node-speedtest-dialog')), findsNothing);
      expect(fixture.status.cancelCalls, 0);
    },
  );

  testWidgets(
    'detail A: running speed test shows Cancel and aborts before closing',
    (tester) async {
      final fixture = await _fixture(tester, zero: false);
      addTearDown(fixture.dispose);
      await _pump(tester, fixture, size: const Size(1080, 752));
      await tester.tap(find.byKey(const Key('node-row-peer-mac-mini')));
      await tester.pumpAndSettle();
      final speed = find.byKey(
        const Key('node-detail-speedtest-peer-mac-mini'),
      );
      await tester.ensureVisible(speed);
      await tester.pumpAndSettle();
      await tester.tap(speed);
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('node-speedtest-start')), findsOneWidget);
      await tester.tap(find.byKey(const Key('node-speedtest-start')));
      await tester.pump();
      await tester.pump();
      expect(fixture.status.running, isTrue);
      expect(find.byKey(const Key('node-speedtest-cancel')), findsOneWidget);
      expect(find.byKey(const Key('node-speedtest-close')), findsNothing);
      expect(find.widgetWithText(TextButton, '取消'), findsOneWidget);
      await tester.tap(find.byKey(const Key('node-speedtest-cancel')));
      await tester.pumpAndSettle();
      expect(fixture.status.cancelCalls, 1);
      expect(fixture.status.running, isFalse);
      expect(find.byKey(const Key('node-speedtest-dialog')), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'focus A: toolbar keeps one focus paint, stable text start, Tab and reverse',
    (tester) async {
      final fixture = await _fixture(tester, zero: false);
      addTearDown(fixture.dispose);
      await _pump(tester, fixture, size: const Size(866, 575));
      final colors = P2WlanColors.of(tester.element(find.byType(NodesPage)));
      final search = find.byKey(const Key('nodes-search-field'));
      final searchField = tester.widget<TextField>(search);
      final searchEditable = find
          .descendant(of: search, matching: find.byType(EditableText))
          .first;
      final startBeforeFocus = tester.getRect(searchEditable);
      searchField.focusNode!.requestFocus();
      await tester.pumpAndSettle();
      expect(searchField.focusNode!.hasFocus, isTrue);
      expect(tester.getRect(searchEditable), startBeforeFocus);
      expect(_searchFocusBorder(tester, search), findsOneWidget);

      // Typing keeps the text start fixed; the clear child owns focus alone
      // and the parent field ring disappears instead of stacking with it.
      await tester.enterText(search, 'mac');
      await tester.pump();
      await tester.pumpAndSettle();
      expect(tester.getRect(searchEditable).left, startBeforeFocus.left);
      final clear = find.byKey(const Key('nodes-search-clear'));
      Focus.of(
        tester.element(find.descendant(of: clear, matching: find.byType(Icon))),
      ).requestFocus();
      await tester.pumpAndSettle();
      expect(searchField.focusNode!.hasFocus, isFalse);
      expect(_focusWithin(tester, clear), isTrue);
      expect(_searchFocusBorder(tester, search), findsNothing);
      await tester.tap(clear);
      await tester.pumpAndSettle();
      expect(tester.widget<TextField>(search).controller!.text, isEmpty);

      // Filter button keeps its text start and uses the theme's single 2px
      // focus side instead of an extra wrapper border.
      final filter = find.byKey(const Key('nodes-filter-online'));
      final filterText = find.descendant(
        of: filter,
        matching: find.byType(Text),
      );
      final filterStart = tester.getRect(filterText);
      Focus.of(tester.element(filterText)).requestFocus();
      await tester.pumpAndSettle();
      expect(_focusWithin(tester, filter), isTrue);
      expect(tester.getRect(filterText), filterStart);
      final filterButton = tester.widget<TextButton>(filter);
      final filterTheme = Theme.of(tester.element(filter));
      final focusedStates = {WidgetState.focused};
      final filterSide =
          filterButton.style?.side?.resolve(focusedStates) ??
          filterTheme.textButtonTheme.style?.side?.resolve(focusedStates);
      expect(filterSide?.width, 2);
      expect(filterSide?.color, colors.focus);

      // Sort trigger paints exactly one focus pill, suppresses the duplicate
      // InkWell overlay, and never moves its label start.
      final sort = find.byKey(const Key('nodes-sort-button'));
      final sortLabel = find.descendant(of: sort, matching: find.byType(Text));
      final sortStart = tester.getRect(sortLabel);
      Focus.of(tester.element(sortLabel)).requestFocus();
      await tester.pumpAndSettle();
      expect(_focusWithin(tester, sort), isTrue);
      expect(tester.getRect(sortLabel), sortStart);
      expect(Theme.of(tester.element(sort)).focusColor, Colors.transparent);
      final focusedInks = tester
          .widgetList<Ink>(
            find.descendant(of: sort, matching: find.byType(Ink)),
          )
          .where((ink) {
            final decoration = ink.decoration;
            return decoration is BoxDecoration &&
                decoration.color == colors.selectedSurface &&
                decoration.border == null;
          });
      expect(focusedInks, hasLength(1));

      // Forward and reverse Tab keep independent targets and restore search.
      searchField.focusNode!.requestFocus();
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
      expect(
        FocusManager.instance.primaryFocus,
        isNot(same(searchField.focusNode)),
      );
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shift);
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shift);
      await tester.pump();
      expect(FocusManager.instance.primaryFocus, same(searchField.focusNode));
      expect(_searchFocusBorder(tester, search), findsOneWidget);

      FocusManager.instance.primaryFocus?.unfocus();
      await tester.pumpAndSettle();
      expect(_searchFocusBorder(tester, search), findsNothing);

      // Mouse click still focuses the editable field exactly once.
      await tester.tap(search);
      await tester.pumpAndSettle();
      expect(searchField.focusNode!.hasFocus, isTrue);
      expect(_searchFocusBorder(tester, search), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'focus A: local edit dialog error stays one focus target with aligned field start',
    (tester) async {
      final fixture = await _fixture(tester, zero: false);
      addTearDown(fixture.dispose);
      await _pump(tester, fixture, size: const Size(866, 575));
      await tester.tap(find.byKey(const Key('nodes-edit-local')));
      await tester.pumpAndSettle();
      final dialog = find.byType(AlertDialog);
      final fields = find.descendant(
        of: dialog,
        matching: find.byType(TextField),
      );
      expect(fields, findsNWidgets(2));
      final nameEditable = find.descendant(
        of: fields.at(0),
        matching: find.byType(EditableText),
      );
      final ipEditable = find.descendant(
        of: fields.at(1),
        matching: find.byType(EditableText),
      );
      final nameStart = tester.getRect(nameEditable).left;
      final ipStart = tester.getRect(ipEditable).left;
      expect(nameStart, ipStart);
      final ipFocus = tester.widget<EditableText>(ipEditable).focusNode;
      ipFocus.requestFocus();
      await tester.pumpAndSettle();
      expect(tester.getRect(ipEditable).left, ipStart);
      await tester.enterText(fields.at(0), '   ');
      await tester.tap(find.widgetWithText(FilledButton, '保存'));
      await tester.pumpAndSettle();
      final nameFocus = tester.widget<EditableText>(nameEditable).focusNode;
      nameFocus.requestFocus();
      await tester.pumpAndSettle();
      expect(find.text('设备名称不能为空'), findsOneWidget);
      expect(tester.getRect(nameEditable).left, nameStart);
      final focusedDecorators = tester
          .widgetList<InputDecorator>(
            find.descendant(of: dialog, matching: find.byType(InputDecorator)),
          )
          .where((decorator) => decorator.isFocused)
          .length;
      expect(focusedDecorators, 1);
      expect(nameFocus.hasPrimaryFocus, isTrue);
      expect(ipFocus.hasPrimaryFocus, isFalse);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'focus A: mobile local row and peer row keep child buttons independently focused',
    (tester) async {
      final fixture = await _fixture(tester, zero: false);
      addTearDown(fixture.dispose);
      await _pump(
        tester,
        fixture,
        size: const Size(390, 844),
        platform: 'android',
      );
      final colors = P2WlanColors.of(tester.element(find.byType(NodesPage)));
      final localRowFinder = find.byKey(const Key('nodes-local-row'));
      expect(localRowFinder, findsOneWidget);
      final edit = find.byKey(const Key('nodes-edit-local'));
      final editIcon = find.descendant(
        of: edit,
        matching: find.byType(DesktopIcon),
      );
      Focus.of(tester.element(editIcon)).requestFocus();
      await tester.pumpAndSettle();
      expect(_focusWithin(tester, edit), isTrue);
      var localRow = tester.widget<InkWell>(localRowFinder);
      expect(localRow.focusColor, Colors.transparent);
      localRow.focusNode!.requestFocus();
      await tester.pumpAndSettle();
      localRow = tester.widget<InkWell>(localRowFinder);
      expect(localRow.focusColor, colors.selectedSurface);
      expect(localRow.focusNode!.hasPrimaryFocus, isTrue);
      // Parent row primary -> child edit button: only the child keeps focus
      // feedback; the row listener must react without a global FocusManager
      // subscription.
      Focus.of(tester.element(editIcon)).requestFocus();
      await tester.pumpAndSettle();
      expect(_focusWithin(tester, edit), isTrue);
      localRow = tester.widget<InkWell>(localRowFinder);
      expect(localRow.focusNode!.hasPrimaryFocus, isFalse);
      expect(localRow.focusColor, Colors.transparent);
      // Child -> parent transition restores the row's own focus fill.
      localRow.focusNode!.requestFocus();
      await tester.pumpAndSettle();
      expect(
        tester.widget<InkWell>(localRowFinder).focusColor,
        colors.selectedSurface,
      );
      FocusManager.instance.primaryFocus?.unfocus();
      await tester.pumpAndSettle();
      expect(
        tester.widget<InkWell>(localRowFinder).focusColor,
        Colors.transparent,
      );

      final peerRow = find.byKey(const Key('node-row-peer-mac-mini'));
      await tester.ensureVisible(peerRow);
      await tester.pumpAndSettle();
      final peerInk = tester.widget<InkWell>(peerRow);
      peerInk.focusNode!.requestFocus();
      await tester.pumpAndSettle();
      expect(_focusWithin(tester, peerRow), isTrue);
      expect(_animatedBorderColor(tester, peerRow), colors.focus);
      final wake = find.descendant(
        of: peerRow,
        matching: find.byType(IconButton),
      );
      expect(wake, findsOneWidget);
      final wakeIcon = find.descendant(
        of: wake,
        matching: find.byType(DesktopIcon),
      );
      Focus.of(tester.element(wakeIcon)).requestFocus();
      await tester.pumpAndSettle();
      expect(_focusWithin(tester, wake), isTrue);
      expect(peerInk.focusNode!.hasPrimaryFocus, isFalse);
      expect(_animatedBorderColor(tester, peerRow), Colors.transparent);
      // Child -> parent transition restores only the row's own ring.
      peerInk.focusNode!.requestFocus();
      await tester.pumpAndSettle();
      expect(peerInk.focusNode!.hasPrimaryFocus, isTrue);
      expect(_animatedBorderColor(tester, peerRow), colors.focus);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'focus A: 680x500 200% keeps focused toolbar and local edit error usable',
    (tester) async {
      final fixture = await _fixture(tester, zero: false);
      addTearDown(fixture.dispose);
      await _pump(tester, fixture, size: const Size(680, 500), textScale: 2);
      final search = find.byKey(const Key('nodes-search-field'));
      final searchField = tester.widget<TextField>(search);
      searchField.focusNode!.requestFocus();
      await tester.pumpAndSettle();
      expect(searchField.focusNode!.hasFocus, isTrue);
      expect(_searchFocusBorder(tester, search), findsOneWidget);
      final filter = find.byKey(const Key('nodes-filter-online'));
      Focus.of(
        tester.element(
          find.descendant(of: filter, matching: find.byType(Text)),
        ),
      ).requestFocus();
      await tester.pumpAndSettle();
      expect(_focusWithin(tester, filter), isTrue);
      expect(tester.takeException(), isNull);

      await tester.ensureVisible(find.byKey(const Key('nodes-edit-local')));
      await tester.tap(find.byKey(const Key('nodes-edit-local')));
      await tester.pumpAndSettle();
      final dialog = find.byType(AlertDialog);
      final fields = find.descendant(
        of: dialog,
        matching: find.byType(TextField),
      );
      expect(fields, findsNWidgets(2));
      await tester.enterText(fields.at(0), '   ');
      await tester.ensureVisible(find.widgetWithText(FilledButton, '保存'));
      await tester.tap(find.widgetWithText(FilledButton, '保存'));
      await tester.pumpAndSettle();
      final nameEditable = find.descendant(
        of: fields.at(0),
        matching: find.byType(EditableText),
      );
      final start = tester.getRect(nameEditable).left;
      tester.widget<EditableText>(nameEditable).focusNode.requestFocus();
      await tester.pumpAndSettle();
      expect(tester.getRect(nameEditable).left, start);
      expect(find.text('设备名称不能为空'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
}
