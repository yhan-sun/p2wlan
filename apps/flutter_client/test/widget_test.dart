import 'dart:io';

import 'package:flutter/foundation.dart'
    show debugDefaultTargetPlatformOverride;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:p2wlan_flutter_client/core/api/diagnostics_api.dart';
import 'package:p2wlan_flutter_client/core/build_info.dart';
import 'package:p2wlan_flutter_client/core/daemon/daemon_controller.dart';
import 'package:p2wlan_flutter_client/core/models/diagnostics_models.dart';
import 'package:p2wlan_flutter_client/core/security/secure_token_repository.dart';
import 'package:p2wlan_flutter_client/core/state/settings_store.dart';

import 'package:p2wlan_flutter_client/app/p2wlan_app.dart';
import 'package:p2wlan_flutter_client/app/navigation_model.dart';
import 'package:p2wlan_flutter_client/features/dashboard/dashboard_page.dart';
import 'package:p2wlan_flutter_client/features/auth/login_page.dart';
import 'package:p2wlan_flutter_client/features/diagnostics/diagnostics_page.dart';
import 'package:p2wlan_flutter_client/features/nodes/nodes_page.dart';
import 'package:p2wlan_flutter_client/features/rooms/rooms_page.dart';
import 'package:p2wlan_flutter_client/features/settings/settings_page.dart';
import 'package:p2wlan_flutter_client/shared/widgets/app_nav_rail.dart';
import 'package:p2wlan_flutter_client/shared/widgets/desktop_sidebar.dart';
import 'package:p2wlan_flutter_client/shared/widgets/status_badge.dart';

void main() {
  testWidgets('renders the P2WLAN client shell in English by default', (
    tester,
  ) async {
    await _pumpTestApp(tester);

    expect(find.text('Home'), findsWidgets);
    // Home section title renders in English (the status badge is hidden on
    // Home at this size, so the section copy itself is asserted).
    expect(find.text('Devices'), findsWidgets);
  });

  testWidgets('opens settings and shows diagnostics URL field', (tester) async {
    await _pumpTestApp(tester);

    await tester.tap(find.text('Settings').last);
    await tester.pump();

    // Diagnostics lives in the collapsed Developer section (progressive
    // disclosure), so it is revealed before asserting on the URL field.
    expect(find.text('Diagnostics & About'), findsOneWidget);
    await tester.ensureVisible(find.text('Diagnostics & About'));
    await tester.pump();
    await tester.tap(find.text('Diagnostics & About'));
    await tester.pump(const Duration(milliseconds: 250));

    expect(find.text('Diagnostics URL'), findsWidgets);
  });

  testWidgets('switches the shell language from Chinese to English', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(800, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await _pumpTestApp(tester, languageCode: 'zh-Hans');

    await tester.tap(find.text('设置').last);
    await tester.pump(const Duration(milliseconds: 250));
    // Language lives inside the General category detail.
    await tester.tap(find.text('通用').last);
    await tester.pump(const Duration(milliseconds: 250));
    await tester.tap(find.text('简体中文').last);
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(const ValueKey<Object>(('app-select-option', 'en'))),
    );
    for (
      var attempt = 0;
      attempt < 20 && find.text('Settings').evaluate().isEmpty;
      attempt += 1
    ) {
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 50));
      });
      await tester.pump();
    }

    expect(find.text('Settings'), findsWidgets);
    // The compact desktop layout keeps the category rail mounted while the
    // detail is open; narrower root-detail layouts expose a back button first.
    final categoryRail = find.byKey(const Key('settings-category-rail'));
    if (categoryRail.evaluate().isEmpty) {
      await tester.tap(find.byKey(const Key('settings-category-back')));
      await tester.pump(const Duration(milliseconds: 250));
    }
    final developer = categoryRail.evaluate().isEmpty
        ? find.text('Diagnostics & About')
        : find.descendant(
            of: categoryRail,
            matching: find.text('Diagnostics & About'),
          );
    expect(developer, findsOneWidget);
    await tester.ensureVisible(developer);
    await tester.pump();
    await tester.tap(developer);
    await tester.pump(const Duration(milliseconds: 250));
    expect(find.text('Diagnostics URL'), findsWidgets);
  });

  testWidgets('uses three-tier responsive navigation', (tester) async {
    // Compact phone: exactly four bottom destinations, no rail.
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await _pumpTestApp(tester);

    expect(find.byType(NavigationBar), findsOneWidget);
    expect(find.byType(AppNavRail), findsNothing);
    expect(find.byType(DesktopSidebar), findsNothing);
    expect(
      find.descendant(
        of: find.byType(NavigationBar),
        matching: find.byType(NavigationDestination),
      ),
      findsNWidgets(4),
    );
    expect(find.text('Home'), findsWidgets);
    expect(find.text('Devices'), findsWidgets);
    expect(find.text('Rooms'), findsWidgets);
    expect(find.text('Settings'), findsOneWidget);
    // No permanent "More" destination.
    expect(find.text('More'), findsNothing);
    // Mobile: no top-bar status badge; only the hero carries one.
    expect(find.byType(StatusBadge), findsOneWidget);

    // Medium tablet / small window: a labeled rail with the primary
    // sections. Troubleshooting stays contextual and is not a permanent
    // sidebar destination.
    tester.view.physicalSize = const Size(700, 1000);
    await tester.pump();
    await tester.pump();

    expect(find.byType(AppNavRail), findsOneWidget);
    expect(
      tester.widget<AppNavRail>(find.byType(AppNavRail)).iconOnly,
      isFalse,
    );
    expect(find.byType(NavigationBar), findsNothing);
    expect(find.text('Home'), findsOneWidget);
    expect(find.text('Devices'), findsOneWidget);
    expect(find.text('Rooms'), findsOneWidget);
    expect(find.text('Troubleshooting'), findsNothing);
    expect(find.text('Settings'), findsOneWidget);
    expect(find.text('Tunnel'), findsNothing);
    // Medium has no sidebar footer; Home itself carries the strong status, so
    // the top bar hides its duplicate badge: only the hero badge remains.
    expect(find.byType(StatusBadge), findsOneWidget);
    // Other sections keep the global badge in the top bar. Devices can
    // independently show a connection badge for the local device.
    await tester.tap(find.text('Devices'));
    await tester.pumpAndSettle();
    expect(
      find.descendant(
        of: find.byType(AppBar),
        matching: find.byType(StatusBadge),
      ),
      findsOneWidget,
    );
    await tester.tap(find.text('Home'));
    await tester.pumpAndSettle();
    expect(find.byType(StatusBadge), findsOneWidget);

    // Expanded desktop: real sidebar with brand header and status footer.
    tester.view.physicalSize = const Size(1280, 900);
    await tester.pump();
    await tester.pump();

    expect(find.byType(AppNavRail), findsNothing);
    expect(find.byType(DesktopSidebar), findsOneWidget);
    expect(find.text('P2WLAN'), findsWidgets);
    expect(find.text('Home'), findsOneWidget);
    expect(find.text('Devices'), findsOneWidget);
    expect(find.text('Rooms'), findsOneWidget);
    expect(find.text('Troubleshooting'), findsNothing);
    expect(find.text('Settings'), findsOneWidget);
    expect(find.text('Tunnel'), findsNothing);
    // Sidebar status footer renders (daemon is offline in this harness), and
    // the top bar no longer duplicates it: only the hero badge remains.
    expect(find.text('Local network not connected'), findsOneWidget);
    expect(find.byType(StatusBadge), findsOneWidget);
  });

  testWidgets('desktop 860x628 uses the complete compact sidebar shape', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    tester.view.physicalSize = const Size(860, 628);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await _pumpTestApp(tester);

    final sidebar = find.byType(DesktopSidebar);
    expect(sidebar, findsOneWidget);
    expect(find.byType(AppNavRail), findsNothing);
    expect(find.byType(NavigationBar), findsNothing);
    expect(
      find.descendant(
        of: sidebar,
        matching: find.byKey(const Key('desktop-sidebar-brand')),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: sidebar,
        matching: find.byKey(const Key('desktop-sidebar-status')),
      ),
      findsOneWidget,
    );
    for (final label in const ['Home', 'Devices', 'Settings']) {
      expect(
        find.descendant(of: sidebar, matching: find.text(label)),
        findsOneWidget,
      );
    }
    expect(tester.takeException(), isNull);

    // Must be reset inside the test body before framework invariants run.
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets(
    'compact desktop navigation names keyboard-focused destinations',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      tester.view.physicalSize = const Size(700, 600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await _pumpTestApp(tester);

      try {
        bool hasFocus(P2WlanSection section) {
          final destination = tester.element(find.byKey(ValueKey(section)));
          var reached = false;
          FocusManager.instance.primaryFocus?.context?.visitAncestorElements((
            element,
          ) {
            if (identical(element, destination)) reached = true;
            return !reached;
          });
          return reached;
        }

        Future<void> tabTo(P2WlanSection section) async {
          for (var i = 0; i < 12 && !hasFocus(section); i++) {
            await tester.sendKeyEvent(LogicalKeyboardKey.tab);
            await tester.pumpAndSettle();
          }
          expect(hasFocus(section), isTrue);
        }

        await tabTo(P2WlanSection.home);
        expect(find.text('Home  ⌘1'), findsOneWidget);

        await tabTo(P2WlanSection.devices);
        expect(find.text('Home  ⌘1'), findsNothing);
        expect(find.text('Devices  ⌘2'), findsOneWidget);

        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pumpAndSettle();
        expect(find.byType(NodesPage), findsOneWidget);
        expect(tester.takeException(), isNull);
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    },
  );

  testWidgets(
    'desktop 700x600 uses compact icon-only sidebar, not mobile navigation',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      tester.view.physicalSize = const Size(700, 600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await _pumpTestApp(tester);

      final rail = find.byType(AppNavRail);
      expect(rail, findsOneWidget);
      expect(tester.widget<AppNavRail>(rail).iconOnly, isTrue);
      expect(find.byType(DesktopSidebar), findsNothing);
      expect(find.byType(NavigationBar), findsNothing);
      expect(find.byKey(const Key('compact-sidebar-brand')), findsOneWidget);
      expect(find.byKey(const Key('compact-sidebar-status')), findsOneWidget);
      expect(
        find.descendant(of: rail, matching: find.text('Home')),
        findsNothing,
      );
      expect(
        find.descendant(of: rail, matching: find.text('Troubleshooting')),
        findsNothing,
      );
      expect(tester.takeException(), isNull);

      debugDefaultTargetPlatformOverride = null;
    },
  );

  testWidgets(
    'mobile overflow opens troubleshooting with exactly three destinations',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await _pumpTestApp(tester);

      expect(find.byType(DashboardPage), findsOneWidget);

      await _tapShellMenu(tester);

      expect(find.text('Troubleshooting'), findsOneWidget);

      await tester.tap(find.text('Troubleshooting'));
      await tester.pumpAndSettle();

      expect(find.byType(DiagnosticsPage), findsOneWidget);
      // The bottom bar stays at exactly four destinations — no fake fifth
      // tab, no More destination.
      expect(find.byType(NavigationBar), findsOneWidget);
      expect(
        find.descendant(
          of: find.byType(NavigationBar),
          matching: find.byType(NavigationDestination),
        ),
        findsNWidgets(4),
      );
      expect(find.text('More'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('system back unwinds Settings detail then returns Home', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await _pumpTestApp(tester);
    await tester.tap(find.text('Settings'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('General'));
    await tester.pumpAndSettle();

    expect(find.byType(SettingsPage), findsOneWidget);
    expect(find.byKey(const Key('settings-category-back')), findsOneWidget);

    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();

    expect(find.byType(SettingsPage), findsOneWidget);
    expect(find.byKey(const Key('settings-category-back')), findsNothing);
    expect(find.text('General'), findsOneWidget);

    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();

    expect(find.byType(DashboardPage), findsOneWidget);
    expect(find.byType(SettingsPage), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('system back returns contextual Troubleshooting to its origin', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await _pumpTestApp(tester);
    await _tapShellMenu(tester);
    await tester.tap(find.text('Troubleshooting'));
    await tester.pumpAndSettle();
    expect(find.byType(DiagnosticsPage), findsOneWidget);

    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();

    expect(find.byType(DashboardPage), findsOneWidget);
    expect(find.byType(DiagnosticsPage), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('troubleshooting stays open across viewport changes', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await _pumpTestApp(tester);

    // Open troubleshooting from the mobile overflow menu.
    await _tapShellMenu(tester);
    await tester.tap(find.text('Troubleshooting'));
    await tester.pumpAndSettle();
    expect(find.byType(DiagnosticsPage), findsOneWidget);

    // Grow to Medium: troubleshooting is a primary rail destination and the
    // page must remain open.
    tester.view.physicalSize = const Size(700, 1000);
    await tester.pump();
    await tester.pump();
    expect(find.byType(AppNavRail), findsOneWidget);
    expect(find.byType(NavigationBar), findsNothing);
    expect(find.byType(DiagnosticsPage), findsOneWidget);

    // Grow to Expanded: sidebar layout, same section.
    tester.view.physicalSize = const Size(1280, 900);
    await tester.pump();
    await tester.pump();
    expect(find.byType(DesktopSidebar), findsOneWidget);
    expect(find.byType(DiagnosticsPage), findsOneWidget);
    expect(find.text('Local network not connected'), findsOneWidget);

    // Shrink back to Medium then Compact: section survives, bottom bar is
    // still exactly three destinations, and a primary destination can be
    // reached again.
    tester.view.physicalSize = const Size(700, 1000);
    await tester.pump();
    await tester.pump();
    expect(find.byType(DiagnosticsPage), findsOneWidget);

    tester.view.physicalSize = const Size(390, 844);
    await tester.pump();
    await tester.pump();
    expect(find.byType(NavigationBar), findsOneWidget);
    expect(find.byType(DiagnosticsPage), findsOneWidget);
    expect(
      find.descendant(
        of: find.byType(NavigationBar),
        matching: find.byType(NavigationDestination),
      ),
      findsNWidgets(4),
    );

    await tester.tap(find.text('Home').last);
    await tester.pumpAndSettle();
    expect(find.byType(DashboardPage), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('viewport transitions keep the current section', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await _pumpTestApp(tester);
    expect(find.byType(DashboardPage), findsOneWidget);

    // 390 → 700: Devices stays open under the rail.
    await tester.tap(find.text('Devices'));
    await tester.pumpAndSettle();
    expect(find.byType(NodesPage), findsOneWidget);

    tester.view.physicalSize = const Size(700, 1000);
    await tester.pump();
    await tester.pump();
    expect(find.byType(NodesPage), findsOneWidget);
    expect(find.byType(AppNavRail), findsOneWidget);

    // Open Troubleshooting contextually from the mobile overflow, then verify
    // it remains available across the desktop viewport changes. The shell
    // navigation menu and the Devices action menu share an ellipsis glyph at
    // this width, so select each by its unique accessible name and scope.
    tester.view.physicalSize = const Size(390, 844);
    await tester.pump();
    await tester.pump();
    final navMenu = _shellMenuFinder();
    // A truly empty device catalog intentionally has no toolbar/actions menu;
    // wake actions for populated catalogs are covered by the dedicated UI25
    // device tests.
    expect(find.byKey(const Key('nodes-device-actions')), findsNothing);
    expect(
      find.descendant(
        of: find.byType(NodesPage),
        matching: find.text('This device is not connected'),
      ),
      findsOneWidget,
    );
    expect(navMenu, findsOneWidget);
    expect(
      find.descendant(of: find.byType(NodesPage), matching: navMenu),
      findsNothing,
    );
    expect(find.text('Troubleshooting'), findsNothing);

    await tester.tap(navMenu);
    await tester.pumpAndSettle();
    expect(find.text('Troubleshooting'), findsOneWidget);
    await tester.tap(find.text('Troubleshooting'));
    await tester.pumpAndSettle();
    expect(find.byType(DiagnosticsPage), findsOneWidget);

    tester.view.physicalSize = const Size(1280, 900);
    await tester.pump();
    await tester.pump();
    expect(find.byType(DiagnosticsPage), findsOneWidget);
    expect(find.byType(DesktopSidebar), findsOneWidget);

    await tester.tap(find.text('Home'));
    await tester.pumpAndSettle();
    expect(find.byType(DashboardPage), findsOneWidget);

    // 1280 → 700: Settings via the rail.
    await tester.tap(find.text('Settings'));
    await tester.pumpAndSettle();
    expect(find.byType(SettingsPage), findsOneWidget);

    tester.view.physicalSize = const Size(700, 1000);
    await tester.pump();
    await tester.pump();
    expect(find.byType(SettingsPage), findsOneWidget);

    // 700 → 390: section survives, four-item bottom bar.
    tester.view.physicalSize = const Size(390, 844);
    await tester.pump();
    await tester.pump();
    expect(find.byType(SettingsPage), findsOneWidget);
    expect(
      find.descendant(
        of: find.byType(NavigationBar),
        matching: find.byType(NavigationDestination),
      ),
      findsNWidgets(4),
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('desktop shell owns one wake action in the title bar', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    tester.view.physicalSize = const Size(700, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await _pumpTestApp(tester);
    await tester.tap(find.byKey(const ValueKey(P2WlanSection.devices)));
    await tester.pumpAndSettle();
    final wake = find.byKey(const ValueKey('devices-remote-wake'));
    expect(wake, findsOneWidget);
    expect(
      find.descendant(
        of: find.byKey(const Key('desktop-page-heading')),
        matching: wake,
      ),
      findsOneWidget,
      reason: 'devices title bar owns the single wake action on desktop',
    );
    expect(find.byKey(const Key('shell-desktop-wake')), findsOneWidget);
    expect(find.byKey(const Key('nodes-device-actions')), findsNothing);
    expect(tester.takeException(), isNull);
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('compact desktop keeps a rail instead of the phone bottom bar', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    tester.view.physicalSize = const Size(500, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await _pumpTestApp(tester);

    expect(find.byType(AppNavRail), findsOneWidget);
    expect(tester.widget<AppNavRail>(find.byType(AppNavRail)).iconOnly, isTrue);
    expect(find.byType(NavigationBar), findsNothing);
    expect(find.byType(NavigationDestination), findsNothing);
    expect(find.byIcon(Icons.more_horiz_rounded), findsNothing);

    // Must be restored inside the test body: the framework asserts that
    // foundation debug variables are unset before it runs tear-downs.
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('reauthentication can cancel back to the same settings page', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1280, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await _pumpTestApp(tester);
    await tester.tap(find.text('Settings').last);
    await tester.pumpAndSettle();
    final settings = tester.widget<SettingsPage>(find.byType(SettingsPage));
    final original = settings.settingsStore.settings;
    settings.onReauthenticate!();
    await tester.pumpAndSettle();
    expect(find.byType(LoginPage), findsOneWidget);
    expect(
      tester.widget<LoginPage>(find.byType(LoginPage)).isReauthentication,
      isTrue,
    );
    tester.widget<LoginPage>(find.byType(LoginPage)).onCancel!();
    await tester.pumpAndSettle();
    expect(find.byType(LoginPage), findsNothing);
    expect(find.byType(SettingsPage), findsOneWidget);
    expect(settings.settingsStore.settings.authToken, original.authToken);
    expect(
      settings.settingsStore.settings.controlServer,
      original.controlServer,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('rooms reauthentication returns and replaces expired owner', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1280, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final daemon = await _pumpTestApp(tester);
    await tester.tap(find.text('Rooms').last);
    await tester.pumpAndSettle();
    final rooms = tester.widget<RoomsPage>(find.byType(RoomsPage));
    final oldState = tester.state(find.byType(RoomsPage));
    rooms.onReauthenticate!();
    await tester.pumpAndSettle();
    expect(find.byType(LoginPage), findsOneWidget);
    tester.widget<LoginPage>(find.byType(LoginPage)).onCancel!();
    await tester.pumpAndSettle();
    expect(tester.state(find.byType(RoomsPage)), same(oldState));

    // A successful credential refresh must discard the old page's API and
    // cached account data, even though the selected section stays Rooms.
    await tester.runAsync(
      () => rooms.settingsStore.updateSettings(
        rooms.settingsStore.settings.copyWith(authToken: 'renewed-test-token'),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byType(RoomsPage), findsOneWidget);
    expect(tester.state(find.byType(RoomsPage)), isNot(same(oldState)));
    expect(daemon.stopCalls, 1);
    expect(tester.takeException(), isNull);
  });
}

Finder _shellMenuFinder() =>
    find.descendant(of: find.byType(AppBar), matching: find.byTooltip('Menu'));

Future<void> _tapShellMenu(WidgetTester tester) async {
  final menu = _shellMenuFinder();
  expect(menu, findsOneWidget);
  await tester.tap(menu);
  await tester.pumpAndSettle();
}

Future<_FakeDaemonController> _pumpTestApp(
  WidgetTester tester, {
  String? languageCode,
}) async {
  final tempDir = await tester.runAsync(
    () => Directory.systemTemp.createTemp('p2wlan_app_widget_test_'),
  );
  final settingsStore = SettingsStore(
    settingsFile: File('${tempDir!.path}/settings.json'),
    tokenRepository: InMemorySecureTokenRepository(),
  );
  await tester.runAsync(() async {
    await settingsStore.load();
    // Complete onboarding so these shell tests reach the main UI (the
    // onboarding flow is covered by onboarding_page_test.dart).
    await settingsStore.updateSettings(
      settingsStore.settings.copyWith(
        deviceName: 'Widget test device',
        controlServer: 'https://control.example.com',
        authToken: 'test-account-token',
        languageCode: languageCode,
        onboardingCompleted: true,
      ),
    );
  });
  addTearDown(() {
    if (tempDir.existsSync()) {
      tempDir.deleteSync(recursive: true);
    }
  });
  final diagnostics = _OfflineDiagnosticsApi();
  final daemon = _FakeDaemonController();
  await tester.pumpWidget(
    P2WlanApp(
      initialRefresh: false,
      autoStartPolling: false,
      autoCheckForUpdates: false,
      settingsStore: settingsStore,
      diagnosticsApi: diagnostics,
      daemonController: daemon,
    ),
  );
  await _waitForBootstrap(tester);
  return daemon;
}

// Shell tests can run beside a connected desktop app. Disabling startup
// refresh does not prevent account changes from stopping a daemon, so both
// boundaries must stay fake even when the test enters runAsync.
class _FakeDaemonController implements DaemonController {
  var stopCalls = 0;

  @override
  Future<DaemonCommandResult> stop(String diagnosticsUrl) async {
    stopCalls += 1;
    return const DaemonCommandResult(
      ok: true,
      message: 'fake stop',
      graceful: true,
    );
  }

  @override
  Future<AndroidVpnStatus?> androidStatus() async => null;

  @override
  Future<Map<String, String>?> roomDeviceIdentity(AppSettings settings) async =>
      null;

  @override
  ClientBuildInfo get clientBuildInfo => ClientBuildInfo.current;

  @override
  DaemonBuildInfo? get lastDaemonBuildInfo => null;

  @override
  String get clientLogPath => '/fake-logs/client.log';

  @override
  String get daemonLogPath => '/fake-logs/daemon.log';

  // Unlike extending DaemonController, an unexpected method cannot fall
  // through to process discovery, credential files or native channels.
  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnsupportedError(
    'Unexpected shell daemon call: ${invocation.memberName}',
  );
}

class _OfflineDiagnosticsApi implements DiagnosticsApi {
  @override
  void cancelSpeedTest() {}

  @override
  DiagnosticsApiException? healthFailureFor(String diagnosticsUrl) => null;

  @override
  Future<bool> fetchHealth(String diagnosticsUrl) async => false;

  @override
  Future<DiagnosticsSnapshot> fetchStatus(String diagnosticsUrl) async =>
      throw const DiagnosticsApiException('offline shell fixture');

  @override
  void close() {}

  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnsupportedError(
    'Unexpected shell diagnostics call: ${invocation.memberName}',
  );
}

Future<void> _waitForBootstrap(WidgetTester tester) async {
  for (var attempt = 0; attempt < 20; attempt += 1) {
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 50));
    });
    await tester.pump();
    if (find.text('Home').evaluate().isNotEmpty ||
        find.text('首页').evaluate().isNotEmpty ||
        find.text('Sign in to start local TUN').evaluate().isNotEmpty ||
        find.text('登录控制面后启动本机 TUN').evaluate().isNotEmpty) {
      return;
    }
  }
}
