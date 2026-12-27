part of '../dashboard_page.dart';

typedef _PeerRowKey = ({String scopeId, String nodeId});

typedef _PeerRowDisplay = ({
  String scopeId,
  String? roomId,
  String? roomName,
  bool current,
  String nodeId,
  String deviceName,
  String platform,
  String virtualIp,
  bool online,
  String state,
  String? activePath,
  String directType,
  bool isRelay,
  String? warning,
  String? lastError,
  String path,
  String connectionType,
  int? latencyMs,
  int? latestRttMs,
  int? jitterMs,
  int? probeLatencyMs,
  bool isDirectVerified,
  bool isRelayVerified,
  String? relayConfirmedEndpoint,
  int? relayConfirmedGeneration,
  String? scopeLabel,
});

/// Desktop Home presents runtime status, current measurements and recent
/// peers in reading order. The scope selector changes presentation only.
class _DesktopHome extends StatefulWidget {
  const _DesktopHome({
    required this.page,
    required this.capabilities,
    required this.scrollController,
    required this.scopeId,
    required this.onScopeChanged,
  });

  final DashboardPage page;
  final PlatformCapabilities capabilities;
  final ScrollController scrollController;
  final String? scopeId;
  final ValueChanged<String?> onScopeChanged;

  @override
  State<_DesktopHome> createState() => _DesktopHomeState();
}

class _SignatureList<T> {
  const _SignatureList(this.values);

  final List<T> values;

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    if (other is! _SignatureList<T> || other.values.length != values.length) {
      return false;
    }
    for (var i = 0; i < values.length; i++) {
      if (other.values[i] != values[i]) return false;
    }
    return true;
  }

  @override
  int get hashCode => Object.hashAll(values);
}

class _DesktopHomeState extends State<_DesktopHome> {
  final _diagnostics = ExpansibleController();
  final _diagnosticsAnchor = GlobalKey();
  final _diagnosticPeer = ValueNotifier<String?>(null);
  final Map<String, ({Object signature, Widget widget})> _sectionCache = {};
  final Map<_PeerRowKey, ({_PeerRowDisplay signature, Widget widget})>
  _rowCache = {};
  final Map<_PeerRowKey, NetworkPeerSnapshot> _latestPreviewByKey = {};
  List<String> _previewOrder = const [];
  Object? _activityOwner;
  DateTime? _activityFloorSampleAt;
  bool _activityVisible = false;
  bool _activityEverShown = false;
  Object? _lastLanguageCode;
  DiagnosticsSnapshot? _cachedLocalSnapshot;
  String _cachedLocalSignature = '';
  List<String>? _diagnosticRosterFields;
  int _diagnosticRosterRevision = 0;

  DashboardPage get page => widget.page;

  @override
  void initState() {
    super.initState();
    _diagnosticPeer.addListener(_onDiagnosticPeerChanged);
  }

  void _onDiagnosticPeerChanged() {
    if (mounted) setState(() {});
  }

  @override
  void didUpdateWidget(covariant _DesktopHome oldWidget) {
    super.didUpdateWidget(oldWidget);
    final homeChanged =
        oldWidget.page != widget.page ||
        oldWidget.capabilities != widget.capabilities ||
        oldWidget.scrollController != widget.scrollController;
    if (homeChanged || oldWidget.scopeId != widget.scopeId) {
      _sectionCache.clear();
      _rowCache.clear();
      _previewOrder = const [];
      _cachedLocalSnapshot = null;
      _cachedLocalSignature = '';
      _diagnosticRosterFields = null;
      _activityVisible = false;
      if (homeChanged) {
        _activityOwner = null;
        _activityFloorSampleAt = null;
        _activityEverShown = false;
      }
    }
  }

  @override
  void dispose() {
    _diagnosticPeer.removeListener(_onDiagnosticPeerChanged);
    _diagnostics.dispose();
    _diagnosticPeer.dispose();
    super.dispose();
  }

  void _openDiagnostics(NetworkPeerSnapshot item) {
    final context = _diagnosticsAnchor.currentContext;
    if (context == null) return;
    _diagnosticPeer.value = item.identity;
    _diagnostics.expand();
    Scrollable.ensureVisible(
      context,
      duration: AppMotion.durationOf(context),
      curve: AppMotion.curve,
    );
  }

  Widget _cachedSection(String key, Object signature, Widget Function() build) {
    final existing = _sectionCache[key];
    if (existing != null && existing.signature == signature) {
      return existing.widget;
    }
    final widget = build();
    _sectionCache[key] = (signature: signature, widget: widget);
    return widget;
  }

  String _localSnapshotSignature(DiagnosticsSnapshot? snapshot) {
    if (snapshot == null) return '';
    if (identical(snapshot, _cachedLocalSnapshot)) {
      return _cachedLocalSignature;
    }
    const volatile = {
      'peers',
      'stats',
      'revision',
      'captured_revision',
      'uptime_ms',
      'captured_at_ms',
      'peer_snapshot_age_ms',
    };
    final raw = snapshot.raw;
    final keys = raw.keys.where((key) => !volatile.contains(key)).toList()
      ..sort();
    final signature = jsonEncode({for (final key in keys) key: raw[key]});
    _cachedLocalSnapshot = snapshot;
    _cachedLocalSignature = signature;
    return signature;
  }

  _PeerRowKey _rowKey(NetworkPeerSnapshot item) =>
      (scopeId: item.scopeId, nodeId: item.peer.nodeId.trim());

  _PeerRowDisplay _rowDisplay(NetworkPeerSnapshot item, String? scopeLabel) {
    final peer = item.peer;
    return (
      scopeId: item.scopeId,
      roomId: item.roomId,
      roomName: item.roomName,
      current: item.current,
      nodeId: peer.nodeId,
      deviceName: peer.deviceName,
      platform: peer.platform,
      virtualIp: peer.virtualIp,
      online: peer.online,
      state: peer.state,
      activePath: peer.activePath,
      directType: peer.directType,
      isRelay: peer.isRelay,
      warning: peer.warning,
      lastError: peer.lastError,
      path: peer.path,
      connectionType: peer.connectionType,
      latencyMs: peer.latencyMs,
      latestRttMs: peer.latestRttMs,
      jitterMs: peer.jitterMs,
      probeLatencyMs: peer.probeLatencyMs,
      isDirectVerified: peer.isDirectVerified,
      isRelayVerified: peer.isRelayVerified,
      relayConfirmedEndpoint: peer.relayConfirmedEndpoint,
      relayConfirmedGeneration: peer.relayConfirmedGeneration,
      scopeLabel: scopeLabel,
    );
  }

  List<Object?> _rowDisplayValues(_PeerRowDisplay display) => [
    display.scopeId,
    display.roomId,
    display.roomName,
    display.current,
    display.nodeId,
    display.deviceName,
    display.platform,
    display.virtualIp,
    display.online,
    display.state,
    display.activePath,
    display.directType,
    display.isRelay,
    display.warning,
    display.lastError,
    display.path,
    display.connectionType,
    display.latencyMs,
    display.latestRttMs,
    display.jitterMs,
    display.probeLatencyMs,
    display.isDirectVerified,
    display.isRelayVerified,
    display.relayConfirmedEndpoint,
    display.relayConfirmedGeneration,
    display.scopeLabel,
  ];

  Object _roomPickerSignature(NetworkOverview overview, String? selectedId) {
    return (
      selectedId: selectedId,
      scopes: _SignatureList<Object?>([
        for (final scope in overview.scopes)
          (
            id: scope.id,
            roomId: scope.roomId,
            name: scope.name,
            state: scope.state.toString(),
          ),
      ]),
    );
  }

  Object _scopeLocalSignature(NetworkScopeSnapshot scope) {
    return (
      id: scope.id,
      roomId: scope.roomId,
      name: scope.name,
      profileId: scope.profileId,
      ownerRevision: scope.ownerRevision,
      state: scope.state.toString(),
      isRunning: scope.isRunning,
      localSnapshot: _localSnapshotSignature(scope.snapshot),
    );
  }

  Object _connectionSignature({
    required StatusStore store,
    required NetworkOverview overview,
    required List<NetworkScopeSnapshot> scopes,
    required NetworkScopeSnapshot? focus,
    required NetworkScopeSnapshot? representative,
  }) {
    final settings = page.settingsStore.settings;
    return (
      focusId: focus?.id,
      focusState: focus?.state.toString(),
      focusRunning: focus?.isRunning,
      focusRoomId: focus?.roomId,
      focusName: focus?.name,
      focusProfileId: focus?.profileId,
      representativeId: representative?.id,
      representativeState: representative?.state.toString(),
      representativeRunning: representative?.isRunning,
      representativePrimary: representative?.isPrimary,
      hasRooms: overview.hasRooms,
      hasRunningNetwork: overview.hasRunningNetwork,
      isStarting: overview.isStarting,
      sessionRevision: store.sessionRevision,
      healthReachable: store.healthReachable,
      statusReachable: store.statusReachable,
      snapshotStale: store.snapshotStale,
      lastError: store.lastError,
      lastStatusError: store.lastStatusError,
      lastHealthError: store.lastHealthError,
      daemonBusy: store.daemonBusy,
      daemonStarting: store.daemonStarting,
      daemonReachable: store.daemonReachable,
      lastDaemonFailureCode: store.lastDaemonFailureCode?.toString(),
      lastDaemonManualCommand: store.lastDaemonManualCommand,
      startupCatalogSettling: store.startupCatalogSettling,
      noFetchedAt: store.lastFetchedAt == null,
      primaryStartingNetworkId: store.primaryStartingNetworkId,
      canStartPersonalNetwork: store.canStartPersonalNetwork,
      connectionsPaused: store.parallelRooms.connectionsPaused,
      settingsDeviceName: settings.deviceName,
      settingsNetworkId: settings.networkId,
      settingsAuthEmpty: settings.authToken.trim().isEmpty,
      storeLocal: _localSnapshotSignature(store.snapshot),
      focusLocal: _localSnapshotSignature(focus?.snapshot),
      representativeLocal: _localSnapshotSignature(representative?.snapshot),
      scopes: _SignatureList<Object?>([
        for (final scope in scopes) _scopeLocalSignature(scope),
      ]),
      rooms: _SignatureList<Object?>([
        for (final entry in store.parallelRooms.sessions.values)
          (
            roomId: entry.plan.room.id,
            revision: entry.revision,
            phase: entry.phase.toString(),
            message: entry.message,
          ),
      ]),
    );
  }

  Object _devicePreviewSignature({
    required NetworkOverview overview,
    required String? selectedId,
    required List<NetworkPeerSnapshot> preview,
    required bool scopeLabels,
    required bool hasCurrentData,
    required bool hasLastKnownDevices,
    required _PeerCounts counts,
  }) {
    return (
      scopeLabels: scopeLabels,
      hasCurrentData: hasCurrentData,
      hasLastKnownDevices: hasLastKnownDevices,
      roomPicker: _roomPickerSignature(overview, selectedId),
      countOnline: counts.online,
      countDirect: counts.direct,
      countRelay: counts.relay,
      countProbing: counts.probing,
      countOffline: counts.offline,
      preview: _SignatureList<Object?>([
        for (final item in preview)
          _rowDisplay(item, scopeLabels ? item.roomName ?? '' : null),
      ]),
    );
  }

  String _liveMetricsSignature({
    required _PeerCounts counts,
    required List<NetworkPeerSnapshot> peers,
    required bool complete,
    required PeerTransferRate? rate,
    required _TrafficRateState rateState,
  }) {
    final values = [for (final item in peers) ?item.peer.latencyMs];
    final rtt = values.isEmpty
        ? null
        : (_selectKth(values, (values.length - 1) ~/ 2) +
                  _selectKth(values, values.length ~/ 2)) /
              2;
    return jsonEncode([
      counts.online,
      counts.direct,
      counts.relay,
      complete,
      rate?.uploadBytesPerSecond,
      rate?.downloadBytesPerSecond,
      rateState.name,
      values.length,
      rtt,
    ]);
  }

  /// Exact O(n) average two-sided median selection (no full sort per build).
  int _selectKth(List<int> values, int k) {
    var low = 0;
    var high = values.length - 1;
    while (low < high) {
      final pivot = values[(low + high) >> 1];
      var left = low;
      var right = high;
      while (left <= right) {
        while (values[left] < pivot) {
          left += 1;
        }
        while (values[right] > pivot) {
          right -= 1;
        }
        if (left <= right) {
          final swap = values[left];
          values[left] = values[right];
          values[right] = swap;
          left += 1;
          right -= 1;
        }
      }
      if (k <= right) {
        high = right;
      } else if (k >= left) {
        low = left;
      } else {
        return values[k];
      }
    }
    return values[low];
  }

  int _diagnosticOptionsRevision(List<NetworkPeerSnapshot> peers) {
    final previous = _diagnosticRosterFields;
    var changed = previous == null || previous.length != peers.length * 5;
    if (!changed) {
      var index = 0;
      for (final item in peers) {
        final peer = item.peer;
        if (previous[index++] != item.scopeId ||
            previous[index++] != peer.nodeId ||
            previous[index++] != peer.displayName ||
            previous[index++] != (item.roomName ?? '') ||
            previous[index++] != peer.virtualIp) {
          changed = true;
          break;
        }
      }
    }
    if (changed) {
      _diagnosticRosterFields = [
        for (final item in peers) ...[
          item.scopeId,
          item.peer.nodeId,
          item.peer.displayName,
          item.roomName ?? '',
          item.peer.virtualIp,
        ],
      ];
      _diagnosticRosterRevision += 1;
    }
    return _diagnosticRosterRevision;
  }

  String _diagnosticPeerSignature(NetworkPeerSnapshot item) {
    final peer = item.peer;
    final path = peer.pathObservability;
    return jsonEncode([
      _rowDisplayValues(_rowDisplay(item, null)),
      path.currentPath,
      path.previousPath,
      path.lastPathChangeReason,
      path.directState,
      [
        for (final event in path.transitions.take(6))
          [
            event.eventKind,
            event.decision,
            event.reasonCode,
            event.previousPath,
            event.currentPath,
            event.ageMs,
          ],
      ],
    ]);
  }

  Object _diagnosticsSignature({
    required List<NetworkScopeSnapshot> scopes,
    required List<NetworkPeerSnapshot> peers,
    required NetworkScopeSnapshot? representative,
    required int runningCount,
    required bool roomSummary,
    required bool liveMetricsVisible,
    required String liveMetricsSignature,
  }) {
    final current = runningCount;
    final confirmed = peers.where((item) => item.available).length;
    final selectedId = _diagnosticPeer.value;
    NetworkPeerSnapshot? selected;
    if (selectedId != null) {
      for (final item in peers) {
        if (item.identity == selectedId) {
          selected = item;
          break;
        }
      }
    }
    selected ??= peers.firstOrNull;
    final optionsRevision = _diagnosticOptionsRevision(peers);
    return (
      current: current,
      roomSummary: roomSummary,
      confirmed: confirmed,
      peerCount: peers.length,
      representativeRunning: representative?.isRunning,
      representativeControlConnected:
          representative?.snapshot?.health.controlConnected,
      selectedId: selectedId,
      liveMetricsVisible: liveMetricsVisible,
      liveMetricsSignature: liveMetricsSignature,
      scopes: _SignatureList<Object?>([
        for (final scope in scopes) _scopeLocalSignature(scope),
      ]),
      optionsRevision: optionsRevision,
      selectedSignature: selected == null
          ? null
          : _diagnosticPeerSignature(selected),
    );
  }

  Object _activityOwnerIdentity(NetworkScopeSnapshot scope, StatusStore store) {
    final snapshot = scope.snapshot;
    return (
      scope.id,
      scope.roomId,
      scope.profileId,
      scope.ownerRevision,
      store.sessionRevision,
      snapshot?.networkId,
      snapshot?.nodeId,
      snapshot?.networkGeneration,
      snapshot?.runtimeIncarnation,
      snapshot?.processId,
    );
  }

  Object _activitySignature(
    NetworkScopeSnapshot scope,
    PeerTransferRate? rate,
    StatusStore store,
    DateTime? floorSampleAt,
  ) {
    final snapshot = scope.snapshot;
    return (
      scopeLocal: _scopeLocalSignature(scope),
      uptimeMs: snapshot?.uptimeMs,
      hasFreshPeerSnapshot: snapshot?.hasFreshPeerSnapshot,
      snapshotStale: store.snapshotStale,
      statusSnapshotTimedOut: store.statusSnapshotTimedOut,
      uploadBytesPerSecond: rate?.uploadBytesPerSecond,
      downloadBytesPerSecond: rate?.downloadBytesPerSecond,
      sampleAt: store.peerTransferSampleAt?.microsecondsSinceEpoch,
      intervalStart: store.peerTransferIntervalStartAt?.microsecondsSinceEpoch,
      floorSampleAt: floorSampleAt?.microsecondsSinceEpoch,
    );
  }

  List<NetworkPeerSnapshot> _stablePreviewOrder(
    List<NetworkPeerSnapshot> peers,
  ) {
    final byIdentity = <String, NetworkPeerSnapshot>{
      for (final item in peers) item.identity: item,
    };
    final desired = [
      ...peers.where((item) => item.available),
      ...peers.where((item) => !item.available),
    ].map((item) => item.identity);
    final kept = [
      for (final identity in _previewOrder)
        if (byIdentity.containsKey(identity)) identity,
    ];
    final seen = kept.toSet();
    final order = [
      ...kept,
      for (final identity in desired)
        if (seen.add(identity)) identity,
    ];
    _previewOrder = List.unmodifiable(order);
    return [for (final identity in order) byIdentity[identity]!];
  }

  String _trafficSummarySignature({
    required List<NetworkScopeSnapshot> trafficScopes,
    required String? selectedId,
    required StatusStore store,
  }) {
    final counters = _scopeCounters(trafficScopes);
    final historical = trafficScopes.any((scope) => !scope.isRunning);
    final networkId = _trafficNetworkId(trafficScopes, selectedId, store);
    return jsonEncode([
      counters.uploadBytes,
      counters.downloadBytes,
      historical,
      networkId,
      [
        for (final scope in trafficScopes)
          [scope.id, scope.state.toString(), scope.snapshot?.networkId],
      ],
    ]);
  }

  List<Widget> _previewRows(
    List<NetworkPeerSnapshot> previewPeers,
    bool scopeLabels,
    AppStrings strings,
  ) {
    final keep = {for (final item in previewPeers) _rowKey(item)};
    _rowCache.removeWhere((key, _) => !keep.contains(key));
    final rows = <Widget>[];
    for (final item in previewPeers) {
      final key = _rowKey(item);
      final scopeLabel = scopeLabels
          ? item.roomName ?? strings.homeMainNetwork
          : null;
      final display = _rowDisplay(item, scopeLabel);
      final existing = _rowCache[key];
      if (existing != null && existing.signature == display) {
        rows.add(existing.widget);
        continue;
      }
      final widget = DesktopDeviceRow(
        key: ValueKey(item.identity),
        item: item,
        rowKey: Key('home-device-row-${item.identity}'),
        showCopy: true,
        useSharedPathIndicator: true,
        scopeLabel: scopeLabel,
        onOpen: () {
          final latest = _latestPreviewByKey[key];
          if (latest != null) _peerAction(latest)?.call();
        },
        onDiagnostics: () {
          final latest = _latestPreviewByKey[key];
          if (latest != null) _openDiagnostics(latest);
        },
      );
      _rowCache[key] = (signature: display, widget: widget);
      rows.add(widget);
    }
    return rows;
  }

  @override
  Widget build(BuildContext context) {
    final store = page.statusStore;
    final strings = AppStringsScope.of(context);
    if (_lastLanguageCode != strings.appLanguage) {
      _lastLanguageCode = strings.appLanguage;
      _sectionCache.clear();
      _rowCache.clear();
    }
    return ListenableBuilder(
      listenable: Listenable.merge([
        store,
        page.settingsStore,
        store.parallelRooms,
      ]),
      builder: (context, _) {
        final overview = UiPerfProbe.measure(
          'dashboard.networkOverview',
          () => NetworkOverview.read(store),
        );
        final selectedId = overview.selected(widget.scopeId).isEmpty
            ? null
            : widget.scopeId;
        final scopes = overview.selected(selectedId);
        final running = scopes.where((scope) => scope.isRunning).toList();
        final peers = [
          for (final scope in scopes)
            ...scope.peers.where((item) => item.online),
        ];
        final counts = UiPerfProbe.measure(
          'dashboard.countPeers',
          () => _countPeers(peers.map((item) => item.peer).toList()),
        );
        final focus = scopes.length == 1 ? scopes.single : null;
        final representative =
            focus ??
            running.where((scope) => scope.isPrimary).firstOrNull ??
            (running.length == 1 ? running.single : null);
        final trafficScopes = _trafficScopes(overview, selectedId);
        // The primary runtime is the only source of sampled live rates.
        final rate = trafficScopes.length == 1
            ? _scopeRate(trafficScopes.single, store)
            : null;
        // Keep the existing panel while a prior connection is being
        // re-verified. Stale peers are never presented as online.
        final hasLastKnownDevices = scopes.any(
          (scope) =>
              scope.state == NetworkDisplayState.stale &&
              scope.snapshot != null,
        );
        final showDevicePreview =
            running.isNotEmpty || overview.hasRooms || hasLastKnownDevices;
        // First-seen usable devices lead, but an already visible row keeps
        // its slot across live path/refresh changes so focus and actions do
        // not jump. Counts are per scoped NetworkPeerSnapshot entry, never
        // merged by node ID across networks.
        final preview = _stablePreviewOrder(peers);
        final previewPeers = preview.take(5).toList(growable: false);
        final scopeLabels = focus == null;
        final hasCurrentData = running.isNotEmpty;
        final summaryTitle = hasCurrentData
            ? strings.homeOnlineAndConfirmed(
                counts.online,
                counts.direct + counts.relay,
              )
            : hasLastKnownDevices
            ? strings.homeLastKnownConnection
            : strings.onlineDevices;
        final summaryDetail = hasCurrentData && counts.probing > 0
            ? strings.homePathPendingSummary(counts.probing)
            : null;
        final devicePreviewSignature = _devicePreviewSignature(
          overview: overview,
          selectedId: selectedId,
          preview: previewPeers,
          scopeLabels: scopeLabels,
          hasCurrentData: hasCurrentData,
          hasLastKnownDevices: hasLastKnownDevices,
          counts: counts,
        );
        // Always refresh the identity -> latest peer lookup so a cached row
        // action opens the newest object even when row display is unchanged.
        _latestPreviewByKey
          ..clear()
          ..addEntries(
            previewPeers.map((item) => MapEntry(_rowKey(item), item)),
          );
        final devicePreview = _cachedSection(
          'devicePreview',
          devicePreviewSignature,
          () => _DesktopOnlineDevices(
            peers: previewPeers,
            rows: _previewRows(previewPeers, scopeLabels, strings),
            summaryTitle: summaryTitle,
            summaryDetail: summaryDetail,
            onOpenDevices: page.onOpenDevices,
            hasCurrentData: hasCurrentData,
            hasLastKnownDevices: hasLastKnownDevices,
            scopePicker: overview.hasRooms
                ? NetworkScopePicker(
                    overview: overview,
                    selectedId: selectedId,
                    onChanged: widget.onScopeChanged,
                    inline: true,
                  )
                : null,
          ),
        );
        final restingOffline =
            !overview.hasRooms &&
            focus?.isPrimary == true &&
            focus?.state == NetworkDisplayState.stopped &&
            !store.daemonBusy &&
            (store.lastFetchedAt != null || !store.refreshing) &&
            !store.startupCatalogSettling;
        final connectionSignature = _connectionSignature(
          store: store,
          overview: overview,
          scopes: scopes,
          focus: focus,
          representative: representative,
        );
        final connection = _cachedSection(
          'connection',
          connectionSignature,
          () => _DesktopConnection(
            page: page,
            capabilities: widget.capabilities,
            overview: overview,
            scopes: scopes,
            focus: focus,
            representative: representative,
            offlineCard: restingOffline,
          ),
        );
        final liveMetricsComplete = trafficScopes.every(
          (scope) => scope.isRunning,
        );
        final rateState = trafficScopes.length == 1
            ? _trafficRateState(
                scope: trafficScopes.single,
                store: store,
                rate: rate,
                hasHistory: rate != null,
              )
            : _TrafficRateState.unavailable;
        final liveMetricsSignature = _liveMetricsSignature(
          counts: counts,
          peers: peers,
          complete: liveMetricsComplete,
          rate: rate,
          rateState: rateState,
        );
        final liveMetrics = _cachedSection(
          'liveMetrics',
          liveMetricsSignature,
          () => _DesktopLiveMetrics(
            counts: counts,
            peers: peers,
            complete: liveMetricsComplete,
            rate: rate,
            rateState: rateState,
          ),
        );
        final diagnosticsSignature = _diagnosticsSignature(
          scopes: scopes,
          peers: peers,
          representative: representative,
          runningCount: running.length,
          roomSummary:
              scopes.length > 1 || scopes.any((scope) => !scope.isPrimary),
          liveMetricsVisible: running.isNotEmpty,
          liveMetricsSignature: liveMetricsSignature,
        );
        final diagnostics = _cachedSection(
          'diagnostics',
          diagnosticsSignature,
          () => _DesktopHomeDiagnostics(
            key: _diagnosticsAnchor,
            controller: _diagnostics,
            diagnosticPeer: _diagnosticPeer,
            scopes: scopes,
            peers: peers,
            representative: representative,
            onOpenTroubleshooting: page.onOpenTroubleshooting,
            onOpenRoom: page.onOpenRoom,
            onOpenDevices: page.onOpenDevices,
            liveMetrics: running.isNotEmpty ? liveMetrics : null,
          ),
        );
        final activityScope = trafficScopes.length == 1
            ? trafficScopes.single
            : null;
        final showActivity =
            activityScope != null &&
            activityScope.isPrimary &&
            (running.isNotEmpty ||
                (activityScope.state == NetworkDisplayState.stale &&
                    activityScope.snapshot != null));
        DateTime? activityFloorSampleAt;
        if (activityScope != null && showActivity) {
          final owner = _activityOwnerIdentity(activityScope, store);
          if (!_activityVisible || _activityOwner != owner) {
            // First mount may use the current measured sample. Any re-entry or
            // identity reset must ignore samples that predate the reset.
            _activityFloorSampleAt = _activityEverShown
                ? store.peerTransferSampleAt
                : null;
            _activityOwner = owner;
            _activityEverShown = true;
          }
          activityFloorSampleAt = _activityFloorSampleAt;
        }
        _activityVisible = activityScope != null && showActivity;
        final activitySignature = showActivity
            ? _activitySignature(
                activityScope,
                rate,
                store,
                activityFloorSampleAt,
              )
            : '';
        final activity = showActivity
            ? _cachedSection(
                'activity',
                activitySignature,
                () => RepaintBoundary(
                  child: _NetworkActivity(
                    scope: activityScope,
                    store: store,
                    rate: rate,
                    ignoreSampleAtOrBefore: activityFloorSampleAt,
                  ),
                ),
              )
            : null;
        final hasTrafficSnapshot = trafficScopes.any(
          (scope) => scope.snapshot != null,
        );
        final trafficSummarySignature = hasTrafficSnapshot
            ? _trafficSummarySignature(
                trafficScopes: trafficScopes,
                selectedId: selectedId,
                store: store,
              )
            : '';
        final trafficSummary = hasTrafficSnapshot
            ? _cachedSection(
                'trafficSummary',
                trafficSummarySignature,
                () => _DesktopTrafficSummary(
                  statusStore: store,
                  scopes: trafficScopes,
                  selectedId: selectedId,
                ),
              )
            : null;
        // Compare section widget identities instead of concatenating large
        // signature strings into the page key.
        final pageSignature = (
          strings.appLanguage,
          page.showHeader,
          widget.capabilities.canActAsLocalVpnNode,
          restingOffline,
          showDevicePreview,
          hasTrafficSnapshot,
          overview.hasRooms,
          selectedId,
          connection,
          devicePreview,
          diagnostics,
          liveMetrics,
          activity,
          trafficSummary,
          page.onOpenDevices != null,
          page.onOpenTroubleshooting != null,
          store.daemonBusy,
          store.lastFetchedAt != null,
          store.refreshing,
          store.startupCatalogSettling,
          store.lastDaemonFailureCode,
          store.lastDaemonManualCommand,
          store.daemonStarting,
        );
        return _cachedSection(
          'page',
          pageSignature,
          () => PageScaffold(
            scrollController: widget.scrollController,
            title: strings.shellHomeTitle,
            subtitle: strings.shellHomeSubtitle,
            showHeader: page.showHeader,
            maxWidth: AppTokens.desktopPageMaxWidth,
            children: [
              if (restingOffline)
                Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 560),
                    child: connection,
                  ),
                )
              else
                connection,
              if (showDevicePreview) ...[
                const SizedBox(height: AppTokens.space12),
                devicePreview,
                const SizedBox(height: AppTokens.space12),
                diagnostics,
              ] else if (!restingOffline) ...[
                // Reachable daemon without a current snapshot is not stopped:
                // expose the unavailable readings, never zero or last-known data.
                const SizedBox(height: AppTokens.space16),
                liveMetrics,
              ],
              if (activity != null || trafficSummary != null) ...[
                const SizedBox(height: AppTokens.space12),
                _TrafficDeck(activity: activity, summary: trafficSummary),
              ] else
                _TrafficHistoryEntry(
                  statusStore: store,
                  selectedId: selectedId,
                  topSpacing: AppTokens.space12,
                ),
              SizedBox(
                height: restingOffline ? AppTokens.space8 : AppTokens.space16,
              ),
              if (!showDevicePreview)
                Wrap(
                  spacing: AppTokens.space12,
                  runSpacing: AppTokens.space8,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    if (restingOffline)
                      Text(
                        strings.homeConnectToSeeOnlineDevices,
                        style: Theme.of(context).textTheme.bodySmall?.copyWith(
                          color: P2WlanColors.of(context).textSecondary,
                        ),
                      ),
                    if (page.onOpenDevices != null)
                      TextButton.icon(
                        key: const Key('home-view-all-devices'),
                        onPressed: page.onOpenDevices,
                        label: Text(strings.openDevices),
                        icon: const DesktopIcon('nav-devices', size: 16),
                      ),
                    // The desktop shell already keeps diagnostics in the
                    // toolbar or status footer, including compact windows.
                    if (page.showHeader && page.onOpenTroubleshooting != null)
                      TextButton.icon(
                        key: const Key('home-offline-troubleshooting'),
                        onPressed: page.onOpenTroubleshooting,
                        icon: const DesktopIcon('nav-diagnostics', size: 16),
                        label: Text(strings.openTroubleshooting),
                      ),
                  ],
                ),
            ],
          ),
        );
      },
    );
  }

  VoidCallback? _peerAction(NetworkPeerSnapshot item) {
    if (item.roomId case final roomId? when !item.isPrimary) {
      if (page.onOpenRoomDevice case final openDevice?) {
        return () => openDevice(roomId, item.peer.nodeId);
      }
      if (page.onOpenRoom case final openRoom?) {
        return () => openRoom(roomId);
      }
      return page.onOpenRooms;
    }
    if (page.onOpenPeer case final open?) return () => open(item.peer);
    return page.onOpenDevices;
  }
}

class _DesktopConnection extends StatelessWidget {
  const _DesktopConnection({
    required this.page,
    required this.capabilities,
    required this.overview,
    required this.scopes,
    required this.focus,
    required this.representative,
    this.offlineCard = false,
  });

  final DashboardPage page;
  final PlatformCapabilities capabilities;
  final NetworkOverview overview;
  final List<NetworkScopeSnapshot> scopes;
  final NetworkScopeSnapshot? focus;
  final NetworkScopeSnapshot? representative;
  final bool offlineCard;

  StatusStore get store => page.statusStore;

  @override
  Widget build(BuildContext context) {
    final strings = AppStringsScope.of(context);
    final primaryOnly = focus?.isPrimary == true;
    final state = focus?.state;
    final busy = primaryOnly && store.daemonBusy;
    final transitioning =
        busy ||
        state == NetworkDisplayState.starting ||
        state == NetworkDisplayState.stopping ||
        (state == null && !overview.hasRunningNetwork && overview.isStarting);
    final (tone, title, detail) = _connectionCopy(
      strings,
      transitioning: transitioning,
      primaryOnly: primaryOnly,
    );
    final colors = P2WlanColors.of(context);
    final accent = transitioning
        ? colors.progress
        : _tonePanelColors(context, tone).text;
    final issue = primaryOnly
        ? _primaryIssue(strings, state)
        : _roomIssue(strings);
    final canControl = capabilities.canControlLocalDaemon;
    final canStopPrimary =
        primaryOnly &&
        canControl &&
        (state == NetworkDisplayState.running ||
            state == NetworkDisplayState.attention ||
            state == NetworkDisplayState.stale);
    final canStopRoom =
        canControl &&
        focus != null &&
        !primaryOnly &&
        state != NetworkDisplayState.stopping &&
        state != NetworkDisplayState.starting &&
        state != NetworkDisplayState.stopped;
    final room = focus?.roomId;
    final roomAction = room == null || page.onOpenRoom == null
        ? page.onOpenRooms
        : () => page.onOpenRoom!(room);
    final cancelled =
        store.lastDaemonFailureCode ==
        DaemonStartupFailureCode.administratorAuthorizationCancelled;
    final canChooseRoom =
        !primaryOnly ||
        (state == NetworkDisplayState.unavailable && page.onOpenRooms != null);
    final canStartPrimary =
        primaryOnly &&
        canControl &&
        (state == NetworkDisplayState.stopped ||
            state == NetworkDisplayState.starting);
    final showStoppedActions = canStartPrimary && (issue == null || cancelled);
    final showPersonal =
        canControl &&
        !showStoppedActions &&
        _showPersonalStart(store, viewingRooms: !primaryOnly);
    final actions = [
      if (canStopPrimary)
        _StopDaemonButton(
          daemonBusy: busy,
          onStopDaemon: store.stopPrimaryDaemon,
          compact: true,
        ),
      if (canStopRoom && room != null)
        _DesktopGhostDanger(
          key: const Key('home-disconnect-room'),
          onPressed: () => _disconnectRoom(context, focus!),
          label: strings.homeDisconnectRoom,
        ),
      if (canChooseRoom && roomAction != null && issue == null)
        FilledButton(
          key: Key(primaryOnly ? 'home-open-rooms' : 'home-room-action'),
          onPressed: roomAction,
          child: Text(switch ((
            primaryOnly,
            focus?.isRunning ?? overview.hasRunningNetwork,
            room,
          )) {
            (true, _, _) => strings.homeJoinOrCreateRoom,
            (false, false, _) => strings.homeConnectRoom,
            (false, true, null) => strings.homeChooseRoomInvite,
            (false, true, _) => strings.homeInviteDevice,
          }),
        ),
      if (showStoppedActions)
        _HomeActions(
          store: store,
          configuredRoom: isRoomNetwork(page.settingsStore.settings.networkId),
          onOpenRooms: page.onOpenRooms,
        )
      else if (showPersonal)
        _PersonalNetworkStart(store: store, reportFailure: !primaryOnly),
    ];
    final virtualIp = representative?.snapshot?.virtualIp.trim() ?? '';
    final showLastIp = state == NetworkDisplayState.stale;
    final ip =
        virtualIp.isNotEmpty &&
            (representative?.isRunning == true || showLastIp)
        ? _VirtualIpBlock(
            virtualIp: virtualIp,
            compact: true,
            stale: showLastIp,
            inline: true,
          )
        : null;
    final manualCommand = page.settingsStore.settings.authToken.trim().isEmpty
        ? store.lastDaemonManualCommand
        : null;
    final online = tone == StatusTone.good && !transitioning;
    final visual = _connectionVisualFor(
      tone: tone,
      transitioning: transitioning,
      online: online,
      state: state,
      hasSnapshot: representative?.snapshot != null,
    );
    final networkTitle = switch (focus) {
      null when overview.hasRooms => strings.scopeAllRoomsAndNetworks,
      null => strings.homeMainNetwork,
      final scope when scope.isPrimary => strings.homeMainNetwork,
      final scope when (scope.name?.trim() ?? '').isNotEmpty =>
        scope.name!.trim(),
      final scope => networkScopeLabel(strings, scope),
    };
    final deviceName = representative?.isPrimary == true
        ? page.settingsStore.settings.deviceName.trim()
        : '';
    final reserveRingGutter = MediaQuery.sizeOf(context).width < 560;
    final statusColor = switch (tone) {
      StatusTone.good => Theme.of(context).colorScheme.primary,
      StatusTone.warn => colors.warningText,
      StatusTone.bad => colors.dangerText,
      StatusTone.neutral => colors.textSecondary,
    };
    final connection = Semantics(
      liveRegion: true,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          _ConnectionMark(
            tone: tone,
            accent: accent,
            transitioning: transitioning,
          ),
          const SizedBox(width: AppTokens.space12),
          Expanded(
            child: AppEntrance(
              identity: transitioning,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    networkTitle,
                    key: const Key('home-current-network-title'),
                    style: Theme.of(context).textTheme.titleMedium
                        ?.copyWith(fontSize: 18, fontWeight: FontWeight.w700),
                  ),
                  const SizedBox(height: AppTokens.space2),
                  Text(
                    title,
                    key: const Key('home-connection-heading'),
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: statusColor,
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  if (!online || ip == null)
                    Padding(
                      padding: const EdgeInsets.only(top: AppTokens.space4),
                      child: Text(
                        detail,
                        style: Theme.of(context).textTheme.bodySmall
                            ?.copyWith(color: colors.textSecondary),
                      ),
                    ),
                  if (ip != null)
                    Wrap(
                      spacing: AppTokens.space10,
                      runSpacing: 2,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        ip,
                        if (online && deviceName.isNotEmpty)
                          Padding(
                            // Keep a wrapped hostname clear of the compact
                            // double-ring at the card's lower right.
                            padding: EdgeInsetsDirectional.only(
                              end: reserveRingGutter ? 136 : 0,
                            ),
                            child: Text(
                              deviceName,
                              style: Theme.of(context).textTheme.bodySmall
                                  ?.copyWith(color: colors.textSecondary),
                            ),
                          ),
                      ],
                    ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
    final commands = Wrap(
      spacing: AppTokens.space8,
      runSpacing: AppTokens.space8,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: actions,
    );
    return _ConnectionHeroSurface(
      visual: visual,
      cardKey: offlineCard ? const Key('home-offline-connection-card') : null,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(vertical: AppTokens.space4),
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 52),
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final scale = MediaQuery.textScalerOf(context).scale(13) / 13;
                  if (actions.isEmpty) return connection;
                  if (constraints.maxWidth >= 465 * scale &&
                      actions.length == 1 &&
                      !canStartPrimary &&
                      !showPersonal) {
                    return Row(
                      children: [
                        Expanded(child: connection),
                        const SizedBox(width: AppTokens.space12),
                        commands,
                      ],
                    );
                  }
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      connection,
                      const SizedBox(height: AppTokens.space8),
                      commands,
                    ],
                  );
                },
              ),
            ),
          ),
          if (issue != null) ...[
            const SizedBox(height: AppTokens.space8),
            issue,
          ],
          if (primaryOnly && manualCommand != null) ...[
            const SizedBox(height: AppTokens.space8),
            _ManualCommandCard(command: manualCommand),
          ],
        ],
      ),
    );
  }

  (StatusTone, String, String) _connectionCopy(
    AppStrings strings, {
    required bool transitioning,
    required bool primaryOnly,
  }) {
    if (transitioning && primaryOnly) {
      final starting = store.daemonStarting;
      return (
        StatusTone.neutral,
        starting
            ? strings.homeConnectingP2wlan
            : strings.homeDisconnectingP2wlan,
        starting ? strings.homeLoading : strings.daemonWorking,
      );
    }
    final scope = focus;
    if (scope == null) return networkOverviewStatus(strings, overview);
    if (!primaryOnly) {
      return (
        networkDisplayStateTone(scope.state),
        networkDisplayStateLabel(strings, scope.state),
        networkScopeLabel(strings, scope),
      );
    }
    return switch (scope.state) {
      NetworkDisplayState.running => (
        StatusTone.good,
        strings.homeLocalNetworkConnected,
        strings.homeJoinedSubtitle,
      ),
      NetworkDisplayState.attention => (
        StatusTone.warn,
        strings.needsAttention,
        strings.issueServiceStatusDetail,
      ),
      NetworkDisplayState.stale => (
        StatusTone.warn,
        strings.homeLastKnownConnection,
        store.healthReachable
            ? strings.homeStaleNote
            : strings.issueCannotReachServiceDetail,
      ),
      NetworkDisplayState.unavailable => (
        StatusTone.warn,
        strings.issueStatusUnavailableTitle,
        strings.issueStatusUnavailableDetail,
      ),
      _ => (
        StatusTone.neutral,
        strings.homeP2wlanStopped,
        strings.homeStoppedDetail,
      ),
    };
  }

  Widget? _primaryIssue(AppStrings strings, NetworkDisplayState? state) {
    final failureCode = store.lastDaemonFailureCode;
    final failure = store.daemonBusy
        ? null
        : failureCode != null
        ? daemonStartupFailurePresentation(
            strings,
            DaemonCommandResult(
              ok: false,
              message: '',
              failureCode: failureCode,
            ),
          )
        : store.lastError == 'daemon_operation_failed'
        ? strings.daemonOperationFailed
        : null;
    final message =
        failure ??
        _dashboardIssueMessage(
          strings: strings,
          daemonAvailable: store.daemonReachable || store.statusReachable,
          snapshotStale: state == NetworkDisplayState.stale,
          statusReachable: store.statusReachable,
          statusError: store.lastStatusError,
          healthReachable: store.healthReachable,
          healthError: store.lastHealthError,
          error: store.lastError,
          snapshot: store.snapshot,
          startupCatalogSettling:
              store.startupCatalogSettling || store.daemonStarting,
        );
    if (message == null) return null;
    return _HomeIssueBanner(
      message: message,
      tone: failure == null ? StatusTone.warn : StatusTone.bad,
      onOpenTroubleshooting: page.onOpenTroubleshooting,
      onReauthenticate: store.snapshot?.health.reauthRequired == true
          ? page.onReauthenticate
          : null,
      primaryAction:
          failureCode !=
          DaemonStartupFailureCode.administratorAuthorizationCancelled,
    );
  }

  Widget? _roomIssue(AppStrings strings) {
    final issues = scopes.where(networkScopeNeedsAttention).toList();
    if (issues.isEmpty) return null;
    final issue = issues.first;
    final room = issue.roomId;
    final needsLogin = issue.snapshot?.health.reauthRequired == true;
    final message = room == null
        ? null
        : store.parallelRooms.session(room)?.message;
    final explanation = needsLogin
        ? strings.issueReauthRequired
        : message != null && message.trim().isNotEmpty
        ? RoomStrings.forLanguage(strings.appLanguage).runtimeText(message)
        : issue.state == NetworkDisplayState.stale
        ? strings.homeStaleNote
        : strings.issueServiceStatusDetail;
    return _HomeIssueBanner(
      key: const Key('home-room-issue'),
      title: networkScopeLabel(strings, issue),
      message: explanation,
      tone: StatusTone.warn,
      onReauthenticate: needsLogin ? page.onReauthenticate : null,
      onOpenTroubleshooting: room != null && page.onOpenRoom != null
          ? () => page.onOpenRoom!(room)
          : page.onOpenTroubleshooting,
      actionLabel: needsLogin && page.onReauthenticate != null
          ? null
          : room != null && page.onOpenRoom != null
          ? strings.homeResolveThisRoom
          : strings.checkIssues,
      actionKey: const Key('home-resolve-room-issue'),
      primaryAction: true,
      compact: true,
    );
  }

  Future<void> _disconnectRoom(
    BuildContext context,
    NetworkScopeSnapshot scope,
  ) async {
    final rooms = store.parallelRooms;
    final room = scope.roomId;
    final sessionRevision = store.sessionRevision;
    final noticeScope = AppNoticeScope.ownerOf(context);
    if (room == null || rooms.session(room)?.revision != scope.ownerRevision) {
      return;
    }
    final result = await rooms.disconnect(room);
    if (!context.mounted ||
        result.ok ||
        store.sessionRevision != sessionRevision ||
        rooms.session(room)?.revision != scope.ownerRevision) {
      return;
    }
    final strings = AppStringsScope.of(context);
    showAppNotice(
      context,
      scope: noticeScope,
      content: Text(
        RoomStrings.forLanguage(strings.appLanguage)
            .runtimeText(result.message),
      ),
    );
  }
}

class _ConnectionMark extends StatelessWidget {
  const _ConnectionMark({
    required this.tone,
    required this.accent,
    required this.transitioning,
  });

  final StatusTone tone;
  final Color accent;
  final bool transitioning;

  @override
  Widget build(BuildContext context) {
    if (tone == StatusTone.good && !transitioning) {
      return const _ConnectedPulse();
    }
    final icon = switch (tone) {
      StatusTone.good => Icons.check_rounded,
      StatusTone.warn => Icons.priority_high_rounded,
      StatusTone.bad => Icons.link_off_rounded,
      StatusTone.neutral => Icons.hub_outlined,
    };
    return ExcludeSemantics(
      child: AnimatedContainer(
        duration: AppMotion.durationOf(context),
        curve: AppMotion.curve,
        width: AppTokens.space40,
        height: AppTokens.space40,
        decoration: BoxDecoration(
          color: accent.withValues(alpha: 0.09),
          border: Border.all(color: accent.withValues(alpha: 0.20)),
          borderRadius: BorderRadius.circular(AppTokens.radiusMd),
        ),
        child: Center(
          child: transitioning && !MediaQuery.disableAnimationsOf(context)
              ? _ButtonSpinner(color: accent)
              : Icon(icon, color: accent, size: AppTokens.iconMd),
        ),
      ),
    );
  }
}

/// A single confirmation pulse when the connected state appears. A healthy
/// idle connection is static; it does not compete with actual activity.
class _ConnectedPulse extends StatefulWidget {
  const _ConnectedPulse();

  @override
  State<_ConnectedPulse> createState() => _ConnectedPulseState();
}

class _ConnectedPulseState extends State<_ConnectedPulse>
    with SingleTickerProviderStateMixin {
  static const _sweep = AppTokens.durationConnectedPulse;
  late final AnimationController _halo = AnimationController(
    vsync: this,
    duration: _sweep,
  );
  bool _shown = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final animate =
        !MediaQuery.disableAnimationsOf(context) &&
        TickerMode.valuesOf(context).enabled;
    if (!animate) {
      _halo.reset();
    } else if (!_shown) {
      _halo.repeat(reverse: true, count: 2);
    }
    _shown = true;
  }

  @override
  void dispose() {
    _halo.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = P2WlanColors.of(context);
    return ExcludeSemantics(
      child: RepaintBoundary(
        child: SizedBox.square(
          dimension: 38,
          child: Stack(
            alignment: Alignment.center,
            children: [
              DecoratedBox(
                decoration: BoxDecoration(
                  color: colors.successSurface,
                  shape: BoxShape.circle,
                ),
                child: const SizedBox.expand(),
              ),
              AnimatedBuilder(
                animation: _halo,
                builder: (context, _) {
                  final fraction = Curves.easeInOut.transform(_halo.value);
                  return Transform.scale(
                    key: const Key('home-connection-halo'),
                    scale: 1 + .36 * fraction,
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        color: Color.lerp(
                          colors.successBorder,
                          colors.selectedSurface,
                          fraction,
                        ),
                        shape: BoxShape.circle,
                      ),
                      child: const SizedBox.square(dimension: 19),
                    ),
                  );
                },
              ),
              DecoratedBox(
                key: const Key('home-connection-solid-dot'),
                decoration: BoxDecoration(
                  color: colors.successDot,
                  shape: BoxShape.circle,
                ),
                child: const SizedBox.square(dimension: 11),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _DesktopGhostDanger extends StatelessWidget {
  const _DesktopGhostDanger({
    super.key,
    required this.onPressed,
    required this.label,
    this.pending = false,
  });

  final VoidCallback? onPressed;
  final String label;
  final bool pending;

  @override
  Widget build(BuildContext context) {
    final colors = P2WlanColors.of(context);
    return TextButton.icon(
      onPressed: onPressed,
      style: ButtonStyle(
        minimumSize: const WidgetStatePropertyAll(
          Size(64, AppTokens.desktopControlHeight),
        ),
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        foregroundColor: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.disabled)) return colors.textMuted;
          if (states.contains(WidgetState.hovered)) return colors.dangerText;
          return colors.textSecondary;
        }),
        overlayColor: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.hovered)) return colors.dangerSurface;
          if (states.contains(WidgetState.focused)) {
            return colors.selectedSurface;
          }
          if (states.contains(WidgetState.pressed)) return colors.surfaceMuted;
          return Colors.transparent;
        }),
        shape: WidgetStatePropertyAll(
          RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(AppTokens.radiusSm),
          ),
        ),
      ),
      icon: Builder(
        builder: (context) {
          final color = IconTheme.of(context).color;
          return pending
              ? _ButtonSpinner(color: color ?? colors.textMuted)
              : DesktopIcon('power', size: AppTokens.iconSm, color: color);
        },
      ),
      label: Text(label),
    );
  }
}

class _DesktopOnlineDevices extends StatelessWidget {
  const _DesktopOnlineDevices({
    required this.peers,
    required this.rows,
    required this.summaryTitle,
    this.summaryDetail,
    required this.onOpenDevices,
    required this.hasCurrentData,
    required this.hasLastKnownDevices,
    this.scopePicker,
  });

  final List<NetworkPeerSnapshot> peers;
  final List<Widget> rows;
  final String summaryTitle;
  final String? summaryDetail;
  final VoidCallback? onOpenDevices;
  final bool hasCurrentData;
  final bool hasLastKnownDevices;
  final Widget? scopePicker;

  @override
  Widget build(BuildContext context) {
    final strings = AppStringsScope.of(context);
    final theme = Theme.of(context);
    final colors = P2WlanColors.of(context);
    return DesktopCard(
      key: const Key('home-devices-panel'),
      padding: EdgeInsets.fromLTRB(
        16,
        MediaQuery.sizeOf(context).width < 900 ? 8 : 12,
        16,
        8,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: AppTokens.space16,
            runSpacing: AppTokens.space4,
            children: [
              Semantics(
                header: true,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      summaryTitle,
                      key: const Key('home-device-summary-title'),
                      style: theme.textTheme.titleMedium,
                    ),
                    if (summaryDetail != null) ...[
                      const SizedBox(height: AppTokens.space2),
                      Text(
                        summaryDetail!,
                        key: const Key('home-device-summary-detail'),
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: colors.warningText,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              if (scopePicker != null || onOpenDevices != null)
                Wrap(
                  alignment: WrapAlignment.end,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  spacing: AppTokens.space12,
                  children: [
                    ?scopePicker,
                    if (onOpenDevices != null)
                      TextButton.icon(
                        key: const Key('home-view-all-devices'),
                        onPressed: onOpenDevices,
                        label: Text(strings.openDevices),
                        icon: const Icon(
                          Icons.arrow_forward_rounded,
                          size: AppTokens.iconSm,
                        ),
                        iconAlignment: IconAlignment.end,
                      ),
                  ],
                ),
            ],
          ),
          if (peers.isEmpty)
            DecoratedBox(
              decoration: BoxDecoration(
                border: Border(top: BorderSide(color: colors.divider)),
              ),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  vertical: AppTokens.space20,
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(
                      Icons.devices_outlined,
                      size: AppTokens.iconMd,
                      color: colors.textMuted,
                    ),
                    const SizedBox(width: AppTokens.space12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            hasCurrentData
                                ? strings.noDevicesOnline
                                : strings.unavailable,
                            style: theme.textTheme.titleSmall,
                          ),
                          const SizedBox(height: AppTokens.space4),
                          Text(
                            hasCurrentData
                                ? strings.noDevicesOnlineDetail
                                : hasLastKnownDevices
                                ? strings.homeStaleNote
                                : strings.homeConnectToSeeOnlineDevices,
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: colors.textSecondary,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            )
          else ...[
            const DesktopDeviceListHeader(showCopy: true),
            Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: rows,
            ),
          ],
        ],
      ),
    );
  }
}
