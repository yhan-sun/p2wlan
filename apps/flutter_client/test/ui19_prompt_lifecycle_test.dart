import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:p2wlan_flutter_client/app/app_strings.dart';
import 'package:p2wlan_flutter_client/app/p2wlan_app.dart';
import 'package:p2wlan_flutter_client/core/api/control_api.dart';
import 'package:p2wlan_flutter_client/core/build_info.dart';
import 'package:p2wlan_flutter_client/core/api/diagnostics_api.dart';
import 'package:p2wlan_flutter_client/core/capabilities/platform_capabilities.dart';
import 'package:p2wlan_flutter_client/core/daemon/daemon_controller.dart';
import 'package:p2wlan_flutter_client/core/diagnostics/session_log_bundle.dart';
import 'package:p2wlan_flutter_client/core/models/diagnostics_models.dart';
import 'package:p2wlan_flutter_client/core/rooms/room_api.dart';
import 'package:p2wlan_flutter_client/core/security/secure_token_repository.dart';
import 'package:p2wlan_flutter_client/core/state/settings_store.dart';
import 'package:p2wlan_flutter_client/core/state/status_store.dart';
import 'package:p2wlan_flutter_client/features/rooms/rooms_page.dart';
import 'package:p2wlan_flutter_client/features/settings/settings_page.dart';
import 'package:p2wlan_flutter_client/shared/widgets/app_notice.dart';

import 'ui06b_screenshot_helper.dart';

class _Ui19UploadApi extends ControlApi {
  _Ui19UploadApi(this.attempts);

  final List<Future<SupportLogUploadResult> Function()> attempts;
  int calls = 0;

  @override
  Future<SupportLogUploadResult> uploadSupportLogs({
    required String controlServer,
    required String authToken,
    required String deviceName,
    required ClientBuildInfo clientBuild,
    required DaemonBuildInfo? daemonBuild,
    required Iterable<SessionLogFile> files,
    String? mainStatusSummary,
    Iterable<String> omittedRoomProfileIds = const [],
  }) {
    calls += 1;
    return attempts[calls - 1]();
  }
}

class _Ui19DiagnosticsApi implements DiagnosticsApi {
  @override
  void cancelSpeedTest() {}
  @override
  DiagnosticsApiException? healthFailureFor(String diagnosticsUrl) => null;
  @override
  Future<bool> fetchHealth(String diagnosticsUrl) async => false;
  @override
  Future<DiagnosticsSnapshot> fetchStatus(String diagnosticsUrl) async =>
      throw const DiagnosticsApiException('offline ui19 fixture');
  @override
  Future<EventsResponse> fetchEvents(
    String diagnosticsUrl, {
    int since = 0,
    int? processId,
    Duration timeout = const Duration(seconds: 30),
  }) async => throw UnimplementedError();
  @override
  Future<PeersPageResponse> fetchPeers(
    String diagnosticsUrl, {
    String? cursor,
    int limit = 100,
  }) async => throw UnimplementedError();
  @override
  Future<String> fetchLogTail(
    String diagnosticsUrl, {
    int lines = 120,
    int maxBytes = 262144,
  }) async => throw UnimplementedError();
  @override
  Future<bool> requestShutdown(String diagnosticsUrl) async => true;
  @override
  Future<SpeedTestResult> runSpeedTest(
    String diagnosticsUrl, {
    required String peerVirtualIp,
    Duration duration = const Duration(seconds: 10),
  }) async => throw UnimplementedError();
  @override
  Future<RoutesResponse> verifyRoutes(String diagnosticsUrl) async =>
      throw UnimplementedError();
  @override
  Future<RouteRepairResponse> repairRoutes(String diagnosticsUrl) async =>
      throw UnimplementedError();
  @override
  void close() {}
}

class _Ui19Daemon extends DaemonController {
  _Ui19Daemon(DiagnosticsApi api) : super(diagnosticsApi: api);
  @override
  Future<DaemonCommandResult> start(
    AppSettings settings, {
    int? vpnSettingsRevision,
  }) async => const DaemonCommandResult(ok: true, message: 'fake start');
  @override
  Future<DaemonCommandResult> stop(String diagnosticsUrl) async =>
      const DaemonCommandResult(ok: true, message: 'fake stop');
}

Future<_Ui19Stores> _ui19Stores(
  WidgetTester tester, {
  SettingsStore Function(File file, SecureTokenRepository tokens)?
  settingsFactory,
  String authToken = 'existing-secret',
  String controlServer = 'https://old.example.com',
}) async => (await tester.runAsync(() async {
  final tempDir = await Directory.systemTemp.createTemp('ui19_');
  final repo = InMemorySecureTokenRepository();
  final settings = settingsFactory != null
      ? settingsFactory(File('${tempDir.path}/settings.json'), repo)
      : SettingsStore(
          settingsFile: File('${tempDir.path}/settings.json'),
          tokenRepository: repo,
        );
  await settings.load();
  await settings.updateSettings(
    settings.settings.copyWith(
      controlServer: controlServer,
      authToken: authToken,
      deviceName: 'old-device',
      accountEmail: 'old@example.com',
      accountUsername: 'old-user',
      languageCode: 'en',
      onboardingCompleted: true,
    ),
  );
  final api = _Ui19DiagnosticsApi();
  final status = StatusStore(
    settingsStore: settings,
    diagnosticsApi: api,
    daemonController: _Ui19Daemon(api),
    autoRefreshInterval: const Duration(minutes: 5),
    enableFreshnessTimer: false,
  );
  return _Ui19Stores(tempDir, settings, status);
}))!;

class _Ui19Stores {
  _Ui19Stores(this.tempDir, this.settings, this.status);
  final Directory tempDir;
  final SettingsStore settings;
  final StatusStore status;
  void dispose() {
    status.dispose();
    settings.dispose();
    tempDir.deleteSync(recursive: true);
  }
}

Future<void> _ui19PumpSettings(
  WidgetTester tester,
  _Ui19Stores stores, {
  ControlApi? controlApi,
}) async {
  tester.view.physicalSize = const Size(1280, 1200);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      home: AppStringsScope(
        strings: AppStrings.fromCode('en'),
        child: Scaffold(
          body: SettingsPage(
            settingsStore: stores.settings,
            statusStore: stores.status,
            capabilities: PlatformCapabilities.fromPlatform('macos'),
            controlApi: controlApi,
            sessionLogBundleLoader: () async => const CurrentSessionLogBundle(
              files: [
                SessionLogFile(
                  name: 'p2wlan-client.log',
                  content: 'synthetic ui19 log line',
                ),
              ],
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

Future<void> _ui19OpenCategory(WidgetTester tester, String label) async {
  final rail = find.byKey(const Key('settings-category-rail'));
  final category = rail.evaluate().isNotEmpty
      ? find.descendant(of: rail, matching: find.text(label))
      : find.text(label);
  await tester.ensureVisible(category);
  await tester.pumpAndSettle();
  await tester.tap(category);
  await tester.pumpAndSettle();
}

Future<void> _ui19SwitchAccount(
  WidgetTester tester,
  _Ui19Stores stores, {
  String token = 'new-secret',
  String server = 'https://new.example.com',
  bool clearAccount = false,
}) async {
  await tester.runAsync(
    () => stores.settings.updateSettings(
      stores.settings.settings.copyWith(
        controlServer: server,
        authToken: clearAccount ? '' : token,
        accountEmail: clearAccount ? '' : 'new@example.com',
        accountUsername: clearAccount ? '' : 'new-user',
        deviceName: 'new-device',
      ),
    ),
  );
  await tester.pump();
}

Future<void> _ui19Upload(WidgetTester tester, _Ui19UploadApi api) async {
  await _ui19OpenCategory(tester, 'Diagnostics & About');
  final upload = find.byKey(const Key('settings-upload-current-session-logs'));
  await tester.ensureVisible(upload);
  await tester.pumpAndSettle();
  await tester.tap(upload);
  await tester.pumpAndSettle();
  await tester.tap(find.text(AppStrings.fromCode('en').uploadLogsConfirm));
  await tester.pump();
  for (var i = 0; i < 40 && api.calls == 0; i += 1) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
    await tester.pump();
  }
  await tester.pump(const Duration(milliseconds: 200));
  await tester.pump();
}

void main() {
  setUpAll(prepareUi06bScreenshotFonts);

  testWidgets(
    'UI19: pre-shown upload sentinel notice clears on same-store A->B switch',
    (tester) async {
      final stores = await _ui19Stores(tester);
      addTearDown(stores.dispose);
      final api = _Ui19UploadApi([
        () async => const SupportLogUploadResult(
          uploadId: 'ui19-old-upload-sentinel',
          instances: 1,
        ),
      ]);
      await _ui19PumpSettings(tester, stores, controlApi: api);
      await _ui19Upload(tester, api);
      final strings = AppStrings.fromCode('en');
      final sentinel = strings.logsUploadedWithInstances(
        'ui19-old-upload-sentinel',
        1,
      );
      expect(find.text(sentinel), findsOneWidget);
      await _ui19SwitchAccount(tester, stores);
      await tester.pump();
      expect(
        find.textContaining('ui19-old-upload-sentinel'),
        findsNothing,
        reason: 'old identity/operation prompt must not survive A->B switch',
      );
    },
  );

  testWidgets('UI19: pre-shown upload error clears on same-store A->B switch', (
    tester,
  ) async {
    final stores = await _ui19Stores(tester);
    addTearDown(stores.dispose);
    final api = _Ui19UploadApi([
      () async => throw const ControlApiException(
        'ui19-old-account-error-sentinel',
        code: ControlApiErrorCode.requestFailed,
      ),
    ]);
    await _ui19PumpSettings(tester, stores, controlApi: api);
    await _ui19Upload(tester, api);
    final strings = AppStrings.fromCode('en');
    expect(find.textContaining(strings.logsUploadFailed), findsWidgets);
    await _ui19SwitchAccount(tester, stores);
    await tester.pump();
    expect(
      find.textContaining(strings.logsUploadFailed),
      findsNothing,
      reason: 'old account upload error must clear for new account',
    );
    expect(
      find.textContaining('ui19-old-account-error-sentinel'),
      findsNothing,
    );
  });

  testWidgets(
    'UI19: same-account refresh preserves copy prompt; account switch clears it',
    (tester) async {
      final stores = await _ui19Stores(tester);
      addTearDown(stores.dispose);
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        return null;
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
      );
      await _ui19PumpSettings(tester, stores);
      await _ui19OpenCategory(tester, 'Diagnostics & About');
      final expansion = find.byKey(
        const PageStorageKey('settings-build-details'),
      );
      await tester.ensureVisible(expansion);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Build details'));
      await tester.pumpAndSettle();
      final copy = find.byKey(const Key('settings-copy-build-details'));
      await tester.ensureVisible(copy);
      await tester.pumpAndSettle();
      await tester.tap(copy);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      final copied = AppStrings.fromCode('en').copied;
      expect(find.text(copied), findsOneWidget);
      await tester.runAsync(
        () => stores.settings.updateSettings(
          stores.settings.settings.copyWith(deviceName: 'same-account-refresh'),
        ),
      );
      await tester.pump();
      expect(
        find.text(copied),
        findsOneWidget,
        reason: 'ordinary same-account refresh must not clear normal prompt',
      );
      await _ui19SwitchAccount(tester, stores);
      await tester.pump();
      expect(
        find.text(copied),
        findsNothing,
        reason: 'account switch must clear prior account prompt',
      );
    },
  );

  testWidgets(
    'UI19: deferred theme failure after account switch does not show old error',
    (tester) async {
      final tempDir = await tester.runAsync(
        () => Directory.systemTemp.createTemp('ui19_theme_'),
      );
      addTearDown(() => tempDir!.deleteSync(recursive: true));
      final deferred = _Ui19DeferredThemeStore(
        settingsFile: File('${tempDir!.path}/settings.json'),
        tokenRepository: InMemorySecureTokenRepository(),
      );
      final stores = await _ui19Stores(
        tester,
        settingsFactory: (_, _) => deferred,
      );
      addTearDown(stores.dispose);
      await _ui19PumpSettings(tester, stores);
      await _ui19OpenCategory(tester, 'General');
      await tester.tap(find.text('Dark').hitTestable());
      await tester.pump();
      final pending = deferred.pendingTheme;
      expect(pending, isNotNull);
      await _ui19SwitchAccount(tester, stores);
      await tester.pump();
      pending!.completeError(StateError('old-account-save-failed'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      final strings = AppStrings.fromCode('en');
      expect(
        find.text(strings.failedToSaveLocalSettings),
        findsNothing,
        reason: 'late failure from old account must not surface in new',
      );
    },
  );

  testWidgets(
    'UI19: deferred clipboard copy after account switch does not show old prompt',
    (tester) async {
      final stores = await _ui19Stores(tester);
      addTearDown(stores.dispose);
      final clipboard = Completer<void>();
      var calls = 0;
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') {
          calls += 1;
          if (calls == 1) await clipboard.future;
        }
        return null;
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
      );
      await _ui19PumpSettings(tester, stores);
      await _ui19OpenCategory(tester, 'Diagnostics & About');
      final expansion = find.byKey(
        const PageStorageKey('settings-build-details'),
      );
      await tester.ensureVisible(expansion);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Build details'));
      await tester.pumpAndSettle();
      final copy = find.byKey(const Key('settings-copy-build-details'));
      await tester.ensureVisible(copy);
      await tester.pumpAndSettle();
      await tester.tap(copy);
      await tester.pump();
      expect(calls, 1);
      await _ui19SwitchAccount(tester, stores);
      await tester.pump();
      clipboard.complete();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      expect(
        find.text(AppStrings.fromCode('en').copied),
        findsNothing,
        reason: 'stale clipboard prompt must not appear in new account',
      );
    },
  );

  testWidgets(
    'UI19: logout clears pre-shown identity notice before login screen',
    (tester) async {
      final tempDir = await tester.runAsync(
        () => Directory.systemTemp.createTemp('ui19_logout_'),
      );
      addTearDown(() => tempDir!.deleteSync(recursive: true));
      final settings = SettingsStore(
        settingsFile: File('${tempDir!.path}/settings.json'),
        tokenRepository: InMemorySecureTokenRepository(),
      );
      await tester.runAsync(() async {
        await settings.load();
        await settings.updateSettings(
          settings.settings.copyWith(
            controlServer: 'https://old.example.com',
            authToken: 'old-secret',
            accountEmail: 'old@example.com',
            accountUsername: 'old-user',
            languageCode: 'en',
            onboardingCompleted: true,
          ),
        );
      });
      await tester.pumpWidget(
        P2WlanApp(
          initialRefresh: false,
          autoStartPolling: false,
          autoCheckForUpdates: false,
          settingsStore: settings,
          diagnosticsApi: _Ui19DiagnosticsApi(),
          daemonController: _Ui19Daemon(_Ui19DiagnosticsApi()),
        ),
      );
      for (var i = 0; i < 30; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 30)),
        );
        await tester.pump();
        if (find.text('Home').evaluate().isNotEmpty ||
            find.text('首页').evaluate().isNotEmpty) {
          break;
        }
      }
      final overlayContext = tester.element(find.byType(Scaffold).first);
      showAppNotice(
        overlayContext,
        content: const Text('ui19-logout-sentinel'),
      );
      await tester.pump();
      expect(find.text('ui19-logout-sentinel'), findsOneWidget);
      await tester.runAsync(
        () => settings.updateSettings(
          settings.settings.copyWith(
            authToken: '',
            accountEmail: '',
            accountUsername: '',
            deviceName: 'new-device',
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      expect(
        find.text('ui19-logout-sentinel'),
        findsNothing,
        reason: 'logout account scope change must dismiss old identity notice',
      );
    },
  );

  testWidgets('UI19: room switch clears pre-shown room copy notice', (
    tester,
  ) async {
    final stores = await _ui19Stores(tester);
    addTearDown(stores.dispose);
    final api = _Ui19RoomApi(stores.settings);
    addTearDown(api.close);
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
    );
    tester.view.physicalSize = const Size(1024, 768);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.runAsync(() async {
      await stores.settings.updateSettings(
        stores.settings.settings.copyWith(
          authToken: api.token,
          controlServer: api.server,
        ),
      );
    });
    await _ui19PumpRooms(tester, stores, api);
    await tester.tap(
      find.descendant(
        of: find.byKey(const ValueKey('room-card-${_Ui19RoomApi.a}')),
        matching: find.byTooltip('复制房间号'),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.text('房间号已复制'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('room-card-${_Ui19RoomApi.b}')));
    await tester.pumpAndSettle();
    expect(
      find.text('房间号已复制'),
      findsNothing,
      reason: 'old room prompt must not carry into selected room',
    );
  });

  testWidgets(
    'UI19: stale room clipboard copy cannot replace new room prompt',
    (tester) async {
      final stores = await _ui19Stores(tester);
      addTearDown(stores.dispose);
      final api = _Ui19RoomApi(stores.settings);
      addTearDown(api.close);
      final clipboard = Completer<void>();
      var calls = 0;
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') {
          calls += 1;
          if (calls == 1) await clipboard.future;
        }
        return null;
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
      );
      tester.view.physicalSize = const Size(1024, 768);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.runAsync(() async {
        await stores.settings.updateSettings(
          stores.settings.settings.copyWith(
            authToken: api.token,
            controlServer: api.server,
          ),
        );
      });
      await _ui19PumpRooms(tester, stores, api);
      await tester.tap(
        find.descendant(
          of: find.byKey(const ValueKey('room-card-${_Ui19RoomApi.a}')),
          matching: find.byTooltip('复制房间号'),
        ),
      );
      await tester.pump();
      expect(calls, 1);
      await tester.tap(
        find.byKey(const ValueKey('room-card-${_Ui19RoomApi.b}')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('复制 IP').first);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      expect(find.text('IP 已复制'), findsOneWidget);
      clipboard.complete();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      expect(
        find.text('IP 已复制'),
        findsOneWidget,
        reason: 'new room prompt must not be replaced by old room copy',
      );
      expect(find.text('房间号已复制'), findsNothing);
    },
  );
}

class _Ui19DeferredThemeStore extends SettingsStore {
  _Ui19DeferredThemeStore({super.settingsFile, super.tokenRepository});
  Completer<void>? pendingTheme;
  @override
  Future<void> updateThemeMode(String themeMode) {
    final pending = Completer<void>();
    pendingTheme = pending;
    return pending.future;
  }
}

const _ui19RoomA = 'room-0000000000000000000000000000000a';
const _ui19RoomB = 'room-0000000000000000000000000000000b';

class _Ui19RoomApi extends RoomApi {
  _Ui19RoomApi(SettingsStore settings)
    : super(
        server: roomControlServer(settings.settings.controlServer),
        token: settings.settings.authToken,
      );

  static const a = _ui19RoomA;
  static const b = _ui19RoomB;

  static Map<String, dynamic> _room(String id, String code, String name) => {
    'id': id,
    'room_code': code,
    'name': name,
    'cidr': '10.21.1.0/24',
    'owner_id': 'owner',
    'role': 'owner',
    'join_locked': false,
  };

  @override
  Future<List<FriendRoom>> list() async {
    userId = 'owner';
    return [
      FriendRoom.fromJson(_room(a, '11111111', 'Room A')),
      FriendRoom.fromJson(_room(b, '22222222', 'Room B')),
    ];
  }

  @override
  Future<RoomRoster> roster(String room) async => RoomRoster.fromJson({
    'room': _room(
      room,
      room == a ? '11111111' : '22222222',
      room == a ? 'Room A' : 'Room B',
    ),
    'members': [
      {'user_id': 'owner', 'role': 'owner', 'username': 'owner'},
    ],
    'devices': [
      {
        'id': 'device-$room',
        'user_id': 'owner',
        'device_name': 'Device $room',
        'virtual_ip': '10.21.1.3',
        'online': true,
      },
    ],
    'banned_user_ids': [],
  });

  @override
  Future<Map<String, dynamic>> request(
    String method,
    List<String> segments, [
    Map<String, dynamic>? payload,
  ]) async => {'success': true};
}

Future<void> _ui19PumpRooms(
  WidgetTester tester,
  _Ui19Stores stores,
  RoomApi api,
) async {
  await tester.runAsync(
    () => stores.settings.updateSettings(
      stores.settings.settings.copyWith(languageCode: 'zh-CN'),
    ),
  );
  await tester.pumpWidget(
    MaterialApp(
      theme: ThemeData(platform: TargetPlatform.macOS),
      home: AppStringsScope(
        strings: AppStrings.fromCode('en'),
        child: Scaffold(
          body: RoomsPage(
            settingsStore: stores.settings,
            statusStore: stores.status,
            api: api,
            capabilities: PlatformCapabilities.fromPlatform('macos'),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}
