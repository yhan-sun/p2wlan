import 'dart:async';
import 'dart:io';

import '../api/diagnostics_api.dart';
import '../daemon/daemon_controller.dart';
import '../daemon/diagnostics_auth.dart';
import '../daemon/windows_process.dart';
import '../models/diagnostics_models.dart';
import 'parallel_rooms.dart';
import 'room_api.dart';

class DesktopRoomRuntime implements RoomRuntime, RoomControlStatus {
  DesktopRoomRuntime(
    this.plan, {
    DiagnosticsApi? diagnosticsApi,
    DaemonController? daemonController,
    this._hasCredentials,
    this._checkRoutes,
    this.controlApiFactory,
  }) {
    _api =
        diagnosticsApi ??
        DiagnosticsApi(
          authTokenReader: () => readRoomDiagnosticsAuthToken(plan.profileId),
        );
    _daemon =
        daemonController ??
        DaemonController(diagnosticsApi: _api, roomInstanceId: plan.profileId);
  }

  final RoomApi Function()? controlApiFactory;
  final ParallelRoomPlan plan;
  late final DiagnosticsApi _api;
  late final DaemonController _daemon;
  final Future<bool> Function()? _hasCredentials;
  final Future<String?> Function(String)? _checkRoutes;

  Future<bool> _credentialsExist() async => _hasCredentials != null
      ? await _hasCredentials()
      : await readRoomDiagnosticsAuthToken(plan.profileId) != null;

  @override
  Future<bool> exists() async {
    // The diagnostics endpoint is authoritative about the running daemon: it
    // reports its own process id, and that report is readable without
    // elevated rights.  A process-table scan is only the fallback, because
    // reading the command line of a daemon started by an elevated task fails
    // for a non-elevated GUI, which made every room look unavailable.
    final reported = await _runtimeFromDiagnostics();
    if (reported != null) return reported;
    return _daemon.hasRoomRuntime();
  }

  /// Whether a daemon for this room is alive according to the diagnostics
  /// endpoint.  Returns null when the endpoint cannot answer or does not
  /// report a process id, so the caller can fall back to a process scan.
  ///
  /// Only an explicit answer is returned as a verdict: a reported process id
  /// that no longer exists, or that belongs to a different image, means the
  /// room runtime is gone. A missing id or an inaccessible process is
  /// "unknown", never "not running" — otherwise a room whose daemon simply
  /// omits its pid would be treated as stopped and never cleaned up.
  Future<bool?> _runtimeFromDiagnostics() async {
    final url = plan.settings.diagnosticsUrl;
    if (url.isEmpty) return null;
    try {
      final snapshot = await _api.fetchStatus(url);
      final pid = snapshot.processId;
      if (pid == null) return null;
      if (Platform.isWindows) {
        final probe = queryWindowsProcess(pid);
        if (probe.state == WindowsProcessState.exited) return false;
        if (probe.state == WindowsProcessState.unavailable) return null;
        final name = probe.processName;
        if (name == null ||
            name.toLowerCase() != '${DaemonController.daemonBinaryName}.exe') {
          return false;
        }
      }
      return true;
    } catch (_) {
      return null;
    }
  }

  @override
  Future<DaemonCommandResult> start() async {
    if (await _api.fetchHealth(plan.settings.diagnosticsUrl) &&
        !await _credentialsExist()) {
      return const DaemonCommandResult(
        ok: false,
        message: '房间诊断端口被其他进程占用，未停止任何进程。',
      );
    }
    if (await _credentialsExist() || await exists()) {
      try {
        final snapshot = await _api.fetchStatus(plan.settings.diagnosticsUrl);
        if (snapshot.networkId != plan.room.id) {
          return const DaemonCommandResult(
            ok: false,
            message: '房间诊断实例身份不匹配，未修改现有连接',
          );
        }
      } catch (_) {
        // stop() also verifies the per-profile PID and exact process arguments.
      }
      final stopped = await _daemon.stop(plan.settings.diagnosticsUrl);
      if (!stopped.ok) {
        return DaemonCommandResult(
          ok: false,
          message: '此房间的旧连接未能退出：${stopped.message}',
        );
      }
    }
    final conflict = _checkRoutes != null
        ? await _checkRoutes(plan.room.cidr)
        : await _daemon.roomRouteConflict(plan.room.cidr);
    if (conflict != null) {
      return DaemonCommandResult(ok: false, message: conflict);
    }
    await _requestAccess(resume: !plan.automatic);
    final result = await _daemon.start(plan.settings);
    // A first registration can create a pending approval before it has an IP.
    // Surface that decision instead of the generic daemon startup timeout.
    if (!result.ok) await _requestAccess(resume: false);
    return result;
  }

  @override
  Future<DaemonCommandResult> stop() =>
      _daemon.stop(plan.settings.diagnosticsUrl);

  static const _routeVerifyInterval = Duration(seconds: 30);
  DateTime? _lastRouteVerifiedAt;
  Future<void>? _routeVerifyInFlight;
  final List<Map<String, Object?>> _routeVerificationLog = [];

  /// Bounded, structured route-verification observations for diagnostics.
  /// Each entry records scope, url, outcome, reason code, elapsed and state.
  List<Map<String, Object?>> get routeVerificationLog =>
      List.unmodifiable(_routeVerificationLog);

  void _recordRouteVerification({
    required String url,
    required Duration elapsed,
    required String outcome,
    required String state,
    String? reasonCode,
    String? errorType,
  }) {
    final entry = <String, Object?>{
      'scope': 'room',
      'url': url,
      'outcome': outcome,
      'reason_code': reasonCode,
      'error_type': errorType,
      'elapsed_ms': elapsed.inMilliseconds,
      'state': state,
      'at': DateTime.now().toIso8601String(),
    };
    if (_routeVerificationLog.length >= 16) _routeVerificationLog.removeAt(0);
    _routeVerificationLog.add(entry);
    _persistRouteVerification(entry);
  }

  /// Append one route-verification observation to the on-disk client log so a
  /// field report can be reconstructed after the fact. A GUI build has no
  /// console, so `stderr` alone would discard the diagnostic trail.
  ///
  /// The write is best-effort: a logging failure must never change the room
  /// state machine.
  void _persistRouteVerification(Map<String, Object?> entry) {
    try {
      final localAppData = Platform.environment['LOCALAPPDATA'];
      if (localAppData == null || localAppData.isEmpty) return;
      final directory = Directory('$localAppData\\p2wlan\\logs');
      if (!directory.existsSync()) directory.createSync(recursive: true);
      final parts = entry.entries.map((e) => '${e.key}=${e.value}').join(' ');
      File('${directory.path}\\p2wlan-client-route.log')
          .writeAsStringSync('$parts\n', mode: FileMode.append, flush: true);
    } catch (_) {
      // Diagnostics must never break the room refresh path.
    }
  }

  String _routeReasonCode(Object error) => switch (error) {
    TimeoutException() => 'route_verify_timeout',
    SocketException() => 'route_verify_connection_failed',
    DiagnosticsApiException() => error.reasonCode ?? 'route_verify_api_error',
    _ => 'route_verify_unexpected_error',
  };

  /// Best-effort, throttled route check. `/status` (fast) is the authoritative
  /// room liveness signal; a slow or unreadable route probe is an observation
  /// failure and must not hide a live room. Only an explicit `missing` or
  /// `conflict` route state represents a real routing fault.
  Future<void> _verifyRoutesBestEffort(String url) async {
    final last = _lastRouteVerifiedAt;
    if (last != null &&
        DateTime.now().difference(last) < _routeVerifyInterval) {
      return;
    }
    final inFlight = _routeVerifyInFlight;
    if (inFlight != null) {
      await inFlight;
      return;
    }
    final completer = Completer<void>();
    _routeVerifyInFlight = completer.future;
    final started = DateTime.now();
    try {
      final routes = await _api.verifyRoutes(url);
      final states = routes.entries
          .map((entry) => entry.state.toLowerCase())
          .toList();
      final hardFault = states.any(
        (state) => state == 'missing' || state == 'conflict',
      );
      final degraded = !routes.healthy && !hardFault;
      _recordRouteVerification(
        url: url,
        elapsed: DateTime.now().difference(started),
        outcome: hardFault
            ? 'route_fault'
            : degraded
            ? 'degraded'
            : 'healthy',
        state: states.isEmpty ? 'unknown' : states.join(','),
        reasonCode: hardFault
            ? 'route_missing_or_conflict'
            : degraded
            ? 'route_unknown'
            : null,
      );
      if (hardFault) {
        throw const RoomException('房间路由未通过校验');
      }
    } catch (error) {
      if (error is RoomException) rethrow;
      _recordRouteVerification(
        url: url,
        elapsed: DateTime.now().difference(started),
        outcome: 'probe_failed',
        state: 'unknown',
        reasonCode: _routeReasonCode(error),
        errorType: error.runtimeType.toString(),
      );
      // Unknown / timeout is a degraded observation: keep the live snapshot.
    } finally {
      _lastRouteVerifiedAt = DateTime.now();
      _routeVerifyInFlight = null;
      completer.complete();
    }
  }

  @override
  Future<DiagnosticsSnapshot> status() async {
    await _checkRemoteAccess();
    final snapshot = await _api.fetchStatus(plan.settings.diagnosticsUrl);
    if (snapshot.networkId != plan.room.id ||
        !validRoomIp(snapshot.virtualIp, plan.room.cidr)) {
      throw const RoomException('房间运行时身份或地址不匹配');
    }
    await _verifyRoutesBestEffort(plan.settings.diagnosticsUrl);
    return snapshot;
  }

  DateTime? _lastAccessCheck;
  Map<String, String>? _cachedIdentity;
  RoomApi? _ownedControlApi;
  String? _controlWarning;
  @override
  String? get controlWarning => _controlWarning;

  Future<Map<String, String>?> _resolveIdentity() async {
    final cached = _cachedIdentity;
    if (cached != null) return cached;
    final resolved = await _daemon.roomDeviceIdentity(plan.settings);
    if (resolved != null) _cachedIdentity = resolved;
    return resolved;
  }

  RoomApi _controlApi({Duration requestTimeout = const Duration(seconds: 8)}) {
    final factory = controlApiFactory;
    if (factory != null) return factory();
    return _ownedControlApi ??= RoomApi(
      server: plan.settings.controlServer,
      token: plan.settings.authToken,
      requestTimeout: requestTimeout,
    );
  }

  Future<void> _requestAccess({required bool resume}) async {
    if (!plan.room.deviceControls) return;
    final identity = await _resolveIdentity();
    if (identity == null) return;
    final transientApi = controlApiFactory != null;
    final api = _controlApi();
    try {
      await api.request(
        'POST',
        [plan.room.id, 'device-access'],
        {
          'public_key': identity['public_key'],
          'device_name': identity['device_name'],
          'platform': identity['platform'],
          'resume': resume,
        },
      );
    } on RoomException catch (error) {
      if (const [
        'room_device_paused',
        'room_device_blocked',
        'room_device_pending',
        'room_access',
      ].contains(error.code)) {
        throw RoomConnectionStopped(error.message);
      }
      rethrow;
    } finally {
      if (transientApi) api.close();
    }
  }

  Future<void> _checkRemoteAccess() async {
    if (!plan.room.deviceControls) return;
    final now = DateTime.now();
    if (_lastAccessCheck != null &&
        now.difference(_lastAccessCheck!) < const Duration(seconds: 5)) {
      return;
    }
    _lastAccessCheck = now;
    final transientApi = controlApiFactory != null;
    RoomApi? api;
    try {
      final identity = await _resolveIdentity();
      if (identity == null) {
        _controlWarning = '无法读取本机设备身份；房间访问仍由本地服务校验。';
        return;
      }
      api = _controlApi(requestTimeout: const Duration(seconds: 2));
      final roster = await api.roster(plan.room.id);
      for (final access in roster.deviceAccess) {
        if (access['public_key'] != identity['public_key']) continue;
        if (access['state'] != 'allowed') {
          throw RoomConnectionStopped(switch (access['state']) {
            'blocked' => '本机已被禁止连接此房间',
            'pending' => '本机正在等待房主审批',
            _ => '本机已被远程断开，请手动重新连接',
          });
        }
      }
      _controlWarning = null;
    } on RoomConnectionStopped {
      rethrow;
    } on RoomException catch (error) {
      if (error.code == 'room_access') {
        throw const RoomConnectionStopped('该账号已退出或被移出房间，本机连接已停止');
      }
      _controlWarning = error.code == 'auth_expired'
          ? '登录已过期，暂时无法管理房间，请重新登录。'
          : '暂时无法从控制服务器同步房间权限；本地连接状态独立检查，授权过期后会暂停通信。';
    } catch (_) {
      _controlWarning = '暂时无法从控制服务器同步房间权限；本地连接状态独立检查，授权过期后会暂停通信。';
    } finally {
      if (transientApi) api?.close();
    }
  }

  @override
  void close() {
    _ownedControlApi?.close();
    _ownedControlApi = null;
    _api.close();
  }
}
