import 'dart:convert';
import 'dart:io';
import 'dart:ui' show ImageByteFormat, PointerDeviceKind, Tristate;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:p2wlan_flutter_client/app/app_strings.dart';
import 'package:p2wlan_flutter_client/app/app_theme.dart';
import 'package:p2wlan_flutter_client/app/navigation_model.dart';
import 'package:p2wlan_flutter_client/app/navigation.dart';
import 'package:p2wlan_flutter_client/app/session_ui_state.dart';
import 'package:p2wlan_flutter_client/core/api/diagnostics_api.dart';
import 'package:p2wlan_flutter_client/core/api/control_api.dart';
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
import 'package:p2wlan_flutter_client/shared/widgets/traffic_history_scope.dart';
import 'package:p2wlan_flutter_client/features/dashboard/dashboard_page.dart';
import 'package:p2wlan_flutter_client/features/diagnostics/diagnostics_page.dart';
import 'package:p2wlan_flutter_client/features/nodes/nodes_page.dart';
import 'package:p2wlan_flutter_client/features/rooms/rooms_page.dart';
import 'package:p2wlan_flutter_client/shared/network_overview_presentation.dart';
import 'package:p2wlan_flutter_client/shared/widgets/app_nav_rail.dart';
import 'package:p2wlan_flutter_client/shared/widgets/desktop_sidebar.dart';
import 'package:p2wlan_flutter_client/shared/widgets/desktop_device_row.dart';

const _roomOne = 'room-00000000000000000000000000000001';
const _roomTwo = 'room-00000000000000000000000000000002';
final _token =
    'a.${base64Url.encode(utf8.encode(jsonEncode({'user_id': 'member'})))}.b';

FriendRoom _room(int number, {String? name}) => FriendRoom(
  id: 'room-${number.toString().padLeft(32, '0')}',
  code: '$number'.padLeft(8, '0'),
  name: name ?? 'Room $number',
  cidr: '10.21.$number.0/24',
  ownerId: 'member',
  role: 'owner',
  locked: false,
);

DiagnosticsSnapshot _snapshot(
  String networkId,
  int subnet, {
  bool stale = false,
  bool capturedMismatch = false,
  bool online = true,
  bool controlConnected = true,
  Map<String, dynamic>? stats,
}) => DiagnosticsSnapshot.fromJson({
  'network_id': networkId,
  'node_id': 'local',
  'virtual_ip': '10.21.$subnet.2',
  'process_id': 100 + subnet,
  'runtime_incarnation': 1,
  'network_generation': subnet,
  'revision': 8,
  'captured_revision': capturedMismatch ? 7 : 8,
  'peer_snapshot_stale': stale,
  'stats': ?stats,
  'health': {
    'status': 'healthy',
    'control_connected': controlConnected,
    'control_api_reachable': controlConnected,
    'device_lease_healthy': true,
  },
  'peers': [
    {
      'node_id': 'same-node',
      'device_name': 'Shared laptop',
      'virtual_ip': '10.21.$subnet.3',
      'online': online,
      'state': 'direct',
      'active_path': 'direct',
      'direct': {'latency_ms': 12, 'last_success_age_ms': 0},
    },
  ],
});

DiagnosticsSnapshot _historySnapshot(
  String networkId, {
  required int sent,
  required int received,
  required int revision,
}) => DiagnosticsSnapshot.fromJson({
  'network_id': networkId,
  'node_id': 'history-local',
  'virtual_ip': '10.22.0.2',
  'process_id': 501,
  'runtime_incarnation': 1,
  'network_generation': 1,
  'revision': revision,
  'captured_revision': revision,
  'stats': {'total_peers': 1},
  'health': {'status': 'healthy'},
  'peers': [
    {
      'node_id': 'history-peer',
      'device_name': 'History peer',
      'virtual_ip': '10.22.0.3',
      'online': true,
      'state': 'direct',
      'active_path': 'direct',
      'bytes_sent': sent,
      'bytes_received': received,
      'direct': {'latency_ms': 12, 'last_success_age_ms': 0},
    },
  ],
});

NetworkScopeSnapshot _historyScope(DiagnosticsSnapshot snapshot) =>
    NetworkScopeSnapshot(
      id: NetworkOverview.primaryScopeId,
      roomId: null,
      name: null,
      profileId: null,
      ownerRevision: 0,
      snapshot: snapshot,
      state: NetworkDisplayState.running,
      peers: snapshot.peers,
      transferRates: const {},
    );

Future<TrafficHistoryStore> _seededHistory(
  AppSettings settings, {
  required String primaryNetwork,
  required String settingsNetwork,
}) async {
  final history = TrafficHistoryStore(persistent: false);
  await history.load();
  void observe(String network, int sent, int received, int revision) {
    final snapshot = _historySnapshot(
      network,
      sent: sent,
      received: received,
      revision: revision,
    );
    history.observe(settings: settings, scopes: [_historyScope(snapshot)]);
  }

  for (final (network, bytes) in [
    (primaryNetwork, 8192),
    (settingsNetwork, 4096),
  ]) {
    observe(network, 100, 100, 1);
    observe(network, 100 + bytes, 100 + bytes, 2);
  }
  return history;
}

class _Runtime implements RoomRuntime {
  _Runtime(this.plan);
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
      _snapshot(plan.room.id, int.parse(plan.room.cidr.split('.')[2]));
  @override
  void close() {}
}

class _IsolatedDaemonController extends DaemonController {
  _IsolatedDaemonController() : super(diagnosticsApi: DiagnosticsApi());

  int stopCalls = 0;

  @override
  Future<DaemonCommandResult> start(
    AppSettings settings, {
    int? vpnSettingsRevision,
  }) async =>
      const DaemonCommandResult(ok: true, message: 'isolated fixture start');

  @override
  Future<DaemonCommandResult> startIfStopped(
    AppSettings settings, {
    int? vpnSettingsRevision,
    bool interactive = true,
    bool Function()? launchAllowed,
  }) async =>
      const DaemonCommandResult(ok: true, message: 'isolated fixture start');

  @override
  Future<DaemonCommandResult> stop(String diagnosticsUrl) async {
    stopCalls++;
    return const DaemonCommandResult(
      ok: true,
      message: 'isolated fixture stop',
      graceful: true,
    );
  }
}

class _Store extends StatusStore {
  _Store({
    required super.settingsStore,
    required super.parallelRooms,
    required this.isolatedDaemon,
  }) : super(
         diagnosticsApi: DiagnosticsApi(),
         daemonController: isolatedDaemon,
         enableEventPolling: false,
       );

  final _IsolatedDaemonController isolatedDaemon;
  DiagnosticsSnapshot? primary;
  var personalStarts = 0;

  @override
  bool get canStartPersonalNetwork => primary == null;

  @override
  String get primaryNetworkId => primary?.networkId ?? super.primaryNetworkId;

  @override
  Future<DaemonCommandResult> startPersonalNetwork({
    bool automatic = false,
  }) async {
    if (!canStartPersonalNetwork) {
      return const DaemonCommandResult(
        ok: false,
        message: 'Fixture primary active',
      );
    }
    personalStarts++;
    return const DaemonCommandResult(ok: true, message: '');
  }

  void replacePrimary(DiagnosticsSnapshot snapshot) {
    primary = snapshot;
    notifyListeners();
  }

  Map<String, PeerTransferRate> directionalRates = const {};
  var revision = 0;
  @override
  int get sessionRevision => revision;
  void nextSession() {
    revision++;
    notifyListeners();
  }

  @override
  DiagnosticsSnapshot? get snapshot => primary;
  @override
  bool get healthReachable => primary != null;
  @override
  bool get daemonReachable => primary != null;
  @override
  Map<String, PeerTransferRate> get peerDirectionalTransferRates =>
      directionalRates;
  @override
  Map<String, int> get peerTransferRatesBytesPerSecond => const {
    'same-node': 8192,
  };
}

class _PeerActionApi extends ControlApi {
  final renames = <(String, String)>[];
  final deletions = <String>[];
  VoidCallback? onDelete;
  @override
  Future<String> renameDevice({
    required String controlServer,
    required String authToken,
    required String deviceId,
    required String deviceName,
  }) async {
    renames.add((deviceId, deviceName));
    return deviceName;
  }

  @override
  Future<void> deleteDevice({
    required String controlServer,
    required String authToken,
    required String deviceId,
  }) async {
    deletions.add(deviceId);
    onDelete?.call();
  }
}

class _Harness {
  _Harness(this.directory, this.settings, this.store);
  final Directory directory;
  final SettingsStore settings;
  final _Store store;
  void dispose() {
    store.dispose();
    settings.dispose();
    directory.deleteSync(recursive: true);
  }
}

Future<_Harness> _harness({
  int rooms = 2,
  String Function(int)? nameFor,
}) async {
  final directory = await Directory.systemTemp.createTemp(
    'network-overview-test-',
  );
  final settings = SettingsStore(
    settingsFile: File('${directory.path}/settings.json'),
    tokenRepository: InMemorySecureTokenRepository(),
  );
  await settings.load();
  await settings.updateSettings(
    settings.settings.copyWith(
      controlServer: 'https://control.example',
      authToken: _token,
      languageCode: 'en',
      deviceName: 'Work laptop',
    ),
  );
  final manager = ParallelRooms(
    readSettings: () => settings.settings,
    runtimeFactory: _Runtime.new,
    supported: true,
    refreshInterval: Duration.zero,
  );
  final store = _Store(
    settingsStore: settings,
    parallelRooms: manager,
    isolatedDaemon: _IsolatedDaemonController(),
  );
  for (var index = 1; index <= rooms; index++) {
    expect(
      (await manager.connect(_room(index, name: nameFor?.call(index)))).ok,
      isTrue,
    );
  }
  return _Harness(directory, settings, store);
}

Widget _app(
  Widget child, {
  double textScale = 1,
  String language = 'en',
  bool reduceMotion = false,
}) => AppStringsScope(
  strings: AppStrings.fromCode(language),
  child: MaterialApp(
    theme: AppTheme.lightTheme,
    home: Scaffold(
      body: Builder(
        builder: (context) => MediaQuery(
          data: MediaQuery.of(context).copyWith(
            textScaler: TextScaler.linear(textScale),
            disableAnimations: reduceMotion,
          ),
          child: child,
        ),
      ),
    ),
  ),
);

void main() {
  String? trafficText(WidgetTester tester, String key) =>
      tester.widget<Text>(find.byKey(ValueKey(key))).data;

  testWidgets(
    'desktop sort paints hover and keyboard focus on its visible surface',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(1440, 860));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final harness = (await tester.runAsync(() => _harness(rooms: 1)))!;
      addTearDown(harness.dispose);
      final root = GlobalKey();
      await tester.pumpWidget(
        RepaintBoundary(
          key: root,
          child: _app(
            NodesPage(
              settingsStore: harness.settings,
              statusStore: harness.store,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final sort = find.byKey(const Key('nodes-sort-button'));
      final initialBounds = tester.getRect(sort);
      final boundary =
          root.currentContext!.findRenderObject()! as RenderRepaintBoundary;

      Future<List<int>> pixel(
        Offset local,
      ) async => (await tester.runAsync(() async {
        final point = boundary.globalToLocal(local);
        final image = await boundary.toImage();
        try {
          final bytes = (await image.toByteData(
            format: ImageByteFormat.rawRgba,
          ))!;
          final index = (point.dy.floor() * image.width + point.dx.floor()) * 4;
          return List.generate(4, (offset) => bytes.getUint8(index + offset));
        } finally {
          image.dispose();
        }
      }))!;
      final center = Offset(initialBounds.left + 6, initialBounds.center.dy);
      final edge = Offset(initialBounds.left + 1, initialBounds.center.dy);
      final outside = Offset(initialBounds.left - 2, initialBounds.center.dy);
      final rest = await pixel(center);
      final edgeRest = await pixel(edge);
      final outsideRest = await pixel(outside);

      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: const Offset(2, 2));
      await mouse.moveTo(tester.getCenter(sort));
      await tester.pumpAndSettle();
      expect(
        await pixel(center),
        isNot(rest),
        reason: 'hover paint must sit above the button fill',
      );
      expect(await pixel(outside), outsideRest);
      await mouse.removePointer();
      await tester.pumpAndSettle();
      expect(await pixel(center), rest);

      final label = find
          .descendant(of: sort, matching: find.byType(Text))
          .first;
      final focus = Focus.of(tester.element(label));
      for (int i = 0; i < 20 && !focus.hasFocus; i++) {
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pump();
      }
      await tester.pumpAndSettle();
      expect(focus.hasFocus, isTrue);
      expect(await pixel(edge), isNot(edgeRest));
      expect(await pixel(outside), outsideRest);
      expect(tester.getRect(sort), initialBounds);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('nodes-sort-latency')), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('nodes-sort-latency')), findsNothing);
      expect(focus.hasFocus, isTrue);
      expect(tester.takeException(), isNull);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.macOS),
  );

  testWidgets(
    'network scope menu paints every option on the first reduced-motion frame',
    (tester) async {
      final harness = (await tester.runAsync(() => _harness(rooms: 2)))!;
      addTearDown(harness.dispose);
      for (final reduced in [false, true]) {
        await tester.pumpWidget(
          _app(
            NodesPage(
              settingsStore: harness.settings,
              statusStore: harness.store,
            ),
            reduceMotion: reduced,
          ),
        );
        await tester.pumpAndSettle();
        final picker = find.byKey(const Key('network-scope-picker'));
        await tester.tap(picker);
        // No elapsed time: pumpAndSettle would conceal a default popup fade.
        await tester.pump();
        final last = find.widgetWithText(
          CheckedPopupMenuItem<String>,
          'Room 2',
        );
        expect(last, findsOneWidget);
        final layers = tester
            .widgetList<FadeTransition>(
              find.ancestor(of: last, matching: find.byType(FadeTransition)),
            )
            .toList();
        expect(layers, isNotEmpty);
        final dimmed = layers.any((layer) => layer.opacity.value < 1);
        expect(dimmed, !reduced);
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        expect(last, findsNothing);
        expect(tester.takeException(), isNull);
      }
    },
  );

  for (final mobile in [false, true]) {
    testWidgets(
      'devices lead the first screen with six rooms mobile=$mobile',
      (tester) async {
        final size = mobile ? const Size(390, 844) : const Size(800, 628);
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        await tester.binding.setSurfaceSize(size);
        addTearDown(() => tester.binding.setSurfaceSize(null));
        final harness = (await tester.runAsync(() => _harness(rooms: 6)))!;
        addTearDown(harness.dispose);
        await tester.pumpWidget(
          _app(
            P2WlanShell(
              settingsStore: harness.settings,
              statusStore: harness.store,
              capabilities: PlatformCapabilities.fromPlatform(
                mobile ? 'android' : 'macos',
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(
          mobile
              ? find.descendant(
                  of: find.byType(NavigationBar),
                  matching: find.text(AppStrings.fromCode('en').devices),
                )
              : find.byKey(const ValueKey('sidebar-devices')),
        );
        await tester.pumpAndSettle();
        final peers = NetworkOverview.read(harness.store).peers;
        expect(
          find.byKey(const Key('network-scope-picker')).hitTestable(),
          findsOneWidget,
        );
        for (final peer in peers.take(mobile ? 2 : 3)) {
          final row = find.byKey(Key('node-row-${peer.identity}'));
          expect(row.hitTestable(), findsOneWidget);
          expect(
            tester.getRect(row).bottom,
            lessThan(size.height - (mobile ? 64 : 0)),
            reason:
                'Room summaries must not push devices below the first screen',
          );
        }
        expect(
          find.byKey(Key('nodes-network-scope-room:$_roomOne')),
          findsNothing,
        );
        final disclosure = find.byKey(const Key('nodes-scopes-toggle'));
        await tester.tap(disclosure);
        await tester.pumpAndSettle();
        expect(
          find.byKey(Key('nodes-network-scope-room:$_roomOne')),
          findsOneWidget,
        );
        await tester.tap(disclosure);
        await tester.pumpAndSettle();
        expect(
          find.byKey(Key('nodes-network-scope-room:$_roomOne')),
          findsNothing,
        );
        expect(tester.takeException(), isNull);
      },
      variant: TargetPlatformVariant.only(
        mobile ? TargetPlatform.android : TargetPlatform.macOS,
      ),
    );
  }

  testWidgets('collapsed device scope summary keeps connection transitions', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    try {
      final harness = (await tester.runAsync(_harness))!;
      addTearDown(harness.dispose);
      harness.store.parallelRooms.session(_roomOne)!.phase =
          RoomConnectionPhase.starting;
      harness.store.parallelRooms.session(_roomTwo)!.phase =
          RoomConnectionPhase.stopping;
      await tester.pumpWidget(
        _app(
          NodesPage(
            settingsStore: harness.settings,
            statusStore: harness.store,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        find.text('2 rooms · 1 connecting · 1 disconnecting'),
        findsOneWidget,
      );
      expect(
        find.byKey(const Key('nodes-network-scope-room:$_roomOne')),
        findsNothing,
      );
      final toggle = find.byKey(const Key('nodes-scopes-toggle'));
      expect(
        tester
            .getSemantics(toggle)
            .getSemanticsData()
            .flagsCollection
            .isExpanded,
        Tristate.isFalse,
      );
      await tester.tap(toggle);
      await tester.pumpAndSettle();
      expect(
        tester
            .getSemantics(toggle)
            .getSemanticsData()
            .flagsCollection
            .isExpanded,
        Tristate.isTrue,
      );
      for (final state in [
        (_roomOne, 'Connecting'),
        (_roomTwo, 'Disconnecting'),
      ]) {
        expect(
          find.descendant(
            of: find.byKey(Key('nodes-network-scope-room:${state.$1}')),
            matching: find.textContaining(state.$2),
          ),
          findsOneWidget,
        );
      }
      expect(tester.takeException(), isNull);
    } finally {
      semantics.dispose();
    }
  });

  testWidgets(
    'shell restores scope, search, filter, sort and scroll without keeping pages alive',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(1280, 500));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final harness = (await tester.runAsync(_harness))!;
      addTearDown(harness.dispose);
      final raw = Map<String, dynamic>.from(_snapshot('personal', 9).raw);
      final template = Map<String, dynamic>.from(
        (raw['peers'] as List).single as Map,
      );
      raw['peers'] = [
        for (var i = 0; i < 20; i++)
          {
            ...template,
            'node_id': 'peer-$i',
            'device_name': 'Shared laptop $i',
          },
      ];
      harness.store.primary = DiagnosticsSnapshot.fromJson(raw);
      final roomRaw = Map<String, dynamic>.from(_snapshot(_roomOne, 1).raw);
      final roomPeer = Map<String, dynamic>.from(
        (roomRaw['peers'] as List).single as Map,
      );
      roomRaw['peers'] = [
        for (var i = 0; i < 20; i++)
          {
            ...roomPeer,
            'node_id': 'room-peer-$i',
            'device_name': 'Shared laptop $i',
          },
      ];
      harness.store.parallelRooms.session(_roomOne)!.snapshot =
          DiagnosticsSnapshot.fromJson(roomRaw);
      // The compact home can fit a single device row in a 500px-tall window;
      // keep Room 2 scrollable so this test continues to exercise real offset
      // restoration rather than an overscroll snapshot.
      final roomTwoRaw = Map<String, dynamic>.from(_snapshot(_roomTwo, 2).raw);
      final roomTwoPeer = Map<String, dynamic>.from(
        (roomTwoRaw['peers'] as List).single as Map,
      );
      roomTwoRaw['peers'] = [
        roomTwoPeer,
        for (var i = 0; i < 4; i++)
          {
            ...roomTwoPeer,
            'node_id': 'room-two-peer-$i',
            'device_name': 'Shared room laptop $i',
            'virtual_ip': '10.21.2.${10 + i}',
          },
      ];
      roomTwoRaw['stats'] = {
        ...(roomTwoRaw['stats'] as Map<String, dynamic>? ?? const {}),
        'total_peers': 5,
      };
      harness.store.parallelRooms.session(_roomTwo)!.snapshot =
          DiagnosticsSnapshot.fromJson(roomTwoRaw);
      await tester.pumpWidget(
        _app(
          P2WlanShell(
            settingsStore: harness.settings,
            statusStore: harness.store,
          ),
        ),
      );
      await tester.pumpAndSettle();
      Future<void> selectScope(String name) async {
        final picker = find.byKey(const Key('network-scope-picker'));
        await tester.ensureVisible(picker);
        await tester.tap(picker);
        await tester.pumpAndSettle();
        await tester.tap(
          find.widgetWithText(CheckedPopupMenuItem<String>, name),
        );
        await tester.pumpAndSettle();
      }

      Future<void> selectPage(P2WlanSection section) async {
        tester
            .widget<DesktopSidebar>(find.byType(DesktopSidebar))
            .onSelect(section);
        await tester.pumpAndSettle();
      }

      await selectScope('Room 2');
      final oldHomeState = tester.state(find.byType(DashboardPage));
      final homeState = tester
          .widget<DashboardPage>(find.byType(DashboardPage))
          .uiState!;
      final homeList = find
          .descendant(
            of: find.byType(DashboardPage),
            matching: find.byType(ListView),
          )
          .first;
      await tester.drag(homeList, const Offset(0, -180));
      await tester.pumpAndSettle();
      final homeOffset = homeState.scrollOffset;
      expect(homeOffset, greaterThan(0));
      await selectPage(P2WlanSection.devices);
      expect(find.byType(DashboardPage), findsNothing);
      await selectScope('Room 1');
      final search = find.byKey(const Key('nodes-search-field'));
      await tester.enterText(search, 'Shared');
      final online = find.byKey(const Key('nodes-filter-online'));
      await tester.ensureVisible(online);
      await tester.tap(online);
      await tester.pumpAndSettle();
      final sort = find.byKey(const Key('nodes-sort-button'));
      await tester.ensureVisible(sort);
      await tester.tap(sort);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('nodes-sort-latency')));
      await tester.pumpAndSettle();
      final deviceState = tester
          .widget<NodesPage>(find.byType(NodesPage))
          .uiState!;
      final deviceList = find
          .descendant(
            of: find.byType(NodesPage),
            matching: find.byType(CustomScrollView),
          )
          .first;
      await tester.drag(deviceList, const Offset(0, -180));
      await tester.pumpAndSettle();
      final deviceOffset = deviceState.scrollOffset;
      expect(deviceOffset, greaterThan(0));
      await selectPage(P2WlanSection.home);
      expect(find.byType(NodesPage), findsNothing);
      expect(
        tester.state(find.byType(DashboardPage)),
        isNot(same(oldHomeState)),
      );
      expect(
        tester
            .widget<DashboardPage>(find.byType(DashboardPage))
            .uiState!
            .scopeId,
        'room:$_roomTwo',
      );
      final restoredList = tester.widget<ListView>(
        find
            .descendant(
              of: find.byType(DashboardPage),
              matching: find.byType(ListView),
            )
            .first,
      );
      expect(restoredList.controller!.offset, closeTo(homeOffset, 1));
      final home = tester.widget<DashboardPage>(find.byType(DashboardPage));
      home.onOpenRoomDevice!(_roomTwo, 'same-node');
      await tester.pumpAndSettle();
      expect(find.byType(RoomsPage, skipOffstage: false), findsNothing);
      final detail = find.byType(DeviceDetailsDialog);
      expect(
        find.descendant(of: detail, matching: find.text('Room 2')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: detail, matching: find.text('10.21.2.3')),
        findsWidgets,
      );
      await tester.tap(find.byKey(const Key('nodes-detail-close')));
      await tester.pumpAndSettle();
      expect(find.byType(DashboardPage), findsOneWidget);
      expect(restoredList.controller!.offset, closeTo(homeOffset, 1));
      expect(
        tester
            .widget<DashboardPage>(find.byType(DashboardPage))
            .uiState!
            .scopeId,
        'room:$_roomTwo',
      );
      await selectPage(P2WlanSection.devices);
      expect(deviceState.scopeId, 'room:$_roomOne');
      expect(deviceState.filter, 'online');
      expect(deviceState.sort, 'latency');
      final restoredDevices = tester.widget<CustomScrollView>(
        find
            .descendant(
              of: find.byType(NodesPage),
              matching: find.byType(CustomScrollView),
            )
            .first,
      );
      expect(restoredDevices.controller!.offset, closeTo(deviceOffset, 1));
      // The lazy list may recreate the search field only after scrolling back.
      restoredDevices.controller!.jumpTo(0);
      await tester.pumpAndSettle();
      expect(tester.widget<TextField>(search).controller!.text, 'Shared');
      tester.widget<NodesPage>(find.byType(NodesPage)).onOpenRoomDevice!(
        _roomOne,
        'room-peer-1',
      );
      await tester.pumpAndSettle();
      tester.widget<RoomsPage>(find.byType(RoomsPage)).onDeviceDetailsClosed!();
      await tester.pumpAndSettle();
      expect(find.byType(NodesPage), findsOneWidget);
      expect(
        tester.widget<NodesPage>(find.byType(NodesPage)).uiState!.scopeId,
        'room:$_roomOne',
      );
      expect(tester.widget<TextField>(search).controller!.text, 'Shared');
      harness.store.nextSession();
      await tester.pumpAndSettle();
      final cleared = tester.widget<NodesPage>(find.byType(NodesPage)).uiState!;
      expect(cleared, isNot(same(deviceState)));
      expect(cleared.scopeId, isNull);
      expect(cleared.query, isEmpty);
      expect(cleared.filter, 'all');
      expect(cleared.sort, 'recommended');
      expect(cleared.scrollOffset, 0);
      await tester.enterText(search, 'Previous owner');
      final replacement = (await tester.runAsync(() => _harness(rooms: 0)))!;
      addTearDown(replacement.dispose);
      replacement.store.revision = harness.store.revision;
      await tester.pumpWidget(
        _app(
          P2WlanShell(
            settingsStore: replacement.settings,
            statusStore: replacement.store,
          ),
        ),
      );
      await tester.pumpAndSettle();
      final nextOwner = tester
          .widget<NodesPage>(find.byType(NodesPage))
          .uiState!;
      expect(nextOwner, isNot(same(cleared)));
      expect(nextOwner.query, isEmpty);
      expect(nextOwner.scopeId, isNull);
      expect(cleared.query, 'Previous owner');
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'mixed room overview names the issue and opens recovery for that room',
    (tester) async {
      final harness = (await tester.runAsync(_harness))!;
      addTearDown(harness.dispose);
      final failed = harness.store.parallelRooms.session(_roomTwo)!;
      failed.phase = RoomConnectionPhase.failed;
      failed.snapshot = null;
      failed.message = 'System route permission was denied';
      String? openedRoom;
      await tester.pumpWidget(
        _app(
          DashboardPage(
            settingsStore: harness.settings,
            statusStore: harness.store,
            onOpenRooms: () {},
            onOpenRoom: (id) => openedRoom = id,
          ),
        ),
      );
      final status = networkOverviewStatus(
        AppStrings.fromCode('en'),
        NetworkOverview.read(harness.store),
      );
      expect(status.$2, '1 room healthy, 1 needs attention');
      expect(find.text('1 network needs attention'), findsOneWidget);
      expect(
        find.textContaining('Room 2: System route permission was denied'),
        findsOneWidget,
      );
      expect(find.byType(FilledButton), findsOneWidget);
      final action = find.byKey(const Key('home-resolve-room-issue'));
      await tester.ensureVisible(action);
      await tester.tap(action);
      expect(openedRoom, _roomTwo);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'connected relay historical selection error is not the room issue reason',
    (tester) async {
      final harness = (await tester.runAsync(() => _harness(rooms: 1)))!;
      addTearDown(harness.dispose);
      final session = harness.store.parallelRooms.session(_roomOne)!;
      final raw =
          jsonDecode(jsonEncode(session.snapshot!.raw)) as Map<String, dynamic>;
      raw['relay_connected'] = true;
      raw['relay_selection'] = {
        'selected_region': 'cn-east',
        'selected_endpoint': '203.0.113.10:18081',
        'selected_connect_latency_ms': 38,
        'last_error': 'historical relay reconnect failure',
      };
      final health = Map<String, dynamic>.from(
        raw['health'] as Map<String, dynamic>,
      );
      health['status'] = 'degraded';
      raw['health'] = health;
      session.snapshot = DiagnosticsSnapshot.fromJson(raw);

      await tester.pumpWidget(
        _app(
          DashboardPage(
            settingsStore: harness.settings,
            statusStore: harness.store,
          ),
        ),
      );
      final strings = AppStrings.fromCode('en');
      expect(find.byKey(const Key('home-room-issue')), findsOneWidget);
      expect(
        find.textContaining(strings.issueServiceStatusDetail),
        findsOneWidget,
      );
      expect(find.textContaining(strings.issueRelayDetail), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'connected rooms with no online peers invite devices and hide technical health reasons',
    (tester) async {
      final harness = (await tester.runAsync(_harness))!;
      addTearDown(harness.dispose);
      for (final session in harness.store.parallelRooms.sessions.values) {
        final raw = Map<String, dynamic>.from(session.snapshot!.raw);
        raw['peers'] = <Object>[];
        session.snapshot = DiagnosticsSnapshot.fromJson(raw);
      }
      Widget home() => _app(
        DashboardPage(
          settingsStore: harness.settings,
          statusStore: harness.store,
          onOpenRooms: () {},
          onOpenRoom: (_) {},
        ),
      );
      await tester.pumpWidget(home());
      expect(find.text('Choose a room to invite'), findsOneWidget);
      expect(find.text('Connect a room'), findsNothing);
      final room = harness.store.parallelRooms.session(_roomTwo)!;
      final raw = Map<String, dynamic>.from(room.snapshot!.raw);
      raw['health'] = {
        'status': 'degraded',
        'control_connected': true,
        'reason': 'internal_path_epoch_mismatch',
      };
      room.snapshot = DiagnosticsSnapshot.fromJson(raw);
      await tester.pumpWidget(home());
      expect(find.textContaining('internal_path_epoch_mismatch'), findsNothing);
      expect(
        find.textContaining('The P2WLAN service reported an abnormal status.'),
        findsWidgets,
      );
      expect(find.byType(FilledButton), findsOneWidget);
    },
  );

  testWidgets('remote management Home View devices action opens Devices', (
    tester,
  ) async {
    final harness = (await tester.runAsync(_harness))!;
    addTearDown(harness.dispose);
    var devices = 0;
    var rooms = 0;
    await tester.pumpWidget(
      _app(
        DashboardPage(
          settingsStore: harness.settings,
          statusStore: harness.store,
          capabilities: PlatformCapabilities.fromPlatform('ios'),
          onOpenDevices: () => devices++,
          onOpenRooms: () => rooms++,
        ),
      ),
    );
    await tester.tap(find.byKey(const Key('mobile-home-open-devices')));
    expect(devices, 1);
    expect(rooms, 0);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'home and devices pass both room and node identity to the room detail',
    (tester) async {
      final harness = (await tester.runAsync(_harness))!;
      addTearDown(harness.dispose);
      final opened = <(String, String)>[];
      for (final isHome in [true, false]) {
        await tester.pumpWidget(
          _app(
            isHome
                ? DashboardPage(
                    settingsStore: harness.settings,
                    statusStore: harness.store,
                    onOpenRoomDevice: (room, node) => opened.add((room, node)),
                  )
                : NodesPage(
                    settingsStore: harness.settings,
                    statusStore: harness.store,
                    onOpenRoomDevice: (room, node) => opened.add((room, node)),
                  ),
          ),
        );
        final item = NetworkOverview.read(harness.store).peers.last;
        final row = find.byKey(
          Key('${isHome ? 'home-device-row' : 'node-row'}-${item.identity}'),
        );
        await tester.ensureVisible(row);
        await tester.pumpAndSettle();
        await tester.tap(row);
        await tester.pump();
        expect(opened.last, (_roomTwo, 'same-node'));
        expect(tester.takeException(), isNull);
      }
    },
  );

  testWidgets(
    'Home peer quick double activation opens one detail at the reported Mac width',
    (tester) async {
      tester.view.physicalSize = const Size(893, 566);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final harness = (await tester.runAsync(() => _harness(rooms: 0)))!;
      addTearDown(harness.dispose);
      harness.store.primary = _snapshot(defaultNetworkId, 9);
      await tester.pumpWidget(
        _app(
          P2WlanShell(
            settingsStore: harness.settings,
            statusStore: harness.store,
            capabilities: PlatformCapabilities.fromPlatform('macos'),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final home = find.byType(DashboardPage);
      final state = tester.state(home);
      final page = tester.widget<DashboardPage>(home);
      final peer = harness.store.snapshot!.peers.single;
      page.onOpenPeer!(peer);
      page.onOpenPeer!(peer);
      await tester.pumpAndSettle();
      expect(find.byType(Dialog), findsOneWidget);
      expect(find.byType(NodesPage, skipOffstage: false), findsNothing);
      expect(tester.state(home), same(state));
      expect(
        find.byKey(const Key('node-detail-speedtest-same-node')),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const Key('nodes-detail-close')));
      await tester.pumpAndSettle();
      expect(find.byType(Dialog), findsNothing);
      expect(tester.state(home), same(state));
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'standalone detail refuses a rename after the selected runtime is replaced',
    (tester) async {
      tester.view.physicalSize = const Size(893, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final harness = (await tester.runAsync(() => _harness(rooms: 0)))!;
      addTearDown(harness.dispose);
      harness.store.primary = _snapshot(defaultNetworkId, 9);
      final api = _PeerActionApi();
      addTearDown(api.close);
      await tester.pumpWidget(
        _app(
          Builder(
            builder: (context) => TextButton(
              onPressed: () => showNetworkPeerDetails(
                context,
                settingsStore: harness.settings,
                statusStore: harness.store,
                selection: NetworkOverview.read(harness.store).peers.single,
                mobile: false,
                controlApi: api,
              ),
              child: const Text('Open detail'),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Open detail'));
      await tester.pumpAndSettle();
      final strings = AppStrings.fromCode('en');
      final rename = find.text(strings.renameDevice);
      await tester.ensureVisible(rename);
      await tester.tap(rename);
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'New label');
      harness.store.replacePrimary(_snapshot(defaultNetworkId, 10));
      await tester.pumpAndSettle();
      await tester.tap(find.text(strings.save));
      await tester.pumpAndSettle();
      expect(api.renames, isEmpty);
      expect(find.text(strings.deviceUnavailableBody), findsOneWidget);
      await tester.tap(find.byKey(const Key('nodes-detail-close')));
      await tester.pumpAndSettle();
      expect(find.text('Open detail'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  for (final mobile in [false, true]) {
    testWidgets(
      'standalone detail removes only the selected device and dismisses its route mobile=$mobile',
      (tester) async {
        tester.view.physicalSize = mobile
            ? const Size(390, 844)
            : const Size(893, 800);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        final harness = (await tester.runAsync(() => _harness(rooms: 0)))!;
        addTearDown(harness.dispose);
        harness.store.primary = _snapshot(defaultNetworkId, 9);
        final api = _PeerActionApi();
        addTearDown(api.close);
        api.onDelete = () {
          final raw = Map<String, dynamic>.from(harness.store.primary!.raw)
            ..['peers'] = <Object>[];
          harness.store.replacePrimary(DiagnosticsSnapshot.fromJson(raw));
        };
        await tester.pumpWidget(
          _app(
            Builder(
              builder: (context) => TextButton(
                onPressed: () => showNetworkPeerDetails(
                  context,
                  settingsStore: harness.settings,
                  statusStore: harness.store,
                  selection: NetworkOverview.read(harness.store).peers.single,
                  mobile: mobile,
                  controlApi: api,
                ),
                child: const Text('Open detail'),
              ),
            ),
          ),
        );
        await tester.tap(find.text('Open detail'));
        await tester.pumpAndSettle();
        final strings = AppStrings.fromCode('en');
        final remove = find.text(strings.removeDevice);
        await tester.ensureVisible(remove);
        await tester.pumpAndSettle();
        await tester.tap(remove);
        await tester.pumpAndSettle();
        await tester.tap(
          find.widgetWithText(FilledButton, strings.removeDevice),
        );
        await tester.pumpAndSettle();
        expect(api.deletions, ['same-node']);
        expect(find.byType(DeviceDetailsDialog), findsNothing);
        expect(find.byKey(const Key('nodes-mobile-detail')), findsNothing);
        expect(find.text('Open detail').hitTestable(), findsOneWidget);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }

  for (final mobile in [false, true]) {
    testWidgets(
      'Home opens exact room peer without visiting Rooms or Devices mobile=$mobile',
      (tester) async {
        final size = mobile ? const Size(390, 844) : const Size(820, 700);
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        final harness = (await tester.runAsync(_harness))!;
        addTearDown(harness.dispose);
        await tester.pumpWidget(
          _app(
            P2WlanShell(
              settingsStore: harness.settings,
              statusStore: harness.store,
              capabilities: PlatformCapabilities.fromPlatform(
                mobile ? 'android' : 'macos',
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final home = tester.state(find.byType(DashboardPage));
        final selection = NetworkOverview.read(harness.store).peers.last;
        final row = find.byKey(Key('home-device-row-${selection.identity}'));
        await tester.ensureVisible(row);
        await tester.pumpAndSettle();
        await tester.tap(row);
        await tester.pumpAndSettle();
        final detail = find.byType(DeviceDetailsDialog);
        expect(detail, findsOneWidget);
        expect(find.byType(NodesPage, skipOffstage: false), findsNothing);
        expect(find.byType(RoomsPage, skipOffstage: false), findsNothing);
        expect(
          find.descendant(of: detail, matching: find.text('10.21.2.3')),
          findsWidgets,
        );
        expect(
          find.descendant(of: detail, matching: find.text('10.21.1.3')),
          findsNothing,
        );
        expect(
          find.descendant(of: detail, matching: find.text('Room 2')),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: detail,
            matching: find.text(AppStrings.fromCode('en').renameDevice),
          ),
          findsNothing,
        );
        await tester.tap(find.byKey(const Key('nodes-detail-close')));
        await tester.pumpAndSettle();
        expect(tester.state(find.byType(DashboardPage)), same(home));
        await tester.ensureVisible(row);
        await tester.tap(row);
        await tester.pumpAndSettle();
        harness.store.nextSession();
        await tester.pumpAndSettle();
        expect(
          find.descendant(of: detail, matching: find.text('10.21.2.3')),
          findsNothing,
        );
        expect(
          find.text(AppStrings.fromCode('en').deviceUnavailableBody),
          findsOneWidget,
        );
        await tester.tap(find.byKey(const Key('nodes-detail-close')));
        await tester.pumpAndSettle();
        // Account/session changes intentionally replace the Home state.
        expect(find.byType(DashboardPage), findsOneWidget);
        expect(find.byType(NodesPage, skipOffstage: false), findsNothing);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }

  testWidgets(
    'home traffic deduplicates a room across owners and limits selected scope',
    (tester) async {
      final harness = (await tester.runAsync(_harness))!;
      addTearDown(harness.dispose);
      harness.store.primary = _snapshot(
        _roomOne,
        1,
        stats: {'total_bytes_sent': 1024, 'total_bytes_received': 2048},
      );
      harness.store.parallelRooms.session(_roomOne)!.snapshot = _snapshot(
        _roomOne,
        1,
        stats: {'total_bytes_sent': 8192, 'total_bytes_received': 16384},
      );
      harness.store.parallelRooms.session(_roomTwo)!.snapshot = _snapshot(
        _roomTwo,
        2,
        stats: {'total_bytes_sent': 4096, 'total_bytes_received': 8192},
      );
      await tester.pumpWidget(
        _app(
          DashboardPage(
            settingsStore: harness.settings,
            statusStore: harness.store,
          ),
        ),
      );
      expect(trafficText(tester, 'home-traffic-current-upload'), '5.0 KB');
      expect(trafficText(tester, 'home-traffic-current-download'), '10.0 KB');
      expect(trafficText(tester, 'home-traffic-current-total'), '15.0 KB');

      final details = find.byKey(const Key('home-traffic-details'));
      await tester.ensureVisible(details);
      await tester.pumpAndSettle();
      await tester.tap(details);
      await tester.pumpAndSettle();
      expect(trafficText(tester, 'traffic-detail-current-total'), '15.0 KB');
      expect(trafficText(tester, 'traffic-network-primary-total'), '3.0 KB');
      expect(
        find.byKey(const ValueKey('traffic-network-room:$_roomOne-total')),
        findsNothing,
      );
      expect(
        trafficText(tester, 'traffic-network-room:$_roomTwo-total'),
        '12.0 KB',
      );
      await tester.tap(find.byTooltip('Close'));
      await tester.pumpAndSettle();
      final picker = find.byKey(const Key('network-scope-picker'));
      await tester.ensureVisible(picker);
      await tester.pumpAndSettle();
      await tester.tap(picker);
      await tester.pumpAndSettle();
      await tester.tap(
        find.widgetWithText(CheckedPopupMenuItem<String>, 'Room 2'),
      );
      await tester.pumpAndSettle();
      expect(trafficText(tester, 'home-traffic-current-upload'), '4.0 KB');
      expect(trafficText(tester, 'home-traffic-current-download'), '8.0 KB');
      expect(trafficText(tester, 'home-traffic-current-total'), '12.0 KB');
      await tester.ensureVisible(details);
      await tester.pumpAndSettle();
      await tester.tap(details);
      await tester.pumpAndSettle();
      expect(trafficText(tester, 'traffic-detail-current-total'), '12.0 KB');
      expect(
        find.byKey(const ValueKey('traffic-network-primary-total')),
        findsNothing,
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'selected primary traffic history uses the runtime network, not settings network',
    (tester) async {
      final harness = (await tester.runAsync(_harness))!;
      addTearDown(harness.dispose);
      const runtimeNetwork = 'runtime-primary-network';
      const settingsNetwork = 'settings-primary-network';
      await tester.runAsync(
        () => harness.settings.updateSettings(
          harness.settings.settings.copyWith(networkId: settingsNetwork),
        ),
      );
      harness.store.primary = _snapshot(runtimeNetwork, 9);
      final history = await tester.runAsync(
        () => _seededHistory(
          harness.settings.settings,
          primaryNetwork: runtimeNetwork,
          settingsNetwork: settingsNetwork,
        ),
      );
      addTearDown(history!.dispose);
      await tester.pumpWidget(
        _app(
          TrafficHistoryScope(
            store: history,
            settings: harness.settings.settings,
            onRefresh: () {},
            child: DashboardPage(
              settingsStore: harness.settings,
              statusStore: harness.store,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final picker = find.byKey(const Key('network-scope-picker'));
      await tester.ensureVisible(picker);
      await tester.pumpAndSettle();
      await tester.tap(picker);
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('network-scope-option-primary')),
      );
      await tester.pumpAndSettle();
      final saved = tester
          .widget<Text>(find.byKey(const Key('home-traffic-history-total')))
          .data;
      expect(saved, contains('16.0 KB'));
      expect(
        saved,
        isNot(contains('8.0 KB')),
        reason:
            'primary history must not borrow the different settings network',
      );
      expect(tester.takeException(), isNull);
    },
  );

  for (final missing in ['upload', 'download', 'both']) {
    testWidgets('home traffic leaves missing $missing scope counters unknown', (
      tester,
    ) async {
      final harness = (await tester.runAsync(_harness))!;
      addTearDown(harness.dispose);
      harness.store.parallelRooms.session(_roomOne)!.snapshot = _snapshot(
        _roomOne,
        1,
        stats: {'total_bytes_sent': 1024, 'total_bytes_received': 2048},
      );
      harness.store.parallelRooms.session(_roomTwo)!.snapshot = _snapshot(
        _roomTwo,
        2,
        stats: missing == 'both'
            ? null
            : {
                if (missing != 'upload') 'total_bytes_sent': 4096,
                if (missing != 'download') 'total_bytes_received': 4096,
              },
      );
      await tester.pumpWidget(
        _app(
          DashboardPage(
            settingsStore: harness.settings,
            statusStore: harness.store,
          ),
        ),
      );
      expect(
        trafficText(tester, 'home-traffic-current-upload'),
        missing == 'download' ? '5.0 KB' : '—',
      );
      expect(
        trafficText(tester, 'home-traffic-current-download'),
        missing == 'upload' ? '6.0 KB' : '—',
      );
      expect(trafficText(tester, 'home-traffic-current-total'), '—');
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets(
    'home traffic details never borrow primary rates for parallel same-node peers',
    (tester) async {
      final harness = (await tester.runAsync(_harness))!;
      addTearDown(harness.dispose);
      harness.store.primary = _snapshot(harness.settings.settings.networkId, 9);
      harness.store.directionalRates = const {
        'same-node': PeerTransferRate(
          uploadBytesPerSecond: 1024,
          downloadBytesPerSecond: 2048,
        ),
      };
      await tester.pumpWidget(
        _app(
          DashboardPage(
            settingsStore: harness.settings,
            statusStore: harness.store,
          ),
        ),
      );
      final details = find.byKey(const Key('home-traffic-details'));
      await tester.ensureVisible(details);
      await tester.pumpAndSettle();
      await tester.tap(details);
      await tester.pumpAndSettle();
      Finder network(String id) => find
          .ancestor(
            of: find.byKey(ValueKey('traffic-network-$id-total')),
            matching: find.byType(Container),
          )
          .first;
      final primary = network('primary');
      expect(
        find.descendant(
          of: primary,
          matching: find.text('Upload rate  1 KB/s'),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: primary,
          matching: find.text('Download rate  2 KB/s'),
        ),
        findsOneWidget,
      );
      for (final room in [_roomOne, _roomTwo]) {
        final parallel = network('room:$room');
        expect(
          find.descendant(of: parallel, matching: find.text('Upload rate  —')),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: parallel,
            matching: find.text('Download rate  —'),
          ),
          findsOneWidget,
        );
      }
      expect(tester.takeException(), isNull);
    },
  );

  for (final largeText in [false, true]) {
    testWidgets('diagnostics keeps room recovery scoped (large: $largeText)', (
      tester,
    ) async {
      final harness = (await tester.runAsync(_harness))!;
      addTearDown(harness.dispose);
      final failedRoom = harness.store.parallelRooms.session(_roomTwo)!;
      failedRoom.phase = RoomConnectionPhase.failed;
      failedRoom.snapshot = null;
      final opened = <String>[];
      await tester.binding.setSurfaceSize(
        largeText ? const Size(390, 844) : const Size(800, 628),
      );
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(
        _app(
          DiagnosticsPage(statusStore: harness.store, onOpenRoom: opened.add),
          textScale: largeText ? 2 : 1,
        ),
      );
      expect(find.text('Room 1'), findsNothing);
      expect(find.text('Room 2'), findsNothing);
      final roomSummary = find.byKey(
        const Key('diagnostics-room-connections-toggle'),
      );
      expect(
        tester
            .getTopLeft(find.byKey(const Key('diagnostics-system-status')))
            .dy,
        lessThan(tester.getTopLeft(roomSummary).dy),
      );
      expect(
        tester
            .getTopLeft(find.byKey(const Key('diagnostics-primary-actions')))
            .dy,
        lessThan(tester.getTopLeft(roomSummary).dy),
      );
      await tester.ensureVisible(roomSummary);
      await tester.pumpAndSettle();
      await tester.tap(roomSummary);
      await tester.pumpAndSettle();
      expect(find.text('Room 1'), findsOneWidget);
      expect(find.text('Room 2'), findsOneWidget);
      expect(find.text('Running'), findsOneWidget);
      expect(find.text('Connection failed'), findsOneWidget);
      expect(
        tester
            .getTopLeft(find.byKey(ValueKey('diagnostics-room-$_roomTwo')))
            .dy,
        lessThan(
          tester
              .getTopLeft(find.byKey(ValueKey('diagnostics-room-$_roomOne')))
              .dy,
        ),
      );
      expect(find.text('Cannot reach control server'), findsOneWidget);
      expect(find.text('Default local connection is healthy'), findsNothing);
      expect(find.text('Check again'), findsOneWidget);
      final action = find.byKey(ValueKey('diagnostics-room-$_roomTwo'));
      await tester.ensureVisible(action);
      await tester.pumpAndSettle();
      await tester.tap(action);
      expect(opened, [_roomTwo]);
      expect(harness.store.parallelRooms.sessions, hasLength(2));
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('diagnostics labels an incomplete primary catalog as cached', (
    tester,
  ) async {
    final harness = (await tester.runAsync(() => _harness(rooms: 0)))!;
    addTearDown(harness.dispose);
    harness.store.primary = _snapshot('default', 0, capturedMismatch: true);
    await tester.pumpWidget(_app(DiagnosticsPage(statusStore: harness.store)));
    expect(find.text('Diagnostics data is stale'), findsOneWidget);
    expect(find.text('Last reported: Running normally'), findsOneWidget);
    expect(find.text('Running normally'), findsNothing);
    expect(find.text('Check again'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'shell status treats a control-plane disconnect as attention, not healthy',
    (tester) async {
      final harness = (await tester.runAsync(() => _harness(rooms: 0)))!;
      addTearDown(harness.dispose);
      harness.store.replacePrimary(
        _snapshot('default', 0, controlConnected: false),
      );
      final overview = NetworkOverview.read(harness.store);
      final status = networkOverviewStatus(AppStrings.fromCode('en'), overview);
      final en = AppStrings.fromCode('en');
      expect(status.$2, en.shellStatusAttention);
      expect(status.$2, isNot(en.shellStatusHealthy));
      expect(overview.scopes.first.snapshot!.health.controlConnected, isFalse);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'disconnected device catalog explains its scope and opens rooms',
    (tester) async {
      final harness = (await tester.runAsync(() => _harness(rooms: 0)))!;
      addTearDown(harness.dispose);
      var openedRooms = false;
      await tester.pumpWidget(
        _app(
          NodesPage(
            settingsStore: harness.settings,
            statusStore: harness.store,
            onOpenRooms: () => openedRooms = true,
          ),
        ),
      );
      expect(find.text('This device is not connected'), findsOneWidget);
      expect(find.text('No other devices in this connection'), findsNothing);
      await tester.ensureVisible(find.text('Choose a room to connect'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Choose a room to connect'));
      expect(openedRooms, isTrue);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'empty room catalogs distinguish connecting unavailable and ready',
    (tester) async {
      final harness = (await tester.runAsync(() => _harness(rooms: 1)))!;
      addTearDown(harness.dispose);
      final room = harness.store.parallelRooms.session(_roomOne)!;
      Future<void> render() => tester.pumpWidget(
        _app(
          NodesPage(
            settingsStore: harness.settings,
            statusStore: harness.store,
          ),
        ),
      );
      room.snapshot = null;
      room.phase = RoomConnectionPhase.starting;
      await render();
      expect(find.text('Connecting to the network'), findsOneWidget);
      expect(find.text('No other devices in this connection'), findsNothing);

      room.phase = RoomConnectionPhase.failed;
      await render();
      expect(
        find.text('Device status is currently unavailable'),
        findsOneWidget,
      );
      expect(find.text('This device is not connected'), findsNothing);

      room.phase = RoomConnectionPhase.running;
      room.snapshot = DiagnosticsSnapshot.fromJson({
        ..._snapshot(_roomOne, 1).raw,
        'peers': <dynamic>[],
      });
      await render();
      expect(find.text('No other devices in this connection'), findsOneWidget);
      expect(find.text('Device status is currently unavailable'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  test(
    'room snapshots preserve scope and never reuse primary node transfer rates',
    () async {
      final harness = await _harness();
      addTearDown(harness.dispose);
      harness.store.primary = _snapshot(harness.settings.settings.networkId, 9);
      final overview = NetworkOverview.read(harness.store);
      expect(overview.runningRooms, 2);
      expect(overview.onlineCount, 3);
      expect(overview.availableCount, 3);
      expect(overview.peers.map((item) => item.identity).toSet(), hasLength(3));
      expect(overview.peers.first.transferBytesPerSecond, 8192);
      expect(
        overview.peers
            .where((item) => !item.isPrimary)
            .map((item) => item.transferBytesPerSecond),
        everyElement(isNull),
      );
      expect(overview.peers.last.roomId, _roomTwo);
      expect(overview.peers.last.processId, 102);
      expect(overview.peers.last.snapshotRevision, 8);
      expect(overview.peers.last.networkGeneration, 2);
      expect(overview.peers.last.profileId, isNotEmpty);
    },
  );

  test(
    'stale and incomplete catalogs never count as online or available',
    () async {
      final harness = await _harness(rooms: 1);
      addTearDown(harness.dispose);
      harness.store.primary = _snapshot(
        harness.settings.settings.networkId,
        9,
        capturedMismatch: true,
      );
      final room = harness.store.parallelRooms.session(_roomOne)!;
      room.snapshot = _snapshot(_roomOne, 1, stale: true);
      final overview = NetworkOverview.read(harness.store);
      expect(
        overview.scopes.map((scope) => scope.state),
        everyElement(NetworkDisplayState.stale),
      );
      expect(overview.onlineCount, 0);
      expect(overview.availableCount, 0);
      expect(overview.peers, hasLength(2));
      expect(overview.needsAttention, isTrue);
    },
  );

  test(
    'one room reported by primary and parallel owners is displayed once',
    () async {
      final harness = await _harness(rooms: 1);
      addTearDown(harness.dispose);
      harness.store.primary = _snapshot(_roomOne, 1);
      expect(NetworkOverview.read(harness.store).peers, hasLength(1));
    },
  );

  for (final desktop in [true, false]) {
    testWidgets(
      'Home can start personal network from both All and a room without selecting or stopping that room (desktop=$desktop)',
      (tester) async {
        tester.view.physicalSize = desktop
            ? const Size(820, 600)
            : const Size(390, 840);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final harness = (await tester.runAsync(_harness))!;
        addTearDown(harness.dispose);
        final view = HomeUiState();
        final roomOne = harness.store.parallelRooms.session(_roomOne)!;
        final roomTwo = harness.store.parallelRooms.session(_roomTwo)!;
        final scopesBefore = harness.store.parallelRooms.sessions.keys.toSet();
        final start = find.byKey(const Key('dashboard-start-button'));
        await tester.pumpWidget(
          _app(
            DashboardPage(
              settingsStore: harness.settings,
              statusStore: harness.store,
              capabilities: PlatformCapabilities.fromPlatform(
                desktop ? 'macos' : 'android',
              ),
              uiState: view,
              onOpenRooms: () {},
              onOpenRoom: (_) {},
            ),
            textScale: desktop ? 1 : 1.6,
          ),
        );
        await tester.pumpAndSettle();
        expect(view.scopeId, isNull);
        await tester.ensureVisible(start);
        await tester.pumpAndSettle();
        expect(start.hitTestable(), findsOneWidget);
        expect(tester.widget<OutlinedButton>(start).onPressed, isNotNull);
        await tester.tap(start);
        await tester.pumpAndSettle();
        expect(harness.store.personalStarts, 1);
        expect(view.scopeId, isNull);

        final picker = find.byKey(const Key('network-scope-picker'));
        await tester.ensureVisible(picker);
        await tester.pumpAndSettle();
        expect(picker.hitTestable(), findsOneWidget);
        await tester.tap(picker);
        await tester.pumpAndSettle();
        await tester.tap(
          find.widgetWithText(CheckedPopupMenuItem<String>, 'Room 2'),
        );
        await tester.pumpAndSettle();
        expect(view.scopeId, 'room:$_roomTwo');
        await tester.ensureVisible(start);
        await tester.pumpAndSettle();
        expect(start.hitTestable(), findsOneWidget);
        expect(tester.widget<OutlinedButton>(start).onPressed, isNotNull);
        await tester.tap(start);
        await tester.pumpAndSettle();
        expect(harness.store.personalStarts, 2);
        expect(view.scopeId, 'room:$_roomTwo');
        expect(harness.store.parallelRooms.sessions.keys.toSet(), scopesBefore);
        expect(harness.store.parallelRooms.session(_roomOne), same(roomOne));
        expect(harness.store.parallelRooms.session(_roomTwo), same(roomTwo));
        expect(NetworkOverview.read(harness.store).runningRooms, 2);

        harness.store.replacePrimary(_snapshot('personal', 9));
        await tester.pumpAndSettle();
        expect(start, findsNothing);
        expect(view.scopeId, 'room:$_roomTwo');
        expect(tester.takeException(), isNull);
      },
      variant: TargetPlatformVariant.only(
        desktop ? TargetPlatform.macOS : TargetPlatform.android,
      ),
    );
  }

  testWidgets(
    'Home does not offer to replace an active legacy room with the personal network',
    (tester) async {
      final harness = (await tester.runAsync(_harness))!;
      addTearDown(harness.dispose);
      const legacyRoom = 'room-00000000000000000000000000000003';
      harness.store.primary = _snapshot(legacyRoom, 3);
      await tester.pumpWidget(
        _app(
          DashboardPage(
            settingsStore: harness.settings,
            statusStore: harness.store,
            capabilities: PlatformCapabilities.fromPlatform('macos'),
            onOpenRooms: () {},
          ),
        ),
      );
      await tester.pumpAndSettle();
      final start = find.byKey(const Key('dashboard-start-button'));
      expect(tester.widget<OutlinedButton>(start).onPressed, isNull);
      expect(
        find.text(
          'Disconnect the configured room before starting your personal network.',
        ),
        findsOneWidget,
      );
      expect(harness.store.personalStarts, 0);
      expect(NetworkOverview.read(harness.store).runningRooms, 2);
      expect(tester.takeException(), isNull);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.macOS),
  );

  for (final spec in const [(1280.0, 1.0), (390.0, 1.6)]) {
    testWidgets('home ${spec.$1} routes duplicate-node rows by room identity', (
      tester,
    ) async {
      tester.view.physicalSize = Size(spec.$1, 1200);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final harness = (await tester.runAsync(() => _harness()))!;
      addTearDown(harness.dispose);
      final openedRooms = <String>[];
      var openedPrimaryPeer = false;
      await tester.pumpWidget(
        _app(
          DashboardPage(
            settingsStore: harness.settings,
            statusStore: harness.store,
            onOpenRoom: openedRooms.add,
            onOpenPeer: (_) => openedPrimaryPeer = true,
            onOpenRooms: () {},
          ),
          textScale: spec.$2,
        ),
      );
      expect(find.text('Rooms connected'), findsOneWidget);
      expect(find.text('P2WLAN is not running'), findsNothing);
      expect(find.byKey(const Key('dashboard-start-button')), findsOneWidget);
      expect(find.byKey(const Key('dashboard-stop-button')), findsNothing);
      final overview = NetworkOverview.read(harness.store);
      for (final item in overview.peers) {
        await tester.ensureVisible(
          find.byKey(Key('home-device-row-${item.identity}')),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(Key('home-device-row-${item.identity}')));
      }
      expect(openedRooms, [_roomOne, _roomTwo]);
      expect(openedPrimaryPeer, isFalse);
      await tester.ensureVisible(find.byKey(const Key('network-scope-picker')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('network-scope-picker')));
      await tester.pumpAndSettle();
      await tester.tap(
        find.widgetWithText(CheckedPopupMenuItem<String>, 'Room 2'),
      );
      await tester.pumpAndSettle();
      expect(find.text('Shared laptop'), findsOneWidget);
      expect(
        find.byKey(Key('home-device-row-${overview.peers.last.identity}')),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets(
    'devices scope, search and row actions stay room-specific at large text',
    (tester) async {
      tester.view.physicalSize = const Size(390, 1000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final harness = (await tester.runAsync(() => _harness()))!;
      addTearDown(harness.dispose);
      final openedRooms = <String>[];
      await tester.pumpWidget(
        _app(
          NodesPage(
            settingsStore: harness.settings,
            statusStore: harness.store,
            onOpenRoom: openedRooms.add,
            onOpenRooms: () {},
          ),
          textScale: 1.6,
        ),
      );
      expect(find.byKey(const Key('nodes-local-row')), findsNothing);
      expect(find.text('Device connections'), findsOneWidget);
      expect(find.text('2 online  ·  0 offline'), findsOneWidget);
      final overview = NetworkOverview.read(harness.store);
      for (final item in overview.peers) {
        final row = find.byKey(Key('node-row-${item.identity}'));
        await tester.ensureVisible(row);
        await tester.pumpAndSettle();
        expect(row.hitTestable(), findsOneWidget);
        await tester.tap(row);
      }
      expect(openedRooms, [_roomOne, _roomTwo]);
      expect(find.byType(Dialog), findsNothing);
      final search = find.byKey(const Key('nodes-search-field'));
      await tester.ensureVisible(search);
      await tester.pumpAndSettle();
      await tester.enterText(search, 'Room 2');
      await tester.pump();
      expect(find.text('Shared laptop'), findsOneWidget);
      final name = tester.widget<Text>(find.text('Shared laptop'));
      expect(name.style!.fontSize, greaterThanOrEqualTo(14));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('online-first orders the combined room catalog stably', (
    tester,
  ) async {
    final harness = (await tester.runAsync(() => _harness()))!;
    addTearDown(harness.dispose);
    harness.store.primary = _snapshot(
      harness.settings.settings.networkId,
      9,
      online: false,
    );
    harness.store.parallelRooms.session(_roomOne)!.snapshot = _snapshot(
      _roomOne,
      1,
      online: false,
    );
    await tester.pumpWidget(
      _app(
        NodesPage(settingsStore: harness.settings, statusStore: harness.store),
      ),
    );
    final peers = NetworkOverview.read(harness.store).peers;
    final primary = find.byKey(const Key('node-row-same-node'));
    final firstRoom = find.byKey(
      Key('node-row-${peers.firstWhere((p) => p.roomId == _roomOne).identity}'),
    );
    final secondRoom = find.byKey(
      Key('node-row-${peers.firstWhere((p) => p.roomId == _roomTwo).identity}'),
    );
    expect(
      tester.getTopLeft(secondRoom).dy,
      lessThan(tester.getTopLeft(primary).dy),
    );
    expect(
      tester.getTopLeft(primary).dy,
      lessThan(tester.getTopLeft(firstRoom).dy),
    );
  });

  testWidgets(
    'selected but unverified direct path stays pending in filters and detail actions',
    (tester) async {
      final harness = (await tester.runAsync(() => _harness(rooms: 0)))!;
      addTearDown(harness.dispose);
      final raw = Map<String, dynamic>.from(
        _snapshot(harness.settings.settings.networkId, 9).raw,
      );
      final peer = Map<String, dynamic>.from(
        (raw['peers'] as List).single as Map,
      );
      peer['state'] = 'idle';
      peer['current_path_selection'] = {
        'path': 'direct',
        'direct_confirmed': true,
      };
      raw['peers'] = [peer];
      harness.store.primary = DiagnosticsSnapshot.fromJson(raw);
      expect(harness.store.primary!.peers.single.path, 'direct');
      expect(harness.store.primary!.peers.single.isDirectVerified, isFalse);
      await tester.pumpWidget(
        _app(
          NodesPage(
            settingsStore: harness.settings,
            statusStore: harness.store,
          ),
        ),
      );
      final row = find.byKey(const Key('node-row-same-node'));
      expect(
        find.descendant(of: row, matching: find.text('Pending')),
        findsOneWidget,
      );
      Future<void> selectFilter(String name) async {
        final filter = find.byKey(Key('nodes-filter-$name'));
        await tester.ensureVisible(filter);
        await tester.pumpAndSettle();
        await tester.tap(filter);
        await tester.pumpAndSettle();
      }

      await selectFilter('offline');
      expect(row, findsNothing);
      await selectFilter('online');
      expect(row, findsOneWidget);
      await tester.ensureVisible(row);
      await tester.pumpAndSettle();
      await tester.tap(row);
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('peer-detail-header')), findsOneWidget);
      expect(
        find.byKey(const Key('node-detail-speedtest-same-node')),
        findsNothing,
      );
      expect(tester.takeException(), isNull);
    },
  );

  for (final mismatchedRevision in [false, true]) {
    testWidgets(
      'primary stale presentation stays consistent (revision mismatch: $mismatchedRevision)',
      (tester) async {
        final harness = (await tester.runAsync(() => _harness(rooms: 0)))!;
        addTearDown(harness.dispose);
        harness.store.primary = _snapshot(
          harness.settings.settings.networkId,
          9,
          stale: !mismatchedRevision,
          capturedMismatch: mismatchedRevision,
        );
        await tester.pumpWidget(
          _app(
            DashboardPage(
              settingsStore: harness.settings,
              statusStore: harness.store,
            ),
          ),
        );
        expect(
          find.byKey(const Key('dashboard-count-available')),
          findsNothing,
        );
        expect(find.text('Shared laptop'), findsOneWidget);
        expect(find.text('12 ms'), findsNothing);
        expect(find.text('8 KB/s'), findsNothing);
        expect(find.text('Network components'), findsNothing);
        final homePeer = find.byKey(const Key('home-device-row-same-node'));
        expect(
          find.descendant(of: homePeer, matching: find.text('Stale')),
          findsOneWidget,
        );
        await tester.pumpWidget(
          _app(
            NodesPage(
              settingsStore: harness.settings,
              statusStore: harness.store,
            ),
          ),
        );
        final local = find.byKey(const Key('nodes-local-row'));
        expect(
          find.descendant(of: local, matching: find.text('Connected')),
          findsNothing,
        );
        expect(
          find.descendant(of: local, matching: find.text('Stale')),
          findsOneWidget,
        );
        expect(find.text('12 ms'), findsNothing);
        final peer = find.byKey(const Key('node-row-same-node'));
        await tester.ensureVisible(peer);
        await tester.pumpAndSettle();
        await tester.tap(peer);
        await tester.pumpAndSettle();
        final detail = find.byKey(const Key('peer-detail-header'));
        expect(
          find.descendant(of: detail, matching: find.text('Stale')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('node-detail-speedtest-same-node')),
          findsNothing,
        );
        expect(find.text('12 ms'), findsNothing);
        expect(tester.takeException(), isNull);
      },
    );
  }

  for (final language in ['en', 'ja', 'ko']) {
    testWidgets(
      'desktop $language preserves full path metrics at 200 percent text',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final harness = (await tester.runAsync(() => _harness(rooms: 0)))!;
        addTearDown(harness.dispose);
        harness.store.primary = _snapshot(
          harness.settings.settings.networkId,
          9,
        );
        for (final width in [680.0, 800.0, 1440.0]) {
          tester.view.physicalSize = Size(width, 1100);
          for (final child in <Widget>[
            NodesPage(
              settingsStore: harness.settings,
              statusStore: harness.store,
            ),
            DashboardPage(
              settingsStore: harness.settings,
              statusStore: harness.store,
            ),
          ]) {
            await tester.pumpWidget(
              _app(
                Row(
                  children: [
                    SizedBox(
                      width: width < 760 ? 57 : DesktopSidebar.width + 1,
                    ),
                    Expanded(child: child),
                  ],
                ),
                textScale: 2,
                language: language,
              ),
            );
            expect(tester.takeException(), isNull);
            for (final label in [
              '12 ms',
              AppStrings.fromCode(language).p2pDirectLabel,
            ]) {
              final deviceRow = find.byType(DesktopDeviceRow);
              final reading = find.descendant(
                of: deviceRow,
                matching: find.text(label),
              );
              expect(reading, findsOneWidget);
              expect(
                tester.renderObject<RenderParagraph>(reading).didExceedMaxLines,
                isFalse,
              );
              expect(
                tester.widget<Text>(reading).overflow,
                isNot(TextOverflow.ellipsis),
              );
            }
          }
        }
      },
      variant: TargetPlatformVariant.only(TargetPlatform.macOS),
    );
  }

  for (final platform in ['android', 'macos']) {
    testWidgets('narrow $platform at large text keeps local device and IP', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final harness = (await tester.runAsync(() => _harness(rooms: 0)))!;
      addTearDown(harness.dispose);
      harness.store.primary = _snapshot(harness.settings.settings.networkId, 9);
      await tester.pumpWidget(
        _app(
          NodesPage(
            settingsStore: harness.settings,
            statusStore: harness.store,
            capabilities: PlatformCapabilities.fromPlatform(platform),
          ),
          textScale: 2,
        ),
      );
      final local = find.byKey(const Key('nodes-local-row'));
      final status = platform == 'macos' ? 'Online' : 'connected';
      for (final value in ['Work laptop', '10.21.9.2', status]) {
        final text = find.descendant(of: local, matching: find.text(value));
        expect(text, findsOneWidget);
        expect(
          tester.renderObject<RenderParagraph>(text).didExceedMaxLines,
          isFalse,
        );
      }
      expect(tester.takeException(), isNull);
    });
  }

  for (final platform in ['ios', 'web']) {
    testWidgets(
      '$platform device management opens room roster without a local service',
      (tester) async {
        final harness = (await tester.runAsync(() => _harness(rooms: 0)))!;
        addTearDown(harness.dispose);
        var opened = false;
        await tester.pumpWidget(
          _app(
            NodesPage(
              settingsStore: harness.settings,
              statusStore: harness.store,
              capabilities: PlatformCapabilities.fromPlatform(platform),
              onOpenRooms: () => opened = true,
            ),
          ),
        );
        expect(find.byKey(const Key('nodes-local-row')), findsNothing);
        await tester.tap(find.byKey(const Key('remote-nodes-open-rooms')));
        expect(opened, isTrue);
      },
    );
  }

  testWidgets('wide and compact sidebar use the same room status projection', (
    tester,
  ) async {
    final harness = (await tester.runAsync(() => _harness(rooms: 1)))!;
    addTearDown(harness.dispose);
    final strings = AppStrings.fromCode('en');
    final expected = networkOverviewStatus(
      strings,
      NetworkOverview.read(harness.store),
    );
    await tester.pumpWidget(
      _app(
        Row(
          children: [
            DesktopSidebar(
              selected: P2WlanSection.home,
              strings: strings,
              statusStore: harness.store,
              onSelect: (_) {},
              onFooterTap: () {},
            ),
            AppNavRail(
              selected: P2WlanSection.home,
              iconOnly: true,
              strings: strings,
              statusStore: harness.store,
              onSelect: (_) {},
              onFooterTap: () {},
            ),
          ],
        ),
      ),
    );
    expect(find.text(expected.$2), findsOneWidget);
    expect(
      find.bySemanticsLabel('${expected.$2}, ${expected.$3}'),
      findsWidgets,
    );
    expect(tester.takeException(), isNull);
  });
  testWidgets('expired primary authentication offers direct sign in', (
    tester,
  ) async {
    final harness = (await tester.runAsync(() => _harness(rooms: 0)))!;
    addTearDown(harness.dispose);
    final raw = Map<String, dynamic>.from(
      _snapshot(harness.settings.settings.networkId, 9).raw,
    );
    raw['health'] = {'status': 'degraded', 'reauth_required': true};
    harness.store.primary = DiagnosticsSnapshot.fromJson(raw);
    var signedIn = false;
    var troubleshooting = false;
    await tester.pumpWidget(
      _app(
        DashboardPage(
          settingsStore: harness.settings,
          statusStore: harness.store,
          onReauthenticate: () => signedIn = true,
          onOpenTroubleshooting: () => troubleshooting = true,
        ),
      ),
    );
    await tester.ensureVisible(find.byKey(const Key('home-reauthenticate')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('home-reauthenticate')));
    expect(signedIn, isTrue);
    expect(troubleshooting, isFalse);
  });
  test('primary stays connected while parallel rooms are stopping', () async {
    final harness = await _harness(rooms: 1);
    addTearDown(harness.dispose);
    harness.store.primary = _snapshot(harness.settings.settings.networkId, 9);
    final room = harness.store.parallelRooms.session(_roomOne)!;
    room.phase = RoomConnectionPhase.stopping;
    room.snapshot = null;
    final overview = NetworkOverview.read(harness.store);
    final status = networkOverviewStatus(AppStrings.fromCode('en'), overview);
    expect(overview.runningRooms, 0);
    expect(overview.hasRunningNetwork, isTrue);
    expect(status.$2, 'Network OK');
    expect(status.$3, 'Local network running; rooms disconnecting');
    expect(overview.onlineCount, 1);
  });

  test(
    'fresh parallel room survives a duplicate stale primary catalog',
    () async {
      final harness = await _harness(rooms: 1);
      addTearDown(harness.dispose);
      harness.store.primary = _snapshot(_roomOne, 1, stale: true);
      final overview = NetworkOverview.read(harness.store);
      expect(overview.runningRooms, 1);
      expect(overview.availableCount, 1);
      expect(overview.peers, hasLength(1));
      expect(overview.peers.single.isPrimary, isFalse);
      expect(overview.peers.single.transferBytesPerSecond, isNull);
      expect(overview.needsAttention, isFalse);
    },
  );

  testWidgets(
    'same-name rooms keep distinct IDs in scope picker and route by room ID',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(1280, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final harness = (await tester.runAsync(
        () => _harness(rooms: 2, nameFor: (_) => 'Same room'),
      ))!;
      addTearDown(harness.dispose);
      final opened = <String>[];
      await tester.pumpWidget(
        _app(
          DashboardPage(
            settingsStore: harness.settings,
            statusStore: harness.store,
            capabilities: PlatformCapabilities.fromPlatform('macos'),
            onOpenRooms: () {},
            onOpenRoom: opened.add,
          ),
        ),
      );
      await tester.pumpAndSettle();
      final overview = NetworkOverview.read(harness.store);
      final rooms = overview.rooms.toList();
      expect(rooms, hasLength(2));
      expect(rooms.map((scope) => scope.id).toSet(), {
        'room:$_roomOne',
        'room:$_roomTwo',
      });
      await tester.ensureVisible(find.byKey(const Key('network-scope-picker')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('network-scope-picker')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('network-scope-option-room:$_roomOne')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('network-scope-option-room:$_roomTwo')),
        findsOneWidget,
      );
      expect(find.text('Same room · 0001'), findsOneWidget);
      expect(find.text('Same room · 0002'), findsOneWidget);
      await tester.tap(
        find.byKey(const ValueKey('network-scope-option-room:$_roomTwo')),
      );
      await tester.pumpAndSettle();
      expect(find.text('Same room · 0002'), findsOneWidget);
      final second = overview.peers.firstWhere(
        (peer) => peer.roomId == _roomTwo,
      );
      final row = find.byKey(Key('home-device-row-${second.identity}'));
      await tester.ensureVisible(row);
      await tester.pumpAndSettle();
      await tester.tap(row);
      await tester.pump();
      expect(opened, [_roomTwo]);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'same-name peer in two rooms keeps independent path after room switch',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(1280, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final harness = (await tester.runAsync(() => _harness(rooms: 2)))!;
      addTearDown(harness.dispose);
      DiagnosticsSnapshot roomSnapshot(
        String roomId,
        int subnet, {
        required String state,
        required String activePath,
        required String directType,
        required String activePathType,
        required Map<String, dynamic> direct,
        required Map<String, dynamic> relay,
        required bool isRelay,
        String? confirmedEndpoint,
        int? confirmedGeneration,
      }) {
        final session = harness.store.parallelRooms.session(roomId)!;
        final raw = jsonDecode(
          jsonEncode(session.snapshot!.raw),
        ) as Map<String, dynamic>;
        raw['network_generation'] = subnet;
        raw['peers'] = [
          {
            'node_id': 'same-node',
            'device_name': 'Shared laptop',
            'virtual_ip': '10.21.$subnet.3',
            'online': true,
            'state': state,
            'active_path': activePath,
            'active_path_type': activePathType,
            'direct_type': directType,
            'is_relay': isRelay,
            'relay_confirmed_endpoint': confirmedEndpoint,
            'relay_confirmed_generation': confirmedGeneration,
            'direct': direct,
            'relay': relay,
            'current_path_selection': {
              'path': activePath,
              'reason_code': activePath == 'relay'
                  ? 'path_relay_fallback'
                  : 'path_direct_confirmed',
              'reason': activePath == 'relay'
                  ? 'direct path failed; relay confirmed'
                  : 'confirmed direct path',
              'direct_confirmed': activePath == 'direct',
              'relay_hedged': false,
            },
          },
        ];
        raw['stats'] = {
          ...?(raw['stats'] as Map<String, dynamic>?),
          'total_peers': 1,
        };
        return DiagnosticsSnapshot.fromJson(raw);
      }

      final first = roomSnapshot(
        _roomOne,
        1,
        state: 'direct',
        activePath: 'direct',
        directType: 'public_udp',
        activePathType: 'udp_direct',
        direct: {'latency_ms': 12, 'last_success_age_ms': 50},
        relay: const {},
        isRelay: false,
      );
      final second = roomSnapshot(
        _roomTwo,
        2,
        state: 'relay',
        activePath: 'relay',
        directType: 'relay',
        activePathType: 'tls_relay',
        direct: const {},
        relay: {'latency_ms': 43, 'last_success_age_ms': 50},
        isRelay: true,
        confirmedEndpoint: 'relay.test:443',
        confirmedGeneration: 2,
      );
      harness.store.parallelRooms.session(_roomOne)!.snapshot = first;
      harness.store.parallelRooms.session(_roomTwo)!.snapshot = second;
      harness.store.notifyListeners();
      final overview = NetworkOverview.read(harness.store);
      final firstPeer = overview.peers.firstWhere(
        (item) => item.roomId == _roomOne,
      );
      final secondPeer = overview.peers.firstWhere(
        (item) => item.roomId == _roomTwo,
      );
      expect(firstPeer.peer.nodeId, 'same-node');
      expect(secondPeer.peer.nodeId, 'same-node');
      expect(firstPeer.identity, isNot(secondPeer.identity));
      expect(firstPeer.peer.path, 'direct');
      expect(secondPeer.peer.path, 'relay');

      await tester.pumpWidget(
        _app(
          DashboardPage(
            settingsStore: harness.settings,
            statusStore: harness.store,
            capabilities: PlatformCapabilities.fromPlatform('macos'),
            onOpenRooms: () {},
            onOpenRoom: (_) {},
          ),
        ),
      );
      await tester.pumpAndSettle();
      final picker = find.byKey(const Key('network-scope-picker'));
      await tester.tap(picker);
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('network-scope-option-room:$_roomOne')),
      );
      await tester.pumpAndSettle();
      final firstRow = find.byKey(Key('home-device-row-${firstPeer.identity}'));
      await tester.ensureVisible(firstRow);
      await tester.pumpAndSettle();
      expect(
        find.descendant(of: firstRow, matching: find.text('Direct')),
        findsOneWidget,
      );
      expect(
        find.byKey(Key('home-device-row-${secondPeer.identity}')),
        findsNothing,
      );

      await tester.tap(picker);
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('network-scope-option-room:$_roomTwo')),
      );
      await tester.pumpAndSettle();
      final secondRow = find.byKey(
        Key('home-device-row-${secondPeer.identity}'),
      );
      await tester.ensureVisible(secondRow);
      await tester.pumpAndSettle();
      expect(
        find.descendant(of: secondRow, matching: find.text('Relay')),
        findsOneWidget,
      );
      expect(
        find.byKey(Key('home-device-row-${firstPeer.identity}')),
        findsNothing,
      );
      expect(tester.takeException(), isNull);
    },
  );

  test('overview cache does not leak previous account room scopes after session change', () async {
    final harness = await _harness(rooms: 2);
    addTearDown(harness.dispose);
    harness.store.primary = _snapshot(harness.settings.settings.networkId, 9);
    final before = NetworkOverview.read(harness.store);
    expect(before.rooms, hasLength(2));
    await harness.settings.updateSettings(
      harness.settings.settings.copyWith(authToken: 'another-account'),
    );
    final after = NetworkOverview.read(harness.store);
    expect(identical(before, after), isFalse);
    expect(after.rooms, isEmpty);
    expect(
      after.peers.where((peer) => peer.roomId != null),
      isEmpty,
      reason: 'old account parallel room peers must not cross session cache',
    );
    expect(harness.store.isolatedDaemon.stopCalls, 1);
  });
}
