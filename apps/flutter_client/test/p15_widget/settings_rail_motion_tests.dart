part of '../p15_widget_test.dart';

const _railMotionCategories = ['general', 'accountNetwork', 'developer'];

Finder _railItem(String name) => find.byKey(ValueKey('settings-rail-$name'));

SidebarNavListRenderBox _railList(WidgetTester tester) {
  final finder = find.byKey(const ValueKey('settings-category-rail-list'));
  expect(
    finder,
    findsOneWidget,
    reason: 'settings rail must reuse the shared SidebarNavList highlight',
  );
  return tester.renderObject<SidebarNavListRenderBox>(finder);
}

Rect _railItemLocalRect(WidgetTester tester, String name) {
  final origin = tester.getTopLeft(
    find.byKey(const ValueKey('settings-category-rail-list')),
  );
  return tester.getRect(_railItem(name)).shift(-origin);
}

Material _railSurface(WidgetTester tester, String name) {
  return tester.widget<Material>(
    find.ancestor(of: _railItem(name), matching: find.byType(Material)).first,
  );
}

void _expectRectClose(Rect actual, Rect expected, {String? reason}) {
  expect(actual.left, closeTo(expected.left, .05), reason: reason);
  expect(actual.top, closeTo(expected.top, .05), reason: reason);
  expect(actual.width, closeTo(expected.width, .05), reason: reason);
  expect(actual.height, closeTo(expected.height, .05), reason: reason);
}

Future<Uint8List> _railScreenPixels(WidgetTester tester) async {
  final view = tester.binding.renderViews.first;
  final layer = view.debugLayer! as OffsetLayer;
  final image = await tester.runAsync(
    () => layer.toImage(Offset.zero & view.size),
  );
  final width = image!.width;
  final height = image.height;
  final data = await tester.runAsync(
    () => image.toByteData(format: ui.ImageByteFormat.rawRgba),
  );
  final raw = data!.buffer.asUint8List();
  final ratio = tester.view.devicePixelRatio;
  final rect = tester.getRect(find.byKey(const Key('settings-category-rail')));
  final left = (rect.left * ratio).round().clamp(0, width);
  final right = (rect.right * ratio).round().clamp(0, width);
  final top = (rect.top * ratio).round().clamp(0, height);
  final bottom = (rect.bottom * ratio).round().clamp(0, height);
  final cropped = BytesBuilder(copy: false);
  final rowBytes = width * 4;
  for (var y = top; y < bottom; y++) {
    cropped.add(raw.sublist(y * rowBytes + left * 4, y * rowBytes + right * 4));
  }
  image.dispose();
  return cropped.takeBytes();
}

Future<void> _writeRailPng(
  WidgetTester tester,
  String directory,
  String name,
) async {
  final view = tester.binding.renderViews.first;
  final layer = view.debugLayer! as OffsetLayer;
  final full = await tester.runAsync(
    () => layer.toImage(Offset.zero & view.size),
  );
  final rect = tester.getRect(find.byKey(const Key('settings-category-rail')));
  final ratio = tester.view.devicePixelRatio;
  final sourceRect = Rect.fromLTWH(
    rect.left * ratio,
    rect.top * ratio,
    rect.width * ratio,
    rect.height * ratio,
  );
  final recorder = ui.PictureRecorder();
  final canvas = ui.Canvas(recorder);
  canvas.drawImageRect(
    full!,
    sourceRect,
    Offset.zero & Size(sourceRect.width, sourceRect.height),
    ui.Paint(),
  );
  final picture = recorder.endRecording();
  final cropped = await tester.runAsync(
    () => picture.toImage(sourceRect.width.round(), sourceRect.height.round()),
  );
  picture.dispose();
  full.dispose();
  final bytes = await tester.runAsync(
    () => cropped!.toByteData(format: ui.ImageByteFormat.png),
  );
  cropped?.dispose();
  await tester.runAsync(() async {
    final dir = Directory(directory)..createSync(recursive: true);
    await File('${dir.path}${Platform.pathSeparator}$name.png')
        .writeAsBytes(bytes!.buffer.asUint8List(), flush: true);
  });
}

void _registerSettingsRailMotionTests() {
  for (final dark in [false, true]) {
    final themeName = dark ? 'dark' : 'light';
    testWidgets('Settings rail uses one 200ms interruptible highlight without double fill '
        '($themeName)', (tester) async {
      await _pumpSettings(
        tester,
        api: _FakeDiagnosticsApi(health: false),
        physicalSize: const Size(1280, 900),
        theme: dark ? AppTheme.darkTheme : null,
      );
      final list = _railList(tester);
      final colors = P2WlanColors.of(tester.element(_railItem('general')));
      final generalRect = _railItemLocalRect(tester, 'general');
      final accountRect = _railItemLocalRect(tester, 'accountNetwork');

      expect(SidebarNavList.slideDuration, const Duration(milliseconds: 200));
      expect(list.highlightColor, colors.selectedSurface);
      expect(list.highlightRadius, AppTokens.designHoverRadius);
      _expectRectClose(list.highlightRect!, generalRect);
      expect(
        accountRect.top - generalRect.bottom,
        closeTo(AppTokens.desktopSidebarNavGap, .01),
      );
      expect(
        generalRect.height,
        anyOf(
          closeTo(AppTokens.desktopSidebarNavHeight, .01),
          closeTo(44, .01),
        ),
      );
      for (final name in _railMotionCategories) {
        expect(
          _railSurface(tester, name).color!.a,
          0,
          reason: 'rail row must not paint its own fill: $name',
        );
      }

      await tester.tap(_railItem('accountNetwork'));
      await tester.pump();
      _expectRectClose(
        list.highlightRect!,
        generalRect,
        reason: 'selection change must begin from the old highlight',
      );
      await tester.pump(const Duration(milliseconds: 40));
      final mid = list.highlightRect!;
      expect(mid.top, greaterThan(generalRect.top + 1));
      expect(mid.bottom, lessThan(accountRect.bottom - 1));

      await tester.tap(_railItem('developer'));
      await tester.pump();
      final interrupted = list.highlightRect!;
      expect(
        interrupted.top,
        closeTo(mid.top, 1.0),
        reason: 'rapid switch must interrupt from the current highlight rect',
      );
      await tester.pump(const Duration(milliseconds: 40));
      final developerRect = _railItemLocalRect(tester, 'developer');
      expect(list.highlightRect!.top, greaterThan(interrupted.top));
      expect(list.highlightRect!.bottom, lessThan(developerRect.bottom));
      await tester.pump(const Duration(milliseconds: 200));
      _expectRectClose(list.highlightRect!, developerRect);
      for (final name in _railMotionCategories) {
        expect(_railSurface(tester, name).color!.a, 0);
      }
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });

    testWidgets(
      'Settings rail selected hover keeps exact pixels and non-selected hover '
      'fades without darkening ($themeName)',
      (tester) async {
        await _pumpSettings(
          tester,
          api: _FakeDiagnosticsApi(health: false),
          physicalSize: const Size(1280, 900),
          theme: dark ? AppTheme.darkTheme : null,
        );
        final colors = P2WlanColors.of(tester.element(_railItem('general')));
        final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
        addTearDown(mouse.removePointer);
        await mouse.addPointer(location: const Offset(1, 1));
        await tester.pump();
        final before = await _railScreenPixels(tester);

        await mouse.moveTo(tester.getCenter(_railItem('general')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 60));
        expect(
          await _railScreenPixels(tester),
          equals(before),
          reason: 'hovering the selected row must not repaint any pixel',
        );
        await tester.pump(const Duration(milliseconds: 120));
        expect(await _railScreenPixels(tester), equals(before));
        await mouse.moveTo(const Offset(1, 1));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 60));
        expect(await _railScreenPixels(tester), equals(before));
        await tester.pump(const Duration(milliseconds: 120));
        expect(await _railScreenPixels(tester), equals(before));

        await mouse.moveTo(tester.getCenter(_railItem('accountNetwork')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 60));
        final enter = _railSurface(tester, 'accountNetwork').color!;
        expect(enter.a, greaterThan(0));
        expect(enter.a, lessThan(1));
        expect(enter.r, closeTo(colors.hoverSurface.r, .002));
        expect(enter.g, closeTo(colors.hoverSurface.g, .002));
        expect(enter.b, closeTo(colors.hoverSurface.b, .002));

        await mouse.moveTo(const Offset(1, 1));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 60));
        final leave = _railSurface(tester, 'accountNetwork').color!;
        expect(leave.a, greaterThan(0));
        expect(leave.a, lessThan(1));
        expect(leave.r, closeTo(colors.hoverSurface.r, .002));
        expect(leave.g, closeTo(colors.hoverSurface.g, .002));
        expect(leave.b, closeTo(colors.hoverSurface.b, .002));
        await tester.pumpAndSettle();
        expect(_railSurface(tester, 'accountNetwork').color!.a, 0);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'Settings rail rapid switch clears hover residual and rebuild restores '
      'one highlight ($themeName)',
      (tester) async {
        final stores = await _pumpSettings(
          tester,
          api: _FakeDiagnosticsApi(health: false),
          physicalSize: const Size(1280, 900),
          theme: dark ? AppTheme.darkTheme : null,
        );
        final list = _railList(tester);
        final generalRect = _railItemLocalRect(tester, 'general');
        final accountRect = _railItemLocalRect(tester, 'accountNetwork');
        final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
        addTearDown(mouse.removePointer);
        await mouse.addPointer(location: const Offset(1, 1));
        await mouse.moveTo(tester.getCenter(_railItem('general')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 60));
        await mouse.moveTo(tester.getCenter(_railItem('accountNetwork')));
        await tester.pump();
        expect(_railSurface(tester, 'general').color!.a, 0);
        await tester.tap(_railItem('accountNetwork'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 1));
        expect(
          _railSurface(tester, 'general').color!.a,
          0,
          reason:
              'old selected row must not retain its hover fade after switch',
        );
        expect(_railSurface(tester, 'accountNetwork').color!.a, 0);
        expect(
          list.highlightRect!.top,
          closeTo(generalRect.top, 1.0),
          reason: 'highlight must start its slide from the previous row',
        );
        await tester.pump(const Duration(milliseconds: 80));
        expect(
          _railSurface(tester, 'general').color!.a,
          0,
          reason: 'old hover fade must not appear during highlight slide',
        );
        await tester.pump(const Duration(milliseconds: 200));
        _expectRectClose(list.highlightRect!, accountRect);
        await mouse.removePointer();

        await tester.pumpWidget(
          _TestApp(
            theme: dark ? AppTheme.darkTheme : null,
            child: SettingsPage(
              settingsStore: stores.settingsStore,
              statusStore: stores.statusStore,
            ),
          ),
        );
        await tester.pumpAndSettle();
        final rebuilt = _railList(tester);
        _expectRectClose(
          rebuilt.highlightRect!,
          _railItemLocalRect(tester, 'accountNetwork'),
        );
        for (final name in _railMotionCategories) {
          expect(_railSurface(tester, name).color!.a, 0);
        }

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
        await tester.pumpWidget(
          _TestApp(
            theme: dark ? AppTheme.darkTheme : null,
            child: SettingsPage(
              settingsStore: stores.settingsStore,
              statusStore: stores.statusStore,
            ),
          ),
        );
        await tester.pumpAndSettle();
        final recreated = _railList(tester);
        _expectRectClose(
          recreated.highlightRect!,
          _railItemLocalRect(tester, 'general'),
        );
        for (final name in _railMotionCategories) {
          expect(_railSurface(tester, name).color!.a, 0);
        }
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets(
    'Settings rail reduced motion snaps the shared highlight without a ticker',
    (tester) async {
      tester.platformDispatcher.accessibilityFeaturesTestValue =
          const FakeAccessibilityFeatures(disableAnimations: true);
      addTearDown(
        tester.platformDispatcher.clearAccessibilityFeaturesTestValue,
      );
      await _pumpSettings(
        tester,
        api: _FakeDiagnosticsApi(health: false),
        physicalSize: const Size(1280, 900),
      );
      final list = _railList(tester);
      _expectRectClose(
        list.highlightRect!,
        _railItemLocalRect(tester, 'general'),
      );
      await tester.tap(_railItem('accountNetwork'));
      await tester.pump();
      _expectRectClose(
        list.highlightRect!,
        _railItemLocalRect(tester, 'accountNetwork'),
      );
      expect(tester.binding.transientCallbackCount, 0);
      for (final name in _railMotionCategories) {
        expect(_railSurface(tester, name).color!.a, 0);
      }
      await tester.pump(const Duration(milliseconds: 100));
      expect(tester.binding.transientCallbackCount, 0);
      expect(tester.takeException(), isNull);
    },
  );

  final captureRoot = Platform.environment['P2WLAN_SETTINGS_MOTION_DIR']
      ?.trim();
  if (captureRoot != null && captureRoot.isNotEmpty) {
    for (final dark in [false, true]) {
      final themeName = dark ? 'dark' : 'light';
      testWidgets('capture settings rail $themeName frames', (tester) async {
        final stores = await _pumpSettings(
          tester,
          api: _FakeDiagnosticsApi(health: false),
          physicalSize: const Size(1280, 900),
          theme: dark ? AppTheme.darkTheme : null,
        );
        final frameDir = '$captureRoot/frames/$themeName';
        final screenDir = '$captureRoot/screenshots';
        await tester.runAsync(() async {
          await Directory(frameDir).create(recursive: true);
          await Directory(screenDir).create(recursive: true);
        });
        final timeline = <Map<String, Object?>>[];
        var frame = 0;

        Future<void> captureFrame() async {
          await tester.pump();
          await _writeRailPng(
            tester,
            frameDir,
            frame.toString().padLeft(3, '0'),
          );
          frame++;
        }

        Future<void> captureFull(String name) async {
          final view = tester.binding.renderViews.first;
          final layer = view.debugLayer! as OffsetLayer;
          final image = await tester.runAsync(
            () => layer.toImage(Offset.zero & view.size),
          );
          final bytes = await tester.runAsync(
            () => image!.toByteData(format: ui.ImageByteFormat.png),
          );
          image?.dispose();
          await tester.runAsync(() async {
            await File('$screenDir/${themeName}_$name.png')
                .writeAsBytes(bytes!.buffer.asUint8List(), flush: true);
          });
        }

        await captureFull('rest_1280x900');
        for (var i = 0; i < 2; i++) {
          await captureFrame();
          await tester.pump(const Duration(milliseconds: 40));
        }
        timeline.add({
          'event': 'selected_rest',
          'start_frame': 0,
          'end_frame': frame - 1,
        });

        final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
        addTearDown(mouse.removePointer);
        await mouse.addPointer(location: const Offset(1, 1));
        await mouse.moveTo(tester.getCenter(_railItem('general')));
        final startHoverIn = frame;
        for (var i = 0; i < 4; i++) {
          await captureFrame();
          await tester.pump(const Duration(milliseconds: 40));
        }
        await captureFull('selected_hover_in');
        timeline.add({
          'event': 'selected_hover_enter',
          'start_frame': startHoverIn,
          'end_frame': frame - 1,
        });
        await mouse.moveTo(const Offset(1, 1));
        final startHoverOut = frame;
        for (var i = 0; i < 4; i++) {
          await captureFrame();
          await tester.pump(const Duration(milliseconds: 40));
        }
        timeline.add({
          'event': 'selected_hover_exit',
          'start_frame': startHoverOut,
          'end_frame': frame - 1,
        });

        await mouse.moveTo(tester.getCenter(_railItem('accountNetwork')));
        final startNonSelected = frame;
        for (var i = 0; i < 4; i++) {
          await captureFrame();
          if (i == 1) await captureFull('non_selected_hover_mid');
          await tester.pump(const Duration(milliseconds: 40));
        }
        await mouse.moveTo(const Offset(1, 1));
        for (var i = 0; i < 4; i++) {
          await captureFrame();
          await tester.pump(const Duration(milliseconds: 40));
        }
        await captureFull('non_selected_hover_out');
        timeline.add({
          'event': 'non_selected_hover_enter_exit',
          'start_frame': startNonSelected,
          'end_frame': frame - 1,
        });
        await tester.pumpAndSettle();

        await tester.tap(_railItem('accountNetwork'));
        final startSwitch = frame;
        for (var i = 0; i < 6; i++) {
          await captureFrame();
          if (i == 2) await captureFull('switch_mid');
          await tester.pump(const Duration(milliseconds: 40));
        }
        await captureFull('switch_settled');
        timeline.add({
          'event': 'general_to_accountNetwork_slide',
          'start_frame': startSwitch,
          'end_frame': frame - 1,
        });

        await tester.tap(_railItem('general'));
        await tester.pump(const Duration(milliseconds: 80));
        final startInterrupt = frame;
        await captureFrame();
        await tester.tap(_railItem('developer'));
        await captureFull('interrupted_mid');
        for (var i = 0; i < 6; i++) {
          await captureFrame();
          await tester.pump(const Duration(milliseconds: 40));
        }
        await captureFull('interrupted_settled');
        timeline.add({
          'event': 'rapid_switch_interrupted_by_developer',
          'start_frame': startInterrupt,
          'end_frame': frame - 1,
        });
        await tester.pumpAndSettle();

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
        await tester.pumpWidget(
          _TestApp(
            theme: dark ? AppTheme.darkTheme : null,
            child: SettingsPage(
              settingsStore: stores.settingsStore,
              statusStore: stores.statusStore,
            ),
          ),
        );
        await tester.pumpAndSettle();
        await captureFull('rebuilt_rest');
        final startRebuild = frame;
        for (var i = 0; i < 2; i++) {
          await captureFrame();
          await tester.pump(const Duration(milliseconds: 40));
        }
        timeline.add({
          'event': 'rebuilt_rest',
          'start_frame': startRebuild,
          'end_frame': frame - 1,
        });
        final manifest = {
          'theme': themeName,
          'window_px': [1280, 900],
          'pixel_ratio': tester.view.devicePixelRatio,
          'frame_interval_ms': 40,
          'frame_count': frame,
          'frames': 'frames/$themeName/%03d.png',
          'screenshots': [
            '${themeName}_rest_1280x900.png',
            '${themeName}_selected_hover_in.png',
            '${themeName}_non_selected_hover_mid.png',
            '${themeName}_non_selected_hover_out.png',
            '${themeName}_switch_mid.png',
            '${themeName}_switch_settled.png',
            '${themeName}_interrupted_mid.png',
            '${themeName}_interrupted_settled.png',
            '${themeName}_rebuilt_rest.png',
          ],
          'timeline': timeline,
        };
        await tester.runAsync(() async {
          await File(
            '$captureRoot/timeline_$themeName.json',
          ).writeAsString(const JsonEncoder.withIndent('  ').convert(manifest));
        });
        await tester.pumpWidget(const SizedBox.shrink());
        expect(tester.takeException(), isNull);
      });
    }
  }
}
