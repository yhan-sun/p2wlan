import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:p2wlan_flutter_client/app/app_strings.dart';
import 'package:p2wlan_flutter_client/app/app_theme.dart';
import 'package:p2wlan_flutter_client/core/update/update_models.dart';
import 'package:p2wlan_flutter_client/features/update/update_banner.dart';

void main() {
  testWidgets('update actions stay within a narrow, large-text window', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 760);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    var opened = 0;
    var dismissed = 0;
    final strings = AppStrings.fromCode('en');
    final version = ClientReleaseVersion.tryParseTag('v12.34.567')!;
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.lightTheme.copyWith(platform: TargetPlatform.android),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: const TextScaler.linear(3)),
          child: child!,
        ),
        home: AppStringsScope(
          strings: strings,
          child: Scaffold(
            body: Align(
              alignment: Alignment.topCenter,
              child: UpdateBanner(
                result: UpdateCheckResult(
                  status: UpdateCheckStatus.updateAvailable,
                  currentAppVersion: '1.2.345',
                  update: UpdateInfo(
                    version: version,
                    releaseUrl: Uri.parse('https://example.com/release'),
                  ),
                ),
                onOpen: () => opened++,
                onDismiss: () => dismissed++,
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    final open = find.byKey(const Key('automatic-update-open-button'));
    final close = find.byKey(const Key('automatic-update-dismiss-button'));
    for (final action in [open, close]) {
      final rect = tester.getRect(action);
      expect(rect.height, greaterThanOrEqualTo(44));
      expect(rect.left, greaterThanOrEqualTo(0));
      expect(rect.right, lessThanOrEqualTo(320));
    }
    expect(tester.getRect(open).overlaps(tester.getRect(close)), isFalse);
    expect(find.textContaining(version.tag), findsOneWidget);
    await tester.tap(open);
    await tester.tap(close);
    expect((opened, dismissed), (1, 1));
  });
  testWidgets(
    'update actions remain reachable at 680x500 with 200 percent text',
    (tester) async {
      tester.view.physicalSize = const Size(680, 500);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      var opened = 0;
      var dismissed = 0;
      final strings = AppStrings.fromCode('zh-Hans');
      final version = ClientReleaseVersion.tryParseTag('v1.0.6')!;
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.lightTheme.copyWith(platform: TargetPlatform.macOS),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: const TextScaler.linear(2)),
            child: child!,
          ),
          home: AppStringsScope(
            strings: strings,
            child: Scaffold(
              body: Align(
                alignment: Alignment.topCenter,
                child: UpdateBanner(
                  result: UpdateCheckResult(
                    status: UpdateCheckStatus.updateAvailable,
                    currentAppVersion: '1.0.5',
                    update: UpdateInfo(
                      version: version,
                      releaseUrl: Uri.parse('https://example.com/release'),
                      name: '修复网络路径观测与界面细节',
                    ),
                  ),
                  onOpen: () => opened++,
                  onDismiss: () => dismissed++,
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      final banner = find.byKey(const Key('automatic-update-banner'));
      final open = find.byKey(const Key('automatic-update-open-button'));
      final close = find.byKey(const Key('automatic-update-dismiss-button'));
      expect(open, findsOneWidget);
      expect(close, findsOneWidget);
      for (final action in [open, close]) {
        final rect = tester.getRect(action);
        expect(rect.left, greaterThanOrEqualTo(0));
        expect(rect.right, lessThanOrEqualTo(680));
        expect(rect.top, greaterThanOrEqualTo(0));
        expect(rect.bottom, lessThanOrEqualTo(500));
        expect(rect.height, greaterThanOrEqualTo(44));
      }
      // Only the release notes scroll when scaled text is taller than the cap.
      expect(
        find.descendant(
          of: banner,
          matching: find.byType(SingleChildScrollView),
        ),
        findsOneWidget,
      );
      await tester.tap(open);
      await tester.tap(close);
      expect((opened, dismissed), (1, 1));
    },
  );
}
