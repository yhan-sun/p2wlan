import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/widgets.dart' show AppLifecycleState;
import 'package:flutter_test/flutter_test.dart';
import 'package:p2wlan_flutter_client/app/app_strings.dart';
import 'package:p2wlan_flutter_client/core/api/diagnostics_api.dart';
import 'package:p2wlan_flutter_client/core/daemon/daemon_controller.dart';
import 'package:p2wlan_flutter_client/core/models/diagnostics_models.dart';
import 'package:p2wlan_flutter_client/core/security/secure_token_repository.dart';
import 'package:p2wlan_flutter_client/core/state/settings_store.dart';
import 'package:p2wlan_flutter_client/core/state/status_store.dart';

void main() {
  test(
    'local 401 preserves account and recovers on the next status refresh',
    () async {
      final api = _SwitchingDiagnosticsApi(snapshot: await _loadFixture());
      final stores = await _makeStores(
        api,
        authToken: 'control-session-fixture',
      );
      addTearDown(stores.dispose);
      await stores.statusStore.refresh();
      expect(stores.statusStore.online, isTrue);
      final revision = stores.statusStore.sessionRevision;

      api.statusFailure = const DiagnosticsApiException(
        'GET /status returned HTTP 401',
        statusCode: 401,
      );
      await stores.statusStore.refresh();
      expect(stores.statusStore.healthReachable, isTrue);
      expect(stores.statusStore.snapshot, isNull);
      expect(
        stores.statusStore.lastStatusError,
        'local_diagnostics_auth_failed',
      );
      expect(stores.statusStore.sessionRevision, revision);
      expect(
        stores.settingsStore.settings.authToken,
        'control-session-fixture',
      );
      expect(
        AppStrings.fromCode('zh-CN')
            .statusMessage(stores.statusStore.lastError),
        contains('本地服务已启动'),
      );
      expect(
        AppStrings.fromCode('en').statusMessage(stores.statusStore.lastError),
        contains('Local service is running'),
      );

      api.statusFailure = null;
      await stores.statusStore.refresh();
      expect(stores.statusStore.online, isTrue);
      expect(stores.statusStore.lastStatusError, isNull);
      expect(stores.statusStore.lastError, isNull);
      expect(
        stores.settingsStore.settings.authToken,
        'control-session-fixture',
      );
    },
  );

  test('default polling cadence is 1s foreground and 10s background', () {
    expect(
      StatusStore.defaultActivePollingInterval,
      const Duration(seconds: 1),
    );
    expect(
      StatusStore.defaultBackgroundPollingInterval,
      const Duration(seconds: 10),
    );
    expect(
      StatusStore.defaultRouteVerificationInterval,
      const Duration(seconds: 10),
    );
    expect(
      StatusStore.defaultMetricsUpdateInterval,
      const Duration(seconds: 1),
    );
  });

  test(
    'stable peer order keeps first-seen rows and appends new peers',
    () async {
      final fixture = await _loadFixture();
      final stores = await _makeStores(DiagnosticsApi());
      addTearDown(stores.dispose);

      final initial = stores.statusStore.stablePeerOrder(fixture.peers);
      final reordered = stores.statusStore.stablePeerOrder(
        fixture.peers.reversed,
      );

      expect(
        reordered.map((peer) => peer.nodeId),
        initial.map((peer) => peer.nodeId),
      );

      final raw = jsonDecode(jsonEncode(fixture.raw)) as Map<String, dynamic>;
      final peers = [
        for (final item in raw['peers'] as List<dynamic>)
          Map<String, dynamic>.from(item as Map),
      ];
      peers.add(
        Map<String, dynamic>.from(peers.first)
          ..['node_id'] = 'node-appended'
          ..['device_name'] = 'appended-device'
          ..['virtual_ip'] = '10.20.0.250',
      );
      final withNewPeer = DiagnosticsSnapshot.fromJson(raw..['peers'] = peers);
      final extended = stores.statusStore.stablePeerOrder(
        withNewPeer.peers.reversed,
      );

      expect(extended.last.nodeId, 'node-appended');
    },
  );

  test('stable peer order puts online peers first and moves reconnected peers to the end', () async {
    final fixture = await _loadFixture();
    final stores = await _makeStores(DiagnosticsApi());
    addTearDown(stores.dispose);

    final initial = stores.statusStore.stablePeerOrder(fixture.peers);
    final firstOnline = initial.first;
    expect(firstOnline.online, isTrue);

    final offlineRaw =
        jsonDecode(jsonEncode(fixture.raw)) as Map<String, dynamic>;
    final offlinePeers = [
      for (final item in offlineRaw['peers'] as List<dynamic>)
        Map<String, dynamic>.from(item as Map),
    ];
    final firstOffline = offlinePeers.firstWhere(
      (item) => item['node_id'] == firstOnline.nodeId,
    );
    firstOffline
      ..['online'] = false
      ..['state'] = 'unknown'
      ..['active_path'] = null
      ..['current_path_selection'] = null;
    final offlineSnapshot = DiagnosticsSnapshot.fromJson(
      offlineRaw..['peers'] = offlinePeers,
    );
    final whileOffline = stores.statusStore.stablePeerOrder(
      offlineSnapshot.peers,
    );
    expect(whileOffline.last.nodeId, firstOnline.nodeId);

    final restoredRaw =
        jsonDecode(jsonEncode(fixture.raw)) as Map<String, dynamic>;
    final restoredPeers = [
      for (final item in restoredRaw['peers'] as List<dynamic>)
        Map<String, dynamic>.from(item as Map),
    ];
    final restored = stores.statusStore.stablePeerOrder(
      DiagnosticsSnapshot.fromJson(restoredRaw..['peers'] = restoredPeers)
          .peers,
    );
    final restoredOnline = restored
        .where((peer) => peer.online && peer.path != 'offline')
        .toList();
    expect(restoredOnline.last.nodeId, firstOnline.nodeId);
    expect(
      restored
          .skipWhile((peer) => peer.online && peer.path != 'offline')
          .every((peer) => !peer.online || peer.path == 'offline'),
      isTrue,
    );
  });

  test('automatic refresh stays silent while work is in flight', () async {
    final fixture = await _loadFixture();
    final health = Completer<void>();
    final api = _SwitchingDiagnosticsApi(snapshot: fixture, oldHealth: health);
    final stores = await _makeStores(api);
    addTearDown(stores.dispose);

    final refresh = stores.statusStore.refresh(silent: true);
    await api.oldHealthStarted.future;

    expect(stores.statusStore.refreshing, isTrue);
    expect(stores.statusStore.refreshActivityVisible, isFalse);

    health.complete();
    await refresh;
    expect(stores.statusStore.refreshing, isFalse);
    expect(stores.statusStore.refreshActivityVisible, isFalse);
  });

  test('explicit refresh exposes progress while work is in flight', () async {
    final fixture = await _loadFixture();
    final health = Completer<void>();
    final api = _SwitchingDiagnosticsApi(snapshot: fixture, oldHealth: health);
    final stores = await _makeStores(api);
    addTearDown(stores.dispose);

    final refresh = stores.statusStore.refresh();
    await api.oldHealthStarted.future;

    expect(stores.statusStore.refreshing, isTrue);
    expect(stores.statusStore.refreshActivityVisible, isTrue);

    health.complete();
    await refresh;
    expect(stores.statusStore.refreshActivityVisible, isFalse);
  });

  test(
    'refresh discards an old diagnostics URL response and retries the new URL',
    () async {
      final fixture = await _loadFixture();
      final oldHealth = Completer<void>();
      final api = _SwitchingDiagnosticsApi(
        snapshot: fixture,
        oldHealth: oldHealth,
      );
      final stores = await _makeStores(api);
      addTearDown(stores.dispose);

      final firstRefresh = stores.statusStore.refresh();
      await api.oldHealthStarted.future;
      await stores.settingsStore.updateDiagnosticsUrl(
        'http://localhost:39278/status',
      );
      oldHealth.complete();
      await firstRefresh;

      expect(api.healthUrls, contains('http://127.0.0.1:39277/status'));
      expect(api.healthUrls, contains('http://localhost:39278/status'));
      expect(stores.statusStore.snapshot?.nodeId, fixture.nodeId);
      expect(stores.statusStore.lastError, isNull);
    },
  );

  test(
    'marks an unchanged snapshot stale after its freshness deadline',
    () async {
      final api = _SwitchingDiagnosticsApi(snapshot: await _loadFixture());
      final stores = await _makeStores(
        api,
        maxSnapshotAge: const Duration(milliseconds: 1),
      );
      addTearDown(stores.dispose);

      await stores.statusStore.refresh();
      expect(stores.statusStore.snapshotStale, isFalse);
      await Future<void>.delayed(const Duration(milliseconds: 10));

      expect(stores.statusStore.snapshotStale, isTrue);
      expect(stores.statusStore.snapshot, isNotNull);
    },
  );

  test(
    'route verification interval avoids repeating expensive route reads',
    () async {
      final api = _SwitchingDiagnosticsApi(snapshot: await _loadFixture());
      final stores = await _makeStores(
        api,
        routeVerificationInterval: const Duration(hours: 1),
      );
      addTearDown(stores.dispose);

      await stores.statusStore.refresh();
      await stores.statusStore.refresh();

      expect(api.verifyRoutesCount, 1);
    },
  );

  test(
    'directional peer throughput exposes upload and download samples',
    () async {
      final fixture = await _loadFixture();
      final peerId = fixture.peers.first.nodeId;
      final first = _snapshotWithPeerCounters(
        fixture,
        peerId: peerId,
        bytesSent: 1000,
        bytesReceived: 2000,
      );
      final second = _snapshotWithPeerCounters(
        fixture,
        peerId: peerId,
        bytesSent: 9000,
        bytesReceived: 14000,
      );
      final api = _SwitchingDiagnosticsApi(
        snapshot: second,
        snapshots: [first, second],
      );
      final stores = await _makeStores(api);
      addTearDown(stores.dispose);

      await stores.statusStore.refresh();
      await Future<void>.delayed(const Duration(milliseconds: 10));
      await stores.statusStore.refresh();

      final rate = stores.statusStore.peerDirectionalTransferRates[peerId];
      expect(rate, isNotNull);
      expect(rate!.uploadBytesPerSecond, greaterThan(0));
      expect(rate.downloadBytesPerSecond, greaterThan(0));
      expect(
        stores.statusStore.peerTransferRatesBytesPerSecond[peerId],
        rate.uploadBytesPerSecond + rate.downloadBytesPerSecond,
      );
    },
  );

  test('rejects a lower revision from the same daemon process', () async {
    final fixture = await _loadFixture();
    final current = _snapshotCopy(
      fixture,
      processId: 42,
      revision: 10,
      uptimeMs: 10000,
    );
    final delayedOld = _snapshotCopy(
      fixture,
      processId: 42,
      revision: 9,
      uptimeMs: 11000,
      peers: const <dynamic>[],
    );
    final api = _SwitchingDiagnosticsApi(
      snapshot: current,
      snapshots: [current, delayedOld],
    );
    final stores = await _makeStores(api);
    addTearDown(stores.dispose);

    await stores.statusStore.refresh();
    await stores.statusStore.refresh();

    expect(stores.statusStore.snapshot?.revision, 10);
    expect(stores.statusStore.snapshot?.peers, isNotEmpty);
  });

  test('accepts a lower revision from a replacement daemon process', () async {
    final fixture = await _loadFixture();
    final oldProcess = _snapshotCopy(
      fixture,
      processId: 42,
      revision: 10,
      uptimeMs: 10000,
    );
    final newProcess = _snapshotCopy(
      fixture,
      processId: 43,
      revision: 1,
      uptimeMs: 100,
      peers: const <dynamic>[],
    );
    final api = _SwitchingDiagnosticsApi(
      snapshot: newProcess,
      snapshots: [oldProcess, newProcess],
    );
    final stores = await _makeStores(api);
    addTearDown(stores.dispose);

    await stores.statusStore.refresh();
    await stores.statusStore.refresh();

    expect(stores.statusStore.snapshot?.processId, 43);
    expect(stores.statusStore.snapshot?.revision, 1);
    expect(stores.statusStore.snapshot?.peers, isEmpty);
  });

  test('rejects a late response from a retired daemon process', () async {
    final fixture = await _loadFixture();
    final oldProcess = _snapshotCopy(
      fixture,
      processId: 42,
      revision: 10,
      uptimeMs: 10000,
    );
    final newProcess = _snapshotCopy(
      fixture,
      processId: 43,
      revision: 1,
      uptimeMs: 100,
      peers: const <dynamic>[],
    );
    final delayedOldProcess = _snapshotCopy(
      fixture,
      processId: 42,
      revision: 11,
      uptimeMs: 11000,
    );
    final api = _SwitchingDiagnosticsApi(
      snapshot: newProcess,
      snapshots: [oldProcess, newProcess, delayedOldProcess],
    );
    final stores = await _makeStores(api);
    addTearDown(stores.dispose);

    await stores.statusStore.refresh();
    await stores.statusStore.refresh();
    await stores.statusStore.refresh();

    expect(stores.statusStore.snapshot?.processId, 43);
    expect(stores.statusStore.snapshot?.revision, 1);
    expect(stores.statusStore.snapshot?.peers, isEmpty);
  });

  test('same PID runtime replacement accepts lower revision then rejects late old snapshot', () async {
    final fixture = await _loadFixture();
    final oldRuntime = _snapshotCopy(
      fixture,
      processId: 1234,
      runtimeIncarnation: 4,
      revision: 50,
      uptimeMs: 10000,
    );
    final newRuntime = _snapshotCopy(
      fixture,
      processId: 1234,
      runtimeIncarnation: 5,
      revision: 1,
      uptimeMs: 100,
      peers: const <dynamic>[],
    );
    final lateOldRuntime = _snapshotCopy(
      fixture,
      processId: 1234,
      runtimeIncarnation: 4,
      revision: 51,
      uptimeMs: 11000,
    );
    final api = _SwitchingDiagnosticsApi(
      snapshot: newRuntime,
      snapshots: [oldRuntime, newRuntime, lateOldRuntime],
    );
    final stores = await _makeStores(api);
    addTearDown(stores.dispose);

    await stores.statusStore.refresh();
    await stores.statusStore.refresh();
    await stores.statusStore.refresh();

    expect(stores.statusStore.snapshot?.processId, 1234);
    expect(stores.statusStore.snapshot?.runtimeIncarnation, 5);
    expect(stores.statusStore.snapshot?.revision, 1);
    expect(stores.statusStore.snapshot?.peers, isEmpty);
  });

  test(
    'startup settling never restores an older larger peer catalog',
    () async {
      final fixture = await _loadFixture();
      final oldCatalog = _snapshotCopy(
        fixture,
        processId: 42,
        revision: 10,
        uptimeMs: 10000,
      );
      final currentCatalog = _snapshotCopy(
        fixture,
        processId: 42,
        revision: 11,
        uptimeMs: 10100,
        peers: const <dynamic>[],
      );
      final api = _SwitchingDiagnosticsApi(
        snapshot: currentCatalog,
        snapshots: [oldCatalog, currentCatalog],
      );
      final stores = await _makeStores(
        api,
        startupCatalogRefreshInterval: Duration.zero,
        startupCatalogRefreshTimeout: const Duration(seconds: 1),
        authToken: 'managed-token',
      );
      addTearDown(stores.dispose);

      await stores.statusStore.refreshUntilPeerCatalogSettled();

      expect(stores.statusStore.snapshot?.revision, 11);
      expect(stores.statusStore.snapshot?.peers, isEmpty);
    },
  );

  test('startup catalog settling has an explicit transient state', () async {
    final fixture = await _loadFixture();
    final health = Completer<void>();
    final api = _SwitchingDiagnosticsApi(snapshot: fixture, oldHealth: health);
    final stores = await _makeStores(
      api,
      startupCatalogRefreshInterval: Duration.zero,
      startupCatalogRefreshTimeout: const Duration(milliseconds: 1),
      authToken: 'managed-token',
    );
    addTearDown(stores.dispose);

    final settling = stores.statusStore.refreshUntilPeerCatalogSettled(
      silent: true,
    );
    await api.oldHealthStarted.future;
    expect(stores.statusStore.startupCatalogSettling, isTrue);

    health.complete();
    await settling.timeout(const Duration(seconds: 1));
    expect(stores.statusStore.startupCatalogSettling, isFalse);
  });

  test('event revision triggers an immediate full snapshot refresh', () async {
    final fixture = await _loadFixture();
    final first = _snapshotCopy(
      fixture,
      processId: 42,
      revision: 1,
      uptimeMs: 100,
    );
    final second = _snapshotCopy(
      fixture,
      processId: 42,
      revision: 2,
      uptimeMs: 200,
      peers: const <dynamic>[],
    );
    final api = _SwitchingDiagnosticsApi(
      snapshot: second,
      snapshots: [first, second],
      events: const [
        EventsResponse(
          contractVersion: 1,
          processId: 42,
          revision: 2,
          oldestSeq: 2,
          events: [DiagnosticEvent(seq: 2, event: 'peer_left', atMs: 200)],
        ),
      ],
    );
    final stores = await _makeStores(api);
    addTearDown(stores.dispose);

    await stores.statusStore.refresh();
    stores.statusStore.setAutoRefresh(enabled: true);
    await _waitUntil(() => api.statusFetchCount >= 2);

    expect(stores.statusStore.snapshot?.revision, 2);
    expect(stores.statusStore.snapshot?.peers, isEmpty);
    stores.statusStore.setAutoRefresh(enabled: false);
  });

  test(
    'mobile lifecycle stops background event polling and revalidates on resume',
    () async {
      final fixture = await _loadFixture();
      final api = _LifecycleDiagnosticsApi(snapshot: fixture);
      final stores = await _makeStores(api);
      addTearDown(stores.dispose);

      await stores.statusStore.refresh();
      stores.statusStore.setAutoRefresh(enabled: true);
      await _waitUntil(() => api.eventRequests.length == 1);
      final statusCountBeforePause = api.statusFetchCount;

      stores.statusStore.updateAppLifecycleState(AppLifecycleState.paused);
      expect(stores.statusStore.appInForeground, isFalse);
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(
        api.eventRequests,
        hasLength(1),
        reason: 'backgrounding must not create another long poll',
      );

      // Resume while the pre-suspend request is still pending. The new event
      // loop must not wait for that stale network future to reach its timeout.
      stores.statusStore.updateAppLifecycleState(AppLifecycleState.resumed);
      await _waitUntil(() => api.statusFetchCount > statusCountBeforePause);
      await _waitUntil(() => api.eventRequests.length == 2);
      expect(stores.statusStore.appInForeground, isTrue);
      expect(
        api.eventProcessIds.last,
        fixture.processId,
        reason:
            'resume must rebuild the event cursor from the refreshed process',
      );

      // A late completion from the suspended network epoch is ignored and
      // must not spawn a third request beside the current resumed loop.
      api.completeEventRequest(0, fixture);
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(api.eventRequests, hasLength(2));

      stores.statusStore.setAutoRefresh(enabled: false);
      api.completeEventRequest(1, fixture);
    },
  );

  test('one event-loop generation fences disable/enable and dispose without a spin', () async {
    final fixture = await _loadFixture();
    final api = _LifecycleDiagnosticsApi(snapshot: fixture);
    final stores = await _makeStores(api);
    addTearDown(stores.dispose);

    await stores.statusStore.refresh();
    stores.statusStore.setAutoRefresh(enabled: true);
    await _waitUntil(() => api.eventRequests.length == 1);
    final activeGeneration = stores.statusStore.eventLoopGeneration;

    stores.statusStore.setAutoRefresh(enabled: false);
    expect(stores.statusStore.eventLoopGeneration, activeGeneration + 1);
    stores.statusStore.setAutoRefresh(enabled: true);
    await _waitUntil(() => api.eventRequests.length == 2);
    expect(
      api.eventRequests,
      hasLength(2),
      reason: 'enable must create exactly one replacement long poll',
    );

    // Completing the request fenced by disable must not re-arm polling.
    api.completeEventRequest(0, fixture);
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(
      api.eventRequests,
      hasLength(2),
      reason: 'a stale completion must be rejected without a microtask spin',
    );

    stores.statusStore.dispose();
    api.completeEventRequest(1, fixture);
    stores.statusStore.setAutoRefresh(enabled: true, refreshImmediately: true);
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(api.eventRequests, hasLength(2));
  });

  test(
    'rapid background/resume callbacks are idempotent at one lifecycle fence',
    () async {
      final fixture = await _loadFixture();
      final api = _LifecycleDiagnosticsApi(snapshot: fixture);
      final stores = await _makeStores(api);
      addTearDown(stores.dispose);

      await stores.statusStore.refresh();
      final before = stores.statusStore.eventLoopGeneration;
      stores.statusStore.updateAppLifecycleState(AppLifecycleState.paused);
      stores.statusStore.updateAppLifecycleState(AppLifecycleState.paused);
      stores.statusStore.updateAppLifecycleState(AppLifecycleState.resumed);
      stores.statusStore.updateAppLifecycleState(AppLifecycleState.resumed);

      expect(stores.statusStore.eventLoopGeneration, before + 2);
    },
  );

  test(
    'event poll carries process identity and resets on daemon restart',
    () async {
      final fixture = await _loadFixture();
      final oldProcess = _snapshotCopy(
        fixture,
        processId: 42,
        revision: 1,
        uptimeMs: 5000,
      );
      final newProcess = _snapshotCopy(
        fixture,
        processId: 43,
        revision: 1,
        uptimeMs: 100,
        peers: const <dynamic>[],
      );
      final api = _SwitchingDiagnosticsApi(
        snapshot: newProcess,
        snapshots: [oldProcess, newProcess],
        events: const [
          EventsResponse(
            contractVersion: 1,
            processId: 43,
            revision: 1,
            oldestSeq: 1,
            resetRequired: true,
            events: [],
          ),
        ],
      );
      final stores = await _makeStores(api);
      addTearDown(stores.dispose);

      await stores.statusStore.refresh();
      stores.statusStore.setAutoRefresh(enabled: true);
      await _waitUntil(() => api.statusFetchCount >= 2);

      expect(api.eventProcessIds.first, 42);
      expect(api.eventCursors.first, 1);
      expect(stores.statusStore.snapshot?.processId, 43);
      expect(stores.statusStore.snapshot?.peers, isEmpty);
      stores.statusStore.setAutoRefresh(enabled: false);
    },
  );

  test('same-revision late older snapshot cannot replace newer subnet routing state', () async {
    final fixture = await _loadFixture();
    DiagnosticsSnapshot snapshotAt(
      int uptimeMs, {
      required String state,
      String? reason,
    }) {
      final raw = Map<String, dynamic>.from(fixture.raw)
        ..['process_id'] = 42
        ..['revision'] = 10
        ..['captured_revision'] = 10
        ..['network_generation'] = 7
        ..['captured_at_ms'] = uptimeMs
        ..['uptime_ms'] = uptimeMs
        ..['peer_snapshot_stale'] = false
        ..['peer_snapshot_age_ms'] = 0
        ..['subnet_routing'] = {
          'state': state,
          'role': 'client',
          'prefix': '192.168.50.0/24',
          'gateway_device_id': 'gw',
          'remaining_seconds': 20,
          'reason': ?reason,
        };
      return DiagnosticsSnapshot.fromJson(raw);
    }

    final newer = snapshotAt(11000, state: 'active');
    final lateOlder = snapshotAt(
      10000,
      state: 'stale',
      reason: 'gateway_offline',
    );
    final api = _SwitchingDiagnosticsApi(
      snapshot: newer,
      snapshots: [newer, lateOlder],
    );
    final stores = await _makeStores(api);
    addTearDown(stores.dispose);

    await stores.statusStore.refresh();
    expect(stores.statusStore.snapshot?.subnetRouting?.state.name, 'active');
    await stores.statusStore.refresh();
    expect(
      stores.statusStore.snapshot?.subnetRouting?.state.name,
      'active',
      reason:
          'late older response must not downgrade same-revision subnet state',
    );
  });

  test('same-revision newer snapshot can update subnet routing without a revision bump', () async {
    final fixture = await _loadFixture();
    DiagnosticsSnapshot snapshotAt(int uptimeMs, String state) {
      final raw = Map<String, dynamic>.from(fixture.raw)
        ..['process_id'] = 42
        ..['revision'] = 10
        ..['captured_revision'] = 10
        ..['network_generation'] = 7
        ..['captured_at_ms'] = uptimeMs
        ..['uptime_ms'] = uptimeMs
        ..['peer_snapshot_stale'] = false
        ..['peer_snapshot_age_ms'] = 0
        ..['subnet_routing'] = {
          'state': state,
          'role': 'client',
          'prefix': '192.168.50.0/24',
          'gateway_device_id': 'gw',
          'remaining_seconds': 20,
        };
      return DiagnosticsSnapshot.fromJson(raw);
    }

    final oldWaiting = snapshotAt(10000, 'waiting');
    final newerActive = snapshotAt(11000, 'active');
    final api = _SwitchingDiagnosticsApi(
      snapshot: newerActive,
      snapshots: [oldWaiting, newerActive],
    );
    final stores = await _makeStores(api);
    addTearDown(stores.dispose);

    await stores.statusStore.refresh();
    expect(stores.statusStore.snapshot?.subnetRouting?.state.name, 'waiting');
    await stores.statusStore.refresh();
    expect(
      stores.statusStore.snapshot?.subnetRouting?.state.name,
      'active',
      reason: 'newer same-revision response should advance subnet state',
    );
  });

  test('same explicit identity rejects same-revision generation rollback even when uptime rises', () async {
    final fixture = await _loadFixture();
    final current = _identitySnapshot(
      fixture,
      processId: 42,
      runtimeIncarnation: 4,
      revision: 10,
      uptimeMs: 6000,
      networkGeneration: 7,
      subnetState: 'active',
    );
    final lateOlder = _identitySnapshot(
      fixture,
      processId: 42,
      runtimeIncarnation: 4,
      revision: 10,
      uptimeMs: 7000,
      networkGeneration: 6,
      subnetState: 'stale',
      subnetReason: 'gateway_offline',
    );
    final api = _SwitchingDiagnosticsApi(
      snapshot: current,
      snapshots: [current, lateOlder],
    );
    final stores = await _makeStores(api);
    addTearDown(stores.dispose);

    await stores.statusStore.refresh();
    await stores.statusStore.refresh();
    expect(stores.statusStore.snapshot?.revision, 10);
    expect(stores.statusStore.snapshot?.networkGeneration, 7);
    expect(stores.statusStore.snapshot?.subnetRouting?.state.name, 'active');
  });

  test('runtime-absent desktop identity accepts a higher revision update even with lower uptime', () async {
    final fixture = await _loadFixture();
    final current = _identitySnapshot(
      fixture,
      processId: 42,
      omitRuntime: true,
      revision: 10,
      uptimeMs: 6000,
      networkGeneration: 7,
      subnetState: 'active',
    );
    final newer = _identitySnapshot(
      fixture,
      processId: 42,
      omitRuntime: true,
      revision: 11,
      uptimeMs: 100,
      networkGeneration: 7,
      subnetState: 'waiting',
    );
    final api = _SwitchingDiagnosticsApi(
      snapshot: newer,
      snapshots: [current, newer],
    );
    final stores = await _makeStores(api);
    addTearDown(stores.dispose);

    await stores.statusStore.refresh();
    await stores.statusStore.refresh();
    expect(stores.statusStore.snapshot?.revision, 11);
    expect(stores.statusStore.snapshot?.subnetRouting?.state.name, 'waiting');
  });

  test('same explicit identity cannot use uptime drop to bypass lower revision for subnet rollback', () async {
    final fixture = await _loadFixture();
    final current = _identitySnapshot(
      fixture,
      processId: 1234,
      runtimeIncarnation: 4,
      revision: 10,
      uptimeMs: 5000,
      networkGeneration: 7,
      subnetState: 'active',
    );
    final lateOlder = _identitySnapshot(
      fixture,
      processId: 1234,
      runtimeIncarnation: 4,
      revision: 9,
      uptimeMs: 4000,
      networkGeneration: 7,
      subnetState: 'stale',
      subnetReason: 'gateway_offline',
    );
    final api = _SwitchingDiagnosticsApi(
      snapshot: current,
      snapshots: [current, lateOlder],
    );
    final stores = await _makeStores(api);
    addTearDown(stores.dispose);

    await stores.statusStore.refresh();
    await stores.statusStore.refresh();

    expect(stores.statusStore.snapshot?.revision, 10);
    expect(stores.statusStore.snapshot?.processId, 1234);
    expect(stores.statusStore.snapshot?.runtimeIncarnation, 4);
    expect(stores.statusStore.snapshot?.subnetRouting?.state.name, 'active');
  });

  test('same-revision generation rollback with missing identity fields is rejected', () async {
    final fixture = await _loadFixture();
    final current = _identitySnapshot(
      fixture,
      omitProcess: true,
      omitRuntime: true,
      revision: 10,
      uptimeMs: 6000,
      networkGeneration: 7,
      subnetState: 'active',
    );
    final lateOlder = _identitySnapshot(
      fixture,
      omitProcess: true,
      omitRuntime: true,
      revision: 10,
      uptimeMs: 5000,
      networkGeneration: 6,
      subnetState: 'stale',
      subnetReason: 'gateway_offline',
    );
    final api = _SwitchingDiagnosticsApi(
      snapshot: current,
      snapshots: [current, lateOlder],
    );
    final stores = await _makeStores(api);
    addTearDown(stores.dispose);

    await stores.statusStore.refresh();
    await stores.statusStore.refresh();

    expect(stores.statusStore.snapshot?.revision, 10);
    expect(stores.statusStore.snapshot?.networkGeneration, 7);
    expect(stores.statusStore.snapshot?.subnetRouting?.state.name, 'active');
  });

  test(
    'same-revision older uptime with missing identity fields is rejected',
    () async {
      final fixture = await _loadFixture();
      final current = _identitySnapshot(
        fixture,
        omitProcess: true,
        omitRuntime: true,
        revision: 10,
        uptimeMs: 6000,
        networkGeneration: 7,
        subnetState: 'active',
      );
      final lateOlder = _identitySnapshot(
        fixture,
        omitProcess: true,
        omitRuntime: true,
        revision: 10,
        uptimeMs: 5000,
        networkGeneration: 7,
        subnetState: 'waiting',
      );
      final api = _SwitchingDiagnosticsApi(
        snapshot: current,
        snapshots: [current, lateOlder],
      );
      final stores = await _makeStores(api);
      addTearDown(stores.dispose);

      await stores.statusStore.refresh();
      await stores.statusStore.refresh();

      expect(stores.statusStore.snapshot?.uptimeMs, 6000);
      expect(stores.statusStore.snapshot?.subnetRouting?.state.name, 'active');
    },
  );

  test('runtime-absent desktop identity rejects older same-PID state but accepts PID replacement', () async {
    final fixture = await _loadFixture();
    final current = _identitySnapshot(
      fixture,
      processId: 42,
      omitRuntime: true,
      revision: 10,
      uptimeMs: 6000,
      networkGeneration: 7,
      subnetState: 'active',
    );
    final lateOlder = _identitySnapshot(
      fixture,
      processId: 42,
      omitRuntime: true,
      revision: 9,
      uptimeMs: 5000,
      networkGeneration: 7,
      subnetState: 'stale',
      subnetReason: 'gateway_offline',
    );
    final replacement = _identitySnapshot(
      fixture,
      processId: 43,
      omitRuntime: true,
      revision: 1,
      uptimeMs: 100,
      networkGeneration: 1,
      subnetState: 'waiting',
    );
    final api = _SwitchingDiagnosticsApi(
      snapshot: replacement,
      snapshots: [current, lateOlder, replacement],
    );
    final stores = await _makeStores(api);
    addTearDown(stores.dispose);

    await stores.statusStore.refresh();
    await stores.statusStore.refresh();
    expect(stores.statusStore.snapshot?.processId, 42);
    expect(stores.statusStore.snapshot?.revision, 10);
    expect(stores.statusStore.snapshot?.subnetRouting?.state.name, 'active');

    await stores.statusStore.refresh();
    expect(stores.statusStore.snapshot?.processId, 43);
    expect(stores.statusStore.snapshot?.revision, 1);
    expect(stores.statusStore.snapshot?.subnetRouting?.state.name, 'waiting');
  });

  test('legacy snapshots missing identity fields accept newer revision and reject older', () async {
    final fixture = await _loadFixture();
    final current = _identitySnapshot(
      fixture,
      omitProcess: true,
      omitRuntime: true,
      revision: 10,
      uptimeMs: 6000,
      networkGeneration: 7,
      subnetState: 'active',
    );
    final newer = _identitySnapshot(
      fixture,
      omitProcess: true,
      omitRuntime: true,
      revision: 11,
      uptimeMs: 7000,
      networkGeneration: 7,
      subnetState: 'waiting',
    );
    final older = _identitySnapshot(
      fixture,
      omitProcess: true,
      omitRuntime: true,
      revision: 9,
      uptimeMs: 5000,
      networkGeneration: 7,
      subnetState: 'stale',
      subnetReason: 'gateway_offline',
    );
    final api = _SwitchingDiagnosticsApi(
      snapshot: newer,
      snapshots: [current, newer, older],
    );
    final stores = await _makeStores(api);
    addTearDown(stores.dispose);

    await stores.statusStore.refresh();
    expect(stores.statusStore.snapshot?.revision, 10);
    await stores.statusStore.refresh();
    expect(stores.statusStore.snapshot?.revision, 11);
    expect(stores.statusStore.snapshot?.subnetRouting?.state.name, 'waiting');
    await stores.statusStore.refresh();
    expect(stores.statusStore.snapshot?.revision, 11);
    expect(stores.statusStore.snapshot?.subnetRouting?.state.name, 'waiting');
  });

  test('missing identity fields cannot replace a known runtime or process identity', () async {
    final fixture = await _loadFixture();
    final current = _identitySnapshot(
      fixture,
      processId: 42,
      runtimeIncarnation: 4,
      revision: 10,
      uptimeMs: 6000,
      networkGeneration: 7,
      subnetState: 'active',
    );
    final missingRuntime = _identitySnapshot(
      fixture,
      processId: 42,
      omitRuntime: true,
      revision: 11,
      uptimeMs: 7000,
      networkGeneration: 7,
      subnetState: 'waiting',
    );
    final missingProcess = _identitySnapshot(
      fixture,
      omitProcess: true,
      runtimeIncarnation: 4,
      revision: 12,
      uptimeMs: 8000,
      networkGeneration: 7,
      subnetState: 'waiting',
    );
    final api = _SwitchingDiagnosticsApi(
      snapshot: current,
      snapshots: [current, missingRuntime, missingProcess],
    );
    final stores = await _makeStores(api);
    addTearDown(stores.dispose);

    await stores.statusStore.refresh();
    await stores.statusStore.refresh();
    expect(stores.statusStore.snapshot?.revision, 10);
    expect(stores.statusStore.snapshot?.subnetRouting?.state.name, 'active');
    await stores.statusStore.refresh();
    expect(stores.statusStore.snapshot?.processId, 42);
    expect(stores.statusStore.snapshot?.runtimeIncarnation, 4);
    expect(stores.statusStore.snapshot?.revision, 10);
    expect(stores.statusStore.snapshot?.subnetRouting?.state.name, 'active');
  });

  test('new runtime incarnation and higher revision advance subnet state; old runtime stays rejected', () async {
    final fixture = await _loadFixture();
    final oldRuntime = _identitySnapshot(
      fixture,
      processId: 42,
      runtimeIncarnation: 4,
      revision: 10,
      uptimeMs: 6000,
      networkGeneration: 7,
      subnetState: 'waiting',
    );
    final newRuntime = _identitySnapshot(
      fixture,
      processId: 42,
      runtimeIncarnation: 5,
      revision: 1,
      uptimeMs: 100,
      networkGeneration: 1,
      subnetState: 'active',
    );
    final lateOldRuntime = _identitySnapshot(
      fixture,
      processId: 42,
      runtimeIncarnation: 4,
      revision: 11,
      uptimeMs: 9000,
      networkGeneration: 7,
      subnetState: 'stale',
      subnetReason: 'gateway_offline',
    );
    final higherRevision = _identitySnapshot(
      fixture,
      processId: 42,
      runtimeIncarnation: 5,
      revision: 2,
      uptimeMs: 1,
      networkGeneration: 1,
      subnetState: 'waiting',
    );
    final api = _SwitchingDiagnosticsApi(
      snapshot: higherRevision,
      snapshots: [oldRuntime, newRuntime, lateOldRuntime, higherRevision],
    );
    final stores = await _makeStores(api);
    addTearDown(stores.dispose);

    await stores.statusStore.refresh();
    expect(stores.statusStore.snapshot?.runtimeIncarnation, 4);
    await stores.statusStore.refresh();
    expect(stores.statusStore.snapshot?.runtimeIncarnation, 5);
    expect(stores.statusStore.snapshot?.revision, 1);
    expect(stores.statusStore.snapshot?.subnetRouting?.state.name, 'active');
    await stores.statusStore.refresh();
    expect(stores.statusStore.snapshot?.runtimeIncarnation, 5);
    expect(stores.statusStore.snapshot?.revision, 1);
    expect(stores.statusStore.snapshot?.subnetRouting?.state.name, 'active');
    await stores.statusStore.refresh();
    expect(stores.statusStore.snapshot?.runtimeIncarnation, 5);
    expect(stores.statusStore.snapshot?.revision, 2);
    expect(stores.statusStore.snapshot?.subnetRouting?.state.name, 'waiting');
  });

  test(
    'late old runtime with a different PID still cannot roll back subnet state',
    () async {
      final fixture = await _loadFixture();
      final current = _identitySnapshot(
        fixture,
        processId: 42,
        runtimeIncarnation: 5,
        revision: 1,
        uptimeMs: 100,
        networkGeneration: 1,
        subnetState: 'active',
      );
      final lateOldRuntime = _identitySnapshot(
        fixture,
        processId: 43,
        runtimeIncarnation: 4,
        revision: 11,
        uptimeMs: 9000,
        networkGeneration: 7,
        subnetState: 'waiting',
      );
      final api = _SwitchingDiagnosticsApi(
        snapshot: current,
        snapshots: [current, lateOldRuntime],
      );
      final stores = await _makeStores(api);
      addTearDown(stores.dispose);

      await stores.statusStore.refresh();
      await stores.statusStore.refresh();
      expect(stores.statusStore.snapshot?.processId, 42);
      expect(stores.statusStore.snapshot?.runtimeIncarnation, 5);
      expect(stores.statusStore.snapshot?.revision, 1);
      expect(stores.statusStore.snapshot?.subnetRouting?.state.name, 'active');
    },
  );

  test(
    'retired process late response cannot roll back active subnet state',
    () async {
      final fixture = await _loadFixture();
      final oldProcess = _identitySnapshot(
        fixture,
        processId: 42,
        omitRuntime: true,
        revision: 10,
        uptimeMs: 6000,
        networkGeneration: 7,
        subnetState: 'waiting',
      );
      final newProcess = _identitySnapshot(
        fixture,
        processId: 43,
        omitRuntime: true,
        revision: 1,
        uptimeMs: 100,
        networkGeneration: 1,
        subnetState: 'active',
      );
      final lateOld = _identitySnapshot(
        fixture,
        processId: 42,
        omitRuntime: true,
        revision: 11,
        uptimeMs: 9000,
        networkGeneration: 7,
        subnetState: 'stale',
        subnetReason: 'gateway_offline',
      );
      final api = _SwitchingDiagnosticsApi(
        snapshot: newProcess,
        snapshots: [oldProcess, newProcess, lateOld],
      );
      final stores = await _makeStores(api);
      addTearDown(stores.dispose);

      await stores.statusStore.refresh();
      await stores.statusStore.refresh();
      expect(stores.statusStore.snapshot?.processId, 43);
      expect(stores.statusStore.snapshot?.revision, 1);
      expect(stores.statusStore.snapshot?.subnetRouting?.state.name, 'active');
      await stores.statusStore.refresh();
      expect(stores.statusStore.snapshot?.processId, 43);
      expect(stores.statusStore.snapshot?.revision, 1);
      expect(stores.statusStore.snapshot?.subnetRouting?.state.name, 'active');
    },
  );

  test('fresh status store after Android process restart accepts reset runtime incarnation', () async {
    // runtime_incarnation is allocated in the Android app process (OwnerId
    // starts at 1 per process and resets if the process restarts). The
    // Flutter StatusStore lives in that same default process (manifest has
    // no separate android:process for MainActivity/P2wlanVpnService), so a
    // process restart also starts a new empty store and must accept runtime 1.
    final fixture = await _loadFixture();
    final restarted = _identitySnapshot(
      fixture,
      processId: 9001,
      runtimeIncarnation: 1,
      revision: 1,
      uptimeMs: 5,
      networkGeneration: 1,
      subnetState: 'waiting',
    );
    final api = _SwitchingDiagnosticsApi(snapshot: restarted);
    final stores = await _makeStores(api);
    addTearDown(stores.dispose);

    await stores.statusStore.refresh();

    expect(stores.statusStore.snapshot?.processId, 9001);
    expect(stores.statusStore.snapshot?.runtimeIncarnation, 1);
    expect(stores.statusStore.snapshot?.revision, 1);
    expect(stores.statusStore.snapshot?.subnetRouting?.state.name, 'waiting');
  });

  test('disposed store cannot restart polling', () async {
    final fixture = await _loadFixture();
    final api = _SwitchingDiagnosticsApi(snapshot: fixture);
    final stores = await _makeStores(api);
    addTearDown(stores.dispose);

    await stores.statusStore.refresh();
    final statusCount = api.statusFetchCount;
    stores.statusStore.dispose();

    stores.statusStore.setAutoRefresh(enabled: true, refreshImmediately: true);
    await stores.statusStore.refresh();
    await Future<void>.delayed(const Duration(milliseconds: 20));

    expect(api.statusFetchCount, statusCount);
  });
}

DiagnosticsSnapshot _snapshotCopy(
  DiagnosticsSnapshot source, {
  required int processId,
  int? runtimeIncarnation,
  required int revision,
  required int uptimeMs,
  List<dynamic>? peers,
}) {
  final raw = Map<String, dynamic>.from(source.raw)
    ..['process_id'] = processId
    ..['revision'] = revision
    ..['captured_revision'] = revision
    ..['captured_at_ms'] = uptimeMs
    ..['peer_snapshot_stale'] = false
    ..['peer_snapshot_age_ms'] = 0
    ..['uptime_ms'] = uptimeMs;
  if (runtimeIncarnation != null) {
    raw['runtime_incarnation'] = runtimeIncarnation;
  }
  if (peers != null) raw['peers'] = peers;
  return DiagnosticsSnapshot.fromJson(raw);
}

DiagnosticsSnapshot _snapshotWithPeerCounters(
  DiagnosticsSnapshot source, {
  required String peerId,
  required int bytesSent,
  required int bytesReceived,
}) {
  final raw = jsonDecode(jsonEncode(source.raw)) as Map<String, dynamic>;
  final peers = raw['peers'] as List<dynamic>;
  for (final value in peers) {
    final peer = value as Map<String, dynamic>;
    if (peer['node_id'] == peerId) {
      peer['bytes_sent'] = bytesSent;
      peer['bytes_received'] = bytesReceived;
      break;
    }
  }
  return DiagnosticsSnapshot.fromJson(raw);
}

Future<void> _waitUntil(bool Function() predicate) async {
  await (() async {
    while (!predicate()) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
  })().timeout(const Duration(seconds: 5));
}

Future<DiagnosticsSnapshot> _loadFixture() async {
  final raw = jsonDecode(
    await File('test/fixtures/status_connected.json').readAsString(),
  ) as Map<String, dynamic>;
  return DiagnosticsSnapshot.fromJson(raw);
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
      const DaemonCommandResult(ok: true, message: 'fake stop', graceful: true);
}

Future<_Stores> _makeStores(
  DiagnosticsApi api, {
  Duration maxSnapshotAge = StatusStore.defaultMaxSnapshotAge,
  Duration routeVerificationInterval = Duration.zero,
  Duration startupCatalogRefreshInterval =
      StatusStore.defaultStartupCatalogRefreshInterval,
  Duration startupCatalogRefreshTimeout =
      StatusStore.defaultStartupCatalogRefreshTimeout,
  String authToken = '',
  DaemonController? daemonController,
}) async {
  final tempDir = await Directory.systemTemp.createTemp('p2wlan_status_store_');
  final settingsStore = SettingsStore(
    settingsFile: File('${tempDir.path}/settings.json'),
    tokenRepository: InMemorySecureTokenRepository(),
  );
  await settingsStore.load();
  if (authToken.isNotEmpty) {
    await settingsStore.updateSettings(
      settingsStore.settings.copyWith(authToken: authToken),
    );
  }
  final statusStore = StatusStore(
    settingsStore: settingsStore,
    diagnosticsApi: api,
    daemonController: daemonController ?? _FakeDaemonController(api),
    maxSnapshotAge: maxSnapshotAge,
    enableFreshnessTimer: true,
    routeVerificationInterval: routeVerificationInterval,
    startupCatalogRefreshInterval: startupCatalogRefreshInterval,
    startupCatalogRefreshTimeout: startupCatalogRefreshTimeout,
  );
  return _Stores(tempDir, settingsStore, statusStore);
}

class _Stores {
  const _Stores(this.directory, this.settingsStore, this.statusStore);

  final Directory directory;
  final SettingsStore settingsStore;
  final StatusStore statusStore;

  void dispose() {
    statusStore.dispose();
    settingsStore.dispose();
    if (directory.existsSync()) directory.deleteSync(recursive: true);
  }
}

class _LifecycleDiagnosticsApi extends _SwitchingDiagnosticsApi {
  _LifecycleDiagnosticsApi({required super.snapshot});

  final eventRequests = <Completer<EventsResponse>>[];

  @override
  Future<EventsResponse> fetchEvents(
    String diagnosticsUrl, {
    int since = 0,
    int? processId,
    Duration timeout = const Duration(seconds: 30),
  }) {
    eventProcessIds.add(processId);
    eventCursors.add(since);
    final request = Completer<EventsResponse>();
    eventRequests.add(request);
    return request.future;
  }

  void completeEventRequest(int index, DiagnosticsSnapshot snapshot) {
    final request = eventRequests[index];
    if (request.isCompleted) return;
    request.complete(
      EventsResponse(
        contractVersion: 1,
        processId: snapshot.processId,
        revision: snapshot.revision,
        oldestSeq: snapshot.revision,
        resetRequired: false,
        events: const [],
      ),
    );
  }
}

class _SwitchingDiagnosticsApi implements DiagnosticsApi {
  @override
  void cancelSpeedTest() {}

  @override
  DiagnosticsApiException? healthFailureFor(String diagnosticsUrl) => null;

  _SwitchingDiagnosticsApi({
    required this.snapshot,
    this.oldHealth,
    List<DiagnosticsSnapshot>? snapshots,
    List<EventsResponse>? events,
  }) : snapshots = [...?snapshots],
       events = [...?events];

  final DiagnosticsSnapshot snapshot;
  final Completer<void>? oldHealth;
  final List<DiagnosticsSnapshot> snapshots;
  final List<EventsResponse> events;
  final pendingEvents = Completer<EventsResponse>();
  final oldHealthStarted = Completer<void>();
  final healthUrls = <String>[];
  final eventProcessIds = <int?>[];
  final eventCursors = <int>[];
  var verifyRoutesCount = 0;
  var statusFetchCount = 0;
  DiagnosticsApiException? statusFailure;

  @override
  Future<bool> fetchHealth(String diagnosticsUrl) async {
    healthUrls.add(diagnosticsUrl);
    if (diagnosticsUrl.contains('127.0.0.1') && oldHealth != null) {
      oldHealthStarted.complete();
      await oldHealth!.future;
    }
    return true;
  }

  @override
  Future<DiagnosticsSnapshot> fetchStatus(String diagnosticsUrl) async {
    statusFetchCount += 1;
    if (statusFailure case final failure?) throw failure;
    return snapshots.isEmpty ? snapshot : snapshots.removeAt(0);
  }

  @override
  Future<bool> requestShutdown(String diagnosticsUrl) async => true;

  @override
  Future<SpeedTestResult> runSpeedTest(
    String diagnosticsUrl, {
    required String peerVirtualIp,
    Duration duration = const Duration(seconds: 10),
  }) async {
    throw UnimplementedError();
  }

  @override
  Future<EventsResponse> fetchEvents(
    String diagnosticsUrl, {
    int since = 0,
    int? processId,
    Duration timeout = const Duration(seconds: 30),
  }) async {
    eventProcessIds.add(processId);
    eventCursors.add(since);
    if (events.isNotEmpty) return events.removeAt(0);
    return pendingEvents.future;
  }

  @override
  Future<PeersPageResponse> fetchPeers(
    String diagnosticsUrl, {
    String? cursor,
    int limit = 100,
  }) async => throw UnimplementedError();

  @override
  Future<String> fetchLogTail(
    String diagnosticsUrl, {
    int lines = 120,
    int maxBytes = 262144,
  }) async => throw UnimplementedError();

  @override
  Future<RoutesResponse> verifyRoutes(String diagnosticsUrl) async {
    verifyRoutesCount += 1;
    return const RoutesResponse(
      contractVersion: 1,
      interfaceName: 'p2wlan',
      mtu: 1500,
      healthy: true,
      conflictCount: 0,
      entries: <RouteEntryResponse>[],
    );
  }

  @override
  Future<RouteRepairResponse> repairRoutes(String diagnosticsUrl) async =>
      throw UnimplementedError();

  @override
  void close() {}
}

DiagnosticsSnapshot _identitySnapshot(
  DiagnosticsSnapshot source, {
  bool omitProcess = false,
  int? processId,
  bool omitRuntime = false,
  int? runtimeIncarnation,
  required int revision,
  required int uptimeMs,
  int? networkGeneration,
  required String subnetState,
  String? subnetReason,
}) {
  final raw = Map<String, dynamic>.from(source.raw)
    ..['revision'] = revision
    ..['captured_revision'] = revision
    ..['captured_at_ms'] = uptimeMs
    ..['uptime_ms'] = uptimeMs
    ..['network_generation'] = networkGeneration ?? source.networkGeneration
    ..['peer_snapshot_stale'] = false
    ..['peer_snapshot_age_ms'] = 0;
  if (omitProcess) {
    raw.remove('process_id');
  } else if (processId != null) {
    raw['process_id'] = processId;
  }
  if (omitRuntime) {
    raw.remove('runtime_incarnation');
  } else if (runtimeIncarnation != null) {
    raw['runtime_incarnation'] = runtimeIncarnation;
  } else {
    raw.remove('runtime_incarnation');
  }
  final subnet = <String, dynamic>{
    'state': subnetState,
    'role': 'gateway',
    'prefix': '192.168.50.0/24',
    'remaining_seconds': 20,
  };
  if (subnetReason != null) subnet['reason'] = subnetReason;
  raw['subnet_routing'] = subnet;
  return DiagnosticsSnapshot.fromJson(raw);
}
