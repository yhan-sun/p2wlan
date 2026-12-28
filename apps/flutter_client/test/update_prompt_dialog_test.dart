import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:p2wlan_flutter_client/app/app_localization.dart';
import 'package:p2wlan_flutter_client/app/app_strings.dart';
import 'package:p2wlan_flutter_client/core/update/update_models.dart';
import 'package:p2wlan_flutter_client/features/update/update_prompt.dart';

UpdateCheckResult _result() => UpdateCheckResult(
  status: UpdateCheckStatus.updateAvailable,
  currentAppVersion: '1.0.5',
  currentVersion: ClientReleaseVersion.tryParseAppVersion('1.0.5'),
  update: UpdateInfo(
    version: ClientReleaseVersion.tryParseTag('v1.0.6')!,
    releaseUrl: Uri.parse(
      'https://github.com/yhan-sun/p2wlan/releases/tag/v1.0.6',
    ),
    name: '版本说明',
    publishedAt: DateTime.utc(2026, 12, 20, 8),
  ),
);

Widget _host(String language, Widget child, {double textScale = 1}) =>
    MaterialApp(
      locale: appLocaleForLanguageCode(language),
      supportedLocales: appSupportedLocales,
      localizationsDelegates: appLocalizationsDelegates,
      builder: (context, navigator) => MediaQuery(
        data: MediaQuery.of(context)
            .copyWith(textScaler: TextScaler.linear(textScale)),
        child: AppStringsScope(
          strings: AppStrings.fromCode(language),
          child: navigator ?? const SizedBox.shrink(),
        ),
      ),
      home: Scaffold(body: child),
    );

void main() {
  testWidgets('update prompt renders only real release fields and dismisses', (
    tester,
  ) async {
    var opened = 0;
    await tester.pumpWidget(
      _host(
        'zh-Hans',
        Builder(
          builder: (context) => Center(
            child: FilledButton(
              onPressed: () => showUpdatePromptDialog(
                context,
                result: _result(),
                onOpen: () => opened++,
              ),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsOneWidget);
    expect(find.text('发现新版本'), findsOneWidget);
    expect(find.text('P2WLAN 1.0.6 · 版本说明'), findsOneWidget);
    expect(find.textContaining('当前版本：1.0.5'), findsOneWidget);
    expect(find.textContaining('最新版本：v1.0.6'), findsOneWidget);
    expect(find.textContaining('2026-12-20'), findsOneWidget);
    expect(
      find.text('https://github.com/yhan-sun/p2wlan/releases/tag/v1.0.6'),
      findsOneWidget,
    );
    expect(find.text('稍后'), findsOneWidget);
    expect(find.text('查看更新'), findsOneWidget);
    await tester.tap(find.byKey(const Key('update-prompt-dismiss')));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
    expect(opened, 0);
  });

  testWidgets('update prompt open action launches exactly once', (
    tester,
  ) async {
    var opened = 0;
    await tester.pumpWidget(
      _host(
        'en',
        Builder(
          builder: (context) => Center(
            child: FilledButton(
              onPressed: () => showUpdatePromptDialog(
                context,
                result: _result(),
                onOpen: () => opened++,
              ),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(find.text('New version available'), findsOneWidget);
    expect(find.text('View update'), findsOneWidget);
    await tester.tap(find.byKey(const Key('update-prompt-open')));
    await tester.pumpAndSettle();
    expect(opened, 1);
    expect(find.byType(AlertDialog), findsNothing);
  });

  testWidgets('update prompt fits narrow 200% in five languages', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    for (final language in ['zh-Hans', 'en', 'zh-Hant', 'ja', 'ko']) {
      await tester.pumpWidget(
        _host(
          language,
          Builder(
            builder: (context) => Center(
              child: FilledButton(
                onPressed: () => showUpdatePromptDialog(
                  context,
                  result: _result(),
                  onOpen: () {},
                ),
                child: const Text('open'),
              ),
            ),
          ),
          textScale: 2,
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull, reason: language);
      final confirm = find.byKey(const Key('update-prompt-open'));
      expect(confirm, findsOneWidget, reason: language);
      expect(
        tester.getRect(confirm).bottom,
        lessThanOrEqualTo(640),
        reason: language,
      );
      await tester.tap(find.byKey(const Key('update-prompt-close')));
      await tester.pumpAndSettle();
    }
  });
}
