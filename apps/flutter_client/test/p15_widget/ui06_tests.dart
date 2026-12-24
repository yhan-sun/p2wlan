part of '../p15_widget_test.dart';

void _registerUi06Tests() {
  testWidgets(
    'Home isolates refresh activity, speed tests and the traffic chart boundary',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 860);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final stores = await _ui03Stores(tester);
      // Two changed snapshots establish a measured interval for the chart.
      final seedApi = stores.statusStore.diagnosticsApi as _FakeDiagnosticsApi;
      final seed = stores.statusStore.snapshot!;
      final seedRaw = jsonDecode(jsonEncode(seed.raw)) as Map<String, dynamic>;
      for (final peer in (seedRaw['peers'] as List<dynamic>)) {
        final map = peer as Map<String, dynamic>;
        map['bytes_sent'] = ((map['bytes_sent'] as num?) ?? 0).toInt() + 4096;
        map['bytes_received'] =
            ((map['bytes_received'] as num?) ?? 0).toInt() + 8192;
      }
      seedApi.snapshot = DiagnosticsSnapshot.fromJson(seedRaw);
      await tester.runAsync(() async {
        await stores.statusStore.refresh();
      });
      await tester.pumpWidget(
        _DesignSystemHost(dark: false, child: _ui03Page(stores, 'dashboard')),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      expect(tester.takeException(), isNull);
      final plot = find.byKey(const Key('home-activity-plot'));
      expect(plot, findsOneWidget);
      expect(
        find.ancestor(of: plot, matching: find.byType(RepaintBoundary)),
        findsAtLeastNWidgets(1),
        reason: 'traffic chart paints inside its own repaint boundary',
      );
      final chartBoundaries = find.ancestor(
        of: plot,
        matching: find.byType(RepaintBoundary),
      );
      expect(chartBoundaries, findsAtLeastNWidgets(2));

      // Instrument phase timings on a data-changing refresh.
      final phases = <String>[];
      UiPerfProbe.onSample = (phase, micros) {
        phases.add(phase);
      };
      addTearDown(() => UiPerfProbe.onSample = null);
      final api = stores.statusStore.diagnosticsApi as _FakeDiagnosticsApi;
      final base = (await tester.runAsync(_loadFixtureSnapshot))!;
      final raw = jsonDecode(jsonEncode(base.raw)) as Map<String, dynamic>;
      final peers = raw['peers'] as List<dynamic>;
      final firstPeer = peers.first as Map<String, dynamic>;
      firstPeer['device_name'] = '重新命名的设备';
      final directory = firstPeer['direct'] as Map<String, dynamic>?;
      if (directory != null) directory['latency_ms'] = 42;
      api.snapshot = DiagnosticsSnapshot.fromJson(raw);
      await tester.runAsync(() async {
        await stores.statusStore.refresh();
      });
      await tester.pump();
      expect(phases, contains('dashboard.networkOverview'));
      expect(phases, contains('dashboard.countPeers'));

      // Publish the first steady zero-rate interval before measuring.
      await tester.runAsync(() async {
        await stores.statusStore.refresh();
      });
      await tester.pump();

      // Explicit refresh with an identical snapshot does not rebuild the page.
      final rebuilds = <String, int>{};
      debugOnRebuildDirtyWidget = (element, builtOnce) {
        final name = element.widget.runtimeType.toString();
        rebuilds[name] = (rebuilds[name] ?? 0) + 1;
      };
      addTearDown(() => debugOnRebuildDirtyWidget = null);
      for (var i = 0; i < 3; i++) {
        await tester.runAsync(() async {
          await stores.statusStore.refresh();
        });
        await tester.pump();
      }
      debugOnRebuildDirtyWidget = null;
      expect(rebuilds['_NetworkActivity'], isNull);
      expect(rebuilds['_DesktopOnlineDevices'], isNull);
      expect(rebuilds['DashboardPage'], isNull);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.macOS),
  );

  testWidgets(
    'dashboard caches unchanged sections across single-device updates',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 860);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final base = (await tester.runAsync(_loadFixtureSnapshot))!;
      final raw = jsonDecode(jsonEncode(base.raw)) as Map<String, dynamic>;
      final template =
          (raw['peers'] as List<dynamic>).first as Map<String, dynamic>;
      raw['peers'] = [
        for (var i = 0; i < 10; i++)
          {
            ...template,
            'node_id': 'cache-peer-$i',
            'device_name': 'Cache peer $i',
            'virtual_ip': '10.50.0.${i + 2}',
            'online': true,
            'state': 'direct',
            'active_path': 'direct',
            'bytes_sent': 1024 + i * 16,
            'bytes_received': 2048 + i * 32,
            'direct': {
              'last_success_age_ms': 0,
              'latency_ms': 12 + i,
              'rtt_ewma_ms': 12 + i,
            },
          },
      ];
      (raw['stats'] as Map<String, dynamic>)['total_peers'] = 10;
      raw['revision'] = 10;
      raw['captured_revision'] = 10;
      final api = _FakeDiagnosticsApi(
        health: true,
        snapshot: DiagnosticsSnapshot.fromJson(raw),
      );
      final stores = (await tester.runAsync(() => _makeStores(api: api)))!;
      addTearDown(stores.dispose);
      await tester.runAsync(stores.statusStore.refresh);
      await tester.pumpWidget(
        _DesignSystemHost(dark: false, child: _ui03Page(stores, 'dashboard')),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      expect(tester.takeException(), isNull);
      // Warm the first zero-rate interval.
      await tester.runAsync(stores.statusStore.refresh);
      await tester.pump();

      Map<String, int> measure() {
        final rebuilds = <String, int>{};
        debugOnRebuildDirtyWidget = (element, builtOnce) {
          final name = element.widget.runtimeType.toString();
          rebuilds[name] = (rebuilds[name] ?? 0) + 1;
        };
        return rebuilds;
      }

      Future<void> applyPeerChange(int index, int revision) async {
        final next = jsonDecode(jsonEncode(raw)) as Map<String, dynamic>;
        final peers = next['peers'] as List<dynamic>;
        final peer = peers[index] as Map<String, dynamic>;
        peer['bytes_sent'] = (peer['bytes_sent'] as num) + 4096;
        final direct = peer['direct'] as Map<String, dynamic>;
        direct['latency_ms'] = (direct['latency_ms'] as num) + 5;
        peer['direct'] = direct;
        next['revision'] = revision;
        next['captured_revision'] = revision;
        api.snapshot = DiagnosticsSnapshot.fromJson(next);
        await tester.runAsync(stores.statusStore.refresh);
        await tester.pump();
        raw['revision'] = revision;
        raw['captured_revision'] = revision;
      }

      final offscreen = measure();
      await applyPeerChange(9, 11);
      debugOnRebuildDirtyWidget = null;
      expect(offscreen['_DesktopConnection'], isNull);
      expect(offscreen['_DesktopOnlineDevices'], isNull);
      expect(offscreen['DesktopDeviceRow'], isNull);

      final onscreen = measure();
      await applyPeerChange(0, 12);
      debugOnRebuildDirtyWidget = null;
      expect(onscreen['_DesktopConnection'], isNull);
      expect(onscreen['DesktopDeviceRow'], 1);
      expect(onscreen['_DesktopOnlineDevices'], 1);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.macOS),
  );

  testWidgets('device catalog virtualizes a large peer list', (tester) async {
    tester.view.physicalSize = const Size(1280, 760);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final base = (await tester.runAsync(_loadFixtureSnapshot))!;
    final raw = jsonDecode(jsonEncode(base.raw)) as Map<String, dynamic>;
    final template =
        (raw['peers'] as List<dynamic>).first as Map<String, dynamic>;
    const total = 120;
    raw['peers'] = [
      for (var i = 0; i < total; i++)
        {
          ...template,
          'node_id': 'large-peer-$i',
          'device_name': 'Large catalog device $i',
          'virtual_ip': '10.40.${i ~/ 250}.${i % 250 + 3}',
          'online': i.isEven,
          'bytes_sent': 1024 + i,
          'bytes_received': 2048 + i,
        },
    ];
    (raw['stats'] as Map<String, dynamic>)['total_peers'] = total;
    final snapshot = DiagnosticsSnapshot.fromJson(raw);
    final stores = (await tester.runAsync(
      () => _makeStores(
        api: _FakeDiagnosticsApi(health: true, snapshot: snapshot),
      ),
    ))!;
    addTearDown(stores.dispose);
    await tester.runAsync(() async {
      await stores.statusStore.refresh();
    });
    await tester.pumpWidget(
      _DesignSystemHost(dark: false, child: _ui03Page(stores, 'devices')),
    );
    await tester.pump();
    expect(tester.takeException(), isNull);
    final builtRows = find.byType(DesktopDeviceRow).evaluate().length;
    expect(builtRows, greaterThan(0));
    expect(
      builtRows,
      lessThan(total ~/ 2),
      reason: 'SliverList.builder only builds the visible catalog window',
    );
    await tester.drag(find.byType(Scrollable).first, const Offset(0, -600));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(tester.takeException(), isNull);
    expect(find.byType(DesktopDeviceRow).evaluate().length, lessThan(total));
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));
}
