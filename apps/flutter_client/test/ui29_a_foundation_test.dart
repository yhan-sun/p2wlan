import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:p2wlan_flutter_client/app/app_theme.dart';
import 'package:p2wlan_flutter_client/app/app_tokens.dart';
import 'package:p2wlan_flutter_client/shared/widgets/app_motion.dart';
import 'package:p2wlan_flutter_client/shared/widgets/desktop_icon.dart';
import 'package:p2wlan_flutter_client/shared/widgets/p2wlan_brand.dart';
import 'package:p2wlan_flutter_client/shared/widgets/p2wlan_connection_visual.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('group A visual and motion tokens are stable and reusable', () {
    expect(AppTokens.iconOpticalSizes, [16.0, 20.0, 24.0, 32.0]);
    expect(AppTokens.iconStrokeWidth, 1.8);
    expect(AppTokens.iconSecondaryOpacity, 0.55);
    expect(AppTokens.durationHandshake, const Duration(milliseconds: 760));
    expect(
      AppTokens.durationHandshakeCancel,
      const Duration(milliseconds: 180),
    );
    expect(AppTokens.curveHandshake, isA<Cubic>());
    expect(AppTokens.curveHandshakeSettle, isA<Cubic>());
    expect(AppTokens.curveHandshakeCancel, isA<Cubic>());
    expect(AppMotion.handshakeCurve, AppTokens.curveHandshake);
    expect(AppMotion.handshakeCancelCurve, AppTokens.curveHandshakeCancel);
    expect(
      AppMotion.handshakeDurationOf,
      isA<Duration Function(BuildContext)>(),
    );
    // Existing semantic token contracts remain unchanged for other groups.
    expect(AppTokens.radiusControl, 8);
    expect(AppTokens.radiusPanel, 10);
    expect(AppTokens.radiusOverlay, 12);
    expect(AppTokens.radiusChip, 4);
  });

  testWidgets('handshake motion helpers honor reduced-motion at runtime', (
    tester,
  ) async {
    Duration? normalHandshake;
    Duration? reducedHandshake;
    Duration? reducedCancel;
    await tester.pumpWidget(
      const MaterialApp(home: Material(child: SizedBox.shrink())),
    );
    var normal = AppMotion.prefersReducedMotion(
      tester.element(find.byType(SizedBox)),
    );
    expect(normal, isFalse);
    await tester.pumpWidget(
      MaterialApp(
        home: MediaQuery(
          data: const MediaQueryData(disableAnimations: true),
          child: Builder(
            builder: (context) {
              reducedHandshake = AppMotion.handshakeDurationOf(context);
              reducedCancel = AppMotion.handshakeCancelDurationOf(context);
              normalHandshake = AppTokens.durationHandshake;
              return const Material(child: SizedBox.shrink());
            },
          ),
        ),
      ),
    );
    normal = AppMotion.prefersReducedMotion(
      tester.element(find.byType(SizedBox)),
    );
    expect(normal, isTrue);
    expect(normalHandshake, const Duration(milliseconds: 760));
    expect(reducedHandshake, Duration.zero);
    expect(reducedCancel, Duration.zero);
    expect(
      p2wlanHandshakeDurationFor(tester.element(find.byType(SizedBox))),
      Duration.zero,
    );
  });

  test('every packaged desktop icon uses the unified 24-grid family', () {
    final files =
        Directory('assets/desktop_icons')
            .listSync()
            .whereType<File>()
            .where((file) => file.path.endsWith('.svg'))
            .toList()
          ..sort((a, b) => a.path.compareTo(b.path));
    expect(files.length, 48);
    final indexed = DesktopIcons.assetNames.values.toSet();
    expect(indexed.union({'chevron-right-muted'}), isNotNull);
    expect(
      files.map((f) => f.uri.pathSegments.last.replaceAll('.svg', '')).toSet(),
      indexed.union({'chevron-right-muted'}),
    );
    expect(DesktopIcons.assetFor('security'), 'shield');
    expect(DesktopIcons.assetFor('traffic'), 'arrow-up-down');
    expect(DesktopIcons.assetFor('speedtest'), 'speed-test');
    expect(DesktopIcons.assetFor('speed-test'), 'speed-test');
    expect(DesktopIcons.assetFor('wake'), 'wake');
    expect(DesktopIcons.hasAsset('speed-test'), isTrue);
    expect(DesktopIcons.hasAsset('wake'), isTrue);
    final hex = RegExp(r'#[0-9A-Fa-f]{6}');
    for (final file in files) {
      final source = file.readAsStringSync();
      expect(source, contains('viewBox="0 0 24 24"'), reason: file.path);
      final strokeMatches = RegExp(r'stroke-width="([0-9.]+)"')
          .allMatches(source)
          .map((m) => double.parse(m.group(1)!));
      expect(strokeMatches, isNotEmpty, reason: file.path);
      for (final width in strokeMatches) {
        expect(
          width,
          inInclusiveRange(AppTokens.iconStrokeMin, AppTokens.iconStrokeMax),
          reason: '${file.path} has out-of-family stroke $width',
        );
      }
      expect(source, contains('stroke-linecap="round"'), reason: file.path);
      expect(source, contains('stroke-linejoin="round"'), reason: file.path);
      expect(source, contains('stroke="currentColor"'), reason: file.path);
      expect(source, isNot(contains('<filter')), reason: file.path);
      expect(source, isNot(contains('<text')), reason: file.path);
      final withoutXmlns = source.replaceFirst(
        'xmlns="http://www.w3.org/2000/svg"',
        '',
      );
      expect(withoutXmlns, isNot(contains('http://')), reason: file.path);
      expect(withoutXmlns, isNot(contains('https://')), reason: file.path);
      for (final color in hex.allMatches(source).map((m) => m.group(0))) {
        expect(
          color!.toUpperCase(),
          '#5B5F68',
          reason: '${file.path} uses an unapproved hard-coded color $color',
        );
      }
      expect(
        source.contains('<path') ||
            source.contains('<circle') ||
            source.contains('<rect'),
        isTrue,
        reason: file.path,
      );
    }
  });

  testWidgets('all desktop icons render through real themes at every size', (
    tester,
  ) async {
    final names = DesktopIcons.assetNames.values.toSet().toList()..sort();
    for (final dark in [false, true]) {
      await tester.pumpWidget(
        MaterialApp(
          key: ValueKey('icons-$dark'),
          theme: dark
              ? AppTheme.darkThemeFor('zh-Hans', operatingSystem: 'macos')
              : AppTheme.lightThemeFor('zh-Hans', operatingSystem: 'macos'),
          home: Material(
            child: SingleChildScrollView(
              child: Wrap(
                children: [
                  for (final name in names)
                    for (final size in AppTokens.iconOpticalSizes)
                      DesktopIcon(
                        name,
                        size: size,
                        color: dark ? Colors.white : Colors.black,
                        secondaryColor: dark
                            ? AppTokens.colorBrandStart
                            : Colors.blueGrey,
                      ),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      final pictures = tester
          .widgetList<SvgPicture>(find.byType(SvgPicture))
          .toList();
      expect(pictures.length, names.length * AppTokens.iconOpticalSizes.length);
      for (final picture in pictures) {
        expect(picture.excludeFromSemantics, isTrue);
      }
    }
  });

  testWidgets('brand mark and double ring are accessible only when labeled', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    try {
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.lightThemeFor('zh-Hans', operatingSystem: 'macos'),
          home: const Material(
            child: Column(
              children: [
                P2WlanBrandMark(size: 24),
                P2WlanBrandMark(size: 32, semanticLabel: 'P2WLAN brand'),
                P2WlanDoubleRing(
                  width: 220,
                  height: 100,
                  state: P2WlanDoubleRingState.connected,
                  semanticLabel: 'Connection ring',
                  semanticValue: 'connected',
                ),
                P2WlanDoubleRing(
                  width: 220,
                  height: 100,
                  state: P2WlanDoubleRingState.connecting,
                  progress: 0.55,
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.bySemanticsLabel('P2WLAN brand'), findsOneWidget);
      expect(find.bySemanticsLabel('Connection ring'), findsOneWidget);
    } finally {
      semantics.dispose();
    }
  });

  testWidgets(
    'double ring and handshake paint all states and progress values',
    (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.darkThemeFor('zh-Hans', operatingSystem: 'macos'),
          home: Material(
            child: SingleChildScrollView(
              child: Column(
                children: [
                  for (final state in P2WlanDoubleRingState.values)
                    P2WlanDoubleRing(
                      width: 450,
                      height: 205,
                      state: state,
                      progress: state == P2WlanDoubleRingState.connecting
                          ? 0.55
                          : 1,
                    ),
                  for (final progress in const [0.0, 0.15, 0.5, 0.85, 1.0])
                    P2WlanHandshakeTrace(
                      progress: progress,
                      width: 450,
                      height: 205,
                    ),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('handshake is one-shot, cancellable and stops in background', (
    tester,
  ) async {
    final phase = ValueNotifier<P2WlanDoubleRingState>(
      P2WlanDoubleRingState.idle,
    );
    addTearDown(phase.dispose);
    addTearDown(() {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    });
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.darkThemeFor('zh-Hans', operatingSystem: 'macos'),
        home: Material(
          child: ValueListenableBuilder<P2WlanDoubleRingState>(
            valueListenable: phase,
            builder: (context, state, child) =>
                P2WlanConnectionVisual(phase: state, width: 450, height: 205),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byType(P2WlanHandshakeTrace), findsNothing);

    phase.value = P2WlanDoubleRingState.connected;
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.byType(P2WlanHandshakeTrace), findsOneWidget);

    // Same connected state does not restart an in-flight handshake.
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.byType(P2WlanHandshakeTrace), findsOneWidget);
    await tester.pumpAndSettle();
    expect(find.byType(P2WlanHandshakeTrace), findsNothing);

    // Re-entering connected from a non-connected phase plays exactly once.
    phase.value = P2WlanDoubleRingState.connecting;
    await tester.pumpAndSettle();
    phase.value = P2WlanDoubleRingState.connected;
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 120));
    expect(find.byType(P2WlanHandshakeTrace), findsOneWidget);

    // Leaving connected reverses the trail and settles static.
    phase.value = P2WlanDoubleRingState.offline;
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    expect(find.byType(P2WlanHandshakeTrace), findsOneWidget);
    await tester.pumpAndSettle();
    expect(find.byType(P2WlanHandshakeTrace), findsNothing);
    expect(tester.binding.hasScheduledFrame, isFalse);

    phase.value = P2WlanDoubleRingState.connecting;
    await tester.pumpAndSettle();
    phase.value = P2WlanDoubleRingState.connected;
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 120));
    expect(find.byType(P2WlanHandshakeTrace), findsOneWidget);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.pump();
    expect(find.byType(P2WlanHandshakeTrace), findsNothing);
    expect(tester.binding.hasScheduledFrame, isFalse);
    await tester.pump(const Duration(milliseconds: 300));
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    expect(find.byType(P2WlanHandshakeTrace), findsNothing);
    expect(tester.binding.hasScheduledFrame, isFalse);

    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('reduced motion and explicit static fallback never tick', (
    tester,
  ) async {
    final phase = ValueNotifier<P2WlanDoubleRingState>(
      P2WlanDoubleRingState.connecting,
    );
    addTearDown(phase.dispose);
    Widget build({required bool disableAnimations}) => MaterialApp(
      theme: AppTheme.darkThemeFor('zh-Hans', operatingSystem: 'macos'),
      home: MediaQuery(
        data: MediaQueryData(disableAnimations: disableAnimations),
        child: Material(
          child: ValueListenableBuilder<P2WlanDoubleRingState>(
            valueListenable: phase,
            builder: (context, state, child) => P2WlanConnectionVisual(
              phase: state,
              animate: !disableAnimations,
              width: 450,
              height: 205,
            ),
          ),
        ),
      ),
    );
    await tester.pumpWidget(build(disableAnimations: true));
    await tester.pumpAndSettle();
    phase.value = P2WlanDoubleRingState.connected;
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 380));
    expect(find.byType(P2WlanHandshakeTrace), findsNothing);
    expect(tester.binding.hasScheduledFrame, isFalse);

    await tester.pumpWidget(build(disableAnimations: false));
    await tester.pumpAndSettle();
    phase.value = P2WlanDoubleRingState.connecting;
    await tester.pumpAndSettle();
    phase.value = P2WlanDoubleRingState.connected;
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.byType(P2WlanHandshakeTrace), findsOneWidget);
    await tester.pumpAndSettle();
    expect(find.byType(P2WlanHandshakeTrace), findsNothing);

    await tester.pumpWidget(const SizedBox.shrink());
  });

  test('brand tokens meet contrast floors on their intended themes', () {
    double contrast(Color a, Color b) {
      final l1 = a.computeLuminance();
      final l2 = b.computeLuminance();
      final hi = l1 > l2 ? l1 : l2;
      final lo = l1 > l2 ? l2 : l1;
      return (hi + 0.05) / (lo + 0.05);
    }

    for (final color in const [
      AppTokens.colorBrandStart,
      AppTokens.colorBrandMid,
      AppTokens.colorBrandEnd,
    ]) {
      expect(
        contrast(color, AppTokens.colorDarkBg),
        greaterThanOrEqualTo(4.5),
        reason: '$color on dark canvas',
      );
    }
    for (final color in const [
      AppTokens.colorBrandDeepStart,
      AppTokens.colorBrandDeepMid,
      AppTokens.colorBrandDeepEnd,
    ]) {
      expect(
        contrast(color, AppTokens.colorDesktopCanvas),
        greaterThanOrEqualTo(4.5),
        reason: '$color on light canvas',
      );
    }
    expect(
      contrast(AppTokens.colorTextSecondary, AppTokens.colorDesktopCanvas),
      greaterThanOrEqualTo(4.5),
    );
  });

  testWidgets('static original brand mark is transparent, gradient-colored and crisp '
      'at every optical size in light and dark', (tester) async {
    expect(P2WlanBrandMark.opticalSizes, [16.0, 20.0, 24.0, 32.0, 48.0]);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(160, 160);
    Future<ByteData> capture(
      double size, {
      required bool dark,
      Color? color,
      bool gradient = true,
    }) async {
      final key = ValueKey('brand-$size-$dark-${color?.toARGB32()}-$gradient');
      await tester.pumpWidget(
        MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: dark
              ? AppTheme.darkThemeFor('en', operatingSystem: 'macos')
              : AppTheme.lightThemeFor('en', operatingSystem: 'macos'),
          home: Center(
            child: RepaintBoundary(
              key: key,
              child: P2WlanBrandMark(
                size: size,
                color: color,
                useBrandGradient: gradient,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      final boundary = tester.renderObject<RenderRepaintBoundary>(
        find.byKey(key),
      );
      final image = await tester.runAsync(() => boundary.toImage());
      final data = await tester.runAsync(
        () => image!.toByteData(format: ui.ImageByteFormat.rawRgba),
      );
      image!.dispose();
      return data!;
    }

    for (final dark in [false, true]) {
      for (final size in P2WlanBrandMark.opticalSizes) {
        final data = await capture(size, dark: dark);
        final rgba = data.buffer.asUint8List();
        final n = size.toInt();
        expect(data.lengthInBytes, n * n * 4);
        // No background plate, tile or bounding box in any quadrant.
        for (final idx in [0, (n - 1), ((n - 1) * n), (n * n - 1)]) {
          expect(
            rgba[idx * 4 + 3],
            0,
            reason:
                '$n px ${dark ? 'dark' : 'light'} corner must stay transparent',
          );
        }
        var visible = 0;
        var bluePixels = 0;
        var greenPixels = 0;
        var minX = n, minY = n, maxX = -1, maxY = -1;
        for (var y = 0; y < n; y++) {
          for (var x = 0; x < n; x++) {
            final i = (y * n + x) * 4;
            final a = rgba[i + 3];
            if (a == 0) continue;
            visible++;
            final r = rgba[i], g = rgba[i + 1], b = rgba[i + 2];
            if (b > r + 24 && b > g) bluePixels++;
            if (g > r + 20 && g > b) greenPixels++;
            if (x < minX) minX = x;
            if (x > maxX) maxX = x;
            if (y < minY) minY = y;
            if (y > maxY) maxY = y;
          }
        }
        expect(
          visible,
          greaterThan((n * n * 0.08).round()),
          reason: '$n px mark must not render blank',
        );
        expect(
          bluePixels,
          greaterThan(0),
          reason: '$n px mark keeps the original blue side',
        );
        expect(
          greenPixels,
          greaterThan(0),
          reason: '$n px mark keeps the original green side',
        );
        // Painted coverage stays inside the canvas with a one-pixel margin
        // so no edge is clipped at any real optical size.
        expect(minX, greaterThan(0));
        expect(minY, greaterThan(0));
        expect(maxX, lessThan(n - 1));
        expect(maxY, lessThan(n - 1));
        expect(maxX - minX, greaterThanOrEqualTo((n * 0.45).round()));
        expect(maxY - minY, greaterThanOrEqualTo((n * 0.2).round()));
      }
    }

    final mono = await capture(
      32,
      dark: false,
      color: const Color(0xFFCC6633),
      gradient: false,
    );
    final monoRgba = mono.buffer.asUint8List();
    var monoVisible = 0;
    for (var i = 0; i < monoRgba.length; i += 4) {
      if (monoRgba[i + 3] == 0) continue;
      monoVisible++;
      final r = monoRgba[i], g = monoRgba[i + 1], b = monoRgba[i + 2];
      expect(
        g <= r + 2,
        isTrue,
        reason: 'single-tone mark cannot contain the green gradient side',
      );
      expect(
        b <= g + 2,
        isTrue,
        reason: 'single-tone mark cannot contain the blue gradient side',
      );
    }
    expect(monoVisible, greaterThan(0));
  });

  test('generated app and tray assets keep platform contracts', () async {
    (int, int, int) pngHeader(String path) {
      final bytes = File(path).readAsBytesSync();
      expect(bytes.sublist(0, 8), [
        137,
        80,
        78,
        71,
        13,
        10,
        26,
        10,
      ], reason: path);
      final data = ByteData.sublistView(Uint8List.fromList(bytes));
      return (data.getUint32(16), data.getUint32(20), bytes[25]);
    }

    const macosDir = 'macos/Runner/Assets.xcassets/AppIcon.appiconset';
    for (final size in [16, 32, 64, 128, 256, 512, 1024]) {
      final (w, h, colorType) = pngHeader('$macosDir/app_icon_$size.png');
      expect((w, h), (size, size));
      expect(
        colorType,
        6,
        reason: 'restored macOS app icon keeps its rounded-tile alpha',
      );
    }
    // The restored original Dock tile has transparent outer corners and an
    // opaque interior; it must not regress into a solid flat square.
    final macosBytes = File('$macosDir/app_icon_64.png').readAsBytesSync();
    final macosCodec = await ui.instantiateImageCodec(macosBytes);
    final macosFrame = await macosCodec.getNextFrame();
    final macosRgba = (await macosFrame.image.toByteData(
      format: ui.ImageByteFormat.rawRgba,
    ))!;
    final macosPixels = macosRgba.buffer.asUint8List();
    expect(macosPixels[3], 0, reason: 'top-left corner is transparent');
    final lastCorner = ((64 - 1) * 64 + 63) * 4;
    expect(
      macosPixels[lastCorner + 3],
      0,
      reason: 'bottom-right corner is transparent',
    );
    expect(
      macosPixels[(32 * 64 + 32) * 4 + 3],
      255,
      reason: 'Dock tile center stays opaque',
    );
    macosFrame.image.dispose();
    macosCodec.dispose();
    final (iosW, iosH, iosType) = pngHeader(
      'ios/Runner/Assets.xcassets/AppIcon.appiconset/Icon-App-1024x1024@1x.png',
    );
    expect((iosW, iosH), (1024, 1024));
    expect(iosType, 2, reason: 'iOS app icon must be opaque RGB');
    for (final path in [
      'windows/runner/resources/app_icon.ico',
      'assets/tray_icon.ico',
      '../../client/tray/assets/tray_icon_off.ico',
      '../../client/tray/assets/tray_icon_on.ico',
    ]) {
      final bytes = File(path).readAsBytesSync();
      expect(bytes.sublist(0, 4), [0, 0, 1, 0], reason: path);
    }
    for (final asset in [
      'assets/tray_icon.png',
      'assets/tray_icon_macos_off.png',
      'assets/tray_icon_macos_busy.png',
      'assets/tray_icon_macos_on.png',
      'assets/tray_icon_macos_attention.png',
    ]) {
      final (w, h, colorType) = pngHeader(asset);
      expect((w, h), (64, 64), reason: asset);
      expect(colorType, 6, reason: '$asset must carry transparency');
    }
    final harmony = pngHeader(
      'harmony/AppScope/resources/base/media/app_icon.png',
    );
    expect((harmony.$1, harmony.$2), (144, 144));
    const templateAssets = {
      'off': 'assets/tray_icon_macos_off.png',
      'busy': 'assets/tray_icon_macos_busy.png',
      'on': 'assets/tray_icon_macos_on.png',
      'attention': 'assets/tray_icon_macos_attention.png',
    };
    final templateBytes = <String, List<int>>{};
    for (final entry in templateAssets.entries) {
      final asset = entry.value;
      final bytes = await File(asset).readAsBytes();
      templateBytes[entry.key] = bytes;
      final codec = await ui.instantiateImageCodec(bytes);
      final frame = await codec.getNextFrame();
      final rgba = await frame.image.toByteData(
        format: ui.ImageByteFormat.rawRgba,
      );
      final data = rgba!.buffer.asUint8List();
      var opaquePixels = 0;
      for (var i = 0; i < data.length; i += 4) {
        final alpha = data[i + 3];
        if (alpha == 0) continue;
        opaquePixels++;
        expect(data[i], 0, reason: '$asset template must use RGB 0');
        expect(data[i + 1], 0, reason: '$asset template must use RGB 0');
        expect(data[i + 2], 0, reason: '$asset template must use RGB 0');
      }
      expect(opaquePixels, greaterThan(0), reason: asset);
      frame.image.dispose();
      codec.dispose();
    }
    // The four menu-bar templates must stay distinguishable as silhouettes
    // when the platform downsamples them to 16/22/32 px.
    for (final size in [16, 22, 32]) {
      final masks = <String, Set<int>>{};
      for (final entry in templateBytes.entries) {
        final codec = await ui.instantiateImageCodec(
          Uint8List.fromList(entry.value),
          targetWidth: size,
          targetHeight: size,
        );
        final frame = await codec.getNextFrame();
        final rgba = await frame.image.toByteData(
          format: ui.ImageByteFormat.rawRgba,
        );
        final data = rgba!.buffer.asUint8List();
        final pixels = <int>{};
        for (var i = 0; i < data.length; i += 4) {
          if (data[i + 3] > 32) pixels.add(i ~/ 4);
        }
        masks[entry.key] = pixels;
        frame.image.dispose();
        codec.dispose();
      }
      final states = masks.keys.toList();
      for (var i = 0; i < states.length; i++) {
        for (var j = i + 1; j < states.length; j++) {
          expect(
            masks[states[i]]!.difference(masks[states[j]]!).length +
                masks[states[j]]!.difference(masks[states[i]]!).length,
            greaterThanOrEqualTo(4),
            reason: '${states[i]} and ${states[j]} collide at ${size}px',
          );
        }
      }
    }
    final controllerSource = File('lib/app/desktop_tray_controller.dart')
        .readAsStringSync();
    expect(
      controllerSource,
      contains('isTemplate: trayIconUsesTemplateForTesting()'),
    );
    expect(
      controllerSource,
      contains('iconSize: Platform.isMacOS ? _macosTrayIconSize : 18'),
    );
    expect(controllerSource, contains('static const _macosTrayIconSize = 22;'));
    for (final asset in [
      '../../assets/p2wlan_icon.svg',
      'assets/p2wlan_icon.svg',
    ]) {
      final source = File(asset).readAsStringSync();
      expect(source, contains('linearGradient id="tile"'));
      expect(source, contains('linearGradient id="mark"'));
      expect(source, contains('#46aeeb'));
      expect(source, contains('#6ee192'));
      expect(source, contains('#ffffff'));
      expect(source, isNot(contains('id="ribbon"')));
      expect(source, isNot(contains('#47f9da')));
      expect(source, isNot(contains('#ac92ff')));
    }
    for (final state in ['off', 'on']) {
      final bytes = File('../../client/tray/assets/tray_icon_$state.ico')
          .readAsBytesSync();
      expect(bytes.sublist(0, 4), [0, 0, 1, 0], reason: 'client tray $state');
    }
  });
}
