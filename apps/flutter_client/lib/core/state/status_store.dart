import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart' show AppLifecycleState;

import '../api/diagnostics_api.dart';
import '../capabilities/platform_capabilities.dart';
import '../daemon/daemon_controller.dart';
import '../lifecycle/mobile_lifecycle_coordinator.dart';
import '../models/diagnostics_models.dart';
import 'settings_store.dart';
import '../rooms/parallel_rooms.dart';
import '../rooms/room_connection_preferences.dart';
import '../rooms/desktop_room_runtime.dart';
import '../rooms/room_profiles.dart';
import '../rooms/room_api.dart';

part 'status_store_session.dart';
part 'status_store_configuration.dart';

class StatusStore extends ChangeNotifier {
  StatusStore({
    required this.settingsStore,
    required this.diagnosticsApi,
    DaemonController? daemonController,
    MobileLifecycleCoordinator? lifecycleCoordinator,
    ParallelRooms? parallelRooms,
    this.autoRefreshInterval = defaultActivePollingInterval,
    this.backgroundRefreshInterval = defaultBackgroundPollingInterval,
    this.maxSnapshotAge = defaultMaxSnapshotAge,
    this.enableFreshnessTimer = false,
    this.enableEventPolling = true,
    this.startupCatalogRefreshTimeout = defaultStartupCatalogRefreshTimeout,
    this.startupCatalogRefreshInterval = defaultStartupCatalogRefreshInterval,
    this.routeVerificationInterval = Duration.zero,
    this.metricsUpdateInterval = defaultMetricsUpdateInterval,
    this.speedTestTimeout = const Duration(seconds: 45),
    DateTime Function()? now,
  }) : _now = now ?? DateTime.now,
       parallelRooms =
           parallelRooms ??
           ParallelRooms(
             readSettings: () => settingsStore.settings,
             runtimeFactory: DesktopRoomRuntime.new,
             preferences: RoomConnectionPreferences(persistent: true),
           ),
       lifecycleCoordinator =
           lifecycleCoordinator ?? MobileLifecycleCoordinator(),
       daemonController =
           daemonController ??
           DaemonController(
             diagnosticsApi: diagnosticsApi,
             readMacosAdminPassword: () =>
                 settingsStore.settings.macosAdminPassword,
             saveMacosAdminPassword: settingsStore.updateMacosAdminPassword,
             clearMacosAdminPassword: settingsStore.clearMacosAdminPassword,
           ) {
    _lastDiagnosticsUrl = settingsStore.settings.diagnosticsUrl;
    _lastAccountSession = accountSessionKey(settingsStore.settings);
    _lastAccountHasAuthToken = settingsStore.settings.authToken
        .trim()
        .isNotEmpty;
    _committedPrimaryConfiguration = _primaryLaunchConfiguration(
      settingsStore.settings,
    );
    settingsStore.applySessionChange = _applyAccountChange;
    settingsStore.addListener(_handleSettingsChanged);
  }

  void _invalidateNetworkOverview() {
    _overviewRevision += 1;
  }

  @override
  void notifyListeners() {
    _overviewRevision += 1;
    super.notifyListeners();
  }

  /// Monotonic revision for the cached [NetworkOverview] projection.
  int get overviewRevision => _overviewRevision;

  /// Explicit/visible refresh activity (drives refresh buttons/tooltips).
  ValueListenable<bool> get refreshActivity => _refreshActivityNotifier;

  /// Silent/active refresh state (initial probe helpers).
  ValueListenable<bool> get refreshingListenable => _refreshingNotifier;

  /// Speed-test lifecycle/progress signals kept separate from snapshot data.
  ValueListenable<int> get speedTestActivity => _speedTestActivity;

  void _setRefreshing(bool value) {
    if (_disposed) return;
    if (_refreshingNotifier.value != value) _refreshingNotifier.value = value;
  }

  void _setRefreshActivityVisible(bool value) {
    if (_disposed) return;
    if (_refreshActivityNotifier.value != value) {
      _refreshActivityNotifier.value = value;
    }
  }

  void _notifySpeedTestChanged() {
    if (!_disposed) _speedTestActivity.value += 1;
  }

  static const defaultActivePollingInterval = Duration(seconds: 1);
  static const defaultBackgroundPollingInterval = Duration(seconds: 10);
  static const defaultMetricsUpdateInterval = Duration(seconds: 1);
  static const defaultRouteVerificationInterval = Duration(seconds: 10);
  static const defaultMaxSnapshotAge = Duration(seconds: 90);
  static const defaultStartupCatalogRefreshTimeout = Duration(seconds: 6);
  static const defaultStartupCatalogRefreshInterval = Duration(
    milliseconds: 500,
  );
  static const defaultWindowsRouteVerificationInterval = Duration(seconds: 30);
  static const defaultWindowsStartupCatalogRefreshTimeout = Duration(
    seconds: 3,
  );
  static const defaultWindowsStartupCatalogRefreshInterval = Duration(
    milliseconds: 750,
  );
  static const _startupCatalogMaxRefreshes = 14;
  static const _startupCatalogMinRefreshes = 12;
  static const _automaticHealthFailureThreshold = 3;

  final SettingsStore settingsStore;
  final ParallelRooms parallelRooms;
  final DiagnosticsApi diagnosticsApi;
  final MobileLifecycleCoordinator lifecycleCoordinator;
  final DaemonController daemonController;
  final Duration autoRefreshInterval;
  final Duration backgroundRefreshInterval;
  final Duration maxSnapshotAge;
  final bool enableFreshnessTimer;
  final bool enableEventPolling;
  final Duration startupCatalogRefreshTimeout;
  final Duration startupCatalogRefreshInterval;
  final Duration routeVerificationInterval;
  final Duration metricsUpdateInterval;

  /// Store-side upper bound for one speed test. The API has its own request
  /// timeout; this guarantees [speedTestRunning] cannot stick true even if a
  /// diagnostics API implementation or transport hangs past it.
  final Duration speedTestTimeout;

  /// Clock for peer-traffic interval samples; tests inject a deterministic
  /// clock without changing production wall-clock behavior.
  final DateTime Function() _now;

  Timer? _timer;
  Timer? _staleTimer;
  Future<void>? _eventLoopFuture;
  var _disposed = false;
  DiagnosticsSnapshot? _snapshot;
  var _healthReachable = false;
  var _routeHealthy = false;
  final _refreshingNotifier = ValueNotifier<bool>(false);
  final _refreshActivityNotifier = ValueNotifier<bool>(false);
  final _speedTestActivity = ValueNotifier<int>(0);
  final _peerTrafficActivity = ValueNotifier<int>(0);
  int _overviewRevision = 0;
  var _daemonBusy = false;
  var _daemonStarting = false;
  ({int revision, String networkId})? _primaryLaunchIntent;
  var _autoRefreshEnabled = false;
  var _appInForeground = true;
  var _snapshotStale = false;
  var _statusSnapshotTimedOut = false;
  var _startupCatalogSettleDepth = 0;
  var _refreshPending = false;
  var _refreshGeneration = 0;
  int? _explicitRefreshGeneration;
  var _consecutiveHealthFailures = 0;
  Future<void>? _refreshFuture;
  Future<void>? _automaticRefreshFuture;
  String? _lastError;
  String? _lastHealthError;
  String? _lastStatusError;
  String? _lastDaemonMessage;
  String? _lastDaemonManualCommand;
  DaemonStartupFailureCode? _lastDaemonFailureCode;
  DateTime? _lastFetchedAt;
  DateTime? _lastSuccessfulStatusAt;
  DateTime? _lastAutomaticRefreshAt;
  DateTime? _lastPeerTrafficSampleAt;
  DateTime? _peerTransferIntervalStartAt;
  DateTime? _lastRouteVerificationAt;
  Duration? _lastRequestDuration;
  var _speedTestRunning = false;
  var _speedTestRunId = 0;
  final _speedTestClock = Stopwatch();
  SpeedTestResult? _lastSpeedTestResult;
  String? _lastSpeedTestError;
  String? _speedTestPeerVirtualIp;
  String? _speedTestPeerNodeId;
  DateTime? _speedTestStartedAt;
  ({
    int? processId,
    int? runtimeIncarnation,
    int networkGeneration,
    String networkId,
    String nodeId,
    String peerNodeId,
    String peerVirtualIp,
  })?
  _speedTestOwner;
  var _peerTrafficSamples = <String, _PeerTrafficSample>{};
  _PeerTrafficOwner? _peerTrafficOwner;
  int? _peerTrafficUptimeMs;
  var _peerTransferRatesBytesPerSecond = <String, int>{};
  var _peerDirectionalTransferRates = <String, PeerTransferRate>{};
  var _peerTrafficRevision = 0;
  final _peerOrder = <String, int>{};
  var _nextPeerOrder = 0;
  final _peerOnlineState = <String, bool>{};
  final _peerOnlineOrder = <String, int>{};
  var _nextPeerOnlineOrder = 0;
  late String _lastDiagnosticsUrl;
  late String _lastAccountSession;
  var _lastAccountHasAuthToken = false;
  bool _sessionChanging = false;
  bool _accountRequiresRestart = false;
  String? _retiredSessionNodeId;
  int? _retiredSessionProcessId;
  int? _retiredSessionRuntimeIncarnation;
  late _PrimaryLaunchConfiguration _committedPrimaryConfiguration;
  _PrimaryLaunchConfiguration? _appliedPrimaryConfiguration;
  bool _primaryConfigurationPending = false;
  _PrimaryStartWitness? _primaryStartWitness;

  int get sessionRevision => _refreshGeneration;
  bool get sessionChanging => _sessionChanging;
  bool get accountRequiresRestart => _accountRequiresRestart;
  bool get primaryConfigurationPending => _primaryConfigurationPending;
  DiagnosticsSnapshot? get snapshot => _snapshot;
  bool get healthReachable => _healthReachable;
  bool get daemonReachable => _healthReachable || _snapshot != null;
  String get primaryNetworkId {
    final running = _snapshot?.networkId.trim();
    return running == null || running.isEmpty
        ? settingsStore.settings.networkId
        : running;
  }

  bool get canStartPersonalNetwork =>
      !_disposed &&
      !_sessionChanging &&
      !_daemonBusy &&
      !daemonReachable &&
      !parallelRooms.connectionsPaused &&
      PlatformCapabilities.current().canAutoStartPersonalNetwork;
  bool get routeHealthy => _routeHealthy;
  bool get online => _healthReachable && _snapshot != null;
  bool get statusReachable => _snapshot != null;
  bool get refreshing => _refreshingNotifier.value;
  bool get refreshActivityVisible => _refreshActivityNotifier.value;
  bool get daemonBusy => _daemonBusy;
  bool get daemonStarting => _daemonStarting;

  /// Read-only presentation hint for the in-flight command, not a running
  /// network or permission to route an action. Never carry it across owners.
  String? get primaryStartingNetworkId {
    final intent = _primaryLaunchIntent;
    return _daemonStarting && intent?.revision == _refreshGeneration
        ? intent?.networkId
        : null;
  }

  bool get autoRefreshEnabled => _autoRefreshEnabled;
  bool get appInForeground => _appInForeground;
  int get eventLoopGeneration => lifecycleCoordinator.eventLoopGeneration;
  bool get snapshotStale => _snapshotStale;
  bool get statusSnapshotTimedOut => _statusSnapshotTimedOut;
  bool get startupCatalogSettling => _startupCatalogSettleDepth > 0;
  String? get lastError => _lastError;
  String? get lastHealthError => _lastHealthError;
  String? get lastStatusError => _lastStatusError;
  String? get lastDaemonMessage => _lastDaemonMessage;
  String? get lastDaemonManualCommand => _lastDaemonManualCommand;
  DaemonStartupFailureCode? get lastDaemonFailureCode => _lastDaemonFailureCode;
  DateTime? get lastFetchedAt => _lastFetchedAt;
  DateTime? get lastSuccessfulStatusAt => _lastSuccessfulStatusAt;
  Duration? get lastRequestDuration => _lastRequestDuration;
  bool get speedTestRunning => _speedTestRunning;
  int get speedTestRunId => _speedTestRunId;
  Duration get speedTestElapsed => _speedTestClock.elapsed;
  SpeedTestResult? get lastSpeedTestResult => _lastSpeedTestResult;
  String? get lastSpeedTestError => _lastSpeedTestError;
  String? get speedTestPeerVirtualIp => _speedTestPeerVirtualIp;
  DateTime? get speedTestStartedAt => _speedTestStartedAt;
  Map<String, int> get peerTransferRatesBytesPerSecond =>
      Map.unmodifiable(_peerTransferRatesBytesPerSecond);

  /// Monotonic revision for traffic sampling/rate publication. Used by the
  /// NetworkOverview cache so unrelated store notifications do not rebuild it.
  int get peerTrafficRevision => _peerTrafficRevision;

  /// Actual counter sampling instant, not a refresh timestamp. It may refer
  /// to the first (baseline-only) sample or a stale snapshot. Consumers must
  /// independently require fresh scope data and measured directional rates.
  DateTime? get peerTransferSampleAt => _lastPeerTrafficSampleAt;

  /// Start of the counter-delta interval shared by the published rates.
  /// A baseline or a reset is not a measurement.
  DateTime? get peerTransferIntervalStartAt => _peerTransferIntervalStartAt;

  Map<String, PeerTransferRate> get peerDirectionalTransferRates =>
      Map.unmodifiable(_peerDirectionalTransferRates);

  /// Monotonic signal for each settled interval sample. Chart widgets listen
  /// here so idle/equal-rate intervals stay continuous without waking broader
  /// data listeners for unchanged snapshots.
  ValueListenable<int> get peerTrafficActivity => _peerTrafficActivity;

  List<PeerSnapshot> stablePeerOrder(Iterable<PeerSnapshot> peers) {
    final byKey = <String, PeerSnapshot>{};
    for (final peer in peers) {
      final key = _peerOrderKey(peer);
      _peerOrder.putIfAbsent(key, () => _nextPeerOrder++);
      byKey[key] = peer;
    }
    _recordPeerPresence(byKey.values);
    final ordered = byKey.values.toList();
    ordered.sort(_comparePeerPresentationOrder);
    return ordered;
  }

  void recordPeerPresence(Iterable<PeerSnapshot> peers) {
    final byKey = <String, PeerSnapshot>{};
    for (final peer in peers) {
      byKey[_peerOrderKey(peer)] = peer;
    }
    _recordPeerPresence(byKey.values, markMissingOffline: true);
  }

  void _recordPeerPresence(
    Iterable<PeerSnapshot> peers, {
    bool markMissingOffline = false,
  }) {
    final currentKeys = <String>{};
    for (final peer in peers) {
      final key = _peerOrderKey(peer);
      currentKeys.add(key);
      _peerOrder.putIfAbsent(key, () => _nextPeerOrder++);
      final online = _peerIsOnline(peer);
      final wasOnline = _peerOnlineState[key];
      if (online && wasOnline != true) {
        _peerOnlineOrder[key] = _nextPeerOnlineOrder++;
      } else if (online && !_peerOnlineOrder.containsKey(key)) {
        _peerOnlineOrder[key] = _nextPeerOnlineOrder++;
      }
      _peerOnlineState[key] = online;
    }
    if (markMissingOffline) {
      for (final key in _peerOnlineState.keys.toList()) {
        if (!currentKeys.contains(key)) _peerOnlineState[key] = false;
      }
    }
  }

  int _comparePeerPresentationOrder(PeerSnapshot left, PeerSnapshot right) {
    final leftOnline = _peerIsOnline(left);
    final rightOnline = _peerIsOnline(right);
    if (leftOnline != rightOnline) return leftOnline ? -1 : 1;
    if (leftOnline) {
      final byOnlineOrder =
          (_peerOnlineOrder[_peerOrderKey(left)] ?? _nextPeerOnlineOrder)
              .compareTo(
                _peerOnlineOrder[_peerOrderKey(right)] ?? _nextPeerOnlineOrder,
              );
      if (byOnlineOrder != 0) return byOnlineOrder;
    }
    return _peerOrder[_peerOrderKey(left)]!.compareTo(
      _peerOrder[_peerOrderKey(right)]!,
    );
  }

  static bool _peerIsOnline(PeerSnapshot peer) =>
      peer.online && peer.path != 'offline';

  static String _peerOrderKey(PeerSnapshot peer) {
    final nodeId = peer.nodeId.trim();
    if (nodeId.isNotEmpty) return 'node:$nodeId';
    final virtualIp = peer.virtualIp.trim();
    if (virtualIp.isNotEmpty) return 'ip:$virtualIp';
    return 'name:${peer.displayName}';
  }

  void startPolling() {
    setAutoRefresh(enabled: true, refreshImmediately: true);
  }

  void setAutoRefresh({
    required bool enabled,
    bool refreshImmediately = false,
  }) {
    if (_disposed) return;
    if (_autoRefreshEnabled == enabled) {
      if (enabled && refreshImmediately) {
        unawaited(refreshUntilPeerCatalogSettled(silent: true));
      }
      if (enabled) _ensureEventLoop();
      return;
    }
    _autoRefreshEnabled = enabled;
    if (!enabled) _lastAutomaticRefreshAt = null;
    _schedulePolling();
    if (enabled) {
      _ensureEventLoop();
    } else {
      lifecycleCoordinator.invalidateEventLoop();
      _eventLoopFuture = null;
    }
    if (enabled && refreshImmediately) {
      unawaited(refreshUntilPeerCatalogSettled(silent: true));
    }
    notifyListeners();
  }

  void updateAppLifecycleState(AppLifecycleState state) {
    if (_disposed) return;
    final appInForeground = state == AppLifecycleState.resumed;
    final transition = appInForeground
        ? lifecycleCoordinator.onAppResumed()
        : lifecycleCoordinator.onAppBackgrounded();
    if (transition.outcome != MobileLifecycleOutcome.applied) return;
    _appInForeground = appInForeground;
    if (!appInForeground) {
      _eventLoopFuture = null;
    }
    _schedulePolling();
    if (_autoRefreshEnabled && appInForeground) {
      unawaited(_refreshAfterResume());
    }
    notifyListeners();
  }

  Future<void> _refreshAfterResume() async {
    var appEpoch = lifecycleCoordinator.appEpoch;
    try {
      final androidStatus = await daemonController.androidStatus();
      if (!lifecycleCoordinator.acceptsAppEpoch(appEpoch) ||
          !_appInForeground) {
        return;
      }
      final bridgeIncarnation = androidStatus?.bridgeIncarnation;
      if (bridgeIncarnation != null) {
        final transition = lifecycleCoordinator.observeBridge(
          bridgeIncarnation,
        );
        if (transition.outcome == MobileLifecycleOutcome.staleRejected) {
          return;
        }
        appEpoch = lifecycleCoordinator.appEpoch;
      }
    } catch (_) {}
    if (!lifecycleCoordinator.acceptsAppEpoch(appEpoch) || !_appInForeground) {
      return;
    }
    await refresh(silent: true);
    if (!lifecycleCoordinator.acceptsAppEpoch(appEpoch) ||
        !_autoRefreshEnabled ||
        !_appInForeground) {
      return;
    }
    _ensureEventLoop();
  }

  void _schedulePolling() {
    _timer?.cancel();
    _timer = null;
    if (!_autoRefreshEnabled || _disposed) return;
    final interval = _appInForeground
        ? autoRefreshInterval
        : backgroundRefreshInterval;
    _timer = Timer.periodic(
      interval,
      (_) => unawaited(_refreshAutomatically()),
    );
  }

  void _ensureEventLoop() {
    if (!enableEventPolling ||
        !_autoRefreshEnabled ||
        !_appInForeground ||
        _disposed ||
        _snapshot == null ||
        _eventLoopFuture != null) {
      return;
    }
    final generation = lifecycleCoordinator.eventLoopGeneration;
    final url = settingsStore.settings.diagnosticsUrl;
    late final Future<void> loop;
    loop = _runEventLoop(url, generation, lifecycleCoordinator.appEpoch);
    _eventLoopFuture = loop;
    unawaited(
      loop.whenComplete(() {
        if (identical(_eventLoopFuture, loop)) _eventLoopFuture = null;
      }),
    );
  }

  Future<void> _runEventLoop(String url, int generation, int appEpoch) async {
    var cursor = _snapshot?.revision ?? 0;
    var processId = _snapshot?.processId;
    while (!_disposed &&
        _autoRefreshEnabled &&
        _appInForeground &&
        generation == lifecycleCoordinator.eventLoopGeneration &&
        lifecycleCoordinator.acceptsEventLoop(
          appEpoch: appEpoch,
          generation: generation,
        ) &&
        url == settingsStore.settings.diagnosticsUrl &&
        _snapshot != null) {
      EventsResponse response;
      try {
        response = await diagnosticsApi.fetchEvents(
          url,
          since: cursor,
          processId: processId,
        );
      } catch (_) {
        if (_disposed ||
            generation != lifecycleCoordinator.eventLoopGeneration ||
            !lifecycleCoordinator.acceptsEventLoop(
              appEpoch: appEpoch,
              generation: generation,
            )) {
          return;
        }
        await Future<void>.delayed(const Duration(seconds: 1));
        continue;
      }
      if (_disposed ||
          !_autoRefreshEnabled ||
          generation != lifecycleCoordinator.eventLoopGeneration ||
          !lifecycleCoordinator.acceptsEventLoop(
            appEpoch: appEpoch,
            generation: generation,
          ) ||
          url != settingsStore.settings.diagnosticsUrl) {
        return;
      }
      final current = _snapshot;
      if (current == null) return;
      if (current.processId != processId) {
        processId = current.processId;
        cursor = current.revision;
        continue;
      }
      final ringGap = response.oldestSeq > 0 && response.oldestSeq > cursor + 1;
      final revisionReset = response.revision < cursor;
      final eventProcessChanged =
          response.processId != null &&
          processId != null &&
          response.processId != processId;
      final hasChange =
          response.revision > cursor ||
          response.events.any((event) => event.seq > cursor);
      if (response.resetRequired ||
          ringGap ||
          revisionReset ||
          eventProcessChanged ||
          hasChange) {
        final beforeRevision = current.revision;
        await _refreshAutomatically();
        if (_disposed ||
            generation != lifecycleCoordinator.eventLoopGeneration ||
            !lifecycleCoordinator.acceptsEventLoop(
              appEpoch: appEpoch,
              generation: generation,
            )) {
          return;
        }
        final refreshed = _snapshot;
        if (refreshed == null) return;
        processId = refreshed.processId;
        cursor = refreshed.revision;
        if (refreshed.processId == current.processId &&
            cursor <= beforeRevision &&
            response.revision > cursor) {
          await Future<void>.delayed(const Duration(milliseconds: 250));
        }
      } else {
        await Future<void>.delayed(const Duration(milliseconds: 250));
      }
    }
  }

  Future<void> _refreshAutomatically() {
    final existing = _automaticRefreshFuture;
    if (existing != null) return existing;
    final future = _runAutomaticRefresh();
    _automaticRefreshFuture = future;
    unawaited(
      future.then<void>(
        (_) {
          if (identical(_automaticRefreshFuture, future)) {
            _automaticRefreshFuture = null;
          }
        },
        onError: (Object error, StackTrace stackTrace) {
          if (identical(_automaticRefreshFuture, future)) {
            _automaticRefreshFuture = null;
          }
        },
      ),
    );
    return future;
  }

  Future<void> _runAutomaticRefresh() async {
    final interval = _appInForeground
        ? autoRefreshInterval
        : backgroundRefreshInterval;
    final last = _lastAutomaticRefreshAt;
    if (last != null) {
      final remaining = interval - DateTime.now().difference(last);
      if (remaining > Duration.zero) await Future<void>.delayed(remaining);
    }
    if (_disposed || !_autoRefreshEnabled) return;
    _lastAutomaticRefreshAt = DateTime.now();
    // Keep critical connection state polling alive while a speed test runs.
    // Speed-test progress is delivered through speedTestActivity, and
    // unchanged snapshots still do not notify data listeners.
    await refresh(silent: true);
  }

  bool get _canControlLocalDaemon =>
      PlatformCapabilities.current().canControlLocalDaemon;

  bool _matchesRetiredSession(DiagnosticsSnapshot snapshot) {
    final retiredNodeId = _retiredSessionNodeId;
    final retiredProcessId = _retiredSessionProcessId;
    if (retiredNodeId == null && retiredProcessId == null) return false;
    return snapshot.nodeId == retiredNodeId &&
        snapshot.processId == retiredProcessId &&
        snapshot.runtimeIncarnation == _retiredSessionRuntimeIncarnation;
  }

  void _captureRetiredSessionIdentity() {
    final active = _snapshot;
    if (active == null) return;
    _retiredSessionNodeId = active.nodeId;
    _retiredSessionProcessId = active.processId;
    _retiredSessionRuntimeIncarnation = active.runtimeIncarnation;
  }

  void _clearRetiredSessionIdentity() {
    _retiredSessionNodeId = null;
    _retiredSessionProcessId = null;
    _retiredSessionRuntimeIncarnation = null;
  }

  Future<void> refresh({bool silent = false}) {
    if (_disposed || _sessionChanging) {
      return Future<void>.value();
    }
    if (_accountRequiresRestart && silent && _canControlLocalDaemon) {
      return Future<void>.value();
    }
    _refreshPending = true;
    final activeRefresh = _refreshFuture;
    if (activeRefresh != null) {
      if (!silent) {
        _explicitRefreshGeneration = _refreshGeneration;
        _setRefreshActivityVisible(true);
      }
      return activeRefresh;
    }
    _setRefreshActivityVisible(!silent);
    _explicitRefreshGeneration = silent ? null : _refreshGeneration;
    final completer = Completer<void>();
    _refreshFuture = completer.future;
    unawaited(_runRefreshLoop(completer));
    return completer.future;
  }

  Future<void> _runRefreshLoop(Completer<void> completer) async {
    _setRefreshing(true);
    var dataChanged = false;
    var trafficChanged = false;
    try {
      do {
        _refreshPending = false;
        final generation = _refreshGeneration;
        final url = settingsStore.settings.diagnosticsUrl;
        final allowDuringRestart =
            !_canControlLocalDaemon ||
            (refreshActivityVisible &&
                _explicitRefreshGeneration == generation);
        final before = _refreshDataState();
        await _refreshOnce(
          url,
          generation,
          throttleMetrics: !refreshActivityVisible,
          allowDuringRestart: allowDuringRestart,
        );
        final after = _refreshDataState();
        if (!before.sameAs(after)) {
          dataChanged = true;
        } else if (!before.sameTraffic(after)) {
          trafficChanged = true;
        }
      } while (_refreshPending &&
          !_disposed &&
          !_sessionChanging &&
          (!_accountRequiresRestart ||
              !_canControlLocalDaemon ||
              (refreshActivityVisible &&
                  _explicitRefreshGeneration == _refreshGeneration)));
      completer.complete();
    } catch (error, stackTrace) {
      completer.completeError(error, stackTrace);
    } finally {
      if (identical(_refreshFuture, completer.future)) _refreshFuture = null;
      _setRefreshing(false);
      _setRefreshActivityVisible(false);
      _explicitRefreshGeneration = null;
      if (!_disposed) {
        if (dataChanged) {
          notifyListeners();
        } else if (trafficChanged) {
          _peerTrafficActivity.value += 1;
        }
      }
    }
  }

  _RefreshDataState _refreshDataState() => _RefreshDataState(
    snapshot: _snapshot,
    healthReachable: _healthReachable,
    snapshotStale: _snapshotStale,
    statusSnapshotTimedOut: _statusSnapshotTimedOut,
    routeHealthy: _routeHealthy,
    lastError: _lastError,
    lastHealthError: _lastHealthError,
    lastStatusError: _lastStatusError,
    consecutiveHealthFailures: _consecutiveHealthFailures,
    rates: Map<String, int>.of(_peerTransferRatesBytesPerSecond),
    directionalRates: Map<String, PeerTransferRate>.of(
      _peerDirectionalTransferRates,
    ),
    trafficRevision: _peerTrafficRevision,
    trafficSampleAt: _lastPeerTrafficSampleAt,
    trafficIntervalStartAt: _peerTransferIntervalStartAt,
  );

  bool _primaryRoomPolicyChecking = false;
  DateTime? _lastPrimaryRoomPolicyCheck;

  Future<void> _checkPrimaryRoomPolicy(int generation) async {
    final settings = settingsStore.settings;
    final runtime = _snapshot;
    final roomId = runtime?.networkId.trim();
    if (!Platform.isAndroid ||
        roomId == null ||
        !isRoomNetwork(roomId) ||
        roomId != settings.networkId ||
        _daemonBusy ||
        _primaryRoomPolicyChecking ||
        settings.authToken.isEmpty) {
      return;
    }
    final now = DateTime.now();
    if (_lastPrimaryRoomPolicyCheck != null &&
        now.difference(_lastPrimaryRoomPolicyCheck!) <
            const Duration(seconds: 5)) {
      return;
    }
    _primaryRoomPolicyChecking = true;
    _lastPrimaryRoomPolicyCheck = now;
    final api = RoomApi(
      server: settings.controlServer,
      token: settings.authToken,
    );
    try {
      String? reason;
      try {
        final roster = await api.roster(roomId);
        final identity = await daemonController.roomDeviceIdentity(settings);
        if (identity != null) {
          for (final access in roster.deviceAccess) {
            if (access['public_key'] == identity['public_key'] &&
                access['state'] != 'allowed') {
              reason = '本机已被远程断开或限制连接，请检查房间设备权限';
            }
          }
        }
      } on RoomException catch (error) {
        if (error.code != 'room_access') rethrow;
        reason = '此账号已退出或被移出房间';
      }
      if (reason != null &&
          !_disposed &&
          !_daemonBusy &&
          _snapshot?.networkId.trim() == roomId &&
          (runtime?.processId, runtime?.runtimeIncarnation) ==
              (_snapshot?.processId, _snapshot?.runtimeIncarnation) &&
          settingsStore.settings.networkId == roomId &&
          generation == _refreshGeneration &&
          accountSessionKey(settings) ==
              accountSessionKey(settingsStore.settings)) {
        await stopPrimaryDaemon();
        _lastError = reason;
        if (!_disposed) notifyListeners();
      }
    } catch (_) {
      // Control-plane outages are handled by the daemon's bounded room lease.
      // They must not be mistaken for an explicit remote disconnect.
    } finally {
      api.close();
      _primaryRoomPolicyChecking = false;
    }
  }

  Future<void> _refreshOnce(
    String url,
    int generation, {
    required bool throttleMetrics,
    bool allowDuringRestart = false,
  }) async {
    unawaited(_checkPrimaryRoomPolicy(generation));
    final stopwatch = Stopwatch()..start();
    final appEpoch = lifecycleCoordinator.appEpoch;
    bool acceptsLifecycle() =>
        !_disposed &&
        !_sessionChanging &&
        (!_accountRequiresRestart || allowDuringRestart) &&
        lifecycleCoordinator.acceptsAppEpoch(appEpoch);
    try {
      final health = await diagnosticsApi.fetchHealth(url);
      if (generation != _refreshGeneration) {
        _refreshPending = true;
        return;
      }
      if (!acceptsLifecycle()) return;
      _lastHealthError = null;
      _lastStatusError = null;
      _healthReachable = health;
      if (!health) {
        _statusSnapshotTimedOut = false;
        _consecutiveHealthFailures += 1;
        _invalidateSpeedTestForConnectionChange();
        if (throttleMetrics &&
            _snapshot != null &&
            _consecutiveHealthFailures < _automaticHealthFailureThreshold) {
          _snapshotStale = true;
          _clearPeerTrafficSampling();
        } else {
          _clearSnapshot();
        }
        _routeHealthy = false;
        _lastHealthError =
            diagnosticsApi.healthFailureFor(url)?.toString() ??
            'GET /health is offline or unreadable';
        _lastStatusError = 'GET /status skipped because /health is offline';
        _lastError = _lastHealthError;
        _lastFetchedAt = DateTime.now();
        return;
      }
      _consecutiveHealthFailures = 0;
      try {
        final snapshot = await diagnosticsApi.fetchStatus(url);
        if (generation != _refreshGeneration) {
          _refreshPending = true;
          return;
        }
        if (!acceptsLifecycle()) return;
        final fetchedAt = _now();
        if (_accountRequiresRestart &&
            _canControlLocalDaemon &&
            _matchesRetiredSession(snapshot)) {
          _clearSnapshot();
          _healthReachable = false;
          _routeHealthy = false;
          _lastError = null;
          _lastFetchedAt = fetchedAt;
          return;
        }
        if (!_snapshotCanReplace(snapshot, _snapshot)) {
          _lastError = null;
          _lastFetchedAt = fetchedAt;
          return;
        }
        var routeHealthy = _routeHealthy;
        DateTime? routeVerifiedAt;
        if (_shouldVerifyRoutes(fetchedAt)) {
          try {
            final routes = await diagnosticsApi.verifyRoutes(url);
            if (!acceptsLifecycle() || generation != _refreshGeneration) return;
            routeHealthy = routes.healthy;
          } catch (_) {
            if (!acceptsLifecycle()) return;
            routeHealthy = false;
          } finally {
            if (acceptsLifecycle()) routeVerifiedAt = DateTime.now();
          }
        }
        if (!acceptsLifecycle() || generation != _refreshGeneration) return;
        final daemonTransition = lifecycleCoordinator.observeDaemon(
          processId: snapshot.processId,
          runtimeIncarnation: snapshot.runtimeIncarnation,
          revision: snapshot.revision,
        );
        if (daemonTransition.outcome == MobileLifecycleOutcome.staleRejected ||
            daemonTransition.outcome == MobileLifecycleOutcome.failed) {
          _lastError = null;
          _lastFetchedAt = fetchedAt;
          return;
        }
        if (daemonTransition.outcome == MobileLifecycleOutcome.applied) {
          if (daemonTransition.oldIdentity.daemonProcessId !=
                  snapshot.processId ||
              daemonTransition.oldIdentity.daemonRuntimeIncarnation !=
                  snapshot.runtimeIncarnation) {
            // A replacement runtime does not prove which configuration it
            // received. Only this owner's successful start can confirm that.
            _appliedPrimaryConfiguration = null;
            _eventLoopFuture = null;
            _invalidateSpeedTestForConnectionChange();
          }
        }
        // Always advance the traffic sampler so idle rates expire even when
        // the status content (minus uptime) is unchanged. The sampler itself
        // is throttled in silent refresh mode.
        _updatePeerTrafficRates(snapshot, fetchedAt, throttle: throttleMetrics);
        _accountRequiresRestart = false;
        _clearRetiredSessionIdentity();
        _snapshot = snapshot;
        _statusSnapshotTimedOut = false;
        _primaryStartWitness?.observe(snapshot, generation);
        _routeHealthy = routeHealthy;
        if (routeVerifiedAt != null) _lastRouteVerificationAt = routeVerifiedAt;
        _lastError = null;
        _lastFetchedAt = fetchedAt;
        if (snapshot.hasFreshPeerSnapshot) {
          recordPeerPresence(snapshot.peers);
          _lastSuccessfulStatusAt = fetchedAt;
          _markSnapshotFresh();
        } else {
          _snapshotStale = true;
          _staleTimer?.cancel();
          _staleTimer = null;
        }
        _reconcileSpeedTestWithSnapshot(snapshot);
        _ensureEventLoop();
      } catch (error) {
        if (generation != _refreshGeneration) {
          _refreshPending = true;
          return;
        }
        if (!acceptsLifecycle()) return;
        final snapshotTimedOut =
            error is DiagnosticsApiException &&
            error.reasonCode == 'status_snapshot_timeout';
        _statusSnapshotTimedOut = snapshotTimedOut;
        if (!snapshotTimedOut) {
          _clearSnapshot();
          _lastStatusError =
              error is DiagnosticsApiException && error.statusCode == 401
              ? 'local_diagnostics_auth_failed'
              : 'GET /status failed: $error';
          _lastError = _lastStatusError;
        } else {
          _invalidateSpeedTestForConnectionChange();
          _lastStatusError = null;
          _lastError = null;
        }
        _lastFetchedAt = DateTime.now();
      }
    } catch (error) {
      if (generation != _refreshGeneration) {
        _refreshPending = true;
        return;
      }
      if (!acceptsLifecycle()) return;
      _healthReachable = false;
      _statusSnapshotTimedOut = false;
      _clearSnapshot();
      _lastHealthError = 'GET /health failed: $error';
      _lastStatusError = 'GET /status skipped because /health failed';
      _lastError = _lastHealthError;
      _lastFetchedAt = DateTime.now();
    } finally {
      stopwatch.stop();
      if (generation == _refreshGeneration && acceptsLifecycle()) {
        _lastRequestDuration = stopwatch.elapsed;
      }
    }
  }

  void _notifySessionChanged() {
    if (!_disposed) notifyListeners();
  }

  void _clearSnapshot() {
    _invalidateSpeedTestForConnectionChange();
    _snapshot = null;
    _snapshotStale = false;
    _clearPeerTrafficSampling();
    _staleTimer?.cancel();
    _staleTimer = null;
    _lastRouteVerificationAt = null;
  }

  void _clearPeerTrafficSampling() {
    _peerTrafficRevision += 1;
    _peerTrafficSamples = <String, _PeerTrafficSample>{};
    _peerTrafficOwner = null;
    _peerTrafficUptimeMs = null;
    _peerTransferRatesBytesPerSecond = <String, int>{};
    _peerDirectionalTransferRates = <String, PeerTransferRate>{};
    _lastPeerTrafficSampleAt = null;
    _peerTransferIntervalStartAt = null;
  }

  bool _shouldVerifyRoutes(DateTime now) {
    if (routeVerificationInterval <= Duration.zero) return true;
    final last = _lastRouteVerificationAt;
    return last == null || now.difference(last) >= routeVerificationInterval;
  }

  void _updatePeerTrafficRates(
    DiagnosticsSnapshot snapshot,
    DateTime fetchedAt, {
    required bool throttle,
  }) {
    // A successful HTTP response can still contain a cached or incomplete
    // catalog. Never use it as a rate baseline, including inside the throttle.
    if (!snapshot.hasFreshPeerSnapshot ||
        snapshot.stats.totalPeers != snapshot.peers.length) {
      _clearPeerTrafficSampling();
      return;
    }
    final owner = (
      processId: snapshot.processId,
      runtimeIncarnation: snapshot.runtimeIncarnation,
      nodeId: snapshot.nodeId,
      networkId: snapshot.networkId,
      networkGeneration: snapshot.networkGeneration,
    );
    final previousUptime = _peerTrafficUptimeMs;
    final restarted =
        previousUptime != null &&
        previousUptime > 0 &&
        snapshot.uptimeMs > 0 &&
        snapshot.uptimeMs < previousUptime;
    if (_snapshotStale || owner != _peerTrafficOwner || restarted) {
      _clearPeerTrafficSampling();
    }
    _peerTrafficOwner = owner;
    _peerTrafficUptimeMs = snapshot.uptimeMs;

    final eligible = <String, PeerSnapshot>{};
    for (final peer in snapshot.peers) {
      final nodeId = peer.nodeId.trim();
      final sent = peer.reportedBytesSent;
      final received = peer.reportedBytesReceived;
      if (nodeId.isEmpty ||
          !peer.online ||
          peer.path == 'offline' ||
          sent == null ||
          received == null ||
          sent < 0 ||
          received < 0) {
        continue;
      }
      eligible[nodeId] = peer;
    }
    _peerTrafficSamples.removeWhere((nodeId, sample) {
      final peer = eligible[nodeId];
      return peer == null ||
          sample.identity != _peerTrafficIdentity(peer) ||
          peer.reportedBytesSent! < sample.bytesSent ||
          peer.reportedBytesReceived! < sample.bytesReceived;
    });
    _peerTransferRatesBytesPerSecond.removeWhere(
      (nodeId, _) => !_peerTrafficSamples.containsKey(nodeId),
    );
    _peerDirectionalTransferRates.removeWhere(
      (nodeId, _) => !_peerTrafficSamples.containsKey(nodeId),
    );

    final lastSampleAt = _lastPeerTrafficSampleAt;
    if (throttle &&
        lastSampleAt != null &&
        fetchedAt.difference(lastSampleAt) < metricsUpdateInterval) {
      return;
    }
    final nextSamples = <String, _PeerTrafficSample>{};
    final nextRates = <String, int>{};
    final nextDirectionalRates = <String, PeerTransferRate>{};
    for (final entry in eligible.entries) {
      final nodeId = entry.key;
      final peer = entry.value;
      final sent = peer.reportedBytesSent!;
      final received = peer.reportedBytesReceived!;
      final previous = _peerTrafficSamples[nodeId];
      if (previous != null) {
        final elapsedMicros = fetchedAt
            .difference(previous.fetchedAt)
            .inMicroseconds;
        final sentDelta = sent - previous.bytesSent;
        final receivedDelta = received - previous.bytesReceived;
        if (elapsedMicros > 0 && sentDelta >= 0 && receivedDelta >= 0) {
          final uploadBytesPerSecond =
              (sentDelta * Duration.microsecondsPerSecond / elapsedMicros)
                  .round();
          final downloadBytesPerSecond =
              (receivedDelta * Duration.microsecondsPerSecond / elapsedMicros)
                  .round();
          nextDirectionalRates[nodeId] = PeerTransferRate(
            uploadBytesPerSecond: uploadBytesPerSecond,
            downloadBytesPerSecond: downloadBytesPerSecond,
          );
          nextRates[nodeId] = uploadBytesPerSecond + downloadBytesPerSecond;
        }
      }
      nextSamples[nodeId] = _PeerTrafficSample(
        identity: _peerTrafficIdentity(peer),
        bytesSent: sent,
        bytesReceived: received,
        fetchedAt: fetchedAt,
      );
    }
    _peerTrafficSamples = nextSamples;
    _peerTransferRatesBytesPerSecond = nextRates;
    _peerDirectionalTransferRates = nextDirectionalRates;
    _peerTrafficRevision += 1;
    _peerTransferIntervalStartAt =
        nextRates.isNotEmpty &&
            lastSampleAt != null &&
            fetchedAt.isAfter(lastSampleAt)
        ? lastSampleAt
        : null;
    _lastPeerTrafficSampleAt = fetchedAt;
  }

  void _markSnapshotFresh() {
    _snapshotStale = false;
    _staleTimer?.cancel();
    if (!enableFreshnessTimer) return;
    _staleTimer = Timer(maxSnapshotAge, () {
      if (_disposed || _snapshot == null || _snapshotStale) return;
      _snapshotStale = true;
      _clearPeerTrafficSampling();
      _invalidateSpeedTestForConnectionChange();
      notifyListeners();
    });
  }

  static bool _snapshotCanReplace(
    DiagnosticsSnapshot candidate,
    DiagnosticsSnapshot? current,
  ) {
    if (current == null) return true;
    final candidateProcess = candidate.processId;
    final currentProcess = current.processId;
    final candidateRuntime = candidate.runtimeIncarnation;
    final currentRuntime = current.runtimeIncarnation;

    // runtime_incarnation is an explicit embedded-runtime generation when
    // emitted (Android). Compare it before PID/uptime so a late old runtime
    // cannot replace a newer host runtime, and a newer runtime can replace
    // the same host PID with a reset revision/uptime.
    if (candidateRuntime != null && currentRuntime != null) {
      if (candidateRuntime > currentRuntime) return true;
      if (candidateRuntime < currentRuntime) return false;
    } else if (candidateRuntime == null && currentRuntime != null) {
      return false;
    } else if (candidateRuntime != null) {
      return true;
    }

    // Desktop daemons omit runtime_incarnation (both null is normal); PID is
    // the explicit process identity. A missing PID cannot erase a known one.
    if (candidateProcess != null && currentProcess != null) {
      if (candidateProcess != currentProcess) return true;
    } else if (currentProcess != null && candidateProcess == null) {
      return false;
    }

    // Same or unproven identity: ordering fields decide. Lower uptime is a
    // late older response, never by itself proof of a restart (which would
    // bypass revision/generation checks). Missing identity fields still use
    // revision/network_generation/uptime ordering for legacy responses.
    final olderUptime =
        candidate.uptimeMs > 0 &&
        current.uptimeMs > 0 &&
        candidate.uptimeMs < current.uptimeMs;
    if (candidate.revision < current.revision) return false;
    if (candidate.revision == current.revision) {
      if (candidate.networkGeneration < current.networkGeneration) return false;
      if (olderUptime) return false;
    }
    return true;
  }

  Future<void> refreshUntilPeerCatalogSettled({
    bool skipInitialRefresh = false,
    bool silent = false,
  }) async {
    if (_disposed) return;
    final generation = _refreshGeneration;
    final maskStartupErrors = _snapshot == null;
    if (maskStartupErrors) _beginStartupCatalogSettling();
    try {
      if (!skipInitialRefresh) await refresh(silent: silent);
      if (generation != _refreshGeneration || !_shouldSettlePeerCatalog()) {
        return;
      }
      final clock = Stopwatch()..start();
      var refreshCount = 1;
      var stableCatalogCount = 0;
      var previousSignature = _peerCatalogSignature(_snapshot);
      while (refreshCount < _startupCatalogMaxRefreshes &&
          clock.elapsed < startupCatalogRefreshTimeout &&
          !_disposed &&
          generation == _refreshGeneration) {
        final remaining = startupCatalogRefreshTimeout - clock.elapsed;
        final delay = startupCatalogRefreshInterval > remaining
            ? remaining
            : startupCatalogRefreshInterval;
        await Future<void>.delayed(
          delay > Duration.zero ? delay : Duration.zero,
        );
        if (_disposed || generation != _refreshGeneration) return;
        await refresh(silent: silent);
        refreshCount += 1;
        if (_disposed || generation != _refreshGeneration) return;
        final currentSnapshot = _snapshot;
        final currentSignature = _peerCatalogSignature(currentSnapshot);
        if (currentSignature == previousSignature) {
          stableCatalogCount += 1;
        } else {
          stableCatalogCount = 0;
        }
        previousSignature = currentSignature;
        if (!_shouldSettlePeerCatalog()) break;
        if (currentSnapshot?.health.controlConnected == true &&
            refreshCount >= _startupCatalogMinRefreshes &&
            stableCatalogCount >= 1) {
          break;
        }
      }
    } finally {
      if (maskStartupErrors) _endStartupCatalogSettling();
    }
  }

  void _beginStartupCatalogSettling() {
    _startupCatalogSettleDepth += 1;
    if (_startupCatalogSettleDepth == 1 && !_disposed) notifyListeners();
  }

  void _endStartupCatalogSettling() {
    if (_startupCatalogSettleDepth == 0) return;
    _startupCatalogSettleDepth -= 1;
    if (_startupCatalogSettleDepth == 0 && !_disposed) notifyListeners();
  }

  Future<DaemonCommandResult> startDaemon() => _startPrimaryNetwork();

  /// Start the personal profile without selecting it or replacing a primary
  /// runtime. The daemon boundary checks again before launching: UI status
  /// may still be empty if the application has just been opened.
  Future<DaemonCommandResult> startPersonalNetwork({bool automatic = false}) {
    if (!canStartPersonalNetwork) {
      return Future.value(
        const DaemonCommandResult(
          ok: false,
          message: 'The primary network is already active or busy.',
        ),
      );
    }
    return _startPrimaryNetwork(personal: true, automatic: automatic);
  }

  Future<DaemonCommandResult> _startPrimaryNetwork({
    bool personal = false,
    bool automatic = false,
  }) async {
    if (parallelRooms.connectionsPaused) {
      return const DaemonCommandResult(
        ok: false,
        message: 'All networks are shutting down.',
      );
    }
    final sourceSettings = settingsStore.settings;
    final launchSettings = personal
        ? _personalLaunchSettings(sourceSettings)
        : sourceSettings;
    final launchConfiguration = _primaryLaunchConfiguration(launchSettings);
    final revision = _refreshGeneration;
    final witness = _PrimaryStartWitness(revision);
    bool acceptsOwner() =>
        !_disposed &&
        revision == _refreshGeneration &&
        launchSettings.diagnosticsUrl ==
            settingsStore.settings.diagnosticsUrl &&
        accountSessionKey(launchSettings) ==
            accountSessionKey(settingsStore.settings);
    try {
      final result = await _runDaemonCommand(
        () async {
          int? vpnSettingsRevision;
          try {
            vpnSettingsRevision = await settingsStore
                .ensureVpnEngineSettingsSnapshot();
          } catch (_) {
            return const DaemonCommandResult(
              ok: false,
              message: '无法发布 Harmony VPN 配置，已拒绝启动。',
            );
          }
          bool acceptsLaunch() {
            if (!acceptsOwner() || parallelRooms.connectionsPaused) {
              return false;
            }
            final current = settingsStore.settings;
            if (!personal) return identical(sourceSettings, current);
            // The macOS launcher may save its administrator credential while
            // repairing the runtime directory. That changes the settings
            // object, not the captured account, endpoint or network inputs.
            return !daemonReachable &&
                (!automatic ||
                    !sourceSettings.autoStartPersonalNetwork ||
                    current.autoStartPersonalNetwork) &&
                _primaryLaunchConfiguration(_personalLaunchSettings(current)) ==
                    launchConfiguration;
          }

          if (!acceptsLaunch()) {
            return const DaemonCommandResult(
              ok: false,
              message: '启动期间配置已变化，请重试。',
            );
          }
          final started = personal
              ? await daemonController.startIfStopped(
                  launchSettings,
                  vpnSettingsRevision: vpnSettingsRevision,
                  interactive: !automatic,
                  launchAllowed: acceptsLaunch,
                )
              : await daemonController.start(
                  launchSettings,
                  vpnSettingsRevision: vpnSettingsRevision,
                );
          if (started.ok && acceptsOwner()) {
            _accountRequiresRestart = false;
            _clearRetiredSessionIdentity();
            _primaryStartWitness = witness;
          }
          return started;
        },
        settlePeerCatalog: true,
        launchedSettings: launchSettings,
      );
      if (result.ok &&
          acceptsOwner() &&
          witness.matches(_snapshot) &&
          (!personal || _snapshot!.networkId == launchSettings.networkId)) {
        _confirmPrimaryConfiguration(launchSettings);
      }
      return result;
    } finally {
      if (identical(_primaryStartWitness, witness)) _primaryStartWitness = null;
    }
  }

  AppSettings _personalLaunchSettings(AppSettings current) =>
      isRoomNetwork(current.networkId)
      ? personalNetworkSettings(current)
      : current;

  Future<DaemonCommandResult> stopDaemon() {
    cancelSpeedTest();
    return _runDaemonCommand(() {
      final primaryFuture = _stopPrimaryRuntime();
      if (!parallelRooms.hasSessions) {
        return primaryFuture;
      }
      return parallelRooms.withConnectionsPaused(() async {
        final rooms = await parallelRooms.stopAll();
        final primary = await primaryFuture;
        return DaemonCommandResult(
          ok: primary.ok && rooms.ok,
          message: !rooms.ok ? rooms.message : primary.message,
          manualCommand: primary.manualCommand,
          failureCode: primary.failureCode ?? rooms.failureCode,
          graceful: primary.graceful && rooms.graceful,
          forcedTermination:
              primary.forcedTermination || rooms.forcedTermination,
        );
      });
    });
  }

  Future<DaemonCommandResult> stopPrimaryDaemon() {
    cancelSpeedTest();
    return _runDaemonCommand(_stopPrimaryRuntime);
  }

  Future<void> runSpeedTest(PeerSnapshot peer) async {
    if (_disposed || _speedTestRunning) return;
    final peerVirtualIp = peer.virtualIp.trim();
    if (peerVirtualIp.isEmpty) return;
    final peerNodeId = peer.nodeId.trim();
    final runId = ++_speedTestRunId;
    final url = settingsStore.settings.diagnosticsUrl;
    final startedWithSnapshot = _snapshot != null;
    final owner = _speedTestOwnerForSnapshot(
      _snapshot,
      peerNodeId: peerNodeId,
      peerVirtualIp: peerVirtualIp,
    );
    _speedTestRunning = true;
    _speedTestPeerVirtualIp = peerVirtualIp;
    _speedTestPeerNodeId = peerNodeId;
    _speedTestStartedAt = DateTime.now();
    _speedTestOwner = owner;
    _speedTestClock
      ..reset()
      ..start();
    _lastSpeedTestResult = null;
    _lastSpeedTestError = null;
    _notifySpeedTestChanged();
    bool acceptsSession() {
      if (_disposed ||
          runId != _speedTestRunId ||
          url != settingsStore.settings.diagnosticsUrl) {
        return false;
      }
      final snapshot = _snapshot;
      if (snapshot == null) return !startedWithSnapshot;
      if (!_speedTestOwnerMatchesSnapshot(owner, snapshot)) return false;
      final currentPeer = _speedTestPeerInSnapshot(owner, snapshot);
      return snapshot.hasFreshPeerSnapshot &&
          !_snapshotStale &&
          !_statusSnapshotTimedOut &&
          currentPeer != null &&
          currentPeer.online &&
          currentPeer.path != 'offline';
    }

    try {
      final result = await diagnosticsApi
          .runSpeedTest(
            url,
            peerVirtualIp: peerVirtualIp,
            duration: const Duration(seconds: 10),
          )
          .timeout(
            speedTestTimeout,
            onTimeout: () {
              // A later run may already own the shared API cancel handle.
              // Only the run that still holds _speedTestRunId may cancel.
              if (!_disposed && _speedTestRunning && runId == _speedTestRunId) {
                diagnosticsApi.cancelSpeedTest();
              }
              throw const DiagnosticsApiException(
                'Speed test timed out',
                reasonCode: 'speedtest_timeout',
              );
            },
          );
      if (!acceptsSession()) return;
      if (result.peerVirtualIp.trim() != peerVirtualIp ||
          result.durationMs <= 0 ||
          !result.downloadMbps.isFinite ||
          !result.uploadMbps.isFinite ||
          result.downloadMbps < 0 ||
          result.uploadMbps < 0 ||
          result.downloadBytes < 0 ||
          result.uploadBytes < 0) {
        throw const DiagnosticsApiException(
          'The speed test returned an invalid result for this device.',
          reasonCode: 'speedtest_invalid_result',
        );
      }
      _lastSpeedTestResult = result;
    } catch (error) {
      if (acceptsSession()) _lastSpeedTestError = error.toString();
    } finally {
      // Only the run that still owns _speedTestRunId may clear the running
      // state. Even if the URL/session changed without a cancel callback, the
      // run terminates its own flag instead of leaving speedTestRunning true.
      if (!_disposed && runId == _speedTestRunId) {
        final sessionValid = acceptsSession();
        _speedTestClock.stop();
        _speedTestRunning = false;
        _speedTestStartedAt = null;
        if (!sessionValid ||
            (_lastSpeedTestResult == null && _lastSpeedTestError == null)) {
          _speedTestOwner = null;
          _speedTestPeerVirtualIp = null;
          _speedTestPeerNodeId = null;
          _lastSpeedTestResult = null;
          _lastSpeedTestError = null;
        }
        _notifySpeedTestChanged();
      }
    }
  }

  ({
    int? processId,
    int? runtimeIncarnation,
    int networkGeneration,
    String networkId,
    String nodeId,
    String peerNodeId,
    String peerVirtualIp,
  })
  _speedTestOwnerForSnapshot(
    DiagnosticsSnapshot? snapshot, {
    required String peerNodeId,
    required String peerVirtualIp,
  }) {
    return (
      processId: snapshot?.processId,
      runtimeIncarnation: snapshot?.runtimeIncarnation,
      networkGeneration: snapshot?.networkGeneration ?? 0,
      networkId: snapshot?.networkId ?? '',
      nodeId: snapshot?.nodeId ?? '',
      peerNodeId: peerNodeId,
      peerVirtualIp: peerVirtualIp,
    );
  }

  bool _speedTestOwnerMatchesSnapshot(
    ({
      int? processId,
      int? runtimeIncarnation,
      int networkGeneration,
      String networkId,
      String nodeId,
      String peerNodeId,
      String peerVirtualIp,
    })
    owner,
    DiagnosticsSnapshot snapshot,
  ) {
    return owner.processId == snapshot.processId &&
        owner.runtimeIncarnation == snapshot.runtimeIncarnation &&
        owner.networkGeneration == snapshot.networkGeneration &&
        owner.networkId == snapshot.networkId &&
        owner.nodeId == snapshot.nodeId;
  }

  PeerSnapshot? _speedTestPeerInSnapshot(
    ({
      int? processId,
      int? runtimeIncarnation,
      int networkGeneration,
      String networkId,
      String nodeId,
      String peerNodeId,
      String peerVirtualIp,
    })
    owner,
    DiagnosticsSnapshot snapshot,
  ) {
    for (final candidate in snapshot.peers) {
      if (candidate.virtualIp.trim() == owner.peerVirtualIp &&
          candidate.nodeId.trim() == owner.peerNodeId) {
        return candidate;
      }
    }
    return null;
  }

  bool _hasSpeedTestState() =>
      _speedTestRunning ||
      _speedTestOwner != null ||
      _speedTestPeerVirtualIp != null ||
      _speedTestPeerNodeId != null ||
      _lastSpeedTestResult != null ||
      _lastSpeedTestError != null;

  void _clearCompletedSpeedTest() {
    if (_speedTestRunning) {
      cancelSpeedTest();
      return;
    }
    if (!_hasSpeedTestState()) return;
    _speedTestClock
      ..stop()
      ..reset();
    _speedTestPeerVirtualIp = null;
    _speedTestPeerNodeId = null;
    _speedTestStartedAt = null;
    _speedTestOwner = null;
    _lastSpeedTestResult = null;
    _lastSpeedTestError = null;
    _notifySpeedTestChanged();
  }

  void _invalidateSpeedTestForConnectionChange() {
    if (_speedTestRunning) {
      cancelSpeedTest();
    } else {
      _clearCompletedSpeedTest();
    }
  }

  void _reconcileSpeedTestWithSnapshot(DiagnosticsSnapshot snapshot) {
    final owner = _speedTestOwner;
    if (owner == null) {
      if (_speedTestRunning) cancelSpeedTest();
      return;
    }
    final peer = _speedTestPeerInSnapshot(owner, snapshot);
    final ownerMatches = _speedTestOwnerMatchesSnapshot(owner, snapshot);
    final peerOnline = peer != null && peer.online && peer.path != 'offline';
    final valid =
        ownerMatches &&
        snapshot.hasFreshPeerSnapshot &&
        !_snapshotStale &&
        !_statusSnapshotTimedOut &&
        peerOnline;
    if (valid) return;
    if (_speedTestRunning) {
      cancelSpeedTest();
    } else {
      _clearCompletedSpeedTest();
    }
  }

  void cancelSpeedTest() {
    final changed = _hasSpeedTestState();
    _speedTestRunId += 1;
    diagnosticsApi.cancelSpeedTest();
    _speedTestClock
      ..stop()
      ..reset();
    _speedTestRunning = false;
    _speedTestPeerVirtualIp = null;
    _speedTestPeerNodeId = null;
    _speedTestStartedAt = null;
    _speedTestOwner = null;
    _lastSpeedTestResult = null;
    _lastSpeedTestError = null;
    if (changed) _notifySpeedTestChanged();
  }

  Future<PeerSnapshot?> fetchSpeedTestPeerSnapshot(PeerSnapshot peer) async {
    if (_disposed) return null;
    final nodeId = peer.nodeId.trim();
    final virtualIp = peer.virtualIp.trim();
    if (nodeId.isEmpty && virtualIp.isEmpty) return null;
    final generation = _refreshGeneration;
    final runId = _speedTestRunId;
    final owner = _speedTestOwner;
    if (owner == null ||
        _snapshot == null ||
        _snapshotStale ||
        _statusSnapshotTimedOut) {
      return null;
    }
    try {
      final snapshot = await diagnosticsApi.fetchStatus(
        settingsStore.settings.diagnosticsUrl,
      );
      final latest = _snapshot;
      if (_disposed ||
          generation != _refreshGeneration ||
          runId != _speedTestRunId ||
          latest == null ||
          _snapshotStale ||
          _statusSnapshotTimedOut ||
          !_speedTestOwnerMatchesSnapshot(owner, latest) ||
          !_speedTestOwnerMatchesSnapshot(owner, snapshot) ||
          !snapshot.hasFreshPeerSnapshot ||
          !_snapshotCanReplace(snapshot, latest) ||
          (latest.processId != null &&
              snapshot.processId != latest.processId) ||
          snapshot.peerSnapshotStale) {
        return null;
      }
      final currentPeer = _speedTestPeerInSnapshot(owner, snapshot);
      if (currentPeer == null ||
          !currentPeer.online ||
          currentPeer.path == 'offline') {
        return null;
      }
      for (final candidate in snapshot.peers) {
        if (nodeId.isNotEmpty && candidate.nodeId.trim() == nodeId) {
          return candidate;
        }
        if (nodeId.isEmpty &&
            virtualIp.isNotEmpty &&
            candidate.virtualIp.trim() == virtualIp) {
          return candidate;
        }
      }
    } catch (_) {}
    return null;
  }

  bool speedTestMatches(PeerSnapshot peer) {
    final peerVirtualIp = peer.virtualIp.trim();
    if (peerVirtualIp.isEmpty ||
        peerVirtualIp != _speedTestPeerVirtualIp ||
        peer.nodeId.trim() != _speedTestPeerNodeId) {
      return false;
    }
    final owner = _speedTestOwner;
    if (owner == null) return false;
    final snapshot = _snapshot;
    if (snapshot == null) {
      return owner.processId == null &&
          owner.runtimeIncarnation == null &&
          owner.networkGeneration == 0 &&
          owner.networkId.isEmpty &&
          owner.nodeId.isEmpty;
    }
    if (_disposed ||
        _snapshotStale ||
        _statusSnapshotTimedOut ||
        !snapshot.hasFreshPeerSnapshot ||
        !_speedTestOwnerMatchesSnapshot(owner, snapshot)) {
      return false;
    }
    final currentPeer = _speedTestPeerInSnapshot(owner, snapshot);
    return currentPeer != null &&
        currentPeer.online &&
        currentPeer.path != 'offline';
  }

  SpeedTestResult? speedTestResultFor(PeerSnapshot peer) =>
      speedTestMatches(peer) ? _lastSpeedTestResult : null;

  String? speedTestErrorFor(PeerSnapshot peer) =>
      speedTestMatches(peer) ? _lastSpeedTestError : null;

  Future<DaemonCommandResult> _runDaemonCommand(
    Future<DaemonCommandResult> Function() command, {
    bool settlePeerCatalog = false,
    AppSettings? launchedSettings,
  }) async {
    if (_disposed || _daemonBusy) {
      return const DaemonCommandResult(
        ok: false,
        message: 'Another daemon operation is already running.',
      );
    }
    _daemonBusy = true;
    _daemonStarting = settlePeerCatalog;
    _primaryLaunchIntent = settlePeerCatalog && launchedSettings != null
        ? (revision: _refreshGeneration, networkId: launchedSettings.networkId)
        : null;
    _lastDaemonMessage = null;
    _lastDaemonManualCommand = null;
    _lastDaemonFailureCode = null;
    notifyListeners();
    try {
      final result = await command();
      if (_disposed) return result;
      _lastDaemonMessage = result.message;
      _lastDaemonManualCommand = result.manualCommand;
      _lastDaemonFailureCode = result.failureCode;
      if (!result.ok) _lastError = 'daemon_operation_failed';
      if (result.ok && settlePeerCatalog) {
        await refreshUntilPeerCatalogSettled();
      } else {
        await refresh();
      }
      if (_disposed) return result;
      if (!result.ok) _lastError = 'daemon_operation_failed';
      if (result.ok && Platform.isAndroid && launchedSettings != null) {
        final current = settingsStore.settings;
        final assignedVirtualIp = _snapshot?.virtualIp.trim() ?? '';
        final projectedPersonal =
            isRoomNetwork(current.networkId) &&
            !isRoomNetwork(launchedSettings.networkId) &&
            launchedSettings.networkId ==
                personalNetworkSettings(current).networkId;
        if (_snapshot?.networkId == launchedSettings.networkId &&
            accountSessionKey(current) == accountSessionKey(launchedSettings) &&
            assignedVirtualIp.isNotEmpty &&
            (projectedPersonal
                ? current.personalVirtualIp.isEmpty
                : current.networkId == launchedSettings.networkId &&
                      current.virtualIp.trim().isEmpty)) {
          await settingsStore.updateSettings(
            projectedPersonal
                ? current.copyWith(personalVirtualIp: assignedVirtualIp)
                : current.copyWith(virtualIp: assignedVirtualIp),
          );
        }
      }
      return result;
    } catch (_) {
      const result = DaemonCommandResult(
        ok: false,
        message: 'daemon_operation_failed',
      );
      if (!_disposed) {
        _lastDaemonMessage = result.message;
        _lastDaemonManualCommand = result.manualCommand;
        _lastDaemonFailureCode = result.failureCode;
        _lastError = result.message;
      }
      return result;
    } finally {
      _daemonBusy = false;
      _daemonStarting = false;
      _primaryLaunchIntent = null;
      if (!_disposed) notifyListeners();
    }
  }

  bool _shouldSettlePeerCatalog() {
    final settings = settingsStore.settings;
    return (_daemonStarting && _snapshot == null) ||
        (settings.authToken.trim().isNotEmpty);
  }

  static String _peerCatalogSignature(DiagnosticsSnapshot? snapshot) {
    if (snapshot == null) return '';
    final peerKeys = [
      for (final peer in snapshot.peers)
        '${peer.nodeId.trim()}|${peer.virtualIp.trim()}',
    ]..sort();
    return peerKeys.join('\n');
  }

  void _handleSettingsChanged() {
    _invalidateNetworkOverview();
    final nextSettings = settingsStore.settings;
    final nextSession = accountSessionKey(nextSettings);
    final accountChanged = nextSession != _lastAccountSession;
    final nextDiagnosticsUrl = settingsStore.settings.diagnosticsUrl;
    final ownerChanged =
        accountChanged || nextDiagnosticsUrl != _lastDiagnosticsUrl;
    final pendingChanged = _observePrimaryConfiguration(
      ownerChanged: ownerChanged,
    );
    if (accountChanged) {
      final hadAuthToken = _lastAccountHasAuthToken;
      final hadRunningDaemon = _snapshot != null || _healthReachable;
      _captureRetiredSessionIdentity();
      _lastAccountSession = nextSession;
      _lastAccountHasAuthToken = nextSettings.authToken.trim().isNotEmpty;
      final requiresLocalRestart =
          _canControlLocalDaemon &&
          nextSettings.authToken.trim().isNotEmpty &&
          (hadAuthToken || hadRunningDaemon);
      _accountRequiresRestart = _accountRequiresRestart || requiresLocalRestart;
      if (nextSettings.authToken.trim().isEmpty) {
        _accountRequiresRestart = false;
        _clearRetiredSessionIdentity();
      }
      unawaited(parallelRooms.credentialsChanged());
      _clearAccountHistory();
    }
    if (!ownerChanged) {
      if (pendingChanged) notifyListeners();
      return;
    }
    _lastDiagnosticsUrl = nextDiagnosticsUrl;
    _refreshGeneration += 1;
    cancelSpeedTest();
    lifecycleCoordinator.invalidateEventLoop();
    _eventLoopFuture = null;
    _refreshPending = true;
    _healthReachable = false;
    _consecutiveHealthFailures = 0;
    _clearSnapshot();
    _lastError = null;
    _lastHealthError = null;
    _lastStatusError = null;
    _lastFetchedAt = null;
    _lastRequestDuration = null;
    notifyListeners();
    unawaited(refresh(silent: true));
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    cancelSpeedTest();
    parallelRooms.dispose();
    lifecycleCoordinator.dispose();
    _eventLoopFuture = null;
    _timer?.cancel();
    _staleTimer?.cancel();
    _automaticRefreshFuture = null;
    settingsStore.removeListener(_handleSettingsChanged);
    if (settingsStore.applySessionChange == _applyAccountChange) {
      settingsStore.applySessionChange = null;
    }
    _refreshingNotifier.dispose();
    _refreshActivityNotifier.dispose();
    _speedTestActivity.dispose();
    _peerTrafficActivity.dispose();
    diagnosticsApi.close();
    super.dispose();
  }
}

bool _sameSnapshotData(DiagnosticsSnapshot? a, DiagnosticsSnapshot? b) {
  if (identical(a, b)) return true;
  if (a == null || b == null) return false;
  if (a.processId != b.processId ||
      a.runtimeIncarnation != b.runtimeIncarnation ||
      a.version != b.version ||
      a.nodeId != b.nodeId ||
      a.virtualIp != b.virtualIp ||
      a.networkId != b.networkId ||
      a.revision != b.revision ||
      a.capturedRevision != b.capturedRevision ||
      a.peerSnapshotStale != b.peerSnapshotStale ||
      a.networkGeneration != b.networkGeneration ||
      a.readyPhase != b.readyPhase ||
      a.relayConnected != b.relayConnected ||
      a.relaySelection.lastError != b.relaySelection.lastError ||
      a.relaySelection.selectedRegion != b.relaySelection.selectedRegion ||
      a.relaySelection.selectedEndpoint != b.relaySelection.selectedEndpoint ||
      a.relaySelection.latencyMs != b.relaySelection.latencyMs ||
      a.stats.totalPeers != b.stats.totalPeers ||
      a.stats.directConnections != b.stats.directConnections ||
      a.stats.relayConnections != b.stats.relayConnections ||
      a.stats.totalBytesSent != b.stats.totalBytesSent ||
      a.stats.totalBytesReceived != b.stats.totalBytesReceived) {
    return false;
  }
  final ah = a.health;
  final bh = b.health;
  if (ah.status != bh.status ||
      ah.reason != bh.reason ||
      ah.controlConnected != bh.controlConnected ||
      ah.controlApiReachable != bh.controlApiReachable ||
      ah.deviceLeaseHealthy != bh.deviceLeaseHealthy ||
      ah.reauthRequired != bh.reauthRequired ||
      ah.criticalTasks.length != bh.criticalTasks.length) {
    return false;
  }
  if (a.peers.length != b.peers.length) return false;
  for (var i = 0; i < a.peers.length; i++) {
    final ap = a.peers[i];
    final bp = b.peers[i];
    if (ap.nodeId != bp.nodeId ||
        ap.virtualIp != bp.virtualIp ||
        ap.online != bp.online ||
        ap.path != bp.path ||
        ap.latencyMs != bp.latencyMs ||
        ap.jitterMs != bp.jitterMs ||
        ap.reportedBytesSent != bp.reportedBytesSent ||
        ap.reportedBytesReceived != bp.reportedBytesReceived ||
        ap.lastError != bp.lastError ||
        ap.isDirectVerified != bp.isDirectVerified ||
        ap.isRelayVerified != bp.isRelayVerified ||
        !_sameVisiblePeerData(ap, bp)) {
      return false;
    }
  }
  return true;
}

/// Same-revision polls may change path/confirmation/error freshness or path
/// observability without bumping the daemon revision. Only compare stable
/// visible fields here: volatile ages/uptime must stay non-notifying so idle
/// heartbeats do not rebuild the whole page.
bool _sameVisiblePeerData(PeerSnapshot a, PeerSnapshot b) {
  if (a.state != b.state ||
      a.activePath != b.activePath ||
      a.activePathType != b.activePathType ||
      a.activePathTypeReported != b.activePathTypeReported ||
      a.directType != b.directType ||
      a.isRelay != b.isRelay ||
      a.warning != b.warning ||
      a.relayServer != b.relayServer ||
      a.relayConfirmedEndpoint != b.relayConfirmedEndpoint ||
      a.relayConfirmedGeneration != b.relayConfirmedGeneration ||
      a.probeLatencyMs != b.probeLatencyMs ||
      a.latestRttMs != b.latestRttMs) {
    return false;
  }
  return _samePathObservability(a.pathObservability, b.pathObservability);
}

bool _samePathObservability(
  PathObservabilitySnapshot a,
  PathObservabilitySnapshot b,
) {
  if (identical(a, b)) return true;
  if (a.schemaVersion != b.schemaVersion ||
      a.lifecycle != b.lifecycle ||
      a.currentPath != b.currentPath ||
      a.previousPath != b.previousPath ||
      a.transitionReason != b.transitionReason ||
      a.lastPathChangeReason != b.lastPathChangeReason ||
      a.pathStateRevision != b.pathStateRevision ||
      a.directState != b.directState ||
      a.relayState != b.relayState ||
      a.recoveryState != b.recoveryState ||
      a.selectedPathMtu != b.selectedPathMtu ||
      a.selectedUdpDatagramSize != b.selectedUdpDatagramSize) {
    return false;
  }
  final av = a.latestValidation;
  final bv = b.latestValidation;
  if (av.latestStage != bv.latestStage ||
      av.validationRttMs != bv.validationRttMs ||
      av.ackEndpointAuthenticated != bv.ackEndpointAuthenticated) {
    return false;
  }
  final ah = a.latestHandshake;
  final bh = b.latestHandshake;
  if (ah.latestStage != bh.latestStage ||
      ah.networkGeneration != bh.networkGeneration) {
    return false;
  }
  final at = a.transitions;
  final bt = b.transitions;
  if (at.length != bt.length) return false;
  for (var i = 0; i < at.length; i++) {
    final x = at[i];
    final y = bt[i];
    if (x.revision != y.revision ||
        x.eventKind != y.eventKind ||
        x.decision != y.decision ||
        x.reasonCode != y.reasonCode ||
        x.previousPath != y.previousPath ||
        x.currentPath != y.currentPath) {
      return false;
    }
  }
  return true;
}

class _RefreshDataState {
  const _RefreshDataState({
    required this.snapshot,
    required this.healthReachable,
    required this.snapshotStale,
    required this.statusSnapshotTimedOut,
    required this.routeHealthy,
    required this.lastError,
    required this.lastHealthError,
    required this.lastStatusError,
    required this.consecutiveHealthFailures,
    required this.rates,
    required this.directionalRates,
    required this.trafficRevision,
    required this.trafficSampleAt,
    required this.trafficIntervalStartAt,
  });

  final DiagnosticsSnapshot? snapshot;
  final bool healthReachable;
  final bool snapshotStale;
  final bool statusSnapshotTimedOut;
  final bool routeHealthy;
  final String? lastError;
  final String? lastHealthError;
  final String? lastStatusError;
  final int consecutiveHealthFailures;
  final Map<String, int> rates;
  final Map<String, PeerTransferRate> directionalRates;
  final int trafficRevision;
  final DateTime? trafficSampleAt;
  final DateTime? trafficIntervalStartAt;

  bool sameAs(_RefreshDataState other) {
    if (!_sameSnapshotData(snapshot, other.snapshot) ||
        healthReachable != other.healthReachable ||
        snapshotStale != other.snapshotStale ||
        statusSnapshotTimedOut != other.statusSnapshotTimedOut ||
        routeHealthy != other.routeHealthy ||
        lastError != other.lastError ||
        lastHealthError != other.lastHealthError ||
        lastStatusError != other.lastStatusError ||
        consecutiveHealthFailures != other.consecutiveHealthFailures ||
        rates.length != other.rates.length ||
        directionalRates.length != other.directionalRates.length) {
      return false;
    }
    for (final entry in rates.entries) {
      if (other.rates[entry.key] != entry.value) return false;
    }
    for (final entry in directionalRates.entries) {
      final otherRate = other.directionalRates[entry.key];
      if (otherRate == null ||
          otherRate.uploadBytesPerSecond != entry.value.uploadBytesPerSecond ||
          otherRate.downloadBytesPerSecond !=
              entry.value.downloadBytesPerSecond) {
        return false;
      }
    }
    return true;
  }

  bool sameTraffic(_RefreshDataState other) =>
      trafficRevision == other.trafficRevision &&
      trafficSampleAt == other.trafficSampleAt &&
      trafficIntervalStartAt == other.trafficIntervalStartAt;
}

class PeerTransferRate {
  const PeerTransferRate({
    required this.uploadBytesPerSecond,
    required this.downloadBytesPerSecond,
  });

  final int uploadBytesPerSecond;
  final int downloadBytesPerSecond;
}

typedef _PeerTrafficOwner = ({
  int? processId,
  int? runtimeIncarnation,
  String nodeId,
  String networkId,
  int networkGeneration,
});

(String, int?) _peerTrafficIdentity(PeerSnapshot peer) => (
  peer.virtualIp,
  peer.pathObservability.networkEpoch?.peerSessionGeneration,
);

class _PeerTrafficSample {
  const _PeerTrafficSample({
    required this.identity,
    required this.bytesSent,
    required this.bytesReceived,
    required this.fetchedAt,
  });

  final (String, int?) identity;
  final int bytesSent;
  final int bytesReceived;
  final DateTime fetchedAt;
}
