part of '../dashboard_page.dart';

class _DesktopHomeDiagnostics extends StatefulWidget {
  const _DesktopHomeDiagnostics({
    super.key,
    required this.controller,
    required this.diagnosticPeer,
    required this.scopes,
    required this.peers,
    required this.representative,
    this.liveMetrics,
    this.onOpenTroubleshooting,
    this.onOpenRoom,
    this.onOpenDevices,
  });

  final List<NetworkScopeSnapshot> scopes;
  final List<NetworkPeerSnapshot> peers;
  final ExpansibleController controller;
  final ValueNotifier<String?> diagnosticPeer;
  final NetworkScopeSnapshot? representative;
  final Widget? liveMetrics;
  final VoidCallback? onOpenTroubleshooting;
  final ValueChanged<String>? onOpenRoom;
  final VoidCallback? onOpenDevices;

  @override
  State<_DesktopHomeDiagnostics> createState() =>
      _DesktopHomeDiagnosticsState();
}

class _DesktopHomeDiagnosticsState extends State<_DesktopHomeDiagnostics>
    with SingleTickerProviderStateMixin {
  late final AnimationController _hover = AnimationController(
    vsync: this,
    duration: firstHoverDuration,
  );
  late final WidgetStatesController _states = WidgetStatesController()
    ..addListener(_onStates);
  final _tileKey = GlobalKey();
  double _headerHeight = 39;
  bool _hovering = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final reduced = MediaQuery.disableAnimationsOf(context);
    _hover.duration = reduced ? Duration.zero : firstHoverDuration;
    if (reduced) _hover.value = _hovering ? 1 : 0;
  }

  @override
  void dispose() {
    _states
      ..removeListener(_onStates)
      ..dispose();
    _hover.dispose();
    super.dispose();
  }

  void _onStates() {
    final hovered = _states.value.contains(WidgetState.hovered);
    if (hovered == _hovering) return;
    _hovering = hovered;
    _animateHover();
  }

  void _animateHover() {
    final reduced = MediaQuery.disableAnimationsOf(context);
    _hover.duration = reduced ? Duration.zero : firstHoverDuration;
    if (reduced) {
      _hover.value = _hovering ? 1 : 0;
    } else if (_hovering) {
      _hover.forward();
    } else {
      _hover.reverse();
    }
  }

  void _measureHeader() {
    if (!mounted) return;
    Element? found;
    void visit(Element element) {
      if (found != null) return;
      if (element.widget is ListTile) {
        found = element;
        return;
      }
      element.visitChildren(visit);
    }

    final root = _tileKey.currentContext;
    if (root is Element) root.visitChildren(visit);
    final box = found?.findRenderObject();
    if (box is! RenderBox || !box.hasSize) return;
    final next = box.size.height;
    if ((next - _headerHeight).abs() > 0.25) {
      setState(() => _headerHeight = next);
    }
  }

  @override
  Widget build(BuildContext context) {
    final strings = AppStringsScope.of(context);
    final theme = Theme.of(context);
    final colors = P2WlanColors.of(context);
    final snapshot = widget.representative?.isRunning == true
        ? widget.representative!.snapshot
        : null;
    final roomSummary =
        widget.scopes.length > 1 ||
        widget.scopes.any((scope) => !scope.isPrimary);
    final current = widget.scopes.where((scope) => scope.isRunning).length;
    final confirmed = widget.peers.where((item) => item.available).length;
    final summaryParts = <String>[
      if (snapshot != null &&
          !roomSummary &&
          current > 0 &&
          snapshot.health.controlConnected &&
          !snapshot.health.reauthRequired)
        firstCopy(strings, 'controlServerNormal')
      else ...[
        if (snapshot != null && !snapshot.health.controlConnected)
          '${strings.componentControlServer} ${_controlStatusLabel(strings, snapshot)}',
        if (roomSummary) strings.homeActiveNetworksCount(current),
        if (widget.peers.isNotEmpty &&
            snapshot?.health.controlConnected != true)
          strings.homeConfirmedLinksRatio(confirmed, widget.peers.length),
      ],
    ];
    final summary = current == 0
        ? strings.unavailable
        : summaryParts.isEmpty
        ? strings.unavailable
        : summaryParts.join(' · ');
    final shape = RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(firstHoverRadius),
    );
    WidgetsBinding.instance.addPostFrameCallback((_) => _measureHeader());
    final dark = theme.brightness == Brightness.dark;
    final tint = colors.hoverSurface.withValues(alpha: dark ? .12 : .55);
    final tile = KeyedSubtree(
      key: _tileKey,
      child: Theme(
        data: theme.copyWith(
          hoverColor: Colors.transparent,
          splashColor: Colors.transparent,
          highlightColor: Colors.transparent,
        ),
        child: ExpansionTile(
          controller: widget.controller,
          statesController: _states,
          key: Key(
            roomSummary
                ? 'home-room-connections-details'
                : 'home-connection-details',
          ),
          tilePadding: EdgeInsets.zero,
          childrenPadding: const EdgeInsets.only(
            top: AppTokens.space4,
            bottom: AppTokens.space8,
          ),
          minTileHeight: 39,
          backgroundColor: Colors.transparent,
          collapsedBackgroundColor: Colors.transparent,
          splashColor: Colors.transparent,
          shape: shape,
          collapsedShape: shape,
          clipBehavior: Clip.antiAlias,
          expansionAnimationStyle: AppMotion.expansionStyleOf(context),
          onExpansionChanged: (_) {
            WidgetsBinding.instance.addPostFrameCallback(
              (_) => _measureHeader(),
            );
          },
          leading: Icon(
            Icons.monitor_heart_outlined,
            color: colors.textSecondary,
            size: 18,
          ),
          title: Wrap(
            spacing: AppTokens.space8,
            runSpacing: 2,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text(
                strings.homeConnectionDiagnostics,
                style: theme.textTheme.titleSmall?.copyWith(
                  fontWeight: FontWeight.w600,
                ),
              ),
              Text(
                summary,
                key: const Key('home-connection-details-summary'),
                style: theme.textTheme.bodySmall?.copyWith(
                  color: colors.textSecondary,
                  fontFeatures: AppTokens.tabularFontFeatures,
                ),
              ),
            ],
          ),
          children: [
            if (roomSummary)
              for (final scope in widget.scopes)
                if (!scope.isPrimary ||
                    scope.state != NetworkDisplayState.stopped)
                  _DesktopDiagnosticScope(
                    scope: scope,
                    onOpen: scope.roomId != null && widget.onOpenRoom != null
                        ? () => widget.onOpenRoom!(scope.roomId!)
                        : scope.isPrimary
                        ? widget.onOpenDevices
                        : null,
                  ),
            if (snapshot != null) ...[
              _DesktopDiagnosticField(
                label: strings.componentControlServer,
                value: _controlStatusLabel(strings, snapshot),
              ),
              if (_overlayTone(snapshot) case final tone?)
                _DesktopDiagnosticField(
                  label: strings.componentOverlayRoute,
                  value: _overlayLabel(strings, tone),
                ),
            ],
            if (widget.peers.isNotEmpty)
              ValueListenableBuilder(
                valueListenable: widget.diagnosticPeer,
                builder: (context, selectedId, _) => _DesktopPathDiagnostics(
                  peers: widget.peers,
                  scopes: widget.scopes,
                  selectedId: selectedId,
                  onSelected: (id) => widget.diagnosticPeer.value = id,
                ),
              )
            else if (snapshot?.natProfile case final nat?)
              _DesktopDiagnosticField(
                label: strings.natType,
                value: strings.natTraversalTypeCompactLabel(
                  nat.displayTraversalType,
                ),
              ),
            if (widget.onOpenTroubleshooting != null)
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: TextButton.icon(
                  onPressed: widget.onOpenTroubleshooting,
                  icon: const Icon(
                    Icons.arrow_forward_rounded,
                    size: AppTokens.iconSm,
                  ),
                  iconAlignment: IconAlignment.end,
                  label: Text(strings.openTroubleshooting),
                ),
              ),
            if (widget.liveMetrics case final metrics?) ...[
              const SizedBox(height: AppTokens.space8),
              metrics,
            ],
          ],
        ),
      ),
    );
    return Padding(
      padding: const EdgeInsets.only(top: 5, bottom: 17),
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          Positioned(
            left: 0,
            right: 0,
            top: 0,
            height: _headerHeight,
            child: IgnorePointer(
              child: AnimatedBuilder(
                animation: _hover,
                builder: (context, _) {
                  final t = _hover.value.clamp(0.0, 1.0);
                  return Container(
                    decoration: BoxDecoration(
                      color: tint.withValues(alpha: tint.a * t),
                      borderRadius: BorderRadius.circular(firstHoverRadius),
                    ),
                  );
                },
              ),
            ),
          ),
          tile,
        ],
      ),
    );
  }
}

class _DesktopDiagnosticScope extends StatelessWidget {
  const _DesktopDiagnosticScope({required this.scope, this.onOpen});

  final NetworkScopeSnapshot scope;
  final VoidCallback? onOpen;

  @override
  Widget build(BuildContext context) {
    final strings = AppStringsScope.of(context);
    final colors = P2WlanColors.of(context);
    final ip = scope.isRunning ? scope.snapshot?.virtualIp : null;
    return FirstHoverRow(
      key: Key('home-network-scope-${scope.id}'),
      onTap: onOpen,
      minHeight: AppTokens.desktopControlHeight,
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(networkScopeLabel(strings, scope)),
                Text(
                  [
                    networkDisplayStateLabel(strings, scope.state),
                    if (ip != null && ip.isNotEmpty) ip,
                  ].join(' · '),
                  style: TextStyle(
                    color: colors.textSecondary,
                    fontFeatures: AppTokens.tabularFontFeatures,
                  ),
                ),
              ],
            ),
          ),
          if (onOpen != null)
            const Icon(Icons.chevron_right_rounded, size: AppTokens.iconMd),
        ],
      ),
    );
  }
}

class _DesktopPathDiagnostics extends StatelessWidget {
  const _DesktopPathDiagnostics({
    required this.peers,
    required this.scopes,
    required this.selectedId,
    required this.onSelected,
  });

  final List<NetworkPeerSnapshot> peers;
  final List<NetworkScopeSnapshot> scopes;
  final String? selectedId;
  final ValueChanged<String?> onSelected;

  @override
  Widget build(BuildContext context) {
    final strings = AppStringsScope.of(context);
    final theme = Theme.of(context);
    final colors = P2WlanColors.of(context);
    final item =
        peers.where((item) => item.identity == selectedId).firstOrNull ??
        peers.firstOrNull;
    final peer = item?.peer;
    final path = peer?.pathObservability;
    final relayReason = _relayFallbackReason(peer);
    final events =
        path?.transitions.reversed.take(4) ?? const <PathTransitionSnapshot>[];
    final nat = scopes
        .where((scope) => scope.id == item?.scopeId)
        .firstOrNull
        ?.snapshot
        ?.natProfile;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (item != null && peers.length > 1)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: AppTokens.space8),
            child: Align(
              alignment: AlignmentDirectional.centerStart,
              child: AppSelect<String>(
                key: const Key('home-diagnostic-peer'),
                value: item.identity,
                width: 360,
                tooltip: strings.homeSelectDiagnosticDeviceTooltip,
                options: [
                  for (final candidate in peers)
                    AppSelectOption(
                      value: candidate.identity,
                      label: _diagnosticPeerLabel(candidate),
                    ),
                ],
                onChanged: onSelected,
              ),
            ),
          )
        else if (item != null)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: AppTokens.space8),
            child: Text(
              _diagnosticPeerLabel(item),
              style: theme.textTheme.titleSmall,
            ),
          ),
        _DesktopDiagnosticField(
          label: strings.natType,
          value: nat == null
              ? strings.unavailable
              : strings.natTraversalTypeCompactLabel(nat.displayTraversalType),
        ),
        _DesktopDiagnosticField(
          label: strings.homeCurrentPath,
          value: peer == null
              ? strings.unavailable
              : _peerStatusLabel(strings, peer, current: item?.current ?? true),
        ),
        _DesktopDiagnosticField(
          label: 'RTT',
          value: peer?.latencyMs == null
              ? strings.unavailable
              : formatLatency(peer!.latencyMs),
        ),
        _DesktopDiagnosticField(
          label: strings.homeLatestRtt,
          value: peer?.latestRttMs == null
              ? strings.unavailable
              : formatLatency(peer!.latestRttMs),
        ),
        _DesktopDiagnosticField(
          label: strings.homeJitter,
          value: peer?.jitterMs == null
              ? strings.unavailable
              : formatLatency(peer!.jitterMs),
        ),
        _DesktopDiagnosticField(
          label: strings.homePacketLoss,
          value: strings.unavailable,
        ),
        _DesktopDiagnosticField(
          label: strings.homeHolePunching,
          value: _punchState(strings, path?.directState),
        ),
        _DesktopDiagnosticField(
          label: strings.homeRelayFallbackReason,
          value: relayReason == null
              ? strings.unavailable
              : _pathEventLabel(strings, relayReason),
        ),
        const SizedBox(height: AppTokens.space12),
        Text(
          strings.homeRecentConnectionEvents,
          style: theme.textTheme.titleSmall,
        ),
        const SizedBox(height: AppTokens.space4),
        if (events.isEmpty)
          Text(
            strings.unavailable,
            style: theme.textTheme.bodySmall?.copyWith(
              color: colors.textSecondary,
            ),
          )
        else
          for (final event in events)
            _DesktopDiagnosticField(
              label: _pathEventLabel(strings, event.eventKind),
              value: strings.elapsedAgo(strings.elapsedDuration(event.ageMs)),
            ),
        const SizedBox(height: AppTokens.space8),
      ],
    );
  }

  String _diagnosticPeerLabel(NetworkPeerSnapshot item) => [
    item.peer.displayName,
    if (item.roomName != null) item.roomName!,
    if (item.peer.virtualIp.isNotEmpty) item.peer.virtualIp,
  ].join(' · ');

  String? _relayFallbackReason(PeerSnapshot? peer) {
    if (peer == null || !peer.isRelayVerified) return null;
    final path = peer.pathObservability;
    final recordedReason = path.lastPathChangeReason;
    if (path.currentPath == 'relay' &&
        recordedReason != null &&
        recordedReason.isNotEmpty &&
        recordedReason != 'initial') {
      return _isRelayFallback(path.previousPath, recordedReason)
          ? recordedReason
          : null;
    }
    // transitionReason may describe a later observation without a path switch.
    // Only surface the reason of the actual transition to the current relay.
    for (final event in path.transitions.reversed) {
      if (event.decision != 'applied' ||
          event.previousPath == event.currentPath) {
        continue;
      }
      if (event.currentPath != 'relay') return null;
      final reason = event.reasonCode.trim();
      return reason.isNotEmpty && _isRelayFallback(event.previousPath, reason)
          ? reason
          : null;
    }
    return null;
  }

  bool _isRelayFallback(String? previousPath, String reason) =>
      previousPath == 'direct' ||
      reason == 'direct_first_deadline' ||
      reason == 'direct_path_failed';

  String _punchState(AppStrings strings, String? state) => switch (state) {
    'idle' => strings.eventIdle,
    'probing' => strings.probing,
    'validating' => strings.eventValidating,
    'committed' => strings.eventDirectCommitted,
    _ => strings.unavailable,
  };

  String _pathEventLabel(AppStrings strings, String code) => switch (code) {
    'peer_online' => strings.eventPeerOnline,
    'peer_left' => strings.eventPeerLeft,
    'direct_first_deadline' => strings.eventDirectTimeout,
    'direct_probe_started' => strings.eventDirectProbeStarted,
    'direct_validation_started' => strings.eventDirectValidationStarted,
    'direct_committed' => strings.eventDirectCommitted,
    'direct_probe_failed' => strings.eventDirectProbeFailed,
    'direct_path_failed' => strings.eventDirectPathFailed,
    'relay_business_usable' => strings.eventRelayUsable,
    'relay_peer_confirmed' => strings.eventRelayPeerConfirmed,
    'relay_health_observed' => strings.eventRelayHealthSampled,
    'relay_path_failed' => strings.eventRelayPathFailed,
    'network_generation_advanced' => strings.eventNetworkChanged,
    '' => strings.unavailable,
    _ => code.replaceAll('_', ' '),
  };
}

class _DesktopDiagnosticField extends StatelessWidget {
  const _DesktopDiagnosticField({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = P2WlanColors.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: AppTokens.space4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Text(
              label,
              style: theme.textTheme.bodySmall?.copyWith(
                color: colors.textSecondary,
              ),
            ),
          ),
          const SizedBox(width: AppTokens.space12),
          Flexible(
            child: Text(
              value,
              textAlign: TextAlign.end,
              style: theme.textTheme.bodySmall?.copyWith(
                fontFeatures: AppTokens.tabularFontFeatures,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
