part of '../nodes_page.dart';

/// An empty runtime catalog is not evidence that a room has no registered
/// devices. Describe only the selected connection scopes and offer their roster.
class _EmptyNetworkDevices extends StatelessWidget {
  const _EmptyNetworkDevices({
    required this.scopes,
    this.onOpenRooms,
    this.compact = false,
  });

  final List<NetworkScopeSnapshot> scopes;
  final VoidCallback? onOpenRooms;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final strings = stringsOf(context);
    final starting = scopes.any(
      (scope) => scope.state == NetworkDisplayState.starting,
    );
    final current = scopes.any((scope) => scope.isRunning);
    final stopped = scopes.every(
      (scope) => scope.state == NetworkDisplayState.stopped,
    );
    final (title, body) = starting
        ? (strings.nodesConnectingTitle, strings.nodesConnectingBody)
        : current
        ? (strings.noPeersTitle, strings.nodesNoPeersRoomsBody)
        : stopped
        ? (strings.nodesNotConnectedTitle, strings.nodesNotConnectedBody)
        : (strings.nodesUnavailableTitle, strings.nodesUnavailableBody);
    return _NodesEmptyState(
      compact: compact,
      icon: Icons.devices_other_rounded,
      title: title,
      body: body,
      actionLabel: stopped
          ? strings.nodesChooseRoomToConnect
          : strings.nodesViewRoomsAndDevices,
      onAction: onOpenRooms,
    );
  }
}

/// Scope detail stays available without putting the room directory before the
/// device list. A selected room needs only its current state and local address.
class _NetworkScopesSummary extends StatefulWidget {
  const _NetworkScopesSummary({
    required this.scopes,
    required this.selectedId,
    this.onOpenRoom,
  });

  final List<NetworkScopeSnapshot> scopes;
  final String? selectedId;
  final ValueChanged<String>? onOpenRoom;

  @override
  State<_NetworkScopesSummary> createState() => _NetworkScopesSummaryState();
}

class _NetworkScopesSummaryState extends State<_NetworkScopesSummary> {
  var _expanded = false;

  @override
  Widget build(BuildContext context) {
    final strings = stringsOf(context);
    final colors = P2WlanColors.of(context);
    final rooms = widget.scopes.where((scope) => !scope.isPrimary).toList();
    if (rooms.isEmpty) return const SizedBox.shrink();
    if (widget.selectedId != null && rooms.length == 1) {
      final scope = rooms.single;
      final text = [
        networkDisplayStateLabel(strings, scope.state),
        if (scope.snapshot?.virtualIp.isNotEmpty == true)
          '${strings.nodesLocalIpPrefix} ${scope.snapshot!.virtualIp}',
      ].join(' · ');
      return Semantics(
        label: networkScopeLabel(strings, scope),
        child: _ScopeHoverRow(
          rowKey: Key('nodes-network-scope-${scope.id}'),
          onTap: widget.onOpenRoom == null
              ? null
              : () => widget.onOpenRoom!(scope.roomId!),
          child: ConstrainedBox(
            constraints: const BoxConstraints(
              minHeight: AppTokens.minTouchTarget,
            ),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              child: Row(
                children: [
                  SizedBox(
                    width: 28,
                    height: 28,
                    child: Center(
                      child: DesktopIcon(
                        'network',
                        size: 18,
                        color: colors.textSecondary,
                      ),
                    ),
                  ),
                  const SizedBox(width: AppTokens.space10),
                  Expanded(
                    child: Text(
                      text,
                      style: TextStyle(
                        fontSize: 12,
                        color: colors.textSecondary,
                        fontFeatures: AppTokens.tabularFontFeatures,
                      ),
                    ),
                  ),
                  if (widget.onOpenRoom != null)
                    DesktopIcon(
                      'chevron-right',
                      size: 16,
                      color: colors.textMuted,
                    ),
                ],
              ),
            ),
          ),
        ),
      );
    }

    final attention = rooms.where(networkScopeNeedsAttention).length;
    int count(NetworkDisplayState state) =>
        rooms.where((scope) => scope.state == state).length;
    final running = count(NetworkDisplayState.running);
    final starting = count(NetworkDisplayState.starting);
    final stopping = count(NetworkDisplayState.stopping);
    final stopped = count(NetworkDisplayState.stopped);
    final summary = [
      strings.nodesRoomsCount(rooms.length),
      if (attention > 0) strings.nodesAttentionCount(attention),
      if (running > 0) strings.nodesRunningCount(running),
      if (starting > 0) strings.nodesConnectingCount(starting),
      if (stopping > 0) strings.nodesDisconnectingCount(stopping),
      if (stopped > 0) strings.nodesDisconnectedCount(stopped),
    ].join(' · ');
    return Column(
      key: const Key('nodes-scopes-summary'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.only(left: 14, right: 6),
          child: LayoutBuilder(
            builder: (context, constraints) {
              final label = Text(
                summary,
                style: TextStyle(
                  fontSize: 12,
                  fontFeatures: AppTokens.tabularFontFeatures,
                  color: attention > 0
                      ? colors.warningText
                      : colors.textSecondary,
                ),
              );
              final action = MergeSemantics(
                child: Semantics(
                  expanded: _expanded,
                  child: TextButton.icon(
                    key: const Key('nodes-scopes-toggle'),
                    onPressed: () => setState(() => _expanded = !_expanded),
                    icon: Icon(
                      _expanded
                          ? Icons.expand_less_rounded
                          : Icons.expand_more_rounded,
                      size: 18,
                    ),
                    label: Text(strings.nodesNetworkDetails),
                    iconAlignment: IconAlignment.end,
                  ),
                ),
              );
              if (constraints.maxWidth < 300 ||
                  MediaQuery.textScalerOf(context).scale(14) > 18) {
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [label, action],
                );
              }
              return Row(
                children: [
                  Expanded(child: label),
                  action,
                ],
              );
            },
          ),
        ),
        if (_expanded)
          for (final scope in rooms)
            _RoomNodeScopeSummary(scope: scope, onOpenRoom: widget.onOpenRoom),
      ],
    );
  }
}

class _RoomNodeScopeSummary extends StatelessWidget {
  const _RoomNodeScopeSummary({required this.scope, this.onOpenRoom});
  final NetworkScopeSnapshot scope;
  final ValueChanged<String>? onOpenRoom;
  @override
  Widget build(BuildContext context) {
    final strings = stringsOf(context);
    final colors = P2WlanColors.of(context);
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: _ScopeHoverRow(
        rowKey: Key('nodes-network-scope-${scope.id}'),
        onTap: onOpenRoom == null ? null : () => onOpenRoom!(scope.roomId!),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              SizedBox(
                width: 28,
                height: 28,
                child: Center(
                  child: DesktopIcon(
                    'nav-networks',
                    size: 19,
                    color: colors.textSecondary,
                  ),
                ),
              ),
              const SizedBox(width: AppTokens.space10),
              Expanded(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      networkScopeLabel(strings, scope),
                      style: const TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      [
                        networkDisplayStateLabel(strings, scope.state),
                        if (scope.snapshot?.virtualIp.isNotEmpty == true)
                          '${strings.thisDeviceTitle}: ${scope.snapshot!.virtualIp}',
                      ].join(' · '),
                      style: const TextStyle(
                        fontSize: 12,
                        height: 1.35,
                        fontFeatures: AppTokens.tabularFontFeatures,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: AppTokens.space8),
              DesktopIcon('chevron-right', size: 16, color: colors.textMuted),
            ],
          ),
        ),
      ),
    );
  }
}

/// Rounded, reversibly fading tap row shared by device scope summaries.
class _ScopeHoverRow extends StatefulWidget {
  const _ScopeHoverRow({this.rowKey, required this.child, this.onTap});

  final Key? rowKey;
  final Widget child;
  final VoidCallback? onTap;

  @override
  State<_ScopeHoverRow> createState() => _ScopeHoverRowState();
}

class _ScopeHoverRowState extends State<_ScopeHoverRow> {
  var _hovered = false;
  var _focused = false;

  @override
  Widget build(BuildContext context) {
    final colors = P2WlanColors.of(context);
    final radius = BorderRadius.circular(8);
    final active = widget.onTap != null;
    return MouseRegion(
      onEnter: (_) {
        if (active && !_hovered) setState(() => _hovered = true);
      },
      onExit: (_) {
        if (_hovered) setState(() => _hovered = false);
      },
      child: AnimatedContainer(
        duration: _aRowDurationOf(context),
        curve: AppMotion.curve,
        decoration: BoxDecoration(
          color: _hovered || _focused
              ? _aRowWashOf(context, colors)
              : _aRowWashOf(context, colors).withValues(alpha: 0),
          borderRadius: radius,
          border: Border.all(
            color: _focused && active ? colors.focus : Colors.transparent,
            width: 1.5,
          ),
        ),
        child: Material(
          type: MaterialType.transparency,
          child: InkWell(
            key: widget.rowKey,
            onTap: widget.onTap,
            onFocusChange: (value) {
              if (value != _focused) setState(() => _focused = value);
            },
            borderRadius: radius,
            hoverColor: Colors.transparent,
            focusColor: Colors.transparent,
            highlightColor: Colors.transparent,
            splashFactory: NoSplash.splashFactory,
            mouseCursor: active
                ? SystemMouseCursors.click
                : SystemMouseCursors.basic,
            child: widget.child,
          ),
        ),
      ),
    );
  }
}
