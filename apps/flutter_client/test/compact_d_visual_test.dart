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
import 'package:p2wlan_flutter_client/core/api/diagnostics_api.dart';
import 'package:p2wlan_flutter_client/core/capabilities/platform_capabilities.dart';
import 'package:p2wlan_flutter_client/core/models/diagnostics_models.dart';
import 'package:p2wlan_flutter_client/core/rooms/parallel_rooms.dart';
import 'package:p2wlan_flutter_client/core/security/secure_token_repository.dart';
import 'package:p2wlan_flutter_client/core/state/settings_store.dart';
import 'package:p2wlan_flutter_client/core/state/status_store.dart';
import 'package:p2wlan_flutter_client/core/traffic/traffic_history_store.dart';
import 'package:p2wlan_flutter_client/shared/widgets/traffic_history_scope.dart';

/// Opt-in D-group compact dashboard evidence.
///
/// Production `P2WlanShell` + real Home route + real themes, rendered from
/// synthetic sanitized fixtures only. Writes only when the D evidence
/// environment directory is set; never writes repository files.
const _token = 'a.eyJ1c2VyX2lkIjoiZGVtby11c2VyIn0.b';
final _captureDir = Platform.environment['P2WLAN_COMPACT_D_DIR']?.trim();
final _motionDir = Platform.environment['P2WLAN_COMPACT_D_MOTION_DIR']?.trim();

class _DStatus extends StatusStore {
  _DStatus(SettingsStore settings)
    : super(
        settingsStore: settings,
        parallelRooms: ParallelRooms(
          readSettings: () => settings.settings,
          runtimeFactory: (_) => throw UnimplementedError('synthetic only'),
          supported: false,
          refreshInterval: Duration.zero,
        ),
        diagnosticsApi: DiagnosticsApi(),
        enableEventPolling: false,
        enableFreshnessTimer: false,
      );

  DiagnosticsSnapshot? primary;
  DateTime? sampledAt;
  DateTime? sampledFrom;
  Map<String, PeerTransferRate> rates = const {};

  void setPrimary(DiagnosticsSnapshot? snapshot) {
    primary = snapshot;
    notifyListeners();
  }

  void pushSample({
    required DateTime start,
    required DateTime at,
    required int upload,
    required int download,
    required List<String> peerIds,
  }) {
    sampledFrom = start;
    sampledAt = at;
    rates = {
      for (final id in peerIds)
        id: PeerTransferRate(
          uploadBytesPerSecond: upload,
          downloadBytesPerSecond: download,
        ),
    };
    notifyListeners();
  }

  void clearRates() {
    rates = const {};
    notifyListeners();
  }

  @override
  DiagnosticsSnapshot? get snapshot => primary;
  @override
  bool get healthReachable => primary != null;
  @override
  bool get daemonReachable => primary != null;
  @override
  bool get statusReachable => primary != null;
  @override
  DateTime? get peerTransferSampleAt => sampledAt;
  @override
  DateTime? get peerTransferIntervalStartAt => sampledFrom;
  @override
  Map<String, PeerTransferRate> get peerDirectionalTransferRates =>
      Map.unmodifiable(rates);
  @override
  Map<String, int> get peerTransferRatesBytesPerSecond => Map.unmodifiable({
    for (final entry in rates.entries)
      entry.key:
          entry.value.uploadBytesPerSecond + entry.value.downloadBytesPerSecond,
  });
}

class _DFixture {
  _DFixture(this.dir, this.settings, this.status, this.history);
  final Directory dir;
  final SettingsStore settings;
  final _DStatus status;
  final TrafficHistoryStore history;
  List<String> peerIds = const [];

  void dispose() {
    history.dispose();
    status.dispose();
    settings.dispose();
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  }
}

Future<_DFixture> _fixture(
  WidgetTester tester, {
  required String language,
  required String kind,
  bool longNames = false,
}) async {
  final dir = (await tester.runAsync(
    () => Directory.systemTemp.createTemp('compact-d-visual-'),
  ))!;
  final settings = SettingsStore(
    settingsFile: File('${dir.path}/settings.json'),
    tokenRepository: InMemorySecureTokenRepository(),
  );
  await tester.runAsync(settings.load);
  await tester.runAsync(
    () => settings.updateSettings(
      settings.settings.copyWith(
        controlServer: 'https://control.example.com',
        languageCode: language,
        authToken: _token,
        deviceName: 'demo-workstation',
        onboardingCompleted: true,
      ),
    ),
  );
  final status = _DStatus(settings);
  final raw = jsonDecode(
    File('test/fixtures/status_connected.json').readAsStringSync(),
  ) as Map<String, dynamic>;
  raw['node_id'] = 'compact-local';
  raw['network_id'] = 'default';
  raw['virtual_ip'] = '10.20.0.10';
  raw['uptime_ms'] = 120000;
  final template = (raw['peers'] as List).cast<Map<String, dynamic>>();
  final air = Map<String, dynamic>.from(template[0]);
  final mini = Map<String, dynamic>.from(template[1]);
  air
    ..['node_id'] = 'peer-air'
    ..['device_name'] = longNames
        ? 'P2WLAN Air — 会议室超长设备名称用于验证换行与截断'
        : 'P2WLAN Air'
    ..['virtual_ip'] = '10.20.0.11'
    ..['bytes_sent'] = 12048
    ..['bytes_received'] = 22128;
  mini
    ..['node_id'] = 'peer-mini'
    ..['device_name'] = longNames
        ? 'P2WLAN Mini — Long synthetic device name for compact layout checks'
        : 'P2WLAN Mini'
    ..['virtual_ip'] = '10.20.0.12'
    ..['bytes_sent'] = 4200
    ..['bytes_received'] = 5300;
  (air['direct'] as Map<String, dynamic>)['latency_ms'] = 12;
  (mini['relay'] as Map<String, dynamic>)['latency_ms'] = 43;
  final peers = kind == 'empty' ? <Map<String, dynamic>>[] : [air, mini];
  raw['peers'] = peers;
  raw['stats'] = {
    ...(raw['stats'] as Map<String, dynamic>),
    'total_peers': peers.length,
    'direct_connections': kind == 'empty' ? 0 : 1,
    'relay_connections': kind == 'empty' ? 0 : 1,
    'total_bytes_sent': kind == 'empty' ? 0 : 16248,
    'total_bytes_received': kind == 'empty' ? 0 : 27428,
  };
  final fixture = _DFixture(
    dir,
    settings,
    status,
    TrafficHistoryStore(persistent: false),
  );
  fixture.peerIds = kind == 'empty' ? const [] : ['peer-air', 'peer-mini'];
  status.primary = DiagnosticsSnapshot.fromJson(raw);
  addTearDown(fixture.dispose);
  return fixture;
}

void _seedSamples(_DFixture fixture, {bool longNames = false}) {
  final base = DateTime.utc(2026, 1, 1, 12, 0, 0);
  final samples = [
    (base, base.add(const Duration(seconds: 10)), 2400, 3600),
    (
      base.add(const Duration(seconds: 10)),
      base.add(const Duration(seconds: 20)),
      3600,
      5200,
    ),
    (
      base.add(const Duration(seconds: 20)),
      base.add(const Duration(seconds: 30)),
      2800,
      7600,
    ),
    (
      base.add(const Duration(seconds: 30)),
      base.add(const Duration(seconds: 40)),
      4200,
      6200,
    ),
  ];
  for (final sample in samples) {
    fixture.status.pushSample(
      start: sample.$1,
      at: sample.$2,
      upload: sample.$3,
      download: sample.$4,
      peerIds: fixture.peerIds,
    );
  }
}

Future<void> _settle(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 600));
  await tester.pumpAndSettle();
}

Future<void> _pumpShell(
  WidgetTester tester,
  _DFixture fixture, {
  required Size size,
  required bool dark,
  required String language,
  required bool mobile,
  double textScale = 1,
  bool disableAnimations = false,
  bool withData = false,
  bool longNames = false,
}) async {
  debugDefaultTargetPlatformOverride = mobile
      ? TargetPlatform.android
      : TargetPlatform.macOS;
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final os = mobile ? 'android' : 'macos';
  final light = AppTheme.lightThemeFor(
    language,
    operatingSystem: os,
  ).copyWith(platform: mobile ? TargetPlatform.android : TargetPlatform.macOS);
  final darkTheme = AppTheme.darkThemeFor(
    language,
    operatingSystem: os,
  ).copyWith(platform: mobile ? TargetPlatform.android : TargetPlatform.macOS);
  await tester.pumpWidget(
    MaterialApp(
      debugShowCheckedModeBanner: false,
      locale: appLocaleForLanguageCode(language),
      supportedLocales: appSupportedLocales,
      localizationsDelegates: appLocalizationsDelegates,
      theme: light,
      darkTheme: darkTheme,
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
            child: TrafficHistoryScope(
              store: fixture.history,
              settings: fixture.settings.settings,
              onRefresh: () {},
              child: P2WlanShell(
                settingsStore: fixture.settings,
                statusStore: fixture.status,
                capabilities: PlatformCapabilities.fromPlatform(os),
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 120));
  if (withData) {
    _seedSamples(fixture, longNames: longNames);
    await _settle(tester);
    // Add a settled history point; no new sample means no animation.
    final base = DateTime.utc(2026, 1, 1, 12, 0, 0);
    fixture.status.pushSample(
      start: base.add(const Duration(seconds: 40)),
      at: base.add(const Duration(seconds: 50)),
      upload: 3200,
      download: 5000,
      peerIds: fixture.peerIds,
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 320));
    await tester.pumpAndSettle();
  } else {
    await tester.pumpAndSettle();
  }
}

Future<Map<String, Object?>> _capture(
  WidgetTester tester,
  String dir,
  String name,
  Map<String, Object?> meta,
) async {
  await tester.pump();
  final logical = Size(
    tester.view.physicalSize.width / tester.view.devicePixelRatio,
    tester.view.physicalSize.height / tester.view.devicePixelRatio,
  );
  final layer = tester.binding.renderViews.first.debugLayer as OffsetLayer;
  final image = await tester.runAsync(
    () => layer.toImage(Offset.zero & logical),
  );
  final bytes = await tester.runAsync(
    () => image!.toByteData(format: ui.ImageByteFormat.png),
  );
  image?.dispose();
  final png = bytes!.buffer.asUint8List();
  final target = File('$dir${Platform.pathSeparator}$name.png');
  await tester.runAsync(() async {
    await target.parent.create(recursive: true);
    await target.writeAsBytes(png, flush: true);
  });
  final sha = sha256.convert(png).toString();
  return {
    'name': name,
    'file': '$name.png',
    'logical_size': [logical.width.toInt(), logical.height.toInt()],
    'dpr': tester.view.devicePixelRatio,
    'bytes': png.length,
    'sha256': sha,
    ...meta,
  };
}

Map<String, Object?> _meta(
  _DFixture fixture, {
  required String scenario,
  required String theme,
  required String language,
  required Size size,
  required double scale,
  required bool mobile,
  required bool data,
}) => {
  'scenario': scenario,
  'theme': theme,
  'language': language,
  'logical_size': [size.width.toInt(), size.height.toInt()],
  'text_scale': scale,
  'shell': mobile ? 'android-real-shell' : 'macos-desktop-shell',
  'data': data
      ? '2 synthetic devices + 4 chart intervals'
      : '0 devices, no rate samples',
  'fixture': 'synthetic status_connected schema; peer names P2WLAN Air/Mini',
};

Future<void> _loadFonts() async {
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

  final candidates = <String>[
    if (Platform.environment['FLUTTER_ROOT'] case final root?)
      '$root/bin/cache/artifacts/material_fonts',
    '${File(Platform.resolvedExecutable).parent.parent.parent.path}/artifacts/material_fonts',
  ];
  final sdk = candidates.firstWhere((path) => Directory(path).existsSync());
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
  // The committed NotoSansSC subset has no Hangul (and omits part of the
  // traditional/Japanese repertoire). Complete those fallback families with
  // local system faces only for opt-in visual evidence capture; CI layout
  // tests do not depend on macOS system paths.
  final fullCjk = [
    File('/System/Library/Fonts/Supplemental/Arial Unicode.ttf'),
    File('/System/Library/Fonts/Supplemental/AppleGothic.ttf'),
  ];
  if (fullCjk.every((file) => file.existsSync())) {
    for (final family in const [
      'Malgun Gothic',
      'Apple SD Gothic Neo',
      'Noto Sans KR',
      'Noto Sans CJK KR',
      'Source Han Sans KR',
      'Microsoft JhengHei UI',
      'Yu Gothic UI',
      'PingFang TC',
      'Hiragino Sans',
    ]) {
      await register(family, fullCjk);
    }
  }
}

void main() {
  setUpAll(() async {
    if ((_captureDir ?? '').isNotEmpty || (_motionDir ?? '').isNotEmpty) {
      await _loadFonts();
    }
  });

  if ((_captureDir ?? '').isEmpty) {
    test(
      'D compact visual capture is opt-in',
      () {},
      skip: 'set P2WLAN_COMPACT_D_DIR',
    );
  } else {
    testWidgets('capture D compact dashboard before/after matrix', (
      tester,
    ) async {
      final manifest = <Map<String, Object?>>[];
      final dir = _captureDir!;
      final cases =
          <
            ({
              String name,
              Size size,
              String language,
              bool dark,
              bool mobile,
              double scale,
              bool data,
              bool longNames,
              String scroll,
              bool disableMotion,
            })
          >[
            (
              name: 'desktop-1080x752-light-zh-empty',
              size: const Size(1080, 752),
              language: 'zh-Hans',
              dark: false,
              mobile: false,
              scale: 1,
              data: false,
              longNames: false,
              scroll: 'none',
              disableMotion: false,
            ),
            (
              name: 'desktop-1080x752-dark-en-empty',
              size: const Size(1080, 752),
              language: 'en',
              dark: true,
              mobile: false,
              scale: 1,
              data: false,
              longNames: false,
              scroll: 'none',
              disableMotion: false,
            ),
            (
              name: 'desktop-1280x800-light-zh-data',
              size: const Size(1280, 800),
              language: 'zh-Hans',
              dark: false,
              mobile: false,
              scale: 1,
              data: true,
              longNames: false,
              scroll: 'none',
              disableMotion: false,
            ),
            (
              name: 'desktop-1280x800-dark-en-data',
              size: const Size(1280, 800),
              language: 'en',
              dark: true,
              mobile: false,
              scale: 1,
              data: true,
              longNames: false,
              scroll: 'none',
              disableMotion: false,
            ),
            (
              name: 'desktop-800x600-light-en-empty',
              size: const Size(800, 600),
              language: 'en',
              dark: false,
              mobile: false,
              scale: 1,
              data: false,
              longNames: false,
              scroll: 'none',
              disableMotion: false,
            ),
            (
              name: 'desktop-680x500-light-en-empty',
              size: const Size(680, 500),
              language: 'en',
              dark: false,
              mobile: false,
              scale: 1,
              data: false,
              longNames: false,
              scroll: 'none',
              disableMotion: false,
            ),
            (
              name: 'desktop-1280x800-light-en-long-names',
              size: const Size(1280, 800),
              language: 'en',
              dark: false,
              mobile: false,
              scale: 1,
              data: true,
              longNames: true,
              scroll: 'none',
              disableMotion: false,
            ),
            (
              name: 'desktop-1280x1320-light-zh-200',
              size: const Size(1280, 1320),
              language: 'zh-Hans',
              dark: false,
              mobile: false,
              scale: 2,
              data: true,
              longNames: false,
              scroll: 'none',
              disableMotion: false,
            ),
            for (final language in const [
              'zh-Hans',
              'zh-Hant',
              'en',
              'ja',
              'ko',
            ])
              (
                name:
                    'desktop-1024x768-light-${language == 'zh-Hans'
                        ? 'zh-hans'
                        : language == 'zh-Hant'
                        ? 'zh-hant'
                        : language}-data',
                size: const Size(1024, 768),
                language: language,
                dark: false,
                mobile: false,
                scale: 1,
                data: true,
                longNames: false,
                scroll: 'none',
                disableMotion: false,
              ),
            (
              name: 'mobile-390x844-light-zh-empty-top',
              size: const Size(390, 844),
              language: 'zh-Hans',
              dark: false,
              mobile: true,
              scale: 1,
              data: false,
              longNames: false,
              scroll: 'none',
              disableMotion: false,
            ),
            (
              name: 'mobile-390x844-light-zh-empty-lower',
              size: const Size(390, 844),
              language: 'zh-Hans',
              dark: false,
              mobile: true,
              scale: 1,
              data: false,
              longNames: false,
              scroll: 'traffic',
              disableMotion: false,
            ),
            (
              name: 'mobile-390x844-dark-en-data-top',
              size: const Size(390, 844),
              language: 'en',
              dark: true,
              mobile: true,
              scale: 1,
              data: true,
              longNames: false,
              scroll: 'none',
              disableMotion: false,
            ),
            (
              name: 'mobile-390x844-dark-en-data-devices',
              size: const Size(390, 844),
              language: 'en',
              dark: true,
              mobile: true,
              scale: 1,
              data: true,
              longNames: false,
              scroll: 'devices',
              disableMotion: false,
            ),
            (
              name: 'mobile-390x844-dark-en-data-traffic',
              size: const Size(390, 844),
              language: 'en',
              dark: true,
              mobile: true,
              scale: 1,
              data: true,
              longNames: false,
              scroll: 'traffic',
              disableMotion: false,
            ),
            (
              name: 'mobile-390x844-light-zh-200-traffic',
              size: const Size(390, 844),
              language: 'zh-Hans',
              dark: false,
              mobile: true,
              scale: 2,
              data: true,
              longNames: false,
              scroll: 'traffic',
              disableMotion: false,
            ),
            (
              name: 'mobile-390x844-light-en-long-devices',
              size: const Size(390, 844),
              language: 'en',
              dark: false,
              mobile: true,
              scale: 1,
              data: true,
              longNames: true,
              scroll: 'devices',
              disableMotion: false,
            ),
            (
              name: 'mobile-390x844-light-zh-reduced-motion',
              size: const Size(390, 844),
              language: 'zh-Hans',
              dark: false,
              mobile: true,
              scale: 1,
              data: true,
              longNames: false,
              scroll: 'traffic',
              disableMotion: true,
            ),
          ];
      for (final item in cases) {
        final fixture = await _fixture(
          tester,
          language: item.language,
          kind: item.data ? 'data' : 'empty',
          longNames: item.longNames,
        );
        await _pumpShell(
          tester,
          fixture,
          size: item.size,
          dark: item.dark,
          language: item.language,
          mobile: item.mobile,
          textScale: item.scale,
          disableAnimations: item.disableMotion,
          withData: item.data,
          longNames: item.longNames,
        );
        if (item.scroll != 'none') {
          final key = item.scroll == 'devices'
              ? const Key('home-devices-panel')
              : const Key('home-traffic-panel');
          final target = find.byKey(key);
          if (target.evaluate().isNotEmpty) {
            await tester.ensureVisible(target);
            await _settle(tester);
          }
        }
        expect(tester.takeException(), isNull, reason: item.name);
        manifest.add(
          await _capture(
            tester,
            dir,
            item.name,
            _meta(
              fixture,
              scenario: item.scroll == 'none'
                  ? 'home-top'
                  : 'home-${item.scroll}',
              theme: item.dark ? 'dark' : 'light',
              language: item.language,
              size: item.size,
              scale: item.scale,
              mobile: item.mobile,
              data: item.data,
            ),
          ),
        );
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
        debugDefaultTargetPlatformOverride = null;
      }
      final file = File('$dir${Platform.pathSeparator}manifest.json');
      await tester.runAsync(
        () => file.writeAsString(
          const JsonEncoder.withIndent('  ').convert({
            'group': 'D',
            'baseline': 'ce34d471d61cea79e1ec520ed88982ddcb17d921',
            'harness': 'test/compact_d_visual_test.dart',
            'cases': manifest,
          }),
          flush: true,
        ),
      );
    });

    testWidgets('capture D compact expanded diagnostics and history states', (
      tester,
    ) async {
      final dir = _captureDir!;
      final manifest = <Map<String, Object?>>[];
      Future<void> add(
        String name,
        Map<String, Object?> meta,
        Future<void> Function()? interact,
      ) async {
        if (interact != null) await interact();
        manifest.add(await _capture(tester, dir, name, meta));
      }

      // Desktop empty: expanded diagnostics stay flat and aligned.
      final empty = await _fixture(tester, language: 'zh-Hans', kind: 'empty');
      await _pumpShell(
        tester,
        empty,
        size: const Size(1080, 752),
        dark: false,
        language: 'zh-Hans',
        mobile: false,
      );
      await add(
        'supplementary-desktop-1080x752-light-zh-empty-diagnostics-expanded',
        {
          'scenario': 'home-diagnostics-expanded',
          'theme': 'light',
          'language': 'zh-Hans',
          'logical_size': [1080, 752],
          'text_scale': 1,
          'shell': 'macos-desktop-shell',
          'fixture': 'synthetic 0 devices',
        },
        () async {
          await tester.tap(find.byKey(const Key('home-connection-details')));
          await _settle(tester);
        },
      );
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      debugDefaultTargetPlatformOverride = null;

      // Desktop history retained with no live rate: fixed height and totals.
      final data = await _fixture(tester, language: 'zh-Hans', kind: 'data');
      await _pumpShell(
        tester,
        data,
        size: const Size(1280, 800),
        dark: false,
        language: 'zh-Hans',
        mobile: false,
        withData: true,
      );
      final plot = find.byKey(const Key('home-activity-plot'));
      final panel = find.byKey(const Key('home-traffic-panel'));
      final measuredHeight = tester.getSize(plot).height;
      final measuredTop = tester.getTopLeft(panel).dy;
      await add(
        'supplementary-desktop-1280x800-light-zh-data-history-no-rate',
        {
          'scenario': 'home-history-retained-no-live-rate',
          'theme': 'light',
          'language': 'zh-Hans',
          'logical_size': [1280, 800],
          'text_scale': 1,
          'shell': 'macos-desktop-shell',
          'fixture': 'synthetic 2 devices + 4 intervals, live rates removed',
          'plot_height': measuredHeight,
          'summary_top': measuredTop,
        },
        () async {
          data.status.clearRates();
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 120));
          await tester.pumpAndSettle();
        },
      );
      expect(tester.getSize(plot).height, closeTo(measuredHeight, 0.1));
      expect(tester.getTopLeft(panel).dy, closeTo(measuredTop, 0.1));
      await add(
        'supplementary-desktop-1280x800-light-zh-data-polling-unchanged',
        {
          'scenario': 'home-polling-unchanged',
          'theme': 'light',
          'language': 'zh-Hans',
          'logical_size': [1280, 800],
          'text_scale': 1,
          'shell': 'macos-desktop-shell',
          'fixture': 'synthetic 2 devices + 4 intervals, same snapshot poll',
          'plot_height': tester.getSize(plot).height,
          'summary_top': tester.getTopLeft(panel).dy,
        },
        () async {
          data.status.setPrimary(data.status.primary);
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 80));
        },
      );
      expect(tester.getSize(plot).height, closeTo(measuredHeight, 0.1));
      expect(tester.getTopLeft(panel).dy, closeTo(measuredTop, 0.1));
      await tester.tap(find.byKey(const Key('home-connection-details')));
      await _settle(tester);
      await add(
        'supplementary-desktop-1280x800-light-zh-data-diagnostics-expanded',
        {
          'scenario': 'home-diagnostics-expanded-with-data',
          'theme': 'light',
          'language': 'zh-Hans',
          'logical_size': [1280, 800],
          'text_scale': 1,
          'shell': 'macos-desktop-shell',
          'fixture': 'synthetic 2 devices + history',
        },
        null,
      );
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      debugDefaultTargetPlatformOverride = null;

      // Mobile real shell: expanded diagnostics after scrolling lower.
      final mobile = await _fixture(tester, language: 'zh-Hans', kind: 'empty');
      await _pumpShell(
        tester,
        mobile,
        size: const Size(390, 844),
        dark: false,
        language: 'zh-Hans',
        mobile: true,
      );
      await add(
        'supplementary-mobile-390x844-light-zh-empty-diagnostics-expanded',
        {
          'scenario': 'home-mobile-diagnostics-expanded',
          'theme': 'light',
          'language': 'zh-Hans',
          'logical_size': [390, 844],
          'text_scale': 1,
          'shell': 'android-real-shell',
          'fixture': 'synthetic 0 devices',
        },
        () async {
          final details = find.byKey(const Key('home-connection-details'));
          await tester.ensureVisible(details);
          await _settle(tester);
          await tester.tap(details);
          await _settle(tester);
        },
      );
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      debugDefaultTargetPlatformOverride = null;

      final file = File(
        '$dir${Platform.pathSeparator}supplementary-manifest.json',
      );
      await tester.runAsync(
        () => file.writeAsString(
          const JsonEncoder.withIndent('  ').convert({
            'group': 'D',
            'baseline': 'ce34d471d61cea79e1ec520ed88982ddcb17d921',
            'harness': 'test/compact_d_visual_test.dart',
            'note': 'after-only supplementary states; paired before/after lives in manifest.json',
            'cases': manifest,
          }),
          flush: true,
        ),
      );
    });
  }

  if ((_motionDir ?? '').isEmpty) {
    test(
      'D compact motion capture is opt-in',
      () {},
      skip: 'set P2WLAN_COMPACT_D_MOTION_DIR',
    );
  } else {
    testWidgets('capture D compact chart motion timeline frames', (
      tester,
    ) async {
      final dir = _motionDir!;
      final frames = <Map<String, Object?>>[];
      final fixture = await _fixture(tester, language: 'zh-Hans', kind: 'data');
      await _pumpShell(
        tester,
        fixture,
        size: const Size(1280, 800),
        dark: false,
        language: 'zh-Hans',
        mobile: false,
        withData: true,
      );
      final base = DateTime.utc(2026, 1, 1, 12, 0, 0);
      final plot = find.byKey(const Key('home-activity-plot'));
      final summary = find.byKey(const Key('home-traffic-panel'));
      double? plotHeight() =>
          plot.evaluate().isEmpty ? null : tester.getSize(plot).height;
      double summaryTop() => tester.getTopLeft(summary).dy;
      double? motionValue() {
        if (plot.evaluate().isEmpty) return null;
        final painter = tester.widget<CustomPaint>(plot).painter as dynamic;
        final animation = painter.animation as Animation<double>?;
        return animation?.value;
      }

      Future<void> record(String name, int tMs, String phase) async {
        await tester.pump();
        final meta = {
          'phase': phase,
          't_ms': tMs,
          'animation_value': motionValue(),
          'plot_height': plotHeight(),
          'summary_top': summaryTop(),
        };
        frames.add(
          await _capture(tester, dir, name, {
            'scenario': 'D chart motion timeline',
            'theme': 'light',
            'language': 'zh-Hans',
            'logical_size': [1280, 800],
            'text_scale': 1,
            'shell': 'macos-desktop-shell',
            'fixture': 'synthetic P2WLAN Air/Mini + interval samples',
            ...meta,
          }),
        );
      }

      // History retained while a new sample animates: real ticker frames.
      fixture.status.pushSample(
        start: base.add(const Duration(seconds: 50)),
        at: base.add(const Duration(seconds: 60)),
        upload: 4600,
        download: 7000,
        peerIds: fixture.peerIds,
      );
      await tester.pump();
      await record('timeline-000ms', 0, 'append-start');
      await tester.pump(const Duration(milliseconds: 65));
      await record('timeline-065ms', 65, 'append-mid');
      await tester.pump(const Duration(milliseconds: 65));
      await record('timeline-130ms', 130, 'append-mid');
      await tester.pump(const Duration(milliseconds: 65));
      await record('timeline-195ms', 195, 'append-mid');
      await tester.pump(const Duration(milliseconds: 65));
      await record('timeline-260ms', 260, 'append-settled');
      await tester.pumpAndSettle();
      await record('timeline-settled', 260, 'settled');

      final measuredHeight = plotHeight();
      final measuredTop = summaryTop();

      // No new rate samples while history exists: height and totals do not jump.
      fixture.status.clearRates();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      await record('state-history-no-rate', 100, 'noSample-with-history');
      expect(plotHeight(), isNotNull);
      expect(plotHeight()!, closeTo(measuredHeight!, 0.1));
      expect(summaryTop(), closeTo(measuredTop, 0.1));

      // Polling refresh with unchanged sample must keep the same geometry.
      fixture.status.setPrimary(fixture.status.primary);
      await tester.pump();
      await record('state-polling-unchanged', 100, 'polling-same-samples');
      expect(plotHeight(), closeTo(measuredHeight, 0.1));
      expect(summaryTop(), closeTo(measuredTop, 0.1));

      // Interrupted animation: add a sample, then another before settle.
      fixture.status.pushSample(
        start: base.add(const Duration(seconds: 60)),
        at: base.add(const Duration(seconds: 70)),
        upload: 3800,
        download: 6200,
        peerIds: fixture.peerIds,
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      await record('interrupt-100ms', 100, 'append-before-interrupt');
      fixture.status.pushSample(
        start: base.add(const Duration(seconds: 70)),
        at: base.add(const Duration(seconds: 80)),
        upload: 5200,
        download: 6400,
        peerIds: fixture.peerIds,
      );
      await tester.pump();
      await record('interrupt-restart-000ms', 0, 'interrupt-restart');
      await tester.pump(const Duration(milliseconds: 130));
      await record('interrupt-restart-130ms', 130, 'interrupt-progress');
      await tester.pumpAndSettle();
      await record('interrupt-settled', 260, 'interrupt-settled');

      // Reduced motion: same state renders settled instantly.
      final reduced = await _fixture(tester, language: 'zh-Hans', kind: 'data');
      await _pumpShell(
        tester,
        reduced,
        size: const Size(1280, 800),
        dark: false,
        language: 'zh-Hans',
        mobile: false,
        disableAnimations: true,
        withData: true,
      );
      reduced.status.pushSample(
        start: base.add(const Duration(seconds: 50)),
        at: base.add(const Duration(seconds: 60)),
        upload: 4600,
        download: 7000,
        peerIds: reduced.peerIds,
      );
      await tester.pump();
      await record('reduced-000ms', 0, 'reduced-motion-static');
      expect(motionValue(), 1.0);
      await tester.pump(const Duration(milliseconds: 260));
      await record('reduced-260ms', 260, 'reduced-motion-static');

      debugDefaultTargetPlatformOverride = null;
      final file = File('$dir${Platform.pathSeparator}manifest.json');
      await tester.runAsync(
        () => file.writeAsString(
          const JsonEncoder.withIndent('  ').convert({
            'group': 'D',
            'baseline': 'ce34d471d61cea79e1ec520ed88982ddcb17d921',
            'harness': 'test/compact_d_visual_test.dart',
            'motion': 'chart window append / interrupt / noSample-with-history / reduced-motion',
            'frames': frames,
          }),
          flush: true,
        ),
      );
    });
  }
}
