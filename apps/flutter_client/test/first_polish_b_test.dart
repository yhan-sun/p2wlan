import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:p2wlan_flutter_client/app/app_theme.dart';
import 'package:p2wlan_flutter_client/app/app_tokens.dart';
import 'package:p2wlan_flutter_client/app/p2wlan_colors.dart';
import 'package:p2wlan_flutter_client/shared/widgets/app_back_button.dart';
import 'package:p2wlan_flutter_client/shared/widgets/app_hover.dart';
import 'package:p2wlan_flutter_client/shared/widgets/app_select.dart';
import 'package:p2wlan_flutter_client/shared/widgets/desktop_icon.dart';
import 'package:p2wlan_flutter_client/shared/widgets/page_scaffold.dart';

Widget _app(Widget child, {bool dark = false, bool reduceMotion = false}) =>
    MaterialApp(
      theme: dark ? AppTheme.darkTheme : AppTheme.lightTheme,
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(disableAnimations: reduceMotion),
        child: child!,
      ),
      home: Scaffold(body: Center(child: child)),
    );

Container _surfaceContainer(WidgetTester tester, Finder surface) =>
    tester.widget<Container>(
      find.descendant(of: surface, matching: find.byType(Container)).first,
    );

void main() {
  testWidgets('polish B hover fade is continuous, reversible and motion-safe', (
    tester,
  ) async {
    final hovered = ValueNotifier<bool>(false);
    addTearDown(hovered.dispose);
    var progress = 0.0;
    await tester.pumpWidget(
      MaterialApp(
        home: ValueListenableBuilder<bool>(
          valueListenable: hovered,
          builder: (context, value, _) => AppHoverFade(
            hovered: value,
            builder: (context, value) {
              progress = value;
              return const SizedBox.square(dimension: 40);
            },
          ),
        ),
      ),
    );
    expect(progress, 0);

    hovered.value = true;
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 24));
    final early = progress;
    expect(early, greaterThan(0));
    expect(early, lessThan(1));
    await tester.pump(const Duration(milliseconds: 41));
    final mid = progress;
    expect(mid, greaterThan(early));
    expect(mid, lessThan(1));

    // Reversing before the 130 ms fade finishes starts from the current value
    // instead of snapping to zero/full.
    hovered.value = false;
    await tester.pump();
    expect(progress, mid);
    await tester.pump(const Duration(milliseconds: 24));
    expect(progress, lessThan(mid));
    expect(progress, greaterThan(0));
    await tester.pumpAndSettle();
    expect(progress, 0);

    hovered.value = true;
    await tester.pump();
    await tester.pumpAndSettle();
    expect(progress, 1);
    final start = tester.binding.clock.now();
    hovered.value = false;
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 129));
    expect(progress, greaterThan(0), reason: 'fade must still be near 130ms');
    await tester.pump(const Duration(milliseconds: 1));
    expect(progress, 0);
    expect(
      tester.binding.clock.now().difference(start),
      const Duration(milliseconds: 130),
    );

    // Reduced motion snaps immediately with no running animation.
    hovered.value = false;
    await tester.pumpWidget(
      MaterialApp(
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(disableAnimations: true),
          child: child!,
        ),
        home: ValueListenableBuilder<bool>(
          valueListenable: hovered,
          builder: (context, value, _) => AppHoverFade(
            hovered: value,
            builder: (context, value) {
              progress = value;
              return const SizedBox.square(dimension: 40);
            },
          ),
        ),
      ),
    );
    hovered.value = true;
    await tester.pump();
    expect(progress, 1);
  });

  testWidgets(
    'polish B clickable row hover stays rounded, non-shifting and cleans focus',
    (tester) async {
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: Offset.zero);
      addTearDown(mouse.removePointer);
      for (final dark in [false, true]) {
        final theme = dark ? AppTheme.darkTheme : AppTheme.lightTheme;
        final colors = theme.extension<P2WlanColors>()!;
        var taps = 0;
        final surfaceKey = Key('hover-surface-$dark');
        final childKey = Key('hover-child-$dark');
        await tester.pumpWidget(
          _app(
            AppHoverSurface(
              key: surfaceKey,
              onTap: () => taps++,
              restColor: colors.hoverSurface.withValues(alpha: 0),
              hoverColor: colors.hoverSurface.withValues(alpha: .55),
              child: SizedBox(
                key: childKey,
                width: 120,
                height: 40,
                child: const Center(child: Text('Row')),
              ),
            ),
            dark: dark,
          ),
        );
        final surface = find.byKey(surfaceKey);
        final initial = tester.getRect(surface);
        final container = _surfaceContainer(tester, surface);
        final restDecoration = container.decoration! as BoxDecoration;
        expect(restDecoration.borderRadius, BorderRadius.circular(8));
        expect(restDecoration.border, isNull);
        expect(restDecoration.color!.a, 0);
        expect(container.foregroundDecoration, isNull);

        final ink = tester.widget<InkWell>(
          find.descendant(of: surface, matching: find.byType(InkWell)),
        );
        expect(ink.splashFactory, NoSplash.splashFactory);
        expect(
          ink.overlayColor?.resolve(const <WidgetState>{}),
          Colors.transparent,
        );
        expect(ink.hoverColor, Colors.transparent);
        expect(ink.focusColor, Colors.transparent);
        final border = ink.customBorder! as RoundedRectangleBorder;
        expect(border.borderRadius, BorderRadius.circular(8));

        await mouse.moveTo(tester.getCenter(surface));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 24));
        final midFill =
            (_surfaceContainer(tester, surface).decoration! as BoxDecoration)
                .color!;
        expect(midFill.a, greaterThan(0));
        expect(midFill.a, lessThan(.55));
        await tester.pumpAndSettle();
        final fullFill =
            (_surfaceContainer(tester, surface).decoration! as BoxDecoration)
                .color!;
        expect(fullFill.a, closeTo(.55, .001));

        // Mouse click activates without leaving a permanent outline.
        await tester.tap(surface, kind: PointerDeviceKind.mouse);
        await tester.pump();
        expect(taps, 1);
        expect(_surfaceContainer(tester, surface).foregroundDecoration, isNull);
        expect(
          Focus.of(tester.element(find.byKey(childKey))).hasFocus,
          isFalse,
        );

        await mouse.moveTo(const Offset(400, 400));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 24));
        final leaving =
            (_surfaceContainer(tester, surface).decoration! as BoxDecoration)
                .color!;
        expect(leaving.a, greaterThan(0));
        expect(leaving.a, lessThan(.55));
        await tester.pumpAndSettle();
        expect(
          (_surfaceContainer(tester, surface).decoration! as BoxDecoration)
              .color!
              .a,
          0,
        );

        // Keyboard focus paints a foreground ring and never moves the row.
        final focusNode = Focus.of(tester.element(find.byKey(childKey)));
        focusNode.requestFocus();
        await tester.pump();
        await tester.pump();
        expect(focusNode.hasFocus, isTrue);
        final focused = _surfaceContainer(tester, surface);
        final ring = focused.foregroundDecoration! as BoxDecoration;
        final ringBorder = ring.border! as Border;
        expect(ringBorder.top.color, theme.colorScheme.primary);
        expect(ringBorder.top.width, 1.5);
        expect(
          (focused.decoration! as BoxDecoration).border,
          isNull,
          reason: 'focus must not add a layout-affecting border',
        );
        expect(tester.getRect(surface), initial);
        expect(tester.getRect(find.byKey(childKey)), isNotNull);
        await mouse.moveTo(const Offset(400, 400));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
      }
    },
  );

  testWidgets('polish B hover surface respects reduced motion', (tester) async {
    final colors = AppTheme.lightTheme.extension<P2WlanColors>()!;
    await tester.pumpWidget(
      _app(
        AppHoverSurface(
          key: const Key('reduced-row'),
          onTap: () {},
          hoverColor: colors.hoverSurface,
          child: const SizedBox(width: 100, height: 40),
        ),
        reduceMotion: true,
      ),
    );
    final row = find.byKey(const Key('reduced-row'));
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    addTearDown(mouse.removePointer);
    await mouse.addPointer(location: Offset.zero);
    await mouse.moveTo(tester.getCenter(row));
    await tester.pump();
    expect(
      (_surfaceContainer(tester, row).decoration! as BoxDecoration).color!.a,
      closeTo(1, .0001),
    );
    await mouse.moveTo(const Offset(400, 400));
    await tester.pump();
    expect(
      (_surfaceContainer(tester, row).decoration! as BoxDecoration).color!.a,
      0,
    );
  });

  testWidgets('polish B AppSelect rows and trigger share rounded hover rules', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    var value = 'system';
    await tester.pumpWidget(
      _app(
        StatefulBuilder(
          builder: (context, setState) => AppSelect<String>(
            key: const ValueKey('polish-select'),
            value: value,
            options: const [
              AppSelectOption(value: 'system', label: 'System'),
              AppSelectOption(value: 'dark', label: 'Dark'),
            ],
            onChanged: (next) => setState(() => value = next),
          ),
        ),
      ),
    );
    final trigger = find.descendant(
      of: find.byKey(const ValueKey('polish-select')),
      matching: find.byType(OutlinedButton),
    );
    final triggerWidget = tester.widget<OutlinedButton>(trigger);
    expect(triggerWidget.style?.animationDuration, AppTokens.durationHover);
    expect(triggerWidget.style?.splashFactory, NoSplash.splashFactory);
    expect(
      triggerWidget.style?.overlayColor?.resolve({WidgetState.hovered}),
      Colors.transparent,
    );
    expect(
      triggerWidget.style?.side?.resolve({WidgetState.hovered}),
      BorderSide.none,
    );
    expect(
      triggerWidget.style?.side?.resolve({WidgetState.pressed}),
      BorderSide.none,
    );
    expect(
      (triggerWidget.style?.side?.resolve({WidgetState.focused}) ??
              BorderSide.none)
          .width,
      1.5,
    );

    await tester.tap(trigger);
    await tester.pumpAndSettle();
    final item = find.byKey(
      const ValueKey<Object>(('app-select-option', 'dark')),
    );
    final surface = find.byKey(
      const ValueKey<Object>(('app-select-option-surface', 'dark')),
    );
    final material = tester.widget<Material>(surface);
    final shape = material.shape! as RoundedRectangleBorder;
    expect(shape.borderRadius, BorderRadius.circular(8));
    expect(shape.side, BorderSide.none);
    expect(material.clipBehavior, Clip.antiAlias);

    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    addTearDown(mouse.removePointer);
    await mouse.addPointer(location: Offset.zero);
    await mouse.moveTo(tester.getCenter(item));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 24));
    final mid = _surfaceContainer(tester, item).decoration! as BoxDecoration;
    expect(mid.color!.a, greaterThan(0));
    expect(mid.color!.a, lessThan(1));
    await tester.pumpAndSettle();
    expect(
      (_surfaceContainer(tester, item).decoration! as BoxDecoration).color!.a,
      closeTo(1, .0001),
    );
    await tester.tap(item);
    await tester.pumpAndSettle();
    expect(value, 'dark');
    expect(tester.takeException(), isNull);
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('polish B shared theme removes permanent outlines and ripples', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    for (final dark in [false, true]) {
      final theme = (dark ? AppTheme.darkTheme : AppTheme.lightTheme).copyWith(
        platform: TargetPlatform.macOS,
      );
      expect(theme.splashFactory, NoSplash.splashFactory);
      final dialogShape = theme.dialogTheme.shape! as RoundedRectangleBorder;
      expect(dialogShape.side, BorderSide.none);
      final menuShape = theme.popupMenuTheme.shape! as RoundedRectangleBorder;
      expect(menuShape.side, BorderSide.none);
      final menuButtonSide = theme.menuTheme.style?.side?.resolve({});
      expect(menuButtonSide, BorderSide.none);
      expect(
        theme.inputDecorationTheme.hoverColor,
        isNull,
        reason: 'inputs must not snap to a different hover fill',
      );
      final buttonStyle = theme.filledButtonTheme.style!;
      expect(buttonStyle.animationDuration, AppTokens.durationHover);
      expect(buttonStyle.splashFactory, NoSplash.splashFactory);
      expect(
        (buttonStyle.side?.resolve({WidgetState.focused}) ?? BorderSide.none)
            .width,
        2,
      );
      expect(
        (buttonStyle.shape?.resolve({}) as RoundedRectangleBorder).borderRadius,
        BorderRadius.circular(AppTokens.designButtonRadius),
      );
    }

    final keys = <FocusNode>[];
    final node = FocusNode();
    keys.add(node);
    addTearDown(() {
      for (final n in keys) {
        n.dispose();
      }
    });
    await tester.pumpWidget(
      _app(
        FilledButton(
          key: const Key('polish-button'),
          focusNode: node,
          onPressed: () {},
          child: const Text('Continue'),
        ),
      ),
    );
    final button = find.byKey(const Key('polish-button'));
    final rect = tester.getRect(button);
    final ink = tester.widget<InkWell>(
      find.descendant(of: button, matching: find.byType(InkWell)).first,
    );
    expect(ink.splashFactory, NoSplash.splashFactory);
    expect(
      (ink.customBorder! as RoundedRectangleBorder).borderRadius,
      BorderRadius.circular(AppTokens.designButtonRadius),
    );
    node.requestFocus();
    await tester.pump();
    expect(tester.getRect(button), rect);
    expect(tester.takeException(), isNull);
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('polish B PageScaffold reports shell subpage titles safely', (
    tester,
  ) async {
    final controller = ShellPageTitleController();
    var title = '流量详情';
    var showHeader = false;
    late StateSetter rebuild;
    await tester.pumpWidget(
      MaterialApp(
        home: StatefulBuilder(
          builder: (context, setState) {
            rebuild = setState;
            return ShellPageTitleScope(
              controller: controller,
              child: Scaffold(
                body: PageScaffold(
                  title: title,
                  subtitle: '',
                  showHeader: showHeader,
                  children: const [Text('content')],
                ),
              ),
            );
          },
        ),
      ),
    );
    await tester.pump();
    await tester.pump();
    expect(controller.title, '流量详情');

    rebuild(() => title = '子网访问');
    await tester.pump();
    await tester.pump();
    expect(controller.title, '子网访问');

    rebuild(() => showHeader = true);
    await tester.pump();
    await tester.pump();
    expect(controller.title, isNull);
    rebuild(() => showHeader = false);
    await tester.pump();
    await tester.pump();
    expect(controller.title, '子网访问');

    // Owner fencing: a disposed/older page cannot clear its successor.
    Object oldOwner() => Object();
    final a = oldOwner();
    final b = oldOwner();
    controller.report(a, 'A');
    controller.report(b, 'B');
    controller.clear(a);
    expect(controller.title, 'B');
    controller.reset();
    expect(controller.title, isNull);
    controller.dispose();
    expect(() => controller.clear(b), returnsNormally);
    expect(controller.title, isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    expect(tester.takeException(), isNull);
  });

  testWidgets('polish B original icon family keeps one 1.75 stroke grid', (
    tester,
  ) async {
    final files = Directory('assets/desktop_icons')
        .listSync()
        .whereType<File>()
        .where((file) => file.path.endsWith('.svg'))
        .toList();
    expect(files, isNotEmpty);
    final stroke = RegExp(r'stroke-width="([0-9.]+)"');
    for (final file in files) {
      final source = file.readAsStringSync();
      final widths = stroke
          .allMatches(source)
          .map((m) => double.parse(m.group(1)!))
          .toList();
      expect(widths, isNotEmpty, reason: file.path);
      expect(
        widths.every((w) => w == 1.75),
        isTrue,
        reason: '${file.path}: $widths',
      );
    }
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(appBar: AppBar(leading: const AppBackButton())),
      ),
    );
    final back = find.byType(AppBackButton);
    expect(
      find.descendant(of: back, matching: find.byType(DesktopIcon)),
      findsOneWidget,
    );
    expect(
      find.descendant(of: back, matching: find.byIcon(Icons.arrow_back)),
      findsNothing,
    );
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
    expect(tester.takeException(), isNull);
  });
}
