import '../models/diagnostics_models.dart';
import 'permission_preflight.dart';

/// Diagnostics describes the daemon, not the unelevated GUI. Startup proof
/// must come from the same current /status response, never from a cached local
/// preflight, a successful UAC click, a virtual IP, or /health alone.
///
/// The caller passes only a fresh snapshot accepted by StatusStore's runtime
/// and session fences. An older daemon or unavailable proof stays unverified;
/// route-health diagnostics remain independent.
PermissionPreflight? windowsDiagnosticPermission({
  required PermissionPreflight? preflight,
  required DiagnosticsSnapshot? current,
  required bool daemonReachable,
  required bool daemonBusy,
}) {
  if (!daemonBusy &&
      daemonReachable &&
      current != null &&
      (current.processId ?? 0) > 0 &&
      current.hasFreshPeerSnapshot &&
      current.readyPhase != 'stopping' &&
      current.readyPhase != 'error' &&
      current.windowsNetworkPermissionsVerified == true &&
      (current.health.status == 'healthy' ||
          current.health.status == 'degraded') &&
      current.health.criticalTasks.any(
        (task) =>
            task.name == 'dataplane' &&
            task.critical &&
            task.running &&
            !task.finished &&
            task.error == null,
      )) {
    return const PermissionPreflight(
      platform: 'Windows',
      state: PermissionPreflightState.satisfied,
      canCreateTun: true,
      canModifyRoutes: true,
      elevationSupported: true,
      reasonCode: 'windows_runtime_verified',
      message: '',
      checks: [
        PermissionCheck(
          label: 'Daemon administrator',
          code: 'admin',
          status: 'pass',
          detail: '',
        ),
        PermissionCheck(
          label: 'Wintun runtime',
          code: 'wintun',
          status: 'pass',
          detail: '',
        ),
      ],
    );
  }

  // A healthy older runtime without explicit proof, an expired snapshot or
  // an in-progress stop must not imply lack of administrator authorization.
  // Only a stopped daemon may use the GUI's local prerequisite check.
  if (!daemonReachable && !daemonBusy && preflight == null) return null;
  if (!daemonReachable &&
      !daemonBusy &&
      preflight?.reasonCode == 'wintun_missing') {
    return preflight;
  }

  final preparing = !daemonReachable && !daemonBusy;
  return PermissionPreflight(
    platform: 'Windows',
    state: PermissionPreflightState.runtimeVerificationRequired,
    canCreateTun: null,
    canModifyRoutes: null,
    elevationSupported: true,
    reasonCode: preparing
        ? 'windows_runtime_waiting'
        : 'windows_runtime_unverified',
    message: '',
    checks: [
      const PermissionCheck(
        label: 'Daemon administrator',
        code: 'admin',
        status: 'unknown',
        detail: '',
      ),
      if (preparing &&
          preflight!.checks.any(
            (check) => check.code == 'wintun' && check.status == 'pass',
          ))
        const PermissionCheck(
          label: 'Wintun runtime',
          code: 'wintun',
          status: 'pass',
          detail: '',
        )
      else
        const PermissionCheck(
          label: 'Wintun runtime',
          code: 'wintun',
          status: 'unknown',
          detail: '',
        ),
    ],
  );
}
