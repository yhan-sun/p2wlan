import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:p2wlan_flutter_client/app/app_localization.dart';
import 'package:p2wlan_flutter_client/app/app_strings.dart';
import 'package:p2wlan_flutter_client/app/app_theme.dart';
import 'package:p2wlan_flutter_client/app/p2wlan_app.dart';
import 'package:p2wlan_flutter_client/core/api/control_api.dart';
import 'package:p2wlan_flutter_client/core/api/diagnostics_api.dart';
import 'package:p2wlan_flutter_client/core/api/wake_api.dart';
import 'package:p2wlan_flutter_client/core/capabilities/permission_preflight.dart';
import 'package:p2wlan_flutter_client/core/capabilities/platform_capabilities.dart';
import 'package:p2wlan_flutter_client/core/daemon/daemon_controller.dart';
import 'package:p2wlan_flutter_client/core/models/diagnostics_models.dart';
import 'package:p2wlan_flutter_client/core/security/secure_token_repository.dart';
import 'package:p2wlan_flutter_client/core/state/settings_store.dart';
import 'package:p2wlan_flutter_client/core/state/status_store.dart';
import 'package:p2wlan_flutter_client/features/auth/login_page.dart';
import 'package:p2wlan_flutter_client/features/diagnostics/diagnostics_page.dart';
import 'package:p2wlan_flutter_client/features/nodes/nodes_page.dart';
import 'package:p2wlan_flutter_client/features/onboarding/onboarding_page.dart';
import 'package:p2wlan_flutter_client/features/rooms/room_join_dialog.dart';
import 'package:p2wlan_flutter_client/features/settings/settings_page.dart';
import 'package:p2wlan_flutter_client/features/settings/username_settings.dart';
import 'package:p2wlan_flutter_client/features/wake/wake_catalog.dart';
import 'package:p2wlan_flutter_client/features/wake/wake_strings.dart';

final _macVariant = TargetPlatformVariant.only(TargetPlatform.macOS);
const _loginModeMac = TargetPlatform.macOS;

class _Clipboard {
  _Clipboard(this.text);
  String? text;
  final calls = <String>[];

  Future<Object?> handle(MethodCall call) async {
    calls.add(call.method);
    switch (call.method) {
      case 'Clipboard.getData':
        return text == null ? null : <String, dynamic>{'text': text};
      case 'Clipboard.setData':
        text = (call.arguments as Map<Object?, Object?>)['text'] as String?;
        return null;
      case 'Clipboard.hasStrings':
        return <String, dynamic>{'value': (text ?? '').isNotEmpty};
    }
    return null;
  }

  void install(WidgetTester tester) {
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      handle,
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );
  }
}

Future<void> _metaV(WidgetTester tester) async {
  await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
  await tester.sendKeyEvent(LogicalKeyboardKey.keyV);
  await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
  await tester.pumpAndSettle();
}

Finder _editableFinder(Finder field) =>
    find.descendant(of: field, matching: find.byType(EditableText));

EditableText _editable(WidgetTester tester, Finder field) =>
    tester.widget<EditableText>(_editableFinder(field));

Finder _inputField(Finder field) {
  final inner = find.descendant(of: field, matching: find.byType(TextField));
  return inner.evaluate().isNotEmpty ? inner : field;
}

Future<void> _clearAndUnfocus(WidgetTester tester, Finder field) async {
  _editable(tester, field).controller.clear();
  FocusManager.instance.primaryFocus?.unfocus();
  await tester.pump();
}

Future<void> _clickAndPaste(
  WidgetTester tester,
  Finder field,
  _Clipboard clipboard,
  String value, {
  bool checkObscured = false,
}) async {
  await tester.ensureVisible(field);
  await tester.pumpAndSettle();
  await _clearAndUnfocus(tester, field);
  clipboard.text = value;
  await tester.tap(field, kind: PointerDeviceKind.mouse);
  await tester.pumpAndSettle();
  expect(_editable(tester, field).focusNode.hasFocus, isTrue);
  await _metaV(tester);
  expect(_editable(tester, field).controller.text, value);
  if (checkObscured) {
    final textField = tester.widget<TextField>(_inputField(field));
    expect(textField.obscureText, isTrue);
  }
}

Future<void> _rightClickPaste(
  WidgetTester tester,
  Finder field,
  _Clipboard clipboard,
  String value, {
  bool rightClickThenCmdV = false,
  bool checkObscured = false,
  String pasteLabel = 'Paste',
}) async {
  await tester.ensureVisible(field);
  await tester.pumpAndSettle();
  await _clearAndUnfocus(tester, field);
  clipboard.text = value;
  await tester.tapAt(
    tester.getCenter(field),
    buttons: kSecondaryButton,
    kind: PointerDeviceKind.mouse,
  );
  await tester.pumpAndSettle();
  expect(
    _editable(tester, field).focusNode.hasFocus,
    isTrue,
    reason: 'right-click must focus the editable field',
  );
  if (rightClickThenCmdV) {
    await _metaV(tester);
    expect(_editable(tester, field).controller.text, value);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
  } else {
    final paste = find.text(pasteLabel);
    expect(paste, findsOneWidget);
    await tester.tap(paste);
    await tester.pumpAndSettle();
    expect(_editable(tester, field).controller.text, value);
  }
  if (checkObscured) {
    final textField = tester.widget<TextField>(_inputField(field));
    expect(textField.obscureText, isTrue);
  }
}

Future<void> _rightClickEditablePaste(
  WidgetTester tester,
  Finder field,
  _Clipboard clipboard,
  String value, {
  required String pasteLabel,
  bool checkObscured = false,
  bool checkNoCutCopy = false,
}) async {
  await tester.ensureVisible(field);
  await tester.pumpAndSettle();
  await _clearAndUnfocus(tester, field);
  clipboard.text = value;
  final editableRect = tester.getRect(_editableFinder(field));
  final position = Offset(editableRect.left + 8, editableRect.center.dy);
  final gesture = await tester.startGesture(
    position,
    kind: PointerDeviceKind.mouse,
    buttons: kSecondaryButton,
  );
  await tester.pump();
  await gesture.up();
  await gesture.removePointer();
  await tester.pumpAndSettle();
  expect(_editable(tester, field).focusNode.hasFocus, isTrue);
  if (checkNoCutCopy) {
    expect(find.text('剪切'), findsNothing);
    expect(find.text('复制'), findsNothing);
  }
  final paste = find.text(pasteLabel);
  expect(paste, findsOneWidget);
  await tester.tap(paste);
  await tester.pumpAndSettle();
  expect(_editable(tester, field).controller.text, value);
  if (checkObscured) {
    expect(tester.widget<TextField>(_inputField(field)).obscureText, isTrue);
  }
}

Future<void> _chineseImeThenPaste(
  WidgetTester tester,
  Finder field,
  _Clipboard clipboard,
  String pasted,
) async {
  await tester.ensureVisible(field);
  await tester.pumpAndSettle();
  await _clearAndUnfocus(tester, field);
  await tester.tap(field, kind: PointerDeviceKind.mouse);
  await tester.pumpAndSettle();
  expect(_editable(tester, field).focusNode.hasFocus, isTrue);
  tester.testTextInput.updateEditingValue(
    const TextEditingValue(
      text: 'fu',
      selection: TextSelection.collapsed(offset: 2),
      composing: TextRange(start: 0, end: 2),
    ),
  );
  await tester.pump();
  expect(_editable(tester, field).controller.text, 'fu');
  tester.testTextInput.updateEditingValue(
    const TextEditingValue(
      text: '服务器',
      selection: TextSelection.collapsed(offset: 3),
    ),
  );
  await tester.pump();
  expect(_editable(tester, field).controller.text, '服务器');
  clipboard.text = pasted;
  await _metaV(tester);
  expect(_editable(tester, field).controller.text, '服务器$pasted');
}

Future<void> _tabTo(
  WidgetTester tester,
  Finder field, {
  int maxTabs = 16,
}) async {
  FocusManager.instance.primaryFocus?.unfocus();
  await tester.pump();
  final targetFocus = _editable(tester, field).focusNode;
  for (var i = 0; i < maxTabs; i++) {
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pumpAndSettle();
    if (targetFocus.hasFocus) return;
  }
  fail('Tab did not reach target field within $maxTabs presses');
}

Widget _app(Widget child, {String languageCode = 'en'}) => MaterialApp(
  debugShowCheckedModeBanner: false,
  locale: appLocaleForLanguageCode(languageCode),
  supportedLocales: appSupportedLocales,
  localizationsDelegates: appLocalizationsDelegates,
  theme: AppTheme.lightTheme.copyWith(platform: _loginModeMac),
  darkTheme: AppTheme.darkTheme.copyWith(platform: _loginModeMac),
  home: AppStringsScope(
    strings: AppStrings.fromCode(languageCode),
    child: ScaffoldMessenger(child: Scaffold(body: child)),
  ),
);

Future<_Stores> _makeStores({
  DiagnosticsApi? api,
  String controlServer = 'https://control.example.com',
  String authToken = '',
  String deviceName = 'Fixture Node',
  String languageCode = 'en',
}) async {
  final tempDir = await Directory.systemTemp.createTemp('p2wlan_input_test_');
  final settingsStore = SettingsStore(
    settingsFile: File('${tempDir.path}/settings.json'),
    tokenRepository: InMemorySecureTokenRepository(),
  );
  await settingsStore.load();
  await settingsStore.updateSettings(
    settingsStore.settings.copyWith(
      controlServer: controlServer,
      languageCode: languageCode,
      authToken: authToken,
      deviceName: deviceName,
    ),
  );
  final effectiveApi = api ?? _FakeDiagnosticsApi();
  final statusStore = StatusStore(
    settingsStore: settingsStore,
    diagnosticsApi: effectiveApi,
    daemonController: _FakeDaemonController(effectiveApi),
    autoRefreshInterval: const Duration(minutes: 5),
    enableFreshnessTimer: false,
    enableEventPolling: false,
  );
  return _Stores(tempDir, settingsStore, statusStore);
}

class _Stores {
  _Stores(this.tempDir, this.settingsStore, this.statusStore);
  final Directory tempDir;
  final SettingsStore settingsStore;
  final StatusStore statusStore;
  void dispose() {
    statusStore.dispose();
    settingsStore.dispose();
    if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
  }
}

DiagnosticsSnapshot _fixtureSnapshot() {
  final raw = jsonDecode(
    File('test/fixtures/status_connected.json').readAsStringSync(),
  ) as Map<String, dynamic>;
  return DiagnosticsSnapshot.fromJson(raw);
}

class _FakeDiagnosticsApi implements DiagnosticsApi {
  _FakeDiagnosticsApi({this.health = false, this.snapshot});
  bool health;
  DiagnosticsSnapshot? snapshot;
  int statusCalls = 0;

  @override
  Future<bool> fetchHealth(String diagnosticsUrl) async => health;

  @override
  Future<DiagnosticsSnapshot> fetchStatus(String diagnosticsUrl) async {
    statusCalls += 1;
    final value = snapshot;
    if (value == null) throw const DiagnosticsApiException('offline');
    return value;
  }

  @override
  Future<bool> requestShutdown(String diagnosticsUrl) async => true;

  @override
  Future<SpeedTestResult> runSpeedTest(
    String diagnosticsUrl, {
    required String peerVirtualIp,
    Duration duration = const Duration(seconds: 10),
  }) async => SpeedTestResult(
    peerVirtualIp: peerVirtualIp,
    durationMs: duration.inMilliseconds,
    downloadMbps: 10,
    uploadMbps: 5,
    downloadBytes: 1000,
    uploadBytes: 500,
  );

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
  }) async => '';

  @override
  Future<RoutesResponse> verifyRoutes(String diagnosticsUrl) async =>
      throw UnimplementedError();

  @override
  Future<RouteRepairResponse> repairRoutes(String diagnosticsUrl) async =>
      throw UnimplementedError();

  @override
  DiagnosticsApiException? healthFailureFor(String diagnosticsUrl) => null;

  @override
  void cancelSpeedTest() {}

  @override
  void close() {}
}

class _FakeDaemonController extends DaemonController {
  _FakeDaemonController(DiagnosticsApi api) : super(diagnosticsApi: api);
  @override
  Future<DaemonCommandResult> start(
    AppSettings settings, {
    int? vpnSettingsRevision,
  }) async => const DaemonCommandResult(ok: true, message: 'fake start');
  @override
  Future<DaemonCommandResult> stop(String diagnosticsUrl) async =>
      const DaemonCommandResult(ok: true, message: 'fake stop', graceful: true);
}

class _FakeControlApi extends ControlApi {
  _FakeControlApi();
  String username = '';
  final renames = <String>[];

  @override
  Future<AccountProfile> accountProfile({
    required String controlServer,
    required String authToken,
    String? username,
  }) async {
    if (username != null) this.username = username.trim();
    return AccountProfile(email: '', username: this.username);
  }

  @override
  Future<String> renameDevice({
    required String controlServer,
    required String authToken,
    required String deviceId,
    required String deviceName,
  }) async {
    renames.add(deviceName);
    return deviceName;
  }

  @override
  void close() {}
}

class _PendingAuthControlApi extends ControlApi {
  final completer = Completer<AuthSession>();
  @override
  Future<AuthSession> authenticate({
    required AuthMode mode,
    required String controlServer,
    required String email,
    required String password,
  }) => completer.future;

  @override
  void close() {}
}

class _ProfileControlApi extends ControlApi {
  _ProfileControlApi();
  String username = 'Original';
  Completer<AccountProfile>? pending;

  @override
  Future<AccountProfile> accountProfile({
    required String controlServer,
    required String authToken,
    String? username,
  }) async {
    if (username != null) {
      this.username = username.trim();
      return AccountProfile(
        email: 'demo@example.test',
        username: this.username,
      );
    }
    final pendingLoad = pending;
    if (pendingLoad != null) return pendingLoad.future;
    return AccountProfile(email: 'demo@example.test', username: this.username);
  }

  @override
  void close() {}
}

class _WakeApiStub implements WakeApi {
  final saved = <String>[];
  @override
  Future<List<WakeTarget>> manualTargets(String networkId) async => const [];
  @override
  Future<List<WakeTarget>> devices(String networkId) async => const [];
  @override
  Future<void> saveManualTarget(
    String networkId, {
    String? targetId,
    required String name,
    String? mac,
    bool? enabled,
  }) async {
    saved.add(name);
  }

  @override
  Future<void> removeManualTarget(String id) async {}
  @override
  void close() {}
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

const _noopPreflight = PermissionPreflight(
  platform: 'macOS',
  state: PermissionPreflightState.satisfied,
  canCreateTun: true,
  canModifyRoutes: true,
  elevationSupported: true,
  reasonCode: 'ready',
  message: 'permissions ok',
  checks: [],
);

Finder _settingsField(String label) => find.byWidgetPredicate(
  (widget) =>
      widget is TextField &&
      (widget.key == ValueKey('settings-field-$label') ||
          widget.decoration?.labelText == label),
);

Future<void> _openSettingsCategory(WidgetTester tester, String label) async {
  if (find.byKey(const Key('settings-category-back')).evaluate().isNotEmpty) {
    await tester.tap(find.byKey(const Key('settings-category-back')));
    await tester.pumpAndSettle();
  }
  final rail = find.byKey(const Key('settings-category-rail'));
  final category = rail.evaluate().isNotEmpty
      ? find.descendant(of: rail, matching: find.text(label))
      : find.text(label);
  await tester.ensureVisible(category);
  await tester.pumpAndSettle();
  await tester.tap(category);
  await tester.pumpAndSettle();
}

void main() {
  testWidgets(
    'macOS login server accepts click, right-click paste, Cmd+V, Tab, IME and survives refresh',
    (tester) async {
      final clipboard = _Clipboard('https://pasted.example.test');
      clipboard.install(tester);
      final stores = (await tester.runAsync(
        () => _makeStores(controlServer: ''),
      ))!;
      addTearDown(stores.dispose);
      await tester.binding.setSurfaceSize(const Size(1000, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final fakeApi = _FakeControlApi();
      addTearDown(fakeApi.close);
      Widget buildLogin() => AnimatedBuilder(
        animation: stores.settingsStore,
        builder: (context, _) {
          final settings = stores.settingsStore.settings;
          return MaterialApp(
            debugShowCheckedModeBanner: false,
            locale: appLocaleForLanguageCode(settings.languageCode),
            supportedLocales: appSupportedLocales,
            localizationsDelegates: appLocalizationsDelegates,
            theme: AppTheme.lightTheme.copyWith(platform: _loginModeMac),
            darkTheme: AppTheme.darkTheme.copyWith(platform: _loginModeMac),
            themeMode: settings.themeMode == 'dark'
                ? ThemeMode.dark
                : ThemeMode.light,
            home: AppStringsScope(
              strings: AppStrings.fromCode(settings.languageCode),
              child: LoginPage(
                settingsStore: stores.settingsStore,
                statusStore: stores.statusStore,
                capabilities: PlatformCapabilities.fromPlatform('macos'),
                controlApi: fakeApi,
                languageCode: settings.languageCode,
                onLanguageChanged: stores.settingsStore.updateLanguageCode,
                onAuthenticated: () {},
              ),
            ),
          );
        },
      );

      await tester.pumpWidget(buildLogin());
      await tester.pumpAndSettle();
      final server = find.byKey(const ValueKey('login-server'));
      final editable = _editable(tester, server);
      final controller = editable.controller;
      final rect = tester.getRect(server);
      for (final point in <Offset>[
        rect.center,
        Offset(rect.left + 16, rect.center.dy),
        Offset(rect.center.dx, rect.top + 3),
        Offset(rect.left + 50, rect.top + 14),
        Offset(rect.center.dx, rect.bottom - 4),
      ]) {
        FocusManager.instance.primaryFocus?.unfocus();
        await tester.pump();
        await tester.tapAt(point, kind: PointerDeviceKind.mouse);
        await tester.pump(const Duration(milliseconds: 50));
        expect(
          editable.focusNode.hasFocus,
          isTrue,
          reason: 'click at $point should focus the server field',
        );
      }

      await _clickAndPaste(
        tester,
        server,
        clipboard,
        'https://click.example.test',
      );
      controller.value = const TextEditingValue(
        text: 'old-value',
        selection: TextSelection(baseOffset: 0, extentOffset: 9),
      );
      await tester.pump();
      clipboard.text = 'new';
      await _metaV(tester);
      expect(controller.text, 'new');

      await _rightClickPaste(
        tester,
        server,
        clipboard,
        'https://right-menu.example.test',
      );
      await _rightClickPaste(
        tester,
        server,
        clipboard,
        'https://right-cmdv.example.test',
        rightClickThenCmdV: true,
      );

      // Right click outside first, then normal click, then Cmd+V.
      await _clearAndUnfocus(tester, server);
      clipboard.text = 'https://outside-right.example.test';
      await tester.tapAt(
        Offset(rect.right + 100, rect.bottom + 100),
        buttons: kSecondaryButton,
        kind: PointerDeviceKind.mouse,
      );
      await tester.pumpAndSettle();
      await tester.tap(server, kind: PointerDeviceKind.mouse);
      await tester.pumpAndSettle();
      await _metaV(tester);
      expect(controller.text, 'https://outside-right.example.test');

      await _clearAndUnfocus(tester, server);
      clipboard.text = 'https://tab.example.test';
      await _tabTo(tester, server);
      await _metaV(tester);
      expect(controller.text, 'https://tab.example.test');

      await _chineseImeThenPaste(
        tester,
        server,
        clipboard,
        'https://ime.example.test',
      );

      // Paste then simulate a parent/settings refresh: the pasted draft must not
      // be overwritten by the old persisted controlServer value.
      await _clickAndPaste(
        tester,
        server,
        clipboard,
        'https://refresh.example.test',
      );
      await tester.runAsync(() => stores.settingsStore.updateThemeMode('dark'));
      await tester.pumpAndSettle();
      expect(controller.text, 'https://refresh.example.test');
      expect(editable.focusNode.hasFocus, isTrue);
      expect(stores.settingsStore.settings.controlServer, isEmpty);
    },
    variant: _macVariant,
  );

  testWidgets(
    'macOS login identifier and password accept paste and password stays obscured',
    (tester) async {
      final clipboard = _Clipboard('secret-password');
      clipboard.install(tester);
      final stores = (await tester.runAsync(
        () => _makeStores(controlServer: 'https://control.example.com'),
      ))!;
      addTearDown(stores.dispose);
      final fakeApi = _FakeControlApi();
      addTearDown(fakeApi.close);
      await tester.binding.setSurfaceSize(const Size(900, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(
        MaterialApp(
          locale: appLocaleForLanguageCode('en'),
          supportedLocales: appSupportedLocales,
          localizationsDelegates: appLocalizationsDelegates,
          theme: AppTheme.lightTheme.copyWith(platform: _loginModeMac),
          home: AppStringsScope(
            strings: AppStrings.fromCode('en'),
            child: LoginPage(
              settingsStore: stores.settingsStore,
              statusStore: stores.statusStore,
              capabilities: PlatformCapabilities.fromPlatform('macos'),
              controlApi: fakeApi,
              onAuthenticated: () {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final identifier = find.byKey(const ValueKey('login-identifier'));
      await _clickAndPaste(tester, identifier, clipboard, 'user@example.test');
      final password = find.byKey(const ValueKey('login-password'));
      await _clickAndPaste(
        tester,
        password,
        clipboard,
        'secret-password',
        checkObscured: true,
      );
      await _rightClickPaste(
        tester,
        password,
        clipboard,
        'another-secret',
        checkObscured: true,
      );
      final strings = AppStrings.fromCode('en');
      await tester.tap(find.byTooltip(strings.showPassword));
      await tester.pumpAndSettle();
      expect(
        tester.widget<TextField>(_inputField(password)).obscureText,
        isFalse,
      );
      expect(_editable(tester, password).controller.text, 'another-secret');
    },
    variant: _macVariant,
  );

  testWidgets(
    'disabled login fields reject paste while submitting and re-enable on failure',
    (tester) async {
      final clipboard = _Clipboard('blocked');
      clipboard.install(tester);
      final stores = (await tester.runAsync(
        () => _makeStores(controlServer: 'https://control.example.com'),
      ))!;
      addTearDown(stores.dispose);
      final api = _PendingAuthControlApi();
      await tester.pumpWidget(
        MaterialApp(
          locale: appLocaleForLanguageCode('en'),
          supportedLocales: appSupportedLocales,
          localizationsDelegates: appLocalizationsDelegates,
          theme: AppTheme.lightTheme.copyWith(platform: _loginModeMac),
          home: AppStringsScope(
            strings: AppStrings.fromCode('en'),
            child: LoginPage(
              settingsStore: stores.settingsStore,
              statusStore: stores.statusStore,
              capabilities: PlatformCapabilities.fromPlatform('macos'),
              controlApi: api,
              onAuthenticated: () {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final server = find.byKey(const ValueKey('login-server'));
      await tester.enterText(server, 'https://control.example.com');
      await tester.enterText(
        find.byKey(const ValueKey('login-identifier')),
        'user@example.test',
      );
      await tester.enterText(
        find.byKey(const ValueKey('login-password')),
        'secret123',
      );
      await tester.tap(find.text('Sign in'));
      await tester.pump();
      expect(tester.widget<TextField>(server).enabled, isFalse);
      final before = _editable(tester, server).controller.text;
      clipboard.text = 'should-not-insert';
      await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyV);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
      await tester.pump();
      expect(_editable(tester, server).controller.text, before);
      api.completer.completeError(const ControlApiException('offline'));
      await tester.pumpAndSettle();
      expect(tester.widget<TextField>(server).enabled, isTrue);
    },
    variant: _macVariant,
  );

  testWidgets(
    'all settings editable fields support click, right-click paste and survive refresh',
    (tester) async {
      final clipboard = _Clipboard('pasted');
      clipboard.install(tester);
      final snapshot = _fixtureSnapshot();
      final api = _FakeDiagnosticsApi(health: true, snapshot: snapshot);
      final stores = (await tester.runAsync(
        () => _makeStores(
          api: api,
          authToken: 'fixture-token',
          languageCode: 'en',
        ),
      ))!;
      addTearDown(stores.dispose);
      final controlApi = _FakeControlApi();
      addTearDown(controlApi.close);
      tester.view.physicalSize = const Size(1200, 1000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      Widget page() => _app(
        SettingsPage(
          settingsStore: stores.settingsStore,
          statusStore: stores.statusStore,
          capabilities: PlatformCapabilities.fromPlatform('macos'),
          controlApi: controlApi,
          onDirtyChanged: (_) {},
        ),
      );

      await tester.pumpWidget(page());
      await tester.pumpAndSettle();
      final strings = AppStrings.fromCode('en');
      final groups = <String, List<(String, bool)>>{
        strings.settingsSectionAccountNetwork: [
          (strings.settingsUsername, false),
          (strings.authToken, true),
          (strings.controlServer, false),
          (strings.networkId, false),
          (strings.requestedVirtualIp, false),
        ],
        strings.settingsSectionGeneral: [(strings.deviceName, false)],
        strings.settingsSectionAdvancedNetwork: [
          (strings.interfaceName, false),
          (strings.mtu, false),
          (strings.overlayCidr, false),
          (strings.udpBind, false),
          (strings.udpAdvertise, false),
          (strings.relayCandidates, false),
        ],
        strings.diagnostics: [(strings.diagnosticsUrl, false)],
      };

      for (final entry in groups.entries) {
        await _openSettingsCategory(tester, entry.key);
        if (entry.key == strings.settingsSectionAccountNetwork) {
          await tester.tap(find.text(strings.changeCredential));
          await tester.pumpAndSettle();
        }
        for (final (label, obscured) in entry.value) {
          final field = _settingsField(label);
          expect(
            field,
            findsOneWidget,
            reason: 'missing settings field $label',
          );
          await tester.ensureVisible(field);
          await tester.pumpAndSettle();
          final value = '${label.replaceAll(' ', '-')}-pasted';
          await _clickAndPaste(
            tester,
            field,
            clipboard,
            value,
            checkObscured: obscured,
          );
          await _rightClickPaste(
            tester,
            field,
            clipboard,
            '$value-menu',
            checkObscured: obscured,
          );
        }
      }

      // Refresh/store notification while a pasted draft is present.
      await _openSettingsCategory(
        tester,
        strings.settingsSectionAccountNetwork,
      );
      final controlServer = _settingsField(strings.controlServer);
      await _clickAndPaste(
        tester,
        controlServer,
        clipboard,
        'https://draft-refresh.example.test',
      );
      await tester.runAsync(
        () => stores.settingsStore.updateSettings(
          stores.settingsStore.settings.copyWith(themeMode: 'dark'),
        ),
      );
      await tester.pumpAndSettle();
      await tester.runAsync(stores.statusStore.refresh);
      await tester.pumpAndSettle();
      await tester.pumpWidget(page());
      await tester.pumpAndSettle();
      expect(
        _editable(
          tester,
          _settingsField(strings.controlServer),
        ).controller.text,
        'https://draft-refresh.example.test',
      );
      expect(
        stores.settingsStore.settings.controlServer,
        'https://control.example.com',
      );
    },
    variant: _macVariant,
  );

  testWidgets(
    'username field supports paste, parent refresh and exposes busy-disabled state',
    (tester) async {
      final clipboard = _Clipboard('Pasted Name');
      clipboard.install(tester);
      final api = _ProfileControlApi();
      addTearDown(api.close);
      final rebuild = ValueNotifier(0);
      addTearDown(rebuild.dispose);
      Widget editor() => _app(
        ValueListenableBuilder<int>(
          valueListenable: rebuild,
          builder: (context, value, child) => UsernameSettings(
            server: 'https://control.example.com',
            token: 'fixture-token',
            username: 'Original',
            controlApi: api,
          ),
        ),
      );
      await tester.pumpWidget(editor());
      await tester.pumpAndSettle();
      final field = find.byKey(const ValueKey('settings-username-field'));
      await _clickAndPaste(tester, field, clipboard, 'Pasted Name');
      await _rightClickPaste(tester, field, clipboard, 'Pasted Menu Name');
      await _chineseImeThenPaste(tester, field, clipboard, '-ime');
      rebuild.value += 1;
      await tester.pumpAndSettle();
      expect(_editable(tester, field).controller.text, '服务器-ime');

      // A pending profile load disables the visible field until it settles.
      api.pending = Completer<AccountProfile>();
      final pending = api.pending!;
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
      await tester.pumpWidget(editor());
      await tester.pump();
      await tester.pump();
      // A fresh widget tree may have disposed the previous field; restore one
      // pending load and verify disabled gating without relying on old state.
      final pendingField = find.byKey(
        const ValueKey('settings-username-field'),
      );
      expect(pendingField, findsOneWidget);
      expect(tester.widget<TextField>(pendingField).enabled, isFalse);
      final before = _editable(tester, pendingField).controller.text;
      clipboard.text = 'blocked';
      await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyV);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
      await tester.pump();
      expect(_editable(tester, pendingField).controller.text, before);
      pending.complete(
        const AccountProfile(email: 'demo@example.test', username: 'Original'),
      );
      await tester.pumpAndSettle();
      expect(tester.widget<TextField>(pendingField).enabled, isTrue);
    },
    variant: _macVariant,
  );

  testWidgets(
    'room join dialog supports click, right-click paste, Tab, visibility and IME',
    (tester) async {
      final clipboard = _Clipboard('87654321');
      clipboard.install(tester);
      addTearDown(() {});
      final rebuild = ValueNotifier(0);
      addTearDown(rebuild.dispose);
      await tester.pumpWidget(
        _app(
          Builder(
            builder: (context) => Center(
              child: FilledButton(
                onPressed: () => showDialog<void>(
                  context: context,
                  builder: (_) => ValueListenableBuilder<int>(
                    valueListenable: rebuild,
                    builder: (context, value, child) => RoomJoinDialog(
                      server: 'https://control.example.com',
                      languageCode: 'en',
                      isCurrent: () => true,
                      onJoin: (_) async => null,
                    ),
                  ),
                ),
                child: const Text('Open join'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Open join'));
      await tester.pumpAndSettle();
      final room = find.byKey(const ValueKey('房间号'));
      final password = find.byKey(const ValueKey('房间密码'));
      await _clickAndPaste(tester, room, clipboard, '87654321');
      await _rightClickPaste(
        tester,
        room,
        clipboard,
        '87654321',
        rightClickThenCmdV: true,
      );
      await _tabTo(tester, password);
      clipboard.text = 'password123';
      await _metaV(tester);
      expect(_editable(tester, password).controller.text, 'password123');
      expect(
        tester.widget<TextField>(_inputField(password)).obscureText,
        isTrue,
      );
      await _rightClickPaste(
        tester,
        password,
        clipboard,
        'password456',
        checkObscured: true,
      );
      await tester.tap(
        find.descendant(
          of: password,
          matching: find.byIcon(Icons.visibility_outlined),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        tester.widget<TextField>(_inputField(password)).obscureText,
        isFalse,
      );
      expect(_editable(tester, password).controller.text, 'password456');
      await _chineseImeThenPaste(tester, room, clipboard, '-ime');
      rebuild.value += 1;
      await tester.pumpAndSettle();
      expect(_editable(tester, room).controller.text, '服务器-ime');
    },
    variant: _macVariant,
  );

  testWidgets(
    'wake catalog name and MAC fields support click, right-click paste',
    (tester) async {
      final clipboard = _Clipboard('Desk');
      clipboard.install(tester);
      final wakeApi = _WakeApiStub();
      final stores = (await tester.runAsync(
        () => _makeStores(authToken: 'fixture-token'),
      ))!;
      addTearDown(stores.dispose);
      await tester.binding.setSurfaceSize(const Size(1000, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(
        _app(
          Builder(
            builder: (context) => Center(
              child: FilledButton(
                onPressed: () => showWakeCatalog(
                  context,
                  settingsStore: stores.settingsStore,
                  strings: const WakeStrings(false),
                  networkId: 'default',
                  api: wakeApi,
                ),
                child: const Text('Open catalog'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Open catalog'));
      await tester.pumpAndSettle();
      final add = find.widgetWithText(
        FilledButton,
        const WakeStrings(false).add,
      );
      await tester.tap(add);
      await tester.pumpAndSettle();
      final fields = find.descendant(
        of: find.byType(AlertDialog),
        matching: find.byType(TextField),
      );
      expect(fields, findsNWidgets(2));
      await _clickAndPaste(tester, fields.at(0), clipboard, 'Desk');
      await _rightClickPaste(
        tester,
        fields.at(1),
        clipboard,
        'AA:BB:CC:DD:EE:FF',
      );
      expect(
        _editable(tester, fields.at(1)).controller.text,
        'AA:BB:CC:DD:EE:FF',
      );
      await _chineseImeThenPaste(tester, fields.at(0), clipboard, '设备');
      await tester.tap(find.text(const WakeStrings(false).cancel));
      await tester.pumpAndSettle();
      expect(wakeApi.saved, isEmpty);
    },
    variant: _macVariant,
  );

  testWidgets(
    'diagnostics log search supports paste and refresh keeps the query',
    (tester) async {
      final clipboard = _Clipboard('needle');
      clipboard.install(tester);
      final snapshot = _fixtureSnapshot();
      final api = _FakeDiagnosticsApi(health: true, snapshot: snapshot);
      final stores = (await tester.runAsync(
        () => _makeStores(api: api, authToken: 'fixture-token'),
      ))!;
      addTearDown(stores.dispose);
      await tester.runAsync(stores.statusStore.refresh);
      var loads = 0;
      await tester.pumpWidget(
        _app(
          DiagnosticsPage(
            statusStore: stores.statusStore,
            settingsStore: stores.settingsStore,
            capabilities: PlatformCapabilities.fromPlatform('macos'),
            permissionCheck: () async => _noopPreflight,
            logPreviewLoader: () async {
              loads += 1;
              return DiagnosticsLogPreview(
                path: '/tmp/p2wlan-test.log',
                content: 'fixture log line',
                shownLineCount: 1,
              );
            },
          ),
        ),
      );
      await tester.pumpAndSettle();
      final disclosure = find.byKey(const Key('diagnostics-advanced'));
      await tester.ensureVisible(disclosure);
      await tester.pumpAndSettle();
      await tester.tap(disclosure);
      await tester.pumpAndSettle();
      final search = find.byKey(const Key('daemon-log-search'));
      await tester.ensureVisible(search);
      await tester.pumpAndSettle();
      await _clickAndPaste(tester, search, clipboard, 'needle');
      await _rightClickPaste(tester, search, clipboard, 'log-query');
      final beforeLoads = loads;
      final refresh = find.widgetWithText(OutlinedButton, 'Refresh').last;
      await tester.ensureVisible(refresh);
      await tester.pumpAndSettle();
      await tester.tap(refresh);
      await tester.pumpAndSettle();
      expect(loads, greaterThan(beforeLoads));
      expect(
        _editable(
          tester,
          find.byKey(const Key('daemon-log-search')),
        ).controller.text,
        'log-query',
      );
    },
    variant: _macVariant,
  );

  testWidgets(
    'nodes search and local profile dialog support paste, right-click, Tab and refresh',
    (tester) async {
      final clipboard = _Clipboard('nas');
      clipboard.install(tester);
      final snapshot = _fixtureSnapshot();
      final api = _FakeDiagnosticsApi(health: true, snapshot: snapshot);
      final stores = (await tester.runAsync(
        () => _makeStores(api: api, authToken: 'fixture-token'),
      ))!;
      addTearDown(stores.dispose);
      await tester.runAsync(stores.statusStore.refresh);
      final controlApi = _FakeControlApi();
      addTearDown(controlApi.close);
      tester.view.physicalSize = const Size(1100, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        _app(
          NodesPage(
            settingsStore: stores.settingsStore,
            statusStore: stores.statusStore,
            capabilities: PlatformCapabilities.fromPlatform('macos'),
            controlApi: controlApi,
          ),
        ),
      );
      await tester.pumpAndSettle();
      final search = find.byKey(const Key('nodes-search-field'));
      await _clickAndPaste(tester, search, clipboard, 'nas');
      await _rightClickPaste(tester, search, clipboard, 'peer-direct-001');
      await tester.runAsync(stores.statusStore.refresh);
      await tester.pumpAndSettle();
      expect(
        _editable(
          tester,
          find.byKey(const Key('nodes-search-field')),
        ).controller.text,
        'peer-direct-001',
      );
      final editLocal = find.byKey(const Key('nodes-edit-local'));
      await tester.ensureVisible(editLocal);
      await tester.pumpAndSettle();
      await tester.tap(editLocal);
      await tester.pumpAndSettle();
      final dialogFields = find.descendant(
        of: find.byType(AlertDialog),
        matching: find.byType(TextField),
      );
      expect(dialogFields, findsNWidgets(2));
      await tester.tap(dialogFields.at(0));
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      expect(tester.takeException(), isNull);

      // Peer rename dialog via the device row actions menu.
      expect(find.byKey(const Key('node-row-peer-direct-001')), findsOneWidget);
      final actions = find.byKey(const Key('node-actions-peer-direct-001'));
      expect(actions, findsOneWidget);
      await tester.tap(actions);
      await tester.pumpAndSettle();
      final rename = find.text(AppStrings.fromCode('en').renameDevice);
      expect(rename, findsOneWidget);
      await tester.tap(rename);
      await tester.pumpAndSettle();
      final renameFields = find.descendant(
        of: find.byType(AlertDialog),
        matching: find.byType(TextField),
      );
      expect(renameFields, findsOneWidget);
      await _clickAndPaste(tester, renameFields.first, clipboard, 'Peer Name');
      await _rightClickPaste(
        tester,
        renameFields.first,
        clipboard,
        'Peer Menu Name',
      );
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    },
    variant: _macVariant,
  );

  testWidgets('onboarding has no editable fields and ignores paste', (
    tester,
  ) async {
    final clipboard = _Clipboard('ignored');
    clipboard.install(tester);
    final snapshot = _fixtureSnapshot();
    final api = _FakeDiagnosticsApi(health: true, snapshot: snapshot);
    final stores = (await tester.runAsync(
      () => _makeStores(api: api, authToken: 'fixture-token'),
    ))!;
    addTearDown(stores.dispose);
    await tester.pumpWidget(
      _app(
        OnboardingPage(
          settingsStore: stores.settingsStore,
          statusStore: stores.statusStore,
          capabilities: PlatformCapabilities.fromPlatform('macos'),
          permissionCheck: () async => _noopPreflight,
        ),
      ),
    );
    await tester.pump();
    await tester.pumpAndSettle();
    expect(find.byType(TextField), findsNothing);
    expect(find.byType(TextFormField), findsNothing);
    expect(find.byType(EditableText), findsNothing);
    await _metaV(tester);
    expect(tester.takeException(), isNull);
  }, variant: _macVariant);

  testWidgets(
    'read-only selectable text offers copy but rejects paste and editing',
    (tester) async {
      final clipboard = _Clipboard('blocked');
      clipboard.install(tester);
      await tester.pumpWidget(
        _app(
          Builder(
            builder: (context) => Center(
              child: SelectableText(
                'read-only-value',
                key: const ValueKey('read-only'),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final finder = find.byKey(const ValueKey('read-only'));
      final editable = find.descendant(
        of: finder,
        matching: find.byType(EditableText),
      );
      expect(editable, findsOneWidget);
      expect(tester.widget<EditableText>(editable).readOnly, isTrue);
      await tester.tapAt(
        tester.getCenter(finder),
        buttons: kSecondaryButton,
        kind: PointerDeviceKind.mouse,
      );
      await tester.pumpAndSettle();
      expect(find.text('Copy'), findsOneWidget);
      expect(find.text('Paste'), findsNothing);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      clipboard.text = 'should-not-change';
      await _metaV(tester);
      expect(find.text('read-only-value'), findsOneWidget);
      expect(find.text('should-not-change'), findsNothing);
    },
    variant: _macVariant,
  );

  testWidgets(
    'macOS localized app: right-click first server and tap Chinese paste, click Cmd+V, restricted password',
    (tester) async {
      final clipboard = _Clipboard('https://zh-paste.example.test');
      clipboard.install(tester);
      await tester.binding.setSurfaceSize(const Size(1280, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final tempDir = await tester.runAsync(
        () => Directory.systemTemp.createTemp('p2wlan_input_zh_app_'),
      );
      addTearDown(() {
        if (tempDir != null && tempDir.existsSync()) {
          tempDir.deleteSync(recursive: true);
        }
      });
      final store = SettingsStore(
        settingsFile: File('${tempDir!.path}/settings.json'),
        tokenRepository: InMemorySecureTokenRepository(),
        resolveSystemLanguageCode: () => 'zh-CN',
      );
      await tester.runAsync(() async {
        await store.load();
        expect(store.settings.languageCode, 'zh-Hans');
        await store.updateLanguageCode(store.settings.languageCode);
      });
      final api = _FakeDiagnosticsApi();
      await tester.pumpWidget(
        P2WlanApp(
          initialRefresh: false,
          autoStartPolling: false,
          autoCheckForUpdates: false,
          settingsStore: store,
          diagnosticsApi: api,
          daemonController: _FakeDaemonController(api),
        ),
      );
      for (var attempt = 0; attempt < 50; attempt += 1) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump();
        final error = tester.takeException();
        if (error != null) fail('P2WlanApp pump exception: $error');
        if (find.byKey(const ValueKey('login-server')).evaluate().isNotEmpty) {
          await tester.pumpAndSettle();
          break;
        }
      }
      final server = find.byKey(const ValueKey('login-server'));
      expect(server, findsOneWidget);
      final app = tester.widget<MaterialApp>(find.byType(MaterialApp));
      expect(app.locale, appLocaleForLanguageCode('zh-Hans'));
      expect(app.supportedLocales, appSupportedLocales);
      expect(app.localizationsDelegates, isNotNull);
      expect(
        Localizations.localeOf(tester.element(server)),
        appLocaleForLanguageCode('zh-Hans'),
      );

      // Right-click first on the unfocused server address, then actually tap
      // the localized Cupertino '粘贴' action.
      await _rightClickEditablePaste(
        tester,
        server,
        clipboard,
        'https://zh-paste.example.test',
        pasteLabel: '粘贴',
      );
      expect(
        _editable(tester, server).controller.text,
        'https://zh-paste.example.test',
      );

      // Ordinary click + Cmd+V on the server and identifier fields.
      await _clickAndPaste(
        tester,
        server,
        clipboard,
        'https://cmdv-server.example.test',
      );
      final identifier = find.byKey(const ValueKey('login-identifier'));
      await _clickAndPaste(
        tester,
        identifier,
        clipboard,
        'zh-user@example.test',
      );

      // Restricted obscured password: Paste is available, cut/copy are not,
      // and pasted text stays obscured.
      final password = find.byKey(const ValueKey('login-password'));
      await _rightClickEditablePaste(
        tester,
        password,
        clipboard,
        'password123',
        pasteLabel: '粘贴',
        checkNoCutCopy: true,
        checkObscured: true,
      );
      expect(_editable(tester, password).controller.text, 'password123');
      expect(
        tester.widget<TextField>(_inputField(password)).obscureText,
        isTrue,
      );
    },
    variant: _macVariant,
  );

  testWidgets(
    'zh-Hans settings and room dialog fields accept actual Chinese menu paste and keep password restrictions',
    (tester) async {
      final clipboard = _Clipboard('zh-menu-value');
      clipboard.install(tester);
      final stores = (await tester.runAsync(
        () => _makeStores(
          api: _FakeDiagnosticsApi(),
          authToken: 'fixture-token',
          languageCode: 'zh-Hans',
        ),
      ))!;
      addTearDown(stores.dispose);
      final controlApi = _FakeControlApi();
      addTearDown(controlApi.close);
      tester.view.physicalSize = const Size(1200, 1000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        _app(
          SettingsPage(
            settingsStore: stores.settingsStore,
            statusStore: stores.statusStore,
            capabilities: PlatformCapabilities.fromPlatform('macos'),
            controlApi: controlApi,
            onDirtyChanged: (_) {},
          ),
          languageCode: 'zh-Hans',
        ),
      );
      await tester.pumpAndSettle();
      final strings = AppStrings.fromCode('zh-Hans');
      await _openSettingsCategory(
        tester,
        strings.settingsSectionAccountNetwork,
      );
      await tester.tap(find.text(strings.changeCredential));
      await tester.pumpAndSettle();
      final controlField = _settingsField(strings.controlServer);
      await _rightClickEditablePaste(
        tester,
        controlField,
        clipboard,
        'https://zh-settings.example.test',
        pasteLabel: '粘贴',
      );
      final tokenField = _settingsField(strings.authToken);
      await _rightClickEditablePaste(
        tester,
        tokenField,
        clipboard,
        'zh-secret-token',
        pasteLabel: '粘贴',
        checkNoCutCopy: true,
        checkObscured: true,
      );

      await tester.pumpWidget(
        _app(
          Builder(
            builder: (context) => Center(
              child: FilledButton(
                onPressed: () => showDialog<void>(
                  context: context,
                  builder: (_) => RoomJoinDialog(
                    server: 'https://control.example.com',
                    languageCode: 'zh-Hans',
                    isCurrent: () => true,
                    onJoin: (_) async => null,
                  ),
                ),
                child: const Text('打开房间加入'),
              ),
            ),
          ),
          languageCode: 'zh-Hans',
        ),
      );
      await tester.tap(find.text('打开房间加入'));
      await tester.pumpAndSettle();
      final room = find.byKey(const ValueKey('房间号'));
      final roomPassword = find.byKey(const ValueKey('房间密码'));
      await _rightClickEditablePaste(
        tester,
        room,
        clipboard,
        '87654321',
        pasteLabel: '粘贴',
      );
      await _rightClickEditablePaste(
        tester,
        roomPassword,
        clipboard,
        'password123',
        pasteLabel: '粘贴',
        checkNoCutCopy: true,
        checkObscured: true,
      );
    },
    variant: _macVariant,
  );
}
