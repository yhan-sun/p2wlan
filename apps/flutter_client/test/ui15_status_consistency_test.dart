import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:p2wlan_flutter_client/app/app_strings.dart';
import 'package:p2wlan_flutter_client/core/api/diagnostics_api.dart';
import 'package:p2wlan_flutter_client/core/daemon/daemon_controller.dart';
import 'package:p2wlan_flutter_client/core/models/diagnostics_models.dart';
import 'package:p2wlan_flutter_client/core/presentation/network_overview.dart';
import 'package:p2wlan_flutter_client/core/rooms/parallel_rooms.dart';
import 'package:p2wlan_flutter_client/core/security/secure_token_repository.dart';
import 'package:p2wlan_flutter_client/core/state/settings_store.dart';
import 'package:p2wlan_flutter_client/core/state/status_store.dart';
import 'package:p2wlan_flutter_client/features/diagnostics/diagnostics_model.dart';

class _Api extends DiagnosticsApi {
  _Api(this.snapshot);
  DiagnosticsSnapshot snapshot;
  final tests = <Completer<SpeedTestResult>>[];
  Completer<SpeedTestResult>? activeTest;
  int cancelCalls = 0;
  int statusCalls = 0;

  @override
  Future<bool> fetchHealth(String diagnosticsUrl) async => true;

  @override
  Future<DiagnosticsSnapshot> fetchStatus(String diagnosticsUrl) async {
    statusCalls++;
    return snapshot;
  }

  @override
  Future<RoutesResponse> verifyRoutes(String diagnosticsUrl) async =>
      const RoutesResponse(
        contractVersion: 1,
        interfaceName: 'p2wlan',
        mtu: 1500,
        healthy: true,
        conflictCount: 0,
        entries: [],
      );

  @override
  Future<SpeedTestResult> runSpeedTest(
    String diagnosticsUrl, {
    required String peerVirtualIp,
    Duration duration = const Duration(seconds: 10),
  }) {
    final request = Completer<SpeedTestResult>();
    tests.add(request);
    activeTest = request;
    return request.future;
  }

  @override
  void cancelSpeedTest() {
    cancelCalls++;
    activeTest = null;
  }
}

class _FakeDaemonController extends DaemonController {
  _FakeDaemonController(DiagnosticsApi api) : super(diagnosticsApi: api);
  @override
  Future<DaemonCommandResult> start(
    AppSettings settings, {
    int? vpnSettingsRevision,
  }) async => const DaemonCommandResult(ok: true, message: 'fake start');
  @override
  Future<DaemonCommandResult> stop(String diagnosticsUrl) async =>
      const DaemonCommandResult(ok: true, message: 'fake stop');
}

class _Harness {
  _Harness(this.dir, this.settings, this.api, this.store);
  final Directory dir;
  final SettingsStore settings;
  final _Api api;
  final StatusStore store;

  static Future<_Harness> create(DiagnosticsSnapshot snapshot) async {
    final dir = await Directory.systemTemp.createTemp('p2wlan_ui15_');
    final settings = SettingsStore(
      settingsFile: File('${dir.path}/settings.json'),
      tokenRepository: InMemorySecureTokenRepository(),
    );
    await settings.load();
    await settings.updateSettings(
      settings.settings.copyWith(
        diagnosticsUrl: 'http://127.0.0.1:39277',
        languageCode: 'en',
      ),
    );
    final api = _Api(snapshot);
    final store = StatusStore(
      settingsStore: settings,
      diagnosticsApi: api,
      daemonController: _FakeDaemonController(api),
      parallelRooms: ParallelRooms(
        readSettings: () => settings.settings,
        runtimeFactory: (_) => throw UnimplementedError(),
        supported: false,
        refreshInterval: Duration.zero,
      ),
      enableEventPolling: false,
      enableFreshnessTimer: false,
      routeVerificationInterval: const Duration(days: 1),
    );
    return _Harness(dir, settings, api, store);
  }

  Future<void> dispose() async {
    store.dispose();
    settings.dispose();
    await dir.delete(recursive: true);
  }
}

Map<String, dynamic> _baseRaw() {
  final raw = jsonDecode(
    File('test/fixtures/status_connected.json').readAsStringSync(),
  ) as Map<String, dynamic>;
  raw['revision'] = 10;
  raw['captured_revision'] = 10;
  raw['network_generation'] = 7;
  raw['process_id'] = 4242;
  raw['runtime_incarnation'] = 1;
  raw['uptime_ms'] = 10000;
  raw['captured_at_ms'] = 10000;
  raw['peer_snapshot_stale'] = false;
  raw['peer_snapshot_age_ms'] = 0;
  raw['relay_connected'] = true;
  raw['relay_servers'] = ['relay.test:443'];
  raw['relay_selection'] = {
    'selected_region': 'cn-east',
    'selected_endpoint': 'relay.test:443',
    'selected_connect_latency_ms': 30,
    'last_error': null,
    'last_error_code': null,
    'candidates': [],
  };
  final health = Map<String, dynamic>.from(
    raw['health'] as Map<String, dynamic>,
  );
  health['status'] = 'healthy';
  health['control_connected'] = true;
  health['control_api_reachable'] = true;
  health['device_lease_healthy'] = true;
  health['reauth_required'] = false;
  raw['health'] = health;
  raw['stats'] = {
    'total_peers': 1,
    'direct_connections': 1,
    'relay_connections': 0,
    'total_bytes_sent': 0,
    'total_bytes_received': 0,
  };
  return raw;
}

Map<String, dynamic> _directPeer({
  String nodeId = 'ui15-peer',
  String state = 'direct',
  String? activePath = 'direct',
  String? activePathType = 'udp_direct',
  String directType = 'public_udp',
  int latency = 12,
  String? lastError,
  int? lastSuccessAge = 50,
  int? lastFailureAge,
  int? consecutiveFailures = 0,
  Map<String, dynamic>? pathObservability,
}) => {
  'node_id': nodeId,
  'device_name': 'UI15 laptop',
  'virtual_ip': '10.20.0.11',
  'online': true,
  'state': state,
  'active_path': activePath,
  'active_path_type': ?activePathType,
  'direct_type': directType,
  'is_relay': false,
  'relay_confirmed_endpoint': null,
  'relay_confirmed_generation': null,
  'direct': {
    'last_success_age_ms': lastSuccessAge,
    'last_failure_age_ms': lastFailureAge,
    'consecutive_failures': consecutiveFailures,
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
  'path_observability': pathObservability ?? {},
};

Map<String, dynamic> _probingPeer({
  String nodeId = 'ui15-peer',
  int probeLatency = 20,
  Map<String, dynamic>? pathObservability,
}) => {
  'node_id': nodeId,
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
  'path_observability': pathObservability ?? {},
};

Map<String, dynamic> _relayPeer({
  String nodeId = 'ui15-peer',
  String activePathType = 'relay',
  String relayServer = 'relay://relay.test:443',
  String confirmedEndpoint = 'relay.test:443',
  int? confirmedGeneration = 7,
  int latency = 43,
  Map<String, dynamic>? pathObservability,
}) => {
  'node_id': nodeId,
  'device_name': 'UI15 relay',
  'virtual_ip': '10.20.0.13',
  'online': true,
  'state': 'relay',
  'active_path': 'relay',
  'active_path_type': activePathType,
  'direct_type': 'relay',
  'is_relay': true,
  'relay_server': relayServer,
  'relay_confirmed_endpoint': confirmedEndpoint,
  'relay_confirmed_generation': confirmedGeneration,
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
    'latency_ms': latency,
    'latest_rtt_ms': latency,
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
  'path_observability': pathObservability ?? {},
};

DiagnosticsSnapshot _snapshot(
  void Function(Map<String, dynamic> raw) mutate, {
  int uptime = 10000,
}) {
  final raw = _baseRaw();
  raw['uptime_ms'] = uptime;
  raw['captured_at_ms'] = uptime;
  mutate(raw);
  return DiagnosticsSnapshot.fromJson(raw);
}

DiagnosticOverall _overall(DiagnosticsSnapshot snapshot) =>
    buildDiagnosticsModel(
      strings: AppStrings.fromCode('en'),
      healthReachable: true,
      statusReachable: true,
      snapshotStale: false,
      snapshot: snapshot,
    ).overall;

void main() {
  test(
    'same revision tls_relay and relay confirmation updates notify projections',
    () async {
      final initial = _snapshot((raw) {
        raw['peers'] = [_relayPeer()];
      }, uptime: 10000);
      final harness = await _Harness.create(initial);
      addTearDown(harness.dispose);
      await harness.store.refresh();
      var notifications = 0;
      harness.store.addListener(() => notifications++);

      final next = _snapshot((raw) {
        raw['peers'] = [
          _relayPeer(
            activePathType: 'tls_relay',
            relayServer: 'tls://relay.test:443',
            confirmedEndpoint: 'relay-b.test:443',
          ),
        ];
      }, uptime: 11000);
      expect(next.revision, initial.revision);
      harness.api.snapshot = next;
      await harness.store.refresh();

      expect(
        notifications,
        1,
        reason: 'active_path_type/relay confirmation change is data-visible',
      );
      final peer = NetworkOverview.read(harness.store).peers.single.peer;
      expect(peer.activePathType, 'tls_relay');
      expect(peer.relayConfirmedEndpoint, 'relay-b.test:443');
      expect(peer.path, 'relay');
      expect(peer.isRelayVerified, isTrue);
      expect(_overall(next), DiagnosticOverall.healthy);
    },
  );

  test(
    'same revision probe RTT change notifies and updates overview',
    () async {
      final initial = _snapshot((raw) {
        raw['peers'] = [_probingPeer(probeLatency: 20)];
      });
      final harness = await _Harness.create(initial);
      addTearDown(harness.dispose);
      await harness.store.refresh();
      var notifications = 0;
      harness.store.addListener(() => notifications++);

      final next = _snapshot((raw) {
        raw['peers'] = [_probingPeer(probeLatency: 45)];
      }, uptime: 11000);
      harness.api.snapshot = next;
      await harness.store.refresh();

      expect(
        notifications,
        1,
        reason: 'probe RTT is rendered while path remains probing',
      );
      final peer = NetworkOverview.read(harness.store).peers.single.peer;
      expect(peer.path, 'probing');
      expect(peer.probeLatencyMs, 45);
      expect(peer.latencyMs, isNull);
    },
  );

  test(
    'same revision direct LAN type and legacy active_path_type update notify',
    () async {
      final initial = _snapshot((raw) {
        raw['peers'] = [_directPeer()];
      });
      final harness = await _Harness.create(initial);
      addTearDown(harness.dispose);
      await harness.store.refresh();
      var notifications = 0;
      harness.store.addListener(() => notifications++);

      final lan = _snapshot((raw) {
        raw['peers'] = [_directPeer(directType: 'lan', activePathType: 'lan')];
      }, uptime: 11000);
      harness.api.snapshot = lan;
      await harness.store.refresh();
      expect(
        notifications,
        1,
        reason: 'direct path type changes visible connection copy',
      );
      expect(
        NetworkOverview.read(harness.store).peers.single.peer.connectionType,
        'lan',
      );

      // Legacy snapshot without active_path_type must stay Direct; adding the
      // explicit field does not require changing any other visible fact.
      final legacy = _snapshot((raw) {
        raw['peers'] = [
          _directPeer(directType: 'public_udp', activePathType: null),
        ];
      }, uptime: 12000);
      harness.api.snapshot = legacy;
      await harness.store.refresh();
      final beforeLegacy = notifications;
      final explicit = _snapshot((raw) {
        raw['peers'] = [
          _directPeer(directType: 'public_udp', activePathType: 'udp_direct'),
        ];
      }, uptime: 13000);
      harness.api.snapshot = explicit;
      await harness.store.refresh();
      expect(
        notifications,
        beforeLegacy + 1,
        reason: 'explicit daemon active_path_type is part of the snapshot data',
      );
      expect(
        NetworkOverview.read(harness.store).peers.single.peer.activePathType,
        'udp_direct',
      );
    },
  );

  test('same revision path_observability transition notifies while path stays relay', () async {
    final initial = _snapshot((raw) {
      raw['peers'] = [
        _relayPeer(
          pathObservability: {
            'schema_version': 1,
            'current_path': 'relay',
            'previous_path': 'direct',
            'last_path_change_reason': 'relay_peer_confirmed',
            'direct_state': 'probing',
            'transitions': [
              {
                'event_kind': 'relay_peer_confirmed',
                'decision': 'applied',
                'reason_code': 'relay_peer_confirmed',
                'previous_path': 'direct',
                'current_path': 'relay',
                'age_ms': 100,
              },
            ],
          },
        ),
      ];
    });
    final harness = await _Harness.create(initial);
    addTearDown(harness.dispose);
    await harness.store.refresh();
    var notifications = 0;
    harness.store.addListener(() => notifications++);

    final next = _snapshot((raw) {
      raw['peers'] = [
        _relayPeer(
          pathObservability: {
            'schema_version': 1,
            'current_path': 'relay',
            'previous_path': 'direct',
            'last_path_change_reason': 'direct_path_failed',
            'direct_state': 'failed',
            'transitions': [
              {
                'event_kind': 'relay_peer_confirmed',
                'decision': 'applied',
                'reason_code': 'relay_peer_confirmed',
                'previous_path': 'direct',
                'current_path': 'relay',
                'age_ms': 1100,
              },
              {
                'event_kind': 'direct_path_failed',
                'decision': 'applied',
                'reason_code': 'direct_path_failed',
                'previous_path': 'direct',
                'current_path': 'relay',
                'age_ms': 200,
              },
            ],
          },
        ),
      ];
    }, uptime: 11000);
    harness.api.snapshot = next;
    await harness.store.refresh();
    expect(
      notifications,
      1,
      reason: 'transition/reason changes are shown by path diagnostics',
    );
    final path = NetworkOverview.read(harness.store)
        .peers
        .single
        .peer
        .pathObservability;
    expect(path.lastPathChangeReason, 'direct_path_failed');
  });

  test('same revision relay selection failure notifies and updates diagnostics model', () async {
    final initial = _snapshot((raw) {
      raw['relay_connected'] = false;
      raw['peers'] = [_directPeer()];
    });
    final harness = await _Harness.create(initial);
    addTearDown(harness.dispose);
    await harness.store.refresh();
    expect(_overall(harness.store.snapshot!), DiagnosticOverall.healthy);
    var notifications = 0;
    harness.store.addListener(() => notifications++);

    final next = _snapshot((raw) {
      raw['relay_connected'] = false;
      raw['relay_selection']['last_error'] = 'relay candidate failed: tls';
      raw['relay_selection']['last_error_code'] = 'tls_error';
      raw['peers'] = [_directPeer()];
    }, uptime: 11000);
    harness.api.snapshot = next;
    await harness.store.refresh();
    expect(
      notifications,
      1,
      reason: 'relay selection error affects current diagnostics issue',
    );
    final model = buildDiagnosticsModel(
      strings: AppStrings.fromCode('en'),
      healthReachable: true,
      statusReachable: true,
      snapshotStale: false,
      snapshot: harness.store.snapshot!,
    );
    expect(model.issues.map((i) => i.kind), [DiagnosticIssueKind.relay]);
  });

  test('same revision explicit null, tls_relay, recovery and legacy paths stay consistent', () async {
    final initial = _snapshot((raw) {
      raw['peers'] = [_directPeer()];
    });
    final harness = await _Harness.create(initial);
    addTearDown(harness.dispose);
    await harness.store.refresh();
    var notifications = 0;
    harness.store.addListener(() => notifications++);

    // Explicit active_path_type:null must fail closed to probing.
    final probing = _snapshot((raw) {
      raw['peers'] = [_probingPeer()];
      raw['relay_connected'] = false;
    }, uptime: 11000);
    harness.api.snapshot = probing;
    await harness.store.refresh();
    expect(
      NetworkOverview.read(harness.store).peers.single.peer.path,
      'probing',
    );
    expect(NetworkOverview.read(harness.store).peers.single.available, isFalse);
    expect(_overall(probing), DiagnosticOverall.probing);

    // tls_relay verified must become Relay, not probing.
    final relay = _snapshot((raw) {
      raw['peers'] = [
        _relayPeer(
          activePathType: 'tls_relay',
          relayServer: 'tls://relay.test:443',
        ),
      ];
    }, uptime: 12000);
    harness.api.snapshot = relay;
    await harness.store.refresh();
    expect(NetworkOverview.read(harness.store).peers.single.peer.path, 'relay');
    expect(NetworkOverview.read(harness.store).peers.single.available, isTrue);
    expect(_overall(relay), DiagnosticOverall.healthy);

    // Legacy missing active_path_type still resolves verified Direct.
    final legacy = _snapshot((raw) {
      raw['peers'] = [_directPeer(activePathType: null)];
    }, uptime: 13000);
    harness.api.snapshot = legacy;
    await harness.store.refresh();
    expect(
      NetworkOverview.read(harness.store).peers.single.peer.path,
      'direct',
    );
    expect(NetworkOverview.read(harness.store).peers.single.available, isTrue);
    expect(notifications, greaterThanOrEqualTo(3));
  });

  test('same revision historical error freshness and path attention update together', () async {
    final initial = _snapshot((raw) {
      raw['peers'] = [
        _directPeer(
          lastError: 'direct probe timed out',
          lastSuccessAge: 500,
          lastFailureAge: 100,
          consecutiveFailures: 1,
        ),
      ];
    });
    final harness = await _Harness.create(initial);
    addTearDown(harness.dispose);
    await harness.store.refresh();
    expect(
      harness.store.snapshot!.peers.single.lastError,
      'direct probe timed out',
    );
    var notifications = 0;
    harness.store.addListener(() => notifications++);
    final next = _snapshot((raw) {
      raw['peers'] = [
        _directPeer(
          lastError: 'direct probe timed out',
          lastSuccessAge: 50,
          lastFailureAge: 500,
          consecutiveFailures: 0,
        ),
      ];
    }, uptime: 11000);
    harness.api.snapshot = next;
    await harness.store.refresh();
    expect(
      notifications,
      1,
      reason: 'fresh success makes the retained last_error historical',
    );
    final peer = NetworkOverview.read(harness.store).peers.single.peer;
    expect(peer.path, 'direct');
    expect(peer.lastError, isNull);
    expect(_overall(harness.store.snapshot!), DiagnosticOverall.healthy);
  });

  test('same revision peer disconnect cancels in-flight speed test', () async {
    final initial = _snapshot((raw) {
      raw['peers'] = [_directPeer()];
    });
    final harness = await _Harness.create(initial);
    addTearDown(harness.dispose);
    await harness.store.refresh();
    final peer = harness.store.snapshot!.peers.single;
    final running = harness.store.runSpeedTest(peer);
    expect(harness.store.speedTestRunning, isTrue);
    final offline = _snapshot((raw) {
      raw['peers'] = [
        {
          ..._directPeer(),
          'online': false,
          'state': 'unknown',
          'active_path': null,
          'active_path_type': null,
        },
      ];
    }, uptime: 11000);
    harness.api.snapshot = offline;
    await harness.store.refresh();
    expect(harness.store.speedTestRunning, isFalse);
    expect(harness.api.cancelCalls, 1);
    harness.api.tests.single.complete(
      SpeedTestResult(
        peerVirtualIp: peer.virtualIp,
        durationMs: 1000,
        downloadMbps: 20,
        uploadMbps: 10,
        downloadBytes: 1000,
        uploadBytes: 500,
      ),
    );
    await running;
    expect(harness.store.speedTestResultFor(peer), isNull);
  });

  test('120 and 500 idle heartbeats do not notify; a single visible change notifies', () async {
    for (final count in [120, 500]) {
      final peers = [
        for (var i = 0; i < count; i++) _directPeer(nodeId: 'idle-$i'),
      ];
      final initial = _snapshot((raw) {
        raw['peers'] = peers;
        (raw['stats'] as Map<String, dynamic>)['total_peers'] = count;
      }, uptime: 10000);
      final harness = await _Harness.create(initial);
      addTearDown(harness.dispose);
      await harness.store.refresh();
      var notifications = 0;
      harness.store.addListener(() => notifications++);
      for (var tick = 0; tick < 5; tick++) {
        final heartbeat = _snapshot((raw) {
          raw['peers'] = [
            for (final p in peers)
              {
                ...p,
                'direct': {
                  ...(p['direct'] as Map<String, dynamic>),
                  'last_success_age_ms': 50 + (tick + 1) * 1000,
                },
              },
          ];
          (raw['stats'] as Map<String, dynamic>)['total_peers'] = count;
        }, uptime: 11000 + tick * 1000);
        harness.api.snapshot = heartbeat;
        await harness.store.refresh();
      }
      expect(
        notifications,
        0,
        reason: 'idle $count peers: age/uptime heartbeat is not data-visible',
      );

      final changedPeers = [
        for (var i = 0; i < count; i++)
          if (i == 0)
            _directPeer(
              nodeId: 'idle-$i',
              directType: 'lan',
              activePathType: 'lan',
            )
          else
            {
              ...peers[i],
              'direct': {
                ...(peers[i]['direct'] as Map<String, dynamic>),
                'last_success_age_ms': 50 + 9000,
              },
            },
      ];
      final single = _snapshot((raw) {
        raw['peers'] = changedPeers;
        (raw['stats'] as Map<String, dynamic>)['total_peers'] = count;
      }, uptime: 20000);
      harness.api.snapshot = single;
      await harness.store.refresh();
      expect(
        notifications,
        1,
        reason: 'one visible peer field change must notify the projection',
      );
      expect(
        NetworkOverview.read(harness.store).peers.first.peer.directType,
        'lan',
      );
    }
  });
}
