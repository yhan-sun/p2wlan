import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:p2wlan_flutter_client/app/app_localization.dart';
import 'package:p2wlan_flutter_client/app/app_theme.dart';
import 'package:p2wlan_flutter_client/shared/widgets/app_disclosure.dart';

void main() {
  testWidgets(
    'AppDisclosureSurface keeps ExpansionTile state and adds one rounded hover/focus surface',
    (tester) async {
      tester.view.physicalSize = const Size(800, 600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final controller = ExpansibleController();
      addTearDown(controller.dispose);
      final theme = AppTheme.lightThemeFor(
        'en',
        operatingSystem: 'macos',
      ).copyWith(platform: TargetPlatform.macOS);
      final originalHover = theme.hoverColor;
      await tester.pumpWidget(
        MaterialApp(
          theme: theme,
          locale: appLocaleForLanguageCode('en'),
          supportedLocales: appSupportedLocales,
          localizationsDelegates: appLocalizationsDelegates,
          home: Scaffold(
            body: ListView(
              children: [
                AppDisclosureSurface(
                  tile: ExpansionTile(
                    key: const ValueKey('disclosure-row'),
                    controller: controller,
                    expansionAnimationStyle: const AnimationStyle(
                      duration: Duration(milliseconds: 120),
                    ),
                    title: const Text('Row title'),
                    children: [
                      ListTile(onTap: () {}, title: const Text('Row child')),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final row = find.byKey(const ValueKey('disclosure-row'));
      final tile = tester.widget<ExpansionTile>(row);
      expect(tile.controller, same(controller));
      expect(
        tile.expansionAnimationStyle?.duration,
        const Duration(milliseconds: 120),
      );
      final surface = find.byKey(const ValueKey('app-disclosure-surface'));
      expect(surface, findsOneWidget);
      final idle =
          tester.widget<DecoratedBox>(surface).decoration as BoxDecoration;
      expect(idle.border, isNull);
      expect(idle.borderRadius, BorderRadius.circular(8));
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: Offset.zero);
      await mouse.moveTo(tester.getCenter(find.text('Row title')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 65));
      final mid =
          tester.widget<DecoratedBox>(surface).decoration as BoxDecoration;
      await tester.pump(const Duration(milliseconds: 100));
      final settled =
          tester.widget<DecoratedBox>(surface).decoration as BoxDecoration;
      expect(mid.color!.a, greaterThan(0));
      expect(settled.color!.a, greaterThan(mid.color!.a));
      expect(settled.border, isNull);
      // Focus is one rounded ring, while the header's ListTile ink is muted.
      Focus.of(tester.element(find.text('Row title'))).requestFocus();
      await tester.pumpAndSettle();
      final focused =
          tester.widget<DecoratedBox>(surface).decoration as BoxDecoration;
      final border = focused.border! as Border;
      expect(border.top.width, 1.5);
      expect(border.top.color, theme.colorScheme.primary);
      expect(
        Theme.of(tester.element(find.text('Row title'))).focusColor,
        Colors.transparent,
      );
      expect(
        Theme.of(tester.element(find.text('Row title'))).hoverColor,
        Colors.transparent,
      );
      // Whole-row click still toggles the original ExpansionTile state.
      await tester.tap(find.text('Row title'));
      await tester.pumpAndSettle();
      expect(controller.isExpanded, isTrue);
      expect(find.text('Row child'), findsOneWidget);
      expect(
        Theme.of(tester.element(find.text('Row child'))).hoverColor,
        originalHover,
      );
      expect(tester.getSemantics(find.text('Row title')), isNotNull);
      Focus.of(tester.element(find.text('Row child'))).requestFocus();
      await tester.pumpAndSettle();
      final childFocused =
          tester.widget<DecoratedBox>(surface).decoration as BoxDecoration;
      expect(
        childFocused.border,
        isNull,
        reason: 'child focus must not leave the header outline visible',
      );
      await tester.tap(find.text('Row title'));
      await tester.pumpAndSettle();
      expect(controller.isExpanded, isFalse);
      expect(find.text('Row child'), findsNothing);
      await mouse.removePointer();
      expect(tester.takeException(), isNull);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.macOS),
  );
}
