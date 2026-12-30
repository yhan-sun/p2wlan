part of '../diagnostics_models.dart';

const defaultDiagnosticsUrl = 'http://127.0.0.1:39277/status';
const legacyControlServer = 'https://control.p2wlan.io';
const legacyPlaceholderControlServer = 'http://control.example.com:18080';
const defaultControlServer = String.fromEnvironment(
  'P2WLAN_DEFAULT_CONTROL_SERVER',
  defaultValue: '',
);
const defaultNetworkId = 'default';
const defaultLanguageCode = 'en';
const defaultOverlayCidr = '10.20.0.0/16';
const defaultMtu = 1420;
const defaultUdpBind = '0.0.0.0:0';
const defaultSocketPool = '3';
const defaultCloseBehavior = 'keep-running';

/// Return whether a JWT-shaped user token is expired.
///
/// This is only a local UX guard; the control server remains authoritative.
/// Opaque credentials and malformed tokens are left alone so custom
/// deployments are not rejected before the server can validate them.
bool isAuthTokenExpired(String token, {DateTime? now}) {
  final parts = token.trim().split('.');
  if (parts.length != 3) return false;
  try {
    final payload = jsonDecode(
      utf8.decode(base64Url.decode(base64Url.normalize(parts[1]))),
    );
    if (payload is! Map<String, dynamic>) return false;
    final exp = payload['exp'];
    if (exp is! num) return false;
    final expiresAt = DateTime.fromMillisecondsSinceEpoch(
      (exp * 1000).round(),
      isUtc: true,
    );
    final reference = (now ?? DateTime.now()).toUtc();
    return !expiresAt.isAfter(reference.add(const Duration(seconds: 30)));
  } catch (_) {
    return false;
  }
}

String get defaultTunInterface => Platform.isWindows ? 'p2wlan' : 'p2wlan0';

typedef JsonMap = Map<String, dynamic>;

enum AppThemeMode {
  system('system'),
  light('light'),
  dark('dark');

  const AppThemeMode(this.code);
  final String code;

  static AppThemeMode fromCode(String? code) {
    final normalized = (code ?? 'system').trim().toLowerCase();
    return switch (normalized) {
      'light' => light,
      'dark' => dark,
      _ => system,
    };
  }
}

enum AppLanguage {
  english('en'),
  simplifiedChinese('zh-Hans'),
  traditionalChinese('zh-Hant'),
  japanese('ja'),
  korean('ko');

  const AppLanguage(this.code);

  final String code;

  static AppLanguage fromCode(String? code) {
    final trimmed = code?.trim();
    if (trimmed == null || trimmed.isEmpty) {
      return _parseCode(defaultLanguageCode);
    }
    return _parseCode(trimmed);
  }

  static AppLanguage _parseCode(String raw) {
    final parts = raw
        .replaceAll('_', '-')
        .toLowerCase()
        .split('-')
        .where((part) => part.isNotEmpty)
        .toList();
    if (parts.isEmpty) return english;
    final lang = parts.first;
    final rest = parts.skip(1).toSet();
    if (lang == 'zh') {
      if (rest.contains('hant') ||
          rest.contains('tw') ||
          rest.contains('hk') ||
          rest.contains('mo')) {
        return traditionalChinese;
      }
      return simplifiedChinese;
    }
    if (lang == 'ja') return japanese;
    if (lang == 'ko') return korean;
    return english;
  }

  static AppLanguage? tryMatchLocaleTags({
    required String languageCode,
    String? scriptCode,
    String? countryCode,
  }) {
    final lang = languageCode.trim().toLowerCase();
    final script = scriptCode?.trim().toLowerCase();
    final country = countryCode?.trim().toLowerCase();
    if (lang == 'zh') {
      if (script == 'hant' ||
          country == 'tw' ||
          country == 'hk' ||
          country == 'mo') {
        return traditionalChinese;
      }
      return simplifiedChinese;
    }
    if (lang == 'ja') return japanese;
    if (lang == 'ko') return korean;
    if (lang == 'en') return english;
    return null;
  }

  static AppLanguage resolveFromLocaleTags(
    Iterable<({String languageCode, String? scriptCode, String? countryCode})>
    locales, {
    String? platformLocaleName,
  }) {
    for (final tag in locales) {
      final matched = tryMatchLocaleTags(
        languageCode: tag.languageCode,
        scriptCode: tag.scriptCode,
        countryCode: tag.countryCode,
      );
      if (matched != null) return matched;
    }
    final raw = platformLocaleName?.trim();
    if (raw != null && raw.isNotEmpty) {
      final parts = raw
          .split(RegExp(r'[-_.@]'))
          .where((part) => part.isNotEmpty)
          .toList();
      if (parts.isNotEmpty) {
        final matched = tryMatchLocaleTags(
          languageCode: parts.first,
          scriptCode: parts.length > 1 && parts[1].length == 4
              ? parts[1]
              : null,
          countryCode: parts.length > 1 && parts.last.length == 2
              ? parts.last
              : null,
        );
        if (matched != null) return matched;
      }
    }
    return english;
  }
}

/// Desktop launch-only preferences. Inherit means the profile's native
/// configuration (including CLI edits) stays authoritative.
enum FecOverride { inherit, auto, off, light, strong }

enum CompressionOverride { inherit, auto, off }

enum QosOverride { inherit, enabled, disabled }

typedef DesktopTransportOverrides = ({
  FecOverride fec,
  CompressionOverride compression,
  QosOverride qos,
});

const defaultDesktopTransportOverrides = (
  fec: FecOverride.inherit,
  compression: CompressionOverride.inherit,
  qos: QosOverride.inherit,
);

DesktopTransportOverrides _desktopTransportOverrides(Object? json) {
  final map = json is Map<String, dynamic> ? json : const <String, dynamic>{};
  T parse<T extends Enum>(List<T> values, Object? code) => values.firstWhere(
    (value) => value.name == code,
    orElse: () => values.first,
  );
  return (
    fec: parse(FecOverride.values, map['fec']),
    compression: parse(CompressionOverride.values, map['compression']),
    qos: parse(QosOverride.values, map['qos']),
  );
}

/// Arguments are deliberately absent for inherited values. These overrides
/// are consumed only by the desktop daemon launch path, not the native mobile
/// engine or the profile's persistent configuration file.
List<String> desktopTransportArguments(DesktopTransportOverrides overrides) => [
  if (overrides.fec != FecOverride.inherit) ...[
    '--fec-mode',
    overrides.fec.name,
  ],
  if (overrides.compression != CompressionOverride.inherit) ...[
    '--compression',
    overrides.compression.name,
  ],
  if (overrides.qos != QosOverride.inherit) ...[
    '--qos',
    (overrides.qos == QosOverride.enabled).toString(),
  ],
];

class AppSettings {
  const AppSettings({
    this.diagnosticsUrl = defaultDiagnosticsUrl,
    this.controlServer = defaultControlServer,
    this.authToken = '',
    this.accountEmail = '',
    this.accountUsername = '',
    this.macosAdminPassword = '',
    this.macosAdminPasswordCiphertext = '',
    this.networkId = defaultNetworkId,
    this.personalNetworkId = defaultNetworkId,
    this.personalOverlayCidr = defaultOverlayCidr,
    this.personalVirtualIp = '',
    this.virtualIp = '',
    this.deviceName = '',
    this.overlayCidr = defaultOverlayCidr,
    this.tunInterface = '',
    this.mtu = defaultMtu,
    this.udpBind = defaultUdpBind,
    this.udpAdvertise = '',
    this.socketPool = defaultSocketPool,
    this.relayServers = '',
    this.desktopTransportOverrides = defaultDesktopTransportOverrides,
    this.closeBehavior = defaultCloseBehavior,
    this.languageCode = defaultLanguageCode,
    this.themeMode = 'system',
    this.onboardingCompleted = false,
    this.autoStartPersonalNetwork = false,
    this.autoDownloadClientUpdates = false,
    this.wakeAllowRemote,
    this.wakeAllowRemoteScope,
    this.wakeAgents = const {},
  });

  final String diagnosticsUrl;
  final String controlServer;
  final String authToken;

  /// Non-secret identity metadata for the currently authenticated account.
  /// The token remains in secure storage; these fields are safe to persist so
  /// the account page can identify the signed-in user on every platform.
  final String accountEmail;
  final String accountUsername;

  /// The administrator password is held in memory only while the daemon is
  /// being started. It is never serialized by [toJson].
  final String macosAdminPassword;

  /// Authenticated ciphertext persisted in the local settings file. The
  /// corresponding random key is stored in a user-only sidecar file.
  final String macosAdminPasswordCiphertext;

  final String networkId;
  final String personalNetworkId;
  final String personalOverlayCidr;
  final String personalVirtualIp;
  final String virtualIp;
  final String deviceName;
  final String overlayCidr;
  final String tunInterface;
  final int mtu;
  final String udpBind;
  final String udpAdvertise;
  final String socketPool;
  final String relayServers;
  final DesktopTransportOverrides desktopTransportOverrides;
  final String closeBehavior;
  final String languageCode;
  final String themeMode;

  /// Whether the local-node onboarding flow has been completed on this device.
  /// Persisted so a restart resumes at the shell rather than re-running
  /// first-run. Managed-mode users who have never signed in see it as false.
  final bool onboardingCompleted;
  final bool autoStartPersonalNetwork;
  final bool autoDownloadClientUpdates;

  /// Null leaves the per-profile daemon configuration authoritative.
  final bool? wakeAllowRemote;
  final String? wakeAllowRemoteScope;
  final Map<String, String> wakeAgents;

  /// The same guard applies before desktop process launch and Android VPN
  /// permission work. Legacy offline flags are ignored by JSON decoding.
  String? get connectionRequirementError {
    if (controlServer.trim().isEmpty) {
      return '请输入服务器地址并登录后才能使用 P2WLAN。';
    }
    if (authToken.trim().isEmpty) {
      return '请先登录服务器后再连接 P2WLAN。';
    }
    if (isAuthTokenExpired(authToken)) {
      return '登录状态已过期，请重新登录后再连接 P2WLAN。';
    }
    return null;
  }

  bool get hasAuthenticatedConnection => connectionRequirementError == null;

  String get effectiveTunInterface {
    final trimmed = tunInterface.trim();
    return trimmed.isEmpty ? defaultTunInterface : trimmed;
  }

  AppSettings copyWith({
    String? diagnosticsUrl,
    String? controlServer,
    String? authToken,
    String? accountEmail,
    String? accountUsername,
    String? macosAdminPassword,
    String? macosAdminPasswordCiphertext,
    String? networkId,
    String? personalNetworkId,
    String? personalOverlayCidr,
    String? personalVirtualIp,
    String? virtualIp,
    String? deviceName,
    String? overlayCidr,
    String? tunInterface,
    int? mtu,
    String? udpBind,
    String? udpAdvertise,
    String? socketPool,
    String? relayServers,
    DesktopTransportOverrides? desktopTransportOverrides,
    String? closeBehavior,
    String? languageCode,
    String? themeMode,
    bool? onboardingCompleted,
    bool? autoStartPersonalNetwork,
    bool? autoDownloadClientUpdates,
    bool? wakeAllowRemote,
    String? wakeAllowRemoteScope,
    Map<String, String>? wakeAgents,
  }) {
    return AppSettings(
      diagnosticsUrl: diagnosticsUrl ?? this.diagnosticsUrl,
      controlServer: controlServer ?? this.controlServer,
      authToken: authToken ?? this.authToken,
      accountEmail: accountEmail ?? this.accountEmail,
      accountUsername: accountUsername ?? this.accountUsername,
      macosAdminPassword: macosAdminPassword ?? this.macosAdminPassword,
      macosAdminPasswordCiphertext:
          macosAdminPasswordCiphertext ?? this.macosAdminPasswordCiphertext,
      networkId: networkId ?? this.networkId,
      personalNetworkId: personalNetworkId ?? this.personalNetworkId,
      personalOverlayCidr: personalOverlayCidr ?? this.personalOverlayCidr,
      personalVirtualIp: personalVirtualIp ?? this.personalVirtualIp,
      virtualIp: virtualIp ?? this.virtualIp,
      deviceName: deviceName ?? this.deviceName,
      overlayCidr: overlayCidr ?? this.overlayCidr,
      tunInterface: tunInterface ?? this.tunInterface,
      mtu: mtu ?? this.mtu,
      udpBind: udpBind ?? this.udpBind,
      udpAdvertise: udpAdvertise ?? this.udpAdvertise,
      socketPool: socketPool ?? this.socketPool,
      relayServers: relayServers ?? this.relayServers,
      desktopTransportOverrides:
          desktopTransportOverrides ?? this.desktopTransportOverrides,
      closeBehavior: _normalizeCloseBehavior(
        closeBehavior ?? this.closeBehavior,
      ),
      languageCode: languageCode == null
          ? this.languageCode
          : AppLanguage.fromCode(languageCode).code,
      themeMode: themeMode == null
          ? this.themeMode
          : AppThemeMode.fromCode(themeMode).code,
      onboardingCompleted: onboardingCompleted ?? this.onboardingCompleted,
      autoStartPersonalNetwork:
          autoStartPersonalNetwork ?? this.autoStartPersonalNetwork,
      autoDownloadClientUpdates:
          autoDownloadClientUpdates ?? this.autoDownloadClientUpdates,
      wakeAllowRemote: wakeAllowRemote ?? this.wakeAllowRemote,
      wakeAllowRemoteScope: wakeAllowRemoteScope ?? this.wakeAllowRemoteScope,
      wakeAgents: wakeAgents ?? this.wakeAgents,
    );
  }

  factory AppSettings.fromJson(JsonMap json) {
    return AppSettings(
      diagnosticsUrl: _string(json['diagnosticsUrl'], defaultDiagnosticsUrl),
      controlServer: _string(json['controlServer'], defaultControlServer),
      authToken: _string(json['authToken']),
      accountEmail: _string(json['accountEmail']),
      accountUsername: _string(json['accountUsername']),
      // The plaintext value is deliberately never accepted from JSON. Older
      // builds that wrote it directly are ignored instead of being loaded.
      macosAdminPasswordCiphertext: _string(
        json['macosAdminPasswordCiphertext'],
      ),
      networkId: _string(json['networkId'], defaultNetworkId),
      personalNetworkId: _string(json['personalNetworkId'], defaultNetworkId),
      personalOverlayCidr: _string(
        json['personalOverlayCidr'],
        defaultOverlayCidr,
      ),
      personalVirtualIp: _string(json['personalVirtualIp']),
      virtualIp: _string(json['virtualIp']),
      deviceName: _string(json['deviceName']),
      overlayCidr: _string(json['overlayCidr'], defaultOverlayCidr),
      tunInterface: _string(json['tunInterface'], defaultTunInterface),
      mtu: _int(json['mtu'], defaultMtu),
      udpBind: _string(json['udpBind'], defaultUdpBind),
      udpAdvertise: _string(json['udpAdvertise']),
      socketPool: _normalizeSocketPool(
        _string(json['socketPool'], defaultSocketPool),
      ),
      relayServers: _string(json['relayServers']),
      desktopTransportOverrides: _desktopTransportOverrides(
        json['desktopTransportOverrides'],
      ),
      closeBehavior: _normalizeCloseBehavior(
        _string(json['closeBehavior'], defaultCloseBehavior),
      ),
      languageCode: AppLanguage.fromCode(
        json.containsKey('languageCode') ? _string(json['languageCode']) : null,
      ).code,
      themeMode: AppThemeMode.fromCode(_string(json['themeMode'])).code,
      onboardingCompleted: _bool(json['onboardingCompleted']),
      autoStartPersonalNetwork: json['autoStartPersonalNetwork'] == true,
      autoDownloadClientUpdates: json['autoDownloadClientUpdates'] == true,
      wakeAllowRemote: json['wakeAllowRemote'] is bool
          ? json['wakeAllowRemote'] as bool
          : null,
      wakeAllowRemoteScope:
          json['wakeAllowRemoteScope'] is String &&
              (json['wakeAllowRemoteScope'] as String).length == 64
          ? json['wakeAllowRemoteScope'] as String
          : null,
      wakeAgents: _wakeAgents(json['wakeAgents']),
    );
  }

  JsonMap toJson() => {
    'diagnosticsUrl': diagnosticsUrl,
    'controlServer': controlServer,
    'authToken': authToken,
    'accountEmail': accountEmail,
    'accountUsername': accountUsername,
    'macosAdminPasswordCiphertext': macosAdminPasswordCiphertext,
    'networkId': networkId,
    'personalNetworkId': personalNetworkId,
    'personalOverlayCidr': personalOverlayCidr,
    'personalVirtualIp': personalVirtualIp,
    'virtualIp': virtualIp,
    'deviceName': deviceName,
    'overlayCidr': overlayCidr,
    'tunInterface': effectiveTunInterface,
    'mtu': mtu,
    'udpBind': udpBind,
    'udpAdvertise': udpAdvertise,
    'socketPool': _normalizeSocketPool(socketPool),
    'relayServers': relayServers,
    if (desktopTransportOverrides != defaultDesktopTransportOverrides)
      'desktopTransportOverrides': {
        'fec': desktopTransportOverrides.fec.name,
        'compression': desktopTransportOverrides.compression.name,
        'qos': desktopTransportOverrides.qos.name,
      },
    'closeBehavior': _normalizeCloseBehavior(closeBehavior),
    'languageCode': languageCode,
    'themeMode': themeMode,
    'onboardingCompleted': onboardingCompleted,
    if (autoStartPersonalNetwork) 'autoStartPersonalNetwork': true,
    if (autoDownloadClientUpdates) 'autoDownloadClientUpdates': true,
    if (wakeAllowRemote != null) 'wakeAllowRemote': wakeAllowRemote,
    if (wakeAllowRemoteScope != null)
      'wakeAllowRemoteScope': wakeAllowRemoteScope,
    if (wakeAgents.isNotEmpty) 'wakeAgents': wakeAgents,
  };
}

const maxRememberedWakeAgents = 64;

Map<String, String> _wakeAgents(Object? json) => Map.unmodifiable({
  if (json is Map<String, dynamic>)
    for (final entry in json.entries.take(maxRememberedWakeAgents))
      if (entry.key.length <= 256 &&
          entry.value is String &&
          (entry.value as String).length <= 128)
        entry.key: entry.value as String,
});

String _normalizeCloseBehavior(String value) {
  final normalized = value.trim();
  if (normalized == 'stop-and-quit' ||
      normalized == 'keep-running' ||
      normalized == 'release-ui') {
    return normalized;
  }
  return defaultCloseBehavior;
}

String _normalizeSocketPool(String value) {
  final normalized = value.trim().toLowerCase();
  if (normalized == 'auto' ||
      normalized == 'on' ||
      normalized == 'true' ||
      normalized == 'yes') {
    return defaultSocketPool;
  }
  if (normalized == 'off' ||
      normalized == 'false' ||
      normalized == 'no' ||
      normalized == 'none') {
    return 'off';
  }
  return normalized.isEmpty ? defaultSocketPool : normalized;
}
