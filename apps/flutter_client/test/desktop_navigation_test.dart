import 'dart:io';
import 'dart:ui' show PointerDeviceKind, Tristate;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:p2wlan_flutter_client/app/app_strings.dart';
import 'package:p2wlan_flutter_client/app/app_theme.dart';
import 'package:p2wlan_flutter_client/app/navigation.dart';
import 'package:p2wlan_flutter_client/app/navigation_model.dart';
import 'package:p2wlan_flutter_client/app/p2wlan_colors.dart';
import 'package:p2wlan_flutter_client/core/api/diagnostics_api.dart';
import 'package:p2wlan_flutter_client/core/models/diagnostics_models.dart';
import 'package:p2wlan_flutter_client/core/security/secure_token_repository.dart';
import 'package:p2wlan_flutter_client/core/state/settings_store.dart';
import 'package:p2wlan_flutter_client/core/state/status_store.dart';
import 'package:p2wlan_flutter_client/shared/widgets/app_nav_rail.dart';
import 'package:p2wlan_flutter_client/shared/widgets/desktop_sidebar.dart';
import 'package:p2wlan_flutter_client/shared/widgets/app_hover.dart';
import 'package:p2wlan_flutter_client/shared/widgets/sidebar_item.dart';

class _NavigationStatusStore extends StatusStore {
  _NavigationStatusStore(SettingsStore settings)
    : super(
        settingsStore: settings,
        diagnosticsApi: DiagnosticsApi(),
        enableFreshnessTimer: false,
        enableEventPolling: false,
      );

  int refreshCalls = 0;

  @override
  DateTime? get lastSuccessfulStatusAt => DateTime(2026, 1, 1, 14, 32);

  @override
  Future<void> refresh({bool silent = false}) async => refreshCalls++;

  final _snapshot = DiagnosticsSnapshot.fromJson({
    'network_id': 'demo-network',
    'health': {'status': 'degraded'},
  });

  @override
  DiagnosticsSnapshot get snapshot => _snapshot;
  @override
  bool get daemonReachable => true;
  @override
  bool get healthReachable => true;
}

Future<(_NavigationStatusStore, VoidCallback)> _stores(
  WidgetTester tester,
) async {
  final directory = (await tester.runAsync(
    () => Directory.systemTemp.createTemp('p2wlan-navigation-test-'),
  ))!;
  final settings = SettingsStore(
    settingsFile: File('${directory.path}/settings.json'),
    tokenRepository: InMemorySecureTokenRepository(),
  );
  await tester.runAsync(settings.load);
  final status = _NavigationStatusStore(settings);
  return (
    status,
    () {
      status.dispose();
      settings.dispose();
      directory.deleteSync(recursive: true);
    },
  );
}

Widget _host(Widget child, {double textScale = 1, ThemeData? theme}) =>
    MaterialApp(
      theme: theme ?? AppTheme.lightTheme,
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context)
            .copyWith(textScaler: TextScaler.linear(textScale)),
        child: child!,
      ),
      home: Scaffold(
        appBar: AppBar(toolbarHeight: 32),
        body: Row(
          children: [
            child,
            const VerticalDivider(width: 1),
            const Expanded(child: SizedBox()),
          ],
        ),
      ),
    );

Future<void> _activateWithKeyboard(WidgetTester tester, Finder target) async {
  final content = find
      .descendant(of: target, matching: find.byType(ExcludeSemantics))
      .last;
  Focus.of(tester.element(content)).requestFocus();
  await tester.pump();
  await tester.sendKeyEvent(LogicalKeyboardKey.enter);
  await tester.pump();
}

void main() {
  testWidgets('short desktop at large text keeps title and brand intact', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    tester.view.physicalSize = const Size(800, 600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final (status, dispose) = await _stores(tester);
    addTearDown(dispose);
    await tester.runAsync(() => status.settingsStore.updateLanguageCode('en'));
    final strings = AppStrings.fromCode('en');
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.darkTheme.copyWith(platform: TargetPlatform.macOS),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: const TextScaler.linear(1.5)),
          child: child!,
        ),
        home: AppStringsScope(
          strings: strings,
          child: P2WlanShell(
            settingsStore: status.settingsStore,
            statusStore: status,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('sidebar-settings')));
    await tester.pumpAndSettle();
    final header = find.byKey(const Key('desktop-page-heading'));
    expect(find.text(strings.settingsSectionGeneral), findsOneWidget);
    expect(header, findsOneWidget);
    expect(tester.getRect(header).bottom, lessThan(95));
    expect(
      find.descendant(
        of: header,
        matching: find.text(strings.shellSettingsSubtitle),
      ),
      findsNothing,
    );
    final brand = find.descendant(
      of: find.byKey(const Key('desktop-sidebar-brand')),
      matching: find.text(strings.appName),
    );
    expect(brand, findsOneWidget);
    expect(
      tester.renderObject<RenderParagraph>(brand).didExceedMaxLines,
      isFalse,
    );
    expect(tester.takeException(), isNull);
    debugDefaultTargetPlatformOverride = null;
  });

  for (final dark in [false, true]) {
    testWidgets('sidebar mouse hover stays within its palette dark=$dark', (
      tester,
    ) async {
      final (store, dispose) = await _stores(tester);
      addTearDown(dispose);
      final theme = dark ? AppTheme.darkTheme : AppTheme.lightTheme;
      final colors = theme.extension<P2WlanColors>()!;
      final activations = <P2WlanSection>[];
      await tester.pumpWidget(
        _host(
          DesktopSidebar(
            selected: P2WlanSection.home,
            strings: AppStrings.fromCode('en'),
            statusStore: store,
            onSelect: activations.add,
            onFooterTap: () {},
          ),
          theme: theme,
        ),
      );
      final devices = find.byKey(const ValueKey('sidebar-devices'));
      final rooms = find.byKey(const ValueKey('sidebar-interconnect'));
      Color rawFill(Finder row) {
        final surface = find
            .descendant(of: row, matching: find.byType(AppHoverSurface))
            .first;
        final container = tester.widget<Container>(
          find.descendant(of: surface, matching: find.byType(Container)).first,
        );
        return (container.decoration! as BoxDecoration).color!;
      }

      Color visibleFill(Finder row) {
        return Color.alphaBlend(rawFill(row), colors.surfaceMuted);
      }

      final hoverTint = SidebarItem.hoverTint(colors, dark: dark);
      final rest = colors.surfaceMuted.computeLuminance();
      final hover = colors.hoverSurface.computeLuminance();
      final low = rest < hover ? rest : hover;
      final high = rest > hover ? rest : hover;
      void expectPalette(Finder row) {
        final fill = rawFill(row);
        expect(fill.a, inInclusiveRange(0, hoverTint.a + .00001));
        expect(
          visibleFill(row).computeLuminance(),
          inInclusiveRange(low - .00001, high + .00001),
          reason: 'Hover must not flash darker or brighter than either surface',
        );
      }

      void expectRest(Finder row) =>
          expect(visibleFill(row), colors.surfaceMuted);
      void expectHover(Finder row) => expect(
        visibleFill(row),
        Color.alphaBlend(hoverTint, colors.surfaceMuted),
      );
      void expectBetween(Finder row) {
        expectPalette(row);
        final alpha = rawFill(row).a;
        expect(alpha, greaterThan(0), reason: 'fade must be visible mid-way');
        expect(
          alpha,
          lessThan(hoverTint.a),
          reason: 'fade must not snap straight to full hover',
        );
      }

      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: const Offset(250, 65));
      // Enter: 130 ms continuous fade with a real intermediate frame.
      expectRest(devices);
      await mouse.moveTo(tester.getCenter(devices));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 24));
      expectBetween(devices);
      await tester.pump(const Duration(milliseconds: 40));
      expectBetween(devices);
      await tester.pumpAndSettle();
      expectHover(devices);

      // Leave: reverse continuously from the current value, no dead time.
      await mouse.moveTo(const Offset(250, 65));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 24));
      expectBetween(devices);
      await tester.pumpAndSettle();
      expectRest(devices);

      // Fast pass across rows: every intermediate frame stays inside the
      // palette and bounded by the hover tint alpha (no flash/stuck state).
      for (final row in [devices, rooms, devices, rooms]) {
        await mouse.moveTo(tester.getCenter(row));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 16));
        expectPalette(devices);
        expectPalette(rooms);
        await tester.pump(const Duration(milliseconds: 16));
        expectPalette(row);
      }
      await mouse.moveTo(const Offset(250, 65));
      await tester.pumpAndSettle();
      expectRest(devices);
      expectRest(rooms);

      // Sweep directly into the next item, then reverse before either
      // transition finishes. Both rows reverse from their current values.
      await mouse.moveTo(tester.getCenter(devices));
      await tester.pumpAndSettle();
      expectHover(devices);
      await mouse.moveTo(tester.getCenter(rooms));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 24));
      expectBetween(rooms);
      expectPalette(devices);
      await mouse.moveTo(
        Offset(tester.getTopLeft(devices).dx + 3, tester.getCenter(devices).dy),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 16));
      expectPalette(devices);
      expectPalette(rooms);
      await tester.pumpAndSettle();
      await tester.pump(const Duration(milliseconds: 700));
      expectHover(devices);
      expectRest(rooms);
      expect(find.byTooltip('Devices'), findsNothing);
      expect(find.text('Devices'), findsOneWidget);

      // Edge sweeps do not leave the row stuck or extend the fill.
      final edgeLeft = tester.getTopLeft(devices).dx;
      final edgeY = tester.getCenter(devices).dy;
      for (var pass = 0; pass < 3; pass++) {
        await mouse.moveTo(Offset(edgeLeft - 1, edgeY));
        await tester.pumpAndSettle();
        expectRest(devices);
        await mouse.moveTo(Offset(edgeLeft + 3, edgeY));
        await tester.pumpAndSettle();
        expectHover(devices);
      }

      await mouse.removePointer();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 24));
      expectBetween(devices);
      await tester.pumpAndSettle();
      expectRest(devices);

      // A click activates immediately, before the hover fade completes.
      await tester.tap(rooms, kind: PointerDeviceKind.mouse);
      expect(activations, [P2WlanSection.interconnect]);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets('compact rail shows its tooltip only after a deliberate hover', (
    tester,
  ) async {
    final (store, dispose) = await _stores(tester);
    addTearDown(dispose);
    await tester.pumpWidget(
      _host(
        AppNavRail(
          selected: P2WlanSection.home,
          iconOnly: true,
          strings: AppStrings.fromCode('en'),
          statusStore: store,
          onSelect: (_) {},
          onFooterTap: () {},
        ),
      ),
    );
    final target = find.byTooltip('Devices');
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: const Offset(250, 65));
    await mouse.moveTo(tester.getCenter(target));
    await tester.pump(const Duration(milliseconds: 150));
    expect(find.text('Devices'), findsNothing);
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpAndSettle();
    expect(find.text('Devices'), findsOneWidget);
    await mouse.removePointer();
    await tester.pumpAndSettle();
  });

  for (final surface in ['sidebar', 'rail-labels', 'rail-icons']) {
    testWidgets('$surface announces selection and keeps keyboard navigation', (
      tester,
    ) async {
      final handle = tester.ensureSemantics();
      try {
        final (store, dispose) = await _stores(tester);
        addTearDown(dispose);
        final strings = AppStrings.fromCode('en');
        final selected = <P2WlanSection>[];
        final navigation = surface == 'sidebar'
            ? DesktopSidebar(
                selected: P2WlanSection.devices,
                strings: strings,
                statusStore: store,
                onSelect: selected.add,
                onFooterTap: () {},
              )
            : AppNavRail(
                selected: P2WlanSection.devices,
                iconOnly: surface == 'rail-icons',
                strings: strings,
                statusStore: store,
                onSelect: selected.add,
                onFooterTap: () {},
              );
        await tester.pumpWidget(_host(navigation));
        await tester.pumpAndSettle();
        for (final section in P2WlanSection.primary) {
          final label = strings.sectionLabel(section.name);
          final item = find.bySemanticsLabel(label);
          expect(item, findsOneWidget);
          final data = tester.getSemantics(item).getSemanticsData();
          expect(data.label, label);
          expect(data.flagsCollection.isButton, isTrue);
          expect(
            data.flagsCollection.isSelected,
            section == P2WlanSection.devices
                ? Tristate.isTrue
                : Tristate.isFalse,
          );
          expect(data.hasAction(SemanticsAction.tap), isTrue);
        }
        await _activateWithKeyboard(
          tester,
          find.bySemanticsLabel(strings.settings),
        );
        expect(selected, [P2WlanSection.settings]);
        await tester.tap(find.bySemanticsLabel(strings.devices));
        expect(selected, [P2WlanSection.settings, P2WlanSection.devices]);
        expect(tester.takeException(), isNull);
      } finally {
        handle.dispose();
      }
    });
  }

  testWidgets(
    'desktop shell puts refresh beside the title and opens settings overview',
    (tester) async {
      tester.view.physicalSize = const Size(1440, 840);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final (status, dispose) = await _stores(tester);
      addTearDown(dispose);
      await tester.runAsync(
        () => status.settingsStore.updateLanguageCode('en'),
      );
      final strings = AppStrings.fromCode('en');
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.lightTheme,
          home: AppStringsScope(
            strings: strings,
            child: P2WlanShell(
              settingsStore: status.settingsStore,
              statusStore: status,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final heading = find.byKey(const Key('desktop-page-heading'));
      final refresh = find.descendant(
        of: heading,
        matching: find.byKey(const Key('shell-refresh')),
      );
      final sidebar = find.byKey(const Key('desktop-sidebar-surface'));
      expect(find.byType(AppBar), findsNothing);
      expect(tester.getSize(heading).width, 1040);
      expect(
        tester.getRect(heading).left,
        greaterThan(tester.getRect(sidebar).right),
      );
      final calls = status.refreshCalls;
      await tester.tap(refresh);
      await tester.pump();
      expect(status.refreshCalls, calls + 1);

      await tester.tap(find.byKey(const ValueKey('sidebar-settings')));
      await tester.pumpAndSettle();
      final rail = find.byKey(const Key('settings-category-rail'));
      expect(rail, findsOneWidget);
      expect(tester.getRect(rail).left, tester.getRect(heading).left);
      expect(
        find.byKey(const PageStorageKey('settings-general')),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const ValueKey('settings-rail-about')));
      await tester.pumpAndSettle();
      expect(rail, findsOneWidget);
      expect(
        find.byKey(const Key('desktop-settings-shortcuts')),
        findsOneWidget,
      );
      expect(find.byKey(const Key('settings-category-back')), findsNothing);
      expect(refresh, findsOneWidget);
      expect(tester.takeException(), isNull);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.macOS),
  );

  testWidgets(
    'compact desktop settings starts with categories and returns through a clear Back action',
    (tester) async {
      tester.view.physicalSize = const Size(751, 617);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final (status, dispose) = await _stores(tester);
      addTearDown(dispose);
      await tester.runAsync(
        () => status.settingsStore.updateLanguageCode('en'),
      );
      final strings = AppStrings.fromCode('en');
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.lightTheme,
          home: AppStringsScope(
            strings: strings,
            child: P2WlanShell(
              settingsStore: status.settingsStore,
              statusStore: status,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final heading = find.byKey(const Key('desktop-page-heading'));
      final settings = find.byKey(
        const PageStorageKey('settings-overview-list'),
      );
      final refresh = find.byKey(const Key('shell-refresh'));
      final back = find.byKey(const Key('settings-category-back'));
      final account = find.byKey(
        const ValueKey('settings-category-card-accountNetwork'),
      );
      final removedPicker = find.byKey(const Key('settings-category-picker'));
      await tester.tap(find.byKey(const ValueKey(P2WlanSection.settings)));
      await tester.pumpAndSettle();
      expect(settings.hitTestable(), findsOneWidget);
      expect(heading, findsOneWidget);
      expect(back, findsNothing);
      expect(refresh, findsOneWidget);
      expect(removedPicker, findsNothing);
      expect(find.text('Device name'), findsNothing);
      await tester.tap(account);
      await tester.pumpAndSettle();

      expect(heading, findsNothing);
      expect(settings, findsNothing);
      expect(back.hitTestable(), findsOneWidget);
      expect(
        find.descendant(of: back, matching: find.text('Back to settings')),
        findsOneWidget,
      );
      expect(find.text(strings.settingsSectionAccountNetwork), findsOneWidget);
      expect(removedPicker, findsNothing);
      expect(refresh, findsOneWidget);
      expect(tester.getCenter(back).dx, lessThan(tester.getCenter(refresh).dx));
      expect(
        tester.getCenter(back).dy,
        closeTo(tester.getCenter(refresh).dy, 1),
      );
      final calls = status.refreshCalls;
      await tester.tap(refresh);
      await tester.pumpAndSettle();
      expect(status.refreshCalls, calls + 1);
      await tester.tap(back);
      await tester.pumpAndSettle();
      expect(back, findsNothing);
      expect(heading, findsOneWidget);
      expect(account.hitTestable(), findsOneWidget);
      expect(refresh, findsOneWidget);
      expect(tester.takeException(), isNull);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.macOS),
  );

  testWidgets('800px sidebar footer keeps complete status at 200 percent', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(800, 628);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final handle = tester.ensureSemantics();
    try {
      final (store, dispose) = await _stores(tester);
      addTearDown(dispose);
      final strings = AppStrings.fromCode('en');
      var opened = false;
      Widget sidebar() => DesktopSidebar(
        selected: P2WlanSection.home,
        strings: strings,
        statusStore: store,
        onSelect: (_) {},
        onFooterTap: () => opened = true,
      );
      await tester.pumpWidget(_host(sidebar()));
      final footer = find.byKey(const Key('desktop-sidebar-status'));
      final ordinaryHeight = tester.getSize(footer).height;
      await tester.pumpWidget(_host(sidebar(), textScale: 2));
      await tester.pumpAndSettle();
      for (final label in [
        strings.home,
        strings.devices,
        strings.sectionLabel('interconnect'),
        strings.settings,
      ]) {
        final text = find.text(label);
        await tester.scrollUntilVisible(
          text,
          80,
          scrollable: find
              .descendant(
                of: find.byType(DesktopSidebar),
                matching: find.byType(Scrollable),
              )
              .first,
        );
        final paragraph = tester.renderObject<RenderParagraph>(text);
        expect(paragraph.didExceedMaxLines, isFalse, reason: label);
        expect(
          tester.getRect(text).right,
          lessThanOrEqualTo(DesktopSidebar.width),
        );
      }
      final footerRect = tester.getRect(footer);
      expect(
        tester.getSize(find.byType(DesktopSidebar)).width,
        DesktopSidebar.width,
      );
      expect(footerRect.height, greaterThan(ordinaryHeight));
      expect(footerRect.bottom, lessThanOrEqualTo(628));
      final textWidgets = find.descendant(
        of: footer,
        matching: find.byType(Text),
      );
      expect(textWidgets, findsNWidgets(2));
      final values = <String>[];
      for (final element in textWidgets.evaluate()) {
        final text = element.widget as Text;
        values.add(text.data!);
        expect(text.maxLines, isNull);
        final paragraph = element.renderObject! as RenderParagraph;
        expect(paragraph.didExceedMaxLines, isFalse);
        final rect = tester.getRect(find.byWidget(text));
        expect(rect.top, greaterThanOrEqualTo(footerRect.top));
        expect(rect.bottom, lessThanOrEqualTo(footerRect.bottom));
      }
      final tooltip = tester.widget<Tooltip>(
        find.descendant(of: footer, matching: find.byType(Tooltip)),
      );
      expect(
        tooltip.message,
        '${values[0]}\n${values[1]}\n${strings.openTroubleshooting}',
      );
      final footerSemantics = find.bySemanticsLabel(
        '${values[0]}, ${values[1]}',
      );
      expect(footerSemantics, findsOneWidget);
      final data = tester.getSemantics(footerSemantics).getSemanticsData();
      expect(data.flagsCollection.isButton, isTrue);
      expect(data.hint, strings.openTroubleshooting);
      expect(data.hasAction(SemanticsAction.tap), isTrue);
      await _activateWithKeyboard(tester, footerSemantics);
      expect(opened, isTrue);
      expect(tester.takeException(), isNull);
    } finally {
      handle.dispose();
    }
  });
}
