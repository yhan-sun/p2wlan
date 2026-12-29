import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:p2wlan_flutter_client/app/app_localization.dart';
import 'package:p2wlan_flutter_client/app/app_strings.dart';
import 'package:p2wlan_flutter_client/app/app_theme.dart';
import 'package:p2wlan_flutter_client/app/app_tokens.dart';
import 'package:p2wlan_flutter_client/app/navigation.dart';
import 'package:p2wlan_flutter_client/core/api/control_api.dart';
import 'package:p2wlan_flutter_client/core/api/diagnostics_api.dart';
import 'package:p2wlan_flutter_client/core/capabilities/platform_capabilities.dart';
import 'package:p2wlan_flutter_client/core/models/diagnostics_models.dart';
import 'package:p2wlan_flutter_client/core/security/secure_token_repository.dart';
import 'package:p2wlan_flutter_client/core/state/settings_store.dart';
import 'package:p2wlan_flutter_client/core/state/status_store.dart';
import 'package:p2wlan_flutter_client/features/auth/login_page.dart';
import 'package:p2wlan_flutter_client/shared/layout/ui29_b_visual.dart';
import 'package:p2wlan_flutter_client/shared/widgets/desktop_icon.dart';
import 'package:p2wlan_flutter_client/shared/widgets/app_hover.dart';
import 'package:p2wlan_flutter_client/shared/widgets/sidebar_item.dart';
import 'package:p2wlan_flutter_client/shared/widgets/sidebar_nav_list.dart';

class _StaticStatus extends StatusStore {
  _StaticStatus(SettingsStore settings, this._value, {DateTime? sampledAt})
    : _sampledAt = sampledAt ?? DateTime.utc(2026, 12, 27, 12),
      super(
        settingsStore: settings,
        diagnosticsApi: DiagnosticsApi(),
        enableEventPolling: false,
        enableFreshnessTimer: false,
      );

  final DiagnosticsSnapshot _value;
  final DateTime _sampledAt;
  @override
  DiagnosticsSnapshot? get snapshot => _value;
  @override
  bool get statusReachable => true;
  @override
  bool get healthReachable => true;
  @override
  bool get daemonReachable => true;
  @override
  int get sessionRevision => 0;
  @override
  DateTime? get lastSuccessfulStatusAt => _sampledAt;
  @override
  bool get snapshotStale => false;
  @override
  Future<void> refresh({bool silent = false}) async {}
}

class _NoopControlApi extends ControlApi {
  @override
  Future<AuthSession> authenticate({
    required AuthMode mode,
    required String controlServer,
    required String email,
    required String password,
  }) {
    throw UnimplementedError('contract fixture does not authenticate');
  }
}

Future<(SettingsStore, _StaticStatus, Directory)> _fixture(
  WidgetTester tester, {
  String language = 'zh-Hans',
  DateTime? sampledAt,
}) async {
  final result = await tester.runAsync(() async {
    final dir = Directory.systemTemp.createTempSync('p2wlan_compact_contract_');
    final settings = SettingsStore(
      settingsFile: File('${dir.path}/settings.json'),
      tokenRepository: InMemorySecureTokenRepository(),
      resolveSystemLanguageCode: () => language,
    );
    await settings.load();
    await settings.updateSettings(
      settings.settings.copyWith(
        controlServer: 'https://control.example.com',
        languageCode: language,
        authToken: 'fixture-token',
        accountEmail: 'demo@example.test',
        accountUsername: 'demo',
        deviceName: 'demo-macbook',
        onboardingCompleted: true,
      ),
    );
    final map = jsonDecode(
      File('test/fixtures/status_connected.json').readAsStringSync(),
    ) as Map<String, dynamic>;
    final status = _StaticStatus(
      settings,
      DiagnosticsSnapshot.fromJson(map),
      sampledAt: sampledAt,
    );
    return (settings, status, dir);
  });
  return result!;
}

void _dispose(
  WidgetTester tester,
  (SettingsStore, _StaticStatus, Directory) f,
) {
  f.$2.dispose();
  f.$1.dispose();
  if (f.$3.existsSync()) f.$3.deleteSync(recursive: true);
}

Widget _wrap(
  String language,
  Widget child, {
  bool dark = false,
  String os = 'macos',
  bool? alwaysUse24HourFormat,
}) => MaterialApp(
  debugShowCheckedModeBanner: false,
  locale: appLocaleForLanguageCode(language),
  supportedLocales: appSupportedLocales,
  localizationsDelegates: appLocalizationsDelegates,
  theme: AppTheme.lightThemeFor(language, operatingSystem: os),
  darkTheme: AppTheme.darkThemeFor(language, operatingSystem: os),
  themeMode: dark ? ThemeMode.dark : ThemeMode.light,
  home: Builder(
    builder: (context) {
      final media = MediaQuery.of(context);
      return MediaQuery(
        data: alwaysUse24HourFormat == null
            ? media
            : media.copyWith(alwaysUse24HourFormat: alwaysUse24HourFormat),
        child: AppStringsScope(
          strings: AppStrings.fromCode(language),
          child: ScaffoldMessenger(child: Scaffold(body: child)),
        ),
      );
    },
  ),
);

void main() {
  tearDown(() {
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('first-design shell: brand safe area, quiet nav, 82px title', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1080, 752);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    final f = await _fixture(tester);
    addTearDown(() => _dispose(tester, f));
    try {
      await tester.pumpWidget(
        _wrap(
          'zh-Hans',
          P2WlanShell(
            settingsStore: f.$1,
            statusStore: f.$2,
            capabilities: PlatformCapabilities.fromPlatform('macos'),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      final sidebar = find.byKey(const Key('desktop-sidebar-surface'));
      final sidebarBox = tester.widget<Container>(sidebar);
      expect(tester.getSize(sidebar).width, AppTokens.desktopSidebarWidth);
      final sidebarDecoration = sidebarBox.decoration! as BoxDecoration;
      expect(sidebarDecoration.gradient, isNotNull);
      expect(sidebarDecoration.color, isNull);
      expect(
        find.descendant(of: sidebar, matching: find.byType(Divider)),
        findsNothing,
        reason: 'compact sidebar has no extra separator rules',
      );
      expect(
        find.descendant(of: sidebar, matching: find.textContaining('⌘')),
        findsNothing,
        reason: 'shortcuts stay functional without permanent label noise',
      );
      final verticalDivider = find.byType(VerticalDivider);
      expect(
        verticalDivider,
        findsNothing,
        reason: 'first design separates the sidebar without a rule',
      );

      // macOS traffic lights reserve the top 44 px; the brand sits below it.
      final chrome = find.byKey(const Key('desktop-native-chrome-slot'));
      expect(tester.getSize(chrome), const Size(181, 44));
      final brand = find.byKey(const Key('desktop-sidebar-brand'));
      final brandRect = tester.getRect(brand);
      expect(brandRect.top, greaterThanOrEqualTo(44));
      final mark = find.descendant(
        of: brand,
        matching: find.byType(SidebarBrandMark),
      );
      final markRect = tester.getRect(mark);
      expect(
        markRect.top,
        greaterThanOrEqualTo(44 + 8),
        reason: 'logo stays clear of macOS traffic lights',
      );
      final wordmark = find.descendant(
        of: brand,
        matching: find.text('P2WLAN'),
      );
      final markCenter = markRect.center.dy;
      final wordmarkCenter = tester.getRect(wordmark).center.dy;
      expect(
        (markCenter - wordmarkCenter).abs(),
        lessThanOrEqualTo(1.0),
        reason: 'original mark and wordmark share one optical baseline',
      );

      // Selected row: one pale flat layer + accented icon only; no outline,
      // gradient, glow or left indicator. Rest rows use the sidebar surface.
      BoxDecoration rowSurface(String key) {
        final surface = find
            .descendant(
              of: find.byKey(ValueKey(key)),
              matching: find.byType(AppHoverSurface),
            )
            .first;
        final container = tester.widget<Container>(
          find.descendant(of: surface, matching: find.byType(Container)).first,
        );
        return container.decoration! as BoxDecoration;
      }

      final navList = tester.renderObject<SidebarNavListRenderBox>(
        find.byKey(const ValueKey('sidebar-nav-list')),
      );
      final selected = rowSurface('sidebar-home');
      expect(selected.gradient, isNull);
      expect(selected.boxShadow, isNull);
      expect(selected.border, isNull);
      expect(selected.color!.a, 0);
      expect(navList.highlightColor.a, greaterThan(0));
      expect(navList.highlightColor.a, lessThan(.2));
      expect(navList.highlightRadius, AppTokens.designHoverRadius);
      expect(navList.highlightRect, navList.itemRect(0));
      final rest = rowSurface('sidebar-devices');
      expect(rest.gradient, isNull);
      expect(rest.boxShadow, isNull);
      expect(rest.border, isNull);
      expect(rest.color!.a, 0);
      final selectedIcon = find.descendant(
        of: find.byKey(const ValueKey('sidebar-home')),
        matching: find.byType(DesktopIcon),
      );
      final restIcon = find.descendant(
        of: find.byKey(const ValueKey('sidebar-devices')),
        matching: find.byType(DesktopIcon),
      );
      final accent = Ui29BVisual.lightAccent;
      expect(tester.widget<DesktopIcon>(selectedIcon).color, accent);
      expect(
        tester.widget<DesktopIcon>(restIcon).color,
        isNot(accent),
        reason: 'only the selected icon receives the accent',
      );

      // Compressed page heading: desktop top padding is now 16 logical px.
      final heading = find.byKey(const Key('desktop-page-heading'));
      expect(tester.getRect(heading).top, lessThanOrEqualTo(18));

      // Footer is flat at rest and keeps its semantic button affordance.
      final footer = tester.widget<Container>(
        find
            .descendant(
              of: find.byKey(const Key('desktop-sidebar-status')),
              matching: find.byType(Container),
            )
            .first,
      );
      final footerDecoration = footer.decoration! as BoxDecoration;
      expect(footer.foregroundDecoration, isNull);
      expect(footerDecoration.border, isNull);
      expect(footerDecoration.color!.a, 0);
      expect(
        footerDecoration.borderRadius,
        BorderRadius.circular(AppTokens.designHoverRadius),
      );
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  testWidgets(
    'first-design login: 45% brand area, no outer frame, wave ribbon',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      final f = await _fixture(tester);
      addTearDown(() => _dispose(tester, f));
      try {
        await tester.pumpWidget(
          _wrap(
            'zh-Hans',
            LoginPage(
              settingsStore: f.$1,
              statusStore: f.$2,
              capabilities: PlatformCapabilities.fromPlatform('macos'),
              onAuthenticated: () {},
              languageCode: 'zh-Hans',
              themeMode: AppThemeMode.light,
              controlApi: _NoopControlApi(),
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 900));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);

        final brand = find.byKey(const Key('login-wide-brand-panel'));
        final form = find.byKey(const Key('login-wide-form-panel'));
        final brandRect = tester.getRect(brand);
        final formRect = tester.getRect(form);
        final share = brandRect.width / (formRect.right - brandRect.left);
        expect(share, inInclusiveRange(.44, .46));
        final brandDecoration =
            tester.widget<DecoratedBox>(brand).decoration as BoxDecoration;
        expect(brandDecoration.gradient, isA<RadialGradient>());
        expect(
          tester.widget<ColoredBox>(form).color,
          AppTokens.colorDesktopCanvas,
        );
        expect(find.byKey(const Key('login-wide-brand-ring')), findsOneWidget);
        final outerShadows = find
            .ancestor(of: form, matching: find.byType(DecoratedBox))
            .evaluate()
            .where((element) {
              final decoration = (element.widget as DecoratedBox).decoration;
              return decoration is BoxDecoration &&
                  (decoration.boxShadow?.isNotEmpty ?? false);
            });
        expect(
          outerShadows,
          isEmpty,
          reason: 'wide login has no outer card shadow/frame',
        );
        final scroll = find.byKey(const Key('login-wide-scroll'));
        expect(scroll, findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('login-identifier')));
        await tester.enterText(
          find.byKey(const ValueKey('login-identifier')),
          'demo@example.test',
        );
        await tester.tap(find.byKey(const ValueKey('login-password')));
        await tester.enterText(
          find.byKey(const ValueKey('login-password')),
          'fixture-pass',
        );
        await tester.pump();
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());

        // Narrow phone shell keeps the compact ribbon flat and compact.
        tester.view.physicalSize = const Size(390, 844);
        await tester.pumpWidget(
          _wrap(
            'zh-Hans',
            LoginPage(
              settingsStore: f.$1,
              statusStore: f.$2,
              capabilities: PlatformCapabilities.fromPlatform('android'),
              onAuthenticated: () {},
              languageCode: 'zh-Hans',
              themeMode: AppThemeMode.light,
              controlApi: _NoopControlApi(),
            ),
            os: 'android',
          ),
        );
        await tester.pump(const Duration(milliseconds: 900));
        await tester.pumpAndSettle();
        final ribbon = find.byKey(const Key('login-compact-ribbon'));
        final ribbonContainer = tester.widget<Container>(ribbon);
        final ribbonDecoration = ribbonContainer.decoration! as BoxDecoration;
        expect(
          ribbonDecoration.gradient,
          isA<LinearGradient>(),
          reason: 'mobile splash keeps the design gradient without a frame',
        );
        expect(tester.getSize(ribbon).height, greaterThan(84));
        expect(find.byKey(const Key('login-compact-ring')), findsOneWidget);
        expect(tester.takeException(), isNull);
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    },
  );

  testWidgets(
    'shell sample time follows app language and system 24-hour preference',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      final sample = DateTime(2026, 12, 27, 20, 0);
      final zh = await _fixture(tester, sampledAt: sample);
      final en = await _fixture(tester, language: 'en', sampledAt: sample);
      addTearDown(() {
        _dispose(tester, zh);
        _dispose(tester, en);
      });
      try {
        Future<String> label(String language, bool always24) async {
          await tester.pumpWidget(
            _wrap(
              language,
              P2WlanShell(
                settingsStore: language == 'en' ? en.$1 : zh.$1,
                statusStore: language == 'en' ? en.$2 : zh.$2,
                capabilities: PlatformCapabilities.fromPlatform('macos'),
              ),
              alwaysUse24HourFormat: always24,
            ),
          );
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
          return tester
              .widget<Text>(find.byKey(const Key('shell-last-sampled')))
              .data!;
        }

        expect(await label('zh-Hans', false), contains('下午 8:00'));
        expect(await label('zh-Hans', false), isNot(contains('PM')));
        expect(await label('zh-Hans', true), contains('20:00'));
        expect(await label('zh-Hans', true), isNot(contains('下午')));
        expect(await label('en', false), contains('8:00 PM'));
        expect(await label('en', true), contains('20:00'));
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    },
  );
}
