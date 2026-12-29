import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:p2wlan_flutter_client/app/app_strings.dart';
import 'package:p2wlan_flutter_client/app/app_theme.dart';
import 'package:p2wlan_flutter_client/app/app_tokens.dart';
import 'package:p2wlan_flutter_client/app/navigation.dart';
import 'package:p2wlan_flutter_client/app/navigation_model.dart';
import 'package:p2wlan_flutter_client/core/api/diagnostics_api.dart';
import 'package:p2wlan_flutter_client/core/capabilities/platform_capabilities.dart';
import 'package:p2wlan_flutter_client/core/models/diagnostics_models.dart';
import 'package:p2wlan_flutter_client/core/security/secure_token_repository.dart';
import 'package:p2wlan_flutter_client/core/state/settings_store.dart';
import 'package:p2wlan_flutter_client/core/state/status_store.dart';
import 'package:p2wlan_flutter_client/features/dashboard/dashboard_page.dart';
import 'package:p2wlan_flutter_client/features/nodes/nodes_page.dart';
import 'package:p2wlan_flutter_client/features/rooms/rooms_page.dart';
import 'package:p2wlan_flutter_client/shared/widgets/app_hover.dart';
import 'package:p2wlan_flutter_client/shared/widgets/app_nav_rail.dart';
import 'package:p2wlan_flutter_client/shared/widgets/desktop_sidebar.dart';
import 'package:p2wlan_flutter_client/shared/widgets/sidebar_item.dart';
import 'package:p2wlan_flutter_client/shared/widgets/sidebar_nav_list.dart';

class _Status extends StatusStore {
  _Status(SettingsStore settings)
    : super(
        settingsStore: settings,
        diagnosticsApi: DiagnosticsApi(),
        enableFreshnessTimer: false,
        enableEventPolling: false,
      );

  final _snapshot = DiagnosticsSnapshot.fromJson({
    'network_id': 'demo-network',
    'virtual_ip': '10.20.0.2',
    'health': {'status': 'healthy', 'control_connected': true},
    'peers': [],
  });

  @override
  DateTime? get lastSuccessfulStatusAt => DateTime(2026, 1, 1, 14, 32);
  @override
  DiagnosticsSnapshot get snapshot => _snapshot;
  @override
  bool get daemonReachable => true;
  @override
  bool get healthReachable => true;
}

class _Fixture {
  _Fixture(this.directory, this.settings, this.status, this.selected);

  final Directory directory;
  final SettingsStore settings;
  final _Status status;
  final ValueNotifier<P2WlanSection?> selected;

  void dispose() {
    selected.dispose();
    status.dispose();
    settings.dispose();
    try {
      directory.deleteSync(recursive: true);
    } catch (_) {}
  }
}

Future<_Fixture> _fixture(
  WidgetTester tester, {
  P2WlanSection initial = P2WlanSection.home,
}) async {
  final directory = (await tester.runAsync(
    () => Directory.systemTemp.createTemp('p2wlan-nav-motion-'),
  ))!;
  final settings = SettingsStore(
    settingsFile: File('${directory.path}/settings.json'),
    tokenRepository: InMemorySecureTokenRepository(),
  );
  await tester.runAsync(settings.load);
  await tester.runAsync(() => settings.updateLanguageCode('en'));
  return _Fixture(
    directory,
    settings,
    _Status(settings),
    ValueNotifier<P2WlanSection?>(initial),
  );
}

void _setView(WidgetTester tester, Size size) {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

Widget _sidebarHost(
  _Fixture fixture, {
  required bool rail,
  bool dark = false,
  bool reducedMotion = false,
  double textScale = 1,
  double height = 575,
}) {
  final theme = dark ? AppTheme.darkTheme : AppTheme.lightTheme;
  final strings = AppStrings.fromCode('en');
  return MaterialApp(
    theme: theme,
    builder: (context, child) => MediaQuery(
      data: MediaQuery.of(context).copyWith(
        textScaler: TextScaler.linear(textScale),
        disableAnimations: reducedMotion,
      ),
      child: child!,
    ),
    home: Scaffold(
      body: Align(
        alignment: Alignment.topLeft,
        child: SizedBox(
          width: rail ? AppNavRail.compactWidth : DesktopSidebar.width,
          height: height,
          child: ValueListenableBuilder<P2WlanSection?>(
            valueListenable: fixture.selected,
            builder: (context, selected, _) => rail
                ? AppNavRail(
                    selected: selected,
                    iconOnly: true,
                    strings: strings,
                    statusStore: fixture.status,
                    onSelect: (section) => fixture.selected.value = section,
                    onFooterTap: () {},
                  )
                : DesktopSidebar(
                    selected: selected,
                    strings: strings,
                    statusStore: fixture.status,
                    onSelect: (section) => fixture.selected.value = section,
                    onFooterTap: () {},
                  ),
          ),
        ),
      ),
    ),
  );
}

Widget _shellHost(_Fixture fixture, {bool dark = false}) => MaterialApp(
  theme: dark ? AppTheme.darkTheme : AppTheme.lightTheme,
  home: AppStringsScope(
    strings: AppStrings.fromCode('en'),
    child: P2WlanShell(
      settingsStore: fixture.settings,
      statusStore: fixture.status,
      capabilities: PlatformCapabilities.fromPlatform('linux'),
    ),
  ),
);

Finder _itemFinder(bool rail, P2WlanSection section) =>
    find.byKey(rail ? ValueKey(section) : ValueKey('sidebar-${section.name}'));

SidebarNavListRenderBox _navList(WidgetTester tester, bool rail) =>
    tester.renderObject<SidebarNavListRenderBox>(
      find.byKey(ValueKey(rail ? 'rail-nav-list' : 'sidebar-nav-list')),
    );

Rect _actualItemRect(WidgetTester tester, bool rail, P2WlanSection section) {
  final listBox = _navList(tester, rail);
  final itemBox = tester.renderObject<RenderBox>(_itemFinder(rail, section));
  final local = itemBox.localToGlobal(Offset.zero, ancestor: listBox);
  return local & itemBox.size;
}

const _sections = [
  P2WlanSection.home,
  P2WlanSection.devices,
  P2WlanSection.interconnect,
  P2WlanSection.settings,
];

void _expectRectClose(Rect? actual, Rect expected, {String? reason}) {
  expect(actual, isNotNull, reason: reason);
  expect(actual!.left, closeTo(expected.left, .01), reason: reason);
  expect(actual.top, closeTo(expected.top, .01), reason: reason);
  expect(actual.width, closeTo(expected.width, .01), reason: reason);
  expect(actual.height, closeTo(expected.height, .01), reason: reason);
}

Color _rowFill(WidgetTester tester, bool rail, P2WlanSection section) {
  final surface = find
      .descendant(
        of: _itemFinder(rail, section),
        matching: find.byType(AppHoverSurface),
      )
      .first;
  final container = tester.widget<Container>(
    find.descendant(of: surface, matching: find.byType(Container)).first,
  );
  return (container.decoration! as BoxDecoration).color!;
}

Future<Uint8List> _screenPixels(WidgetTester tester) async {
  final view = tester.binding.renderViews.first;
  final layer = view.debugLayer! as OffsetLayer;
  final image = await tester.runAsync(
    () => layer.toImage(Offset.zero & view.size),
  );
  final data = await tester.runAsync(
    () => image!.toByteData(format: ui.ImageByteFormat.rawRgba),
  );
  final pixels = data!.buffer.asUint8List();
  image?.dispose();
  return pixels;
}

void main() {
  testWidgets(
    'selected sidebar and rail hover preserves exact pixels before/during/after',
    (tester) async {
      _setView(tester, const Size(866, 575));
      for (final rail in [false, true]) {
        for (final dark in [false, true]) {
          final fixture = await _fixture(tester);
          await tester.pumpWidget(
            _sidebarHost(fixture, rail: rail, dark: dark),
          );
          await tester.pumpAndSettle();
          final selected = _itemFinder(rail, P2WlanSection.home);
          final before = await _screenPixels(tester);
          final mouse = await tester.createGesture(
            kind: PointerDeviceKind.mouse,
          );
          await mouse.addPointer(location: const Offset(1, 1));
          await mouse.moveTo(tester.getCenter(selected));
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 60));
          final during = await _screenPixels(tester);
          await tester.pump(const Duration(milliseconds: 120));
          final after = await _screenPixels(tester);
          expect(
            during,
            equals(before),
            reason:
                'selected hover mid-fade must not repaint rail=$rail dark=$dark',
          );
          expect(
            after,
            equals(before),
            reason:
                'selected hover settled must not repaint rail=$rail dark=$dark',
          );
          await mouse.moveTo(const Offset(1, 1));
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 60));
          final leaveDuring = await _screenPixels(tester);
          await tester.pump(const Duration(milliseconds: 120));
          final leaveAfter = await _screenPixels(tester);
          expect(leaveDuring, equals(before));
          expect(leaveAfter, equals(before));
          await mouse.removePointer();
          await tester.pumpWidget(const SizedBox.shrink());
          fixture.dispose();
        }
      }
    },
  );

  testWidgets(
    'single highlight slides through intermediate frames and reverses',
    (tester) async {
      _setView(tester, const Size(866, 575));
      for (final rail in [false, true]) {
        final fixture = await _fixture(tester);
        await tester.pumpWidget(_sidebarHost(fixture, rail: rail));
        await tester.pumpAndSettle();
        final list = _navList(tester, rail);
        final homeRect = _actualItemRect(tester, rail, P2WlanSection.home);
        final devicesRect = _actualItemRect(
          tester,
          rail,
          P2WlanSection.devices,
        );
        final settingsRect = _actualItemRect(
          tester,
          rail,
          P2WlanSection.settings,
        );
        expect(list.highlightColor.a, closeTo(.11, .002));
        expect(list.highlightRadius, AppTokens.designHoverRadius);
        _expectRectClose(list.highlightRect, homeRect);
        expect(list.itemRect(0), homeRect);
        for (final section in _sections) {
          expect(_rowFill(tester, rail, section).a, 0, reason: section.name);
        }

        fixture.selected.value = P2WlanSection.devices;
        await tester.pump();
        expect(
          tester
              .widget<SidebarItem>(_itemFinder(rail, P2WlanSection.devices))
              .selected,
          isTrue,
        );
        expect(
          tester
              .widget<SidebarItem>(_itemFinder(rail, P2WlanSection.home))
              .selected,
          isFalse,
        );
        for (final section in _sections) {
          expect(
            _rowFill(tester, rail, section).a,
            0,
            reason: 'selection must not paint a second fill (${section.name})',
          );
        }
        _expectRectClose(list.highlightRect, homeRect);
        await tester.pump(const Duration(milliseconds: 100));
        final mid = list.highlightRect!;
        expect(mid.top, greaterThan(homeRect.top));
        expect(mid.top, lessThan(devicesRect.top));
        expect(mid.width, closeTo(homeRect.width, .01));
        expect(mid.height, closeTo(homeRect.height, .01));
        expect(tester.binding.transientCallbackCount, greaterThan(0));
        await tester.pump(const Duration(milliseconds: 50));
        final late = list.highlightRect!;
        expect(late.top, greaterThan(mid.top));
        expect(late.top, lessThan(devicesRect.top));
        await tester.pump(const Duration(milliseconds: 50));
        _expectRectClose(list.highlightRect, devicesRect);
        await tester.pumpAndSettle();
        expect(tester.binding.transientCallbackCount, 0);

        // Sliding down across a group gap, then reversing before completion
        // must continue from the current frame without jumping or doubling.
        fixture.selected.value = P2WlanSection.settings;
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 80));
        final downMid = list.highlightRect!;
        expect(downMid.top, greaterThan(devicesRect.top));
        expect(downMid.top, lessThan(settingsRect.top));
        fixture.selected.value = P2WlanSection.devices;
        await tester.pump();
        final reversedStart = list.highlightRect!;
        expect(reversedStart.top, closeTo(downMid.top, .01));
        expect(reversedStart.height, closeTo(downMid.height, .01));
        await tester.pump(const Duration(milliseconds: 80));
        final upMid = list.highlightRect!;
        expect(upMid.top, lessThan(reversedStart.top));
        expect(upMid.top, greaterThan(devicesRect.top));
        await tester.pump(const Duration(milliseconds: 120));
        _expectRectClose(list.highlightRect, devicesRect);
        for (final section in _sections) {
          expect(_rowFill(tester, rail, section).a, 0);
        }
        await tester.pumpAndSettle();
        expect(tester.binding.transientCallbackCount, 0);
        await tester.pumpWidget(const SizedBox.shrink());
        fixture.dispose();
      }
    },
  );

  testWidgets(
    'settings across groups preserves gaps and lands on real geometry',
    (tester) async {
      _setView(tester, const Size(866, 575));
      for (final rail in [false, true]) {
        final fixture = await _fixture(
          tester,
          initial: P2WlanSection.interconnect,
        );
        await tester.pumpWidget(_sidebarHost(fixture, rail: rail));
        await tester.pumpAndSettle();
        final list = _navList(tester, rail);
        final roomRect = _actualItemRect(
          tester,
          rail,
          P2WlanSection.interconnect,
        );
        final settingsRect = _actualItemRect(
          tester,
          rail,
          P2WlanSection.settings,
        );
        final expectedGroupGap = rail
            ? AppTokens.space2 + AppTokens.space8
            : AppTokens.desktopSidebarNavGap + AppTokens.desktopSidebarGroupGap;
        expect(
          settingsRect.top - roomRect.bottom,
          closeTo(expectedGroupGap, .01),
        );
        _expectRectClose(list.highlightRect, roomRect);

        await tester.tap(_itemFinder(rail, P2WlanSection.settings));
        await tester.pump();
        expect(
          tester
              .widget<SidebarItem>(_itemFinder(rail, P2WlanSection.settings))
              .selected,
          isTrue,
        );
        _expectRectClose(list.highlightRect, roomRect);
        await tester.pump(const Duration(milliseconds: 100));
        final mid = list.highlightRect!;
        expect(mid.top, greaterThan(roomRect.top));
        expect(mid.top, lessThan(settingsRect.top));
        expect(mid.top, greaterThan(roomRect.bottom));
        await tester.pump(const Duration(milliseconds: 100));
        _expectRectClose(list.highlightRect, settingsRect);
        expect(list.highlightRect!.height, closeTo(settingsRect.height, .01));
        await tester.pumpWidget(const SizedBox.shrink());
        fixture.dispose();
      }
    },
  );

  testWidgets(
    'shell content switches immediately and keyboard focus survives the slide',
    (tester) async {
      _setView(tester, const Size(866, 575));
      debugDefaultTargetPlatformOverride = TargetPlatform.linux;
      try {
        final fixture = await _fixture(tester);
        await tester.pumpWidget(_shellHost(fixture));
        await tester.pumpAndSettle();
        expect(find.byType(DashboardPage), findsOneWidget);
        final homeInk = find
            .descendant(
              of: _itemFinder(false, P2WlanSection.home),
              matching: find.byType(InkWell),
            )
            .first;
        final focusNode = tester.widget<InkWell>(homeInk).focusNode!;
        focusNode.requestFocus();
        await tester.pump();
        expect(focusNode.hasPrimaryFocus, isTrue);

        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.digit2);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        await tester.pump();
        expect(find.byType(NodesPage), findsOneWidget);
        expect(find.byType(DashboardPage), findsNothing);
        final list = _navList(tester, false);
        final homeRect = list.itemRect(0)!;
        final devicesRect = list.itemRect(1)!;
        _expectRectClose(list.highlightRect, homeRect);
        expect(focusNode.hasPrimaryFocus, isTrue);
        await tester.pump(const Duration(milliseconds: 100));
        final mid = list.highlightRect!;
        expect(mid.top, greaterThan(homeRect.top));
        expect(mid.top, lessThan(devicesRect.top));
        expect(focusNode.hasPrimaryFocus, isTrue);
        await tester.pumpAndSettle();
        _expectRectClose(list.highlightRect, devicesRect);
        expect(focusNode.hasPrimaryFocus, isTrue);

        await tester.tap(_itemFinder(false, P2WlanSection.interconnect));
        await tester.pump();
        expect(find.byType(RoomsPage), findsOneWidget);
        expect(find.byType(NodesPage), findsNothing);
        await tester.pumpAndSettle();
        await tester.pumpWidget(const SizedBox.shrink());
        fixture.dispose();
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    },
  );

  testWidgets(
    'large text, scrolling and width scaling keep highlight aligned',
    (tester) async {
      _setView(tester, const Size(866, 575));
      for (final rail in [false, true]) {
        final fixture = await _fixture(tester, initial: P2WlanSection.settings);
        await tester.pumpWidget(
          _sidebarHost(fixture, rail: rail, textScale: 2.0, height: 500),
        );
        await tester.pumpAndSettle();
        final list = _navList(tester, rail);
        final selectedRect = _actualItemRect(
          tester,
          rail,
          P2WlanSection.settings,
        );
        _expectRectClose(list.highlightRect, selectedRect);
        final scrollable = find
            .descendant(
              of: find.byType(rail ? AppNavRail : DesktopSidebar),
              matching: find.byType(Scrollable),
            )
            .first;
        await tester.scrollUntilVisible(
          _itemFinder(rail, P2WlanSection.settings),
          80,
          scrollable: scrollable,
        );
        await tester.pumpAndSettle();
        final scrolledRect = _actualItemRect(
          tester,
          rail,
          P2WlanSection.settings,
        );
        _expectRectClose(list.highlightRect, scrolledRect);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
        fixture.dispose();
      }

      debugDefaultTargetPlatformOverride = TargetPlatform.linux;
      try {
        final shellFixture = await _fixture(tester);
        await tester.pumpWidget(_shellHost(shellFixture));
        await tester.pumpAndSettle();
        expect(find.byType(DesktopSidebar), findsOneWidget);
        tester.view.physicalSize = const Size(700, 575);
        await tester.pumpAndSettle();
        expect(find.byType(AppNavRail), findsOneWidget);
        final railList = _navList(tester, true);
        _expectRectClose(
          railList.highlightRect,
          _actualItemRect(tester, true, P2WlanSection.home),
        );
        tester.view.physicalSize = const Size(866, 575);
        await tester.pumpAndSettle();
        expect(find.byType(DesktopSidebar), findsOneWidget);
        final desktopList = _navList(tester, false);
        _expectRectClose(
          desktopList.highlightRect,
          _actualItemRect(tester, false, P2WlanSection.home),
        );
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
        shellFixture.dispose();
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    },
  );

  testWidgets('reduced motion snaps highlight and keeps no ticker running', (
    tester,
  ) async {
    _setView(tester, const Size(866, 575));
    for (final rail in [false, true]) {
      final fixture = await _fixture(tester);
      await tester.pumpWidget(
        _sidebarHost(fixture, rail: rail, reducedMotion: true),
      );
      await tester.pumpAndSettle();
      final list = _navList(tester, rail);
      _expectRectClose(
        list.highlightRect,
        _actualItemRect(tester, rail, P2WlanSection.home),
      );
      expect(tester.binding.transientCallbackCount, 0);
      fixture.selected.value = P2WlanSection.settings;
      await tester.pump();
      _expectRectClose(
        list.highlightRect,
        _actualItemRect(tester, rail, P2WlanSection.settings),
      );
      expect(tester.binding.transientCallbackCount, 0);
      await tester.pump(const Duration(milliseconds: 100));
      _expectRectClose(
        list.highlightRect,
        _actualItemRect(tester, rail, P2WlanSection.settings),
      );
      expect(tester.binding.transientCallbackCount, 0);
      await tester.pumpWidget(const SizedBox.shrink());
      fixture.dispose();
    }
  });
}
