import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:p2wlan_flutter_client/app/app_strings.dart';
import 'package:p2wlan_flutter_client/app/app_theme.dart';
import 'package:p2wlan_flutter_client/app/navigation.dart';
import 'package:p2wlan_flutter_client/core/api/diagnostics_api.dart';
import 'package:p2wlan_flutter_client/core/capabilities/platform_capabilities.dart';
import 'package:p2wlan_flutter_client/core/security/secure_token_repository.dart';
import 'package:p2wlan_flutter_client/core/state/settings_store.dart';
import 'package:p2wlan_flutter_client/core/state/status_store.dart';
import 'package:p2wlan_flutter_client/features/dashboard/dashboard_page.dart';
import 'package:p2wlan_flutter_client/features/diagnostics/diagnostics_page.dart';
import 'package:p2wlan_flutter_client/features/nodes/nodes_page.dart';
import 'package:p2wlan_flutter_client/shared/widgets/app_back_button.dart';
import 'package:p2wlan_flutter_client/shared/widgets/app_hover.dart';

Future<void> _mount(
  WidgetTester tester,
  Size size, {
  double textScale = 1,
  bool dark = false,
  bool reduceMotion = false,
}) async {
  final settings = SettingsStore(
    tokenRepository: InMemorySecureTokenRepository(),
  );
  final status = StatusStore(
    settingsStore: settings,
    diagnosticsApi: DiagnosticsApi(),
    enableEventPolling: false,
  );
  addTearDown(() {
    status.dispose();
    settings.dispose();
  });
  final phone = defaultTargetPlatform == TargetPlatform.android;
  final insets = phone
      ? const EdgeInsets.symmetric(vertical: 24)
      : EdgeInsets.zero;
  tester.view.devicePixelRatio = phone ? 3 : 1.5;
  tester.view.physicalSize = size * tester.view.devicePixelRatio;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(
    MaterialApp(
      theme: dark ? AppTheme.darkTheme : AppTheme.lightTheme,
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(
          padding: insets,
          viewPadding: insets,
          textScaler: TextScaler.linear(textScale),
          disableAnimations: reduceMotion,
        ),
        child: child!,
      ),
      home: AppStringsScope(
        strings: AppStrings.fromCode('en'),
        child: P2WlanShell(
          settingsStore: settings,
          statusStore: status,
          capabilities: PlatformCapabilities.fromPlatform(
            defaultTargetPlatform.name,
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  expect(find.byType(DashboardPage), findsOneWidget);
}

Future<void> _chord(
  WidgetTester tester,
  LogicalKeyboardKey modifier,
  LogicalKeyboardKey key,
) async {
  await tester.sendKeyDownEvent(modifier);
  try {
    await tester.sendKeyEvent(key);
  } finally {
    await tester.sendKeyUpEvent(modifier);
  }
  await tester.pumpAndSettle();
}

void main() {
  for (final (size, scale, dark, reduceMotion) in const [
    (Size(360, 800), 1.5, false, false),
    (Size(390, 844), 2.0, true, true),
    (Size(412, 915), 1.3, true, false),
  ]) {
    testWidgets(
      'Android overflow menu wraps at $size, text $scale, dark $dark',
      (tester) async {
        await _mount(
          tester,
          size,
          textScale: scale,
          dark: dark,
          reduceMotion: reduceMotion,
        );
        final nav = find.byType(NavigationDestination);
        expect(nav, findsNWidgets(4));
        expect(
          tester.getBottomRight(nav.at(1)).dy,
          lessThanOrEqualTo(size.height - 24),
        );
        await tester.tap(nav.at(1));
        await tester.pumpAndSettle();
        expect(find.byType(NodesPage), findsOneWidget);
        await tester.tap(find.byTooltip('Menu'));
        await tester.pump();
        final action = find.text('Troubleshooting').last;
        if (reduceMotion) {
          expect(
            ModalRoute.of(tester.element(action))!.animation!.isCompleted,
            isTrue,
          );
        }
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(action.hitTestable(), findsOneWidget);
        expect(
          tester.renderObject<RenderParagraph>(action).didExceedMaxLines,
          isFalse,
        );
        final rows = find.byWidgetPredicate((w) => w is AppPopupMenuItem);
        expect(rows, findsNWidgets(2));
        for (final row in rows.evaluate()) {
          expect(
            tester.getSize(find.byWidget(row.widget)).height,
            greaterThanOrEqualTo(48),
          );
        }
        await tester.tap(action);
        await tester.pumpAndSettle();
        expect(find.byType(DiagnosticsPage), findsOneWidget);
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        expect(find.byType(NodesPage), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
      variant: TargetPlatformVariant.only(TargetPlatform.android),
    );
  }

  testWidgets(
    'compact desktop uses the platform modifier and returns to Devices from diagnostics',
    (tester) async {
      final mac = defaultTargetPlatform == TargetPlatform.macOS;
      final primary = mac
          ? LogicalKeyboardKey.metaLeft
          : LogicalKeyboardKey.controlLeft;
      final other = mac
          ? LogicalKeyboardKey.controlLeft
          : LogicalKeyboardKey.metaLeft;
      await _mount(
        tester,
        defaultTargetPlatform == TargetPlatform.windows
            ? const Size(700, 520)
            : const Size(680, 500),
        textScale: 1.5,
      );
      await _chord(tester, other, LogicalKeyboardKey.digit2);
      expect(find.byType(DashboardPage), findsOneWidget);
      await _chord(tester, primary, LogicalKeyboardKey.digit2);
      expect(find.byType(NodesPage), findsOneWidget);
      await _chord(tester, primary, LogicalKeyboardKey.keyD);
      expect(find.byType(DiagnosticsPage), findsOneWidget);
      await tester.tap(find.byType(AppBackButton).first);
      await tester.pumpAndSettle();
      expect(find.byType(NodesPage), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
    variant: const TargetPlatformVariant({
      TargetPlatform.macOS,
      TargetPlatform.windows,
      TargetPlatform.linux,
    }),
  );
}
