import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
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
import 'package:p2wlan_flutter_client/core/daemon/daemon_controller.dart';
import 'package:p2wlan_flutter_client/core/models/diagnostics_models.dart';
import 'package:p2wlan_flutter_client/core/rooms/parallel_rooms.dart';
import 'package:p2wlan_flutter_client/core/security/secure_token_repository.dart';
import 'package:p2wlan_flutter_client/core/state/settings_store.dart';
import 'package:p2wlan_flutter_client/core/state/status_store.dart';
import 'package:p2wlan_flutter_client/core/update/update_models.dart';
import 'package:p2wlan_flutter_client/core/update/update_service.dart';
import 'package:p2wlan_flutter_client/features/rooms/rooms_page.dart';
import 'package:p2wlan_flutter_client/features/settings/settings_page.dart';

const _rootKey = ValueKey('first-d-visual-root');
const _ownerRoomId = 'room-0123456789abcdef0123456789abcdef';
const _weekendRoomId = 'room-22222222222222222222222222222222';
const _homeRoomId = 'room-33333333333333333333333333333333';
const _token = 'a.eyJ1c2VyX2lkIjoiY3VycmVudC11c2VyIn0.b';
const _server = 'https://control.example.com';
const _updateUrl = 'https://github.com/yhan-sun/p2wlan/releases/tag/v1.0.6';

String? _captureDirOverride;

String? _outDir() {
  final override = _captureDirOverride;
  if (override != null && override.trim().isNotEmpty) return override.trim();
  final v = Platform.environment['P2WLAN_FIRST_D_DIR'];
  if (v == null || v.trim().isEmpty) return null;
  return v.trim();
}

String _materialFontsDirectory() {
  final candidates = <String>[
    if (Platform.environment['FLUTTER_ROOT'] case final root?)
      '$root/bin/cache/artifacts/material_fonts',
    '${File(Platform.resolvedExecutable).parent.parent.parent.path}/artifacts/material_fonts',
  ];
  for (final c in candidates) {
    if (Directory(c).existsSync()) return c;
  }
  throw StateError('Flutter material_fonts not found');
}

Future<void> _loadFonts() async {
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

  final sdk = _materialFontsDirectory();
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
    'Microsoft YaHei UI',
    'Microsoft JhengHei UI',
    'Yu Gothic UI',
    'Malgun Gothic',
    'Microsoft YaHei',
    'PingFang SC',
    'PingFang TC',
    'Hiragino Sans',
    'Apple SD Gothic Neo',
    'Noto Sans CJK SC',
    'Noto Sans CJK TC',
    'Noto Sans CJK JP',
    'Noto Sans CJK KR',
    'Source Han Sans SC',
    'Source Han Sans TC',
    'Source Han Sans JP',
    'Source Han Sans KR',
    'Hiragino Sans GB',
    'WenQuanYi Micro Hei',
    'Arial',
    'sans-serif',
  ]) {
    await register(family, cjk);
  }
  if (_outDir() != null ||
      Platform.environment['P2WLAN_POLISH_D_DIR']?.trim().isNotEmpty == true ||
      Platform.environment['P2WLAN_DETAIL_D_DIR']?.trim().isNotEmpty == true ||
      Platform.environment['P2WLAN_DETAIL_IDENTITY_DIR']?.trim().isNotEmpty ==
          true) {
    final fullCjk = [
      File('/System/Library/Fonts/Supplemental/Arial Unicode.ttf'),
      File('/System/Library/Fonts/Supplemental/AppleGothic.ttf'),
    ];
    if (fullCjk.every((f) => f.existsSync())) {
      for (final family in const [
        'Microsoft JhengHei UI',
        'Microsoft JhengHei',
        'Yu Gothic UI',
        'YuGothic',
        'Malgun Gothic',
        'Apple SD Gothic Neo',
        'Hiragino Sans',
        'PingFang TC',
        'PingFang SC',
        'Noto Sans CJK TC',
        'Noto Sans CJK JP',
        'Noto Sans CJK KR',
      ]) {
        await register(family, fullCjk);
      }
    }
  }
}

class _VisualDiagnostics extends DiagnosticsApi {
  _VisualDiagnostics(this.snapshot);
  final DiagnosticsSnapshot snapshot;
  @override
  Future<bool> fetchHealth(String diagnosticsUrl) async => true;
  @override
  Future<DiagnosticsSnapshot> fetchStatus(String diagnosticsUrl) async =>
      snapshot;
  @override
  void close() {}
}

class _VisualDaemon extends DaemonController {
  _VisualDaemon(DiagnosticsApi api, {this.localIdentity = false})
    : super(diagnosticsApi: api);
  final bool localIdentity;
  @override
  String get clientLogPath => '~/Library/Logs/P2WLAN/p2wlan-client.log';
  @override
  String get daemonLogPath => '~/Library/Logs/P2WLAN/p2wlan-daemon.log';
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
      const DaemonCommandResult(ok: true, message: 'fixture', graceful: true);
  @override
  Future<Map<String, String>?> roomDeviceIdentity(AppSettings settings) async =>
      localIdentity
      ? {
          'node_id': 'local-room-node',
          'public_key': 'local-public-key',
          'device_name': 'MacBook Air',
          'platform': 'macos',
        }
      : null;
}

class _VisualSettingsStore extends SettingsStore {
  _VisualSettingsStore({
    required super.settingsFile,
    required super.tokenRepository,
    super.resolveSystemLanguageCode,
  });
  @override
  String? get configPath => '~/.config/p2wlan/settings.json';
}

class _VisualStatus extends StatusStore {
  _VisualStatus(
    SettingsStore settings,
    this.snapshotValue, {
    bool localIdentity = false,
  }) : super(
         settingsStore: settings,
         diagnosticsApi: _VisualDiagnostics(snapshotValue),
         daemonController: _VisualDaemon(
           _VisualDiagnostics(snapshotValue),
           localIdentity: localIdentity,
         ),
         parallelRooms: ParallelRooms(
           readSettings: () => settings.settings,
           runtimeFactory: (_) => throw UnimplementedError('fixture'),
           supported: false,
           refreshInterval: Duration.zero,
         ),
         enableEventPolling: false,
         enableFreshnessTimer: false,
       );
  final DiagnosticsSnapshot snapshotValue;
  @override
  DiagnosticsSnapshot? get snapshot => snapshotValue;
  @override
  bool get healthReachable => true;
  @override
  bool get online => true;
  @override
  bool get snapshotStale => false;
  @override
  bool get daemonReachable => true;
  @override
  bool get statusReachable => true;
  @override
  bool get daemonBusy => false;
  @override
  bool get daemonStarting => false;
  @override
  int get sessionRevision => 0;
  @override
  DateTime? get lastSuccessfulStatusAt => DateTime.utc(2026, 12, 28, 10, 24);
  @override
  Future<void> refresh({bool silent = false}) async {}
}

class _RoomBackend {
  _RoomBackend({
    required this.rooms,
    required this.rosters,
    this.failList = false,
  });
  final Map<String, Map<String, dynamic>> rooms;
  final Map<String, Map<String, dynamic>> rosters;
  final bool failList;
  final requests = <String>[];

  Map<String, dynamic> response(String method, String path, String body) {
    requests.add('$method $path $body');
    if (path == '/api/v1/profile' && method == 'GET') {
      return {
        'user': {'email': 'demo@example.com', 'username': '林澈'},
      };
    }
    if (method == 'GET' && path == '/api/v1/rooms') {
      return {
        'room_protocol_version': 1,
        'user_id': 'current-user',
        'rooms': rooms.values.toList(),
      };
    }
    if (method == 'POST' && path == '/api/v1/rooms/join') {
      final payload = body.isEmpty
          ? const <String, dynamic>{}
          : jsonDecode(body) as Map<String, dynamic>;
      final code = payload['room_code'] as String? ?? '12345678';
      final room = _roomJson(
        _homeRoomId,
        name: '新加入的房间',
        code: code,
        role: 'member',
        cidr: '10.21.4.0/24',
      );
      rooms[_homeRoomId] = room;
      return {'room': room};
    }
    final parts = path.split('/');
    final roomIndex = parts.indexOf('rooms') + 1;
    if (roomIndex > 0 && roomIndex < parts.length) {
      final id = parts[roomIndex];
      if (method == 'GET' && rooms.containsKey(id)) {
        if (parts.length > roomIndex + 1 && parts.last == 'invites') {
          return {'invites': []};
        }
        return rosters[id] ?? _defaultRoster(rooms[id]!);
      }
      if (method == 'GET' &&
          roomIndex + 1 < parts.length &&
          parts[roomIndex + 1] == 'invites') {
        return {'invites': []};
      }
      if (method == 'GET' &&
          parts.length == roomIndex + 2 &&
          parts.last == 'device-access') {
        return {'device_access': []};
      }
    }
    if (method == 'GET' && path.endsWith('/invites')) {
      return {'invites': []};
    }
    if (method == 'POST' && path.endsWith('/join')) {
      return {'room': rooms.values.first};
    }
    return {'error_code': 'room_invalid'};
  }
}

Map<String, dynamic> _roomJson(
  String id, {
  required String name,
  required String code,
  String role = 'owner',
  String cidr = '10.21.4.0/24',
  int members = 4,
  int onlineMembers = 3,
}) => {
  'id': id,
  'room_code': code,
  'name': name,
  'cidr': cidr,
  'owner_id': role == 'owner' ? 'current-user' : 'owner-user',
  'role': role,
  'join_locked': false,
  'owner_username': role == 'owner' ? '林澈' : '周岚',
  'member_count': members,
  'online_member_count': onlineMembers,
  'device_controls_version': 1,
  'owner_device_ips': ['10.21.4.2'],
};

Map<String, dynamic> _defaultRoster(
  Map<String, dynamic> room, {
  bool localIdentity = false,
  bool localNodeIdMatch = false,
  String? localVirtualIp,
}) {
  final owner = room['owner_id'] as String;
  final omitLocalIp = localVirtualIp == '';
  final localIp = localVirtualIp ?? '10.21.4.3';
  return {
    'room': room,
    'device_approval_required': false,
    'device_access': localIdentity
        ? [
            {
              'id': 'access-local',
              'device_id': 'device-local',
              'user_id': 'current-user',
              'public_key': 'local-public-key',
              'device_name': 'MacBook Air',
              'platform': 'macos',
              'state': 'allowed',
              'revision': 1,
            },
          ]
        : [],
    'members': [
      {'user_id': 'current-user', 'role': 'owner', 'username': '林澈'},
      {'user_id': 'member-2', 'role': 'admin', 'username': '周岚'},
      {'user_id': 'member-3', 'role': 'member', 'username': '陆安'},
      {'user_id': 'member-4', 'role': 'member', 'username': '小夏'},
    ],
    'devices': [
      {
        'id': 'device-local',
        if (localNodeIdMatch) 'node_id': 'local-room-node',
        'user_id': 'current-user',
        'device_name': 'MacBook Air',
        if (!omitLocalIp) 'virtual_ip': localIp,
        'online': true,
      },
      {
        'id': 'device-mini',
        'user_id': owner == 'current-user' ? 'member-2' : owner,
        'device_name': 'Mac mini',
        'virtual_ip': '10.21.4.2',
        'online': true,
      },
      {
        'id': 'device-studio',
        'user_id': 'member-3',
        'device_name': 'Studio PC',
        'virtual_ip': '10.21.4.5',
        'online': true,
      },
    ],
    'banned_user_ids': [],
  };
}

class _FakeRequest implements HttpClientRequest {
  _FakeRequest(this.method, this.path, this.backend);
  @override
  final String method;
  final String path;
  final _RoomBackend backend;
  @override
  bool followRedirects = true;
  @override
  bool persistentConnection = true;
  @override
  final HttpHeaders headers = _FakeHeaders();
  String _body = '';
  @override
  void write(Object? value) => _body += '$value';
  @override
  Future<HttpClientResponse> close() async {
    final body = backend.response(method, path, _body);
    return _FakeResponse(
      body,
      statusCode: backend.failList && method == 'GET' && path == '/api/v1/rooms'
          ? HttpStatus.serviceUnavailable
          : HttpStatus.ok,
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _FakeHeaders implements HttpHeaders {
  @override
  void set(String name, Object value, {bool preserveHeaderCase = false}) {}
  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _FakeResponse extends Stream<List<int>> implements HttpClientResponse {
  _FakeResponse(this.body, {this.statusCode = HttpStatus.ok});
  final Map<String, dynamic> body;
  @override
  final int statusCode;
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
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _FakeClient implements HttpClient {
  _FakeClient(this.backend);
  final _RoomBackend backend;
  @override
  Duration? connectionTimeout;
  @override
  Future<HttpClientRequest> openUrl(String method, Uri uri) async {
    if (uri.path != '/api/v1/rooms' &&
        !uri.path.startsWith('/api/v1/rooms/') &&
        uri.path != '/api/v1/profile') {
      throw StateError('Unexpected visual fixture URL: $method $uri');
    }
    return _FakeRequest(method, uri.path, backend);
  }

  @override
  void close({bool force = false}) {}
  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _FakeOverrides extends HttpOverrides {
  _FakeOverrides(this.backend);
  final _RoomBackend backend;
  @override
  HttpClient createHttpClient(SecurityContext? context) => _FakeClient(backend);
}

DiagnosticsSnapshot _personalSnapshot({bool healthy = true}) {
  final raw = jsonDecode(
    File('test/fixtures/status_connected.json').readAsStringSync(),
  ) as Map<String, dynamic>;
  raw['network_id'] = 'default';
  raw['node_id'] = 'node-local-demo';
  raw['virtual_ip'] = '10.20.0.10';
  (raw['health'] as Map<String, dynamic>)['status'] = healthy
      ? 'healthy'
      : 'degraded';
  return DiagnosticsSnapshot.fromJson(raw);
}

DiagnosticsSnapshot _roomSnapshot({
  bool dataPlane = false,
  String? nodeId,
  String? virtualIp,
  String? dataPlaneLocalIp,
  String? dataPlaneAuthState,
}) => DiagnosticsSnapshot.fromJson({
  'network_id': _ownerRoomId,
  'node_id': nodeId ?? 'local-room-node',
  'virtual_ip': virtualIp ?? '10.21.4.3',
  'revision': 8,
  'captured_revision': 8,
  'health': {'status': 'healthy', 'control_connected': true},
  'peers': [
    {
      'node_id': 'device-mini',
      'device_name': 'Mac mini',
      'virtual_ip': '10.21.4.2',
      'online': true,
      'state': 'direct',
      'active_path': 'direct',
      'direct': {'latency_ms': 12, 'last_success_age_ms': 0},
    },
    {
      'node_id': 'device-studio',
      'device_name': 'Studio PC',
      'virtual_ip': '10.21.4.5',
      'online': true,
      'state': 'direct',
      'active_path': 'direct',
      'direct': {'latency_ms': 18, 'last_success_age_ms': 0},
    },
  ],
  if (dataPlane)
    'room_dataplane': {
      'authorization_state': dataPlaneAuthState ?? 'valid',
      'local_ip': dataPlaneLocalIp ?? '10.21.4.3',
      'lease_remaining_ms': 300000,
      'peers': [
        {
          'node_id': 'device-mini',
          'virtual_ip': '10.21.4.2',
          'rx_delivered_packets': 0,
        },
        {
          'node_id': 'device-studio',
          'virtual_ip': '10.21.4.5',
          'rx_delivered_packets': 3,
          'last_rx_age_ms': 0,
        },
      ],
    },
});

class _Fixture {
  _Fixture(this.dir, this.settings, this.status, this.backend);
  final Directory dir;
  final SettingsStore settings;
  final _VisualStatus status;
  final _RoomBackend backend;
  void dispose() {
    status.dispose();
    settings.dispose();
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  }
}

Future<_Fixture> _fixture(
  WidgetTester tester, {
  required String language,
  required String kind,
  String themeMode = 'light',
  bool localIdentity = false,
  bool dataPlane = false,
  bool localNodeIdMatch = false,
  String? localVirtualIp,
  String? snapshotNodeId,
  String? snapshotVirtualIp,
  String? dataPlaneLocalIp,
  String? dataPlaneAuthState,
}) async {
  final result = await tester.runAsync(() async {
    final dir = Directory.systemTemp.createTempSync('p2wlan-first-d-');
    final settings = _VisualSettingsStore(
      settingsFile: File('${dir.path}/settings.json'),
      tokenRepository: InMemorySecureTokenRepository(),
      resolveSystemLanguageCode: () => language,
    );
    await settings.load();
    final rooms = kind == 'rooms-empty'
        ? <String, Map<String, dynamic>>{}
        : kind == 'rooms-member'
        ? {
            _ownerRoomId: _roomJson(
              _ownerRoomId,
              name: '设计协作组',
              code: '10000001',
              role: 'member',
            ),
            _weekendRoomId: _roomJson(
              _weekendRoomId,
              name: '周末联机',
              code: '20000002',
              role: 'member',
              members: 6,
              onlineMembers: 2,
              cidr: '10.21.5.0/24',
            ),
            _homeRoomId: _roomJson(
              _homeRoomId,
              name: '家庭网络',
              code: '30000003',
              role: 'member',
              members: 3,
              onlineMembers: 1,
              cidr: '10.21.6.0/24',
            ),
          }
        : {
            _ownerRoomId: _roomJson(
              _ownerRoomId,
              name: '设计协作组',
              code: '10000001',
              role: 'owner',
            ),
            _weekendRoomId: _roomJson(
              _weekendRoomId,
              name: '周末联机',
              code: '20000002',
              role: 'member',
              members: 6,
              onlineMembers: 2,
              cidr: '10.21.5.0/24',
            ),
            _homeRoomId: _roomJson(
              _homeRoomId,
              name: '家庭网络',
              code: '30000003',
              role: 'member',
              members: 3,
              onlineMembers: 1,
              cidr: '10.21.6.0/24',
            ),
          };
    if (kind == 'rooms-long') {
      rooms[_ownerRoomId]!['name'] = '设计协作组-跨区域协作与长期联机测试超长房间名称-2026-12-28';
      rooms[_weekendRoomId]!['name'] = '周末联机-跨区域好友联调与长期联机测试超长房间名称-2026-12-28';
      rooms[_homeRoomId]!['name'] = '家庭网络-多设备远程访问与长期联机测试超长名称-2026-12-28';
    }
    final rosters = <String, Map<String, dynamic>>{
      for (final entry in rooms.entries)
        entry.key: _defaultRoster(
          entry.value,
          localIdentity: localIdentity,
          localNodeIdMatch: localNodeIdMatch,
          localVirtualIp: localVirtualIp,
        ),
    };
    final connectedRoom = kind == 'rooms' || kind == 'rooms-long';
    final failList = kind == 'rooms-error';
    final backend = _RoomBackend(
      rooms: rooms,
      rosters: rosters,
      failList: failList,
    );
    await settings.updateSettings(
      settings.settings.copyWith(
        controlServer: _server,
        languageCode: language,
        authToken: _token,
        accountEmail: 'demo@example.com',
        accountUsername: '林澈',
        deviceName: 'MacBook Air',
        networkId: 'default',
        overlayCidr: '10.20.0.0/24',
        onboardingCompleted: true,
        themeMode: themeMode,
      ),
    );
    if (connectedRoom) {
      await settings.updateSettings(
        settings.settings.copyWith(
          networkId: _ownerRoomId,
          overlayCidr: '10.21.4.0/24',
        ),
      );
    }
    final status = _VisualStatus(
      settings,
      connectedRoom
          ? _roomSnapshot(
              dataPlane: dataPlane,
              nodeId: snapshotNodeId,
              virtualIp: snapshotVirtualIp,
              dataPlaneLocalIp: dataPlaneLocalIp,
              dataPlaneAuthState: dataPlaneAuthState,
            )
          : _personalSnapshot(),
      localIdentity: localIdentity,
    );
    return _Fixture(dir, settings, status, backend);
  });
  return result!;
}

final _manifest = <Map<String, Object?>>[];

Future<void> _setView(WidgetTester tester, Size logicalSize) async {
  tester.view.physicalSize = logicalSize;
  tester.view.devicePixelRatio = 1;
  await tester.pump();
}

Future<void> _capture(
  WidgetTester tester,
  String name, {
  required Size logicalSize,
  required double pixelRatio,
  required String scene,
  required String theme,
  required String language,
  required String data,
  double textScale = 1,
  bool reducedMotion = false,
}) async {
  await tester.pump();
  expect(tester.takeException(), isNull, reason: name);
  final dir = _outDir();
  if (dir == null) return;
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
  await tester.runAsync(() async {
    final root = Directory(dir)..createSync(recursive: true);
    final file = File('${root.path}${Platform.pathSeparator}$name.png');
    await file.writeAsBytes(bytes!.buffer.asUint8List(), flush: true);
  });
  final pixels = bytes!.buffer.asUint8List();
  _manifest.add({
    'file': '$name.png',
    'scene': scene,
    'theme': theme,
    'language': language,
    'logical_size':
        '${logicalSize.width.toInt()}x${logicalSize.height.toInt()}',
    'pixel_ratio': pixelRatio,
    'text_scale': textScale,
    'data': data,
    'reduced_motion': reducedMotion,
    'bytes': pixels.length,
    'sha256': sha256.convert(pixels).toString(),
  });
}

Widget _host(
  _Fixture fixture, {
  required bool dark,
  required String language,
  required Size logicalSize,
  required Widget child,
  double textScale = 1,
  bool reduceMotion = false,
  String operatingSystem = 'macos',
}) {
  return RepaintBoundary(
    key: _rootKey,
    child: MaterialApp(
      debugShowCheckedModeBanner: false,
      locale: appLocaleForLanguageCode(language),
      supportedLocales: appSupportedLocales,
      localizationsDelegates: appLocalizationsDelegates,
      theme: AppTheme.lightThemeFor(language, operatingSystem: operatingSystem),
      darkTheme: AppTheme.darkThemeFor(
        language,
        operatingSystem: operatingSystem,
      ),
      themeMode: dark ? ThemeMode.dark : ThemeMode.light,
      builder: (context, navigator) => MediaQuery(
        data: MediaQuery.of(context).copyWith(
          size: logicalSize,
          textScaler: TextScaler.linear(textScale),
          disableAnimations: reduceMotion,
        ),
        child: AppStringsScope(
          strings: AppStrings.fromCode(language),
          child: navigator ?? const SizedBox.shrink(),
        ),
      ),
      home: ScaffoldMessenger(child: Scaffold(body: child)),
    ),
  );
}

Future<void> _pumpShell(
  WidgetTester tester,
  _Fixture fixture, {
  required bool dark,
  required String language,
  required Size logicalSize,
  double pixelRatio = 1,
  double textScale = 1,
  bool reduceMotion = false,
  UpdateCheckResult? updateResult,
  UpdateService? updateService,
}) async {
  await _setView(tester, logicalSize);
  HttpOverrides.global = _FakeOverrides(fixture.backend);
  await tester.pumpWidget(
    _host(
      fixture,
      dark: dark,
      language: language,
      logicalSize: logicalSize,
      textScale: textScale,
      reduceMotion: reduceMotion,
      child: P2WlanShell(
        settingsStore: fixture.settings,
        statusStore: fixture.status,
        capabilities: PlatformCapabilities.fromPlatform('macos'),
        updateService: updateService,
        updateResult: updateResult,
        onOpenUpdate: updateResult == null ? null : () {},
        onDismissUpdate: updateResult == null ? null : () {},
      ),
    ),
  );
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 350));
  await tester.pumpAndSettle();
}

Future<void> _tapSidebar(WidgetTester tester, String key) async {
  await tester.tap(find.byKey(ValueKey(key)));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 350));
  await tester.pumpAndSettle();
}

Future<void> _openSettingsCategory(
  WidgetTester tester,
  String categoryName,
) async {
  final rail = find.byKey(const Key('settings-category-rail'));
  if (rail.evaluate().isEmpty) {
    final card = find.byKey(ValueKey('settings-category-card-$categoryName'));
    if (card.evaluate().isNotEmpty) {
      await tester.ensureVisible(card);
      await tester.pumpAndSettle();
      await tester.tap(card);
      await tester.pumpAndSettle();
      return;
    }
  }
  final item = find.byKey(ValueKey('settings-rail-$categoryName'));
  await tester.ensureVisible(item);
  await tester.pumpAndSettle();
  await tester.tap(item);
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 350));
  await tester.pumpAndSettle();
}

class _VisualUpdateTransport implements UpdateHttpTransport {
  @override
  Future<UpdateHttpResponse> get(
    Uri uri, {
    required Map<String, String> headers,
    required Duration timeout,
    required int maxResponseBytes,
  }) async => UpdateHttpResponse(
    statusCode: 200,
    body: utf8.encode(
      jsonEncode({
        'tag_name': 'v1.0.6',
        'html_url': _updateUrl,
        'name': '版本说明',
        'published_at': '2026-12-20T08:00:00Z',
      }),
    ),
  );
}

UpdateService _offeredUpdateService() => UpdateService(
  transport: _VisualUpdateTransport(),
  launcher: (uri) async => true,
  canOpenExternalUrls: true,
  currentAppVersion: '1.0.5',
);

Future<void> _enterOwnerRoom(WidgetTester tester) async {
  final card = find.byKey(const ValueKey('room-card-$_ownerRoomId'));
  await tester.ensureVisible(card);
  await tester.pumpAndSettle();
  await tester.tap(card);
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 350));
  await tester.pumpAndSettle();
}

Future<void> _selectRoomTab(WidgetTester tester, String tab) async {
  if (tab == 'devices') {
    final tabKey = find.byKey(const ValueKey('room-tab-devices'));
    if (tabKey.evaluate().isNotEmpty) {
      await tester.tap(tabKey);
      await tester.pumpAndSettle();
    }
    return;
  }
  final tabKey = find.byKey(ValueKey('room-tab-$tab'));
  if (tabKey.evaluate().isNotEmpty) {
    await tester.ensureVisible(tabKey);
    await tester.pumpAndSettle();
    await tester.tap(tabKey);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
    await tester.pumpAndSettle();
    return;
  }
  final label = tab == 'members' ? '成员管理 · 4' : '房间设置';
  final target = find.text(label);
  if (target.evaluate().isNotEmpty) {
    final detail = tab == 'members' ? '房主' : '锁定新成员加入';
    final already = find.descendant(of: target, matching: find.text(detail));
    if (already.evaluate().isEmpty) {
      await tester.ensureVisible(target);
      await tester.pumpAndSettle();
      await tester.tap(target);
      await tester.pumpAndSettle();
    }
  }
  final anchor = tab == 'members'
      ? find.byKey(const ValueKey('room-members-$_ownerRoomId'))
      : find.byKey(const ValueKey('room-settings-$_ownerRoomId'));
  if (anchor.evaluate().isNotEmpty) {
    await tester.ensureVisible(anchor);
    await tester.pumpAndSettle();
  }
}

Future<void> _captureCoreMatrix(WidgetTester tester) async {
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  debugDisableShadows = false;
  try {
    for (final dark in [false, true]) {
      final theme = dark ? 'dark' : 'light';
      final settingsFixture = await _fixture(
        tester,
        language: 'zh-Hans',
        kind: 'settings',
        themeMode: theme,
      );
      await _pumpShell(
        tester,
        settingsFixture,
        dark: dark,
        language: 'zh-Hans',
        logicalSize: const Size(1080, 752),
        pixelRatio: 2,
      );
      await _tapSidebar(tester, 'sidebar-settings');
      await _capture(
        tester,
        '04-settings-general-$theme-zh-1080x752',
        logicalSize: const Size(1080, 752),
        pixelRatio: 2,
        scene: 'settings general',
        theme: theme,
        language: 'zh-Hans',
        data: 'synthetic account + healthy personal network',
      );
      for (final entry in const [
        ('appearance', '16-settings-appearance'),
        ('accountNetwork', '17-settings-account-network'),
        ('advancedNetwork', '18-settings-advanced-network'),
        ('developer', '19-settings-diagnostics'),
        ('about', '20-settings-about'),
      ]) {
        await _openSettingsCategory(tester, entry.$1);
        await _capture(
          tester,
          '${entry.$2}-$theme-zh-1080x752',
          logicalSize: const Size(1080, 752),
          pixelRatio: 2,
          scene: 'settings ${entry.$1}',
          theme: theme,
          language: 'zh-Hans',
          data: 'synthetic settings fixture',
        );
      }
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();

      final roomsFixture = await _fixture(
        tester,
        language: 'zh-Hans',
        kind: 'rooms',
        themeMode: theme,
      );
      await _pumpShell(
        tester,
        roomsFixture,
        dark: dark,
        language: 'zh-Hans',
        logicalSize: const Size(1080, 752),
        pixelRatio: 2,
      );
      await _tapSidebar(tester, 'sidebar-interconnect');
      await tester.pump(const Duration(milliseconds: 200));
      await tester.pumpAndSettle();
      final backToRooms = find.byKey(const Key('rooms-detail-back'));
      if (backToRooms.evaluate().isNotEmpty) {
        await tester.tap(backToRooms);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));
        await tester.pumpAndSettle();
      }
      await _capture(
        tester,
        '03-rooms-$theme-zh-1080x752',
        logicalSize: const Size(1080, 752),
        pixelRatio: 2,
        scene: 'rooms list',
        theme: theme,
        language: 'zh-Hans',
        data: 'synthetic owner connected + two joined rooms',
      );
      await _enterOwnerRoom(tester);
      await _capture(
        tester,
        '09-room-detail-$theme-zh-1080x752',
        logicalSize: const Size(1080, 752),
        pixelRatio: 2,
        scene: 'room detail devices',
        theme: theme,
        language: 'zh-Hans',
        data: 'synthetic 4 members + 3 devices',
      );
      await _selectRoomTab(tester, 'members');
      await _capture(
        tester,
        '10-room-members-$theme-zh-1080x752',
        logicalSize: const Size(1080, 752),
        pixelRatio: 2,
        scene: 'room members',
        theme: theme,
        language: 'zh-Hans',
        data: 'synthetic 4 members',
      );
      await _selectRoomTab(tester, 'manage');
      await _capture(
        tester,
        '27-room-manage-$theme-zh-1080x752',
        logicalSize: const Size(1080, 752),
        pixelRatio: 2,
        scene: 'room manage',
        theme: theme,
        language: 'zh-Hans',
        data: 'synthetic owner room',
      );
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();

      final memberFixture = await _fixture(
        tester,
        language: 'zh-Hans',
        kind: 'rooms-member',
        themeMode: theme,
      );
      await _pumpShell(
        tester,
        memberFixture,
        dark: dark,
        language: 'zh-Hans',
        logicalSize: const Size(1080, 752),
        pixelRatio: 2,
      );
      await _tapSidebar(tester, 'sidebar-interconnect');
      await tester.pump(const Duration(milliseconds: 200));
      await tester.pumpAndSettle();
      await tester.tap(find.text('加入房间').first);
      await tester.pumpAndSettle();
      await _capture(
        tester,
        '11-room-join-$theme-zh-1080x752',
        logicalSize: const Size(1080, 752),
        pixelRatio: 2,
        scene: 'room join dialog',
        theme: theme,
        language: 'zh-Hans',
        data: 'synthetic join form',
      );
      await tester.tap(find.text('取消').first);
      await tester.pumpAndSettle();
      await tester.tap(find.text('创建房间').first);
      await tester.pumpAndSettle();
      await _capture(
        tester,
        '12-room-create-$theme-zh-1080x752',
        logicalSize: const Size(1080, 752),
        pixelRatio: 2,
        scene: 'room create dialog',
        theme: theme,
        language: 'zh-Hans',
        data: 'synthetic create form',
      );
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();

      final emptyFixture = await _fixture(
        tester,
        language: 'zh-Hans',
        kind: 'rooms-empty',
        themeMode: theme,
      );
      await _pumpShell(
        tester,
        emptyFixture,
        dark: dark,
        language: 'zh-Hans',
        logicalSize: const Size(1080, 752),
        pixelRatio: 2,
      );
      await _tapSidebar(tester, 'sidebar-interconnect');
      await tester.pump(const Duration(milliseconds: 200));
      await tester.pumpAndSettle();
      await _capture(
        tester,
        '28-rooms-empty-$theme-zh-1080x752',
        logicalSize: const Size(1080, 752),
        pixelRatio: 2,
        scene: 'rooms empty',
        theme: theme,
        language: 'zh-Hans',
        data: 'synthetic no rooms',
      );
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();

      await _pumpShell(
        tester,
        settingsFixture,
        dark: dark,
        language: 'zh-Hans',
        logicalSize: const Size(1080, 752),
        pixelRatio: 2,
        updateService: _offeredUpdateService(),
      );
      await _tapSidebar(tester, 'sidebar-settings');
      await _openSettingsCategory(tester, 'about');
      final check = find.byKey(const Key('settings-check-for-updates'));
      await tester.ensureVisible(check);
      await tester.pumpAndSettle();
      await tester.tap(check);
      await tester.pumpAndSettle();
      final details = find.byKey(const Key('settings-view-update-notes'));
      await tester.ensureVisible(details);
      await tester.pumpAndSettle();
      await tester.tap(details);
      await tester.pumpAndSettle();
      await _capture(
        tester,
        '26-update-prompt-$theme-zh-1080x752',
        logicalSize: const Size(1080, 752),
        pixelRatio: 2,
        scene: 'update prompt over settings about',
        theme: theme,
        language: 'zh-Hans',
        data: 'synthetic update v1.0.6 offer, current 1.0.5',
      );
      final dismiss = find.byKey(const Key('update-prompt-dismiss'));
      if (dismiss.evaluate().isNotEmpty) {
        await tester.tap(dismiss);
        await tester.pumpAndSettle();
      }
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      settingsFixture.dispose();
      roomsFixture.dispose();
      memberFixture.dispose();
      emptyFixture.dispose();
    }
    await _captureSupplementalMatrix(tester);
  } finally {
    debugDisableShadows = true;
    debugDefaultTargetPlatformOverride = null;
  }
  final dir = _outDir();
  if (dir != null) {
    final root = Directory(dir)..createSync(recursive: true);
    await tester.runAsync(() async {
      final file = File('${root.path}${Platform.pathSeparator}manifest.json');
      await file.writeAsString(
        const JsonEncoder.withIndent('  ').convert({
          'group': 'D',
          'task': 'P2WLAN First 20261228',
          'baseline': 'c08131bee9d1e8a55dc2a7b5078a79750551f68c',
          'harness': 'test/first_d_visual_test.dart',
          'cases': _manifest,
        }),
        flush: true,
      );
    });
  }
}

Future<void> _captureSupplementalMatrix(WidgetTester tester) async {
  // Long room names at standard desktop size, light theme.
  final longFixture = await _fixture(
    tester,
    language: 'zh-Hans',
    kind: 'rooms-long',
    themeMode: 'light',
  );
  await _pumpShell(
    tester,
    longFixture,
    dark: false,
    language: 'zh-Hans',
    logicalSize: const Size(1080, 752),
    pixelRatio: 2,
  );
  await _tapSidebar(tester, 'sidebar-interconnect');
  await tester.pump(const Duration(milliseconds: 200));
  await tester.pumpAndSettle();
  final back = find.byKey(const Key('rooms-detail-back'));
  if (back.evaluate().isNotEmpty) {
    await tester.tap(back);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    await tester.pumpAndSettle();
  }
  await _capture(
    tester,
    'supp-03-rooms-long-light-zh-1080x752',
    logicalSize: const Size(1080, 752),
    pixelRatio: 2,
    scene: 'rooms overview long names',
    theme: 'light',
    language: 'zh-Hans',
    data: 'synthetic long room names',
  );
  await _enterOwnerRoom(tester);
  await _capture(
    tester,
    'supp-09-room-long-light-zh-1080x752',
    logicalSize: const Size(1080, 752),
    pixelRatio: 2,
    scene: 'room detail long name',
    theme: 'light',
    language: 'zh-Hans',
    data: 'synthetic long room name',
  );
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump();
  longFixture.dispose();

  // Error state.
  final errorFixture = await _fixture(
    tester,
    language: 'zh-Hans',
    kind: 'rooms-error',
    themeMode: 'light',
  );
  await _pumpShell(
    tester,
    errorFixture,
    dark: false,
    language: 'zh-Hans',
    logicalSize: const Size(1080, 752),
    pixelRatio: 2,
  );
  await _tapSidebar(tester, 'sidebar-interconnect');
  await tester.pump(const Duration(milliseconds: 200));
  await tester.pumpAndSettle();
  await _capture(
    tester,
    'supp-03-rooms-error-light-zh-1080x752',
    logicalSize: const Size(1080, 752),
    pixelRatio: 2,
    scene: 'rooms catalog error state',
    theme: 'light',
    language: 'zh-Hans',
    data: 'synthetic HTTP 503 room list failure',
  );
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump();
  errorFixture.dispose();

  // Mobile compatibility and 200% text.
  final mobileFixture = await _fixture(
    tester,
    language: 'zh-Hans',
    kind: 'settings',
    themeMode: 'light',
  );
  await _setView(tester, const Size(390, 844));
  HttpOverrides.global = _FakeOverrides(mobileFixture.backend);
  await tester.pumpWidget(
    _host(
      mobileFixture,
      dark: false,
      language: 'zh-Hans',
      logicalSize: const Size(390, 844),
      textScale: 2,
      operatingSystem: 'android',
      child: SettingsPage(
        settingsStore: mobileFixture.settings,
        statusStore: mobileFixture.status,
        capabilities: PlatformCapabilities.fromPlatform('android'),
        showHeader: false,
      ),
    ),
  );
  await tester.pumpAndSettle();
  await _openSettingsCategory(tester, 'general');
  await _capture(
    tester,
    'supp-04-settings-mobile-200pct-light-zh-390x844',
    logicalSize: const Size(390, 844),
    pixelRatio: 2,
    textScale: 2,
    scene: 'settings general mobile 200 percent',
    theme: 'light',
    language: 'zh-Hans',
    data: 'synthetic settings fixture, mobile 390x844',
  );
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump();
  mobileFixture.dispose();

  final mobileRooms = await _fixture(
    tester,
    language: 'zh-Hans',
    kind: 'rooms-empty',
    themeMode: 'dark',
  );
  await _setView(tester, const Size(390, 844));
  HttpOverrides.global = _FakeOverrides(mobileRooms.backend);
  await tester.pumpWidget(
    _host(
      mobileRooms,
      dark: true,
      language: 'zh-Hans',
      logicalSize: const Size(390, 844),
      operatingSystem: 'android',
      child: RoomsPage(
        settingsStore: mobileRooms.settings,
        statusStore: mobileRooms.status,
        capabilities: PlatformCapabilities.fromPlatform('android'),
      ),
    ),
  );
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
  await tester.pumpAndSettle();
  await _capture(
    tester,
    'supp-28-rooms-empty-mobile-dark-zh-390x844',
    logicalSize: const Size(390, 844),
    pixelRatio: 2,
    scene: 'rooms empty mobile dark',
    theme: 'dark',
    language: 'zh-Hans',
    data: 'synthetic empty rooms fixture, mobile 390x844',
  );
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump();
  mobileRooms.dispose();

  // Remaining four languages at standard size.
  for (final language in const ['en', 'zh-Hant', 'ja', 'ko']) {
    final fixture = await _fixture(
      tester,
      language: language,
      kind: 'settings',
      themeMode: 'light',
    );
    await _pumpShell(
      tester,
      fixture,
      dark: false,
      language: language,
      logicalSize: const Size(1080, 752),
      pixelRatio: 2,
    );
    await _tapSidebar(tester, 'sidebar-settings');
    await _openSettingsCategory(tester, 'general');
    await _capture(
      tester,
      'supp-04-settings-general-light-$language-1080x752',
      logicalSize: const Size(1080, 752),
      pixelRatio: 2,
      scene: 'settings general language fixture',
      theme: 'light',
      language: language,
      data: 'synthetic settings fixture',
    );
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    fixture.dispose();
  }

  // Reduced motion flag and invalid join field error state.
  final motionFixture = await _fixture(
    tester,
    language: 'zh-Hans',
    kind: 'rooms-member',
    themeMode: 'light',
  );
  await _pumpShell(
    tester,
    motionFixture,
    dark: false,
    language: 'zh-Hans',
    logicalSize: const Size(1080, 752),
    pixelRatio: 2,
    reduceMotion: true,
  );
  await _tapSidebar(tester, 'sidebar-interconnect');
  await tester.pump(const Duration(milliseconds: 200));
  await tester.pumpAndSettle();
  await _capture(
    tester,
    'supp-03-rooms-reduced-motion-light-zh-1080x752',
    logicalSize: const Size(1080, 752),
    pixelRatio: 2,
    reducedMotion: true,
    scene: 'rooms reduced motion',
    theme: 'light',
    language: 'zh-Hans',
    data: 'synthetic member rooms fixture, reduced motion',
  );
  await tester.tap(find.text('加入房间').first);
  await tester.pumpAndSettle();
  await tester.enterText(find.byKey(const ValueKey('房间号')), '123');
  await tester.tap(find.text('确认'));
  await tester.pumpAndSettle();
  await _capture(
    tester,
    'supp-11-room-join-validation-light-zh-1080x752',
    logicalSize: const Size(1080, 752),
    pixelRatio: 2,
    reducedMotion: true,
    scene: 'room join validation error and focus',
    theme: 'light',
    language: 'zh-Hans',
    data: 'synthetic join form invalid room code',
  );
  await tester.tap(find.text('取消'));
  await tester.pumpAndSettle();
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump();
  motionFixture.dispose();
}

Future<void> _capturePolishExtras(WidgetTester tester) async {
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  debugDisableShadows = false;
  try {
    const narrow = Size(866, 575);
    const standard = Size(1080, 752);

    Future<void> capture(
      String name, {
      required Size size,
      required String theme,
      required String scene,
      String language = 'zh-Hans',
      double textScale = 1,
    }) => _capture(
      tester,
      name,
      logicalSize: size,
      pixelRatio: 2,
      scene: scene,
      theme: theme,
      language: language,
      textScale: textScale,
      data: 'synthetic fixture, no daemon/network/account/clipboard',
    );

    Future<void> leaveDetail(WidgetTester tester) async {
      final back = find.byKey(const Key('rooms-detail-back'));
      if (back.evaluate().isNotEmpty) {
        await tester.tap(back);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));
        await tester.pumpAndSettle();
      }
    }

    Future<void> openCategory(WidgetTester tester, String name) async {
      final back = find.byKey(const Key('settings-category-back'));
      if (back.evaluate().isNotEmpty) {
        await tester.tap(back);
        await tester.pumpAndSettle();
      }
      await _openSettingsCategory(tester, name);
    }

    // ---- narrow 866x575 light/dark: rooms overview/detail/manage, settings 17/18/19, empty 28
    for (final dark in [false, true]) {
      final theme = dark ? 'dark' : 'light';
      final rooms = await _fixture(
        tester,
        language: 'zh-Hans',
        kind: 'rooms',
        themeMode: theme,
      );
      await _pumpShell(
        tester,
        rooms,
        dark: dark,
        language: 'zh-Hans',
        logicalSize: narrow,
        pixelRatio: 2,
      );
      await _tapSidebar(tester, 'sidebar-interconnect');
      await tester.pump(const Duration(milliseconds: 200));
      await tester.pumpAndSettle();
      await leaveDetail(tester);
      await capture(
        'polish-03-rooms-$theme-zh-866x575',
        size: narrow,
        theme: theme,
        scene: 'polished rooms overview narrow',
      );
      await _enterOwnerRoom(tester);
      await capture(
        'polish-09-room-detail-$theme-zh-866x575',
        size: narrow,
        theme: theme,
        scene: 'polished room detail narrow',
      );
      await _selectRoomTab(tester, 'manage');
      await capture(
        'polish-27-room-manage-$theme-zh-866x575',
        size: narrow,
        theme: theme,
        scene: 'polished room manage narrow',
      );
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      rooms.dispose();

      final settings = await _fixture(
        tester,
        language: 'zh-Hans',
        kind: 'settings',
        themeMode: theme,
      );
      await _pumpShell(
        tester,
        settings,
        dark: dark,
        language: 'zh-Hans',
        logicalSize: narrow,
        pixelRatio: 2,
      );
      await _tapSidebar(tester, 'sidebar-settings');
      for (final entry in const [
        ('accountNetwork', '17-settings-account-network'),
        ('advancedNetwork', '18-settings-advanced-network'),
        ('developer', '19-settings-diagnostics'),
      ]) {
        await openCategory(tester, entry.$1);
        await capture(
          'polish-${entry.$2}-$theme-zh-866x575',
          size: narrow,
          theme: theme,
          scene: 'polished settings ${entry.$1} narrow',
        );
      }
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      settings.dispose();

      final empty = await _fixture(
        tester,
        language: 'zh-Hans',
        kind: 'rooms-empty',
        themeMode: theme,
      );
      await _pumpShell(
        tester,
        empty,
        dark: dark,
        language: 'zh-Hans',
        logicalSize: narrow,
        pixelRatio: 2,
      );
      await _tapSidebar(tester, 'sidebar-interconnect');
      await tester.pump(const Duration(milliseconds: 200));
      await tester.pumpAndSettle();
      await capture(
        'polish-28-rooms-empty-$theme-zh-866x575',
        size: narrow,
        theme: theme,
        scene: 'polished rooms empty narrow',
      );
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      empty.dispose();
    }

    // ---- 200% large text at 1080x752 light/dark (representative D screens)
    for (final dark in [false, true]) {
      final theme = dark ? 'dark' : 'light';
      final rooms = await _fixture(
        tester,
        language: 'zh-Hans',
        kind: 'rooms',
        themeMode: theme,
      );
      await _pumpShell(
        tester,
        rooms,
        dark: dark,
        language: 'zh-Hans',
        logicalSize: standard,
        pixelRatio: 2,
        textScale: 2,
      );
      await _tapSidebar(tester, 'sidebar-interconnect');
      await tester.pump(const Duration(milliseconds: 200));
      await tester.pumpAndSettle();
      await leaveDetail(tester);
      await capture(
        'polish-large-03-rooms-$theme-zh-1080x752-text200',
        size: standard,
        theme: theme,
        textScale: 2,
        scene: 'polished rooms overview 200 percent text',
      );
      await _enterOwnerRoom(tester);
      await capture(
        'polish-large-09-room-$theme-zh-1080x752-text200',
        size: standard,
        theme: theme,
        textScale: 2,
        scene: 'polished room detail 200 percent text',
      );
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      rooms.dispose();

      final settings = await _fixture(
        tester,
        language: 'zh-Hans',
        kind: 'settings',
        themeMode: theme,
      );
      await _pumpShell(
        tester,
        settings,
        dark: dark,
        language: 'zh-Hans',
        logicalSize: standard,
        pixelRatio: 2,
        textScale: 2,
      );
      await _tapSidebar(tester, 'sidebar-settings');
      for (final entry in const [
        ('accountNetwork', '17-settings-account-network'),
        ('advancedNetwork', '18-settings-advanced-network'),
        ('developer', '19-settings-diagnostics'),
      ]) {
        await openCategory(tester, entry.$1);
        await capture(
          'polish-large-${entry.$2}-$theme-zh-1080x752-text200',
          size: standard,
          theme: theme,
          textScale: 2,
          scene: 'polished settings ${entry.$1} 200 percent text',
        );
      }
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      settings.dispose();
    }

    // ---- long copy at 866x575 (long room names + English long copy)
    for (final dark in [false, true]) {
      final theme = dark ? 'dark' : 'light';
      final longRooms = await _fixture(
        tester,
        language: 'zh-Hans',
        kind: 'rooms-long',
        themeMode: theme,
      );
      await _pumpShell(
        tester,
        longRooms,
        dark: dark,
        language: 'zh-Hans',
        logicalSize: narrow,
        pixelRatio: 2,
      );
      await _tapSidebar(tester, 'sidebar-interconnect');
      await tester.pump(const Duration(milliseconds: 200));
      await tester.pumpAndSettle();
      await leaveDetail(tester);
      await capture(
        'polish-long-03-rooms-$theme-zh-866x575',
        size: narrow,
        theme: theme,
        scene: 'polished rooms overview long names narrow',
      );
      await _enterOwnerRoom(tester);
      await capture(
        'polish-long-09-room-$theme-zh-866x575',
        size: narrow,
        theme: theme,
        scene: 'polished room detail long name narrow',
      );
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      longRooms.dispose();
    }
    final longSettings = await _fixture(
      tester,
      language: 'en',
      kind: 'settings',
      themeMode: 'light',
    );
    await _pumpShell(
      tester,
      longSettings,
      dark: false,
      language: 'en',
      logicalSize: narrow,
      pixelRatio: 2,
    );
    await _tapSidebar(tester, 'sidebar-settings');
    await _openSettingsCategory(tester, 'developer');
    await capture(
      'polish-long-19-diagnostics-en-light-866x575',
      size: narrow,
      theme: 'light',
      language: 'en',
      scene: 'polished diagnostics long copy English narrow',
    );
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    longSettings.dispose();

    // ---- real mouse hover sequences: enter / mid / settled / rapid cross / leave
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: const Offset(2, 2));
    addTearDown(mouse.removePointer);

    // rooms overview: light 1080, dark 1080, narrow 866, long copy 866, large text 1080
    for (final config in const [
      ('light', false, standard, 1.0, 'rooms', '03', '1080x752'),
      ('dark', true, standard, 1.0, 'rooms', '03', '1080x752'),
      ('light', false, narrow, 1.0, 'rooms', '03', '866x575'),
      ('light', false, narrow, 1.0, 'rooms-long', '03', '866x575-long'),
      ('light', false, standard, 2.0, 'rooms', '03', '1080x752-text200'),
    ]) {
      final (theme, dark, size, scale, kind, _, suffix) = config;
      hoverTheme = theme;
      final fixture = await _fixture(
        tester,
        language: 'zh-Hans',
        kind: kind,
        themeMode: theme,
      );
      await _pumpShell(
        tester,
        fixture,
        dark: dark,
        language: 'zh-Hans',
        logicalSize: size,
        pixelRatio: 2,
        textScale: scale,
      );
      await _tapSidebar(tester, 'sidebar-interconnect');
      await tester.pump(const Duration(milliseconds: 200));
      await tester.pumpAndSettle();
      await leaveDetail(tester);
      final target = find.byKey(const ValueKey('room-card-$_weekendRoomId'));
      await tester.ensureVisible(target);
      await tester.pumpAndSettle();
      final rect = tester.getRect(target);
      await mouse.moveTo(const Offset(2, 2));
      await tester.pump();
      await mouse.moveTo(rect.center);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 65));
      await capture(
        'polish-hover-03-enter-mid-$theme-zh-$suffix',
        size: size,
        theme: theme,
        textScale: scale,
        scene: 'rooms row hover enter mid 65ms',
      );
      await tester.pump(const Duration(milliseconds: 70));
      await capture(
        'polish-hover-03-enter-settled-$theme-zh-$suffix',
        size: size,
        theme: theme,
        textScale: scale,
        scene: 'rooms row hover settled 135ms',
      );
      final other = find.byKey(const ValueKey('room-card-$_homeRoomId'));
      final otherRect = tester.getRect(other);
      await mouse.moveTo(otherRect.center);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 65));
      await capture(
        'polish-hover-03-rapid-cross-mid-$theme-zh-$suffix',
        size: size,
        theme: theme,
        textScale: scale,
        scene: 'rooms rows rapid cross mid 65ms',
      );
      await mouse.moveTo(const Offset(2, 2));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 65));
      await capture(
        'polish-hover-03-leave-mid-$theme-zh-$suffix',
        size: size,
        theme: theme,
        textScale: scale,
        scene: 'rooms row hover leave mid 65ms',
      );
      await tester.pump(const Duration(milliseconds: 70));
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      fixture.dispose();
    }

    // room detail dark 1080: device row hover enter/mid/rapid/leave
    hoverTheme = 'dark';
    final detailFixture = await _fixture(
      tester,
      language: 'zh-Hans',
      kind: 'rooms',
      themeMode: 'dark',
    );
    await _pumpShell(
      tester,
      detailFixture,
      dark: true,
      language: 'zh-Hans',
      logicalSize: standard,
      pixelRatio: 2,
    );
    await _tapSidebar(tester, 'sidebar-interconnect');
    await tester.pump(const Duration(milliseconds: 200));
    await tester.pumpAndSettle();
    if (find
        .byKey(const ValueKey('room-card-$_ownerRoomId'))
        .evaluate()
        .isNotEmpty) {
      await _enterOwnerRoom(tester);
    }
    final device = find.byKey(const ValueKey('room-device-device-mini'));
    await tester.ensureVisible(device);
    await tester.pumpAndSettle();
    await mouse.moveTo(const Offset(2, 2));
    await tester.pump();
    await mouse.moveTo(tester.getCenter(device));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 65));
    await capture(
      'polish-hover-09-device-enter-mid-dark-zh-1080x752',
      size: standard,
      theme: 'dark',
      scene: 'room device row hover enter mid 65ms',
    );
    final secondDevice = find.byKey(
      const ValueKey('room-device-device-studio'),
    );
    if (secondDevice.evaluate().isNotEmpty) {
      await mouse.moveTo(tester.getCenter(secondDevice));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 65));
      await capture(
        'polish-hover-09-device-rapid-cross-mid-dark-zh-1080x752',
        size: standard,
        theme: 'dark',
        scene: 'room device rows rapid cross mid 65ms',
      );
    }
    await mouse.moveTo(const Offset(2, 2));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 65));
    await capture(
      'polish-hover-09-device-leave-mid-dark-zh-1080x752',
      size: standard,
      theme: 'dark',
      scene: 'room device row hover leave mid 65ms',
    );
    await tester.pump(const Duration(milliseconds: 70));
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    detailFixture.dispose();

    // settings 17 light 1080: rail hover + clickable credential row; 19 narrow: rail hover
    for (final config in const [
      ('light', false, standard, 'accountNetwork', '17-account', '1080x752'),
      ('dark', true, narrow, 'developer', '19-diagnostics', '866x575'),
    ]) {
      final (theme, dark, size, category, label, suffix) = config;
      hoverTheme = theme;
      final fixture = await _fixture(
        tester,
        language: 'zh-Hans',
        kind: 'settings',
        themeMode: theme,
      );
      await _pumpShell(
        tester,
        fixture,
        dark: dark,
        language: 'zh-Hans',
        logicalSize: size,
        pixelRatio: 2,
      );
      await _tapSidebar(tester, 'sidebar-settings');
      await _openSettingsCategory(tester, category);
      final rail = find.byKey(const ValueKey('settings-rail-appearance'));
      await mouse.moveTo(const Offset(2, 2));
      await tester.pump();
      await mouse.moveTo(tester.getCenter(rail));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 65));
      await capture(
        'polish-hover-settings-rail-mid-$theme-zh-$suffix',
        size: size,
        theme: theme,
        scene: 'settings rail hover mid 65ms',
      );
      await mouse.moveTo(const Offset(2, 2));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 65));
      await capture(
        'polish-hover-settings-rail-leave-mid-$theme-zh-$suffix',
        size: size,
        theme: theme,
        scene: 'settings rail hover leave mid 65ms',
      );
      if (category == 'accountNetwork') {
        final cred = find.text('认证凭据');
        if (cred.evaluate().isNotEmpty) {
          await mouse.moveTo(tester.getCenter(cred));
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 65));
          await capture(
            'polish-hover-settings-row-mid-$theme-zh-$suffix',
            size: size,
            theme: theme,
            scene: 'settings clickable row hover mid 65ms',
          );
          await mouse.moveTo(const Offset(2, 2));
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 65));
        }
      }
      await tester.pump(const Duration(milliseconds: 70));
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      fixture.dispose();
    }
  } finally {
    debugDisableShadows = true;
    debugDefaultTargetPlatformOverride = null;
  }
}

Future<void> _captureDetailRooms(WidgetTester tester) async {
  final dir = Platform.environment['P2WLAN_DETAIL_D_DIR']?.trim();
  if (dir == null || dir.isEmpty) return;
  final localIdentity = Platform.environment['P2WLAN_DETAIL_D_LOCAL'] != '0';
  final prefix = Platform.environment['P2WLAN_DETAIL_D_PREFIX']?.trim() ?? '';
  final withDataPlane =
      Platform.environment['P2WLAN_DETAIL_D_DATAPLANE'] == '1';
  _captureDirOverride = dir;
  _manifest.clear();
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  debugDisableShadows = false;
  try {
    Future<void> captureDesktop(
      WidgetTester tester,
      String theme,
      String language,
      Size size, {
      double textScale = 1,
      String suffix = '',
      bool dataPlane = false,
    }) async {
      final dark = theme == 'dark';
      final fixture = await _fixture(
        tester,
        language: language,
        kind: 'rooms',
        themeMode: theme,
        localIdentity: localIdentity,
        dataPlane: dataPlane,
      );
      if (size.width < 800) {
        await _setView(tester, size);
        HttpOverrides.global = _FakeOverrides(fixture.backend);
        await tester.pumpWidget(
          _host(
            fixture,
            dark: dark,
            language: language,
            logicalSize: size,
            textScale: textScale,
            child: RoomsPage(
              settingsStore: fixture.settings,
              statusStore: fixture.status,
              capabilities: PlatformCapabilities.fromPlatform('macos'),
              initialRoomId: _ownerRoomId,
            ),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        await tester.pumpAndSettle();
      } else {
        await _pumpShell(
          tester,
          fixture,
          dark: dark,
          language: language,
          logicalSize: size,
          pixelRatio: 2,
          textScale: textScale,
        );
        await _tapSidebar(tester, 'sidebar-interconnect');
        await tester.pump(const Duration(milliseconds: 200));
        await tester.pumpAndSettle();
        final back = find.byKey(const Key('rooms-detail-back'));
        if (back.evaluate().isNotEmpty) {
          await tester.tap(back);
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 350));
          await tester.pumpAndSettle();
        }
        await _enterOwnerRoom(tester);
      }
      await _capture(
        tester,
        '${prefix}09-room-detail-$theme-$language-'
        '${size.width.toInt()}x${size.height.toInt()}'
        '${textScale == 2 ? '-text200' : ''}$suffix',
        logicalSize: size,
        pixelRatio: 2,
        textScale: textScale,
        scene:
            'room detail devices local identity $localIdentity'
            '${dataPlane || withDataPlane ? ' dataplane' : ''}',
        theme: theme,
        language: language,
        data:
            'synthetic 4 members + 3 devices; local identity '
            '${localIdentity ? 'confirmed' : 'unavailable'}',
      );
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      fixture.dispose();
    }

    for (final theme in ['light', 'dark']) {
      await captureDesktop(tester, theme, 'zh-Hans', const Size(1080, 752));
      await captureDesktop(tester, theme, 'zh-Hans', const Size(866, 575));
      await captureDesktop(
        tester,
        theme,
        'zh-Hans',
        const Size(680, 500),
        textScale: 2,
      );
      await captureDesktop(tester, theme, 'en', const Size(1080, 752));
      await captureDesktop(tester, theme, 'ja', const Size(1080, 752));
      if (withDataPlane) {
        await captureDesktop(
          tester,
          theme,
          'zh-Hans',
          const Size(1080, 752),
          suffix: '-dataplane',
          dataPlane: true,
        );
      }
      // Mobile compatibility.
      final mobile = await _fixture(
        tester,
        language: 'zh-Hans',
        kind: 'rooms',
        themeMode: theme,
        localIdentity: localIdentity,
        dataPlane: withDataPlane,
      );
      await _setView(tester, const Size(390, 844));
      HttpOverrides.global = _FakeOverrides(mobile.backend);
      await tester.pumpWidget(
        _host(
          mobile,
          dark: theme == 'dark',
          language: 'zh-Hans',
          logicalSize: const Size(390, 844),
          operatingSystem: 'android',
          child: RoomsPage(
            settingsStore: mobile.settings,
            statusStore: mobile.status,
            capabilities: PlatformCapabilities.fromPlatform('android'),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pumpAndSettle();
      final card = find.byKey(const ValueKey('room-card-$_ownerRoomId'));
      if (card.evaluate().isNotEmpty) {
        await tester.ensureVisible(card);
        await tester.pumpAndSettle();
        await tester.tap(card);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));
        await tester.pumpAndSettle();
      }
      await _capture(
        tester,
        '${prefix}09-room-detail-$theme-zh-390x844-mobile',
        logicalSize: const Size(390, 844),
        pixelRatio: 2,
        scene: 'room detail devices mobile',
        theme: theme,
        language: 'zh-Hans',
        data:
            'synthetic 4 members + 3 devices; local identity '
            '${localIdentity ? 'confirmed' : 'unavailable'}',
      );
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      mobile.dispose();
    }
    final root = Directory(dir)..createSync(recursive: true);
    await tester.runAsync(() async {
      final file = File('${root.path}${Platform.pathSeparator}manifest.json');
      await file.writeAsString(
        const JsonEncoder.withIndent('  ').convert({
          'group': 'D detail',
          'task': 'P2WLAN detail rooms',
          'harness': 'test/first_d_visual_test.dart',
          'local_identity': localIdentity,
          'dataplane': withDataPlane,
          'cases': _manifest,
        }),
        flush: true,
      );
    });
  } finally {
    debugDisableShadows = true;
    debugDefaultTargetPlatformOverride = null;
  }
}

Future<void> _captureDetailIdentityEvidence(WidgetTester tester) async {
  final dir = Platform.environment['P2WLAN_DETAIL_IDENTITY_DIR']?.trim();
  if (dir == null || dir.isEmpty) return;
  _captureDirOverride = dir;
  _manifest.clear();
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  debugDisableShadows = false;
  try {
    final scenarios = [
      (
        name: 'normal-auth-success',
        localNodeIdMatch: true,
        localVirtualIp: null,
        snapshotNodeId: null,
        snapshotVirtualIp: null,
        dataPlaneLocalIp: null,
        dataPlaneAuthState: null,
        details: true,
      ),
      (
        name: 'normal-access-only',
        localNodeIdMatch: false,
        localVirtualIp: null,
        snapshotNodeId: null,
        snapshotVirtualIp: null,
        dataPlaneLocalIp: null,
        dataPlaneAuthState: null,
        details: true,
      ),
      (
        name: 'local-address-mismatch',
        localNodeIdMatch: false,
        localVirtualIp: '10.21.4.9',
        snapshotNodeId: null,
        snapshotVirtualIp: null,
        dataPlaneLocalIp: null,
        dataPlaneAuthState: null,
        details: true,
      ),
      (
        name: 'local-address-missing',
        localNodeIdMatch: false,
        localVirtualIp: '',
        snapshotNodeId: null,
        snapshotVirtualIp: null,
        dataPlaneLocalIp: null,
        dataPlaneAuthState: null,
        details: false,
      ),
      (
        name: 'stale-identity-new-snapshot',
        localNodeIdMatch: false,
        localVirtualIp: null,
        snapshotNodeId: 'local-room-node-v2',
        snapshotVirtualIp: '10.21.4.20',
        dataPlaneLocalIp: '10.21.4.20',
        dataPlaneAuthState: null,
        details: true,
      ),
      (
        name: 'new-snapshot-local-ip-pending',
        localNodeIdMatch: false,
        localVirtualIp: null,
        snapshotNodeId: 'local-room-node-v2',
        snapshotVirtualIp: '10.21.4.20',
        dataPlaneLocalIp: '10.21.4.21',
        dataPlaneAuthState: null,
        details: false,
      ),
      (
        name: 'blocking-missing',
        localNodeIdMatch: false,
        localVirtualIp: null,
        snapshotNodeId: null,
        snapshotVirtualIp: null,
        dataPlaneLocalIp: null,
        dataPlaneAuthState: 'missing',
        details: false,
      ),
      (
        name: 'blocking-expired',
        localNodeIdMatch: false,
        localVirtualIp: null,
        snapshotNodeId: null,
        snapshotVirtualIp: null,
        dataPlaneLocalIp: null,
        dataPlaneAuthState: 'expired',
        details: true,
      ),
    ];
    for (final theme in ['light', 'dark']) {
      for (final scenario in scenarios) {
        final dark = theme == 'dark';
        final fixture = await _fixture(
          tester,
          language: 'zh-Hans',
          kind: 'rooms',
          themeMode: theme,
          localIdentity: true,
          dataPlane: true,
          localNodeIdMatch: scenario.localNodeIdMatch,
          localVirtualIp: scenario.localVirtualIp,
          snapshotNodeId: scenario.snapshotNodeId,
          snapshotVirtualIp: scenario.snapshotVirtualIp,
          dataPlaneLocalIp: scenario.dataPlaneLocalIp,
          dataPlaneAuthState: scenario.dataPlaneAuthState,
        );
        await _pumpShell(
          tester,
          fixture,
          dark: dark,
          language: 'zh-Hans',
          logicalSize: const Size(1080, 752),
          pixelRatio: 2,
        );
        await _tapSidebar(tester, 'sidebar-interconnect');
        await tester.pump(const Duration(milliseconds: 200));
        await tester.pumpAndSettle();
        final back = find.byKey(const Key('rooms-detail-back'));
        if (back.evaluate().isNotEmpty) {
          await tester.tap(back);
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 350));
          await tester.pumpAndSettle();
        }
        await _enterOwnerRoom(tester);
        await _capture(
          tester,
          '$theme-${scenario.name}-1080x752',
          logicalSize: const Size(1080, 752),
          pixelRatio: 2,
          scene: 'room detail identity scenario ${scenario.name}',
          theme: theme,
          language: 'zh-Hans',
          data: 'synthetic 4 members + 3 devices; local identity conflicts',
        );
        if (scenario.details) {
          await tester.tap(
            find.byKey(const ValueKey('room-device-device-local')),
          );
          await tester.pumpAndSettle();
          await _capture(
            tester,
            '$theme-${scenario.name}-1080x752-details',
            logicalSize: const Size(1080, 752),
            pixelRatio: 2,
            scene: 'room device details ${scenario.name}',
            theme: theme,
            language: 'zh-Hans',
            data: 'synthetic local device details; authoritative data label',
          );
        }
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
        fixture.dispose();
      }
    }
    final root = Directory(dir)..createSync(recursive: true);
    await tester.runAsync(() async {
      final file = File('${root.path}${Platform.pathSeparator}manifest.json');
      await file.writeAsString(
        const JsonEncoder.withIndent('  ').convert({
          'group': 'D detail identity review',
          'task': 'P2WLAN detail identity',
          'harness': 'test/first_d_visual_test.dart',
          'cases': _manifest,
        }),
        flush: true,
      );
    });
  } finally {
    debugDisableShadows = true;
    debugDefaultTargetPlatformOverride = null;
  }
}

String hoverTheme = 'light';

Future<void> _expectDClickableRowsHover(WidgetTester tester) async {
  final fixture = await _fixture(
    tester,
    language: 'zh-Hans',
    kind: 'rooms',
    themeMode: 'light',
  );
  addTearDown(fixture.dispose);
  await _pumpShell(
    tester,
    fixture,
    dark: false,
    language: 'zh-Hans',
    logicalSize: const Size(1080, 752),
    pixelRatio: 1,
  );
  await _tapSidebar(tester, 'sidebar-interconnect');
  await tester.pump(const Duration(milliseconds: 200));
  await tester.pumpAndSettle();
  final back = find.byKey(const Key('rooms-detail-back'));
  if (back.evaluate().isNotEmpty) {
    await tester.tap(back);
    await tester.pumpAndSettle();
  }
  final card = find.byKey(const ValueKey('room-card-$_weekendRoomId'));
  expect(card, findsOneWidget);
  final rect = tester.getRect(card);
  Color? fillOf(Finder row) {
    final indicator = find
        .descendant(of: row, matching: find.byType(AnimatedContainer))
        .first;
    for (final element
        in find
            .descendant(of: indicator, matching: find.byType(DecoratedBox))
            .evaluate()) {
      final decoration = (element.widget as DecoratedBox).decoration;
      if (decoration is BoxDecoration && decoration.color != null) {
        return decoration.color;
      }
    }
    return null;
  }

  Color? fill() => fillOf(card);
  final rest = fill();
  final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
  await mouse.addPointer(location: const Offset(2, 2));
  addTearDown(mouse.removePointer);
  await tester.pump();
  await mouse.moveTo(rect.center);
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 65));
  final mid = fill();
  expect(mid, isNot(rest), reason: 'hover fill fades continuously');
  expect(mid!.a, inExclusiveRange(rest!.a, 1.0));
  expect(tester.getRect(card), rect, reason: 'hover never shifts layout');
  await tester.pump(const Duration(milliseconds: 70));
  final settled = fill();
  expect(settled, isNot(rest));
  expect(settled!.a, closeTo(1, 0.001));
  final other = find.byKey(const ValueKey('room-card-$_homeRoomId'));
  final otherRect = tester.getRect(other);
  await mouse.moveTo(otherRect.center);
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 65));
  final otherMid = fillOf(other);
  expect(otherMid, isNot(rest), reason: 'crossing rows starts immediately');
  expect(tester.getRect(card), rect);
  expect(tester.getRect(other), otherRect);
  await mouse.moveTo(const Offset(2, 2));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 65));
  final leaving = fillOf(other);
  expect(leaving!.a, inExclusiveRange(rest.a, settled.a));
  await tester.pump(const Duration(milliseconds: 70));
  expect(fillOf(other)!.a, closeTo(rest.a, 0.001));
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump();

  // Settings rail and clickable rows fade/reverse the same way, and focus
  // shows a teal ring only while focused.
  final settings = await _fixture(
    tester,
    language: 'zh-Hans',
    kind: 'settings',
    themeMode: 'light',
  );
  addTearDown(settings.dispose);
  await _pumpShell(
    tester,
    settings,
    dark: false,
    language: 'zh-Hans',
    logicalSize: const Size(1080, 752),
    pixelRatio: 1,
  );
  await _tapSidebar(tester, 'sidebar-settings');
  await _openSettingsCategory(tester, 'accountNetwork');
  final rail = find.byKey(const ValueKey('settings-rail-appearance'));
  Material surface() => tester.widget<Material>(
    find.ancestor(of: rail, matching: find.byType(Material)).first,
  );

  final railRest = surface().color;
  await tester.pump();
  final railRect = tester.getRect(rail);
  await mouse.moveTo(railRect.center);
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 65));
  final railMid = surface().color;
  expect(railMid, isNot(railRest));
  // Colors interpolate from the same RGB at alpha 0, so mid is translucent.
  await tester.pump(const Duration(milliseconds: 70));
  await mouse.moveTo(const Offset(2, 2));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 65));
  final railLeaving = surface().color;
  expect(railLeaving, isNot(railRest));
  await tester.pump(const Duration(milliseconds: 70));
  expect(surface().color, railRest);
  final gesture = find
      .descendant(of: rail, matching: find.byType(GestureDetector))
      .first;
  Focus.of(tester.element(gesture)).requestFocus();
  await tester.pumpAndSettle();
  final focusShape = surface().shape! as RoundedRectangleBorder;
  expect(
    focusShape.side.color,
    Theme.of(tester.element(rail)).colorScheme.primary,
  );
  expect(focusShape.side.width, 1.5);
  FocusManager.instance.primaryFocus?.unfocus();
  await tester.pumpAndSettle();
  expect((surface().shape! as RoundedRectangleBorder).side.color.a, 0);
  // Reduced motion has no fade interval.
  final semantics = tester.ensureSemantics();
  try {
    await tester.pumpWidget(
      _host(
        settings,
        dark: false,
        language: 'zh-Hans',
        logicalSize: const Size(1080, 752),
        reduceMotion: true,
        child: const SizedBox.shrink(),
      ),
    );
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    expect(tester.takeException(), isNull);
  } finally {
    semantics.dispose();
  }
}

void _focusDescendant(WidgetTester tester, Finder target) {
  final inner = find
      .descendant(
        of: target,
        matching: find.byWidgetPredicate((w) => w is Text || w is Icon),
      )
      .first;
  Focus.of(tester.element(inner)).requestFocus();
}

Future<void> _captureFocusRooms(WidgetTester tester) async {
  final dir = Platform.environment['P2WLAN_FOCUS_D_ROOMS_DIR']?.trim();
  if (dir == null || dir.isEmpty) return;
  _captureDirOverride = dir;
  _manifest.clear();
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  debugDisableShadows = false;
  try {
    for (final theme in ['light', 'dark']) {
      final dark = theme == 'dark';
      final fixture = await _fixture(
        tester,
        language: 'zh-Hans',
        kind: 'rooms',
        themeMode: theme,
      );
      await _pumpShell(
        tester,
        fixture,
        dark: dark,
        language: 'zh-Hans',
        logicalSize: const Size(866, 575),
        pixelRatio: 2,
      );
      await _tapSidebar(tester, 'sidebar-interconnect');
      await tester.pump(const Duration(milliseconds: 200));
      await tester.pumpAndSettle();
      if (find
          .byKey(const ValueKey('room-card-$_ownerRoomId'))
          .evaluate()
          .isNotEmpty) {
        await _enterOwnerRoom(tester);
      }
      // Device row management button focus, then menu open.
      final deviceManage = find.byTooltip('管理设备').first;
      await tester.ensureVisible(deviceManage);
      await tester.pumpAndSettle();
      _focusDescendant(tester, deviceManage);
      await tester.pumpAndSettle();
      await _capture(
        tester,
        'room-device-manage-focus-$theme-866x575',
        logicalSize: const Size(866, 575),
        pixelRatio: 2,
        scene: 'room device management button keyboard focus',
        theme: theme,
        language: 'zh-Hans',
        data: 'synthetic owner room + 3 devices',
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      await _capture(
        tester,
        'room-device-manage-open-$theme-866x575',
        logicalSize: const Size(866, 575),
        pixelRatio: 2,
        scene: 'room device management menu open focus',
        theme: theme,
        language: 'zh-Hans',
        data: 'synthetic owner room + 3 devices',
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();

      // Member row management button focus and menu open.
      await _selectRoomTab(tester, 'members');
      final memberMenu = find.byType(PopupMenuButton<bool>).first;
      await tester.ensureVisible(memberMenu);
      await tester.pumpAndSettle();
      _focusDescendant(tester, memberMenu);
      await tester.pumpAndSettle();
      await _capture(
        tester,
        'room-member-menu-focus-$theme-866x575',
        logicalSize: const Size(866, 575),
        pixelRatio: 2,
        scene: 'room member row action keyboard focus',
        theme: theme,
        language: 'zh-Hans',
        data: 'synthetic 4 room members',
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      await _capture(
        tester,
        'room-member-menu-open-$theme-866x575',
        logicalSize: const Size(866, 575),
        pixelRatio: 2,
        scene: 'room member menu open focus',
        theme: theme,
        language: 'zh-Hans',
        data: 'synthetic 4 room members',
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      fixture.dispose();

      // Create room dialog on member fixture: first field, password, eye, error.
      final memberFixture = await _fixture(
        tester,
        language: 'zh-Hans',
        kind: 'rooms-member',
        themeMode: theme,
      );
      await _pumpShell(
        tester,
        memberFixture,
        dark: dark,
        language: 'zh-Hans',
        logicalSize: const Size(866, 575),
        pixelRatio: 2,
      );
      await _tapSidebar(tester, 'sidebar-interconnect');
      await tester.pump(const Duration(milliseconds: 200));
      await tester.pumpAndSettle();
      await tester.tap(find.text('创建房间').first);
      await tester.pumpAndSettle();
      await _capture(
        tester,
        'room-create-name-focus-$theme-866x575',
        logicalSize: const Size(866, 575),
        pixelRatio: 2,
        scene: 'room create dialog first input focus',
        theme: theme,
        language: 'zh-Hans',
        data: 'synthetic create room form',
      );
      final nameField = find.byKey(const ValueKey('房间名称'));
      await tester.enterText(nameField, '测试房间');
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pumpAndSettle();
      final passwordField = find.byKey(const ValueKey('房间密码'));
      await tester.enterText(passwordField, 'secret123');
      await tester.pumpAndSettle();
      await _capture(
        tester,
        'room-create-password-focus-$theme-866x575',
        logicalSize: const Size(866, 575),
        pixelRatio: 2,
        scene: 'room create dialog password focus',
        theme: theme,
        language: 'zh-Hans',
        data: 'synthetic create room form',
      );
      var foundEye = false;
      for (var i = 0; i < 4 && !foundEye; i++) {
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pumpAndSettle();
        final primary = FocusManager.instance.primaryFocus?.context;
        if (primary?.findAncestorWidgetOfExactType<IconButton>() != null) {
          foundEye = true;
        }
      }
      expect(foundEye, isTrue);
      await _capture(
        tester,
        'room-create-password-eye-focus-$theme-866x575',
        logicalSize: const Size(866, 575),
        pixelRatio: 2,
        scene: 'room create dialog password visibility focus',
        theme: theme,
        language: 'zh-Hans',
        data: 'synthetic create room form',
      );
      await tester.enterText(nameField, '');
      await tester.tap(passwordField, kind: PointerDeviceKind.mouse);
      await tester.pump();
      expect(
        tester
            .widget<EditableText>(
              find.descendant(
                of: passwordField,
                matching: find.byType(EditableText),
              ),
            )
            .focusNode
            .hasFocus,
        isTrue,
      );
      await tester.tap(find.text('确认'));
      await tester.pumpAndSettle();
      await _capture(
        tester,
        'room-create-error-focus-$theme-866x575',
        logicalSize: const Size(866, 575),
        pixelRatio: 2,
        scene: 'room create dialog validation error focus',
        theme: theme,
        language: 'zh-Hans',
        data: 'synthetic create room form',
      );
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      memberFixture.dispose();
    }
    final root = Directory(dir)..createSync(recursive: true);
    await tester.runAsync(() async {
      final file = File('${root.path}${Platform.pathSeparator}manifest.json');
      await file.writeAsString(
        const JsonEncoder.withIndent('  ').convert({
          'group': 'D focus rooms',
          'harness': 'test/first_d_visual_test.dart',
          'cases': _manifest,
        }),
        flush: true,
      );
    });
  } finally {
    debugDisableShadows = true;
    _captureDirOverride = null;
  }
}

void main() {
  setUpAll(_loadFonts);

  testWidgets('capture D first design baseline/matrix', (tester) async {
    final previousHttp = HttpOverrides.current;
    addTearDown(() => HttpOverrides.global = previousHttp);
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    await _captureCoreMatrix(tester);
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

  testWidgets('D clickable rows hover continuously and reversibly', (
    tester,
  ) async {
    final previousHttp = HttpOverrides.current;
    addTearDown(() => HttpOverrides.global = previousHttp);
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    await _expectDClickableRowsHover(tester);
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

  testWidgets('capture D polish hover and responsive evidence', (tester) async {
    final dir = Platform.environment['P2WLAN_POLISH_D_DIR']?.trim();
    if (dir == null || dir.isEmpty) return;
    final previousHttp = HttpOverrides.current;
    addTearDown(() => HttpOverrides.global = previousHttp);
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    addTearDown(
      () => {
        debugDefaultTargetPlatformOverride = null,
        _captureDirOverride = null,
      },
    );
    _captureDirOverride = dir;
    _manifest.clear();
    await _captureCoreMatrix(tester);
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    await _capturePolishExtras(tester);
    final root = Directory(dir)..createSync(recursive: true);
    await tester.runAsync(() async {
      final file = File('${root.path}${Platform.pathSeparator}manifest.json');
      await file.writeAsString(
        const JsonEncoder.withIndent('  ').convert({
          'group': 'D polish',
          'task': 'P2WLAN First 20261228 polish',
          'baseline': 'b18058cff3ba861c36fb11f262c4cb2c93fc9412',
          'harness': 'test/first_d_visual_test.dart',
          'cases': _manifest,
        }),
        flush: true,
      );
    });
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

  testWidgets(
    'D detail rooms keep local identity, authoritative data status and semantics',
    (tester) async {
      final previousHttp = HttpOverrides.current;
      addTearDown(() => HttpOverrides.global = previousHttp);
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);

      Future<_Fixture> openRoom({
        required bool localIdentity,
        required bool dataPlane,
        bool localNodeIdMatch = false,
        String? localVirtualIp,
        String? snapshotNodeId,
        String? snapshotVirtualIp,
        String? dataPlaneLocalIp,
        String? dataPlaneAuthState,
      }) async {
        final fixture = await _fixture(
          tester,
          language: 'zh-Hans',
          kind: 'rooms',
          localIdentity: localIdentity,
          dataPlane: dataPlane,
          localNodeIdMatch: localNodeIdMatch,
          localVirtualIp: localVirtualIp,
          snapshotNodeId: snapshotNodeId,
          snapshotVirtualIp: snapshotVirtualIp,
          dataPlaneLocalIp: dataPlaneLocalIp,
          dataPlaneAuthState: dataPlaneAuthState,
        );
        await _pumpShell(
          tester,
          fixture,
          dark: false,
          language: 'zh-Hans',
          logicalSize: const Size(1080, 752),
          pixelRatio: 1,
        );
        await _tapSidebar(tester, 'sidebar-interconnect');
        await tester.pump(const Duration(milliseconds: 200));
        await tester.pumpAndSettle();
        final back = find.byKey(const Key('rooms-detail-back'));
        if (back.evaluate().isNotEmpty) {
          await tester.tap(back);
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 350));
          await tester.pumpAndSettle();
        }
        await _enterOwnerRoom(tester);
        return fixture;
      }

      Finder row(String id) => find.byKey(ValueKey('room-device-$id'));
      Finder rowText(String id, String text) =>
          find.descendant(of: row(id), matching: find.text(text));
      String rowLabel(String id) => tester
          .getSemantics(
            find
                .descendant(of: row(id), matching: find.byType(Semantics))
                .first,
          )
          .label;
      Future<void> expectLocalDetails(String expectedDataLabel) async {
        await tester.tap(row('device-local'));
        await tester.pumpAndSettle();
        expect(find.textContaining('房间数据：$expectedDataLabel'), findsOneWidget);
        expect(find.textContaining('MacBook Air'), findsWidgets);
        expect(find.byTooltip('管理设备'), findsWidgets);
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
      }

      final summary = find.byKey(const ValueKey('room-data-status-summary'));

      // 1. Confirmed local identity, snapshot without room_dataplane:
      // local row keeps 本机 and no remote discovery/RTT placeholder; one
      // shared status; never claims local authorization success.
      var fixture = await openRoom(localIdentity: true, dataPlane: false);
      expect(rowText('device-local', '等待发现'), findsNothing);
      expect(rowText('device-local', '未测得'), findsNothing);
      expect(rowText('device-local', '（本机）'), findsNothing);
      expect(rowText('device-local', '本机'), findsOneWidget);
      expect(
        find.descendant(of: row('device-local'), matching: find.text('延迟')),
        findsNothing,
      );
      expect(rowText('device-local', '数据状态未验证'), findsNothing);
      expect(rowText('device-mini', '数据状态未验证'), findsNothing);
      expect(summary, findsOneWidget);
      expect(
        find.descendant(of: summary, matching: find.text('数据状态未验证')),
        findsOneWidget,
      );
      expect(find.textContaining('· 1 台设备'), findsNothing);
      expect(find.textContaining('0 台设备'), findsNothing);
      expect(find.text('设备与连接 · 3'), findsOneWidget);
      expect(find.byTooltip('管理设备'), findsNWidgets(3));
      final semantics = tester.ensureSemantics();
      try {
        final localSemantics = rowLabel('device-local');
        expect(localSemantics, contains('MacBook Air'));
        expect(localSemantics, contains('本机'));
        expect(localSemantics, contains('数据状态未验证'));
        expect(localSemantics, isNot(contains('房间授权有效')));
        final remoteSemantics = rowLabel('device-mini');
        expect(remoteSemantics, contains('周岚'));
        expect(remoteSemantics, contains('成员'));
        expect(remoteSemantics, contains('数据状态未验证'));
      } finally {
        semantics.dispose();
      }
      await expectLocalDetails('数据状态未验证');
      fixture.dispose();

      // 2. Confirmed local identity by access public key only, valid
      // data-plane snapshot: authoritative roomDeviceDataLabel stays
      // conservative (roster id != snapshot node id); UI must not derive
      // 房间授权有效 from identity. Remote per-device states are preserved.
      fixture = await openRoom(localIdentity: true, dataPlane: true);
      expect(summary, findsNothing);
      expect(find.text('房间授权有效'), findsNothing);
      expect(rowText('device-local', '成员授权待同步'), findsOneWidget);
      expect(rowText('device-local', '尚未验证收包'), findsNothing);
      expect(rowText('device-local', '近期已收房间数据'), findsNothing);
      expect(rowText('device-local', '本机'), findsOneWidget);
      expect(
        find.descendant(of: row('device-local'), matching: find.text('延迟')),
        findsNothing,
      );
      expect(rowText('device-mini', '尚未验证收包'), findsOneWidget);
      expect(rowText('device-studio', '近期已收房间数据'), findsOneWidget);
      final dataSemantics = tester.ensureSemantics();
      try {
        expect(rowLabel('device-local'), contains('成员授权待同步'));
        expect(rowLabel('device-local'), isNot(contains('房间授权有效')));
        expect(rowLabel('device-mini'), contains('尚未验证收包'));
      } finally {
        dataSemantics.dispose();
      }
      await expectLocalDetails('成员授权待同步');
      fixture.dispose();

      // 3. Normal authoritative success: roster node id + virtual IP match
      // the daemon snapshot and data plane is valid; roomDeviceDataLabel
      // itself returns 房间授权有效 (UI does not synthesize it).
      fixture = await openRoom(
        localIdentity: true,
        dataPlane: true,
        localNodeIdMatch: true,
      );
      expect(summary, findsNothing);
      expect(rowText('device-local', '房间授权有效'), findsOneWidget);
      expect(rowText('device-mini', '尚未验证收包'), findsOneWidget);
      expect(rowText('device-studio', '近期已收房间数据'), findsOneWidget);
      final okSemantics = tester.ensureSemantics();
      try {
        expect(rowLabel('device-local'), contains('房间授权有效'));
      } finally {
        okSemantics.dispose();
      }
      await expectLocalDetails('房间授权有效');
      fixture.dispose();

      // 4. Local row address differs from snapshot.local IP: identity only
      // controls display/RTT, data status stays conservative.
      fixture = await openRoom(
        localIdentity: true,
        dataPlane: true,
        localVirtualIp: '10.21.4.9',
      );
      expect(rowText('device-local', '10.21.4.9'), findsOneWidget);
      expect(rowText('device-local', '本机'), findsOneWidget);
      expect(find.byKey(const ValueKey('room-device-10.21.4.3')), findsNothing);
      expect(find.textContaining('MacBook Air'), findsOneWidget);
      expect(rowText('device-local', '成员授权待同步'), findsOneWidget);
      expect(find.text('房间授权有效'), findsNothing);
      expect(rowText('device-local', '未测得'), findsNothing);
      await expectLocalDetails('成员授权待同步');
      fixture.dispose();

      // 5. Local row address missing: still identified via access for display,
      // but never marked authorized and no crash/empty IP handling.
      fixture = await openRoom(
        localIdentity: true,
        dataPlane: true,
        localVirtualIp: '',
      );
      expect(rowText('device-local', '待分配'), findsOneWidget);
      expect(rowText('device-local', '本机'), findsOneWidget);
      expect(find.byKey(const ValueKey('room-device-10.21.4.3')), findsNothing);
      expect(find.textContaining('MacBook Air'), findsOneWidget);
      expect(rowText('device-local', '成员授权待同步'), findsOneWidget);
      expect(find.text('房间授权有效'), findsNothing);
      await expectLocalDetails('成员授权待同步');
      fixture.dispose();

      // 6. Old cached identity + new snapshot: new snapshot node/local IP does
      // not match the old roster row; remain conservative (no success).
      fixture = await openRoom(
        localIdentity: true,
        dataPlane: true,
        snapshotNodeId: 'local-room-node-v2',
        snapshotVirtualIp: '10.21.4.20',
        dataPlaneLocalIp: '10.21.4.20',
      );
      expect(rowText('device-local', '本机'), findsOneWidget);
      expect(rowText('device-local', '成员授权待同步'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('room-device-10.21.4.20')),
        findsNothing,
      );
      expect(find.textContaining('MacBook Air'), findsOneWidget);
      expect(find.text('房间授权有效'), findsNothing);
      await expectLocalDetails('成员授权待同步');
      fixture.dispose();

      // 7. New snapshot with internally mismatched data-plane local IP:
      // authoritative 本机地址待同步, not success.
      fixture = await openRoom(
        localIdentity: true,
        dataPlane: true,
        snapshotNodeId: 'local-room-node-v2',
        snapshotVirtualIp: '10.21.4.20',
        dataPlaneLocalIp: '10.21.4.21',
      );
      expect(rowText('device-local', '本机地址待同步'), findsOneWidget);
      expect(find.text('房间授权有效'), findsNothing);
      await expectLocalDetails('本机地址待同步');
      fixture.dispose();

      // 8. Blocking data-plane states (missing/expired) take precedence; local
      // row still avoids RTT placeholder and never claims success.
      for (final entry in const [
        ('missing', '等待房间授权'),
        ('expired', '房间授权已过期'),
      ]) {
        fixture = await openRoom(
          localIdentity: true,
          dataPlane: true,
          dataPlaneAuthState: entry.$1,
        );
        expect(rowText('device-local', entry.$2), findsOneWidget);
        expect(find.text('房间授权有效'), findsNothing);
        expect(rowText('device-local', '本机'), findsOneWidget);
        expect(
          find.descendant(of: row('device-local'), matching: find.text('延迟')),
          findsNothing,
        );
        expect(rowText('device-mini', entry.$2), findsOneWidget);
        await expectLocalDetails(entry.$2);
        fixture.dispose();
      }

      // 9. Identity unavailable: never guess local by name/IP; keep remote
      // unknown (waiting discovery / RTT not measured) and the shared status.
      fixture = await openRoom(localIdentity: false, dataPlane: false);
      expect(rowText('device-local', '等待发现'), findsOneWidget);
      expect(rowText('device-local', '未测得'), findsOneWidget);
      expect(summary, findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      fixture.dispose();
    },
    variant: TargetPlatformVariant.only(TargetPlatform.macOS),
  );

  testWidgets('capture D detail identity evidence', (tester) async {
    final dir = Platform.environment['P2WLAN_DETAIL_IDENTITY_DIR']?.trim();
    if (dir == null || dir.isEmpty) return;
    final previousHttp = HttpOverrides.current;
    addTearDown(() => HttpOverrides.global = previousHttp);
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    addTearDown(
      () => {
        debugDefaultTargetPlatformOverride = null,
        _captureDirOverride = null,
      },
    );
    await _captureDetailIdentityEvidence(tester);
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

  testWidgets('capture D detail rooms evidence', (tester) async {
    final dir = Platform.environment['P2WLAN_DETAIL_D_DIR']?.trim();
    if (dir == null || dir.isEmpty) return;
    final previousHttp = HttpOverrides.current;
    addTearDown(() => HttpOverrides.global = previousHttp);
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    addTearDown(
      () => {
        debugDefaultTargetPlatformOverride = null,
        _captureDirOverride = null,
      },
    );
    await _captureDetailRooms(tester);
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

  testWidgets('capture D focus rooms evidence', (tester) async {
    final dir = Platform.environment['P2WLAN_FOCUS_D_ROOMS_DIR']?.trim();
    if (dir == null || dir.isEmpty) return;
    final previousHttp = HttpOverrides.current;
    addTearDown(() => HttpOverrides.global = previousHttp);
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    await _captureFocusRooms(tester);
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));
}
