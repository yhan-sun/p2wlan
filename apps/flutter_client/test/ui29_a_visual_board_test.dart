import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:p2wlan_flutter_client/app/app_strings.dart';
import 'package:p2wlan_flutter_client/app/app_theme.dart';
import 'package:p2wlan_flutter_client/app/app_tokens.dart';
import 'package:p2wlan_flutter_client/app/p2wlan_colors.dart';
import 'package:p2wlan_flutter_client/shared/widgets/desktop_icon.dart';
import 'package:p2wlan_flutter_client/shared/widgets/p2wlan_brand.dart';
import 'package:p2wlan_flutter_client/shared/widgets/p2wlan_connection_visual.dart';

/// Opt-in visual evidence for UI-29/30/35 Group A shared brand foundations.
///
/// Normal tests do not touch the filesystem. Set
/// `P2WLAN_UI29A_SCREENSHOT_DIR` to write full-size (devicePixelRatio 1)
/// production component boards for before/after review.
const _sizeIcons = [
  'nav-overview',
  'nav-devices',
  'nav-networks',
  'nav-diagnostics',
  'nav-settings',
  'path-direct',
  'path-relay',
  'path-unavailable',
  'power',
  'shield',
  'laptop',
  'activity',
];

const _labelsEn = {
  'activity': 'Activity',
  'arrow-down': 'Down',
  'arrow-right': 'Right',
  'arrow-up-down': 'Traffic',
  'arrow-up': 'Up',
  'chevron-down': 'Expand',
  'chevron-right': 'Open',
  'clock': 'Time',
  'copy': 'Copy',
  'gamepad': 'Gamepad',
  'globe': 'Network',
  'home': 'Home',
  'infinity': 'Brand',
  'keyboard': 'Keyboard',
  'laptop': 'Laptop',
  'layers': 'Rooms',
  'link': 'Link',
  'log-in': 'Sign in',
  'monitor': 'Monitor',
  'monitor-local': 'Local',
  'more': 'More',
  'nav-devices': 'Devices',
  'nav-diagnostics': 'Diagnostics',
  'nav-networks': 'Rooms',
  'nav-overview': 'Overview',
  'nav-settings': 'Settings',
  'network': 'Network',
  'path-direct': 'Direct',
  'path-probing': 'Probing',
  'path-relay': 'Relay',
  'path-unavailable': 'Unavailable',
  'pencil': 'Edit',
  'plus': 'Add',
  'power': 'Toggle',
  'refresh': 'Refresh',
  'search': 'Search',
  'server': 'Server',
  'settings': 'Settings',
  'shield': 'Security',
  'sliders': 'Settings',
  'smartphone': 'Phone',
  'speed-test': 'Speed test',
  'status-alert': 'Alert',
  'status-check': 'Success',
  'status-info': 'Info',
  'users': 'Members',
  'wake': 'Wake',
};

void main() {
  setUpAll(_loadFonts);

  testWidgets('UI29 A shared foundation board renders in light and dark', (
    tester,
  ) async {
    final outputDir = Platform.environment['P2WLAN_UI29A_SCREENSHOT_DIR'];
    final label =
        Platform.environment['P2WLAN_UI29A_CAPTURE_LABEL']?.trim().isNotEmpty ==
            true
        ? Platform.environment['P2WLAN_UI29A_CAPTURE_LABEL']!.trim()
        : _gitLabel();
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1240, 1024);
    final trayImages = await _loadTrayImages(tester);

    for (final dark in [false, true]) {
      for (final language in const ['zh-Hans', 'en']) {
        await tester.pumpWidget(
          MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: dark
                ? AppTheme.darkThemeFor(language, operatingSystem: 'macos')
                : AppTheme.lightThemeFor(language, operatingSystem: 'macos'),
            home: Material(
              child: _Board(
                dark: dark,
                language: language,
                label: label,
                trayImages: trayImages,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        if (outputDir != null && outputDir.trim().isNotEmpty) {
          final theme = dark ? 'dark' : 'light';
          final lang = language == 'zh-Hans' ? 'zh' : 'en';
          await _saveScreenshot(tester, outputDir, 'icons_${theme}_$lang');
        }
      }
    }
  });

  testWidgets('UI29 A brand mark and connection state board renders', (
    tester,
  ) async {
    final outputDir = Platform.environment['P2WLAN_UI29A_SCREENSHOT_DIR'];
    final label =
        Platform.environment['P2WLAN_UI29A_CAPTURE_LABEL']?.trim().isNotEmpty ==
            true
        ? Platform.environment['P2WLAN_UI29A_CAPTURE_LABEL']!.trim()
        : _gitLabel();
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1240, 760);
    for (final dark in [false, true]) {
      for (final language in const ['zh-Hans', 'en']) {
        await tester.pumpWidget(
          MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: dark
                ? AppTheme.darkThemeFor(language, operatingSystem: 'macos')
                : AppTheme.lightThemeFor(language, operatingSystem: 'macos'),
            home: Material(
              child: _BrandBoard(dark: dark, language: language, label: label),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        if (outputDir != null && outputDir.trim().isNotEmpty) {
          await _saveScreenshot(
            tester,
            outputDir,
            'brand_${dark ? 'dark' : 'light'}_${language == 'zh-Hans' ? 'zh' : 'en'}',
          );
        }
      }
    }
  });

  testWidgets('UI29 A one-shot handshake frames and static fallback', (
    tester,
  ) async {
    final outputDir = Platform.environment['P2WLAN_UI29A_SCREENSHOT_DIR'];
    final label =
        Platform.environment['P2WLAN_UI29A_CAPTURE_LABEL']?.trim().isNotEmpty ==
            true
        ? Platform.environment['P2WLAN_UI29A_CAPTURE_LABEL']!.trim()
        : _gitLabel();
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(980, 360);
    Future<void> capture(String name) async {
      if (outputDir != null && outputDir.trim().isNotEmpty) {
        await _saveScreenshot(tester, outputDir, 'motion/$name');
      }
    }

    final snapshot = ValueNotifier<_MotionSnapshot>(
      const _MotionSnapshot(
        P2WlanDoubleRingState.idle,
        0,
        'idle · no handshake running',
      ),
    );
    await tester.pumpWidget(_motionApp(snapshot, label: label));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    snapshot.value = const _MotionSnapshot(
      P2WlanDoubleRingState.connected,
      0,
      'start · 0 ms · one-shot begins',
    );
    await tester.pump();
    expect(find.byType(P2WlanConnectionVisual), findsOneWidget);
    await capture('01_start_000ms');

    await tester.pump(const Duration(milliseconds: 160));
    snapshot.value = const _MotionSnapshot(
      P2WlanDoubleRingState.connected,
      160,
      'transition · 160 ms',
    );
    await tester.pump();
    expect(find.byType(P2WlanHandshakeTrace), findsOneWidget);
    await capture('02_transition_160ms');

    await tester.pump(const Duration(milliseconds: 220));
    snapshot.value = const _MotionSnapshot(
      P2WlanDoubleRingState.connected,
      380,
      'peak · 380 ms',
    );
    await tester.pump();
    expect(find.byType(P2WlanHandshakeTrace), findsOneWidget);
    await capture('03_peak_380ms');

    await tester.pump(const Duration(milliseconds: 430));
    await tester.pumpAndSettle();
    snapshot.value = const _MotionSnapshot(
      P2WlanDoubleRingState.connected,
      810,
      'settle · 810 ms · trail ended',
    );
    await tester.pump();
    expect(find.byType(P2WlanHandshakeTrace), findsNothing);
    await capture('04_settle_810ms');

    snapshot.value = const _MotionSnapshot(
      P2WlanDoubleRingState.idle,
      0,
      'idle reset',
    );
    await tester.pumpAndSettle();
    snapshot.value = const _MotionSnapshot(
      P2WlanDoubleRingState.connected,
      0,
      'restart · 0 ms',
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 180));
    snapshot.value = const _MotionSnapshot(
      P2WlanDoubleRingState.connected,
      180,
      'in flight · 180 ms',
    );
    await tester.pump();
    expect(find.byType(P2WlanHandshakeTrace), findsOneWidget);

    snapshot.value = const _MotionSnapshot(
      P2WlanDoubleRingState.offline,
      180,
      'cancel requested · phase offline',
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 90));
    snapshot.value = const _MotionSnapshot(
      P2WlanDoubleRingState.offline,
      270,
      'reverse · 90 ms into 180 ms cancel',
    );
    await tester.pump();
    expect(find.byType(P2WlanHandshakeTrace), findsOneWidget);
    await capture('05_cancel_reverse_270ms');

    await tester.pumpAndSettle();
    snapshot.value = const _MotionSnapshot(
      P2WlanDoubleRingState.offline,
      360,
      'cancelled · settled static offline',
    );
    await tester.pump();
    expect(find.byType(P2WlanHandshakeTrace), findsNothing);
    await capture('06_cancelled_offline');

    final reduced = ValueNotifier<_MotionSnapshot>(
      const _MotionSnapshot(
        P2WlanDoubleRingState.connecting,
        0,
        'reduced motion · connecting',
      ),
    );
    await tester.pumpWidget(
      _motionApp(reduced, label: label, disableAnimations: true),
    );
    await tester.pumpAndSettle();
    reduced.value = const _MotionSnapshot(
      P2WlanDoubleRingState.connected,
      0,
      'reduced motion · connected static fallback',
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 380));
    expect(find.byType(P2WlanHandshakeTrace), findsNothing);
    expect(tester.binding.hasScheduledFrame, isFalse);
    await capture('07_reduced_motion_static');

    final offscreen = ValueNotifier<_MotionSnapshot>(
      const _MotionSnapshot(
        P2WlanDoubleRingState.connecting,
        0,
        'offscreen ticker disabled',
      ),
    );
    await tester.pumpWidget(
      _motionApp(offscreen, label: label, tickerEnabled: false),
    );
    await tester.pumpAndSettle();
    offscreen.value = const _MotionSnapshot(
      P2WlanDoubleRingState.connected,
      0,
      'offscreen · connected stays static',
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.byType(P2WlanHandshakeTrace), findsNothing);
    expect(tester.binding.hasScheduledFrame, isFalse);
    await capture('08_offscreen_static');
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
  });
}

Future<Map<String, ui.Image>> _loadTrayImages(WidgetTester tester) async {
  const assets = [
    'assets/tray_icon.png',
    'assets/tray_icon_macos_off.png',
    'assets/tray_icon_macos_busy.png',
    'assets/tray_icon_macos_on.png',
    'assets/tray_icon_macos_attention.png',
  ];
  final images = await tester.runAsync(() async {
    final result = <String, ui.Image>{};
    for (final asset in assets) {
      final bytes = File(asset).readAsBytesSync();
      final codec = await ui.instantiateImageCodec(bytes);
      final frame = await codec.getNextFrame();
      result[asset] = frame.image;
    }
    return result;
  });
  return images!;
}

String _gitLabel() {
  try {
    final result = Process.runSync('git', ['rev-parse', '--short=12', 'HEAD']);
    return result.exitCode == 0 ? (result.stdout as String).trim() : 'unknown';
  } catch (_) {
    return 'unknown';
  }
}

Future<void> _saveScreenshot(
  WidgetTester tester,
  String directory,
  String name,
) async {
  await tester.pump();
  final ratio = tester.view.devicePixelRatio;
  final size = Size(
    tester.view.physicalSize.width / ratio,
    tester.view.physicalSize.height / ratio,
  );
  final layer = tester.binding.renderViews.first.debugLayer as OffsetLayer;
  final image = await tester.runAsync(() => layer.toImage(Offset.zero & size));
  final bytes = await tester.runAsync(
    () => image!.toByteData(format: ui.ImageByteFormat.png),
  );
  image?.dispose();
  await tester.runAsync(() async {
    final file = File('$directory${Platform.pathSeparator}$name.png');
    await file.parent.create(recursive: true);
    await file.writeAsBytes(bytes!.buffer.asUint8List(), flush: true);
  });
}

Future<void> _loadFonts() async {
  final artifacts = File(Platform.resolvedExecutable).parent.parent.parent.path;
  final candidates = <String>[
    if (Platform.environment['FLUTTER_ROOT'] case final root?)
      '$root/bin/cache/artifacts/material_fonts',
    '$artifacts/material_fonts',
    '$artifacts/artifacts/material_fonts',
  ];
  String? sdkRoboto;
  for (final candidate in candidates) {
    if (Directory(candidate).existsSync()) {
      sdkRoboto = candidate;
      break;
    }
  }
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

  if (sdkRoboto != null) {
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
  }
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
    'Arial',
    'sans-serif',
  ]) {
    await register(family, cjk);
  }
}

Map<String, String> _labelsFor(String language, AppStrings strings) {
  if (language != 'zh-Hans') return _labelsEn;
  return {
    ..._labelsEn,
    'home': strings.home,
    'nav-overview': strings.home,
    'nav-devices': strings.devices,
    'nav-diagnostics': strings.diagnostics,
    'nav-settings': strings.settings,
    'settings': strings.settings,
    'path-direct': strings.direct,
    'path-relay': strings.relay,
    'path-probing': strings.probing,
    'path-unavailable': strings.offline,
    'copy': strings.copy,
    'refresh': strings.refresh,
    'speed-test': strings.speedTest,
    'wake': strings.settingsAllowRemoteWake,
    'power': strings.connected,
    'link': strings.path,
  };
}

class _Board extends StatelessWidget {
  const _Board({
    required this.dark,
    required this.language,
    required this.label,
    required this.trayImages,
  });

  final bool dark;
  final String language;
  final String label;
  final Map<String, ui.Image> trayImages;

  @override
  Widget build(BuildContext context) {
    final colors = P2WlanColors.of(context);
    final strings = AppStrings.fromCode(language);
    final labels = _labelsFor(language, strings);
    final names = DesktopIcons.assetNames.values.toSet().toList()..sort();
    return ColoredBox(
      color: dark ? AppTokens.colorDarkBg : AppTokens.colorDesktopCanvas,
      child: Padding(
        padding: const EdgeInsets.all(28),
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: colors.surface,
            borderRadius: BorderRadius.circular(20),
            border: Border.all(color: colors.border),
          ),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(26, 22, 26, 18),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _Header(
                  dark: dark,
                  language: language,
                  colors: colors,
                  trayImages: trayImages,
                ),
                const SizedBox(height: 16),
                Divider(height: 1, color: colors.divider),
                const SizedBox(height: 14),
                _SectionTitle(
                  text: 'Optical sizes · 16 / 20 / 24 / 32 px (native pixels)',
                  colors: colors,
                ),
                const SizedBox(height: 8),
                _SizeLadder(names: _sizeIcons, labels: labels, colors: colors),
                const SizedBox(height: 16),
                Divider(height: 1, color: colors.divider),
                const SizedBox(height: 14),
                _SectionTitle(
                  text: 'Shared icon family · 24 px · one optical grid',
                  colors: colors,
                ),
                const SizedBox(height: 10),
                Expanded(
                  child: LayoutBuilder(
                    builder: (context, constraints) {
                      const columns = 8;
                      final rows = (names.length / columns).ceil();
                      final cellWidth =
                          (constraints.maxWidth - (columns - 1) * 8) / columns;
                      final cellHeight = constraints.maxHeight / rows;
                      return Wrap(
                        spacing: 8,
                        runSpacing: 0,
                        children: [
                          for (final name in names)
                            SizedBox(
                              width: cellWidth,
                              height: cellHeight,
                              child: _IconCell(
                                name: name,
                                label: labels[name] ?? name,
                                colors: colors,
                              ),
                            ),
                        ],
                      );
                    },
                  ),
                ),
                const SizedBox(height: 8),
                Divider(height: 1, color: colors.divider),
                const SizedBox(height: 10),
                _Footer(
                  label: label,
                  dark: dark,
                  language: language,
                  colors: colors,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _Header extends StatelessWidget {
  const _Header({
    required this.dark,
    required this.language,
    required this.colors,
    required this.trayImages,
  });

  final bool dark;
  final String language;
  final P2WlanColors colors;
  final Map<String, ui.Image> trayImages;

  @override
  Widget build(BuildContext context) {
    final isZh = language == 'zh-Hans';
    final trayAssets = [
      'assets/tray_icon.png',
      'assets/tray_icon_macos_off.png',
      'assets/tray_icon_macos_busy.png',
      'assets/tray_icon_macos_on.png',
      'assets/tray_icon_macos_attention.png',
    ];
    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        SvgPicture.asset(
          'assets/p2wlan_icon.svg',
          width: 72,
          height: 72,
          excludeFromSemantics: true,
        ),
        const SizedBox(width: 14),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'P2WLAN',
                style: TextStyle(
                  fontSize: 25,
                  fontWeight: FontWeight.w700,
                  letterSpacing: -0.4,
                  color: colors.textPrimary,
                ),
              ),
              const SizedBox(height: 3),
              Text(
                'Original infinity identity · shared icons / app icon / tray',
                style: TextStyle(fontSize: 12, color: colors.textSecondary),
              ),
              const SizedBox(height: 2),
              Text(
                'Production components · ${dark ? 'Dark' : 'Light'} · ${isZh ? AppStrings.fromCode(language).simplifiedChinese : 'English'} · 1240×1024 · 1x',
                style: TextStyle(fontSize: 11, color: colors.textMuted),
              ),
            ],
          ),
        ),
        const SizedBox(width: 16),
        Column(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            _SectionTitle(text: 'App icon & tray', colors: colors),
            const SizedBox(height: 6),
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final asset in trayAssets)
                  Padding(
                    padding: const EdgeInsets.only(left: 6),
                    child: Container(
                      width: 36,
                      height: 36,
                      padding: const EdgeInsets.all(4),
                      decoration: BoxDecoration(
                        color: dark
                            ? const Color(0xFF11151F)
                            : const Color(0xFFF1F5F8),
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(color: colors.border),
                      ),
                      child: RawImage(
                        image: trayImages[asset],
                        width: 28,
                        height: 28,
                        filterQuality: FilterQuality.none,
                      ),
                    ),
                  ),
              ],
            ),
          ],
        ),
      ],
    );
  }
}

class _SectionTitle extends StatelessWidget {
  const _SectionTitle({required this.text, required this.colors});
  final String text;
  final P2WlanColors colors;

  @override
  Widget build(BuildContext context) => Text(
    text,
    style: TextStyle(
      fontSize: 12,
      fontWeight: FontWeight.w600,
      letterSpacing: 0.2,
      color: colors.textSecondary,
    ),
  );
}

class _SizeLadder extends StatelessWidget {
  const _SizeLadder({
    required this.names,
    required this.labels,
    required this.colors,
  });

  final List<String> names;
  final Map<String, String> labels;
  final P2WlanColors colors;

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        for (var row = 0; row < 3; row++)
          SizedBox(
            height: 42,
            child: Row(
              children: [
                for (var col = 0; col < 4; col++)
                  Expanded(
                    child: _SizeCell(
                      name: names[row * 4 + col],
                      label: labels[names[row * 4 + col]] ?? '',
                      colors: colors,
                    ),
                  ),
              ],
            ),
          ),
      ],
    );
  }
}

class _SizeCell extends StatelessWidget {
  const _SizeCell({
    required this.name,
    required this.label,
    required this.colors,
  });

  final String name;
  final String label;
  final P2WlanColors colors;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        SizedBox(
          width: 72,
          child: Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: 10, color: colors.textMuted),
          ),
        ),
        for (final size in const [16.0, 20.0, 24.0, 32.0])
          Padding(
            padding: const EdgeInsets.only(right: 6),
            child: SizedBox(
              width: 32,
              height: 32,
              child: Center(
                child: DesktopIcon(name, size: size, color: colors.focus),
              ),
            ),
          ),
      ],
    );
  }
}

class _IconCell extends StatelessWidget {
  const _IconCell({
    required this.name,
    required this.label,
    required this.colors,
  });

  final String name;
  final String label;
  final P2WlanColors colors;

  @override
  Widget build(BuildContext context) => Column(
    mainAxisAlignment: MainAxisAlignment.center,
    children: [
      SizedBox(
        width: 32,
        height: 32,
        child: Center(
          child: DesktopIcon(name, size: 24, color: colors.textSecondary),
        ),
      ),
      const SizedBox(height: 3),
      Text(
        label,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(fontSize: 10, color: colors.textMuted),
      ),
    ],
  );
}

class _Footer extends StatelessWidget {
  const _Footer({
    required this.label,
    required this.dark,
    required this.language,
    required this.colors,
  });

  final String label;
  final bool dark;
  final String language;
  final P2WlanColors colors;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Expanded(
          child: Text(
            'Fixture: synthetic icon board; no network/account/daemon; rendered by real DesktopIcon + AppTheme; native 1x pixels.',
            maxLines: 2,
            style: TextStyle(fontSize: 10, color: colors.textMuted),
          ),
        ),
        const SizedBox(width: 12),
        Text(
          '$label  ·  ${dark ? 'dark' : 'light'}  ·  $language',
          style: TextStyle(
            fontSize: 10,
            fontFeatures: AppTokens.tabularFontFeatures,
            color: colors.textMuted,
          ),
        ),
      ],
    );
  }
}

class _BrandBoard extends StatelessWidget {
  const _BrandBoard({
    required this.dark,
    required this.language,
    required this.label,
  });

  final bool dark;
  final String language;
  final String label;

  @override
  Widget build(BuildContext context) {
    final colors = P2WlanColors.of(context);
    final strings = AppStrings.fromCode(language);
    final states = P2WlanDoubleRingState.values;
    return ColoredBox(
      color: dark ? AppTokens.colorDarkBg : AppTokens.colorDesktopCanvas,
      child: Padding(
        padding: const EdgeInsets.all(28),
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: colors.surface,
            borderRadius: BorderRadius.circular(20),
            border: Border.all(color: colors.border),
          ),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(26, 22, 26, 18),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    const P2WlanBrandMark(size: 56),
                    const SizedBox(width: 14),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'P2WLAN',
                            style: TextStyle(
                              fontSize: 25,
                              fontWeight: FontWeight.w700,
                              letterSpacing: -0.4,
                              color: colors.textPrimary,
                            ),
                          ),
                          const SizedBox(height: 3),
                          Text(
                            'Original infinity mark · original blue→green gradient · connection ribbon unchanged',
                            style: TextStyle(
                              fontSize: 12,
                              color: colors.textSecondary,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            'Production components · ${dark ? 'Dark' : 'Light'} · ${language == 'zh-Hans' ? strings.simplifiedChinese : 'English'} · 1240×760 · 1x',
                            style: TextStyle(
                              fontSize: 11,
                              color: colors.textMuted,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 18),
                Divider(height: 1, color: colors.divider),
                const SizedBox(height: 14),
                Text(
                  'Original brand mark · 16 / 20 / 24 / 32 / 48 / 64 px · gradient + single-tone',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: colors.textSecondary,
                  ),
                ),
                const SizedBox(height: 8),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    for (final size in const [
                      16.0,
                      20.0,
                      24.0,
                      32.0,
                      48.0,
                      64.0,
                    ])
                      Padding(
                        padding: const EdgeInsets.only(right: 24),
                        child: Column(
                          children: [
                            P2WlanBrandMark(size: size),
                            const SizedBox(height: 4),
                            Text(
                              '${size.toInt()}',
                              style: TextStyle(
                                fontSize: 10,
                                color: colors.textMuted,
                              ),
                            ),
                          ],
                        ),
                      ),
                    const SizedBox(width: 12),
                    P2WlanBrandMark(
                      size: 32,
                      useBrandGradient: false,
                      color: colors.textSecondary,
                    ),
                    const SizedBox(width: 12),
                    P2WlanBrandMark(
                      size: 32,
                      useBrandGradient: false,
                      color: colors.textSecondary,
                      secondaryColor: colors.focus,
                    ),
                  ],
                ),
                const SizedBox(height: 18),
                Divider(height: 1, color: colors.divider),
                const SizedBox(height: 14),
                Text(
                  'Double-ring connection states · static vector · idle / connecting / connected / degraded / offline',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: colors.textSecondary,
                  ),
                ),
                const SizedBox(height: 10),
                Row(
                  children: [
                    for (final state in states)
                      Expanded(
                        child: Column(
                          children: [
                            P2WlanDoubleRing(
                              width: 220,
                              height: 100,
                              state: state,
                              progress:
                                  state == P2WlanDoubleRingState.connecting
                                  ? 0.55
                                  : 1,
                            ),
                            const SizedBox(height: 4),
                            Text(
                              state.name,
                              style: TextStyle(
                                fontSize: 11,
                                color: colors.textMuted,
                              ),
                            ),
                          ],
                        ),
                      ),
                  ],
                ),
                const Spacer(),
                Divider(height: 1, color: colors.divider),
                const SizedBox(height: 10),
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        'Fixture: synthetic brand board; no network/account/daemon; real P2WlanBrandMark + P2WlanDoubleRing painters; native 1x pixels.',
                        style: TextStyle(fontSize: 10, color: colors.textMuted),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Text(
                      '$label  ·  ${dark ? 'dark' : 'light'}  ·  $language',
                      style: TextStyle(
                        fontSize: 10,
                        fontFeatures: AppTokens.tabularFontFeatures,
                        color: colors.textMuted,
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _MotionSnapshot {
  const _MotionSnapshot(this.phase, this.elapsedMs, this.note);

  final P2WlanDoubleRingState phase;
  final int elapsedMs;
  final String note;
}

Widget _motionApp(
  ValueNotifier<_MotionSnapshot> snapshot, {
  required String label,
  bool disableAnimations = false,
  bool tickerEnabled = true,
}) {
  return MaterialApp(
    debugShowCheckedModeBanner: false,
    theme: AppTheme.darkThemeFor('zh-Hans', operatingSystem: 'macos'),
    builder: (context, child) => MediaQuery(
      data: MediaQuery.of(context)
          .copyWith(disableAnimations: disableAnimations),
      child: TickerMode(enabled: tickerEnabled, child: child!),
    ),
    home: Material(
      child: _MotionFrame(snapshot: snapshot, label: label),
    ),
  );
}

class _MotionFrame extends StatelessWidget {
  const _MotionFrame({required this.snapshot, required this.label});

  final ValueNotifier<_MotionSnapshot> snapshot;
  final String label;

  @override
  Widget build(BuildContext context) {
    final colors = P2WlanColors.of(context);
    return ColoredBox(
      color: AppTokens.colorDarkBg,
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: colors.surface,
            borderRadius: BorderRadius.circular(18),
            border: Border.all(color: colors.border),
          ),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(22, 18, 22, 14),
            child: ValueListenableBuilder<_MotionSnapshot>(
              valueListenable: snapshot,
              builder: (context, state, child) => Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      P2WlanConnectionVisual(
                        key: const ValueKey('ui29-connection-ring'),
                        width: 450,
                        height: 205,
                        phase: state.phase,
                        progress:
                            state.phase == P2WlanDoubleRingState.connecting
                            ? 0.55
                            : 1,
                      ),
                      const SizedBox(width: 24),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'ONE-SHOT HANDSHAKE',
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w700,
                                letterSpacing: 0.4,
                                color: colors.focus,
                              ),
                            ),
                            const SizedBox(height: 8),
                            Text(
                              state.phase.name,
                              style: TextStyle(
                                fontSize: 24,
                                fontWeight: FontWeight.w700,
                                color: colors.textPrimary,
                              ),
                            ),
                            const SizedBox(height: 8),
                            Text(
                              state.note,
                              style: TextStyle(
                                fontSize: 13,
                                color: colors.textSecondary,
                              ),
                            ),
                            const SizedBox(height: 10),
                            Text(
                              't = ${state.elapsedMs} ms',
                              style: TextStyle(
                                fontSize: 13,
                                fontFeatures: AppTokens.tabularFontFeatures,
                                color: colors.textMuted,
                              ),
                            ),
                            const SizedBox(height: 6),
                            Text(
                              'Sampled from real widget frames; timestamps are the controller timeline, not a performance claim.',
                              style: TextStyle(
                                fontSize: 10,
                                color: colors.textMuted,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                  const Spacer(),
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          'Dark · zh-Hans · 980×360 · real P2WlanConnectionVisual / P2WlanDoubleRing / P2WlanHandshakeTrace · synthetic fixture.',
                          style: TextStyle(
                            fontSize: 10,
                            color: colors.textMuted,
                          ),
                        ),
                      ),
                      Text(
                        '$label  ·  motion',
                        style: TextStyle(
                          fontSize: 10,
                          fontFeatures: AppTokens.tabularFontFeatures,
                          color: colors.textMuted,
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
