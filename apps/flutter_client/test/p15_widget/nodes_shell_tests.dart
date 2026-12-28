part of '../p15_widget_test.dart';

/// Full-shell Devices responsive-boundary tests.
///
/// These run through the real [P2WlanShell] (sidebar + page scaffold), not a
/// standalone [NodesPage], so the interaction is measured through the actual
/// shell chrome at each responsive boundary. All widths use the same compact
/// list-first interaction: tap a device to open its details.
void _registerNodesShellTests() {
  Future<void> pumpShell(
    WidgetTester tester,
    Size size, {
    PlatformCapabilities? capabilities,
  }) async {
    await tester.binding.setSurfaceSize(size);
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final stores = await _smokeStores(tester);
    addTearDown(stores.dispose);
    await tester.pumpWidget(
      _DesignSystemHost(
        dark: false,
        child: P2WlanShell(
          settingsStore: stores.settingsStore,
          statusStore: stores.statusStore,
          capabilities:
              capabilities ?? PlatformCapabilities.fromPlatform('macos'),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> goToDevices(WidgetTester tester) async {
    final sidebarItem = find.descendant(
      of: find.byType(DesktopSidebar),
      matching: find.text('Devices'),
    );
    final railItem = find.descendant(
      of: find.byType(AppNavRail),
      matching: find.text('Devices'),
    );
    final bottomItem = find.descendant(
      of: find.byType(NavigationBar),
      matching: find.text('Devices'),
    );
    final target = sidebarItem.evaluate().isNotEmpty
        ? sidebarItem
        : railItem.evaluate().isNotEmpty
        ? railItem
        : bottomItem;
    expect(target, findsOneWidget);
    await tester.tap(target);
    await tester.pumpAndSettle();
  }

  testWidgets('full shell at 1280x800 opens device details on demand', (
    tester,
  ) async {
    await pumpShell(tester, const Size(1280, 800));
    // Shell chrome is present and the desktop sidebar is the navigation.
    expect(find.byType(DesktopSidebar), findsOneWidget);

    await goToDevices(tester);

    expect(find.byKey(const Key('nodes-detail-pane')), findsNothing);
    expect(find.byType(Dialog), findsNothing);

    await tester.tap(find.byKey(const Key('node-row-peer-direct-001')));
    await tester.pumpAndSettle();
    expect(find.byType(Dialog), findsNothing);
    expect(find.byKey(const Key('nodes-detail-pane')), findsOneWidget);
    await tester.tap(find.byKey(const Key('nodes-detail-close')));
    await tester.pumpAndSettle();
    expect(find.byType(NodesPage), findsOneWidget);
    expect(find.byType(DashboardPage), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('full shell at 1440x900 opens device details on demand', (
    tester,
  ) async {
    await pumpShell(tester, const Size(1440, 900));
    await goToDevices(tester);

    expect(find.byType(DesktopSidebar), findsOneWidget);
    expect(find.byKey(const Key('nodes-detail-pane')), findsNothing);
    expect(find.byType(Dialog), findsNothing);

    await tester.tap(find.byKey(const Key('node-row-peer-direct-001')));
    await tester.pumpAndSettle();
    expect(find.byType(Dialog), findsNothing);
    expect(find.byKey(const Key('nodes-detail-pane')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('full shell at 900x1000 keeps Devices list + dialog', (
    tester,
  ) async {
    await pumpShell(tester, const Size(900, 1000));
    await goToDevices(tester);

    // Medium shell at 900 uses the list + detail dialog presentation.
    expect(find.byType(AppNavRail), findsOneWidget);
    expect(find.byType(DesktopSidebar), findsNothing);
    expect(find.byKey(const Key('nodes-detail-pane')), findsNothing);

    await tester.tap(find.byKey(const Key('node-row-peer-direct-001')));
    await tester.pumpAndSettle();
    expect(find.byType(Dialog), findsWidgets);
    expect(find.byKey(const Key('nodes-mobile-detail')), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('full shell at 1200x800 docks detail without covering Devices', (
    tester,
  ) async {
    await pumpShell(tester, const Size(1200, 800));
    await goToDevices(tester);

    // The wide shell still keeps the first level quiet.
    expect(find.byType(DesktopSidebar), findsOneWidget);
    expect(find.byKey(const Key('nodes-detail-pane')), findsNothing);

    // Selecting a peer keeps both the catalog and the detail interactive.
    await tester.tap(find.byKey(const Key('node-row-peer-direct-001')));
    await tester.pumpAndSettle();
    expect(find.byType(Dialog), findsNothing);
    final pane = find.byKey(const Key('nodes-detail-pane'));
    expect(pane, findsOneWidget);
    final relay = find.byKey(const Key('node-row-peer-relay-002'));
    expect(relay.hitTestable(), findsOneWidget);
    expect(
      tester.getRect(relay).right,
      lessThanOrEqualTo(tester.getRect(pane).left),
    );
    await tester.tap(relay);
    await tester.pumpAndSettle();
    expect(
      find.byKey(const Key('node-detail-copy-ip-peer-relay-002')),
      findsOneWidget,
    );
    expect(
      find.byKey(const Key('node-detail-copy-ip-peer-direct-001')),
      findsNothing,
    );

    await tester.binding.setSurfaceSize(const Size(800, 700));
    await tester.pumpAndSettle();
    expect(pane, findsOneWidget);
    expect(relay.hitTestable(), findsNothing);
    expect(
      find.byKey(const Key('node-detail-copy-ip-peer-relay-002')),
      findsOneWidget,
    );
    await tester.binding.setSurfaceSize(const Size(1200, 800));
    await tester.pumpAndSettle();
    expect(relay.hitTestable(), findsOneWidget);

    // The in-page Inspector is popped before the shell is allowed to leave Devices.
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(pane, findsNothing);
    expect(find.byType(NodesPage), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('full shell at 700x1000 uses compact page, never an inspector', (
    tester,
  ) async {
    await pumpShell(tester, const Size(700, 1000));
    await goToDevices(tester);

    // A narrow desktop still uses a contained dialog. Window width must not
    // turn a desktop app into a sparse full-window mobile route.
    expect(find.byType(AppNavRail), findsOneWidget);
    expect(find.byType(DesktopSidebar), findsNothing);
    expect(find.byKey(const Key('nodes-detail-pane')), findsNothing);

    await tester.tap(find.byKey(const Key('node-row-peer-direct-001')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('nodes-mobile-detail')), findsNothing);
    expect(find.byType(Dialog), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('full shell at 390x844 opens full-screen device detail', (
    tester,
  ) async {
    await pumpShell(
      tester,
      const Size(390, 844),
      capabilities: PlatformCapabilities.fromPlatform('android'),
    );
    await goToDevices(tester);

    // Compact phone shell: bottom navigation, no rail, no sidebar, no pane.
    expect(find.byType(NavigationBar), findsOneWidget);
    expect(find.byType(AppNavRail), findsNothing);
    expect(find.byType(DesktopSidebar), findsNothing);
    expect(find.byKey(const Key('nodes-detail-pane')), findsNothing);

    await tester.tap(find.byKey(const Key('node-row-peer-direct-001')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('nodes-mobile-detail')), findsOneWidget);
    expect(find.byType(Dialog), findsNothing);

    // Android's hardware/system back unwinds the secondary page and keeps the
    // app shell alive instead of exiting the application.
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('nodes-mobile-detail')), findsNothing);
    expect(find.byType(NavigationBar), findsOneWidget);
    expect(find.byType(P2WlanShell), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('mobile Home preview opens detail above Home, not Devices', (
    tester,
  ) async {
    await pumpShell(
      tester,
      const Size(390, 844),
      capabilities: PlatformCapabilities.fromPlatform('android'),
    );

    final oldHome = tester.state(find.byType(DashboardPage));
    await tester.tap(find.byKey(const Key('home-device-row-peer-direct-001')));
    await tester.pumpAndSettle();
    expect(find.byType(NodesPage, skipOffstage: false), findsNothing);
    expect(find.byKey(const Key('nodes-mobile-detail')), findsOneWidget);
    expect(
      find.byKey(const Key('node-detail-speedtest-peer-direct-001')),
      findsOneWidget,
    );
    // The full-screen detail is a route above the shell; the shell navigation
    // bar is restored when the system back action pops this route.
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(tester.state(find.byType(DashboardPage)), same(oldHome));
    expect(find.byType(NodesPage), findsNothing);
    expect(find.byType(NavigationBar), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
