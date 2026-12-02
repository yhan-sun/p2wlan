part of '../dashboard_page.dart';

class _DesktopHomeDiagnostics extends StatelessWidget {
  const _DesktopHomeDiagnostics({
    super.key,
    required this.controller,
    required this.diagnosticPeer,
    required this.scopes,
    required this.peers,
    required this.representative,
    this.onOpenTroubleshooting,
    this.onOpenRoom,
    this.onOpenDevices,
  });

  final List<NetworkScopeSnapshot> scopes;
  final List<NetworkPeerSnapshot> peers;
  final ExpansibleController controller;
  final ValueNotifier<String?> diagnosticPeer;
  final NetworkScopeSnapshot? representative;
  final VoidCallback? onOpenTroubleshooting;
  final ValueChanged<String>? onOpenRoom;
  final VoidCallback? onOpenDevices;

  @override
  Widget build(BuildContext context) {
    final strings = AppStringsScope.of(context);
    final theme = Theme.of(context);
    final colors = P2WlanColors.of(context);
    final snapshot = representative?.isRunning == true
        ? representative!.snapshot
        : null;
    final roomSummary =
        scopes.length > 1 || scopes.any((scope) => !scope.isPrimary);
    final current = scopes.where((scope) => scope.isRunning).length;
    final confirmed = peers.where((item) => item.available).length;
    final summary = current == 0
        ? strings.unavailable
        : [
            if (snapshot != null)
              '${strings.componentControlServer} ${_controlStatusLabel(strings, snapshot)}',
            if (roomSummary) strings.homeActiveNetworksCount(current),
            if (peers.isNotEmpty)
              strings.homeConfirmedLinksRatio(confirmed, peers.length),
          ].join(' · ');
    return DesktopCard(
      padding: const EdgeInsets.symmetric(horizontal: AppTokens.space16),
      child: ExpansionTile(
        controller: controller,
        key: Key(
          roomSummary
              ? 'home-room-connections-details'
              : 'home-connection-details',
        ),
        tilePadding: EdgeInsets.zero,
        childrenPadding: const EdgeInsets.only(bottom: AppTokens.space16),
        minTileHeight: AppTokens.desktopControlHeight,
        shape: const Border(),
        collapsedShape: const Border(),
        expansionAnimationStyle: AppMotion.expansionStyleOf(context),
        leading: Icon(
          Icons.monitor_heart_outlined,
          color: colors.textSecondary,
          size: AppTokens.iconMd,
        ),
        title: Text(
          strings.homeConnectionDiagnostics,
          style: theme.textTheme.titleSmall,
        ),
        subtitle: Text(
          summary,
          key: const Key('home-connection-details-summary'),
          style: theme.textTheme.bodySmall?.copyWith(
            color: colors.textSecondary,
            fontFeatures: AppTokens.tabularFontFeatures,
          ),
        ),
        children: [
          if (roomSummary)
            for (final scope in scopes)
              if (!scope.isPrimary ||
                  scope.state != NetworkDisplayState.stopped)
                _DesktopDiagnosticScope(
                  scope: scope,
                  onOpen: scope.roomId != null && onOpenRoom != null
                      ? () => onOpenRoom!(scope.roomId!)
                      : scope.isPrimary
                      ? onOpenDevices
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
          ValueListenableBuilder(
            valueListenable: diagnosticPeer,
            builder: (context, selectedId, _) => _DesktopPathDiagnostics(
              peers: peers,
              scopes: scopes,
              representative: snapshot,
              selectedId: selectedId,
              onSelected: (id) => diagnosticPeer.value = id,
            ),
          ),
          if (onOpenTroubleshooting != null)
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: TextButton.icon(
                onPressed: onOpenTroubleshooting,
                icon: const Icon(
                  Icons.arrow_forward_rounded,
                  size: AppTokens.iconSm,
                ),
                iconAlignment: IconAlignment.end,
                label: Text(strings.openTroubleshooting),
              ),
            ),
        ],
      ),
    );
  }
}

/// Plain-language component readout for the same scope as the connection
/// banner. Diagnosis remains available separately below the traffic summary.
class _DesktopNetworkComponents extends StatelessWidget {
  const _DesktopNetworkComponents({required this.scope});

  final NetworkScopeSnapshot scope;

  @override
  Widget build(BuildContext context) {
    final strings = AppStringsScope.of(context);
    final colors = P2WlanColors.of(context);
    final theme = Theme.of(context);
    final snapshot = scope.snapshot;
    final overlay = snapshot == null ? null : _overlayTone(snapshot);
    final online = scope.peers.where((item) => item.online).toList();
    final reachable = online.where((item) => item.available).length;
    final fields = [
      (
        strings.componentControlServer,
        snapshot == null
            ? strings.unavailable
            : _controlStatusLabel(strings, snapshot),
        snapshot == null
            ? StatusTone.neutral
            : snapshot.health.controlConnected
            ? StatusTone.good
            : StatusTone.warn,
      ),
      (
        strings.componentOverlayRoute,
        overlay == null ? strings.unavailable : _overlayLabel(strings, overlay),
        overlay ?? StatusTone.neutral,
      ),
      (
        strings.componentPeerConnectivity,
        strings.homeReachableRatio(reachable, online.length),
        online.isEmpty
            ? StatusTone.neutral
            : reachable == online.length
            ? StatusTone.good
            : StatusTone.warn,
      ),
    ];
    return DesktopCard(
      key: const Key('home-components-panel'),
      padding: const EdgeInsets.fromLTRB(16, 15, 16, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Semantics(
            header: true,
            child: Text(
              strings.networkComponents,
              style: theme.textTheme.titleMedium,
            ),
          ),
          const SizedBox(height: AppTokens.space10),
          Text(
            scope.isPrimary && scope.roomId == null
                ? strings.homePrimaryNetworkSession
                : networkScopeLabel(strings, scope),
            style: theme.textTheme.bodySmall?.copyWith(
              fontSize: 11,
              color: colors.textMuted,
            ),
          ),
          const SizedBox(height: AppTokens.space6),
          for (final (label, value, tone) in fields) ...[
            Divider(height: 1, color: colors.divider),
            ConstrainedBox(
              constraints: BoxConstraints(
                minHeight: MediaQuery.sizeOf(context).width < 900 ? 46 : 55,
              ),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: _ComponentRow(label: label, value: value, tone: tone),
              ),
            ),
          ],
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
    return ListTile(
      key: Key('home-network-scope-${scope.id}'),
      dense: true,
      minTileHeight: AppTokens.desktopControlHeight,
      contentPadding: EdgeInsets.zero,
      title: Text(networkScopeLabel(strings, scope)),
      subtitle: Text(
        [
          networkDisplayStateLabel(strings, scope.state),
          if (ip != null && ip.isNotEmpty) ip,
        ].join(' · '),
        style: TextStyle(
          color: colors.textSecondary,
          fontFeatures: AppTokens.tabularFontFeatures,
        ),
      ),
      trailing: onOpen == null
          ? null
          : const Icon(Icons.chevron_right_rounded, size: AppTokens.iconMd),
      onTap: onOpen,
    );
  }
}

class _DesktopPathDiagnostics extends StatelessWidget {
  const _DesktopPathDiagnostics({
    required this.peers,
    required this.scopes,
    required this.representative,
    required this.selectedId,
    required this.onSelected,
  });

  final List<NetworkPeerSnapshot> peers;
  final List<NetworkScopeSnapshot> scopes;
  final DiagnosticsSnapshot? representative;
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
    final nat =
        (item == null
                ? representative
                : scopes
                      .where((scope) => scope.id == item.scopeId)
                      .firstOrNull
                      ?.snapshot)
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
              : _peerStatusLabel(strings, peer),
        ),
        _DesktopDiagnosticField(
          label: 'RTT',
          value: peer?.latencyMs == null
              ? strings.unavailable
              : formatLatency(peer!.latencyMs),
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
