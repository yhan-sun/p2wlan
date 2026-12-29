part of '../nodes_page.dart';

/// One continuous device list. The recommended sort already structures the
/// set (attention → direct → relay → probing → offline), so no group headers
/// or per-group badges are needed on the first level.
class _PeerList extends StatelessWidget {
  const _PeerList({
    required this.peers,
    required this.showScope,
    required this.compact,
    required this.onTap,
    this.onWake,
  });

  final List<NetworkPeerSnapshot> peers;
  final bool showScope;
  final bool compact;
  final ValueChanged<NetworkPeerSnapshot> onTap;
  final ValueChanged<NetworkPeerSnapshot>? onWake;

  @override
  Widget build(BuildContext context) {
    final strings = stringsOf(context);
    return SizedBox(
      width: double.infinity,
      child: Column(
        children: [
          for (var index = 0; index < peers.length; index++) ...[
            if (index > 0) const Divider(height: 1, indent: 56, endIndent: 14),
            _PeerListRow(
              peer: peers[index].peer,
              scopeIdentity: peers[index].isPrimary
                  ? null
                  : peers[index].identity,
              scopeLabel: showScope
                  ? (peers[index].roomName ?? strings.homeCurrentNetwork)
                  : null,
              current: peers[index].current,
              speedBytesPerSecond: peers[index].transferBytesPerSecond,
              strings: strings,
              compact: compact,
              onTap: (_) => onTap(peers[index]),
              onWake: onWake == null ? null : () => onWake!(peers[index]),
            ),
          ],
        ],
      ),
    );
  }
}

class _PeerListRow extends StatefulWidget {
  const _PeerListRow({
    required this.peer,
    required this.speedBytesPerSecond,
    required this.strings,
    required this.compact,
    required this.onTap,
    this.scopeIdentity,
    this.scopeLabel,
    this.current = true,
    this.onWake,
  });

  final String? scopeIdentity;
  final String? scopeLabel;
  final bool current;
  final PeerSnapshot peer;
  final int? speedBytesPerSecond;
  final AppStrings strings;
  final bool compact;
  final ValueChanged<PeerSnapshot> onTap;
  final VoidCallback? onWake;

  @override
  State<_PeerListRow> createState() => _PeerListRowState();
}

class _PeerListRowState extends State<_PeerListRow> {
  final FocusNode _rowFocusNode = FocusNode(debugLabel: 'Peer list row');
  var _hovered = false;
  var _focused = false;

  @override
  void initState() {
    super.initState();
    FocusManager.instance.addListener(_syncPrimaryFocus);
    _rowFocusNode.addListener(_syncPrimaryFocus);
  }

  @override
  void dispose() {
    FocusManager.instance.removeListener(_syncPrimaryFocus);
    _rowFocusNode.removeListener(_syncPrimaryFocus);
    _rowFocusNode.dispose();
    super.dispose();
  }

  /// Nested wake buttons paint their own focus ring; the row border must not
  /// remain highlighted while that child owns primary focus.
  void _syncPrimaryFocus() {
    final focused = _rowFocusNode.hasPrimaryFocus;
    if (focused != _focused && mounted) setState(() => _focused = focused);
  }

  @override
  Widget build(BuildContext context) {
    final colors = P2WlanColors.of(context);
    final radius = BorderRadius.circular(8);
    return MouseRegion(
      onEnter: (_) {
        if (!_hovered) setState(() => _hovered = true);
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
            color: _focused ? colors.focus : Colors.transparent,
            width: 1.5,
          ),
        ),
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            key: Key('node-row-${widget.scopeIdentity ?? widget.peer.nodeId}'),
            focusNode: _rowFocusNode,
            onTap: () => widget.onTap(widget.peer),
            onFocusChange: (_) => _syncPrimaryFocus(),
            borderRadius: radius,
            hoverColor: Colors.transparent,
            focusColor: Colors.transparent,
            highlightColor: Colors.transparent,
            splashFactory: NoSplash.splashFactory,
            child: Padding(
              padding: EdgeInsets.symmetric(
                horizontal: 14,
                vertical: widget.compact ? 10 : 8,
              ),
              child: Row(
                children: [
                  Expanded(
                    child: _RowContent(
                      peer: widget.peer,
                      speedBytesPerSecond: widget.speedBytesPerSecond,
                      strings: widget.strings,
                      pathKey: Key(
                        'node-path-${widget.scopeIdentity ?? widget.peer.nodeId}',
                      ),
                      compact: widget.compact,
                      scopeLabel: widget.scopeLabel,
                      current: widget.current,
                    ),
                  ),
                  if (widget.onWake != null)
                    IconButton(
                      tooltip: WakeStrings.forLanguage(
                        widget.strings.appLanguage,
                      ).title,
                      icon: DesktopIcon(
                        'power',
                        size: 18,
                        color: P2WlanColors.of(context).textSecondary,
                      ),
                      onPressed: widget.onWake,
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// First level: status, name/IP, speed, latency, connection path, and a quiet
/// affordance for opening details. The identity uses two short lines so the
/// device name keeps its full width instead of competing with the IP address.
/// Available live metrics align with the list header. Offline and stale rows
/// keep their connection state without presenting historical traffic as live.
class _RowContent extends StatelessWidget {
  const _RowContent({
    required this.peer,
    required this.speedBytesPerSecond,
    required this.strings,
    required this.pathKey,
    required this.compact,
    this.scopeLabel,
    this.current = true,
  });

  final String? scopeLabel;
  final bool current;
  final PeerSnapshot peer;
  final int? speedBytesPerSecond;
  final AppStrings strings;
  final Key pathKey;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    if (compact) {
      return _CompactRowContent(
        peer: peer,
        speedBytesPerSecond: speedBytesPerSecond,
        strings: strings,
        pathKey: pathKey,
        scopeLabel: scopeLabel,
        current: current,
      );
    }
    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        _PeerLeading(peer: peer, current: current),
        const SizedBox(width: AppTokens.space10),
        Expanded(
          child: _PeerPrimaryText(
            peer: peer,
            strings: strings,
            scopeLabel: scopeLabel,
          ),
        ),
        const SizedBox(width: AppTokens.space10),
        SizedBox(
          width: 238,
          child: Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              _PeerMetricText(
                value: current && peer.online && speedBytesPerSecond != null
                    ? formatTransferRate(speedBytesPerSecond)
                    : '',
                width: 72,
                color: theme.colorScheme.onSurfaceVariant,
                animate: true,
              ),
              const SizedBox(width: 8),
              _PeerMetricText(
                value: current && peer.online && peer.latencyMs != null
                    ? formatLatency(peer.latencyMs)
                    : '',
                width: 48,
                color: theme.colorScheme.onSurfaceVariant,
                animate: true,
              ),
              const SizedBox(width: 8),
              SizedBox(
                width: 96,
                child: Align(
                  alignment: AlignmentDirectional.centerEnd,
                  child: PeerPathIndicator.fromPeer(
                    key: pathKey,
                    peer: peer,
                    current: current,
                    compact: true,
                  ),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(width: AppTokens.space6),
        DesktopIcon(
          'chevron-right',
          size: 18,
          color: theme.colorScheme.onSurfaceVariant,
        ),
      ],
    );
  }
}

/// Phone rows give identity the full width, with labeled live metrics below.
class _CompactRowContent extends StatelessWidget {
  const _CompactRowContent({
    required this.peer,
    required this.speedBytesPerSecond,
    required this.strings,
    required this.pathKey,
    this.scopeLabel,
    this.current = true,
  });

  final String? scopeLabel;
  final bool current;
  final PeerSnapshot peer;
  final int? speedBytesPerSecond;
  final AppStrings strings;
  final Key pathKey;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    Widget metric(String value, String kind) => LiveReading(
      key: ValueKey(kind),
      identity: value,
      child: Text(
        value,
        style: TextStyle(
          fontSize: 12,
          color: theme.colorScheme.onSurfaceVariant,
          fontFeatures: AppTokens.tabularFontFeatures,
        ),
      ),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            _PeerLeading(peer: peer, current: current),
            const SizedBox(width: AppTokens.space8),
            Expanded(
              child: _PeerPrimaryText(
                peer: peer,
                strings: strings,
                scopeLabel: scopeLabel,
                compact: true,
              ),
            ),
            const SizedBox(width: AppTokens.space4),
            DesktopIcon(
              'chevron-right',
              size: 16,
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ],
        ),
        const SizedBox(height: 6),
        Padding(
          padding: const EdgeInsets.only(left: 40),
          child: Wrap(
            spacing: 12,
            runSpacing: 4,
            children: [
              PeerPathIndicator.fromPeer(
                key: pathKey,
                peer: peer,
                current: current,
                compact: true,
              ),
              if (current && peer.online && peer.latencyMs != null)
                metric('RTT ${formatLatency(peer.latencyMs)}', 'rtt'),
              if (current && peer.online && speedBytesPerSecond != null)
                metric(formatTransferRate(speedBytesPerSecond), 'rate'),
            ],
          ),
        ),
      ],
    );
  }
}

class _PeerMetricText extends StatelessWidget {
  const _PeerMetricText({
    required this.value,
    required this.width,
    required this.color,
    this.animate = false,
  });

  final String value;
  final double width;
  final Color color;
  final bool animate;

  @override
  Widget build(BuildContext context) {
    final text = Text(
      value,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      textAlign: TextAlign.end,
      style: TextStyle(
        color: color,
        fontSize: 12,
        fontWeight: FontWeight.w600,
        height: 1.2,
        fontFeatures: AppTokens.tabularFontFeatures,
      ),
    );
    return SizedBox(
      width: width,
      child: animate && value.isNotEmpty
          ? LiveReading(identity: value, child: text)
          : text,
    );
  }
}

class _PeerLeading extends StatelessWidget {
  const _PeerLeading({required this.peer, this.current = true});

  final bool current;

  final PeerSnapshot peer;

  @override
  Widget build(BuildContext context) {
    final colors = P2WlanColors.of(context);
    final theme = Theme.of(context);
    final statusColor = peerPathColor(
      colors,
      peerPathKind(peer, current: current),
    );
    return ExcludeSemantics(
      child: SizedBox(
        width: 32,
        height: 32,
        child: Stack(
          clipBehavior: Clip.none,
          children: [
            DecoratedBox(
              decoration: BoxDecoration(
                color: colors.selectedSurface,
                borderRadius: BorderRadius.circular(AppTokens.radiusSm),
              ),
              child: SizedBox.expand(
                child: Icon(
                  key: Key('node-device-icon-${peer.nodeId}'),
                  peerDeviceIcon(peer),
                  size: 17,
                  color: theme.colorScheme.primary,
                ),
              ),
            ),
            Positioned(
              right: -1,
              bottom: -1,
              child: Container(
                width: 9,
                height: 9,
                decoration: BoxDecoration(
                  color: statusColor,
                  shape: BoxShape.circle,
                  border: Border.all(color: colors.surface, width: 1.5),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _PeerPrimaryText extends StatelessWidget {
  const _PeerPrimaryText({
    required this.peer,
    required this.strings,
    this.scopeLabel,
    this.compact = false,
  });

  final String? scopeLabel;
  final bool compact;

  final PeerSnapshot peer;
  final AppStrings strings;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final error = peer.lastError?.trim();
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Flexible(
              child: Text(
                dash(peer.displayName),
                maxLines: compact ? 2 : 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w700,
                  color: theme.colorScheme.onSurface,
                ),
              ),
            ),
            if (error != null && error.isNotEmpty) ...[
              const SizedBox(width: AppTokens.space6),
              Tooltip(
                message: error,
                child: Icon(
                  Icons.warning_amber_rounded,
                  size: 15,
                  color: P2WlanColors.of(context).probing,
                ),
              ),
            ],
          ],
        ),
        const SizedBox(height: 2),
        Text(
          dash(peer.virtualIp),
          style: TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.w400,
            color: theme.colorScheme.onSurfaceVariant,
            fontFeatures: AppTokens.tabularFontFeatures,
            height: 1.3,
          ),
        ),
        if (scopeLabel != null)
          Text(
            scopeLabel!,
            style: TextStyle(
              fontSize: 12,
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
      ],
    );
  }
}

/// Distinct empty states: no devices in the network, no search results, or no
/// filter results — never a single generic "no peers" message.
class _NodesEmptyState extends StatelessWidget {
  const _NodesEmptyState({
    required this.icon,
    required this.title,
    required this.body,
    this.actionLabel,
    this.onAction,
    this.compact = false,
  });

  final IconData icon;
  final String title;
  final String body;
  final String? actionLabel;
  final VoidCallback? onAction;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = P2WlanColors.of(context);
    if (compact) {
      final action = actionLabel != null && onAction != null
          ? TextButton.icon(
              onPressed: onAction,
              style: TextButton.styleFrom(
                foregroundColor: theme.colorScheme.primary,
                minimumSize: const Size(0, 32),
                padding: EdgeInsets.zero,
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                visualDensity: VisualDensity.compact,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(9),
                ),
              ),
              icon: DesktopIcon(
                'chevron-right',
                size: 15,
                color: theme.colorScheme.primary,
              ),
              label: Text(
                actionLabel!,
                style: const TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w500,
                ),
              ),
            )
          : null;
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 50),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            DesktopIcon('nav-devices', size: 35, color: colors.textPrimary),
            const SizedBox(height: 10),
            Text(
              title,
              textAlign: TextAlign.center,
              style: TextStyle(
                color: colors.textPrimary,
                fontSize: 16,
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 10),
            Text(
              body,
              textAlign: TextAlign.center,
              style: TextStyle(
                color: colors.textMuted,
                fontSize: 13,
                height: 1.4,
              ),
            ),
            if (action != null) ...[const SizedBox(height: 9), action],
          ],
        ),
      );
    }
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 16, 20, 24),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 40,
            height: 40,
            decoration: BoxDecoration(
              color: colors.surfaceMuted,
              borderRadius: BorderRadius.circular(AppTokens.radiusMd),
            ),
            child: Icon(
              icon,
              size: 22,
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(width: AppTokens.space12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  title,
                  style: TextStyle(
                    color: theme.colorScheme.onSurface,
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: AppTokens.space4),
                Text(
                  body,
                  style: TextStyle(
                    color: theme.colorScheme.onSurfaceVariant,
                    fontSize: 13,
                    height: 1.4,
                  ),
                ),
                if (actionLabel != null && onAction != null) ...[
                  const SizedBox(height: AppTokens.space12),
                  TextButton.icon(
                    onPressed: onAction,
                    style: TextButton.styleFrom(
                      foregroundColor: theme.colorScheme.primary,
                      padding: const EdgeInsets.symmetric(
                        horizontal: AppTokens.space8,
                      ),
                    ),
                    icon: Icon(
                      actionLabel == stringsOf(context).clearSearch ||
                              actionLabel == stringsOf(context).clearFilter
                          ? Icons.clear_rounded
                          : Icons.group_add_outlined,
                      size: 16,
                    ),
                    label: Text(actionLabel!),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}
