import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:p2wlan_flutter_client/app/app_strings.dart';
import 'package:p2wlan_flutter_client/app/app_theme.dart';
import 'package:p2wlan_flutter_client/core/capabilities/platform_capabilities.dart';
import 'package:p2wlan_flutter_client/features/settings/settings_page.dart';

import 'ui06b_screenshot_helper.dart';
import 'ui_c_review_helpers.dart';

class _DiagnosticsHost extends StatelessWidget {
  const _DiagnosticsHost({required this.stores, this.onLogout});

  final ReviewStores stores;
  final VoidCallback? onLogout;

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: stores.settingsStore,
      builder: (context, _) => MaterialApp(
        theme: AppTheme.lightTheme.copyWith(platform: TargetPlatform.macOS),
        home: AppStringsScope(
          strings: AppStrings.fromCode(
            stores.settingsStore.settings.languageCode,
          ),
          child: ScaffoldMessenger(
            child: Scaffold(
              body: SettingsPage(
                settingsStore: stores.settingsStore,
                statusStore: stores.statusStore,
                capabilities: PlatformCapabilities.fromPlatform('macos'),
                onLogout: onLogout,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _MatrixHost extends StatelessWidget {
  const _MatrixHost({
    required this.stores,
    required this.platform,
    required this.osName,
    required this.dark,
    required this.textScale,
  });

  final ReviewStores stores;
  final TargetPlatform platform;
  final String osName;
  final bool dark;
  final double textScale;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: AppTheme.lightThemeFor(
        stores.settingsStore.settings.languageCode,
        operatingSystem: osName,
      ).copyWith(platform: platform),
      darkTheme: AppTheme.darkThemeFor(
        stores.settingsStore.settings.languageCode,
        operatingSystem: osName,
      ).copyWith(platform: platform),
      themeMode: dark ? ThemeMode.dark : ThemeMode.light,
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context)
            .copyWith(textScaler: TextScaler.linear(textScale)),
        child: AppStringsScope(
          strings: AppStrings.fromCode(
            stores.settingsStore.settings.languageCode,
          ),
          child: child ?? const SizedBox.shrink(),
        ),
      ),
      home: ScaffoldMessenger(
        child: Scaffold(
          body: SettingsPage(
            settingsStore: stores.settingsStore,
            statusStore: stores.statusStore,
            capabilities: PlatformCapabilities.fromPlatform(osName),
            showHeader: osName != 'android',
          ),
        ),
      ),
    );
  }
}

Future<ReviewStores> _pumpSettings(
  WidgetTester tester, {
  required String language,
  VoidCallback? onLogout,
}) async {
  tester.view.physicalSize = const Size(1280, 1000);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final stores = await makeReviewStores(
    tester,
    api: ReviewDiagnosticsApi(health: false),
    language: language,
    authToken: 'existing-secret',
  );
  addTearDown(stores.dispose);
  await tester.pumpWidget(_DiagnosticsHost(stores: stores, onLogout: onLogout));
  await tester.pumpAndSettle();
  return stores;
}

Future<void> _openCategory(WidgetTester tester, String category) async {
  final rail = find.byKey(const Key('settings-category-rail'));
  final target = rail.evaluate().isNotEmpty
      ? find.byKey(ValueKey('settings-rail-$category'))
      : find.byKey(ValueKey('settings-category-card-$category'));
  await tester.ensureVisible(target);
  await tester.pumpAndSettle();
  await tester.tap(target);
  await tester.pumpAndSettle();
}

Future<void> _switchLanguage(
  WidgetTester tester,
  ReviewStores stores,
  String code,
) async {
  await tester.runAsync(() => stores.settingsStore.updateLanguageCode(code));
  await tester.pumpAndSettle();
}

Finder _inDialog(Finder matching) =>
    find.descendant(of: find.byType(AlertDialog), matching: matching);

void main() {
  setUpAll(prepareUi06bScreenshotFonts);

  testWidgets(
    'diagnostics copy updates immediately across all Chinese locales',
    (tester) async {
      final stores = await _pumpSettings(tester, language: 'en');
      await _openCategory(tester, 'developer');
      final en = AppStrings.fromCode('en');
      expect(find.text(en.clientLogFileLabel), findsOneWidget);
      expect(find.text(en.daemonLogFileLabel), findsOneWidget);

      await _switchLanguage(tester, stores, 'zh-Hans');
      final zh = AppStrings.fromCode('zh-Hans');
      final zhHant = AppStrings.fromCode('zh-Hant');
      expect(zh.clientLogFileLabel, '客户端启动日志');
      expect(zh.daemonLogFileLabel, '本地服务日志');
      expect(zh.recentDaemonLogs, '最近本地服务日志');
      expect(find.text(zh.clientLogFileLabel), findsOneWidget);
      expect(find.text(zh.daemonLogFileLabel), findsOneWidget);
      expect(find.text(en.clientLogFileLabel), findsNothing);
      expect(find.text(en.daemonLogFileLabel), findsNothing);

      await _switchLanguage(tester, stores, 'zh-Hant');
      expect(zhHant.clientLogFileLabel, '用戶端啟動日誌');
      expect(zhHant.daemonLogFileLabel, '本機服務日誌');
      expect(zhHant.recentDaemonLogs, '最近本機服務日誌');
      expect(find.text(zhHant.clientLogFileLabel), findsOneWidget);
      expect(find.text(zhHant.daemonLogFileLabel), findsOneWidget);
      expect(find.text(zh.clientLogFileLabel), findsNothing);
      expect(find.text(zh.daemonLogFileLabel), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('upload log confirmation dialog updates on language switch', (
    tester,
  ) async {
    final stores = await _pumpSettings(tester, language: 'en');
    await _openCategory(tester, 'developer');
    final en = AppStrings.fromCode('en');
    final zh = AppStrings.fromCode('zh-Hans');
    final zhHant = AppStrings.fromCode('zh-Hant');

    await tester.ensureVisible(
      find.byKey(const Key('settings-upload-current-session-logs')),
    );
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(const Key('settings-upload-current-session-logs')),
    );
    await tester.pumpAndSettle();
    expect(_inDialog(find.text(en.uploadLogsTitle)), findsOneWidget);
    expect(_inDialog(find.text(en.uploadLogsConfirm)), findsOneWidget);

    await _switchLanguage(tester, stores, 'zh-Hans');
    expect(_inDialog(find.text(zh.uploadLogsTitle)), findsOneWidget);
    expect(_inDialog(find.text(zh.uploadLogsBody)), findsOneWidget);
    expect(_inDialog(find.text(zh.uploadLogsConfirm)), findsOneWidget);
    expect(_inDialog(find.text(zh.cancel)), findsOneWidget);
    expect(_inDialog(find.text(en.uploadLogsTitle)), findsNothing);

    await _switchLanguage(tester, stores, 'zh-Hant');
    expect(_inDialog(find.text(zhHant.uploadLogsTitle)), findsOneWidget);
    expect(_inDialog(find.text(zhHant.uploadLogsBody)), findsOneWidget);
    expect(_inDialog(find.text(zhHant.uploadLogsConfirm)), findsOneWidget);
    expect(_inDialog(find.text(zhHant.cancel)), findsOneWidget);
    expect(_inDialog(find.text(zh.uploadLogsTitle)), findsNothing);

    await tester.tap(_inDialog(find.text(zhHant.cancel)));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('sign-out confirmation dialog updates on language switch', (
    tester,
  ) async {
    final stores = await _pumpSettings(tester, language: 'en', onLogout: () {});
    await _openCategory(tester, 'accountNetwork');
    final zhHant = AppStrings.fromCode('zh-Hant');
    await tester.tap(find.byKey(const Key('settings-sign-out')));
    await tester.pumpAndSettle();
    const enImpact =
        'This removes the saved sign-in on this device. Unsaved settings will be lost.';
    const hantImpact = '將清除此裝置儲存的登入憑證，未儲存的設定也會遺失。';
    expect(_inDialog(find.text(enImpact)), findsOneWidget);

    await _switchLanguage(tester, stores, 'zh-Hant');
    expect(_inDialog(find.text(hantImpact)), findsOneWidget);
    expect(_inDialog(find.text(zhHant.cancel)), findsOneWidget);
    expect(_inDialog(find.text(enImpact)), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'diagnostics copy fits light/dark, minimum 200% text, narrow and mobile',
    (tester) async {
      final configs =
          <(Size, String, TargetPlatform, String, bool, double, String)>[
            (
              const Size(1080, 752),
              'macos',
              TargetPlatform.macOS,
              'zh-Hans',
              false,
              1,
              'standard light zh-Hans',
            ),
            (
              const Size(1080, 752),
              'macos',
              TargetPlatform.macOS,
              'zh-Hant',
              true,
              1,
              'standard dark zh-Hant',
            ),
            (
              const Size(866, 575),
              'macos',
              TargetPlatform.macOS,
              'en',
              false,
              1,
              'narrow light en',
            ),
            (
              const Size(866, 575),
              'macos',
              TargetPlatform.macOS,
              'zh-Hans',
              true,
              1,
              'narrow dark zh-Hans',
            ),
            (
              const Size(680, 500),
              'macos',
              TargetPlatform.macOS,
              'zh-Hans',
              false,
              2,
              'minimum light zh-Hans 200%',
            ),
            (
              const Size(680, 500),
              'macos',
              TargetPlatform.macOS,
              'zh-Hant',
              true,
              2,
              'minimum dark zh-Hant 200%',
            ),
            (
              const Size(680, 500),
              'macos',
              TargetPlatform.macOS,
              'en',
              false,
              2,
              'minimum light en 200%',
            ),
            (
              const Size(390, 844),
              'android',
              TargetPlatform.android,
              'zh-Hans',
              false,
              1,
              'mobile light zh-Hans',
            ),
            (
              const Size(390, 844),
              'android',
              TargetPlatform.android,
              'zh-Hant',
              true,
              1,
              'mobile dark zh-Hant',
            ),
            (
              const Size(390, 844),
              'android',
              TargetPlatform.android,
              'en',
              false,
              1,
              'mobile light en',
            ),
          ];
      for (final config in configs) {
        final (size, osName, platform, language, dark, scale, label) = config;
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1;
        final stores = await makeReviewStores(
          tester,
          api: ReviewDiagnosticsApi(health: false),
          language: language,
          authToken: 'existing-secret',
        );
        await tester.pumpWidget(
          _MatrixHost(
            stores: stores,
            platform: platform,
            osName: osName,
            dark: dark,
            textScale: scale,
          ),
        );
        await tester.pumpAndSettle();
        await _openCategory(tester, 'developer');
        final strings = AppStrings.fromCode(language);
        final clientLog = find.text(strings.clientLogFileLabel);
        expect(clientLog, findsOneWidget, reason: label);
        await tester.ensureVisible(clientLog);
        await tester.pumpAndSettle();
        expect(
          find.text(strings.daemonLogFileLabel),
          findsOneWidget,
          reason: label,
        );
        expect(tester.takeException(), isNull, reason: label);
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
        stores.dispose();
      }
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    },
  );
}
