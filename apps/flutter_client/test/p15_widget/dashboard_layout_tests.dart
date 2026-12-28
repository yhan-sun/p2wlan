part of '../p15_widget_test.dart';

void _registerDashboardLayoutTests() {
  for (final width in [630.0, 1100.0]) {
    testWidgets('desktop offline Home focuses on connection at $width', (
      tester,
    ) async {
      await tester.binding.setSurfaceSize(Size(width, 590));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final api = _FakeDiagnosticsApi(health: false);
      final stores = (await tester.runAsync(() => _makeStores(api: api)))!;
      addTearDown(stores.dispose);
      await stores.statusStore.refresh();
      var rooms = 0;
      var troubleshooting = 0;
      await tester.pumpWidget(
        _DesignSystemHost(
          dark: width < 700,
          child: Builder(
            builder: (context) => MediaQuery(
              data: MediaQuery.of(
                context,
              ).copyWith(textScaler: TextScaler.linear(width < 700 ? 1.5 : 1)),
              child: DashboardPage(
                settingsStore: stores.settingsStore,
                statusStore: stores.statusStore,
                capabilities: PlatformCapabilities.fromPlatform('macos'),
                showHeader: false,
                onOpenRooms: () => rooms++,
                onOpenTroubleshooting: () => troubleshooting++,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final card = find.byKey(const Key('home-offline-connection-card'));
      final room = find.descendant(
        of: card,
        matching: find.byKey(const Key('home-open-rooms')),
      );
      final start = find.descendant(
        of: card,
        matching: find.byKey(const Key('dashboard-start-button')),
      );
      // First design stopped home has one primary start action; room selection
      // stays reachable from Rooms navigation.
      expect(room, findsNothing);
      expect(start, findsOneWidget);
      expect(find.byKey(const Key('home-live-direct')), findsNothing);
      expect(find.byKey(const Key('home-live-relay')), findsNothing);
      // The shared header owns troubleshooting; the stopped empty state must
      // not repeat the same recovery link inside the page body.
      expect(
        find.byKey(const Key('home-offline-troubleshooting')),
        findsNothing,
      );
      expect(troubleshooting, 0);
      expect(rooms, 0);
      expect(tester.takeException(), isNull);

      // A reachable service with a missing snapshot is not a stopped network.
      api.health = true;
      await stores.statusStore.refresh();
      await tester.pumpAndSettle();
      expect(card, findsNothing);
      final details = find.byKey(const Key('home-connection-details'));
      await tester.ensureVisible(details);
      await tester.tap(details);
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('home-live-direct')), findsOneWidget);
      expect(tester.takeException(), isNull);
    }, variant: const TargetPlatformVariant({TargetPlatform.macOS}));
  }

  for (final dark in [false, true]) {
    for (final spec in const [
      (width: 1280.0, scale: 1.0, zh: false, sideBySide: true),
      (width: 390.0, scale: 1.0, zh: true, sideBySide: false),
      (width: 320.0, scale: 2.0, zh: false, sideBySide: false),
      (width: 1280.0, scale: 2.0, zh: true, sideBySide: false),
    ]) {
      testWidgets('Home layout ${spec.width} scale ${spec.scale} dark $dark', (
        tester,
      ) async {
        await tester.binding.setSurfaceSize(Size(spec.width, 1000));
        addTearDown(() => tester.binding.setSurfaceSize(null));
        final stores = await _smokeStores(tester);
        addTearDown(stores.dispose);
        var deviceVisits = 0;
        await tester.pumpWidget(
          _DesignSystemHost(
            dark: dark,
            child: Builder(
              builder: (context) => MediaQuery(
                data: MediaQuery.of(context)
                    .copyWith(textScaler: TextScaler.linear(spec.scale)),
                child: AppStringsScope(
                  strings: AppStrings.fromCode(spec.zh ? 'zh' : 'en'),
                  child: DashboardPage(
                    settingsStore: stores.settingsStore,
                    statusStore: stores.statusStore,
                    onOpenRooms: () {},
                    onOpenDevices: () => deviceVisits++,
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);

        final devices = tester.getRect(
          find.byKey(const Key('home-devices-panel')),
        );
        final traffic = tester.getRect(
          find.byKey(const Key('home-traffic-panel')),
        );
        if (spec.sideBySide) {
          expect(devices.top, traffic.top);
          expect(devices.right, lessThan(traffic.left));
        } else {
          expect(devices.bottom, lessThan(traffic.top));
        }

        // The duplicate header room shortcut is removed; room navigation
        // remains in the shell while the device preview keeps its real action.
        expect(find.byKey(const Key('home-room-shortcut')), findsNothing);
        final allDevices = find.byKey(const Key('home-view-all-devices'));
        await tester.ensureVisible(allDevices);
        await tester.pumpAndSettle();
        await tester.tap(allDevices);
        expect(deviceVisits, 1);
        expect(tester.takeException(), isNull);
      });
    }
    testWidgets('sidebar keyboard focus and activation dark $dark', (
      tester,
    ) async {
      final stores = await _smokeStores(tester);
      addTearDown(stores.dispose);
      P2WlanSection? visited;
      await tester.pumpWidget(
        _DesignSystemHost(
          dark: dark,
          child: Align(
            alignment: Alignment.centerLeft,
            child: DesktopSidebar(
              selected: P2WlanSection.home,
              strings: AppStrings.fromCode('en'),
              statusStore: stores.statusStore,
              onSelect: (section) => visited = section,
              onFooterTap: () {},
            ),
          ),
        ),
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pumpAndSettle();
      final home = find.byKey(const ValueKey('sidebar-home'));
      final container = tester.widget<Container>(
        find.descendant(of: home, matching: find.byType(Container)).first,
      );
      final foreground = container.foregroundDecoration! as BoxDecoration;
      final theme = dark ? AppTheme.darkTheme : AppTheme.lightTheme;
      expect(
        (foreground.border! as Border).top.color,
        theme.colorScheme.primary,
      );
      // The ring is painted in the foreground and never shifts geometry.
      expect(container.decoration, isA<BoxDecoration>());
      expect((container.decoration! as BoxDecoration).border, isNull);
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(visited, P2WlanSection.devices);
      expect(tester.takeException(), isNull);
    });
  }
}
