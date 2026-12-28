part of '../p15_widget_test.dart';

Widget _ui07Page(_Stores stores, String page, String platform) {
  final capabilities = PlatformCapabilities.fromPlatform(platform);
  return switch (page) {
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

Widget _ui07Host({
  required bool dark,
  required String platform,
  required double textScale,
  required Widget child,
  String language = 'en',
}) {
  final theme = switch (platform) {
    'windows' => AppTheme.lightThemeFor(language).copyWith(
      platform: TargetPlatform.windows,
      brightness: dark ? Brightness.dark : Brightness.light,
    ),
    'linux' => AppTheme.lightThemeFor(language).copyWith(
      platform: TargetPlatform.linux,
      brightness: dark ? Brightness.dark : Brightness.light,
    ),
    'android' => AppTheme.lightThemeFor(language).copyWith(
      platform: TargetPlatform.android,
      brightness: dark ? Brightness.dark : Brightness.light,
    ),
    _ => AppTheme.lightThemeFor(language).copyWith(
      platform: TargetPlatform.macOS,
      brightness: dark ? Brightness.dark : Brightness.light,
    ),
  };
  return MaterialApp(
    theme: theme,
    home: Builder(
      builder: (context) => MediaQuery(
        data: MediaQuery.of(context).copyWith(
          textScaler: TextScaler.linear(textScale),
          disableAnimations: true,
        ),
        child: AppStringsScope(
          strings: AppStrings.fromCode(language),
          child: ScaffoldMessenger(child: Scaffold(body: child)),
        ),
      ),
    ),
  );
}

void _registerUi07Tests() {
  testWidgets('desktop matrix covers min windows and common sizes', (
    tester,
  ) async {
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    tester.view.devicePixelRatio = 1;
    final stores = await _ui03Stores(tester);
    const cases = <(String, Size)>[
      ('windows', Size(700, 520)),
      ('macos', Size(680, 500)),
      ('linux', Size(680, 500)),
      ('macos', Size(800, 600)),
      ('macos', Size(1024, 768)),
      ('macos', Size(1280, 800)),
      ('macos', Size(1440, 900)),
    ];
    for (final (platform, size) in cases) {
      tester.view.physicalSize = size;
      for (final page in const [
        'dashboard',
        'devices',
        'settings',
        'diagnostics',
      ]) {
        await tester.pumpWidget(
          _ui07Host(
            dark: page == 'devices',
            platform: platform,
            textScale: 1,
            child: _ui07Page(stores, page, platform),
          ),
        );
        await tester.pumpAndSettle();
        expect(
          tester.takeException(),
          isNull,
          reason: '$page $platform ${size.width}x${size.height}',
        );
        if (page == 'devices') {
          expect(find.byKey(const Key('nodes-search-field')), findsOneWidget);
        }
      }
    }
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

  testWidgets('mobile and tablet matrix covers phones and tablets', (
    tester,
  ) async {
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    tester.view.devicePixelRatio = 1;
    final stores = await _ui03Stores(tester);
    const sizes = <Size>[
      Size(320, 640),
      Size(360, 800),
      Size(412, 915),
      Size(768, 1024),
      Size(1024, 768),
    ];
    for (final size in sizes) {
      tester.view.physicalSize = size;
      for (final page in const [
        'dashboard',
        'devices',
        'settings',
        'diagnostics',
      ]) {
        await tester.pumpWidget(
          _ui07Host(
            dark: page == 'settings',
            platform: 'android',
            textScale: 1,
            child: _ui07Page(stores, page, 'android'),
          ),
        );
        await tester.pumpAndSettle();
        expect(
          tester.takeException(),
          isNull,
          reason: '$page android ${size.width}x${size.height}',
        );
      }
    }
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

  testWidgets(
    'large text matrix 100 to 200 percent with long content stays usable',
    (tester) async {
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.reset);
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(390, 844);
      final stores = await _ui03Stores(tester, longContent: true);
      for (final scale in const [1.0, 1.25, 1.5, 2.0]) {
        for (final page in const [
          'dashboard',
          'devices',
          'settings',
          'diagnostics',
        ]) {
          await tester.pumpWidget(
            _ui07Host(
              dark: page == 'devices',
              platform: 'android',
              textScale: scale,
              child: _ui07Page(stores, page, 'android'),
            ),
          );
          await tester.pumpAndSettle();
          expect(
            tester.takeException(),
            isNull,
            reason: '$page at 390x844 scale $scale',
          );
          if (page == 'devices') {
            expect(find.textContaining('会议室演示用超长名称'), findsWidgets);
          }
        }
      }
    },
    variant: TargetPlatformVariant.only(TargetPlatform.macOS),
  );
}
