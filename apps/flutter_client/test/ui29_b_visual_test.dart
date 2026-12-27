import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:p2wlan_flutter_client/app/app_strings.dart';
import 'package:p2wlan_flutter_client/app/app_theme.dart';
import 'package:p2wlan_flutter_client/app/navigation.dart';
import 'package:p2wlan_flutter_client/app/navigation_model.dart';
import 'package:p2wlan_flutter_client/core/api/control_api.dart';
import 'package:p2wlan_flutter_client/core/api/diagnostics_api.dart';
import 'package:p2wlan_flutter_client/core/capabilities/permission_preflight.dart';
import 'package:p2wlan_flutter_client/core/capabilities/platform_capabilities.dart';
import 'package:p2wlan_flutter_client/core/models/diagnostics_models.dart';
import 'package:p2wlan_flutter_client/core/security/secure_token_repository.dart';
import 'package:p2wlan_flutter_client/core/state/settings_store.dart';
import 'package:p2wlan_flutter_client/core/state/status_store.dart';
import 'package:p2wlan_flutter_client/core/update/update_models.dart';
import 'package:p2wlan_flutter_client/features/auth/login_page.dart';
import 'package:p2wlan_flutter_client/features/onboarding/onboarding_page.dart';
import 'package:p2wlan_flutter_client/features/settings/settings_page.dart';
import 'package:p2wlan_flutter_client/features/update/update_banner.dart';
import 'package:p2wlan_flutter_client/shared/widgets/desktop_sidebar.dart';

const _visualRootKey = ValueKey('ui29-b-visual-root');
const _fixtureVersion = 'https://control.example.com';

Future<void> _loadFonts() async {
  final sdkRoboto = _materialFontsDirectory();
  Future<void> register(String family, List<File> files) async {
    final loader = FontLoader(family);
    for (final file in files) {
      if (file.existsSync()) {
        loader.addFont(
          file.readAsBytes().then(
            (bytes) => ByteData.sublistView(Uint8List.fromList(bytes)),
          ),
        );
      }
    }
    await loader.load();
  }

  final roboto = [
    File('$sdkRoboto/Roboto-Regular.ttf'),
    File('$sdkRoboto/Roboto-Medium.ttf'),
    File('$sdkRoboto/Roboto-Bold.ttf'),
  ];
  for (final family in const [
    'Roboto',
    'SF Pro Text',
    'Segoe UI',
    'Noto Sans',
  ]) {
    await register(family, roboto);
  }
  await register('MaterialIcons', [
    File('$sdkRoboto/MaterialIcons-Regular.otf'),
  ]);
  const fontsDir = 'test/fonts';
  final cjk = [
    File('$fontsDir/NotoSansSC-Regular.ttf'),
    File('$fontsDir/NotoSansSC-SemiBold.ttf'),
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
}

String _materialFontsDirectory() {
  final candidates = <String>[
    if (Platform.environment['FLUTTER_ROOT'] case final root?)
      '$root/bin/cache/artifacts/material_fonts',
    '${File(Platform.resolvedExecutable).parent.parent.parent.path}/artifacts/material_fonts',
  ];
  for (final candidate in candidates) {
    if (Directory(candidate).existsSync()) return candidate;
  }
  throw StateError('Flutter material_fonts not found');
}

void _usePlatform(WidgetTester tester, TargetPlatform platform) {
  debugDefaultTargetPlatformOverride = platform;
}

class _StaticStatus extends StatusStore {
  _StaticStatus(SettingsStore settings)
    : super(
        settingsStore: settings,
        diagnosticsApi: DiagnosticsApi(),
        enableEventPolling: false,
      );

  final _snapshot = DiagnosticsSnapshot.fromJson(
    jsonDecode(File('test/fixtures/status_connected.json').readAsStringSync())
        as Map<String, dynamic>,
  );

  @override
  DiagnosticsSnapshot get snapshot => _snapshot;
  @override
  bool get healthReachable => true;
  @override
  bool get daemonReachable => true;
  @override
  int get sessionRevision => 0;
  @override
  DateTime? get lastSuccessfulStatusAt => DateTime.utc(2026, 12, 27, 12);
  @override
  bool get snapshotStale => false;
}

class _Fixture {
  _Fixture(this.dir, this.settings, this.status);
  final Directory dir;
  final SettingsStore settings;
  final _StaticStatus status;

  static Future<_Fixture> create(String language) async {
    final dir = Directory.systemTemp.createTempSync('p2wlan_ui29_b_');
    final settings = SettingsStore(
      settingsFile: File('${dir.path}/settings.json'),
      tokenRepository: InMemorySecureTokenRepository(),
      resolveSystemLanguageCode: () => language,
    );
    await settings.load();
    await settings.updateSettings(
      settings.settings.copyWith(
        controlServer: _fixtureVersion,
        languageCode: language,
        authToken: 'fixture-token',
        accountEmail: 'demo@example.com',
        accountUsername: 'demo',
        deviceName: 'demo-workstation',
      ),
    );
    return _Fixture(dir, settings, _StaticStatus(settings));
  }

  void dispose() {
    status.dispose();
    settings.dispose();
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  }
}

Widget _host({
  required bool dark,
  required String language,
  required Widget child,
  required Size size,
  double textScale = 1,
}) {
  return RepaintBoundary(
    key: _visualRootKey,
    child: MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: AppTheme.lightThemeFor(language, operatingSystem: 'macos'),
      darkTheme: AppTheme.darkThemeFor(language, operatingSystem: 'macos'),
      themeMode: dark ? ThemeMode.dark : ThemeMode.light,
      home: Builder(
        builder: (context) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(size: size, textScaler: TextScaler.linear(textScale)),
          child: AppStringsScope(
            strings: AppStrings.fromCode(language),
            child: ScaffoldMessenger(child: Scaffold(body: child)),
          ),
        ),
      ),
    ),
  );
}

class _ExternalGoldenComparator extends GoldenFileComparator {
  _ExternalGoldenComparator(this.directory);

  final Directory directory;

  @override
  Future<bool> compare(Uint8List bytes, Uri golden) async {
    directory.createSync(recursive: true);
    File('${directory.path}/${Uri.decodeComponent(golden.path)}')
        .writeAsBytesSync(bytes);
    return true;
  }

  @override
  Future<void> update(Uri golden, Uint8List bytes) async {
    await compare(bytes, golden);
  }

  @override
  Uri getTestUri(Uri key, int? version) => key;
}

Future<void> _capture(WidgetTester tester, String name) async {
  await tester.pump(const Duration(milliseconds: 400));
  await tester.pump(const Duration(milliseconds: 200));
  expect(tester.takeException(), isNull, reason: name);
  final out = Platform.environment['P2WLAN_B_VISUAL_DIR'];
  try {
    if (out == null || out.trim().isEmpty) return;
    goldenFileComparator = _ExternalGoldenComparator(Directory(out));
    await expectLater(
      find.byKey(_visualRootKey),
      matchesGoldenFile('$name.png'),
    );
  } finally {
    debugDisableShadows = true;
    debugDefaultTargetPlatformOverride = null;
  }
}

Future<void> _pumpAndCapture(
  WidgetTester tester, {
  required String name,
  required _Fixture fixture,
  required Widget Function(_Fixture fixture) builder,
  required Size size,
  bool dark = false,
  double textScale = 1,
  String? language,
}) async {
  final lang = language ?? fixture.settings.settings.languageCode;
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  debugDisableShadows = false;
  await tester.pumpWidget(
    _host(
      dark: dark,
      language: lang,
      size: size,
      textScale: textScale,
      child: builder(fixture),
    ),
  );
  await _capture(tester, name);
}

void main() {
  setUpAll(_loadFonts);

  testWidgets('UI-31 login wide light zh', (tester) async {
    _usePlatform(tester, TargetPlatform.macOS);
    final fixture = (await tester.runAsync(() => _Fixture.create('zh-Hans')))!;
    addTearDown(fixture.dispose);
    await _pumpAndCapture(
      tester,
      name: 'login_desktop_wide_light_zh',
      fixture: fixture,
      size: const Size(1280, 800),
      builder: (f) => LoginPage(
        settingsStore: f.settings,
        statusStore: f.status,
        capabilities: PlatformCapabilities.fromPlatform('macos'),
        onAuthenticated: () {},
        languageCode: 'zh-Hans',
        themeMode: AppThemeMode.light,
        controlApi: _NoopControlApi(),
      ),
    );
  });

  testWidgets('UI-31 login wide dark en', (tester) async {
    _usePlatform(tester, TargetPlatform.macOS);
    final fixture = (await tester.runAsync(() => _Fixture.create('en')))!;
    addTearDown(fixture.dispose);
    await _pumpAndCapture(
      tester,
      name: 'login_desktop_wide_dark_en',
      fixture: fixture,
      size: const Size(1280, 800),
      dark: true,
      builder: (f) => LoginPage(
        settingsStore: f.settings,
        statusStore: f.status,
        capabilities: PlatformCapabilities.fromPlatform('macos'),
        onAuthenticated: () {},
        languageCode: 'en',
        themeMode: AppThemeMode.dark,
        controlApi: _NoopControlApi(),
      ),
    );
  });

  testWidgets('UI-31 login narrow mobile light zh', (tester) async {
    _usePlatform(tester, TargetPlatform.android);
    final fixture = (await tester.runAsync(() => _Fixture.create('zh-Hans')))!;
    addTearDown(fixture.dispose);
    await _pumpAndCapture(
      tester,
      name: 'login_mobile_light_zh',
      fixture: fixture,
      size: const Size(390, 844),
      builder: (f) => LoginPage(
        settingsStore: f.settings,
        statusStore: f.status,
        capabilities: PlatformCapabilities.fromPlatform('android'),
        onAuthenticated: () {},
        languageCode: 'zh-Hans',
        themeMode: AppThemeMode.light,
        controlApi: _NoopControlApi(),
      ),
    );
  });

  testWidgets('UI-31 login min window light zh', (tester) async {
    _usePlatform(tester, TargetPlatform.macOS);
    final fixture = (await tester.runAsync(() => _Fixture.create('zh-Hans')))!;
    addTearDown(fixture.dispose);
    await _pumpAndCapture(
      tester,
      name: 'login_min_window_light_zh',
      fixture: fixture,
      size: const Size(680, 500),
      builder: (f) => LoginPage(
        settingsStore: f.settings,
        statusStore: f.status,
        capabilities: PlatformCapabilities.fromPlatform('macos'),
        onAuthenticated: () {},
        languageCode: 'zh-Hans',
        themeMode: AppThemeMode.light,
        controlApi: _NoopControlApi(),
      ),
    );
  });

  testWidgets('UI-31 onboarding desktop light zh', (tester) async {
    _usePlatform(tester, TargetPlatform.macOS);
    final fixture = (await tester.runAsync(() => _Fixture.create('zh-Hans')))!;
    addTearDown(fixture.dispose);
    await _pumpAndCapture(
      tester,
      name: 'onboarding_desktop_light_zh',
      fixture: fixture,
      size: const Size(1280, 800),
      builder: (f) => OnboardingPage(
        settingsStore: f.settings,
        statusStore: f.status,
        capabilities: PlatformCapabilities.fromPlatform('macos'),
        permissionCheck: () async => const PermissionPreflight(
          platform: 'macOS',
          state: PermissionPreflightState.satisfied,
          canCreateTun: true,
          canModifyRoutes: true,
          elevationSupported: true,
          reasonCode: 'ready',
          message: 'ready',
          checks: [],
        ),
      ),
    );
  });

  testWidgets('UI-35 settings desktop light zh', (tester) async {
    _usePlatform(tester, TargetPlatform.macOS);
    final fixture = (await tester.runAsync(() => _Fixture.create('zh-Hans')))!;
    addTearDown(fixture.dispose);
    await _pumpAndCapture(
      tester,
      name: 'settings_desktop_light_zh',
      fixture: fixture,
      size: const Size(1280, 800),
      builder: (f) => SettingsPage(
        settingsStore: f.settings,
        statusStore: f.status,
        capabilities: PlatformCapabilities.fromPlatform('macos'),
        onLogout: () {},
      ),
    );
  });

  testWidgets('UI-35 settings desktop dark en', (tester) async {
    _usePlatform(tester, TargetPlatform.macOS);
    final fixture = (await tester.runAsync(() => _Fixture.create('en')))!;
    addTearDown(fixture.dispose);
    await _pumpAndCapture(
      tester,
      name: 'settings_desktop_dark_en',
      fixture: fixture,
      size: const Size(1280, 800),
      dark: true,
      builder: (f) => SettingsPage(
        settingsStore: f.settings,
        statusStore: f.status,
        capabilities: PlatformCapabilities.fromPlatform('macos'),
        onLogout: () {},
      ),
    );
  });

  testWidgets('UI-35 settings min window light zh', (tester) async {
    _usePlatform(tester, TargetPlatform.macOS);
    final fixture = (await tester.runAsync(() => _Fixture.create('zh-Hans')))!;
    addTearDown(fixture.dispose);
    await _pumpAndCapture(
      tester,
      name: 'settings_min_window_light_zh',
      fixture: fixture,
      size: const Size(680, 500),
      builder: (f) => SettingsPage(
        settingsStore: f.settings,
        statusStore: f.status,
        capabilities: PlatformCapabilities.fromPlatform('macos'),
        onLogout: () {},
      ),
    );
  });

  testWidgets('UI-35 update banner min window zh 200 percent', (tester) async {
    _usePlatform(tester, TargetPlatform.macOS);
    final fixture = (await tester.runAsync(() => _Fixture.create('zh-Hans')))!;
    addTearDown(fixture.dispose);
    await _pumpAndCapture(
      tester,
      name: 'update_banner_min_window_zh_200',
      fixture: fixture,
      size: const Size(680, 500),
      textScale: 2,
      builder: (f) => Align(
        alignment: Alignment.topCenter,
        child: UpdateBanner(
          result: UpdateCheckResult(
            status: UpdateCheckStatus.updateAvailable,
            currentAppVersion: '1.0.5',
            update: UpdateInfo(
              version: ClientReleaseVersion.tryParseTag('v1.0.6')!,
              releaseUrl: Uri.parse('https://example.com/release'),
              name: '修复网络路径观测与界面细节',
            ),
          ),
          onOpen: () {},
          onDismiss: () {},
        ),
      ),
    );
  });

  testWidgets('UI-33 desktop shell home light zh', (tester) async {
    _usePlatform(tester, TargetPlatform.macOS);
    final fixture = (await tester.runAsync(() => _Fixture.create('zh-Hans')))!;
    addTearDown(fixture.dispose);
    await _pumpAndCapture(
      tester,
      name: 'shell_home_light_zh',
      fixture: fixture,
      size: const Size(1280, 800),
      builder: (f) => P2WlanShell(
        settingsStore: f.settings,
        statusStore: f.status,
        capabilities: PlatformCapabilities.fromPlatform('macos'),
      ),
    );
  });

  testWidgets('UI-33 desktop shell settings dark en', (tester) async {
    _usePlatform(tester, TargetPlatform.macOS);
    final fixture = (await tester.runAsync(() => _Fixture.create('en')))!;
    addTearDown(fixture.dispose);
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    debugDisableShadows = false;
    await tester.pumpWidget(
      _host(
        dark: true,
        language: 'en',
        size: const Size(1280, 800),
        child: P2WlanShell(
          settingsStore: fixture.settings,
          statusStore: fixture.status,
          capabilities: PlatformCapabilities.fromPlatform('macos'),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump(const Duration(milliseconds: 200));
    final sidebar = tester.widget<DesktopSidebar>(find.byType(DesktopSidebar));
    sidebar.onSelect(P2WlanSection.settings);
    await _capture(tester, 'shell_settings_dark_en');
  });

  testWidgets('UI-33 desktop shell min window light zh', (tester) async {
    _usePlatform(tester, TargetPlatform.macOS);
    final fixture = (await tester.runAsync(() => _Fixture.create('zh-Hans')))!;
    addTearDown(fixture.dispose);
    await _pumpAndCapture(
      tester,
      name: 'shell_min_window_light_zh',
      fixture: fixture,
      size: const Size(680, 500),
      builder: (f) => P2WlanShell(
        settingsStore: f.settings,
        statusStore: f.status,
        capabilities: PlatformCapabilities.fromPlatform('macos'),
      ),
    );
  });
}

class _NoopControlApi extends ControlApi {
  @override
  Future<AuthSession> authenticate({
    required AuthMode mode,
    required String controlServer,
    required String email,
    required String password,
  }) {
    throw UnimplementedError('visual fixture does not authenticate');
  }
}
