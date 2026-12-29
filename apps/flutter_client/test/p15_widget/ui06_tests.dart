part of '../p15_widget_test.dart';

Map<String, dynamic> _ui06CacheRaw(
  DiagnosticsSnapshot base, {
  int peerCount = 10,
}) {
  final raw = jsonDecode(jsonEncode(base.raw)) as Map<String, dynamic>;
  final template =
      (raw['peers'] as List<dynamic>).first as Map<String, dynamic>;
  raw['peers'] = [
    for (var i = 0; i < peerCount; i++)
      {
        ...template,
        'node_id': 'cache-peer-$i',
        'device_name': 'Cache peer $i',
        'virtual_ip': '10.50.0.${i + 2}',
        'endpoint': '198.51.100.${20 + i}:61111',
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
  (raw['stats'] as Map<String, dynamic>)['total_peers'] = peerCount;
  raw['process_id'] = 4242;
  raw['runtime_incarnation'] = 1;
  raw['network_generation'] = 7;
  raw['network_id'] = 'default';
  raw['revision'] = 10;
  raw['captured_revision'] = 10;
  return raw;
}

Future<_Stores> _ui06CacheStores(
  WidgetTester tester,
  Map<String, dynamic> raw,
) async {
  final api = _FakeDiagnosticsApi(
    health: true,
    snapshot: DiagnosticsSnapshot.fromJson(raw),
  );
  final stores = (await tester.runAsync(() => _makeStores(api: api)))!;
  addTearDown(stores.dispose);
  await tester.runAsync(stores.statusStore.refresh);
  return stores;
}

class _Ui06CacheHost extends StatelessWidget {
  const _Ui06CacheHost({
    required this.child,
    this.dark = false,
    this.language = 'en',
    this.textScale = 1,
  });

  final Widget child;
  final bool dark;
  final String language;
  final double textScale;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      theme: AppTheme.lightTheme.copyWith(platform: TargetPlatform.macOS),
      darkTheme: AppTheme.darkTheme.copyWith(platform: TargetPlatform.macOS),
      themeMode: dark ? ThemeMode.dark : ThemeMode.light,
      home: AppStringsScope(
        strings: AppStrings.fromCode(language),
        child: MediaQuery(
          data: MediaQueryData(
            size: const Size(1280, 860),
            devicePixelRatio: 1,
            textScaler: TextScaler.linear(textScale),
          ),
          child: Scaffold(body: child),
        ),
      ),
    );
  }
}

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

      // Explicit refresh with identical counters still produces measured
      // traffic intervals; only the chart section needs those updates.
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
      expect(
        rebuilds['_NetworkActivity'],
        3,
        reason: 'each measured traffic interval refreshes the chart',
      );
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

  testWidgets(
    'cached row actions resolve latest peer across generation replacement',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 860);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final base = (await tester.runAsync(_loadFixtureSnapshot))!;
      final raw = _ui06CacheRaw(base);
      final stores = await _ui06CacheStores(tester, raw);
      final api = stores.statusStore.diagnosticsApi as _FakeDiagnosticsApi;
      final opened = <PeerSnapshot>[];
      await tester.pumpWidget(
        _Ui06CacheHost(
          child: DashboardPage(
            settingsStore: stores.settingsStore,
            statusStore: stores.statusStore,
            capabilities: PlatformCapabilities.fromPlatform('macos'),
            onOpenPeer: opened.add,
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      await tester.runAsync(stores.statusStore.refresh);
      await tester.pump();
      expect(tester.takeException(), isNull);
      final row = find.byKey(
        const Key('home-device-row-["primary","cache-peer-0"]'),
      );
      expect(row, findsOneWidget);

      final next = jsonDecode(jsonEncode(raw)) as Map<String, dynamic>;
      next['process_id'] = 4243;
      next['runtime_incarnation'] = 2;
      next['network_generation'] = 8;
      next['revision'] = 11;
      next['captured_revision'] = 11;
      final peer0 =
          (next['peers'] as List<dynamic>).first as Map<String, dynamic>;
      // Detail-only update: row rendering fields stay identical.
      peer0['endpoint'] = '198.51.100.99:61111';
      api.snapshot = DiagnosticsSnapshot.fromJson(next);
      final rebuilds = <String, int>{};
      debugOnRebuildDirtyWidget = (element, builtOnce) {
        final name = element.widget.runtimeType.toString();
        rebuilds[name] = (rebuilds[name] ?? 0) + 1;
      };
      await tester.runAsync(stores.statusStore.refresh);
      await tester.pump();
      debugOnRebuildDirtyWidget = null;
      expect(rebuilds['DesktopDeviceRow'], isNull);
      expect(rebuilds['_DesktopOnlineDevices'], isNull);

      await tester.ensureVisible(row);
      await tester.pump();
      await tester.tap(row);
      await tester.pump();
      expect(opened, isNotEmpty);
      expect(opened.last.nodeId, 'cache-peer-0');
      expect(opened.last.endpoint, '198.51.100.99:61111');
      expect(tester.takeException(), isNull);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.macOS),
  );

  testWidgets(
    'row cache uses structured signatures for delimiter-containing names',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 860);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final base = (await tester.runAsync(_loadFixtureSnapshot))!;
      final raw = _ui06CacheRaw(base);
      final peer0 =
          (raw['peers'] as List<dynamic>).first as Map<String, dynamic>;
      peer0['device_name'] = 'Split|Name';
      peer0['virtual_ip'] = '10.50.0.2';
      final stores = await _ui06CacheStores(tester, raw);
      final api = stores.statusStore.diagnosticsApi as _FakeDiagnosticsApi;
      await tester.pumpWidget(
        _Ui06CacheHost(
          child: DashboardPage(
            settingsStore: stores.settingsStore,
            statusStore: stores.statusStore,
            capabilities: PlatformCapabilities.fromPlatform('macos'),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      await tester.runAsync(stores.statusStore.refresh);
      await tester.pump();
      expect(find.text('Split|Name'), findsOneWidget);

      final next = jsonDecode(jsonEncode(raw)) as Map<String, dynamic>;
      final nextPeer0 =
          (next['peers'] as List<dynamic>).first as Map<String, dynamic>;
      // Old pipe-joined signatures collide for these two pairs.
      nextPeer0['device_name'] = 'Split';
      nextPeer0['virtual_ip'] = 'Name|10.50.0.2';
      next['revision'] = 11;
      next['captured_revision'] = 11;
      api.snapshot = DiagnosticsSnapshot.fromJson(next);
      await tester.runAsync(stores.statusStore.refresh);
      await tester.pump();
      expect(find.text('Split|Name'), findsNothing);
      expect(find.text('Split'), findsOneWidget);
      expect(find.text('Name|10.50.0.2'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.macOS),
  );

  testWidgets(
    'cached rows respect language, theme, text scale and removal/re-add',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 860);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final base = (await tester.runAsync(_loadFixtureSnapshot))!;
      final raw = _ui06CacheRaw(base, peerCount: 2);
      final stores = await _ui06CacheStores(tester, raw);
      final api = stores.statusStore.diagnosticsApi as _FakeDiagnosticsApi;
      final opened = <PeerSnapshot>[];
      Widget buildHost({
        bool dark = false,
        String language = 'en',
        double textScale = 1,
      }) => _Ui06CacheHost(
        dark: dark,
        language: language,
        textScale: textScale,
        child: DashboardPage(
          settingsStore: stores.settingsStore,
          statusStore: stores.statusStore,
          capabilities: PlatformCapabilities.fromPlatform('macos'),
          onOpenPeer: opened.add,
        ),
      );
      await tester.pumpWidget(buildHost());
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      await tester.runAsync(stores.statusStore.refresh);
      await tester.pump();
      final row = find.byKey(
        const Key('home-device-row-["primary","cache-peer-0"]'),
      );
      expect(row, findsOneWidget);
      expect(
        find.byTooltip(AppStrings.fromCode('en').deviceActions),
        findsWidgets,
      );
      final nameText = find.descendant(
        of: row,
        matching: find.text('Cache peer 0'),
      );
      expect(tester.widget<Text>(nameText).maxLines, 2);

      await tester.pumpWidget(
        buildHost(dark: true, language: 'zh-Hans', textScale: 2),
      );
      await tester.pump();
      expect(
        find.byTooltip(AppStrings.fromCode('zh-Hans').deviceActions),
        findsWidgets,
      );
      expect(tester.widget<Text>(nameText).maxLines, isNull);
      expect(tester.takeException(), isNull);

      // Remove the first device, then re-add the same identity with new data.
      final removed = jsonDecode(jsonEncode(raw)) as Map<String, dynamic>;
      (removed['peers'] as List<dynamic>).removeAt(0);
      (removed['stats'] as Map<String, dynamic>)['total_peers'] = 1;
      removed['revision'] = 12;
      removed['captured_revision'] = 12;
      api.snapshot = DiagnosticsSnapshot.fromJson(removed);
      await tester.runAsync(stores.statusStore.refresh);
      await tester.pump();
      expect(row, findsNothing);

      final readded = jsonDecode(jsonEncode(raw)) as Map<String, dynamic>;
      final readdedPeer =
          (readded['peers'] as List<dynamic>).first as Map<String, dynamic>;
      readdedPeer['device_name'] = 'Cache peer 0 readded';
      readdedPeer['virtual_ip'] = '10.50.0.99';
      readdedPeer['endpoint'] = '198.51.100.77:61111';
      readded['revision'] = 13;
      readded['captured_revision'] = 13;
      api.snapshot = DiagnosticsSnapshot.fromJson(readded);
      await tester.runAsync(stores.statusStore.refresh);
      await tester.pump();
      expect(row, findsOneWidget);
      expect(find.text('Cache peer 0 readded'), findsOneWidget);
      expect(find.text('10.50.0.99'), findsOneWidget);
      await tester.tap(row);
      await tester.pump();
      expect(opened.last.nodeId, 'cache-peer-0');
      expect(opened.last.virtualIp, '10.50.0.99');
      expect(opened.last.endpoint, '198.51.100.77:61111');
      expect(tester.takeException(), isNull);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.macOS),
  );

  testWidgets(
    'diagnostic option signature follows roster labels not endpoint-only noise',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 860);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final base = (await tester.runAsync(_loadFixtureSnapshot))!;
      final raw = _ui06CacheRaw(base);
      final stores = await _ui06CacheStores(tester, raw);
      final api = stores.statusStore.diagnosticsApi as _FakeDiagnosticsApi;
      await tester.pumpWidget(
        _Ui06CacheHost(
          child: DashboardPage(
            settingsStore: stores.settingsStore,
            statusStore: stores.statusStore,
            capabilities: PlatformCapabilities.fromPlatform('macos'),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      await tester.runAsync(stores.statusStore.refresh);
      await tester.pump();
      expect(tester.takeException(), isNull);

      Map<String, int> measure() {
        final rebuilds = <String, int>{};
        debugOnRebuildDirtyWidget = (element, builtOnce) {
          final name = element.widget.runtimeType.toString();
          rebuilds[name] = (rebuilds[name] ?? 0) + 1;
        };
        return rebuilds;
      }

      final endpointOnly = jsonDecode(jsonEncode(raw)) as Map<String, dynamic>;
      final peer9 =
          (endpointOnly['peers'] as List<dynamic>)[9] as Map<String, dynamic>;
      peer9['endpoint'] = '198.51.100.200:61111';
      endpointOnly['revision'] = 11;
      endpointOnly['captured_revision'] = 11;
      api.snapshot = DiagnosticsSnapshot.fromJson(endpointOnly);
      final first = measure();
      await tester.runAsync(stores.statusStore.refresh);
      await tester.pump();
      debugOnRebuildDirtyWidget = null;
      expect(first['_DesktopHomeDiagnostics'], isNull);

      final renamed =
          jsonDecode(jsonEncode(endpointOnly)) as Map<String, dynamic>;
      final renamedPeer =
          (renamed['peers'] as List<dynamic>)[9] as Map<String, dynamic>;
      renamedPeer['device_name'] = 'Renamed offscreen peer';
      renamed['revision'] = 12;
      renamed['captured_revision'] = 12;
      api.snapshot = DiagnosticsSnapshot.fromJson(renamed);
      final second = measure();
      await tester.runAsync(stores.statusStore.refresh);
      await tester.pump();
      debugOnRebuildDirtyWidget = null;
      expect(second['_DesktopHomeDiagnostics'], isNotNull);
      expect(tester.takeException(), isNull);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.macOS),
  );
}
