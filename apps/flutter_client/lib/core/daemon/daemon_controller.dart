import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter/services.dart';

import '../api/diagnostics_api.dart';
import '../build_info.dart';
import '../capabilities/permission_preflight.dart';
import '../models/diagnostics_models.dart';
import '../platform/native_platform.dart';
import '../platform/windows_identity.dart';
import '../security/redactor.dart';
import 'diagnostics_auth.dart';
import 'runtime_identity.dart';
import 'windows_process.dart';
import '../rooms/room_api.dart';
import '../rooms/room_profiles.dart';
import '../rooms/route_inventory.dart';

part 'daemon_controller/process_control.dart';
part 'daemon_controller/elevation.dart';
part 'daemon_controller/diagnostics_paths.dart';
part 'daemon_controller/launch_token.dart';
part 'daemon_controller/runtime_permissions.dart';
part 'daemon_controller/pids.dart';
part 'daemon_controller/android_vpn.dart';
part 'daemon_controller/harmony_vpn.dart';
part 'daemon_controller/startup_trace.dart';
part 'daemon_controller/room_routes.dart';

/// Injectable Android platform boundary. Production uses the
/// [MethodChannelAndroidVpnTransport]; tests can provide a fake without
/// opening a global MethodChannel or requiring an Android device.
abstract interface class AndroidVpnTransport {
  Future<bool> prepareVpn();
  Future<bool> start(String requestJson);
  Future<bool> stop();
  Future<AndroidVpnStatus> status();
}

abstract interface class AndroidRoomPreparingTransport {
  Future<String> prepareRoom(String requestJson);
}

abstract interface class AndroidIdleStartingTransport {
  Future<bool> startIfIdle(String requestJson);
}

class AndroidVpnStatus {
  const AndroidVpnStatus({
    required this.serviceRunning,
    required this.nativeRunning,
    required this.nativeReady,
    this.nativeError,
    this.serviceIncarnation,
    this.bridgeIncarnation,
    this.lifecycleGeneration,
    this.permissionState,
    this.lastTransition,
    this.lastResult,
  });

  final bool serviceRunning;
  final bool nativeRunning;
  final bool nativeReady;
  final String? nativeError;
  final int? serviceIncarnation;
  final int? bridgeIncarnation;
  final int? lifecycleGeneration;
  final String? permissionState;
  final String? lastTransition;
  final String? lastResult;
}

class MethodChannelAndroidVpnTransport
    implements
        AndroidVpnTransport,
        AndroidRoomPreparingTransport,
        AndroidIdleStartingTransport {
  const MethodChannelAndroidVpnTransport({
    this.channel = const MethodChannel('p2wlan/android_vpn'),
  });

  final MethodChannel channel;

  @override
  Future<String> prepareRoom(String requestJson) async {
    final response = await channel.invokeMethod<String>('prepareRoom', {
      'requestJson': requestJson,
    });
    if (response == null) throw const RoomException('Android 房间注册无响应');
    return response;
  }

  @override
  Future<bool> prepareVpn() async =>
      await channel.invokeMethod<bool>('prepareVpn') ?? false;

  @override
  Future<bool> start(String requestJson) async =>
      await channel.invokeMethod<bool>('start', {'requestJson': requestJson}) ??
      false;

  @override
  Future<bool> startIfIdle(String requestJson) async =>
      await channel.invokeMethod<bool>('startIfIdle', {
        'requestJson': requestJson,
      }) ??
      false;

  @override
  Future<bool> stop() async =>
      await channel.invokeMethod<bool>('stop') ?? false;

  @override
  Future<AndroidVpnStatus> status() async {
    final value = await channel.invokeMethod<Map<Object?, Object?>>('status');
    if (value == null || value['nativeRunning'] is! bool) {
      throw PlatformException(
        code: 'invalid_vpn_status',
        message: '无法确认 Android VPN 的运行状态',
      );
    }
    int? integer(String key) {
      final raw = value[key];
      return raw is num ? raw.toInt() : null;
    }

    return AndroidVpnStatus(
      serviceRunning: value['serviceRunning'] == true,
      nativeRunning: value['nativeRunning'] == true,
      nativeReady: value['nativeReady'] == true,
      nativeError: value['nativeError']?.toString(),
      serviceIncarnation: integer('serviceIncarnation'),
      bridgeIncarnation: integer('bridgeIncarnation'),
      lifecycleGeneration: integer('lifecycleGeneration'),
      permissionState: value['permissionState']?.toString(),
      lastTransition: value['lastTransition']?.toString(),
      lastResult: value['lastResult']?.toString(),
    );
  }
}

class DaemonCommandResult {
  const DaemonCommandResult({
    required this.ok,
    required this.message,
    this.manualCommand,
    this.failureCode,
    this.graceful = false,
    this.forcedTermination = false,
  });

  final bool ok;
  final String message;
  final String? manualCommand;
  final DaemonStartupFailureCode? failureCode;

  /// Whether the daemon acknowledged a graceful shutdown and exited within
  /// the bounded drain window. A process killed by taskkill/SIGKILL is never
  /// reported as graceful, even when it is no longer running afterwards.
  final bool graceful;

  /// True when the fallback termination path had to use forceful process
  /// termination. This is retained in structured results for CI evidence and
  /// is intentionally independent from [ok]: the UI may still be able to
  /// leave the machine stopped while the lifecycle proof must fail closed.
  final bool forcedTermination;
}

const _startOccupied = DaemonCommandResult(
  ok: false,
  message: 'The primary network is already active or busy.',
);

const _startChanged = DaemonCommandResult(ok: false, message: '启动期间配置已变化，请重试。');

const _personalReadinessUnknown = DaemonCommandResult(
  ok: false,
  message: 'Could not confirm that the personal network is running.',
);

class DaemonController {
  DaemonController({
    required this._diagnosticsApi,
    this.androidVpnTransport = const MethodChannelAndroidVpnTransport(),
    HarmonyVpnTransport? harmonyVpnTransport,
    this.readMacosAdminPassword,
    this.saveMacosAdminPassword,
    this.clearMacosAdminPassword,
    this.roomInstanceId,
  }) : harmonyVpnTransport =
           harmonyVpnTransport ?? MethodChannelHarmonyVpnTransport() {
    if (roomInstanceId != null &&
        !RegExp(r'^[a-f0-9]{64}$').hasMatch(roomInstanceId!)) {
      throw ArgumentError.value(roomInstanceId, 'roomInstanceId');
    }
  }

  static const daemonBinaryName = 'p2wlan-daemon';
  static const envDaemonBin = 'P2WLAN_DAEMON_BIN';
  static const _readyPoll = Duration(milliseconds: 400);
  static const _macosReadyTimeout = Duration(seconds: 120);
  static const _directReadyTimeout = Duration(seconds: 120);
  // The daemon runtime gives its task graph ten seconds to drain after a
  // shutdown signal. The GUI must allow that full budget plus scheduler
  // margin before it considers the authenticated shutdown failed.
  static const _gracefulShutdownTimeout = Duration(seconds: 12);

  final DiagnosticsApi _diagnosticsApi;
  final String? roomInstanceId;
  int? _authenticatedProcessId;
  int? _launchedProcessId;
  final AndroidVpnTransport androidVpnTransport;
  final HarmonyVpnTransport harmonyVpnTransport;

  /// Returns the additive Android lifecycle identity when running on Android.
  /// Non-Android callers receive null without touching a platform channel.
  Future<AndroidVpnStatus?> androidStatus() async {
    if (!Platform.isAndroid) return null;
    return androidVpnTransport.status();
  }

  /// These callbacks are supplied by [SettingsStore] for the normal app
  /// path. Keeping them as callbacks also lets the PID cleanup path reuse the
  /// same config-file credential without reading Keychain or another broker.
  final String? Function()? readMacosAdminPassword;
  final Future<void> Function(String password)? saveMacosAdminPassword;
  final Future<void> Function()? clearMacosAdminPassword;

  DateTime? _lastLaunchExitProbeAt;
  bool? _lastLaunchExitProbeResult;
  DaemonBuildInfo? _lastDaemonBuildInfo;
  WindowsStartupTrace? _startupTrace;

  List<String> get lastStartupTrace => _startupTrace?.entries ?? const [];

  ClientBuildInfo get clientBuildInfo => ClientBuildInfo.current;

  /// Read the room installation identity without exposing private credentials.
  Future<Map<String, String>?> roomDeviceIdentity(AppSettings settings) async {
    final directory = Platform.isAndroid
        ? await resolveApplicationSupportDirectory()
        : null;
    final file = directory == null
        ? _defaultConfigPath(settings)
        : networkConfigFile(
            File('${directory.path}/p2wlan-config.json'),
            settings,
          );
    if (!await file.exists()) return null;
    final config = jsonDecode(await file.readAsString()) as Map;
    final network = config['network'] as Map;
    final node = config['node'] as Map;
    if (network['network_id'] != settings.networkId) return null;
    final key = node['public_key'];
    if (key is! String || key.isEmpty) return null;
    return {
      'public_key': key,
      'device_name': settings.deviceName.isEmpty
          ? (node['device_name'] as String? ?? '本机')
          : settings.deviceName,
      'platform': node['platform'] as String? ?? Platform.operatingSystem,
      'node_id': node['node_id'] as String? ?? '',
    };
  }

  /// Recover only a live process belonging to this exact room profile.
  /// Credentials can survive a reboot or forced termination, and diagnostics
  /// can be unavailable while a process still needs to be stopped.
  Future<bool> hasRoomRuntime() async {
    if (roomInstanceId == null) {
      throw StateError('Room runtime discovery requires a room profile');
    }
    final pids = Platform.isWindows
        ? await _findWindowsDaemonPids(requireReliableScan: true)
        : await _findUnixDaemonPids(requireReliableScan: true);
    return pids.isNotEmpty;
  }

  DaemonBuildInfo? get lastDaemonBuildInfo => _lastDaemonBuildInfo;
  String get clientLogPath =>
      '${_defaultLogDir().path}${Platform.pathSeparator}${WindowsStartupTrace.fileName}';
  String get daemonLogPath =>
      '${_defaultLogDir().path}${Platform.pathSeparator}p2wlan-daemon.log';

  Future<DaemonCommandResult> start(
    AppSettings settings, {
    int? vpnSettingsRevision,
  }) => _start(settings, vpnSettingsRevision: vpnSettingsRevision);

  Future<DaemonCommandResult> startIfStopped(
    AppSettings settings, {
    int? vpnSettingsRevision,
    bool interactive = true,
    bool Function()? launchAllowed,
  }) {
    if (isRoomNetwork(settings.networkId.trim())) {
      return Future.value(_startChanged);
    }
    return _start(
      settings,
      vpnSettingsRevision: vpnSettingsRevision,
      preserveRunning: true,
      interactive: interactive,
      launchAllowed: launchAllowed,
    );
  }

  /// Health alone does not prove the requested network won admission.
  Future<DaemonCommandResult?> _verifyPersonalReadiness(
    AppSettings settings, {
    int? expectedPid,
  }) async {
    try {
      final status = await _diagnosticsApi.fetchStatus(settings.diagnosticsUrl);
      final target = settings.networkId.trim();
      if (status.networkId == (target.isEmpty ? defaultNetworkId : target) &&
          (expectedPid == null || status.processId == expectedPid)) {
        return null;
      }
      return _startOccupied;
    } catch (_) {
      return _personalReadinessUnknown;
    }
  }

  Future<DaemonCommandResult> _start(
    AppSettings settings, {
    int? vpnSettingsRevision,
    bool preserveRunning = false,
    bool interactive = true,
    bool Function()? launchAllowed,
  }) async {
    _lastDaemonBuildInfo = null;
    final startupTrace = _startupTrace = _supportsProcessControl
        ? WindowsStartupTrace(
            _defaultLogDir(),
            platform: Platform.operatingSystem,
          )
        : null;
    if (startupTrace != null) {
      await startupTrace.open();
      await startupTrace.startRequested();
    }
    final connectionError = settings.connectionRequirementError;
    if (connectionError != null) {
      await startupTrace?.failure(
        0,
        DaemonStartupFailureCode.startupConfigInvalid.value,
      );
      return DaemonCommandResult(
        ok: false,
        message: connectionError,
        failureCode: DaemonStartupFailureCode.startupConfigInvalid,
      );
    }
    if (roomInstanceId != null) {
      if (Platform.isAndroid ||
          Platform.isIOS ||
          roomProfileId(settings) != roomInstanceId) {
        await startupTrace?.failure(0, 'RUNTIME_IDENTITY_MISMATCH');
        return const DaemonCommandResult(
          ok: false,
          message: '房间运行时身份或平台不匹配，已拒绝启动。',
        );
      }
    }
    if (Platform.isAndroid) {
      return _startAndroidVpn(
        settings,
        preserveRunning: preserveRunning,
        interactive: interactive,
        launchAllowed: launchAllowed,
      );
    }
    if (Platform.operatingSystem == 'ohos') {
      if (preserveRunning) {
        return const DaemonCommandResult(
          ok: false,
          message: 'This platform does not support non-replacing VPN startup.',
        );
      }
      return _startHarmonyVpn(settings, vpnSettingsRevision);
    }
    if (preserveRunning) {
      if (await _primaryRuntimeMayExist(settings.diagnosticsUrl)) {
        await startupTrace?.detail(
          'start deferred: existing primary runtime may exist',
        );
        await startupTrace?.failure(0, 'RUNTIME_OCCUPIED');
        return _startOccupied;
      }
      if (launchAllowed?.call() == false) {
        await startupTrace?.detail(
          'start aborted: launch superseded before binary probe',
        );
        await startupTrace?.failure(0, 'LAUNCH_SUPERSEDED');
        return _startChanged;
      }
    }
    if (startupTrace != null) {
      try {
        final preflight = await runPermissionPreflight();
        await startupTrace.detail(
          'permission preflight state=${preflight.state.name} '
          'reason=${preflight.reasonCode} '
          'can_create_tun=${preflight.canCreateTunLabel} '
          'can_modify_routes=${preflight.canModifyRoutesLabel}',
        );
      } catch (_) {
        await startupTrace.detail('permission preflight unavailable');
      }
    }
    if (!_supportsProcessControl) {
      return const DaemonCommandResult(
        ok: false,
        message:
            'This platform does not support local daemon process control yet.',
      );
    }

    await startupTrace?.stageStart(1, 'resolve_daemon');
    final binary = await _resolveDaemonBinary();
    if (binary == null) {
      return _startupFailure(
        startupTrace,
        stage: 1,
        code: DaemonStartupFailureCode.daemonBinaryLoadFailed,
        message: 'Could not find p2wlan-daemon. Build it with cargo or set P2WLAN_DAEMON_BIN.',
      );
    }
    await startupTrace?.stageOk(1, 'resolve_daemon');
    await startupTrace?.detail('daemon binary resolved');

    await startupTrace?.stageStart(2, 'binary_probe');
    final windowsProbe = await _probeWindowsDaemonBinary(binary);
    if (windowsProbe.error != null) {
      return _startupFailure(
        startupTrace,
        stage: 2,
        code:
            windowsProbe.failureCode ??
            DaemonStartupFailureCode.daemonBinaryLoadFailed,
        message:
            '[DAEMON_BINARY_LOAD_FAILED] Windows 守护进程无法加载，发布包可能缺少运行库或文件不完整：${windowsProbe.error}',
      );
    }
    _lastDaemonBuildInfo = windowsProbe.identity;
    if (Platform.isWindows && windowsProbe.identity != null) {
      final daemonBuild = windowsProbe.identity!;
      await startupTrace?.detail(
        'daemon build identity app_version=${daemonBuild.appVersion} '
        'git_commit=${daemonBuild.gitCommit} build_id=${daemonBuild.buildId} '
        'dirty=${daemonBuild.dirtyLabel} diff_hash=${daemonBuild.diffHash} '
        'profile=${daemonBuild.profile}',
      );
      final mismatch = clientBuildInfo.mismatchWith(daemonBuild);
      if (mismatch != null) {
        return _startupFailure(
          startupTrace,
          stage: 2,
          code: DaemonStartupFailureCode.clientDaemonBuildMismatch,
          message:
              '[CLIENT_DAEMON_BUILD_MISMATCH] Flutter client 与 daemon build identity 不一致（$mismatch），已阻止 TUN 启动。请使用同一次 clean build 重新打包。',
        );
      }
    }
    await startupTrace?.stageOk(2, 'binary_probe');

    // A stale daemon can keep /health returning 200 after its TUN/dataplane
    // has failed.  Do not treat the liveness endpoint as proof that the
    // instance is reusable: clean up the verified old daemon first, then
    // launch the binary selected above.  This also handles a daemon left by
    // an older Debug/Release app bundle on the same diagnostics port.
    await startupTrace?.stageStart(3, 'stale_daemon_check');
    if (!preserveRunning &&
        await _hasExistingDaemonForStart(settings.diagnosticsUrl)) {
      final stopped = await stop(settings.diagnosticsUrl);
      if (!stopped.ok) {
        return _startupFailure(
          startupTrace,
          stage: 3,
          code: DaemonStartupFailureCode.staleDaemonCleanupFailed,
          message: '检测到旧 p2wlan-daemon，但启动新实例前无法停止它：${stopped.message}',
        );
      }
    }
    await startupTrace?.stageOk(3, 'stale_daemon_check');

    final bind = _diagnosticsBindFromStatusUrl(settings.diagnosticsUrl);
    final configPath = _defaultConfigPath(settings);
    final logDir = _defaultLogDir();
    final logPath = '${logDir.path}${Platform.pathSeparator}p2wlan-daemon.log';
    final pidPath = '${logDir.path}${Platform.pathSeparator}p2wlan-daemon.pid';
    final authToken = settings.authToken.trim();
    final deviceName = settings.deviceName.trim();
    final udpAdvertise = settings.udpAdvertise.trim();
    final relayServers = settings.relayServers.trim();
    final allowRemoteWake = Platform.isWindows
        ? wakeAllowRemoteSetting(settings)
        : null;

    final requiresElevation =
        Platform.isMacOS && !_isRootUser() ||
        Platform.isWindows && !await _isWindowsAdministrator() ||
        Platform.isLinux && !_isRootUser();
    await startupTrace?.detail(
      'permission preflight requires_elevation=$requiresElevation',
    );
    await startupTrace?.stageStart(4, 'current_sid');
    final windowsClientSid = Platform.isWindows
        ? await _windowsCurrentUserSid()
        : null;
    if (Platform.isWindows && windowsClientSid == null) {
      return _startupFailure(
        startupTrace,
        stage: 4,
        code: DaemonStartupFailureCode.tokenAccessFailed,
        message:
            '[TOKEN_ACCESS_FAILED] 无法读取当前 Windows 用户 SID，无法建立安全的跨账户启动 ACL。',
      );
    }
    await startupTrace?.stageOk(4, 'current_sid');
    File? tokenFile;
    // Windows console daemons cannot safely receive a managed token over a
    // detached stdin: depending on the Windows process mode this can create
    // a console window even when the Flutter app itself is GUI-only. Use the
    // same one-shot protected file for both elevated and already-elevated
    // Windows launches. It also makes the two Windows launch paths behave
    // identically, which prevents a second fallback process from being
    // started after UAC succeeds.
    await startupTrace?.stageStart(5, 'runtime_acl');
    String? macosLaunchPassword = settings.macosAdminPassword;
    try {
      if (Platform.isWindows) {
        await protectRuntimeDirectory(logDir);
      } else {
        macosLaunchPassword = await _preparePosixRuntimeDirectories(
          binary: binary,
          config: configPath,
          runtime: logDir,
          allowElevation: requiresElevation,
          password: macosLaunchPassword,
          interactive: interactive,
        );
      }
      await startupTrace?.stageOk(5, 'runtime_acl');
    } catch (error) {
      await _recordWindowsStartupError(
        startupTrace,
        '05 runtime_acl ERROR',
        error,
      );
      return _startupFailure(
        startupTrace,
        stage: 5,
        code: Platform.isWindows
            ? DaemonStartupFailureCode.aclFailure
            : _failureCodeForError(error),
        message: _startFailureMessage(error),
      );
    }

    await startupTrace?.stageStart(6, 'launch_token');
    if (requiresElevation || Platform.isWindows) {
      if (Platform.isWindows) {
        // Stage 05 is the sole owner of the runtime-directory DACL. Rewriting
        // it here can fail independently and used to be misreported as a
        // token-access failure before UAC was even requested.
        await startupTrace?.detail('06a stale_cleanup START');
        try {
          await cleanupStaleLaunchTokenFiles(logDir);
          await startupTrace?.detail('06a stale_cleanup OK');
        } catch (error) {
          return _launchTokenStartupFailure(
            startupTrace,
            substage: 'stale_cleanup',
            error: error,
          );
        }

        await startupTrace?.detail('06b token_write START');
        late final File writtenToken;
        try {
          writtenToken = await writeEphemeralLaunchTokenFile(logDir, authToken);
          tokenFile = writtenToken;
          await startupTrace?.detail('06b token_write OK');
        } catch (error) {
          return _launchTokenStartupFailure(
            startupTrace,
            substage: 'token_write',
            error: error,
          );
        }

        await startupTrace?.detail('06c token_acl START');
        try {
          await protectEphemeralLaunchTokenFile(writtenToken);
          await startupTrace?.detail('06c token_acl OK');
        } catch (error) {
          try {
            await deleteEphemeralLaunchTokenFile(writtenToken);
          } catch (_) {}
          return _launchTokenStartupFailure(
            startupTrace,
            substage: 'token_acl',
            error: error,
          );
        }
        await startupTrace?.stageOk(6, 'launch_token');
      } else {
        try {
          tokenFile = await createEphemeralLaunchTokenFile(logDir, authToken);
          await startupTrace?.stageOk(6, 'launch_token');
        } catch (error) {
          return _launchTokenStartupFailure(
            startupTrace,
            substage: 'token_prepare',
            error: error,
          );
        }
      }
    } else {
      await startupTrace?.stageSkipped(6, 'launch_token');
    }

    final args = [
      '--config',
      configPath.path,
      '--control',
      settings.controlServer,
      '--network',
      settings.networkId.trim().isEmpty
          ? defaultNetworkId
          : settings.networkId.trim(),
      '--diagnostics-bind',
      bind,
      '--log-file',
      logPath,
      if (deviceName.isNotEmpty) ...['--device-name', deviceName],
      if (!isRoomNetwork(settings.networkId) &&
          settings.virtualIp.trim().isNotEmpty) ...[
        '--address',
        settings.virtualIp.trim(),
      ],
      '--interface',
      settings.effectiveTunInterface,
      '--mtu',
      settings.mtu.toString(),
      '--udp-bind',
      settings.udpBind.trim().isEmpty
          ? defaultUdpBind
          : settings.udpBind.trim(),
      if (udpAdvertise.isNotEmpty) ...['--udp-advertise', udpAdvertise],
      if (settings.socketPool.trim().isNotEmpty) ...[
        '--socket-pool',
        settings.socketPool.trim(),
      ],
      if (relayServers.isNotEmpty) ...['--relay', relayServers],
      ...desktopTransportArguments(settings.desktopTransportOverrides),
      if (allowRemoteWake != null) ...[
        '--wake-allow-remote',
        allowRemoteWake.toString(),
      ],
      if (windowsClientSid != null) ...[
        '--diagnostics-client-sid',
        windowsClientSid,
      ],
      if (tokenFile != null) ...[
        '--managed',
        '--token-file',
        tokenFile.path,
      ] else ...[
        '--managed',
        '--token-stdin',
      ],
    ];

    await startupTrace?.stageStart(7, 'log_prepare');
    if (preserveRunning &&
        await _primaryRuntimeMayExist(settings.diagnosticsUrl)) {
      try {
        await deleteEphemeralLaunchTokenFile(tokenFile);
      } catch (_) {}
      return _startOccupied;
    }
    try {
      await configPath.parent.create(recursive: true);
      await logDir.create(recursive: true);
      if (Platform.isWindows) {
        // The daemon may run under the alternate administrator selected in
        // the UAC prompt. The log directory DACL was completed once in stage
        // 05; only the config root needs protection here.
        await protectRuntimeDirectory(configPath.parent);
        if (await configPath.exists()) {
          await _restrictLaunchPath(configPath.path);
        }
      }
      // Runtime ownership is prepared before token creation. Rotate and
      // pre-create logs as the interactive user, including macOS: the root
      // shell must never truncate or follow a replaceable user log path.
      {
        await rotateP2wlanLogFiles(File(logPath));
        // Pre-create and truncate as the interactive user. Elevated launches
        // must append to this file rather than creating an admin-owned file or
        // inheriting stale startup markers.
        try {
          await File(logPath).writeAsString('', flush: true);
        } catch (_) {
          try {
            final logFile = File(logPath);
            if (await logFile.exists()) {
              await logFile.delete();
              await logFile.writeAsString('', flush: true);
            }
          } catch (_) {
            // Best effort; daemon process can append or create on launch.
          }
        }
        if (Platform.isWindows) {
          try {
            await _restrictLaunchPath(logPath);
          } catch (_) {}
        }
      }
      await _clearPidMarkerForStart(pidPath);
      await startupTrace?.stageOk(7, 'log_prepare');
    } catch (error) {
      try {
        await deleteEphemeralLaunchTokenFile(tokenFile);
      } catch (_) {}
      await _recordWindowsStartupError(
        startupTrace,
        '07 log_prepare ERROR',
        error,
      );
      final rawCode = _failureCodeForError(error);
      return _startupFailure(
        startupTrace,
        stage: 7,
        code:
            rawCode == DaemonStartupFailureCode.uacLaunchFailed ||
                rawCode == DaemonStartupFailureCode.administratorLaunchFailed
            ? DaemonStartupFailureCode.aclFailure
            : rawCode,
        message: _startFailureMessage(error),
      );
    }

    final elevatedShell = _buildElevatedShell(binary: binary, args: args);

    int? launchPid;
    await startupTrace?.stageStart(8, 'uac');
    final occupied =
        preserveRunning &&
        await _primaryRuntimeMayExist(settings.diagnosticsUrl);
    if (occupied || launchAllowed?.call() == false) {
      try {
        await deleteEphemeralLaunchTokenFile(tokenFile);
      } catch (_) {}
      return occupied ? _startOccupied : _startChanged;
    }
    try {
      if (requiresElevation && Platform.isMacOS) {
        final launched = await _startMacosElevated(
          elevatedShell,
          password: macosLaunchPassword,
          interactive: interactive,
        );
        launchPid = launched.childPid;
        if (launchPid == null) {
          throw StateError(
            'PID marker was not returned by the macOS launcher.',
          );
        }
        await _writePidMarker(pidPath, launchPid);
      } else if (requiresElevation && Platform.isWindows) {
        launchPid = await _startWindowsElevated(binary: binary, args: args);
        await startupTrace?.stageAccepted(8, 'uac');
      } else if (requiresElevation && Platform.isLinux) {
        launchPid = await _startLinuxElevated(binary: binary, args: args);
        if (launchPid != null) {
          await _writePidMarker(pidPath, launchPid);
        }
        await startupTrace?.stageSkipped(8, 'uac');
      } else {
        final process = await _startDetached(
          binary: binary,
          args: args,
          stdinToken: tokenFile == null ? authToken : null,
        );
        launchPid = process.pid;
        if (Platform.isWindows) {
          await startupTrace?.stageSkipped(8, 'uac');
        } else {
          await _writePidMarker(pidPath, launchPid);
        }
      }
      if (Platform.isWindows && launchPid != null) {
        // Capture the OS-returned PID before verification, including UAC
        // launches. A failed handoff must retain it for verified cleanup.
        _launchedProcessId = launchPid;
        await startupTrace?.childPid(launchPid);
        await _verifyWindowsChildIdentity(launchPid);
        await _writePidMarker(pidPath, launchPid);
      }
    } catch (error) {
      // The launch itself failed: never leave the temporary credential file
      // behind.
      if (error is _MacosElevationException) launchPid ??= error.childPid;
      await _recordWindowsStartupError(startupTrace, 'launch ERROR', error);
      final childFailure = error is _WindowsChildIdentityException
          ? error.failure
          : null;
      // Exit is established by the OS. Existing startup-log classification
      // may refine the explanation (for example Wintun or token access).
      final logFailure =
          childFailure?.code ==
              DaemonStartupFailureCode.daemonExitedDuringStartup
          ? await _startupLogFailure(logPath)
          : null;
      try {
        await _cleanupFailedStartup(launchPid, ownedOnly: preserveRunning);
      } catch (_) {}
      try {
        await deleteEphemeralLaunchTokenFile(tokenFile);
      } catch (_) {}
      return _startupFailure(
        startupTrace,
        stage: childFailure != null ? 10 : (Platform.isWindows ? 8 : 0),
        code:
            logFailure?.code ??
            childFailure?.code ??
            _failureCodeForError(error),
        message:
            logFailure?.message ??
            childFailure?.message ??
            _startFailureMessage(error),
      );
    }

    // Stage 09 records the PID returned by the launch path; stage 10 is the
    // verified Win32 process handoff. Keep both before health polling so the
    // trace proves whether failure happened in process creation or readiness.
    if (Platform.isWindows && launchPid != null) {
      await startupTrace?.daemonAlive();
    }

    // The daemon reads the token synchronously at startup, so once the
    // diagnostics endpoint is up (or the launch has failed/timed out) the
    // temporary credential file is no longer needed. Delete it now so no
    // long-lived plaintext token file persists, and always clean it up on
    // failure/timeout below.
    _lastLaunchExitProbeAt = null;
    _lastLaunchExitProbeResult = null;
    final timeout = Platform.isMacOS ? _macosReadyTimeout : _directReadyTimeout;
    await startupTrace?.stageStart(11, 'health_wait');
    final startup = await _waitForHealth(
      settings.diagnosticsUrl,
      timeout,
      logPath,
      launchPid,
    );
    try {
      await deleteEphemeralLaunchTokenFile(tokenFile);
    } catch (_) {}
    if (!startup.ready) {
      try {
        await _cleanupFailedStartup(launchPid, ownedOnly: preserveRunning);
      } catch (_) {}
      final failure =
          startup.failure ??
          const DaemonStartupFailure(
            DaemonStartupFailureCode.startupTimeout,
            'p2wlan-daemon 未在启动时限内完成诊断端点就绪。',
          );
      await startupTrace?.failure(11, failure.codeValue);
      if (failure.code == DaemonStartupFailureCode.controlAuthFailed) {
        return DaemonCommandResult(
          ok: false,
          message: '登录已过期，请重新登录。${failure.message}',
          failureCode: failure.code,
        );
      }
      return DaemonCommandResult(
        ok: false,
        message: '[${failure.codeValue}] ${failure.message} 请查看日志：$logPath',
        failureCode: failure.code,
      );
    }
    await startupTrace?.stageOk(11, 'health_wait');
    if (preserveRunning) {
      final unconfirmed = await _verifyPersonalReadiness(
        settings,
        expectedPid: launchPid,
      );
      if (unconfirmed != null) return unconfirmed;
    }
    return DaemonCommandResult(ok: true, message: 'p2wlan-daemon started.');
  }

  Future<DaemonCommandResult> stop(String diagnosticsUrl) async {
    if (Platform.isAndroid) return _stopAndroidVpn();
    if (Platform.operatingSystem == 'ohos') return _stopHarmonyVpn();
    if (!_supportsProcessControl) {
      return const DaemonCommandResult(
        ok: false,
        message:
            'This platform does not support local daemon process control yet.',
      );
    }

    // The Windows start path already performs one verified WMI scan. Reuse
    // the same cheap process identity check here instead of forcing a full
    // /status snapshot (which can be the slowest endpoint when peer locks are
    // busy). Fall back to /status only when WMI returned no safe candidate.
    final windowsDaemonPids = Platform.isWindows
        ? await _findWindowsDaemonPids()
        : const <int>[];
    final statusPid = Platform.isWindows && windowsDaemonPids.isNotEmpty
        ? null
        : await _diagnosticsProcessId(diagnosticsUrl);
    final shutdownRequested = await _diagnosticsApi.requestShutdown(
      diagnosticsUrl,
    );
    if (shutdownRequested) {
      // The diagnostics listener can close before the daemon has finished
      // draining its TUN, UDP, relay and control tasks. Wait for endpoint and
      // verified process exit concurrently, using the daemon's own shutdown
      // budget, before escalating to the Windows /F fallback.
      final endpointDownFuture = _waitForHealthDown(
        diagnosticsUrl,
        _gracefulShutdownTimeout,
      );
      final processDownFuture =
          Platform.isWindows && windowsDaemonPids.isNotEmpty
          ? _waitForWindowsDaemonPidsExit(
              windowsDaemonPids,
              _gracefulShutdownTimeout,
            )
          : statusPid == null
          ? Future<bool>.value(true)
          : _waitForDaemonPidExit(statusPid, _gracefulShutdownTimeout);
      final gracefulResults = await Future.wait<bool>([
        endpointDownFuture,
        processDownFuture,
      ]);
      final endpointDown = gracefulResults[0];
      final processDown = gracefulResults[1];
      if (endpointDown && processDown) {
        await _removePidMarker();
        return const DaemonCommandResult(
          ok: true,
          message: 'p2wlan-daemon stopped.',
          graceful: true,
        );
      }
    }

    final candidatePids = <int?>[
      statusPid,
      await _readVerifiedPid(),
      if (Platform.isWindows) ...[
        ...(windowsDaemonPids.isNotEmpty
            ? windowsDaemonPids
            : await _findWindowsDaemonPids()),
      ] else ...[
        await _findDaemonPidByDiagnosticsBind(
          _diagnosticsBindFromStatusUrl(diagnosticsUrl),
        ),
        await _findSingleDaemonPid(),
      ],
    ];
    final attempted = <int>{};
    var forcefulTerminationUsed = false;
    for (final pid in candidatePids.whereType<int>()) {
      if (!attempted.add(pid)) continue;
      if (!await _processLooksLikeDaemon(pid)) continue;
      if (!await _terminatePid(pid)) continue;
      forcefulTerminationUsed = true;
      final processDown = await _waitForDaemonPidExit(
        pid,
        const Duration(seconds: 3),
      );
      final stopped = await _waitForHealthDown(
        diagnosticsUrl,
        const Duration(seconds: 5),
      );
      if (stopped && processDown) {
        await _removePidMarker();
        return const DaemonCommandResult(
          ok: true,
          message: 'p2wlan-daemon stopped after forced process termination fallback.',
          forcedTermination: true,
        );
      }
    }

    final knownPids = [statusPid, ...attempted].whereType<int>();
    final knownProcessesDown = !await _anyDaemonPidStillRunning(knownPids);
    if (!await _diagnosticsApi.fetchHealth(diagnosticsUrl) &&
        knownProcessesDown) {
      await _removePidMarker();
      if (forcefulTerminationUsed) {
        return const DaemonCommandResult(
          ok: true,
          message: 'p2wlan-daemon stopped after forced process termination fallback.',
          forcedTermination: true,
        );
      }
      if (shutdownRequested) {
        return const DaemonCommandResult(
          ok: false,
          message: 'p2wlan-daemon is no longer reachable, but graceful shutdown was not confirmed within the bounded window.',
        );
      }
      return const DaemonCommandResult(
        ok: true,
        message: 'p2wlan-daemon stopped.',
        graceful: true,
      );
    }

    if (attempted.isEmpty) {
      return DaemonCommandResult(
        ok: false,
        message: shutdownRequested
            ? 'Requested daemon shutdown, but diagnostics is still reachable and no safe p2wlan-daemon PID could be found.'
            : 'Could not stop p2wlan-daemon: diagnostics is reachable but no safe p2wlan-daemon PID could be found.',
      );
    }

    return DaemonCommandResult(
      ok: false,
      message:
          'Tried to stop p2wlan-daemon PID(s) ${attempted.join(', ')}, but diagnostics is still reachable.',
    );
  }

  Future<DaemonCommandResult> _startupFailure(
    WindowsStartupTrace? trace, {
    required int stage,
    required DaemonStartupFailureCode code,
    required String message,
    String? manualCommand,
  }) async {
    await trace?.failure(stage, code.value);
    return DaemonCommandResult(
      ok: false,
      message: '[startup] stage=$stage code=${code.value} $message',
      manualCommand: manualCommand,
      failureCode: code,
    );
  }

  Future<DaemonCommandResult> _launchTokenStartupFailure(
    WindowsStartupTrace? trace, {
    required String substage,
    required Object error,
  }) async {
    final code = Platform.isWindows
        ? windowsLaunchTokenFailureCodeForError(error)
        : _failureCodeForError(error);
    await _recordWindowsStartupError(trace, '06 $substage ERROR', error);
    final message = Platform.isWindows
        ? switch (code) {
            DaemonStartupFailureCode.aclFailure =>
              '[ACL_FAILURE] 无法为启动凭据设置安全 Windows ACL。',
            _ => '[TOKEN_ACCESS_FAILED] 无法准备安全的一次性 Windows 启动凭据。',
          }
        : _startFailureMessage(error);
    return _startupFailure(trace, stage: 6, code: code, message: message);
  }

  Future<void> _recordWindowsStartupError(
    WindowsStartupTrace? trace,
    String prefix,
    Object error,
  ) async {
    if (trace == null) return;
    final detail = error is WindowsAclProtectionException
        ? error.diagnostic
        : 'error=${_sanitizeProbeOutput(error.toString())}';
    await trace.detail('$prefix $detail');
  }

  DaemonStartupFailureCode _failureCodeForError(Object error) {
    if (error is _MacosElevationCancelled) {
      return DaemonStartupFailureCode.administratorAuthorizationCancelled;
    }
    if (error is _ElevationCancelledException) {
      return DaemonStartupFailureCode.uacCancelled;
    }
    if (error is PosixLaunchPathProtectionException ||
        error is UnsafeLaunchPathException ||
        error is RuntimeDirectoryRepairException ||
        isPosixRuntimePermissionFailure(error)) {
      return DaemonStartupFailureCode.aclFailure;
    }
    if (Platform.isWindows) {
      return classifyWindowsLaunchFailure(error.toString()).code;
    }
    final normalized = error.toString().toLowerCase();
    if (normalized.contains('acl') || normalized.contains('permission')) {
      return DaemonStartupFailureCode.aclFailure;
    }
    if (normalized.contains('pid marker')) {
      return DaemonStartupFailureCode.pidMarkerFailed;
    }
    return DaemonStartupFailureCode.administratorLaunchFailed;
  }
}
