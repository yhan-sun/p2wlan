import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:p2wlan_flutter_client/app/app_localization.dart';
import 'package:p2wlan_flutter_client/app/app_strings.dart';
import 'package:p2wlan_flutter_client/app/app_theme.dart';
import 'package:p2wlan_flutter_client/app/navigation.dart';
import 'package:p2wlan_flutter_client/core/api/control_api.dart';
import 'package:p2wlan_flutter_client/core/api/diagnostics_api.dart';
import 'package:p2wlan_flutter_client/core/capabilities/platform_capabilities.dart';
import 'package:p2wlan_flutter_client/core/models/diagnostics_models.dart';
import 'package:p2wlan_flutter_client/core/security/secure_token_repository.dart';
import 'package:p2wlan_flutter_client/core/state/settings_store.dart';
import 'package:p2wlan_flutter_client/core/state/status_store.dart';
import 'package:p2wlan_flutter_client/core/traffic/traffic_history_store.dart';
import 'package:p2wlan_flutter_client/features/auth/login_page.dart';
import 'package:p2wlan_flutter_client/shared/widgets/traffic_history_scope.dart';

const _rootKey = ValueKey('compact-b-visual-root');
const _fixtureServer = 'https://control.example.com';

String? _outputDir() {
  final v = Platform.environment['P2WLAN_COMPACT_B_DIR'];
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
  DateTime? get lastSuccessfulStatusAt => DateTime.utc(2026, 12, 27, 12);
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
}) async {
  final result = await tester.runAsync(() async {
    final dir = Directory.systemTemp.createTempSync('p2wlan_compact_b_');
    final settings = SettingsStore(
      settingsFile: File('${dir.path}/settings.json'),
      tokenRepository: InMemorySecureTokenRepository(),
      resolveSystemLanguageCode: () => language,
    );
    await settings.load();
    await settings.updateSettings(
      settings.settings.copyWith(
        controlServer: _fixtureServer,
        languageCode: language,
        authToken: 'fixture-token',
        accountEmail: 'demo@example.test',
        accountUsername: 'demo',
        deviceName: 'demo-macbook',
        onboardingCompleted: true,
      ),
    );
    return _Fixture(
      dir,
      settings,
      _VisualStatus(
        settings,
        snapshotValue: _snapshot(mode: mode),
        reachable: true,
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
    final root = Directory(dir)..createSync(recursive: true);
    final file = File('${root.path}${Platform.pathSeparator}$name.png');
    await file.writeAsBytes(bytes!.buffer.asUint8List(), flush: true);
  });
  final pixels = bytes!.buffer.asUint8List();
  final sha = await tester.runAsync(() async {
    // Deterministic content identity without importing a crypto package.
    return _sha256Hex(pixels);
  });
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

void main() {
  setUpAll(_loadFonts);

  testWidgets('compact B shell visual evidence', (tester) async {
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    debugDisableShadows = false;
    try {
      // Reference: 1080x752 logical, 2x pixels, Chinese light, zero devices/no rate.
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      final zeroZh = await _fixture(tester, 'zh-Hans', mode: 'zero');
      await _pumpShell(
        tester,
        zeroZh,
        dark: false,
        language: 'zh-Hans',
        logicalSize: const Size(1080, 752),
        pixelRatio: 2,
      );
      expect(tester.takeException(), isNull, reason: 'reference shell');
      await _capture(
        tester,
        'shell_reference_1080x752_zh_light_zero',
        logicalSize: const Size(1080, 752),
        pixelRatio: 2,
        scene: 'shell reference zero devices/no rate',
        theme: 'light',
        language: 'zh-Hans',
        textScale: 1,
        data: 'zero-devices-no-rate-synthetic',
      );
      // Navigation to Devices and Settings on the same production shell.
      await tester.tap(find.byKey(const ValueKey('sidebar-devices')));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      await _capture(
        tester,
        'shell_devices_1080x752_zh_light',
        logicalSize: const Size(1080, 752),
        pixelRatio: 2,
        scene: 'shell devices route',
        theme: 'light',
        language: 'zh-Hans',
        textScale: 1,
        data: 'zero-devices-no-rate-synthetic',
      );
      await tester.tap(find.byKey(const ValueKey('sidebar-home')));
      await tester.pumpAndSettle();
      await _disposeFixture(tester, zeroZh);

      // 1280x800 data + long names / dark / five languages.
      final dataZh = await _fixture(tester, 'zh-Hans');
      await _pumpShell(
        tester,
        dataZh,
        dark: false,
        language: 'zh-Hans',
        logicalSize: const Size(1280, 800),
      );
      expect(tester.takeException(), isNull);
      await _capture(
        tester,
        'shell_data_1280x800_zh_light',
        logicalSize: const Size(1280, 800),
        pixelRatio: 1,
        scene: 'shell home data',
        theme: 'light',
        language: 'zh-Hans',
        textScale: 1,
        data: 'two-peers-synthetic',
      );
      await tester.tap(find.byKey(const ValueKey('sidebar-settings')));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      await _capture(
        tester,
        'shell_settings_1280x800_zh_light',
        logicalSize: const Size(1280, 800),
        pixelRatio: 1,
        scene: 'shell settings route',
        theme: 'light',
        language: 'zh-Hans',
        textScale: 1,
        data: 'two-peers-synthetic',
      );
      await _disposeFixture(tester, dataZh);

      // Minimum window light zh.
      final minZh = await _fixture(tester, 'zh-Hans');
      await _pumpShell(
        tester,
        minZh,
        dark: false,
        language: 'zh-Hans',
        logicalSize: const Size(680, 500),
      );
      expect(tester.takeException(), isNull);
      await _capture(
        tester,
        'shell_min_680x500_zh_light',
        logicalSize: const Size(680, 500),
        pixelRatio: 1,
        scene: 'shell minimum window',
        theme: 'light',
        language: 'zh-Hans',
        textScale: 1,
        data: 'two-peers-synthetic',
      );
      await _disposeFixture(tester, minZh);

      // Minimum window 200% Chinese light.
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

      // Dark English long names.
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

      final longMin = await _fixture(tester, 'en', mode: 'long');
      await _pumpShell(
        tester,
        longMin,
        dark: true,
        language: 'en',
        logicalSize: const Size(680, 500),
      );
      expect(tester.takeException(), isNull);
      await _capture(
        tester,
        'shell_min_680x500_en_dark_long',
        logicalSize: const Size(680, 500),
        pixelRatio: 1,
        scene: 'shell minimum window dark long names',
        theme: 'dark',
        language: 'en',
        textScale: 1,
        data: 'long-names-synthetic',
      );
      await _disposeFixture(tester, longMin);

      // Five-language coverage (zh-Hant/ja/ko; zh/en above).
      for (final item in const [
        ('zh-Hant', 'zh_hant', false),
        ('ja', 'ja', false),
        ('ko', 'ko', false),
        ('en', 'en', false),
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
          'shell_lang_1080x752_${item.$2}_light',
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

      // Real mobile shell (Android capabilities + real P2WlanShell).
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      final mobileZh = await _fixture(tester, 'zh-Hans');
      await _pumpShell(
        tester,
        mobileZh,
        dark: false,
        language: 'zh-Hans',
        logicalSize: const Size(390, 844),
        operatingSystem: 'android',
      );
      expect(tester.takeException(), isNull);
      await _capture(
        tester,
        'shell_mobile_390x844_zh_light',
        logicalSize: const Size(390, 844),
        pixelRatio: 1,
        scene: 'mobile shell home',
        theme: 'light',
        language: 'zh-Hans',
        textScale: 1,
        data: 'two-peers-synthetic',
      );
      await _disposeFixture(tester, mobileZh);

      final mobileEn = await _fixture(tester, 'en');
      await _pumpShell(
        tester,
        mobileEn,
        dark: true,
        language: 'en',
        logicalSize: const Size(390, 844),
        operatingSystem: 'android',
      );
      expect(tester.takeException(), isNull);
      await _capture(
        tester,
        'shell_mobile_390x844_en_dark',
        logicalSize: const Size(390, 844),
        pixelRatio: 1,
        scene: 'mobile shell home dark',
        theme: 'dark',
        language: 'en',
        textScale: 1,
        data: 'two-peers-synthetic',
      );
      await _disposeFixture(tester, mobileEn);
    } finally {
      debugDisableShadows = true;
      debugDefaultTargetPlatformOverride = null;
    }
  });

  testWidgets('compact B login visual evidence', (tester) async {
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    debugDisableShadows = false;
    try {
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      final wideZh = await _fixture(tester, 'zh-Hans');
      await _pumpLogin(
        tester,
        wideZh,
        dark: false,
        language: 'zh-Hans',
        logicalSize: const Size(1280, 800),
        operatingSystem: 'macos',
      );
      expect(tester.takeException(), isNull);
      await _capture(
        tester,
        'login_wide_1280x800_zh_light',
        logicalSize: const Size(1280, 800),
        pixelRatio: 1,
        scene: 'wide login',
        theme: 'light',
        language: 'zh-Hans',
        textScale: 1,
        data: 'login-fixture-synthetic',
      );
      await _disposeFixture(tester, wideZh);

      final wideEn = await _fixture(tester, 'en');
      await _pumpLogin(
        tester,
        wideEn,
        dark: true,
        language: 'en',
        logicalSize: const Size(1280, 800),
        operatingSystem: 'macos',
      );
      expect(tester.takeException(), isNull);
      await _capture(
        tester,
        'login_wide_1280x800_en_dark',
        logicalSize: const Size(1280, 800),
        pixelRatio: 1,
        scene: 'wide login dark',
        theme: 'dark',
        language: 'en',
        textScale: 1,
        data: 'login-fixture-synthetic',
      );
      await _disposeFixture(tester, wideEn);

      final focusZh = await _fixture(tester, 'zh-Hans');
      await _pumpLogin(
        tester,
        focusZh,
        dark: false,
        language: 'zh-Hans',
        logicalSize: const Size(1280, 800),
        operatingSystem: 'macos',
      );
      await tester.tap(find.byKey(const ValueKey('login-identifier')));
      await tester.enterText(
        find.byKey(const ValueKey('login-identifier')),
        'demo@example.test',
      );
      await tester.tap(find.byKey(const ValueKey('login-password')));
      await tester.enterText(
        find.byKey(const ValueKey('login-password')),
        'fixture-pass',
      );
      await tester.pump();
      expect(tester.takeException(), isNull);
      await _capture(
        tester,
        'login_wide_focus_1280x800_zh_light',
        logicalSize: const Size(1280, 800),
        pixelRatio: 1,
        scene: 'wide login focused fields',
        theme: 'light',
        language: 'zh-Hans',
        textScale: 1,
        data: 'login-fixture-synthetic',
      );
      await _disposeFixture(tester, focusZh);

      final bigZh = await _fixture(tester, 'zh-Hans');
      await _pumpLogin(
        tester,
        bigZh,
        dark: false,
        language: 'zh-Hans',
        logicalSize: const Size(1280, 800),
        operatingSystem: 'macos',
        textScale: 2,
      );
      expect(tester.takeException(), isNull);
      await _capture(
        tester,
        'login_wide_1280x800_zh_light_200',
        logicalSize: const Size(1280, 800),
        pixelRatio: 1,
        scene: 'wide login 200%',
        theme: 'light',
        language: 'zh-Hans',
        textScale: 2,
        data: 'login-fixture-synthetic',
      );
      await _disposeFixture(tester, bigZh);

      final minZh = await _fixture(tester, 'zh-Hans');
      await _pumpLogin(
        tester,
        minZh,
        dark: false,
        language: 'zh-Hans',
        logicalSize: const Size(680, 500),
        operatingSystem: 'macos',
      );
      expect(tester.takeException(), isNull);
      await _capture(
        tester,
        'login_min_680x500_zh_light',
        logicalSize: const Size(680, 500),
        pixelRatio: 1,
        scene: 'login minimum window',
        theme: 'light',
        language: 'zh-Hans',
        textScale: 1,
        data: 'login-fixture-synthetic',
      );
      await _disposeFixture(tester, minZh);

      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      final mobileZh = await _fixture(tester, 'zh-Hans');
      await _pumpLogin(
        tester,
        mobileZh,
        dark: false,
        language: 'zh-Hans',
        logicalSize: const Size(390, 844),
        operatingSystem: 'android',
      );
      expect(tester.takeException(), isNull);
      await _capture(
        tester,
        'login_mobile_390x844_zh_light',
        logicalSize: const Size(390, 844),
        pixelRatio: 1,
        scene: 'mobile login',
        theme: 'light',
        language: 'zh-Hans',
        textScale: 1,
        data: 'login-fixture-synthetic',
      );
      await _disposeFixture(tester, mobileZh);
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
        'generated_for': 'compact B external evidence; synthetic fixtures only',
        'note':
            'Production P2WlanShell/LoginPage rendered in Flutter test renderer; '
            'system CJK fallback fonts are used only when capturing local evidence; '
            'no real account/network/clipboard/daemon/user paths.',
        'images': _manifest,
      }),
    );
  });
}
