import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:p2wlan_flutter_client/app/app_strings.dart';
import 'package:p2wlan_flutter_client/app/app_theme.dart';
import 'package:p2wlan_flutter_client/app/navigation.dart';
import 'package:p2wlan_flutter_client/app/p2wlan_colors.dart';
import 'package:p2wlan_flutter_client/core/daemon/daemon_controller.dart';
import 'package:p2wlan_flutter_client/core/rooms/parallel_rooms.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:p2wlan_flutter_client/core/capabilities/platform_capabilities.dart';
import 'package:p2wlan_flutter_client/core/api/diagnostics_api.dart';
import 'package:p2wlan_flutter_client/core/models/diagnostics_models.dart';
import 'package:p2wlan_flutter_client/core/presentation/network_overview.dart';
import 'package:p2wlan_flutter_client/core/traffic/traffic_history_store.dart';
import 'package:p2wlan_flutter_client/core/rooms/room_api.dart';
import 'package:p2wlan_flutter_client/core/rooms/room_connectivity.dart';
import 'package:p2wlan_flutter_client/core/rooms/room_profiles.dart';
import 'package:p2wlan_flutter_client/core/security/secure_token_repository.dart';
import 'package:p2wlan_flutter_client/core/state/settings_store.dart';
import 'package:p2wlan_flutter_client/core/state/status_store.dart';
import 'package:p2wlan_flutter_client/shared/widgets/peer_path_indicator.dart';
import 'package:p2wlan_flutter_client/features/rooms/rooms_page.dart';
import 'package:p2wlan_flutter_client/features/rooms/room_strings.dart';
import 'package:p2wlan_flutter_client/shared/widgets/traffic_history_scope.dart';
import 'package:p2wlan_flutter_client/shared/widgets/app_motion.dart';

import 'ui06b_screenshot_helper.dart';

final _token =
    'a.${base64Url.encode(utf8.encode(jsonEncode({'user_id': 'member'})))}.b';

const _roomId = 'room-0123456789abcdef0123456789abcdef';
const _expired = RoomException('登录状态已失效，请重新登录', code: 'auth_expired');
Map<String, dynamic> _room(String role) => {
  'id': _roomId,
  'room_code': '12345678',
  'name': '朋友房间',
  'cidr': '10.21.1.0/24',
  'owner_id': 'owner',
  'role': role,
  'join_locked': false,
};

class _FakeRoomApi extends RoomApi {
  _FakeRoomApi({this.role = 'owner', this.empty = false, this.controls = false})
    : super(server: 'https://control.example', token: _token);
  final String role;
  final bool controls;
  String accessState = 'allowed';
  bool approvalRequired = false;
  bool empty;
  bool ownerOnline = false;
  bool deviceOnline = true;
  String? joinError;
  RoomException? createException;
  Completer<FriendRoom>? pendingCreate;
  List<FriendRoom>? roomListOverride;
  Map<String, RoomRoster>? rosterOverrides;
  String? listError;
  RoomException? listException;
  RoomException? rosterException;
  RoomException? inviteException;
  RoomException? joinException;
  RoomException? mutationException;
  Completer<Map<String, dynamic>>? pendingMutation;
  final bannedUserIds = <String>[];
  Completer<Map<String, dynamic>>? pendingDeviceAction;
  Completer<Map<String, dynamic>>? pendingInvite;
  Completer<FriendRoom>? pendingJoin;
  Completer<List<FriendRoom>>? pendingList;
  bool summaries = false;
  String? rosterError;
  String? inviteError;
  int rosterCalls = 0;
  final calls = <String>[];
  int listCalls = 0;
  @override
  Future<List<FriendRoom>> list() async {
    listCalls++;
    if (pendingList != null) return pendingList!.future;
    if (listException != null) throw listException!;
    if (listError != null) throw RoomException(listError!);
    userId = role == 'owner' ? 'owner' : 'member';
    if (roomListOverride != null) return roomListOverride!;
    return empty
        ? []
        : [
            FriendRoom.fromJson({
              ..._room(role),
              if (summaries) ...{
                'member_count': 2,
                'online_member_count': 1,
                'owner_device_ips': ['10.21.1.3'],
              },
              if (controls) 'device_controls_version': 1,
            }),
          ];
  }

  @override
  Future<RoomRoster> roster(String room) async {
    rosterCalls++;
    if (rosterOverrides?[room] case final roster?) return roster;
    if (rosterException != null) throw rosterException!;
    if (rosterError != null) throw RoomException(rosterError!);
    return RoomRoster.fromJson({
      'room': {..._room(role), if (controls) 'device_controls_version': 1},
      'device_approval_required': approvalRequired,
      'device_access': controls
          ? [
              {
                'id': 'access-one',
                'user_id': 'member',
                'public_key': 'key-one',
                'device_name': '好友电脑',
                'device_id': 'device-1',
                'state': accessState,
                'blocked_by': 'owner',
              },
            ]
          : [],
      'members': [
        {'user_id': 'owner', 'role': 'owner', 'username': '房主小林'},
        {'user_id': 'member', 'role': 'member', 'username': '阿明'},
      ],
      'devices': [
        {
          'id': 'device-1',
          'user_id': ownerOnline ? 'owner' : 'member',
          'device_name': '好友电脑',
          'virtual_ip': '10.21.1.3',
          'online': deviceOnline,
        },
      ],
      'banned_user_ids': bannedUserIds,
    });
  }

  @override
  Future<Map<String, dynamic>> request(
    String method,
    List<String> segments, [
    Map<String, dynamic>? payload,
  ]) async {
    calls.add('$method ${segments.join('/')} ${jsonEncode(payload)}');
    if (method != 'GET' && pendingMutation != null) {
      return pendingMutation!.future;
    }
    if (method != 'GET' && mutationException != null) throw mutationException!;
    if (method == 'DELETE' && segments.contains('bans')) {
      bannedUserIds.remove(segments.last);
    }
    if (method == 'POST' && segments.contains('device-access')) {
      if (pendingDeviceAction != null) return pendingDeviceAction!.future;
      accessState = segments.last == 'block' ? 'blocked' : 'paused';
    }
    if (method == 'PUT' && segments.last == 'device-policy') {
      approvalRequired = payload?['require_approval'] == true;
    }
    if (method == 'POST' &&
        segments.last == 'invites' &&
        pendingInvite != null) {
      return pendingInvite!.future;
    }
    if (method == 'GET' && segments.last == 'invites') {
      if (inviteException != null) throw inviteException!;
      if (inviteError != null) throw RoomException(inviteError!);
      return {'invites': []};
    }
    return {'success': true};
  }

  @override
  Future<FriendRoom> create(String name, String password) async {
    calls.add('create:$name:$password');
    if (pendingCreate != null) return pendingCreate!.future;
    if (createException != null) throw createException!;
    empty = false;
    return FriendRoom.fromJson(_room('owner'));
  }

  @override
  Future<FriendRoom> join(
    String code, {
    String? password,
    String? invitation,
  }) async {
    calls.add('join:$code:$password:$invitation');
    if (pendingJoin != null) return pendingJoin!.future;
    if (joinException != null) throw joinException!;
    if (joinError != null) throw RoomException(joinError!);
    empty = false;
    return FriendRoom.fromJson(_room('member'));
  }
}

class _RoomCatalogClient implements HttpClient {
  var listCalls = 0;
  Completer<void>? pendingList;
  @override
  Duration? connectionTimeout;
  @override
  set findProxy(String Function(Uri)? callback) {}

  @override
  Future<HttpClientRequest> openUrl(String method, Uri url) async {
    if (method != 'GET' || url.path != '/api/v1/rooms') {
      throw StateError('Unexpected catalog request: $method ${url.path}');
    }
    final call = ++listCalls;
    final pending = pendingList;
    if (pending != null) await pending.future;
    return _RoomCatalogRequest({
      'room_protocol_version': 1,
      'user_id': 'member',
      'rooms': [
        {
          ..._room('member'),
          'name': '联机房间 $call',
          'member_count': 2,
          'online_member_count': 1,
        },
      ],
    });
  }

  @override
  void close({bool force = false}) {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _RoomCatalogRequest implements HttpClientRequest {
  _RoomCatalogRequest(this.body);

  final Map<String, dynamic> body;
  @override
  bool followRedirects = true;
  @override
  final HttpHeaders headers = _RoomCatalogHeaders();

  @override
  Future<HttpClientResponse> close() async => _RoomCatalogResponse(body);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _RoomCatalogHeaders implements HttpHeaders {
  @override
  void set(String name, Object value, {bool preserveHeaderCase = false}) {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _RoomCatalogResponse extends Stream<List<int>>
    implements HttpClientResponse {
  _RoomCatalogResponse(this.body);

  final Map<String, dynamic> body;
  @override
  int get statusCode => HttpStatus.ok;

  @override
  StreamSubscription<List<int>> listen(
    void Function(List<int>)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) => Stream<List<int>>.value(utf8.encode(jsonEncode(body))).listen(
    onData,
    onError: onError,
    onDone: onDone,
    cancelOnError: cancelOnError,
  );

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _PulsingStatusStore extends StatusStore {
  _PulsingStatusStore({
    required super.parallelRooms,
    required super.settingsStore,
    required super.diagnosticsApi,
    super.daemonController,
    super.enableFreshnessTimer = false,
  });
  DiagnosticsSnapshot? snapshotOverride;
  Map<String, PeerTransferRate>? ratesOverride;
  bool? staleOverride;
  @override
  DiagnosticsSnapshot? get snapshot => snapshotOverride ?? super.snapshot;
  @override
  bool get snapshotStale => staleOverride ?? super.snapshotStale;
  @override
  bool get healthReachable => snapshotOverride != null || super.healthReachable;
  @override
  bool get online => snapshotOverride != null || super.online;
  @override
  Map<String, PeerTransferRate> get peerDirectionalTransferRates =>
      ratesOverride ?? super.peerDirectionalTransferRates;
  void pulse() => notifyListeners();
}

class _RoomDiagnostics extends DiagnosticsApi {
  @override
  Future<bool> fetchHealth(String diagnosticsUrl) async => false;
}

class _RoomDaemon extends DaemonController {
  _RoomDaemon(DiagnosticsApi api, {this.localIdentity = false})
    : super(diagnosticsApi: api);
  final bool localIdentity;
  int stopCalls = 0;
  Completer<DaemonCommandResult>? pendingStop;
  @override
  Future<Map<String, String>?> roomDeviceIdentity(AppSettings settings) async =>
      localIdentity ? {'node_id': 'device-1', 'public_key': 'key-one'} : null;
  @override
  Future<DaemonCommandResult> stop(String diagnosticsUrl) async {
    stopCalls++;
    if (pendingStop != null) return pendingStop!.future;
    return const DaemonCommandResult(ok: true, message: '', graceful: true);
  }
}

class _RoomRuntime implements RoomRuntime {
  _RoomRuntime(this.snapshot) {
    instances.add(this);
  }
  static final instances = <_RoomRuntime>[];
  DiagnosticsSnapshot snapshot;
  int statusCalls = 0;
  int startCalls = 0;
  int stopCalls = 0;
  static Completer<void>? pendingStart;
  @override
  Future<bool> exists() async => false;
  @override
  Future<DaemonCommandResult> start() async {
    startCalls++;
    await pendingStart?.future;
    return const DaemonCommandResult(ok: true, message: '');
  }

  @override
  Future<DaemonCommandResult> stop() async {
    stopCalls++;
    return const DaemonCommandResult(ok: true, message: '');
  }

  @override
  Future<DiagnosticsSnapshot> status() async {
    statusCalls++;
    return snapshot;
  }

  @override
  void close() {}
}

DiagnosticsSnapshot _snapshot({
  bool stale = false,
  bool verified = true,
  bool capturedMismatch = false,
}) => DiagnosticsSnapshot.fromJson({
  'network_id': _roomId,
  'virtual_ip': '10.21.1.2',
  'node_id': 'local',
  'peer_snapshot_stale': stale,
  'revision': 8,
  'captured_revision': capturedMismatch ? 7 : 8,
  'peers': [
    {
      'node_id': 'device-1',
      'device_name': '好友电脑',
      'virtual_ip': '10.21.1.3',
      'online': true,
      'active_path': verified ? 'direct' : null,
      'state': verified ? 'direct' : 'connecting',
      'direct': {'latency_ms': 18, 'last_success_age_ms': 0},
    },
    {
      'node_id': 'discovered',
      'device_name': '新发现的电脑',
      'virtual_ip': '10.21.1.4',
      'online': true,
      'remote_relay_latency_ms': 3,
    },
  ],
});

DiagnosticsSnapshot _trafficSnapshot({
  bool stale = false,
  int? upload = 1024 * 1024,
  int? download = 2 * 1024 * 1024,
  int? uptimeMs = 3723000,
  String networkId = _roomId,
}) {
  final raw = jsonDecode(
    jsonEncode(_snapshot(stale: stale).raw),
  ) as Map<String, dynamic>;
  raw['network_id'] = networkId;
  raw['stats'] = {
    'total_peers': 2,
    'total_bytes_sent': ?upload,
    'total_bytes_received': ?download,
  };
  if (uptimeMs != null) raw['uptime_ms'] = uptimeMs;
  for (final peer in raw['peers'] as List<dynamic>) {
    (peer as Map<String, dynamic>)['bytes_sent'] = 1024;
    peer['bytes_received'] = 2048;
  }
  return DiagnosticsSnapshot.fromJson(raw);
}

void main() {
  setUpAll(prepareUi06bScreenshotFonts);
  Finder detailsSurface() => find
      .ancestor(
        of: find.byKey(const Key('nodes-detail-close')),
        matching: find.byWidgetPredicate(
          (widget) => widget is Dialog || widget is Scaffold,
        ),
      )
      .first;

  Future<_FakeRoomApi> pump(
    WidgetTester tester, {
    String role = 'owner',
    bool empty = false,
    bool signedOut = false,
    Uri? invitation,
    DiagnosticsSnapshot? snapshot,
    bool shell = false,
    bool embedded = false,
    bool enterRoom = true,
    bool settleInitial = true,
    VoidCallback? onReauthenticate,
    ValueChanged<DateTime>? onRoomRefreshed,
    bool enableDaemonPolling = false,
    bool controls = false,
    bool canConnect = false,
    bool localIdentity = false,
    bool primaryRoom = false,
    void Function(
      SettingsStore,
      _PulsingStatusStore,
      _RoomDaemon,
      ParallelRooms,
    )?
    onStores,
    double textScale = 1,
    bool disableAnimations = false,
    TargetPlatform? platform,
    ThemeData? theme,
    String languageCode = 'zh-CN',
    String? initialRoomId,
    String? initialDeviceId,
    VoidCallback? onInitialDeviceOpened,
    VoidCallback? onDeviceDetailsClosed,
    TrafficHistoryStore? history,
    void Function(_FakeRoomApi)? configureApi,
    void Function(VoidCallback)? onStatusPulse,
  }) async {
    final dir = await tester.runAsync(
      () => Directory.systemTemp.createTemp('p2wlan-rooms-ui-'),
    );
    final settings = SettingsStore(
      settingsFile: File('${dir!.path}/settings.json'),
      tokenRepository: InMemorySecureTokenRepository(),
    );
    await tester.runAsync(() async {
      await settings.load();
      await settings.updateSettings(
        AppSettings(
          controlServer: 'https://control.example',
          authToken: signedOut ? '' : _token,
          onboardingCompleted: true,
          deviceName: '本机电脑',
          languageCode: languageCode,
          networkId: primaryRoom ? _roomId : defaultNetworkId,
          overlayCidr: primaryRoom ? '10.21.1.0/24' : defaultOverlayCidr,
        ),
      );
      if (primaryRoom) {
        await settings.updateSettings(
          selectRoomSettings(
            settings.settings,
            FriendRoom.fromJson(_room(role)),
          ),
        );
      }
    });
    final parallel = ParallelRooms(
      readSettings: () => settings.settings,
      supported: snapshot != null || canConnect,
      refreshInterval: enableDaemonPolling
          ? const Duration(seconds: 5)
          : Duration.zero,
      runtimeFactory: (_) => _RoomRuntime(
        snapshot ??
            DiagnosticsSnapshot.fromJson({
              'network_id': _roomId,
              'node_id': 'local',
              'virtual_ip': '10.21.1.2',
              'peers': [],
            }),
      ),
    );
    if (snapshot != null) {
      await parallel.connect(FriendRoom.fromJson(_room(role)));
    }
    final diagnostics = _RoomDiagnostics();
    final daemon = _RoomDaemon(diagnostics, localIdentity: localIdentity);
    final status = _PulsingStatusStore(
      parallelRooms: parallel,
      settingsStore: settings,
      diagnosticsApi: diagnostics,
      daemonController: daemon,
      enableFreshnessTimer: false,
    );
    onStores?.call(settings, status, daemon, parallel);
    onStatusPulse?.call(status.pulse);
    final api = _FakeRoomApi(role: role, empty: empty, controls: controls);
    configureApi?.call(api);
    addTearDown(() {
      api.close();
      status.dispose();
      settings.dispose();
      dir.deleteSync(recursive: true);
    });
    await tester.pumpWidget(
      MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: theme ?? ThemeData(platform: platform),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(
            textScaler: TextScaler.linear(textScale),
            disableAnimations: disableAnimations,
          ),
          child: history == null
              ? child!
              : TrafficHistoryScope(
                  store: history,
                  settings: settings.settings,
                  onRefresh: () {},
                  child: child!,
                ),
        ),
        home: shell
            ? P2WlanShell(
                settingsStore: settings,
                statusStore: status,
                roomInvitation: invitation,
                capabilities: PlatformCapabilities.fromPlatform(
                  canConnect ? 'linux' : 'ios',
                ),
              )
            : RoomsPage(
                settingsStore: settings,
                statusStore: status,
                api: api,
                embedded: embedded,
                onReauthenticate: onReauthenticate,
                onRoomRefreshed: onRoomRefreshed,
                capabilities: PlatformCapabilities.fromPlatform(
                  canConnect ? 'linux' : 'ios',
                ),
                initialInvitation: invitation,
                initialRoomId: initialRoomId,
                initialDeviceId: initialDeviceId,
                onInitialDeviceOpened: onInitialDeviceOpened,
                onDeviceDetailsClosed: onDeviceDetailsClosed,
              ),
      ),
    );
    if (settleInitial) await tester.pumpAndSettle();
    if (enterRoom &&
        !empty &&
        invitation == null &&
        !shell &&
        !primaryRoom &&
        initialRoomId == null) {
      await tester.tap(find.byKey(const ValueKey('room-card-$_roomId')));
      await tester.pumpAndSettle();
    }
    return api;
  }

  testWidgets(
    'signed-out Rooms asks for sign-in without implying an expired session',
    (tester) async {
      var signIns = 0;
      final api = await pump(
        tester,
        signedOut: true,
        enterRoom: false,
        platform: TargetPlatform.macOS,
        onReauthenticate: () => signIns++,
      );
      expect(find.byKey(const Key('room-signed-out')), findsOneWidget);
      expect(find.byKey(const Key('room-session-expired')), findsNothing);
      expect(find.byKey(const Key('room-empty')), findsNothing);
      expect(find.text('重试验证登录'), findsNothing);
      expect(find.textContaining('主网络状态请到首页查看'), findsOneWidget);
      await tester.tap(find.text('登录'));
      expect(signIns, 1);
      expect(api.listCalls, 0);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'room expiry does not report zero rooms or a primary network disconnect',
    (tester) async {
      late _RoomDaemon daemon;
      final api = await pump(
        tester,
        enterRoom: false,
        empty: true,
        platform: TargetPlatform.linux,
        onReauthenticate: () {},
        onStores: (_, status, d, _) {
          daemon = d;
          status.snapshotOverride = DiagnosticsSnapshot.fromJson({
            'network_id': defaultNetworkId,
            'node_id': 'desktop',
            'virtual_ip': '10.20.0.2',
          });
        },
        configureApi: (api) => api.listException = _expired,
      );
      expect(find.byKey(const Key('room-session-expired')), findsOneWidget);
      expect(find.textContaining('我的房间'), findsNothing);
      expect(find.text('创建房间'), findsNothing);
      expect(find.text('未连接'), findsNothing);
      expect(find.byKey(const Key('room-empty')), findsNothing);
      api.listException = null;
      await tester.tap(find.text('重试验证登录'));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('room-empty')), findsOneWidget);
      expect(find.text('加入房间'), findsOneWidget);
      expect(find.text('创建房间'), findsOneWidget);
      expect(daemon.stopCalls, 0);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'desktop keeps member latency separate from local connection and copies the room code',
    (tester) async {
      tester.view.physicalSize = const Size(1024, 768);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      String? clipboard;
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') {
          clipboard = call.arguments['text'] as String;
        }
        return null;
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
      );
      final api = await pump(
        tester,
        role: 'member',
        enterRoom: false,
        platform: TargetPlatform.macOS,
        snapshot: _snapshot(),
        configureApi: (api) => api.ownerOnline = true,
      );
      expect(find.textContaining('已加入'), findsOneWidget);
      expect(find.text('部分链路已建立'), findsOneWidget);
      expect(find.text('18 ms'), findsOneWidget);
      await tester.tap(find.byTooltip('复制房间号'));
      await tester.pumpAndSettle();
      expect(clipboard, '12345678');
      expect(find.text('返回房间'), findsNothing);
      api.listException = _expired;
      await tester.tap(find.byTooltip('刷新房间'));
      await tester.pumpAndSettle();
      expect(find.text('部分链路已建立'), findsOneWidget);
      expect(find.text('18 ms'), findsNothing);
      expect(find.textContaining('台设备在线'), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('desktop builds only visible room rows and the scroll cache', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1024, 600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await pump(
      tester,
      enterRoom: false,
      platform: TargetPlatform.windows,
      configureApi: (api) {
        api.roomListOverride = List.generate(
          120,
          (i) => FriendRoom.fromJson({
            ..._room('member'),
            'id': 'room-${i.toRadixString(16).padLeft(32, '0')}',
            'name': 'Room $i',
            'member_count': 2,
            'online_member_count': 1,
          }),
        );
      },
    );
    expect(find.text('Room 0'), findsOneWidget);
    expect(find.text('Room 119'), findsNothing);
    // Mixed-height rows refine their maximum extent as they are laid out.
    await tester.scrollUntilVisible(find.text('Room 119'), 540, maxScrolls: 60);
    await tester.pumpAndSettle();
    expect(find.text('Room 119'), findsOneWidget);
    expect(find.text('Room 0'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    '200% room form can recover, validate and cancel on a 320px phone',
    (tester) async {
      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final api = await pump(
        tester,
        empty: true,
        platform: TargetPlatform.android,
        languageCode: 'en',
        textScale: 2,
        disableAnimations: true,
      );
      await tester.ensureVisible(find.text('Join room'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Join room'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(const ValueKey('房间号')), '123');
      await tester.tap(find.text('Confirm'));
      await tester.pumpAndSettle();
      expect(api.calls, isEmpty);
      expect(find.text('Room code or invitation link'), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'expired room login pauses polling, keeps context and permits local disconnect',
    (tester) async {
      var reauthenticationCalls = 0;
      late VoidCallback statusPulse;
      late ParallelRooms parallel;
      final api = await pump(
        tester,
        canConnect: true,
        snapshot: _snapshot(),
        onReauthenticate: () => reauthenticationCalls++,
        onStatusPulse: (pulse) => statusPulse = pulse,
        onStores: (_, _, _, rooms) => parallel = rooms,
      );
      api.listException = _expired;
      await tester.tap(find.byTooltip('刷新房间'));
      await tester.pumpAndSettle();
      expect(find.textContaining('自动刷新已暂停'), findsOneWidget);
      expect(find.text('10.21.1.3'), findsOneWidget);
      expect(find.byKey(const ValueKey('retry-room-roster')), findsOneWidget);
      final callsAfterFailure = api.listCalls;
      statusPulse();
      await tester.pump(const Duration(seconds: 30));
      await tester.pumpAndSettle();
      expect(api.listCalls, callsAfterFailure);
      await tester.ensureVisible(find.text('重新登录'));
      await tester.tap(find.text('重新登录'));
      expect(reauthenticationCalls, 1);
      final connection = find.byKey(
        const ValueKey('room-detail-connection-$_roomId'),
      );
      await tester.ensureVisible(connection);
      await tester.pumpAndSettle();
      expect(tester.widget<FilledButton>(connection).onPressed, isNotNull);
      await tester.tap(connection);
      await tester.pumpAndSettle();
      expect(parallel.session(_roomId), isNull);
      expect(api.listCalls, callsAfterFailure);
      expect(tester.widget<FilledButton>(connection).onPressed, isNull);
      api.listException = null;
      await tester.ensureVisible(find.text('重试验证登录'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('重试验证登录'));
      await tester.pumpAndSettle();
      expect(find.text('重新登录'), findsNothing);
      final callsAfterRecovery = api.listCalls;
      expect(callsAfterRecovery, callsAfterFailure + 1);
      await tester.pump(const Duration(seconds: 6));
      await tester.pumpAndSettle();
      expect(api.listCalls, greaterThan(callsAfterRecovery));
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('an older refresh cannot clear a newer authentication failure', (
    tester,
  ) async {
    final api = await pump(tester, onReauthenticate: () {});
    final mutation = Completer<Map<String, dynamic>>();
    api.pendingMutation = mutation;
    await tester.ensureVisible(find.text('房间设置'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('房间设置'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('锁定新成员加入'));
    await tester.tap(find.text('锁定新成员加入'));
    await tester.pump();
    final oldList = Completer<List<FriendRoom>>();
    api.pendingList = oldList;
    // Pull-to-refresh can start while a server mutation is pending. Its view
    // generation is newer, but its authentication evidence is still older.
    final refresh = tester
        .widget<RefreshIndicator>(find.byType(RefreshIndicator))
        .onRefresh();
    await tester.pump();
    mutation.completeError(_expired);
    await tester.pumpAndSettle();
    expect(find.text('重新登录'), findsOneWidget);
    api.pendingList = null;
    oldList.complete([FriendRoom.fromJson(_room('owner'))]);
    await refresh;
    await tester.pumpAndSettle();
    expect(find.text('重新登录'), findsOneWidget);
    expect(find.byKey(const ValueKey('retry-room-roster')), findsOneWidget);
    final calls = api.listCalls;
    await tester.pump(const Duration(seconds: 15));
    await tester.pumpAndSettle();
    expect(api.listCalls, calls);
    api.rosterError = '成员信息仍暂不可用';
    await tester.ensureVisible(find.text('重试验证登录'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('重试验证登录'));
    await tester.pumpAndSettle();
    expect(find.text('重新登录'), findsOneWidget);
    api.rosterError = null;
    api.inviteError = '邀请信息仍暂不可用';
    await tester.ensureVisible(find.text('重试验证登录'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('重试验证登录'));
    await tester.pumpAndSettle();
    expect(find.text('重新登录'), findsOneWidget);
    api.inviteError = null;
    await tester.ensureVisible(find.text('重试验证登录'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('重试验证登录'));
    await tester.pumpAndSettle();
    expect(find.text('重新登录'), findsNothing);
    final recoveredCalls = api.listCalls;
    await tester.pump(const Duration(seconds: 6));
    await tester.pumpAndSettle();
    expect(api.listCalls, greaterThan(recoveredCalls));
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  for (final source in ['roster', 'invites']) {
    testWidgets(
      '$source authentication failure offers login and pauses automatic retries',
      (tester) async {
        final api = await pump(
          tester,
          enterRoom: source != 'roster',
          onReauthenticate: () {},
          configureApi: (api) {
            if (source == 'roster') {
              api.rosterException = _expired;
            } else {
              api.inviteException = _expired;
            }
          },
        );
        expect(find.text('重新登录'), findsOneWidget);
        expect(find.text('和好友连接到同一房间'), findsNothing);
        expect(find.textContaining('尚未生成邀请'), findsNothing);
        final calls = api.listCalls;
        await tester.pump(const Duration(seconds: 15));
        await tester.pumpAndSettle();
        expect(api.listCalls, calls);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }

  testWidgets(
    'join authentication failure closes its form and offers the shared recovery action',
    (tester) async {
      final api = await pump(tester, empty: true, onReauthenticate: () {});
      api.joinException = _expired;
      await tester.tap(find.text('加入房间'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(const ValueKey('房间号')), '12345678');
      await tester.enterText(find.byKey(const ValueKey('房间密码')), 'password123');
      await tester.tap(find.text('确认'));
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      expect(find.text('重新登录'), findsOneWidget);
      expect(find.text('返回房间'), findsNothing);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'server mutation authentication failure is kept as a recovery state',
    (tester) async {
      final api = await pump(tester, onReauthenticate: () {});
      api.mutationException = _expired;
      await tester.ensureVisible(find.text('房间设置'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('房间设置'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('锁定新成员加入'));
      await tester.tap(find.text('锁定新成员加入'));
      await tester.pumpAndSettle();
      expect(find.text('重新登录'), findsOneWidget);
      final calls = api.listCalls;
      await tester.pump(const Duration(seconds: 15));
      await tester.pumpAndSettle();
      expect(api.listCalls, calls);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'banned accounts use full unique IDs and repeat the chosen target before unbanning',
    (tester) async {
      tester.view.physicalSize = const Size(360, 1000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      const first = 'account-shared-prefix-00000000-aaaaaaaa';
      const second = 'account-shared-prefix-00000000-bbbbbbbb';
      final api = await pump(
        tester,
        textScale: 2,
        configureApi: (api) => api.bannedUserIds.addAll([first, second]),
      );
      await tester.ensureVisible(find.text('邀请管理'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('邀请管理'));
      await tester.pumpAndSettle();
      expect(find.text(first), findsOneWidget);
      expect(find.text(second), findsOneWidget);
      final action = find.byTooltip('解除账号 $second 的封禁');
      expect(tester.getSize(find.text(second)).width, greaterThan(260));
      expect(
        tester.getTopLeft(action).dy,
        greaterThan(tester.getBottomLeft(find.text(second)).dy),
      );
      await tester.ensureVisible(action);
      await tester.pumpAndSettle();
      await tester.tap(action);
      await tester.pumpAndSettle();
      expect(find.textContaining('解除账号 $second 的封禁后'), findsOneWidget);
      expect(find.textContaining('解除账号 $first 的封禁后'), findsNothing);
      await tester.tap(find.text('确认'));
      await tester.pumpAndSettle();
      expect(
        api.calls.where((call) => call.startsWith('DELETE $_roomId/bans/')),
        ['DELETE $_roomId/bans/$second null'],
      );
      expect(api.bannedUserIds, [first]);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  for (final restoreToken in [false, true]) {
    testWidgets(
      'late authentication failure cannot pause another session (restore token: $restoreToken)',
      (tester) async {
        late SettingsStore settings;
        final api = await pump(
          tester,
          enterRoom: false,
          onReauthenticate: () {},
          onStores: (store, _, _, _) => settings = store,
        );
        final pending = Completer<List<FriendRoom>>();
        api.pendingList = pending;
        await tester.tap(find.byTooltip('刷新房间'));
        await tester.pump();
        await tester.runAsync(() async {
          await settings.updateSettings(
            settings.settings.copyWith(authToken: '${_token}new'),
          );
          if (restoreToken) {
            await settings.updateSettings(
              settings.settings.copyWith(authToken: _token),
            );
          }
        });
        api.pendingList = null;
        pending.completeError(_expired);
        await tester.pumpAndSettle();
        expect(find.text('重新登录'), findsNothing);
        expect(find.textContaining('自动刷新已暂停'), findsNothing);
        if (restoreToken) {
          final calls = api.listCalls;
          await tester.pump(const Duration(seconds: 6));
          await tester.pumpAndSettle();
          expect(api.listCalls, greaterThan(calls));
        }
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }

  testWidgets(
    'authentication wording without its typed code does not stop polling',
    (tester) async {
      final api = await pump(tester, enterRoom: false, onReauthenticate: () {});
      api.listError = _expired.message;
      await tester.tap(find.byTooltip('刷新房间'));
      await tester.pumpAndSettle();
      expect(find.text('重新登录'), findsNothing);
      final calls = api.listCalls;
      await tester.pump(const Duration(seconds: 6));
      await tester.pumpAndSettle();
      expect(api.listCalls, greaterThan(calls));
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('creation waits until initial ownership is known', (
    tester,
  ) async {
    final pending = Completer<List<FriendRoom>>();
    await pump(
      tester,
      empty: true,
      enterRoom: false,
      settleInitial: false,
      configureApi: (api) => api.pendingList = pending,
    );
    final create = find.widgetWithText(FilledButton, '创建房间');
    expect(tester.widget<FilledButton>(create).onPressed, isNull);
    expect(
      tester
          .widget<LinearProgressIndicator>(find.byType(LinearProgressIndicator))
          .semanticsLabel,
      '正在加载房间',
    );
    final slot = find.byKey(const Key('room-progress-slot'));
    final bounds = tester.getRect(slot);
    pending.complete([]);
    await tester.pumpAndSettle();
    expect(tester.getRect(slot), bounds);
    expect(find.byType(LinearProgressIndicator), findsNothing);
    expect(tester.widget<FilledButton>(create).onPressed, isNotNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('password visibility preserves the entered join credential', (
    tester,
  ) async {
    final api = await pump(tester, empty: true);
    await tester.tap(find.text('加入房间'));
    await tester.pumpAndSettle();
    final roomCode = find.byKey(const ValueKey('房间号'));
    await tester.enterText(roomCode, '1234 5678');
    await tester.testTextInput.receiveAction(TextInputAction.next);
    await tester.pump();
    final password = find.byKey(const ValueKey('房间密码'));
    final input = find.descendant(
      of: password,
      matching: find.byType(EditableText),
    );
    expect(tester.widget<EditableText>(input).focusNode.hasFocus, isTrue);
    await tester.enterText(password, 'password123');
    final field = find.descendant(
      of: find.byKey(const ValueKey('房间密码')),
      matching: find.byType(TextField),
    );
    expect(tester.widget<TextField>(field).obscureText, isTrue);
    await tester.tap(find.byTooltip('显示房间密码'));
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(field).obscureText, isFalse);
    expect(tester.widget<TextField>(field).controller!.text, 'password123');
    expect(find.byTooltip('隐藏房间密码'), findsOneWidget);
    await tester.tap(find.text('确认'));
    await tester.pumpAndSettle();
    expect(api.calls, contains('join:12345678:password123:null'));
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('incomplete snapshot revisions hide live room paths and RTT', (
    tester,
  ) async {
    await pump(tester, snapshot: _snapshot(capturedMismatch: true));
    final strings = AppStrings.fromCode('zh-Hans');
    final device = find.byKey(const ValueKey('room-device-device-1'));
    expect(find.text('18 ms'), findsNothing);
    expect(find.text(strings.p2pDirectLabel), findsNothing);
    expect(
      find.descendant(of: device, matching: find.byType(PeerPathIndicator)),
      findsOneWidget,
    );
    expect(
      find.descendant(of: device, matching: find.text(strings.stale)),
      findsOneWidget,
    );
    expect(
      find.descendant(of: device, matching: find.text('状态待更新')),
      findsNothing,
    );
    expect(find.text('状态待更新'), findsWidgets);
    await tester.ensureVisible(
      find.byKey(const ValueKey('room-device-device-1')),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('room-device-device-1')));
    await tester.pumpAndSettle();
    expect(find.text('18 ms'), findsNothing);
    expect(find.textContaining('房间数据：状态待更新'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('summary without roster explains unavailable owner latency', (
    tester,
  ) async {
    await pump(
      tester,
      role: 'member',
      enterRoom: false,
      snapshot: _snapshot(),
      configureApi: (api) => api.summaries = true,
    );
    expect(find.text('进入房间后查看'), findsOneWidget);
    expect(find.text('未测得'), findsNothing);
    expect(find.text('18 ms'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  for (final lateCopy in [false, true]) {
    testWidgets(
      'invitation copy handles ${lateCopy ? 'a newer modal' : 'clipboard failure'}',
      (tester) async {
        final copied = Completer<Object?>();
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(SystemChannels.platform, (call) async {
              if (call.method == 'Clipboard.setData') {
                if (lateCopy) return copied.future;
                throw PlatformException(code: 'clipboard_unavailable');
              }
              return null;
            });
        addTearDown(
          () => TestDefaultBinaryMessengerBinding
              .instance
              .defaultBinaryMessenger
              .setMockMethodCallHandler(SystemChannels.platform, null),
        );
        final api = await pump(tester);
        final invite = Completer<Map<String, dynamic>>();
        api.pendingInvite = invite;
        await tester.tap(find.text('生成邀请'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('确认'));
        await tester.pump();
        invite.complete({'invite_token': 'a' * 64});
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        expect(find.text('分享房间'), findsOneWidget);
        await tester.tap(find.text('复制邀请链接'));
        await tester.pump();
        if (lateCopy) {
          final navigator = Navigator.of(tester.element(find.text('分享房间')));
          unawaited(
            navigator.push<void>(
              MaterialPageRoute(
                builder: (_) => const Scaffold(body: Text('新页面仍保留')),
              ),
            ),
          );
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 300));
          copied.complete(null);
          await tester.pump();
          expect(find.text('新页面仍保留'), findsOneWidget);
          navigator.pop();
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 300));
        } else {
          expect(find.text('复制失败，请手动选择并复制'), findsOneWidget);
        }
        expect(find.text('分享房间'), findsOneWidget);
        expect(tester.takeException(), isNull);
        Navigator.of(tester.element(find.byType(RoomsPage)))
            .popUntil((route) => route.isFirst);
        await tester.pumpAndSettle();
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }

  testWidgets(
    'medium room cards and device rows keep compact readable spacing',
    (tester) async {
      tester.view.physicalSize = const Size(604, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await pump(tester, enterRoom: false, canConnect: true);
      expect(
        tester.getSize(find.byKey(const ValueKey('room-card-$_roomId'))).height,
        lessThanOrEqualTo(175),
      );
      expect(find.text('我是房主'), findsNothing);
      await tester.tap(find.byKey(const ValueKey('room-card-$_roomId')));
      await tester.pumpAndSettle();
      expect(
        tester
            .getSize(find.byKey(const ValueKey('room-device-device-1')))
            .height,
        lessThanOrEqualTo(120),
      );
      expect(find.text('10.21.1.3'), findsOneWidget);
      expect(
        tester
            .getTopLeft(find.byKey(const ValueKey('room-device-device-1')))
            .dy,
        lessThan(tester.getTopLeft(find.text('我 · 房主 · 0 台设备')).dy),
      );
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('desktop room cards cap width and align connection actions', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1280, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    const secondId = 'room-1123456789abcdef0123456789abcdef';
    await pump(
      tester,
      enterRoom: false,
      platform: TargetPlatform.macOS,
      role: 'member',
      canConnect: true,
      snapshot: _snapshot(),
      configureApi: (api) =>
          api.pendingList = Completer<List<FriendRoom>>()
            ..complete([
              for (final id in [_roomId, secondId])
                FriendRoom.fromJson({
                  ..._room('member'),
                  'id': id,
                  'member_count': 2,
                  'online_member_count': 1,
                }),
            ]),
    );
    final first = find.byKey(const ValueKey('room-card-$_roomId'));
    final second = find.byKey(const ValueKey('room-card-$secondId'));
    expect(find.text('本机已连接 1 个房间'), findsOneWidget);
    expect(find.text('已加入 1 个房间'), findsOneWidget);
    expect(
      find.descendant(of: second, matching: find.textContaining('2 位成员')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: second, matching: find.text('本机未连接')),
      findsOneWidget,
    );
    expect(tester.getSize(first).width, closeTo(1040, 1));
    expect(tester.getSize(first).height, lessThan(100));
    expect(tester.getSize(first).width, tester.getSize(second).width);
    expect(tester.getTopLeft(first).dx, closeTo(120, 1));
    expect(tester.getTopLeft(second).dx, closeTo(120, 1));
    expect(
      tester.getTopLeft(second).dy,
      greaterThan(tester.getBottomLeft(first).dy),
    );
    final disconnect = find.byKey(
      const ValueKey('room-card-connection-$_roomId'),
    );
    final connect = find.byKey(
      const ValueKey('room-card-connection-$secondId'),
    );
    expect(tester.widget(disconnect), isA<OutlinedButton>());
    expect(tester.widget(connect), isA<FilledButton>());
    expect(tester.getSize(disconnect).width, closeTo(88, 1));
    expect(tester.getSize(connect).width, closeTo(88, 1));
    expect(tester.getTopLeft(disconnect).dx, tester.getTopLeft(connect).dx);
    expect(
      find.descendant(of: second, matching: find.text('房主离线')),
      findsOneWidget,
    );
    final indicator = find
        .descendant(of: second, matching: find.byType(AnimatedContainer))
        .first;
    Focus.of(tester.element(indicator)).requestFocus();
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(find.text('返回房间'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('embedded rooms refresh without an inline button', (
    tester,
  ) async {
    final updates = <DateTime>[];
    final api = await pump(
      tester,
      enterRoom: false,
      embedded: true,
      onRoomRefreshed: updates.add,
      platform: TargetPlatform.macOS,
    );
    final rooms = tester.state<RoomsPageState>(find.byType(RoomsPage));
    expect(find.byTooltip('刷新房间'), findsNothing);
    expect(updates, [rooms.lastRoomRefreshAt]);
    final calls = api.listCalls;
    await rooms.refreshRooms();
    await tester.pumpAndSettle();
    expect(api.listCalls, calls + 1);
    expect(updates, hasLength(2));
    final lastSuccessfulRefresh = rooms.lastRoomRefreshAt;

    api.listError = '房间列表暂时不可用';
    await rooms.refreshRooms();
    await tester.pumpAndSettle();
    expect(api.listCalls, calls + 2);
    expect(updates, hasLength(2));
    expect(rooms.lastRoomRefreshAt, lastSuccessfulRefresh);
    expect(find.byTooltip('重试加载房间列表'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('desktop shell refresh and F5 load the active room catalog', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1280, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final catalog = _RoomCatalogClient();
    await HttpOverrides.runZoned(() async {
      await pump(tester, shell: true, platform: TargetPlatform.macOS);
      await tester.tap(find.byKey(const Key('sidebar-interconnect')));
      await tester.pumpAndSettle();
      expect(find.text('联机房间 1'), findsOneWidget);
      expect(find.byTooltip('刷新房间'), findsNothing);

      final refresh = find.byKey(const Key('shell-refresh'));
      expect(refresh, findsOneWidget);
      await tester.tap(refresh);
      await tester.pumpAndSettle();
      expect(find.text('联机房间 1'), findsNothing);
      expect(find.text('联机房间 2'), findsOneWidget);

      await tester.sendKeyEvent(LogicalKeyboardKey.f5);
      await tester.pumpAndSettle();
      expect(find.text('联机房间 2'), findsNothing);
      expect(find.text('联机房间 3'), findsOneWidget);
      expect(catalog.listCalls, 3);
      await tester.pumpWidget(const SizedBox.shrink());
    }, createHttpClient: (_) => catalog);
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

  testWidgets('desktop refresh adopts a silent room refresh in flight', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1280, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final catalog = _RoomCatalogClient();
    await HttpOverrides.runZoned(() async {
      await pump(tester, shell: true, platform: TargetPlatform.macOS);
      await tester.tap(find.byKey(const Key('sidebar-interconnect')));
      await tester.pumpAndSettle();
      expect(find.text('联机房间 1'), findsOneWidget);
      final pending = Completer<void>();
      catalog.pendingList = pending;
      await tester.pump(const Duration(seconds: 6));
      expect(catalog.listCalls, 2);
      expect(find.byType(LinearProgressIndicator), findsNothing);
      final refresh = find.byKey(const Key('shell-refresh'));
      await tester.tap(refresh);
      await tester.pump();
      expect(tester.widget<IconButton>(refresh).onPressed, isNull);
      expect(find.byType(LinearProgressIndicator), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.f5);
      await tester.pump();
      expect(catalog.listCalls, 2);
      pending.complete();
      catalog.pendingList = null;
      await tester.pumpAndSettle();
      expect(find.text('联机房间 2'), findsOneWidget);
      expect(tester.widget<IconButton>(refresh).onPressed, isNotNull);
      expect(find.byType(LinearProgressIndicator), findsNothing);
      expect(catalog.listCalls, 2);
      await tester.pumpWidget(const SizedBox.shrink());
    }, createHttpClient: (_) => catalog);
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

  testWidgets('compact desktop room row preserves the local connect action', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(604, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await pump(
      tester,
      enterRoom: false,
      canConnect: true,
      textScale: 1.5,
      platform: TargetPlatform.macOS,
    );
    final row = find.byKey(const ValueKey('room-card-$_roomId'));
    final connection = find.byKey(
      const ValueKey('room-card-connection-$_roomId'),
    );
    expect(tester.getSize(row).width, closeTo(556, 1));
    expect(tester.getTopLeft(row).dx, closeTo(24, 1));
    expect(tester.getRect(row).contains(tester.getCenter(connection)), isTrue);
    expect(tester.widget<FilledButton>(connection).onPressed, isNotNull);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'room back aligns to the content and header action keeps focus on resize',
    (tester) async {
      tester.view.physicalSize = const Size(1440, 1300);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await pump(tester, snapshot: _snapshot());
      final heading = find.byKey(
        const ValueKey('room-detail-heading-$_roomId'),
      );
      final back = find.byKey(const ValueKey('rooms-detail-back'));
      expect(
        tester.getTopLeft(back).dx,
        closeTo(tester.getTopLeft(heading).dx, 1),
      );
      final node = Focus.of(tester.element(find.text('生成邀请')));
      node.requestFocus();
      await tester.pump();
      expect(node.hasFocus, isTrue);
      tester.view.physicalSize = const Size(390, 1300);
      await tester.pumpAndSettle();
      expect(
        tester.getTopLeft(back).dx,
        closeTo(tester.getTopLeft(heading).dx, 1),
      );
      expect(Focus.of(tester.element(find.text('邀请'))), same(node));
      expect(node.hasFocus, isTrue);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('room connection disclosure stays open across width changes', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1440, 1300);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await pump(tester, snapshot: _snapshot());
    final options = find.byKey(
      const ValueKey('room-connection-options-$_roomId'),
    );
    final info = find.descendant(of: options, matching: find.text('房间网段'));
    final side = find.byKey(const ValueKey('room-workspace-side-$_roomId'));
    final devices = find.byKey(const ValueKey('room-workspace-main-$_roomId'));
    final originalState = tester.state(options);
    await tester.ensureVisible(options);
    await tester.tap(
      find.descendant(of: options, matching: find.text('连接与自动连接')),
    );
    await tester.pumpAndSettle();
    expect(info, findsOneWidget);
    expect(
      tester.getTopLeft(side).dx,
      greaterThan(tester.getTopRight(devices).dx),
    );
    final management = find.byKey(const ValueKey('room-members-$_roomId'));
    expect(
      tester.getTopLeft(management).dy - tester.getBottomLeft(devices).dy,
      lessThanOrEqualTo(24),
    );
    tester.view.physicalSize = const Size(900, 1300);
    await tester.pumpAndSettle();
    expect(
      tester.getTopLeft(side).dy,
      greaterThan(tester.getBottomLeft(devices).dy),
    );
    expect(
      tester.getTopLeft(management).dy,
      greaterThanOrEqualTo(tester.getBottomLeft(side).dy),
    );
    expect(tester.state(options), same(originalState));
    expect(info, findsOneWidget);
    tester.view.physicalSize = const Size(1440, 1300);
    await tester.pumpAndSettle();
    expect(tester.state(options), same(originalState));
    expect(info, findsOneWidget);
    // Independently expand each sibling. None may read another tile's
    // boolean state or overwrite the ListView's numeric scroll position.
    final siblingTitles = [
      ('成员管理 · 2', '房主', 'room-members'),
      ('房间设置', '锁定新成员加入', 'room-settings'),
      ('邀请管理', '尚未生成邀请；已生成链接的凭证不会再次返回。', 'room-invites'),
    ];
    for (final (title, detail, key) in siblingTitles) {
      final tile = find.byKey(ValueKey('$key-$_roomId'));
      final child = find.descendant(of: tile, matching: find.text(detail));
      expect(child, findsNothing);
      await tester.ensureVisible(find.text(title));
      await tester.pumpAndSettle();
      await tester.tap(find.text(title));
      await tester.pumpAndSettle();
      expect(child, findsOneWidget);
    }
    tester.view.physicalSize = const Size(390, 1300);
    await tester.pumpAndSettle();
    expect(tester.state(options), same(originalState));
    expect(info, findsOneWidget);
    for (final (title, detail, key) in siblingTitles.reversed) {
      final tile = find.byKey(ValueKey('$key-$_roomId'));
      final child = find.descendant(of: tile, matching: find.text(detail));
      expect(child, findsOneWidget);
      await tester.ensureVisible(find.text(title));
      await tester.pumpAndSettle();
      await tester.tap(find.text(title));
      await tester.pumpAndSettle();
      expect(child, findsNothing);
      expect(info, findsOneWidget);
    }
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  for (final windowWidth in [1440.0, 900.0, 390.0]) {
    testWidgets('room workspace keeps devices primary at width $windowWidth', (
      tester,
    ) async {
      tester.view.physicalSize = Size(windowWidth, 1100);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await pump(tester, snapshot: _snapshot());
      final heading = find.byKey(
        const ValueKey('room-detail-heading-$_roomId'),
      );
      expect(
        find.ancestor(of: heading, matching: find.byType(Card)),
        findsNothing,
      );
      final devices = find.byKey(
        const ValueKey('room-workspace-main-$_roomId'),
      );
      final statistics = find.byKey(
        const ValueKey('room-workspace-side-$_roomId'),
      );
      if (windowWidth >= 1440) {
        expect(
          tester.getTopLeft(statistics).dx,
          greaterThan(tester.getTopRight(devices).dx),
        );
        expect(
          tester.getTopLeft(statistics).dy,
          closeTo(tester.getTopLeft(devices).dy, 1),
        );
        expect(tester.getSize(statistics).width, closeTo(340, 1));
      } else {
        expect(
          tester.getTopLeft(statistics).dy,
          greaterThan(tester.getBottomLeft(devices).dy),
        );
        expect(
          tester.getSize(statistics).width,
          closeTo(tester.getSize(devices).width, 1),
        );
      }
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets('phone room rows separate identity, IP and link quality', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await pump(tester, snapshot: _snapshot());
    final row = find.byKey(const ValueKey('room-device-device-1'));
    Finder within(Finder match) => find.descendant(of: row, matching: match);
    final name = within(find.text('好友电脑'));
    final status = within(find.text('在线'));
    final ip = within(find.text('10.21.1.3'));
    final path = within(
      find.text(AppStrings.fromCode('zh-Hans').p2pDirectLabel),
    );
    final summary = find.byKey(const ValueKey('room-data-status-summary'));
    expect(summary, findsOneWidget);
    expect(
      find.descendant(of: summary, matching: find.text('数据状态未验证')),
      findsOneWidget,
    );
    expect(within(find.text('数据状态未验证')), findsNothing);
    final semantics = tester.ensureSemantics();
    try {
      final rowSemantics = tester.getSemantics(
        find.descendant(of: row, matching: find.byType(Semantics)).first,
      );
      expect(rowSemantics.label, contains('数据状态未验证'));
      expect(rowSemantics.label, contains('成员'));
    } finally {
      semantics.dispose();
    }
    expect(tester.getTopLeft(name).dy, lessThan(tester.getTopLeft(ip).dy));
    expect(tester.getTopLeft(status).dy, lessThan(tester.getTopLeft(ip).dy));
    expect(tester.getTopLeft(ip).dy, lessThan(tester.getTopLeft(path).dy));
    expect(tester.getTopLeft(summary).dy, lessThan(tester.getTopLeft(name).dy));
    expect(within(find.byTooltip('复制 IP')), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('current and saved room traffic share one statistics surface', (
    tester,
  ) async {
    final history = TrafficHistoryStore(persistent: false);
    await history.load();
    addTearDown(history.dispose);
    await pump(tester, history: history, snapshot: _trafficSnapshot());
    final current = find
        .ancestor(
          of: find.byKey(const ValueKey('room-traffic-$_roomId-total')),
          matching: find.byType(Card),
        )
        .first;
    final saved = find
        .ancestor(
          of: find.byKey(const ValueKey('traffic-history-total')),
          matching: find.byType(Card),
        )
        .first;
    expect(tester.element(current), tester.element(saved));
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  for (final restoreToken in [false, true]) {
    testWidgets(
      'old device response cannot disconnect a replacement session (restore token: $restoreToken)',
      (tester) async {
        late SettingsStore settings;
        late ParallelRooms parallel;
        final api = await pump(
          tester,
          role: 'member',
          controls: true,
          canConnect: true,
          localIdentity: true,
          snapshot: _snapshot(),
          onStores: (store, _, _, rooms) {
            settings = store;
            parallel = rooms;
          },
        );
        final response = Completer<Map<String, dynamic>>();
        api.pendingDeviceAction = response;
        await tester.ensureVisible(find.byTooltip('管理设备'));
        await tester.pumpAndSettle();
        await tester.tap(find.byTooltip('管理设备'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('断开此设备'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('确认'));
        await tester.pump();
        expect(
          api.calls.where(
            (call) => call.contains('device-access/access-one/disconnect'),
          ),
          hasLength(1),
        );
        await tester.runAsync(() async {
          await settings.updateSettings(
            settings.settings.copyWith(authToken: '${_token}new'),
          );
          if (restoreToken) {
            await settings.updateSettings(
              settings.settings.copyWith(authToken: _token),
            );
          }
          await parallel.stopAll();
          final connected = await parallel.connect(
            FriendRoom.fromJson(_room('member')),
          );
          expect(connected.ok, isTrue, reason: connected.message);
        });
        final replacement = parallel.session(_roomId)!;
        final runtime = replacement.runtime as _RoomRuntime;
        response.complete({'success': true});
        await tester.pumpAndSettle();
        expect(identical(parallel.session(_roomId), replacement), isTrue);
        expect(runtime.stopCalls, 0);
        expect(
          (await parallel.connectionPreference(replacement.plan.room)).wanted,
          isTrue,
        );
        expect(find.text('断开此设备：已完成'), findsNothing);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }

  testWidgets(
    'old primary-stop completion cannot reset a replacement room configuration',
    (tester) async {
      late SettingsStore settings;
      late _RoomDaemon daemon;
      late ParallelRooms parallel;
      await pump(
        tester,
        primaryRoom: true,
        canConnect: true,
        onStores: (store, _, controller, rooms) {
          settings = store;
          daemon = controller;
          parallel = rooms;
        },
      );
      final stopped = Completer<DaemonCommandResult>();
      daemon.pendingStop = stopped;
      await tester.tap(
        find.byKey(const ValueKey('room-detail-connection-$_roomId')),
      );
      await tester.pump();
      expect(daemon.stopCalls, 1);
      // Model an externally replaced session while an old platform call is pending.
      settings.applySessionChange = null;
      await tester.runAsync(() async {
        await settings.updateSettings(
          settings.settings.copyWith(authToken: '${_token}new'),
        );
        await settings.updateSettings(
          selectRoomSettings(
            settings.settings,
            FriendRoom.fromJson(_room('member')),
          ),
        );
      });
      stopped.complete(const DaemonCommandResult(ok: true, message: ''));
      await tester.pumpAndSettle();
      expect(settings.settings.networkId, _roomId);
      expect(settings.settings.authToken, '${_token}new');
      expect(parallel.session(_roomId), isNull);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'old invite response never opens credentials in a replacement account',
    (tester) async {
      late SettingsStore settings;
      final api = await pump(
        tester,
        onStores: (store, _, _, _) => settings = store,
      );
      final response = Completer<Map<String, dynamic>>();
      api.pendingInvite = response;
      await tester.tap(find.text('生成邀请'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('确认'));
      await tester.pump();
      await tester.runAsync(
        () => settings.updateSettings(
          settings.settings.copyWith(authToken: '${_token}new'),
        ),
      );
      response.complete({'invite_token': 'a' * 64});
      await tester.pumpAndSettle();
      expect(find.text('分享房间'), findsNothing);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  for (final restoreToken in [false, true]) {
    for (final fail in [false, true]) {
      testWidgets(
        'old join ${fail ? 'error' : 'success'} is ignored after session replacement (restore token: $restoreToken)',
        (tester) async {
          late SettingsStore settings;
          final api = await pump(
            tester,
            empty: true,
            onStores: (store, _, _, _) => settings = store,
          );
          final response = Completer<FriendRoom>();
          api.pendingJoin = response;
          await tester.tap(find.text('加入房间'));
          await tester.pumpAndSettle();
          await tester.enterText(find.byKey(const ValueKey('房间号')), '12345678');
          await tester.enterText(
            find.byKey(const ValueKey('房间密码')),
            'password123',
          );
          await tester.tap(find.text('确认'));
          await tester.pump();
          expect(find.text('正在加入…'), findsOneWidget);
          await tester.runAsync(() async {
            await settings.updateSettings(
              settings.settings.copyWith(authToken: '${_token}new'),
            );
            if (restoreToken) {
              await settings.updateSettings(
                settings.settings.copyWith(authToken: _token),
              );
            }
          });
          if (fail) {
            response.completeError(const RoomException('旧账号请求失败'));
          } else {
            response.complete(FriendRoom.fromJson(_room('member')));
          }
          await tester.pumpAndSettle();
          expect(find.byType(AlertDialog), findsNothing);
          expect(find.text('返回房间'), findsNothing);
          expect(find.text('旧账号请求失败'), findsNothing);
          expect(find.textContaining('账号已加入房间'), findsNothing);
          expect(tester.takeException(), isNull);
          await tester.pumpWidget(const SizedBox.shrink());
        },
      );
    }
  }

  testWidgets(
    'pending join prevents duplicate submissions and accidental dismissals',
    (tester) async {
      final api = await pump(tester, empty: true);
      final response = Completer<FriendRoom>();
      api.pendingJoin = response;
      await tester.tap(find.text('加入房间'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(const ValueKey('房间号')), '12345678');
      await tester.enterText(find.byKey(const ValueKey('房间密码')), 'password123');
      final confirm = tester
          .widget<FilledButton>(find.widgetWithText(FilledButton, '确认'))
          .onPressed!;
      confirm();
      confirm();
      await tester.pump();
      expect(api.calls.where((call) => call.startsWith('join:')), hasLength(1));
      expect(
        tester
            .widget<FilledButton>(find.widgetWithText(FilledButton, '正在加入…'))
            .onPressed,
        isNull,
      );
      expect(
        tester
            .widget<TextButton>(find.widgetWithText(TextButton, '取消'))
            .onPressed,
        isNull,
      );
      expect(
        tester.widget<TextFormField>(find.byKey(const ValueKey('房间号'))).enabled,
        isFalse,
      );
      expect(
        tester
            .widget<TextFormField>(find.byKey(const ValueKey('房间密码')))
            .enabled,
        isFalse,
      );
      expect(
        tester
            .widget<CircularProgressIndicator>(
              find.byType(CircularProgressIndicator),
            )
            .semanticsLabel,
        '正在加入房间',
      );
      expect(
        await Navigator.of(tester.element(find.byType(AlertDialog))).maybePop(),
        isTrue,
      );
      await tester.pump();
      expect(find.byType(AlertDialog), findsOneWidget);
      api.empty = false;
      response.complete(FriendRoom.fromJson(_room('member')));
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      expect(find.text('返回房间'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('late join completion after form disposal performs no UI write', (
    tester,
  ) async {
    final api = await pump(tester, empty: true);
    final response = Completer<FriendRoom>();
    api.pendingJoin = response;
    await tester.tap(find.text('加入房间'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const ValueKey('房间号')), '12345678');
    await tester.enterText(find.byKey(const ValueKey('房间密码')), 'password123');
    await tester.tap(find.text('确认'));
    await tester.pump();
    await tester.pumpWidget(
      const MaterialApp(home: Scaffold(body: Text('新的页面'))),
    );
    response.completeError(const RoomException('旧页面请求失败'));
    await tester.pumpAndSettle();
    expect(find.text('新的页面'), findsOneWidget);
    expect(find.text('旧页面请求失败'), findsNothing);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('stale join only closes its own form beneath a newer route', (
    tester,
  ) async {
    late SettingsStore settings;
    final api = await pump(
      tester,
      empty: true,
      onStores: (store, _, _, _) => settings = store,
    );
    final response = Completer<FriendRoom>();
    api.pendingJoin = response;
    await tester.tap(find.text('加入房间'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const ValueKey('房间号')), '12345678');
    await tester.enterText(find.byKey(const ValueKey('房间密码')), 'password123');
    await tester.tap(find.text('确认'));
    await tester.pump();
    final navigator = Navigator.of(tester.element(find.byType(AlertDialog)));
    unawaited(
      navigator.push<void>(
        MaterialPageRoute(builder: (_) => const Scaffold(body: Text('正在重新登录'))),
      ),
    );
    await tester.pump();
    await tester.runAsync(
      () => settings.updateSettings(
        settings.settings.copyWith(authToken: '${_token}new'),
      ),
    );
    response.completeError(const RoomException('旧账号请求失败'));
    await tester.pumpAndSettle();
    expect(find.text('正在重新登录'), findsOneWidget);
    expect(find.text('旧账号请求失败'), findsNothing);
    navigator.pop();
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
    expect(find.text('返回房间'), findsNothing);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('failed invitation remains editable for a replacement link', (
    tester,
  ) async {
    final api = await pump(tester, enterRoom: false);
    api.joinError = '邀请已失效，请向房主索取新链接';
    String link(String token) =>
        'p2wlan://join?server=https%3A%2F%2Fcontrol.example&room=87654321#invite=$token';
    await tester.tap(find.text('加入房间'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const ValueKey('房间号')), link('a' * 64));
    await tester.pumpAndSettle();
    await tester.tap(find.text('确认'));
    await tester.pumpAndSettle();
    expect(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.text(api.joinError!),
      ),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('房间密码')), findsNothing);
    expect(
      tester
          .widget<TextField>(
            find.descendant(
              of: find.byKey(const ValueKey('房间号')),
              matching: find.byType(TextField),
            ),
          )
          .controller!
          .text,
      link('a' * 64),
    );
    api.joinError = null;
    await tester.enterText(find.byKey(const ValueKey('房间号')), link('b' * 64));
    await tester.pumpAndSettle();
    await tester.tap(find.text('确认'));
    await tester.pumpAndSettle();
    expect(api.calls, contains('join:87654321:null:${'b' * 64}'));
    expect(find.byType(AlertDialog), findsNothing);
    expect(find.text('返回房间'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('malformed invitation UTF-8 remains a validation error', (
    tester,
  ) async {
    final api = await pump(tester, enterRoom: false);
    await tester.tap(find.text('加入房间'));
    await tester.pumpAndSettle();
    for (final invalid in ['%FF', '%F0%9F']) {
      await tester.enterText(
        find.byKey(const ValueKey('房间号')),
        'p2wlan://join?server=https%3A%2F%2Fcontrol.example&room=12345678#invite=$invalid',
      );
      await tester.pump();
      await tester.tap(find.text('确认'));
      await tester.pumpAndSettle();
      expect(find.text('邀请链接格式无效'), findsOneWidget);
      expect(tester.takeException(), isNull);
    }
    expect(api.calls.where((call) => call.startsWith('join:')), isEmpty);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'failed list refresh keeps cached presence stale with one detail retry',
    (tester) async {
      final api = await pump(tester);
      api.listError = '房间列表暂时不可用';
      await tester.pump(const Duration(seconds: 6));
      await tester.pumpAndSettle();
      expect(find.text('在线'), findsNothing);
      expect(find.text('状态待更新'), findsOneWidget);
      expect(find.byTooltip('关闭提示'), findsNothing);
      expect(find.byKey(const Key('retry-room-catalog')), findsNothing);
      expect(find.textContaining('当前显示上次数据'), findsOneWidget);
      api.listError = null;
      await tester.ensureVisible(
        find.byKey(const ValueKey('retry-room-roster')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('retry-room-roster')));
      await tester.pumpAndSettle();
      expect(find.text('在线'), findsOneWidget);
      expect(find.textContaining('当前显示上次数据'), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'one join entry accepts an invitation without sending a password',
    (tester) async {
      final api = await pump(tester, enterRoom: false);
      expect(find.text('粘贴邀请'), findsNothing);
      await tester.tap(find.text('加入房间'));
      await tester.pumpAndSettle();
      final invitation = RoomInvitation(
        'https://control.example',
        '12345678',
        'a' * 64,
      ).toUri().toString();
      await tester.enterText(find.byKey(const ValueKey('房间号')), invitation);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('房间密码')), findsNothing);
      expect(api.calls.where((call) => call.startsWith('join:')), isEmpty);
      await tester.testTextInput.receiveAction(TextInputAction.go);
      await tester.pumpAndSettle();
      expect(api.calls, contains('join:12345678:null:${'a' * 64}'));
      expect(find.text('设备与连接 · 1'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('roster failure retains selected room and retries in place', (
    tester,
  ) async {
    final api = await pump(
      tester,
      configureApi: (api) => api.rosterError = '成员信息请求失败',
    );
    expect(find.text('朋友房间'), findsOneWidget);
    expect(find.text('暂时无法加载房间详情。'), findsOneWidget);
    expect(find.text('房间号 12345678 · 10.21.1.0/24'), findsOneWidget);
    api.rosterError = null;
    await tester.tap(find.byKey(const ValueKey('retry-room-roster')));
    await tester.pumpAndSettle();
    expect(find.text('设备与连接 · 1'), findsOneWidget);
    expect(find.byKey(const ValueKey('retry-room-roster')), findsNothing);
    expect(find.text('返回房间'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('failed roster refresh marks cached device state as outdated', (
    tester,
  ) async {
    final api = await pump(tester);
    api.rosterError = '更新失败';
    await tester.pump(const Duration(seconds: 6));
    await tester.pumpAndSettle();
    expect(find.text('10.21.1.3'), findsOneWidget);
    expect(find.textContaining('当前显示上次数据'), findsOneWidget);
    expect(find.text('状态待更新'), findsOneWidget);
    expect(find.text('在线'), findsNothing);
    expect(find.text('成员信息待更新'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('invite failure does not hide a successful room roster', (
    tester,
  ) async {
    final api = await pump(
      tester,
      configureApi: (api) => api.inviteError = '邀请请求失败',
    );
    expect(find.text('10.21.1.3'), findsOneWidget);
    await tester.ensureVisible(find.text('邀请管理'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('邀请管理'));
    await tester.pumpAndSettle();
    expect(find.text('邀请信息更新失败'), findsOneWidget);
    expect(find.text('邀请请求失败'), findsOneWidget);
    expect(find.textContaining('尚未生成邀请'), findsNothing);
    api.inviteError = null;
    await tester.ensureVisible(find.text('重试'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('重试'));
    await tester.pumpAndSettle();
    expect(find.text('邀请信息更新失败'), findsNothing);
    expect(find.textContaining('尚未生成邀请'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'existing owner sees why creation is unavailable and a management entry',
    (tester) async {
      await pump(tester, enterRoom: false);
      expect(find.textContaining('每个账号可创建一个房间'), findsOneWidget);
      expect(
        tester
            .widget<OutlinedButton>(find.widgetWithText(OutlinedButton, '创建房间'))
            .onPressed,
        isNull,
      );
      final join = find.widgetWithText(FilledButton, '加入房间');
      expect(tester.widget<FilledButton>(join).onPressed, isNotNull);
      expect(
        tester.getTopLeft(join).dx,
        lessThan(tester.getTopLeft(find.text('创建房间')).dx),
      );
      await tester.tap(find.text('管理我的房间'));
      await tester.pumpAndSettle();
      expect(find.text('设备与连接 · 1'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('desktop room explains membership until this device connects', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1024, 768));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await pump(tester, canConnect: true, platform: TargetPlatform.macOS);
    final hint = find.byKey(const Key('room-joined-awaiting-local-connection'));
    final connection = find.byKey(
      const ValueKey('room-detail-connection-$_roomId'),
    );
    final heading = find.byKey(const ValueKey('room-detail-heading-$_roomId'));
    expect(
      find.descendant(of: heading, matching: find.text('已加入房间')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: heading, matching: find.text('本机未连接')),
      findsOneWidget,
    );
    expect(find.text('当前上传速率'), findsNothing);
    expect(find.text('本机在此房间的流量'), findsNothing);
    expect(hint, findsOneWidget);
    expect(find.text('连接本机'), findsOneWidget);
    await tester.tap(connection);
    await tester.pumpAndSettle();
    expect(hint, findsNothing);
    expect(find.text('断开本机'), findsOneWidget);
    expect(
      find.ancestor(of: find.text('生成邀请'), matching: find.byType(FilledButton)),
      findsOneWidget,
    );
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'cards connect and disconnect the local room without opening details',
    (tester) async {
      _RoomRuntime.instances.clear();
      await pump(tester, enterRoom: false, canConnect: true);
      final action = find.byKey(
        const ValueKey('room-card-connection-$_roomId'),
      );
      await tester.tap(action);
      await tester.pumpAndSettle();
      final connected = _RoomRuntime.instances.singleWhere(
        (runtime) => runtime.startCalls == 1,
      );
      expect(connected.startCalls, 1);
      expect(find.text('断开本机'), findsOneWidget);
      expect(find.textContaining('设备与连接'), findsNothing);
      await tester.tap(action);
      await tester.pumpAndSettle();
      expect(connected.stopCalls, 1);
      expect(find.text('连接本机'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  for (final key in [LogicalKeyboardKey.enter, LogicalKeyboardKey.space]) {
    testWidgets('room card shows focus and opens with ${key.keyLabel}', (
      tester,
    ) async {
      await pump(tester, enterRoom: false);
      final card = find.byKey(const ValueKey('room-card-$_roomId'));
      final indicator = find
          .descendant(of: card, matching: find.byType(AnimatedContainer))
          .first;
      Focus.of(tester.element(indicator)).requestFocus();
      await tester.pumpAndSettle();
      final decoration =
          tester.widget<AnimatedContainer>(indicator).foregroundDecoration!
              as BoxDecoration;
      expect(
        (decoration.border! as Border).top.color,
        Theme.of(tester.element(card)).colorScheme.primary,
      );
      await tester.sendKeyEvent(key);
      await tester.pumpAndSettle();
      expect(find.text('设备与连接 · 1'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets(
    'Tab reaches the card connection action without activating the card',
    (tester) async {
      _RoomRuntime.instances.clear();
      await pump(tester, enterRoom: false, canConnect: true);
      final card = find.byKey(const ValueKey('room-card-$_roomId'));
      final indicator = find
          .descendant(of: card, matching: find.byType(AnimatedContainer))
          .first;
      Focus.of(tester.element(indicator)).requestFocus();
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pumpAndSettle();
      final action = find.byKey(
        const ValueKey('room-card-connection-$_roomId'),
      );
      final label = find.descendant(of: action, matching: find.text('连接本机'));
      expect(Focus.of(tester.element(label)).hasPrimaryFocus, isTrue);
      final decoration =
          tester.widget<AnimatedContainer>(indicator).foregroundDecoration!
              as BoxDecoration;
      expect((decoration.border! as Border).top.color, Colors.transparent);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(
        _RoomRuntime.instances.where((runtime) => runtime.startCalls == 1),
        hasLength(1),
      );
      expect(find.text('断开本机'), findsOneWidget);
      expect(find.textContaining('设备与连接'), findsNothing);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('reduced motion reveals and collapses room options immediately', (
    tester,
  ) async {
    await pump(tester, disableAnimations: true);
    final members = find.byKey(const ValueKey('room-members-$_roomId'));
    await tester.ensureVisible(find.text('成员管理 · 2'));
    await tester.pump();
    await tester.tap(find.text('成员管理 · 2'));
    await tester.pump();
    expect(
      find.descendant(of: members, matching: find.text('房主')),
      findsOneWidget,
    );
    expect(
      tester.widget<ExpansionTile>(members).expansionAnimationStyle!.duration,
      Duration.zero,
    );
    final row = find.byKey(const ValueKey('room-device-device-1'));
    final indicator = find
        .descendant(of: row, matching: find.byType(AnimatedContainer))
        .first;
    expect(tester.widget<AnimatedContainer>(indicator).duration, Duration.zero);
    await tester.tap(find.text('成员管理 · 2'));
    await tester.pump();
    expect(
      find.descendant(of: members, matching: find.text('房主')),
      findsNothing,
    );
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'large-text room errors keep recovery actions below the message',
    (tester) async {
      tester.view.physicalSize = const Size(360, 1000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      const message = '网络暂时不可用。请检查控制服务器地址、网络连接与账号状态，然后重试加载房间列表。';
      final api = await pump(
        tester,
        enterRoom: false,
        textScale: 2,
        configureApi: (api) => api.listError = message,
      );
      final retry = find.byTooltip('重试加载房间列表');
      expect(tester.getSize(find.text(message)).width, greaterThan(220));
      expect(
        tester.getTopLeft(retry).dy,
        greaterThan(tester.getBottomLeft(find.text(message)).dy),
      );
      api.listError = null;
      await tester.ensureVisible(retry);
      await tester.tap(retry);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('room-card-$_roomId')), findsOneWidget);
      expect(find.text(message), findsNothing);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('dismissing a room action failure preserves catalog recovery', (
    tester,
  ) async {
    final started = Completer<void>();
    _RoomRuntime.pendingStart = started;
    addTearDown(() => _RoomRuntime.pendingStart = null);
    final api = await pump(
      tester,
      enterRoom: false,
      canConnect: true,
      platform: TargetPlatform.macOS,
    );
    await tester.tap(
      find.byKey(const ValueKey('room-card-connection-$_roomId')),
    );
    await tester.pump();
    api.listError = '房间列表暂时不可用';
    started.completeError(StateError('synthetic local failure'));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('room-operation-failure')), findsOneWidget);
    expect(find.textContaining('当前显示上次加载的房间'), findsOneWidget);
    expect(find.textContaining('已加入的房间 ·'), findsNothing);
    await tester.tap(find.byTooltip('关闭提示'));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('room-operation-failure')), findsNothing);

    final retry = find.byKey(const Key('retry-room-catalog'));
    final response = Completer<List<FriendRoom>>();
    api.pendingList = response;
    await tester.tap(retry);
    await tester.pump();
    expect(tester.widget<OutlinedButton>(retry).onPressed, isNull);
    expect(find.byType(LinearProgressIndicator), findsOneWidget);
    api.pendingList = null;
    api.listError = null;
    response.complete([FriendRoom.fromJson(_room('owner'))]);
    await tester.pumpAndSettle();
    expect(retry, findsNothing);
    expect(find.byType(LinearProgressIndicator), findsNothing);
    expect(find.text('已加入 1 个房间'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'join validation focuses first invalid field before any request',
    (tester) async {
      final api = await pump(tester, empty: true, enterRoom: false);
      await tester.tap(find.text('加入房间'));
      await tester.pumpAndSettle();
      Finder field(String key) => find.descendant(
        of: find.byKey(ValueKey(key)),
        matching: find.byType(TextField),
      );
      await tester.tap(field('房间密码'));
      await tester.tap(find.text('确认'));
      await tester.pumpAndSettle();
      expect(
        tester.widget<TextField>(field('房间号')).focusNode!.hasFocus,
        isTrue,
      );
      await tester.enterText(field('房间号'), '12345678');
      await tester.tap(find.text('确认'));
      await tester.pumpAndSettle();
      expect(
        tester.widget<TextField>(field('房间密码')).focusNode!.hasFocus,
        isTrue,
      );
      expect(api.calls.where((call) => call.startsWith('join:')), isEmpty);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('card action is disabled during an existing start operation', (
    tester,
  ) async {
    final started = Completer<void>();
    _RoomRuntime.pendingStart = started;
    addTearDown(() => _RoomRuntime.pendingStart = null);
    await pump(tester, enterRoom: false, canConnect: true);
    final action = find.byKey(const ValueKey('room-card-connection-$_roomId'));
    await tester.tap(action);
    await tester.pump();
    expect(tester.widget<FilledButton>(action).onPressed, isNull);
    started.complete();
    await tester.pumpAndSettle();
    expect(tester.widget<FilledButton>(action).onPressed, isNotNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('management-only platforms hide local connection actions', (
    tester,
  ) async {
    await pump(tester, enterRoom: false);
    expect(
      find.byKey(const ValueKey('room-card-connection-$_roomId')),
      findsNothing,
    );
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'room overview and device rows support narrow screens and large text',
    (tester) async {
      tester.view.physicalSize = const Size(360, 1200);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await pump(tester, enterRoom: false, textScale: 2);
      expect(tester.takeException(), isNull);
      await tester.ensureVisible(
        find.byKey(const ValueKey('room-card-$_roomId')),
      );
      await tester.tap(find.byKey(const ValueKey('room-card-$_roomId')));
      await tester.pumpAndSettle();
      expect(find.text('10.21.1.3'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'compact room detail prioritizes remote devices and folds connection preferences',
    (tester) async {
      tester.view.physicalSize = const Size(360, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await pump(
        tester,
        snapshot: _snapshot(),
        canConnect: true,
        textScale: 1.5,
      );
      expect(tester.getTopLeft(find.text('10.21.1.3')).dy, lessThan(800));
      expect(
        tester
            .getTopLeft(find.byKey(const ValueKey('room-device-device-1')))
            .dy,
        lessThan(
          tester
              .getTopLeft(find.byKey(const ValueKey('room-device-10.21.1.2')))
              .dy,
        ),
      );
      expect(find.text('启动时自动连接此房间'), findsNothing);
      expect(find.byTooltip('复制房间号'), findsOneWidget);
      await tester.ensureVisible(find.text('连接与自动连接'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('连接与自动连接'));
      await tester.pumpAndSettle();
      expect(find.text('启动时自动连接此房间'), findsOneWidget);
      expect(find.text('10.21.1.0/24'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('room roster readdress cannot borrow an old Direct label', (
    tester,
  ) async {
    final mismatched = DiagnosticsSnapshot.fromJson({
      ..._snapshot().raw,
      'peers': [
        {
          'node_id': 'device-1',
          'virtual_ip': '10.21.1.9',
          'device_name': '好友电脑',
          'online': true,
          'active_path': 'direct',
          'state': 'direct',
          'direct': {'latency_ms': 18, 'last_success_age_ms': 0},
        },
      ],
    });
    await pump(tester, role: 'member', snapshot: mismatched);
    final card = find.byKey(const ValueKey('room-device-device-1'));
    await tester.ensureVisible(card);
    await tester.pumpAndSettle();
    final strings = AppStrings.fromCode('zh-Hans');
    expect(
      find.descendant(of: card, matching: find.text(strings.p2pDirectLabel)),
      findsNothing,
    );
    expect(find.descendant(of: card, matching: find.text('直连')), findsNothing);
    expect(
      find.descendant(of: card, matching: find.text('18 ms')),
      findsNothing,
    );
    expect(
      find.descendant(of: card, matching: find.text('地址待同步')),
      findsWidgets,
    );
    await tester.tap(card);
    await tester.pumpAndSettle();
    expect(
      find.descendant(of: detailsSurface(), matching: find.text('18 ms')),
      findsNothing,
    );
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'stable room refresh is not starved by one-second status notifications',
    (tester) async {
      late VoidCallback pulse;
      final api = await pump(
        tester,
        enterRoom: false,
        onStatusPulse: (value) => pulse = value,
      );
      final before = api.listCalls;
      for (var second = 0; second < 16; second++) {
        pulse();
        await tester.pump(const Duration(seconds: 1));
        await tester.pump();
      }
      expect(api.listCalls - before, greaterThanOrEqualTo(3));
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'saving the existing IP does not issue a mutation or ask for reconnect',
    (tester) async {
      final api = await pump(tester, controls: true);
      final menu = find.byTooltip('管理设备');
      await tester.ensureVisible(menu);
      await tester.tap(menu);
      await tester.pumpAndSettle();
      await tester.tap(find.text('分配 IP'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, '确认'));
      await tester.pumpAndSettle();
      expect(
        api.calls.where(
          (call) => call.startsWith('PATCH') && call.contains('/devices/'),
        ),
        isEmpty,
      );
      expect(find.text('地址未变化，无需重新连接'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'member can remotely disconnect only their device with an explicit scope',
    (tester) async {
      final api = await pump(tester, role: 'member', controls: true);
      final menu = find.byTooltip('管理设备');
      await tester.ensureVisible(menu);
      await tester.pumpAndSettle();
      await tester.tap(menu);
      await tester.pumpAndSettle();
      expect(find.text('分配 IP'), findsNothing);
      await tester.tap(find.text('断开此设备'));
      await tester.pumpAndSettle();
      expect(find.textContaining('其他设备保持连接'), findsOneWidget);
      expect(api.calls.where((call) => call.contains('/disconnect')), isEmpty);
      await tester.tap(find.text('确认'));
      await tester.pumpAndSettle();
      expect(
        api.calls.where(
          (call) => call.contains('device-access/access-one/disconnect'),
        ),
        hasLength(1),
      );
      expect(find.text('已断开'), findsOneWidget);
    },
  );

  testWidgets('owner can enable approval and approve a pending device', (
    tester,
  ) async {
    final api = await pump(tester, controls: true);
    api.accessState = 'pending';
    await tester.pump(const Duration(seconds: 6));
    await tester.pumpAndSettle();
    final approve = find.byKey(
      const ValueKey('room-approve-$_roomId-device-1'),
    );
    expect(approve, findsOneWidget);
    expect(find.byType(PopupMenuItem<String>), findsNothing);
    await tester.ensureVisible(approve);
    await tester.pumpAndSettle();
    await tester.tap(approve);
    await tester.pumpAndSettle();
    expect(find.textContaining('不会自动上线'), findsOneWidget);
    await tester.tap(find.text('确认'));
    await tester.pumpAndSettle();
    expect(
      api.calls.where(
        (call) => call.contains('device-access/access-one/approve'),
      ),
      hasLength(1),
    );
    await tester.ensureVisible(find.text('房间设置'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('房间设置'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('新设备需要房主审批'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('新设备需要房主审批'));
    await tester.pumpAndSettle();
    expect(
      api.calls.where(
        (call) => call.contains('device-policy') && call.contains('true'),
      ),
      hasLength(1),
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('account leave confirmation explicitly covers every device', (
    tester,
  ) async {
    final api = await pump(tester, role: 'member', controls: true);
    await tester.ensureVisible(find.text('退出房间'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('退出房间'));
    await tester.pumpAndSettle();
    expect(find.textContaining('此账号的所有设备都会退出'), findsOneWidget);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(api.calls.where((call) => call.contains('/leave')), isEmpty);
  });

  testWidgets('desktop room keeps Back available while details scroll', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(800, 520);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await pump(
      tester,
      platform: TargetPlatform.macOS,
      canConnect: true,
      controls: true,
      embedded: true,
    );
    final toolbar = find.byKey(const Key('rooms-detail-toolbar'));
    final back = find.byKey(const ValueKey('rooms-detail-back'));
    final detail = find
        .descendant(
          of: find.byKey(const Key('rooms-scroll-host')),
          matching: find.byType(ListView),
        )
        .first;
    expect(toolbar, findsOneWidget);
    expect(back, findsOneWidget);
    final before = tester.getRect(back);
    await tester.drag(detail, const Offset(0, -460));
    await tester.pumpAndSettle();
    final scroller = find.descendant(
      of: detail,
      matching: find.byType(Scrollable),
    );
    expect(
      tester.state<ScrollableState>(scroller.first).position.pixels,
      greaterThan(0),
    );
    expect(tester.getRect(back), before);
    await tester.tap(back);
    await tester.pumpAndSettle();
    expect(toolbar, findsNothing);
    expect(find.byKey(const ValueKey('room-card-$_roomId')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'mobile room opens at the top, pins Back, and restores the catalog scroll',
    (tester) async {
      tester.view.physicalSize = const Size(390, 720);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final rooms = List.generate(
        12,
        (index) => {
          ..._room('member'),
          'id': 'room-${index.toRadixString(16).padLeft(32, '0')}',
          'name': '房间 $index',
          'member_count': 1,
          'online_member_count': 1,
        },
      );
      final targetId = rooms[8]['id'] as String;
      await pump(
        tester,
        enterRoom: false,
        platform: TargetPlatform.android,
        configureApi: (api) {
          api.roomListOverride = rooms.map(FriendRoom.fromJson).toList();
          api.rosterOverrides = {
            targetId: RoomRoster.fromJson({
              'room': rooms[8],
              'members': [
                {'user_id': 'owner', 'role': 'owner', 'username': '房主小林'},
              ],
              'devices': List.generate(
                16,
                (index) => {
                  'id': 'device-$index',
                  'user_id': 'owner',
                  'device_name': '测试设备 $index',
                  'virtual_ip': '10.21.1.${index + 2}',
                  'online': true,
                },
              ),
            }),
          };
        },
      );

      final list = find.byType(ListView).first;
      Finder scroller() =>
          find.descendant(of: list, matching: find.byType(Scrollable)).first;
      double offset() =>
          tester.state<ScrollableState>(scroller()).position.pixels;
      final card = find.byKey(ValueKey('room-card-$targetId'));
      await tester.scrollUntilVisible(card, 250, scrollable: scroller());
      await tester.ensureVisible(card);
      await tester.pumpAndSettle();
      final catalogOffset = offset();
      expect(catalogOffset, greaterThan(0));
      await tester.tap(card);
      await tester.pumpAndSettle();

      final back = find.byKey(const ValueKey('rooms-detail-back'));
      final toolbar = find.byKey(const Key('rooms-detail-toolbar'));
      expect(toolbar, findsOneWidget);
      expect(offset(), 0);
      final backBounds = tester.getRect(back);
      await tester.drag(list, const Offset(0, -520));
      await tester.pumpAndSettle();
      expect(offset(), greaterThan(0));
      expect(tester.getRect(back), backBounds);
      await tester.tap(back);
      await tester.pumpAndSettle();
      expect(toolbar, findsNothing);
      expect(offset(), closeTo(catalogOffset, 1));
      expect(card.hitTestable(), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'overview cards show people counts and open a separate detail view',
    (tester) async {
      await pump(tester, role: 'member', enterRoom: false);
      expect(find.text('1 / 2'), findsOneWidget);
      expect(find.text('房主 · 房主小林'), findsOneWidget);
      expect(find.text('连接后测量'), findsOneWidget);
      expect(find.textContaining('设备与连接'), findsNothing);
      expect(find.textContaining('user-'), findsNothing);
      await tester.tap(find.byKey(const ValueKey('room-card-$_roomId')));
      await tester.pumpAndSettle();
      expect(find.text('10.21.1.3'), findsOneWidget);
      await tester.tap(find.text('返回房间'));
      await tester.pumpAndSettle();
      expect(find.text('1 / 2'), findsOneWidget);
      expect(find.textContaining('设备与连接'), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'room card measures owner RTT only from verified room peers',
    (tester) async {
      final api = await pump(
        tester,
        role: 'member',
        enterRoom: false,
        snapshot: _snapshot(),
      );
      expect(find.text('房主离线'), findsOneWidget);
      api.ownerOnline = true;
      await tester.pump(const Duration(seconds: 6));
      await tester.pumpAndSettle();
      expect(find.text('18 ms'), findsOneWidget);
      expect(find.text('3 ms'), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
    },
    variant: TargetPlatformVariant({
      TargetPlatform.android,
      TargetPlatform.macOS,
    }),
  );

  testWidgets('offline device has a muted badge and no misleading latency', (
    tester,
  ) async {
    final api = await pump(tester, role: 'member');
    api.deviceOnline = false;
    await tester.pump(const Duration(seconds: 6));
    await tester.pumpAndSettle();
    expect(find.text('离线'), findsOneWidget);
    expect(find.text('未连接'), findsWidgets);
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('room-device-device-1')),
        matching: find.text('—'),
      ),
      findsOneWidget,
    );
    expect(find.text('未测得'), findsNothing);
    final badge = tester.widget<Text>(find.text('离线'));
    final colors = P2WlanColors.of(tester.element(find.text('离线')));
    expect(badge.style?.color, colors.neutralText);
    await tester.ensureVisible(find.text('房间成员 · 2'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('房间成员 · 2'));
    await tester.pumpAndSettle();
    expect(find.byType(PopupMenuButton<bool>), findsNothing);
    expect(find.text('房主小林'), findsOneWidget);
    expect(find.textContaining('user-'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'room traffic uses its runtime counters and never another network rate',
    (tester) async {
      await pump(
        tester,
        snapshot: _trafficSnapshot(),
        onStores: (_, status, _, _) {
          status.snapshotOverride = _trafficSnapshot(
            networkId: 'different-network',
            upload: 900000000,
          );
          status.ratesOverride = {
            'device-1': const PeerTransferRate(
              uploadBytesPerSecond: 900000,
              downloadBytesPerSecond: 900000,
            ),
          };
        },
      );
      expect(
        tester
            .widget<Text>(
              find.byKey(const ValueKey('room-traffic-$_roomId-upload')),
            )
            .data,
        '1.0 MB',
      );
      expect(
        tester
            .widget<Text>(
              find.byKey(const ValueKey('room-traffic-$_roomId-download')),
            )
            .data,
        '2.0 MB',
      );
      expect(
        tester
            .widget<Text>(
              find.byKey(const ValueKey('room-traffic-$_roomId-total')),
            )
            .data,
        '3.0 MB',
      );
      expect(find.text('1 小时 2 分钟'), findsOneWidget);
      final uploadRate = find
          .ancestor(of: find.text('当前上传速率'), matching: find.byType(Wrap))
          .first;
      expect(
        find.descendant(of: uploadRate, matching: find.text('—')),
        findsOneWidget,
      );
      await tester.ensureVisible(
        find.byKey(const ValueKey('room-device-device-1')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('room-device-device-1')));
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<Text>(find.byKey(const ValueKey('peer-traffic-total')))
            .data,
        '3.0 KB',
      );
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'room primary traffic preserves stale totals and hides live rates',
    (tester) async {
      late _PulsingStatusStore status;
      await pump(
        tester,
        primaryRoom: true,
        canConnect: true,
        onStores: (_, store, _, _) {
          status = store;
          store.snapshotOverride = _trafficSnapshot();
          store.ratesOverride = {
            'device-1': const PeerTransferRate(
              uploadBytesPerSecond: 1024,
              downloadBytesPerSecond: 2048,
            ),
            'discovered': const PeerTransferRate(
              uploadBytesPerSecond: 0,
              downloadBytesPerSecond: 0,
            ),
          };
        },
      );
      expect(find.text('1 KB/s'), findsOneWidget);
      expect(find.text('2 KB/s'), findsOneWidget);
      expect(find.text('3 KB/s'), findsOneWidget);
      status.ratesOverride!['device-1'] = const PeerTransferRate(
        uploadBytesPerSecond: 4 * 1024,
        downloadBytesPerSecond: 8 * 1024,
      );
      status.pulse();
      await tester.pump();
      for (final value in ['4 KB/s', '8 KB/s', '12 KB/s']) {
        final displayed = find.text(value);
        expect(displayed, findsOneWidget);
        final reading = find.ancestor(
          of: displayed,
          matching: find.byType(LiveReading),
        );
        expect(reading, findsOneWidget);
        expect(
          tester
              .widget<Opacity>(
                find.descendant(of: reading, matching: find.byType(Opacity)),
              )
              .opacity,
          lessThan(1),
        );
      }
      expect(
        find.ancestor(
          of: find.text('1 小时 2 分钟'),
          matching: find.byType(LiveReading),
        ),
        findsNothing,
      );
      await tester.pumpAndSettle();
      status.staleOverride = true;
      status.pulse();
      await tester.pump();
      expect(find.text('上次数据'), findsOneWidget);
      expect(
        tester
            .widget<Text>(
              find.byKey(const ValueKey('room-traffic-$_roomId-total')),
            )
            .data,
        '3.0 MB',
      );
      expect(find.text('4 KB/s'), findsNothing);
      expect(find.text('8 KB/s'), findsNothing);
      expect(find.text('12 KB/s'), findsNothing);
      status.staleOverride = false;
      status.snapshotOverride = _trafficSnapshot(upload: 1024, download: 2048);
      status.ratesOverride = {};
      status.pulse();
      await tester.pump();
      expect(
        tester
            .widget<Text>(
              find.byKey(const ValueKey('room-traffic-$_roomId-total')),
            )
            .data,
        '3.0 KB',
      );
      expect(find.text('上次数据'), findsNothing);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  for (final zeroUpload in [false, true]) {
    testWidgets(
      'room counters distinguish missing data and zero (zero: $zeroUpload)',
      (tester) async {
        await pump(
          tester,
          snapshot: _trafficSnapshot(
            upload: zeroUpload ? 0 : null,
            download: null,
            uptimeMs: null,
          ),
        );
        expect(
          tester
              .widget<Text>(
                find.byKey(const ValueKey('room-traffic-$_roomId-upload')),
              )
              .data,
          zeroUpload ? '0 B' : '—',
        );
        expect(
          tester
              .widget<Text>(
                find.byKey(const ValueKey('room-traffic-$_roomId-download')),
              )
              .data,
          '—',
        );
        expect(
          tester
              .widget<Text>(
                find.byKey(const ValueKey('room-traffic-$_roomId-total')),
              )
              .data,
          '—',
        );
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }

  testWidgets(
    'local room device detail receives only this room traffic and uptime',
    (tester) async {
      await pump(tester, snapshot: _trafficSnapshot());
      final local = find.byKey(const ValueKey('room-device-10.21.1.2'));
      await tester.ensureVisible(local);
      await tester.pumpAndSettle();
      await tester.tap(local);
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<Text>(find.byKey(const ValueKey('peer-traffic-total')))
            .data,
        '3.0 MB',
      );
      expect(
        find.descendant(of: detailsSurface(), matching: find.text('1 小时 2 分钟')),
        findsOneWidget,
      );
      expect(find.textContaining('本机在此网络的业务流量'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'offline room keeps its own saved history without live counters',
    (tester) async {
      final history = TrafficHistoryStore(persistent: false);
      await history.load();
      addTearDown(history.dispose);
      NetworkScopeSnapshot scope(DiagnosticsSnapshot snapshot) =>
          NetworkScopeSnapshot(
            id: 'room:${snapshot.networkId}',
            roomId: snapshot.networkId,
            name: 'Safe fixture',
            profileId: null,
            ownerRevision: 1,
            snapshot: snapshot,
            state: NetworkDisplayState.running,
            peers: snapshot.peers,
            transferRates: const {},
          );
      await pump(
        tester,
        history: history,
        onStores: (settings, _, _, _) {
          final baseline = _trafficSnapshot();
          history.observe(
            settings: settings.settings,
            scopes: [scope(baseline)],
          );
          final next =
              jsonDecode(jsonEncode(baseline.raw)) as Map<String, dynamic>;
          final peer =
              (next['peers'] as List<dynamic>).first as Map<String, dynamic>;
          peer['bytes_sent'] = 3072;
          peer['bytes_received'] = 6144;
          history.observe(
            settings: settings.settings,
            scopes: [scope(DiagnosticsSnapshot.fromJson(next))],
          );
          history.observe(
            settings: settings.settings,
            scopes: [scope(_trafficSnapshot(networkId: 'another-room'))],
          );
        },
      );
      expect(
        find.byKey(const ValueKey('room-traffic-$_roomId-total')),
        findsNothing,
      );
      expect(find.text('当前上传速率'), findsNothing);
      expect(
        tester
            .widget<Text>(find.byKey(const ValueKey('traffic-history-total')))
            .data,
        '6.0 KB',
      );
      expect(find.textContaining('重启后保留'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('room traffic stays readable on narrow screens at 200 percent', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await pump(
      tester,
      textScale: 2,
      snapshot: _trafficSnapshot(upload: 1 << 50, download: 1 << 51),
    );
    await tester.ensureVisible(
      find.byKey(const ValueKey('room-traffic-$_roomId')),
    );
    await tester.pumpAndSettle();
    expect(find.text('本机在此房间的流量'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'room device opens shared details with room-scoped live peer data',
    (tester) async {
      await pump(tester, role: 'member', snapshot: _snapshot());
      await tester.ensureVisible(
        find.byKey(const ValueKey('room-device-device-1')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('room-device-device-1')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('nodes-detail-close')), findsOneWidget);
      expect(find.text('设备详情'), findsOneWidget);
      expect(
        find.descendant(of: detailsSurface(), matching: find.text('18 ms')),
        findsWidgets,
      );
      expect(find.byKey(const Key('nodes-detail-close')), findsOneWidget);
      await tester.tap(find.byKey(const Key('nodes-detail-close')));
      await tester.pumpAndSettle();
      expect(find.byType(Dialog), findsNothing);
      expect(find.text('返回房间'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'roster-only device details open without fabricated live measurements',
    (tester) async {
      await pump(tester, role: 'member');
      await tester.ensureVisible(
        find.byKey(const ValueKey('room-device-device-1')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('room-device-device-1')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('nodes-detail-close')), findsOneWidget);
      expect(find.textContaining('当前没有可用的实时链路信息'), findsOneWidget);
      expect(
        find.descendant(of: detailsSurface(), matching: find.text('10.21.1.3')),
        findsOneWidget,
      );
      expect(find.byType(PopupMenuButton<String>), findsNothing);
      expect(find.byKey(const Key('peer-detail-traffic-card')), findsNothing);
      await tester.tap(find.byKey(const Key('nodes-detail-close')));
      await tester.pumpAndSettle();
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'invitation opens canonical embedded room page without a second page',
    (tester) async {
      final invitation = RoomInvitation(
        'https://control.example',
        '12345678',
        List.filled(64, 'a').join(),
      ).toUri();
      await pump(tester, invitation: invitation, shell: true);
      expect(find.byType(RoomsPage), findsOneWidget);
      expect(tester.widget<RoomsPage>(find.byType(RoomsPage)).embedded, isTrue);
      expect(find.widgetWithText(AlertDialog, '加入房间'), findsOneWidget);
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      final context = tester.element(find.byType(RoomsPage));
      expect(Navigator.of(context).canPop(), isFalse);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('joining from empty state lands in the same room detail', (
    tester,
  ) async {
    await pump(tester, empty: true, role: 'member');
    await tester.tap(find.text('加入房间'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const ValueKey('房间号')), '12345678');
    await tester.enterText(find.byKey(const ValueKey('房间密码')), 'password123');
    await tester.tap(find.text('确认'));
    await tester.pumpAndSettle();
    expect(find.text('朋友房间'), findsOneWidget);
    expect(find.text('设备与连接 · 1'), findsOneWidget);
    expect(find.byType(DropdownButtonFormField<String>), findsNothing);
    expect(
      Navigator.of(tester.element(find.byType(RoomsPage))).canPop(),
      isFalse,
    );
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'room peers show verified RTT and merge discovery without duplicate IPs',
    (tester) async {
      tester.view.physicalSize = const Size(800, 1100);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await pump(tester, role: 'member', snapshot: _snapshot());
      expect(find.text('10.21.1.3'), findsOneWidget);
      expect(find.text('10.21.1.4'), findsOneWidget);
      expect(find.text('18 ms'), findsOneWidget);
      expect(find.text('3 ms'), findsNothing);
      final strings = AppStrings.fromCode('zh-Hans');
      expect(find.text(strings.p2pDirectLabel), findsOneWidget);
      expect(find.text('直连'), findsNothing);
      expect(find.text('设备与连接 · 3'), findsOneWidget);
      expect(find.byTooltip('复制 IP'), findsNWidgets(3));
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('stale room catalog never displays live peer latency', (
    tester,
  ) async {
    await pump(tester, snapshot: _snapshot(stale: true));
    final strings = AppStrings.fromCode('zh-Hans');
    final device = find.byKey(const ValueKey('room-device-device-1'));
    expect(find.text('18 ms'), findsNothing);
    expect(
      find.descendant(of: device, matching: find.byType(PeerPathIndicator)),
      findsOneWidget,
    );
    expect(
      find.descendant(of: device, matching: find.text(strings.stale)),
      findsOneWidget,
    );
    expect(
      find.descendant(of: device, matching: find.text('状态待更新')),
      findsNothing,
    );
    expect(find.text('状态待更新'), findsWidgets);
    expect(find.text(strings.p2pDirectLabel), findsNothing);
    expect(find.text('直连'), findsNothing);
    expect(find.text('近期已收房间数据'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('candidate RTT is not shown as a connected peer latency', (
    tester,
  ) async {
    await pump(tester, snapshot: _snapshot(verified: false));
    final strings = AppStrings.fromCode('zh-Hans');
    expect(find.text('18 ms'), findsNothing);
    expect(find.text(strings.p2pDirectLabel), findsNothing);
    expect(find.text('直连'), findsNothing);
    expect(find.text(strings.probing), findsWidgets);
    expect(find.text('建立连接中'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'owner management stays collapsed while device IP remains visible',
    (tester) async {
      tester.view.physicalSize = const Size(1200, 1800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await pump(tester);
      expect(find.text('设备与连接 · 1'), findsOneWidget);
      expect(find.text('10.21.1.3'), findsOneWidget);
      expect(find.text('连接后测量'), findsOneWidget);
      expect(find.text('解散房间'), findsNothing);
      await tester.tap(find.text('房间设置'));
      await tester.pumpAndSettle();
      expect(find.text('解散房间'), findsOneWidget);
      await tester.tap(find.textContaining('成员管理 ·'));
      await tester.pumpAndSettle();
      expect(find.text('邀请管理'), findsOneWidget);
      expect(find.byType(PopupMenuButton<String>), findsOneWidget);
      expect(find.text('返回房间'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'members have no owner controls and compact layout has no overflow',
    (tester) async {
      tester.view.physicalSize = const Size(390, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await pump(tester, role: 'member');
      expect(find.text('解散房间'), findsNothing);
      expect(find.text('邀请管理'), findsNothing);
      expect(find.byType(PopupMenuButton<String>), findsNothing);
      expect(find.text('退出房间'), findsOneWidget);
      expect(find.textContaining('成员管理 ·'), findsNothing);
      expect(find.text('房间成员 · 2'), findsOneWidget);
      expect(find.text('房间设置'), findsNothing);
      expect(
        tester.getTopLeft(find.text('退出房间')).dy,
        greaterThan(tester.getTopLeft(find.text('设备与连接 · 1')).dy),
      );
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('create validates password and disposes the form after closing', (
    tester,
  ) async {
    final api = await pump(tester, empty: true);
    await tester.tap(find.text('创建房间'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const ValueKey('房间名称')), '一起玩');
    await tester.enterText(find.byKey(const ValueKey('房间密码')), 'short');
    await tester.tap(find.text('确认'));
    await tester.pumpAndSettle();
    expect(api.calls.where((call) => call.startsWith('create:')), isEmpty);
    expect(find.text('密码需为 8–72 字节'), findsOneWidget);
    await tester.enterText(find.byKey(const ValueKey('房间密码')), 'password123');
    await tester.tap(find.text('确认'));
    await tester.pumpAndSettle();
    expect(api.calls, contains('create:一起玩:password123'));
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'deep link never joins before confirmation and rejects other servers',
    (tester) async {
      final invitation = RoomInvitation(
        'https://evil.example',
        '12345678',
        List.filled(64, 'a').join(),
      ).toUri();
      final api = await pump(tester, invitation: invitation);
      expect(api.calls.where((call) => call.startsWith('join:')), isEmpty);
      await tester.tap(find.text('确认'));
      await tester.pumpAndSettle();
      expect(find.textContaining('邀请来自其他控制服务器'), findsOneWidget);
      expect(api.calls.where((call) => call.startsWith('join:')), isEmpty);
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'room password join uses only the explicitly entered credentials',
    (tester) async {
      final api = await pump(tester, enterRoom: false);
      await tester.tap(find.text('加入房间'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(const ValueKey('房间号')), '87654321');
      await tester.enterText(find.byKey(const ValueKey('房间密码')), 'password456');
      await tester.tap(find.text('确认'));
      await tester.pumpAndSettle();
      expect(api.calls, contains('join:87654321:password456:null'));
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
  testWidgets('join errors stay inline with inputs and allow corrected retry', (
    tester,
  ) async {
    final api = await pump(tester, enterRoom: false);
    api.joinError = '房间加入失败：房间密码不正确';
    await tester.tap(find.text('加入房间'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const ValueKey('房间号')), '87654321');
    await tester.enterText(find.byKey(const ValueKey('房间密码')), 'wrong-pass');
    await tester.tap(find.text('确认'));
    await tester.pumpAndSettle();
    expect(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.text(api.joinError!),
      ),
      findsOneWidget,
    );
    TextField field(String key) => tester.widget<TextField>(
      find.descendant(
        of: find.byKey(ValueKey(key)),
        matching: find.byType(TextField),
      ),
    );
    expect(field('房间号').controller!.text, '87654321');
    expect(field('房间密码').controller!.text, 'wrong-pass');
    await tester.pump(const Duration(seconds: 6));
    await tester.pumpAndSettle();
    expect(find.text(api.joinError!), findsOneWidget);
    expect(find.byTooltip('关闭提示'), findsNothing);
    expect(field('房间密码').enabled, isTrue);
    api.joinError = null;
    await tester.enterText(find.byKey(const ValueKey('房间密码')), 'correct-pass');
    await tester.tap(find.text('确认'));
    await tester.pumpAndSettle();
    expect(api.calls.where((call) => call.startsWith('join:')), [
      'join:87654321:wrong-pass:null',
      'join:87654321:correct-pass:null',
    ]);
    expect(find.byType(AlertDialog), findsNothing);
    expect(find.text('返回房间'), findsOneWidget);
    expect(find.text('房间加入失败：房间密码不正确'), findsNothing);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('create failure keeps the room draft and retries in place', (
    tester,
  ) async {
    final api = await pump(tester, empty: true);
    api.createException = const RoomException(
      'invalid room input',
      code: 'room_invalid',
    );
    await tester.tap(find.text('创建房间'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const ValueKey('房间名称')), 'Retry room');
    await tester.enterText(find.byKey(const ValueKey('房间密码')), 'password123');
    await tester.tap(find.text('确认'));
    await tester.pumpAndSettle();
    final form = find.byType(AlertDialog);
    expect(form, findsOneWidget);
    expect(
      find.descendant(of: form, matching: find.text('输入无效，请检查名称、密码、IP 或邀请设置')),
      findsOneWidget,
    );
    TextField field(String label) => tester.widget<TextField>(
      find.descendant(
        of: find.byKey(ValueKey(label)),
        matching: find.byType(TextField),
      ),
    );
    expect(field('房间名称').controller!.text, 'Retry room');
    expect(field('房间密码').controller!.text, 'password123');
    await tester.tap(find.byTooltip('显示房间密码'));
    await tester.pump();
    expect(field('房间密码').obscureText, isFalse);
    api.createException = null;
    await tester.tap(find.text('确认'));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
    expect(api.calls.where((call) => call.startsWith('create:')).length, 2);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  for (final changePassword in [false, true]) {
    testWidgets(
      'room edit keeps ${changePassword ? 'password' : 'name'} after server rejection',
      (tester) async {
        final api = await pump(tester);
        await tester.ensureVisible(find.text('房间设置'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('房间设置'));
        await tester.pumpAndSettle();
        final action = find.text(changePassword ? '更改密码' : '重命名');
        await tester.ensureVisible(action);
        await tester.pumpAndSettle();
        await tester.tap(action);
        await tester.pumpAndSettle();
        final key = ValueKey(changePassword ? '房间密码' : '房间名称');
        await tester.enterText(
          find.byKey(key),
          changePassword ? 'new-password' : 'Updated room',
        );
        api.mutationException = const RoomException(
          'room conflict',
          code: 'room_conflict',
        );
        await tester.tap(find.text('确认'));
        await tester.pumpAndSettle();
        expect(find.byType(AlertDialog), findsOneWidget);
        final field = tester.widget<TextField>(
          find.descendant(
            of: find.byKey(key),
            matching: find.byType(TextField),
          ),
        );
        expect(
          field.controller!.text,
          changePassword ? 'new-password' : 'Updated room',
        );
        api.mutationException = null;
        await tester.tap(find.text('确认'));
        await tester.pumpAndSettle();
        expect(find.byType(AlertDialog), findsNothing);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }

  testWidgets(
    'pending create prevents duplicates and cannot close a newer route after session change',
    (tester) async {
      late SettingsStore settings;
      final pending = Completer<FriendRoom>();
      final api = await pump(
        tester,
        empty: true,
        onStores: (s, _, _, _) => settings = s,
      );
      api.pendingCreate = pending;
      await tester.tap(find.text('创建房间'));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('房间名称')),
        'Pending room',
      );
      await tester.enterText(find.byKey(const ValueKey('房间密码')), 'password123');
      await tester.tap(find.text('确认'));
      await tester.pump();
      expect(
        tester
            .widget<FilledButton>(find.widgetWithText(FilledButton, '正在保存…'))
            .onPressed,
        isNull,
      );
      expect(api.calls.where((call) => call.startsWith('create:')).length, 1);
      final navigator = Navigator.of(tester.element(find.byType(AlertDialog)));
      unawaited(
        navigator.push(
          MaterialPageRoute<void>(
            builder: (_) => const Scaffold(body: Text('New account route')),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.runAsync(
        () => settings.updateSettings(
          settings.settings.copyWith(authToken: 'changed-session'),
        ),
      );
      pending.complete(FriendRoom.fromJson(_room('owner')));
      await tester.pumpAndSettle();
      expect(find.text('New account route'), findsOneWidget);
      expect(find.text('房间已创建'), findsNothing);
      navigator.pop();
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('room controls and join validation use English copy', (
    tester,
  ) async {
    await pump(tester, empty: true, languageCode: 'en');
    expect(find.text('Create room'), findsOneWidget);
    expect(find.text('Join room'), findsOneWidget);
    expect(find.byTooltip('Refresh rooms'), findsOneWidget);
    await tester.tap(find.text('Join room'));
    await tester.pumpAndSettle();
    expect(find.text('Room code or invitation link'), findsOneWidget);
    await tester.enterText(find.byKey(const ValueKey('房间号')), '123');
    await tester.tap(find.text('Confirm'));
    await tester.pumpAndSettle();
    expect(
      find.text('Enter an 8-digit room code or a complete invitation link'),
      findsOneWidget,
    );
    expect(find.byTooltip('Show room password'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'English room details localize connection stages, settings and device context',
    (tester) async {
      await pump(tester, languageCode: 'en', snapshot: _snapshot());
      expect(find.text('Some links established'), findsOneWidget);
      expect(find.text('Devices and connections · 3'), findsOneWidget);
      expect(find.text("This device's room traffic"), findsOneWidget);
      expect(find.text('Connection and startup'), findsOneWidget);
      await tester.ensureVisible(
        find.byKey(const ValueKey('room-device-device-1')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('room-device-device-1')));
      await tester.pumpAndSettle();
      expect(find.text('Device details'), findsOneWidget);
      expect(find.textContaining('Room data:'), findsOneWidget);
      expect(
        find.textContaining('Link and receive status do not guarantee'),
        findsOneWidget,
      );
      expect(find.textContaining('房间数据：'), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  test(
    'room copy localizes typed errors and leaves runtime ownership untouched',
    () {
      final en = RoomStrings.fromCode('en');
      expect(
        en.error(
          const RoomException('server message', code: 'room_ip_conflict'),
        ),
        contains('Cannot assign this IP'),
      );
      expect(en.error(const RoomException('未知运行时错误')), isNot(contains('未知')));
      expect(en.text('房间号 {0}', ['12345678']), 'Room code 12345678');
      expect(
        en.runtimeText('已达到并行房间上限 8'),
        'Maximum parallel rooms reached: 8',
      );
      expect(
        en.connectivityLabel(
          const RoomConnectivitySummary(
            direct: 1,
            relay: 1,
            pending: 0,
            offline: 0,
          ),
        ),
        'Direct and relay',
      );
    },
  );

  testWidgets('room device deep link resolves only inside its requested room', (
    tester,
  ) async {
    const secondId = 'room-22222222222222222222222222222222';
    var consumed = 0;
    final firstRoom = FriendRoom.fromJson(_room('member'));
    final secondRoom = FriendRoom.fromJson({
      ..._room('member'),
      'id': secondId,
      'room_code': '22222222',
      'name': firstRoom.name,
    });
    RoomRoster roster(FriendRoom room, String ip) => RoomRoster.fromJson({
      'room': {
        ..._room('member'),
        'id': room.id,
        'name': room.name,
        'room_code': room.code,
      },
      'members': [
        {'user_id': 'member', 'role': 'member', 'username': 'Friend'},
      ],
      'devices': [
        {
          'id': 'same-device',
          'node_id': 'same-node',
          'device_name': 'Shared device',
          'virtual_ip': ip,
          'user_id': 'member',
          'online': false,
        },
      ],
    });
    await pump(
      tester,
      initialRoomId: secondId,
      initialDeviceId: 'same-node',
      canConnect: true,
      onInitialDeviceOpened: () => consumed++,
      configureApi: (api) {
        api.roomListOverride = [firstRoom, secondRoom];
        api.rosterOverrides = {
          _roomId: roster(firstRoom, '10.21.1.3'),
          secondId: roster(secondRoom, '10.21.1.4'),
        };
      },
    );
    expect(consumed, 1);
    final details = detailsSurface();
    expect(details, findsOneWidget);
    expect(
      find.descendant(
        of: details,
        matching: find.textContaining(firstRoom.name),
      ),
      findsWidgets,
    );
    expect(
      find.descendant(of: details, matching: find.text('10.21.1.4')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: details, matching: find.text('10.21.1.3')),
      findsNothing,
    );
    expect(
      find.byKey(const Key('node-detail-speedtest-same-node')),
      findsNothing,
    );
    await tester.tap(find.byKey(const Key('nodes-detail-close')));
    await tester.pumpAndSettle();
    await tester.pumpWidget(const SizedBox.shrink());
  });

  for (final missingRoom in [false, true]) {
    testWidgets(
      'unavailable deep-link ${missingRoom ? 'room' : 'device'} consumes its return intent once',
      (tester) async {
        var consumed = 0;
        var returns = 0;
        var pendingReturn = true;
        await pump(
          tester,
          initialRoomId: missingRoom
              ? 'room-22222222222222222222222222222222'
              : _roomId,
          initialDeviceId: 'missing-device',
          onInitialDeviceOpened: () => consumed++,
          onDeviceDetailsClosed: () {
            if (pendingReturn) {
              returns++;
              pendingReturn = false;
            }
          },
        );
        expect(consumed, 1);
        expect(returns, 1);
        expect(find.byKey(const Key('nodes-detail-close')), findsNothing);
        expect(
          find.text(missingRoom ? '该房间已不可用，请刷新房间列表。' : '该设备已不在此房间，请查看最新设备列表。'),
          findsOneWidget,
        );
        if (missingRoom) {
          await tester.tap(find.byKey(const ValueKey('room-card-$_roomId')));
          await tester.pumpAndSettle();
        }
        await tester.ensureVisible(
          find.byKey(const ValueKey('room-device-device-1')),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('room-device-device-1')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('nodes-detail-close')));
        await tester.pumpAndSettle();
        expect(returns, 1);
        expect(consumed, 1);
        expect(find.text('返回房间'), findsOneWidget);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }

  testWidgets(
    'English room detail remains usable on a phone at 200 percent text',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await pump(
        tester,
        languageCode: 'en',
        textScale: 2,
        snapshot: _trafficSnapshot(),
      );
      expect(tester.takeException(), isNull);
      final device = find.byKey(const ValueKey('room-device-device-1'));
      await tester.ensureVisible(device);
      await tester.pumpAndSettle();
      // With real CJK/Latin test fonts at 200% the row center can land on an
      // inline action (for example copy IP). Tap the row's own padding area to
      // verify the row surface reopens device details without hitting a child.
      final rowRect = tester.getRect(device);
      await tester.tapAt(rowRect.topLeft + const Offset(8, 8));
      await tester.pumpAndSettle();
      expect(find.text('Device details'), findsOneWidget);
      expect(find.byType(Dialog), findsNothing);
      expect(tester.takeException(), isNull);
      await tester.tap(find.byKey(const Key('nodes-detail-close')));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  for (final phoneSize in [const Size(390, 844), const Size(844, 390)]) {
    testWidgets(
      'phone room device details open full screen and return to the room at $phoneSize',
      (tester) async {
        tester.view.physicalSize = phoneSize;
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        var closed = 0;
        await pump(
          tester,
          initialRoomId: _roomId,
          initialDeviceId: 'device-1',
          onDeviceDetailsClosed: () => closed++,
        );
        expect(find.byType(Dialog), findsNothing);
        expect(find.byKey(const Key('nodes-detail-close')), findsOneWidget);
        expect(find.text('设备详情'), findsOneWidget);
        await tester.tap(find.byKey(const Key('nodes-detail-close')));
        await tester.pumpAndSettle();
        expect(closed, 1);
        expect(find.text('返回房间'), findsOneWidget);
        expect(find.byKey(const Key('nodes-detail-close')), findsNothing);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }

  testWidgets('connection phase displays fine-grained status labels', (
    tester,
  ) async {
    // One confirmed Direct plus one unconfirmed online peer is only partial.
    final directSnap = _snapshot(verified: true);
    await pump(tester, snapshot: directSnap, enterRoom: false);
    await tester.pumpAndSettle();
    expect(find.text('部分链路已建立'), findsWidgets);
    expect(find.text('直连已建立'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());

    // 2. Waiting for peer
    final waitingSnap = DiagnosticsSnapshot.fromJson({
      'network_id': _roomId,
      'virtual_ip': '10.21.1.2',
      'node_id': 'local',
      'peers': <dynamic>[],
    });
    await pump(tester, snapshot: waitingSnap, enterRoom: false);
    await tester.pumpAndSettle();
    expect(find.text('等待好友'), findsWidgets);
    await tester.pumpWidget(const SizedBox.shrink());

    // 3. Handshaking
    final handshakingSnap = DiagnosticsSnapshot.fromJson({
      'network_id': _roomId,
      'virtual_ip': '10.21.1.2',
      'node_id': 'local',
      'peers': [
        {
          'node_id': 'device-1',
          'device_name': '好友电脑',
          'virtual_ip': '10.21.1.3',
          'online': true,
          'state': 'handshake',
        },
      ],
    });
    await pump(tester, snapshot: handshakingSnap, enterRoom: false);
    await tester.pumpAndSettle();
    expect(find.text('建立加密会话'), findsWidgets);
    await tester.pumpWidget(const SizedBox.shrink());

    // 4. Relay confirmed
    final relaySnap = DiagnosticsSnapshot.fromJson({
      'network_id': _roomId,
      'virtual_ip': '10.21.1.2',
      'node_id': 'local',
      'peers': [
        {
          'node_id': 'device-1',
          'device_name': '好友电脑',
          'virtual_ip': '10.21.1.3',
          'online': true,
          'active_path': 'relay',
          'state': 'relay',
          'relay_confirmed_endpoint': '1.2.3.4:443',
          'relay_confirmed_generation': 1,
        },
      ],
    });
    await pump(tester, snapshot: relaySnap, enterRoom: false);
    await tester.pumpAndSettle();
    expect(find.text('中继已建立'), findsWidgets);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('review: unconfirmed relay is not shown as available', (
    tester,
  ) async {
    final snap = DiagnosticsSnapshot.fromJson({
      'network_id': _roomId,
      'virtual_ip': '10.21.1.2',
      'node_id': 'local',
      'peers': [
        {
          'node_id': 'device-1',
          'online': true,
          'active_path': 'relay',
          'state': 'connecting',
        },
      ],
    });
    expect(snap.peers.single.isRelayVerified, isFalse);
    await pump(tester, snapshot: snap, enterRoom: false);
    final readyLabels = find.textContaining('中继已建立').evaluate().length;
    await tester.pumpWidget(const SizedBox.shrink());
    expect(
      readyLabels,
      0,
      reason: 'An unconfirmed transport path is not an encrypted usable relay',
    );
  });

  testWidgets('review: transition polling reads daemon status within 600ms', (
    tester,
  ) async {
    _RoomRuntime.instances.clear();
    await pump(
      tester,
      snapshot: _snapshot(verified: false),
      enterRoom: false,
      enableDaemonPolling: true,
    );
    final runtime = _RoomRuntime.instances.last;
    final before = runtime.statusCalls;
    runtime.snapshot = _snapshot(verified: true);
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pumpAndSettle();
    final after = runtime.statusCalls;
    await tester.pumpWidget(const SizedBox.shrink());
    expect(
      after,
      greaterThan(before),
      reason: '500ms adaptive polling must fetch a fresh daemon snapshot',
    );
  });
  testWidgets(
    'authentication failure outranks catalog retry without duplicate prompts',
    (tester) async {
      final api = await pump(
        tester,
        enterRoom: false,
        onReauthenticate: () {},
        configureApi: (api) => api.listException = _expired,
      );
      expect(
        find.byKey(const ValueKey('room-session-expired')),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('retry-room-catalog')), findsNothing);
      expect(find.text('重新登录'), findsOneWidget);
      expect(api.listCalls, greaterThan(0));
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'UI06B room member confirm keeps keyboard focus, cancels on Escape, and captures synthetic screenshot',
    (tester) async {
      tester.view.physicalSize = const Size(1200, 1500);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final api = await pump(
        tester,
        theme: ThemeData(
          platform: TargetPlatform.macOS,
          fontFamily: 'Noto Sans SC',
        ),
      );
      await tester.tap(find.byKey(const ValueKey('room-tab-manage')));
      await tester.pumpAndSettle();
      await tester.tap(find.textContaining('成员管理 ·'));
      await tester.pumpAndSettle();
      final manage = find.byTooltip('管理成员 阿明');
      expect(manage, findsOneWidget);
      await tester.tap(manage);
      await tester.pumpAndSettle();
      await tester.tap(find.text('移除成员'));
      await tester.pumpAndSettle();
      final dialog = find.byType(AlertDialog);
      expect(dialog, findsOneWidget);
      expect(find.text('移除成员'), findsWidgets);
      expect(FocusScope.of(tester.element(dialog)).hasFocus, isTrue);
      await saveUi06bScreenshot(tester, 'room-member-confirm-dialog');
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      expect(
        api.calls.where((call) => call.startsWith('DELETE')),
        isEmpty,
        reason: 'Escape must cancel without removing the member',
      );
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'UI21 room join dialog 5 languages 200% narrow traps Tab and restores focus on Escape',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      const languages = ['zh-Hans', 'en', 'zh-Hant', 'ja', 'ko'];
      for (final language in languages) {
        final strings = RoomStrings.fromCode(language);
        final api = await pump(
          tester,
          empty: true,
          enterRoom: false,
          languageCode: language,
          textScale: 2,
          platform: TargetPlatform.macOS,
        );
        final joinLabel = strings.text('加入房间');
        final trigger = find.ancestor(
          of: find.text(joinLabel),
          matching: find.byWidgetPredicate(
            (widget) => widget is ButtonStyleButton,
          ),
        );
        await tester.ensureVisible(trigger);
        await tester.pumpAndSettle();
        var reached = false;
        for (var i = 0; i < 80 && !reached; i++) {
          await tester.sendKeyEvent(LogicalKeyboardKey.tab);
          await tester.pump();
          reached = _roomFocusWithin(tester, trigger);
        }
        expect(
          reached,
          isTrue,
          reason: 'Tab must reach join trigger ($language)',
        );
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pumpAndSettle();
        final dialog = find.byType(AlertDialog);
        expect(dialog, findsOneWidget, reason: 'join dialog ($language)');
        expect(tester.takeException(), isNull, reason: 'overflow ($language)');
        final confirm = find.text(strings.text('确认'));
        expect(confirm, findsOneWidget);
        expect(
          tester.getRect(confirm).bottom,
          lessThanOrEqualTo(844),
          reason: 'confirm action must stay in viewport ($language)',
        );
        for (var i = 0; i < 8; i++) {
          await tester.sendKeyEvent(LogicalKeyboardKey.tab);
          await tester.pump();
          expect(
            _roomFocusWithin(tester, dialog),
            isTrue,
            reason: 'Tab escaped join dialog ($language step $i)',
          );
        }
        for (var i = 0; i < 8; i++) {
          await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
          await tester.sendKeyEvent(LogicalKeyboardKey.tab);
          await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
          await tester.pump();
          expect(
            _roomFocusWithin(tester, dialog),
            isTrue,
            reason: 'Shift-Tab escaped join dialog ($language step $i)',
          );
        }
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
        expect(dialog, findsNothing, reason: 'Escape closes join ($language)');
        expect(
          api.calls.where((call) => call.startsWith('join:')),
          isEmpty,
          reason: 'Escape must not join ($language)',
        );
        expect(
          _roomFocusWithin(tester, trigger),
          isTrue,
          reason: 'Escape must restore join trigger focus ($language)',
        );
        await tester.pumpWidget(const SizedBox.shrink());
      }
    },
  );
  testWidgets(
    'UI21 leave confirmation 5 languages 200% narrow fits and Escape cancels safely',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      const languages = ['zh-Hans', 'en', 'zh-Hant', 'ja', 'ko'];
      for (final language in languages) {
        final strings = RoomStrings.fromCode(language);
        final api = await pump(
          tester,
          role: 'member',
          controls: true,
          languageCode: language,
          textScale: 2,
          platform: TargetPlatform.macOS,
          theme: language == 'en'
              ? AppTheme.darkTheme.copyWith(platform: TargetPlatform.macOS)
              : null,
        );
        final leave = find.text(strings.text('退出房间'));
        await tester.ensureVisible(leave);
        await tester.pumpAndSettle();
        await tester.tap(leave);
        await tester.pumpAndSettle();
        final dialog = find.byType(AlertDialog);
        expect(dialog, findsOneWidget, reason: 'leave dialog ($language)');
        final confirm = find.text(strings.text('确认'));
        expect(confirm, findsOneWidget);
        expect(tester.takeException(), isNull, reason: 'overflow ($language)');
        expect(
          tester.getRect(confirm).bottom,
          lessThanOrEqualTo(844),
          reason: 'leave confirm must stay in viewport ($language)',
        );
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
        expect(dialog, findsNothing, reason: 'Escape closes leave ($language)');
        expect(
          api.calls.where((call) => call.contains('/leave')),
          isEmpty,
          reason: 'Escape must not leave ($language)',
        );
        await tester.pumpWidget(const SizedBox.shrink());
      }
    },
  );
  testWidgets(
    'UI20 room member confirm narrow 200 percent en-dark and zh-light screenshots',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      for (final dark in [true, false]) {
        final english = dark;
        final api = await pump(
          tester,
          languageCode: english ? 'en-US' : 'zh-CN',
          textScale: 2,
          platform: TargetPlatform.macOS,
          theme: (dark ? AppTheme.darkTheme : AppTheme.lightTheme).copyWith(
            platform: TargetPlatform.macOS,
          ),
        );
        final settingsLabel = english ? 'Room settings' : '房间设置';
        final settingsFinder = find.text(settingsLabel);
        await tester.ensureVisible(settingsFinder);
        await tester.pumpAndSettle();
        await tester.tap(settingsFinder);
        await tester.pumpAndSettle();
        final membersFinder = find.textContaining(
          english ? 'Manage members ·' : '成员管理 ·',
        );
        await tester.ensureVisible(membersFinder);
        await tester.pumpAndSettle();
        await tester.tap(membersFinder);
        await tester.pumpAndSettle();
        final manage = find.byTooltip(english ? 'Manage member 阿明' : '管理成员 阿明');
        await tester.ensureVisible(manage);
        await tester.pumpAndSettle();
        await tester.tap(manage);
        await tester.pumpAndSettle();
        await tester.tap(find.text(english ? 'Remove member' : '移除成员'));
        await tester.pumpAndSettle();
        final dialog = find.byType(AlertDialog);
        expect(dialog, findsOneWidget);
        expect(FocusScope.of(tester.element(dialog)).hasFocus, isTrue);
        await saveUi06bScreenshot(
          tester,
          dark
              ? 'ui20-room-member-narrow-200-en-dark'
              : 'ui20-room-member-narrow-200-zh-light',
        );
        expect(tester.takeException(), isNull);
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
        expect(find.byType(AlertDialog), findsNothing);
        expect(
          api.calls.where((call) => call.startsWith('DELETE')),
          isEmpty,
          reason: 'Escape must cancel without removing the member',
        );
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
      }
    },
  );
  testWidgets(
    'UI21 stress: room switching, repeated entry, and late join response stay bounded',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      const secondId = 'room-1123456789abcdef0123456789abcdef';
      int overlayEntries() => find
          .byWidgetPredicate(
            (widget) => widget.runtimeType.toString() == '_OverlayEntryWidget',
          )
          .evaluate()
          .length;
      var pageRebuilds = 0;
      var subtreeRebuilds = 0;
      bool underRooms(Element element) {
        if (element.widget is RoomsPage) return true;
        var found = false;
        element.visitAncestorElements((ancestor) {
          if (ancestor.widget is RoomsPage) {
            found = true;
            return false;
          }
          return true;
        });
        return found;
      }

      final previousHook = debugOnRebuildDirtyWidget;
      debugOnRebuildDirtyWidget = (element, builtOnce) {
        if (element.widget is RoomsPage) pageRebuilds += 1;
        if (underRooms(element)) subtreeRebuilds += 1;
      };
      addTearDown(() => debugOnRebuildDirtyWidget = previousHook);

      for (var round = 0; round < 4; round++) {
        await pump(
          tester,
          enterRoom: false,
          platform: TargetPlatform.macOS,
          role: 'member',
          canConnect: true,
          snapshot: _snapshot(),
          configureApi: (api) =>
              api.pendingList = Completer<List<FriendRoom>>()
                ..complete([
                  for (final id in [_roomId, secondId])
                    FriendRoom.fromJson({
                      ..._room('member'),
                      'id': id,
                      'member_count': 2,
                      'online_member_count': 1,
                    }),
                ]),
        );
        final card = find.byKey(
          ValueKey('room-card-${round.isEven ? _roomId : secondId}'),
        );
        await tester.ensureVisible(card);
        await tester.pumpAndSettle();
        await tester.tap(card);
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(overlayEntries(), greaterThan(0));
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
        expect(overlayEntries(), 0);
      }

      final joinApi = await pump(
        tester,
        enterRoom: false,
        platform: TargetPlatform.macOS,
        configureApi: (api) => api.pendingJoin = Completer<FriendRoom>(),
      );
      await tester.tap(find.text('加入房间'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(const ValueKey('房间号')), '87654321');
      await tester.enterText(find.byKey(const ValueKey('房间密码')), 'password456');
      await tester.tap(find.text('确认'));
      await tester.pump();
      expect(joinApi.calls.where((call) => call.startsWith('join:')), [
        'join:87654321:password456:null',
      ]);
      expect(find.byType(AlertDialog), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      expect(overlayEntries(), 0);
      joinApi.pendingJoin!.complete(FriendRoom.fromJson(_room('member')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(tester.takeException(), isNull);
      expect(pageRebuilds, greaterThan(0));
      expect(subtreeRebuilds, lessThan(20000));
      // ignore: avoid_print
      print(
        'UI21 room stress rounds=4 joins=1 pageRebuilds=$pageRebuilds subtreeRebuilds=$subtreeRebuilds overlayAfterUnmount=${overlayEntries()}',
      );
    },
  );

  testWidgets(
    'room input dialog fields accept mouse paste and right-click paste and retain drafts',
    (tester) async {
      tester.view.physicalSize = const Size(1400, 1000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      String? clipboardText = 'Pasted Room';
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        switch (call.method) {
          case 'Clipboard.getData':
            return clipboardText == null
                ? null
                : <String, dynamic>{'text': clipboardText};
          case 'Clipboard.setData':
            clipboardText =
                (call.arguments as Map<Object?, Object?>)['text'] as String?;
            return null;
          case 'Clipboard.hasStrings':
            return <String, dynamic>{'value': (clipboardText ?? '').isNotEmpty};
        }
        return null;
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
      );
      await pump(
        tester,
        empty: true,
        platform: TargetPlatform.macOS,
        languageCode: 'zh-CN',
      );
      await tester.tap(find.text('创建房间'));
      await tester.pumpAndSettle();
      final nameField = find.byKey(const ValueKey('房间名称'));
      final passwordField = find.byKey(const ValueKey('房间密码'));
      final nameInput = find.descendant(
        of: nameField,
        matching: find.byType(TextField),
      );
      final passwordInput = find.descendant(
        of: passwordField,
        matching: find.byType(TextField),
      );
      await tester.tap(nameInput, kind: PointerDeviceKind.mouse);
      await tester.pumpAndSettle();
      await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyV);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
      await tester.pumpAndSettle();
      expect(
        tester.widget<TextField>(nameInput).controller!.text,
        'Pasted Room',
      );
      clipboardText = 'password123';
      await tester.tapAt(
        tester.getCenter(passwordInput),
        buttons: kSecondaryButton,
        kind: PointerDeviceKind.mouse,
      );
      await tester.pumpAndSettle();
      expect(find.text('Paste'), findsOneWidget);
      await tester.tap(find.text('Paste'));
      await tester.pumpAndSettle();
      expect(
        tester.widget<TextField>(passwordInput).controller!.text,
        'password123',
      );
      expect(tester.widget<TextField>(passwordInput).obscureText, isTrue);
      await tester.tap(
        find.descendant(
          of: passwordField,
          matching: find.byIcon(Icons.visibility_outlined),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.widget<TextField>(passwordInput).obscureText, isFalse);
      expect(
        tester.widget<TextField>(passwordInput).controller!.text,
        'password123',
      );
      await tester.enterText(passwordInput, 'short');
      await tester.tap(find.text('确认'));
      await tester.pumpAndSettle();
      expect(find.text('密码需为 8–72 字节'), findsOneWidget);
      expect(
        tester.widget<TextField>(nameInput).controller!.text,
        'Pasted Room',
      );
      expect(tester.widget<TextField>(passwordInput).controller!.text, 'short');
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      expect(tester.takeException(), isNull);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.macOS),
  );

  testWidgets(
    'room input dialog disables controls and drops field focus while saving',
    (tester) async {
      final pending = Completer<FriendRoom>();
      final api = await pump(tester, empty: true);
      api.pendingCreate = pending;
      await tester.tap(find.text('创建房间'));
      await tester.pumpAndSettle();
      final name = find.byKey(const ValueKey('房间名称'));
      final password = find.byKey(const ValueKey('房间密码'));
      await tester.enterText(name, '保存中的房间');
      await tester.enterText(password, 'password123');
      await tester.tap(find.text('确认'));
      await tester.pump();
      final nameInput = find.descendant(
        of: name,
        matching: find.byType(TextField),
      );
      final passwordInput = find.descendant(
        of: password,
        matching: find.byType(TextField),
      );
      expect(tester.widget<TextField>(nameInput).enabled, isFalse);
      expect(tester.widget<TextField>(passwordInput).enabled, isFalse);
      expect(tester.widget<TextField>(nameInput).focusNode!.hasFocus, isFalse);
      expect(
        tester.widget<TextField>(passwordInput).focusNode!.hasFocus,
        isFalse,
      );
      expect(
        tester
            .widget<FilledButton>(find.widgetWithText(FilledButton, '正在保存…'))
            .onPressed,
        isNull,
      );
      expect(
        tester
            .widget<TextButton>(find.widgetWithText(TextButton, '取消'))
            .onPressed,
        isNull,
      );
      final close = find.descendant(
        of: find.byType(AlertDialog),
        matching: find.byIcon(Icons.close_rounded),
      );
      expect(
        tester
            .widget<IconButton>(
              find.ancestor(of: close, matching: find.byType(IconButton)),
            )
            .onPressed,
        isNull,
      );
      for (var i = 0; i < 4; i++) {
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pump();
      }
      final focusContext = FocusManager.instance.primaryFocus?.context;
      expect(
        focusContext?.findAncestorWidgetOfExactType<FilledButton>(),
        isNull,
      );
      expect(focusContext?.findAncestorWidgetOfExactType<TextButton>(), isNull);
      expect(focusContext?.findAncestorWidgetOfExactType<TextField>(), isNull);
      pending.complete(FriendRoom.fromJson(_room('owner')));
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'room input dialog advances Next and returns focus to the first invalid field',
    (tester) async {
      final api = await pump(tester, empty: true);
      await tester.tap(find.text('创建房间'));
      await tester.pumpAndSettle();
      Finder input(String key) => find.descendant(
        of: find.byKey(ValueKey(key)),
        matching: find.byType(TextField),
      );
      final name = input('房间名称');
      final password = input('房间密码');
      expect(tester.widget<TextField>(name).focusNode!.hasFocus, isTrue);
      await tester.enterText(name, '一起玩');
      await tester.testTextInput.receiveAction(TextInputAction.next);
      await tester.pump();
      expect(tester.widget<TextField>(password).focusNode!.hasFocus, isTrue);
      await tester.enterText(password, 'password123');
      // Shift-Tab returns to the previous field without moving the text.
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await tester.pump();
      expect(tester.widget<TextField>(name).focusNode!.hasFocus, isTrue);
      // A mouse click on the visibility child keeps the password editable.
      await tester.tap(password, kind: PointerDeviceKind.mouse);
      await tester.pump();
      await tester.tap(find.byTooltip('显示房间密码'));
      await tester.pumpAndSettle();
      expect(tester.widget<TextField>(password).obscureText, isFalse);
      expect(
        tester.widget<TextField>(password).controller!.text,
        'password123',
      );
      // Validation keeps the error inline and returns focus to the target.
      await tester.enterText(name, '');
      await tester.tap(password, kind: PointerDeviceKind.mouse);
      await tester.pump();
      expect(tester.widget<TextField>(password).focusNode!.hasFocus, isTrue);
      await tester.tap(find.text('确认'));
      await tester.pumpAndSettle();
      expect(find.text('请输入 1–64 个字符的名称'), findsOneWidget);
      expect(tester.widget<TextField>(name).focusNode!.hasFocus, isTrue);
      expect(tester.widget<TextField>(password).focusNode!.hasFocus, isFalse);
      expect(api.calls.where((call) => call.startsWith('create:')), isEmpty);
      // The focused invalid field keeps its single red focus border.
      await tester.enterText(name, '一起玩');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pump();
      expect(tester.widget<TextField>(password).focusNode!.hasFocus, isTrue);
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
      expect(api.calls, contains('create:一起玩:password123'));
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}

bool _roomFocusWithin(WidgetTester tester, Finder scope) {
  final focusContext = FocusManager.instance.primaryFocus?.context;
  if (focusContext == null) return false;
  final scopeElement = tester.element(scope);
  if (identical(focusContext, scopeElement)) return true;
  var found = false;
  focusContext.visitAncestorElements((element) {
    if (identical(element, scopeElement)) {
      found = true;
      return false;
    }
    return true;
  });
  return found;
}
