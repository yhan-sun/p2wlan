import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:p2wlan_flutter_client/core/api/wake_api.dart';

class _RawResponseClient implements HttpClient {
  _RawResponseClient(this.status, this.body, {this.throwOnOpen});

  final int status;
  final String body;
  final Object? throwOnOpen;
  bool closed = false;

  @override
  Duration? connectionTimeout;

  @override
  Future<HttpClientRequest> openUrl(String method, Uri url) async {
    if (throwOnOpen != null) throw throwOnOpen!;
    return _RawRequest(status, body);
  }

  @override
  void close({bool force = false}) => closed = true;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _RawRequest implements HttpClientRequest {
  _RawRequest(this.status, this.body);

  final int status;
  final String body;
  @override
  bool followRedirects = true;
  @override
  final HttpHeaders headers = _RawHeaders();

  @override
  void write(Object? object) {}

  @override
  Future<HttpClientResponse> close() async => _RawResponse(status, body);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _RawHeaders implements HttpHeaders {
  @override
  void set(String name, Object value, {bool preserveHeaderCase = false}) {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _RawResponse extends Stream<List<int>> implements HttpClientResponse {
  _RawResponse(this.statusCode, this.body);

  @override
  final int statusCode;
  final String body;

  @override
  StreamSubscription<List<int>> listen(
    void Function(List<int>)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) => Stream<List<int>>.value(utf8.encode(body)).listen(
    onData,
    onError: onError,
    onDone: onDone,
    cancelOnError: cancelOnError,
  );

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

const _target = WakeTarget.device('target-device-id', 'Synthetic target');

void main() {
  test(
    'WakeApi requires HTTPS and never exposes the origin or token',
    () async {
      final api = WakeApi(
        server: 'http://secret.example.test:8080',
        token: 'existing-secret',
      );
      try {
        await api.status(_target);
        fail('plain HTTP must be rejected');
      } on WakeApiException catch (error) {
        expect(error.code, 'https_required');
        expect(error.toString(), isNot(contains('secret.example.test')));
        expect(error.toString(), isNot(contains('existing-secret')));
      } finally {
        api.close();
      }
    },
  );

  test('WakeApi only accepts safe server error codes and hides raw bodies', () async {
    const raw =
        'https://secret.example.test/hook?token=raw-secret mac=02:11:22:33:44:55';
    final client = _RawResponseClient(
      500,
      jsonEncode({
        'error': raw,
        'error_code': raw,
        'agents': [
          {'id': 'agent-b', 'name': 'Agent B', 'mac': '02:11:22:33:44:55'},
        ],
      }),
    );
    final api = WakeApi(
      server: 'https://control.example.com',
      token: 'existing-secret',
      client: client,
    );
    try {
      await api.status(_target);
      fail('500 must fail');
    } on WakeApiException catch (error) {
      expect(error.code, 'request_failed');
      expect(error.code, isNot(contains('secret.example.test')));
      expect(error.toString(), isNot(contains('raw-secret')));
      expect(error.toString(), isNot(contains('02:11:22:33:44:55')));
      expect(error.agents?.single.id, 'agent-b');
    } finally {
      api.close();
    }
    expect(client.closed, isTrue);
  });

  test(
    'WakeApi maps 401/403/404 and transport exceptions to fixed safe codes',
    () async {
      Future<WakeApiException> errorFor(
        _RawResponseClient client, {
        String server = 'https://control.example.com',
      }) async {
        final api = WakeApi(
          server: server,
          token: 'existing-secret',
          client: client,
        );
        try {
          await api.status(_target);
          fail('request must fail');
        } on WakeApiException catch (error) {
          return error;
        } finally {
          api.close();
        }
      }

      expect(
        (await errorFor(_RawResponseClient(401, '{}'))).code,
        'auth_expired',
      );
      expect(
        (await errorFor(
          _RawResponseClient(403, jsonEncode({'error_code': 'wake_forbidden'})),
        )).code,
        'wake_forbidden',
      );
      expect((await errorFor(_RawResponseClient(404, ''))).code, 'unsupported');
      final transport = await errorFor(
        _RawResponseClient(
          0,
          '',
          throwOnOpen: const SocketException('secret.example.test:443 failed'),
        ),
      );
      expect(transport.code, 'unreachable');
      expect(transport.toString(), isNot(contains('secret.example.test')));
    },
  );

  test(
    'WakeApi keeps target status to online, MAC presence, and visible agents',
    () async {
      final api = WakeApi(
        server: 'https://control.example.com',
        token: 'existing-secret',
        client: _RawResponseClient(
          200,
          jsonEncode({
            'online': false,
            'has_mac': true,
            'agents': [
              {'id': 'agent-b', 'name': 'Agent B', 'mac': '02:11:22:33:44:55'},
            ],
            'preferred_agent_device_id': 'agent-b',
            'mac': '02:11:22:33:44:55',
            'ip': '192.0.2.20',
          }),
        ),
      );
      try {
        final status = await api.status(_target);
        expect(status.online, isFalse);
        expect(status.hasMac, isTrue);
        expect(status.availability, WakeAvailability.ready);
        expect(status.agents.single.name, 'Agent B');
        expect(status.preferredAgentId, 'agent-b');
        // WakeStatus exposes no target MAC/IP fields.
        expect(status.toString(), isNot(contains('02:11:22:33:44:55')));
        expect(status.toString(), isNot(contains('192.0.2.20')));
      } finally {
        api.close();
      }
    },
  );
}
