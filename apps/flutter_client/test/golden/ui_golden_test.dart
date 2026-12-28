import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:p2wlan_flutter_client/app/app_strings.dart';
import 'package:p2wlan_flutter_client/app/app_theme.dart';
import 'package:p2wlan_flutter_client/app/app_tokens.dart';
import 'package:p2wlan_flutter_client/core/api/control_api.dart';
import 'package:p2wlan_flutter_client/core/api/diagnostics_api.dart';
import 'package:p2wlan_flutter_client/core/capabilities/permission_preflight.dart';
import 'package:p2wlan_flutter_client/core/capabilities/platform_capabilities.dart';
import 'package:p2wlan_flutter_client/core/daemon/daemon_controller.dart';
import 'package:p2wlan_flutter_client/core/models/diagnostics_models.dart';
import 'package:p2wlan_flutter_client/core/rooms/parallel_rooms.dart';
import 'package:p2wlan_flutter_client/core/rooms/room_api.dart';
import 'package:p2wlan_flutter_client/core/security/secure_token_repository.dart';
import 'package:p2wlan_flutter_client/core/state/settings_store.dart';
import 'package:p2wlan_flutter_client/core/state/status_store.dart';
import 'package:p2wlan_flutter_client/core/update/update_models.dart';
import 'package:p2wlan_flutter_client/features/auth/login_page.dart';
import 'package:p2wlan_flutter_client/features/dashboard/dashboard_page.dart';
import 'package:p2wlan_flutter_client/features/diagnostics/diagnostics_page.dart';
import 'package:p2wlan_flutter_client/features/nodes/nodes_page.dart';
import 'package:p2wlan_flutter_client/features/rooms/rooms_page.dart';
import 'package:p2wlan_flutter_client/features/settings/settings_page.dart';
import 'package:p2wlan_flutter_client/features/update/update_banner.dart';
import 'package:p2wlan_flutter_client/shared/widgets/status_badge.dart';

/// Deterministic Flutter golden suite for P2WLAN client.
///
/// The suite fixes:
/// - fonts: Flutter SDK Roboto + MaterialIcons + the committed Noto Sans SC
///   subset (test/fonts, OFL) under the families the theme falls back to;
/// - target platform override: macOS desktop layout;
/// - logical size, devicePixelRatio (1.0), language, light/dark theme;
/// - fixture snapshot and room data (no network, no device, no real clock
///   labels that change within a run beyond the settled frame).
///
/// Golden updates are never automatic: run with `--update-goldens` only after
/// reviewing every diff by hand. Baselines are stored per supported OS
/// (`goldens/macos`, `goldens/linux`) because text rasterization differs
/// between Skia's CoreText and FreeType font backends.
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

void main() {
  if (Platform.operatingSystem == 'linux') {
    goldenFileComparator = _LinuxCaptureGoldenComparator(
      goldenFileComparator,
      _linuxCaptureNames,
    );
  }
  setUpAll(_loadTestFonts);

  group('golden baselines', () {
    _goldenTest('dashboard desktop light zh', (tester) async {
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
      expect(find.bySemanticsLabel(RegExp('直连|在线|设备')), findsWidgets);
    });

    _goldenTest('dashboard desktop dark en', (tester) async {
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

    _goldenTest('devices desktop light zh', (tester) async {
      final stores = await _stores(tester, language: 'zh-Hans');
      await _pump(
        tester,
        stores: stores,
        size: const Size(1280, 800),
        language: 'zh-Hans',
        dark: false,
        child: NodesPage(
          settingsStore: stores.settingsStore,
          statusStore: stores.statusStore,
          controlApi: _FakeControlApi(),
          capabilities: _desktopCapabilities,
        ),
      );
      await _expectGolden(tester, 'devices_desktop_light_zh');
    });

    _goldenTest('devices desktop dark en', (tester) async {
      final stores = await _stores(tester, language: 'en');
      await _pump(
        tester,
        stores: stores,
        size: const Size(1280, 800),
        language: 'en',
        dark: true,
        child: NodesPage(
          settingsStore: stores.settingsStore,
          statusStore: stores.statusStore,
          controlApi: _FakeControlApi(),
          capabilities: _desktopCapabilities,
        ),
      );
      await _expectGolden(tester, 'devices_desktop_dark_en');
    });

    _goldenTest('rooms desktop light zh', (tester) async {
      final stores = await _stores(tester, language: 'zh-Hans');
      await _pump(
        tester,
        stores: stores,
        size: const Size(1280, 800),
        language: 'zh-Hans',
        dark: false,
        child: RoomsPage(
          settingsStore: stores.settingsStore,
          statusStore: stores.statusStore,
          api: _FakeRoomApi(empty: false),
          capabilities: _desktopCapabilities,
        ),
      );
      await _expectGolden(tester, 'rooms_desktop_light_zh');
    });

    _goldenTest('rooms desktop dark en', (tester) async {
      final stores = await _stores(tester, language: 'en');
      await _pump(
        tester,
        stores: stores,
        size: const Size(1280, 800),
        language: 'en',
        dark: true,
        child: RoomsPage(
          settingsStore: stores.settingsStore,
          statusStore: stores.statusStore,
          api: _FakeRoomApi(empty: false, english: true),
          capabilities: _desktopCapabilities,
        ),
      );
      await _expectGolden(tester, 'rooms_desktop_dark_en');
    });

    _goldenTest('settings desktop light zh', (tester) async {
      final stores = await _stores(tester, language: 'zh-Hans');
      await _pump(
        tester,
        stores: stores,
        size: const Size(1280, 800),
        language: 'zh-Hans',
        dark: false,
        child: SettingsPage(
          settingsStore: stores.settingsStore,
          statusStore: stores.statusStore,
          capabilities: _desktopCapabilities,
          onLogout: () {},
        ),
      );
      await _expectGolden(tester, 'settings_desktop_light_zh');
    });

    _goldenTest('settings desktop dark en', (tester) async {
      final stores = await _stores(tester, language: 'en');
      await _pump(
        tester,
        stores: stores,
        size: const Size(1280, 800),
        language: 'en',
        dark: true,
        child: SettingsPage(
          settingsStore: stores.settingsStore,
          statusStore: stores.statusStore,
          capabilities: _desktopCapabilities,
          onLogout: () {},
        ),
      );
      await _expectGolden(tester, 'settings_desktop_dark_en');
    });

    _goldenTest('dashboard min window offline error state en', (tester) async {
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

    _goldenTest('devices min window dark en long names', (tester) async {
      final stores = await _stores(tester, language: 'en', longNames: true);
      await _pump(
        tester,
        stores: stores,
        size: const Size(680, 500),
        language: 'en',
        dark: true,
        child: NodesPage(
          settingsStore: stores.settingsStore,
          statusStore: stores.statusStore,
          controlApi: _FakeControlApi(),
          capabilities: _desktopCapabilities,
        ),
      );
      await _expectGolden(tester, 'devices_min_window_dark_en_long_names');
    });

    _goldenTest('rooms min window dark en empty state', (tester) async {
      final stores = await _stores(tester, language: 'en');
      await _pump(
        tester,
        stores: stores,
        size: const Size(680, 500),
        language: 'en',
        dark: true,
        child: RoomsPage(
          settingsStore: stores.settingsStore,
          statusStore: stores.statusStore,
          api: _FakeRoomApi(empty: true, english: true),
          capabilities: _desktopCapabilities,
        ),
      );
      await _expectGolden(tester, 'rooms_min_window_dark_en_empty');
    });

    _goldenTest('settings min window light zh', (tester) async {
      final stores = await _stores(tester, language: 'zh-Hans');
      await _pump(
        tester,
        stores: stores,
        size: const Size(680, 500),
        language: 'zh-Hans',
        dark: false,
        child: SettingsPage(
          settingsStore: stores.settingsStore,
          statusStore: stores.statusStore,
          capabilities: _desktopCapabilities,
          onLogout: () {},
        ),
      );
      await _expectGolden(tester, 'settings_min_window_light_zh');
    });

    _goldenTest('update banner min window zh 200 percent', (tester) async {
      final stores = await _stores(tester, language: 'zh-Hans');
      final result = UpdateCheckResult(
        status: UpdateCheckStatus.updateAvailable,
        currentAppVersion: '1.0.5',
        update: UpdateInfo(
          version: ClientReleaseVersion.tryParseTag('v1.0.6')!,
          releaseUrl: Uri.parse('https://example.com/releases/v1.0.6'),
          name: '修复网络路径观测与界面细节',
        ),
      );
      await _pump(
        tester,
        stores: stores,
        size: const Size(680, 500),
        language: 'zh-Hans',
        dark: false,
        textScale: 2,
        child: Scaffold(
          body: SafeArea(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: UpdateBanner(
                result: result,
                onOpen: () {},
                onDismiss: () {},
              ),
            ),
          ),
        ),
      );
      await _expectGolden(tester, 'update_banner_min_window_zh_200');
      expect(tester.takeException(), isNull);
    });

    _goldenTest('status badges path states 200 percent zh', (tester) async {
      final stores = await _stores(tester, language: 'zh-Hans');
      await _pump(
        tester,
        stores: stores,
        size: const Size(680, 500),
        language: 'zh-Hans',
        dark: false,
        textScale: 2,
        child: const Padding(
          padding: EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              StatusBadge(label: '直连 · 已验证路径', tone: StatusTone.good),
              SizedBox(height: 8),
              StatusBadge(label: '中继 · 路径可用', tone: StatusTone.neutral),
              SizedBox(height: 8),
              StatusBadge(label: '探测中 · 等待直连验证', tone: StatusTone.warn),
              SizedBox(height: 8),
              StatusBadge(label: '离线 · 历史数据保留', tone: StatusTone.bad),
            ],
          ),
        ),
      );
      await _expectGolden(tester, 'status_badges_200_zh');
    });

    _goldenTest('diagnostics min window dark en unreachable', (tester) async {
      final stores = await _stores(tester, language: 'en', health: false);
      await _pump(
        tester,
        stores: stores,
        size: const Size(680, 500),
        language: 'en',
        dark: true,
        child: DiagnosticsPage(
          statusStore: stores.statusStore,
          capabilities: _desktopCapabilities,
          permissionCheck: _noopPermissionCheck,
          logPreviewLoader: _noopLogPreviewLoader,
        ),
      );
      await _expectGolden(tester, 'diagnostics_min_window_dark_en_unreachable');
    });

    // Login baselines record the render host in the directory name
    // (goldens/macos or goldens/linux) and the simulated target platform in
    // the variant/test name. The desktop narrow sample stays macOS-targeted;
    // mobile samples use real Android/iOS targets with matching capabilities,
    // theme and measured touch targets (see ui22_28_platform_acceptance_test).
    _goldenTest('login desktop narrow light zh', (tester) async {
      await _loginGolden(
        tester,
        target: TargetPlatform.macOS,
        language: 'zh-Hans',
        dark: false,
        capabilities: _desktopCapabilities,
        name: 'login_desktop_narrow_light_zh',
      );
    }, platform: TargetPlatform.macOS);

    _goldenTest('login android light zh', (tester) async {
      await _loginGolden(
        tester,
        target: TargetPlatform.android,
        language: 'zh-Hans',
        dark: false,
        capabilities: PlatformCapabilities.fromPlatform('android'),
        name: 'login_android_light_zh',
      );
    }, platform: TargetPlatform.android);

    _goldenTest('login android dark en', (tester) async {
      await _loginGolden(
        tester,
        target: TargetPlatform.android,
        language: 'en',
        dark: true,
        capabilities: PlatformCapabilities.fromPlatform('android'),
        name: 'login_android_dark_en',
      );
    }, platform: TargetPlatform.android);

    _goldenTest('login ios light zh', (tester) async {
      await _loginGolden(
        tester,
        target: TargetPlatform.iOS,
        language: 'zh-Hans',
        dark: false,
        capabilities: PlatformCapabilities.fromPlatform('ios'),
        name: 'login_ios_light_zh',
      );
    }, platform: TargetPlatform.iOS);

    _goldenTest('login ios dark en', (tester) async {
      await _loginGolden(
        tester,
        target: TargetPlatform.iOS,
        language: 'en',
        dark: true,
        capabilities: PlatformCapabilities.fromPlatform('ios'),
        name: 'login_ios_dark_en',
      );
    }, platform: TargetPlatform.iOS);
  });

  group('golden assertions: layout, semantics, interaction', () {
    _goldenTest('dashboard device drill-down preserves semantics', (
      tester,
    ) async {
      final stores = await _stores(tester, language: 'en');
      await _pump(
        tester,
        stores: stores,
        size: const Size(1280, 800),
        language: 'en',
        dark: false,
        child: DashboardPage(
          settingsStore: stores.settingsStore,
          statusStore: stores.statusStore,
          capabilities: _desktopCapabilities,
        ),
      );
      final handle = tester.ensureSemantics();
      try {
        expect(find.bySemanticsLabel(RegExp('direct-laptop')), findsWidgets);
        expect(tester.takeException(), isNull);
      } finally {
        handle.dispose();
      }
    });

    _goldenTest('status badge exposes full label at 200 percent', (
      tester,
    ) async {
      await tester.pumpWidget(
        _host(
          dark: false,
          language: 'zh-Hans',
          textScale: 2,
          child: const StatusBadge(
            label: '探测中 · 等待直连验证的超长状态文本',
            tone: StatusTone.warn,
          ),
        ),
      );
      await tester.pumpAndSettle();
      final handle = tester.ensureSemantics();
      try {
        expect(find.bySemanticsLabel('探测中 · 等待直连验证的超长状态文本'), findsOneWidget);
        expect(tester.takeException(), isNull);
      } finally {
        handle.dispose();
      }
    });

    _goldenTest('update banner dismiss button keeps accessible name', (
      tester,
    ) async {
      var dismissed = 0;
      var opened = 0;
      final result = UpdateCheckResult(
        status: UpdateCheckStatus.updateAvailable,
        currentAppVersion: '1.0.5',
        update: UpdateInfo(
          version: ClientReleaseVersion.tryParseTag('v1.0.6')!,
          releaseUrl: Uri.parse('https://example.com/releases/v1.0.6'),
        ),
      );
      await tester.pumpWidget(
        _host(
          dark: false,
          language: 'en',
          size: const Size(680, 500),
          child: UpdateBanner(
            result: result,
            onOpen: () => opened++,
            onDismiss: () => dismissed++,
          ),
        ),
      );
      await tester.pumpAndSettle();
      final handle = tester.ensureSemantics();
      try {
        expect(find.byTooltip('Later'), findsOneWidget);
        await tester.tap(
          find.byKey(const Key('automatic-update-dismiss-button')),
        );
        await tester.pump();
        expect(dismissed, 1);
        expect(opened, 0);
        expect(tester.takeException(), isNull);
      } finally {
        handle.dispose();
      }
    });
  });
}

void _goldenTest(
  String description,
  WidgetTesterCallback callback, {
  TargetPlatform platform = TargetPlatform.macOS,
}) {
  testWidgets(
    description,
    callback,
    variant: TargetPlatformVariant.only(platform),
  );
}

// ---------------------------------------------------------------------------
// Harness
// ---------------------------------------------------------------------------

final _desktopCapabilities = PlatformCapabilities.fromPlatform('macos');

Future<void> _loginGolden(
  WidgetTester tester, {
  required TargetPlatform target,
  required String language,
  required bool dark,
  required PlatformCapabilities capabilities,
  required String name,
}) async {
  final stores = await _stores(tester, language: language);
  await _pump(
    tester,
    stores: stores,
    size: const Size(390, 844),
    language: language,
    dark: dark,
    child: LoginPage(
      settingsStore: stores.settingsStore,
      statusStore: stores.statusStore,
      capabilities: capabilities,
      controlApi: _FakeControlApi(),
      onAuthenticated: () {},
      themeMode: dark ? AppThemeMode.dark : AppThemeMode.light,
    ),
  );
  expect(defaultTargetPlatform, target);
  final context = tester.element(find.byType(LoginPage));
  final theme = Theme.of(context);
  expect(theme.platform, target, reason: 'theme follows simulated target');
  expect(theme.brightness, dark ? Brightness.dark : Brightness.light);
  expect(
    AppTokens.isDesktopPlatform(theme.platform),
    target == TargetPlatform.macOS,
  );
  final page = tester.widget<LoginPage>(find.byType(LoginPage));
  expect(page.capabilities!.platform, target.name.toLowerCase());
  await _expectGolden(tester, name);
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
    // flutter test runs bin/cache/dart-sdk/bin/dart.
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
  bool longNames = false,
}) async {
  final base = await tester.runAsync(_loadFixtureSnapshot);
  final snapshot = _variant(base!, longNames: longNames);
  final tempDir = Directory.systemTemp.createTempSync('p2wlan_golden_');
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

DiagnosticsSnapshot _variant(
  DiagnosticsSnapshot snapshot, {
  bool longNames = false,
}) {
  if (!longNames) return snapshot;
  final raw = jsonDecode(jsonEncode(snapshot.raw)) as Map<String, dynamic>;
  final peers = raw['peers'] as List<dynamic>;
  if (peers.isNotEmpty) {
    (peers[0] as Map<String, dynamic>)['device_name'] =
        '会议室演示用超长名称的便携工作站-研发网络-2026-12';
  }
  if (peers.length > 1) {
    (peers[1] as Map<String, dynamic>)['device_name'] =
        'Storage-NAS-Office-Backup-Archive-Long-Hostname-Example';
  }
  return DiagnosticsSnapshot.fromJson(raw);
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
  double textScale = 1,
}) {
  return RepaintBoundary(
    key: _goldenKey,
    child: MaterialApp(
      key: ValueKey('golden-${dark ? 'dark' : 'light'}-$language'),
      debugShowCheckedModeBanner: false,
      theme: AppTheme.lightTheme,
      darkTheme: AppTheme.darkTheme,
      themeMode: dark ? ThemeMode.dark : ThemeMode.light,
      home: Builder(
        builder: (context) {
          final media = MediaQuery.of(context);
          return MediaQuery(
            data: media.copyWith(
              textScaler: TextScaler.linear(textScale),
              size: size,
            ),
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
  double textScale = 1,
}) async {
  addTearDown(stores.dispose);
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(
    _host(
      dark: dark,
      language: language,
      size: size,
      textScale: textScale,
      child: child,
    ),
  );
  await tester.pumpAndSettle();
  expect(tester.takeException(), isNull);
}

Future<void> _expectGolden(WidgetTester tester, String name) async {
  expect(tester.takeException(), isNull);
  // Skia rasterizes the same loaded font bytes slightly differently on macOS
  // and Linux; keep an exact, reviewed baseline per supported OS instead of
  // loosening comparison tolerance. Other platforms must generate and review
  // their own baseline before this suite runs there.
  final platform = Platform.operatingSystem;
  if (platform != 'macos' && platform != 'linux') {
    throw StateError(
      'No reviewed golden baseline for $platform; add goldens/$platform after review',
    );
  }
  await expectLater(
    find.byKey(_goldenKey),
    matchesGoldenFile('goldens/$platform/$name.png'),
  );
}

Future<PermissionPreflight> _noopPermissionCheck() async =>
    const PermissionPreflight(
      platform: 'macOS',
      state: PermissionPreflightState.satisfied,
      canCreateTun: true,
      canModifyRoutes: true,
      elevationSupported: true,
      reasonCode: 'ready',
      message: 'permissions ok',
      checks: [],
    );

Future<DiagnosticsLogPreview> _noopLogPreviewLoader() async {
  return const DiagnosticsLogPreview(
    path: '/tmp/p2wlan-daemon.log',
    content: '',
    shownLineCount: 0,
  );
}

// ---------------------------------------------------------------------------
// Fakes
// ---------------------------------------------------------------------------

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

class _FakeControlApi extends ControlApi {
  @override
  Future<void> deleteDevice({
    required String controlServer,
    required String authToken,
    required String deviceId,
  }) async {}
}

final _roomToken =
    'a.${base64Url.encode(utf8.encode(jsonEncode({'user_id': 'owner'})))}.b';
const _roomId = 'room-0123456789abcdef0123456789abcdef';

class _FakeRoomApi extends RoomApi {
  _FakeRoomApi({required this.empty, this.english = false})
    : super(server: 'https://control.example.com', token: _roomToken);

  final bool empty;
  final bool english;

  Map<String, dynamic> _room() => {
    'id': _roomId,
    'room_code': '12345678',
    'name': english ? 'Friends room' : '朋友房间',
    'cidr': '10.21.1.0/24',
    'owner_id': 'owner',
    'role': 'owner',
    'join_locked': false,
    'device_controls_version': 1,
    'member_count': 2,
    'online_member_count': 1,
    'owner_device_ips': ['10.21.1.3'],
  };

  @override
  Future<List<FriendRoom>> list() async {
    userId = 'owner';
    return empty ? [] : [FriendRoom.fromJson(_room())];
  }

  @override
  Future<RoomRoster> roster(String room) async {
    return RoomRoster.fromJson({
      'room': _room(),
      'device_approval_required': false,
      'device_access': [],
      'members': [
        {
          'user_id': 'owner',
          'role': 'owner',
          'username': english ? 'Owner Lin' : '房主小林',
        },
        {
          'user_id': 'member',
          'role': 'member',
          'username': english ? 'Ming' : '阿明',
        },
      ],
      'devices': [
        {
          'id': 'device-1',
          'user_id': 'member',
          'device_name': english ? 'Office laptop' : '办公室笔记本',
          'virtual_ip': '10.21.1.3',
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
    return <String, dynamic>{};
  }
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
