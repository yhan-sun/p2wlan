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
import 'package:p2wlan_flutter_client/core/api/diagnostics_api.dart';
import 'package:p2wlan_flutter_client/core/capabilities/permission_preflight.dart';
import 'package:p2wlan_flutter_client/core/capabilities/platform_capabilities.dart';
import 'package:p2wlan_flutter_client/core/daemon/daemon_controller.dart';
import 'package:p2wlan_flutter_client/core/models/diagnostics_models.dart';
import 'package:p2wlan_flutter_client/core/security/secure_token_repository.dart';
import 'package:p2wlan_flutter_client/core/state/settings_store.dart';
import 'package:p2wlan_flutter_client/core/state/status_store.dart';
import 'package:p2wlan_flutter_client/core/update/update_models.dart';
import 'package:p2wlan_flutter_client/features/auth/login_page.dart';
import 'package:p2wlan_flutter_client/features/onboarding/onboarding_page.dart';
import 'package:p2wlan_flutter_client/features/rooms/room_join_dialog.dart';
import 'package:p2wlan_flutter_client/features/update/update_banner.dart';
import 'package:p2wlan_flutter_client/features/update/update_prompt.dart';

const _rootKey = ValueKey('focus-d-root');

String? _outOverride;
String? _outDir() {
  final override = _outOverride;
  if (override != null && override.trim().isNotEmpty) return override.trim();
  final env = Platform.environment['P2WLAN_FOCUS_D_DIR'];
  if (env == null || env.trim().isEmpty) return null;
  return env.trim();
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
    'Noto Sans SC',
    'Noto Sans TC',
    'Noto Sans JP',
    'Noto Sans KR',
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
    'Hiragino Sans GB',
    'WenQuanYi Micro Hei',
    'Arial',
    'sans-serif',
  ]) {
    await register(family, cjk);
  }
}

class _OfflineDiagnosticsApi implements DiagnosticsApi {
  @override
  void cancelSpeedTest() {}
  @override
  DiagnosticsApiException? healthFailureFor(String diagnosticsUrl) => null;
  @override
  Future<bool> fetchHealth(String diagnosticsUrl) async => false;
  @override
  Future<DiagnosticsSnapshot> fetchStatus(String diagnosticsUrl) async =>
      throw const DiagnosticsApiException('offline');
  @override
  Future<bool> requestShutdown(String diagnosticsUrl) async => false;
  @override
  Future<SpeedTestResult> runSpeedTest(
    String diagnosticsUrl, {
    required String peerVirtualIp,
    Duration duration = const Duration(seconds: 10),
  }) async => throw const DiagnosticsApiException('offline');
  @override
  Future<EventsResponse> fetchEvents(
    String diagnosticsUrl, {
    int since = 0,
    int? processId,
    Duration timeout = const Duration(seconds: 30),
  }) async => throw const DiagnosticsApiException('offline');
  @override
  Future<PeersPageResponse> fetchPeers(
    String diagnosticsUrl, {
    String? cursor,
    int limit = 100,
  }) async => throw const DiagnosticsApiException('offline');
  @override
  Future<String> fetchLogTail(
    String diagnosticsUrl, {
    int lines = 120,
    int maxBytes = 262144,
  }) async => throw const DiagnosticsApiException('offline');
  @override
  Future<RoutesResponse> verifyRoutes(String diagnosticsUrl) async =>
      throw const DiagnosticsApiException('offline');
  @override
  Future<RouteRepairResponse> repairRoutes(String diagnosticsUrl) async =>
      throw const DiagnosticsApiException('offline');
  @override
  void close() {}
}

class _FakeDaemonController extends DaemonController {
  _FakeDaemonController(DiagnosticsApi api) : super(diagnosticsApi: api);
  @override
  Future<DaemonCommandResult> start(
    AppSettings settings, {
    int? vpnSettingsRevision,
  }) async => const DaemonCommandResult(ok: true, message: 'fixture');
  @override
  Future<DaemonCommandResult> stop(String diagnosticsUrl) async =>
      const DaemonCommandResult(ok: true, message: 'fixture', graceful: true);
}

class _Stores {
  _Stores(this.dir, this.settingsStore, this.statusStore);
  final Directory dir;
  final SettingsStore settingsStore;
  final StatusStore statusStore;
  void dispose() {
    statusStore.dispose();
    settingsStore.dispose();
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  }
}

Future<_Stores> _makeStores(
  WidgetTester tester, {
  String language = 'zh-Hans',
  bool authenticated = false,
}) async {
  final result = await tester.runAsync(() async {
    final dir = Directory.systemTemp.createTempSync('p2wlan-focus-d-');
    final settingsStore = SettingsStore(
      settingsFile: File('${dir.path}/settings.json'),
      tokenRepository: InMemorySecureTokenRepository(),
    );
    await settingsStore.load();
    await settingsStore.updateSettings(
      AppSettings(
        controlServer: 'https://control.example.com',
        authToken: authenticated
            ? 'a.eyJ1c2VyX2lkIjoiY3VycmVudC11c2VyIn0.b'
            : '',
        languageCode: language,
        onboardingCompleted: false,
        deviceName: 'Focus fixture device',
      ),
    );
    final api = _OfflineDiagnosticsApi();
    final statusStore = StatusStore(
      settingsStore: settingsStore,
      diagnosticsApi: api,
      daemonController: _FakeDaemonController(api),
    );
    return _Stores(dir, settingsStore, statusStore);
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
  String theme = 'light',
}) async {
  await tester.pump();
  final exception = tester.takeException();
  expect(exception, isNull, reason: name);
  final dir = _outDir();
  if (dir == null) return;
  final boundary = tester.renderObject<RenderRepaintBoundary>(
    find.byKey(_rootKey),
  );
  final image = await tester.runAsync(() => boundary.toImage(pixelRatio: 2));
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
    'theme': theme,
    'logical_size':
        '${logicalSize.width.toInt()}x${logicalSize.height.toInt()}',
    'bytes': pixels.length,
    'sha256': sha256.convert(pixels).toString(),
  });
}

Widget _host(
  _Stores stores, {
  required bool dark,
  required Widget child,
  required Size logicalSize,
  double textScale = 1,
  String language = 'zh-Hans',
  bool reduceMotion = false,
  TargetPlatform platform = TargetPlatform.macOS,
}) => RepaintBoundary(
  key: _rootKey,
  child: MaterialApp(
    debugShowCheckedModeBanner: false,
    locale: appLocaleForLanguageCode(language),
    supportedLocales: appSupportedLocales,
    localizationsDelegates: appLocalizationsDelegates,
    theme: AppTheme.lightThemeFor(
      language,
      operatingSystem: 'macos',
    ).copyWith(platform: platform),
    darkTheme: AppTheme.darkThemeFor(
      language,
      operatingSystem: 'macos',
    ).copyWith(platform: platform),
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
    home: child,
  ),
);

Finder _loginIconButton(IconData icon) =>
    find.ancestor(of: find.byIcon(icon), matching: find.byType(IconButton));

Future<void> _captureLogin(WidgetTester tester) async {
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  debugDisableShadows = false;
  try {
    for (final theme in ['light', 'dark']) {
      final dark = theme == 'dark';
      final stores = await _makeStores(tester);
      addTearDown(stores.dispose);
      await _setView(tester, const Size(866, 575));
      await tester.pumpWidget(
        _host(
          stores,
          dark: dark,
          logicalSize: const Size(866, 575),
          child: LoginPage(
            settingsStore: stores.settingsStore,
            statusStore: stores.statusStore,
            capabilities: PlatformCapabilities.fromPlatform('macos'),
            onAuthenticated: () {},
          ),
        ),
      );
      await tester.pumpAndSettle();

      final server = find.byKey(const ValueKey('login-server'));
      await tester.tap(server, kind: PointerDeviceKind.mouse);
      await tester.pumpAndSettle();
      expect(tester.widget<TextField>(server).focusNode!.hasFocus, isTrue);
      await _capture(
        tester,
        'login-server-focus-$theme-866x575',
        logicalSize: const Size(866, 575),
        theme: theme,
      );

      final identifier = find.byKey(const ValueKey('login-identifier'));
      await tester.tap(identifier, kind: PointerDeviceKind.mouse);
      await tester.pumpAndSettle();
      expect(tester.widget<TextField>(identifier).focusNode!.hasFocus, isTrue);
      await _capture(
        tester,
        'login-identifier-focus-$theme-866x575',
        logicalSize: const Size(866, 575),
        theme: theme,
      );

      final password = find.byKey(const ValueKey('login-password'));
      await tester.enterText(password, 'secret123');
      await tester.pumpAndSettle();
      expect(tester.widget<TextField>(password).focusNode!.hasFocus, isTrue);
      await _capture(
        tester,
        'login-password-focus-$theme-866x575',
        logicalSize: const Size(866, 575),
        theme: theme,
      );

      // Tab from password into the suffix visibility child button.
      var foundEye = false;
      for (var i = 0; i < 4 && !foundEye; i++) {
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pumpAndSettle();
        final primary = FocusManager.instance.primaryFocus?.context;
        if (primary == null) continue;
        final iconAncestor = primary
            .findAncestorWidgetOfExactType<IconButton>();
        if (iconAncestor != null) foundEye = true;
      }
      expect(foundEye, isTrue, reason: 'Tab must reach password visibility');
      await _capture(
        tester,
        'login-password-eye-focus-$theme-866x575',
        logicalSize: const Size(866, 575),
        theme: theme,
      );

      // Shift+Tab returns to the password field without double focus.
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await tester.pumpAndSettle();
      expect(tester.widget<TextField>(password).focusNode!.hasFocus, isTrue);

      // Focus submit button via keyboard.
      final submit = find.byKey(const Key('login-submit'));
      Focus.of(tester.element(find.text('登录').first)).requestFocus();
      await tester.pumpAndSettle();
      await _capture(
        tester,
        'login-submit-focus-$theme-866x575',
        logicalSize: const Size(866, 575),
        theme: theme,
      );

      // Error state: clear server and submit, error focuses server.
      await tester.tap(server, kind: PointerDeviceKind.mouse);
      await tester.pump();
      await tester.enterText(server, '');
      await tester.tap(submit, kind: PointerDeviceKind.mouse);
      await tester.pumpAndSettle();
      expect(tester.widget<TextField>(server).focusNode!.hasFocus, isTrue);
      await _capture(
        tester,
        'login-server-error-focus-$theme-866x575',
        logicalSize: const Size(866, 575),
        theme: theme,
      );

      // Password visibility via actual mouse click while field focused.
      await tester.tap(password, kind: PointerDeviceKind.mouse);
      await tester.pump();
      expect(tester.widget<TextField>(password).focusNode!.hasFocus, isTrue);
      await tester.tap(_loginIconButton(Icons.visibility_outlined));
      await tester.pumpAndSettle();
      await _capture(
        tester,
        'login-password-eye-click-$theme-866x575',
        logicalSize: const Size(866, 575),
        theme: theme,
      );
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    }
    final dir = _outDir();
    if (dir != null) {
      final root = Directory(dir)..createSync(recursive: true);
      await tester.runAsync(() async {
        final file = File('${root.path}${Platform.pathSeparator}manifest.json');
        if (!file.existsSync()) {
          await file.writeAsString(
            const JsonEncoder().convert([]),
            flush: true,
          );
        }
      });
    }
  } finally {
    debugDisableShadows = true;
  }
}

bool _joinFieldFocus(WidgetTester tester, Finder field) => tester
    .widget<TextField>(
      find.descendant(of: field, matching: find.byType(TextField)),
    )
    .focusNode!
    .hasFocus;

Future<void> _captureJoin(WidgetTester tester) async {
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  debugDisableShadows = false;
  try {
    for (final theme in ['light', 'dark']) {
      final dark = theme == 'dark';
      final stores = await _makeStores(tester);
      addTearDown(stores.dispose);
      await _setView(tester, const Size(866, 575));
      await tester.pumpWidget(
        _host(
          stores,
          dark: dark,
          logicalSize: const Size(866, 575),
          child: Builder(
            builder: (context) => Scaffold(
              body: Center(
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
                  child: const Text('open join'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('open join'));
      await tester.pumpAndSettle();
      final room = find.byKey(const ValueKey('房间号'));
      expect(_joinFieldFocus(tester, room), isTrue);
      await _capture(
        tester,
        'join-room-focus-$theme-866x575',
        logicalSize: const Size(866, 575),
        theme: theme,
      );
      await tester.enterText(room, '12345678');
      final password = find.byKey(const ValueKey('房间密码'));
      await tester.tap(password, kind: PointerDeviceKind.mouse);
      await tester.pumpAndSettle();
      expect(_joinFieldFocus(tester, password), isTrue);
      await tester.enterText(password, 'secret123');
      await tester.pumpAndSettle();

      await _capture(
        tester,
        'join-password-focus-$theme-866x575',
        logicalSize: const Size(866, 575),
        theme: theme,
      );
      // Tab into password visibility child button.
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
        'join-password-eye-focus-$theme-866x575',
        logicalSize: const Size(866, 575),
        theme: theme,
      );
      // Error state: clear room and submit.
      await tester.enterText(room, '');
      await tester.tap(find.text('确认'));
      await tester.pumpAndSettle();
      expect(_joinFieldFocus(tester, room), isTrue);
      await _capture(
        tester,
        'join-error-focus-$theme-866x575',
        logicalSize: const Size(866, 575),
        theme: theme,
      );
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    }
  } finally {
    debugDisableShadows = true;
  }
}

UpdateCheckResult _updateResult() => UpdateCheckResult(
  status: UpdateCheckStatus.updateAvailable,
  currentAppVersion: '1.0.5',
  currentVersion: ClientReleaseVersion.tryParseAppVersion('1.0.5'),
  update: UpdateInfo(
    version: ClientReleaseVersion.tryParseTag('v1.0.6')!,
    releaseUrl: Uri.parse(
      'https://github.com/yhan-sun/p2wlan/releases/tag/v1.0.6',
    ),
    name: '版本说明',
    publishedAt: DateTime.utc(2026, 12, 20, 8),
  ),
);

void _focusInside(WidgetTester tester, Finder target) {
  final inner = find
      .descendant(
        of: target,
        matching: find.byWidgetPredicate((w) => w is Text || w is Icon),
      )
      .first;
  Focus.of(tester.element(inner)).requestFocus();
}

Future<void> _captureUpdate(WidgetTester tester) async {
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  debugDisableShadows = false;
  try {
    for (final theme in ['light', 'dark']) {
      final dark = theme == 'dark';
      final stores = await _makeStores(tester);
      addTearDown(stores.dispose);
      await _setView(tester, const Size(866, 575));
      await tester.pumpWidget(
        _host(
          stores,
          dark: dark,
          logicalSize: const Size(866, 575),
          child: Scaffold(
            body: Column(
              children: [
                UpdateBanner(
                  result: _updateResult(),
                  onOpen: () {},
                  onDismiss: () {},
                ),
                const Expanded(child: SizedBox.shrink()),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      _focusInside(
        tester,
        find.byKey(const Key('automatic-update-open-button')),
      );
      await tester.pumpAndSettle();
      await _capture(
        tester,
        'update-banner-open-focus-$theme-866x575',
        logicalSize: const Size(866, 575),
        theme: theme,
      );
      _focusInside(
        tester,
        find.byKey(const Key('automatic-update-dismiss-button')),
      );
      await tester.pumpAndSettle();
      await _capture(
        tester,
        'update-banner-dismiss-focus-$theme-866x575',
        logicalSize: const Size(866, 575),
        theme: theme,
      );
      await tester.pumpWidget(
        _host(
          stores,
          dark: dark,
          logicalSize: const Size(866, 575),
          child: Builder(
            builder: (context) => Scaffold(
              body: Center(
                child: FilledButton(
                  onPressed: () => showUpdatePromptDialog(
                    context,
                    result: _updateResult(),
                    onOpen: () {},
                  ),
                  child: const Text('open update'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('open update'));
      await tester.pumpAndSettle();
      _focusInside(tester, find.byKey(const Key('update-prompt-open')));
      await tester.pumpAndSettle();
      await _capture(
        tester,
        'update-prompt-open-focus-$theme-866x575',
        logicalSize: const Size(866, 575),
        theme: theme,
      );
      _focusInside(tester, find.byKey(const Key('update-prompt-dismiss')));
      await tester.pumpAndSettle();
      await _capture(
        tester,
        'update-prompt-dismiss-focus-$theme-866x575',
        logicalSize: const Size(866, 575),
        theme: theme,
      );
      _focusInside(tester, find.byKey(const Key('update-prompt-close')));
      await tester.pumpAndSettle();
      await _capture(
        tester,
        'update-prompt-close-focus-$theme-866x575',
        logicalSize: const Size(866, 575),
        theme: theme,
      );
      await tester.tap(find.byKey(const Key('update-prompt-close')));
      await tester.pumpAndSettle();
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    }
  } finally {
    debugDisableShadows = true;
  }
}

Future<void> _captureOnboarding(WidgetTester tester) async {
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  debugDisableShadows = false;
  try {
    const preflight = PermissionPreflight(
      platform: 'macos',
      state: PermissionPreflightState.elevationRequired,
      canCreateTun: false,
      canModifyRoutes: false,
      elevationSupported: true,
      reasonCode: 'elevation_required',
      message: '',
      checks: [],
    );
    for (final theme in ['light', 'dark']) {
      final dark = theme == 'dark';
      final stores = await _makeStores(tester, authenticated: true);
      addTearDown(stores.dispose);
      await _setView(tester, const Size(866, 575));
      await tester.pumpWidget(
        _host(
          stores,
          dark: dark,
          logicalSize: const Size(866, 575),
          child: OnboardingPage(
            settingsStore: stores.settingsStore,
            statusStore: stores.statusStore,
            capabilities: PlatformCapabilities.fromPlatform('macos'),
            permissionCheck: () async => preflight,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('onboarding-step-title')), findsOneWidget);
      await _capture(
        tester,
        'onboarding-permission-idle-$theme-866x575',
        logicalSize: const Size(866, 575),
        theme: theme,
      );
      // Primary action focus.
      final primaryText = find
          .byWidgetPredicate(
            (w) =>
                w is Text &&
                w.data ==
                    AppStrings.fromCode('zh-Hans').onboardingGrantContinue,
          )
          .first;
      Focus.of(tester.element(primaryText)).requestFocus();
      await tester.pumpAndSettle();
      await _capture(
        tester,
        'onboarding-primary-focus-$theme-866x575',
        logicalSize: const Size(866, 575),
        theme: theme,
      );
      // Skip action focus if present.
      final skipText = find.text(AppStrings.fromCode('zh-Hans').onboardingSkip);
      if (skipText.evaluate().isNotEmpty) {
        Focus.of(tester.element(skipText.first)).requestFocus();
        await tester.pumpAndSettle();
        await _capture(
          tester,
          'onboarding-skip-focus-$theme-866x575',
          logicalSize: const Size(866, 575),
          theme: theme,
        );
      }
      // Language select focus and open menu.
      final languageSelect = find.text('简体中文');
      Focus.of(tester.element(languageSelect.last)).requestFocus();
      await tester.pumpAndSettle();
      await _capture(
        tester,
        'onboarding-language-focus-$theme-866x575',
        logicalSize: const Size(866, 575),
        theme: theme,
      );
      await tester.tap(languageSelect.last, kind: PointerDeviceKind.mouse);
      await tester.pumpAndSettle();
      await _capture(
        tester,
        'onboarding-language-open-$theme-866x575',
        logicalSize: const Size(866, 575),
        theme: theme,
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    }
  } finally {
    debugDisableShadows = true;
  }
}

void main() {
  setUpAll(_loadFonts);

  testWidgets(
    'D focus login keeps single target feedback across pointer and keys',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final stores = await _makeStores(tester);
      addTearDown(stores.dispose);
      try {
        await _setView(tester, const Size(866, 575));
        await tester.pumpWidget(
          _host(
            stores,
            dark: false,
            logicalSize: const Size(866, 575),
            child: LoginPage(
              settingsStore: stores.settingsStore,
              statusStore: stores.statusStore,
              capabilities: PlatformCapabilities.fromPlatform('macos'),
              onAuthenticated: () {},
            ),
          ),
        );
        await tester.pumpAndSettle();
        final server = find.byKey(const ValueKey('login-server'));
        final identifier = find.byKey(const ValueKey('login-identifier'));
        final password = find.byKey(const ValueKey('login-password'));
        final submit = find.byKey(const Key('login-submit'));
        final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
        await mouse.addPointer(location: Offset.zero);
        addTearDown(mouse.removePointer);
        int focusedInputs() => tester
            .widgetList<InputDecorator>(find.byType(InputDecorator))
            .where((decorator) => decorator.isFocused)
            .length;

        // Mouse hover does not focus or paint a keyboard focus ring.
        await mouse.moveTo(tester.getCenter(server));
        await tester.pump();
        expect(tester.widget<TextField>(server).focusNode!.hasFocus, isFalse);
        expect(focusedInputs(), 0);

        // Mouse click focuses exactly one editable target.
        await tester.tap(server, kind: PointerDeviceKind.mouse);
        await tester.pumpAndSettle();
        expect(tester.widget<TextField>(server).focusNode!.hasFocus, isTrue);
        expect(focusedInputs(), 1);

        // Forward and reverse Tab traversal reach actual fields and child.
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pumpAndSettle();
        expect(
          tester.widget<TextField>(identifier).focusNode!.hasFocus,
          isTrue,
        );
        expect(focusedInputs(), 1);
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pumpAndSettle();
        expect(tester.widget<TextField>(password).focusNode!.hasFocus, isTrue);
        expect(focusedInputs(), 1);
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pumpAndSettle();
        expect(
          FocusManager.instance.primaryFocus?.context
              ?.findAncestorWidgetOfExactType<IconButton>(),
          isNotNull,
        );
        expect(tester.widget<TextField>(password).focusNode!.hasFocus, isFalse);
        expect(focusedInputs(), 0);
        await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
        await tester.pumpAndSettle();
        expect(tester.widget<TextField>(password).focusNode!.hasFocus, isTrue);
        expect(focusedInputs(), 1);

        // Mouse click on the eye child preserves editable focus and draft.
        await tester.enterText(password, 'secret123');
        await tester.pump();
        await tester.tap(_loginIconButton(Icons.visibility_outlined));
        await tester.pumpAndSettle();
        expect(tester.widget<TextField>(password).obscureText, isFalse);
        expect(
          tester.widget<TextField>(password).controller!.text,
          'secret123',
        );
        expect(tester.widget<TextField>(password).focusNode!.hasFocus, isTrue);
        expect(focusedInputs(), 1);

        // Error state returns focus to the first invalid field only.
        await tester.tap(server, kind: PointerDeviceKind.mouse);
        await tester.pump();
        await tester.enterText(server, '');
        await tester.tap(submit, kind: PointerDeviceKind.mouse);
        await tester.pumpAndSettle();
        expect(find.text('请输入服务器地址'), findsOneWidget);
        expect(tester.widget<TextField>(server).focusNode!.hasFocus, isTrue);
        expect(focusedInputs(), 1);
        expect(
          tester.widget<TextField>(password).controller!.text,
          'secret123',
        );

        // Clicking outside blurs the field without clearing error/draft state.
        await tester.tapAt(tester.getCenter(find.text('服务器地址').first));
        await tester.pumpAndSettle();
        expect(tester.widget<TextField>(server).focusNode!.hasFocus, isFalse);
        expect(focusedInputs(), 0);
        expect(find.text('请输入服务器地址'), findsOneWidget);
        expect(tester.takeException(), isNull);
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    },
  );

  testWidgets('D focus login keeps narrow large-text target reachable', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final stores = await _makeStores(tester);
    addTearDown(stores.dispose);
    try {
      await _setView(tester, const Size(680, 500));
      await tester.pumpWidget(
        _host(
          stores,
          dark: true,
          logicalSize: const Size(680, 500),
          textScale: 2,
          child: LoginPage(
            settingsStore: stores.settingsStore,
            statusStore: stores.statusStore,
            capabilities: PlatformCapabilities.fromPlatform('macos'),
            onAuthenticated: () {},
          ),
        ),
      );
      await tester.pumpAndSettle();
      final password = find.byKey(const ValueKey('login-password'));
      await tester.ensureVisible(password);
      await tester.pumpAndSettle();
      await tester.tap(password, kind: PointerDeviceKind.mouse);
      await tester.pumpAndSettle();
      expect(tester.widget<TextField>(password).focusNode!.hasFocus, isTrue);
      expect(
        tester
            .widgetList<InputDecorator>(find.byType(InputDecorator))
            .where((decorator) => decorator.isFocused)
            .length,
        1,
      );
      expect(
        tester.getRect(password).overlaps(const Rect.fromLTWH(0, 0, 680, 500)),
        isTrue,
      );
      expect(tester.takeException(), isNull);
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  testWidgets('D focus join dialog has single feedback and no editable shift', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final stores = await _makeStores(tester);
    addTearDown(stores.dispose);
    try {
      await _setView(tester, const Size(866, 575));
      await tester.pumpWidget(
        _host(
          stores,
          dark: false,
          logicalSize: const Size(866, 575),
          child: Builder(
            builder: (context) => Scaffold(
              body: Center(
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
                  child: const Text('open join'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('open join'));
      await tester.pumpAndSettle();
      final room = find.byKey(const ValueKey('房间号'));
      final password = find.byKey(const ValueKey('房间密码'));
      Finder editable(Finder f) =>
          find.descendant(of: f, matching: find.byType(EditableText));
      bool fieldFocus(Finder f) => _joinFieldFocus(tester, f);
      int focusedInputs() => tester
          .widgetList<InputDecorator>(find.byType(InputDecorator))
          .where((decorator) => decorator.isFocused)
          .length;

      expect(fieldFocus(room), isTrue);
      expect(focusedInputs(), 1);
      final roomRect = tester.getRect(editable(room));
      await tester.enterText(room, '12345678');
      await tester.testTextInput.receiveAction(TextInputAction.next);
      await tester.pump();
      expect(fieldFocus(password), isTrue);
      expect(focusedInputs(), 1);
      expect(tester.getRect(editable(room)), roomRect);
      final passwordRect = tester.getRect(editable(password));

      // Focus the visibility child with Tab; field border must yield to it.
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pumpAndSettle();
      expect(
        FocusManager.instance.primaryFocus?.context
            ?.findAncestorWidgetOfExactType<IconButton>(),
        isNotNull,
      );
      expect(fieldFocus(password), isFalse);
      expect(focusedInputs(), 0);
      expect(tester.getRect(editable(password)), passwordRect);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await tester.pumpAndSettle();
      expect(fieldFocus(password), isTrue);
      expect(focusedInputs(), 1);
      await tester.enterText(password, 'secret123');
      await tester.pump();
      await tester.tap(
        find.descendant(
          of: password,
          matching: find.byIcon(Icons.visibility_outlined),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.getRect(editable(password)), passwordRect);
      expect(
        tester
            .widget<TextField>(
              find.descendant(of: password, matching: find.byType(TextField)),
            )
            .controller!
            .text,
        'secret123',
      );

      await tester.enterText(room, '');
      await tester.tap(find.text('确认'));
      await tester.pumpAndSettle();
      expect(fieldFocus(room), isTrue);
      expect(fieldFocus(password), isFalse);
      expect(focusedInputs(), 1);
      expect(tester.getRect(editable(room)), roomRect);
      expect(find.text('请输入 8 位房间号或完整的邀请链接'), findsOneWidget);

      await tester.tap(find.text('加入房间'));
      await tester.pumpAndSettle();
      expect(fieldFocus(room), isFalse);
      expect(focusedInputs(), 0);
      expect(find.text('请输入 8 位房间号或完整的邀请链接'), findsOneWidget);
      expect(tester.takeException(), isNull);
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  testWidgets('D focus update prompt restores trigger and keeps one target', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final stores = await _makeStores(tester);
    addTearDown(stores.dispose);
    try {
      await _setView(tester, const Size(866, 575));
      await tester.pumpWidget(
        _host(
          stores,
          dark: false,
          logicalSize: const Size(866, 575),
          child: Builder(
            builder: (context) => Scaffold(
              body: Center(
                child: FilledButton(
                  key: const Key('focus-update-opener'),
                  onPressed: () => showUpdatePromptDialog(
                    context,
                    result: _updateResult(),
                    onOpen: () {},
                  ),
                  child: const Text('open update'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final openerText = find.text('open update');
      Focus.of(tester.element(openerText)).requestFocus();
      await tester.pumpAndSettle();
      expect(
        FocusManager.instance.primaryFocus?.context
            ?.findAncestorWidgetOfExactType<FilledButton>(),
        isNotNull,
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsOneWidget);
      _focusInside(tester, find.byKey(const Key('update-prompt-open')));
      await tester.pumpAndSettle();
      expect(
        FocusManager.instance.primaryFocus?.context
            ?.findAncestorWidgetOfExactType<FilledButton>(),
        isNotNull,
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      expect(
        Focus.of(tester.element(openerText)).hasPrimaryFocus,
        isTrue,
        reason: 'dialog dismissal must restore the opener focus',
      );
      expect(tester.takeException(), isNull);
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  testWidgets('D focus onboarding permission keeps target and menu reachable', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final stores = await _makeStores(tester, authenticated: true);
    addTearDown(stores.dispose);
    try {
      const preflight = PermissionPreflight(
        platform: 'macos',
        state: PermissionPreflightState.elevationRequired,
        canCreateTun: false,
        canModifyRoutes: false,
        elevationSupported: true,
        reasonCode: 'elevation_required',
        message: '',
        checks: [],
      );
      await _setView(tester, const Size(866, 575));
      await tester.pumpWidget(
        _host(
          stores,
          dark: false,
          logicalSize: const Size(866, 575),
          child: OnboardingPage(
            settingsStore: stores.settingsStore,
            statusStore: stores.statusStore,
            capabilities: PlatformCapabilities.fromPlatform('macos'),
            permissionCheck: () async => preflight,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('授予本机权限'), findsOneWidget);
      final primaryText = find
          .byWidgetPredicate(
            (w) =>
                w is Text &&
                w.data ==
                    AppStrings.fromCode('zh-Hans').onboardingGrantContinue,
          )
          .first;
      Focus.of(tester.element(primaryText)).requestFocus();
      await tester.pumpAndSettle();
      expect(
        FocusManager.instance.primaryFocus?.context
            ?.findAncestorWidgetOfExactType<FilledButton>(),
        isNotNull,
      );
      final language = find.text('简体中文');
      Focus.of(tester.element(language.last)).requestFocus();
      await tester.pumpAndSettle();
      expect(Focus.of(tester.element(language.last)).hasPrimaryFocus, isTrue);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(find.text('English'), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.text('English'), findsNothing);
      expect(Focus.of(tester.element(language.last)).hasPrimaryFocus, isTrue);
      expect(tester.takeException(), isNull);

      // Narrow large-text regression keeps the permission action reachable.
      await tester.pumpWidget(const SizedBox.shrink());
      await _setView(tester, const Size(680, 500));
      await tester.pumpWidget(
        _host(
          stores,
          dark: true,
          logicalSize: const Size(680, 500),
          textScale: 2,
          child: OnboardingPage(
            settingsStore: stores.settingsStore,
            statusStore: stores.statusStore,
            capabilities: PlatformCapabilities.fromPlatform('macos'),
            permissionCheck: () async => preflight,
          ),
        ),
      );
      await tester.pumpAndSettle();
      final narrowPrimary = find
          .byWidgetPredicate(
            (w) =>
                w is Text &&
                w.data ==
                    AppStrings.fromCode('zh-Hans').onboardingGrantContinue,
          )
          .first;
      await tester.ensureVisible(narrowPrimary);
      await tester.pumpAndSettle();
      Focus.of(tester.element(narrowPrimary)).requestFocus();
      await tester.pumpAndSettle();
      expect(
        FocusManager.instance.primaryFocus?.context
            ?.findAncestorWidgetOfExactType<FilledButton>(),
        isNotNull,
      );
      expect(
        tester
            .getRect(narrowPrimary)
            .overlaps(const Rect.fromLTWH(0, 0, 680, 500)),
        isTrue,
      );
      expect(tester.takeException(), isNull);
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  testWidgets('D focus join dialog keeps narrow large-text targets reachable', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final stores = await _makeStores(tester);
    addTearDown(stores.dispose);
    try {
      await _setView(tester, const Size(680, 500));
      await tester.pumpWidget(
        _host(
          stores,
          dark: true,
          logicalSize: const Size(680, 500),
          textScale: 2,
          child: Builder(
            builder: (context) => Scaffold(
              body: Center(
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
                  child: const Text('open join'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('open join'));
      await tester.pumpAndSettle();
      final room = find.byKey(const ValueKey('房间号'));
      final password = find.byKey(const ValueKey('房间密码'));
      expect(_joinFieldFocus(tester, room), isTrue);
      await tester.ensureVisible(password);
      await tester.pumpAndSettle();
      await tester.tap(password, kind: PointerDeviceKind.mouse);
      await tester.pumpAndSettle();
      expect(_joinFieldFocus(tester, password), isTrue);
      expect(
        tester
            .widgetList<InputDecorator>(find.byType(InputDecorator))
            .where((decorator) => decorator.isFocused)
            .length,
        1,
      );
      expect(
        tester.getRect(password).overlaps(const Rect.fromLTWH(0, 0, 680, 500)),
        isTrue,
      );
      expect(tester.takeException(), isNull);
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  testWidgets('capture D focus login evidence', (tester) async {
    final dir = Platform.environment['P2WLAN_FOCUS_D_DIR']?.trim();
    if (dir == null || dir.isEmpty) return;
    _outOverride = dir;
    _manifest.clear();
    addTearDown(() => _outOverride = null);
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    try {
      await _captureLogin(tester);
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
    final root = Directory(dir)..createSync(recursive: true);
    await tester.runAsync(() async {
      final file = File('${root.path}${Platform.pathSeparator}manifest.json');
      await file.writeAsString(
        const JsonEncoder.withIndent('  ').convert({
          'group': 'D focus',
          'harness': 'test/focus_d_test.dart',
          'cases': _manifest,
        }),
        flush: true,
      );
    });
  });

  testWidgets('capture D focus join update onboarding evidence', (
    tester,
  ) async {
    final dir = Platform.environment['P2WLAN_FOCUS_D_DIR']?.trim();
    if (dir == null || dir.isEmpty) return;
    _outOverride = dir;
    _manifest.clear();
    addTearDown(() => _outOverride = null);
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    try {
      await _captureJoin(tester);
      await _captureUpdate(tester);
      await _captureOnboarding(tester);
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
    final root = Directory(dir)..createSync(recursive: true);
    await tester.runAsync(() async {
      final file = File('${root.path}${Platform.pathSeparator}manifest.json');
      Map<String, Object?> existing = const {};
      if (file.existsSync()) {
        existing = (const JsonDecoder().convert(
          await file.readAsString(),
        ) as Map).cast<String, Object?>();
      }
      final previous = (existing['cases'] as List? ?? const []);
      await file.writeAsString(
        const JsonEncoder.withIndent('  ').convert({
          'group': 'D focus',
          'harness': 'test/focus_d_test.dart',
          'cases': [...previous, ..._manifest],
        }),
        flush: true,
      );
    });
  });
}
