/// Lookup tables and pattern matchers that map raw runtime, elevation,
/// daemon, storage, and Control API error strings into localized AppStrings
/// keys so non-Chinese users never see hardcoded Chinese error messages.
library;

/// Exact raw message -> AppStrings table key.
const Map<String, String> exactRuntimeMessageKeys = {
  // Session / settings validation & storage
  '网络操作尚未完成，请稍后再切换账号。': 'sessionBusyAccountChange',
  '旧账号的网络未能停止，账号没有切换。请先断开本机网络后重试。': 'sessionStopFailedAccountUnchanged',
  '账号已变化，未保存旧账号设置。请重新打开页面后操作。': 'settingsAccountChangedUnsaved',
  '请输入服务器地址并登录后才能使用 P2WLAN。': 'settingsRequireServerAndSignIn',
  '请先登录服务器后再连接 P2WLAN。': 'settingsRequireSignIn',
  '登录状态已过期，请重新登录后再连接 P2WLAN。': 'settingsSessionExpiredReconnect',
  '系统安全存储写入校验失败，旧配置保持不变。': 'runtimeLocalStorageUnavailable',
  '无法限制本地凭据目录权限，未能保存 P2WLAN 登录凭据。': 'runtimeLocalStoragePermission',
  '无法限制本地凭据文件权限，未能保存 P2WLAN 登录凭据。': 'runtimeLocalStoragePermission',
  '本地凭据文件不可用，无法读取 P2WLAN 登录凭据。': 'runtimeLocalStorageUnavailable',
  '本地凭据文件不可用，未能保存 P2WLAN 登录凭据；原有配置保持不变。': 'runtimeLocalStorageUnavailable',
  '本地凭据文件不可用，未能删除 P2WLAN 登录凭据。': 'runtimeLocalStorageUnavailable',
  '无法限制本地配置目录权限。': 'runtimeLocalStoragePermission',
  '无法限制本地配置文件权限。': 'runtimeLocalStoragePermission',
  '无法限制本地配置密钥文件权限。': 'runtimeLocalStoragePermission',
  '无法创建本地管理员密码密钥文件。': 'runtimeLocalStorageUnavailable',
  '未知的本地管理员密码格式。': 'runtimeLocalSecretInvalid',
  '本地管理员密码密文不完整。': 'runtimeLocalSecretInvalid',
  '本地管理员密码密文校验失败。': 'runtimeLocalSecretInvalid',
  '本地管理员密码密文无法解码。': 'runtimeLocalSecretInvalid',
  '本地管理员密码密钥文件不存在。': 'runtimeLocalSecretInvalid',
  '本地管理员密码密钥长度无效。': 'runtimeLocalSecretInvalid',
  '本地管理员密码密钥文件不可用。': 'runtimeLocalSecretInvalid',
  '管理员密码不能为空。': 'runtimeAdminPasswordRequired',

  // Control API validation & errors
  '请输入邮箱或用户名': 'controlErrorEmailOrUsernameRequired',
  '密码至少需要 6 个字符': 'controlErrorPasswordTooShort',
  '用户名需为 1–32 个字符，不能包含控制字符': 'controlErrorInvalidUsername',
  '设备名称或虚拟 IP 至少需要填写一项': 'controlErrorDeviceRenameInvalid',
  '控制服务器请求失败': 'runtimeControlRequestFailed',
  '控制服务器返回了无法解析的数据': 'runtimeControlBadResponse',
  '控制服务器返回了无法解析的日志上传结果': 'runtimeControlBadResponse',
  '控制服务器没有返回日志上传编号': 'runtimeLogUploadMissingUploadId',
  '虚拟 IP 格式不正确，例如 10.20.0.42': 'virtualIpFormatHint',
  '设备标识不能为空': 'runtimeDeviceIdRequired',
  '设备名称不能超过 128 个字符': 'runtimeDeviceNameTooLong',
  '虚拟 IP 不能超过 64 个字符': 'runtimeVirtualIpTooLong',
  '登录状态已失效，请重新登录': 'settingsSessionExpiredReconnect',
  '登录状态已过期或无权修改该设备，请重新登录后再试': 'runtimeControlPermissionDenied',
  '登录状态已过期或无权移除该设备，请重新登录后再试': 'runtimeControlPermissionDenied',
  '设备名称保存失败': 'deviceSaveFailed',
  '设备删除失败': 'deviceRemoveFailed',
  '登录状态已失效，请重新登录后再上传日志': 'runtimeLogUploadUnauthorized',
  '登录状态已过期，请重新登录后再上传日志': 'runtimeLogUploadUnauthorized',
  '没有找到本次启动的日志': 'runtimeLogUploadNoLogs',
  '日志展开后过大，请缩短本次启动时间后再试': 'runtimeLogUploadTooLarge',
  '日志压缩后仍然过大，请缩短本次启动时间后再试': 'runtimeLogUploadTooLarge',
  '日志文件过大，请缩短本次启动时间后再试': 'runtimeLogUploadTooLarge',
  '日志上传过于频繁，请稍后再试': 'loginErrorRateLimitedBody',
  '当前账号没有上传日志的权限，请联系服务器管理员': 'runtimeLogUploadForbidden',
  '控制服务器暂不支持日志上传，请先更新服务端': 'runtimeControlUnsupported',
  '控制服务器不支持多房间日志格式(schema v2)，请升级服务端后再试': 'runtimeLogUploadSchemaUnsupported',
  '控制服务器无法保存日志，请联系管理员检查日志存储权限或剩余空间，修复后再试': 'runtimeLogUploadServerStorage',
  '日志包实例清单与实际文件不一致，请重试上传': 'runtimeLogUploadBundleInvalid',
  '日志文件名为空或重复，请重试上传': 'runtimeLogUploadDuplicateFile',
  '房间日志文件名无效，请重试上传': 'runtimeLogUploadInvalidRoomFile',
  '同一房间只能上传一个守护进程日志': 'runtimeLogUploadDuplicateRoomFile',
  '被省略房间的日志身份无效，请重试上传': 'runtimeLogUploadOmittedIdentityInvalid',
  '本次省略的房间实例超过支持日志的记录上限': 'runtimeLogUploadOmittedLimit',
  '控制服务器地址不能为空': 'runtimeServerRequired',
  '认证失败，请检查邮箱和密码': 'loginErrorAuthenticationBody',
  '当前账号没有权限执行该操作': 'runtimeControlPermissionDenied',
  '控制服务器暂不支持该接口，请先更新服务端': 'runtimeControlUnsupported',
  '账号已存在': 'loginErrorAccountExistsBody',
  '邮箱或密码错误': 'runtimeControlInvalidCredentials',
  '邮箱或用户名格式不正确': 'runtimeControlInvalidEmailOrUsername',
  '邮箱格式不正确': 'runtimeControlInvalidEmail',
  '密码不符合要求，至少需要 6 个字符': 'controlErrorPasswordTooShort',
  '注册失败，邮箱可能已存在': 'loginErrorRegistrationFailedBody',
  '请求过于频繁，请稍后再试': 'loginErrorRateLimitedBody',

  // Daemon / Elevation / Diagnostics
  '房间运行时身份或平台不匹配，已拒绝启动。': 'runtimeDaemonIdentityMismatch',
  'p2wlan-daemon 未在启动时限内完成诊断端点就绪。': 'daemonStartupTimeout',
  'p2wlan-daemon 在诊断端点就绪前退出。': 'daemonExitedDuringStartup',
  'p2wlan-daemon 本体或其运行库无法加载。': 'daemonBinaryLoadFailed',
  'p2wlan-daemon 在启动身份校验前已退出，请查看启动日志。': 'daemonExitedDuringStartup',
  '启动配置无效，请检查服务器、虚拟 IP、监听地址、MTU 和 Relay 设置；日志中会标明无效参数。':
      'daemonStartupConfigInvalid',
  '运行目录 ACL 配置失败，当前用户和本地 Administrators 组无法安全访问 daemon 运行文件。':
      'daemonAclFailure',
  'daemon PID 标记文件无法写入或验证。': 'windowsPidMarkerFailed',
  'daemon 没有以 Windows elevated administrator token 运行，无法初始化 TUN。':
      'daemonNotElevated',
  'daemon 无法读取或验证自身 Windows access token。': 'daemonTokenAccessFailed',
  '一次性启动凭据无法安全读取，daemon 已停止。': 'daemonTokenAccessFailed',
  '找不到 wintun.dll，请确认它与 p2wlan-daemon.exe 位于同一发布目录。': 'daemonWintunDllMissing',
  'wintun.dll 存在但无法加载，可能缺少依赖或导出符号。': 'daemonWintunLoadFailed',
  'Wintun 已有适配器无法打开，可能需要清理残留适配器或检查权限。': 'daemonWintunAdapterOpenFailed',
  'Wintun 适配器创建失败，请检查管理员权限和驱动状态。': 'daemonWintunAdapterCreateFailed',
  'TUN IPv4 地址配置失败，daemon 已回滚并停止。': 'daemonIpConfigFailed',
  'TUN MTU 配置失败，daemon 已回滚并停止。': 'daemonMtuConfigFailed',
  'Wintun 数据会话启动失败，daemon 已回滚并停止。': 'daemonWintunSessionFailed',
  '覆盖网段路由与现有接口冲突，daemon 未保持半启动状态。': 'daemonRouteConflict',
  '覆盖网段路由安装失败，daemon 已清理本次启动状态。': 'daemonRouteInstallFailed',
  '诊断端点无法绑定，可能被旧 daemon 或其他进程占用。': 'daemonDiagnosticsBindFailed',
  '控制端认证失败，请重新登录后再启动 daemon。': 'daemonAuthFailed',
  '已取消 Windows 管理员授权，p2wlan-daemon 未启动。': 'windowsUacCancelled',
  '无法写入或验证 elevated daemon 的 PID 标记文件。': 'windowsPidMarkerFailed',
  '无法为当前用户和本地 Administrators 组设置安全运行目录权限或访问日志。': 'daemonAclFailure',
  'Windows UAC 授权等待超时，请在系统提示中及时允许管理员授权后重试。': 'windowsUacLaunchFailed',
  'Windows UAC 启动失败：请确认已允许管理员授权，并检查发布包完整性。': 'windowsUacLaunchFailed',
  'Windows UAC 启动失败。': 'windowsUacLaunchFailed',
  '管理员权限启动失败。': 'administratorLaunchFailed',
  '无法保存本地管理员凭据。': 'runtimeLocalStorageUnavailable',
  '当前 macOS 构建不支持本地管理员凭据存储，请重新安装 P2WLAN。': 'runtimeMacosAdminBuildUnsupported',
  '无法访问本地管理员凭据配置。': 'runtimeLocalStorageUnavailable',
  '当前 Linux 桌面未找到 pkexec。请复制 sudo 命令手动启动，或使用 setcap 给 p2wlan-daemon 添加 CAP_NET_ADMIN。':
      'runtimeLinuxPkexecMissing',
  'pkexec 授权等待超时，请在系统弹窗中确认管理员授权后重试。': 'runtimeLinuxPkexecTimeout',
  '已取消 Linux 管理员授权，p2wlan-daemon 未启动。': 'administratorAuthorizationCancelled',
  '管理员认证失败：配置文件中的 macOS 管理员密码无效，请重新启动并输入当前管理员密码。':
      'runtimeMacosAdminInvalidPassword',
  '已取消管理员密码保存，p2wlan-daemon 未启动。': 'administratorAuthorizationCancelled',
  '已取消管理员授权，p2wlan-daemon 未启动。': 'administratorAuthorizationCancelled',
  '无法确认 Windows 后台网络服务的进程身份，请查看启动日志。': 'windowsPidMarkerFailed',
  'macOS 提权执行没有返回结果。': 'runtimeMacosElevationFailed',
  'macOS 提权桥接层不可用。': 'runtimeMacosElevationFailed',
  'macOS administrator elevation bridge is unavailable.':
      'runtimeMacosElevationFailed',
  '管理员凭据长度无效。': 'runtimeMacosAdminInvalidPassword',
  '管理员密码长度超出限制。': 'runtimeMacosAdminInvalidPassword',
  'Administrator password length is invalid.':
      'runtimeMacosAdminInvalidPassword',
  '无法准备管理员授权通信。': 'runtimeMacosElevationFailed',
  'Could not prepare administrator authorization pipe.':
      'runtimeMacosElevationFailed',
  '无法启动 macOS sudo 提权进程。': 'runtimeMacosElevationFailed',
  'Could not launch macOS sudo process.': 'runtimeMacosElevationFailed',
  'macOS 管理员授权执行超时。': 'runtimeMacosElevationFailed',
  'macOS 管理员授权超时。': 'runtimeMacosElevationFailed',
  'macOS administrator authorization timed out.': 'runtimeMacosElevationFailed',
  'macOS 管理员授权通信失败。': 'runtimeMacosElevationFailed',
  'macOS administrator authorization communication failed.':
      'runtimeMacosElevationFailed',
  'macOS 管理员密码无效。': 'runtimeMacosAdminInvalidPassword',
  'Incorrect macOS administrator password.': 'runtimeMacosAdminInvalidPassword',
  'macOS sudo 提权进程执行失败。': 'runtimeMacosElevationFailed',
  'macOS 管理员权限启动失败。': 'runtimeMacosElevationFailed',
  'macOS administrator elevation failed.': 'runtimeMacosElevationFailed',
  'macOS 管理员授权返回了无效结果。': 'runtimeMacosElevationFailed',
  'macOS administrator authorization returned an invalid response.':
      'runtimeMacosElevationFailed',
  'This platform does not support local daemon process control yet.':
      'runtimePlatformNoDaemonControl',
  'p2wlan-daemon is no longer reachable, but graceful shutdown was not confirmed within the bounded window.':
      'runtimeDaemonGracefulStopUnconfirmed',

  // Android & Harmony VPN
  'Android 房间注册无响应': 'runtimeAndroidRoomRegisterTimeout',
  '无法确认 Android VPN 的运行状态': 'runtimeAndroidVpnStateUnknown',
  'Android VPN 权限未授予。请在系统弹窗中允许 P2WLAN 建立 VPN。':
      'runtimeAndroidVpnPermissionDenied',
  'Android VPN 服务拒绝启动请求。': 'runtimeAndroidVpnStartRejected',
  'Android VPN 启动失败。': 'runtimeAndroidVpnStartRejected',
  'Android P2WLAN VPN 已启动。': 'runtimeAndroidVpnRunning',
  'Android VPN 未接受停止请求。': 'runtimeAndroidVpnStopRejected',
  'Android VPN 停止失败。': 'runtimeAndroidVpnStopRejected',
  '无法确认旧 Android VPN 已停止，账号没有切换。': 'runtimeAndroidVpnAccountSwitchBlocked',
  'Android P2WLAN VPN 已停止。': 'runtimeAndroidVpnStopped',
  'Android VPN 正在停止，但旧 daemon 仍未完全退出。': 'runtimeAndroidVpnStoppingStale',
  'Android VPN 服务已启动，但 Rust 本地 daemon 未在 30 秒内就绪。请查看本地诊断日志。':
      'runtimeAndroidVpnStartTimeout',
  'Harmony VPN 配置版本无效，已拒绝启动。': 'runtimeHarmonyVpnInvalidConfig',
  '登录状态已过期，请重新登录后再启动 Harmony VPN。': 'runtimeHarmonyVpnAuthExpired',
  'Harmony VPN 系统启动请求超时，当前启动状态未知；未确认网络已启动或已停止。':
      'runtimeHarmonyVpnStartTimeout',
  'Harmony VPN 启动请求失败。': 'runtimeHarmonyVpnStartTimeout',
  'Harmony P2WLAN VPN 已就绪。': 'runtimeHarmonyVpnReady',
  'Harmony VPN 在报告就绪前已停止。': 'runtimeHarmonyVpnStoppedEarly',
  'Harmony VPN 仍在排空，未确认启动完成。': 'runtimeHarmonyVpnDraining',
  '无法读取 Harmony VPN 状态。': 'runtimeHarmonyVpnStartTimeout',
  '当前没有可确认的 Harmony VPN 会话。': 'runtimeHarmonyVpnNoSession',
  '没有 Harmony VPN 状态快照，无法确认停止结果。': 'runtimeHarmonyVpnNoStopReceipt',
  'Harmony P2WLAN VPN 已停止。': 'runtimeHarmonyVpnStopped',
  'Harmony VPN 停止请求超时，当前状态未知；未确认网络已停止。': 'runtimeHarmonyVpnStopTimeout',
  'Harmony VPN 停止请求失败。': 'runtimeHarmonyVpnStopTimeout',
  '本机已被远程断开或限制连接，请检查房间设备权限': 'statusRemoteDeviceBlockedOrPaused',
  '此账号已退出或被移出房间': 'statusAccountLeftOrRemoved',
  '无法发布 Harmony VPN 配置，已拒绝启动。': 'harmonyPublishConfigFailed',
  '启动期间配置已变化，请重试。': 'startupConfigChangedRetry',
};

/// Daemon startup `[CODE]` tag -> AppStrings key.
const Map<String, String> startupCodeMessageKeys = {
  'UAC_CANCELLED': 'windowsUacCancelled',
  'UAC_LAUNCH_FAILED': 'windowsUacLaunchFailed',
  'ADMINISTRATOR_AUTHORIZATION_CANCELLED':
      'administratorAuthorizationCancelled',
  'ADMINISTRATOR_LAUNCH_FAILED': 'administratorLaunchFailed',
  'DAEMON_BINARY_LOAD_FAILED': 'daemonBinaryLoadFailed',
  'DAEMON_EXITED_DURING_STARTUP': 'daemonExitedDuringStartup',
  'STARTUP_CONFIG_INVALID': 'daemonStartupConfigInvalid',
  'DAEMON_NOT_ELEVATED': 'daemonNotElevated',
  'TOKEN_ACCESS_FAILED': 'daemonTokenAccessFailed',
  'WINTUN_DLL_MISSING': 'daemonWintunDllMissing',
  'WINTUN_LOAD_FAILED': 'daemonWintunLoadFailed',
  'WINTUN_ADAPTER_CREATE_FAILED': 'daemonWintunAdapterCreateFailed',
  'WINTUN_ADAPTER_OPEN_FAILED': 'daemonWintunAdapterOpenFailed',
  'IP_CONFIG_FAILED': 'daemonIpConfigFailed',
  'MTU_CONFIG_FAILED': 'daemonMtuConfigFailed',
  'WINTUN_SESSION_FAILED': 'daemonWintunSessionFailed',
  'ROUTE_CONFLICT': 'daemonRouteConflict',
  'ROUTE_INSTALL_FAILED': 'daemonRouteInstallFailed',
  'DIAGNOSTICS_BIND_FAILED': 'daemonDiagnosticsBindFailed',
  'STARTUP_TIMEOUT': 'daemonStartupTimeout',
  'ACL_FAILURE': 'daemonAclFailure',
  'PID_MARKER_FAILED': 'windowsPidMarkerFailed',
  'CONTROL_AUTH_FAILED': 'daemonAuthFailed',
  'CLIENT_DAEMON_BUILD_MISMATCH': 'clientDaemonBuildMismatch',
  'STALE_DAEMON_CLEANUP_FAILED': 'daemonStaleCleanupFailed',
};

/// Resolves parameterized raw runtime messages into an `(key, args)` pair.
({String key, List<String> args, int? recurseArgIndex})?
matchRuntimeMessagePattern(String message) {
  final logWrapped = RegExp(r'^\[([A-Z0-9_]+)\]\s*(.*?)\s*请查看日志：(.+)$')
      .firstMatch(message);
  if (logWrapped != null) {
    final codeKey = startupCodeMessageKeys[logWrapped[1]!];
    if (codeKey != null) {
      return (key: codeKey, args: [logWrapped[3]!], recurseArgIndex: null);
    }
  }
  final mismatch = RegExp(
    r'^\[CLIENT_DAEMON_BUILD_MISMATCH\]\s*Flutter client 与 daemon build identity 不一致（(.+)），已阻止 TUN 启动。.*$',
  ).firstMatch(message);
  if (mismatch != null) {
    return (
      key: 'runtimeDaemonBuildMismatchWithDetail',
      args: [mismatch[1]!],
      recurseArgIndex: null,
    );
  }
  final binLoad = RegExp(
    r'^\[DAEMON_BINARY_LOAD_FAILED\]\s*Windows 守护进程无法加载[^：]*：(.+)$',
  ).firstMatch(message);
  if (binLoad != null) {
    return (
      key: 'runtimeDaemonBinaryLoadWithDetail',
      args: [binLoad[1]!],
      recurseArgIndex: null,
    );
  }
  if (message.startsWith('[TOKEN_ACCESS_FAILED] ')) {
    return (
      key: 'daemonTokenAccessFailed',
      args: const [],
      recurseArgIndex: null,
    );
  }
  if (message.startsWith('[ACL_FAILURE] ')) {
    return (key: 'daemonAclFailure', args: const [], recurseArgIndex: null);
  }

  for (final entry in _simplePatterns) {
    final match = entry.pattern.firstMatch(message);
    if (match != null) {
      return (
        key: entry.key,
        args: match.groupCount >= 1 ? [match[1] ?? ''] : const [],
        recurseArgIndex: entry.recurseArg ? 0 : null,
      );
    }
  }
  return null;
}

class _SimpleRuntimePattern {
  const _SimpleRuntimePattern(
    this.pattern,
    this.key, {
    this.recurseArg = false,
  });

  final RegExp pattern;
  final String key;
  final bool recurseArg;
}

final List<_SimpleRuntimePattern> _simplePatterns = [
  _SimpleRuntimePattern(
    RegExp(r'^无法解析控制服务器域名：([^。]+).*$'),
    'runtimeControlDnsFailed',
  ),
  _SimpleRuntimePattern(
    RegExp(r'^Windows 无法建立到控制服务器的连接：([^\s。]+).*$'),
    'runtimeControlWindowsConnectFailed',
  ),
  _SimpleRuntimePattern(
    RegExp(r'^无法连接控制服务器：([^\s。]+).*$'),
    'runtimeControlUnreachableOrigin',
  ),
  _SimpleRuntimePattern(
    RegExp(r'^控制服务器 TLS 握手失败：(.+)$'),
    'runtimeControlTlsFailed',
  ),
  _SimpleRuntimePattern(
    RegExp(r'^连接控制服务器超时：(.+)$'),
    'runtimeControlTimeoutOrigin',
  ),
  _SimpleRuntimePattern(
    RegExp(r'^控制服务器网络请求失败：(.+)$'),
    'runtimeControlNetworkError',
  ),
  _SimpleRuntimePattern(
    RegExp(r'^日志上传超时：(.+)$'),
    'runtimeLogUploadTimeoutOrigin',
  ),
  _SimpleRuntimePattern(
    RegExp(r'^控制服务器暂时无法处理日志上传（HTTP (\d+)）.*$'),
    'runtimeLogUploadHttpError',
  ),
  _SimpleRuntimePattern(
    RegExp(r'^日志上传失败（HTTP (\d+)）.*$'),
    'runtimeLogUploadHttpError',
  ),
  _SimpleRuntimePattern(
    RegExp(r'^本次最多可上传 (\d+) 个房间实例的日志$'),
    'runtimeLogUploadRoomLimit',
  ),
  _SimpleRuntimePattern(
    RegExp(r'^本次日志文件超过协议上限 (\d+) 个$'),
    'runtimeLogUploadFileLimit',
  ),
  _SimpleRuntimePattern(
    RegExp(r'^检测到旧 p2wlan-daemon，但启动新实例前无法停止它：(.+)$'),
    'runtimeDaemonStaleStopWithReason',
    recurseArg: true,
  ),
  _SimpleRuntimePattern(RegExp(r'^登录已过期，请重新登录。(.+)$'), 'daemonAuthFailed'),
  _SimpleRuntimePattern(
    RegExp(r'^pkexec 启动失败（exitCode=(.+)）。$'),
    'runtimeLinuxPkexecFailed',
  ),
  _SimpleRuntimePattern(
    RegExp(r'^系统拒绝启动 p2wlan-daemon：.*原始错误：(.+)$'),
    'runtimeMacosSandboxBlocked',
  ),
  _SimpleRuntimePattern(
    RegExp(r'^无法启动 p2wlan-daemon：(.+)$'),
    'runtimeDaemonStartFailed',
    recurseArg: true,
  ),
  _SimpleRuntimePattern(
    RegExp(r'^检测到旧的 Android VPN 实例，但在启动新实例前无法停止：(.+)$'),
    'runtimeAndroidVpnStaleStopFailed',
    recurseArg: true,
  ),
  _SimpleRuntimePattern(
    RegExp(r'^Android VPN 启动失败：(.+)$'),
    'runtimeAndroidVpnStartFailed',
    recurseArg: true,
  ),
  _SimpleRuntimePattern(
    RegExp(r'^Android VPN 停止失败：(.+)$'),
    'runtimeAndroidVpnStopFailed',
    recurseArg: true,
  ),
  _SimpleRuntimePattern(
    RegExp(r'^启动前无法确认旧 Harmony VPN 已停止：(.+)$'),
    'runtimeHarmonyVpnPreviousStopFailed',
    recurseArg: true,
  ),
  _SimpleRuntimePattern(
    RegExp(r'^Harmony VPN 启动请求失败：(.+)$'),
    'runtimeHarmonyVpnStartFailed',
  ),
  _SimpleRuntimePattern(
    RegExp(r'^Harmony VPN 启动失败（(.+)）。$'),
    'runtimeHarmonyVpnStartFailed',
  ),
  _SimpleRuntimePattern(
    RegExp(r'^无法读取 Harmony VPN 状态（(.+)）。$'),
    'runtimeHarmonyVpnStatusFailed',
  ),
  _SimpleRuntimePattern(
    RegExp(r'^Harmony VPN 停止请求失败（(.+)）。$'),
    'runtimeHarmonyVpnStopFailed',
  ),
  _SimpleRuntimePattern(
    RegExp(r'^Harmony VPN 停止未完成（(.+)）。$'),
    'runtimeHarmonyVpnStopIncomplete',
  ),
  _SimpleRuntimePattern(
    RegExp(r'^未收到本次 Harmony VPN 启动的就绪回执[^；]*；且无法确认清理完成：(.+)$'),
    'runtimeHarmonyVpnNoReadyReceiptCleanupFailed',
    recurseArg: true,
  ),
  _SimpleRuntimePattern(
    RegExp(r'^未收到本次 Harmony VPN 启动的就绪回执.*$'),
    'runtimeHarmonyVpnNoReadyReceipt',
  ),
  _SimpleRuntimePattern(
    RegExp(r'^停止请求已发出，但没有收到匹配的停止完成回执.*$'),
    'runtimeHarmonyVpnNoStopReceipt',
  ),
];

/// Strips standard Dart exception type prefixes like `ControlApiException: `.
String stripRuntimeExceptionPrefix(String raw) {
  var current = raw.trim();
  const prefixes = [
    'ControlApiException: ',
    'SecureTokenStorageException: ',
    'FormatException: ',
    'RoomException: ',
  ];
  for (final prefix in prefixes) {
    if (current.startsWith(prefix)) {
      current = current.substring(prefix.length).trim();
    }
  }
  return current;
}
