part of '../p15_widget_test.dart';

Future<void> _pressChord(
  WidgetTester tester,
  LogicalKeyboardKey modifier,
  LogicalKeyboardKey key,
) async {
  await tester.sendKeyDownEvent(modifier);
  await tester.sendKeyEvent(key);
  await tester.sendKeyUpEvent(modifier);
  await tester.pumpAndSettle();
}

Future<_Stores> _ui03Stores(
  WidgetTester tester, {
  bool longContent = false,
  bool health = true,
}) async {
  final base = (await tester.runAsync(_loadFixtureSnapshot))!;
  DiagnosticsSnapshot snapshot = base;
  if (longContent) {
    final raw = jsonDecode(jsonEncode(base.raw)) as Map<String, dynamic>;
    final peers = raw['peers'] as List<dynamic>;
    if (peers.isNotEmpty) {
      final first = peers.first as Map<String, dynamic>;
      first['device_name'] = '会议室演示用超长名称的便携工作站-研发网络-2026-12-24-english-suffix';
      first['virtual_ip'] = 'fd00:1234:5678:9abc:def0:1234:5678:9abc';
    }
    snapshot = DiagnosticsSnapshot.fromJson(raw);
  }
  final stores = (await tester.runAsync(
    () => _makeStores(
      api: _FakeDiagnosticsApi(health: health, snapshot: snapshot),
    ),
  ))!;
  addTearDown(stores.dispose);
  await tester.runAsync(stores.statusStore.refresh);
  return stores;
}

Widget _ui03Page(_Stores stores, String name) {
  final capabilities = PlatformCapabilities.fromPlatform('macos');
  return switch (name) {
    'dashboard' => DashboardPage(
      settingsStore: stores.settingsStore,
      statusStore: stores.statusStore,
      capabilities: capabilities,
    ),
    'devices' => NodesPage(
      settingsStore: stores.settingsStore,
      statusStore: stores.statusStore,
      controlApi: _FakeControlApi(),
      capabilities: capabilities,
    ),
    'settings' => SettingsPage(
      settingsStore: stores.settingsStore,
      statusStore: stores.statusStore,
      capabilities: capabilities,
      onLogout: () {},
    ),
    _ => DiagnosticsPage(
      statusStore: stores.statusStore,
      capabilities: capabilities,
      permissionCheck: _noopPermissionCheck,
      logPreviewLoader: _noopLogPreviewLoader,
    ),
  };
}

void _registerUi03Tests() {
  test('font fallbacks follow locale and HarmonyOS has an explicit branch', () {
    final hans = AppTokens.fontFamilyFallbackFor('zh-Hans');
    final hant = AppTokens.fontFamilyFallbackFor('zh-Hant');
    final ja = AppTokens.fontFamilyFallbackFor('ja');
    final ko = AppTokens.fontFamilyFallbackFor('ko');
    final en = AppTokens.fontFamilyFallbackFor('en');
    expect(hans.first, 'Microsoft YaHei UI');
    expect(hant.first, 'Microsoft JhengHei UI');
    expect(ja.first, 'Yu Gothic UI');
    expect(ko.first, 'Malgun Gothic');
    expect(ja.indexOf('Microsoft YaHei UI'), greaterThan(0));
    expect(ko.indexOf('Microsoft YaHei UI'), greaterThan(0));
    expect(en, AppTokens.fontFamilyFallback);
    expect(
      AppTokens.primaryFontFamilyFor(
        TargetPlatform.android,
        operatingSystem: 'ohos',
      ),
      'HarmonyOS Sans',
    );
    expect(AppTokens.primaryFontFamilyFor(TargetPlatform.macOS), 'SF Pro Text');
    expect(AppTokens.primaryFontFamilyFor(TargetPlatform.windows), 'Segoe UI');
  });

  testWidgets('theme carries the locale fallback order into typography', (
    tester,
  ) async {
    final ja = AppTheme.lightThemeFor('ja');
    final en = AppTheme.lightThemeFor('en');
    final jaFallback = ja.textTheme.bodyMedium?.fontFamilyFallback ?? const [];
    expect(jaFallback.first, 'Yu Gothic UI');
    expect(en.textTheme.bodyMedium?.fontFamilyFallback, isNotNull);
    final ohos = AppTheme.darkThemeFor('zh-Hans', operatingSystem: 'ohos');
    expect(ohos.textTheme.bodyMedium?.fontFamily, 'HarmonyOS Sans');
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

  for (final size in const [Size(680, 500), Size(700, 520)]) {
    for (final scale in const [1.0, 2.0]) {
      testWidgets(
        'minimum window ${size.width.toInt()}x${size.height.toInt()} at ${(scale * 100).toInt()}% renders key pages',
        (tester) async {
          tester.view.physicalSize = size;
          tester.view.devicePixelRatio = 1;
          addTearDown(tester.view.resetPhysicalSize);
          addTearDown(tester.view.resetDevicePixelRatio);
          final stores = await _ui03Stores(tester);
          for (final page in const [
            'dashboard',
            'devices',
            'settings',
            'diagnostics',
          ]) {
            await tester.pumpWidget(
              _DesignSystemHost(
                dark: page == 'devices',
                child: MediaQuery(
                  data: MediaQueryData(textScaler: TextScaler.linear(scale)),
                  child: _ui03Page(stores, page),
                ),
              ),
            );
            await tester.pumpAndSettle();
            expect(
              tester.takeException(),
              isNull,
              reason: '$page at ${size.width}x${size.height} scale $scale',
            );
            // Key controls must still be mounted and reachable in the tree.
            if (page == 'devices') {
              expect(
                find.byKey(const Key('nodes-search-field')),
                findsOneWidget,
              );
            }
            if (page == 'diagnostics') {
              expect(find.byType(DiagnosticsPage), findsOneWidget);
            }
            if (page == 'settings') {
              expect(find.byType(SettingsPage), findsOneWidget);
            }
            if (page == 'dashboard') {
              expect(find.byType(DashboardPage), findsOneWidget);
            }
          }
        },
      );
    }
  }

  testWidgets('long device name and IPv6 keep full value accessible and wrap', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1024, 768);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final stores = await _ui03Stores(tester, longContent: true);
    await tester.pumpWidget(
      _DesignSystemHost(dark: false, child: _ui03Page(stores, 'devices')),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    final longName = find.textContaining('会议室演示用超长名称');
    expect(longName, findsWidgets);
    expect(tester.takeException(), isNull);
    const ip = 'fd00:1234:5678:9abc:def0:1234:5678:9abc';
    final ipText = find.text(ip);
    expect(ipText, findsWidgets);
    // The full value is available through the tooltip even when the cell
    // has to wrap or truncate at a large text scale.
    expect(find.byTooltip(ip), findsWidgets);
    final paragraph = tester.renderObject<RenderParagraph>(ipText.first);
    expect(paragraph.maxLines, greaterThan(1));
    expect(tester.takeException(), isNull);
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

  testWidgets(
    'local copy control keeps 14px glyph with a larger focusable target',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final stores = await _ui03Stores(tester);
      await tester.pumpWidget(
        _DesignSystemHost(dark: false, child: _ui03Page(stores, 'devices')),
      );
      await tester.pumpAndSettle();
      final copy = find.byKey(const Key('node-local-copy-ip'));
      expect(copy, findsOneWidget);
      expect(tester.getSize(copy), const Size(32, 32));
      final icon = tester.widget<DesktopIcon>(
        find.descendant(of: copy, matching: find.byType(DesktopIcon)),
      );
      expect(icon.size, 14);
      final button = tester.widget<IconButton>(copy);
      expect(button.tooltip, isNotEmpty);
      expect(find.byTooltip(button.tooltip!), findsWidgets);
      final focusedSide = button.style?.side?.resolve({WidgetState.focused});
      expect(focusedSide?.width, 1.5);
      expect(tester.takeException(), isNull);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.macOS),
  );

  testWidgets('status badge wraps key states and keeps compact summaries', (
    tester,
  ) async {
    const longLabel = '探测中 · 等待直连验证的超长状态文本 abcdefghijklmnopqrstuvwxyz';
    await tester.pumpWidget(
      _DesignSystemHost(
        dark: false,
        child: MediaQuery(
          data: const MediaQueryData(textScaler: TextScaler.linear(2)),
          child: const Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              StatusBadge(label: longLabel, tone: StatusTone.warn),
              StatusBadge(
                label: longLabel,
                tone: StatusTone.good,
                compact: true,
              ),
            ],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    final badges = tester.widgetList<StatusBadge>(find.byType(StatusBadge));
    expect(badges.length, 2);
    final texts = tester
        .widgetList<Text>(
          find.descendant(
            of: find.byType(StatusBadge),
            matching: find.byType(Text),
          ),
        )
        .toList();
    expect(texts[0].maxLines, isNull);
    expect(texts[1].maxLines, 1);
    final handle = tester.ensureSemantics();
    try {
      expect(find.bySemanticsLabel(longLabel), findsNWidgets(2));
    } finally {
      handle.dispose();
    }
    final wrapped = tester.getSize(find.byType(StatusBadge).first);
    final compact = tester.getSize(find.byType(StatusBadge).last);
    expect(wrapped.height, greaterThanOrEqualTo(compact.height));
    expect(tester.takeException(), isNull);
  });

  testWidgets('desktop shortcut chords do not fire while typing in a field', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final stores = await _ui03Stores(tester);
    await tester.pumpWidget(
      _DesignSystemHost(
        dark: false,
        child: P2WlanShell(
          settingsStore: stores.settingsStore,
          statusStore: stores.statusStore,
          capabilities: PlatformCapabilities.fromPlatform('macos'),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await _pressChord(
      tester,
      LogicalKeyboardKey.metaLeft,
      LogicalKeyboardKey.digit2,
    );
    expect(find.byKey(const Key('nodes-search-field')), findsOneWidget);
    final field = find.byKey(const Key('nodes-search-field'));
    await tester.tap(field);
    await tester.pump();
    await tester.enterText(field, '12rdf5');
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('nodes-search-field')), findsOneWidget);
    expect(find.text('12rdf5'), findsOneWidget);
    // The deliberate global chord still navigates from a focused field.
    await _pressChord(
      tester,
      LogicalKeyboardKey.metaLeft,
      LogicalKeyboardKey.digit1,
    );
    expect(find.byKey(const Key('nodes-search-field')), findsNothing);
    expect(find.byType(DashboardPage), findsOneWidget);
    expect(tester.takeException(), isNull);
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

  testWidgets(
    'typing inside a settings draft does not trigger navigation or refresh',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final stores = await _ui03Stores(tester);
      await tester.pumpWidget(
        _DesignSystemHost(
          dark: false,
          child: P2WlanShell(
            settingsStore: stores.settingsStore,
            statusStore: stores.statusStore,
            capabilities: PlatformCapabilities.fromPlatform('macos'),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await _pressChord(
        tester,
        LogicalKeyboardKey.metaLeft,
        LogicalKeyboardKey.digit4,
      );
      expect(find.byType(SettingsPage), findsOneWidget);
      final deviceField = _settingsTextField('Device name');
      await tester.enterText(deviceField, '1rd-not-a-shortcut');
      await tester.pumpAndSettle();
      expect(find.byType(SettingsPage), findsOneWidget);
      expect(find.text('Unsaved changes'), findsOneWidget);
      // Pressing the navigation chord while dirty opens the discard guard,
      // and the dialog owns the keyboard until it is resolved.
      await _pressChord(
        tester,
        LogicalKeyboardKey.metaLeft,
        LogicalKeyboardKey.digit1,
      );
      expect(find.text('Discard changes'), findsOneWidget);
      await _pressChord(
        tester,
        LogicalKeyboardKey.metaLeft,
        LogicalKeyboardKey.digit2,
      );
      expect(find.text('Discard changes'), findsOneWidget);
      expect(find.byType(SettingsPage), findsOneWidget);
      await tester.tap(find.text('Continue editing'));
      await tester.pumpAndSettle();
      expect(find.text('Discard changes'), findsNothing);
      expect(find.byType(SettingsPage), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.macOS),
  );

  testWidgets('icon-only controls on key pages expose accessible names', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1280, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final stores = await _ui03Stores(tester);
    for (final page in const [
      'dashboard',
      'devices',
      'settings',
      'diagnostics',
    ]) {
      await tester.pumpWidget(
        _DesignSystemHost(dark: false, child: _ui03Page(stores, page)),
      );
      await tester.pumpAndSettle();
      final elements = find.byType(IconButton).evaluate().toList();
      for (final element in elements) {
        final widget = element.widget as IconButton;
        final tooltip = widget.tooltip?.trim() ?? '';
        if (tooltip.isNotEmpty) continue;
        final node = tester.getSemantics(
          find.byElementPredicate((candidate) => identical(candidate, element)),
        );
        final label = node.label.trim();
        expect(
          label,
          isNotEmpty,
          reason:
              '$page has an unlabeled IconButton at ${element.debugGetCreatorChain(2)}',
        );
      }
      expect(tester.takeException(), isNull, reason: page);
    }
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

  test('chart, copy and motion durations use shared tokens', () {
    expect(AppTokens.durationCopyFeedback, const Duration(milliseconds: 1600));
    expect(AppTokens.durationChartWindow, const Duration(milliseconds: 260));
    expect(
      AppTokens.durationChartSampleReveal,
      const Duration(milliseconds: 134),
    );
    for (final file in [
      'lib/features/dashboard/dashboard/activity.dart',
      'lib/features/nodes/nodes/speed_test_chart_plot.dart',
      'lib/features/dashboard/dashboard/desktop_overview.dart',
      'lib/features/dashboard/dashboard/actions.dart',
      'lib/features/rooms/rooms_page.dart',
    ]) {
      expect(
        File(file).readAsStringSync(),
        contains('disableAnimationsOf'),
        reason: '$file must honor reduced motion',
      );
    }
    for (final (file, literal) in [
      (
        'lib/features/dashboard/dashboard/activity.dart',
        'Duration(milliseconds: 260)',
      ),
      (
        'lib/features/nodes/nodes/speed_test_chart_plot.dart',
        'Duration(milliseconds: 134)',
      ),
      (
        'lib/features/dashboard/dashboard/hero.dart',
        'Duration(milliseconds: 1600)',
      ),
      (
        'lib/features/nodes/nodes/peer_actions.dart',
        'Duration(milliseconds: 1400)',
      ),
      (
        'lib/features/dashboard/dashboard/desktop_overview.dart',
        'Duration(milliseconds: 650)',
      ),
    ]) {
      final source = File(file).readAsStringSync();
      expect(
        source.contains(literal),
        isFalse,
        reason: '$file must use AppTokens durations instead of $literal',
      );
      expect(source, contains('AppTokens.duration'));
    }
  });

  testWidgets(
    'Windows caption bar exposes a 48px drag surface from the window top',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final stores = await _ui03Stores(tester);
      await tester.pumpWidget(
        _DesignSystemHost(
          dark: false,
          child: P2WlanShell(
            settingsStore: stores.settingsStore,
            statusStore: stores.statusStore,
            capabilities: PlatformCapabilities.fromPlatform('windows'),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final top = find.byKey(const Key('desktop-windows-drag-top'));
      final sidebar = find.byKey(const Key('desktop-windows-drag-sidebar'));
      expect(top, findsOneWidget);
      expect(sidebar, findsOneWidget);
      final topRect = tester.getRect(top);
      final sideRect = tester.getRect(sidebar);
      expect(topRect.top, 0);
      expect(topRect.height, AppTokens.desktopToolbarHeight);
      expect(sideRect.top, 0);
      expect(sideRect.height, AppTokens.desktopToolbarHeight);
      expect(topRect.left, closeTo(sideRect.right + 1, 2));
      expect(topRect.width, greaterThan(600));
      expect(tester.takeException(), isNull);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.macOS),
  );

  testWidgets('font specimen renders each locale with its ordered fallback', (
    tester,
  ) async {
    const samples = {
      'zh-Hans': '简体中文 设备与连接 10:24',
      'zh-Hant': '繁體中文 裝置與連線 10:24',
      'ja': '日本語 デバイスと接続 10:24',
      'ko': '한국어 장치 및 연결 10:24',
      'en': 'Devices and connections 10:24',
    };
    for (final entry in samples.entries) {
      final theme = AppTheme.lightThemeFor(entry.key);
      await tester.pumpWidget(
        MaterialApp(
          theme: theme,
          home: AppStringsScope(
            strings: AppStrings.fromCode(entry.key),
            child: Scaffold(
              body: Center(
                child: Text(
                  entry.value,
                  key: ValueKey('specimen-${entry.key}'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      expect(find.byKey(ValueKey('specimen-${entry.key}')), findsOneWidget);
      expect(tester.takeException(), isNull, reason: entry.key);
    }
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

  testWidgets('reduce motion applies immediately when the setting changes', (
    tester,
  ) async {
    Widget host({required bool reduce}) => Directionality(
      textDirection: TextDirection.ltr,
      child: MediaQuery(
        data: MediaQueryData(disableAnimations: reduce),
        child: const Align(
          alignment: Alignment.topLeft,
          child: AppEntrance(
            identity: 'page',
            child: SizedBox(width: 40, height: 20, child: Text('page')),
          ),
        ),
      ),
    );
    await tester.pumpWidget(host(reduce: false));
    await tester.pump(const Duration(milliseconds: 16));
    expect(find.text('page'), findsOneWidget);
    await tester.pumpWidget(host(reduce: true));
    await tester.pump();
    expect(tester.takeException(), isNull);
    final opacity = tester.widget<Opacity>(
      find.descendant(
        of: find.byType(AppEntrance),
        matching: find.byType(Opacity),
      ),
    );
    expect(opacity.opacity, 1.0);
    final transform = tester.widget<Transform>(
      find.descendant(
        of: find.byType(AppEntrance),
        matching: find.byType(Transform),
      ),
    );
    expect(transform.transform.storage[13], 0.0);
    final context = tester.element(find.text('page'));
    expect(AppMotion.durationOf(context), Duration.zero);
    expect(AppMotion.feedbackDurationOf(context), Duration.zero);
    expect(AppMotion.navigationDurationOf(context), Duration.zero);
    expect(AppMotion.dismissDurationOf(context), Duration.zero);
    expect(AppMotion.dialogStyleOf(context), AnimationStyle.noAnimation);
    expect(AppMotion.menuStyleOf(context), AnimationStyle.noAnimation);
    expect(AppMotion.expansionStyleOf(context).duration, Duration.zero);
  });

  testWidgets(
    'Windows top drag surface remains available on Settings category detail at compact width and 200% text',
    (tester) async {
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final stores = await _ui03Stores(tester);
      for (final (size, textScale, ratio) in [
        (const Size(700, 520), 1.0, 1.0),
        (const Size(700, 520), 1.0, 1.25),
        (const Size(700, 520), 1.0, 1.5),
        (const Size(700, 520), 1.0, 2.0),
        (const Size(1280, 800), 2.0, 1.0),
      ]) {
        tester.view.physicalSize = Size(
          size.width * ratio,
          size.height * ratio,
        );
        tester.view.devicePixelRatio = ratio;
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpWidget(
          _DesignSystemHost(
            dark: false,
            child: MediaQuery(
              data: MediaQueryData(textScaler: TextScaler.linear(textScale)),
              child: P2WlanShell(
                settingsStore: stores.settingsStore,
                statusStore: stores.statusStore,
                capabilities: PlatformCapabilities.fromPlatform('windows'),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final shellDrag = find.byKey(const Key('desktop-windows-drag-top'));
        expect(shellDrag, findsOneWidget);
        final shellDragRect = tester.getRect(shellDrag);
        final heading = find.byKey(const Key('desktop-page-heading'));
        expect(heading, findsOneWidget);
        expect(
          tester.getRect(heading).top,
          greaterThanOrEqualTo(shellDragRect.bottom),
        );
        final refresh = find.byKey(const Key('shell-refresh'));
        expect(refresh, findsOneWidget);
        expect(
          tester.getRect(refresh).top,
          greaterThanOrEqualTo(shellDragRect.bottom),
        );
        await _pressChord(
          tester,
          LogicalKeyboardKey.metaLeft,
          LogicalKeyboardKey.digit4,
        );
        expect(find.byType(SettingsPage), findsOneWidget);
        expect(
          find.byKey(const Key('desktop-windows-drag-top')),
          findsOneWidget,
        );
        final card = find.byKey(
          const ValueKey('settings-category-card-general'),
        );
        expect(card, findsOneWidget);
        await tester.tap(card);
        await tester.pumpAndSettle();
        final drag = find.byKey(const Key('desktop-windows-drag-top'));
        expect(
          drag,
          findsOneWidget,
          reason:
              'Settings detail at $size/$textScale/$ratio hides the Windows top drag surface',
        );
        final rect = tester.getRect(drag);
        expect(rect.top, 0);
        expect(rect.height, AppTokens.desktopToolbarHeight);
        expect(rect.width, greaterThan(600));
        expect(tester.takeException(), isNull);
      }
    },
    variant: TargetPlatformVariant.only(TargetPlatform.macOS),
  );
}
