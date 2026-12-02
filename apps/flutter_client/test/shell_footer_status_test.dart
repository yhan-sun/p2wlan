import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:p2wlan_flutter_client/app/app_strings.dart';
import 'package:p2wlan_flutter_client/app/app_theme.dart';
import 'package:p2wlan_flutter_client/app/navigation_model.dart';
import 'package:p2wlan_flutter_client/core/api/diagnostics_api.dart';
import 'package:p2wlan_flutter_client/core/daemon/daemon_controller.dart';
import 'package:p2wlan_flutter_client/core/models/diagnostics_models.dart';
import 'package:p2wlan_flutter_client/core/rooms/parallel_rooms.dart';
import 'package:p2wlan_flutter_client/core/rooms/room_api.dart';
import 'package:p2wlan_flutter_client/core/security/secure_token_repository.dart';
import 'package:p2wlan_flutter_client/core/state/settings_store.dart';
import 'package:p2wlan_flutter_client/core/state/status_store.dart';
import 'package:p2wlan_flutter_client/shared/widgets/app_nav_rail.dart';
import 'package:p2wlan_flutter_client/shared/widgets/desktop_sidebar.dart';
import 'package:p2wlan_flutter_client/shared/widgets/shell_status_summary.dart';

class _OfflineDiagnosticsApi extends DiagnosticsApi {
  @override
  Future<bool> fetchHealth(String url) async => false;
}

class _FakeRoomRuntime implements RoomRuntime {
  _FakeRoomRuntime(this.plan);
  final ParallelRoomPlan plan;

  @override
  Future<bool> exists() async => false;

  @override
  Future<DaemonCommandResult> start() async =>
      const DaemonCommandResult(ok: true, message: 'ok');

  @override
  Future<DaemonCommandResult> stop() async =>
      const DaemonCommandResult(ok: true, message: 'ok');

  @override
  Future<DiagnosticsSnapshot> status() async => DiagnosticsSnapshot.fromJson({
    'network_id': plan.room.id,
    'virtual_ip': '10.21.1.2',
    'node_id': 'local',
    'ready_phase': 'discovering_peers',
    'health': {'status': 'healthy'},
  });

  @override
  void close() {}
}

String _jwtFor(String userId) =>
    'a.${base64Url.encode(utf8.encode(jsonEncode({'user_id': userId})))}.b';

void main() {
  testWidgets(
    'AppNavRail and DesktopSidebar both surface connected parallel rooms when primary daemon is offline',
    (tester) async {
      final dir = await tester.runAsync(
        () => Directory.systemTemp.createTemp('p2wlan-shell-footer-'),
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
            authToken: _jwtFor('u1'),
          ),
        );
      });

      final parallel = ParallelRooms(
        readSettings: () => settings.settings,
        supported: true,
        refreshInterval: Duration.zero,
        runtimeFactory: _FakeRoomRuntime.new,
      );
      final status = StatusStore(
        settingsStore: settings,
        diagnosticsApi: _OfflineDiagnosticsApi(),
        parallelRooms: parallel,
        enableFreshnessTimer: false,
      );
      addTearDown(() async {
        await parallel.stopAll();
        parallel.dispose();
        status.dispose();
        settings.dispose();
        if (dir.existsSync()) {
          dir.deleteSync(recursive: true);
        }
      });

      const room = FriendRoom(
        id: 'room-00000000000000000000000000000001',
        name: 'Room One',
        code: '12345678',
        ownerId: 'u1',
        ownerUsername: 'alice',
        cidr: '10.21.1.0/24',
        locked: false,
        deviceControls: false,
        role: 'owner',
      );
      final result = await tester.runAsync(() => parallel.connect(room));
      expect(result?.ok, isTrue);

      final strings = AppStrings.fromCode('zh-Hans');
      final (_, label, detail) = shellFooterStatus(strings, status);
      expect(label, strings.shellStatusRoomsConnected);
      expect(detail, strings.shellStatusActiveRooms(1));

      await tester.pumpWidget(
        MaterialApp(
          themeMode: ThemeMode.dark,
          theme: AppTheme.lightTheme,
          darkTheme: AppTheme.darkTheme,
          home: Scaffold(
            body: Row(
              children: [
                AppNavRail(
                  selected: P2WlanSection.home,
                  iconOnly: true,
                  strings: strings,
                  statusStore: status,
                  onSelect: (_) {},
                  onFooterTap: () {},
                ),
                DesktopSidebar(
                  selected: P2WlanSection.home,
                  strings: strings,
                  statusStore: status,
                  onSelect: (_) {},
                  onFooterTap: () {},
                ),
              ],
            ),
          ),
        ),
      );

      expect(find.text(strings.shellStatusRoomsConnected), findsOneWidget);
      expect(find.text(strings.shellStatusActiveRooms(1)), findsOneWidget);

      final expectedCompactSummary =
          '${strings.shellStatusRoomsConnected} · ${strings.shellStatusActiveRooms(1)}';
      expect(
        find.descendant(
          of: find.byKey(const Key('compact-sidebar-status')),
          matching: find.byWidgetPredicate(
            (widget) =>
                widget is Semantics &&
                widget.properties.label ==
                    '${strings.shellStatusRoomsConnected}, ${strings.shellStatusActiveRooms(1)}',
          ),
        ),
        findsOneWidget,
      );
      final compactTooltip = tester.widget<Tooltip>(
        find.descendant(
          of: find.byKey(const Key('compact-sidebar-status')),
          matching: find.byType(Tooltip),
        ),
      );
      expect(compactTooltip.message, contains(expectedCompactSummary));
    },
  );
}
