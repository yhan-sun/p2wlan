import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:p2wlan_flutter_client/app/app_strings.dart';
import 'package:p2wlan_flutter_client/app/app_theme.dart';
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
import 'package:p2wlan_flutter_client/features/dashboard/dashboard_page.dart';
import 'package:p2wlan_flutter_client/features/dashboard/first_design_copy.dart';

const _routes = RoutesResponse(
  contractVersion: 1,
  interfaceName: 'p2wlan0',
  mtu: 1420,
  healthy: true,
  conflictCount: 0,
  entries: [],
);

String _roomId(int number) => 'room-${number.toString().padLeft(32, '0')}';
String _token(String user) =>
    'a.${base64Url.encode(utf8.encode(jsonEncode({'user_id': user})))}.b';

Map<String, dynamic> _peerJson({
  String nodeId = 'peer-direct',
  String deviceName = 'direct-laptop',
  String virtualIp = '10.20.0.11',
  bool online = true,
  String state = 'direct',
  String? activePath = 'direct',
  bool relayConfirmed = false,
  int bytesSent = 1024,
  int bytesReceived = 2048,
}) => {
  'node_id': nodeId,
  'device_name': deviceName,
  'virtual_ip': virtualIp,
  'online': online,
  'state': state,
  'active_path': activePath,
  'direct': state == 'direct'
      ? {'last_success_age_ms': 0, 'latency_ms': 12}
      : <String, dynamic>{},
  'relay': relayConfirmed
      ? {'last_success_age_ms': 0, 'latency_ms': 34}
      : <String, dynamic>{},
  if (relayConfirmed) 'relay_confirmed_endpoint': 'relay.example:443',
  if (relayConfirmed) 'relay_confirmed_generation': 3,
  'bytes_sent': bytesSent,
  'bytes_received': bytesReceived,
};

DiagnosticsSnapshot _snapshot({
  required List<Map<String, dynamic>> peers,
  String networkId = 'default',
  String nodeId = 'local-node',
  String virtualIp = '10.20.0.10',
  int revision = 1,
  int networkGeneration = 7,
  bool stale = false,
}) => DiagnosticsSnapshot.fromJson({
  'network_id': networkId,
  'node_id': nodeId,
  'virtual_ip': virtualIp,
  'process_id': 4242,
  'runtime_incarnation': 1,
  'network_generation': networkGeneration,
  'revision': revision,
  'captured_revision': revision,
  'uptime_ms': 120000,
  'peer_snapshot_stale': stale,
  'health': {'status': 'healthy', 'control_connected': true},
  'nat_profile': {
    'mapping_behavior': 'endpoint_independent',
    'filtering_behavior': 'address_dependent',
  },
  'stats': {
    'total_peers': peers.length,
    'total_bytes_sent': 1024,
    'total_bytes_received': 2048,
  },
  'peers': peers,
});

class _FakeApi extends DiagnosticsApi {
  _FakeApi({this.snapshot});

  final bool health = true;
  DiagnosticsSnapshot? snapshot;

  @override
  Future<bool> fetchHealth(String diagnosticsUrl) async => health;

  @override
  Future<DiagnosticsSnapshot> fetchStatus(String diagnosticsUrl) async {
    final value = snapshot;
    if (value == null) {
      throw const DiagnosticsApiException('missing snapshot');
    }
    return value;
  }

  @override
  Future<RoutesResponse> verifyRoutes(String diagnosticsUrl) async => _routes;

  @override
  void close() {}
}

class _FakeDaemonController extends DaemonController {
  _FakeDaemonController(DiagnosticsApi api) : super(diagnosticsApi: api);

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

class _Harness {
  _Harness(this.directory, this.settings, this.store, this.api);
  final Directory directory;
  final SettingsStore settings;
  final StatusStore store;
  final _FakeApi api;

  void dispose() {
    store.dispose();
    settings.dispose();
    directory.deleteSync(recursive: true);
  }
}

Future<_Harness> _harness(
  WidgetTester tester, {
  required DiagnosticsSnapshot snapshot,
}) async {
  final directory = await Directory.systemTemp.createTemp('ui-c-dashboard-');
  final settings = SettingsStore(
    settingsFile: File('${directory.path}/settings.json'),
    tokenRepository: InMemorySecureTokenRepository(),
  );
  await settings.load();
  await settings.updateSettings(
    settings.settings.copyWith(
      controlServer: 'https://control.example',
      authToken: _token('member'),
      languageCode: 'en',
      deviceName: 'Work laptop',
    ),
  );
  final api = _FakeApi(snapshot: snapshot);
  final store = StatusStore(
    settingsStore: settings,
    diagnosticsApi: api,
    daemonController: _FakeDaemonController(api),
    enableEventPolling: false,
    enableFreshnessTimer: false,
    autoRefreshInterval: const Duration(minutes: 5),
  );
  return _Harness(directory, settings, store, api);
}

Widget _host({
  required Widget child,
  required String language,
  bool dark = false,
}) => MaterialApp(
  theme: (dark ? AppTheme.darkTheme : AppTheme.lightTheme).copyWith(
    platform: TargetPlatform.macOS,
  ),
  home: AppStringsScope(
    strings: AppStrings.fromCode(language),
    child: Scaffold(body: child),
  ),
);

Future<void> _pumpHome(
  WidgetTester tester,
  _Harness harness, {
  String language = 'en',
  Size size = const Size(1280, 1000),
}) => _pumpDashboard(
  tester,
  settings: harness.settings,
  store: harness.store,
  language: language,
  size: size,
);

Future<void> _pumpDashboard(
  WidgetTester tester, {
  required SettingsStore settings,
  required StatusStore store,
  String language = 'en',
  Size size = const Size(1280, 1000),
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(
    _host(
      language: language,
      child: DashboardPage(
        settingsStore: settings,
        statusStore: store,
        capabilities: PlatformCapabilities.fromPlatform('macos'),
        onOpenDevices: () {},
        onOpenRooms: () {},
        onOpenPeer: (_) {},
        onOpenTroubleshooting: () {},
      ),
    ),
  );
  await tester.pumpAndSettle();
}

String _text(WidgetTester tester, Key key) =>
    tester.widget<Text>(find.byKey(key)).data ?? '';

void main() {
  testWidgets('Home leads with current network, local IP, and scoped counts', (
    tester,
  ) async {
    final snapshot = _snapshot(
      peers: [
        _peerJson(),
        _peerJson(
          nodeId: 'peer-relay',
          deviceName: 'relay-nas',
          virtualIp: '10.20.0.12',
          state: 'relay',
          activePath: 'relay',
          relayConfirmed: true,
        ),
        _peerJson(
          nodeId: 'peer-pending',
          deviceName: 'pending-phone',
          virtualIp: '10.20.0.13',
          state: 'idle',
          activePath: null,
        ),
      ],
    );
    final harness = (await tester.runAsync(
      () => _harness(tester, snapshot: snapshot),
    ))!;
    addTearDown(harness.dispose);
    await tester.runAsync(harness.store.refresh);
    await _pumpHome(tester, harness);

    final strings = AppStrings.fromCode('en');
    expect(
      _text(tester, const Key('home-current-network-title')),
      strings.homeMainNetwork,
    );
    expect(
      _text(tester, const Key('home-connection-heading')),
      firstCopy(strings, 'connected'),
    );
    expect(find.text('10.20.0.10'), findsOneWidget);
    expect(find.byKey(const Key('dashboard-stop-button')), findsOneWidget);
    expect(find.byKey(const Key('home-view-all-devices')), findsOneWidget);
    expect(
      _text(tester, const Key('home-device-summary-title')),
      strings.onlineDevices,
    );
    expect(
      _text(tester, const Key('home-device-summary-detail')),
      strings.homePathPendingSummary(1),
    );

    final directRow = find.byKey(
      const Key('home-device-row-["primary","peer-direct"]'),
    );
    final relayRow = find.byKey(
      const Key('home-device-row-["primary","peer-relay"]'),
    );
    final pendingRow = find.byKey(
      const Key('home-device-row-["primary","peer-pending"]'),
    );
    expect(directRow, findsOneWidget);
    expect(relayRow, findsOneWidget);
    expect(pendingRow, findsOneWidget);
    expect(
      find.descendant(
        of: directRow,
        matching: find.text(strings.p2pDirectLabel),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: relayRow,
        matching: find.text(strings.relayChipLabel),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: pendingRow,
        matching: find.text(strings.pathPendingLabel),
      ),
      findsOneWidget,
    );
    // The three rows remain visible together with the connection block.
    final viewport = tester.getRect(find.byType(DashboardPage));
    for (final key in [
      const Key('home-current-network-title'),
      const Key('home-connection-heading'),
      const Key('home-device-summary-title'),
      const Key('dashboard-stop-button'),
    ]) {
      expect(
        tester.getRect(find.byKey(key)).bottom,
        lessThanOrEqualTo(viewport.bottom),
        reason: '$key stays in the first viewport',
      );
    }
    expect(
      tester.getRect(pendingRow).bottom,
      lessThanOrEqualTo(viewport.bottom),
    );

    expect(find.byKey(const Key('home-inline-nat')), findsNothing);
    await tester.ensureVisible(
      find.byKey(const Key('home-connection-details')),
    );
    await tester.tap(find.byKey(const Key('home-connection-details')));
    await tester.pumpAndSettle();
    expect(find.text(strings.natType), findsOneWidget);
    final handle = tester.ensureSemantics();
    try {
      final label = tester.getSemantics(directRow).getSemanticsData().label;
      expect(label, contains('direct-laptop'));
      expect(label, contains('10.20.0.11'));
      expect(label, contains(strings.p2pDirectLabel));
      expect(label, contains('12 ms'));
      expect(
        RegExp(RegExp.escape(strings.p2pDirectLabel)).allMatches(label).length,
        1,
        reason: 'glyph and label must not repeat the path semantics',
      );
    } finally {
      handle.dispose();
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets('same device across networks counts by scoped identity', (
    tester,
  ) async {
    final directory = (await tester.runAsync(
      () => Directory.systemTemp.createTemp('ui-c-scope-'),
    ))!;
    addTearDown(() => directory.deleteSync(recursive: true));
    final settings = SettingsStore(
      settingsFile: File('${directory.path}/settings.json'),
      tokenRepository: InMemorySecureTokenRepository(),
    );
    await tester.runAsync(settings.load);
    await tester.runAsync(
      () => settings.updateSettings(
        settings.settings.copyWith(
          controlServer: 'https://control.example',
          authToken: _token('member'),
          languageCode: 'en',
          deviceName: 'Work laptop',
        ),
      ),
    );
    final rooms = ParallelRooms(
      readSettings: () => settings.settings,
      runtimeFactory: (plan) => _RoomRuntime(plan),
      supported: true,
      refreshInterval: Duration.zero,
    );
    addTearDown(rooms.dispose);
    for (var number = 1; number <= 2; number++) {
      final room = FriendRoom(
        id: _roomId(number),
        code: '$number'.padLeft(8, '0'),
        name: 'Room $number',
        cidr: '10.21.$number.0/24',
        ownerId: 'member',
        role: 'owner',
        locked: false,
      );
      final result = await tester.runAsync(() => rooms.connect(room));
      expect(result!.ok, isTrue);
    }
    final status = _ScopedStatus(settings, rooms);
    addTearDown(status.dispose);
    status.primary = _snapshot(
      peers: [_peerJson(nodeId: 'shared-node', deviceName: 'Shared laptop')],
    );
    tester.view.physicalSize = const Size(1280, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      _host(
        language: 'en',
        child: DashboardPage(
          settingsStore: settings,
          statusStore: status,
          capabilities: PlatformCapabilities.fromPlatform('macos'),
          onOpenRooms: () {},
          onOpenRoom: (_) {},
        ),
      ),
    );
    await tester.pumpAndSettle();
    final overview = NetworkOverview.read(status);
    final peers = overview.peers;
    expect(peers, hasLength(3));
    expect(peers.map((item) => item.peer.nodeId).toSet(), {'shared-node'});
    expect(peers.map((item) => item.identity).toSet(), hasLength(3));
    final strings = AppStrings.fromCode('en');
    expect(
      _text(tester, const Key('home-current-network-title')),
      strings.scopeAllRoomsAndNetworks,
    );
    expect(
      _text(tester, const Key('home-device-summary-title')),
      strings.onlineDevices,
    );
    for (final item in peers) {
      expect(
        find.byKey(Key('home-device-row-${item.identity}')),
        findsOneWidget,
      );
    }
    await tester.tap(find.byKey(const Key('network-scope-picker')));
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(ValueKey('network-scope-option-room:${_roomId(1)}')),
    );
    await tester.pumpAndSettle();
    expect(_text(tester, const Key('home-current-network-title')), 'Room 1');
    expect(
      _text(tester, const Key('home-device-summary-title')),
      strings.onlineDevices,
    );
    final roomPeer = peers.firstWhere((item) => item.roomId == _roomId(1));
    expect(
      find.byKey(Key('home-device-row-${roomPeer.identity}')),
      findsOneWidget,
    );
    expect(
      find.byKey(Key('home-device-row-${peers.first.identity}')),
      findsNothing,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('live path change keeps row order and keyboard focus', (
    tester,
  ) async {
    final snapshot = _snapshot(
      peers: [
        _peerJson(
          nodeId: 'peer-pending',
          deviceName: 'pending-phone',
          virtualIp: '10.20.0.13',
          state: 'idle',
          activePath: null,
        ),
        _peerJson(),
      ],
    );
    final harness = (await tester.runAsync(
      () => _harness(tester, snapshot: snapshot),
    ))!;
    addTearDown(harness.dispose);
    await tester.runAsync(harness.store.refresh);
    await _pumpHome(tester, harness);

    final directRow = find.byKey(
      const Key('home-device-row-["primary","peer-direct"]'),
    );
    final pendingRow = find.byKey(
      const Key('home-device-row-["primary","peer-pending"]'),
    );
    final before = tester.getRect(pendingRow);
    expect(before.top, greaterThan(tester.getRect(directRow).top));
    await tester.tap(pendingRow);
    await tester.pump();
    final focus = FocusManager.instance.primaryFocus;
    expect(focus, isNotNull);

    harness.api.snapshot = _snapshot(
      revision: 2,
      peers: [
        _peerJson(
          nodeId: 'peer-pending',
          deviceName: 'pending-phone',
          virtualIp: '10.20.0.13',
          state: 'direct',
          activePath: 'direct',
        ),
        _peerJson(),
      ],
    );
    await tester.runAsync(harness.store.refresh);
    await tester.pumpAndSettle();
    expect(tester.getRect(pendingRow).top, closeTo(before.top, 0.5));
    expect(FocusManager.instance.primaryFocus, same(focus));
    final strings = AppStrings.fromCode('en');
    expect(
      _text(tester, const Key('home-device-summary-title')),
      strings.onlineDevices,
    );
    expect(
      _text(tester, const Key('home-device-summary-detail')),
      firstCopy(strings, 'pathsConfirmed', 2),
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'traffic states distinguish collecting, zero, missing, and stale',
    (tester) async {
      final snapshot = _snapshot(peers: [_peerJson()]);
      final harness = (await tester.runAsync(
        () => _harness(tester, snapshot: snapshot),
      ))!;
      addTearDown(harness.dispose);
      await tester.runAsync(harness.store.refresh);
      await _pumpHome(tester, harness);

      final strings = AppStrings.fromCode('en');
      final chart = find.byKey(const Key('home-activity-plot'));
      expect(
        find.byKey(const ValueKey('home-activity-state-collecting')),
        findsOneWidget,
      );
      expect(find.text(strings.homeTrafficCollecting), findsOneWidget);
      expect(chart, findsNothing);

      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.runAsync(harness.store.refresh);
      await tester.pump();
      expect(
        find.byKey(const ValueKey('home-activity-state-measured')),
        findsOneWidget,
      );
      expect(find.byKey(const Key('home-activity-pending')), findsNothing);
      expect(chart, findsOneWidget);
      expect(find.textContaining('Upload  0 KB/s'), findsOneWidget);
      expect(find.textContaining('Download  0 KB/s'), findsOneWidget);

      // A new online peer has no rate sample yet: history remains, current
      // readings become unknown, and the state is not labeled as measured zero.
      harness.api.snapshot = _snapshot(
        revision: 2,
        peers: [
          _peerJson(),
          _peerJson(
            nodeId: 'peer-new',
            deviceName: 'new-device',
            virtualIp: '10.20.0.14',
            state: 'idle',
            activePath: null,
          ),
        ],
      );
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.runAsync(harness.store.refresh);
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('home-activity-state-noSample')),
        findsOneWidget,
      );
      expect(find.text(strings.homeTrafficNoData), findsOneWidget);
      expect(chart, findsOneWidget);
      expect(find.textContaining('Upload  —'), findsOneWidget);

      final focus = tester.widget<Focus>(
        find.byKey(const Key('home-activity-focus')),
      );
      final focusNode = focus.focusNode!;
      focusNode.requestFocus();
      await tester.pump();
      // Expired data retains coordinates and focus, but suppresses current rates.
      harness.api.snapshot = DiagnosticsSnapshot.fromJson({
        ...harness.store.snapshot!.raw,
        'revision': 3,
        'captured_revision': 3,
        'peer_snapshot_stale': true,
      });
      await tester.runAsync(harness.store.refresh);
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('home-activity-state-stale')),
        findsOneWidget,
      );
      expect(find.text(strings.homeTrafficStale), findsOneWidget);
      expect(chart, findsOneWidget);
      expect(find.textContaining('Upload  —'), findsOneWidget);
      expect(
        tester
            .widget<Focus>(find.byKey(const Key('home-activity-focus')))
            .focusNode,
        same(focusNode),
      );
      expect(focusNode.hasFocus, isTrue);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('home-activity-hover')), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('traffic unavailable without samples is not measured zero', (
    tester,
  ) async {
    final snapshot = _snapshot(
      peers: [
        _peerJson(
          nodeId: 'peer-offline',
          online: false,
          state: 'closed',
          activePath: null,
        ),
      ],
    );
    final harness = (await tester.runAsync(
      () => _harness(tester, snapshot: snapshot),
    ))!;
    addTearDown(harness.dispose);
    await tester.runAsync(harness.store.refresh);
    await _pumpHome(tester, harness);
    final strings = AppStrings.fromCode('en');
    expect(
      find.byKey(const ValueKey('home-activity-state-unavailable')),
      findsOneWidget,
    );
    expect(
      find.text(strings.homeTrafficTemporarilyUnavailable),
      findsOneWidget,
    );
    expect(find.byKey(const Key('home-activity-plot')), findsNothing);
    expect(find.textContaining('Upload  0 KB/s'), findsNothing);
    expect(find.byKey(const Key('home-activity-pending')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'activity history clears on scope, generation, network and session resets',
    (tester) async {
      final directory = (await tester.runAsync(
        () => Directory.systemTemp.createTemp('ui-c-activity-reset-'),
      ))!;
      addTearDown(() => directory.deleteSync(recursive: true));
      final settings = SettingsStore(
        settingsFile: File('${directory.path}/settings.json'),
        tokenRepository: InMemorySecureTokenRepository(),
      );
      await tester.runAsync(settings.load);
      await tester.runAsync(
        () => settings.updateSettings(
          settings.settings.copyWith(
            controlServer: 'https://control.example',
            authToken: _token('member'),
            languageCode: 'en',
            deviceName: 'Work laptop',
          ),
        ),
      );
      final rooms = ParallelRooms(
        readSettings: () => settings.settings,
        runtimeFactory: _RoomRuntime.new,
        supported: true,
        refreshInterval: Duration.zero,
      );
      addTearDown(rooms.dispose);
      final status = _ScopedStatus(settings, rooms);
      addTearDown(status.dispose);
      status.primary = _snapshot(peers: [_peerJson()]);
      status.updatePrimary(status.primary);
      await _pumpDashboard(tester, settings: settings, store: status);
      final strings = AppStrings.fromCode('en');
      expect(
        _text(tester, const Key('home-current-network-title')),
        strings.homeMainNetwork,
      );
      final chart = find.byKey(const Key('home-activity-plot'));

      // Seed two measured points in the primary scope.
      status.seedSample(DateTime.utc(2026, 1, 1, 0, 0, 1));
      await tester.pumpAndSettle();
      expect(chart, findsOneWidget);

      // Scope reset: selecting another scope hides primary activity; returning
      // to primary must not reuse the old sample or history coordinates.
      final room = FriendRoom(
        id: _roomId(1),
        code: '00000001',
        name: 'Room 1',
        cidr: '10.21.1.0/24',
        ownerId: 'member',
        role: 'owner',
        locked: false,
      );
      final connected = await tester.runAsync(() => rooms.connect(room));
      expect(connected!.ok, isTrue);
      await tester.pumpAndSettle();
      expect(chart, findsNothing);
      await tester.tap(find.byKey(const Key('network-scope-picker')));
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('network-scope-option-primary')),
      );
      await tester.pumpAndSettle();
      expect(chart, findsNothing);
      expect(find.byKey(const Key('home-activity-hover')), findsNothing);
      status.seedSample(DateTime.utc(2026, 1, 1, 0, 0, 5));
      await tester.pumpAndSettle();
      expect(chart, findsOneWidget);

      await tester.tap(find.byKey(const Key('network-scope-picker')));
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(ValueKey('network-scope-option-room:${_roomId(1)}')),
      );
      await tester.pumpAndSettle();
      expect(chart, findsNothing);
      await tester.tap(find.byKey(const Key('network-scope-picker')));
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('network-scope-option-primary')),
      );
      await tester.pumpAndSettle();
      expect(chart, findsNothing);

      status.seedSample(DateTime.utc(2026, 1, 1, 0, 0, 8));
      await tester.pumpAndSettle();
      expect(chart, findsOneWidget);

      // Network generation reset clears retained coordinates.
      final nextGeneration = _snapshot(
        revision: 2,
        networkGeneration: 8,
        peers: [_peerJson()],
      );
      status.clearSamples();
      status.primary = nextGeneration;
      status.updatePrimary(nextGeneration);
      await tester.pumpAndSettle();
      expect(chart, findsNothing);
      expect(
        find.byKey(const ValueKey('home-activity-state-collecting')),
        findsOneWidget,
      );

      status.seedSample(DateTime.utc(2026, 1, 1, 0, 0, 10));
      await tester.pumpAndSettle();
      expect(chart, findsOneWidget);

      // Switching the primary network identity clears retained coordinates.
      final nextNetwork = _snapshot(
        networkId: 'other-network',
        revision: 3,
        networkGeneration: 9,
        peers: [_peerJson()],
      );
      status.clearSamples();
      status.primary = nextNetwork;
      status.updatePrimary(nextNetwork);
      await tester.pumpAndSettle();
      expect(chart, findsNothing);
      expect(
        find.byKey(const ValueKey('home-activity-state-collecting')),
        findsOneWidget,
      );

      status.seedSample(DateTime.utc(2026, 1, 1, 0, 0, 12));
      await tester.pumpAndSettle();
      expect(chart, findsOneWidget);

      // Session reset (same network snapshot object) also clears history.
      status.clearSamples();
      status.sessionRevisionValue += 1;
      status.updatePrimary(status.primary);
      await tester.pumpAndSettle();
      expect(chart, findsNothing);
      expect(
        find.byKey(const ValueKey('home-activity-state-collecting')),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    },
  );
}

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
  Future<DiagnosticsSnapshot> status() async {
    final room = plan.room.id == _roomId(1) ? 1 : 2;
    return _snapshot(
      networkId: plan.room.id,
      nodeId: 'room-$room-node',
      virtualIp: '10.21.$room.2',
      peers: [
        _peerJson(
          nodeId: 'shared-node',
          deviceName: 'Shared laptop',
          virtualIp: '10.21.$room.3',
          state: room == 1 ? 'relay' : 'idle',
          activePath: room == 1 ? 'relay' : null,
          relayConfirmed: room == 1,
        ),
      ],
    );
  }

  @override
  void close() {}
}

class _ScopedStatus extends StatusStore {
  _ScopedStatus(SettingsStore settings, ParallelRooms rooms)
    : super(
        settingsStore: settings,
        parallelRooms: rooms,
        diagnosticsApi: DiagnosticsApi(),
        enableEventPolling: false,
        enableFreshnessTimer: false,
      );

  DiagnosticsSnapshot? primary;
  int sessionRevisionValue = 0;
  int trafficRevision = 0;
  DateTime? sampledAt;
  DateTime? sampledFrom;
  Map<String, PeerTransferRate> rates = const {};

  void updatePrimary(DiagnosticsSnapshot? snapshot) {
    primary = snapshot;
    notifyListeners();
  }

  void seedSample(DateTime at) {
    sampledFrom = at.subtract(const Duration(seconds: 1));
    sampledAt = at;
    rates = {
      'peer-direct': PeerTransferRate(
        uploadBytesPerSecond: 1024,
        downloadBytesPerSecond: 2048,
      ),
    };
    trafficRevision += 1;
    notifyListeners();
  }

  void clearSamples() {
    sampledAt = null;
    sampledFrom = null;
    rates = const {};
    trafficRevision += 1;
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
  DiagnosticsSnapshot? get snapshot => primary;

  @override
  bool get healthReachable => primary != null;

  @override
  bool get daemonReachable => primary != null;
}
