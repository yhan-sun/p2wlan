import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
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
import 'package:p2wlan_flutter_client/features/auth/login_page.dart';
import 'package:p2wlan_flutter_client/shared/widgets/desktop_sidebar.dart';

const _rootKey = ValueKey('ui29-b-motion-root');
const _fixtureServer = 'https://control.example.com';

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

  static Future<_Fixture> create() async {
    final dir = Directory.systemTemp.createTempSync('p2wlan_ui29_b_motion_');
    final settings = SettingsStore(
      settingsFile: File('${dir.path}/settings.json'),
      tokenRepository: InMemorySecureTokenRepository(),
      resolveSystemLanguageCode: () => 'zh-Hans',
    );
    await settings.load();
    await settings.updateSettings(
      settings.settings.copyWith(
        controlServer: _fixtureServer,
        languageCode: 'zh-Hans',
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

class _NoopControlApi extends ControlApi {
  @override
  Future<AuthSession> authenticate({
    required AuthMode mode,
    required String controlServer,
    required String email,
    required String password,
  }) {
    throw UnimplementedError('motion fixture does not authenticate');
  }
}

class _FrameComparator extends GoldenFileComparator {
  _FrameComparator(this.directory);

  final Directory directory;

  @override
  Future<bool> compare(Uint8List bytes, Uri golden) async {
    final file = File('${directory.path}/${Uri.decodeComponent(golden.path)}');
    file.parent.createSync(recursive: true);
    file.writeAsBytesSync(bytes);
    return true;
  }

  @override
  Future<void> update(Uri golden, Uint8List bytes) async {
    await compare(bytes, golden);
  }

  @override
  Uri getTestUri(Uri key, int? version) => key;
}

Widget _host({
  required Widget child,
  required Size size,
  bool reduceMotion = false,
}) {
  return RepaintBoundary(
    key: _rootKey,
    child: MaterialApp(
      debugShowCheckedModeBanner: false,
      locale: appLocaleForLanguageCode('zh-Hans'),
      supportedLocales: appSupportedLocales,
      localizationsDelegates: appLocalizationsDelegates,
      theme: AppTheme.lightThemeFor('zh-Hans', operatingSystem: 'macos'),
      home: Builder(
        builder: (context) => MediaQuery(
          data: MediaQuery.of(context).copyWith(
            size: size,
            textScaler: TextScaler.noScaling,
            disableAnimations: reduceMotion,
          ),
          child: AppStringsScope(
            strings: AppStrings.fromCode('zh-Hans'),
            child: Scaffold(backgroundColor: Colors.transparent, body: child),
          ),
        ),
      ),
    ),
  );
}

Future<void> _frame(WidgetTester tester, String name) async {
  expect(tester.takeException(), isNull, reason: name);
  final out = Platform.environment['P2WLAN_B_MOTION_DIR'];
  if (out == null || out.trim().isEmpty) return;
  goldenFileComparator = _FrameComparator(Directory(out));
  await expectLater(find.byKey(_rootKey), matchesGoldenFile('$name.png'));
}

void _writeTimeline(String fileName, Map<String, Object?> payload) {
  final out = Platform.environment['P2WLAN_B_MOTION_DIR'];
  if (out == null || out.trim().isEmpty) return;
  final dir = Directory(out)..createSync(recursive: true);
  File('${dir.path}/$fileName')
      .writeAsStringSync(const JsonEncoder.withIndent('  ').convert(payload));
}

LoginPage _loginPage(_Fixture fixture) => LoginPage(
  settingsStore: fixture.settings,
  statusStore: fixture.status,
  capabilities: PlatformCapabilities.fromPlatform('macos'),
  onAuthenticated: () {},
  languageCode: 'zh-Hans',
  themeMode: AppThemeMode.light,
  controlApi: _NoopControlApi(),
);

void _setView(WidgetTester tester, Size size) {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

void main() {
  setUpAll(_loadFonts);

  testWidgets('motion timeline: login dual-ring reveal one-shot', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    debugDisableShadows = false;
    final fixture = (await tester.runAsync(_Fixture.create))!;
    addTearDown(fixture.dispose);
    _setView(tester, const Size(1280, 800));
    await tester.pumpWidget(
      _host(size: const Size(1280, 800), child: _loginPage(fixture)),
    );
    final frames = <Map<String, Object?>>[];
    var elapsed = 0;
    Future<void> sample(int atMs) async {
      final delta = atMs - elapsed;
      if (delta > 0) {
        await tester.pump(Duration(milliseconds: delta));
      }
      elapsed = atMs;
      final name = 'login_reveal_${atMs.toString().padLeft(4, '0')}ms';
      await _frame(tester, name);
      frames.add({
        'elapsed_ms': atMs,
        'frame': '$name.png',
        'transient_callbacks': tester.binding.transientCallbackCount,
        'has_scheduled_frame': tester.binding.hasScheduledFrame,
      });
    }

    await sample(0);
    for (final t in const [60, 120, 180, 240, 320, 420, 520, 620, 700, 800]) {
      await sample(t);
    }
    final settledCallbacks = tester.binding.transientCallbackCount;
    expect(settledCallbacks, 0, reason: 'one-shot reveal must settle by 800ms');
    _writeTimeline('login_reveal_timeline.json', {
      'scenario': 'login dual-ring + copy one-shot reveal (wide 1280x800, light, zh-Hans)',
      'clock': 'Flutter test fake-time pump(Duration), deterministic; not real display vsync',
      'duration_ms': 700,
      'settled': settledCallbacks == 0,
      'frames': frames,
    });
    debugDisableShadows = true;
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('motion reduced mode: login reveal is immediate and static', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    debugDisableShadows = false;
    final fixture = (await tester.runAsync(_Fixture.create))!;
    addTearDown(fixture.dispose);
    _setView(tester, const Size(1280, 800));
    await tester.pumpWidget(
      _host(
        size: const Size(1280, 800),
        reduceMotion: true,
        child: _loginPage(fixture),
      ),
    );
    await tester.pump();
    await _frame(tester, 'login_reveal_reduced_000ms');
    final immediateCallbacks = tester.binding.transientCallbackCount;
    expect(immediateCallbacks, 0);
    await tester.pump(const Duration(milliseconds: 700));
    await _frame(tester, 'login_reveal_reduced_700ms');
    final out = Platform.environment['P2WLAN_B_MOTION_DIR'];
    var identical = true;
    if (out != null && out.trim().isNotEmpty) {
      final a = File('$out/login_reveal_reduced_000ms.png').readAsBytesSync();
      final b = File('$out/login_reveal_reduced_700ms.png').readAsBytesSync();
      identical = listEquals(a, b);
    }
    expect(identical, isTrue, reason: 'reduced motion stays on settled frame');
    _writeTimeline('login_reveal_reduced_timeline.json', {
      'scenario':
          'login dual-ring reveal with MediaQuery.disableAnimations=true',
      'clock': 'Flutter test fake-time pump(Duration)',
      'frames': [
        {
          'elapsed_ms': 0,
          'frame': 'login_reveal_reduced_000ms.png',
          'transient_callbacks': immediateCallbacks,
        },
        {
          'elapsed_ms': 700,
          'frame': 'login_reveal_reduced_700ms.png',
          'transient_callbacks': tester.binding.transientCallbackCount,
        },
      ],
      'identical_pixels_at_0_and_700ms': identical,
    });
    debugDisableShadows = true;
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('motion cancel: login reveal disposes mid-flight cleanly', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    debugDisableShadows = false;
    final fixture = (await tester.runAsync(_Fixture.create))!;
    addTearDown(fixture.dispose);
    _setView(tester, const Size(1280, 800));
    await tester.pumpWidget(
      _host(size: const Size(1280, 800), child: _loginPage(fixture)),
    );
    await tester.pump(const Duration(milliseconds: 120));
    final inFlight = tester.binding.transientCallbackCount;
    expect(inFlight, greaterThan(0));
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    final afterDispose = tester.binding.transientCallbackCount;
    expect(afterDispose, 0);
    expect(tester.takeException(), isNull);
    _writeTimeline('login_reveal_cancel_timeline.json', {
      'scenario': 'login reveal cancelled by widget disposal at 120ms',
      'frames': [
        {
          'elapsed_ms': 120,
          'phase': 'in_flight',
          'transient_callbacks': inFlight,
        },
        {
          'elapsed_ms': 120,
          'phase': 'after_dispose',
          'transient_callbacks': afterDispose,
        },
      ],
      'cancelled_cleanly': afterDispose == 0,
    });
    debugDisableShadows = true;
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('motion timeline: sidebar selection and interruption reverse', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    debugDisableShadows = false;
    final fixture = (await tester.runAsync(_Fixture.create))!;
    addTearDown(fixture.dispose);
    _setView(tester, const Size(1280, 800));
    await tester.pumpWidget(
      _host(
        size: const Size(1280, 800),
        child: P2WlanShell(
          settingsStore: fixture.settings,
          statusStore: fixture.status,
          capabilities: PlatformCapabilities.fromPlatform('macos'),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 400));
    final frames = <Map<String, Object?>>[];

    Future<void> sample(String phase, int atMs) async {
      final name = 'sidebar_${phase}_${atMs.toString().padLeft(3, '0')}ms';
      await _frame(tester, name);
      frames.add({
        'phase': phase,
        'elapsed_ms': atMs,
        'frame': '$name.png',
        'transient_callbacks': tester.binding.transientCallbackCount,
        'has_scheduled_frame': tester.binding.hasScheduledFrame,
      });
    }

    await sample('home_initial', 0);

    var sidebar = tester.widget<DesktopSidebar>(find.byType(DesktopSidebar));
    sidebar.onSelect(P2WlanSection.settings);
    await tester.pump();
    await sample('to_settings', 0);
    for (final t in const [30, 60, 90]) {
      await tester.pump(const Duration(milliseconds: 30));
      await sample('to_settings', t);
    }

    // Interrupt the in-flight selection at ~90ms and reverse to Home.
    sidebar = tester.widget<DesktopSidebar>(find.byType(DesktopSidebar));
    sidebar.onSelect(P2WlanSection.home);
    await tester.pump();
    await sample('reverse_to_home', 0);
    for (final t in const [30, 60, 90, 120, 180, 240]) {
      final delta =
          t -
          frames
              .where((f) => f['phase'] == 'reverse_to_home')
              .map((f) => f['elapsed_ms']! as int)
              .last;
      await tester.pump(Duration(milliseconds: delta));
      await sample('reverse_to_home', t);
    }
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpAndSettle(const Duration(milliseconds: 100));
    await sample('home_settled', 400);
    final settledCallbacks = tester.binding.transientCallbackCount;
    expect(settledCallbacks, 0, reason: 'selection/reverse must settle');
    expect(find.byType(P2WlanShell), findsOneWidget);
    _writeTimeline('sidebar_selection_timeline.json', {
      'scenario': 'desktop sidebar selection home -> settings, interrupted at 90ms, reversed to home',
      'clock': 'Flutter test fake-time pump(Duration); timestamps are relative per phase',
      'settled': settledCallbacks == 0,
      'frames': frames,
    });
    debugDisableShadows = true;
    debugDefaultTargetPlatformOverride = null;
  });
}
