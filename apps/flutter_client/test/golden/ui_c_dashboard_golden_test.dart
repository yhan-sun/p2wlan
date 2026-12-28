import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:p2wlan_flutter_client/app/app_strings.dart';
import 'package:p2wlan_flutter_client/app/app_theme.dart';
import 'package:p2wlan_flutter_client/core/api/diagnostics_api.dart';
import 'package:p2wlan_flutter_client/core/capabilities/platform_capabilities.dart';
import 'package:p2wlan_flutter_client/core/daemon/daemon_controller.dart';
import 'package:p2wlan_flutter_client/core/models/diagnostics_models.dart';
import 'package:p2wlan_flutter_client/core/rooms/parallel_rooms.dart';
import 'package:p2wlan_flutter_client/core/security/secure_token_repository.dart';
import 'package:p2wlan_flutter_client/core/state/settings_store.dart';
import 'package:p2wlan_flutter_client/core/state/status_store.dart';
import 'package:p2wlan_flutter_client/features/dashboard/dashboard_page.dart';

/// C-owned dashboard golden suite. Kept separate from B's shared golden entry;
/// image names remain page-owned (`dashboard_*`). Baselines are stored per
/// rendering host (macos/linux), so this suite's independent image and
/// semantics assertions also run on Linux CI instead of being skipped there.
const _goldenKey = ValueKey('golden-root');
const Set<String> _linuxCaptureNames = <String>{
  'dashboard_desktop_dark_en',
  'dashboard_desktop_light_zh',
  'dashboard_min_window_light_en_offline',
  'devices_desktop_dark_en',
  'devices_desktop_light_zh',
  'devices_min_window_dark_en_long_names',
  'diagnostics_min_window_dark_en_unreachable',
  'login_android_dark_en',
  'login_android_light_zh',
  'login_desktop_narrow_light_zh',
  'login_ios_dark_en',
  'login_ios_light_zh',
  'rooms_desktop_dark_en',
  'rooms_desktop_light_zh',
  'rooms_min_window_dark_en_empty',
  'settings_desktop_dark_en',
  'settings_desktop_light_zh',
  'settings_min_window_light_zh',
  'status_badges_200_zh',
  'update_banner_min_window_zh_200',
};
const _roomToken = 'a.eyJ1c2VyX2lkIjoib3duZXIifQ.b';
final _desktopCapabilities = PlatformCapabilities.fromPlatform('macos');

void main() {
  if (Platform.operatingSystem == 'linux') {
    goldenFileComparator = _LinuxCaptureGoldenComparator(
      goldenFileComparator,
      _linuxCaptureNames,
    );
  }
  setUpAll(_loadTestFonts);

  _dashboardGoldenTest('dashboard desktop light zh', (tester) async {
    final stores = await _stores(tester, language: 'zh-Hans');
    await _pump(
      tester,
      stores: stores,
      size: const Size(1280, 800),
      language: 'zh-Hans',
      dark: false,
      child: DashboardPage(
        settingsStore: stores.settingsStore,
        statusStore: stores.statusStore,
        capabilities: _desktopCapabilities,
      ),
    );
    await _expectGolden(tester, 'dashboard_desktop_light_zh');
    expect(find.text('P2WLAN'), findsNothing);
    expect(find.bySemanticsLabel(RegExp('直连|在线|设备|路径')), findsWidgets);
  });

  _dashboardGoldenTest('dashboard desktop dark en', (tester) async {
    final stores = await _stores(tester, language: 'en');
    await _pump(
      tester,
      stores: stores,
      size: const Size(1280, 800),
      language: 'en',
      dark: true,
      child: DashboardPage(
        settingsStore: stores.settingsStore,
        statusStore: stores.statusStore,
        capabilities: _desktopCapabilities,
      ),
    );
    await _expectGolden(tester, 'dashboard_desktop_dark_en');
  });

  _dashboardGoldenTest('dashboard min window offline error state en', (
    tester,
  ) async {
    final stores = await _stores(tester, language: 'en', health: false);
    await _pump(
      tester,
      stores: stores,
      size: const Size(680, 500),
      language: 'en',
      dark: false,
      child: DashboardPage(
        settingsStore: stores.settingsStore,
        statusStore: stores.statusStore,
        capabilities: _desktopCapabilities,
      ),
    );
    await _expectGolden(tester, 'dashboard_min_window_light_en_offline');
  });
}

void _dashboardGoldenTest(String description, WidgetTesterCallback callback) {
  testWidgets(
    description,
    callback,
    variant: TargetPlatformVariant.only(TargetPlatform.macOS),
  );
}

Future<void> _loadTestFonts() async {
  final fontsDir = Directory('test/fonts');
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
  final cjk = [
    File('${fontsDir.path}/NotoSansSC-Regular.ttf'),
    File('${fontsDir.path}/NotoSansSC-SemiBold.ttf'),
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
  throw StateError(
    'Flutter material_fonts not found; set FLUTTER_ROOT before running golden tests',
  );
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

Future<_Stores> _stores(
  WidgetTester tester, {
  required String language,
  bool health = true,
}) async {
  final base = await tester.runAsync(_loadFixtureSnapshot);
  final snapshot = base!;
  final tempDir = Directory.systemTemp.createTempSync('p2wlan_c_golden_');
  final repo = InMemorySecureTokenRepository();
  final settingsStore = SettingsStore(
    settingsFile: File('${tempDir.path}/settings.json'),
    tokenRepository: repo,
    resolveSystemLanguageCode: () => language,
  );
  await tester.runAsync(settingsStore.load);
  await tester.runAsync(
    () => settingsStore.updateSettings(
      settingsStore.settings.copyWith(
        controlServer: 'https://control.example.com',
        languageCode: language,
        authToken: _roomToken,
        deviceName: 'demo-workstation',
      ),
    ),
  );
  final api = _FakeDiagnosticsApiImpl(health: health, snapshot: snapshot);
  final parallel = ParallelRooms(
    readSettings: () => settingsStore.settings,
    runtimeFactory: (_) => throw UnimplementedError('golden fixture'),
    supported: false,
    refreshInterval: Duration.zero,
  );
  final statusStore = StatusStore(
    settingsStore: settingsStore,
    diagnosticsApi: api,
    daemonController: _FakeDaemonController(api),
    parallelRooms: parallel,
    autoRefreshInterval: const Duration(minutes: 5),
    enableFreshnessTimer: false,
  );
  await tester.runAsync(statusStore.refresh);
  return _Stores(tempDir, settingsStore, statusStore);
}

Future<DiagnosticsSnapshot> _loadFixtureSnapshot() async {
  final raw = await File('test/fixtures/status_connected.json').readAsString();
  return DiagnosticsSnapshot.fromJson(jsonDecode(raw) as Map<String, dynamic>);
}

Widget _host({
  required bool dark,
  required String language,
  required Widget child,
  Size size = const Size(1280, 800),
}) {
  return RepaintBoundary(
    key: _goldenKey,
    child: MaterialApp(
      key: ValueKey('c-golden-${dark ? 'dark' : 'light'}-$language'),
      debugShowCheckedModeBanner: false,
      theme: AppTheme.lightTheme,
      darkTheme: AppTheme.darkTheme,
      themeMode: dark ? ThemeMode.dark : ThemeMode.light,
      home: Builder(
        builder: (context) {
          final media = MediaQuery.of(context);
          return MediaQuery(
            data: media.copyWith(size: size),
            child: AppStringsScope(
              strings: AppStrings.fromCode(language),
              child: ScaffoldMessenger(child: Scaffold(body: child)),
            ),
          );
        },
      ),
    ),
  );
}

Future<void> _pump(
  WidgetTester tester, {
  required _Stores stores,
  required Widget child,
  required Size size,
  required String language,
  required bool dark,
}) async {
  addTearDown(stores.dispose);
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(
    _host(dark: dark, language: language, size: size, child: child),
  );
  await tester.pumpAndSettle();
  expect(tester.takeException(), isNull);
}

Future<void> _expectGolden(WidgetTester tester, String name) async {
  expect(tester.takeException(), isNull);
  final platform = Platform.operatingSystem;
  if (platform != 'macos' && platform != 'linux') {
    throw StateError(
      'No reviewed C dashboard baseline for $platform; add goldens/$platform after review',
    );
  }
  await expectLater(
    find.byKey(_goldenKey),
    matchesGoldenFile('goldens/$platform/$name.png'),
  );
}

class _FakeDiagnosticsApiImpl extends DiagnosticsApi {
  _FakeDiagnosticsApiImpl({required this.health, required this.snapshot});
  final bool health;
  final DiagnosticsSnapshot snapshot;

  @override
  Future<bool> fetchHealth(String diagnosticsUrl) async => health;

  @override
  Future<DiagnosticsSnapshot> fetchStatus(String diagnosticsUrl) async {
    if (!health) {
      throw const DiagnosticsApiException('fixture status unavailable');
    }
    return snapshot;
  }

  @override
  void close() {}
}

class _FakeDaemonController extends DaemonController {
  _FakeDaemonController(DiagnosticsApi api) : super(diagnosticsApi: api);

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

/// One-time Linux diagnostic wrapper (temporary; removed after review).
/// It compares first through the original comparator, preserves the original
/// failure exception, and only for the fixed synthetic fixture whitelist prints
/// that comparator's actual Linux PNG as base64. It prints no paths, errors,
/// environment, account data, or other test output.
class _LinuxCaptureGoldenComparator extends GoldenFileComparator {
  _LinuxCaptureGoldenComparator(this._inner, this._allowedNames);

  final GoldenFileComparator _inner;
  final Set<String> _allowedNames;

  @override
  Future<bool> compare(Uint8List imageBytes, Uri golden) async {
    try {
      return await _inner.compare(imageBytes, golden);
    } catch (_) {
      final fileName = golden.pathSegments.last;
      final name = fileName.endsWith('.png')
          ? fileName.substring(0, fileName.length - 4)
          : fileName;
      if (_allowedNames.contains(name)) {
        final encoded = base64Encode(imageBytes);
        // ignore: avoid_print
        print('P2WLAN_LINUX_GOLDEN_BEGIN $name ${encoded.length}');
        for (var i = 0; i < encoded.length; i += 1000) {
          final end = i + 1000 < encoded.length ? i + 1000 : encoded.length;
          // ignore: avoid_print
          print(encoded.substring(i, end));
        }
        // ignore: avoid_print
        print('P2WLAN_LINUX_GOLDEN_END $name');
      }
      rethrow;
    }
  }

  @override
  Future<void> update(Uri golden, Uint8List imageBytes) =>
      _inner.update(golden, imageBytes);
}
