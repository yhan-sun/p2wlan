import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/widgets.dart' show AppLifecycleState;
import 'package:flutter_test/flutter_test.dart';
import 'package:p2wlan_flutter_client/core/api/diagnostics_api.dart';
import 'package:p2wlan_flutter_client/core/daemon/daemon_controller.dart';
import 'package:p2wlan_flutter_client/core/models/diagnostics_models.dart';
import 'package:p2wlan_flutter_client/core/security/secure_token_repository.dart';
import 'package:p2wlan_flutter_client/core/state/settings_store.dart';
import 'package:p2wlan_flutter_client/core/state/status_store.dart';
import 'package:p2wlan_flutter_client/features/nodes/nodes_page.dart';

PeerSnapshot _peer({
  String id = 'peer-a',
  int sent = 1000,
  int received = 2000,
}) => PeerSnapshot.fromJson({
  'node_id': id,
  'device_name': id,
  'virtual_ip': id == 'peer-a' ? '10.20.0.11' : '10.20.0.12',
  'online': true,
  'state': 'direct',
  'active_path': 'direct',
  'bytes_sent': sent,
  'bytes_received': received,
});

SpeedTestResult _result(String ip, {double rate = 42}) => SpeedTestResult(
  peerVirtualIp: ip,
  durationMs: 10000,
  downloadMbps: rate,
  uploadMbps: rate,
  downloadBytes: 1000,
  uploadBytes: 1000,
);

DiagnosticsSnapshot _fixtureSnapshot({
  bool peerOnline = true,
  String activePath = 'direct',
  String peerState = 'direct',
  int? processId,
  int? networkGeneration,
  int? runtimeIncarnation,
  String? networkId,
}) {
  final raw = jsonDecode(
    File('test/fixtures/status_connected.json').readAsStringSync(),
  ) as Map<String, dynamic>;
  if (processId != null) raw['process_id'] = processId;
  if (networkGeneration != null) {
    raw['network_generation'] = networkGeneration;
  }
  if (runtimeIncarnation != null) {
    raw['runtime_incarnation'] = runtimeIncarnation;
  }
  if (networkId != null) {
    raw['network_id'] = networkId;
  }
  final rawPeers = raw['peers'] as List<dynamic>;
  for (final entry in rawPeers) {
    final peer = entry as Map<String, dynamic>;
    peer['endpoint'] = '198.51.100.21:61111';
  }
  if (activePath == 'relay') {
    raw['active_path'] = 'relay';
    raw['state'] = peerState;
    final peers = raw['peers'] as List<dynamic>;
    final peer = peers.first as Map<String, dynamic>;
    peer['online'] = peerOnline;
    peer['state'] = peerState;
    peer['active_path'] = 'relay';
    peer['relay_confirmed_endpoint'] = '198.51.100.30:443';
    peer['relay_confirmed_generation'] = 1;
  } else {
    final peers = raw['peers'] as List<dynamic>;
    final peer = peers.first as Map<String, dynamic>;
    peer['online'] = peerOnline;
    peer['state'] = peerState;
    peer['active_path'] = activePath;
  }
  return DiagnosticsSnapshot.fromJson(raw);
}

void main() {
  test(
    'three consecutive chart sessions have independent increasing time axes',
    () {
      final telemetry = SpeedTestTelemetry(maxSamples: 50);
      addTearDown(telemetry.dispose);
      for (var runId = 1; runId <= 3; runId++) {
        telemetry.reset(runId: runId, peer: _peer());
        for (var sample = 1; sample <= 5; sample++) {
          telemetry.recordPeer(
            _peer(
              sent: runId * 100000 + sample * 1000,
              received: runId * 200000 + sample * 2000,
            ),
            Duration(milliseconds: sample * 200),
            runId: runId,
          );
        }
        expect(telemetry.samples.map((point) => point.elapsedMs), [
          0,
          200,
          400,
          600,
          800,
          1000,
        ]);
        expect(telemetry.currentUploadMbps, closeTo(0.04, 0.000001));
        expect(telemetry.currentDownloadMbps, closeTo(0.08, 0.000001));
        expect(telemetry.uploadBytes, 4000);
        telemetry.recordResult(_result('10.20.0.11'), null, runId: runId);
      }
    },
  );

  test(
    'late samples and results cannot overwrite a new peer or finished session',
    () {
      final telemetry = SpeedTestTelemetry(maxSamples: 50);
      addTearDown(telemetry.dispose);
      telemetry.reset(runId: 1, peer: _peer());
      telemetry.recordPeer(
        _peer(),
        const Duration(milliseconds: 200),
        runId: 1,
      );
      telemetry.reset(runId: 2, peer: _peer(id: 'peer-b'));
      telemetry.recordPeer(
        _peer(sent: 999999),
        const Duration(seconds: 10),
        runId: 1,
      );
      telemetry.recordResult(_result('10.20.0.11'), null, runId: 1);
      expect(telemetry.samples.length, 1);
      expect(telemetry.elapsedMs, 0);
      expect(telemetry.result, isNull);
      telemetry.recordPeer(
        _peer(id: 'peer-b'),
        const Duration(milliseconds: 200),
        runId: 2,
      );
      telemetry.recordResult(_result('10.20.0.12'), null, runId: 2);
      final samples = telemetry.samples;
      telemetry.recordPeer(
        _peer(id: 'peer-b', sent: 900000),
        const Duration(seconds: 11),
        runId: 2,
      );
      expect(telemetry.samples, same(samples));
      expect(telemetry.result!.peerVirtualIp, '10.20.0.12');
    },
  );

  test(
    'counter resets cannot create spikes and backwards samples are ignored',
    () {
      final telemetry = SpeedTestTelemetry(maxSamples: 3);
      addTearDown(telemetry.dispose);
      telemetry.reset(runId: 1, peer: _peer());
      telemetry.recordPeer(
        _peer(sent: 100000),
        const Duration(milliseconds: 200),
        runId: 1,
      );
      telemetry.recordPeer(
        _peer(sent: 1, received: 1),
        const Duration(milliseconds: 400),
        runId: 1,
      );
      expect(telemetry.currentUploadMbps, 0);
      telemetry.recordPeer(
        _peer(sent: 999999),
        const Duration(milliseconds: 300),
        runId: 1,
      );
      expect(telemetry.elapsedMs, 400);
      telemetry.recordPeer(
        _peer(sent: 1001, received: 2001),
        const Duration(milliseconds: 600),
        runId: 1,
      );
      expect(telemetry.currentUploadMbps, closeTo(0.04, 0.000001));
      expect(telemetry.samples.length, 3);
    },
  );

  test('missing samples create a gap and cannot inflate peaks or averages', () {
    final telemetry = SpeedTestTelemetry(maxSamples: 50);
    addTearDown(telemetry.dispose);
    telemetry.reset(runId: 1, peer: _peer());
    void observe(int ms, int sent, int received) => telemetry.recordPeer(
      _peer(sent: sent, received: received),
      Duration(milliseconds: ms),
      runId: 1,
    );
    observe(200, 1000, 2000);
    expect(telemetry.hasCurrentEstimate, isFalse);
    observe(400, 1001000, 2002000);
    expect(telemetry.currentUploadMbps, 40);
    expect(telemetry.currentDownloadMbps, 80);
    telemetry.recordUnavailable(const Duration(milliseconds: 600), runId: 1);
    expect(telemetry.hasCurrentEstimate, isFalse);
    expect(telemetry.samples.last.measured, isFalse);
    observe(800, 9999999, 9999999);
    expect(telemetry.hasCurrentEstimate, isFalse);
    observe(1000, 9999999, 9999999);
    expect(telemetry.hasCurrentEstimate, isTrue);
    expect(telemetry.samples.last.downloadMbps, 0);
    expect(telemetry.measuredIntervals, 2);
    expect(telemetry.peakDownloadMbps, 80);
    expect(telemetry.peakUploadMbps, 40);
    expect(telemetry.averageDownloadMbps, 40);
    expect(telemetry.averageUploadMbps, 20);
    expect(telemetry.downloadBytes, 2000000);
    expect(telemetry.uploadBytes, 1000000);
  });

  test('final aggregate does not mutate the chart or masquerade as a peak', () {
    final telemetry = SpeedTestTelemetry(maxSamples: 50);
    addTearDown(telemetry.dispose);
    telemetry.reset(runId: 1, peer: _peer());
    telemetry.recordPeer(_peer(), const Duration(milliseconds: 200), runId: 1);
    final before = telemetry.samples;
    telemetry.recordResult(_result('10.20.0.12', rate: 900), null, runId: 1);
    expect(telemetry.result, isNull);
    telemetry.recordResult(_result('10.20.0.11', rate: 42), null, runId: 1);
    expect(telemetry.samples, same(before));
    expect(telemetry.samples.where((sample) => sample.measured), isEmpty);
    expect(telemetry.peakDownloadMbps, isNull);
    expect(telemetry.averageDownloadMbps, 42);
    expect(telemetry.downloadBytes, 1000);
    expect(telemetry.elapsedMs, 10000);
  });

  test('a stale, rerouted or readdressed peer cannot supply a rate', () {
    final telemetry = SpeedTestTelemetry(maxSamples: 50);
    addTearDown(telemetry.dispose);
    telemetry.reset(runId: 1, peer: _peer());
    telemetry.recordPeer(_peer(), const Duration(milliseconds: 200), runId: 1);
    telemetry.recordPeer(
      _peer(id: 'peer-b', sent: 1000000, received: 1000000),
      const Duration(milliseconds: 400),
      runId: 1,
    );
    expect(telemetry.hasCurrentEstimate, isFalse);
    expect(telemetry.measuredIntervals, 0);
    expect(telemetry.peakDownloadMbps, isNull);
  });

  test('a slow status read expires live speed before it returns', () {
    final telemetry = SpeedTestTelemetry(maxSamples: 50);
    addTearDown(telemetry.dispose);
    telemetry.reset(runId: 1, peer: _peer());
    telemetry.recordPeer(_peer(), const Duration(milliseconds: 200), runId: 1);
    telemetry.recordPeer(
      _peer(sent: 1001000, received: 1002000),
      const Duration(milliseconds: 400),
      runId: 1,
    );
    expect(telemetry.hasCurrentEstimate, isTrue);
    telemetry.tick(const Duration(milliseconds: 1100), runId: 1);
    expect(telemetry.hasCurrentEstimate, isFalse);
    expect(telemetry.samples.last.measured, isFalse);
    telemetry.recordPeer(
      _peer(sent: 9999999, received: 9999999),
      const Duration(milliseconds: 1200),
      runId: 1,
    );
    expect(telemetry.measuredIntervals, 1);
    expect(telemetry.peakDownloadMbps, 40);
  });

  test(
    'the store rejects speed results returned for a different device',
    () async {
      final harness = await _Harness.create();
      addTearDown(harness.dispose);
      final started = harness.store.runSpeedTest(_peer());
      harness.api.tests.single.complete(_result('10.20.0.12'));
      await started;
      expect(harness.store.speedTestResultFor(_peer()), isNull);
      expect(
        harness.store.speedTestErrorFor(_peer()),
        contains('invalid result'),
      );
      expect(harness.store.speedTestRunning, isFalse);
    },
  );

  test(
    'reused virtual addresses cannot inherit an earlier device result',
    () async {
      final harness = await _Harness.create();
      addTearDown(harness.dispose);
      final started = harness.store.runSpeedTest(_peer());
      harness.api.tests.single.complete(_result('10.20.0.11'));
      await started;
      final newcomer = PeerSnapshot.fromJson({
        'node_id': 'different-device',
        'virtual_ip': '10.20.0.11',
      });
      expect(harness.store.speedTestResultFor(_peer()), isNotNull);
      expect(harness.store.speedTestResultFor(newcomer), isNull);
    },
  );

  test('additional speed timings are optional and zero is a valid reading', () {
    final data = {
      'peer_virtual_ip': '10.20.0.11',
      'duration_ms': 10000,
      'download_mbps': 42,
      'upload_mbps': 21,
      'download_bytes': 1000,
      'upload_bytes': 500,
    };
    final legacy = SpeedTestResult.fromJson(data);
    expect(legacy.downloadConnectMs, isNull);
    expect(legacy.uploadConnectMs, isNull);
    expect(legacy.wallElapsedMs, isNull);
    final timed = SpeedTestResult.fromJson({
      ...data,
      'download_connect_ms': 0,
      'upload_connect_ms': 22,
      'wall_elapsed_ms': 10160,
    });
    expect(timed.downloadConnectMs, 0);
    expect(timed.uploadConnectMs, 22);
    expect(timed.wallElapsedMs, 10160);
  });

  test(
    'receive loss distinguishes explicit zero, missing samples, and bad data',
    () {
      SpeedTestReceiveLoss? parse(Object? value) =>
          SpeedTestResult.fromJson({'receive_loss': value}).receiveLoss;
      expect(parse(null), isNull);
      expect(parse({'expected_packets': 0, 'missing_packets': 0}), isNull);
      expect(parse({'expected_packets': 63, 'missing_packets': 0}), isNull);
      expect(parse({'expected_packets': 100, 'missing_packets': 101}), isNull);
      expect(parse({'expected_packets': 100, 'missing_packets': -1}), isNull);
      expect(parse({'expected_packets': 100, 'missing_packets': 1.25}), isNull);
      final clean = parse({'expected_packets': 100, 'missing_packets': 0})!;
      expect(clean.percentage, 0.0);
      final observed = parse({'expected_packets': 400, 'missing_packets': 5})!;
      expect(observed.expectedPackets, 400);
      expect(observed.percentage, 1.25);
    },
  );

  test('chart axis uses round labels without hiding the measured domain', () {
    expect(SpeedTestCurve.axisTicks(125), [0, 25, 50, 75, 100, 125]);
    expect(SpeedTestCurve.axisTicks(200), [0, 50, 100, 150, 200]);
    expect(SpeedTestCurve.axisTicks(91), [0, 20, 40, 60, 80]);
    expect(SpeedTestCurve.axisTicks(7.5), [0, 2, 4, 6]);
    expect(SpeedTestCurve.axisTicks(double.nan), [0]);
  });

  test('smooth speed curves preserve measured peaks and break at gaps', () {
    SpeedTestPoint sample(int ms, double rate) =>
        SpeedTestPoint(elapsedMs: ms, downloadMbps: rate, uploadMbps: rate);
    final curve = SpeedTestCurve.segments([
      sample(200, 10),
      sample(400, 100),
      sample(850, 20),
      const SpeedTestPoint.gap(1000),
      sample(1200, 0),
      sample(1400, 50),
    ], (point) => point.downloadMbps).toList();
    expect(curve, hasLength(2));
    expect(curve.first.points.map((point) => point.dx), [200, 400, 850]);
    expect(curve.last.points.map((point) => point.dx), [1200, 1400]);
    for (final segment in curve) {
      for (var i = 0; i < segment.spans.length; i++) {
        final from = segment.points[i];
        final (first, second, end) = segment.spans[i];
        expect(end, segment.points[i + 1]);
        if (from.dy <= end.dy) {
          expect(first.dy, inInclusiveRange(from.dy, end.dy));
          expect(second.dy, inInclusiveRange(first.dy, end.dy));
        } else {
          expect(first.dy, inInclusiveRange(end.dy, from.dy));
          expect(second.dy, inInclusiveRange(end.dy, first.dy));
        }
      }
    }
    // A local peak is reached and left horizontally, not rounded below 100.
    expect(curve.first.spans.first.$2.dy, 100);
    expect(curve.first.spans.last.$1.dy, 100);
  });

  test('disposed chart rejects all late async writes', () {
    final telemetry = SpeedTestTelemetry(maxSamples: 50);
    telemetry.reset(runId: 1, peer: _peer());
    telemetry.dispose();
    expect(() {
      telemetry.recordPeer(_peer(), const Duration(seconds: 1), runId: 1);
      telemetry.tick(const Duration(seconds: 2), runId: 1);
      telemetry.recordResult(_result('10.20.0.11'), null, runId: 1);
      telemetry.reset(runId: 2, peer: _peer());
    }, returnsNormally);
  });

  test(
    'cancelled store request cannot end or overwrite its successor',
    () async {
      final harness = await _Harness.create();
      addTearDown(harness.dispose);
      final first = harness.store.runSpeedTest(_peer());
      final firstId = harness.store.speedTestRunId;
      harness.store.cancelSpeedTest();
      final second = harness.store.runSpeedTest(_peer(id: 'peer-b'));
      expect(harness.store.speedTestRunId, greaterThan(firstId));
      harness.api.tests[0].complete(_result('10.20.0.11', rate: 999));
      await first;
      expect(harness.store.speedTestRunning, isTrue);
      expect(harness.store.lastSpeedTestResult, isNull);
      harness.api.tests[1].complete(_result('10.20.0.12'));
      await second;
      expect(harness.store.speedTestRunning, isFalse);
      expect(harness.store.lastSpeedTestResult!.peerVirtualIp, '10.20.0.12');
      expect(harness.store.speedTestStartedAt, isNull);
    },
  );

  test('endpoint changes invalidate an in-flight speed test', () async {
    final harness = await _Harness.create();
    addTearDown(harness.dispose);
    final test = harness.store.runSpeedTest(_peer());
    await harness.settings.updateDiagnosticsUrl(
      'http://127.0.0.1:49152/status',
    );
    expect(harness.store.speedTestRunning, isFalse);
    harness.api.tests.single.complete(_result('10.20.0.11'));
    await test;
    expect(harness.store.lastSpeedTestResult, isNull);
    await harness.store.refresh();
  });

  test('disposing a store fences late test and snapshot completion', () async {
    final harness = await _Harness.create();
    final test = harness.store.runSpeedTest(_peer());
    harness.api.statusGate = Completer<DiagnosticsSnapshot>();
    final refresh = harness.store.refresh();
    await Future<void>.delayed(Duration.zero);
    harness.store.dispose();
    harness.api.tests.single.complete(_result('10.20.0.11'));
    harness.api.statusGate!.complete(harness.api.snapshot);
    await Future.wait([test, refresh]);
    harness.settings.dispose();
    await harness.directory.delete(recursive: true);
  });

  test(
    'startup catalog retries health failures until the service binds',
    () async {
      final harness = await _Harness.create(authToken: 'fixture-token');
      addTearDown(harness.dispose);
      harness.api.healthResponses.addAll([false, false, true]);
      await harness.store.refreshUntilPeerCatalogSettled();
      expect(harness.api.healthCalls, greaterThanOrEqualTo(3));
      expect(harness.store.healthReachable, isTrue);
      expect(harness.store.snapshot, isNotNull);
      expect(harness.store.lastHealthError, isNull);
      expect(harness.store.startupCatalogSettling, isFalse);
    },
  );

  test(
    'automatic health failures become stale before becoming offline',
    () async {
      final harness = await _Harness.create();
      addTearDown(harness.dispose);
      await harness.store.refresh();
      harness.api.health = false;
      await harness.store.refresh(silent: true);
      expect(harness.store.snapshot, isNotNull);
      expect(harness.store.healthReachable, isFalse);
      expect(harness.store.snapshotStale, isTrue);
      await harness.store.refresh(silent: true);
      await harness.store.refresh(silent: true);
      expect(harness.store.snapshot, isNull);
      expect(harness.store.lastHealthError, isNotNull);
    },
  );

  test(
    'health rejects non-health services and retains HTTP failure details',
    () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      var status = 200;
      var body = '<html>wrong service</html>';
      server.listen((request) async {
        request.response.statusCode = status;
        request.response.write(body);
        await request.response.close();
      });
      final api = DiagnosticsApi(authTokenReader: () async => null);
      addTearDown(api.close);
      final url = 'http://127.0.0.1:${server.port}';
      expect(await api.fetchHealth(url), isFalse);
      expect(api.healthFailureFor(url)!.reasonCode, 'health_invalid_response');
      status = 503;
      body = 'busy';
      expect(await api.fetchHealth(url), isFalse);
      expect(api.healthFailureFor(url)!.statusCode, 503);
      status = 200;
      body = 'ok\n';
      expect(await api.fetchHealth(url), isTrue);
      expect(api.healthFailureFor(url), isNull);
    },
  );

  test(
    'health failure cancels an in-flight speed test and keeps state stale',
    () async {
      final harness = await _Harness.create();
      addTearDown(harness.dispose);
      await harness.store.refresh();
      final peer = harness.store.snapshot!.peers.first;
      final running = harness.store.runSpeedTest(peer);
      expect(harness.store.speedTestRunning, isTrue);

      harness.api.health = false;
      await harness.store.refresh(silent: true);
      expect(harness.store.speedTestRunning, isFalse);
      expect(harness.store.snapshotStale, isTrue);
      expect(harness.store.speedTestResultFor(peer), isNull);

      harness.api.tests.single.complete(_result(peer.virtualIp));
      await running;
      expect(harness.store.speedTestResultFor(peer), isNull);
    },
  );

  for (final runtime in <int?>[4, null]) {
    test(
      'late older same-identity snapshot cannot supply speed test peer (runtime=$runtime)',
      () async {
        final harness = await _Harness.create();
        addTearDown(harness.dispose);
        final raw = jsonDecode(
          await File('test/fixtures/status_connected.json').readAsString(),
        ) as Map<String, dynamic>;
        raw['process_id'] = 4242;
        raw['revision'] = 10;
        raw['captured_revision'] = 10;
        raw['uptime_ms'] = 5000;
        raw['captured_at_ms'] = 5000;
        raw['network_generation'] = 7;
        raw['peer_snapshot_stale'] = false;
        raw['peer_snapshot_age_ms'] = 0;
        if (runtime == null) {
          raw.remove('runtime_incarnation');
        } else {
          raw['runtime_incarnation'] = runtime;
        }
        final newer = DiagnosticsSnapshot.fromJson(raw);
        harness.api.snapshot = newer;
        await harness.store.refresh();
        expect(harness.store.snapshot?.revision, 10);
        final peer = harness.store.snapshot!.peers.first;
        final running = harness.store.runSpeedTest(peer);
        expect(harness.store.speedTestRunning, isTrue);

        final lateRaw = jsonDecode(jsonEncode(raw)) as Map<String, dynamic>;
        lateRaw['revision'] = 9;
        lateRaw['captured_revision'] = 9;
        lateRaw['uptime_ms'] = 4000;
        lateRaw['captured_at_ms'] = 4000;
        final lateOlder = DiagnosticsSnapshot.fromJson(lateRaw);
        harness.api.snapshot = lateOlder;

        expect(await harness.store.fetchSpeedTestPeerSnapshot(peer), isNull);
        harness.store.cancelSpeedTest();
        final pending = harness.api.tests.single;
        if (!pending.isCompleted) {
          pending.complete(_result(peer.virtualIp));
        }
        await running;
      },
    );
  }

  test('speed test fetch rejects a delayed snapshot older than the live store snapshot', () async {
    final harness = await _Harness.create();
    addTearDown(harness.dispose);
    final raw = jsonDecode(
      await File('test/fixtures/status_connected.json').readAsString(),
    ) as Map<String, dynamic>;
    raw['process_id'] = 4242;
    raw['runtime_incarnation'] = 4;
    raw['revision'] = 10;
    raw['captured_revision'] = 10;
    raw['uptime_ms'] = 5000;
    raw['captured_at_ms'] = 5000;
    raw['network_generation'] = 7;
    raw['peer_snapshot_stale'] = false;
    raw['peer_snapshot_age_ms'] = 0;
    raw['subnet_routing'] = {
      'state': 'active',
      'role': 'gateway',
      'prefix': '192.168.50.0/24',
      'remaining_seconds': 20,
    };
    final current = DiagnosticsSnapshot.fromJson(raw);
    harness.api.snapshot = current;
    await harness.store.refresh();
    final peer = harness.store.snapshot!.peers.first;
    final running = harness.store.runSpeedTest(peer);
    expect(harness.store.speedTestRunning, isTrue);

    final gate = Completer<DiagnosticsSnapshot>();
    harness.api.statusGate = gate;
    final pending = harness.store.fetchSpeedTestPeerSnapshot(peer);

    final newerRaw = jsonDecode(jsonEncode(raw)) as Map<String, dynamic>;
    newerRaw['revision'] = 12;
    newerRaw['captured_revision'] = 12;
    newerRaw['uptime_ms'] = 6000;
    newerRaw['captured_at_ms'] = 6000;
    harness.api.snapshot = DiagnosticsSnapshot.fromJson(newerRaw);
    harness.api.statusGate = null;
    await harness.store.refresh();
    expect(harness.store.snapshot?.revision, 12);

    final delayedRaw = jsonDecode(jsonEncode(raw)) as Map<String, dynamic>;
    delayedRaw['revision'] = 11;
    delayedRaw['captured_revision'] = 11;
    delayedRaw['uptime_ms'] = 5500;
    delayedRaw['captured_at_ms'] = 5500;
    gate.complete(DiagnosticsSnapshot.fromJson(delayedRaw));

    expect(await pending, isNull);
    harness.store.cancelSpeedTest();
    final testRequest = harness.api.tests.single;
    if (!testRequest.isCompleted) {
      testRequest.complete(_result(peer.virtualIp));
    }
    await running;
  });

  test('rejected late older snapshot does not roll back subnet or completed speed test result', () async {
    final harness = await _Harness.create();
    addTearDown(harness.dispose);
    final raw = jsonDecode(
      await File('test/fixtures/status_connected.json').readAsString(),
    ) as Map<String, dynamic>;
    raw['process_id'] = 4242;
    raw['runtime_incarnation'] = 4;
    raw['revision'] = 10;
    raw['captured_revision'] = 10;
    raw['uptime_ms'] = 5000;
    raw['captured_at_ms'] = 5000;
    raw['network_generation'] = 7;
    raw['peer_snapshot_stale'] = false;
    raw['peer_snapshot_age_ms'] = 0;
    raw['subnet_routing'] = {
      'state': 'active',
      'role': 'gateway',
      'prefix': '192.168.50.0/24',
      'remaining_seconds': 20,
    };
    final newer = DiagnosticsSnapshot.fromJson(raw);
    harness.api.snapshot = newer;
    await harness.store.refresh();
    final peer = harness.store.snapshot!.peers.first;
    final completed = harness.store.runSpeedTest(peer);
    harness.api.tests.single.complete(_result(peer.virtualIp));
    await completed;
    expect(harness.store.speedTestResultFor(peer), isNotNull);

    final lateRaw = jsonDecode(jsonEncode(raw)) as Map<String, dynamic>;
    lateRaw['revision'] = 9;
    lateRaw['captured_revision'] = 9;
    lateRaw['uptime_ms'] = 4000;
    lateRaw['captured_at_ms'] = 4000;
    lateRaw['subnet_routing'] = {
      'state': 'stale',
      'role': 'gateway',
      'prefix': '192.168.50.0/24',
      'remaining_seconds': 20,
      'reason': 'gateway_offline',
    };
    final lateOlder = DiagnosticsSnapshot.fromJson(lateRaw);
    harness.api.snapshot = lateOlder;
    await harness.store.refresh();

    expect(harness.store.snapshot?.revision, 10);
    expect(harness.store.snapshot?.subnetRouting?.state.name, 'active');
    expect(harness.store.speedTestResultFor(peer), isNotNull);
  });

  test(
    'peer going offline during speed test cancels it and shows latest state',
    () async {
      final harness = await _Harness.create();
      addTearDown(harness.dispose);
      await harness.store.refresh();
      final peer = harness.store.snapshot!.peers.first;
      final running = harness.store.runSpeedTest(peer);
      harness.api.snapshot = _fixtureSnapshot(peerOnline: false);

      await harness.store.refresh(silent: true);
      expect(harness.store.snapshot!.peers.first.online, isFalse);
      expect(harness.store.speedTestRunning, isFalse);
      harness.api.tests.single.complete(_result(peer.virtualIp));
      await running;
      expect(harness.store.speedTestResultFor(peer), isNull);
    },
  );

  test(
    'direct to relay path switch updates live status while test continues',
    () async {
      final harness = await _Harness.create();
      addTearDown(harness.dispose);
      await harness.store.refresh();
      final peer = harness.store.snapshot!.peers.first;
      final running = harness.store.runSpeedTest(peer);
      harness.api.snapshot = _fixtureSnapshot(
        activePath: 'relay',
        peerState: 'relay',
      );

      await harness.store.refresh(silent: true);
      final switched = harness.store.snapshot!.peers.first;
      expect(switched.path, 'relay');
      expect(harness.store.speedTestRunning, isTrue);
      harness.api.tests.single.complete(_result(switched.virtualIp));
      await running;
      expect(harness.store.speedTestRunning, isFalse);
      expect(harness.store.speedTestResultFor(switched), isNotNull);
    },
  );

  test(
    'daemon session replacement cancels pending test and fences old result',
    () async {
      final harness = await _Harness.create();
      addTearDown(harness.dispose);
      await harness.store.refresh();
      final peer = harness.store.snapshot!.peers.first;
      final old = harness.store.runSpeedTest(peer);
      harness.api.snapshot = _fixtureSnapshot(processId: 4243);
      await harness.store.refresh(silent: true);
      expect(harness.store.speedTestRunning, isFalse);
      harness.api.tests[0].complete(_result(peer.virtualIp, rate: 999));
      await old;
      expect(
        harness.store.speedTestResultFor(harness.store.snapshot!.peers.first),
        isNull,
      );

      final nextPeer = harness.store.snapshot!.peers.first;
      final next = harness.store.runSpeedTest(nextPeer);
      harness.api.tests[1].complete(_result(nextPeer.virtualIp, rate: 42));
      await next;
      expect(harness.store.speedTestResultFor(nextPeer)!.downloadMbps, 42);
    },
  );

  test('network generation change cancels in-flight speed test', () async {
    final harness = await _Harness.create();
    addTearDown(harness.dispose);
    await harness.store.refresh();
    final peer = harness.store.snapshot!.peers.first;
    final running = harness.store.runSpeedTest(peer);
    harness.api.snapshot = _fixtureSnapshot(networkGeneration: 8);
    await harness.store.refresh(silent: true);
    expect(harness.store.speedTestRunning, isFalse);
    harness.api.tests.single.complete(_result(peer.virtualIp));
    await running;
    expect(harness.store.speedTestResultFor(peer), isNull);
  });

  test(
    'background then resume refreshes status and cancels on offline peer',
    () async {
      final harness = await _Harness.create();
      addTearDown(harness.dispose);
      await harness.store.refresh();
      final peer = harness.store.snapshot!.peers.first;
      harness.store.setAutoRefresh(enabled: true);
      final running = harness.store.runSpeedTest(peer);
      harness.api.snapshot = _fixtureSnapshot(peerOnline: false);

      harness.store.updateAppLifecycleState(AppLifecycleState.paused);
      harness.store.updateAppLifecycleState(AppLifecycleState.resumed);
      final deadline = DateTime.now().add(const Duration(seconds: 2));
      while (harness.store.snapshot?.peers.first.online != false) {
        if (DateTime.now().isAfter(deadline)) {
          fail('resume refresh did not update peer state');
        }
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      expect(harness.store.speedTestRunning, isFalse);
      harness.api.tests.single.complete(_result(peer.virtualIp));
      await running;
      expect(harness.store.speedTestResultFor(peer), isNull);
    },
  );

  test('hanging speed test times out and clears running state', () async {
    final harness = await _Harness.create(
      speedTestTimeout: const Duration(milliseconds: 40),
    );
    addTearDown(harness.dispose);
    final peer = _peer();
    final running = harness.store.runSpeedTest(peer);
    await running;
    expect(harness.store.speedTestRunning, isFalse);
    expect(harness.store.speedTestStartedAt, isNull);
    expect(harness.store.speedTestResultFor(peer), isNull);
    expect(harness.store.speedTestErrorFor(peer), contains('timed out'));
  });

  test(
    'stale speed-test timeout cannot cancel or change its successor',
    () async {
      final harness = await _Harness.create(
        speedTestTimeout: const Duration(milliseconds: 1000),
      );
      addTearDown(harness.dispose);
      final peer = _peer();
      final first = harness.store.runSpeedTest(peer);
      expect(harness.store.speedTestRunning, isTrue);
      // Give A a head start so its timeout fires before B's own timeout.
      await Future<void>.delayed(const Duration(milliseconds: 250));
      // Cancel A; its lower-level Future deliberately stays pending.
      harness.api.cancelActiveTestOnCancel = false;
      harness.store.cancelSpeedTest();
      expect(harness.api.cancelSpeedTestCalls, 1);
      expect(harness.store.speedTestRunning, isFalse);

      // B now owns the shared cancel handle and has its own timeout window.
      harness.api.cancelActiveTestOnCancel = true;
      final second = harness.store.runSpeedTest(peer);
      final secondRunId = harness.store.speedTestRunId;
      expect(harness.store.speedTestRunning, isTrue);

      // Advance past A's old store-side timeout while B is still active.
      await Future<void>.delayed(const Duration(milliseconds: 850));
      expect(
        harness.api.cancelSpeedTestCalls,
        1,
        reason: 'stale timeout must not invoke shared API cancel',
      );
      expect(harness.store.speedTestRunning, isTrue);
      expect(harness.store.speedTestRunId, secondRunId);
      expect(harness.api.tests[1].isCompleted, isFalse);

      harness.api.tests[1].complete(_result(peer.virtualIp, rate: 33));
      await Future.wait([first, second]);
      expect(harness.store.speedTestRunning, isFalse);
      expect(harness.store.speedTestErrorFor(peer), isNull);
      expect(harness.store.speedTestResultFor(peer)?.downloadMbps, 33);
    },
  );

  test(
    'snapshot expiry cancels in-flight speed test and clears completed result',
    () async {
      final harness = await _Harness.create(
        enableFreshnessTimer: true,
        maxSnapshotAge: const Duration(milliseconds: 50),
      );
      addTearDown(harness.dispose);
      await harness.store.refresh();
      final peer = harness.store.snapshot!.peers.first;
      final running = harness.store.runSpeedTest(peer);
      expect(harness.store.speedTestRunning, isTrue);
      await Future<void>.delayed(const Duration(milliseconds: 90));
      expect(harness.store.snapshotStale, isTrue);
      expect(harness.store.speedTestRunning, isFalse);
      harness.api.tests.single.complete(_result(peer.virtualIp));
      await running;
      expect(harness.store.speedTestResultFor(peer), isNull);

      await harness.store.refresh();
      expect(harness.store.snapshotStale, isFalse);
      final freshPeer = harness.store.snapshot!.peers.first;
      final completed = harness.store.runSpeedTest(freshPeer);
      harness.api.tests.last.complete(_result(freshPeer.virtualIp));
      await completed;
      expect(harness.store.speedTestResultFor(freshPeer), isNotNull);
      await Future<void>.delayed(const Duration(milliseconds: 90));
      expect(harness.store.snapshotStale, isTrue);
      expect(harness.store.speedTestResultFor(freshPeer), isNull);
    },
  );

  test('completed speed result is cleared after daemon restart', () async {
    final harness = await _Harness.create();
    addTearDown(harness.dispose);
    await harness.store.refresh();
    final peer = harness.store.snapshot!.peers.first;
    final completed = harness.store.runSpeedTest(peer);
    harness.api.tests.single.complete(_result(peer.virtualIp));
    await completed;
    expect(harness.store.speedTestResultFor(peer), isNotNull);
    harness.api.snapshot = _fixtureSnapshot(processId: 4243);
    await harness.store.refresh(silent: true);
    final nextPeer = harness.store.snapshot!.peers.first;
    expect(harness.store.speedTestResultFor(peer), isNull);
    expect(harness.store.speedTestResultFor(nextPeer), isNull);
  });

  test(
    'completed speed result is not reused across network generation or network',
    () async {
      final harness = await _Harness.create();
      addTearDown(harness.dispose);
      await harness.store.refresh();
      final peer = harness.store.snapshot!.peers.first;
      final completed = harness.store.runSpeedTest(peer);
      harness.api.tests.single.complete(_result(peer.virtualIp));
      await completed;
      expect(harness.store.speedTestResultFor(peer), isNotNull);

      harness.api.snapshot = _fixtureSnapshot(networkGeneration: 8);
      await harness.store.refresh(silent: true);
      final generationPeer = harness.store.snapshot!.peers.first;
      expect(harness.store.speedTestResultFor(peer), isNull);
      expect(harness.store.speedTestResultFor(generationPeer), isNull);

      final second = harness.store.runSpeedTest(generationPeer);
      harness.api.tests.last.complete(_result(generationPeer.virtualIp));
      await second;
      expect(harness.store.speedTestResultFor(generationPeer), isNotNull);
      harness.api.snapshot = _fixtureSnapshot(
        networkGeneration: 8,
        networkId: 'room-99',
      );
      await harness.store.refresh(silent: true);
      final roomPeer = harness.store.snapshot!.peers.first;
      expect(harness.store.speedTestResultFor(generationPeer), isNull);
      expect(harness.store.speedTestResultFor(roomPeer), isNull);
      expect(harness.store.lastSpeedTestResult, isNull);
    },
  );

  test(
    'health failure clears completed speed result and stale visibility',
    () async {
      final harness = await _Harness.create();
      addTearDown(harness.dispose);
      await harness.store.refresh();
      final peer = harness.store.snapshot!.peers.first;
      final completed = harness.store.runSpeedTest(peer);
      harness.api.tests.single.complete(_result(peer.virtualIp));
      await completed;
      expect(harness.store.speedTestResultFor(peer), isNotNull);
      harness.api.health = false;
      await harness.store.refresh(silent: true);
      expect(harness.store.healthReachable, isFalse);
      expect(harness.store.snapshotStale, isTrue);
      expect(harness.store.speedTestResultFor(peer), isNull);
      expect(harness.store.lastSpeedTestResult, isNull);
      await harness.store.refresh(silent: true);
      await harness.store.refresh(silent: true);
      expect(harness.store.snapshot, isNull);
      expect(harness.store.speedTestResultFor(peer), isNull);
      expect(harness.store.lastSpeedTestResult, isNull);
    },
  );

  test(
    'API cancellation releases a pending request without closing health client',
    () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final entered = Completer<void>();
      final release = Completer<void>();
      server.listen((request) async {
        if (request.uri.path == '/speedtest') {
          entered.complete();
          await release.future;
          request.response.write('{}');
        } else {
          request.response.write('ok\n');
        }
        try {
          await request.response.close();
        } catch (_) {}
      });
      final api = DiagnosticsApi(authTokenReader: () async => 'fixture-secret');
      addTearDown(() async {
        if (!release.isCompleted) release.complete();
        api.close();
        await server.close(force: true);
      });
      final url = 'http://127.0.0.1:${server.port}';
      final running = api.runSpeedTest(url, peerVirtualIp: '10.20.0.11');
      final expectation = expectLater(
        running,
        throwsA(isA<DiagnosticsApiException>()),
      );
      await entered.future;
      api.cancelSpeedTest();
      await expectation.timeout(const Duration(seconds: 1));
      expect(await api.fetchHealth(url), isTrue);
      release.complete();
    },
  );
}

class _Api extends DiagnosticsApi {
  _Api(this.snapshot);
  DiagnosticsSnapshot snapshot;
  var health = true;
  var healthCalls = 0;
  final healthResponses = <bool>[];
  final tests = <Completer<SpeedTestResult>>[];
  Completer<DiagnosticsSnapshot>? statusGate;
  Completer<SpeedTestResult>? activeTest;
  int cancelSpeedTestCalls = 0;
  bool cancelActiveTestOnCancel = false;

  @override
  Future<bool> fetchHealth(String diagnosticsUrl) async {
    healthCalls += 1;
    return healthResponses.isEmpty ? health : healthResponses.removeAt(0);
  }

  @override
  Future<DiagnosticsSnapshot> fetchStatus(String diagnosticsUrl) =>
      statusGate?.future ?? Future.value(snapshot);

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
    request.future.then<void>(
      (_) {
        if (identical(activeTest, request)) activeTest = null;
      },
      onError: (Object _) {
        if (identical(activeTest, request)) activeTest = null;
      },
    );
    return request.future;
  }

  @override
  void cancelSpeedTest() {
    cancelSpeedTestCalls += 1;
    if (!cancelActiveTestOnCancel) return;
    final active = activeTest;
    activeTest = null;
    if (active != null && !active.isCompleted) {
      active.completeError(
        const DiagnosticsApiException(
          'Speed test cancelled',
          reasonCode: 'speedtest_cancelled',
        ),
      );
    }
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
      const DaemonCommandResult(ok: true, message: 'fake stop', graceful: true);
}

class _Harness {
  _Harness(this.directory, this.settings, this.api, this.store);
  final Directory directory;
  final SettingsStore settings;
  final _Api api;
  final StatusStore store;

  static Future<_Harness> create({
    String authToken = '',
    Duration speedTestTimeout = const Duration(seconds: 45),
    bool enableFreshnessTimer = false,
    Duration maxSnapshotAge = StatusStore.defaultMaxSnapshotAge,
  }) async {
    final directory = await Directory.systemTemp.createTemp(
      'p2wlan_reliability_',
    );
    final settings = SettingsStore(
      settingsFile: File('${directory.path}/settings.json'),
      tokenRepository: InMemorySecureTokenRepository(),
    );
    await settings.load();
    if (authToken.isNotEmpty) {
      await settings.updateSettings(
        settings.settings.copyWith(authToken: authToken),
      );
    }
    final raw = jsonDecode(
      await File('test/fixtures/status_connected.json').readAsString(),
    ) as Map<String, dynamic>;
    final api = _Api(DiagnosticsSnapshot.fromJson(raw));
    final store = StatusStore(
      settingsStore: settings,
      diagnosticsApi: api,
      daemonController: _FakeDaemonController(api),
      enableEventPolling: false,
      startupCatalogRefreshInterval: const Duration(milliseconds: 1),
      startupCatalogRefreshTimeout: const Duration(milliseconds: 100),
      speedTestTimeout: speedTestTimeout,
      enableFreshnessTimer: enableFreshnessTimer,
      maxSnapshotAge: maxSnapshotAge,
    );
    return _Harness(directory, settings, api, store);
  }

  Future<void> dispose() async {
    store.dispose();
    settings.dispose();
    await directory.delete(recursive: true);
  }
}
