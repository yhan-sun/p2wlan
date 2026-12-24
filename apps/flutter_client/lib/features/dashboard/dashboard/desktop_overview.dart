part of '../dashboard_page.dart';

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

class _DesktopHomeState extends State<_DesktopHome> {
  final _diagnostics = ExpansibleController();
  final _diagnosticsAnchor = GlobalKey();
  final _diagnosticPeer = ValueNotifier<String?>(null);
  final Map<String, ({Object signature, Widget widget})> _sectionCache = {};
  final Map<String, ({String signature, Widget widget})> _rowCache = {};
  Object? _lastLanguageCode;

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
    if (oldWidget.page != widget.page ||
        oldWidget.capabilities != widget.capabilities ||
        oldWidget.scopeId != widget.scopeId ||
        oldWidget.scrollController != widget.scrollController) {
      _sectionCache.clear();
      _rowCache.clear();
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
    final buffer = StringBuffer();
    for (final key in keys) {
      buffer
        ..write(key)
        ..write('=')
        ..write(jsonEncode(raw[key]))
        ..write(';');
    }
    return buffer.toString();
  }

  String _peerSignature(PeerSnapshot peer) {
    return [
      peer.nodeId,
      peer.deviceName,
      peer.virtualIp,
      peer.online,
      peer.state,
      peer.activePath,
      peer.directType,
      peer.isRelay,
      peer.warning,
      peer.lastError,
      peer.path,
      peer.connectionType,
      peer.latencyMs,
      peer.latestRttMs,
      peer.jitterMs,
      peer.probeLatencyMs,
      peer.isDirectVerified,
      peer.isRelayVerified,
      peer.relayConfirmedEndpoint,
      peer.relayConfirmedGeneration,
    ].join('|');
  }

  String _networkPeerSignature(NetworkPeerSnapshot item) {
    return [
      item.scopeId,
      item.roomId,
      item.roomName,
      item.current,
      item.transferBytesPerSecond,
      _peerSignature(item.peer),
    ].join('|');
  }

  String _roomPickerSignature(NetworkOverview overview, String? selectedId) {
    final buffer = StringBuffer()..write(selectedId);
    for (final scope in overview.scopes) {
      buffer
        ..write('|')
        ..write(scope.id)
        ..write(':')
        ..write(scope.roomId)
        ..write(':')
        ..write(scope.name)
        ..write(':')
        ..write(scope.state);
    }
    return buffer.toString();
  }

  String _scopeLocalSignature(NetworkScopeSnapshot scope) {
    return [
      scope.id,
      scope.roomId,
      scope.name,
      scope.profileId,
      scope.ownerRevision,
      scope.state,
      scope.isRunning,
      _localSnapshotSignature(scope.snapshot),
    ].join('|');
  }

  String _connectionSignature({
    required StatusStore store,
    required NetworkOverview overview,
    required List<NetworkScopeSnapshot> scopes,
    required NetworkScopeSnapshot? focus,
    required NetworkScopeSnapshot? representative,
  }) {
    final buffer = StringBuffer()
      ..write('focus:')
      ..write(focus?.id)
      ..write('|')
      ..write(focus?.state)
      ..write('|')
      ..write(focus?.isRunning)
      ..write('|')
      ..write(focus?.roomId)
      ..write('|')
      ..write(focus?.name)
      ..write('|')
      ..write(focus?.profileId)
      ..write('|rep:')
      ..write(representative?.id)
      ..write('|')
      ..write(representative?.state)
      ..write('|')
      ..write(representative?.isRunning)
      ..write('|')
      ..write(representative?.isPrimary)
      ..write('|ov:')
      ..write(overview.hasRooms)
      ..write('|')
      ..write(overview.hasRunningNetwork)
      ..write('|')
      ..write(overview.isStarting)
      ..write('|store:')
      ..write(store.sessionRevision)
      ..write('|')
      ..write(store.healthReachable)
      ..write('|')
      ..write(store.statusReachable)
      ..write('|')
      ..write(store.snapshotStale)
      ..write('|')
      ..write(store.lastError)
      ..write('|')
      ..write(store.lastStatusError)
      ..write('|')
      ..write(store.lastHealthError)
      ..write('|')
      ..write(store.daemonBusy)
      ..write('|')
      ..write(store.daemonStarting)
      ..write('|')
      ..write(store.daemonReachable)
      ..write('|')
      ..write(store.lastDaemonFailureCode)
      ..write('|')
      ..write(store.lastDaemonManualCommand)
      ..write('|')
      ..write(store.startupCatalogSettling)
      ..write('|')
      ..write(store.lastFetchedAt == null)
      ..write('|')
      ..write(store.primaryStartingNetworkId)
      ..write('|')
      ..write(store.canStartPersonalNetwork)
      ..write('|')
      ..write(store.parallelRooms.connectionsPaused)
      ..write('|settings:')
      ..write(identityHashCode(page.settingsStore.settings))
      ..write('|local:')
      ..write(_localSnapshotSignature(store.snapshot))
      ..write('|focalsnap:')
      ..write(_localSnapshotSignature(focus?.snapshot))
      ..write('|repLocal:')
      ..write(_localSnapshotSignature(representative?.snapshot))
      ..write('|scopes:');
    for (final scope in scopes) {
      buffer
        ..write(_scopeLocalSignature(scope))
        ..write(';');
    }
    buffer.write('|rooms:');
    for (final entry in store.parallelRooms.sessions.values) {
      buffer
        ..write(entry.plan.room.id)
        ..write('|')
        ..write(entry.revision)
        ..write('|')
        ..write(entry.phase)
        ..write('|')
        ..write(entry.message)
        ..write('|')
        ..write(identityHashCode(entry.snapshot))
        ..write(';');
    }
    return buffer.toString();
  }

  String _devicePreviewSignature({
    required StatusStore store,
    required NetworkOverview overview,
    required String? selectedId,
    required List<NetworkPeerSnapshot> preview,
    required bool scopeLabels,
    required bool hasCurrentData,
    required bool hasLastKnownDevices,
  }) {
    final buffer = StringBuffer()
      ..write(scopeLabels)
      ..write('|')
      ..write(hasCurrentData)
      ..write('|')
      ..write(hasLastKnownDevices)
      ..write('|')
      ..write(_roomPickerSignature(overview, selectedId));
    for (final item in preview) {
      buffer
        ..write('||')
        ..write(_networkPeerSignature(item))
        ..write('|rate:')
        ..write(store.peerTransferRatesBytesPerSecond[item.peer.nodeId]);
    }
    return buffer.toString();
  }

  String _liveMetricsSignature({
    required _PeerCounts counts,
    required List<NetworkPeerSnapshot> peers,
    required bool complete,
    required PeerTransferRate? rate,
  }) {
    final latency = [for (final item in peers) ?item.peer.latencyMs]..sort();
    final middle = latency.length ~/ 2;
    final rtt = latency.isEmpty
        ? null
        : (latency[(latency.length - 1) ~/ 2] + latency[middle]) / 2;
    return [
      counts.online,
      counts.direct,
      counts.relay,
      complete,
      rate?.uploadBytesPerSecond,
      rate?.downloadBytesPerSecond,
      latency.length,
      rtt,
    ].join('|');
  }

  String _diagnosticPeerSignature(NetworkPeerSnapshot item) {
    final peer = item.peer;
    final path = peer.pathObservability;
    final transitions = path.transitions
        .take(6)
        .map(
          (event) =>
              '${event.eventKind}/${event.decision}/${event.reasonCode}/${event.previousPath}/${event.currentPath}/${event.ageMs}',
        )
        .join(',');
    return [
      _networkPeerSignature(item),
      path.currentPath,
      path.previousPath,
      path.lastPathChangeReason,
      path.directState,
      transitions,
    ].join('|');
  }

  String _diagnosticsSignature({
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
    final selected =
        peers.where((item) => item.identity == selectedId).firstOrNull ??
        peers.firstOrNull;
    final buffer = StringBuffer()
      ..write('summary:')
      ..write(current)
      ..write('|')
      ..write(roomSummary)
      ..write('|')
      ..write(confirmed)
      ..write('|')
      ..write(peers.length)
      ..write('|')
      ..write(representative?.isRunning)
      ..write('|')
      ..write(representative?.snapshot?.health.controlConnected)
      ..write('|')
      ..write(selectedId)
      ..write('|metrics:')
      ..write(liveMetricsVisible)
      ..write('|')
      ..write(liveMetricsSignature)
      ..write('|scopes:');
    for (final scope in scopes) {
      buffer
        ..write(_scopeLocalSignature(scope))
        ..write(';');
    }
    buffer.write('|options:');
    for (final item in peers) {
      buffer
        ..write(item.identity)
        ..write('/')
        ..write(item.peer.displayName)
        ..write('/')
        ..write(item.roomName)
        ..write('/')
        ..write(item.peer.virtualIp)
        ..write(';');
    }
    if (selected != null) {
      buffer
        ..write('|selected:')
        ..write(_diagnosticPeerSignature(selected));
    }
    return buffer.toString();
  }

  String _activitySignature(
    NetworkScopeSnapshot scope,
    PeerTransferRate? rate,
    StatusStore store,
  ) {
    final snapshot = scope.snapshot;
    return [
      _scopeLocalSignature(scope),
      snapshot?.uptimeMs,
      snapshot?.hasFreshPeerSnapshot,
      rate?.uploadBytesPerSecond,
      rate?.downloadBytesPerSecond,
      store.peerTransferSampleAt?.microsecondsSinceEpoch,
      store.peerTransferIntervalStartAt?.microsecondsSinceEpoch,
    ].join('|');
  }

  String _trafficSummarySignature({
    required List<NetworkScopeSnapshot> trafficScopes,
    required String? selectedId,
    required StatusStore store,
  }) {
    final counters = _scopeCounters(trafficScopes);
    final historical = trafficScopes.any((scope) => !scope.isRunning);
    final networkId = _trafficNetworkId(trafficScopes, selectedId, store);
    return [
      counters.uploadBytes,
      counters.downloadBytes,
      historical,
      networkId,
      for (final scope in trafficScopes)
        '${scope.id}:${scope.state}:${scope.snapshot?.networkId}',
    ].join('|');
  }

  List<Widget> _previewRows(
    List<NetworkPeerSnapshot> previewPeers,
    bool scopeLabels,
  ) {
    final keep = {for (final item in previewPeers) item.identity};
    _rowCache.removeWhere((key, _) => !keep.contains(key));
    final rows = <Widget>[];
    for (final item in previewPeers) {
      final signature = [
        _networkPeerSignature(item),
        scopeLabels ? (item.roomName ?? '') : '',
      ].join('|');
      final existing = _rowCache[item.identity];
      if (existing != null && existing.signature == signature) {
        rows.add(existing.widget);
        continue;
      }
      final widget = DesktopDeviceRow(
        key: ValueKey(item.identity),
        item: item,
        rowKey: Key('home-device-row-${item.identity}'),
        showCopy: true,
        scopeLabel: scopeLabels
            ? item.roomName ?? AppStringsScope.of(context).homeCurrentNetwork
            : null,
        onOpen: _peerAction(item),
        onDiagnostics: () => _openDiagnostics(item),
      );
      _rowCache[item.identity] = (signature: signature, widget: widget);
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
        // Keep server order within each group; a probing peer may be online
        // without yet having a verified path for a user's next action.
        final preview = [
          ...peers.where((item) => item.available),
          ...peers.where((item) => !item.available),
        ];
        final previewPeers = preview.take(5).toList(growable: false);
        final devicePreviewSignature = _devicePreviewSignature(
          store: store,
          overview: overview,
          selectedId: selectedId,
          preview: previewPeers,
          scopeLabels: focus == null,
          hasCurrentData: running.isNotEmpty,
          hasLastKnownDevices: hasLastKnownDevices,
        );
        final devicePreview = _cachedSection(
          'devicePreview',
          devicePreviewSignature,
          () => _DesktopOnlineDevices(
            peers: previewPeers,
            rows: _previewRows(previewPeers, focus == null),
            onOpenDevices: page.onOpenDevices,
            hasCurrentData: running.isNotEmpty,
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
          ),
        );
        final liveMetricsComplete = trafficScopes.every(
          (scope) => scope.isRunning,
        );
        final liveMetricsSignature = _liveMetricsSignature(
          counts: counts,
          peers: peers,
          complete: liveMetricsComplete,
          rate: rate,
        );
        final liveMetrics = _cachedSection(
          'liveMetrics',
          liveMetricsSignature,
          () => _DesktopLiveMetrics(
            counts: counts,
            peers: peers,
            complete: liveMetricsComplete,
            rate: rate,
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
        final showActivity =
            running.isNotEmpty &&
            trafficScopes.length == 1 &&
            trafficScopes.single.isPrimary;
        final activitySignature = showActivity
            ? _activitySignature(trafficScopes.single, rate, store)
            : '';
        final activity = showActivity
            ? _cachedSection(
                'activity',
                activitySignature,
                () => RepaintBoundary(
                  child: _NetworkActivity(
                    scope: trafficScopes.single,
                    store: store,
                    rate: rate,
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
        final pageSignature = [
          strings.appLanguage,
          page.showHeader,
          widget.capabilities.canActAsLocalVpnNode,
          restingOffline,
          showDevicePreview,
          connectionSignature,
          devicePreviewSignature,
          diagnosticsSignature,
          liveMetricsSignature,
          activitySignature,
          trafficSummarySignature,
          hasTrafficSnapshot,
          _roomPickerSignature(overview, selectedId),
          overview.hasRooms,
          selectedId,
          page.onOpenDevices != null,
          page.onOpenTroubleshooting != null,
          store.daemonBusy,
          store.lastFetchedAt != null,
          store.refreshing,
          store.startupCatalogSettling,
          store.lastDaemonFailureCode,
          store.lastDaemonManualCommand,
          store.daemonStarting,
          store.daemonBusy,
        ].join('||');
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
                    child: DesktopCard(
                      key: const Key('home-offline-connection-card'),
                      padding: const EdgeInsets.all(AppTokens.space16),
                      child: connection,
                    ),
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
              if (activity != null) ...[
                const SizedBox(height: AppTokens.space12),
                activity,
              ],
              if (trafficSummary != null) ...[
                const SizedBox(height: AppTokens.space16),
                trafficSummary,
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
  });

  final DashboardPage page;
  final PlatformCapabilities capabilities;
  final NetworkOverview overview;
  final List<NetworkScopeSnapshot> scopes;
  final NetworkScopeSnapshot? focus;
  final NetworkScopeSnapshot? representative;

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
    final scopeLabel = !online || focus == null
        ? null
        : focus!.isPrimary && focus!.roomId == null
        ? strings.homeMainNetwork
        : networkScopeLabel(strings, focus!);
    final deviceName = representative?.isPrimary == true
        ? page.settingsStore.settings.deviceName.trim()
        : '';
    final nat = representative?.isRunning == true
        ? representative?.snapshot?.natProfile
        : null;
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
                  Wrap(
                    spacing: AppTokens.space8,
                    runSpacing: AppTokens.space2,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Text(
                        title,
                        key: const Key('home-connection-heading'),
                        style: Theme.of(context).textTheme.titleMedium
                            ?.copyWith(
                              color: online
                                  ? Theme.of(context).colorScheme.primary
                                  : null,
                              fontSize: 18,
                              fontWeight: FontWeight.w700,
                            ),
                      ),
                      if (scopeLabel != null && focus!.isPrimary)
                        _ConnectionScopeLabel(label: scopeLabel),
                    ],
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
                      spacing: AppTokens.space8,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        ip,
                        if (nat != null)
                          _InlineNat(snapshot: representative!.snapshot!),
                        if (online && deviceName.isNotEmpty)
                          Text(
                            '·  $deviceName',
                            style: Theme.of(context).textTheme.bodySmall
                                ?.copyWith(color: colors.textSecondary),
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
    return Column(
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
        if (issue != null) ...[const SizedBox(height: AppTokens.space8), issue],
        if (primaryOnly && manualCommand != null) ...[
          const SizedBox(height: AppTokens.space8),
          _ManualCommandCard(command: manualCommand),
        ],
      ],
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
    if (room == null || rooms.session(room)?.revision != scope.ownerRevision) {
      return;
    }
    final result = await rooms.disconnect(room);
    if (!context.mounted || result.ok) return;
    final strings = AppStringsScope.of(context);
    showAppNotice(
      context,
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

class _ConnectionScopeLabel extends StatelessWidget {
  const _ConnectionScopeLabel({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    final colors = P2WlanColors.of(context);
    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(AppTokens.radiusSm),
        color: colors.surfaceMuted,
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
        child: Text(
          label,
          style: Theme.of(context).textTheme.bodySmall?.copyWith(
            color: colors.textSecondary,
            fontSize: 12,
            fontWeight: FontWeight.w600,
          ),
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
    required this.onOpenDevices,
    required this.hasCurrentData,
    required this.hasLastKnownDevices,
    this.scopePicker,
  });

  final List<NetworkPeerSnapshot> peers;
  final List<Widget> rows;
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
                child: Text(
                  strings.onlineDevices,
                  style: theme.textTheme.titleMedium,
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
