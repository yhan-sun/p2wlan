part of '../p15_widget_test.dart';

void _registerSettingsNavigationRegressionTests() {
  Future<void> onDesktop(Future<void> Function() body) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    try {
      await body();
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  }

  testWidgets(
    'Compact settings opens the list and restores the same row with keyboard Back',
    (tester) => onDesktop(() async {
      final stores = await _pumpSettingsShell(tester, const Size(751, 617));
      addTearDown(stores.dispose);
      final overview = find.byKey(
        const PageStorageKey('settings-overview-list'),
      );
      final row = find.byKey(
        const ValueKey('settings-category-card-advancedNetwork'),
      );
      final back = find.byKey(const Key('settings-category-back'));
      final detail = find.byKey(
        const PageStorageKey('settings-advancedNetwork'),
      );
      expect(overview.hitTestable(), findsOneWidget);
      expect(detail, findsNothing);
      expect(back, findsNothing);
      expect(
        tester.getRect(overview).right - tester.getRect(row).right,
        greaterThanOrEqualTo(12),
      );

      final rowFocus = tester.widget<InkWell>(row).focusNode!;
      rowFocus.requestFocus();
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(detail, findsOneWidget);
      expect(overview, findsNothing);
      final backFocus = tester.widget<TextButton>(back).focusNode!;
      expect(backFocus.hasPrimaryFocus, isTrue);

      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(overview.hitTestable(), findsOneWidget);
      expect(detail, findsNothing);
      expect(rowFocus.hasPrimaryFocus, isTrue);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(detail, findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(overview.hitTestable(), findsOneWidget);
      expect(rowFocus.hasPrimaryFocus, isTrue);
      expect(tester.takeException(), isNull);
    }),
  );

  testWidgets(
    'Settings keeps troubleshooting in the Diagnostics category',
    (tester) => onDesktop(() async {
      final stores = await _pumpSettingsShell(tester, const Size(700, 540));
      addTearDown(stores.dispose);
      final diagnostics = find.byKey(
        const ValueKey('settings-category-card-developer'),
      );
      final shortcut = find.byKey(const Key('shell-desktop-diagnostics'));
      final refresh = find.byKey(const Key('shell-refresh'));
      expect(shortcut, findsNothing);
      expect(refresh.hitTestable(), findsOneWidget);
      await tester.ensureVisible(diagnostics);
      await tester.tap(diagnostics);
      await tester.pumpAndSettle();

      final back = find.byKey(const Key('settings-category-back'));
      expect(
        find.descendant(of: back, matching: find.text('Back to settings')),
        findsOneWidget,
      );
      final entry = find.text(AppStrings.fromCode('en').diagnosticsOverview);
      expect(entry.hitTestable(), findsOneWidget);
      await tester.tap(entry.hitTestable());
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('settings-category-back')), findsNothing);
      expect(find.text('Troubleshooting').hitTestable(), findsWidgets);
      expect(tester.takeException(), isNull);
    }),
  );

  testWidgets(
    'Settings navigation keeps the category rail reachable after scrolling and preserves drafts',
    (tester) => onDesktop(() async {
      final stores = await _pumpSettingsShell(tester, const Size(900, 700));
      addTearDown(stores.dispose);
      await tester.tap(find.text('Advanced Network'));
      await tester.pumpAndSettle();
      await tester.enterText(_settingsTextField('MTU'), '1333');
      await tester.pumpAndSettle();

      final detail = find.byKey(
        const PageStorageKey('settings-advancedNetwork'),
      );
      final general = find.byKey(const ValueKey('settings-rail-general'));
      expect(general.hitTestable(), findsOneWidget);
      await tester.drag(detail, const Offset(0, -1000));
      await tester.pumpAndSettle();
      final scrollable = tester.state<ScrollableState>(
        find.descendant(of: detail, matching: find.byType(Scrollable)).first,
      );
      expect(scrollable.position.pixels, greaterThan(0));
      expect(general.hitTestable(), findsOneWidget);

      await tester.tap(general);
      await tester.pumpAndSettle();
      expect(find.text('General'), findsOneWidget);
      expect(find.text('Discard unsaved changes?'), findsNothing);
      await tester.tap(find.text('Advanced Network'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(_settingsTextField('MTU'));
      expect(
        tester.widget<TextField>(_settingsTextField('MTU')).controller!.text,
        '1333',
      );
      expect(find.text('Unsaved changes'), findsOneWidget);
      expect(tester.takeException(), isNull);
    }),
  );

  testWidgets(
    'Settings navigation aligns the description and keeps short large-text forms scrollable',
    (tester) => onDesktop(() async {
      final stores = await _pumpSettingsShell(
        tester,
        const Size(900, 900),
        textScale: 2,
      );
      addTearDown(stores.dispose);
      await _openCategory(tester, 'Advanced Network');
      tester.view.physicalSize = const Size(900, 560);
      await tester.binding.setSurfaceSize(const Size(900, 560));
      await tester.pumpAndSettle();

      final description = find.text(
        AppStrings.fromCode('en').advancedNetworkSubtitle,
      );
      expect(
        tester.getTopLeft(description).dx,
        closeTo(tester.getTopLeft(find.text('Advanced Network')).dx, 0.1),
      );
      final detail = find.byKey(
        const PageStorageKey('settings-advancedNetwork'),
      );
      expect(tester.getSize(detail).height, greaterThan(100));
      await tester.drag(detail, const Offset(0, -1200));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const Key('settings-category-back')).hitTestable(),
        findsOneWidget,
      );
      await _openCategory(tester, 'General');
      expect(_settingsTextField('Device name'), findsOneWidget);
      expect(tester.takeException(), isNull);
    }),
  );

  testWidgets(
    'Settings navigation preserves detail and draft across resize and system Back',
    (tester) => onDesktop(() async {
      final stores = await _pumpSettingsShell(tester, const Size(900, 700));
      addTearDown(stores.dispose);
      await tester.tap(find.text('Advanced Network'));
      await tester.pumpAndSettle();
      await tester.enterText(_settingsTextField('MTU'), '1333');
      await tester.pumpAndSettle();

      tester.view.physicalSize = const Size(1280, 900);
      await tester.binding.setSurfaceSize(const Size(1280, 900));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('settings-category-rail')), findsOneWidget);
      expect(find.byTooltip('Back'), findsNothing);
      expect(
        tester.widget<TextField>(_settingsTextField('MTU')).controller!.text,
        '1333',
      );

      tester.view.physicalSize = const Size(700, 600);
      await tester.binding.setSurfaceSize(const Size(700, 600));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('settings-category-rail')), findsNothing);
      final back = find.byKey(const Key('settings-category-back'));
      final overview = find.byKey(
        const PageStorageKey('settings-overview-list'),
      );
      expect(back.hitTestable(), findsOneWidget);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(overview.hitTestable(), findsOneWidget);
      expect(back, findsNothing);
      final draft = find.descendant(
        of: find.byKey(
          const ValueKey('settings-category-card-advancedNetwork'),
        ),
        matching: find.text('Unsaved changes'),
      );
      expect(draft, findsOneWidget);
      expect(find.text('Discard unsaved changes?'), findsNothing);

      // A second Back leaves the section and preserves the existing guard.
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.text('Discard unsaved changes?'), findsOneWidget);
      await tester.tap(find.text('Continue editing'));
      await tester.pumpAndSettle();
      await _openCategory(tester, 'Advanced Network');
      await tester.pumpAndSettle();
      expect(
        tester.widget<TextField>(_settingsTextField('MTU')).controller!.text,
        '1333',
      );
      expect(tester.takeException(), isNull);
    }),
  );

  testWidgets(
    'Narrowing wide settings keeps an edit made in the default General detail',
    (tester) => onDesktop(() async {
      final stores = await _pumpSettingsShell(tester, const Size(1280, 900));
      addTearDown(stores.dispose);
      final device = _settingsTextField('Device name');
      expect(device, findsOneWidget);
      await tester.enterText(device, 'Default General draft');
      await tester.pumpAndSettle();
      const compact = Size(700, 600);
      tester.view.physicalSize = compact;
      await tester.binding.setSurfaceSize(compact);
      await tester.pumpAndSettle();
      final back = find.byKey(const Key('settings-category-back'));
      expect(back.hitTestable(), findsOneWidget);
      expect(
        tester.widget<TextField>(device).controller!.text,
        'Default General draft',
      );
      await tester.tap(back);
      await tester.pumpAndSettle();
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('settings-category-card-general')),
          matching: find.text('Unsaved changes'),
        ),
        findsOneWidget,
      );
      expect(find.text('Discard unsaved changes?'), findsNothing);
      expect(tester.takeException(), isNull);
    }),
  );

  testWidgets('Android keeps its settings route and draft across rotation', (
    tester,
  ) async {
    final stores = await _pumpSettingsShell(
      tester,
      const Size(360, 800),
      capabilities: PlatformCapabilities.fromPlatform('android'),
    );
    addTearDown(stores.dispose);
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    try {
      await _openCategory(tester, 'General');
      final device = _settingsTextField('Device name');
      await tester.enterText(device, 'Android rotation draft');
      await tester.pumpAndSettle();
      final route = find.byKey(const Key('settings-mobile-category-page'));
      expect(route, findsOneWidget);
      const landscape = Size(960, 480);
      tester.view.physicalSize = landscape;
      await tester.binding.setSurfaceSize(landscape);
      await tester.pumpAndSettle();
      expect(route, findsOneWidget);
      expect(
        tester.widget<TextField>(device).controller!.text,
        'Android rotation draft',
      );

      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(route, findsNothing);
      final overview = find.byKey(
        const PageStorageKey('settings-overview-list'),
      );
      expect(overview.hitTestable(), findsOneWidget);
      expect(find.byKey(const Key('settings-category-rail')), findsNothing);
      expect(find.text('Unsaved changes'), findsOneWidget);

      await _openCategory(tester, 'General');
      expect(route, findsOneWidget);
      expect(
        tester.widget<TextField>(device).controller!.text,
        'Android rotation draft',
      );
      expect(tester.takeException(), isNull);
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });
}
