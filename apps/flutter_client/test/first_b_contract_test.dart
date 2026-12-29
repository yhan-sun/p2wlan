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
import 'package:p2wlan_flutter_client/app/p2wlan_colors.dart';
import 'package:p2wlan_flutter_client/core/api/control_api.dart';
import 'package:p2wlan_flutter_client/core/api/diagnostics_api.dart';
import 'package:p2wlan_flutter_client/core/capabilities/permission_preflight.dart';
import 'package:p2wlan_flutter_client/core/capabilities/platform_capabilities.dart';
import 'package:p2wlan_flutter_client/core/models/diagnostics_models.dart';
import 'package:p2wlan_flutter_client/core/security/secure_token_repository.dart';
import 'package:p2wlan_flutter_client/core/state/settings_store.dart';
import 'package:p2wlan_flutter_client/core/state/status_store.dart';
import 'package:p2wlan_flutter_client/features/auth/login_page.dart';
import 'package:p2wlan_flutter_client/features/onboarding/onboarding_page.dart';
import 'package:p2wlan_flutter_client/shared/layout/ui29_b_visual.dart';
import 'package:p2wlan_flutter_client/shared/widgets/app_hover.dart';
import 'package:p2wlan_flutter_client/shared/widgets/desktop_icon.dart';
import 'package:p2wlan_flutter_client/shared/widgets/p2wlan_brand.dart';
import 'package:p2wlan_flutter_client/shared/widgets/sidebar_nav_list.dart';

class _FirstStatus extends StatusStore {
  _FirstStatus(SettingsStore settings, {this.value, this.reachable = true})
    : super(
        settingsStore: settings,
        diagnosticsApi: DiagnosticsApi(),
        enableEventPolling: false,
        enableFreshnessTimer: false,
      );

  final DiagnosticsSnapshot? value;
  final bool reachable;
  @override
  DiagnosticsSnapshot? get snapshot => value;
  @override
  bool get statusReachable => reachable && value != null;
  @override
  bool get healthReachable => reachable;
  @override
  bool get daemonReachable => reachable;
  @override
  int get sessionRevision => 0;
  @override
  DateTime? get lastSuccessfulStatusAt =>
      value == null ? null : DateTime(2026, 12, 27, 10, 24);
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
  }) => throw UnimplementedError('first B contract does not authenticate');
}

Future<(SettingsStore, _FirstStatus, Directory)> _firstFixture(
  WidgetTester tester, {
  String language = 'zh-Hans',
  bool authenticated = true,
  bool onboardingCompleted = true,
  bool reachable = true,
}) async {
  final result = await tester.runAsync(() async {
    final dir = Directory.systemTemp.createTempSync('p2wlan_first_b_');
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
        authToken: authenticated ? 'fixture-token' : '',
        accountEmail: authenticated ? 'demo@example.test' : '',
        accountUsername: authenticated ? 'demo' : '',
        deviceName: 'demo-macbook',
        onboardingCompleted: onboardingCompleted,
      ),
    );
    DiagnosticsSnapshot? snapshot;
    if (reachable) {
      snapshot = DiagnosticsSnapshot.fromJson(
        jsonDecode(
          File('test/fixtures/status_connected.json').readAsStringSync(),
        ) as Map<String, dynamic>,
      );
    }
    return (
      settings,
      _FirstStatus(settings, value: snapshot, reachable: reachable),
      dir,
    );
  });
  return result!;
}

void _disposeFixture(
  WidgetTester tester,
  (SettingsStore, _FirstStatus, Directory) f,
) {
  f.$2.dispose();
  f.$1.dispose();
  if (f.$3.existsSync()) f.$3.deleteSync(recursive: true);
}

Widget _firstHost(
  String language,
  Widget child, {
  required bool dark,
  required Size size,
  String os = 'macos',
  double textScale = 1,
  bool reducedMotion = false,
}) => MaterialApp(
  debugShowCheckedModeBanner: false,
  locale: appLocaleForLanguageCode(language),
  supportedLocales: appSupportedLocales,
  localizationsDelegates: appLocalizationsDelegates,
  theme: AppTheme.lightThemeFor(language, operatingSystem: os),
  darkTheme: AppTheme.darkThemeFor(language, operatingSystem: os),
  themeMode: dark ? ThemeMode.dark : ThemeMode.light,
  home: Builder(
    builder: (context) => MediaQuery(
      data: MediaQuery.of(context).copyWith(
        size: size,
        textScaler: TextScaler.linear(textScale),
        disableAnimations: reducedMotion,
      ),
      child: AppStringsScope(
        strings: AppStrings.fromCode(language),
        child: ScaffoldMessenger(child: Scaffold(body: child)),
      ),
    ),
  ),
);

void main() {
  tearDown(() {
    debugDefaultTargetPlatformOverride = null;
  });

  test('first B reference tokens, geometry and icon family are stable', () {
    expect(AppTokens.desktopSidebarWidth, 181);
    expect(AppTokens.desktopSidebarPadding, 13);
    expect(AppTokens.desktopSidebarNavHeight, 39);
    expect(AppTokens.desktopSidebarNavGap, 5);
    expect(AppTokens.desktopSidebarGroupGap, 15);
    expect(AppTokens.desktopSidebarFooterBottom, 23);
    expect(AppTokens.desktopShellTitleHeight, 82);
    expect(AppTokens.desktopContentGutter, 33);
    expect(AppTokens.designControlHeight, 33);
    expect(AppTokens.designButtonRadius, 9);
    expect(AppTokens.designNavRadius, 10);
    expect(AppTokens.designModalRadius, 20);
    expect(AppTokens.designPanelRadius, 13);
    expect(AppTokens.designLoginFormWidth, 332);
    expect(AppTokens.designLoginInputHeight, 42);
    expect(AppTokens.designLoginButtonHeight, 40);
    expect(AppTokens.designLoginBrandTop, 58);
    expect(AppTokens.iconDesignSizes, [16.0, 18.0, 20.0, 24.0]);
    expect(AppTokens.iconStrokeMin, 1.65);
    expect(AppTokens.iconStrokeMax, 1.85);
    expect(AppTokens.colorBrandStart, const Color(0xFF00B695));
    expect(AppTokens.colorBrandMid, const Color(0xFF258DCB));
    expect(AppTokens.colorBrandEnd, const Color(0xFF8E75ED));

    final light = P2WlanColors.light;
    final dark = P2WlanColors.dark;
    expect(light.surface, const Color(0xFFFFFFFF));
    expect(light.surfaceMuted, const Color(0xFFF3F6F8));
    expect(light.textPrimary, const Color(0xFF18232D));
    expect(light.textMuted, const Color(0xFF62717E));
    expect(light.focus, const Color(0xFF007969));
    expect(dark.surface, const Color(0xFF15181D));
    expect(dark.surfaceMuted, const Color(0xFF21272F));
    expect(dark.textPrimary, const Color(0xFFF1F5F8));
    expect(dark.textMuted, const Color(0xFFA5B1BE));
    expect(dark.focus, const Color(0xFF65DDC1));
    expect(AppTokens.designActionLight, const Color(0xFF008272));
    expect(AppTokens.designActionDark, const Color(0xFF006E60));
    expect(light.dangerText, const Color(0xFFBB3D39));
    expect(dark.dangerText, const Color(0xFFFF9085));
  });

  testWidgets('first B shell geometry is consistent in light and dark', (
    tester,
  ) async {
    for (final dark in [false, true]) {
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      tester.view.physicalSize = const Size(1080, 752);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final f = await _firstFixture(tester);
      addTearDown(() => _disposeFixture(tester, f));
      await tester.pumpWidget(
        _firstHost(
          'zh-Hans',
          P2WlanShell(
            settingsStore: f.$1,
            statusStore: f.$2,
            capabilities: PlatformCapabilities.fromPlatform('macos'),
          ),
          dark: dark,
          size: const Size(1080, 752),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull, reason: 'shell dark=$dark');

      final sidebar = find.byKey(const Key('desktop-sidebar-surface'));
      expect(tester.getSize(sidebar).width, 181);
      final sidebarBox = tester.widget<Container>(sidebar);
      final sidebarDecoration = sidebarBox.decoration! as BoxDecoration;
      expect(sidebarDecoration.gradient, isA<LinearGradient>());
      expect(sidebarDecoration.border, isNull);
      expect(sidebarDecoration.boxShadow, isNull);
      expect(find.byType(VerticalDivider), findsNothing);
      expect(
        find.descendant(of: sidebar, matching: find.byType(Divider)),
        findsNothing,
      );

      final brand = find.byKey(const Key('desktop-sidebar-brand'));
      final markFinder = find.descendant(
        of: brand,
        matching: find.byType(P2WlanBrandMark),
      );
      expect(tester.getRect(markFinder).top, greaterThanOrEqualTo(58));
      final mark = tester.getSize(markFinder);
      expect(mark.width, closeTo(29, .01));
      final wordmark = tester.widget<Text>(
        find.descendant(of: brand, matching: find.text('P2WLAN')),
      );
      expect(wordmark.style?.fontSize, 19);
      expect(wordmark.style?.fontWeight, FontWeight.w700);
      expect(wordmark.style?.letterSpacing, closeTo(-.65, .01));

      final headingFinder = find.byKey(const Key('desktop-page-heading'));
      final heading = tester.widget<Text>(
        find.descendant(of: headingFinder, matching: find.byType(Text)).first,
      );
      expect(heading.style?.fontSize, 24);
      expect(heading.style?.fontWeight, FontWeight.w600);
      expect(heading.style?.letterSpacing, closeTo(-.65, .01));
      expect(
        tester.getRect(find.byKey(const Key('desktop-page-heading'))).top,
        lessThan(18),
      );

      final selectedRow = find.byKey(const ValueKey('sidebar-home'));
      final restRow = find.byKey(const ValueKey('sidebar-devices'));
      BoxDecoration rowBox(Finder row) {
        final surface = find
            .descendant(of: row, matching: find.byType(AppHoverSurface))
            .first;
        final box = tester.widget<Container>(
          find.descendant(of: surface, matching: find.byType(Container)).first,
        );
        return box.decoration! as BoxDecoration;
      }

      final navList = tester.renderObject<SidebarNavListRenderBox>(
        find.byKey(const ValueKey('sidebar-nav-list')),
      );
      final activeDecoration = rowBox(selectedRow);
      expect(
        activeDecoration.borderRadius,
        BorderRadius.circular(AppTokens.designHoverRadius),
      );
      expect(activeDecoration.border, isNull);
      expect(activeDecoration.boxShadow, isNull);
      expect(activeDecoration.color!.a, 0);
      expect(navList.highlightRadius, AppTokens.designHoverRadius);
      expect(navList.highlightColor.a, closeTo(.11, .02));
      expect(navList.highlightRect, navList.itemRect(0));
      expect(rowBox(restRow).color!.a, 0);
      final activeIcon = tester.widget<DesktopIcon>(
        find.descendant(of: selectedRow, matching: find.byType(DesktopIcon)),
      );
      expect(activeIcon.color, Ui29BVisual.accent(tester.element(sidebar)));
      expect(activeIcon.size, 19);
      await tester.pumpWidget(const SizedBox.shrink());
    }
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets(
    'first B wide login/register/address error match 45/55 geometry',
    (tester) async {
      for (final dark in [false, true]) {
        debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
        tester.view.physicalSize = const Size(1080, 752);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final f = await _firstFixture(tester, authenticated: false);
        addTearDown(() => _disposeFixture(tester, f));
        await tester.pumpWidget(
          _firstHost(
            'zh-Hans',
            LoginPage(
              settingsStore: f.$1,
              statusStore: f.$2,
              capabilities: PlatformCapabilities.fromPlatform('macos'),
              controlApi: _NoopControlApi(),
              onAuthenticated: () {},
              languageCode: 'zh-Hans',
              themeMode: dark ? AppThemeMode.dark : AppThemeMode.light,
            ),
            dark: dark,
            size: const Size(1080, 752),
          ),
        );
        await tester.pump(const Duration(milliseconds: 300));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull, reason: 'login dark=$dark');

        final brand = find.byKey(const Key('login-wide-brand-panel'));
        final formPanel = find.byKey(const Key('login-wide-form-panel'));
        final brandRect = tester.getRect(brand);
        final panelRect = tester.getRect(formPanel);
        expect(brandRect.width / panelRect.width, closeTo(45 / 55, .01));
        final brandDecoration =
            tester.widget<DecoratedBox>(brand).decoration as BoxDecoration;
        expect(brandDecoration.gradient, isA<RadialGradient>());
        expect(brandDecoration.border, isNull);
        expect(brandDecoration.boxShadow, isNull);
        final ring = find.byKey(const Key('login-wide-brand-ring'));
        final ringRect = tester.getRect(ring);
        expect(ringRect.width, closeTo(240, .01));
        expect(ringRect.height, closeTo(240 * 100 / 220, .01));
        final ringWidget = tester.widget<P2WlanDoubleRing>(
          find.descendant(of: ring, matching: find.byType(P2WlanDoubleRing)),
        );
        expect(ringWidget.showNodes, isFalse);

        final selectRect = tester.getRect(
          find.byKey(const ValueKey('login-language-select')),
        );
        expect(panelRect.right - selectRect.right, closeTo(30, 1));
        expect(selectRect.top, closeTo(panelRect.top + 23, 1));
        expect(
          find.byKey(const ValueKey('login-theme-toggle')),
          findsOneWidget,
        );
        expect(
          tester.getRect(find.byKey(const ValueKey('login-submit'))).width,
          closeTo(AppTokens.designLoginFormWidth, 1),
        );
        final server = tester.getRect(
          find.byKey(const ValueKey('login-server')),
        );
        final password = tester.getRect(
          find.byKey(const ValueKey('login-password')),
        );
        expect(server.height, greaterThanOrEqualTo(42));
        expect(password.height, greaterThanOrEqualTo(42));
        final submit = tester.widget<FilledButton>(
          find.byKey(const ValueKey('login-submit')),
        );
        final submitDecoration = submit.style!.backgroundColor!.resolve({})!;
        expect(
          submitDecoration,
          dark ? AppTokens.designActionDark : AppTokens.designActionLight,
        );
        expect(
          find.ancestor(
            of: find.byKey(const Key('login-wide-scroll')),
            matching: find.byType(Card),
          ),
          findsNothing,
        );

        // Register mode keeps the same 45/55 shell and two distinct CTA labels.
        await tester.tap(find.byKey(const Key('login-mode-toggle')));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull, reason: 'register dark=$dark');
        expect(find.text('创建账户'), findsNWidgets(2));
        expect(find.byKey(const Key('login-wide-brand-ring')), findsOneWidget);

        // Login invalid server: one inline error under the field, no banner.
        await tester.tap(find.byKey(const Key('login-mode-toggle')));
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byKey(const ValueKey('login-server')),
          'https://',
        );
        await tester.enterText(
          find.byKey(const ValueKey('login-password')),
          'fixture-pass',
        );
        await tester.tap(find.byKey(const Key('login-submit')));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull, reason: 'error dark=$dark');
        expect(find.text('请输入完整的控制服务器地址。'), findsOneWidget);
        expect(
          tester
              .widget<TextField>(find.byKey(const ValueKey('login-server')))
              .decoration!
              .errorText,
          '请输入完整的控制服务器地址。',
        );
        expect(find.byKey(const Key('login-error-banner')), findsNothing);
        await tester.pumpWidget(const SizedBox.shrink());
      }
      debugDefaultTargetPlatformOverride = null;
    },
  );

  testWidgets('first B onboarding keeps five rows, permission state and CTA', (
    tester,
  ) async {
    for (final dark in [false, true]) {
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      tester.view.physicalSize = const Size(1080, 752);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final f = await _firstFixture(
        tester,
        onboardingCompleted: false,
        reachable: false,
      );
      addTearDown(() => _disposeFixture(tester, f));
      await tester.pumpWidget(
        _firstHost(
          'zh-Hans',
          OnboardingPage(
            settingsStore: f.$1,
            statusStore: f.$2,
            capabilities: PlatformCapabilities.fromPlatform('macos'),
            permissionCheck: () async => const PermissionPreflight(
              platform: 'macos',
              state: PermissionPreflightState.elevationRequired,
              canCreateTun: false,
              canModifyRoutes: false,
              elevationSupported: true,
              reasonCode: 'elevation_required',
              message: '',
              checks: [],
            ),
          ),
          dark: dark,
          size: const Size(1080, 752),
        ),
      );
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull, reason: 'onboarding dark=$dark');
      final brandRect = tester.getRect(
        find.byKey(const Key('onboarding-brand-panel')),
      );
      final formRect = tester.getRect(
        find.byKey(const Key('onboarding-form-panel')),
      );
      expect(
        brandRect.width / (brandRect.width + formRect.width),
        closeTo(.45, .01),
      );
      final title = tester.widget<Text>(
        find.byKey(const Key('onboarding-step-title')),
      );
      expect(title.data, '授予本机权限');
      for (final label in ['权限', '启动服务', '获取虚拟 IP', '发现设备', '完成']) {
        expect(find.text(label), findsOneWidget, reason: 'row $label');
      }
      expect(find.text('需要授权'), findsOneWidget);
      expect(find.text('等待'), findsNWidgets(4));
      expect(find.widgetWithText(FilledButton, '继续授权'), findsOneWidget);
      expect(
        find.descendant(
          of: find.byKey(const Key('onboarding-form-panel')),
          matching: find.byType(Card),
        ),
        findsNothing,
      );
      await tester.pumpWidget(const SizedBox.shrink());
    }
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets(
    'first B onboarding five languages and mobile fit without overflow',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      for (final code in const ['en', 'zh-Hans', 'zh-Hant', 'ja', 'ko']) {
        tester.view.physicalSize = const Size(1080, 752);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final f = await _firstFixture(
          tester,
          language: code,
          onboardingCompleted: false,
          reachable: false,
        );
        addTearDown(() => _disposeFixture(tester, f));
        await tester.pumpWidget(
          _firstHost(
            code,
            OnboardingPage(
              settingsStore: f.$1,
              statusStore: f.$2,
              capabilities: PlatformCapabilities.fromPlatform('macos'),
              permissionCheck: () async => const PermissionPreflight(
                platform: 'macos',
                state: PermissionPreflightState.elevationRequired,
                canCreateTun: false,
                canModifyRoutes: false,
                elevationSupported: true,
                reasonCode: 'elevation_required',
                message: '',
                checks: [],
              ),
            ),
            dark: code == 'ja',
            size: const Size(1080, 752),
          ),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull, reason: 'onboarding $code');
        expect(find.byKey(const Key('onboarding-step-title')), findsOneWidget);
        await tester.pumpWidget(const SizedBox.shrink());
      }

      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      final f = await _firstFixture(
        tester,
        onboardingCompleted: false,
        reachable: false,
      );
      addTearDown(() => _disposeFixture(tester, f));
      await tester.pumpWidget(
        _firstHost(
          'zh-Hans',
          OnboardingPage(
            settingsStore: f.$1,
            statusStore: f.$2,
            capabilities: PlatformCapabilities.fromPlatform('android'),
            permissionCheck: () async => const PermissionPreflight(
              platform: 'android',
              state: PermissionPreflightState.elevationRequired,
              canCreateTun: false,
              canModifyRoutes: false,
              elevationSupported: false,
              reasonCode: 'elevation_required',
              message: '',
              checks: [],
            ),
          ),
          dark: false,
          size: const Size(390, 844),
          os: 'android',
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull, reason: 'mobile onboarding');
      final cta = find.byType(FilledButton).first;
      await tester.ensureVisible(cta);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(tester.getRect(cta).right, lessThanOrEqualTo(390.01));
      debugDefaultTargetPlatformOverride = null;
    },
  );

  testWidgets(
    'first B icon family renders 48 assets at 16/18/20/24 in both themes',
    (tester) async {
      final files = Directory('assets/desktop_icons')
          .listSync()
          .whereType<File>()
          .where((file) => file.path.endsWith('.svg'))
          .map((file) => file.uri.pathSegments.last.replaceAll('.svg', ''))
          .toSet();
      expect(files.length, 48);
      final indexed = DesktopIcons.assetNames.values.toSet();
      expect(files, indexed.union({'chevron-right-muted'}));
      expect(DesktopIcons.assetFor('monitor', size: 23), 'monitor-local');
      expect(
        DesktopIcons.assetFor('chevron-right', size: 14),
        'chevron-right-muted',
      );
      expect(DesktopIcons.assetFor('speedtest'), 'speed-test');
      expect(DesktopIcons.assetFor('traffic'), 'arrow-up-down');
      final stroke = RegExp(r'stroke-width="([0-9.]+)"');
      for (final name in files) {
        final source = File('assets/desktop_icons/$name.svg')
            .readAsStringSync();
        expect(source, contains('viewBox="0 0 24 24"'), reason: name);
        expect(source, contains('stroke="currentColor"'), reason: name);
        final widths = stroke
            .allMatches(source)
            .map((m) => double.parse(m.group(1)!))
            .toList();
        expect(widths, isNotEmpty, reason: name);
        for (final width in widths) {
          expect(width, inInclusiveRange(1.65, 1.85), reason: name);
        }
      }
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      tester.view.physicalSize = const Size(1080, 752);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      for (final dark in [false, true]) {
        await tester.pumpWidget(
          _firstHost(
            'zh-Hans',
            SingleChildScrollView(
              child: Wrap(
                children: [
                  for (final name in indexed)
                    Padding(
                      padding: const EdgeInsets.all(6),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          for (final size in AppTokens.iconDesignSizes) ...[
                            DesktopIcon(name, size: size),
                            const SizedBox(width: 4),
                          ],
                        ],
                      ),
                    ),
                ],
              ),
            ),
            dark: dark,
            size: const Size(1080, 752),
          ),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull, reason: 'icons dark=$dark');
        for (final size in AppTokens.iconDesignSizes) {
          expect(
            tester
                .widgetList<DesktopIcon>(find.byType(DesktopIcon))
                .where((icon) => icon.size == size),
            isNotEmpty,
          );
        }
      }
      // Aliases resolve through DesktopIcon without throwing.
      await tester.pumpWidget(
        _firstHost(
          'zh-Hans',
          const Row(
            children: [
              DesktopIcon('monitor', size: 23),
              DesktopIcon('chevron-right', size: 14),
              DesktopIcon('speedtest'),
              DesktopIcon('traffic'),
            ],
          ),
          dark: false,
          size: const Size(1080, 752),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      debugDefaultTargetPlatformOverride = null;
    },
  );
}
