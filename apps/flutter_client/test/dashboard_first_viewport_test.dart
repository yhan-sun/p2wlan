import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:p2wlan_flutter_client/app/app_strings.dart';
import 'package:p2wlan_flutter_client/app/app_theme.dart';
import 'package:p2wlan_flutter_client/app/app_tokens.dart';
import 'package:p2wlan_flutter_client/app/p2wlan_colors.dart';
import 'package:p2wlan_flutter_client/app/navigation.dart';
import 'package:p2wlan_flutter_client/core/api/diagnostics_api.dart';
import 'package:p2wlan_flutter_client/core/capabilities/platform_capabilities.dart';
import 'package:p2wlan_flutter_client/core/daemon/daemon_controller.dart';
import 'package:p2wlan_flutter_client/core/models/diagnostics_models.dart';
import 'package:p2wlan_flutter_client/core/presentation/network_overview.dart';
import 'package:p2wlan_flutter_client/core/rooms/parallel_rooms.dart';
import 'package:p2wlan_flutter_client/core/rooms/room_api.dart';
import 'package:p2wlan_flutter_client/core/security/secure_token_repository.dart';
import 'package:p2wlan_flutter_client/core/state/settings_store.dart';
import 'package:p2wlan_flutter_client/core/state/status_store.dart';
import 'package:p2wlan_flutter_client/core/traffic/traffic_history_store.dart';
import 'package:p2wlan_flutter_client/features/dashboard/dashboard_page.dart';
import 'package:p2wlan_flutter_client/shared/widgets/desktop_card.dart';
import 'package:p2wlan_flutter_client/shared/widgets/traffic_history_scope.dart';

String _roomId(int number) => 'room-${number.toString().padLeft(32, '0')}';

DiagnosticsSnapshot _snapshot(String network, int subnet) =>
    DiagnosticsSnapshot.fromJson({
      'network_id': network,
      'node_id': 'local-$subnet',
      'virtual_ip': '10.21.$subnet.2',
      'revision': 1,
      'captured_revision': 1,
      'network_generation': subnet,
      'runtime_incarnation': 1,
      'health': {'status': 'healthy', 'control_connected': true},
      'stats': {
        'total_peers': 2,
        'total_bytes_sent': 1024,
        'total_bytes_received': 2048,
      },
      'peers': [
        for (var index = 1; index <= 2; index++)
          {
            'node_id': 'peer-$subnet-$index',
            'device_name': '演示设备 $index',
            'virtual_ip': '10.21.$subnet.${index + 2}',
            'online': true,
            'bytes_sent': 1024,
            'bytes_received': 2048,
            'state': 'direct',
            'active_path': 'direct',
            'direct': {'latency_ms': 12, 'last_success_age_ms': 0},
          },
      ],
    });

class _RoomRuntime implements RoomRuntime {
  _RoomRuntime(this.plan);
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
  Future<DiagnosticsSnapshot> status() async =>
      _snapshot(plan.room.id, plan.room.id == _roomId(1) ? 1 : 2);
  @override
  void close() {}
}

class _Status extends StatusStore {
  _Status(SettingsStore settings, ParallelRooms rooms)
    : super(
        settingsStore: settings,
        parallelRooms: rooms,
        diagnosticsApi: DiagnosticsApi(),
        enableEventPolling: false,
        enableFreshnessTimer: false,
      );
  DiagnosticsSnapshot? primary;
  bool healthOnly = false;
  Map<String, PeerTransferRate> rates = const {};
  DateTime? sampledAt;
  DateTime? sampledFrom;

  @override
  DateTime? get peerTransferSampleAt => sampledAt;

  @override
  DateTime? get peerTransferIntervalStartAt => sampledFrom;

  @override
  Map<String, PeerTransferRate> get peerDirectionalTransferRates => rates;

  void updatePrimary(DiagnosticsSnapshot? snapshot) {
    primary = snapshot;
    notifyListeners();
  }

  @override
  DiagnosticsSnapshot? get snapshot => primary;
  @override
  bool get healthReachable => primary != null || healthOnly;
  @override
  bool get daemonReachable => primary != null;
}

class _Fixture {
  _Fixture(this.directory, this.settings, this.status);
  final Directory directory;
  final SettingsStore settings;
  final _Status status;
  void dispose() {
    status.dispose();
    settings.dispose();
    directory.deleteSync(recursive: true);
  }
}

Future<_Fixture> _fixture(String state) async {
  final directory = await Directory.systemTemp.createTemp(
    'dashboard-viewport-',
  );
  final settings = SettingsStore(
    settingsFile: File('${directory.path}/settings.json'),
    tokenRepository: InMemorySecureTokenRepository(),
  );
  await settings.load();
  final token =
      'a.${base64Url.encode(utf8.encode(jsonEncode({'user_id': 'demo-user'})))}.b';
  await settings.updateSettings(
    settings.settings.copyWith(
      controlServer: 'https://control.example.com',
      authToken: token,
      languageCode: 'zh',
      deviceName: '演示设备',
    ),
  );
  final rooms = ParallelRooms(
    readSettings: () => settings.settings,
    runtimeFactory: _RoomRuntime.new,
    supported: true,
    refreshInterval: Duration.zero,
  );
  final status = _Status(settings, rooms);
  if (state == 'primary') {
    status.primary = _snapshot(settings.settings.networkId, 9);
  } else if (state != 'stopped') {
    for (var number = 1; number <= 2; number++) {
      final room = FriendRoom(
        id: _roomId(number),
        code: '$number'.padLeft(8, '0'),
        name: number == 1 ? '朋友联机' : '工作设备',
        cidr: '10.21.$number.0/24',
        ownerId: 'demo-user',
        role: 'owner',
        locked: false,
      );
      expect((await rooms.connect(room)).ok, isTrue);
    }
    if (state == 'attention') {
      final failed = rooms.session(_roomId(2))!;
      failed.phase = RoomConnectionPhase.failed;
      failed.snapshot = null;
      failed.message = '运行时或路由不可用；未显示过期的在线状态';
    }
  }
  return _Fixture(directory, settings, status);
}

Widget _host(
  _Fixture fixture,
  bool phone, {
  TrafficHistoryStore? history,
  TargetPlatform? platform,
  Brightness brightness = Brightness.light,
}) {
  Widget child = MaterialApp(
    theme:
        (brightness == Brightness.dark
                ? AppTheme.darkTheme
                : AppTheme.lightTheme)
            .copyWith(platform: platform),
    home: AppStringsScope(
      strings: AppStrings.fromCode('zh'),
      child: P2WlanShell(
        settingsStore: fixture.settings,
        statusStore: fixture.status,
        capabilities: PlatformCapabilities.fromPlatform(
          phone ? 'android' : 'macos',
        ),
      ),
    ),
  );
  if (history != null) {
    child = TrafficHistoryScope(
      store: history,
      settings: fixture.settings.settings,
      onRefresh: () {},
      child: child,
    );
  }
  return child;
}

void main() {
  testWidgets('Home traffic history survives tablet width changes', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1280, 1300);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final fixture = (await tester.runAsync(() => _fixture('primary')))!;
    addTearDown(fixture.dispose);
    final store = fixture.status;
    final raw = store.primary!.raw;
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.lightTheme.copyWith(platform: TargetPlatform.android),
        home: AppStringsScope(
          strings: AppStrings.fromCode('zh'),
          child: Scaffold(
            body: DashboardPage(
              settingsStore: fixture.settings,
              statusStore: store,
              capabilities: PlatformCapabilities.fromPlatform('android'),
            ),
          ),
        ),
      ),
    );
    final focus = find.byKey(const Key('home-activity-focus'));
    final start = DateTime.utc(2026);
    for (var index = 0; index < 2; index++) {
      store
        ..sampledAt = start.add(Duration(seconds: index + 1))
        ..sampledFrom = start.add(Duration(seconds: index))
        ..rates = {
          for (final id in ['peer-9-1', 'peer-9-2'])
            id: PeerTransferRate(
              uploadBytesPerSecond: (index + 1) * 1024,
              downloadBytesPerSecond: 2048,
            ),
        }
        ..updatePrimary(DiagnosticsSnapshot.fromJson(raw));
      await tester.pumpAndSettle();
    }
    final node = tester.widget<Focus>(focus).focusNode!;
    node.requestFocus();
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await tester.pumpAndSettle();
    final before = tester.getRect(find.byKey(const Key('home-traffic-panel')));
    tester.view.physicalSize = const Size(800, 1300);
    await tester.pumpAndSettle();
    final after = tester.getRect(find.byKey(const Key('home-traffic-panel')));
    expect(after.top, greaterThan(before.top));
    expect(tester.widget<Focus>(focus).focusNode, same(node));
    expect(node.hasFocus, isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await tester.pumpAndSettle();
    expect(find.text('上传  2 KB/s'), findsOneWidget);
    tester.view.physicalSize = const Size(1280, 1300);
    await tester.pumpAndSettle();
    expect(tester.widget<Focus>(focus).focusNode, same(node));
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('Home row scope labels follow room scope visibility', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1280, 860);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final fixture = (await tester.runAsync(() => _fixture('rooms')))!;
    addTearDown(fixture.dispose);
    final store = fixture.status;
    store.primary = _snapshot(fixture.settings.settings.networkId, 9);
    store.updatePrimary(store.primary);
    await tester.pumpWidget(
      _host(fixture, false, platform: TargetPlatform.macOS),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(tester.takeException(), isNull);
    final strings = AppStrings.fromCode('zh');
    final rows = find.byWidgetPredicate(
      (widget) =>
          widget.key is ValueKey<String> &&
          (widget.key! as ValueKey<String>).value.startsWith(
            'home-device-row-',
          ),
    );
    expect(rows, findsWidgets);
    expect(
      find.descendant(of: rows, matching: find.text('朋友联机')),
      findsWidgets,
    );
    expect(
      find.descendant(of: rows, matching: find.text(strings.homeMainNetwork)),
      findsWidgets,
    );

    final rooms = store.parallelRooms;
    await tester.runAsync(() => rooms.disconnect(_roomId(2)));
    await tester.runAsync(() => rooms.disconnect(_roomId(1)));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(tester.takeException(), isNull);
    final remainingRows = find.byWidgetPredicate(
      (widget) =>
          widget.key is ValueKey<String> &&
          (widget.key! as ValueKey<String>).value.startsWith(
            'home-device-row-',
          ),
    );
    expect(remainingRows, findsWidgets);
    expect(
      find.descendant(of: remainingRows, matching: find.text('朋友联机')),
      findsNothing,
    );
    expect(
      find.descendant(
        of: remainingRows,
        matching: find.text(strings.homeMainNetwork),
      ),
      findsNothing,
    );
  });

  testWidgets('Desktop diagnostic surface responds in its horizontal gutter', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final fixture = (await tester.runAsync(() => _fixture('primary')))!;
    addTearDown(fixture.dispose);
    await tester.pumpWidget(
      _host(fixture, false, platform: TargetPlatform.macOS),
    );
    final details = find.byKey(const Key('home-connection-details'));
    await tester.ensureVisible(details);
    await tester.pumpAndSettle();
    final tile = tester.widget<ExpansionTile>(details);
    final header = tester.getRect(details);
    final enclosingCard = find.ancestor(
      of: details,
      matching: find.byType(DesktopCard),
    );
    final cardEdge = enclosingCard.evaluate().isEmpty
        ? header.left
        : tester.getRect(enclosingCard).left;
    final gutter = Offset(cardEdge + 6, header.center.dy);
    await tester.tapAt(gutter);
    await tester.pumpAndSettle();

    expect(tile.controller!.isExpanded, isTrue);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  for (final brightness in Brightness.values) {
    testWidgets(
      'Desktop diagnostic feedback reaches the compact header edge in $brightness',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 800);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final fixture = (await tester.runAsync(() => _fixture('primary')))!;
        addTearDown(fixture.dispose);
        final surface = GlobalKey();
        await tester.pumpWidget(
          RepaintBoundary(
            key: surface,
            child: _host(
              fixture,
              false,
              platform: TargetPlatform.macOS,
              brightness: brightness,
            ),
          ),
        );
        final details = find.byKey(const Key('home-connection-details'));
        await tester.ensureVisible(details);
        await tester.pumpAndSettle();
        final legacyPadding = find.ancestor(
          of: details,
          matching: find.byType(DesktopCard),
        );
        final card = tester.getRect(
          legacyPadding.evaluate().isEmpty ? details : legacyPadding,
        );
        // Compact single-line header: sample the blank top strip so text
        // glyphs do not mask the continuous hover surface.
        final nearEdge = Offset(card.left + 8, card.top + 4);
        final centerGap = Offset(card.left + 49, card.top + 4);
        final outsideCorner = card.topLeft + const Offset(2, 2);

        Future<List<int>> pixels() async {
          final boundary =
              surface.currentContext!.findRenderObject()
                  as RenderRepaintBoundary;
          return (await tester.runAsync(() async {
            final image = await boundary.toImage();
            try {
              final bytes = (await image.toByteData(
                format: ui.ImageByteFormat.rawRgba,
              ))!;
              return [
                for (final point in [nearEdge, centerGap, outsideCorner])
                  bytes.getUint32(
                    (point.dy.floor() * image.width + point.dx.floor()) * 4,
                  ),
              ];
            } finally {
              image.dispose();
            }
          }))!;
        }

        final idle = await pixels();
        final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
        addTearDown(mouse.removePointer);
        await mouse.addPointer(location: centerGap);
        await mouse.moveTo(centerGap);
        await tester.pumpAndSettle();
        final hovered = await pixels();
        expect(hovered[0], isNot(idle[0]), reason: 'no blank gutter');
        expect(hovered[0], hovered[1], reason: 'continuous hover surface');
        expect(hovered[2], idle[2], reason: 'the rounded corner stays clipped');

        await mouse.moveTo(const Offset(10, 10));
        await tester.pumpAndSettle();
        expect(await pixels(), idle, reason: 'hover clears without a flash');
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }

  testWidgets('Home charts distinct samples only and clears stale readings', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1180, 760);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final fixture = (await tester.runAsync(() => _fixture('primary')))!;
    addTearDown(fixture.dispose);
    final store = fixture.status;
    final raw = {
      ...store.primary!.raw,
      'nat_profile': {
        'mapping_behavior': 'endpoint_independent',
        'filtering_behavior': 'address_dependent',
      },
    };
    await tester.pumpWidget(_host(fixture, false));
    final chart = find.byKey(const Key('home-activity-plot'));
    final nat = find.byKey(const Key('home-inline-nat'));
    CustomPainter painter() => tester.widget<CustomPaint>(chart).painter!;
    expect(find.byKey(const Key('home-activity-pending')), findsOneWidget);
    expect(chart, findsNothing);
    expect(nat, findsNothing);

    const reading = PeerTransferRate(
      uploadBytesPerSecond: 1024,
      downloadBytesPerSecond: 2048,
    );
    store
      ..sampledAt = DateTime.utc(2026)
      ..sampledFrom = DateTime.utc(2026).subtract(const Duration(seconds: 7))
      ..rates = const {'peer-9-1': reading, 'peer-9-2': reading}
      ..updatePrimary(DiagnosticsSnapshot.fromJson(raw));
    await tester.pump();
    expect(nat, findsNothing, reason: 'NAT belongs in diagnostics');
    final details = find.byKey(const Key('home-connection-details'));
    expect(
      tester.widget<ExpansionTile>(details).controller!.isExpanded,
      isFalse,
    );
    final summary = tester.widget<Text>(
      find.byKey(const Key('home-connection-details-summary')),
    );
    expect(
      summary.data,
      contains(AppStrings.fromCode('zh').homeConfirmedLinksRatio(2, 2)),
    );
    final directShare = find.descendant(
      of: find.byKey(const Key('home-live-direct')),
      matching: find.textContaining('100%', findRichText: true),
    );
    expect(directShare, findsNothing);
    expect(find.textContaining('上传  2 KB/s'), findsOneWidget);
    expect(find.textContaining('下载  4 KB/s'), findsOneWidget);
    final first = painter();
    store.updatePrimary(DiagnosticsSnapshot.fromJson(raw));
    await tester.pump();
    expect(painter().shouldRepaint(first), isFalse);
    store
      ..sampledAt = DateTime.utc(2026, 1, 1, 0, 0, 1)
      ..sampledFrom = DateTime.utc(2026)
      ..rates = const {
        'peer-9-1': PeerTransferRate(
          uploadBytesPerSecond: 4096,
          downloadBytesPerSecond: 8192,
        ),
        'peer-9-2': PeerTransferRate(
          uploadBytesPerSecond: 4096,
          downloadBytesPerSecond: 8192,
        ),
      }
      ..updatePrimary(DiagnosticsSnapshot.fromJson(raw));
    await tester.pump();
    expect(painter().shouldRepaint(first), isTrue);
    final Animation<double> chartMotion = (painter() as dynamic).animation;
    expect(chartMotion.value, lessThan(1));
    await tester.pump(const Duration(milliseconds: 120));
    expect(chartMotion.value, inExclusiveRange(0, 1));
    // The graph may ease between positions, but published values are exact.
    expect(find.text('上传  8 KB/s'), findsOneWidget);
    expect(find.text('下载  16 KB/s'), findsOneWidget);
    await tester.pumpAndSettle();
    expect(chartMotion.value, 1);
    final middle = tester.getCenter(chart);
    final chartRect = tester.getRect(chart);
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    addTearDown(mouse.removePointer);
    await mouse.addPointer(location: middle);
    await mouse.moveTo(
      Offset(chartRect.right - chartRect.width * 4 / 60, middle.dy),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('home-activity-hover')), findsOneWidget);
    final tooltip = find.byKey(const Key('home-activity-hover'));
    expect(
      find.descendant(of: tooltip, matching: find.text('2 KB/s')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: tooltip, matching: find.text('4 KB/s')),
      findsOneWidget,
    );
    await mouse.moveTo(Offset(chartRect.left + chartRect.width / 4, middle.dy));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('home-activity-hover')), findsNothing);
    expect(find.text('上传  —'), findsOneWidget);
    expect(find.text('下载  —'), findsOneWidget);
    await mouse.moveTo(const Offset(8, 8));
    await tester.pump();
    expect(find.text('上传  8 KB/s'), findsOneWidget);
    final focus = tester.widget<Focus>(
      find.byKey(const Key('home-activity-focus')),
    );
    focus.focusNode!.requestFocus();
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('home-activity-hover')), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await tester.pumpAndSettle();
    expect(find.text('上传  2 KB/s'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('home-activity-hover')), findsNothing);
    final totals = find.byKey(const Key('home-traffic-panel'));
    final beforeMissing = tester.getTopLeft(totals).dy;
    store
      ..rates = const {}
      ..updatePrimary(DiagnosticsSnapshot.fromJson(raw));
    await tester.pumpAndSettle();
    expect(
      chart,
      findsOneWidget,
      reason: 'measured history stays at its coordinates',
    );
    expect(
      find.byKey(const ValueKey('home-activity-state-noSample')),
      findsOneWidget,
    );
    expect(find.byKey(const Key('home-activity-pending')), findsOneWidget);
    expect(tester.getTopLeft(totals).dy, closeTo(beforeMissing, 8));

    final heading = find.descendant(
      of: details,
      matching: find.text(AppStrings.fromCode('zh').homeConnectionDiagnostics),
    );
    await tester.ensureVisible(heading);
    await tester.tap(heading);
    await tester.pumpAndSettle();
    expect(
      tester.widget<ExpansionTile>(details).controller!.isExpanded,
      isTrue,
    );
    expect(directShare, findsOneWidget);
    expect(tester.takeException(), isNull);

    store.updatePrimary(
      DiagnosticsSnapshot.fromJson({...raw, 'peer_snapshot_stale': true}),
    );
    await tester.pump();
    expect(chart, findsOneWidget, reason: 'stale keeps historical coordinates');
    expect(
      find.byKey(const ValueKey('home-activity-state-stale')),
      findsOneWidget,
    );
    expect(find.byKey(const Key('home-activity-pending')), findsOneWidget);
    expect(nat, findsNothing);
    expect(find.textContaining('100%', findRichText: true), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

  testWidgets('desktop Home diagnoses the selected verified path', (
    tester,
  ) async {
    final fixture = (await tester.runAsync(() => _fixture('primary')))!;
    addTearDown(fixture.dispose);
    var devicesOpened = 0;
    final raw = fixture.status.primary!.raw;
    fixture.status.primary = DiagnosticsSnapshot.fromJson({
      ...raw,
      'peers': [
        {
          'node_id': 'verified-relay',
          'device_name': 'Verified relay peer',
          'virtual_ip': '10.21.9.12',
          'online': true,
          'state': 'relay',
          'active_path': 'relay',
          'relay_confirmed_endpoint': '127.0.0.1:8080',
          'relay_confirmed_generation': 9,
          'relay': {
            'last_success_age_ms': 100,
            'rtt_ewma_ms': 26,
            'latency_ms': 58,
            'jitter_ms': 4,
          },
          'path_observability': {
            'schema_version': 1,
            'current_path': 'relay',
            'last_path_change_reason': 'direct_first_deadline',
            'transition_reason': 'relay_health_observed',
            'direct_state': 'probing',
            'transitions': [
              {'event_kind': 'direct_probe_started', 'age_ms': 4100},
            ],
          },
        },
        {
          'node_id': 'probing',
          'device_name': 'Probing peer',
          'virtual_ip': '10.21.9.13',
          'online': true,
          'state': 'hole_punching',
          'direct': {
            'last_success_age_ms': 100,
            'rtt_ewma_ms': 1,
            'latency_ms': 2,
            'jitter_ms': 2,
          },
        },
      ],
    });
    fixture.status.rates = const {
      'verified-relay': PeerTransferRate(
        uploadBytesPerSecond: 1024,
        downloadBytesPerSecond: 2048,
      ),
      'probing': PeerTransferRate(
        uploadBytesPerSecond: 1024,
        downloadBytesPerSecond: 4096,
      ),
    };
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.lightTheme.copyWith(platform: TargetPlatform.macOS),
        home: AppStringsScope(
          strings: AppStrings.fromCode('en'),
          child: Scaffold(
            body: DashboardPage(
              settingsStore: fixture.settings,
              statusStore: fixture.status,
              capabilities: PlatformCapabilities.fromPlatform('macos'),
              onOpenDevices: () => devicesOpened++,
            ),
          ),
        ),
      ),
    );
    final detailsHeading = find.text('Connection diagnostics');
    final median = find.byKey(const Key('home-live-rtt'));
    expect(median, findsNothing);
    await tester.ensureVisible(detailsHeading);
    await tester.tap(detailsHeading);
    await tester.pumpAndSettle();
    expect(
      find.descendant(of: median, matching: find.text('26 ms')),
      findsOneWidget,
    );
    final relay = find.byKey(const Key('home-live-relay'));
    final relayReading = tester.widget<Text>(
      find.descendant(of: relay, matching: find.text('1')),
    );
    expect(relayReading.style!.color, P2WlanColors.light.relay);
    expect(relayReading.style!.fontFeatures, AppTokens.tabularFontFeatures);
    final rate = find.byKey(const Key('home-live-rate'));
    expect(
      find.descendant(of: rate, matching: find.text('8 KB/s')),
      findsOneWidget,
    );
    final split = find.byKey(const Key('home-traffic-rate-split'));
    final segments = find
        .descendant(of: split, matching: find.byType(DecoratedBox))
        .evaluate()
        .map((e) => find.byWidget(e.widget))
        .toList();
    expect(segments, hasLength(2));
    expect(tester.getSize(segments.first).height, 5);
    expect(
      tester.getSize(segments.last).width,
      greaterThan(tester.getSize(segments.first).width * 2),
    );
    expect(find.byKey(const Key('home-path-breakdown')), findsNothing);
    final peer = NetworkOverview.read(fixture.status).peers.first;
    final row = find.byKey(Key('home-device-row-${peer.identity}'));
    expect(
      tester.getBottomLeft(row).dy,
      lessThan(tester.getTopLeft(median).dy),
    );
    await tester.tap(detailsHeading);
    await tester.pumpAndSettle();
    final devicesAction = find.byKey(const Key('home-view-all-devices'));
    await tester.ensureVisible(devicesAction);
    expect(
      find.descendant(of: devicesAction, matching: find.text('View devices')),
      findsOneWidget,
    );
    await tester.tap(devicesAction);
    expect(devicesOpened, 1);
    expect(find.text('Jitter'), findsNothing);
    final clipboard = <String>[];
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        clipboard.add((call.arguments as Map)['text'] as String);
      }
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
    );
    await tester.tap(find.byKey(Key('device-copy-${peer.identity}')));
    await tester.pump();
    expect(clipboard, [peer.peer.virtualIp]);
    final copy = find.byKey(Key('device-copy-${peer.identity}'));
    expect(tester.getSize(copy).width, greaterThanOrEqualTo(40));
    expect(tester.widget<IconButton>(copy).tooltip, 'Copied');
    await tester.pump(const Duration(seconds: 2));
    expect(tester.widget<IconButton>(copy).tooltip, 'Copy virtual IP');
    await tester.tap(row, buttons: kSecondaryMouseButton);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Diagnostics'));
    await tester.pumpAndSettle();
    expect(find.text('Latest RTT sample'), findsOneWidget);
    expect(find.text('58 ms'), findsOneWidget);
    expect(find.text('4 ms'), findsOneWidget);
    expect(find.text('2 ms'), findsNothing);
    expect(find.text('Direct connection timed out'), findsOneWidget);
    expect(find.text('Direct probe started'), findsOneWidget);
    expect(find.text('Packet loss'), findsOneWidget);

    final observed = fixture.status.primary!.raw;
    final peers = (observed['peers'] as List).cast<Map<String, dynamic>>();
    fixture.status.updatePrimary(
      DiagnosticsSnapshot.fromJson({
        ...observed,
        'peers': [
          {
            ...peers.first,
            'relay': {
              'last_success_age_ms': 75001,
              'rtt_ewma_ms': 26,
              'latency_ms': 58,
              'jitter_ms': 4,
            },
            'path_observability': {
              'schema_version': 1,
              'current_path': 'relay',
              'last_path_change_reason': 'relay_peer_confirmed',
              'transition_reason': 'relay_health_observed',
            },
          },
          peers.last,
        ],
      }),
    );
    await tester.pumpAndSettle();
    expect(find.text('Latest RTT sample'), findsOneWidget);
    expect(find.text('58 ms'), findsNothing);
    expect(find.text('4 ms'), findsNothing);
    expect(find.text('Relay fallback reason'), findsOneWidget);
    expect(find.text('Direct connection timed out'), findsNothing);
    expect(find.text('Relay peer confirmed'), findsNothing);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('Home relay zero is neutral; reduced motion keeps a static dot', (
    tester,
  ) async {
    final fixture = (await tester.runAsync(() => _fixture('primary')))!;
    addTearDown(fixture.dispose);
    var troubleshootingVisits = 0;
    Widget host({required bool reduceMotion}) => MaterialApp(
      theme: AppTheme.lightTheme.copyWith(platform: TargetPlatform.macOS),
      home: AppStringsScope(
        strings: AppStrings.fromCode('en'),
        child: Builder(
          builder: (context) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(disableAnimations: reduceMotion),
            child: Scaffold(
              body: DashboardPage(
                settingsStore: fixture.settings,
                statusStore: fixture.status,
                capabilities: PlatformCapabilities.fromPlatform('macos'),
                onOpenTroubleshooting: () => troubleshootingVisits++,
              ),
            ),
          ),
        ),
      ),
    );

    await tester.pumpWidget(host(reduceMotion: false));
    final relay = find.byKey(const Key('home-live-relay'));
    expect(relay, findsNothing);
    final halo = find.byKey(const Key('home-connection-halo'));
    final dot = find.byKey(const Key('home-connection-solid-dot'));
    Color dotColor() =>
        (tester.widget<Container>(dot).decoration! as BoxDecoration).color!;
    expect(halo, findsNothing);
    expect(tester.getSize(dot), const Size.square(8));
    final initialColor = dotColor();
    await tester.pump(const Duration(milliseconds: 450));
    expect(dotColor(), initialColor);
    expect(tester.getSize(dot), const Size.square(8));

    await tester.pump(const Duration(seconds: 2));
    expect(dotColor(), initialColor);
    await tester.pump(const Duration(milliseconds: 450));
    expect(dotColor(), initialColor);

    await tester.pumpWidget(host(reduceMotion: true));
    expect(halo, findsNothing);
    expect(tester.getSize(dot), const Size.square(8));
    expect(dotColor(), initialColor);
    await tester.pump(const Duration(seconds: 3));
    expect(dotColor(), initialColor);

    final stop = tester.widget<TextButton>(
      find.descendant(
        of: find.byKey(const Key('dashboard-stop-button')),
        matching: find.byType(TextButton),
      ),
    );
    final foreground = stop.style!.foregroundColor!;
    expect(foreground.resolve({}), P2WlanColors.light.textSecondary);
    expect(
      foreground.resolve({WidgetState.hovered}),
      P2WlanColors.light.dangerText,
    );

    final details = find.byKey(const Key('home-connection-details'));
    await tester.ensureVisible(details);
    await tester.tap(details);
    await tester.pumpAndSettle();
    final zero = tester.widget<Text>(
      find.descendant(of: relay, matching: find.text('0')),
    );
    expect(zero.style!.color, P2WlanColors.light.textPrimary);

    final offlineCard = find.byKey(const Key('home-offline-connection-card'));
    fixture.status.healthOnly = true;
    fixture.status.updatePrimary(null);
    await tester.pumpAndSettle();
    expect(offlineCard, findsNothing);
    expect(
      find.descendant(of: relay, matching: find.text('—')),
      findsOneWidget,
    );
    expect(dot, findsOneWidget);
    expect(tester.getSize(dot), const Size.square(8));

    fixture.status.healthOnly = false;
    fixture.status.updatePrimary(null);
    await tester.pumpAndSettle();
    expect(offlineCard, findsOneWidget);
    expect(relay, findsNothing);
    expect(find.byKey(const Key('home-devices-panel')), findsNothing);
    expect(details, findsNothing);
    expect(dot, findsOneWidget);
    expect(tester.getSize(dot), const Size.square(8));
    final recovery = find.byKey(const Key('home-offline-troubleshooting'));
    await tester.ensureVisible(recovery);
    await tester.tap(recovery);
    expect(troubleshootingVisits, 1);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('Home invitation action names and opens its selected room', (
    tester,
  ) async {
    final fixture = (await tester.runAsync(() => _fixture('normal')))!;
    addTearDown(fixture.dispose);
    var roomLists = 0;
    final opened = <String>[];
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.lightTheme,
        home: AppStringsScope(
          strings: AppStrings.fromCode('zh'),
          child: Scaffold(
            body: DashboardPage(
              settingsStore: fixture.settings,
              statusStore: fixture.status,
              onOpenRooms: () => roomLists++,
              onOpenRoom: opened.add,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('选择房间邀请'), findsOneWidget);
    final action = find.byKey(const Key('home-room-action'));
    await tester.tap(action);
    expect(roomLists, 1);
    expect(opened, isEmpty);
    await tester.tap(find.byKey(const Key('network-scope-picker')));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(CheckedPopupMenuItem<String>, '工作设备'));
    await tester.pumpAndSettle();
    expect(find.text('邀请设备'), findsOneWidget);
    await tester.tap(action);
    expect(opened, [_roomId(2)]);
    expect(roomLists, 1);
    final details = find.byKey(const Key('home-room-connections-details'));
    await tester.tap(details);
    await tester.pumpAndSettle();
    final room = find.byKey(Key('home-network-scope-room:${_roomId(2)}'));
    await tester.ensureVisible(room);
    await tester.pumpAndSettle();
    await tester.tap(room);
    expect(opened, [_roomId(2), _roomId(2)]);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  for (final size in [const Size(800, 628), const Size(390, 844)]) {
    for (final state in ['normal', 'attention', 'primary']) {
      testWidgets('Home first viewport shows two devices $size $state', (
        tester,
      ) async {
        final phone = size.width < 600;
        debugDefaultTargetPlatformOverride = phone
            ? TargetPlatform.android
            : TargetPlatform.macOS;
        try {
          await tester.binding.setSurfaceSize(size);
          addTearDown(() => tester.binding.setSurfaceSize(null));
          final fixture = (await tester.runAsync(() => _fixture(state)))!;
          addTearDown(fixture.dispose);
          await tester.pumpWidget(_host(fixture, phone));
          await tester.pumpAndSettle();
          final viewport = tester.getRect(
            find
                .descendant(
                  of: find.byType(DashboardPage),
                  matching: find.byType(ListView),
                )
                .first,
          );
          final rows = find.byWidgetPredicate(
            (widget) =>
                widget is InkWell &&
                widget.key is ValueKey &&
                (widget.key as ValueKey).value.toString().startsWith(
                  'home-device-row-',
                ),
          );
          expect(rows, findsWidgets);
          for (var index = 0; index < 2; index++) {
            final bounds = tester.getRect(rows.at(index));
            expect(bounds.top, greaterThanOrEqualTo(viewport.top));
            expect(
              bounds.bottom,
              lessThanOrEqualTo(viewport.bottom),
              reason:
                  'device ${index + 1} must be fully visible without scrolling',
            );
            expect(rows.at(index).hitTestable(), findsOneWidget);
          }
          expect(find.byKey(const Key('home-room-shortcut')), findsNothing);
          if (state != 'primary') {
            expect(
              find.byKey(Key('home-network-scope-room:${_roomId(1)}')),
              findsNothing,
            );
            expect(find.byType(FilledButton), findsOneWidget);
          }
          if (state == 'attention') {
            expect(find.byKey(const Key('home-room-issue')), findsOneWidget);
            expect(find.byIcon(Icons.warning_amber_rounded), findsOneWidget);
          }
          expect(tester.takeException(), isNull);
          await tester.pumpWidget(const SizedBox.shrink());
        } finally {
          debugDefaultTargetPlatformOverride = null;
        }
      });
    }
  }

  testWidgets(
    'Home stopped state hides empty traffic and shows only saved history entry',
    (tester) async {
      final fixture = (await tester.runAsync(() => _fixture('stopped')))!;
      addTearDown(fixture.dispose);
      await tester.pumpWidget(_host(fixture, true));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('home-traffic-current-total')), findsNothing);
      expect(find.byKey(const Key('home-traffic-history-entry')), findsNothing);
      final history = TrafficHistoryStore(persistent: false);
      addTearDown(history.dispose);
      await tester.runAsync(history.load);
      fixture.status.primary = _snapshot(
        fixture.settings.settings.networkId,
        9,
      );
      history.observe(
        settings: fixture.settings.settings,
        scopes: NetworkOverview.read(fixture.status).scopes,
      );
      fixture.status.primary = null;
      await tester.pumpWidget(_host(fixture, true, history: history));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('home-traffic-current-total')), findsNothing);
      final entry = find.byKey(const Key('home-traffic-history-entry'));
      expect(entry, findsOneWidget);
      await tester.ensureVisible(entry);
      await tester.tap(entry);
      await tester.pumpAndSettle();
      expect(find.text('流量详情'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}
