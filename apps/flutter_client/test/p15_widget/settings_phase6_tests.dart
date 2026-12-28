part of '../p15_widget_test.dart';

/// Phase 6 adaptive-settings coverage: category hierarchy, capability-driven
/// categories, dirty/save behavior, credential security, restart semantics,
/// responsive layouts and dark mode.
void _registerSettingsPhase6Tests() {
  Future<_Stores> storesWith(
    WidgetTester tester,
    _FakeDiagnosticsApi api,
  ) async {
    final stores = (await tester.runAsync(() => _makeStores(api: api)))!;
    addTearDown(stores.dispose);
    return stores;
  }

  Future<void> pump(
    WidgetTester tester,
    _Stores stores, {
    PlatformCapabilities? capabilities,
    Size? size,
    VoidCallback? onLogout,
    TargetPlatform? platform,
  }) async {
    if (size != null) {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
    }
    final page = SettingsPage(
      settingsStore: stores.settingsStore,
      statusStore: stores.statusStore,
      capabilities: capabilities ?? PlatformCapabilities.fromPlatform('macos'),
      onLogout: onLogout,
    );
    await tester.pumpWidget(
      _TestApp(
        child: platform == null
            ? page
            : Theme(
                data: AppTheme.lightTheme.copyWith(platform: platform),
                child: page,
              ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('mobile root: no technical text fields, categories only', (
    tester,
  ) async {
    final api = _FakeDiagnosticsApi(health: false);
    final stores = await storesWith(tester, api);
    await pump(tester, stores, size: const Size(390, 844));

    // The root is a findable category list, never a stack of input fields.
    expect(find.text('General'), findsOneWidget);
    expect(find.text('Account & Connection'), findsOneWidget);
    expect(find.text('Advanced Network'), findsOneWidget);
    expect(find.text('Diagnostics & About'), findsOneWidget);
    expect(find.byType(TextField), findsNothing);
    for (final technical in [
      'MTU',
      'UDP bind',
      'UDP advertise',
      'Interface name',
      'Diagnostics URL',
      'Control server',
      'Network ID',
      'Relay candidates',
      'Socket pool',
    ]) {
      expect(find.text(technical), findsNothing);
    }

    // Entry summaries help locate preferences and updates. Runtime polling
    // must not replace the version/update summary with a service state.
    final rawVersion = stores
        .statusStore
        .daemonController
        .clientBuildInfo
        .appVersion
        .trim();
    final version = rawVersion.isEmpty || rawVersion.toLowerCase() == 'unknown'
        ? 'Version unavailable'
        : rawVersion;
    final versionSummary = '$version · Not checked';
    expect(find.text('English · System'), findsOneWidget);
    expect(find.text(versionSummary), findsOneWidget);
    api.health = true;
    api.snapshot = (await tester.runAsync(_loadFixtureSnapshot))!;
    await stores.statusStore.refresh(silent: true);
    await tester.pump();
    expect(find.text(versionSummary), findsOneWidget);
    expect(find.text('Running'), findsNothing);
    expect(find.text('Not running'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('mobile: open and return from Account & Connection detail', (
    tester,
  ) async {
    final stores = await storesWith(tester, _FakeDiagnosticsApi(health: false));
    await pump(tester, stores, size: const Size(390, 844));

    await tester.tap(find.text('Account & Connection'));
    await tester.pumpAndSettle();

    expect(find.text('Control server'), findsOneWidget);
    expect(find.text('Network ID'), findsOneWidget);
    expect(find.text('Authentication'), findsOneWidget);
    expect(find.byKey(const Key('settings-category-back')), findsOneWidget);

    // Return to the root.
    await tester.tap(find.byKey(const Key('settings-category-back')));
    await tester.pumpAndSettle();
    expect(find.text('General'), findsOneWidget);
    expect(find.text('Control server'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('mobile: Advanced Network detail has no overflow', (
    tester,
  ) async {
    final stores = await storesWith(tester, _FakeDiagnosticsApi(health: false));
    await pump(tester, stores, size: const Size(390, 844));

    await tester.tap(find.text('Advanced Network'));
    await tester.pumpAndSettle();

    expect(find.text('Manual/offline mode'), findsNothing);
    expect(find.text('Interface name'), findsOneWidget);
    expect(find.text('MTU'), findsOneWidget);
    expect(find.text('Overlay CIDR'), findsOneWidget);
    expect(find.text('UDP bind'), findsOneWidget);
    expect(find.text('Socket pool'), findsOneWidget);
    expect(find.text('Relay candidates'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'expanded desktop opens six sections and the General form directly',
    (tester) async {
      final stores = await storesWith(
        tester,
        _FakeDiagnosticsApi(health: false),
      );
      await pump(
        tester,
        stores,
        size: const Size(1280, 900),
        platform: TargetPlatform.macOS,
      );

      expect(find.text('General'), findsOneWidget);
      expect(find.text('Appearance'), findsOneWidget);
      expect(find.text('Account & Connection'), findsOneWidget);
      expect(find.text('Advanced Network'), findsOneWidget);
      expect(find.text('Diagnostics'), findsOneWidget);
      expect(find.text('About & updates'), findsOneWidget);
      expect(find.byKey(const Key('desktop-settings-overview')), findsNothing);
      expect(find.byKey(const Key('settings-category-back')), findsNothing);
      expect(find.byKey(const Key('settings-category-rail')), findsOneWidget);
      expect(find.text('Device name'), findsOneWidget);
      expect(find.text('Startup & window'), findsOneWidget);
      expect(find.byType(Dialog), findsNothing);

      expect(find.byKey(const Key('settings-theme-select')), findsNothing);
      await _openCategory(tester, 'Appearance');
      expect(
        find.descendant(
          of: find.byKey(const PageStorageKey('settings-appearance')),
          matching: find.text('Theme Mode'),
        ),
        findsOneWidget,
      );
      final themeControl = find.byKey(const ValueKey('settings-theme-select'));
      expect(
        tester.getCenter(themeControl).dx,
        greaterThan(tester.getCenter(find.text('Theme Mode')).dx),
      );

      // Switch categories inline.
      await tester.tap(find.text('Account & Connection'));
      await tester.pumpAndSettle();
      expect(find.text('Control server'), findsOneWidget);
      await tester.tap(find.text('Advanced Network'));
      await tester.pumpAndSettle();
      expect(find.text('Interface name'), findsOneWidget);
      await _openCategory(tester, 'Diagnostics');
      expect(find.text('Diagnostics URL'), findsOneWidget);
      expect(find.byKey(const Key('settings-check-for-updates')), findsNothing);
      await _openCategory(tester, 'About & updates');
      expect(
        find.byKey(const Key('settings-check-for-updates')),
        findsOneWidget,
      );
      expect(find.text('Diagnostics URL'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('desktop 700 and 900: narrow content uses category list', (
    tester,
  ) async {
    for (final size in const [Size(700, 1000), Size(900, 1000)]) {
      final stores = await _pumpSettingsShell(tester, size);
      addTearDown(stores.dispose);

      // Secondary navigation yields room to the form in a narrow content pane.
      expect(find.byKey(const Key('settings-category-rail')), findsNothing);
      expect(find.text('Device name'), findsNothing);
      await tester.tap(find.text('Advanced Network'));
      await tester.pumpAndSettle();
      expect(find.text('Interface name'), findsOneWidget);
      expect(tester.takeException(), isNull);

      // Clean up before the next size iteration.
      await tester.binding.setSurfaceSize(const Size(800, 600));
      await tester.pumpAndSettle();
    }
  });

  testWidgets('macOS compact General aligns controls clear of the scrollbar', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    try {
      final stores = await _pumpSettingsShell(tester, const Size(704, 590));
      addTearDown(stores.dispose);
      await tester.runAsync(
        () => stores.settingsStore.updateLanguageCode('zh-Hans'),
      );
      await tester.pumpAndSettle();
      await _openCategory(tester, '通用');

      final detail = find.byKey(const PageStorageKey('settings-general'));
      final language = find.byKey(const ValueKey('settings-language-select'));
      final theme = find.byKey(const ValueKey('settings-theme-select'));
      final device = _settingsTextField('设备名称');
      final close = find.byKey(
        const ValueKey('settings-close-behavior-select'),
      );
      final viewport = tester.getRect(detail);
      expect(tester.getSize(device).height, greaterThanOrEqualTo(33));
      for (final control in [language, device, close]) {
        expect(control.hitTestable(), findsOneWidget);
        final bounds = tester.getRect(control);
        expect(bounds.left, closeTo(tester.getTopLeft(language).dx, 1));
        expect(bounds.right, lessThanOrEqualTo(viewport.right - 16));
        expect(bounds.bottom, lessThan(viewport.bottom));
      }

      await tester.enterText(device, 'Mac 调整预览');
      await tester.pumpAndSettle();
      expect(
        find.byKey(const Key('settings-save-button')).hitTestable(),
        findsOneWidget,
      );
      await tester.binding.setSurfaceSize(const Size(680, 420));
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      await tester.pumpAndSettle();
      await tester.ensureVisible(close);
      await tester.pumpAndSettle();
      expect(close.hitTestable(), findsOneWidget);
      expect(
        find.byKey(const Key('settings-category-back')).hitTestable(),
        findsOneWidget,
      );
      expect(
        find.byKey(const Key('settings-save-button')).hitTestable(),
        findsOneWidget,
      );
      await _openCategory(tester, '外观');

      final system = find.byKey(const ValueKey('settings-palette-system'));
      final light = find.byKey(const ValueKey('settings-palette-light'));
      final dark = find.byKey(const ValueKey('settings-palette-dark'));
      for (final textScale in [2.0, 1.0]) {
        tester.platformDispatcher.textScaleFactorTestValue = textScale;
        await tester.pumpAndSettle();
        expect(tester.widget<Flex>(theme).direction, Axis.vertical);
        expect(
          tester.getTopLeft(system).dy,
          lessThan(tester.getTopLeft(light).dy),
        );
        expect(
          tester.getTopLeft(light).dy,
          lessThan(tester.getTopLeft(dark).dy),
        );
        for (final mode in ['system', 'light', 'dark']) {
          final preview = find.byKey(
            ValueKey('settings-palette-preview-$mode'),
          );
          expect(preview, findsOneWidget);
          expect(tester.getSize(preview).width, greaterThanOrEqualTo(76));
        }
        await tester.ensureVisible(dark);
        await tester.pumpAndSettle();
        expect(dark.hitTestable(), findsOneWidget);
      }
      await tester.tap(dark);
      await _waitFor(
        tester,
        () => stores.settingsStore.settings.themeMode == 'dark',
      );
      await _waitForSaveComplete(
        tester,
        const ValueKey('settings-theme-select'),
      );
      expect(find.bySemanticsLabel('主题设置已保存'), findsOneWidget);
      expect(tester.takeException(), isNull);
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  testWidgets(
    'macOS General exposes its field and keeps rows stable on theme save',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      final semantics = tester.ensureSemantics();
      try {
        final stores = await _pumpSettingsShell(tester, const Size(704, 590));
        addTearDown(stores.dispose);
        await _openCategory(tester, 'General');

        final device = _settingsTextField('Device name');
        final field = tester.getSemantics(device).getSemanticsData();
        expect(field.flagsCollection.isTextField, isTrue);
        expect(field.label, 'Device name');
        expect(field.hasAction(SemanticsAction.tap), isTrue);
        expect(find.text('Other devices see this name.'), findsOneWidget);

        final close = find.byKey(
          const ValueKey('settings-close-behavior-select'),
        );
        final previousPosition = tester.getTopLeft(close);
        await _openCategory(tester, 'Appearance');
        expect(find.text('Appearance'), findsOneWidget);
        final mode = find.text('Theme Mode');
        final modePosition = tester.getTopLeft(mode);
        await tester.tap(find.text('Dark').hitTestable());
        await tester.pump();
        await _waitFor(
          tester,
          () => stores.settingsStore.settings.themeMode == 'dark',
        );
        await _waitForSaveComplete(
          tester,
          const ValueKey('settings-theme-select'),
        );
        final confirmation = find.bySemanticsLabel('Theme saved');
        expect(confirmation, findsOneWidget);
        expect(tester.getTopLeft(mode), modePosition);
        expect(
          tester
              .getSemantics(confirmation)
              .getSemanticsData()
              .flagsCollection
              .isLiveRegion,
          isTrue,
        );
        await _openCategory(tester, 'General');
        expect(tester.getTopLeft(close), previousPosition);
        expect(find.byKey(const Key('settings-save-button')), findsNothing);
      } finally {
        semantics.dispose();
        debugDefaultTargetPlatformOverride = null;
      }
    },
  );

  testWidgets(
    'Android settings diagnostics opens the shell page and Back returns to settings',
    (tester) async {
      final stores = await _pumpSettingsShell(
        tester,
        const Size(360, 800),
        capabilities: PlatformCapabilities.fromPlatform('android'),
      );
      addTearDown(stores.dispose);
      await _openCategory(tester, 'Diagnostics & About');
      expect(
        find.byKey(const Key('settings-mobile-category-page')),
        findsOneWidget,
      );
      final open = find.text('Diagnostics overview');
      await tester.ensureVisible(open);
      await tester.pumpAndSettle();
      await tester.tap(open);
      await tester.pumpAndSettle();
      expect(find.byType(DiagnosticsPage), findsOneWidget);
      expect(
        find.byKey(const Key('settings-mobile-category-page')),
        findsNothing,
      );
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.byType(SettingsPage), findsOneWidget);
      expect(find.text('General'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('android: Settings detail is full-screen and back unwinds', (
    tester,
  ) async {
    final stores = await _pumpSettingsShell(
      tester,
      const Size(360, 800),
      capabilities: PlatformCapabilities.fromPlatform('android'),
      dark: true,
    );
    addTearDown(stores.dispose);

    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    try {
      // The settings root is a primary destination with the normal shell.
      expect(find.byType(NavigationBar), findsOneWidget);
      expect(find.text('General'), findsOneWidget);

      await tester.tap(find.text('General'));
      await tester.pumpAndSettle();

      // A real route covers both pieces of parent chrome from the screenshot:
      // the shell app bar/overflow and the persistent bottom navigation.
      expect(
        find.byKey(const Key('settings-mobile-category-page')),
        findsOneWidget,
      );
      expect(
        find.byKey(const Key('settings-mobile-category-app-bar')),
        findsOneWidget,
      );
      expect(
        find.byKey(const Key('settings-mobile-category-back')),
        findsOneWidget,
      );
      expect(find.byTooltip('Back to settings'), findsOneWidget);
      expect(find.byType(NavigationBar), findsNothing);
      expect(find.byIcon(Icons.more_horiz_rounded), findsNothing);
      expect(find.text('Device name'), findsOneWidget);
      final deviceNameField = tester.widget<TextField>(
        _settingsTextField('Device name'),
      );
      expect(deviceNameField.autocorrect, isFalse);
      expect(deviceNameField.enableSuggestions, isFalse);
      expect(deviceNameField.textInputAction, TextInputAction.done);

      // Select controls use the mobile product sheet, not a stock popup.
      final languageSelect = find.byKey(
        const ValueKey('settings-language-select'),
      );
      expect(MediaQuery.sizeOf(tester.element(languageSelect)).width, 360);
      expect(defaultTargetPlatform, TargetPlatform.android);

      // Silent one-second status refreshes must not recreate a normal form.
      // This keeps cursor/selection/IME interaction stable while polling.
      final selectBeforeRefresh = tester.widget(languageSelect);
      await stores.statusStore.refresh(silent: true);
      await tester.pump();
      expect(tester.widget(languageSelect), same(selectBeforeRefresh));

      await _openAppSelect(tester, const ValueKey('settings-language-select'));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('app-select-mobile-sheet')), findsOneWidget);
      expect(
        find.descendant(
          of: find.byKey(const Key('app-select-mobile-sheet')),
          matching: find.text('Language'),
        ),
        findsOneWidget,
      );

      // Back closes exactly one layer at a time: selector, category, Settings.
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('app-select-mobile-sheet')), findsNothing);
      expect(
        find.byKey(const Key('settings-mobile-category-page')),
        findsOneWidget,
      );

      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(
        find.byKey(const Key('settings-mobile-category-page')),
        findsNothing,
      );
      expect(find.byType(SettingsPage), findsOneWidget);
      expect(find.byType(NavigationBar), findsOneWidget);
      expect(find.text('General'), findsOneWidget);

      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.byType(DashboardPage), findsOneWidget);
      expect(find.byType(P2WlanShell), findsOneWidget);
      expect(tester.takeException(), isNull);
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  testWidgets('dirty detection: device name change shows Save, resets after', (
    tester,
  ) async {
    final stores = await storesWith(tester, _FakeDiagnosticsApi(health: false));
    await pump(tester, stores, size: const Size(800, 1200));

    expect(find.text('Unsaved changes'), findsNothing);

    await _openCategory(tester, 'General');
    await tester.pumpAndSettle();
    await tester.enterText(_settingsTextField('Device name'), '  pyu-mac  ');
    await tester.pump();

    expect(find.text('Unsaved changes'), findsOneWidget);
    await _tapSave(tester);
    await _waitFor(
      tester,
      () => stores.settingsStore.settings.deviceName == 'pyu-mac',
    );

    expect(stores.settingsStore.settings.deviceName, 'pyu-mac');
    expect(find.text('Unsaved changes'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('category switch preserves the unsaved draft', (tester) async {
    final stores = await storesWith(tester, _FakeDiagnosticsApi(health: false));
    await pump(tester, stores, size: const Size(1280, 900));

    await tester.tap(find.text('Advanced Network'));
    await tester.pumpAndSettle();
    await tester.enterText(_settingsTextField('MTU'), '1333');
    await tester.pump();
    expect(find.text('Unsaved changes'), findsOneWidget);

    // Switch away and back; the draft must survive (never re-created).
    await _openCategory(tester, 'General');
    await tester.pumpAndSettle();
    expect(find.text('Unsaved changes'), findsNothing);
    await tester.tap(find.text('Advanced Network'));
    await tester.pumpAndSettle();
    expect(find.text('Unsaved changes'), findsOneWidget);
    expect(
      tester.widget<TextField>(_settingsTextField('MTU')).controller!.text,
      '1333',
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('language and theme never trigger the dirty save bar', (
    tester,
  ) async {
    final stores = await storesWith(tester, _FakeDiagnosticsApi(health: false));
    await pump(tester, stores, size: const Size(800, 1200));

    await _openCategory(tester, 'General');

    await _openAppSelect(tester, const ValueKey('settings-theme-select'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Dark').last);
    await tester.pump();
    await _waitFor(
      tester,
      () => find.byType(CircularProgressIndicator).evaluate().isEmpty,
    );

    expect(find.text('Unsaved changes'), findsNothing);
    expect(find.byKey(const Key('settings-save-button')), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Diagnostics URL running-daemon guard blocks and keeps stored', (
    tester,
  ) async {
    final snapshot = (await tester.runAsync(_loadFixtureSnapshot))!;
    final stores = await storesWith(
      tester,
      _FakeDiagnosticsApi(health: true, snapshot: snapshot),
    );
    await pump(tester, stores, size: const Size(800, 1200));
    await stores.statusStore.refresh();
    expect(stores.statusStore.daemonReachable, isTrue);
    final storedUrl = stores.settingsStore.settings.diagnosticsUrl;

    await tester.tap(find.text('Diagnostics & About'));
    await tester.pumpAndSettle();
    await tester.enterText(
      _settingsTextField('Diagnostics URL'),
      'http://127.0.0.1:39999/status',
    );
    await tester.pump();
    await _tapSave(tester);

    expect(
      find.text('Stop P2WLAN before changing the Diagnostics URL.'),
      findsOneWidget,
    );
    expect(stores.settingsStore.settings.diagnosticsUrl, storedUrl);
    expect(tester.takeException(), isNull);
  });

  testWidgets('validation: invalid control server is not silently accepted', (
    tester,
  ) async {
    final stores = await storesWith(tester, _FakeDiagnosticsApi(health: false));
    await pump(tester, stores, size: const Size(800, 1200));

    await tester.tap(find.text('Account & Connection'));
    await tester.pumpAndSettle();
    await tester.enterText(
      _settingsTextField('Control server'),
      'ftp://ctrl.example',
    );
    await tester.pump();
    await _tapSave(tester);
    await tester.pumpAndSettle();

    expect(find.textContaining('must use http or https'), findsOneWidget);
    expect(
      stores.settingsStore.settings.controlServer,
      isNot('ftp://ctrl.example'),
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('capability: no local node hides advanced category entirely', (
    tester,
  ) async {
    final stores = await storesWith(tester, _FakeDiagnosticsApi(health: false));
    // Remote-only device: can manage devices, but no local node / daemon.
    const caps = PlatformCapabilities(
      canControlLocalDaemon: false,
      canRequestElevation: false,
      canVerifyRoutes: false,
      canRepairRoutes: false,
      canOpenLocalLogs: false,
      canCreateSupportBundle: false,
      canUseSystemTray: false,
      canActAsLocalVpnNode: false,
      canManageRemoteDevices: true,
    );
    await pump(tester, stores, size: const Size(800, 1200), capabilities: caps);

    expect(find.text('General'), findsOneWidget);
    expect(find.text('Account & Connection'), findsOneWidget);
    expect(find.text('Advanced Network'), findsNothing);
    expect(find.text('Diagnostics & About'), findsOneWidget);
    expect(find.text('App'), findsNothing);
    for (final technical in [
      'Interface name',
      'MTU',
      'UDP bind',
      'Overlay CIDR',
      'Socket pool',
      'Relay candidates',
      'Diagnostics URL',
    ]) {
      expect(find.text(technical), findsNothing);
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets('no system tray hides the Application category', (tester) async {
    final stores = await storesWith(tester, _FakeDiagnosticsApi(health: false));
    const caps = PlatformCapabilities(
      canControlLocalDaemon: true,
      canRequestElevation: true,
      canVerifyRoutes: true,
      canRepairRoutes: true,
      canOpenLocalLogs: true,
      canCreateSupportBundle: true,
      canUseSystemTray: false,
      canActAsLocalVpnNode: true,
      canManageRemoteDevices: true,
    );
    await pump(tester, stores, size: const Size(800, 1200), capabilities: caps);

    expect(find.text('App'), findsNothing);
    expect(find.text('Close window behavior'), findsNothing);
    expect(find.text('Advanced Network'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('sign out is a bottom danger action, not a network field', (
    tester,
  ) async {
    var signedOut = false;
    final stores = await storesWith(tester, _FakeDiagnosticsApi(health: false));
    await pump(
      tester,
      stores,
      size: const Size(800, 1200),
      onLogout: () => signedOut = true,
    );

    await tester.tap(find.text('Account & Connection'));
    await tester.pumpAndSettle();
    // Sign out is present and tappable.
    expect(find.text('Sign out'), findsOneWidget);
    await tester.tap(find.text('Sign out'));
    await tester.pumpAndSettle();
    expect(signedOut, isFalse);
    await tester.tap(find.byKey(const Key('settings-confirm-sign-out')));
    await tester.pumpAndSettle();
    expect(signedOut, isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets('dark 390 settings renders without errors', (tester) async {
    final stores = await storesWith(tester, _FakeDiagnosticsApi(health: false));
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      _DesignSystemHost(
        dark: true,
        child: SettingsPage(
          settingsStore: stores.settingsStore,
          statusStore: stores.statusStore,
          capabilities: PlatformCapabilities.fromPlatform('macos'),
          onLogout: () {},
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(
      Theme.of(tester.element(find.byType(SettingsPage))).brightness,
      Brightness.dark,
    );
    expect(find.text('General'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('dark 1280 settings: general + advanced render cleanly', (
    tester,
  ) async {
    final stores = await storesWith(tester, _FakeDiagnosticsApi(health: false));
    await tester.binding.setSurfaceSize(const Size(1280, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      _DesignSystemHost(
        dark: true,
        child: SettingsPage(
          settingsStore: stores.settingsStore,
          statusStore: stores.statusStore,
          capabilities: PlatformCapabilities.fromPlatform('macos'),
          onLogout: () {},
        ),
      ),
    );
    await tester.pumpAndSettle();

    // Desktop rail + inline detail in dark mode.
    expect(find.text('General'), findsWidgets);
    expect(find.text('Device name'), findsOneWidget);
    await tester.tap(find.text('Advanced Network'));
    await tester.pumpAndSettle();
    expect(find.text('Interface name'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'advanced network has no offline switch and preserves credentials',
    (tester) async {
      final repo = InMemorySecureTokenRepository();
      final stores = (await tester.runAsync(
        () => _makeStores(
          api: _FakeDiagnosticsApi(health: false),
          tokenRepository: repo,
          authToken: 'existing-secret',
        ),
      ))!;
      addTearDown(stores.dispose);
      await pump(tester, stores, size: const Size(800, 2400));
      await tester.tap(find.text('Advanced Network'));
      await tester.pumpAndSettle();
      expect(find.text('Manual/offline mode'), findsNothing);
      expect(find.byType(Switch), findsNothing);
      await tester.enterText(_settingsTextField('MTU'), '1400');
      await tester.pump();
      await _tapSave(tester);
      await _waitFor(
        tester,
        () => find.byKey(const Key('settings-save-button')).evaluate().isEmpty,
      );
      expect(find.byKey(const Key('settings-save-button')), findsNothing);
      expect(stores.settingsStore.settings.mtu, 1400);
      final persisted = (await tester.runAsync(
        () async => jsonDecode(
          await File(stores.settingsStore.configPath!).readAsString(),
        ) as Map<String, dynamic>,
      ))!;
      expect(persisted['mtu'], 1400);
      expect(persisted['authToken'], isEmpty);
      expect(stores.settingsStore.settings.authToken, 'existing-secret');
      expect(await tester.runAsync(() => repo.read()), 'existing-secret');
      await _openCategory(tester, 'Account & Connection');
      expect(find.text('Securely saved'), findsOneWidget);
      expect(find.text('Manual mode, no credential needed'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'advanced network MTU changes still require a running daemon restart',
    (tester) async {
      final snapshot = (await tester.runAsync(_loadFixtureSnapshot))!;
      final stores = await storesWith(
        tester,
        _FakeDiagnosticsApi(health: true, snapshot: snapshot),
      );
      await pump(tester, stores, size: const Size(800, 2400));
      await stores.statusStore.refresh();
      await tester.tap(find.text('Advanced Network'));
      await tester.pumpAndSettle();
      await tester.enterText(_settingsTextField('MTU'), '1400');
      await tester.pump();
      await _tapSave(tester);
      await _waitFor(tester, () => stores.settingsStore.settings.mtu == 1400);
      await _waitFor(
        tester,
        () => find.text('P2WLAN restart required').evaluate().isNotEmpty,
      );
      expect(find.text('Restart and apply'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'validation: non-integer MTU is rejected rather than silently defaulted',
    (tester) async {
      final stores = await storesWith(
        tester,
        _FakeDiagnosticsApi(health: false),
      );
      await tester.runAsync(
        () => stores.settingsStore.updateSettings(
          stores.settingsStore.settings.copyWith(mtu: 1380),
        ),
      );
      await pump(tester, stores, size: const Size(800, 2400));

      await tester.tap(find.text('Advanced Network'));
      await tester.pumpAndSettle();
      await tester.enterText(_settingsTextField('MTU'), 'not-a-number');
      await tester.pump();
      await _tapSave(tester);
      await tester.pumpAndSettle();

      expect(
        find.text('Enter a whole number from 576 to 65535.'),
        findsOneWidget,
      );
      expect(stores.settingsStore.settings.mtu, 1380);
      expect(tester.takeException(), isNull);
    },
  );
}

/// Pumps the full shell (rail/sidebar/bottom-nav) with healthy diagnostics so
/// Settings can be exercised at real window widths.
///
/// When [capabilities] indicate a mobile platform (no local daemon control),
/// [debugDefaultTargetPlatformOverride] is set so the shell renders the mobile
/// bottom-nav layout. The override is reset before returning — the shell's
/// widget tree is already built with the correct platform, and subsequent
/// `find`/`tap` calls will still locate the mobile widgets that were built
/// during the pump. Tests that need to *re-pump* with a mobile platform
/// should set the override themselves.
///
/// When [textScale] > 1.0, wraps the shell in a [MediaQuery] with a linear
/// text scaler to exercise large-text accessibility at initial pump time, so
/// the platform override, capabilities, and navigation state are all
/// consistent — no re-pump is needed.
Future<_Stores> _pumpSettingsShell(
  WidgetTester tester,
  Size size, {
  PlatformCapabilities? capabilities,
  double textScale = 1.0,
  bool dark = false,
  VoidCallback? onReauthenticate,
}) async {
  // Reset the element tree so a previous pump's shell state (section /
  // selected category) does not leak into this new shell instance.
  await tester.pumpWidget(const SizedBox.shrink());
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.binding.setSurfaceSize(size);
  addTearDown(() => tester.binding.setSurfaceSize(null));

  final caps = capabilities ?? PlatformCapabilities.fromPlatform('macos');
  final isMobilePlatform = !caps.canUseSystemTray;
  if (isMobilePlatform) {
    // Infer android vs iOS from the size — android tests use 360 width,
    // iOS tests use 390 width. Both produce identical capabilities, so
    // the platform is inferred from the test's viewport size.
    debugDefaultTargetPlatformOverride = size.width < 375
        ? TargetPlatform.android
        : TargetPlatform.iOS;
  }

  final snapshot = (await tester.runAsync(_loadFixtureSnapshot))!;
  final clean = _mutateSnapshot(snapshot, _clearPeerErrors);
  final stores = (await tester.runAsync(
    () => _makeStores(api: _FakeDiagnosticsApi(health: true, snapshot: clean)),
  ))!;
  await stores.statusStore.refresh();
  Widget shell = P2WlanShell(
    settingsStore: stores.settingsStore,
    statusStore: stores.statusStore,
    capabilities: caps,
    onReauthenticate: onReauthenticate,
  );
  if (textScale != 1.0) {
    final unscaledShell = shell;
    shell = Builder(
      builder: (context) => MediaQuery(
        data: MediaQuery.of(context)
            .copyWith(textScaler: TextScaler.linear(textScale)),
        child: unscaledShell,
      ),
    );
  }
  await tester.pumpWidget(_DesignSystemHost(dark: dark, child: shell));
  await tester.pumpAndSettle();
  // Navigate to Settings (sidebar on expanded, rail on medium, bottom bar
  // on compact mobile).
  final sidebar = find.byKey(const ValueKey('sidebar-settings'));
  final rail = find.byKey(const ValueKey(P2WlanSection.settings));
  final bottom = find.descendant(
    of: find.byType(NavigationBar),
    matching: find.text('Settings'),
  );
  final target = sidebar.evaluate().isNotEmpty
      ? sidebar
      : rail.evaluate().isNotEmpty
      ? rail
      : bottom;
  expect(target, findsOneWidget);
  await tester.tap(target);
  await tester.pumpAndSettle();

  // Reset if we set it (mobile platforms). The framework's
  // _verifyInvariants asserts that foundation debug variables are unset
  // before it runs addTearDown callbacks.
  if (isMobilePlatform) {
    debugDefaultTargetPlatformOverride = null;
  }

  return stores;
}
