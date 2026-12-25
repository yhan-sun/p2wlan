import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:p2wlan_flutter_client/app/app_strings.dart';
import 'package:p2wlan_flutter_client/core/models/diagnostics_models.dart';
import 'package:p2wlan_flutter_client/features/diagnostics/diagnostics_model.dart';

void main() {
  final strings = AppStrings.fromCode('en');

  Future<DiagnosticsSnapshot> loadFixture() async {
    final raw = await File('test/fixtures/status_connected.json')
        .readAsString();
    return DiagnosticsSnapshot.fromJson(
      jsonDecode(raw) as Map<String, dynamic>,
    );
  }

  DiagnosticsSnapshot mutate(
    DiagnosticsSnapshot snapshot,
    Map<String, dynamic> Function(Map<String, dynamic> raw) mutate,
  ) {
    final raw = jsonDecode(jsonEncode(snapshot.raw)) as Map<String, dynamic>;
    return DiagnosticsSnapshot.fromJson(mutate(raw));
  }

  Map<String, dynamic> clearPeerErrors(Map<String, dynamic> raw) {
    for (final peer in raw['peers'] as List<dynamic>) {
      (peer as Map<String, dynamic>)['direct']['last_error'] = null;
    }
    return raw;
  }

  DiagnosticsModel build({
    bool healthReachable = true,
    bool statusReachable = true,
    bool snapshotStale = false,
    DiagnosticsSnapshot? snapshot,
  }) {
    return buildDiagnosticsModel(
      strings: strings,
      healthReachable: healthReachable,
      statusReachable: statusReachable,
      snapshotStale: snapshotStale,
      snapshot: snapshot,
    );
  }

  group('diagnostic quality uses fresh verified evidence', () {
    test(
      'online peers probing without warnings are not a healthy path',
      () async {
        final snapshot = mutate(await loadFixture(), (raw) {
          final first = raw['peers'][0];
          first['state'] = 'connecting';
          first['active_path'] = null;
          first['current_path_selection'] = null;
          first['direct']['latency_ms'] = 1;
          raw['peers'] = [first];
          return clearPeerErrors(raw);
        });
        final model = build(snapshot: snapshot);
        expect(model.overall, DiagnosticOverall.probing);
        expect(model.links!.online, 1);
        expect(model.links!.confirmed, 0);
        expect(model.links!.samples, 0);
        expect(model.checks.last.severity, DiagnosticSeverity.neutral);
        expect(model.checks.last.value, strings.homeConfirmedLinksRatio(0, 1));
      },
    );
    test(
      'offline is neutral and not a measured zero or healthy connection',
      () async {
        final snapshot = mutate(await loadFixture(), (raw) {
          for (final peer in raw['peers'] as List) {
            peer['online'] = false;
          }
          return clearPeerErrors(raw);
        });
        final model = build(snapshot: snapshot);
        expect(model.overall, DiagnosticOverall.idle);
        expect(model.links!.medianRtt, isNull);
        expect(model.checks.last.value, strings.noOnlineDevices);
      },
    );
    test(
      'stale and missing peer evidence never produce live samples',
      () async {
        final snapshot = mutate(await loadFixture(), clearPeerErrors);
        final model = build(snapshot: snapshot);
        expect(model.links!.confirmed, 2);
        expect(model.links!.medianRtt, 33.5);
        expect(model.links!.medianJitter, isNull);
        expect(build(snapshot: snapshot, snapshotStale: true).links, isNull);
        expect(build(snapshot: snapshot, statusReachable: false).links, isNull);
        expect(build(snapshot: snapshot, healthReachable: false).links, isNull);
        final missing = mutate(snapshot, (raw) {
          raw.remove('peers');
          return raw;
        });
        expect(build(snapshot: missing).links, isNull);
        final expired = mutate(snapshot, (raw) {
          raw['peers'][0]['direct']['last_success_age_ms'] = 120000;
          raw['peers'][0]['direct']['jitter_ms'] = 1;
          raw['peers'][1]['relay']['jitter_ms'] = 8;
          return raw;
        });
        final fresh = build(snapshot: expired).links!;
        expect(fresh.medianRtt, 43);
        expect(fresh.samples, 1);
        expect(fresh.medianJitter, 8);
      },
    );
  });

  group('buildDiagnosticsModel — overall state', () {
    test('healthy when nothing needs attention', () async {
      final snapshot = mutate(
        await loadFixture(),
        (raw) => clearPeerErrors(raw),
      );
      final model = build(snapshot: snapshot);
      expect(model.overall, DiagnosticOverall.healthy);
      expect(model.issues, isEmpty);
      expect(model.checks, hasLength(3));
    });

    test('stale when snapshot is old and no worse issue exists', () async {
      final snapshot = mutate(
        await loadFixture(),
        (raw) => clearPeerErrors(raw),
      );
      final model = build(snapshot: snapshot, snapshotStale: true);
      expect(model.overall, DiagnosticOverall.stale);
      expect(model.issues.single.kind, DiagnosticIssueKind.stale);
    });

    test('service unavailable when health and snapshot are gone', () async {
      final model = build(healthReachable: false, snapshot: null);
      expect(model.overall, DiagnosticOverall.unavailable);
      expect(model.issues.single.kind, DiagnosticIssueKind.serviceUnavailable);
    });

    for (final mismatch in [false, true]) {
      test(
        'incomplete catalog is cached (revision mismatch: $mismatch)',
        () async {
          final snapshot = mutate(await loadFixture(), (raw) {
            clearPeerErrors(raw);
            raw['revision'] = 8;
            raw['captured_revision'] = mismatch ? 7 : 8;
            raw['peer_snapshot_stale'] = !mismatch;
            return raw;
          });
          final model = build(snapshot: snapshot);
          expect(model.overall, DiagnosticOverall.stale);
          expect(model.issues.single.kind, DiagnosticIssueKind.stale);
          expect(
            model.checks.map((check) => check.severity),
            everyElement(DiagnosticSeverity.neutral),
          );
          expect(
            model.checks.map((check) => check.value),
            everyElement(startsWith('Last reported: ')),
          );
        },
      );
    }

    test('status unavailable when health reachable but no snapshot', () async {
      final model = build(healthReachable: true, snapshot: null);
      expect(model.overall, DiagnosticOverall.attention);
      expect(model.issues.single.kind, DiagnosticIssueKind.statusUnavailable);
    });

    test('bad issue outranks staleness', () async {
      final snapshot = mutate(await loadFixture(), (raw) {
        raw['health']['reauth_required'] = true;
        return raw;
      });
      final model = build(snapshot: snapshot, snapshotStale: true);
      // The stale hero must never win over a real bad issue: attention wins,
      // even though the stale warning stays in the issues list.
      expect(model.overall, DiagnosticOverall.attention);
      expect(
        model.issues.map((i) => i.kind),
        contains(DiagnosticIssueKind.reauthRequired),
      );
    });
  });

  group('buildDiagnosticsModel — issue kinds', () {
    test('control disconnected maps to a plain explanation kind', () async {
      final snapshot = mutate(await loadFixture(), (raw) {
        raw['health']['control_connected'] = false;
        return raw;
      });
      final model = build(snapshot: snapshot);
      expect(
        model.issues.map((i) => i.kind),
        contains(DiagnosticIssueKind.controlDisconnected),
      );
    });

    test('reauth maps to reauthRequired', () async {
      final snapshot = mutate(await loadFixture(), (raw) {
        raw['health']['reauth_required'] = true;
        return raw;
      });
      final model = build(snapshot: snapshot);
      expect(
        model.issues.map((i) => i.kind),
        contains(DiagnosticIssueKind.reauthRequired),
      );
    });

    test('degraded service status maps to serviceHealth', () async {
      final snapshot = mutate(await loadFixture(), (raw) {
        raw['health']['status'] = 'degraded';
        return raw;
      });
      final model = build(snapshot: snapshot);
      expect(
        model.issues.map((i) => i.kind),
        contains(DiagnosticIssueKind.serviceHealth),
      );
    });

    test(
      'failing critical task maps to criticalTask and is redacted',
      () async {
        final snapshot = mutate(await loadFixture(), (raw) {
          (raw['health']['critical_tasks'] as List<dynamic>)[0]['error'] =
              'SocketException: token=SUPER_SECRET';
          return raw;
        });
        final model = build(snapshot: snapshot);
        final task = model.issues.firstWhere(
          (i) => i.kind == DiagnosticIssueKind.criticalTask,
        );
        expect(task.technicalDetail, isNotNull);
        expect(task.technicalDetail, isNot(contains('SUPER_SECRET')));
        expect(task.technicalDetail, contains('<redacted>'));
      },
    );

    test('relay error maps to relay with redacted technical detail', () async {
      final snapshot = mutate(await loadFixture(), (raw) {
        raw['relay_connected'] = false;
        (raw['relay_selection'] as Map<String, dynamic>)['last_error'] =
            'relay down: ticket=SUPER_SECRET';
        return raw;
      });
      final model = build(snapshot: snapshot);
      final relay = model.issues.firstWhere(
        (i) => i.kind == DiagnosticIssueKind.relay,
      );
      expect(relay.technicalDetail, isNotNull);
      expect(relay.technicalDetail, isNot(contains('SUPER_SECRET')));
    });

    test('peer path warning maps to peerPath', () async {
      final snapshot = mutate(await loadFixture(), (raw) {
        (raw['peers'] as List<dynamic>)[0]['direct']['last_error'] = 'stale';
        return raw;
      });
      final model = build(snapshot: snapshot);
      expect(
        model.issues.map((i) => i.kind),
        contains(DiagnosticIssueKind.peerPath),
      );
    });
  });

  group('path truthfulness without hiding real faults', () {
    test(
      'fixture with only historical direct fallback note is healthy',
      () async {
        final snapshot = await loadFixture();
        final model = build(snapshot: snapshot);
        expect(model.overall, DiagnosticOverall.healthy);
        expect(model.issues, isEmpty);
        expect(model.links!.confirmed, 2);
      },
    );

    test(
      'historical relay selection error is ignored while relay is connected',
      () async {
        final snapshot = mutate(await loadFixture(), (raw) {
          raw['relay_connected'] = true;
          (raw['relay_selection'] as Map<String, dynamic>)['last_error'] =
              'relay down: ticket=SUPER_SECRET';
          return raw;
        });
        final model = build(snapshot: snapshot);
        expect(
          model.issues.where((i) => i.kind == DiagnosticIssueKind.relay),
          isEmpty,
        );
      },
    );

    test(
      'disconnected relay certificate refusal is a safe current issue',
      () async {
        final snapshot = mutate(await loadFixture(), (raw) {
          raw['relay_connected'] = false;
          final selection = raw['relay_selection'] as Map<String, dynamic>;
          selection['last_error'] = 'relay 203.0.113.10:443 TLS certificate rejected: token=SUPER_SECRET -----BEGIN PRIVATE KEY-----SECRETKEY-----END PRIVATE KEY-----';
          selection['candidates'] = [
            {
              'region': 'cn-east',
              'endpoint': '203.0.113.10:443',
              'error': 'TLS certificate rejected for relay.example',
              'error_code': 'tls_error',
              'outcome': 'failed',
            },
          ];
          return raw;
        });
        for (final language in AppLanguage.values) {
          final localized = buildDiagnosticsModel(
            strings: AppStrings.fromCode(language.code),
            healthReachable: true,
            statusReachable: true,
            snapshotStale: false,
            snapshot: snapshot,
          );
          final relay = localized.issues.firstWhere(
            (i) => i.kind == DiagnosticIssueKind.relay,
          );
          expect(relay.detail, isNot(contains('SUPER_SECRET')));
          expect(relay.detail, isNot(contains('203.0.113.10')));
          expect(relay.detail, isNot(contains('PRIVATE KEY')));
          expect(relay.technicalDetail, isNot(contains('SUPER_SECRET')));
          expect(relay.technicalDetail, isNot(contains('SECRETKEY')));
          expect(relay.technicalDetail, contains('<redacted>'));
        }
      },
    );

    test(
      'stale snapshot suppresses historical relay and peer path warnings',
      () async {
        final snapshot = mutate(await loadFixture(), (raw) {
          raw['relay_connected'] = false;
          final selection = raw['relay_selection'] as Map<String, dynamic>;
          selection['last_error'] = 'relay candidate rejected';
          final peers = raw['peers'] as List<dynamic>;
          (peers[0]['direct'] as Map<String, dynamic>)['last_error'] =
              'direct channel stale: endpoint unreachable';
          return raw;
        });
        final model = build(snapshot: snapshot, snapshotStale: true);
        expect(model.overall, DiagnosticOverall.stale);
        expect(model.issues.map((i) => i.kind), [DiagnosticIssueKind.stale]);
        expect(model.links, isNull);
      },
    );

    test('recovered direct with only historical error is healthy', () async {
      final snapshot = mutate(await loadFixture(), (raw) {
        final first = raw['peers'][0] as Map<String, dynamic>;
        final direct = first['direct'] as Map<String, dynamic>;
        direct['last_success_age_ms'] = 100;
        direct['last_failure_age_ms'] = 5000;
        direct['consecutive_failures'] = 0;
        direct['last_error'] = 'direct probe timed out';
        direct['last_error_code'] = 'direct_probe_failed';
        return raw;
      });
      final model = build(snapshot: snapshot);
      expect(model.overall, DiagnosticOverall.healthy);
      expect(model.issues, isEmpty);
    });

    test(
      'fallback intent without registered relay is not a usable path',
      () async {
        final snapshot = mutate(await loadFixture(), (raw) {
          raw['relay_connected'] = false;
          raw['relay_servers'] = ['relay.test:443'];
          raw['relay_selection'] = {
            'selected_region': null,
            'selected_endpoint': null,
            'last_error': null,
            'candidates': [
              {
                'region': 'cn-east',
                'endpoint': 'relay.test:443',
                'error': null,
                'error_code': null,
                'outcome': null,
              },
            ],
          };
          raw['peers'] = [
            {
              'node_id': 'fallback-peer',
              'device_name': 'remote-router',
              'virtual_ip': '10.20.0.46',
              'online': true,
              'state': 'fallback_to_relay',
              'active_path': null,
              'active_path_type': null,
              'direct_type': 'unknown',
              'is_relay': false,
              'direct': {'latency_ms': 8},
              'relay': {'latency_ms': 33},
              'current_path_selection': {
                'path': 'relay',
                'reason_code': 'path_direct_not_confirmed',
                'reason': 'direct path unavailable',
                'direct_confirmed': false,
                'relay_hedged': false,
              },
            },
          ];
          return raw;
        });
        final model = build(snapshot: snapshot);
        expect(model.links!.online, 1);
        expect(model.links!.confirmed, 0);
        expect(model.overall, DiagnosticOverall.probing);
        expect(model.issues, isEmpty);
      },
    );

    test(
      'QUIC failure followed by TLS success is connected, not a relay fault',
      () async {
        final snapshot = mutate(await loadFixture(), (raw) {
          raw['relay_connected'] = true;
          raw['relay_selection'] = {
            'selected_region': 'cn-east',
            'selected_endpoint': '203.0.113.10:18081',
            'selected_connect_latency_ms': 42,
            'last_error': null,
            'candidates': [
              {
                'region': 'cn-east',
                'endpoint': '203.0.113.10:18081',
                'connect_latency_ms': 42,
                'error': null,
                'error_code': null,
                'outcome': 'success',
              },
            ],
          };
          return raw;
        });
        final model = build(snapshot: snapshot);
        expect(model.overall, DiagnosticOverall.healthy);
        expect(model.issues, isEmpty);
      },
    );
  });

  group('issue ordering', () {
    test('issues never include a healthy placeholder', () async {
      final snapshot = mutate(
        await loadFixture(),
        (raw) => clearPeerErrors(raw),
      );
      final model = build(snapshot: snapshot);
      expect(model.issues, isEmpty);
    });
  });
}
