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
import 'package:p2wlan_flutter_client/app/navigation_model.dart';
import 'package:p2wlan_flutter_client/core/api/control_api.dart';
import 'package:p2wlan_flutter_client/core/api/diagnostics_api.dart';
import 'package:p2wlan_flutter_client/core/capabilities/platform_capabilities.dart';
import 'package:p2wlan_flutter_client/core/models/diagnostics_models.dart';
import 'package:p2wlan_flutter_client/core/security/secure_token_repository.dart';
import 'package:p2wlan_flutter_client/core/state/settings_store.dart';
import 'package:p2wlan_flutter_client/core/state/status_store.dart';
import 'package:p2wlan_flutter_client/core/traffic/traffic_history_store.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:p2wlan_flutter_client/app/app_tokens.dart';
import 'package:p2wlan_flutter_client/app/p2wlan_colors.dart';
import 'package:p2wlan_flutter_client/core/capabilities/permission_preflight.dart';
import 'package:p2wlan_flutter_client/features/auth/login_page.dart';
import 'package:p2wlan_flutter_client/features/onboarding/onboarding_page.dart';
import 'package:p2wlan_flutter_client/shared/widgets/desktop_icon.dart';
import 'package:p2wlan_flutter_client/shared/widgets/traffic_history_scope.dart';

const _rootKey = ValueKey('compact-b-visual-root');
const _fixtureServer = 'https://control.example.com';

String? _outputDir() {
  final v = Platform.environment['P2WLAN_FIRST_B_DIR'];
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

  // Local visual evidence uses complete system CJK faces because the repo test
  // font subset lacks Hangul and part of the traditional/Japanese repertoire.
  // CI runs without these macOS paths; it only asserts layout, not glyph shape.
  if (_outputDir() != null) {
    final fullCjk = [
      File('/System/Library/Fonts/Supplemental/Arial Unicode.ttf'),
      File('/System/Library/Fonts/Supplemental/AppleGothic.ttf'),
    ];
    if (fullCjk.every((f) => f.existsSync())) {
      for (final family in const [
        'Microsoft JhengHei UI',
        'Microsoft JhengHei',
        'Yu Gothic UI',
        'Yu Gothic',
        'Malgun Gothic',
        'Apple SD Gothic Neo',
        'PingFang TC',
        'Hiragino Sans',
        'Noto Sans CJK TC',
        'Noto Sans CJK JP',
        'Noto Sans CJK KR',
        'Source Han Sans TC',
        'Source Han Sans JP',
        'Source Han Sans KR',
        'sans-serif',
      ]) {
        await register(family, fullCjk);
      }
    }
  }
}

class _VisualStatus extends StatusStore {
  _VisualStatus(
    SettingsStore settings, {
    this.snapshotValue,
    this.reachable = true,
  }) : super(
         settingsStore: settings,
         diagnosticsApi: DiagnosticsApi(),
         enableEventPolling: false,
         enableFreshnessTimer: false,
       );

  final DiagnosticsSnapshot? snapshotValue;
  final bool reachable;

  @override
  DiagnosticsSnapshot? get snapshot => snapshotValue;
  @override
  bool get healthReachable => reachable;
  @override
  bool get daemonReachable => reachable;
  @override
  bool get statusReachable => reachable && snapshotValue != null;
  @override
  int get sessionRevision => 0;
  @override
  DateTime? get lastSuccessfulStatusAt => DateTime(2026, 12, 27, 10, 24);
  @override
  bool get snapshotStale => false;
  @override
  Future<void> refresh({bool silent = false}) async {}
}

DiagnosticsSnapshot _snapshot({required String mode}) {
  final map = jsonDecode(
    File('test/fixtures/status_connected.json').readAsStringSync(),
  ) as Map<String, dynamic>;
  if (mode == 'zero') {
    map['peers'] = <Object?>[];
    final stats = Map<String, dynamic>.from(map['stats'] as Map);
    stats['total_peers'] = 0;
    stats['direct_connections'] = 0;
    stats['relay_connections'] = 0;
    stats['total_bytes_sent'] = 0;
    stats['total_bytes_received'] = 0;
    map['stats'] = stats;
  } else if (mode == 'long') {
    final peers = map['peers'] as List;
    final first = peers[0] as Map<String, dynamic>;
    final second = peers[1] as Map<String, dynamic>;
    first['device_name'] = 'Design Archive Workstation — Studio North';
    second['device_name'] = 'Home NAS Backup Array — Basement Cabinet';
  }
  return DiagnosticsSnapshot.fromJson(map);
}

class _Fixture {
  _Fixture(this.dir, this.settings, this.status, this.history);
  final Directory dir;
  final SettingsStore settings;
  final _VisualStatus status;
  final TrafficHistoryStore history;
  void dispose() {
    history.dispose();
    status.dispose();
    settings.dispose();
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  }
}

Future<_Fixture> _fixture(
  WidgetTester tester,
  String language, {
  String mode = 'data',
  bool authenticated = true,
  bool onboardingCompleted = true,
  bool reachable = true,
  String controlServer = _fixtureServer,
}) async {
  final result = await tester.runAsync(() async {
    final dir = Directory.systemTemp.createTempSync('p2wlan_first_b_');
    final settings = SettingsStore(
      settingsFile: File('${dir.path}/settings.json'),
      tokenRepository: InMemorySecureTokenRepository(),
      resolveSystemLanguageCode: () => language,
    );
    await settings.load();
    await settings.updateSettings(
      settings.settings.copyWith(
        controlServer: controlServer,
        languageCode: language,
        authToken: authenticated ? 'fixture-token' : '',
        accountEmail: authenticated ? 'demo@example.test' : '',
        accountUsername: authenticated ? 'demo' : '',
        deviceName: 'demo-macbook',
        onboardingCompleted: onboardingCompleted,
      ),
    );
    return _Fixture(
      dir,
      settings,
      _VisualStatus(
        settings,
        snapshotValue: reachable ? _snapshot(mode: mode) : null,
        reachable: reachable,
      ),
      TrafficHistoryStore(persistent: false),
    );
  });
  return result!;
}

Widget _withHistory(_Fixture fixture, Widget child) => TrafficHistoryScope(
  store: fixture.history,
  settings: fixture.settings.settings,
  onRefresh: () {},
  child: child,
);

Widget _host({
  required bool dark,
  required String language,
  required Widget child,
  required Size size,
  required String operatingSystem,
  double textScale = 1,
  bool disableAnimations = false,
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
      home: Builder(
        builder: (context) => MediaQuery(
          data: MediaQuery.of(context).copyWith(
            size: size,
            textScaler: TextScaler.linear(textScale),
            disableAnimations: disableAnimations,
          ),
          child: AppStringsScope(
            strings: AppStrings.fromCode(language),
            child: ScaffoldMessenger(child: Scaffold(body: child)),
          ),
        ),
      ),
    ),
  );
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

final _manifest = <Map<String, Object?>>[];

Future<void> _capture(
  WidgetTester tester,
  String name, {
  required Size logicalSize,
  required double pixelRatio,
  required String scene,
  required String theme,
  required String language,
  required double textScale,
  required String data,
  bool reducedMotion = false,
  String? section,
}) async {
  await tester.pump();
  expect(tester.takeException(), isNull, reason: name);
  final dir = _outputDir();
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
    final root = Directory('$dir/${section ?? theme}')
      ..createSync(recursive: true);
    final file = File('${root.path}${Platform.pathSeparator}$name.png');
    await file.writeAsBytes(bytes!.buffer.asUint8List(), flush: true);
  });
  final pixels = bytes!.buffer.asUint8List();
  final sha = await tester.runAsync(() async {
    // Deterministic content identity without importing a crypto package.
    return _sha256Hex(pixels);
  });
  _manifest.add({
    'file': '${section ?? theme}/$name.png',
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
    'sha256': sha,
  });
}

String _sha256Hex(List<int> data) => sha256.convert(data).toString();

Future<void> _setView(
  WidgetTester tester,
  Size logicalSize,
  double pixelRatio,
) async {
  // Lay out at the exact logical size; the requested pixel ratio is applied
  // only when rasterizing the RepaintBoundary (2x reference image).
  tester.view.physicalSize = logicalSize;
  tester.view.devicePixelRatio = 1;
  await tester.pump();
}

Future<void> _pumpShell(
  WidgetTester tester,
  _Fixture fixture, {
  required bool dark,
  required String language,
  required Size logicalSize,
  String operatingSystem = 'macos',
  double pixelRatio = 1,
  double textScale = 1,
  bool reduceMotion = false,
}) async {
  await _setView(tester, logicalSize, pixelRatio);
  await tester.pumpWidget(
    _host(
      dark: dark,
      language: language,
      size: logicalSize,
      operatingSystem: operatingSystem,
      textScale: textScale,
      disableAnimations: reduceMotion,
      child: _withHistory(
        fixture,
        P2WlanShell(
          settingsStore: fixture.settings,
          statusStore: fixture.status,
          capabilities: PlatformCapabilities.fromPlatform(
            operatingSystem == 'android' ? 'android' : operatingSystem,
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

Future<void> _pumpLogin(
  WidgetTester tester,
  _Fixture fixture, {
  required bool dark,
  required String language,
  required Size logicalSize,
  required String operatingSystem,
  double pixelRatio = 1,
  double textScale = 1,
}) async {
  await _setView(tester, logicalSize, pixelRatio);
  await tester.pumpWidget(
    _host(
      dark: dark,
      language: language,
      size: logicalSize,
      operatingSystem: operatingSystem,
      textScale: textScale,
      child: _withHistory(
        fixture,
        LoginPage(
          settingsStore: fixture.settings,
          statusStore: fixture.status,
          capabilities: PlatformCapabilities.fromPlatform(
            operatingSystem == 'android' ? 'android' : operatingSystem,
          ),
          onAuthenticated: () {},
          languageCode: language,
          themeMode: dark ? AppThemeMode.dark : AppThemeMode.light,
          controlApi: _NoopControlApi(),
        ),
      ),
    ),
  );
  await tester.pump(const Duration(milliseconds: 900));
  await tester.pumpAndSettle();
}

Future<void> _disposeFixture(WidgetTester tester, _Fixture fixture) async {
  await tester.pumpWidget(const SizedBox.shrink());
  fixture.dispose();
}

Future<void> _pumpOnboarding(
  WidgetTester tester,
  _Fixture fixture, {
  required bool dark,
  required String language,
  required Size logicalSize,
  String operatingSystem = 'macos',
  double pixelRatio = 1,
  double textScale = 1,
}) async {
  await _setView(tester, logicalSize, pixelRatio);
  await tester.pumpWidget(
    _host(
      dark: dark,
      language: language,
      size: logicalSize,
      operatingSystem: operatingSystem,
      textScale: textScale,
      child: _withHistory(
        fixture,
        OnboardingPage(
          settingsStore: fixture.settings,
          statusStore: fixture.status,
          capabilities: PlatformCapabilities.fromPlatform(
            operatingSystem == 'android' ? 'android' : operatingSystem,
          ),
          permissionCheck: () async => const PermissionPreflight(
            platform: 'macos',
            state: PermissionPreflightState.elevationRequired,
            canCreateTun: false,
            canModifyRoutes: false,
            elevationSupported: true,
            reasonCode: 'elevation_required',
            message: '',
            checks: [],
          ),
        ),
      ),
    ),
  );
  await tester.pump(const Duration(milliseconds: 300));
  await tester.pumpAndSettle();
}

Future<_Fixture> _onboardingFixture(WidgetTester tester, String language) =>
    _fixture(tester, language, onboardingCompleted: false, reachable: false);

String _oldIconSvg(String name) {
  final dir = Platform.environment['P2WLAN_FIRST_B_OLD_ICONS'];
  if (dir == null || dir.trim().isEmpty) return '';
  final file = File('${dir.trim()}/$name.svg');
  return file.existsSync() ? file.readAsStringSync() : '';
}

Widget _iconBoardSheet({
  required bool dark,
  required int sheet,
  required List<String> names,
}) {
  final theme = dark ? AppTheme.darkTheme : AppTheme.lightTheme;
  final colors = theme.extension<P2WlanColors>()!;
  final oldSvgDir = Platform.environment['P2WLAN_FIRST_B_OLD_ICONS'] ?? '';
  final hasOld = oldSvgDir.trim().isNotEmpty;
  Widget newIcon(String name, double size) {
    if (DesktopIcons.assetNames.containsKey(name)) {
      return DesktopIcon(name, size: size);
    }
    return SvgPicture.asset(
      'assets/desktop_icons/$name.svg',
      width: size,
      height: size,
      colorFilter: ColorFilter.mode(colors.textSecondary, BlendMode.srcIn),
    );
  }

  Widget cell(String label, Widget child) => SizedBox(
    width: 58,
    child: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        SizedBox(height: 28, child: Center(child: child)),
        const SizedBox(height: 2),
        Text(
          label,
          style: TextStyle(
            fontSize: 9,
            height: 1.1,
            color: colors.textMuted,
            fontFeatures: AppTokens.tabularFontFeatures,
          ),
        ),
      ],
    ),
  );
  return RepaintBoundary(
    key: _rootKey,
    child: MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: theme,
      home: Scaffold(
        backgroundColor: colors.surface,
        body: Padding(
          padding: const EdgeInsets.fromLTRB(20, 18, 20, 16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                'P2WLAN original icon family — ${dark ? 'dark' : 'light'} — sheet ${sheet + 1}/3',
                style: TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w700,
                  color: colors.textPrimary,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                hasOld
                    ? 'Per row: name · old 24px SVG · new 16 · new 18 · new 20 · new 24 (real DesktopIcon sizes)'
                    : 'Per row: name · new 16 · new 18 · new 20 · new 24 (real DesktopIcon sizes)',
                style: TextStyle(fontSize: 10.5, color: colors.textMuted),
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  const SizedBox(width: 132),
                  if (hasOld)
                    cell('old 24', const SizedBox(width: 24, height: 24)),
                  cell('new 16', const SizedBox(width: 16, height: 16)),
                  cell('new 18', const SizedBox(width: 18, height: 18)),
                  cell('new 20', const SizedBox(width: 20, height: 20)),
                  cell('new 24', const SizedBox(width: 24, height: 24)),
                ],
              ),
              const SizedBox(height: 4),
              for (final name in names) ...[
                Container(
                  padding: const EdgeInsets.symmetric(vertical: 5),
                  decoration: BoxDecoration(
                    border: Border(
                      top: BorderSide(color: colors.divider, width: 1),
                    ),
                  ),
                  child: Row(
                    children: [
                      SizedBox(
                        width: 132,
                        child: Text(
                          name,
                          style: TextStyle(
                            fontSize: 11,
                            color: colors.textSecondary,
                            fontFeatures: AppTokens.tabularFontFeatures,
                          ),
                        ),
                      ),
                      if (hasOld)
                        cell(
                          '',
                          SvgPicture.string(
                            _oldIconSvg(name),
                            width: 24,
                            height: 24,
                            colorFilter: ColorFilter.mode(
                              colors.textSecondary,
                              BlendMode.srcIn,
                            ),
                          ),
                        ),
                      cell('', newIcon(name, 16)),
                      cell('', newIcon(name, 18)),
                      cell('', newIcon(name, 20)),
                      cell('', newIcon(name, 24)),
                    ],
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    ),
  );
}

void main() {
  setUpAll(_loadFonts);

  testWidgets('first B shell visual evidence', (tester) async {
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    debugDisableShadows = false;
    try {
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      for (final dark in [false, true]) {
        final theme = dark ? 'dark' : 'light';
        final zeroZh = await _fixture(tester, 'zh-Hans', mode: 'zero');
        await _pumpShell(
          tester,
          zeroZh,
          dark: dark,
          language: 'zh-Hans',
          logicalSize: const Size(1080, 752),
          pixelRatio: 2,
        );
        expect(
          tester.takeException(),
          isNull,
          reason: 'reference shell $theme',
        );
        await _capture(
          tester,
          '01_home_zh_$theme',
          logicalSize: const Size(1080, 752),
          pixelRatio: 2,
          scene: 'shell reference 1080x752 zero devices/no rate',
          theme: theme,
          language: 'zh-Hans',
          textScale: 1,
          data: 'zero-devices-no-rate-synthetic',
        );
        await _disposeFixture(tester, zeroZh);
      }

      final dataZh = await _fixture(tester, 'zh-Hans');
      await _pumpShell(
        tester,
        dataZh,
        dark: false,
        language: 'zh-Hans',
        logicalSize: const Size(1080, 752),
        pixelRatio: 2,
      );
      expect(tester.takeException(), isNull);
      await _capture(
        tester,
        '01_home_data_zh_light',
        logicalSize: const Size(1080, 752),
        pixelRatio: 2,
        scene: 'shell home with synthetic fixtures',
        theme: 'light',
        language: 'zh-Hans',
        textScale: 1,
        data: 'two-peers-synthetic',
      );
      await _disposeFixture(tester, dataZh);

      final minZh = await _fixture(tester, 'zh-Hans');
      await _pumpShell(
        tester,
        minZh,
        dark: true,
        language: 'zh-Hans',
        logicalSize: const Size(680, 500),
      );
      expect(tester.takeException(), isNull);
      await _capture(
        tester,
        'shell_min_680x500_zh_dark',
        logicalSize: const Size(680, 500),
        pixelRatio: 1,
        scene: 'shell minimum window dark',
        theme: 'dark',
        language: 'zh-Hans',
        textScale: 1,
        data: 'two-peers-synthetic',
      );
      await _disposeFixture(tester, minZh);

      final bigZh = await _fixture(tester, 'zh-Hans');
      await _pumpShell(
        tester,
        bigZh,
        dark: false,
        language: 'zh-Hans',
        logicalSize: const Size(680, 500),
        textScale: 2,
      );
      expect(tester.takeException(), isNull);
      await _capture(
        tester,
        'shell_min_680x500_zh_light_200',
        logicalSize: const Size(680, 500),
        pixelRatio: 1,
        scene: 'shell minimum window 200%',
        theme: 'light',
        language: 'zh-Hans',
        textScale: 2,
        data: 'two-peers-synthetic',
      );
      await _disposeFixture(tester, bigZh);

      final longEn = await _fixture(tester, 'en', mode: 'long');
      await _pumpShell(
        tester,
        longEn,
        dark: true,
        language: 'en',
        logicalSize: const Size(1280, 800),
      );
      expect(tester.takeException(), isNull);
      await _capture(
        tester,
        'shell_long_1280x800_en_dark',
        logicalSize: const Size(1280, 800),
        pixelRatio: 1,
        scene: 'shell dark long names',
        theme: 'dark',
        language: 'en',
        textScale: 1,
        data: 'long-names-synthetic',
      );
      await _disposeFixture(tester, longEn);

      for (final item in const [
        ('zh-Hant', 'zh_hant'),
        ('ja', 'ja'),
        ('ko', 'ko'),
        ('en', 'en'),
      ]) {
        await tester.pumpWidget(const SizedBox.shrink());
        final f = await _fixture(tester, item.$1);
        await _pumpShell(
          tester,
          f,
          dark: false,
          language: item.$1,
          logicalSize: const Size(1080, 752),
        );
        expect(tester.takeException(), isNull, reason: 'lang ${item.$1}');
        await _capture(
          tester,
          'shell_lang_${item.$2}_light',
          logicalSize: const Size(1080, 752),
          pixelRatio: 1,
          scene: 'shell locale ${item.$2}',
          theme: 'light',
          language: item.$1,
          textScale: 1,
          data: 'two-peers-synthetic',
        );
        await _disposeFixture(tester, f);
      }

      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      for (final dark in [false, true]) {
        final mobile = await _fixture(tester, dark ? 'en' : 'zh-Hans');
        await _pumpShell(
          tester,
          mobile,
          dark: dark,
          language: dark ? 'en' : 'zh-Hans',
          logicalSize: const Size(390, 844),
          operatingSystem: 'android',
        );
        expect(tester.takeException(), isNull);
        await _capture(
          tester,
          'shell_mobile_390x844_${dark ? 'en_dark' : 'zh_light'}',
          logicalSize: const Size(390, 844),
          pixelRatio: 1,
          scene: 'mobile shell home',
          theme: dark ? 'dark' : 'light',
          language: dark ? 'en' : 'zh-Hans',
          textScale: 1,
          data: 'two-peers-synthetic',
        );
        await _disposeFixture(tester, mobile);
      }
    } finally {
      debugDisableShadows = true;
      debugDefaultTargetPlatformOverride = null;
    }
  });

  testWidgets('first B login, register and address error visual evidence', (
    tester,
  ) async {
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    debugDisableShadows = false;
    try {
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      for (final dark in [false, true]) {
        final theme = dark ? 'dark' : 'light';
        final f = await _fixture(tester, 'zh-Hans', authenticated: false);
        await _pumpLogin(
          tester,
          f,
          dark: dark,
          language: 'zh-Hans',
          logicalSize: const Size(1080, 752),
          operatingSystem: 'macos',
          pixelRatio: 2,
        );
        expect(tester.takeException(), isNull, reason: 'login $theme');
        await _capture(
          tester,
          '21_login_zh_$theme',
          logicalSize: const Size(1080, 752),
          pixelRatio: 2,
          scene: 'login reference',
          theme: theme,
          language: 'zh-Hans',
          textScale: 1,
          data: 'login-fixture-synthetic',
        );
        await tester.tap(find.byKey(const ValueKey('login-mode-toggle')));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull, reason: 'register $theme');
        await _capture(
          tester,
          '22_register_zh_$theme',
          logicalSize: const Size(1080, 752),
          pixelRatio: 2,
          scene: 'register reference',
          theme: theme,
          language: 'zh-Hans',
          textScale: 1,
          data: 'login-fixture-synthetic',
        );
        await tester.tap(find.byKey(const ValueKey('login-mode-toggle')));
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byKey(const ValueKey('login-server')),
          'https://',
        );
        await tester.enterText(
          find.byKey(const ValueKey('login-identifier')),
          'demo@example.test',
        );
        await tester.enterText(
          find.byKey(const ValueKey('login-password')),
          'fixture-pass',
        );
        await tester.tap(find.byKey(const ValueKey('login-submit')));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull, reason: 'address error $theme');
        await _capture(
          tester,
          '32_login_address_error_zh_$theme',
          logicalSize: const Size(1080, 752),
          pixelRatio: 2,
          scene: 'login server address error reference',
          theme: theme,
          language: 'zh-Hans',
          textScale: 1,
          data: 'login-fixture-synthetic',
        );
        await _disposeFixture(tester, f);
      }

      final big = await _fixture(tester, 'zh-Hans', authenticated: false);
      await _pumpLogin(
        tester,
        big,
        dark: false,
        language: 'zh-Hans',
        logicalSize: const Size(1080, 752),
        operatingSystem: 'macos',
        textScale: 2,
      );
      expect(tester.takeException(), isNull);
      await _capture(
        tester,
        'login_wide_1080x752_zh_light_200',
        logicalSize: const Size(1080, 752),
        pixelRatio: 1,
        scene: 'wide login 200%',
        theme: 'light',
        language: 'zh-Hans',
        textScale: 2,
        data: 'login-fixture-synthetic',
      );
      await _disposeFixture(tester, big);

      for (final item in const [
        ('zh-Hant', 'zh_hant'),
        ('ja', 'ja'),
        ('ko', 'ko'),
        ('en', 'en'),
      ]) {
        await tester.pumpWidget(const SizedBox.shrink());
        final f = await _fixture(tester, item.$1, authenticated: false);
        await _pumpLogin(
          tester,
          f,
          dark: false,
          language: item.$1,
          logicalSize: const Size(1080, 752),
          operatingSystem: 'macos',
        );
        expect(tester.takeException(), isNull, reason: 'login lang ${item.$1}');
        await _capture(
          tester,
          'login_lang_${item.$2}_light',
          logicalSize: const Size(1080, 752),
          pixelRatio: 1,
          scene: 'login locale ${item.$2}',
          theme: 'light',
          language: item.$1,
          textScale: 1,
          data: 'login-fixture-synthetic',
        );
        await _disposeFixture(tester, f);
      }

      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      for (final dark in [false, true]) {
        final mobile = await _fixture(
          tester,
          dark ? 'en' : 'zh-Hans',
          authenticated: false,
        );
        await _pumpLogin(
          tester,
          mobile,
          dark: dark,
          language: dark ? 'en' : 'zh-Hans',
          logicalSize: const Size(390, 844),
          operatingSystem: 'android',
        );
        expect(tester.takeException(), isNull);
        await _capture(
          tester,
          'login_mobile_390x844_${dark ? 'en_dark' : 'zh_light'}',
          logicalSize: const Size(390, 844),
          pixelRatio: 1,
          scene: 'mobile login',
          theme: dark ? 'dark' : 'light',
          language: dark ? 'en' : 'zh-Hans',
          textScale: 1,
          data: 'login-fixture-synthetic',
        );
        await _disposeFixture(tester, mobile);
      }
    } finally {
      debugDisableShadows = true;
      debugDefaultTargetPlatformOverride = null;
    }
  });

  testWidgets('first B onboarding visual evidence', (tester) async {
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    debugDisableShadows = false;
    try {
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      for (final dark in [false, true]) {
        final theme = dark ? 'dark' : 'light';
        final f = await _onboardingFixture(tester, 'zh-Hans');
        await _pumpOnboarding(
          tester,
          f,
          dark: dark,
          language: 'zh-Hans',
          logicalSize: const Size(1080, 752),
          pixelRatio: 2,
        );
        expect(tester.takeException(), isNull, reason: 'onboarding $theme');
        await _capture(
          tester,
          '23_onboarding_permission_zh_$theme',
          logicalSize: const Size(1080, 752),
          pixelRatio: 2,
          scene: 'first-use permission reference',
          theme: theme,
          language: 'zh-Hans',
          textScale: 1,
          data: 'permission-preflight-synthetic',
        );
        await _disposeFixture(tester, f);
      }

      final mobile = await _onboardingFixture(tester, 'zh-Hans');
      await _pumpOnboarding(
        tester,
        mobile,
        dark: false,
        language: 'zh-Hans',
        logicalSize: const Size(390, 844),
        operatingSystem: 'android',
      );
      expect(tester.takeException(), isNull);
      await _capture(
        tester,
        'onboarding_mobile_390x844_zh_light',
        logicalSize: const Size(390, 844),
        pixelRatio: 1,
        scene: 'mobile first-use permission',
        theme: 'light',
        language: 'zh-Hans',
        textScale: 1,
        data: 'permission-preflight-synthetic',
      );
      await _disposeFixture(tester, mobile);
    } finally {
      debugDisableShadows = true;
      debugDefaultTargetPlatformOverride = null;
    }
  });

  testWidgets('first B icon boards', (tester) async {
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final dir = _outputDir();
    if (dir == null) return;
    final names =
        Directory('assets/desktop_icons')
            .listSync()
            .whereType<File>()
            .where((f) => f.path.endsWith('.svg'))
            .map((f) => f.uri.pathSegments.last.replaceAll('.svg', ''))
            .toList()
          ..sort();
    const chunk = 16;
    for (final dark in [false, true]) {
      for (var sheet = 0; sheet * chunk < names.length; sheet++) {
        final slice = names.skip(sheet * chunk).take(chunk).toList();
        await _setView(tester, const Size(560, 1080), 2);
        await tester.pumpWidget(
          _iconBoardSheet(dark: dark, sheet: sheet, names: slice),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        await _capture(
          tester,
          'icons_${dark ? 'dark' : 'light'}_${sheet + 1}',
          logicalSize: const Size(560, 1080),
          pixelRatio: 2,
          scene: 'icon board ${dark ? 'dark' : 'light'} ${sheet + 1}',
          theme: dark ? 'dark' : 'light',
          language: 'zh-Hans',
          textScale: 1,
          data: 'packaged-svg-assets',
          section: 'icons',
        );
      }
    }
  });

  testWidgets('first polish B hover, focus and stress visual evidence', (
    tester,
  ) async {
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    debugDisableShadows = false;
    try {
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: const Offset(1, 1));
      addTearDown(mouse.removePointer);

      Finder shellRow(P2WlanSection section) {
        final rail = find.byKey(ValueKey(section));
        if (rail.evaluate().isNotEmpty) return rail;
        return find.byKey(ValueKey('sidebar-${section.name}'));
      }

      Future<void> captureHover(
        String name,
        Size size,
        bool dark, {
        double textScale = 1,
        String language = 'zh-Hans',
        String data = 'two-peers-synthetic',
        String scene = 'hover evidence',
      }) => _capture(
        tester,
        name,
        logicalSize: size,
        pixelRatio: 1,
        scene: scene,
        theme: dark ? 'dark' : 'light',
        language: language,
        textScale: textScale,
        data: data,
        section: 'hover',
      );

      // Shell: sidebar/rail rows, fast cross-row reversal, header action
      // hover and keyboard focus at both reference windows, light and dark.
      for (final dark in [false, true]) {
        for (final (size, label) in const [
          (Size(1080, 752), '1080x752'),
          (Size(866, 575), '866x575'),
        ]) {
          final f = await _fixture(tester, 'zh-Hans');
          await _pumpShell(
            tester,
            f,
            dark: dark,
            language: 'zh-Hans',
            logicalSize: size,
          );
          expect(tester.takeException(), isNull);
          final devices = shellRow(P2WlanSection.devices);
          final rooms = shellRow(P2WlanSection.interconnect);
          expect(devices, findsOneWidget);
          final outside = Offset(size.width - 4, size.height - 4);

          await mouse.moveTo(tester.getCenter(devices));
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 16));
          await captureHover(
            'shell_${label}_${dark ? 'dark' : 'light'}_enter_16ms',
            size,
            dark,
            scene: 'row hover enter (16/130 ms)',
          );
          await tester.pump(const Duration(milliseconds: 49));
          await captureHover(
            'shell_${label}_${dark ? 'dark' : 'light'}_enter_65ms',
            size,
            dark,
            scene: 'row hover enter (65/130 ms)',
          );
          await tester.pumpAndSettle();
          await captureHover(
            'shell_${label}_${dark ? 'dark' : 'light'}_hover_settled',
            size,
            dark,
            scene: 'row hover settled',
          );
          await mouse.moveTo(outside);
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 24));
          await captureHover(
            'shell_${label}_${dark ? 'dark' : 'light'}_leave_24ms',
            size,
            dark,
            scene: 'row hover leave (24/130 ms)',
          );
          await tester.pumpAndSettle();
          await captureHover(
            'shell_${label}_${dark ? 'dark' : 'light'}_leave_rest',
            size,
            dark,
            scene: 'row hover rest after leave',
          );

          // Fast cross-row pass and immediate reversal before either fade ends.
          await mouse.moveTo(tester.getCenter(devices));
          await tester.pumpAndSettle();
          if (rooms.evaluate().isNotEmpty) {
            await mouse.moveTo(tester.getCenter(rooms));
            await tester.pump();
            await tester.pump(const Duration(milliseconds: 16));
            await captureHover(
              'shell_${label}_${dark ? 'dark' : 'light'}_cross_row_mid',
              size,
              dark,
              scene: 'fast cross-row fade in/out',
            );
            await mouse.moveTo(tester.getCenter(devices));
            await tester.pump();
            await tester.pump(const Duration(milliseconds: 16));
            await captureHover(
              'shell_${label}_${dark ? 'dark' : 'light'}_cross_row_reverse',
              size,
              dark,
              scene: 'cross-row reversal from current fill',
            );
            await tester.pumpAndSettle();
            await captureHover(
              'shell_${label}_${dark ? 'dark' : 'light'}_cross_row_settled',
              size,
              dark,
              scene: 'cross-row settled',
            );
          }

          final refresh = find.byKey(const Key('shell-refresh'));
          if (refresh.evaluate().isNotEmpty) {
            await mouse.moveTo(tester.getCenter(refresh));
            await tester.pump();
            await tester.pump(const Duration(milliseconds: 65));
            await captureHover(
              'shell_${label}_${dark ? 'dark' : 'light'}_header_refresh_mid',
              size,
              dark,
              scene: 'header refresh hover mid-fade',
            );
            await tester.pumpAndSettle();
            await captureHover(
              'shell_${label}_${dark ? 'dark' : 'light'}_header_refresh_settled',
              size,
              dark,
              scene: 'header refresh hover settled',
            );
            await mouse.moveTo(outside);
            await tester.pumpAndSettle();
          }
          final diagnostics = find.byKey(
            const Key('shell-desktop-diagnostics'),
          );
          if (diagnostics.evaluate().isNotEmpty) {
            await mouse.moveTo(tester.getCenter(diagnostics));
            await tester.pump();
            await tester.pump(const Duration(milliseconds: 65));
            await captureHover(
              'shell_${label}_${dark ? 'dark' : 'light'}_header_diagnostics_hover',
              size,
              dark,
              scene: 'header diagnostics hover',
            );
            await tester.pumpAndSettle();
            await mouse.moveTo(outside);
            await tester.pumpAndSettle();
          }
          final compactStatus = find.byKey(
            const Key('compact-sidebar-status-target'),
          );
          if (compactStatus.evaluate().isNotEmpty) {
            await mouse.moveTo(tester.getCenter(compactStatus));
            await tester.pump();
            await tester.pump(const Duration(milliseconds: 65));
            await captureHover(
              'shell_${label}_${dark ? 'dark' : 'light'}_rail_status_hover',
              size,
              dark,
              scene: 'compact rail status hover',
            );
            await tester.pumpAndSettle();
            await mouse.moveTo(outside);
            await tester.pumpAndSettle();
          }

          // Keyboard focus ring on the first row; geometry must stay identical.
          final beforeRect = tester.getRect(devices);
          final focusTarget =
              find
                  .descendant(of: devices, matching: find.byType(Text))
                  .evaluate()
                  .isNotEmpty
              ? find.descendant(of: devices, matching: find.byType(Text)).first
              : find
                    .descendant(of: devices, matching: find.byType(DesktopIcon))
                    .first;
          Focus.of(tester.element(focusTarget)).requestFocus();
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 16));
          expect(tester.getRect(devices), beforeRect);
          await captureHover(
            'shell_${label}_${dark ? 'dark' : 'light'}_keyboard_focus',
            size,
            dark,
            scene: 'row keyboard focus ring (no layout shift)',
          );
          FocusManager.instance.primaryFocus?.unfocus();
          await tester.pumpAndSettle();
          await _disposeFixture(tester, f);
        }
      }

      // Long copy and 200% large text at the narrow window.
      final longEn = await _fixture(tester, 'en', mode: 'long');
      await _pumpShell(
        tester,
        longEn,
        dark: false,
        language: 'en',
        logicalSize: const Size(866, 575),
      );
      await mouse.moveTo(tester.getCenter(shellRow(P2WlanSection.devices)));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 65));
      await captureHover(
        'shell_866x575_light_long_copy_hover',
        const Size(866, 575),
        false,
        language: 'en',
        data: 'long-copy-synthetic',
        scene: 'narrow window with long synthetic copy and row hover',
      );
      await tester.pumpAndSettle();
      await mouse.moveTo(const Offset(860, 570));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      await _disposeFixture(tester, longEn);

      final big = await _fixture(tester, 'zh-Hans');
      await _pumpShell(
        tester,
        big,
        dark: true,
        language: 'zh-Hans',
        logicalSize: const Size(866, 575),
        textScale: 2,
      );
      await mouse.moveTo(tester.getCenter(shellRow(P2WlanSection.devices)));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 65));
      await captureHover(
        'shell_866x575_dark_large_text_hover',
        const Size(866, 575),
        true,
        textScale: 2,
        scene: 'narrow window 200% large text dark row hover',
      );
      await tester.pumpAndSettle();
      await mouse.moveTo(const Offset(860, 570));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      await _disposeFixture(tester, big);

      // Login: submit/mode/theme controls and language select menu hover.
      for (final dark in [false, true]) {
        final f = await _fixture(tester, 'zh-Hans', authenticated: false);
        await _pumpLogin(
          tester,
          f,
          dark: dark,
          language: 'zh-Hans',
          logicalSize: const Size(1080, 752),
          operatingSystem: 'macos',
        );
        expect(tester.takeException(), isNull);
        final submit = find.byKey(const Key('login-submit'));
        await mouse.moveTo(tester.getCenter(submit));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 65));
        await captureHover(
          'login_1080x752_${dark ? 'dark' : 'light'}_submit_hover',
          const Size(1080, 752),
          dark,
          scene: 'login submit hover',
        );
        await tester.pumpAndSettle();
        final mode = find.byKey(const Key('login-mode-toggle'));
        await mouse.moveTo(tester.getCenter(mode));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 65));
        await captureHover(
          'login_1080x752_${dark ? 'dark' : 'light'}_mode_hover',
          const Size(1080, 752),
          dark,
          scene: 'login mode link hover',
        );
        await tester.pumpAndSettle();
        final themeToggle = find.byKey(const ValueKey('login-theme-toggle'));
        await mouse.moveTo(tester.getCenter(themeToggle));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 65));
        await captureHover(
          'login_1080x752_${dark ? 'dark' : 'light'}_theme_hover',
          const Size(1080, 752),
          dark,
          scene: 'login theme toggle hover',
        );
        await tester.pumpAndSettle();

        final select = find.descendant(
          of: find.byKey(const ValueKey('login-language-select')),
          matching: find.byType(OutlinedButton),
        );
        await mouse.moveTo(tester.getCenter(select));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 65));
        await captureHover(
          'login_1080x752_${dark ? 'dark' : 'light'}_select_hover',
          const Size(1080, 752),
          dark,
          scene: 'login language select hover',
        );
        await tester.pumpAndSettle();
        await tester.tap(select);
        await tester.pumpAndSettle();
        final option = find.byKey(
          const ValueKey<Object>(('app-select-option-surface', 'en')),
        );
        expect(option, findsOneWidget);
        await mouse.moveTo(tester.getCenter(option));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 16));
        await captureHover(
          'login_1080x752_${dark ? 'dark' : 'light'}_menu_hover_16ms',
          const Size(1080, 752),
          dark,
          scene: 'AppSelect popover row hover (16 ms)',
        );
        await tester.pump(const Duration(milliseconds: 49));
        await captureHover(
          'login_1080x752_${dark ? 'dark' : 'light'}_menu_hover_65ms',
          const Size(1080, 752),
          dark,
          scene: 'AppSelect popover row hover (65 ms)',
        );
        await tester.pumpAndSettle();
        await captureHover(
          'login_1080x752_${dark ? 'dark' : 'light'}_menu_hover_settled',
          const Size(1080, 752),
          dark,
          scene: 'AppSelect popover row hover settled',
        );
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
        await mouse.moveTo(const Offset(1076, 748));
        await tester.pumpAndSettle();
        await _disposeFixture(tester, f);
      }

      final loginNarrow = await _fixture(
        tester,
        'zh-Hans',
        authenticated: false,
      );
      await _pumpLogin(
        tester,
        loginNarrow,
        dark: false,
        language: 'zh-Hans',
        logicalSize: const Size(866, 575),
        operatingSystem: 'macos',
      );
      await mouse.moveTo(
        tester.getCenter(find.byKey(const Key('login-submit'))),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 65));
      await captureHover(
        'login_866x575_light_submit_hover',
        const Size(866, 575),
        false,
        scene: 'login narrow window submit hover',
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      await _disposeFixture(tester, loginNarrow);

      // Onboarding: primary hover + language menu at both themes/narrow.
      for (final dark in [false, true]) {
        final f = await _onboardingFixture(tester, 'zh-Hans');
        await _pumpOnboarding(
          tester,
          f,
          dark: dark,
          language: 'zh-Hans',
          logicalSize: const Size(1080, 752),
        );
        final primary = find
            .descendant(
              of: find.byType(OnboardingPage),
              matching: find.byType(FilledButton),
            )
            .last;
        await mouse.moveTo(tester.getCenter(primary));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 65));
        await captureHover(
          'onboarding_1080x752_${dark ? 'dark' : 'light'}_primary_hover',
          const Size(1080, 752),
          dark,
          scene: 'onboarding primary action hover',
        );
        await tester.pumpAndSettle();
        await mouse.moveTo(const Offset(1076, 748));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        await _disposeFixture(tester, f);
      }

      final onboardingNarrow = await _onboardingFixture(tester, 'zh-Hans');
      await _pumpOnboarding(
        tester,
        onboardingNarrow,
        dark: true,
        language: 'zh-Hans',
        logicalSize: const Size(866, 575),
      );
      final narrowPrimary = find
          .descendant(
            of: find.byType(OnboardingPage),
            matching: find.byType(FilledButton),
          )
          .last;
      await mouse.moveTo(tester.getCenter(narrowPrimary));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 65));
      await captureHover(
        'onboarding_866x575_dark_primary_hover',
        const Size(866, 575),
        true,
        scene: 'onboarding narrow dark primary hover',
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      await _disposeFixture(tester, onboardingNarrow);

      // Shared dialog and button hover/focus states.
      for (final dark in [false, true]) {
        await _setView(tester, const Size(1080, 752), 1);
        await tester.pumpWidget(
          _host(
            dark: dark,
            language: 'zh-Hans',
            size: const Size(1080, 752),
            operatingSystem: 'macos',
            child: Builder(
              builder: (context) => Center(
                child: FilledButton(
                  key: const Key('polish-open-dialog'),
                  onPressed: () {
                    showDialog<void>(
                      context: context,
                      builder: (ctx) => AlertDialog(
                        title: const Text('放弃未保存的更改？'),
                        content: const Text('合成文案：此操作不会保存当前草稿。'),
                        actions: [
                          TextButton(
                            key: const Key('polish-dialog-cancel'),
                            onPressed: () => Navigator.of(ctx).pop(),
                            child: const Text('继续编辑'),
                          ),
                          FilledButton(
                            key: const Key('polish-dialog-confirm'),
                            onPressed: () => Navigator.of(ctx).pop(),
                            child: const Text('放弃更改'),
                          ),
                        ],
                      ),
                    );
                  },
                  child: const Text('打开弹窗'),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('polish-open-dialog')));
        await tester.pumpAndSettle();
        final cancel = find.byKey(const Key('polish-dialog-cancel'));
        await mouse.moveTo(tester.getCenter(cancel));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 65));
        await captureHover(
          'dialog_1080x752_${dark ? 'dark' : 'light'}_cancel_hover',
          const Size(1080, 752),
          dark,
          scene: 'shared dialog button hover',
        );
        await tester.pumpAndSettle();
        final confirm = find.byKey(const Key('polish-dialog-confirm'));
        Focus.of(
          tester.element(
            find.descendant(of: confirm, matching: find.byType(Text)).first,
          ),
        ).requestFocus();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 16));
        await captureHover(
          'dialog_1080x752_${dark ? 'dark' : 'light'}_confirm_focus',
          const Size(1080, 752),
          dark,
          scene: 'shared dialog keyboard focus ring',
        );
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
        await mouse.moveTo(const Offset(1076, 748));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
      }
    } finally {
      debugDisableShadows = true;
      debugDefaultTargetPlatformOverride = null;
    }
  });

  tearDownAll(() async {
    final dir = _outputDir();
    if (dir == null) return;
    final root = Directory(dir)..createSync(recursive: true);
    await File('${root.path}/manifest.json').writeAsString(
      const JsonEncoder.withIndent('  ').convert({
        'generated_for':
            'first design B external evidence; synthetic fixtures only',
        'note':
            'Production P2wlanShell/LoginPage/OnboardingPage and packaged icons '
            'rendered in Flutter test renderer; system CJK fallback fonts are used '
            'only when capturing local evidence; no real account/network/clipboard/'
            'daemon/user paths.',
        'images': _manifest,
      }),
    );
  });
}
