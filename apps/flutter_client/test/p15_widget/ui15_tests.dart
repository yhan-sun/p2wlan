part of '../p15_widget_test.dart';

DiagnosticsSnapshot _ui15Snapshot(
  DiagnosticsSnapshot base,
  void Function(Map<String, dynamic> raw) mutate, {
  required int uptimeMs,
  int revision = 10,
}) {
  final raw = jsonDecode(jsonEncode(base.raw)) as Map<String, dynamic>;
  raw['revision'] = revision;
  raw['captured_revision'] = revision;
  raw['network_generation'] = 7;
  raw['process_id'] = 4242;
  raw['runtime_incarnation'] = 1;
  raw['uptime_ms'] = uptimeMs;
  raw['captured_at_ms'] = uptimeMs;
  raw['peer_snapshot_stale'] = false;
  raw['peer_snapshot_age_ms'] = 0;
  final health = Map<String, dynamic>.from(
    raw['health'] as Map<String, dynamic>,
  );
  health['status'] = 'healthy';
  health['control_connected'] = true;
  health['control_api_reachable'] = true;
  health['device_lease_healthy'] = true;
  health['reauth_required'] = false;
  raw['health'] = health;
  raw['relay_connected'] = true;
  raw['relay_selection'] = {
    'selected_region': 'cn-east',
    'selected_endpoint': 'relay.test:443',
    'selected_connect_latency_ms': 30,
    'last_error': null,
    'last_error_code': null,
    'candidates': [],
  };
  raw['stats'] = {
    'total_peers': 1,
    'direct_connections': 1,
    'relay_connections': 0,
    'total_bytes_sent': 0,
    'total_bytes_received': 0,
  };
  mutate(raw);
  return DiagnosticsSnapshot.fromJson(raw);
}

Map<String, dynamic> _ui15DirectPeer({
  String nodeId = 'ui15-peer',
  String directType = 'public_udp',
  String? activePathType = 'udp_direct',
  int latency = 12,
  int? lastSuccessAge = 50,
  int? lastFailureAge,
  String? lastError,
}) => {
  'node_id': nodeId,
  'device_name': 'UI15 laptop',
  'virtual_ip': '10.20.0.11',
  'online': true,
  'state': 'direct',
  'active_path': 'direct',
  'active_path_type': ?activePathType,
  'direct_type': directType,
  'is_relay': false,
  'relay_confirmed_endpoint': null,
  'relay_confirmed_generation': null,
  'direct': {
    'last_success_age_ms': lastSuccessAge,
    'last_failure_age_ms': lastFailureAge,
    'consecutive_failures': lastError == null ? 0 : 1,
    'latency_ms': latency,
    'latest_rtt_ms': latency,
    'jitter_ms': 2,
    'last_error': lastError,
    'last_error_code': lastError == null ? null : 'direct_probe_failed',
  },
  'relay': <String, dynamic>{},
  'current_path_selection': {
    'path': 'direct',
    'reason_code': 'path_direct_confirmed',
    'reason': 'confirmed direct path',
    'direct_confirmed': true,
    'relay_hedged': false,
  },
};

Map<String, dynamic> _ui15ProbingPeer({int probeLatency = 20}) => {
  'node_id': 'ui15-peer',
  'device_name': 'UI15 probing',
  'virtual_ip': '10.20.0.12',
  'online': true,
  'state': 'hole_punching',
  'active_path': null,
  'active_path_type': null,
  'direct_type': 'probing',
  'is_relay': false,
  'relay_confirmed_endpoint': null,
  'relay_confirmed_generation': null,
  'direct': {
    'last_success_age_ms': 50,
    'last_failure_age_ms': null,
    'consecutive_failures': 0,
    'latency_ms': probeLatency,
    'latest_rtt_ms': probeLatency,
    'jitter_ms': 1,
    'last_error': null,
    'last_error_code': null,
  },
  'relay': <String, dynamic>{},
  'current_path_selection': {
    'path': 'direct',
    'reason_code': 'path_direct_trial',
    'reason': 'direct path is being validated',
    'direct_confirmed': false,
    'relay_hedged': false,
  },
};

Map<String, dynamic> _ui15RelayPeer({
  String activePathType = 'tls_relay',
  Map<String, dynamic>? pathObservability,
}) => {
  'node_id': 'ui15-peer',
  'device_name': 'UI15 relay',
  'virtual_ip': '10.20.0.13',
  'online': true,
  'state': 'relay',
  'active_path': 'relay',
  'active_path_type': activePathType,
  'direct_type': 'relay',
  'is_relay': true,
  'relay_server': 'tls://relay.test:443',
  'relay_confirmed_endpoint': 'relay.test:443',
  'relay_confirmed_generation': 7,
  'direct': {
    'last_success_age_ms': null,
    'last_failure_age_ms': 1800,
    'consecutive_failures': 1,
    'last_error': 'direct probe timed out',
    'last_error_code': 'direct_probe_failed',
  },
  'relay': {
    'last_success_age_ms': 50,
    'last_failure_age_ms': null,
    'consecutive_failures': 0,
    'latency_ms': 43,
    'latest_rtt_ms': 43,
    'jitter_ms': 3,
    'last_error': null,
    'last_error_code': null,
  },
  'current_path_selection': {
    'path': 'relay',
    'reason_code': 'path_relay_fallback',
    'reason': 'direct path failed; relay confirmed',
    'direct_confirmed': false,
    'relay_hedged': false,
  },
  'path_observability': ?pathObservability,
};

Future<void> _ui15Wait(WidgetTester tester, bool Function() condition) async {
  await tester.runAsync(() async {
    final deadline = DateTime.now().add(const Duration(seconds: 2));
    while (!condition()) {
      if (DateTime.now().isAfter(deadline)) {
        fail('condition was not reached before timeout');
      }
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
  });
}

Widget _ui15DesktopApp(Widget child) => MaterialApp(
  theme: AppTheme.lightTheme.copyWith(platform: TargetPlatform.macOS),
  home: AppStringsScope(
    strings: AppStrings.fromCode('en'),
    child: Scaffold(body: child),
  ),
);

class _Ui15GateApi extends _FakeDiagnosticsApi {
  _Ui15GateApi({required DiagnosticsSnapshot snapshot})
    : super(health: true, snapshot: snapshot);
  Completer<DiagnosticsSnapshot>? statusGate;
  bool gateRequested = false;

  @override
  Future<DiagnosticsSnapshot> fetchStatus(String diagnosticsUrl) {
    final gate = statusGate;
    if (gate != null) {
      gateRequested = true;
      return gate.future;
    }
    return super.fetchStatus(diagnosticsUrl);
  }
}

class _Ui15PendingSpeedApi extends _FakeDiagnosticsApi {
  _Ui15PendingSpeedApi({required DiagnosticsSnapshot snapshot})
    : super(health: true, snapshot: snapshot);
  Completer<SpeedTestResult>? pending;
  int cancelCalls = 0;

  @override
  Future<SpeedTestResult> runSpeedTest(
    String diagnosticsUrl, {
    required String peerVirtualIp,
    Duration duration = const Duration(seconds: 10),
  }) {
    final request = Completer<SpeedTestResult>();
    pending = request;
    return request.future;
  }

  @override
  void cancelSpeedTest() {
    cancelCalls++;
  }
}

void _registerUi15Tests() {
  testWidgets(
    'same-revision path lifecycle syncs Home, Nodes and speedtest eligibility',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final base = (await tester.runAsync(_loadFixtureSnapshot))!;
      final initial = _ui15Snapshot(base, (raw) {
        raw['peers'] = [_ui15DirectPeer()];
      }, uptimeMs: 10000);
      final api = _FakeDiagnosticsApi(health: true, snapshot: initial);
      final stores = (await tester.runAsync(() => _makeStores(api: api)))!;
      addTearDown(stores.dispose);
      await stores.statusStore.refresh();

      await tester.pumpWidget(
        _ui15DesktopApp(
          DashboardPage(
            settingsStore: stores.settingsStore,
            statusStore: stores.statusStore,
            capabilities: PlatformCapabilities.fromPlatform('macos'),
          ),
        ),
      );
      await tester.pump();
      final identity = NetworkOverview.read(stores.statusStore)
          .peers
          .single
          .identity;
      final row = find.byKey(Key('home-device-row-$identity'));
      expect(
        find.descendant(of: row, matching: find.text('Direct')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: row, matching: find.text('12 ms')),
        findsOneWidget,
      );
      expect(
        NetworkOverview.read(stores.statusStore).peers.single.available,
        isTrue,
      );

      // Same revision: explicit active_path_type:null -> probing, no usable path.
      api.snapshot = _ui15Snapshot(base, (raw) {
        raw['peers'] = [_ui15ProbingPeer()];
        raw['relay_connected'] = false;
      }, uptimeMs: 11000);
      await stores.statusStore.refresh(silent: true);
      await tester.pump();
      expect(
        find.descendant(of: row, matching: find.text('probing')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: row, matching: find.text('12 ms')),
        findsNothing,
      );
      final probing = NetworkOverview.read(stores.statusStore)
          .peers
          .single
          .peer;
      expect(probing.path, 'probing');
      expect(
        probing.activePath == 'direct' && probing.isDirectVerified,
        isFalse,
      );

      // Same revision: verified tls_relay -> Relay, healthy diagnostics.
      api.snapshot = _ui15Snapshot(base, (raw) {
        raw['peers'] = [_ui15RelayPeer()];
      }, uptimeMs: 12000);
      await stores.statusStore.refresh(silent: true);
      await tester.pump();
      expect(
        find.descendant(of: row, matching: find.text('Relay')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: row, matching: find.text('43 ms')),
        findsOneWidget,
      );
      final relay = NetworkOverview.read(stores.statusStore).peers.single.peer;
      expect(relay.path, 'relay');
      expect(relay.activePathType, 'tls_relay');
      expect(
        buildDiagnosticsModel(
          strings: AppStrings.fromCode('en'),
          healthReachable: true,
          statusReachable: true,
          snapshotStale: false,
          snapshot: stores.statusStore.snapshot!,
        ).overall,
        DiagnosticOverall.healthy,
      );

      // Same revision: legacy missing active_path_type recovers verified Direct.
      api.snapshot = _ui15Snapshot(base, (raw) {
        raw['peers'] = [_ui15DirectPeer(activePathType: null, latency: 15)];
      }, uptimeMs: 13000);
      await stores.statusStore.refresh(silent: true);
      await tester.pump();
      expect(
        find.descendant(of: row, matching: find.text('Direct')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: row, matching: find.text('15 ms')),
        findsOneWidget,
      );
      expect(
        NetworkOverview.read(stores.statusStore).peers.single.available,
        isTrue,
      );

      // Nodes detail reflects the same path and Direct-only speedtest eligibility.
      await tester.pumpWidget(
        _TestApp(
          child: NodesPage(
            settingsStore: stores.settingsStore,
            statusStore: stores.statusStore,
          ),
        ),
      );
      await tester.pump();
      await tester.tap(find.byKey(const Key('node-row-ui15-peer')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const Key('node-detail-speedtest-ui15-peer')),
        findsOneWidget,
      );
      api.snapshot = _ui15Snapshot(base, (raw) {
        raw['peers'] = [_ui15ProbingPeer()];
        raw['relay_connected'] = false;
      }, uptimeMs: 14000);
      await stores.statusStore.refresh(silent: true);
      await tester.pump();
      expect(
        find.byKey(const Key('node-detail-speedtest-ui15-peer')),
        findsNothing,
      );
      expect(
        find.text(AppStrings.fromCode('en').probingWithProbeRtt(20)),
        findsOneWidget,
      );
      api.snapshot = _ui15Snapshot(base, (raw) {
        raw['peers'] = [_ui15RelayPeer()];
      }, uptimeMs: 15000);
      await stores.statusStore.refresh(silent: true);
      await tester.pump();
      expect(
        find.byKey(const Key('node-detail-speedtest-ui15-peer')),
        findsNothing,
      );
      expect(find.text(AppStrings.fromCode('en').relay), findsWidgets);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'same-revision probe RTT and LAN type changes rebuild Nodes detail',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final base = (await tester.runAsync(_loadFixtureSnapshot))!;
      final api = _FakeDiagnosticsApi(
        health: true,
        snapshot: _ui15Snapshot(base, (raw) {
          raw['peers'] = [_ui15ProbingPeer()];
        }, uptimeMs: 10000),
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
      await tester.pump();
      await tester.tap(find.byKey(const Key('node-row-ui15-peer')));
      await tester.pumpAndSettle();
      final strings = AppStrings.fromCode('en');
      expect(find.text(strings.probingWithProbeRtt(20)), findsOneWidget);

      api.snapshot = _ui15Snapshot(base, (raw) {
        raw['peers'] = [_ui15ProbingPeer(probeLatency: 45)];
      }, uptimeMs: 11000);
      await stores.statusStore.refresh(silent: true);
      await tester.pump();
      expect(
        find.text(strings.probingWithProbeRtt(45)),
        findsOneWidget,
        reason: 'same-revision probe RTT must rebuild the open peer detail',
      );

      api.snapshot = _ui15Snapshot(base, (raw) {
        raw['peers'] = [_ui15DirectPeer()];
      }, uptimeMs: 12000);
      await stores.statusStore.refresh(silent: true);
      await tester.pump();
      expect(find.text(strings.directTypePublic), findsOneWidget);

      api.snapshot = _ui15Snapshot(base, (raw) {
        raw['peers'] = [
          _ui15DirectPeer(directType: 'lan', activePathType: 'lan'),
        ];
      }, uptimeMs: 13000);
      await stores.statusStore.refresh(silent: true);
      await tester.pump();
      expect(
        find.text(strings.directTypeLan),
        findsOneWidget,
        reason: 'same-revision direct_type must rebuild connection type copy',
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'same-revision path_observability transition refreshes Home diagnostics',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final base = (await tester.runAsync(_loadFixtureSnapshot))!;
      Map<String, dynamic> pathReason(String reason, String kind) => {
        'schema_version': 1,
        'current_path': 'relay',
        'previous_path': 'direct',
        'last_path_change_reason': reason,
        'direct_state': 'probing',
        'transitions': [
          {
            'event_kind': kind,
            'decision': 'applied',
            'reason_code': reason,
            'previous_path': 'direct',
            'current_path': 'relay',
            'age_ms': 100,
          },
        ],
      };
      final api = _FakeDiagnosticsApi(
        health: true,
        snapshot: _ui15Snapshot(base, (raw) {
          raw['peers'] = [
            _ui15RelayPeer(
              pathObservability: pathReason(
                'relay_peer_confirmed',
                'relay_peer_confirmed',
              ),
            ),
          ];
        }, uptimeMs: 10000),
      );
      final stores = (await tester.runAsync(() => _makeStores(api: api)))!;
      addTearDown(stores.dispose);
      await stores.statusStore.refresh();
      await tester.pumpWidget(
        _ui15DesktopApp(
          DashboardPage(
            settingsStore: stores.settingsStore,
            statusStore: stores.statusStore,
            capabilities: PlatformCapabilities.fromPlatform('macos'),
          ),
        ),
      );
      await tester.pump();
      final heading = find.text('Connection diagnostics');
      await tester.ensureVisible(heading);
      await tester.tap(heading);
      await tester.pumpAndSettle();
      final strings = AppStrings.fromCode('en');
      expect(find.text(strings.eventDirectPathFailed), findsNothing);

      api.snapshot = _ui15Snapshot(base, (raw) {
        raw['peers'] = [
          _ui15RelayPeer(
            pathObservability: pathReason(
              'direct_path_failed',
              'direct_path_failed',
            ),
          ),
        ];
      }, uptimeMs: 11000);
      await stores.statusStore.refresh(silent: true);
      await tester.pump();
      expect(
        find.text(strings.eventDirectPathFailed),
        findsWidgets,
        reason: 'same-revision path_observability reason must refresh Home diagnostics',
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'same-revision relay selection failure refreshes DiagnosticsPage',
    (tester) async {
      tester.view.physicalSize = const Size(900, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final base = (await tester.runAsync(_loadFixtureSnapshot))!;
      final api = _FakeDiagnosticsApi(
        health: true,
        snapshot: _ui15Snapshot(base, (raw) {
          raw['relay_connected'] = false;
          raw['peers'] = [_ui15DirectPeer()];
        }, uptimeMs: 10000),
      );
      final stores = (await tester.runAsync(() => _makeStores(api: api)))!;
      addTearDown(stores.dispose);
      await stores.statusStore.refresh();
      await tester.pumpWidget(
        _TestApp(
          child: DiagnosticsPage(
            statusStore: stores.statusStore,
            capabilities: PlatformCapabilities.fromPlatform('macos'),
            permissionCheck: _noopPermissionCheck,
            logPreviewLoader: _noopLogPreviewLoader,
          ),
        ),
      );
      await tester.pump();
      expect(
        find.text(firstCopy(AppStrings.fromCode('en'), 'healthyTitle')),
        findsOneWidget,
      );

      api.snapshot = _ui15Snapshot(base, (raw) {
        raw['relay_connected'] = false;
        raw['relay_selection']['last_error'] = 'relay candidate failed: tls';
        raw['relay_selection']['last_error_code'] = 'tls_error';
        raw['peers'] = [_ui15DirectPeer()];
      }, uptimeMs: 11000);
      await stores.statusStore.refresh(silent: true);
      await tester.pump();
      final strings = AppStrings.fromCode('en');
      expect(
        find.text(strings.issueRelayTitle),
        findsOneWidget,
        reason: 'same-revision relay selection error must refresh diagnostics',
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'resume from offscreen refreshes same-revision connection type in Nodes detail',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final base = (await tester.runAsync(_loadFixtureSnapshot))!;
      final api = _Ui15GateApi(
        snapshot: _ui15Snapshot(base, (raw) {
          raw['peers'] = [_ui15DirectPeer()];
        }, uptimeMs: 10000),
      );
      final stores = (await tester.runAsync(() => _makeStores(api: api)))!;
      addTearDown(stores.dispose);
      await stores.statusStore.refresh();
      stores.statusStore.setAutoRefresh(enabled: true);
      await tester.pumpWidget(
        _TestApp(
          child: NodesPage(
            settingsStore: stores.settingsStore,
            statusStore: stores.statusStore,
          ),
        ),
      );
      await tester.pump();
      await tester.tap(find.byKey(const Key('node-row-ui15-peer')));
      await tester.pumpAndSettle();
      final strings = AppStrings.fromCode('en');
      expect(find.text(strings.directTypePublic), findsOneWidget);

      stores.statusStore.updateAppLifecycleState(AppLifecycleState.paused);
      final refreshed = _ui15Snapshot(base, (raw) {
        raw['peers'] = [
          _ui15DirectPeer(directType: 'lan', activePathType: 'lan'),
        ];
      }, uptimeMs: 11000);
      final gate = Completer<DiagnosticsSnapshot>();
      api.gateRequested = false;
      api.statusGate = gate;
      stores.statusStore.updateAppLifecycleState(AppLifecycleState.resumed);
      await _ui15Wait(tester, () => api.gateRequested);
      // The app is visible and paints before the refreshed status arrives.
      await tester.pump();
      expect(find.text(strings.directTypePublic), findsOneWidget);
      gate.complete(refreshed);
      api.statusGate = null;
      await _ui15Wait(
        tester,
        () => stores.statusStore.snapshot?.peers.single.activePathType == 'lan',
      );
      await tester.pump();
      expect(
        find.text(strings.directTypeLan),
        findsOneWidget,
        reason: 'resume refresh must publish a same-revision visible field change after first visible frame',
      );
      stores.statusStore.setAutoRefresh(enabled: false);
      await tester.pump(const Duration(seconds: 2));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'same-revision error freshness clears Nodes detail attention and error note',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final base = (await tester.runAsync(_loadFixtureSnapshot))!;
      final api = _FakeDiagnosticsApi(
        health: true,
        snapshot: _ui15Snapshot(base, (raw) {
          raw['peers'] = [
            _ui15DirectPeer(
              lastError: 'direct probe timed out',
              lastSuccessAge: 500,
              lastFailureAge: 100,
            ),
          ];
        }, uptimeMs: 10000),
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
      await tester.pump();
      await tester.tap(find.byKey(const Key('node-row-ui15-peer')));
      await tester.pumpAndSettle();
      final strings = AppStrings.fromCode('en');
      expect(find.byKey(const Key('peer-detail-issue-card')), findsOneWidget);

      api.snapshot = _ui15Snapshot(base, (raw) {
        raw['peers'] = [
          _ui15DirectPeer(
            lastError: 'direct probe timed out',
            lastSuccessAge: 50,
            lastFailureAge: 500,
          ),
        ];
      }, uptimeMs: 11000);
      await stores.statusStore.refresh(silent: true);
      await tester.pump();
      expect(
        NetworkOverview.read(stores.statusStore).peers.single.peer.lastError,
        isNull,
      );
      expect(find.byKey(const Key('peer-detail-issue-card')), findsNothing);
      expect(
        buildDiagnosticsModel(
          strings: strings,
          healthReachable: true,
          statusReachable: true,
          snapshotStale: false,
          snapshot: stores.statusStore.snapshot!,
        ).overall,
        DiagnosticOverall.healthy,
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'speedtest eligibility and in-flight test stop on same-revision disconnect',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final base = (await tester.runAsync(_loadFixtureSnapshot))!;
      final api = _Ui15PendingSpeedApi(
        snapshot: _ui15Snapshot(base, (raw) {
          raw['peers'] = [_ui15DirectPeer()];
        }, uptimeMs: 10000),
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
      await tester.pump();
      await tester.tap(find.byKey(const Key('node-row-ui15-peer')));
      await tester.pumpAndSettle();
      final action = find.byKey(const Key('node-detail-speedtest-ui15-peer'));
      expect(action, findsOneWidget);
      await tester.ensureVisible(action);
      await tester.pumpAndSettle();
      await tester.tap(action);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('node-speedtest-start')));
      await tester.pump();
      expect(api.pending, isNotNull);
      expect(stores.statusStore.speedTestRunning, isTrue);

      api.snapshot = _ui15Snapshot(base, (raw) {
        raw['peers'] = [
          {
            ..._ui15DirectPeer(),
            'online': false,
            'state': 'unknown',
            'active_path': null,
            'active_path_type': null,
          },
        ];
      }, uptimeMs: 11000);
      await stores.statusStore.refresh(silent: true);
      await tester.pump();
      expect(stores.statusStore.speedTestRunning, isFalse);
      expect(api.cancelCalls, greaterThanOrEqualTo(1));
      expect(action, findsNothing);
      api.pending!.complete(
        SpeedTestResult(
          peerVirtualIp: '10.20.0.11',
          durationMs: 1000,
          downloadMbps: 10,
          uploadMbps: 5,
          downloadBytes: 1000,
          uploadBytes: 500,
        ),
      );
      await tester.pump();
      expect(
        stores.statusStore.speedTestResultFor(
          stores.statusStore.snapshot!.peers.single,
        ),
        isNull,
      );
      expect(tester.takeException(), isNull);
    },
  );
}
