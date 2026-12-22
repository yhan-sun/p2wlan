import 'package:flutter_test/flutter_test.dart';
import 'package:p2wlan_flutter_client/core/capabilities/permission_preflight.dart';
import 'package:p2wlan_flutter_client/core/capabilities/windows_permission_diagnostics.dart';
import 'package:p2wlan_flutter_client/core/models/diagnostics_models.dart';

const preflight = PermissionPreflight(
  platform: 'Windows',
  state: PermissionPreflightState.elevationRequired,
  canCreateTun: null,
  canModifyRoutes: null,
  elevationSupported: true,
  reasonCode: 'elevation_required',
  message: '',
  checks: [
    PermissionCheck(
      label: 'Administrator',
      code: 'admin',
      status: 'warn',
      detail: '',
    ),
    PermissionCheck(
      label: 'Wintun',
      code: 'wintun',
      status: 'pass',
      detail: '',
    ),
  ],
);

DiagnosticsSnapshot runtime({
  Object? proof = true,
  int? processId = 2404,
  bool running = true,
  bool finished = false,
  bool stale = false,
  String status = 'healthy',
  String phase = 'discovering_peers',
}) => DiagnosticsSnapshot.fromJson({
  'process_id': processId,
  'windows_network_permissions_verified': proof,
  'peer_snapshot_stale': stale,
  'ready_phase': phase,
  'health': {
    'status': status,
    'critical_tasks': [
      {
        'name': 'dataplane',
        'critical': true,
        'running': running,
        'finished': finished,
      },
    ],
  },
});

void main() {
  PermissionPreflight? read(
    DiagnosticsSnapshot? current, {
    bool reachable = true,
    bool busy = false,
    PermissionPreflight? local = preflight,
  }) => windowsDiagnosticPermission(
    preflight: local,
    current: current,
    daemonReachable: reachable,
    daemonBusy: busy,
  );

  test(
    'fresh daemon proof supersedes unelevated GUI without requiring peers',
    () {
      final permissions = read(runtime())!;
      expect(permissions.satisfied, isTrue);
      expect(permissions.canCreateTun, isTrue);
      expect(permissions.canModifyRoutes, isTrue);
      expect(permissions.bad, isFalse);
      expect(permissions.warn, isFalse);
      expect(
        permissions.checks.every((check) => check.status == 'pass'),
        isTrue,
      );
      expect(read(runtime(status: 'degraded'))!.satisfied, isTrue);
      expect(read(runtime(), local: null)!.satisfied, isTrue);
    },
  );
  test('legacy or malformed proof never becomes a permission failure', () {
    for (final proof in [null, false, 'true', 1]) {
      final permissions = read(runtime(proof: proof))!;
      expect(permissions.reasonCode, 'windows_runtime_unverified');
      expect(permissions.canCreateTun, isNull);
      expect(permissions.canModifyRoutes, isNull);
      expect(permissions.bad, isFalse);
    }
  });
  test(
    'stale or retired runtime, stopped task and shutdown cannot grant proof',
    () {
      for (final current in [
        null,
        runtime(stale: true),
        runtime(processId: null),
        runtime(running: false),
        runtime(finished: true),
        runtime(status: 'unhealthy'),
        runtime(status: 'shutting_down'),
        runtime(phase: 'stopping'),
      ]) {
        expect(read(current)!.canCreateTun, isNull);
        expect(read(current)!.canModifyRoutes, isNull);
      }
      expect(read(runtime(), busy: true)!.satisfied, isFalse);
      expect(read(runtime(), reachable: false)!.satisfied, isFalse);
    },
  );
  test(
    'cold launch is pending; actual prerequisite failure remains visible',
    () {
      final stopped = read(null, reachable: false)!;
      expect(stopped.reasonCode, 'windows_runtime_waiting');
      expect(stopped.bad, isFalse);
      expect(stopped.canCreateTun, isNull);
      const missing = PermissionPreflight(
        platform: 'Windows',
        state: PermissionPreflightState.failed,
        canCreateTun: false,
        canModifyRoutes: false,
        elevationSupported: true,
        reasonCode: 'wintun_missing',
        message: '',
        checks: [],
      );
      expect(read(null, reachable: false, local: missing), same(missing));
      expect(read(runtime(), local: missing)!.satisfied, isTrue);
      expect(read(null, reachable: false, local: null), isNull);
    },
  );
}
