import 'package:p2wlan_flutter_client/shared/widgets/app_notice.dart';

import 'dart:async';
import 'dart:io' show Platform;
import 'dart:ui' show AppExitResponse;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:window_manager/window_manager.dart';

import '../app/app_localization.dart';
import '../app/desktop_tray_controller.dart';
import '../app/lite_tray_handoff.dart';
import '../app/desktop_window_status_controller.dart';
import '../app/app_strings.dart';
import '../app/app_theme.dart';
import '../app/app_tokens.dart';
import '../app/p2wlan_colors.dart';
import '../core/api/diagnostics_api.dart';
import '../core/capabilities/platform_capabilities.dart';
import '../core/daemon/daemon_controller.dart';
import '../core/models/diagnostics_models.dart';
import '../core/platform/windows_startup_registration.dart';
import '../core/state/settings_store.dart';
import '../core/state/status_store.dart';
import '../core/presentation/network_overview.dart';
import '../core/traffic/traffic_history_store.dart';
import '../shared/widgets/traffic_history_scope.dart';
import '../core/update/update_models.dart';
import '../core/update/update_preparation.dart';
import '../core/update/update_service.dart';
import '../features/auth/login_page.dart';
import '../core/rooms/room_profiles.dart';
import '../features/onboarding/onboarding_page.dart';
import '../shared/widgets/app_motion.dart';
import '../shared/widgets/windows_window_controls.dart';
import 'app_constants.dart';
import 'navigation.dart';

class P2WlanApp extends StatefulWidget {
  const P2WlanApp({
    super.key,
    this.initialRefresh = true,
    this.roomLinks,
    this.autoStartPolling = true,
    this.settingsStore,
    this.diagnosticsApi,
    this.daemonController,
    this.trafficHistoryStore,
    this.updateService,
    this.autoCheckForUpdates = true,
    this.automaticUpdateInterval = const Duration(hours: 6),
    this.enableDesktopTray = false,
    this.enableDesktopTaskbarStatus = false,
    this.connectAfterLoginStartup = false,
    this.installedPersonalServiceProbe,
  });

  final bool initialRefresh;
  final Stream<Uri>? roomLinks;
  final bool autoStartPolling;
  final SettingsStore? settingsStore;
  final DiagnosticsApi? diagnosticsApi;
  final DaemonController? daemonController;

  /// The executable supplies durable storage. Embedded/test hosts default to
  /// memory-only history, avoiding implicit writes to the user's profile.
  final TrafficHistoryStore? trafficHistoryStore;
  final UpdateService? updateService;
  final bool autoCheckForUpdates;
  final Duration automaticUpdateInterval;
  final bool enableDesktopTray;
  final bool enableDesktopTaskbarStatus;

  /// True only for a command line created by a P2WLAN desktop login-startup
  /// registration. Ordinary launches use the separate saved preference.
  final bool connectAfterLoginStartup;

  /// Optional native service presence probe; tests can override it without
  /// running the packaged Windows command-line client.
  final Future<bool> Function()? installedPersonalServiceProbe;

  @override
  State<P2WlanApp> createState() => _P2WlanAppState();
}

class _P2WlanAppState extends State<P2WlanApp> with WidgetsBindingObserver {
  late final SettingsStore _settingsStore;
  late final StatusStore _statusStore;
  late final TrafficHistoryStore _trafficHistory;
  DesktopTrayController? _desktopTrayController;
  DesktopWindowStatusController? _desktopWindowStatusController;
  final _navigatorKey = GlobalKey<NavigatorState>();
  StreamSubscription<Uri>? _roomLinkSubscription;
  Uri? _pendingRoomLink;
  bool _openingRoomLink = false;
  bool _settingsDirty = false;
  bool _settingsOperationBusy = false;
  final _pageBusySources = <String>{};
  bool _loggingOut = false;
  bool _openingUpdate = false;
  String? _pendingLiteTrayNotice;
  var _ready = false;
  var _authenticated = false;
  var _reauthenticating = false;
  late final UpdateService _updateService;
  final _updatePreparation = ClientUpdatePreparation();
  UpdateCheckResult? _automaticUpdateResult;
  var _automaticUpdateCheckStarted = false;
  var _checkingAutomatically = false;
  var _canCheckInCurrentLifecycle = true;
  String? _dismissedUpdateTag;
  Timer? _automaticUpdateTimer;

  @override
  void initState() {
    super.initState();
    _settingsStore = widget.settingsStore ?? SettingsStore();
    _updateService = widget.updateService ?? UpdateService();
    _statusStore = StatusStore(
      settingsStore: _settingsStore,
      diagnosticsApi: widget.diagnosticsApi ?? DiagnosticsApi(),
      daemonController: widget.daemonController,
      enableFreshnessTimer: true,
      autoRefreshInterval: StatusStore.defaultActivePollingInterval,
      startupCatalogRefreshTimeout: Platform.isWindows
          ? StatusStore.defaultWindowsStartupCatalogRefreshTimeout
          : StatusStore.defaultStartupCatalogRefreshTimeout,
      startupCatalogRefreshInterval: Platform.isWindows
          ? StatusStore.defaultWindowsStartupCatalogRefreshInterval
          : StatusStore.defaultStartupCatalogRefreshInterval,
      routeVerificationInterval: Platform.isWindows
          ? StatusStore.defaultWindowsRouteVerificationInterval
          : StatusStore.defaultRouteVerificationInterval,
    );
    _trafficHistory =
        widget.trafficHistoryStore ?? TrafficHistoryStore(persistent: false);
    _statusStore.addListener(_recordTraffic);
    _statusStore.addListener(_maybePrepareClientUpdate);
    _statusStore.speedTestActivity.addListener(_maybePrepareClientUpdate);
    _statusStore.parallelRooms.addListener(_recordTraffic);
    _statusStore.parallelRooms.addListener(_maybePrepareClientUpdate);
    _settingsStore.addListener(_recordTraffic);
    _settingsStore.addListener(_maybePrepareClientUpdate);
    _roomLinkSubscription = widget.roomLinks?.listen((uri) {
      if (uri.scheme != 'p2wlan' ||
          uri.host != 'join' ||
          uri.toString().length > 4096) {
        return;
      }
      _pendingRoomLink = uri;
      _scheduleRoomLink();
    }, onError: (Object _) {});
    WidgetsBinding.instance.addObserver(this);
    _bootstrap();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _canCheckInCurrentLifecycle = state == AppLifecycleState.resumed;
    _statusStore.updateAppLifecycleState(state);
    if (_canCheckInCurrentLifecycle) {
      _maybePrepareClientUpdate();
      _showPendingLiteTrayNotice();
    }
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached) {
      unawaited(_trafficHistory.flush());
    }
  }

  void _recordTraffic() {
    if (!mounted) return;
    _trafficHistory.observe(
      settings: _settingsStore.settings,
      scopes: NetworkOverview.read(_statusStore).scopes,
    );
  }

  Future<void> _flushTrafficHistory() async {
    _recordTraffic();
    // Disk stalls must not indefinitely hold the native application exit.
    // The existing atomic history file remains intact if this budget expires.
    await _trafficHistory.flush().timeout(
      const Duration(seconds: 3),
      onTimeout: () {},
    );
  }

  @override
  Future<AppExitResponse> didRequestAppExit() async {
    await _flushTrafficHistory();
    return AppExitResponse.exit;
  }

  Future<void> _bootstrap() async {
    writeDesktopTrayLifecycleTrace('bootstrap.begin');
    await _settingsStore.load();
    if (!mounted) return;
    await _trafficHistory.load();
    if (!mounted) return;
    _recordTraffic();
    writeDesktopTrayLifecycleTrace('bootstrap.settings-loaded');
    final launchSettings = _settingsStore.settings;
    _authenticated = launchSettings.hasAuthenticatedConnection;
    if (mounted) {
      setState(() => _ready = true);
    }
    writeDesktopTrayLifecycleTrace('bootstrap.ready');
    _scheduleAutomaticUpdateCheck();
    if (widget.enableDesktopTray && DesktopTrayController.isSupported) {
      writeDesktopTrayLifecycleTrace('bootstrap.tray-controller.begin');
      _desktopTrayController = DesktopTrayController(
        settingsStore: _settingsStore,
        statusStore: _statusStore,
        beforeQuit: _flushTrafficHistory,
        beforeReleaseUi: _flushTrafficHistory,
        handoffState: _liteTrayHandoffState,
        onHandoffFallback: _handleLiteTrayFallback,
        onWindowShown: _showPendingLiteTrayNotice,
      );
      writeDesktopTrayLifecycleTrace('bootstrap.tray-controller.created');
      final trayInitialization = _desktopTrayController!.initialize();
      writeDesktopTrayLifecycleTrace('bootstrap.tray-initialize.started');
      if (_isWindowsTrayNoAdapterExitTest) {
        // This is used only by the Windows release acceptance harness. It
        // enters through the same tray bootstrap and quit path as a real
        // packaged desktop app, while the harness deliberately provides no
        // virtual adapter or running daemon.
        await trayInitialization;
        writeDesktopTrayLifecycleTrace('bootstrap.tray-initialize.completed');
        final tray = _desktopTrayController;
        if (tray != null) {
          writeDesktopTrayLifecycleTrace('bootstrap.tray-quit.begin');
          await tray.quitForLifecycleTest();
          writeDesktopTrayLifecycleTrace('bootstrap.tray-quit.end');
        }
        // Do not start the normal daemon polling loop after the lifecycle
        // probe has entered the real packaged tray quit path.
        return;
      } else {
        unawaited(trayInitialization);
      }
    } else if (widget.enableDesktopTaskbarStatus &&
        DesktopWindowStatusController.isSupported) {
      _desktopWindowStatusController = DesktopWindowStatusController(
        statusStore: _statusStore,
      );
      unawaited(_desktopWindowStatusController!.initialize());
    }
    // Remote-only platforms have no local diagnostics endpoint. Android uses
    // its native VPN bridge and retains local-node polling.
    final canPollLocalDaemon = _capabilities.canActAsLocalVpnNode;
    if (widget.autoStartPolling && _authenticated) {
      await _statusStore.parallelRooms.credentialsChanged();
      if (!mounted) return;
      unawaited(_statusStore.parallelRooms.recoverJoinedRooms());
    }
    if (widget.autoStartPolling && canPollLocalDaemon) {
      _statusStore.startPolling();
    } else if (widget.initialRefresh && canPollLocalDaemon) {
      unawaited(_statusStore.refreshUntilPeerCatalogSettled(silent: true));
    }
    final requested = shouldConnectAfterLoginStartup(
      wasLaunchedAtLogin:
          widget.connectAfterLoginStartup ||
          launchSettings.autoStartPersonalNetwork,
      hasValidSession: launchSettings.hasAuthenticatedConnection,
      onboardingComplete: launchSettings.onboardingCompleted,
      canActAsLocalVpnNode: _capabilities.canAutoStartPersonalNetwork,
    );
    if (!requested || !identical(launchSettings, _settingsStore.settings)) {
      return;
    }
    // A Windows machine-level personal service owns its startup even if a
    // legacy room is currently selected in the UI.
    final serviceProbe = widget.installedPersonalServiceProbe;
    final serviceInstalled = serviceProbe != null
        ? await serviceProbe()
        : Platform.isWindows &&
              await personalWindowsServiceInstalled(
                executablePath: Platform.resolvedExecutable,
              );
    if (!mounted ||
        serviceInstalled ||
        !identical(launchSettings, _settingsStore.settings)) {
      return;
    }
    // Run once from bootstrap, never when a window reopens or the app resumes.
    unawaited(_statusStore.startPersonalNetwork(automatic: true));
  }

  void _scheduleAutomaticUpdateCheck() {
    if (!widget.autoCheckForUpdates || _automaticUpdateCheckStarted) return;
    _automaticUpdateCheckStarted = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(_runAutomaticUpdateCheck());
    });
    if (widget.automaticUpdateInterval > Duration.zero) {
      _automaticUpdateTimer = Timer.periodic(widget.automaticUpdateInterval, (
        _,
      ) {
        if (mounted) unawaited(_runAutomaticUpdateCheck());
      });
    }
  }

  Future<void> _runAutomaticUpdateCheck() async {
    if (_checkingAutomatically || !_canCheckInCurrentLifecycle) return;
    _checkingAutomatically = true;
    late final UpdateCheckResult result;
    try {
      result = await _updateService.check();
    } on Object {
      // Update checks are deliberately non-critical. A transport or plugin
      // failure must never escape the startup task or affect the shell.
      return;
    } finally {
      _checkingAutomatically = false;
    }
    if (!mounted || !_capabilities.canOpenExternalUrls) return;
    _updatePreparation.setOffer(result);
    if (!result.hasUpdate) {
      if (result.status == UpdateCheckStatus.upToDate &&
          _automaticUpdateResult != null) {
        setState(() => _automaticUpdateResult = null);
      }
      return;
    }
    _maybePrepareClientUpdate();
    final latestTag = result.update!.version.tag;
    if (_dismissedUpdateTag == latestTag ||
        _automaticUpdateResult?.update?.version.tag == latestTag) {
      return;
    }
    setState(() => _automaticUpdateResult = result);
  }

  void _maybePrepareClientUpdate() {
    final offer = _updatePreparation.offer;
    bool allowed() =>
        mounted &&
        _canCheckInCurrentLifecycle &&
        _settingsStore.settings.autoDownloadClientUpdates &&
        !_statusStore.daemonBusy &&
        !_statusStore.daemonStarting &&
        !_statusStore.daemonReachable &&
        !_statusStore.startupCatalogSettling &&
        !_statusStore.speedTestRunning &&
        !_statusStore.parallelRooms.hasSessions &&
        !_statusStore.parallelRooms.busy;
    if (offer != null && allowed()) {
      unawaited(_updatePreparation.prepare(offer, automaticAllowed: allowed));
    }
  }

  void _dismissAutomaticUpdate() {
    if (!mounted) return;
    _dismissedUpdateTag = _automaticUpdateResult?.update?.version.tag;
    setState(() => _automaticUpdateResult = null);
  }

  Future<void> _openAutomaticUpdate() async {
    final result = _automaticUpdateResult;
    final update = result?.update;
    if (update == null) return;
    _openingUpdate = true;
    try {
      final noticeContext =
          _navigatorKey.currentState?.overlay?.context ?? context;
      final noticeScope = AppNoticeScope.ownerOf(noticeContext);
      final openResult = await _updateService.openReleaseOnce(update);
      if (!mounted) return;
      if (openResult == UpdateReleaseOpenResult.opened) {
        _dismissAutomaticUpdate();
        return;
      }
      if (openResult == UpdateReleaseOpenResult.alreadyOpening) return;
      showAppNotice(
        _navigatorKey.currentState?.overlay?.context ?? noticeContext,
        scope: noticeScope,
        content: Text(
          AppStrings.fromCode(_settingsStore.settings.languageCode)
              .updateOpenFailed,
        ),
      );
    } finally {
      _openingUpdate = false;
    }
  }

  LiteTrayHandoffState _liteTrayHandoffState() {
    final nav = _navigatorKey.currentState;
    return LiteTrayHandoffState(
      notReady: !_ready,
      sessionTransition:
          !_authenticated ||
          _needsOnboarding ||
          _reauthenticating ||
          _loggingOut,
      unsavedSettings: _settingsDirty,
      settingsBusy: _settingsOperationBusy,
      dialogOpen: nav?.canPop() ?? false,
      activeRoom:
          _statusStore.parallelRooms.hasSessions ||
          _statusStore.parallelRooms.busy ||
          _statusStore.parallelRooms.connectionsPaused ||
          _pageBusySources.contains('rooms') ||
          _pageBusySources.contains('devices'),
      roomInvitation:
          _pendingRoomLink != null ||
          _shellRoomLink != null ||
          _openingRoomLink,
      speedTest: _statusStore.speedTestRunning,
      update:
          _checkingAutomatically || _updatePreparation.busy || _openingUpdate,
      permissionOrDaemon:
          _statusStore.daemonBusy ||
          _statusStore.daemonStarting ||
          _pageBusySources.contains('diagnostics') ||
          _pageBusySources.contains('devices'),
      statusUncertain:
          _statusStore.sessionChanging ||
          _statusStore.accountRequiresRestart ||
          _statusStore.snapshotStale ||
          _statusStore.statusSnapshotTimedOut ||
          _statusStore.primaryConfigurationPending,
    );
  }

  void _handleLiteTrayFallback(LiteTrayHandoffFallbackReason reason) {
    if (!mounted) return;
    final strings = AppStrings.fromCode(_settingsStore.settings.languageCode);
    final text = reason == LiteTrayHandoffFallbackReason.blocked
        ? strings.liteTrayReleaseBlockedNotice
        : strings.liteTrayReleaseFailedNotice;
    _pendingLiteTrayNotice = text;
    _showLiteTrayNotice(text);
  }

  void _showLiteTrayNotice(String text) {
    if (!mounted) return;
    final overlayContext = _navigatorKey.currentState?.overlay?.context;
    if (overlayContext == null || !overlayContext.mounted) return;
    showAppNotice(
      overlayContext,
      content: Text(text),
      duration: const Duration(seconds: 6),
    );
  }

  void _showPendingLiteTrayNotice() {
    final pending = _pendingLiteTrayNotice;
    if (pending == null || !mounted) return;
    _pendingLiteTrayNotice = null;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _showLiteTrayNotice(pending);
    });
  }

  bool get _isWindowsTrayNoAdapterExitTest {
    return Platform.isWindows &&
        Platform.environment['P2WLAN_WINDOWS_TRAY_LIFECYCLE_TEST']?.trim() ==
            'no-adapter-exit';
  }

  Uri? _shellRoomLink;

  void _scheduleRoomLink() {
    if (!_ready ||
        !_authenticated ||
        _needsOnboarding ||
        _openingRoomLink ||
        _pendingRoomLink == null) {
      return;
    }
    _openingRoomLink = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      setState(() {
        _shellRoomLink = _pendingRoomLink;
        _pendingRoomLink = null;
      });
    });
  }

  void _roomInvitationHandled() {
    if (!mounted) return;
    setState(() {
      _shellRoomLink = null;
      _openingRoomLink = false;
    });
    _scheduleRoomLink();
  }

  Future<void> _logout() async {
    _loggingOut = true;
    final settings = _settingsStore.settings;
    try {
      await _settingsStore.updateSettings(
        (isRoomNetwork(settings.networkId)
                ? personalNetworkSettings(settings)
                : settings)
            .copyWith(authToken: '', accountEmail: '', accountUsername: ''),
      );
    } on AccountSessionChangeException catch (error) {
      if (!mounted) return;
      showAppNotice(
        _navigatorKey.currentState!.overlay!.context,
        content: Text(
          AppStrings.fromCode(_settingsStore.settings.languageCode)
              .localizeRuntimeError(error.message),
        ),
      );
      return;
    } finally {
      _loggingOut = false;
    }
    _pendingRoomLink = null;
    _shellRoomLink = null;
    _openingRoomLink = false;
    _settingsDirty = false;
    _settingsOperationBusy = false;
    _pageBusySources.clear();
    _navigatorKey.currentState?.popUntil((route) => route.isFirst);
    if (mounted) {
      setState(() {
        _authenticated = false;
      });
    }
  }

  /// Reuse the authenticated login flow without clearing the current account
  /// first. Its settings update performs the existing session transition;
  /// cancelling the route leaves the user's account and navigation intact.
  Future<void> _reauthenticate() async {
    final navigator = _navigatorKey.currentState;
    if (_reauthenticating || navigator == null || !_authenticated) return;
    _reauthenticating = true;
    try {
      // Settings' compact category routes borrow their page state's drafts.
      // Unwind them before an account transition can replace that state.
      navigator.popUntil((route) => route.isFirst);
      await navigator.push<void>(
        MaterialPageRoute<void>(
          settings: const RouteSettings(name: '/reauthenticate'),
          fullscreenDialog: true,
          builder: (routeContext) => AnimatedBuilder(
            animation: _settingsStore,
            builder: (context, _) {
              final settings = _settingsStore.settings;
              return AppStringsScope(
                strings: AppStrings.fromCode(settings.languageCode),
                child: LoginPage(
                  settingsStore: _settingsStore,
                  statusStore: _statusStore,
                  capabilities: _capabilities,
                  isReauthentication: true,
                  languageCode: settings.languageCode,
                  onLanguageChanged: _settingsStore.updateLanguageCode,
                  themeMode: AppThemeMode.fromCode(settings.themeMode),
                  onThemeModeChanged: (mode) =>
                      _settingsStore.updateThemeMode(mode.code),
                  onCancel: () => Navigator.of(routeContext).pop(),
                  onAuthenticated: () => Navigator.of(routeContext).pop(),
                ),
              );
            },
          ),
        ),
      );
    } finally {
      _reauthenticating = false;
    }
  }

  @override
  void dispose() {
    _automaticUpdateTimer?.cancel();
    _settingsStore.removeListener(_maybePrepareClientUpdate);
    _updatePreparation.dispose();
    unawaited(_roomLinkSubscription?.cancel());
    WidgetsBinding.instance.removeObserver(this);
    unawaited(_desktopTrayController?.dispose());
    _desktopWindowStatusController?.dispose();
    _statusStore.removeListener(_recordTraffic);
    _statusStore.removeListener(_maybePrepareClientUpdate);
    _statusStore.speedTestActivity.removeListener(_maybePrepareClientUpdate);
    _statusStore.parallelRooms.removeListener(_recordTraffic);
    _statusStore.parallelRooms.removeListener(_maybePrepareClientUpdate);
    _settingsStore.removeListener(_recordTraffic);
    // Normal desktop exit awaits flush in beforeQuit; other hosts still get
    // a final best-effort checkpoint when the widget is removed.
    unawaited(_trafficHistory.flush().whenComplete(_trafficHistory.dispose));
    _statusStore.dispose();
    _settingsStore.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _settingsStore,
      builder: (context, _) {
        final settings = _settingsStore.settings;
        final modeCode = settings.themeMode;
        final themeMode = switch (modeCode) {
          'light' => ThemeMode.light,
          'dark' => ThemeMode.dark,
          _ => ThemeMode.system,
        };
        final strings = AppStrings.fromCode(settings.languageCode);
        _scheduleRoomLink();
        return MaterialApp(
          navigatorKey: _navigatorKey,
          title: p2wlanAppName,
          debugShowCheckedModeBanner: false,
          locale: appLocaleForLanguageCode(settings.languageCode),
          supportedLocales: appSupportedLocales,
          localizationsDelegates: appLocalizationsDelegates,
          theme: AppTheme.lightThemeFor(
            settings.languageCode,
            operatingSystem: _capabilities.platform,
          ),
          darkTheme: AppTheme.darkThemeFor(
            settings.languageCode,
            operatingSystem: _capabilities.platform,
          ),
          themeMode: themeMode,
          themeAnimationDuration: AppMotion.navigationDurationOf(context),
          themeAnimationCurve: AppMotion.curve,
          builder: (context, child) {
            final content = TrafficHistoryScope(
              store: _trafficHistory,
              settings: _settingsStore.settings,
              onRefresh: _recordTraffic,
              child: child ?? const SizedBox.shrink(),
            );
            final frame = (kIsWeb || !Platform.isWindows)
                ? content
                : Stack(
                    fit: StackFit.expand,
                    children: [
                      VirtualWindowFrame(child: content),
                      const Positioned(
                        top: 0,
                        right: 0,
                        child: WindowsWindowControls(),
                      ),
                    ],
                  );
            return AppNoticeScope(
              owner: accountSessionKey(settings),
              child: ClientUpdatePreparationScope(
                preparation: _updatePreparation,
                child: AppStringsScope(strings: strings, child: frame),
              ),
            );
          },
          home: AppStringsScope(
            strings: strings,
            child: !_ready
                ? const _BootScreen()
                : _authenticated
                ? _needsOnboarding
                      ? OnboardingPage(
                          settingsStore: _settingsStore,
                          statusStore: _statusStore,
                          capabilities: _capabilities,
                          onOpenConnectionSettings: _reauthenticate,
                          onReauthenticate: _reauthenticate,
                          onCompleted: () {
                            if (mounted) setState(() {});
                          },
                          onSignOut: _logout,
                        )
                      : P2WlanShell(
                          roomInvitation: _shellRoomLink,
                          onRoomInvitationHandled: _roomInvitationHandled,
                          settingsStore: _settingsStore,
                          statusStore: _statusStore,
                          capabilities: _capabilities,
                          onLogout: _logout,
                          onReauthenticate: _reauthenticate,
                          updateService: _updateService,
                          updateResult: _automaticUpdateResult,
                          onOpenUpdate: _openAutomaticUpdate,
                          onDismissUpdate: _dismissAutomaticUpdate,
                          onSettingsDirtyChanged: (dirty) =>
                              _settingsDirty = dirty,
                          onSettingsOperationBusyChanged: (busy) =>
                              _settingsOperationBusy = busy,
                          onPageOperationBusyChanged: (source, busy) {
                            if (busy) {
                              _pageBusySources.add(source);
                            } else {
                              _pageBusySources.remove(source);
                            }
                          },
                        )
                : LoginPage(
                    settingsStore: _settingsStore,
                    statusStore: _statusStore,
                    capabilities: _capabilities,
                    languageCode: settings.languageCode,
                    onLanguageChanged: _settingsStore.updateLanguageCode,
                    themeMode: AppThemeMode.fromCode(settings.themeMode),
                    onThemeModeChanged: (mode) =>
                        _settingsStore.updateThemeMode(mode.code),
                    onAuthenticated: () {
                      if (mounted) {
                        setState(() => _authenticated = true);
                      }
                    },
                  ),
          ),
        );
      },
    );
  }

  /// Platform capability, decided once. Pages read this rather than branching
  /// on Platform.isX.
  late final PlatformCapabilities _capabilities =
      PlatformCapabilities.current();

  /// Local-node first-run flow is required when the platform can act as a VPN
  /// node and the device has not finished onboarding yet. Remote-only
  /// platforms (mobile/web) skip straight to the shell.
  bool get _needsOnboarding =>
      _capabilities.canActAsLocalVpnNode &&
      !_settingsStore.settings.onboardingCompleted;
}

class _BootScreen extends StatelessWidget {
  const _BootScreen();

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Stack(
        children: [
          if (!kIsWeb && Platform.isWindows)
            const Positioned(
              top: 0,
              left: 0,
              right: WindowsWindowControls.width,
              height: AppTokens.desktopToolbarHeight,
              child: DragToMoveArea(child: SizedBox.expand()),
            ),
          Center(
            child: SizedBox.square(
              dimension: 24,
              child: CircularProgressIndicator(
                strokeWidth: 2,
                valueColor: AlwaysStoppedAnimation<Color>(
                  P2WlanColors.of(context).textMuted,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
