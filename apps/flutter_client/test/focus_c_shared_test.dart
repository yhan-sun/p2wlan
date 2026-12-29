import 'dart:ui' show PointerDeviceKind, Tristate;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:p2wlan_flutter_client/app/app_strings.dart';
import 'package:p2wlan_flutter_client/app/app_theme.dart';
import 'package:p2wlan_flutter_client/app/p2wlan_colors.dart';
import 'package:p2wlan_flutter_client/core/models/diagnostics_models.dart';
import 'package:p2wlan_flutter_client/core/presentation/network_overview.dart';
import 'package:p2wlan_flutter_client/shared/widgets/app_hover.dart';
import 'package:p2wlan_flutter_client/shared/widgets/desktop_device_row.dart';
import 'package:p2wlan_flutter_client/shared/widgets/sidebar_item.dart';

ThemeData _theme(bool dark) => dark ? AppTheme.darkTheme : AppTheme.lightTheme;

Widget _app(Widget child, {bool dark = false}) => MaterialApp(
  theme: _theme(dark),
  home: Scaffold(body: Center(child: child)),
);

Container _hoverContainer(WidgetTester tester, Finder surface) =>
    tester.widget<Container>(
      find.descendant(of: surface, matching: find.byType(Container)).first,
    );

FocusNode _nestedFocus(WidgetTester tester, Finder target) {
  final focus = find.descendant(of: target, matching: find.byType(Focus)).first;
  final inner = find
      .descendant(of: focus, matching: find.byType(MouseRegion))
      .first;
  return Focus.of(tester.element(inner));
}

NetworkPeerSnapshot _peer() {
  final raw = <String, dynamic>{
    'node_id': 'peer-direct-001',
    'device_name': 'Mac mini',
    'virtual_ip': '10.20.0.2',
    'platform': 'macOS',
    'online': true,
    'last_seen': DateTime.now().millisecondsSinceEpoch,
    'state': 'direct',
    'active_path': 'direct',
    'direct': {'latency_ms': 12},
    'relay': {'last_error': null},
  };
  return NetworkPeerSnapshot(
    scopeId: NetworkOverview.primaryScopeId,
    roomId: null,
    roomName: null,
    profileId: null,
    ownerRevision: 0,
    snapshotRevision: 0,
    networkGeneration: 0,
    runtimeIncarnation: null,
    processId: null,
    peer: PeerSnapshot.fromJson(raw),
    current: true,
    transferBytesPerSecond: null,
  );
}

BoxDecoration _rowDecoration(WidgetTester tester, Finder row) {
  for (final element
      in find
          .descendant(of: row, matching: find.byType(AnimatedContainer))
          .evaluate()) {
    final widget = element.widget as AnimatedContainer;
    final decoration = widget.decoration;
    if (decoration is BoxDecoration && decoration.border is Border) {
      return decoration;
    }
  }
  throw StateError('device row decoration missing');
}

bool _hasFocusBorder(BoxDecoration decoration, P2WlanColors colors) {
  final border = decoration.border! as Border;
  return border.top.color == colors.focus && border.top.width > 0;
}

Future<void> _pumpRow(
  WidgetTester tester, {
  required bool directory,
  required bool selected,
  required bool dark,
  VoidCallback? onOpen,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      theme: _theme(dark),
      home: AppStringsScope(
        strings: AppStrings.fromCode('en'),
        child: Scaffold(
          body: Align(
            alignment: Alignment.topLeft,
            child: SizedBox(
              width: 600,
              child: DesktopDeviceRow(
                key: const Key('row-widget'),
                rowKey: const Key('row-ink'),
                item: _peer(),
                catalog: directory,
                flat: true,
                selected: selected,
                showCopy: !directory,
                onOpen: onOpen ?? () {},
                onDiagnostics: () {},
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  for (final dark in [false, true]) {
    testWidgets(
      'focus C AppHoverSurface nested button owns the single ring dark=$dark',
      (tester) async {
        debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);
        final colors = _theme(dark).extension<P2WlanColors>()!;
        final parentFocusChanges = <bool>[];
        var parentTaps = 0;
        var innerTaps = 0;
        await tester.pumpWidget(
          _app(
            Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                AppHoverSurface(
                  key: const Key('focus-surface'),
                  selected: true,
                  onTap: () => parentTaps++,
                  onFocusChange: parentFocusChanges.add,
                  borderRadius: BorderRadius.circular(8),
                  selectedColor: colors.selectedSurface,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Padding(
                        padding: EdgeInsets.all(8),
                        child: Text('Row label'),
                      ),
                      TextButton(
                        key: const Key('inner-button'),
                        onPressed: () => innerTaps++,
                        child: const Text('Inner'),
                      ),
                    ],
                  ),
                ),
                TextButton(
                  key: const Key('after-button'),
                  onPressed: () {},
                  child: const Text('After'),
                ),
              ],
            ),
            dark: dark,
          ),
        );
        final surface = find.byKey(const Key('focus-surface'));
        final inner = find.byKey(const Key('inner-button'));
        final surfaceInk = find
            .descendant(of: surface, matching: find.byType(InkWell))
            .first;
        final parentFocus = tester.widget<InkWell>(surfaceInk).focusNode!;
        final innerFocus = Focus.of(
          tester.element(
            find.descendant(of: inner, matching: find.byType(Text)).first,
          ),
        );
        final initialRect = tester.getRect(surface);
        expect(_hoverContainer(tester, surface).foregroundDecoration, isNull);
        expect(
          (_hoverContainer(tester, surface).decoration! as BoxDecoration).color,
          colors.selectedSurface,
        );

        // Parent primary focus paints the one ring and reports focus once.
        parentFocus.requestFocus();
        await tester.pumpAndSettle();
        expect(parentFocus.hasPrimaryFocus, isTrue);
        expect(
          _hoverContainer(tester, surface).foregroundDecoration,
          isNotNull,
        );
        expect(parentFocusChanges, [true]);

        // Tab descends to the nested button; the parent ring clears at once
        // while selected fill and semantics remain untouched.
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pumpAndSettle();
        expect(parentFocus.hasPrimaryFocus, isFalse);
        expect(parentFocus.hasFocus, isTrue);
        expect(innerFocus.hasPrimaryFocus, isTrue);
        expect(_hoverContainer(tester, surface).foregroundDecoration, isNull);
        expect(
          (_hoverContainer(tester, surface).decoration! as BoxDecoration).color,
          colors.selectedSurface,
        );
        expect(parentFocusChanges, [true, false]);
        expect(tester.getRect(surface), initialRect);

        // Reverse Tab returns to the parent and restores exactly one ring.
        await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
        await tester.pumpAndSettle();
        expect(parentFocus.hasPrimaryFocus, isTrue);
        expect(
          _hoverContainer(tester, surface).foregroundDecoration,
          isNotNull,
        );
        expect(parentFocusChanges, [true, false, true]);

        // Blur clears the ring and never vacates selection.
        parentFocus.unfocus();
        await tester.pumpAndSettle();
        expect(parentFocus.hasFocus, isFalse);
        expect(_hoverContainer(tester, surface).foregroundDecoration, isNull);
        expect(
          (_hoverContainer(tester, surface).decoration! as BoxDecoration).color,
          colors.selectedSurface,
        );
        expect(parentFocusChanges, [true, false, true, false]);

        // Direct child focus after the parent never resurrects the parent ring.
        parentFocus.requestFocus();
        await tester.pumpAndSettle();
        expect(
          _hoverContainer(tester, surface).foregroundDecoration,
          isNotNull,
        );
        innerFocus.requestFocus();
        await tester.pumpAndSettle();
        expect(innerFocus.hasPrimaryFocus, isTrue);
        expect(parentFocus.hasPrimaryFocus, isFalse);
        expect(_hoverContainer(tester, surface).foregroundDecoration, isNull);
        FocusManager.instance.primaryFocus?.unfocus();
        await tester.pumpAndSettle();
        expect(parentFocus.hasFocus, isFalse);
        expect(innerFocus.hasFocus, isFalse);

        // Mouse clicks activate without leaving a keyboard ring; hover still
        // fades out and the selected rest fill remains.
        final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
        addTearDown(mouse.removePointer);
        await mouse.addPointer(location: Offset.zero);
        await mouse.moveTo(tester.getCenter(inner));
        await tester.pumpAndSettle();
        await tester.tap(inner, kind: PointerDeviceKind.mouse);
        await tester.pumpAndSettle();
        expect(innerTaps, 1);
        expect(_hoverContainer(tester, surface).foregroundDecoration, isNull);
        expect(parentFocus.hasPrimaryFocus, isFalse);
        await mouse.moveTo(tester.getCenter(surface));
        await tester.pumpAndSettle();
        await tester.tap(surface, kind: PointerDeviceKind.mouse);
        await tester.pumpAndSettle();
        expect(parentTaps, 1);
        expect(_hoverContainer(tester, surface).foregroundDecoration, isNull);
        await mouse.moveTo(const Offset(400, 400));
        await tester.pump(const Duration(milliseconds: 300));
        await tester.pumpAndSettle();
        expect(
          (_hoverContainer(tester, surface).decoration! as BoxDecoration)
              .color!
              .a,
          closeTo(1, .0001),
          reason: 'selected rest fill remains after hover leaves',
        );
        expect(tester.takeException(), isNull);
      },
      variant: TargetPlatformVariant.only(TargetPlatform.macOS),
    );

    for (final directory in [true, false]) {
      testWidgets(
        'focus C device row nested action keeps selected state and no parent ring catalog=$directory dark=$dark',
        (tester) async {
          final colors = _theme(dark).extension<P2WlanColors>()!;
          final handle = tester.ensureSemantics();
          try {
            const selected = true;
            await _pumpRow(
              tester,
              directory: directory,
              selected: selected,
              dark: dark,
            );
            final row = find.byKey(const Key('row-ink'));
            final rowFocus = tester.widget<InkWell>(row).focusNode!;
            final selectedSemantics = find.ancestor(
              of: row,
              matching: find.byWidgetPredicate(
                (widget) =>
                    widget is Semantics && widget.properties.selected == true,
              ),
            );
            if (selected) {
              expect(selectedSemantics, findsOneWidget);
              final semantics = tester
                  .getSemantics(selectedSemantics)
                  .getSemanticsData();
              expect(semantics.flagsCollection.isSelected, Tristate.isTrue);
            }

            final restColor = _rowDecoration(tester, row).color;
            rowFocus.requestFocus();
            await tester.pumpAndSettle();
            expect(rowFocus.hasPrimaryFocus, isTrue);
            expect(
              _hasFocusBorder(_rowDecoration(tester, row), colors),
              isTrue,
            );

            final action = directory
                ? find.byKey(const Key('node-actions-peer-direct-001'))
                : find.byWidgetPredicate(
                    (widget) =>
                        widget.key != null &&
                        widget.key.toString().contains('device-copy-'),
                  );
            expect(action, findsOneWidget);
            final childFocus = _nestedFocus(tester, action);
            childFocus.requestFocus();
            await tester.pumpAndSettle();
            expect(childFocus.hasPrimaryFocus, isTrue);
            expect(rowFocus.hasPrimaryFocus, isFalse);
            expect(rowFocus.hasFocus, isTrue);
            final focusedChildDecoration = _rowDecoration(tester, row);
            expect(_hasFocusBorder(focusedChildDecoration, colors), isFalse);
            expect(focusedChildDecoration.color, restColor);
            if (selected) {
              final stillSelected = tester
                  .getSemantics(selectedSemantics)
                  .getSemanticsData();
              expect(stillSelected.flagsCollection.isSelected, Tristate.isTrue);
            }
            expect(action, findsOneWidget);

            // Switching back to the row restores exactly one parent ring.
            rowFocus.requestFocus();
            await tester.pumpAndSettle();
            expect(rowFocus.hasPrimaryFocus, isTrue);
            expect(
              _hasFocusBorder(_rowDecoration(tester, row), colors),
              isTrue,
            );
            expect(childFocus.hasPrimaryFocus, isFalse);

            // Leaving the row clears the ring with no stale parent highlight.
            rowFocus.unfocus();
            await tester.pumpAndSettle();
            expect(rowFocus.hasFocus, isFalse);
            expect(
              _hasFocusBorder(_rowDecoration(tester, row), colors),
              isFalse,
            );
            expect(_rowDecoration(tester, row).color, restColor);
            expect(tester.takeException(), isNull);
          } finally {
            handle.dispose();
          }
        },
      );
    }
  }

  testWidgets('device dialog restores pointer focus without a keyboard ring', (
    tester,
  ) async {
    final colors = AppTheme.lightTheme.extension<P2WlanColors>()!;
    final row = find.byKey(const Key('row-ink'));
    await _pumpRow(
      tester,
      directory: true,
      selected: false,
      dark: false,
      onOpen: () {
        showDialog<void>(
          context: tester.element(row),
          builder: (context) => AlertDialog(
            actions: [
              TextButton(
                autofocus: true,
                onPressed: () => Navigator.pop(context),
                child: const Text('Close'),
              ),
            ],
          ),
        );
      },
    );
    final node = tester.widget<InkWell>(row).focusNode!;
    await tester.tap(row, kind: PointerDeviceKind.mouse);
    await tester.pumpAndSettle();
    expect(node.hasFocus, isFalse);
    await tester.tap(find.text('Close'), kind: PointerDeviceKind.mouse);
    await tester.pumpAndSettle();
    expect(node.hasPrimaryFocus, isTrue);
    expect(_hasFocusBorder(_rowDecoration(tester, row), colors), isFalse);
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pumpAndSettle();
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await tester.pumpAndSettle();
    expect(node.hasPrimaryFocus, isTrue);
    expect(_hasFocusBorder(_rowDecoration(tester, row), colors), isTrue);
  });

  testWidgets(
    'focus C device row mouse click is restrained and blur clears focus',
    (tester) async {
      final colors = AppTheme.lightTheme.extension<P2WlanColors>()!;
      var opens = 0;
      await _pumpRow(
        tester,
        directory: true,
        selected: false,
        dark: false,
        onOpen: () => opens++,
      );
      final row = find.byKey(const Key('row-ink'));
      final rowFocus = tester.widget<InkWell>(row).focusNode!;
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      addTearDown(mouse.removePointer);
      await mouse.addPointer(location: Offset.zero);
      await mouse.moveTo(tester.getCenter(row));
      await tester.pumpAndSettle();
      await tester.tap(row, kind: PointerDeviceKind.mouse);
      await tester.pumpAndSettle();
      expect(opens, 1);
      expect(rowFocus.hasPrimaryFocus, isTrue);
      expect(
        _hasFocusBorder(_rowDecoration(tester, row), colors),
        isFalse,
        reason: 'mouse click must not paint the keyboard parent ring',
      );
      expect(_hasFocusBorder(_rowDecoration(tester, row), colors), isFalse);
      rowFocus.unfocus();
      await tester.pumpAndSettle();
      expect(rowFocus.hasFocus, isFalse);
      expect(_hasFocusBorder(_rowDecoration(tester, row), colors), isFalse);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'focus C disabled AppHoverSurface rejects hover, click and focus feedback',
    (tester) async {
      final colors = AppTheme.lightTheme.extension<P2WlanColors>()!;
      var taps = 0;
      await tester.pumpWidget(
        _app(
          AppHoverSurface(
            key: const Key('disabled-surface'),
            enabled: false,
            onTap: () => taps++,
            hoverColor: colors.hoverSurface,
            child: const SizedBox(width: 120, height: 44, child: Text('Off')),
          ),
        ),
      );
      final surface = find.byKey(const Key('disabled-surface'));
      final focus = Focus.of(
        tester.element(
          find.descendant(of: surface, matching: find.byType(Text)).first,
        ),
      );
      final rest =
          (_hoverContainer(tester, surface).decoration! as BoxDecoration)
              .color!;
      focus.requestFocus();
      await tester.pumpAndSettle();
      expect(focus.hasPrimaryFocus, isFalse);
      expect(_hoverContainer(tester, surface).foregroundDecoration, isNull);
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      addTearDown(mouse.removePointer);
      await mouse.addPointer(location: Offset.zero);
      await mouse.moveTo(tester.getCenter(surface));
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pumpAndSettle();
      expect(
        (_hoverContainer(tester, surface).decoration! as BoxDecoration).color,
        rest,
      );
      await tester.tap(surface, kind: PointerDeviceKind.mouse);
      await tester.pumpAndSettle();
      expect(taps, 0);
      expect(_hoverContainer(tester, surface).foregroundDecoration, isNull);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'focus C SidebarItem selected semantics survive single focus ring',
    (tester) async {
      final handle = tester.ensureSemantics();
      try {
        var taps = 0;
        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.lightTheme,
            home: Scaffold(
              body: Align(
                alignment: Alignment.topLeft,
                child: SizedBox(
                  width: 200,
                  child: SidebarItem(
                    key: const Key('sidebar-test'),
                    icon: Icons.home,
                    label: 'Home',
                    selected: true,
                    onTap: () => taps++,
                  ),
                ),
              ),
            ),
          ),
        );
        final item = find.byKey(const Key('sidebar-test'));
        final ink = find
            .descendant(of: item, matching: find.byType(InkWell))
            .first;
        final focus = tester.widget<InkWell>(ink).focusNode!;
        semantics() => tester
            .getSemantics(find.bySemanticsLabel('Home'))
            .getSemanticsData();
        final initial = semantics();
        expect(initial.flagsCollection.isSelected, Tristate.isTrue);
        expect(initial.flagsCollection.isButton, isTrue);
        focus.requestFocus();
        await tester.pumpAndSettle();
        expect(focus.hasPrimaryFocus, isTrue);
        expect(
          tester
              .widget<Container>(
                find
                    .descendant(of: item, matching: find.byType(Container))
                    .first,
              )
              .foregroundDecoration,
          isNotNull,
        );
        expect(semantics().flagsCollection.isSelected, Tristate.isTrue);
        focus.unfocus();
        await tester.pumpAndSettle();
        expect(
          tester
              .widget<Container>(
                find
                    .descendant(of: item, matching: find.byType(Container))
                    .first,
              )
              .foregroundDecoration,
          isNull,
        );
        expect(semantics().flagsCollection.isSelected, Tristate.isTrue);
        await tester.tap(find.bySemanticsLabel('Home'));
        await tester.pumpAndSettle();
        expect(taps, 1);
        expect(tester.takeException(), isNull);
      } finally {
        handle.dispose();
      }
    },
  );
}
