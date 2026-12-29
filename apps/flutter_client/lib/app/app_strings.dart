import 'package:flutter/widgets.dart';

import '../core/models/diagnostics_models.dart';
import 'l10n/runtime_messages.dart';
import 'l10n/strings_en.dart';
import 'l10n/strings_ja.dart';
import 'l10n/strings_ko.dart';
import 'l10n/strings_zh_hans.dart';
import 'l10n/strings_zh_hant.dart';

class AppStringsScope extends InheritedWidget {
  const AppStringsScope({
    super.key,
    required this.strings,
    required super.child,
  });

  final AppStrings strings;

  static AppStrings of(BuildContext context) {
    final scope = context.dependOnInheritedWidgetOfExactType<AppStringsScope>();
    return scope?.strings ?? AppStrings.fromCode(defaultLanguageCode);
  }

  @override
  bool updateShouldNotify(AppStringsScope oldWidget) {
    return oldWidget.strings.appLanguage.code != strings.appLanguage.code;
  }
}

class AppStrings {
  const AppStrings(this.appLanguage);

  factory AppStrings.fromCode(String? code) {
    return AppStrings(AppLanguage.fromCode(code));
  }

  final AppLanguage appLanguage;

  bool get isZh =>
      appLanguage == AppLanguage.simplifiedChinese ||
      appLanguage == AppLanguage.traditionalChinese;

  @visibleForTesting
  static const Map<AppLanguage, Map<String, String>> localeTables = {
    AppLanguage.english: appStringsEn,
    AppLanguage.simplifiedChinese: appStringsZhHans,
    AppLanguage.traditionalChinese: appStringsZhHant,
    AppLanguage.japanese: appStringsJa,
    AppLanguage.korean: appStringsKo,
  };

  Map<String, String> get _table => switch (appLanguage) {
    AppLanguage.english => appStringsEn,
    AppLanguage.simplifiedChinese => appStringsZhHans,
    AppLanguage.traditionalChinese => appStringsZhHant,
    AppLanguage.japanese => appStringsJa,
    AppLanguage.korean => appStringsKo,
  };

  String _t(String key) => _table[key] ?? appStringsEn[key] ?? key;

  String _f(String key, List<Object?> args) {
    final template = _t(key);
    return template.replaceAllMapped(RegExp(r'\{(\d+)\}'), (match) {
      final index = int.parse(match[1]!);
      return index < args.length ? '${args[index] ?? ''}' : match[0]!;
    });
  }

  String _plural(String key, int count, [List<Object?> extraArgs = const []]) {
    if (count == 1 &&
        appLanguage == AppLanguage.english &&
        _table.containsKey('${key}_one')) {
      return _f('${key}_one', [count, ...extraArgs]);
    }
    return _f(key, [count, ...extraArgs]);
  }

  // Constants & language-neutral identifiers
  String get appName => 'P2WLAN';
  String get speedTestMbps => 'Mbps';
  String get sortRecommended => sortByOnlineFirst;
  String get english => 'English';
  String get simplifiedChinese => '简体中文';
  String get udpSubsection => 'UDP';
  String get interfaceNameHelper => defaultTunInterface;
  String get mtu => 'MTU';
  String get overlayCidr => 'Overlay CIDR';
  String get overlayCidrHelper => defaultOverlayCidr;
  String get udpBindHelper => '0.0.0.0:0';

  String get registrationPendingTitle => _t('registrationPendingTitle');
  String get registrationPendingHint => _t('registrationPendingHint');
  String get registrationPendingDone => _t('registrationPendingDone');

  String get nodes => _t('nodes');
  String get diagnostics => _t('diagnostics');
  String get settings => _t('settings');
  String get home => _t('home');
  String get troubleshooting => _t('troubleshooting');
  String get shellStatusHealthy => _t('shellStatusHealthy');
  String get shellStatusAttention => _t('shellStatusAttention');
  String get shellStatusOffline => _t('shellStatusOffline');
  String get shellStatusOfflineDetail => _t('shellStatusOfflineDetail');
  String get shellStatusStaleDetail => _t('shellStatusStaleDetail');
  String get openTroubleshooting => _t('openTroubleshooting');
  String get restartRequired => _t('restartRequired');
  String get restartRequiredDetail => _t('restartRequiredDetail');
  String get restartNow => _t('restartNow');
  String get settingsSavedRestartRequired => _t('settingsSavedRestartRequired');
  String get settingsApplied => _t('settingsApplied');
  String get online => _t('online');
  String get offline => _t('offline');
  String get degraded => _t('degraded');
  String get stale => _t('stale');
  String get healthy => _t('healthy');
  String get unhealthy => _t('unhealthy');
  String get unavailable => _t('unavailable');
  String get reachable => _t('reachable');
  String get loaded => _t('loaded');
  String get error => _t('error');
  String get skipped => _t('skipped');
  String get connected => _t('connected');
  String get notConnected => _t('notConnected');
  String get yes => _t('yes');
  String get no => _t('no');
  String get refresh => _t('refresh');
  String get refreshNow => _t('refreshNow');
  String get refreshing => _t('refreshing');
  String get startP2wlan => _t('startP2wlan');
  String get stopP2wlan => _t('stopP2wlan');
  String get daemonWorking => _t('daemonWorking');
  String get cancel => _t('cancel');
  String get back => _t('back');
  String get close => _t('close');
  String get closeWindow => _t('closeWindow');
  String get continueAction => _t('continueAction');
  String get lastDaemonAction => _t('lastDaemonAction');
  String get openConsole => _t('openConsole');
  String get openLogs => _t('openLogs');
  String get quitP2wlan => _t('quitP2wlan');
  String get trayStatus => _t('trayStatus');
  String get devices => _t('devices');
  String get noOnlineDevices => _t('noOnlineDevices');
  String get macosAuthorizationTitle => _t('macosAuthorizationTitle');
  String get macosAuthorizationBody => _t('macosAuthorizationBody');
  String get manualLaunchCommand => _t('manualLaunchCommand');
  String get manualLaunchCommandBody => _t('manualLaunchCommandBody');
  String get copyLaunchCommand => _t('copyLaunchCommand');
  String get homePageSubtitle => _t('homePageSubtitle');
  String get homeNetworkTitle => _t('homeNetworkTitle');
  String get homeJoinedSubtitle => _t('homeJoinedSubtitle');
  String get virtualIpLabel => _t('virtualIpLabel');
  String get homeLoading => _t('homeLoading');
  String get homeStoppedTitle => _t('homeStoppedTitle');
  String get homeStoppedDetail => _t('homeStoppedDetail');
  String get homeUnavailableTitle => _t('homeUnavailableTitle');
  String get homeUnavailableDetail => _t('homeUnavailableDetail');
  String get mobileModeBadge => _t('mobileModeBadge');
  String get mobileModeTitle => _t('mobileModeTitle');
  String get mobileModeDetail => _t('mobileModeDetail');
  String get mobileModeOpenDevices => _t('mobileModeOpenDevices');
  String get statusNormal => _t('statusNormal');
  String get notRunning => _t('notRunning');
  String get checkAgain => _t('checkAgain');
  String get homeStaleNote => _t('homeStaleNote');
  String get viewAllDevices => _t('viewAllDevices');
  String get noDevicesOnline => _t('noDevicesOnline');
  String get noDevicesOnlineDetail => _t('noDevicesOnlineDetail');
  String get networkComponents => _t('networkComponents');
  String get componentControlServer => _t('componentControlServer');
  String get componentOverlayRoute => _t('componentOverlayRoute');
  String get componentPeerConnectivity => _t('componentPeerConnectivity');
  String get componentStatusNormal => _t('componentStatusNormal');
  String get componentStatusDisconnected => _t('componentStatusDisconnected');
  String get componentStatusLeaseLost => _t('componentStatusLeaseLost');
  String get componentStatusConnecting => _t('componentStatusConnecting');
  String get componentStatusError => _t('componentStatusError');
  String get componentStatusUnknown => _t('componentStatusUnknown');
  String get homeIssueTitle => _t('homeIssueTitle');
  String get checkIssues => _t('checkIssues');
  String get manualStartNeeded => _t('manualStartNeeded');
  String get viewCommand => _t('viewCommand');
  String get hideCommand => _t('hideCommand');
  String get onlineDevices => _t('onlineDevices');
  String get needsAttention => _t('needsAttention');
  String get noActionNeeded => _t('noActionNeeded');
  String get issueControlDisconnected => _t('issueControlDisconnected');
  String get issueDeviceLeaseLost => _t('issueDeviceLeaseLost');
  String get issueReauthRequired => _t('issueReauthRequired');
  String get issueRelayDisconnected => _t('issueRelayDisconnected');
  String get localDiagnostics => _t('localDiagnostics');
  String get diagnosticsUrl => _t('diagnosticsUrl');
  String get endpointState => _t('endpointState');
  String get lastRefresh => _t('lastRefresh');
  String get requestDuration => _t('requestDuration');
  String get lastError => _t('lastError');
  String get snapshot => _t('snapshot');
  String get staleSnapshotMessage => _t('staleSnapshotMessage');
  String get snapshotExpired => _t('snapshotExpired');
  String get runtimeSnapshot => _t('runtimeSnapshot');
  String get nodeId => _t('nodeId');
  String get virtualIp => _t('virtualIp');
  String get networkId => _t('networkId');
  String get serviceHealth => _t('serviceHealth');
  String get udpLocalAddr => _t('udpLocalAddr');
  String get relay => _t('relay');
  String get relayRegion => _t('relayRegion');
  String get peers => _t('peers');
  String get peerPaths => _t('peerPaths');
  String get totalPeers => _t('totalPeers');
  String get directPaths => _t('directPaths');
  String get relayPaths => _t('relayPaths');
  String get bytesSent => _t('bytesSent');
  String get bytesReceived => _t('bytesReceived');
  String get natType => _t('natType');
  String get natNetworkType => _t('natNetworkType');
  String get natAutoDetected => _t('natAutoDetected');
  String get natDetectionUnavailable => _t('natDetectionUnavailable');
  String get natDetectionUnavailableDetail =>
      _t('natDetectionUnavailableDetail');
  String get natTypeDetectionInProgress => _t('natTypeDetectionInProgress');
  String get natTypeDetectionInProgressDetail =>
      _t('natTypeDetectionInProgressDetail');
  String get natTypeConservativeFallbackDetail =>
      _t('natTypeConservativeFallbackDetail');
  String get natPublicEndpoint => _t('natPublicEndpoint');
  String get natMappingBehavior => _t('natMappingBehavior');
  String get natFilteringBehavior => _t('natFilteringBehavior');
  String get natConfidence => _t('natConfidence');
  String get natProbabilityTotal => _t('natProbabilityTotal');
  String get natMaxProbability => _t('natMaxProbability');
  String get natTypeProbabilities => _t('natTypeProbabilities');
  String get natGuideTitle => _t('natGuideTitle');
  String get natGuideAction => _t('natGuideAction');
  String get natGuideIntro => _t('natGuideIntro');
  String get speedTest => _t('speedTest');
  String get speedTesting => _t('speedTesting');
  String get speedTestTitle => _t('speedTestTitle');
  String get speedTestTimeline => _t('speedTestTimeline');
  String get speedTestReceiveLoss => _t('speedTestReceiveLoss');
  String get speedTestLossUnavailable => _t('speedTestLossUnavailable');
  String speedTestLossCoverage(int missing, int expected) =>
      _f('speedTestLossCoverage', [missing, expected]);
  String get startSpeedTest => _t('startSpeedTest');
  String get speedTestDuration => _t('speedTestDuration');
  String get speedTestUnavailable => _t('speedTestUnavailable');
  String get speedTestDownload => _t('speedTestDownload');
  String get speedTestUpload => _t('speedTestUpload');
  String get speedTestDownloadRate => _t('speedTestDownloadRate');
  String get speedTestUploadRate => _t('speedTestUploadRate');
  String get speedTestAverageDownload => _t('speedTestAverageDownload');
  String get speedTestAverageUpload => _t('speedTestAverageUpload');
  String get speedTestLocalRtt => _t('speedTestLocalRtt');
  String get speedTestConnectionMeasurements =>
      _t('speedTestConnectionMeasurements');
  String get speedTestPathJitter => _t('speedTestPathJitter');
  String get speedTestTcpDownload => _t('speedTestTcpDownload');
  String get speedTestTcpUpload => _t('speedTestTcpUpload');
  String get speedTestActualElapsed => _t('speedTestActualElapsed');
  String get speedTestSampledPeak => _t('speedTestSampledPeak');
  String get speedTestNoLiveSamples => _t('speedTestNoLiveSamples');
  String get speedTestSamplingHint => _t('speedTestSamplingHint');
  String speedTestMeasuredIntervals(int count) =>
      _t('speedTestMeasuredIntervals').replaceAll('{0}', '$count');
  String get speedTestTransferred => _t('speedTestTransferred');
  String get speedTestElapsed => _t('speedTestElapsed');
  String get retrySpeedTest => _t('retrySpeedTest');
  String get speedTestTooltip => _t('speedTestTooltip');
  String get diagnosticsSubtitle => _t('diagnosticsSubtitle');
  String get systemStatus => _t('systemStatus');
  String get rechecking => _t('rechecking');
  String get openDevices => _t('openDevices');
  String get openSettings => _t('openSettings');
  String get networkAndRoutes => _t('networkAndRoutes');
  String get virtualNetwork => _t('virtualNetwork');
  String get supportTools => _t('supportTools');
  String get diagnosticsOverview => _t('diagnosticsOverview');
  String get healthChecks => _t('healthChecks');
  String get p2wlanService => _t('p2wlanService');
  String get controlService => _t('controlService');
  String get deviceConnections => _t('deviceConnections');
  String get runningNormally => _t('runningNormally');
  String get needsAction => _t('needsAction');
  String get advancedDiagnostics => _t('advancedDiagnostics');
  String get advancedDiagnosticsSubtitle => _t('advancedDiagnosticsSubtitle');
  String get runtimeDetails => _t('runtimeDetails');
  String get healthEndpoint => _t('healthEndpoint');
  String get statusEndpoint => _t('statusEndpoint');
  String get healthEndpointReachable => _t('healthEndpointReachable');
  String get healthEndpointOffline => _t('healthEndpointOffline');
  String get overviewHealthyTitle => _t('overviewHealthyTitle');
  String get overviewHealthyDetail => _t('overviewHealthyDetail');
  String get overviewAttentionTitle => _t('overviewAttentionTitle');
  String get overviewAttentionDetail => _t('overviewAttentionDetail');
  String get overviewUnavailableTitle => _t('overviewUnavailableTitle');
  String get overviewUnavailableDetail => _t('overviewUnavailableDetail');
  String get overviewStaleTitle => _t('overviewStaleTitle');
  String get overviewStaleDetail => _t('overviewStaleDetail');
  String get issueCannotReachService => _t('issueCannotReachService');
  String get issueCannotReachServiceDetail =>
      _t('issueCannotReachServiceDetail');
  String get issueStatusUnavailableTitle => _t('issueStatusUnavailableTitle');
  String get issueStatusUnavailableDetail => _t('issueStatusUnavailableDetail');
  String get issueReauthTitle => _t('issueReauthTitle');
  String get issueReauthDetail => _t('issueReauthDetail');
  String get issueControlServerTitle => _t('issueControlServerTitle');
  String get issueControlServerDetail => _t('issueControlServerDetail');
  String get issueCriticalTaskTitle => _t('issueCriticalTaskTitle');
  String get issueCriticalTaskDetail => _t('issueCriticalTaskDetail');
  String get issueServiceStatusTitle => _t('issueServiceStatusTitle');
  String get issueServiceStatusDetail => _t('issueServiceStatusDetail');
  String get issueStaleDetail => _t('issueStaleDetail');
  String get issueRelayTitle => _t('issueRelayTitle');
  String get issueRelayDetail => _t('issueRelayDetail');
  String get issuePeerPathsDetail => _t('issuePeerPathsDetail');
  String get copyDiagnosticsSummary => _t('copyDiagnosticsSummary');
  String get diagnosticsSummaryCopied => _t('diagnosticsSummaryCopied');
  String get cannotReadLogs => _t('cannotReadLogs');
  String get cannotOpenLogsTitle => _t('cannotOpenLogsTitle');
  String get cannotOpenLogsDetail => _t('cannotOpenLogsDetail');
  String get logsOpened => _t('logsOpened');
  String get summary => _t('summary');
  String get statusLoaded => _t('statusLoaded');
  String get noSnapshot => _t('noSnapshot');
  String get controlConnected => _t('controlConnected');
  String get controlApiReachable => _t('controlApiReachable');
  String get deviceLeaseHealthy => _t('deviceLeaseHealthy');
  String get lastDeviceLeaseSuccess => _t('lastDeviceLeaseSuccess');
  String get reauthRequired => _t('reauthRequired');
  String get udpSockets => _t('udpSockets');
  String get socketPoolActive => _t('socketPoolActive');
  String get relayConnected => _t('relayConnected');
  String get peerCount => _t('peerCount');
  String get healthReason => _t('healthReason');
  String get rawStatusJson => _t('rawStatusJson');
  String get showRawJson => _t('showRawJson');
  String get hideRawJson => _t('hideRawJson');
  String get rawJsonCollapsed => _t('rawJsonCollapsed');
  String get copy => _t('copy');
  String get copied => _t('copied');
  String get copiedDiagnosticsJson => _t('copiedDiagnosticsJson');
  String get diagnosticIssues => _t('diagnosticIssues');
  String get diagnosticNoIssues => _t('diagnosticNoIssues');
  String get platformPermissions => _t('platformPermissions');
  String get protocolAndMtu => _t('protocolAndMtu');
  String get criticalTasks => _t('criticalTasks');
  String get recentDaemonLogs => _t('recentDaemonLogs');
  String get nodesSubtitle => _t('nodesSubtitle');
  String get noPeers => _t('noPeers');
  String get device => _t('device');
  String get peerId => _t('peerId');
  String get state => _t('state');
  String get path => _t('path');
  String get type => _t('type');
  String get route => _t('route');
  String get latency => _t('latency');
  String get localAverageRtt => _t('localAverageRtt');
  String get transferSpeed => _t('transferSpeed');
  String get endpoint => _t('endpoint');
  String get connectionType => _t('connectionType');
  String get direct => _t('direct');
  String get directTrial => _t('directTrial');
  String get probing => _t('probing');
  String get filter => _t('filter');
  String get searchDevicesPlaceholder => _t('searchDevicesPlaceholder');
  String get filterAll => _t('filterAll');
  String get sortByJoinOrder => _t('sortByJoinOrder');
  String get sortByOnlineFirst => _t('sortByOnlineFirst');
  String get sortByName => _t('sortByName');
  String get sortByLatency => _t('sortByLatency');
  String get clearSearch => _t('clearSearch');
  String get clearFilter => _t('clearFilter');
  String get noPeersTitle => _t('noPeersTitle');
  String get noPeersBody => _t('noPeersBody');
  String get noSearchResultsTitle => _t('noSearchResultsTitle');
  String get noSearchResultsBody => _t('noSearchResultsBody');
  String get noFilterResultsTitle => _t('noFilterResultsTitle');
  String get noFilterResultsBody => _t('noFilterResultsBody');
  String get sectionConnection => _t('sectionConnection');
  String get sectionNetwork => _t('sectionNetwork');
  String get sectionDevice => _t('sectionDevice');
  String get sectionIssues => _t('sectionIssues');
  String get sectionActions => _t('sectionActions');
  String get advancedInfo => _t('advancedInfo');
  String get onlineState => _t('onlineState');
  String get lastSeen => _t('lastSeen');
  String get pathDecision => _t('pathDecision');
  String get deviceActions => _t('deviceActions');
  String get viewDetails => _t('viewDetails');
  String get deviceDetails => _t('deviceDetails');
  String get connectionInProgressTitle => _t('connectionInProgressTitle');
  String get connectionInProgressBody => _t('connectionInProgressBody');
  String get deviceUnavailableTitle => _t('deviceUnavailableTitle');
  String get deviceUnavailableBody => _t('deviceUnavailableBody');
  String get connectionNeedsAttentionTitle =>
      _t('connectionNeedsAttentionTitle');
  String get connectionNeedsAttentionBody => _t('connectionNeedsAttentionBody');
  String get technicalDetails => _t('technicalDetails');
  String get hideTechnicalDetails => _t('hideTechnicalDetails');
  String get removeDevice => _t('removeDevice');
  String get copyVirtualIp => _t('copyVirtualIp');
  String get copyPingCommand => _t('copyPingCommand');
  String get renameDevice => _t('renameDevice');
  String get noSelectionHint => _t('noSelectionHint');
  String get settingsSubtitle => _t('settingsSubtitle');
  String get connectionSettings => _t('connectionSettings');
  String get language => _t('language');
  String get languageHelper => _t('languageHelper');
  String get languageSaved => _t('languageSaved');
  String get themeMode => _t('themeMode');
  String get themeModeHelper => _t('themeModeHelper');
  String get themeSystem => _t('themeSystem');
  String get themeLight => _t('themeLight');
  String get themeDark => _t('themeDark');
  String get themeSaved => _t('themeSaved');
  String get diagnosticsEndpoint => _t('diagnosticsEndpoint');
  String get diagnosticsUrlHelper => _t('diagnosticsUrlHelper');
  String get controlServer => _t('controlServer');
  String get authToken => _t('authToken');
  String get authTokenHelper => _t('authTokenHelper');
  String get deviceName => _t('deviceName');
  String get save => _t('save');
  String get restoreDefaultUrl => _t('restoreDefaultUrl');
  String get daemonControl => _t('daemonControl');
  String get daemonControlText => _t('daemonControlText');
  String get diagnosticsUrlSaved => _t('diagnosticsUrlSaved');
  String get diagnosticsUrlNotSaved => _t('diagnosticsUrlNotSaved');
  String get failedToSaveLocalSettings => _t('failedToSaveLocalSettings');
  String get settingsUsername => _t('settingsUsername');
  String get settingsUsernameNotSet => _t('settingsUsernameNotSet');
  String get settingsAccountCached => _t('settingsAccountCached');
  String get settingsAccountEmail => _t('settingsAccountEmail');
  String get settingsAccountEmailHelper => _t('settingsAccountEmailHelper');
  String get settingsUsernameHint => _t('settingsUsernameHint');
  String get settingsUsernameHelper => _t('settingsUsernameHelper');
  String get settingsUsernameLoadError => _t('settingsUsernameLoadError');
  String get settingsUsernameSaved => _t('settingsUsernameSaved');
  String get settingsSaveUsername => _t('settingsSaveUsername');
  String get settingsReloadUsername => _t('settingsReloadUsername');
  String get settingsDeviceGroup => _t('settingsDeviceGroup');
  String get settingsPreferencesGroup => _t('settingsPreferencesGroup');
  String get settingsAccountGroup => _t('settingsAccountGroup');
  String get settingsConnectionGroup => _t('settingsConnectionGroup');
  String get settingsAppVersion => _t('settingsAppVersion');
  String get settingsAboutGroup => _t('settingsAboutGroup');
  String get checkForUpdates => _t('checkForUpdates');
  String get checkingForUpdates => _t('checkingForUpdates');
  String get updateNotChecked => _t('updateNotChecked');
  String get updateUpToDate => _t('updateUpToDate');
  String get updateCheckFailed => _t('updateCheckFailed');
  String get updateDevelopmentBuild => _t('updateDevelopmentBuild');
  String get updateInvalidRelease => _t('updateInvalidRelease');
  String get currentVersionLabel => _t('currentVersionLabel');
  String get latestVersionLabel => _t('latestVersionLabel');
  String get viewNewVersion => _t('viewNewVersion');
  String get updateOpenFailed => _t('updateOpenFailed');
  String get updateBannerTitle => _t('updateBannerTitle');
  String get dismissUpdate => _t('dismissUpdate');
  String get settingsLogsGroup => _t('settingsLogsGroup');
  String get settingsBuildDetails => _t('settingsBuildDetails');
  String get settingsBuildDetailsHint => _t('settingsBuildDetailsHint');
  String get settingsNativeBuildInfo => _t('settingsNativeBuildInfo');
  String get settingsNativeBuildInfoLoading =>
      _t('settingsNativeBuildInfoLoading');
  String get nativeEngineVersionLabel => _t('nativeEngineVersionLabel');
  String get nativeTargetLabel => _t('nativeTargetLabel');
  String get nativeArchLabel => _t('nativeArchLabel');
  String get nativeAbiVersionLabel => _t('nativeAbiVersionLabel');
  String get settingsVpnEngineStatus => _t('settingsVpnEngineStatus');
  String get settingsVpnEngineStatusLoading =>
      _t('settingsVpnEngineStatusLoading');
  String get vpnEngineStatusLabel => _t('vpnEngineStatusLabel');
  String get vpnEngineRevisionLabel => _t('vpnEngineRevisionLabel');
  String get vpnEngineGenerationLabel => _t('vpnEngineGenerationLabel');
  String get vpnEngineUpdatedAtLabel => _t('vpnEngineUpdatedAtLabel');
  String get vpnEngineCodeLabel => _t('vpnEngineCodeLabel');
  String get settingsCopyDetails => _t('settingsCopyDetails');
  String get settingsUndo => _t('settingsUndo');
  String get settingsReconnectImpact => _t('settingsReconnectImpact');
  String get settingsDiagnosticsStoppedHint =>
      _t('settingsDiagnosticsStoppedHint');
  String get settingsConnectionHint => _t('settingsConnectionHint');
  String get settingsSectionGeneral => _t('settingsSectionGeneral');
  String get settingsSectionAccountNetwork =>
      _t('settingsSectionAccountNetwork');
  String get settingsSectionAdvancedNetwork =>
      _t('settingsSectionAdvancedNetwork');
  String get settingsCategoryApplication => _t('settingsCategoryApplication');
  String get unsavedChanges => _t('unsavedChanges');
  String get relaySubsection => _t('relaySubsection');
  String get saveChanges => _t('saveChanges');
  String get saveChangesRestartRequired => _t('saveChangesRestartRequired');
  String get disclosureExpand => _t('disclosureExpand');
  String get deviceNameHelper => _t('deviceNameHelper');
  String get closeBehavior => _t('closeBehavior');
  String get closeBehaviorHelper => _t('closeBehaviorHelper');
  String get closeBehaviorKeepRunning => _t('closeBehaviorKeepRunning');
  String get closeBehaviorReleaseUi => _t('closeBehaviorReleaseUi');
  String get closeBehaviorReleaseUiHelper => _t('closeBehaviorReleaseUiHelper');
  String get liteTrayReleaseBlockedNotice => _t('liteTrayReleaseBlockedNotice');
  String get liteTrayReleaseFailedNotice => _t('liteTrayReleaseFailedNotice');
  String get credentialSectionTitle => _t('credentialSectionTitle');
  String get credentialSaved => _t('credentialSaved');
  String get credentialNotSaved => _t('credentialNotSaved');
  String get changeCredential => _t('changeCredential');
  String get hideCredential => _t('hideCredential');
  String get credentialChangeHelper => _t('credentialChangeHelper');
  String get advancedNetworkSubtitle => _t('advancedNetworkSubtitle');
  String get interfaceName => _t('interfaceName');
  String get mtuHelper => _t('mtuHelper');
  String get udpBind => _t('udpBind');
  String get udpAdvertise => _t('udpAdvertise');
  String get udpAdvertiseHelper => _t('udpAdvertiseHelper');
  String get socketPool => _t('socketPool');
  String get transportOverridesTitle => _t('transportOverridesTitle');
  String get transportOverridesDescription =>
      _t('transportOverridesDescription');
  String get transportInherit => _t('transportInherit');
  String get transportAuto => _t('transportAuto');
  String get transportOn => _t('transportOn');
  String get transportOff => _t('transportOff');
  String get transportFec => _t('transportFec');
  String get transportFecHelper => _t('transportFecHelper');
  String get transportFecLight => _t('transportFecLight');
  String get transportFecStrong => _t('transportFecStrong');
  String get transportCompression => _t('transportCompression');
  String get transportCompressionHelper => _t('transportCompressionHelper');
  String get transportQos => _t('transportQos');
  String get transportQosHelper => _t('transportQosHelper');
  String get socketPoolHelper => _t('socketPoolHelper');
  String get socketPoolOff => _t('socketPoolOff');
  String get socketPool2 => _t('socketPool2');
  String get socketPool3 => _t('socketPool3');
  String get socketPool4 => _t('socketPool4');
  String get relayCandidates => _t('relayCandidates');
  String get relayCandidatesHelper => _t('relayCandidatesHelper');
  String get developerSectionSubtitle => _t('developerSectionSubtitle');
  String get localService => _t('localService');
  String get daemonRunning => _t('daemonRunning');
  String get daemonStopped => _t('daemonStopped');
  String get localSettingsFileLabel => _t('localSettingsFileLabel');
  String get clientBuildIdentity => _t('clientBuildIdentity');
  String get daemonBuildIdentity => _t('daemonBuildIdentity');
  String get clientLogFileLabel => _t('clientLogFileLabel');
  String get daemonLogFileLabel => _t('daemonLogFileLabel');
  String get uploadCurrentSessionLogs => _t('uploadCurrentSessionLogs');
  String get uploadingLogs => _t('uploadingLogs');
  String get uploadLogsTitle => _t('uploadLogsTitle');
  String get uploadLogsBody => _t('uploadLogsBody');
  String get uploadLogsConfirm => _t('uploadLogsConfirm');
  String get logsUploadFailed => _t('logsUploadFailed');
  String get logsUploadRequiresLogin => _t('logsUploadRequiresLogin');
  String get buildCommitLabel => _t('buildCommitLabel');
  String get buildIdLabel => _t('buildIdLabel');
  String get buildDirtyLabel => _t('buildDirtyLabel');
  String get buildDiffHashLabel => _t('buildDiffHashLabel');
  String get buildProfileLabel => _t('buildProfileLabel');
  String get protocolProfileLabel => _t('protocolProfileLabel');
  String get statusOk => _t('statusOk');
  String get statusWarn => _t('statusWarn');
  String get restartWillApplyLater => _t('restartWillApplyLater');
  String get loginSubtitleDesktop => _t('loginSubtitleDesktop');
  String get loginSubtitleMobile => _t('loginSubtitleMobile');
  String get email => _t('email');
  String get password => _t('password');
  String get signIn => _t('signIn');
  String get signingIn => _t('signingIn');
  String get createAccount => _t('createAccount');
  String get creatingAccount => _t('creatingAccount');
  String get noAccountYet => _t('noAccountYet');
  String get alreadyHaveAccount => _t('alreadyHaveAccount');
  String get loginServerAddress => _t('loginServerAddress');
  String get loginServerRequiredTitle => _t('loginServerRequiredTitle');
  String get loginServerRequiredHelper => _t('loginServerRequiredHelper');
  String get showPassword => _t('showPassword');
  String get hidePassword => _t('hidePassword');
  String get loginIdentifier => _t('loginIdentifier');
  String get loginErrorEmailRequired => _t('loginErrorEmailRequired');
  String get loginErrorPasswordTooShort => _t('loginErrorPasswordTooShort');
  String get loginErrorInvalidServerTitle => _t('loginErrorInvalidServerTitle');
  String get loginErrorInvalidServerBody => _t('loginErrorInvalidServerBody');
  String get loginFailedTitle => _t('loginFailedTitle');
  String get loginErrorAuthenticationBody => _t('loginErrorAuthenticationBody');
  String get loginErrorAccountExistsBody => _t('loginErrorAccountExistsBody');
  String get loginErrorRegistrationFailedBody =>
      _t('loginErrorRegistrationFailedBody');
  String get loginErrorRateLimitedBody => _t('loginErrorRateLimitedBody');
  String get loginErrorTlsTitle => _t('loginErrorTlsTitle');
  String get loginErrorTlsBody => _t('loginErrorTlsBody');
  String get runtimeControlPermissionDenied =>
      _t('runtimeControlPermissionDenied');
  String get runtimeLogUploadUnauthorized => _t('runtimeLogUploadUnauthorized');
  String get runtimeLogUploadForbidden => _t('runtimeLogUploadForbidden');
  String get runtimeLogUploadTooLarge => _t('runtimeLogUploadTooLarge');
  String get runtimeControlUnsupported => _t('runtimeControlUnsupported');
  String get runtimeControlBadResponse => _t('runtimeControlBadResponse');
  String get loginErrorNetworkTitle => _t('loginErrorNetworkTitle');
  String get loginErrorNetworkBody => _t('loginErrorNetworkBody');
  String get loginErrorTimeoutBody => _t('loginErrorTimeoutBody');
  String get loginErrorServerBody => _t('loginErrorServerBody');
  String get onboardingTitle => _t('onboardingTitle');
  String get onboardingSubtitle => _t('onboardingSubtitle');
  String get onboardingStepPermission => _t('onboardingStepPermission');
  String get onboardingStepStart => _t('onboardingStepStart');
  String get onboardingStepVirtualIp => _t('onboardingStepVirtualIp');
  String get onboardingStepDiscover => _t('onboardingStepDiscover');
  String get onboardingStepDone => _t('onboardingStepDone');
  String get onboardingAuthTitle => _t('onboardingAuthTitle');
  String get onboardingAuthSubtitle => _t('onboardingAuthSubtitle');
  String get onboardingPermissionTitle => _t('onboardingPermissionTitle');
  String get onboardingPermissionSubtitle => _t('onboardingPermissionSubtitle');
  String get onboardingDaemonTitle => _t('onboardingDaemonTitle');
  String get onboardingDaemonSubtitle => _t('onboardingDaemonSubtitle');
  String get onboardingVirtualIpTitle => _t('onboardingVirtualIpTitle');
  String get onboardingVirtualIpSubtitle => _t('onboardingVirtualIpSubtitle');
  String get onboardingDiscoverTitle => _t('onboardingDiscoverTitle');
  String get onboardingDiscoverSubtitle => _t('onboardingDiscoverSubtitle');
  String get onboardingReadyTitle => _t('onboardingReadyTitle');
  String get onboardingReadySubtitle => _t('onboardingReadySubtitle');
  String get onboardingPermissionSatisfied =>
      _t('onboardingPermissionSatisfied');
  String get onboardingPermissionNeeded => _t('onboardingPermissionNeeded');
  String get onboardingTunAvailable => _t('onboardingTunAvailable');
  String get onboardingTunRuntimeVerify => _t('onboardingTunRuntimeVerify');
  String get onboardingTunUnavailable => _t('onboardingTunUnavailable');
  String get onboardingRoutesAvailable => _t('onboardingRoutesAvailable');
  String get onboardingRoutesRuntimeVerify =>
      _t('onboardingRoutesRuntimeVerify');
  String get onboardingRoutesUnavailable => _t('onboardingRoutesUnavailable');
  String get onboardingGrantContinue => _t('onboardingGrantContinue');
  String get onboardingFinish => _t('onboardingFinish');
  String get onboardingConnecting => _t('onboardingConnecting');
  String get onboardingSkip => _t('onboardingSkip');
  String get onboardingCompleteFailed => _t('onboardingCompleteFailed');
  String get onboardingStartFailed => _t('onboardingStartFailed');
  String get windowsUacCancelled => _t('windowsUacCancelled');
  String get windowsUacLaunchFailed => _t('windowsUacLaunchFailed');
  String get administratorAuthorizationCancelled =>
      _t('administratorAuthorizationCancelled');
  String get administratorLaunchFailed => _t('administratorLaunchFailed');
  String get clientDaemonBuildMismatch => _t('clientDaemonBuildMismatch');
  String get windowsPidMarkerFailed => _t('windowsPidMarkerFailed');
  String get daemonExitedDuringStartup => _t('daemonExitedDuringStartup');
  String get daemonStartupConfigInvalid => _t('daemonStartupConfigInvalid');
  String get daemonBinaryLoadFailed => _t('daemonBinaryLoadFailed');
  String get daemonAclFailure => _t('daemonAclFailure');
  String get daemonTokenAccessFailed => _t('daemonTokenAccessFailed');
  String get daemonNotElevated => _t('daemonNotElevated');
  String get daemonAuthFailed => _t('daemonAuthFailed');
  String get daemonWintunDllMissing => _t('daemonWintunDllMissing');
  String get daemonWintunLoadFailed => _t('daemonWintunLoadFailed');
  String get daemonWintunAdapterCreateFailed =>
      _t('daemonWintunAdapterCreateFailed');
  String get daemonWintunAdapterOpenFailed =>
      _t('daemonWintunAdapterOpenFailed');
  String get daemonIpConfigFailed => _t('daemonIpConfigFailed');
  String get daemonMtuConfigFailed => _t('daemonMtuConfigFailed');
  String get daemonWintunSessionFailed => _t('daemonWintunSessionFailed');
  String get daemonRouteConflict => _t('daemonRouteConflict');
  String get daemonRouteInstallFailed => _t('daemonRouteInstallFailed');
  String get daemonDiagnosticsBindFailed => _t('daemonDiagnosticsBindFailed');
  String get daemonStaleCleanupFailed => _t('daemonStaleCleanupFailed');
  String get startupInterface => _t('startupInterface');
  String get startupMtu => _t('startupMtu');
  String get virtualAdapter => _t('virtualAdapter');
  String get virtualNetworkUp => _t('virtualNetworkUp');
  String get virtualNetworkDown => _t('virtualNetworkDown');
  String get routeUnknown => _t('routeUnknown');
  String get subnetRouting => _t('subnetRouting');
  String get subnetUnsupported => _t('subnetUnsupported');
  String get subnetDisabled => _t('subnetDisabled');
  String get subnetWaiting => _t('subnetWaiting');
  String get subnetActive => _t('subnetActive');
  String get subnetPermission => _t('subnetPermission');
  String get subnetUnsupportedDetail => _t('subnetUnsupportedDetail');
  String get subnetDisabledDetail => _t('subnetDisabledDetail');
  String get subnetWaitingDetail => _t('subnetWaitingDetail');
  String subnetClientDetail(String gateway) =>
      _f('subnetClientDetail', [gateway]);
  String get subnetGatewayDetail => _t('subnetGatewayDetail');
  String get subnetConflictDetail => _t('subnetConflictDetail');
  String get subnetLocalConflictDetail => _t('subnetLocalConflictDetail');
  String get subnetVpnConflictDetail => _t('subnetVpnConflictDetail');
  String get subnetOfflineDetail => _t('subnetOfflineDetail');
  String get subnetStaleDetail => _t('subnetStaleDetail');
  String get subnetPermissionDetail => _t('subnetPermissionDetail');
  String get subnetUnavailable => _t('subnetUnavailable');
  String subnetUnavailableOnlineDetail(String gateway) =>
      _f('subnetUnavailableOnlineDetail', [gateway]);
  String get subnetUnavailableUnknownDetail =>
      _t('subnetUnavailableUnknownDetail');
  String get subnetGatewayUnavailableDetail =>
      _t('subnetGatewayUnavailableDetail');
  String get subnetSessionWaitingDetail => _t('subnetSessionWaitingDetail');
  String get subnetGatewayWaitingDetail => _t('subnetGatewayWaitingDetail');
  String get subnetHttpsDetail => _t('subnetHttpsDetail');
  String get subnetForbiddenDetail => _t('subnetForbiddenDetail');
  String get subnetSessionInvalidDetail => _t('subnetSessionInvalidDetail');
  String get subnetLanInterfaceDetail => _t('subnetLanInterfaceDetail');
  String get subnetInvalidGatewayDetail => _t('subnetInvalidGatewayDetail');
  String get subnetInvalidPrefixDetail => _t('subnetInvalidPrefixDetail');
  String get subnetAccountConflictDetail => _t('subnetAccountConflictDetail');
  String get subnetServerUnsupportedDetail =>
      _t('subnetServerUnsupportedDetail');
  String get subnetInvalidCatalogDetail => _t('subnetInvalidCatalogDetail');
  String get routeInstalled => _t('routeInstalled');
  String get routeConflict => _t('routeConflict');
  String get routeMissing => _t('routeMissing');
  String get routeDestination => _t('routeDestination');
  String get routeExpectedInterface => _t('routeExpectedInterface');
  String get routeActualInterface => _t('routeActualInterface');
  String get routeDetail => _t('routeDetail');
  String get routeNotRead => _t('routeNotRead');
  String get checkRoutes => _t('checkRoutes');
  String get repairRoutes => _t('repairRoutes');
  String get noFixNeeded => _t('noFixNeeded');
  String get restartNetworkService => _t('restartNetworkService');
  String get tunnelRouteAlreadyInstalled => _t('tunnelRouteAlreadyInstalled');
  String get tunnelRouteRepairFailed => _t('tunnelRouteRepairFailed');
  String get tunnelRestartFailed => _t('tunnelRestartFailed');
  String get removeDeviceConfirmation => _t('removeDeviceConfirmation');
  String get deviceNameRequired => _t('deviceNameRequired');
  String get editThisDevice => _t('editThisDevice');
  String get editDeviceButton => _t('editDeviceButton');
  String get requestedVirtualIp => _t('requestedVirtualIp');
  String get requestedVirtualIpHelper => _t('requestedVirtualIpHelper');
  String get virtualIpFormatHint => _t('virtualIpFormatHint');
  String get version => _t('version');
  String get thisDeviceTitle => _t('thisDeviceTitle');
  String get controlSyncReady => _t('controlSyncReady');
  String get savedLocally => _t('savedLocally');
  String get directTypePublic => _t('directTypePublic');
  String get directTypeLan => _t('directTypeLan');
  String get directTypeOverlay => _t('directTypeOverlay');
  String get controlServerHelper => _t('controlServerHelper');
  String get networkIdHelper => _t('networkIdHelper');
  String get requestedVirtualIpHelperSettings =>
      _t('requestedVirtualIpHelperSettings');
  String get localServiceSubtitle => _t('localServiceSubtitle');
  String get discardSettingsTitle => _t('discardSettingsTitle');
  String get discardSettingsBody => _t('discardSettingsBody');
  String get continueEditing => _t('continueEditing');
  String get discardChanges => _t('discardChanges');
  String get deviceSaveFailed => _t('deviceSaveFailed');
  String get deviceRenameFailed => _t('deviceRenameFailed');
  String get permCheckTitleGeneric => _t('permCheckTitleGeneric');
  String get permCheckEuid => _t('permCheckEuid');
  String get permCheckTunNode => _t('permCheckTunNode');
  String get permCheckDevNetTun => _t('permCheckDevNetTun');
  String get permCheckDaemonCap => _t('permCheckDaemonCap');
  String get permCheckAdmin => _t('permCheckAdmin');
  String get permCheckWintun => _t('permCheckWintun');
  String get permCheckPlatform => _t('permCheckPlatform');
  String get shellStatusRoomsConnected => _t('shellStatusRoomsConnected');
  String get stopDaemonBeforeDiagnosticsUrl =>
      _t('stopDaemonBeforeDiagnosticsUrl');
  String get mtuInvalidInteger => _t('mtuInvalidInteger');
  String get roomsTitle => _t('roomsTitle');
  String get roomsRefreshTooltip => _t('roomsRefreshTooltip');
  String get roomsCreate => _t('roomsCreate');
  String get roomsJoin => _t('roomsJoin');
  String get roomsPasteInvite => _t('roomsPasteInvite');
  String get roomsLimitReachedHint => _t('roomsLimitReachedHint');
  String get roomsBackToList => _t('roomsBackToList');
  String get roomsDismissNotice => _t('roomsDismissNotice');
  String get roomsEmptyList => _t('roomsEmptyList');
  String get roomsEmptyParallelHint => _t('roomsEmptyParallelHint');
  String get roomsEmptySingleHint => _t('roomsEmptySingleHint');
  String get roomsOnlineTotalLabel => _t('roomsOnlineTotalLabel');
  String get roomsOwnerLatencyLabel => _t('roomsOwnerLatencyLabel');
  String get roomsOwnerLatencyTooltip => _t('roomsOwnerLatencyTooltip');
  String get roomsLockedTooltip => _t('roomsLockedTooltip');
  String get roomsLinkInfoStale => _t('roomsLinkInfoStale');
  String get roomsIamOwner => _t('roomsIamOwner');
  String get roomsConnectToMeasure => _t('roomsConnectToMeasure');
  String get roomsPendingRefresh => _t('roomsPendingRefresh');
  String get roomsOwnerOffline => _t('roomsOwnerOffline');
  String get roomsNotMeasured => _t('roomsNotMeasured');
  String get roomsSingleActiveWarning => _t('roomsSingleActiveWarning');
  String get roomsDisconnect => _t('roomsDisconnect');
  String get roomsReconnect => _t('roomsReconnect');
  String get roomsConnect => _t('roomsConnect');
  String get roomsCopyCode => _t('roomsCopyCode');
  String get roomsCodeCopied => _t('roomsCodeCopied');
  String get roomsLeave => _t('roomsLeave');
  String get roomsGenerateInvite => _t('roomsGenerateInvite');
  String get roomsHintReconnectParallel => _t('roomsHintReconnectParallel');
  String get roomsHintCurrentNetwork => _t('roomsHintCurrentNetwork');
  String get roomsHintJoinedConnect => _t('roomsHintJoinedConnect');
  String get roomsPlatformCannotConnect => _t('roomsPlatformCannotConnect');
  String get roomsAutoConnect => _t('roomsAutoConnect');
  String get roomsAutoConnectSubtitle => _t('roomsAutoConnectSubtitle');
  String get roomsApprovalTitle => _t('roomsApprovalTitle');
  String get roomsApprovalSubtitle => _t('roomsApprovalSubtitle');
  String get roomsLockJoiningTitle => _t('roomsLockJoiningTitle');
  String get roomsLockJoiningSubtitle => _t('roomsLockJoiningSubtitle');
  String get roomsSettingsTitle => _t('roomsSettingsTitle');
  String get roomsRename => _t('roomsRename');
  String get roomsChangePassword => _t('roomsChangePassword');
  String get roomsDisband => _t('roomsDisband');
  String get roomsInvitesTitle => _t('roomsInvitesTitle');
  String get roomsInvitesEmpty => _t('roomsInvitesEmpty');
  String get roomsRevokeInvite => _t('roomsRevokeInvite');
  String get roomsRevokeInviteConfirm => _t('roomsRevokeInviteConfirm');
  String get roomsBannedTitle => _t('roomsBannedTitle');
  String get roomsBannedMember => _t('roomsBannedMember');
  String get roomsUnban => _t('roomsUnban');
  String get roomsUnbanConfirm => _t('roomsUnbanConfirm');
  String get roomsConfirmAction => _t('roomsConfirmAction');

  // Extra 0-argument getters
  String get traditionalChinese => _t('traditionalChinese');
  String get japanese => _t('japanese');
  String get korean => _t('korean');
  String get menu => _t('menu');
  String get copiedLaunchCommand => _t('copiedLaunchCommand');
  String get settingsDeveloperHint => _t('settingsDeveloperHint');
  String get settingsSectionDeveloperDiagnostics =>
      _t('settingsSectionDeveloperDiagnostics');
  String get disclosureCollapse => _t('disclosureCollapse');
  String get closeBehaviorStopAndQuit => _t('closeBehaviorStopAndQuit');
  String get signOut => _t('signOut');
  String get advancedNetworkInactiveHint => _t('advancedNetworkInactiveHint');
  String get settingsSubtitleAccountNetwork =>
      _t('settingsSubtitleAccountNetwork');
  String get loginErrorUnknownTitle => _t('loginErrorUnknownTitle');
  String get daemonStartupTimeout => _t('daemonStartupTimeout');
  String get daemonRestartedReinstall => _t('daemonRestartedReinstall');
  String get removeDeviceOfflineHint => _t('removeDeviceOfflineHint');
  String get settingsSaveFailed => _t('settingsSaveFailed');
  String get deviceRemoveFailed => _t('deviceRemoveFailed');
  String get logExcerptCopied => _t('logExcerptCopied');
  String get daemonOperationFailed => _t('daemonOperationFailed');
  String get roomsSection => _t('roomsSection');
  String get diagnosticsUrlRequired => _t('diagnosticsUrlRequired');
  String get diagnosticsUrlScheme => _t('diagnosticsUrlScheme');
  String get diagnosticsUrlHost => _t('diagnosticsUrlHost');
  String get diagnosticsUrlLoopback => _t('diagnosticsUrlLoopback');
  String get settingsNetworkIdRequiredModel =>
      _t('settingsNetworkIdRequiredModel');
  String get settingsOverlayCidrRequiredModel =>
      _t('settingsOverlayCidrRequiredModel');
  String get settingsMtuRangeModel => _t('settingsMtuRangeModel');
  String get settingsUdpBindModel => _t('settingsUdpBindModel');
  String get settingsUdpAdvertiseModel => _t('settingsUdpAdvertiseModel');
  String get settingsUdpAdvertiseZeroModel =>
      _t('settingsUdpAdvertiseZeroModel');
  String get settingsSocketPoolModel => _t('settingsSocketPoolModel');
  String get settingsCloseBehaviorInvalidModel =>
      _t('settingsCloseBehaviorInvalidModel');
  String get settingsControlServerSchemeModel =>
      _t('settingsControlServerSchemeModel');
  String get settingsControlServerHostModel =>
      _t('settingsControlServerHostModel');
  String get localAuthCredentialsUnavailable =>
      _t('localAuthCredentialsUnavailable');
  String get healthEndpointOfflineUnreadable =>
      _t('healthEndpointOfflineUnreadable');
  String get statusSkippedHealthOffline => _t('statusSkippedHealthOffline');
  String get statusSkippedHealthFailed => _t('statusSkippedHealthFailed');
  String get trayDisconnectRoom => _t('trayDisconnectRoom');
  String get shellHomeTitle => _t('shellHomeTitle');
  String get shellHomeSubtitle => _t('shellHomeSubtitle');
  String get shellDevicesSubtitle => _t('shellDevicesSubtitle');
  String get shellRoomsSubtitle => _t('shellRoomsSubtitle');
  String get shellSettingsSubtitle => _t('shellSettingsSubtitle');
  String get signInAgain => _t('signInAgain');
  String get reauthSubtitle => _t('reauthSubtitle');
  String get loginNetworkBusy => _t('loginNetworkBusy');
  String get credentialSaveRestoreFailed => _t('credentialSaveRestoreFailed');
  String get themeSwitchTooltip => _t('themeSwitchTooltip');
  String get languageSelectorTooltip => _t('languageSelectorTooltip');
  String get sessionBusyAccountChange => _t('sessionBusyAccountChange');
  String get sessionStopFailedAccountUnchanged =>
      _t('sessionStopFailedAccountUnchanged');
  String get settingsSyncLocalEngineFailed =>
      _t('settingsSyncLocalEngineFailed');
  String get settingsLoadLocalFailed => _t('settingsLoadLocalFailed');
  String get settingsAccountChangedUnsaved =>
      _t('settingsAccountChangedUnsaved');
  String get settingsRequireServerAndSignIn =>
      _t('settingsRequireServerAndSignIn');
  String get settingsRequireSignIn => _t('settingsRequireSignIn');
  String get settingsSessionExpiredReconnect =>
      _t('settingsSessionExpiredReconnect');
  String get settingsDeviceNameRequiredDraft =>
      _t('settingsDeviceNameRequiredDraft');
  String get settingsServerUrlInvalidDraft =>
      _t('settingsServerUrlInvalidDraft');
  String get settingsServerCredentialNeededDraft =>
      _t('settingsServerCredentialNeededDraft');
  String get settingsNetworkIdRequiredDraft =>
      _t('settingsNetworkIdRequiredDraft');
  String get settingsVirtualIpInvalidDraft =>
      _t('settingsVirtualIpInvalidDraft');
  String get settingsMtuInvalidDraft => _t('settingsMtuInvalidDraft');
  String get settingsOverlayCidrInvalidDraft =>
      _t('settingsOverlayCidrInvalidDraft');
  String get settingsUdpBindInvalidDraft => _t('settingsUdpBindInvalidDraft');
  String get settingsUdpAdvertiseInvalidDraft =>
      _t('settingsUdpAdvertiseInvalidDraft');
  String get statusRemoteDeviceBlockedOrPaused =>
      _t('statusRemoteDeviceBlockedOrPaused');
  String get statusAccountLeftOrRemoved => _t('statusAccountLeftOrRemoved');
  String get harmonyPublishConfigFailed => _t('harmonyPublishConfigFailed');
  String get startupConfigChangedRetry => _t('startupConfigChangedRetry');
  String get settingsStartupWindowTitle => _t('settingsStartupWindowTitle');
  String get settingsLaunchAtLogin => _t('settingsLaunchAtLogin');
  String get settingsAutoStartPersonalNetwork =>
      _t('settingsAutoStartPersonalNetwork');
  String get settingsAutoStartPersonalNetworkHelper =>
      _t('settingsAutoStartPersonalNetworkHelper');
  String get settingsAutoStartPersonalNetworkError =>
      _t('settingsAutoStartPersonalNetworkError');
  String get settingsLaunchAtLoginHelper => _t('settingsLaunchAtLoginHelper');
  String get settingsLaunchAtLoginReadError =>
      _t('settingsLaunchAtLoginReadError');
  String get settingsLaunchAtLoginUpdateError =>
      _t('settingsLaunchAtLoginUpdateError');
  String get settingsAllowRemoteWake => _t('settingsAllowRemoteWake');
  String get settingsAllowRemoteWakeHelper =>
      _t('settingsAllowRemoteWakeHelper');
  String get settingsRemoteWakeSaveError => _t('settingsRemoteWakeSaveError');
  String get settingsSavingChanges => _t('settingsSavingChanges');
  String get settingsSavingEllipsis => _t('settingsSavingEllipsis');
  String get settingsReconnectInterruptsBriefly =>
      _t('settingsReconnectInterruptsBriefly');
  String get settingsSwitchPages => _t('settingsSwitchPages');
  String get settingsCategories => _t('settingsCategories');
  String get settingsSwitchCategory => _t('settingsSwitchCategory');
  String get settingsNavSubtitleGeneral => _t('settingsNavSubtitleGeneral');
  String get settingsNavSubtitleAccount => _t('settingsNavSubtitleAccount');
  String get settingsNavSubtitleAdvanced => _t('settingsNavSubtitleAdvanced');
  String get settingsNavSubtitleDeveloper => _t('settingsNavSubtitleDeveloper');
  String get settingsSummaryDefaultAuto => _t('settingsSummaryDefaultAuto');
  String get settingsSignedIn => _t('settingsSignedIn');
  String get settingsNotSignedIn => _t('settingsNotSignedIn');
  String get settingsNoServerConfigured => _t('settingsNoServerConfigured');
  String get settingsVersionUnavailable => _t('settingsVersionUnavailable');
  String get settingsUsernameInvalidError => _t('settingsUsernameInvalidError');
  String get settingsUsernameSaveError => _t('settingsUsernameSaveError');
  String get onboardingRefreshFailed => _t('onboardingRefreshFailed');
  String get onboardingServerOrAccount => _t('onboardingServerOrAccount');
  String get onboardingLocalServiceRunning =>
      _t('onboardingLocalServiceRunning');
  String get onboardingWaitingVirtualIpLongHint =>
      _t('onboardingWaitingVirtualIpLongHint');
  String get onboardingWaitingVirtualIpNextHint =>
      _t('onboardingWaitingVirtualIpNextHint');
  String get homeConnectConfiguredRoom => _t('homeConnectConfiguredRoom');
  String get homePersonalLegacyOccupied => _t('homePersonalLegacyOccupied');
  String get homeStartPersonalNetwork => _t('homeStartPersonalNetwork');
  String get homeChooseRoom => _t('homeChooseRoom');
  String get colonSeparator => _t('colonSeparator');
  String get semicolonSeparator => _t('semicolonSeparator');
  String get homeConnectionNeedsReview => _t('homeConnectionNeedsReview');
  String get homeConnectionDetails => _t('homeConnectionDetails');
  String get homeConnectionDiagnostics => _t('homeConnectionDiagnostics');
  String get homePrimaryNetworkSession => _t('homePrimaryNetworkSession');
  String get homeSelectDiagnosticDeviceTooltip =>
      _t('homeSelectDiagnosticDeviceTooltip');
  String get homeCurrentPath => _t('homeCurrentPath');
  String get homeLatestRtt => _t('homeLatestRtt');
  String get homeJitter => _t('homeJitter');
  String get homePacketLoss => _t('homePacketLoss');
  String get homeHolePunching => _t('homeHolePunching');
  String get homeRelayFallbackReason => _t('homeRelayFallbackReason');
  String get homeRecentConnectionEvents => _t('homeRecentConnectionEvents');
  String get eventIdle => _t('eventIdle');
  String get eventValidating => _t('eventValidating');
  String get eventDirectTimeout => _t('eventDirectTimeout');
  String get eventPeerOnline => _t('eventPeerOnline');
  String get eventPeerLeft => _t('eventPeerLeft');
  String get eventDirectProbeStarted => _t('eventDirectProbeStarted');
  String get eventDirectValidationStarted => _t('eventDirectValidationStarted');
  String get eventDirectCommitted => _t('eventDirectCommitted');
  String get eventDirectProbeFailed => _t('eventDirectProbeFailed');
  String get eventDirectPathFailed => _t('eventDirectPathFailed');
  String get eventRelayUsable => _t('eventRelayUsable');
  String get eventRelayPeerConfirmed => _t('eventRelayPeerConfirmed');
  String get eventRelayHealthSampled => _t('eventRelayHealthSampled');
  String get eventRelayPathFailed => _t('eventRelayPathFailed');
  String get eventNetworkChanged => _t('eventNetworkChanged');
  String get homeLiveMetrics => _t('homeLiveMetrics');
  String get homeDeviceUnit => _t('homeDeviceUnit');
  String get homeCurrentScopeOnline => _t('homeCurrentScopeOnline');
  String get homeP2pDirect => _t('homeP2pDirect');
  String get homePeerToPeerPath => _t('homePeerToPeerPath');
  String get homeRelayLabel => _t('homeRelayLabel');
  String get homeUsingRelayPath => _t('homeUsingRelayPath');
  String get homeNoRelayPaths => _t('homeNoRelayPaths');
  String get homeLiveTraffic => _t('homeLiveTraffic');
  String get homeAwaitingRateSamples => _t('homeAwaitingRateSamples');
  String get homeTrafficChartHint => _t('homeTrafficChartHint');
  String get homeTrafficLastMinute => _t('homeTrafficLastMinute');
  String get homeLiveTrafficTooltip => _t('homeLiveTrafficTooltip');
  String get homeMedianRtt => _t('homeMedianRtt');
  String get homeRecentVerifiedSamples => _t('homeRecentVerifiedSamples');
  String get trafficUpload => _t('trafficUpload');
  String get trafficDownload => _t('trafficDownload');
  String get trafficUploaded => _t('trafficUploaded');
  String get trafficDownloaded => _t('trafficDownloaded');
  String get trafficTotal => _t('trafficTotal');
  String get trafficLastRecorded => _t('trafficLastRecorded');
  String get trafficUsage => _t('trafficUsage');
  String get trafficCurrentSessionTotal => _t('trafficCurrentSessionTotal');
  String get trafficDetails => _t('trafficDetails');
  String get trafficSavedTotal => _t('trafficSavedTotal');
  String get homeDisconnectRoom => _t('homeDisconnectRoom');
  String get homeJoinOrCreateRoom => _t('homeJoinOrCreateRoom');
  String get homeConnectRoom => _t('homeConnectRoom');
  String get homeChooseRoomInvite => _t('homeChooseRoomInvite');
  String get homeInviteDevice => _t('homeInviteDevice');
  String get homeMainNetwork => _t('homeMainNetwork');
  String get homeCurrentNetwork => _t('homeCurrentNetwork');
  String get homeConnectingP2wlan => _t('homeConnectingP2wlan');
  String get homeDisconnectingP2wlan => _t('homeDisconnectingP2wlan');
  String get homeLocalNetworkConnected => _t('homeLocalNetworkConnected');
  String get homeLastKnownConnection => _t('homeLastKnownConnection');
  String get homeP2wlanStopped => _t('homeP2wlanStopped');
  String get homeResolveThisRoom => _t('homeResolveThisRoom');
  String get homeConnectToSeeOnlineDevices =>
      _t('homeConnectToSeeOnlineDevices');
  String get homeInviteDeviceHint => _t('homeInviteDeviceHint');
  String get homeRoomsAndInvitations => _t('homeRoomsAndInvitations');
  String get statusUnavailableShort => _t('statusUnavailableShort');
  String get homeConnectThisDevice => _t('homeConnectThisDevice');
  String get homeWaitLocalServiceReadyHint =>
      _t('homeWaitLocalServiceReadyHint');
  String get homeChooseRoomHint => _t('homeChooseRoomHint');
  String get homeLastRecordedVirtualIp => _t('homeLastRecordedVirtualIp');
  String get copyFailedRetry => _t('copyFailedRetry');
  String get disconnectAction => _t('disconnectAction');
  String get confirmedPaths => _t('confirmedPaths');
  String get confirmedPathsTooltip => _t('confirmedPathsTooltip');
  String get homeViewRooms => _t('homeViewRooms');
  String get homeReviewConnectionIssues => _t('homeReviewConnectionIssues');
  String get homeRunningRoomsLabel => _t('homeRunningRoomsLabel');
  String get homeOnlineConnectionsLabel => _t('homeOnlineConnectionsLabel');
  String get homeRoomConnectionDetails => _t('homeRoomConnectionDetails');
  String get homeRoomInterconnectSubtitle => _t('homeRoomInterconnectSubtitle');
  String get trafficViewHistory => _t('trafficViewHistory');
  String get trafficDetailsAction => _t('trafficDetailsAction');
  String get trafficLastRecordedShort => _t('trafficLastRecordedShort');
  String get trafficCurrentDeviceRecords => _t('trafficCurrentDeviceRecords');
  String get trafficCurrentRecords => _t('trafficCurrentRecords');
  String get trafficResetNotice => _t('trafficResetNotice');
  String get trafficByNetwork => _t('trafficByNetwork');
  String get trafficConnectionInfo => _t('trafficConnectionInfo');
  String get trafficHistoryDisclaimer => _t('trafficHistoryDisclaimer');
  String get trafficUploadRate => _t('trafficUploadRate');
  String get trafficDownloadRate => _t('trafficDownloadRate');
  String get trafficServiceUptime => _t('trafficServiceUptime');
  String get scopeRunning => _t('scopeRunning');
  String get scopeDisconnecting => _t('scopeDisconnecting');
  String get scopeConnectionFailed => _t('scopeConnectionFailed');
  String get scopeLocalRunningRoomsDisconnecting =>
      _t('scopeLocalRunningRoomsDisconnecting');
  String get scopeLocalRunningRoomsConnecting =>
      _t('scopeLocalRunningRoomsConnecting');
  String get scopeLocalRunningCheckRooms => _t('scopeLocalRunningCheckRooms');
  String get scopePreparingRoomNetworks => _t('scopePreparingRoomNetworks');
  String get scopeStoppingRoomNetworks => _t('scopeStoppingRoomNetworks');
  String get scopePreparingLocalNetwork => _t('scopePreparingLocalNetwork');
  String get scopeAllRoomsAndNetworks => _t('scopeAllRoomsAndNetworks');
  String get scopeViewTooltip => _t('scopeViewTooltip');
  String get connectionMethod => _t('connectionMethod');
  String get copyIpFailed => _t('copyIpFailed');
  String get justNow => _t('justNow');
  String get p2pDirectLabel => _t('p2pDirectLabel');
  String get relayChipLabel => _t('relayChipLabel');
  String get trafficHistoryWaiting => _t('trafficHistoryWaiting');
  String get trafficHistoryFull => _t('trafficHistoryFull');
  String get trafficHistoryWriteFailed => _t('trafficHistoryWriteFailed');
  String get trafficHistoryReadFailed => _t('trafficHistoryReadFailed');
  String get retrySaving => _t('retrySaving');
  String get retryLoading => _t('retryLoading');
  String get restartStopping => _t('restartStopping');
  String get restartStarting => _t('restartStarting');
  String get restartStopFailed => _t('restartStopFailed');
  String get restartStartFailed => _t('restartStartFailed');
  String get restartComplete => _t('restartComplete');
  String get restartCompletePendingConfig => _t('restartCompletePendingConfig');
  String get restartCompleteUnconfirmed => _t('restartCompleteUnconfirmed');
  String get restartServiceReachableNote => _t('restartServiceReachableNote');
  String get restartServiceUnconfirmedNote =>
      _t('restartServiceUnconfirmedNote');
  String get restartConfigPendingNote => _t('restartConfigPendingNote');
  String get retryStarting => _t('retryStarting');
  String get retryStoppingAndRestarting => _t('retryStoppingAndRestarting');
  String get diagnosticsHealthEndpointError =>
      _t('diagnosticsHealthEndpointError');
  String get diagnosticsStatusEndpointError =>
      _t('diagnosticsStatusEndpointError');
  String get diagnosticsViewDetails => _t('diagnosticsViewDetails');
  String get diagnosticsRouteRepairRecheckFailed =>
      _t('diagnosticsRouteRepairRecheckFailed');
  String get diagnosticsRouteCheckFailed => _t('diagnosticsRouteCheckFailed');
  String get diagnosticsLastSuccessfulCheck =>
      _t('diagnosticsLastSuccessfulCheck');
  String get diagnosticsRouteCheckIncomplete =>
      _t('diagnosticsRouteCheckIncomplete');
  String get diagnosticsPermChecking => _t('diagnosticsPermChecking');
  String get diagnosticsPermActionNeeded => _t('diagnosticsPermActionNeeded');
  String get diagnosticsPermReview => _t('diagnosticsPermReview');
  String get diagnosticsPermUnverified => _t('diagnosticsPermUnverified');
  String get diagnosticsPlatformLabel => _t('diagnosticsPlatformLabel');
  String get diagnosticsCreateTun => _t('diagnosticsCreateTun');
  String get diagnosticsModifyRoutes => _t('diagnosticsModifyRoutes');
  String get diagnosticsLogInfoAndAbove => _t('diagnosticsLogInfoAndAbove');
  String get diagnosticsLogWarningsAndErrors =>
      _t('diagnosticsLogWarningsAndErrors');
  String get diagnosticsLogAllLevels => _t('diagnosticsLogAllLevels');
  String get diagnosticsLogCollapseRepeats =>
      _t('diagnosticsLogCollapseRepeats');
  String get diagnosticsLogFilterHint => _t('diagnosticsLogFilterHint');
  String get diagnosticsLogTimeZoneNote => _t('diagnosticsLogTimeZoneNote');
  String get diagnosticsLogNoMatches => _t('diagnosticsLogNoMatches');
  String get diagnosticsRoomConnections => _t('diagnosticsRoomConnections');
  String get diagnosticsAllRooms => _t('diagnosticsAllRooms');
  String get diagnosticsNoProtocolOrMtu => _t('diagnosticsNoProtocolOrMtu');
  String get diagnosticsDataPlane => _t('diagnosticsDataPlane');
  String get diagnosticsHandshake => _t('diagnosticsHandshake');
  String get diagnosticsAead => _t('diagnosticsAead');
  String get diagnosticsSecurityAudit => _t('diagnosticsSecurityAudit');
  String get diagnosticsRuntimeMtu => _t('diagnosticsRuntimeMtu');
  String get diagnosticsRelaySafeMtu => _t('diagnosticsRelaySafeMtu');
  String get diagnosticsAutoPmtu => _t('diagnosticsAutoPmtu');
  String get diagnosticsNoCriticalTasks => _t('diagnosticsNoCriticalTasks');
  String get diagnosticsScopeDefaultLocal => _t('diagnosticsScopeDefaultLocal');
  String get nodesConnectingTitle => _t('nodesConnectingTitle');
  String get nodesConnectingBody => _t('nodesConnectingBody');
  String get nodesNoPeersRoomsBody => _t('nodesNoPeersRoomsBody');
  String get nodesNotConnectedTitle => _t('nodesNotConnectedTitle');
  String get nodesNotConnectedBody => _t('nodesNotConnectedBody');
  String get nodesUnavailableTitle => _t('nodesUnavailableTitle');
  String get nodesUnavailableBody => _t('nodesUnavailableBody');
  String get nodesChooseRoomToConnect => _t('nodesChooseRoomToConnect');
  String get nodesViewRoomsAndDevices => _t('nodesViewRoomsAndDevices');
  String get nodesLocalIpPrefix => _t('nodesLocalIpPrefix');
  String get nodesNetworkDetails => _t('nodesNetworkDetails');
  String get nodesDeviceConnectionsHeader => _t('nodesDeviceConnectionsHeader');
  String get nodesOtherDevicesHeader => _t('nodesOtherDevicesHeader');
  String get nodesSpeedTestDirectRequired => _t('nodesSpeedTestDirectRequired');
  String get nodesRateLabel => _t('nodesRateLabel');
  String get nodesConnectedFor => _t('nodesConnectedFor');
  String get nodesCurrentRecordedTraffic => _t('nodesCurrentRecordedTraffic');
  String get nodesCurrentCombinedRate => _t('nodesCurrentCombinedRate');
  String get nodesTrafficScopeLocalFootnote =>
      _t('nodesTrafficScopeLocalFootnote');
  String get nodesTrafficScopePeerFootnote =>
      _t('nodesTrafficScopePeerFootnote');
  String get nodesTrafficHistoricalSuffix => _t('nodesTrafficHistoricalSuffix');
  String get nodesSearchPlaceholder => _t('nodesSearchPlaceholder');
  String get nodesDefaultSort => _t('nodesDefaultSort');
  String get controlErrorEmailOrUsernameRequired =>
      _t('controlErrorEmailOrUsernameRequired');
  String get controlErrorPasswordTooShort => _t('controlErrorPasswordTooShort');
  String get controlErrorInvalidUsername => _t('controlErrorInvalidUsername');
  String get controlErrorDeviceRenameInvalid =>
      _t('controlErrorDeviceRenameInvalid');

  // --- Parametric & switch methods ---
  String shellPeersOnline(int count) => _plural('shellPeersOnline', count);
  String probeRtt(int probeRttMs) => _f('probeRtt', [probeRttMs]);
  String peerWarnings(int count) => _f('peerWarnings', [count]);
  String speedTestRunningOn(String peer) => _f('speedTestRunningOn', [peer]);
  String speedTestProgress(int elapsedSeconds) =>
      _f('speedTestProgress', [elapsedSeconds]);
  String speedTestPeer(String peer) => _f('speedTestPeer', [peer]);
  String speedTestFailed(String message) => _f('speedTestFailed', [message]);
  String devicesOnlineOk(int online) => _f('devicesOnlineOk', [online]);
  String devicesOnlineNeedsCheck(int online, int count) =>
      _f('devicesOnlineNeedsCheck', [online, count]);
  String homeOnlineAndConfirmed(int online, int confirmed) =>
      _f('homeOnlineAndConfirmed', [online, confirmed]);
  String homePathPendingSummary(int count) =>
      _plural('homePathPendingSummary', count);
  String get homeTrafficCollecting => _t('homeTrafficCollecting');
  String get homeTrafficNoData => _t('homeTrafficNoData');
  String get homeTrafficTemporarilyUnavailable =>
      _t('homeTrafficTemporarilyUnavailable');
  String get homeTrafficStale => _t('homeTrafficStale');
  String get homeTrafficMeasured => _t('homeTrafficMeasured');
  String get pathPendingLabel => _t('pathPendingLabel');
  String get pathUnknownLabel => _t('pathUnknownLabel');
  String devicesNeedPathReview(int count) =>
      _plural('devicesNeedPathReview', count);
  String deviceCountSummary(int total, int online) =>
      _plural('deviceCountSummary', total, [online]);
  String localSettingsFile(String path) => _f('localSettingsFile', [path]);
  String updateAvailableStatus(String version) =>
      _f('updateAvailableStatus', [version]);
  String updateBannerBody(String current, String latest) =>
      _f('updateBannerBody', [current, latest]);
  String nativeBuildInfoFailed(String code) =>
      _f('nativeBuildInfoFailed', [code]);
  String vpnEngineStatusFailed(String code) =>
      _f('vpnEngineStatusFailed', [code]);

  String vpnEngineStatusValue(String value) => switch (value) {
    'starting' => _t('vpnStatusStarting'),
    'ready' => _t('vpnStatusReady'),
    'stopping' => _t('vpnStatusStopping'),
    'stopped' => _t('vpnStatusStopped'),
    'draining' => _t('vpnStatusDraining'),
    'failed' => _t('vpnStatusFailed'),
    _ => _t('vpnStatusUnknown'),
  };

  String logsUploaded(String uploadId) => _f('logsUploaded', [uploadId]);
  String logsUploadedWithInstances(String uploadId, int instances) {
    if (instances <= 1) return logsUploaded(uploadId);
    return _f('logsUploadedWithInstancesExtra', [
      logsUploaded(uploadId),
      instances,
    ]);
  }

  String routeAuthoritative(String state) => _f('routeAuthoritative', [state]);
  String tunnelRouteRepaired(String after) =>
      _f('tunnelRouteRepaired', [after]);
  String nodeSynced(String name, String virtualIp) =>
      _f('nodeSynced', [name, virtualIp]);
  String nodeSaved(String name, String virtualIp) =>
      _f('nodeSaved', [name, virtualIp]);
  String deviceRemoved(String name) => _f('deviceRemoved', [name]);
  String deviceNameSynced(String name) => _f('deviceNameSynced', [name]);

  // --- Permissions presentation ---
  String permActionElevationRequired() => _t('permActionElevationRequired');
  String permActionWindowsUac() => _t('permActionWindowsUac');
  String permActionTunRuntimeVerification() =>
      _t('permActionTunRuntimeVerification');
  String permActionTunDeviceMissing() => _t('permActionTunDeviceMissing');
  String permActionReady() => _t('permActionReady');
  String permActionWindowsRuntimeVerified() =>
      _t('permActionWindowsRuntimeVerified');
  String permActionWindowsRuntimeWaiting() =>
      _t('permActionWindowsRuntimeWaiting');
  String permActionWindowsRuntimeUnverified() =>
      _t('permActionWindowsRuntimeUnverified');
  String permActionWintunMissing() => _t('permActionWintunMissing');
  String permActionPlatformUnsupported() => _t('permActionPlatformUnsupported');
  String permActionGeneric(String platform) =>
      _f('permActionGeneric', [platform]);
  String permCheckEuidPass() => _t('permCheckEuidPass');
  String permCheckEuidFail() => _t('permCheckEuidFail');
  String permCheckEuidWarn() => _t('permCheckEuidWarn');
  String permCheckTunNodePass() => _t('permCheckTunNodePass');
  String permCheckTunNodeWarn() => _t('permCheckTunNodeWarn');
  String permCheckDevNetTunPass() => _t('permCheckDevNetTunPass');
  String permCheckDevNetTunFail() => _t('permCheckDevNetTunFail');
  String permCheckDaemonCapPass() => _t('permCheckDaemonCapPass');
  String permCheckDaemonCapWarn() => _t('permCheckDaemonCapWarn');
  String permCheckAdminPass() => _t('permCheckAdminPass');
  String permCheckAdminFail() => _t('permCheckAdminFail');
  String permCheckWintunPass() => _t('permCheckWintunPass');
  String permCheckWintunFail() => _t('permCheckWintunFail');
  String permCheckPlatformFail() => _t('permCheckPlatformFail');
  String permCheckStatusPass() => _t('permCheckStatusPass');
  String permCheckStatusFail() => _t('permCheckStatusFail');
  String permCheckStatusWarn() => _t('permCheckStatusWarn');

  String sectionLabel(String sectionName) {
    return switch (sectionName) {
      'home' => home,
      'devices' => devices,
      'interconnect' => roomsSection,
      'troubleshooting' => troubleshooting,
      'settings' => settings,
      _ => sectionName,
    };
  }

  String boolLabel(bool value) => value ? yes : no;

  String optionalBoolLabel(bool? value) {
    if (value == null) return '—';
    return boolLabel(value);
  }

  String endpointStatusLabel({
    required bool statusReachable,
    required bool healthReachable,
  }) {
    if (statusReachable) return loaded;
    if (healthReachable) return error;
    return skipped;
  }

  String healthStatusLabel(String status) {
    return switch (status.toLowerCase()) {
      'healthy' => healthy,
      'degraded' => degraded,
      'unhealthy' => unhealthy,
      'shutting_down' => unavailable,
      _ => status,
    };
  }

  String pathLabel(String value) {
    return switch (value) {
      'direct' => direct,
      'relay' => relay,
      'direct_trial' => directTrial,
      'offline' => offline,
      'probing' => probing,
      _ => value.trim().isEmpty ? '—' : value,
    };
  }

  /// Label for the probing state: a candidate probe succeeded (RTT shown)
  /// but the DATA path is NOT verified — never displayed as a connection.
  String probingWithProbeRtt(int? probeRttMs) {
    if (probeRttMs == null) return probing;
    return _f('probingWithProbeRtt', [probeRttMs]);
  }

  String routeLabel(String path, bool isRelay) {
    if (path == 'direct') return direct;
    if (path == 'relay' || isRelay) return relay;
    return '—';
  }

  String natTraversalTypeLabel(NatTraversalType type) => switch (type) {
    NatTraversalType.fullCone => _t('natFullLabel'),
    NatTraversalType.restrictedCone => _t('natRestrictedLabel'),
    NatTraversalType.portRestrictedCone => _t('natPortRestrictedLabel'),
    NatTraversalType.symmetric => _t('natSymmetricLabel'),
    NatTraversalType.openInternet => _t('natOpenLabel'),
    NatTraversalType.udpBlocked => _t('natBlockedLabel'),
    NatTraversalType.unknown => _t('natUnknownLabel'),
  };

  /// Compact label for dense surfaces such as the Home metrics row.
  String natTraversalTypeCompactLabel(NatTraversalType type) => switch (type) {
    NatTraversalType.fullCone => _t('natCompactFull'),
    NatTraversalType.restrictedCone => _t('natCompactRestricted'),
    NatTraversalType.portRestrictedCone => _t('natCompactPortRestricted'),
    NatTraversalType.symmetric => _t('natCompactSymmetric'),
    NatTraversalType.openInternet => _t('natCompactOpen'),
    NatTraversalType.udpBlocked => _t('natBlockedLabel'),
    NatTraversalType.unknown => _t('natCompactUnknown'),
  };

  String natTraversalTypeDescription(NatTraversalType type) => switch (type) {
    NatTraversalType.fullCone => _t('natDescFull'),
    NatTraversalType.restrictedCone => _t('natDescRestricted'),
    NatTraversalType.portRestrictedCone => _t('natDescPortRestricted'),
    NatTraversalType.symmetric => _t('natDescSymmetric'),
    NatTraversalType.openInternet => _t('natDescOpen'),
    NatTraversalType.udpBlocked => _t('natDescUdpBlocked'),
    NatTraversalType.unknown => _t('natDescUnknown'),
  };

  String natTraversalTypeAdvice(NatTraversalType type) => switch (type) {
    NatTraversalType.fullCone => _t('natAdviceFull'),
    NatTraversalType.restrictedCone => _t('natAdviceRestricted'),
    NatTraversalType.portRestrictedCone => _t('natAdvicePortRestricted'),
    NatTraversalType.symmetric => _t('natAdviceSymmetric'),
    NatTraversalType.openInternet => _t('natAdviceOpen'),
    NatTraversalType.udpBlocked => _t('natAdviceUdpBlocked'),
    NatTraversalType.unknown => _t('natAdviceUnknown'),
  };

  String natBehaviorLabel(String value) => switch (value.toLowerCase()) {
    'open_internet' => _t('natBehaviorOpenInternet'),
    'endpoint_independent' => _t('natBehaviorEndpointIndependent'),
    'likely_endpoint_independent' => _t('natBehaviorLikelyEndpointIndependent'),
    'address_dependent' => _t('natBehaviorAddressDependent'),
    'address_or_port_dependent' => _t('natBehaviorAddressOrPortDependent'),
    'udp_blocked' => _t('natBlockedLabel'),
    'unknown' => _t('vpnStatusUnknown'),
    '' => '—',
    _ => value,
  };

  String natTraversalShortLabel(NatTraversalType type) => switch (type) {
    NatTraversalType.fullCone => _t('natCompactFull'),
    NatTraversalType.restrictedCone => _t('natCompactRestricted'),
    NatTraversalType.portRestrictedCone => _t('natCompactPortRestricted'),
    NatTraversalType.symmetric => _t('natCompactSymmetric'),
    NatTraversalType.openInternet => _t('natShortOpen'),
    NatTraversalType.udpBlocked => _t('natBlockedLabel'),
    NatTraversalType.unknown => _t('natShortUnknown'),
  };

  String natMostLikelyTitle(List<NatTraversalType> types, String probability) {
    final labels = types.map(natTraversalShortLabel).join(' / ');
    if (types.length > 1) {
      return _f('natMostLikelyTie', [labels, probability]);
    }
    return _f('natMostLikelySingle', [labels, probability]);
  }

  String natCurrentTypeWithProbability(
    List<NatTraversalType> types,
    String probability,
  ) {
    final labels = types.map(natTraversalShortLabel).join(' / ');
    if (types.length > 1) {
      return _f('natTypeWithProbTie', [labels, probability]);
    }
    return _f('natTypeWithProbSingle', [labels, probability]);
  }

  String diagnosticsUrlError(String message) => switch (message) {
    'Diagnostics URL is required' => _t('diagnosticsUrlRequired'),
    'Diagnostics URL must use http or https' => _t('diagnosticsUrlScheme'),
    'Diagnostics URL must include a host' => _t('diagnosticsUrlHost'),
    'Diagnostics URL must use localhost or a loopback address' => _t(
      'diagnosticsUrlLoopback',
    ),
    _ => message,
  };

  String shellStatusActiveRooms(int count) =>
      _f('shellStatusActiveRooms', [count]);

  String localizeSettingsValidationError(String raw) {
    if (raw == 'Stop P2WLAN before changing the Diagnostics URL.') {
      return stopDaemonBeforeDiagnosticsUrl;
    }
    if (raw == 'Network ID is required') {
      return _t('settingsNetworkIdRequiredModel');
    }
    if (raw == 'Virtual IP must look like 10.20.0.42') {
      return virtualIpFormatHint;
    }
    if (raw == 'Device name is required') return deviceNameRequired;
    if (raw == 'Overlay CIDR must look like 10.20.0.0/16') {
      return _t('settingsOverlayCidrRequiredModel');
    }
    if (raw == 'MTU must be between 576 and 65535') {
      return _t('settingsMtuRangeModel');
    }
    if (raw == 'MTU must be an integer between 576 and 65535') {
      return mtuInvalidInteger;
    }
    if (raw == 'UDP bind must look like 0.0.0.0:60207') {
      return _t('settingsUdpBindModel');
    }
    if (raw == 'UDP advertise must look like 203.0.113.10:60207') {
      return _t('settingsUdpAdvertiseModel');
    }
    if (raw == 'UDP advertise cannot use 0.0.0.0 or ::') {
      return _t('settingsUdpAdvertiseZeroModel');
    }
    if (raw == 'Socket pool must be off or 2-4') {
      return _t('settingsSocketPoolModel');
    }
    if (raw == 'Close behavior is invalid') {
      return _t('settingsCloseBehaviorInvalidModel');
    }
    if (raw.startsWith('Diagnostics URL')) return diagnosticsUrlError(raw);
    if (raw == 'Control server URL must use http or https') {
      return _t('settingsControlServerSchemeModel');
    }
    if (raw == 'Control server URL must include a host') {
      return _t('settingsControlServerHostModel');
    }
    if (raw == '账号已变化，未保存旧账号设置。请重新打开页面后操作。') {
      return settingsAccountChangedUnsaved;
    }
    if (raw == '请输入服务器地址并登录后才能使用 P2WLAN。') {
      return settingsRequireServerAndSignIn;
    }
    return raw;
  }

  String? connectionRequirementMessage(AppSettings settings) {
    if (settings.controlServer.trim().isEmpty) {
      return settingsRequireServerAndSignIn;
    }
    if (settings.authToken.trim().isEmpty) {
      return settingsRequireSignIn;
    }
    if (isAuthTokenExpired(settings.authToken)) {
      return settingsSessionExpiredReconnect;
    }
    return null;
  }

  String localizeRuntimeError(String raw) {
    final cleaned = stripRuntimeExceptionPrefix(raw);
    if (cleaned.isEmpty) return raw;
    if (cleaned.startsWith('Failed to synchronize local engine settings')) {
      return settingsSyncLocalEngineFailed;
    }
    if (cleaned.startsWith('Failed to load local settings')) {
      return settingsLoadLocalFailed;
    }
    if (cleaned.startsWith('Failed to save local settings')) {
      return settingsSaveFailed;
    }
    return statusMessage(cleaned) ?? cleaned;
  }

  String? statusMessage(String? message) {
    if (message == null) return null;
    final cleaned = stripRuntimeExceptionPrefix(message);
    if (cleaned == 'daemon_operation_failed') return daemonOperationFailed;
    if (cleaned == 'local_diagnostics_auth_failed') {
      return _t('localAuthCredentialsUnavailable');
    }
    final exactKey = exactRuntimeMessageKeys[cleaned];
    if (exactKey != null) return _t(exactKey);

    final matched = matchRuntimeMessagePattern(cleaned);
    if (matched != null) {
      if (startupCodeMessageKeys.containsValue(matched.key) &&
          matched.args.length == 1 &&
          cleaned.contains('请查看日志：')) {
        return _f('runtimeWithLogPath', [_t(matched.key), matched.args[0]]);
      }
      final args = [
        for (var i = 0; i < matched.args.length; i++)
          i == matched.recurseArgIndex
              ? localizeRuntimeError(matched.args[i])
              : matched.args[i],
      ];
      return args.isEmpty ? _t(matched.key) : _f(matched.key, args);
    }

    return switch (cleaned) {
      'GET /health is offline or unreadable' => _t(
        'healthEndpointOfflineUnreadable',
      ),
      'GET /status skipped because /health is offline' => _t(
        'statusSkippedHealthOffline',
      ),
      'GET /status skipped because /health failed' => _t(
        'statusSkippedHealthFailed',
      ),
      _ when cleaned.startsWith('GET /status failed: ') => _f(
        'statusEndpointFailedPrefix',
        [cleaned.substring('GET /status failed: '.length)],
      ),
      _ when cleaned.startsWith('GET /health failed: ') => _f(
        'healthEndpointFailedPrefix',
        [cleaned.substring('GET /health failed: '.length)],
      ),
      _ => message,
    };
  }

  // --- Newly centralized parametric UI helpers ---
  String trayParallelRoomsConnected(int count) =>
      _plural('trayParallelRoomsConnected', count);
  String updatedAtTime(String time) => _f('updatedAtTime', [time]);
  String settingsUseDefaultMtu(int defaultMtu) =>
      _f('settingsUseDefaultMtu', [defaultMtu]);
  String settingsSummaryCustomMtu(int mtu) =>
      _f('settingsSummaryCustomMtu', [mtu]);
  String onboardingWaitingVirtualIpElapsed(String elapsed) =>
      _f('onboardingWaitingVirtualIpElapsed', [elapsed]);
  String homeActiveNetworksCount(int count) =>
      _plural('homeActiveNetworksCount', count);
  String homeConfirmedLinksRatio(int confirmed, int total) =>
      _f('homeConfirmedLinksRatio', [confirmed, total]);
  String homeReachableRatio(int reachable, int total) =>
      _f('homeReachableRatio', [reachable, total]);
  String elapsedAgo(String elapsed) => _f('elapsedAgo', [elapsed]);
  String homeRttSamplesTooltip(int count) =>
      _f('homeRttSamplesTooltip', [count]);
  String homeNetworksNeedAttention(int count) =>
      _plural('homeNetworksNeedAttention', count);
  String scopeRoomsStatusMixed(int healthy, int attention) {
    if (appLanguage == AppLanguage.english) {
      final hWord = healthy == 1 ? 'room' : 'rooms';
      final aVerb = attention == 1 ? 'needs' : 'need';
      return '$healthy $hWord healthy, $attention $aVerb attention';
    }
    return _f('scopeRoomsStatusMixed', [healthy, attention]);
  }

  String trafficHistorySince(String since) =>
      _f('trafficHistorySince', [since]);
  String diagnosticsLogFileMissing(String path) =>
      _f('diagnosticsLogFileMissing', [path]);
  String diagnosticsLogTailShown(int count) =>
      _f('diagnosticsLogTailShown', [count]);
  String diagnosticsRoomsAttentionSummary(int total, int attention) =>
      _f('diagnosticsRoomsAttentionSummary', [total, attention]);
  String diagnosticsRoomsRunningSummary(int total, int running) =>
      _f('diagnosticsRoomsRunningSummary', [total, running]);
  String diagnosticsPreviousStateValue(String value) =>
      _f('diagnosticsPreviousStateValue', [value]);
  String nodesRoomsCount(int count) => _f('nodesRoomsCount', [count]);
  String nodesAttentionCount(int count) => _f('nodesAttentionCount', [count]);
  String nodesRunningCount(int count) => _f('nodesRunningCount', [count]);
  String nodesConnectingCount(int count) => _f('nodesConnectingCount', [count]);
  String nodesDisconnectingCount(int count) =>
      _f('nodesDisconnectingCount', [count]);
  String nodesDisconnectedCount(int count) =>
      _f('nodesDisconnectedCount', [count]);
  String nodesOnlineCountTag(int count) => _f('nodesOnlineCountTag', [count]);
  String nodesOfflineCountTag(int count) => _f('nodesOfflineCountTag', [count]);
  String nodesStaleCountTag(int count) => _f('nodesStaleCountTag', [count]);
  String copyLabeled(String label) => _f('copyLabeled', [label]);
  String nodesTrafficFootnote({
    required bool localScope,
    required bool current,
  }) {
    final base = _f('nodesTrafficCounterResetClause', [
      localScope
          ? nodesTrafficScopeLocalFootnote
          : nodesTrafficScopePeerFootnote,
    ]);
    return current ? base : '$base$nodesTrafficHistoricalSuffix';
  }

  String nodesSummaryTotalAndOnline(int total, int online) =>
      _f('nodesSummaryTotalAndOnline', [total, online]);
  String logRepeatCollapsed(int count, String lastDisplay) =>
      _f('logRepeatCollapsed', [count, lastDisplay]);

  String elapsedDuration(int? milliseconds) {
    if (milliseconds == null || milliseconds < 0) return '—';
    final seconds = milliseconds ~/ 1000;
    final days = seconds ~/ 86400;
    final hours = seconds % 86400 ~/ 3600;
    final minutes = seconds % 3600 ~/ 60;
    final rest = seconds % 60;
    if (days > 0) return _f('elapsedDaysHours', [days, hours]);
    if (hours > 0) return _f('elapsedHoursMinutes', [hours, minutes]);
    if (minutes > 0) return _f('elapsedMinutesSeconds', [minutes, rest]);
    return _f('elapsedSeconds', [rest]);
  }

  String relativeLastSeen(Duration? elapsed) {
    if (elapsed == null || elapsed.isNegative) return '—';
    if (elapsed.inMinutes == 0) return justNow;
    if (elapsed.inDays > 0) return _plural('relativeDaysAgo', elapsed.inDays);
    if (elapsed.inHours > 0) {
      return _plural('relativeHoursAgo', elapsed.inHours);
    }
    return _plural('relativeMinutesAgo', elapsed.inMinutes);
  }

  // --- Rooms / Interconnect helpers ---
  String roomsOwnerPrefix(String owner) =>
      _f('roomsOwnerPrefix', [owner.isEmpty ? _t('roomsUnnamed') : owner]);
  String roomsCodeLabel(String code) => _f('roomsCodeLabel', [code]);
  String roomsActiveSummary(int activeCount, int maxCount) =>
      _f('roomsActiveSummary', [activeCount, maxCount]);

  String languageLabel(String? code) => switch (AppLanguage.fromCode(code)) {
    AppLanguage.english => english,
    AppLanguage.simplifiedChinese => simplifiedChinese,
    AppLanguage.traditionalChinese => traditionalChinese,
    AppLanguage.japanese => japanese,
    AppLanguage.korean => korean,
  };
}
