import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:p2wlan_flutter_client/core/api/diagnostics_api.dart';
import 'package:p2wlan_flutter_client/core/models/diagnostics_models.dart';
import 'package:p2wlan_flutter_client/core/presentation/network_overview.dart';
import 'package:p2wlan_flutter_client/core/security/secure_token_repository.dart';
import 'package:p2wlan_flutter_client/core/state/settings_store.dart';
import 'package:p2wlan_flutter_client/core/state/status_store.dart';

void main() {
  group('normalizeDiagnosticsUrl', () {
    test('keeps the diagnostics default status URL', () {
      expect(
        normalizeDiagnosticsUrl(defaultDiagnosticsUrl),
        defaultDiagnosticsUrl,
      );
    });

    test('trims whitespace and adds /status when no path is provided', () {
      expect(
        normalizeDiagnosticsUrl('  http://127.0.0.1:39277  '),
        'http://127.0.0.1:39277/status',
      );
    });

    test('normalizes root path to /status', () {
      expect(
        normalizeDiagnosticsUrl('http://localhost:39277/'),
        'http://localhost:39277/status',
      );
    });

    test('preserves an explicit status path and query', () {
      expect(
        normalizeDiagnosticsUrl('http://localhost:39277/status?probe=1'),
        'http://localhost:39277/status?probe=1',
      );
    });

    test('allows https loopback-compatible URLs for future IPC hardening', () {
      expect(
        normalizeDiagnosticsUrl('https://localhost:39277/status'),
        'https://localhost:39277/status',
      );
    });

    test('rejects diagnostics endpoints that would expose local control', () {
      expect(
        () => normalizeDiagnosticsUrl('http://0.0.0.0:39277/status'),
        throwsFormatException,
      );
      expect(
        () => normalizeDiagnosticsUrl('http://192.0.2.12:39277/status'),
        throwsFormatException,
      );
    });

    test('rejects missing URL, unsupported scheme, and missing host', () {
      expect(() => normalizeDiagnosticsUrl(''), throwsFormatException);
      expect(
        () => normalizeDiagnosticsUrl('ws://127.0.0.1:39277/status'),
        throwsFormatException,
      );
      expect(
        () => normalizeDiagnosticsUrl('http:///status'),
        throwsFormatException,
      );
    });
  });

  test(
    'authorizes sensitive GETs and retries a startup 401 with a fresh token',
    () async {
      final fixture = await File('../../contracts/fixtures/status.json')
          .readAsString();
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      var statusRequests = 0;
      var tokenReady = false;
      final headers = <String?>[];
      server.listen((request) async {
        if (request.uri.path == '/health') {
          expect(
            request.headers.value(HttpHeaders.authorizationHeader),
            isNull,
          );
          request.response
            ..statusCode = HttpStatus.ok
            ..headers.contentType = ContentType.text
            ..write('ok\n');
          await request.response.close();
          return;
        }
        if (request.uri.path == '/status') {
          statusRequests++;
          headers.add(request.headers.value(HttpHeaders.authorizationHeader));
          if (statusRequests == 1) {
            tokenReady = true;
            request.response.statusCode = HttpStatus.unauthorized;
            await request.response.close();
            return;
          }
          request.response
            ..statusCode = HttpStatus.ok
            ..headers.contentType = ContentType.json
            ..write(fixture);
          await request.response.close();
        }
      });

      final api = DiagnosticsApi(
        authTokenReader: () async => tokenReady ? 'diag-test-token' : null,
      );
      addTearDown(api.close);
      final url = 'http://127.0.0.1:${server.port}/status';

      expect(await api.fetchHealth(url), isTrue);
      final status = await api.fetchStatus(url);
      expect(status.nodeId, 'node-a');
      expect(statusRequests, 2, reason: 'one daemon-session retry is allowed');
      expect(headers, [null, 'Bearer diag-test-token']);
    },
  );

  test('loopback diagnostics bypass an inherited HTTP proxy', () async {
    final diagnostics = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => diagnostics.close(force: true));
    diagnostics.listen((request) async {
      expect(request.uri.path, '/health');
      request.response
        ..statusCode = HttpStatus.ok
        ..headers.contentType = ContentType.text
        ..write('ok\n');
      await request.response.close();
    });

    var proxyRequests = 0;
    final proxy = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => proxy.close(force: true));
    proxy.listen((request) async {
      proxyRequests++;
      request.response.statusCode = HttpStatus.badGateway;
      await request.response.close();
    });

    final client = HttpClient()
      ..findProxy = (_) => 'PROXY 127.0.0.1:${proxy.port}';
    final api = DiagnosticsApi(
      client: client,
      authTokenReader: () async => null,
    );
    addTearDown(api.close);

    expect(
      await api.fetchHealth('http://127.0.0.1:${diagnostics.port}/status'),
      isTrue,
    );
    expect(proxyRequests, 0);
  });

  test('a timed-out diagnostics request aborts its socket', () async {
    final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(server.close);
    final accepted = Completer<Socket>();
    server.listen((socket) {
      if (!accepted.isCompleted) accepted.complete(socket);
    });

    final api = DiagnosticsApi(authTokenReader: () async => null);
    addTearDown(api.close);
    final health = api.fetchHealth('http://127.0.0.1:${server.port}/status');
    final socket = await accepted.future.timeout(const Duration(seconds: 1));
    addTearDown(socket.destroy);
    final disconnected = Completer<void>();
    socket.listen(
      (_) {},
      onError: (_) {
        if (!disconnected.isCompleted) disconnected.complete();
      },
      onDone: () {
        if (!disconnected.isCompleted) disconnected.complete();
      },
    );

    expect(await health, isFalse);
    await disconnected.future.timeout(const Duration(seconds: 1));
  });

  test('retries a structured diagnostics snapshot timeout', () async {
    final fixture = await File('../../contracts/fixtures/status.json')
        .readAsString();
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    var statusRequests = 0;
    server.listen((request) async {
      if (request.uri.path != '/status') return;
      statusRequests++;
      if (statusRequests == 1) {
        request.response
          ..statusCode = HttpStatus.serviceUnavailable
          ..headers.contentType = ContentType.json
          ..write(
            '{"error":"diagnostics snapshot timed out",'
            '"reason_code":"status_snapshot_timeout"}',
          );
      } else {
        request.response
          ..statusCode = HttpStatus.ok
          ..headers.contentType = ContentType.json
          ..write(fixture);
      }
      await request.response.close();
    });

    final api = DiagnosticsApi(authTokenReader: () async => 'diag-test-token');
    addTearDown(api.close);

    final status = await api.fetchStatus(
      'http://127.0.0.1:${server.port}/status',
    );
    expect(status.nodeId, 'node-a');
    expect(statusRequests, 2);
  });

  test(
    'a transient cached response never publishes stale Home state',
    () async {
      final fixture = await _statusFixture();
      final routes = await File('../../contracts/fixtures/routes.json')
          .readAsString();
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      final responses = [
        _peerSnapshot(fixture, revision: 1),
        _peerSnapshot(fixture, revision: 1, stale: true),
        _peerSnapshot(fixture, revision: 2),
        _peerSnapshot(fixture, revision: 2, stale: true),
        _peerSnapshot(fixture, revision: 2, stale: true),
        _peerSnapshot(fixture, revision: 3),
      ];
      var statusRequests = 0;
      server.listen((request) async {
        switch (request.uri.path) {
          case '/health':
            request.response.write('ok');
          case '/status':
            request.response.write(responses[statusRequests++]);
          case '/routes/verify':
            request.response.write(routes);
          default:
            request.response.statusCode = HttpStatus.notFound;
        }
        await request.response.close();
      });

      final directory = await Directory.systemTemp.createTemp(
        'status-retry-test',
      );
      addTearDown(() => directory.delete(recursive: true));
      final settings = SettingsStore(
        settingsFile: File('${directory.path}/settings.json'),
        tokenRepository: InMemorySecureTokenRepository(),
      );
      addTearDown(settings.dispose);
      await settings.load();
      await settings.updateDiagnosticsUrl(
        'http://127.0.0.1:${server.port}/status',
      );
      final store = StatusStore(
        settingsStore: settings,
        diagnosticsApi: DiagnosticsApi(
          authTokenReader: () async => 'test-token',
        ),
        enableEventPolling: false,
      );
      addTearDown(store.dispose);
      final states = <NetworkDisplayState>[];
      store.addListener(
        () => states.add(NetworkOverview.read(store).scopes.single.state),
      );

      await store.refresh(silent: true);
      expect(statusRequests, 1);
      expect(states.last, NetworkDisplayState.running);
      states.clear();

      await store.refresh(silent: true);
      expect(statusRequests, 3);
      expect(states, everyElement(NetworkDisplayState.running));
      expect(store.snapshot!.revision, 2);
      final lastFreshAt = store.lastSuccessfulStatusAt;
      states.clear();

      await store.refresh(silent: true);
      expect(statusRequests, 5);
      expect(states.last, NetworkDisplayState.stale);
      expect(store.lastSuccessfulStatusAt, lastFreshAt);
      states.clear();

      await store.refresh(silent: true);
      expect(statusRequests, 6);
      expect(states.last, NetworkDisplayState.running);
      expect(store.snapshot!.revision, 3);
    },
  );

  test(
    'a stalled confirmation body releases its socket and uses cached status',
    () async {
      final fixture = await _statusFixture();
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      var requests = 0;
      final disconnected = Completer<void>();
      server.listen((request) async {
        if (++requests == 1) {
          request.response.write(
            _peerSnapshot(fixture, revision: 1, stale: true),
          );
          await request.response.close();
          return;
        }
        final socket = await request.response.detachSocket(writeHeaders: false);
        addTearDown(socket.destroy);
        void markDisconnected() {
          if (!disconnected.isCompleted) disconnected.complete();
        }

        socket.listen(
          (_) {},
          onDone: markDisconnected,
          onError: (Object _) => markDisconnected(),
          cancelOnError: true,
        );
        socket.write('HTTP/1.1 200 OK\r\nContent-Length: 200\r\n\r\n{');
        await socket.flush();
      });
      final api = DiagnosticsApi(authTokenReader: () async => 'test-token');
      addTearDown(api.close);

      final status = await api
          .fetchStatus('http://127.0.0.1:${server.port}/status')
          .timeout(const Duration(seconds: 2));
      expect(status.peerSnapshotStale, isTrue);
      expect(requests, 2);
      await disconnected.future.timeout(const Duration(seconds: 1));
    },
  );

  test('does not recheck a cached snapshot from an unhealthy daemon', () async {
    final fixture = await _statusFixture();
    fixture['health'] = {'status': 'degraded'};
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    var requests = 0;
    server.listen((request) async {
      requests++;
      request.response.write(_peerSnapshot(fixture, revision: 1, stale: true));
      await request.response.close();
    });
    final api = DiagnosticsApi(authTokenReader: () async => 'test-token');
    addTearDown(api.close);

    final status = await api.fetchStatus(
      'http://127.0.0.1:${server.port}/status',
    );
    expect(status.health.status, 'degraded');
    expect(status.peerSnapshotStale, isTrue);
    expect(requests, 1);
  });

  test(
    'confirmation cannot replace a snapshot with older daemon data',
    () async {
      final fixture = await _statusFixture();
      fixture['runtime_incarnation'] = 2;
      fixture['network_generation'] = 3;
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      final cached = _peerSnapshot(fixture, revision: 10, stale: true);
      final confirmations = [
        _peerSnapshot(fixture, revision: 9),
        _peerSnapshot({...fixture, 'network_generation': 2}, revision: 10),
        _peerSnapshot({...fixture, 'runtime_incarnation': 1}, revision: 11),
        _peerSnapshot({
          ...fixture,
          'runtime_incarnation': 3,
          'network_generation': 0,
        }, revision: 1),
      ];
      var requests = 0;
      server.listen((request) async {
        final index = requests++;
        request.response.write(
          index.isEven ? cached : confirmations[index ~/ 2],
        );
        await request.response.close();
      });
      final api = DiagnosticsApi(authTokenReader: () async => 'test-token');
      addTearDown(api.close);
      final url = 'http://127.0.0.1:${server.port}/status';

      for (var index = 0; index < 3; index++) {
        final snapshot = await api.fetchStatus(url);
        expect(snapshot.peerSnapshotStale, isTrue);
        expect(snapshot.runtimeIncarnation, 2);
        expect(snapshot.networkGeneration, 3);
        expect(snapshot.revision, 10);
      }

      final replacement = await api.fetchStatus(url);
      expect(replacement.peerSnapshotStale, isFalse);
      expect(replacement.runtimeIncarnation, 3);
      expect(replacement.networkGeneration, 0);
      expect(replacement.revision, 1);
      expect(requests, 8);
    },
  );
}

Future<JsonMap> _statusFixture() async => jsonDecode(
  await File('../../contracts/fixtures/status.json').readAsString(),
) as JsonMap;

String _peerSnapshot(
  JsonMap fixture, {
  required int revision,
  bool stale = false,
}) => jsonEncode({
  ...fixture,
  'revision': revision,
  'captured_revision': revision,
  'peer_snapshot_stale': stale,
});
