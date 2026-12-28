part of '../p15_widget_test.dart';

void _registerNodesTests() {
  testWidgets(
    'Nodes mobile uses remote-management state without fake local offline node',
    (tester) async {
      final stores = (await tester.runAsync(
        () => _makeStores(api: _FakeDiagnosticsApi(health: false)),
      ))!;
      addTearDown(stores.dispose);

      await tester.pumpWidget(
        _TestApp(
          child: NodesPage(
            settingsStore: stores.settingsStore,
            statusStore: stores.statusStore,
            capabilities: PlatformCapabilities.fromPlatform('ios'),
          ),
        ),
      );

      expect(find.text('Mobile management mode'), findsOneWidget);
      expect(find.text('This device'), findsNothing);
      expect(find.byKey(const Key('nodes-local-row')), findsNothing);
      expect(find.byKey(const Key('nodes-search-field')), findsNothing);
      expect(find.text('Cannot reach local service'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('Nodes renders local device and a continuous device list', (
    tester,
  ) async {
    final snapshot = (await tester.runAsync(_loadFixtureSnapshot))!;
    final stores = (await tester.runAsync(
      () => _makeStores(
        api: _FakeDiagnosticsApi(health: true, snapshot: snapshot),
        authToken: 'token',
        deviceName: 'studio-mac',
      ),
    ))!;
    addTearDown(stores.dispose);

    await stores.statusStore.refresh();
    await tester.pumpWidget(
      _TestApp(
        child: NodesPage(
          settingsStore: stores.settingsStore,
          statusStore: stores.statusStore,
        ),
      ),
    );

    // The local card stays separate from the other devices.
    expect(find.text('This device'), findsOneWidget);
    expect(find.text('studio-mac'), findsOneWidget);
    expect(find.byKey(const Key('nodes-local-row')), findsOneWidget);

    // Desktop uses a status segment next to search and sort.
    expect(find.byKey(const Key('nodes-search-field')), findsOneWidget);
    for (final name in ['all', 'online', 'offline']) {
      expect(find.byKey(Key('nodes-filter-$name')), findsOneWidget);
    }
    expect(find.byKey(const Key('nodes-filter-button')), findsNothing);
    expect(find.byKey(const Key('nodes-sort-button')), findsOneWidget);
    expect(find.text('2 online  ·  0 offline'), findsOneWidget);

    // Continuous list: no group headers, judgment columns only.
    expect(find.text('direct-laptop'), findsOneWidget);
    expect(find.text('relay-nas'), findsOneWidget);
    expect(find.byKey(const Key('node-row-peer-direct-001')), findsOneWidget);
    expect(find.byKey(const Key('node-row-peer-relay-002')), findsOneWidget);
    expect(find.text('Direct devices'), findsNothing);
    expect(find.text('Offline devices'), findsNothing);

    // First level never shows Node ID or the app version.
    expect(find.text('Node ID'), findsNothing);
    expect(find.text('1.0.0'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Nodes keeps peer list readable on narrow screens', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final snapshot = (await tester.runAsync(_loadFixtureSnapshot))!;
    final stores = (await tester.runAsync(
      () => _makeStores(
        api: _FakeDiagnosticsApi(health: true, snapshot: snapshot),
      ),
    ))!;
    addTearDown(stores.dispose);

    await tester.runAsync(
      () => stores.settingsStore.updateSettings(
        stores.settingsStore.settings.copyWith(deviceName: 'studio-mac'),
      ),
    );
    await stores.statusStore.refresh();
    await tester.pumpWidget(
      _TestApp(
        child: NodesPage(
          settingsStore: stores.settingsStore,
          statusStore: stores.statusStore,
          capabilities: PlatformCapabilities.fromPlatform('android'),
        ),
      ),
    );

    expect(find.text('direct-laptop'), findsOneWidget);
    expect(find.text('10.20.0.11'), findsOneWidget);
    expect(
      tester.getTopLeft(find.text('10.20.0.11')).dy,
      greaterThan(tester.getTopLeft(find.text('direct-laptop')).dy),
    );
    expect(find.byKey(const Key('nodes-search-field')), findsOneWidget);
    expect(
      tester.getSize(find.byKey(const Key('node-row-peer-direct-001'))).height,
      lessThan(100),
    );
    expect(
      tester.widget<Text>(find.text('direct-laptop')).style!.fontSize,
      greaterThanOrEqualTo(14),
    );
    // No inspector on mobile, no overflow menu on mobile rows.
    expect(find.byKey(const Key('nodes-detail-pane')), findsNothing);
    expect(find.byTooltip('Device actions'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Nodes shows peer RTT for online relay peers', (tester) async {
    final snapshot = (await tester.runAsync(() async {
      final raw = jsonDecode(
        await File('test/fixtures/status_connected.json').readAsString(),
      ) as Map<String, dynamic>;
      final relaySelection = raw['relay_selection'] as Map<String, dynamic>;
      relaySelection['selected_rtt_ewma_ms'] = 25;
      relaySelection['selected_last_pong_rtt_ms'] = 19;
      final peers = raw['peers'] as List<dynamic>;
      final relayPeer = peers.cast<Map<String, dynamic>>().firstWhere(
        (peer) => peer['node_id'] == 'peer-relay-002',
      );
      relayPeer['online'] = true;
      relayPeer['state'] = 'relay';
      relayPeer['active_path'] = 'relay';
      (relayPeer['direct'] as Map<String, dynamic>)['latency_ms'] = null;
      (relayPeer['direct'] as Map<String, dynamic>)['rtt_ewma_ms'] = null;
      (relayPeer['relay'] as Map<String, dynamic>)['latency_ms'] = 58;
      (relayPeer['relay'] as Map<String, dynamic>)['rtt_ewma_ms'] = 52;
      return DiagnosticsSnapshot.fromJson(raw);
    }))!;
    final stores = (await tester.runAsync(
      () => _makeStores(
        api: _FakeDiagnosticsApi(health: true, snapshot: snapshot),
      ),
    ))!;
    addTearDown(stores.dispose);

    await stores.statusStore.refresh();
    await tester.pumpWidget(
      _TestApp(
        child: NodesPage(
          settingsStore: stores.settingsStore,
          statusStore: stores.statusStore,
        ),
      ),
    );

    expect(find.text('relay-nas'), findsOneWidget);
    // The cover keeps the useful path and latency visible.
    expect(find.text('Relay'), findsOneWidget);
    expect(find.text('52 ms'), findsOneWidget);
    expect(find.text('25 ms'), findsNothing);

    await tester.tap(find.byKey(const Key('node-row-peer-relay-002')));
    await tester.pumpAndSettle();
    expect(find.byType(Dialog), findsOneWidget);
    expect(
      find.descendant(of: find.byType(Dialog), matching: find.text('52 ms')),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('Desktop device list aligns columns and exposes row actions', (
    tester,
  ) async {
    // 632 logical pixels matches the list area in an 889px window with
    // the full desktop sidebar. Account for the Nodes page's outer gutters.
    tester.view.physicalSize = const Size(696, 690);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final base = (await tester.runAsync(_loadFixtureSnapshot))!;
    final snapshot = _snapshotWithPeers(base, _searchPeerFixtures());
    final stores = (await tester.runAsync(
      () => _makeStores(
        api: _FakeDiagnosticsApi(health: true, snapshot: snapshot),
      ),
    ))!;
    addTearDown(stores.dispose);
    await stores.statusStore.refresh();
    await tester.pumpWidget(
      _TestApp(
        child: NodesPage(
          settingsStore: stores.settingsStore,
          statusStore: stores.statusStore,
          capabilities: PlatformCapabilities.fromPlatform('macos'),
        ),
      ),
    );

    final first = find.byKey(const Key('node-row-node-laptop'));
    final second = find.byKey(const Key('node-row-node-nas'));
    Finder within(Finder row, String text) =>
        find.descendant(of: row, matching: find.text(text));
    final name = within(first, 'Laptop');
    final ip = within(first, '10.20.0.31');
    final otherIp = within(second, '10.20.0.33');
    expect(first, findsOneWidget);
    expect(name, findsOneWidget);
    expect(ip, findsOneWidget);
    expect(otherIp, findsOneWidget);
    expect(find.text('RTT'), findsOneWidget);
    expect(tester.getTopLeft(ip).dx, closeTo(tester.getTopLeft(otherIp).dx, 1));
    expect(tester.getCenter(name).dy, closeTo(tester.getCenter(ip).dy, 30));
    final button = find.byKey(const Key('node-actions-node-laptop'));
    expect(button, findsOneWidget);
    await tester.tap(button);
    await tester.pumpAndSettle();
    expect(find.text('Copy virtual IP'), findsOneWidget);
    expect(find.byType(Dialog), findsNothing);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();

    tester.view.physicalSize = const Size(460, 690);
    await tester.pumpAndSettle();
    expect(find.text('RTT'), findsNothing);
    expect(name, findsOneWidget);
    expect(ip, findsOneWidget);
    expect(tester.getCenter(name).dy, lessThan(tester.getCenter(ip).dy));
    expect(button, findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Nodes offline peers show offline and never a stale path', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(800, 1200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final snapshot = (await tester.runAsync(() async {
      final raw = jsonDecode(
        await File('test/fixtures/status_connected.json').readAsString(),
      ) as Map<String, dynamic>;
      final peers = raw['peers'] as List<dynamic>;
      for (final peer in peers.cast<Map<String, dynamic>>()) {
        final direct = peer['direct'] as Map<String, dynamic>;
        direct['last_error'] = null;
      }
      peers.addAll([
        {
          'node_id': 'offline-errored-001',
          'device_name': 'offline-with-error',
          'virtual_ip': '10.20.0.20',
          'online': false,
          'last_seen': DateTime.now()
              .subtract(const Duration(hours: 2, minutes: 30))
              .millisecondsSinceEpoch,
          'state': 'closed',
          'active_path': null,
          'direct_type': 'unknown',
          'is_relay': false,
          'direct': {
            'last_error':
                'no direct probe ACK after 320 background UDP retry probes',
          },
          'relay': <String, dynamic>{},
        },
        {
          'node_id': 'offline-plain-002',
          'device_name': 'offline-plain',
          'virtual_ip': '10.20.0.21',
          'online': false,
          'last_seen': 0,
          'state': 'closed',
          'active_path': null,
          'direct_type': 'unknown',
          'is_relay': false,
          'direct': <String, dynamic>{},
          'relay': <String, dynamic>{},
        },
      ]);
      return DiagnosticsSnapshot.fromJson(raw);
    }))!;
    final stores = (await tester.runAsync(
      () => _makeStores(
        api: _FakeDiagnosticsApi(health: true, snapshot: snapshot),
      ),
    ))!;
    addTearDown(stores.dispose);

    await stores.statusStore.refresh();
    await tester.pumpWidget(
      _TestApp(
        child: NodesPage(
          settingsStore: stores.settingsStore,
          statusStore: stores.statusStore,
        ),
      ),
    );

    // No group headers: the offline peers live in the same continuous list.
    expect(find.text('Offline devices'), findsNothing);
    expect(find.text('offline-with-error'), findsOneWidget);
    expect(find.text('offline-plain'), findsOneWidget);

    // Offline wins: the cover never carries a stale Direct/Relay claim or a
    // fabricated latency.
    // Unavailable path and latency columns keep the same alignment.
    for (final id in ['offline-errored-001', 'offline-plain-002']) {
      final row = find.byKey(Key('node-row-$id'));
      expect(
        find.descendant(of: row, matching: find.text('Offline')),
        findsOneWidget,
      );
      expect(find.descendant(of: row, matching: find.text('—')), findsWidgets);
      expect(
        find.descendant(of: row, matching: find.textContaining('KB/s')),
        findsNothing,
      );
    }
    expect(
      tester
          .widget<Text>(
            find.byKey(const Key('node-last-seen-offline-errored-001')),
          )
          .data,
      '2 hours ago',
    );
    final unknown = tester.widget<Text>(
      find.byKey(const Key('node-last-seen-offline-plain-002')),
    );
    expect(unknown.data, '—');
    expect(unknown.semanticsLabel, 'Last seen: Unavailable');
    expect(find.text('Direct'), findsOneWidget);
    expect(find.text('Relay'), findsOneWidget);
    expect(find.text('10 ms'), findsNothing);

    // Raw lastError is not dumped into the list; a warning indicator is
    // shown instead. Technical detail remains available on demand.
    expect(
      find.text('no direct probe ACK after 320 background UDP retry probes'),
      findsNothing,
    );
    expect(find.byIcon(Icons.warning_amber_rounded), findsWidgets);

    await tester.tap(find.byKey(const Key('node-row-offline-errored-001')));
    await tester.pumpAndSettle();
    expect(find.byType(Dialog), findsOneWidget);
    expect(find.text('Offline'), findsWidgets);
    expect(find.text('Device is currently unreachable'), findsOneWidget);
    expect(
      find.text('no direct probe ACK after 320 background UDP retry probes'),
      findsNothing,
    );
    final issueDetails = find.byKey(const Key('nodes-issue-details-toggle'));
    await tester.ensureVisible(issueDetails);
    await tester.pumpAndSettle();
    await tester.tap(issueDetails);
    await tester.pumpAndSettle();
    expect(
      find.text('no direct probe ACK after 320 background UDP retry probes'),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('Nodes remove action opens a visible confirmation dialog', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(800, 1200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final snapshot = (await tester.runAsync(_loadFixtureSnapshot))!;
    final stores = (await tester.runAsync(
      () => _makeStores(
        api: _FakeDiagnosticsApi(health: true, snapshot: snapshot),
      ),
    ))!;
    addTearDown(stores.dispose);

    await stores.statusStore.refresh();
    await tester.pumpWidget(
      _TestApp(
        child: NodesPage(
          settingsStore: stores.settingsStore,
          statusStore: stores.statusStore,
        ),
      ),
    );

    await tester.tap(find.byKey(const Key('node-row-peer-direct-001')));
    await tester.pumpAndSettle();
    final removeAction = find.text('Remove device').last;
    await tester.ensureVisible(removeAction);
    await tester.pumpAndSettle();
    await tester.tap(removeAction);
    await tester.pumpAndSettle();

    expect(find.byType(AlertDialog), findsOneWidget);
    expect(
      find.textContaining('This removes the device from the control plane'),
      findsOneWidget,
    );
    expect(find.text('direct-laptop'), findsWidgets);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Nodes details hide technical fields behind Advanced', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(800, 1200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final snapshot = (await tester.runAsync(_loadFixtureSnapshot))!;
    final stores = (await tester.runAsync(
      () => _makeStores(
        api: _FakeDiagnosticsApi(health: true, snapshot: snapshot),
      ),
    ))!;
    addTearDown(stores.dispose);

    await stores.statusStore.refresh();
    await tester.pumpWidget(
      _TestApp(
        child: NodesPage(
          settingsStore: stores.settingsStore,
          statusStore: stores.statusStore,
        ),
      ),
    );

    await tester.tap(find.byKey(const Key('node-row-peer-direct-001')));
    await tester.pumpAndSettle();

    expect(find.byType(Dialog), findsOneWidget);
    // Common connection facts are promoted to the detail header.
    expect(find.text('Connection type'), findsOneWidget);
    expect(find.text('Public direct'), findsOneWidget);
    expect(
      find.descendant(of: find.byType(Dialog), matching: find.text('24 ms')),
      findsOneWidget,
    );
    // Advanced is collapsed: no Node ID, version, or state on the first
    // level of the detail.
    expect(find.text('Node ID'), findsNothing);
    expect(find.text('1.0.0'), findsNothing);
    expect(find.text('State'), findsNothing);

    final advanced = find.byKey(const Key('nodes-advanced-toggle'));
    await tester.ensureVisible(advanced);
    await tester.pumpAndSettle();
    await tester.tap(advanced);
    await tester.pumpAndSettle();
    expect(find.text('Node ID'), findsOneWidget);
    expect(find.text('Version'), findsOneWidget);
    expect(find.text('peer-direct-001'), findsOneWidget);
    expect(find.text('direct'), findsOneWidget);
    expect(find.text('—'), findsWidgets); // absent app_version/endpoint → dash
    expect(find.text('State'), findsOneWidget);
    expect(find.text('Copy ping command'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'Nodes does not offer Direct-only speed tests for relay devices',
    (tester) async {
      tester.view.physicalSize = const Size(800, 1200);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final snapshot = (await tester.runAsync(_loadFixtureSnapshot))!;
      final api = _FakeDiagnosticsApi(health: true, snapshot: snapshot);
      final stores = (await tester.runAsync(() => _makeStores(api: api)))!;
      addTearDown(stores.dispose);
      await stores.statusStore.refresh();
      await tester.pumpWidget(
        _TestApp(
          child: NodesPage(
            settingsStore: stores.settingsStore,
            statusStore: stores.statusStore,
          ),
        ),
      );
      await tester.tap(find.byKey(const Key('node-row-peer-relay-002')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const Key('node-detail-speedtest-peer-relay-002')),
        findsNothing,
      );
      expect(api.speedTestCount, 0);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('Nodes runs a ten-second speed test for the selected device', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(800, 1200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final snapshot = (await tester.runAsync(_loadFixtureSnapshot))!;
    final api = _FakeDiagnosticsApi(
      health: true,
      snapshot: snapshot,
      speedTestResult: SpeedTestResult.fromJson({
        'peer_virtual_ip': '10.20.0.11',
        'duration_ms': 10000,
        'download_mbps': 123.4,
        'upload_mbps': 56.7,
        'download_bytes': 154250000,
        'upload_bytes': 70875000,
        'download_connect_ms': 13,
        'upload_connect_ms': 19,
        'wall_elapsed_ms': 10321,
        'receive_loss': {'expected_packets': 400, 'missing_packets': 5},
      }),
    );
    final stores = (await tester.runAsync(() => _makeStores(api: api)))!;
    addTearDown(stores.dispose);

    await stores.statusStore.refresh();
    await tester.pumpWidget(
      _TestApp(
        child: NodesPage(
          settingsStore: stores.settingsStore,
          statusStore: stores.statusStore,
        ),
      ),
    );

    // Actions live inside the explicitly opened detail surface.
    await tester.tap(find.byKey(const Key('node-row-peer-direct-001')));
    await tester.pumpAndSettle();
    final speedTestAction = find.byKey(
      const Key('node-detail-speedtest-peer-direct-001'),
    );
    await tester.ensureVisible(speedTestAction);
    await tester.pumpAndSettle();
    await tester.tap(speedTestAction);
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('node-speedtest-dialog')), findsOneWidget);
    final speedDialog = find.byKey(const Key('node-speedtest-dialog'));
    expect(find.byKey(const Key('peer-detail-header')), findsNothing);
    expect(
      find.descendant(of: speedDialog, matching: find.byTooltip('Virtual IP')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: speedDialog, matching: find.text('Path')),
      findsNothing,
    );
    expect(
      find.descendant(of: speedDialog, matching: find.text('Download speed')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: speedDialog, matching: find.text('Upload speed')),
      findsOneWidget,
    );
    expect(find.text('direct-laptop'), findsWidgets);

    expect(find.byKey(const Key('node-speedtest-chart')), findsOneWidget);
    expect(
      tester.getSize(find.byKey(const Key('node-speedtest-chart'))).height,
      greaterThan(115),
    );
    await tester.tap(find.byKey(const Key('node-speedtest-start')));
    await tester.pump();
    await tester.runAsync(() async {});
    await tester.pumpAndSettle();

    expect(api.speedTestCount, 1);
    expect(
      find.descendant(
        of: find.byKey(const Key('node-speedtest-dialog')),
        matching: find.text('24 ms'),
      ),
      findsOneWidget,
    );
    expect(find.text('123.4 Mbps', findRichText: true), findsOneWidget);
    expect(find.text('56.7 Mbps', findRichText: true), findsOneWidget);
    expect(find.byKey(const Key('node-speedtest-chart')), findsNothing);
    expect(find.byKey(const Key('node-speedtest-no-samples')), findsOneWidget);
    expect(find.text('Average download'), findsOneWidget);
    expect(find.text('Average upload'), findsOneWidget);
    expect(
      find.byKey(const Key('node-speedtest-group-connection')),
      findsOneWidget,
    );
    expect(
      find.byKey(const Key('node-speedtest-group-transfer')),
      findsOneWidget,
    );
    expect(find.text('Transferred'), findsOneWidget);
    expect(find.text('Upload'), findsOneWidget);
    expect(find.text('Download'), findsOneWidget);
    expect(find.text('67.6 MB'), findsOneWidget);
    expect(find.text('147.1 MB'), findsOneWidget);
    expect(find.text('147.1 MB / 67.6 MB'), findsNothing);
    expect(find.text('TCP setup · download'), findsOneWidget);
    expect(find.text('13 ms'), findsOneWidget);
    expect(find.text('TCP setup · upload'), findsOneWidget);
    expect(find.text('19 ms'), findsOneWidget);
    expect(find.text('Total wall time'), findsOneWidget);
    expect(find.text('10.32 s'), findsOneWidget);
    final tcpDownload = tester.getRect(
      find.byKey(const Key('node-speedtest-metric-tcp-download')),
    );
    final tcpUpload = tester.getRect(
      find.byKey(const Key('node-speedtest-metric-tcp-upload')),
    );
    expect(tcpDownload.center.dy, closeTo(tcpUpload.center.dy, 1));
    expect(tcpDownload.left, lessThan(tcpUpload.left));
    expect(find.text('Receive loss'), findsOneWidget);
    expect(find.text('1.25%'), findsOneWidget);
    expect(
      find.byTooltip(
        'Estimated from direct transport before recovery: 5 missing out of 400 expected packets.',
      ),
      findsOneWidget,
    );
    expect(
      find.text(
        'This test is complete. Its live sample trace is not kept here; the final averages are shown above.',
      ),
      findsOneWidget,
    );
    expect(find.byKey(const Key('node-speedtest-close')), findsOneWidget);
    expect(find.byKey(const Key('node-speedtest-cancel')), findsNothing);
    expect(find.widgetWithText(TextButton, 'Close'), findsOneWidget);
    expect(tester.takeException(), isNull);

    // Keep the desktop modal inside the supported window sizes from the UI
    // brief. The compact phone branch has its own narrow-layout regression
    // test below, so this matrix stays focused on desktop sizing.
    for (final size in const [
      Size(800, 600),
      Size(964, 713), // Logical size of the reported macOS window.
      Size(1024, 791),
      Size(1024, 768),
      Size(1280, 800),
      Size(1440, 900),
    ]) {
      tester.view.physicalSize = size;
      await tester.pump();
      final dialogRect = tester.getRect(speedDialog);
      expect(dialogRect.width, lessThanOrEqualTo(size.width));
      expect(dialogRect.height, lessThanOrEqualTo(size.height));
      final footer = tester.getRect(
        find.byKey(const Key('node-speedtest-footer')),
      );
      expect(footer.bottom, lessThanOrEqualTo(dialogRect.bottom));
      expect(
        tester.getRect(find.byKey(const Key('node-speedtest-start'))).bottom,
        lessThanOrEqualTo(footer.bottom),
      );
      final scopedScroll = find.descendant(
        of: find.byKey(const Key('node-speedtest-scroll')),
        matching: find.byType(Scrollable),
      );
      expect(
        tester.state<ScrollableState>(scopedScroll).position.maxScrollExtent,
        lessThanOrEqualTo(0.5),
        reason: 'Main measurements should fit at $size',
      );
      expect(tester.takeException(), isNull);
    }
    await tester.tap(
      find.descendant(of: speedDialog, matching: find.byTooltip('Close')),
    );
    await tester.pumpAndSettle();
    expect(speedDialog, findsNothing);
    expect(find.byKey(const Key('peer-detail-header')), findsOneWidget);
  });

  testWidgets('Nodes speed test plots measured samples and leaves gaps empty', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1100, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final snapshot = (await tester.runAsync(_loadFixtureSnapshot))!;
    final api = _PendingSampleSpeedApi(snapshot);
    final stores = (await tester.runAsync(() => _makeStores(api: api)))!;
    addTearDown(stores.dispose);
    final status = _SampleClockSpeedStore(stores.settingsStore, api);
    addTearDown(status.dispose);
    await status.refresh();
    await tester.pumpWidget(
      _TestApp(
        child: NodesPage(
          settingsStore: stores.settingsStore,
          statusStore: status,
        ),
      ),
    );
    await tester.tap(find.byKey(const Key('node-row-peer-direct-001')));
    await tester.pumpAndSettle();
    final speedAction = find.byKey(
      const Key('node-detail-speedtest-peer-direct-001'),
    );
    await tester.ensureVisible(speedAction);
    await tester.tap(speedAction);
    await tester.pumpAndSettle();
    final start = find.byKey(const Key('node-speedtest-start'));
    await tester.ensureVisible(start);
    await tester.tap(start);
    await tester.pump();
    expect(find.byKey(const Key('node-speedtest-progress')), findsOneWidget);

    Future<void> sample(int ms, {int? sent, int? received}) async {
      status.elapsed = Duration(milliseconds: ms);
      status.nextSample = sent == null
          ? null
          : PeerSnapshot.fromJson({
              'node_id': 'peer-direct-001',
              'virtual_ip': '10.20.0.11',
              'online': true,
              'state': 'direct',
              'active_path': 'direct',
              'bytes_sent': sent,
              'bytes_received': received,
            });
      await tester.pump(const Duration(milliseconds: 200));
      await tester.pump();
    }

    await sample(200, sent: 1000, received: 1000);
    expect(find.byKey(const Key('node-speedtest-sampled-peak')), findsNothing);
    await sample(400, sent: 1001000, received: 2001000);
    await sample(600);
    expect(find.text('1 intervals measured'), findsOneWidget);
    final peak = find.byKey(const Key('node-speedtest-sampled-peak'));
    expect(
      find.descendant(of: peak, matching: find.text('80.0')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: peak, matching: find.text('40.0')),
      findsOneWidget,
    );

    final chart = find.byKey(const Key('node-speedtest-chart'));
    await tester.ensureVisible(chart);
    await tester.pump();
    final rect = tester.getRect(chart);
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(
      location: Offset(
        rect.left + 53 + (rect.width - 70) * .04,
        rect.center.dy,
      ),
    );
    // A move is required; merely adding a mouse connects it to mouse tracking.
    await mouse.moveBy(const Offset(1, 0));
    await tester.pump();
    final reading = find.byKey(const Key('node-speedtest-chart-reading'));
    expect(
      find.descendant(of: reading, matching: find.text('80.0')),
      findsOneWidget,
    );
    expect(tester.getRect(chart), rect);
    expect(tester.getRect(chart).contains(tester.getCenter(reading)), isTrue);
    await mouse.moveTo(
      Offset(rect.left + 53 + (rect.width - 70) * .06, rect.center.dy),
    );
    await tester.pump();
    expect(reading, findsNothing);
    await mouse.removePointer();

    // New baseline after the gap; only the next observed interval is selectable.
    await sample(800, sent: 1001000, received: 2001000);
    await sample(1000, sent: 1251000, received: 2501000);
    final beforeKeyboard = tester.getRect(chart);
    final inspectedFocus = find.byKey(const Key('speed-chart-focus'));
    expect(inspectedFocus, findsOneWidget);
    final focus = tester.widget<Focus>(inspectedFocus).focusNode!;
    for (var i = 0; i < 10 && !focus.hasFocus; i++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
    }
    expect(focus.hasFocus, isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.home);
    await tester.pump();
    expect(
      find.descendant(of: reading, matching: find.text('80.0')),
      findsOneWidget,
    );
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pump();
    expect(
      find.descendant(of: reading, matching: find.text('20.0')),
      findsOneWidget,
    );
    final chartSemantics = find.byWidgetPredicate(
      (widget) =>
          widget is Semantics &&
          widget.properties.label ==
              AppStrings.fromCode('en').speedTestTimeline &&
          widget.properties.value?.contains('20.0 Mbps') == true,
    );
    final chartLabel = tester.widget<Semantics>(chartSemantics);
    expect(chartLabel.properties.decreasedValue, contains('80.0 Mbps'));
    chartLabel.properties.onDecrease!();
    await tester.pump();
    expect(
      find.descendant(of: reading, matching: find.text('80.0')),
      findsOneWidget,
    );
    expect(tester.getRect(chart), beforeKeyboard);

    api.pending.complete(
      SpeedTestResult(
        peerVirtualIp: '10.20.0.11',
        durationMs: 10000,
        downloadMbps: 42,
        uploadMbps: 21,
        downloadBytes: 10000,
        uploadBytes: 5000,
      ),
    );
    await tester.pumpAndSettle();
    expect(
      find.descendant(of: peak, matching: find.text('80.0')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: peak, matching: find.text('40.0')),
      findsOneWidget,
    );
    expect(find.text('42.0 Mbps', findRichText: true), findsOneWidget);
    final noLossReading = find.byTooltip(
      'No reliable receive-loss sample for this test.',
    );
    expect(noLossReading, findsOneWidget);
    expect(
      find.descendant(of: noLossReading, matching: find.text('—')),
      findsOneWidget,
    );
    for (final size in const [Size(800, 600), Size(964, 713)]) {
      tester.view.physicalSize = size;
      await tester.pumpAndSettle();
      expect(chart, findsOneWidget);
      final scroll = find.descendant(
        of: find.byKey(const Key('node-speedtest-scroll')),
        matching: find.byType(Scrollable),
      );
      expect(
        tester.state<ScrollableState>(scroll).position.maxScrollExtent,
        lessThanOrEqualTo(0.5),
        reason: 'A completed measured trace should fit at $size',
      );
    }
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  for (final (size, scale) in const [
    (Size(390, 844), 1.5),
    (Size(320, 568), 2.0),
    (Size(568, 320), 1.5),
  ]) {
    testWidgets(
      'Nodes speed test mobile inspects actual samples and fits $size at $scale×',
      (tester) async {
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        const longerPeerName = 'Lab workspace direct-laptop upstairs';
        final base = (await tester.runAsync(_loadFixtureSnapshot))!;
        final snapshot = _snapshotWithPeers(base, [
          for (final peer
              in (base.raw['peers'] as List).cast<Map<String, dynamic>>())
            {
              ...peer,
              if (peer['node_id'] == 'peer-direct-001')
                'device_name': longerPeerName,
            },
        ]);
        final api = _PendingSampleSpeedApi(snapshot);
        final stores = (await tester.runAsync(() => _makeStores(api: api)))!;
        addTearDown(stores.dispose);
        final status = _SampleClockSpeedStore(stores.settingsStore, api);
        addTearDown(status.dispose);
        await status.refresh();
        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.lightTheme.copyWith(
              platform: TargetPlatform.android,
            ),
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context).copyWith(
                disableAnimations: true,
                textScaler: TextScaler.linear(scale),
              ),
              child: child!,
            ),
            home: AppStringsScope(
              strings: AppStrings.fromCode('en'),
              child: Scaffold(
                body: NodesPage(
                  settingsStore: stores.settingsStore,
                  statusStore: status,
                  capabilities: PlatformCapabilities.fromPlatform('android'),
                ),
              ),
            ),
          ),
        );
        final row = find.byKey(const Key('node-row-peer-direct-001'));
        await tester.ensureVisible(row);
        await tester.pumpAndSettle();
        await tester.tap(row);
        await tester.pumpAndSettle();
        final speed = find.byKey(
          const Key('node-detail-speedtest-peer-direct-001'),
        );
        await tester.ensureVisible(speed);
        await tester.pumpAndSettle();
        await tester.tap(speed);
        await tester.pumpAndSettle();

        final dialog = find.byKey(const Key('node-speedtest-dialog'));
        final close = find.descendant(
          of: dialog,
          matching: find.byTooltip('Close'),
        );
        final title = find.descendant(
          of: dialog,
          matching: find.text('Device speed test'),
        );
        final subtitle = find.descendant(
          of: dialog,
          matching: find.text('Connection test · $longerPeerName'),
        );
        final link = find.byKey(const Key('node-speedtest-link-info'));
        final ip = find.descendant(of: link, matching: find.text('10.20.0.11'));
        final path = find.descendant(
          of: link,
          matching: find.text('Public direct'),
        );
        bool isClipped(Finder text) =>
            tester.renderObject<RenderParagraph>(text).didExceedMaxLines;
        expect(isClipped(subtitle), isFalse);
        expect(isClipped(ip), isFalse);
        expect(isClipped(path), isFalse);
        if (size.width < 400) {
          expect(
            tester.getTopLeft(path).dy,
            greaterThan(tester.getTopLeft(ip).dy),
          );
        } else {
          expect(tester.getTopLeft(path).dy, tester.getTopLeft(ip).dy);
        }
        final titleRect = tester.getRect(title);
        final closeRect = tester.getRect(close);
        expect(titleRect.top, greaterThan(tester.getRect(dialog).top));
        expect(closeRect.shortestSide, greaterThanOrEqualTo(48));

        final start = find.byKey(const Key('node-speedtest-start'));
        await tester.ensureVisible(start);
        await tester.pumpAndSettle();
        await tester.tap(start);
        await tester.pump();
        final chart = find.byKey(const Key('node-speedtest-chart'));
        await tester.ensureVisible(chart);
        await tester.pump();

        Future<void> sample(int ms, int? received) async {
          status.elapsed = Duration(milliseconds: ms);
          status.nextSample = received == null
              ? null
              : PeerSnapshot.fromJson({
                  'node_id': 'peer-direct-001',
                  'virtual_ip': '10.20.0.11',
                  'online': true,
                  'state': 'direct',
                  'active_path': 'direct',
                  'bytes_sent': received ~/ 2,
                  'bytes_received': received,
                });
          await tester.pump(const Duration(milliseconds: 200));
          await tester.pump();
        }

        await sample(200, 1000);
        await sample(400, 2001000);
        final paint = find.descendant(
          of: chart,
          matching: find.byType(CustomPaint),
        );
        final beforeTick = tester.widget<CustomPaint>(paint).painter!;
        status.pendingSample = Completer<PeerSnapshot?>();
        status.elapsed = const Duration(milliseconds: 600);
        await tester.pump(const Duration(milliseconds: 200));
        await tester.pump();
        // Progress-only ticks do not repaint the reduced-motion trace.
        final duringTick = tester.widget<CustomPaint>(paint).painter!;
        expect(duringTick.shouldRepaint(beforeTick), isFalse);
        status.pendingSample!.complete(null);
        status.pendingSample = null;
        await tester.pump();

        final rect = tester.getRect(chart);
        expect(tester.getRect(title), titleRect);
        expect(tester.getRect(close), closeRect);
        final reading = find.byKey(const Key('node-speedtest-chart-reading'));
        Offset point(double fraction) => Offset(
          rect.left + 46 + (rect.width - 58) * fraction,
          rect.center.dy,
        );
        await tester.tapAt(point(.04));
        await tester.pump();
        expect(
          find.descendant(of: reading, matching: find.text('80.0')),
          findsOneWidget,
        );
        expect(tester.getRect(chart), rect);
        await tester.tapAt(point(.06));
        await tester.pump();
        expect(reading, findsNothing);
        await sample(800, 3001000);
        final beforeLargeSpeed = tester.getRect(chart);
        await sample(1000, 402001000);
        final download = find.descendant(
          of: find.byKey(const Key('node-speedtest-legend')),
          matching: find.textContaining(RegExp(r'^15960(?: Mbps)?$')),
        );
        expect(isClipped(download), isFalse);
        expect(tester.getRect(chart), beforeLargeSpeed);
        expect(tester.getRect(close), closeRect);

        final scroll = find.descendant(
          of: dialog,
          matching: find.byType(SingleChildScrollView),
        );
        await tester.drag(scroll, const Offset(0, -200));
        await tester.pump(const Duration(milliseconds: 350));
        expect(tester.getRect(close), closeRect);
        expect(closeRect.top, greaterThanOrEqualTo(0));
        expect(closeRect.bottom, lessThan(size.height));
        expect(tester.takeException(), isNull);

        api.pending.complete(
          SpeedTestResult(
            peerVirtualIp: '10.20.0.11',
            durationMs: 10000,
            downloadMbps: 42,
            uploadMbps: 21,
            downloadBytes: 10000,
            uploadBytes: 5000,
          ),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }

  testWidgets('Nodes shows a speed-test failure and allows retry', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(800, 1200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final snapshot = (await tester.runAsync(_loadFixtureSnapshot))!;
    final api = _FakeDiagnosticsApi(
      health: true,
      snapshot: snapshot,
      speedTestError: const DiagnosticsApiException('speed fixture failed'),
    );
    final stores = (await tester.runAsync(() => _makeStores(api: api)))!;
    addTearDown(stores.dispose);

    await stores.statusStore.refresh();
    await tester.pumpWidget(
      _TestApp(
        child: NodesPage(
          settingsStore: stores.settingsStore,
          statusStore: stores.statusStore,
        ),
      ),
    );

    await tester.tap(find.byKey(const Key('node-row-peer-direct-001')));
    await tester.pumpAndSettle();
    final speedTestAction = find.byKey(
      const Key('node-detail-speedtest-peer-direct-001'),
    );
    await tester.ensureVisible(speedTestAction);
    await tester.pumpAndSettle();
    await tester.tap(speedTestAction);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('node-speedtest-start')));
    await tester.pump();
    await tester.runAsync(() async {});
    await tester.pumpAndSettle();

    expect(
      find.textContaining('Speed test failed: speed fixture failed'),
      findsOneWidget,
    );
    expect(find.text('Run again'), findsOneWidget);

    await tester.tap(find.byKey(const Key('node-speedtest-start')));
    await tester.pump();
    await tester.runAsync(() async {});
    await tester.pumpAndSettle();
    expect(api.speedTestCount, 2);
  });

  testWidgets('Nodes mobile speed test fits narrow phones and unwinds safely', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final snapshot = (await tester.runAsync(_loadFixtureSnapshot))!;
    final api = _FakeDiagnosticsApi(
      health: true,
      snapshot: snapshot,
      speedTestResult: SpeedTestResult(
        peerVirtualIp: '10.20.0.11',
        durationMs: 10000,
        downloadMbps: 123.4,
        uploadMbps: 56.7,
        downloadBytes: 154250000,
        uploadBytes: 70875000,
      ),
    );
    final stores = (await tester.runAsync(() => _makeStores(api: api)))!;
    addTearDown(stores.dispose);

    await stores.statusStore.refresh();
    await tester.pumpWidget(
      _TestApp(
        child: NodesPage(
          settingsStore: stores.settingsStore,
          statusStore: stores.statusStore,
          capabilities: PlatformCapabilities.fromPlatform('android'),
        ),
      ),
    );

    await tester.tap(find.byKey(const Key('node-row-peer-direct-001')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('nodes-mobile-detail')), findsOneWidget);

    final speedTestAction = find.byKey(
      const Key('node-detail-speedtest-peer-direct-001'),
    );
    await tester.ensureVisible(speedTestAction);
    await tester.tap(speedTestAction);
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('node-speedtest-dialog')), findsOneWidget);
    expect(find.byKey(const Key('node-speedtest-link-info')), findsOneWidget);
    await tester.tap(find.byKey(const Key('node-speedtest-start')));
    await tester.pump();
    await tester.runAsync(() async {});
    await tester.pumpAndSettle();

    final chart = find.byKey(const Key('node-speedtest-chart'));
    expect(chart, findsOneWidget);
    expect(tester.getSize(chart).height, 132);
    expect(find.text('123.4 Mbps'), findsOneWidget);
    expect(find.text('56.7 Mbps'), findsOneWidget);
    final mobileScroll = find.descendant(
      of: find.byKey(const Key('node-speedtest-dialog')),
      matching: find.byType(SingleChildScrollView),
    );
    await tester.ensureVisible(find.text('Upload 67.6 MB · Download 147.1 MB'));
    await tester.pump();
    expect(find.text('Upload 67.6 MB · Download 147.1 MB'), findsOneWidget);
    expect(find.text('147.1 MB / 67.6 MB'), findsNothing);
    expect(mobileScroll, findsOneWidget);
    expect(tester.takeException(), isNull);

    // Android back first closes the modal, then the detail route; the shell
    // and mobile navigation remain alive at both steps.
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('node-speedtest-dialog')), findsNothing);
    expect(find.byKey(const Key('nodes-mobile-detail')), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('nodes-mobile-detail')), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Nodes searches by name, IP, and node ID', (tester) async {
    final base = (await tester.runAsync(_loadFixtureSnapshot))!;
    final snapshot = _snapshotWithPeers(base, _searchPeerFixtures());
    final stores = (await tester.runAsync(
      () => _makeStores(
        api: _FakeDiagnosticsApi(health: true, snapshot: snapshot),
      ),
    ))!;
    addTearDown(stores.dispose);

    await stores.statusStore.refresh();
    await tester.pumpWidget(
      _TestApp(
        child: NodesPage(
          settingsStore: stores.settingsStore,
          statusStore: stores.statusStore,
        ),
      ),
    );

    final search = find.byKey(const Key('nodes-search-field'));
    await tester.enterText(search, 'nas');
    await tester.pump();
    expect(find.byKey(const Key('node-row-node-nas')), findsOneWidget);
    expect(find.byKey(const Key('node-row-node-laptop')), findsNothing);
    expect(find.byKey(const Key('node-row-node-office')), findsNothing);

    await tester.enterText(search, '10.20.0.32');
    await tester.pump();
    expect(find.byKey(const Key('node-row-node-office')), findsOneWidget);
    expect(find.byKey(const Key('node-row-node-nas')), findsNothing);

    await tester.enterText(search, 'node-laptop');
    await tester.pump();
    expect(find.byKey(const Key('node-row-node-laptop')), findsOneWidget);
    expect(find.byKey(const Key('node-row-node-office')), findsNothing);

    await tester.tap(find.byKey(const Key('nodes-search-clear')));
    await tester.pump();
    expect(find.byKey(const Key('node-row-node-laptop')), findsOneWidget);
    expect(find.byKey(const Key('node-row-node-nas')), findsOneWidget);
    expect(find.byKey(const Key('node-row-node-office')), findsOneWidget);
  });

  testWidgets('Nodes mobile filter menu still offers all six filters', (
    tester,
  ) async {
    final base = (await tester.runAsync(_loadFixtureSnapshot))!;
    final snapshot = _snapshotWithPeers(base, _fourPeerFixtures());
    final stores = (await tester.runAsync(
      () => _makeStores(
        api: _FakeDiagnosticsApi(health: true, snapshot: snapshot),
      ),
    ))!;
    addTearDown(stores.dispose);

    await stores.statusStore.refresh();
    await tester.pumpWidget(
      _TestApp(
        child: NodesPage(
          settingsStore: stores.settingsStore,
          statusStore: stores.statusStore,
          capabilities: PlatformCapabilities.fromPlatform('android'),
        ),
      ),
    );

    // No chip row at all — the filter is a single menu.
    expect(find.byType(ChoiceChip), findsNothing);

    Future<void> openFilter() async {
      await tester.tap(find.byKey(const Key('nodes-filter-button')));
      await tester.pumpAndSettle();
    }

    Future<void> tapFilter(String name) async {
      await openFilter();
      await tester.tap(find.byKey(Key('nodes-filter-$name')));
      await tester.pumpAndSettle();
    }

    // The menu exposes every filter (menu items are keyed; the page itself
    // also renders some of the same labels in the rows).
    await openFilter();
    for (final name in [
      'all',
      'online',
      'direct',
      'relay',
      'attention',
      'offline',
    ]) {
      expect(find.byKey(Key('nodes-filter-$name')), findsOneWidget);
    }
    await tester.tap(find.byKey(const Key('nodes-filter-all')));
    await tester.pumpAndSettle();

    int rowCount() => tester
        .widgetList(find.byWidgetPredicate((widget) => widget is InkWell))
        .where((widget) => widget.key?.toString().contains('node-row-') == true)
        .length;

    expect(rowCount(), 4); // All
    await tapFilter('online');
    expect(rowCount(), 3);
    await tapFilter('direct');
    expect(rowCount(), 1);
    await tapFilter('relay');
    expect(rowCount(), 1);
    await tapFilter('attention');
    expect(rowCount(), 1);
    await tapFilter('offline');
    expect(rowCount(), 1);
    await tapFilter('all');
    expect(rowCount(), 4);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Nodes sort menu orders by name and by verified latency', (
    tester,
  ) async {
    final base = (await tester.runAsync(_loadFixtureSnapshot))!;
    final snapshot = _snapshotWithPeers(base, _fourPeerFixtures());
    final stores = (await tester.runAsync(
      () => _makeStores(
        api: _FakeDiagnosticsApi(health: true, snapshot: snapshot),
      ),
    ))!;
    addTearDown(stores.dispose);

    await stores.statusStore.refresh();
    await tester.pumpWidget(
      _TestApp(
        child: NodesPage(
          settingsStore: stores.settingsStore,
          statusStore: stores.statusStore,
        ),
      ),
    );

    double rowTop(String nodeId) =>
        tester.getTopLeft(find.byKey(Key('node-row-$nodeId'))).dy;

    // The sort menu exposes Online first / Name / Latency.
    await tester.tap(find.byKey(const Key('nodes-sort-button')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('nodes-sort-recommended')), findsOneWidget);
    expect(find.text('Online first'), findsOneWidget);
    expect(find.text('Default sort'), findsOneWidget);
    expect(find.byKey(const Key('nodes-sort-name')), findsOneWidget);
    expect(find.byKey(const Key('nodes-sort-latency')), findsOneWidget);

    // Name sort: direct-laptop, offline-printer, probing-phone, relay-nas.
    await tester.tap(find.byKey(const Key('nodes-sort-name')));
    await tester.pumpAndSettle();
    expect(rowTop('node-direct'), lessThan(rowTop('node-offline')));
    expect(rowTop('node-offline'), lessThan(rowTop('node-probing')));
    expect(rowTop('node-probing'), lessThan(rowTop('node-relay')));

    // Latency sort: direct (12 ms) before relay (43 ms); probing and offline
    // have no verified latency and sort after them by name. Probe RTT (8 ms)
    // is not a latency and must not place probing-phone first.
    await tester.tap(find.byKey(const Key('nodes-sort-button')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('nodes-sort-latency')));
    await tester.pumpAndSettle();
    expect(rowTop('node-direct'), lessThan(rowTop('node-relay')));
    expect(rowTop('node-relay'), lessThan(rowTop('node-offline')));
    expect(rowTop('node-offline'), lessThan(rowTop('node-probing')));
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'Nodes keeps online-first order stable across live peer updates',
    (tester) async {
      final base = (await tester.runAsync(_loadFixtureSnapshot))!;
      final initialPeers = _fourPeerFixtures();
      final initialSnapshot = _snapshotWithPeers(base, initialPeers);
      final api = _FakeDiagnosticsApi(health: true, snapshot: initialSnapshot);
      final stores = (await tester.runAsync(() => _makeStores(api: api)))!;
      addTearDown(stores.dispose);

      await stores.statusStore.refresh();
      await tester.pumpWidget(
        _TestApp(
          child: NodesPage(
            settingsStore: stores.settingsStore,
            statusStore: stores.statusStore,
          ),
        ),
      );

      double rowTop(String nodeId) =>
          tester.getTopLeft(find.byKey(Key('node-row-$nodeId'))).dy;

      final initialOrder = [
        'node-direct',
        'node-relay',
        'node-probing',
        'node-offline',
      ];
      for (var index = 0; index < initialOrder.length - 1; index++) {
        expect(
          rowTop(initialOrder[index]),
          lessThan(rowTop(initialOrder[index + 1])),
        );
      }

      // The daemon can return a different order after path/latency changes.
      // The default view must retain the lifecycle positions instead.
      final updatedPeers = [...initialPeers.reversed];
      final direct = updatedPeers.firstWhere(
        (peer) => peer['node_id'] == 'node-direct',
      );
      direct['active_path'] = null;
      direct['state'] = 'connecting';
      direct['current_path_selection'] = {
        'path': 'direct',
        'direct_endpoint': '198.51.100.21:61111',
        'reason_code': 'path_direct_trial',
        'reason': 'candidate probe succeeded',
        'direct_confirmed': false,
        'relay_hedged': false,
      };
      final appended = Map<String, dynamic>.from(updatedPeers.first)
        ..['node_id'] = 'node-appended'
        ..['device_name'] = 'appended-device'
        ..['virtual_ip'] = '10.20.0.250';
      updatedPeers.add(appended);
      api.snapshot = _snapshotWithPeers(base, updatedPeers);
      await stores.statusStore.refresh();
      await tester.pump();

      for (var index = 0; index < initialOrder.length - 1; index++) {
        expect(
          rowTop(initialOrder[index]),
          lessThan(rowTop(initialOrder[index + 1])),
        );
      }
      expect(rowTop('node-offline'), lessThan(rowTop('node-appended')));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('Nodes wide layout opens details without a persistent pane', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1280, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final base = (await tester.runAsync(_loadFixtureSnapshot))!;
    final snapshot = _snapshotWithPeers(base, _fourPeerFixtures());
    final stores = (await tester.runAsync(
      () => _makeStores(
        api: _FakeDiagnosticsApi(health: true, snapshot: snapshot),
      ),
    ))!;
    addTearDown(stores.dispose);

    await stores.statusStore.refresh();
    await tester.pumpWidget(
      _TestApp(
        child: NodesPage(
          settingsStore: stores.settingsStore,
          statusStore: stores.statusStore,
        ),
      ),
    );

    // The wide layout keeps the first level compact and quiet.
    expect(find.byKey(const Key('nodes-detail-pane')), findsNothing);
    expect(find.byType(Dialog), findsNothing);

    // Clicking a row opens the detail surface on demand.
    await tester.tap(find.byKey(const Key('node-row-node-relay')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('nodes-detail-pane')), findsOneWidget);
    expect(find.text('relay-nas'), findsWidgets);
    await tester.tap(find.byKey(const Key('nodes-detail-close')));
    await tester.pumpAndSettle();

    // Refresh does not leave an implicit detail selection behind.
    await stores.statusStore.refresh();
    await tester.pump();
    expect(find.byKey(const Key('nodes-detail-pane')), findsNothing);
    expect(find.byType(Dialog), findsNothing);

    // Removing a peer only updates the list; no stale detail surface remains.
    final api = stores.statusStore;
    final pruned = _snapshotWithPeers(
      base,
      _fourPeerFixtures().where((p) => p['node_id'] != 'node-relay').toList(),
    );
    (api.diagnosticsApi as _FakeDiagnosticsApi).snapshot = pruned;
    await api.refresh();
    await tester.pump();
    expect(find.text('relay-nas'), findsNothing);
    expect(find.byKey(const Key('nodes-detail-pane')), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Nodes wide rows reveal technical fields only in Advanced', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1280, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final base = (await tester.runAsync(_loadFixtureSnapshot))!;
    final snapshot = _snapshotWithPeers(base, _fourPeerFixtures());
    final stores = (await tester.runAsync(
      () => _makeStores(
        api: _FakeDiagnosticsApi(health: true, snapshot: snapshot),
      ),
    ))!;
    addTearDown(stores.dispose);

    await stores.statusStore.refresh();
    await tester.pumpWidget(
      _TestApp(
        child: NodesPage(
          settingsStore: stores.settingsStore,
          statusStore: stores.statusStore,
        ),
      ),
    );

    final detail = find.byKey(const Key('nodes-detail-pane'));

    // The first level has no technical metadata and no inspector.
    expect(find.byKey(const Key('nodes-detail-pane')), findsNothing);
    expect(find.text('Node ID'), findsNothing);
    expect(find.text('Version'), findsNothing);
    expect(find.text('1.0.0'), findsNothing);

    await tester.tap(find.byKey(const Key('node-row-node-probing')));
    await tester.pumpAndSettle();
    expect(detail, findsOneWidget);

    // Detail header answers who/online/how without technical fields.
    Finder detailText(String text) =>
        find.descendant(of: detail, matching: find.text(text));
    expect(detailText('probing-phone'), findsWidgets);
    expect(detailText('10.20.0.13'), findsWidgets);
    expect(detailText('Node ID'), findsNothing);

    // Expanding Advanced reveals the technical metadata.
    final advanced = find.byKey(const Key('nodes-advanced-toggle'));
    await tester.ensureVisible(advanced);
    await tester.pumpAndSettle();
    await tester.tap(advanced);
    await tester.pumpAndSettle();
    expect(detailText('Node ID'), findsOneWidget);
    expect(detailText('Version'), findsOneWidget);
    expect(detailText('1.0.0'), findsOneWidget);
    expect(detailText('State'), findsOneWidget);
    await tester.tap(find.byKey(const Key('nodes-detail-close')));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('Nodes responsive detail flows across breakpoints', (
    tester,
  ) async {
    final base = (await tester.runAsync(_loadFixtureSnapshot))!;
    final snapshot = _snapshotWithPeers(base, _fourPeerFixtures());
    final stores = (await tester.runAsync(
      () => _makeStores(
        api: _FakeDiagnosticsApi(health: true, snapshot: snapshot),
      ),
    ))!;
    addTearDown(stores.dispose);
    await stores.statusStore.refresh();

    // Compact: mobile full-screen detail, no master-detail.
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    await tester.pumpWidget(
      _TestApp(
        child: NodesPage(
          key: const ValueKey('nodes-responsive-mobile'),
          settingsStore: stores.settingsStore,
          statusStore: stores.statusStore,
          capabilities: PlatformCapabilities.fromPlatform('android'),
        ),
      ),
    );
    await tester.pump();
    expect(find.byKey(const Key('nodes-detail-pane')), findsNothing);
    expect(tester.takeException(), isNull);

    await tester.tap(find.byKey(const Key('node-row-node-direct')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('nodes-mobile-detail')), findsOneWidget);
    expect(find.text('10.20.0.11'), findsWidgets);
    expect(tester.takeException(), isNull);
    expect(find.byKey(const Key('nodes-mobile-detail-back')), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('nodes-mobile-detail')), findsNothing);
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();

    // Medium: no master-detail, row opens the dialog.
    tester.view.physicalSize = const Size(700, 1000);
    tester.view.devicePixelRatio = 1;
    await tester.pumpWidget(
      _TestApp(
        child: NodesPage(
          settingsStore: stores.settingsStore,
          statusStore: stores.statusStore,
        ),
      ),
    );
    await tester.pump();
    expect(find.byKey(const Key('nodes-detail-pane')), findsNothing);
    await tester.tap(find.byKey(const Key('node-row-node-direct')));
    await tester.pumpAndSettle();
    expect(find.byType(Dialog), findsOneWidget);
    expect(find.text('Connection type'), findsOneWidget);
    await tester.tap(find.byKey(const Key('nodes-detail-close')));
    await tester.pumpAndSettle();
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();

    // Expanded: row tap docks details without replacing the catalog.
    tester.view.physicalSize = const Size(1280, 900);
    tester.view.devicePixelRatio = 1;
    await tester.pumpWidget(
      _TestApp(
        child: NodesPage(
          settingsStore: stores.settingsStore,
          statusStore: stores.statusStore,
        ),
      ),
    );
    await tester.pump();
    expect(find.byKey(const Key('nodes-detail-pane')), findsNothing);
    await tester.tap(find.byKey(const Key('node-row-node-relay')));
    await tester.pumpAndSettle();
    expect(find.byType(Dialog), findsNothing);
    expect(find.byKey(const Key('nodes-detail-pane')), findsOneWidget);
    await tester.tap(find.byKey(const Key('nodes-detail-close')));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });

  testWidgets('Nodes distinguishes empty states', (tester) async {
    final base = (await tester.runAsync(_loadFixtureSnapshot))!;
    final stores = (await tester.runAsync(
      () => _makeStores(api: _FakeDiagnosticsApi(health: true, snapshot: base)),
    ))!;
    addTearDown(stores.dispose);
    await stores.statusStore.refresh();

    // No peers at all: the local device still renders above the empty state.
    final noPeersSnapshot = _snapshotWithPeers(base, []);
    (stores.statusStore.diagnosticsApi as _FakeDiagnosticsApi).snapshot =
        noPeersSnapshot;
    await stores.statusStore.refresh();
    await tester.pumpWidget(
      _TestApp(
        child: NodesPage(
          settingsStore: stores.settingsStore,
          statusStore: stores.statusStore,
        ),
      ),
    );
    await tester.pump();
    expect(find.text('This device'), findsOneWidget);
    expect(find.text('No other devices in this connection'), findsOneWidget);
    expect(find.text('No devices found'), findsNothing);

    // Search with no matches.
    final searchSnapshot = _snapshotWithPeers(base, _searchPeerFixtures());
    (stores.statusStore.diagnosticsApi as _FakeDiagnosticsApi).snapshot =
        searchSnapshot;
    await stores.statusStore.refresh();
    await tester.pumpWidget(
      _TestApp(
        child: NodesPage(
          settingsStore: stores.settingsStore,
          statusStore: stores.statusStore,
        ),
      ),
    );
    await tester.enterText(find.byKey(const Key('nodes-search-field')), 'zzz');
    await tester.pump();
    expect(find.text('No devices found'), findsOneWidget);
    await tester.tap(find.text('Clear search'));
    await tester.pump();
    expect(find.byKey(const Key('node-row-node-laptop')), findsOneWidget);

    // None of these peers are offline.
    await tester.tap(find.byKey(const Key('nodes-filter-offline')));
    await tester.pumpAndSettle();
    expect(find.text('No devices match this filter'), findsOneWidget);
    await tester.tap(find.text('Clear filters'));
    await tester.pump();
    expect(find.byKey(const Key('node-row-node-laptop')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Nodes filters keep the compact list free of stale details', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1280, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final base = (await tester.runAsync(_loadFixtureSnapshot))!;
    final snapshot = _snapshotWithPeers(base, _fourPeerFixtures());
    final stores = (await tester.runAsync(
      () => _makeStores(
        api: _FakeDiagnosticsApi(health: true, snapshot: snapshot),
      ),
    ))!;
    addTearDown(stores.dispose);
    await stores.statusStore.refresh();
    await tester.pumpWidget(
      _TestApp(
        child: NodesPage(
          settingsStore: stores.settingsStore,
          statusStore: stores.statusStore,
        ),
      ),
    );

    expect(find.byKey(const Key('nodes-detail-pane')), findsNothing);

    // Details are explicitly opened and dismissed; the list has no persistent
    // selection to become stale when its contents change.
    await tester.tap(find.byKey(const Key('node-row-node-relay')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('nodes-detail-pane')), findsOneWidget);
    expect(find.text('relay-nas'), findsWidgets);
    await tester.tap(find.byKey(const Key('nodes-detail-close')));
    await tester.pumpAndSettle();

    // Filter to Offline: the online rows disappear cleanly.
    await tester.tap(find.byKey(const Key('nodes-filter-offline')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('node-row-node-relay')), findsNothing);
    expect(find.byKey(const Key('node-row-node-direct')), findsNothing);
    expect(find.byKey(const Key('node-row-node-offline')), findsOneWidget);
    expect(find.byType(Dialog), findsNothing);

    // Clearing the filter restores the list without an old detail surface.
    await tester.tap(find.byKey(const Key('nodes-filter-all')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('node-row-node-relay')), findsOneWidget);
    await tester.enterText(
      find.byKey(const Key('nodes-search-field')),
      'direct-laptop',
    );
    await tester.pump();
    expect(find.byKey(const Key('node-row-node-relay')), findsNothing);
    expect(find.byKey(const Key('node-row-node-direct')), findsOneWidget);
    expect(find.byKey(const Key('nodes-detail-pane')), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Nodes closes detail surfaces only on successful removal', (
    tester,
  ) async {
    final base = (await tester.runAsync(_loadFixtureSnapshot))!;
    final snapshot = _snapshotWithPeers(base, _fourPeerFixtures());

    // Medium: successful removal closes the dialog.
    final okApi = _FakeControlApi();
    final okStores = (await tester.runAsync(
      () => _makeStores(
        api: _FakeDiagnosticsApi(health: true, snapshot: snapshot),
      ),
    ))!;
    addTearDown(okStores.dispose);
    await okStores.statusStore.refresh();
    tester.view.physicalSize = const Size(800, 1200);
    tester.view.devicePixelRatio = 1;
    await tester.pumpWidget(
      _TestApp(
        child: NodesPage(
          key: const ValueKey('nodes-ok'),
          settingsStore: okStores.settingsStore,
          statusStore: okStores.statusStore,
          controlApi: okApi,
        ),
      ),
    );
    await tester.tap(find.byKey(const Key('node-row-node-direct')));
    await tester.pumpAndSettle();
    expect(find.byType(Dialog), findsOneWidget);
    final okRemoveAction = find.text('Remove device').first;
    await tester.ensureVisible(okRemoveAction);
    await tester.pumpAndSettle();
    await tester.tap(okRemoveAction);
    await tester.pumpAndSettle();
    await tester.tap(
      find.descendant(
        of: find.byType(FilledButton),
        matching: find.text('Remove device'),
      ),
    );
    await tester.pumpAndSettle();
    expect(okApi.deleteCalls, 1);
    expect(find.byType(Dialog), findsNothing);
    expect(find.text('direct-laptop'), findsNothing);
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();

    // Medium: cancel keeps the dialog open.
    final cancelApi = _FakeControlApi();
    final cancelStores = (await tester.runAsync(
      () => _makeStores(
        api: _FakeDiagnosticsApi(health: true, snapshot: snapshot),
      ),
    ))!;
    addTearDown(cancelStores.dispose);
    await cancelStores.statusStore.refresh();
    tester.view.physicalSize = const Size(800, 1200);
    tester.view.devicePixelRatio = 1;
    await tester.pumpWidget(
      _TestApp(
        child: NodesPage(
          key: const ValueKey('nodes-cancel'),
          settingsStore: cancelStores.settingsStore,
          statusStore: cancelStores.statusStore,
          controlApi: cancelApi,
        ),
      ),
    );
    await tester.tap(find.byKey(const Key('node-row-node-direct')));
    await tester.pumpAndSettle();
    final cancelRemoveAction = find.text('Remove device').first;
    await tester.ensureVisible(cancelRemoveAction);
    await tester.pumpAndSettle();
    await tester.tap(cancelRemoveAction);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(cancelApi.deleteCalls, 0);
    expect(find.byType(Dialog), findsOneWidget);
    await tester.tap(find.byKey(const Key('nodes-detail-close')));
    await tester.pumpAndSettle();
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();

    // Medium: failed deletion keeps the dialog open.
    final failApi = _FakeControlApi(failDelete: true);
    final failStores = (await tester.runAsync(
      () => _makeStores(
        api: _FakeDiagnosticsApi(health: true, snapshot: snapshot),
      ),
    ))!;
    addTearDown(failStores.dispose);
    await failStores.statusStore.refresh();
    tester.view.physicalSize = const Size(800, 1200);
    tester.view.devicePixelRatio = 1;
    await tester.pumpWidget(
      _TestApp(
        child: NodesPage(
          key: const ValueKey('nodes-fail'),
          settingsStore: failStores.settingsStore,
          statusStore: failStores.statusStore,
          controlApi: failApi,
        ),
      ),
    );
    await tester.tap(find.byKey(const Key('node-row-node-direct')));
    await tester.pumpAndSettle();
    final failRemoveAction = find.text('Remove device').first;
    await tester.ensureVisible(failRemoveAction);
    await tester.pumpAndSettle();
    await tester.tap(failRemoveAction);
    await tester.pumpAndSettle();
    await tester.tap(
      find.descendant(
        of: find.byType(FilledButton),
        matching: find.text('Remove device'),
      ),
    );
    await tester.pumpAndSettle();
    expect(failApi.deleteCalls, 1);
    expect(find.byType(Dialog), findsOneWidget);
    await tester.tap(find.byKey(const Key('nodes-detail-close')));
    await tester.pumpAndSettle();
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();

    // Compact: successful removal pops the mobile detail route.
    final mobileApi = _FakeControlApi();
    final mobileStores = (await tester.runAsync(
      () => _makeStores(
        api: _FakeDiagnosticsApi(health: true, snapshot: snapshot),
      ),
    ))!;
    addTearDown(mobileStores.dispose);
    await mobileStores.statusStore.refresh();
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    await tester.pumpWidget(
      _TestApp(
        child: NodesPage(
          key: const ValueKey('nodes-mobile'),
          settingsStore: mobileStores.settingsStore,
          statusStore: mobileStores.statusStore,
          controlApi: mobileApi,
          capabilities: PlatformCapabilities.fromPlatform('android'),
        ),
      ),
    );
    await tester.tap(find.byKey(const Key('node-row-node-direct')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('nodes-mobile-detail')), findsOneWidget);
    final mobileRemoveAction = find.text('Remove device').first;
    await tester.ensureVisible(mobileRemoveAction);
    await tester.pumpAndSettle();
    await tester.tap(mobileRemoveAction);
    await tester.pumpAndSettle();
    await tester.tap(
      find.descendant(
        of: find.byType(FilledButton),
        matching: find.text('Remove device'),
      ),
    );
    await tester.pumpAndSettle();
    expect(mobileApi.deleteCalls, 1);
    expect(find.byKey(const Key('nodes-mobile-detail')), findsNothing);
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });

  testWidgets('Nodes keeps online peers visible while their path is probing', (
    tester,
  ) async {
    final base = (await tester.runAsync(_loadFixtureSnapshot))!;
    final ghostPeer = _peerJson(
      nodeId: 'node-ghost',
      deviceName: 'ghost-device',
      virtualIp: '10.20.0.40',
      online: true,
      state: 'unknown',
      activePath: null,
      relayConfirmedEndpoint: null,
      direct: _emptyPathHealth(),
      relay: _emptyPathHealth(),
    );
    final snapshot = _snapshotWithPeers(base, [
      _searchPeerFixtures()[0],
      ghostPeer,
    ]);
    final stores = (await tester.runAsync(
      () => _makeStores(
        api: _FakeDiagnosticsApi(health: true, snapshot: snapshot),
      ),
    ))!;
    addTearDown(stores.dispose);
    await stores.statusStore.refresh();
    await tester.pumpWidget(
      _TestApp(
        child: NodesPage(
          settingsStore: stores.settingsStore,
          statusStore: stores.statusStore,
        ),
      ),
    );

    // Roster online-ness is authoritative even before a usable path is
    // verified. Summary and the Online filter must agree without presenting
    // the peer as offline.
    expect(find.text('2 online  ·  0 offline'), findsOneWidget);

    await tester.tap(find.byKey(const Key('nodes-filter-online')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('node-row-node-laptop')), findsOneWidget);
    expect(find.byKey(const Key('node-row-node-ghost')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Nodes shows a stale hint while keeping last-known data', (
    tester,
  ) async {
    final snapshot = (await tester.runAsync(_loadFixtureSnapshot))!;
    final stores = (await tester.runAsync(
      () => _makeStores(
        api: _FakeDiagnosticsApi(health: true, snapshot: snapshot),
        enableFreshnessTimer: true,
        maxSnapshotAge: const Duration(milliseconds: 300),
      ),
    ))!;
    addTearDown(stores.dispose);
    await stores.statusStore.refresh();
    await tester.pump(const Duration(milliseconds: 600));

    await tester.pumpWidget(
      _TestApp(
        child: NodesPage(
          settingsStore: stores.settingsStore,
          statusStore: stores.statusStore,
        ),
      ),
    );

    // Last-known rows and the local identity all carry the stale state.
    expect(find.text('direct-laptop'), findsOneWidget);
    expect(find.text('relay-nas'), findsOneWidget);
    expect(find.text('Stale'), findsNWidgets(4));
    expect(
      find.descendant(
        of: find.byKey(const Key('nodes-local-row')),
        matching: find.text('Stale'),
      ),
      findsOneWidget,
    );
    expect(find.text('0 online  ·  0 offline  ·  2 stale'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Nodes details use explicit locale path labels across surfaces', (
    tester,
  ) async {
    final base = (await tester.runAsync(_loadFixtureSnapshot))!;
    final snapshot = _snapshotWithPeers(base, _fourPeerFixtures());

    // English scope: labels stay English inside the dialog route even
    // though that route is outside the home AppStringsScope (whose fallback
    // is the default language, zh-Hans).
    final enStores = (await tester.runAsync(
      () => _makeStores(
        api: _FakeDiagnosticsApi(health: true, snapshot: snapshot),
      ),
    ))!;
    addTearDown(enStores.dispose);
    await enStores.statusStore.refresh();
    await tester.pumpWidget(
      _TestApp(
        child: NodesPage(
          key: const ValueKey('nodes-badge-en'),
          settingsStore: enStores.settingsStore,
          statusStore: enStores.statusStore,
        ),
      ),
    );
    await tester.tap(find.byKey(const Key('node-row-node-direct')));
    await tester.pumpAndSettle();
    expect(find.byType(Dialog), findsOneWidget);
    expect(
      find.descendant(of: find.byType(Dialog), matching: find.text('Direct')),
      findsWidgets,
    );
    expect(
      find.descendant(of: find.byType(Dialog), matching: find.text('直连')),
      findsNothing,
    );
    await tester.tap(find.byKey(const Key('nodes-detail-close')));
    await tester.pumpAndSettle();

    // Chinese scope: explicit zh strings must reach the dialog.
    final zhStores = (await tester.runAsync(
      () => _makeStores(
        api: _FakeDiagnosticsApi(health: true, snapshot: snapshot),
      ),
    ))!;
    addTearDown(zhStores.dispose);
    await zhStores.statusStore.refresh();
    await tester.pumpWidget(
      _TestApp(
        strings: AppStrings.fromCode('zh'),
        child: NodesPage(
          key: const ValueKey('nodes-badge-zh'),
          settingsStore: zhStores.settingsStore,
          statusStore: zhStores.statusStore,
        ),
      ),
    );
    await tester.tap(find.byKey(const Key('node-row-node-direct')));
    await tester.pumpAndSettle();
    expect(find.byType(Dialog), findsOneWidget);
    expect(
      find.descendant(of: find.byType(Dialog), matching: find.text('直连')),
      findsWidgets,
    );
    expect(
      find.descendant(of: find.byType(Dialog), matching: find.text('Direct')),
      findsNothing,
    );
    await tester.tap(find.byKey(const Key('nodes-detail-close')));
    await tester.pumpAndSettle();

    // Verified relay peer keeps its localized path label in the dialog too.
    final relayRow = find.byKey(const Key('node-row-node-relay'));
    await tester.ensureVisible(relayRow);
    await tester.pumpAndSettle();
    await tester.tap(relayRow);
    await tester.pumpAndSettle();
    expect(
      find.descendant(of: find.byType(Dialog), matching: find.text('中继')),
      findsWidgets,
    );
    await tester.tap(find.byKey(const Key('nodes-detail-close')));
    await tester.pumpAndSettle();

    // Compact mobile detail route preserves the explicit locale strings.
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    await tester.pumpWidget(
      _TestApp(
        strings: AppStrings.fromCode('zh'),
        child: NodesPage(
          key: const ValueKey('nodes-badge-zh-mobile'),
          settingsStore: zhStores.settingsStore,
          statusStore: zhStores.statusStore,
          capabilities: PlatformCapabilities.fromPlatform('android'),
        ),
      ),
    );
    await tester.tap(find.byKey(const Key('node-row-node-direct')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('nodes-mobile-detail')), findsOneWidget);
    expect(
      find.descendant(
        of: find.byKey(const Key('nodes-mobile-detail')),
        matching: find.text('直连'),
      ),
      findsWidgets,
    );
    expect(
      find.descendant(
        of: find.byKey(const Key('nodes-mobile-detail')),
        matching: find.text('Direct'),
      ),
      findsNothing,
    );
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'Nodes profile dialog validates device name on its own field and keyboard submit',
    (tester) async {
      final base = (await tester.runAsync(_loadFixtureSnapshot))!;
      final stores = (await tester.runAsync(
        () =>
            _makeStores(api: _FakeDiagnosticsApi(health: true, snapshot: base)),
      ))!;
      addTearDown(stores.dispose);
      await stores.statusStore.refresh();

      await tester.pumpWidget(
        _TestApp(
          child: NodesPage(
            settingsStore: stores.settingsStore,
            statusStore: stores.statusStore,
          ),
        ),
      );

      await tester.tap(find.byKey(const Key('nodes-edit-local')));
      await tester.pumpAndSettle();

      final dialogFields = find.descendant(
        of: find.byType(AlertDialog),
        matching: find.byType(TextField),
      );
      expect(dialogFields, findsNWidgets(2));

      await tester.enterText(dialogFields.at(0), '   ');
      await tester.enterText(dialogFields.at(1), 'not-an-ip');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();

      expect(find.byType(AlertDialog), findsOneWidget);
      final nameField = tester.widget<TextField>(dialogFields.at(0));
      final ipField = tester.widget<TextField>(dialogFields.at(1));
      expect(nameField.decoration?.errorText, 'Device name is required');
      expect(ipField.decoration?.errorText, isNull);

      await tester.enterText(dialogFields.at(0), 'My-Workstation');
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();

      expect(find.byType(AlertDialog), findsOneWidget);
      expect(
        tester.widget<TextField>(dialogFields.at(0)).decoration?.errorText,
        isNull,
      );
      expect(
        tester.widget<TextField>(dialogFields.at(1)).decoration?.errorText,
        isNotNull,
      );

      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Nodes desktop dark speed test scales at 1.5x text without overflow and uses contrast icons',
    (tester) async {
      tester.view.physicalSize = const Size(900, 1000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final snapshot = (await tester.runAsync(_loadFixtureSnapshot))!;
      final api = _FakeDiagnosticsApi(
        health: true,
        snapshot: snapshot,
        speedTestResult: SpeedTestResult(
          peerVirtualIp: '10.20.0.11',
          durationMs: 10000,
          downloadMbps: 345.6,
          uploadMbps: 89.1,
          downloadBytes: 432000000,
          uploadBytes: 111375000,
        ),
      );
      final stores = (await tester.runAsync(() => _makeStores(api: api)))!;
      addTearDown(stores.dispose);
      await stores.statusStore.refresh();

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.darkTheme,
          home: MediaQuery(
            data: const MediaQueryData(
              size: Size(900, 1000),
              textScaler: TextScaler.linear(1.5),
            ),
            child: AppStringsScope(
              strings: AppStrings.fromCode('en'),
              child: Scaffold(
                body: NodesPage(
                  settingsStore: stores.settingsStore,
                  statusStore: stores.statusStore,
                ),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.byKey(const Key('node-row-peer-direct-001')));
      await tester.pumpAndSettle();
      final speedTestAction = find.byKey(
        const Key('node-detail-speedtest-peer-direct-001'),
      );
      expect(speedTestAction.hitTestable(), findsOneWidget);
      final quickAction = tester.getRect(speedTestAction);
      expect(
        quickAction.center.dy,
        closeTo(
          tester.getCenter(find.byKey(const Key('nodes-detail-close'))).dy,
          1,
        ),
      );
      final detailScroll = find
          .descendant(
            of: find.byType(DeviceDetailsDialog),
            matching: find.byType(SingleChildScrollView),
          )
          .first;
      await tester.drag(detailScroll, const Offset(0, -350));
      await tester.pumpAndSettle();
      expect(tester.getRect(speedTestAction), quickAction);
      expect(speedTestAction.hitTestable(), findsOneWidget);
      await tester.pumpAndSettle();
      await tester.tap(speedTestAction);
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('node-speedtest-start')));
      await tester.pump();
      await tester.runAsync(() async {});
      await tester.pumpAndSettle();

      final downloadIcon = tester.widget<Icon>(
        find.descendant(
          of: find.byKey(const Key('node-speedtest-dialog')),
          matching: find.byIcon(Icons.arrow_downward_rounded),
        ),
      );
      final dialog = tester.widget<Dialog>(
        find.byKey(const Key('node-speedtest-dialog')),
      );
      final iconLuminance = downloadIcon.color!.computeLuminance();
      final surfaceLuminance = dialog.backgroundColor!.computeLuminance();
      expect(
        (iconLuminance + 0.05) / (surfaceLuminance + 0.05),
        greaterThan(3),
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Nodes toolbar wraps filter and sort menus cleanly at 360px and 1.5x text scale',
    (tester) async {
      tester.view.physicalSize = const Size(360, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final base = (await tester.runAsync(_loadFixtureSnapshot))!;
      final snapshot = _snapshotWithPeers(base, _searchPeerFixtures());
      final stores = (await tester.runAsync(
        () => _makeStores(
          api: _FakeDiagnosticsApi(health: true, snapshot: snapshot),
        ),
      ))!;
      addTearDown(stores.dispose);
      await stores.statusStore.refresh();

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.darkTheme,
          home: MediaQuery(
            data: const MediaQueryData(
              size: Size(360, 640),
              textScaler: TextScaler.linear(1.5),
            ),
            child: AppStringsScope(
              strings: AppStrings.fromCode('en'),
              child: Scaffold(
                body: NodesPage(
                  settingsStore: stores.settingsStore,
                  statusStore: stores.statusStore,
                  capabilities: PlatformCapabilities.fromPlatform('android'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('nodes-summary')), findsOneWidget);
      expect(find.byKey(const Key('nodes-filter-button')), findsOneWidget);
      expect(find.byKey(const Key('nodes-sort-button')), findsOneWidget);
    },
  );
  testWidgets(
    'UI06B speed test dialog focuses inside, cancels on Escape, and captures screenshot',
    (tester) async {
      tester.view.physicalSize = const Size(1000, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final snapshot = (await tester.runAsync(_loadFixtureSnapshot))!;
      final api = _Ui06bPendingSpeedApi(snapshot);
      final stores = (await tester.runAsync(() => _makeStores(api: api)))!;
      addTearDown(stores.dispose);
      await stores.statusStore.refresh();
      await tester.pumpWidget(
        _TestApp(
          child: NodesPage(
            settingsStore: stores.settingsStore,
            statusStore: stores.statusStore,
          ),
        ),
      );
      await tester.tap(find.byKey(const Key('node-row-peer-direct-001')));
      await tester.pumpAndSettle();
      final action = find.byKey(
        const Key('node-detail-speedtest-peer-direct-001'),
      );
      await tester.ensureVisible(action);
      await tester.pumpAndSettle();
      await tester.tap(action);
      await tester.pumpAndSettle();
      final dialog = find.byType(Dialog);
      expect(dialog, findsOneWidget);
      expect(FocusScope.of(tester.element(dialog)).hasFocus, isTrue);
      await tester.tap(find.byKey(const Key('node-speedtest-start')));
      await tester.pump();
      _expectUi20StartDisabled(
        tester,
        find.byKey(const Key('node-speedtest-start')),
        reason: 'desktop pending start keeps semantic disabled contrast',
      );
      await saveUi06bScreenshot(tester, 'speed-test-dialog');
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.byType(Dialog), findsNothing);
      expect(api.cancelCalls, greaterThanOrEqualTo(1));
      expect(tester.takeException(), isNull);
      api.pending.complete(
        SpeedTestResult(
          peerVirtualIp: '10.20.0.11',
          durationMs: 10000,
          downloadMbps: 1,
          uploadMbps: 1,
          downloadBytes: 1,
          uploadBytes: 1,
        ),
      );
      await tester.pump();
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}

/// Three peers for search coverage: Laptop / NAS / Office PC with distinct
/// names, IPs, and node IDs.
List<Map<String, dynamic>> _searchPeerFixtures() {
  return [
    _peerJson(
      nodeId: 'node-laptop',
      deviceName: 'Laptop',
      virtualIp: '10.20.0.31',
      online: true,
      state: 'direct',
      activePath: 'direct',
      relayConfirmedEndpoint: null,
      direct: _latencyPathHealth(21),
      relay: _emptyPathHealth(),
      currentPathSelection: _directSelection(),
    ),
    _peerJson(
      nodeId: 'node-nas',
      deviceName: 'NAS',
      virtualIp: '10.20.0.33',
      online: true,
      state: 'relay',
      activePath: 'relay',
      relayConfirmedEndpoint: '203.0.113.10:18081',
      relayConfirmedGeneration: 5,
      direct: _emptyPathHealth(),
      relay: _latencyPathHealth(33),
      currentPathSelection: _relaySelection(),
    ),
    _peerJson(
      nodeId: 'node-office',
      deviceName: 'Office PC',
      virtualIp: '10.20.0.32',
      online: true,
      state: 'direct',
      activePath: 'direct',
      relayConfirmedEndpoint: null,
      direct: _latencyPathHealth(18),
      relay: _emptyPathHealth(),
      currentPathSelection: _directSelection(),
    ),
  ];
}

Map<String, dynamic> _latencyPathHealth(int latencyMs) => {
  'last_success_age_ms': 100,
  'last_failure_age_ms': null,
  'consecutive_failures': 0,
  'last_error': null,
  'last_error_code': null,
  'latency_ms': latencyMs,
  'rtt_ewma_ms': null,
};

Map<String, dynamic> _directSelection() => {
  'path': 'direct',
  'direct_endpoint': '198.51.100.30:60000',
  'reason_code': 'path_direct_confirmed',
  'reason': 'public UDP pair confirmed',
  'direct_confirmed': true,
  'relay_hedged': false,
};

Map<String, dynamic> _relaySelection() => {
  'path': 'relay',
  'direct_endpoint': null,
  'reason_code': 'path_relay_fallback',
  'reason': 'direct path unavailable; relay confirmed',
  'direct_confirmed': false,
  'relay_hedged': false,
};

class _Ui06bPendingSpeedApi extends _FakeDiagnosticsApi {
  _Ui06bPendingSpeedApi(DiagnosticsSnapshot snapshot)
    : super(health: true, snapshot: snapshot);
  final pending = Completer<SpeedTestResult>();
  var cancelCalls = 0;

  @override
  Future<SpeedTestResult> runSpeedTest(
    String diagnosticsUrl, {
    required String peerVirtualIp,
    Duration duration = const Duration(seconds: 10),
  }) => pending.future;

  @override
  void cancelSpeedTest() {
    cancelCalls += 1;
  }
}

class _PendingSampleSpeedApi extends _FakeDiagnosticsApi {
  _PendingSampleSpeedApi(DiagnosticsSnapshot snapshot)
    : super(health: true, snapshot: snapshot);
  final pending = Completer<SpeedTestResult>();

  @override
  Future<SpeedTestResult> runSpeedTest(
    String diagnosticsUrl, {
    required String peerVirtualIp,
    Duration duration = const Duration(seconds: 10),
  }) => pending.future;
}

class _SampleClockSpeedStore extends StatusStore {
  _SampleClockSpeedStore(SettingsStore settings, DiagnosticsApi api)
    : super(
        settingsStore: settings,
        diagnosticsApi: api,
        daemonController: _FakeDaemonController(api),
        enableFreshnessTimer: false,
        enableEventPolling: false,
      );

  Duration elapsed = Duration.zero;
  PeerSnapshot? nextSample;
  Completer<PeerSnapshot?>? pendingSample;

  @override
  Duration get speedTestElapsed => elapsed;

  @override
  Future<PeerSnapshot?> fetchSpeedTestPeerSnapshot(PeerSnapshot peer) async =>
      pendingSample == null ? nextSample : pendingSample!.future;
}
