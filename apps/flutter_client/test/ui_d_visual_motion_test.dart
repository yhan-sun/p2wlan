import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:p2wlan_flutter_client/features/nodes/nodes/dual_ring_art.dart';

import 'ui06b_screenshot_helper.dart';

final _captureKey = GlobalKey();

Widget _host({
  required bool dark,
  Key? artKey,
  ValueListenable<bool>? tickerEnabled,
}) {
  Widget body() => Scaffold(
    body: Column(
      children: [
        const SizedBox(height: 210),
        Text(
          'P2WLAN handshake',
          style: TextStyle(
            color: dark ? Colors.white : Colors.black87,
            fontSize: 16,
          ),
        ),
        const SizedBox(height: 12),
        SizedBox(
          width: 360,
          height: 130,
          child: DualRingRibbon(
            key: artKey ?? const Key('ui29d-ribbon-motion'),
            height: 130,
            active: true,
            startOnMount: true,
          ),
        ),
      ],
    ),
  );
  final app = MaterialApp(
    debugShowCheckedModeBanner: false,
    theme: ThemeData(
      brightness: dark ? Brightness.dark : Brightness.light,
      scaffoldBackgroundColor: dark
          ? const Color(0xFF1D2E2B)
          : const Color(0xFFF0F7F5),
    ),
    home: tickerEnabled == null
        ? body()
        : ValueListenableBuilder<bool>(
            valueListenable: tickerEnabled,
            builder: (context, enabled, _) =>
                TickerMode(enabled: enabled, child: body()),
          ),
  );
  return RepaintBoundary(key: _captureKey, child: app);
}

Future<void> _saveFrame(WidgetTester tester, String name) async {
  final directory = Platform.environment['P2WLAN_UI06B_SCREENSHOT_DIR'];
  if (directory == null || directory.trim().isEmpty) return;
  await tester.pump();
  final boundary =
      _captureKey.currentContext!.findRenderObject()! as RenderRepaintBoundary;
  final image = await tester.runAsync(() => boundary.toImage(pixelRatio: 1));
  final bytes = await tester.runAsync(
    () => image!.toByteData(format: ui.ImageByteFormat.png),
  );
  image?.dispose();
  await tester.runAsync(() async {
    final file = File('${directory.trim()}${Platform.pathSeparator}$name.png');
    await file.parent.create(recursive: true);
    await file.writeAsBytes(bytes!.buffer.asUint8List(), flush: true);
  });
}

void _noReducedMotion(WidgetTester tester) {
  tester.platformDispatcher.accessibilityFeaturesTestValue =
      const FakeAccessibilityFeatures();
  addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
}

void main() {
  setUpAll(prepareUi06bScreenshotFonts);

  testWidgets(
    'UI29 D dual-loop ribbon is a 760ms one-shot handshake and never loops',
    (tester) async {
      _noReducedMotion(tester);
      await tester.pumpWidget(_host(dark: true));
      await tester.pump();
      expect(
        tester.binding.transientCallbackCount,
        greaterThan(0),
        reason: 'opening pulse must be active while the handshake travels',
      );
      await _saveFrame(tester, 'ui29d-motion-frame-000');
      await tester.pump(const Duration(milliseconds: 190));
      expect(tester.binding.transientCallbackCount, greaterThan(0));
      await _saveFrame(tester, 'ui29d-motion-frame-190');
      await tester.pump(const Duration(milliseconds: 190));
      expect(tester.binding.transientCallbackCount, greaterThan(0));
      await _saveFrame(tester, 'ui29d-motion-frame-380');
      await tester.pump(const Duration(milliseconds: 190));
      expect(tester.binding.transientCallbackCount, greaterThan(0));
      await _saveFrame(tester, 'ui29d-motion-frame-570');
      await tester.pumpAndSettle();
      expect(
        tester.binding.transientCallbackCount,
        0,
        reason: 'animation must settle and not repeat as decoration',
      );
      await _saveFrame(tester, 'ui29d-motion-frame-settled');
      await tester.pump(const Duration(seconds: 2));
      expect(tester.binding.transientCallbackCount, 0);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'UI29 D dual-loop ribbon cancels cleanly and honors reduced motion',
    (tester) async {
      _noReducedMotion(tester);
      await tester.pumpWidget(_host(dark: false));
      await tester.pump();
      expect(tester.binding.transientCallbackCount, greaterThan(0));
      await tester.pump(const Duration(milliseconds: 190));
      await tester.pumpWidget(const SizedBox.shrink());
      expect(
        tester.binding.transientCallbackCount,
        0,
        reason: 'closing the page/dialog mid-transition releases the ticker',
      );
      expect(tester.takeException(), isNull);

      tester.platformDispatcher.accessibilityFeaturesTestValue =
          const FakeAccessibilityFeatures(disableAnimations: true);
      await tester.pumpWidget(_host(dark: false));
      await tester.pump();
      expect(
        tester.binding.transientCallbackCount,
        0,
        reason: 'reduced motion renders the settled frame without a ticker',
      );
      await _saveFrame(tester, 'ui29d-motion-reduced');
      await tester.pump(const Duration(milliseconds: 600));
      expect(tester.binding.transientCallbackCount, 0);
      await _saveFrame(tester, 'ui29d-motion-reduced-settled');
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'UI29 D dual-loop ribbon stops offscreen and does not replay on return',
    (tester) async {
      _noReducedMotion(tester);
      final tickerEnabled = ValueNotifier<bool>(true);
      addTearDown(tickerEnabled.dispose);
      await tester.pumpWidget(_host(dark: true, tickerEnabled: tickerEnabled));
      await tester.pump();
      expect(tester.binding.transientCallbackCount, greaterThan(0));
      await tester.pump(const Duration(milliseconds: 190));
      tickerEnabled.value = false;
      await tester.pump();
      expect(
        tester.binding.transientCallbackCount,
        0,
        reason: 'TickerMode offscreen must stop the handshake and settle',
      );
      await _saveFrame(tester, 'ui29d-motion-offscreen');
      await tester.pump(const Duration(milliseconds: 500));
      expect(tester.binding.transientCallbackCount, 0);
      tickerEnabled.value = true;
      await tester.pump();
      expect(
        tester.binding.transientCallbackCount,
        0,
        reason: 'returning onscreen must not auto-replay the one-shot',
      );
      await tester.pump(const Duration(milliseconds: 500));
      expect(tester.binding.transientCallbackCount, 0);
      await _saveFrame(tester, 'ui29d-motion-restored');
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'UI29 D dual-loop ribbon stops in background and does not replay on resume',
    (tester) async {
      _noReducedMotion(tester);
      addTearDown(() {
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
      });
      await tester.pumpWidget(_host(dark: true));
      await tester.pump();
      expect(tester.binding.transientCallbackCount, greaterThan(0));
      await tester.pump(const Duration(milliseconds: 190));
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await tester.pump();
      expect(
        tester.binding.transientCallbackCount,
        0,
        reason: 'background pause must stop the ticker and settle',
      );
      await _saveFrame(tester, 'ui29d-motion-background-paused');
      await tester.pump(const Duration(milliseconds: 500));
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      expect(
        tester.binding.transientCallbackCount,
        0,
        reason: 'resuming must not auto-replay the one-shot',
      );
      await tester.pump(const Duration(milliseconds: 500));
      expect(tester.binding.transientCallbackCount, 0);
      await _saveFrame(tester, 'ui29d-motion-background-resumed');
      expect(tester.takeException(), isNull);
    },
  );
}
