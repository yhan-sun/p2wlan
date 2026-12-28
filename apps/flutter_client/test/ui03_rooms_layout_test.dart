import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:p2wlan_flutter_client/app/app_strings.dart';
import 'package:p2wlan_flutter_client/app/app_theme.dart';
import 'package:p2wlan_flutter_client/core/api/diagnostics_api.dart';
import 'package:p2wlan_flutter_client/core/capabilities/platform_capabilities.dart';
import 'package:p2wlan_flutter_client/core/daemon/daemon_controller.dart';
import 'package:p2wlan_flutter_client/core/models/diagnostics_models.dart';
import 'package:p2wlan_flutter_client/core/rooms/parallel_rooms.dart';
import 'package:p2wlan_flutter_client/core/rooms/room_api.dart';
import 'package:p2wlan_flutter_client/core/security/secure_token_repository.dart';
import 'package:p2wlan_flutter_client/core/state/settings_store.dart';
import 'package:p2wlan_flutter_client/core/state/status_store.dart';
import 'package:p2wlan_flutter_client/features/rooms/rooms_page.dart';

final _token =
    'a.${base64Url.encode(utf8.encode(jsonEncode({'user_id': 'owner'})))}.b';
const _roomId = 'room-0123456789abcdef0123456789abcdef';
const _longRoomName = '超长房间名称用于验证宽布局列折叠与换行不会溢出界面-2026';
const _longDeviceName = '会议室演示用超长名称便携工作站-English-Suffix-Long';
const _longIp = '10.21.1.3';

class _FakeApi extends DiagnosticsApi {
  @override
  Future<bool> fetchHealth(String diagnosticsUrl) async => true;

  @override
  Future<DiagnosticsSnapshot> fetchStatus(String diagnosticsUrl) async =>
      DiagnosticsSnapshot.fromJson({
        'network_id': 'default',
        'node_id': 'local',
        'virtual_ip': '10.20.0.2',
        'health': {'status': 'healthy', 'control_connected': true},
        'peers': [],
      });

  @override
  void close() {}
}

class _FakeDaemon extends DaemonController {
  _FakeDaemon(DiagnosticsApi api) : super(diagnosticsApi: api);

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

class _FakeRoomApi extends RoomApi {
  _FakeRoomApi() : super(server: 'https://control.example.com', token: _token);

  Map<String, dynamic> _room() => {
    'id': _roomId,
    'room_code': '12345678',
    'name': _longRoomName,
    'cidr': '10.21.1.0/24',
    'owner_id': 'owner',
    'role': 'owner',
    'join_locked': false,
    'device_controls_version': 1,
    'member_count': 2,
    'online_member_count': 1,
    'owner_device_ips': [_longIp],
    'username': '房主超长用户名用于验证成员标签换行',
  };

  @override
  Future<List<FriendRoom>> list() async {
    userId = 'owner';
    return [FriendRoom.fromJson(_room())];
  }

  @override
  Future<RoomRoster> roster(String room) async {
    return RoomRoster.fromJson({
      'room': _room(),
      'device_approval_required': false,
      'device_access': [],
      'members': [
        {'user_id': 'owner', 'role': 'owner', 'username': '房主超长用户名用于验证成员标签换行'},
        {'user_id': 'member', 'role': 'member', 'username': '成员名称'},
      ],
      'devices': [
        {
          'id': 'device-1',
          'user_id': 'member',
          'device_name': _longDeviceName,
          'virtual_ip': _longIp,
          'online': true,
        },
      ],
      'banned_user_ids': <String>[],
    });
  }

  @override
  Future<Map<String, dynamic>> request(
    String method,
    List<String> segments, [
    Map<String, dynamic>? payload,
  ]) async {
    if (method == 'GET' && segments.contains('invites')) {
      return {'invites': <Map<String, dynamic>>[]};
    }
    if (method == 'GET' && segments.contains('device-access')) {
      return {'device_access': <Map<String, dynamic>>[]};
    }
    return <String, dynamic>{};
  }
}

class _Setup {
  _Setup(this.dir, this.settings, this.status);
  final Directory dir;
  final SettingsStore settings;
  final StatusStore status;
  void dispose() {
    status.dispose();
    settings.dispose();
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  }
}

Future<_Setup> _setup(WidgetTester tester) async {
  final dir = Directory.systemTemp.createTempSync('p2wlan_ui03_rooms_');
  final settings = SettingsStore(
    settingsFile: File('${dir.path}/settings.json'),
    tokenRepository: InMemorySecureTokenRepository(),
    resolveSystemLanguageCode: () => 'zh-Hans',
  );
  await tester.runAsync(settings.load);
  await tester.runAsync(
    () => settings.updateSettings(
      settings.settings.copyWith(
        controlServer: 'https://control.example.com',
        languageCode: 'zh-Hans',
        authToken: _token,
        deviceName: 'demo-workstation',
      ),
    ),
  );
  final api = _FakeApi();
  final parallel = ParallelRooms(
    readSettings: () => settings.settings,
    runtimeFactory: (_) => throw UnimplementedError('fixture'),
    supported: false,
    refreshInterval: Duration.zero,
  );
  final status = StatusStore(
    settingsStore: settings,
    diagnosticsApi: api,
    daemonController: _FakeDaemon(api),
    parallelRooms: parallel,
    autoRefreshInterval: const Duration(minutes: 5),
    enableFreshnessTimer: false,
  );
  await tester.runAsync(status.refresh);
  return _Setup(dir, settings, status);
}

Widget _host(_Setup setup, {required double textScale}) {
  return RepaintBoundary(
    child: MaterialApp(
      theme: AppTheme.lightThemeFor('zh-Hans'),
      home: Builder(
        builder: (context) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: TextScaler.linear(textScale)),
          child: AppStringsScope(
            strings: AppStrings.fromCode('zh-Hans'),
            child: ScaffoldMessenger(
              child: Scaffold(
                body: RoomsPage(
                  settingsStore: setup.settings,
                  statusStore: setup.status,
                  api: _FakeRoomApi(),
                  capabilities: PlatformCapabilities.fromPlatform('macos'),
                ),
              ),
            ),
          ),
        ),
      ),
    ),
  );
}

void main() {
  for (final (width, height, scale) in const [
    (800.0, 600.0, 1.0),
    (1024.0, 768.0, 1.3),
    (1024.0, 768.0, 2.0),
    (680.0, 500.0, 1.0),
  ]) {
    testWidgets(
      'room device columns scale at ${width.toInt()}x${height.toInt()} @ $scale',
      (tester) async {
        tester.view.physicalSize = Size(width, height);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final setup = await _setup(tester);
        addTearDown(setup.dispose);
        await tester.pumpWidget(_host(setup, textScale: scale));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(find.text(_longRoomName), findsWidgets);
        await tester.tap(find.byKey(const ValueKey('room-card-$_roomId')));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(find.text(_longDeviceName), findsWidgets);
        expect(find.text(_longIp), findsWidgets);
        expect(tester.takeException(), isNull);
      },
      variant: TargetPlatformVariant.only(TargetPlatform.macOS),
    );
  }
}
