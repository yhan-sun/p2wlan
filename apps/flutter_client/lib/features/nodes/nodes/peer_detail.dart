part of '../nodes_page.dart';

const _aRowHoverDuration = Duration(milliseconds: 130);

Duration _aRowDurationOf(BuildContext context) =>
    MediaQuery.disableAnimationsOf(context)
    ? Duration.zero
    : _aRowHoverDuration;

Color _aRowWashOf(BuildContext context, P2WlanColors colors) =>
    Color.alphaBlend(
      colors.focus.withValues(
        alpha: Theme.of(context).brightness == Brightness.dark ? 0.10 : 0.045,
      ),
      colors.surfaceElevated,
    );

class _DetailLine extends StatelessWidget {
  const _DetailLine({
    required this.label,
    required this.value,
    this.onCopy,
    this.copyKey,
    this.animate = false,
    this.dense = false,
  });

  final String label;
  final String value;
  final VoidCallback? onCopy;
  final Key? copyKey;
  final bool animate;
  final bool dense;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return LayoutBuilder(
      builder: (context, constraints) {
        final labelText = Text(
          label,
          style: TextStyle(
            fontSize: 13,
            fontWeight: FontWeight.w400,
            color: theme.colorScheme.onSurfaceVariant,
          ),
        );
        final reading = SelectableText(
          value,
          style: TextStyle(
            fontSize: 13,
            color: theme.colorScheme.onSurface,
            fontFeatures: AppTokens.tabularFontFeatures,
          ),
        );
        final valueText = animate
            ? LiveReading(identity: value, child: reading)
            : reading;
        final stacked =
            constraints.maxWidth < 220 ||
            MediaQuery.textScalerOf(context).scale(12) > 16;
        if (onCopy != null) {
          final strings = stringsOf(context);
          final copyButton = IconButton(
            key: copyKey,
            tooltip: strings.copyLabeled(label),
            onPressed: onCopy,
            padding: EdgeInsets.zero,
            constraints: const BoxConstraints.tightFor(width: 32, height: 32),
            visualDensity: VisualDensity.compact,
            style: IconButton.styleFrom(
              minimumSize: const Size(32, 32),
              padding: EdgeInsets.zero,
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
            icon: DesktopIcon(
              'copy',
              size: 15,
              color: theme.colorScheme.onSurfaceVariant,
            ),
          );
          if (stacked) {
            return Padding(
              padding: EdgeInsets.symmetric(vertical: dense ? 3 : 5),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(child: labelText),
                      copyButton,
                    ],
                  ),
                  const SizedBox(height: 2),
                  valueText,
                ],
              ),
            );
          }
          return ConstrainedBox(
            constraints: BoxConstraints(minHeight: dense ? 32 : 38),
            child: Row(
              children: [
                Flexible(flex: 2, child: labelText),
                const SizedBox(width: AppTokens.space12),
                Expanded(
                  flex: 3,
                  child: Align(
                    alignment: AlignmentDirectional.centerEnd,
                    child: valueText,
                  ),
                ),
                copyButton,
              ],
            ),
          );
        }
        if (stacked) {
          return Padding(
            padding: EdgeInsets.symmetric(vertical: dense ? 3 : 5),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [labelText, const SizedBox(height: 3), valueText],
            ),
          );
        }
        return ConstrainedBox(
          constraints: BoxConstraints(minHeight: dense ? 34 : 38),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Flexible(flex: 2, child: labelText),
              const SizedBox(width: AppTokens.space12),
              Expanded(
                flex: 3,
                child: Align(
                  alignment: AlignmentDirectional.centerEnd,
                  child: valueText,
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

/// The two pieces of information needed to judge a connection stay together
/// near the top of the detail surface. The first level remains quiet; opening
/// a device is what reveals its path and verified latency.
class _ConnectionSummary extends StatelessWidget {
  const _ConnectionSummary({
    required this.peer,
    required this.strings,
    required this.current,
    this.onSpeedTest,
    this.inspector = false,
  });

  final PeerSnapshot peer;
  final AppStrings strings;
  final bool current;
  final Future<void> Function(PeerSnapshot)? onSpeedTest;
  final bool inspector;

  @override
  Widget build(BuildContext context) {
    final colors = P2WlanColors.of(context);
    final pathColor = current
        ? _rowStatusColor(context, peer)
        : colors.warningText;
    return LayoutBuilder(
      builder: (context, constraints) {
        final metrics = [
          _DetailMetric(
            icon: Icons.route_outlined,
            label: strings.connectionType,
            value: current ? _connectionLabel(strings, peer) : strings.stale,
            valueColor: pathColor,
          ),
          _DetailMetric(
            icon: Icons.speed_rounded,
            label: strings.latency,
            value: formatLatency(current ? peer.latencyMs : null),
            animate: current && peer.online && peer.latencyMs != null,
          ),
        ];
        final latest = current ? peer.latestRttMs : null;
        final jitter = current ? peer.jitterMs : null;
        final stack =
            !inspector &&
            (constraints.maxWidth < 330 ||
                MediaQuery.textScalerOf(context).scale(12) > 16);
        return Container(
          key: const Key('peer-detail-connection-summary'),
          width: double.infinity,
          padding: inspector
              ? const EdgeInsets.symmetric(vertical: 2)
              : const EdgeInsets.all(AppTokens.space14),
          decoration: inspector
              ? null
              : BoxDecoration(
                  color: colors.surfaceMuted,
                  borderRadius: BorderRadius.circular(AppTokens.radiusSm),
                ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (stack)
                Column(
                  children: [
                    metrics[0],
                    Padding(
                      padding: const EdgeInsets.symmetric(
                        vertical: AppTokens.space12,
                      ),
                      child: Divider(height: 1, color: colors.divider),
                    ),
                    metrics[1],
                  ],
                )
              else
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(child: metrics[0]),
                    Container(
                      width: 1,
                      height: inspector ? 34 : 48,
                      margin: EdgeInsets.symmetric(
                        horizontal: inspector ? 10 : AppTokens.space14,
                      ),
                      color: colors.divider,
                    ),
                    Expanded(child: metrics[1]),
                  ],
                ),
              if (latest != null || jitter != null || onSpeedTest != null) ...[
                SizedBox(height: inspector ? 4 : AppTokens.space8),
                Wrap(
                  crossAxisAlignment: WrapCrossAlignment.center,
                  spacing: AppTokens.space14,
                  runSpacing: AppTokens.space4,
                  children: [
                    if (onSpeedTest != null)
                      TextButton.icon(
                        key: Key('node-detail-speedtest-${peer.nodeId}'),
                        onPressed: () => onSpeedTest!(peer),
                        icon: const Icon(Icons.speed_rounded, size: 17),
                        label: Text(strings.speedTest),
                      ),
                    if (latest != null)
                      Text(
                        '${strings.homeLatestRtt}: ${formatLatency(latest)}',
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                    if (jitter != null)
                      Text(
                        '${strings.homeJitter}: ${formatLatency(jitter)}',
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                  ],
                ),
              ],
            ],
          ),
        );
      },
    );
  }
}

class _DetailMetric extends StatelessWidget {
  const _DetailMetric({
    required this.icon,
    required this.label,
    required this.value,
    this.valueColor,
    this.animate = false,
  });

  final IconData icon;
  final String label;
  final String value;
  final Color? valueColor;
  final bool animate;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final reading = Text(
      value,
      maxLines: 2,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(
        color: valueColor ?? theme.colorScheme.onSurface,
        fontSize: 15,
        fontWeight: FontWeight.w700,
        height: 1.15,
        fontFeatures: AppTokens.tabularFontFeatures,
      ),
    );
    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        Icon(
          icon,
          size: 18,
          color: valueColor ?? theme.colorScheme.onSurfaceVariant,
        ),
        const SizedBox(width: AppTokens.space10),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                label,
                style: TextStyle(
                  color: theme.colorScheme.onSurfaceVariant,
                  fontSize: 11,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: AppTokens.space4),
              if (animate)
                LiveReading(identity: value, child: reading)
              else
                reading,
            ],
          ),
        ),
      ],
    );
  }
}

/// Shared device detail content used by the expanded detail pane, the medium
/// dialog, and the compact full-screen detail. Common information first
/// (connection, network), technical metadata behind the Advanced disclosure.
class _PeerDetailsContent extends StatelessWidget {
  const _PeerDetailsContent({
    required this.peer,
    required this.strings,
    this.current = true,
    this.trafficCounters,
    this.transferBytesPerSecond,
    this.serviceUptimeMs,
    this.networkId,
    this.copiedKey,
    this.busy = false,
    this.onCopy,
    this.onEdit,
    this.onDelete,
    this.onSpeedTest,
    this.inspector = false,
    this.speedTestInHeader = false,
    this.showDiagnostics = false,
    this.onClose,
  });

  final PeerSnapshot peer;
  final AppStrings strings;
  final bool current;
  final TrafficCounters? trafficCounters;
  final int? transferBytesPerSecond;
  final int? serviceUptimeMs;
  final String? networkId;
  final String? copiedKey;
  final bool busy;
  final Future<void> Function(String value, String key)? onCopy;
  final Future<void> Function(PeerSnapshot peer)? onEdit;
  final Future<bool> Function(PeerSnapshot peer)? onDelete;
  final Future<void> Function(PeerSnapshot peer)? onSpeedTest;
  final bool inspector;
  final bool speedTestInHeader;
  final bool showDiagnostics;
  final VoidCallback? onClose;

  @override
  Widget build(BuildContext context) {
    final error = peer.lastError?.trim();
    final advanced = _AdvancedSection(
      peer: peer,
      strings: strings,
      copiedKey: copiedKey,
      onCopy: onCopy,
      inspector: inspector,
      initiallyExpanded: showDiagnostics,
    );
    final endpointRows = [
      _networkLine(
        strings.endpoint,
        peer.endpoint,
        'endpoint',
        dense: inspector,
      ),
      _networkLine(strings.relay, peer.relayServer, 'relay', dense: inspector),
    ];
    final jitterRow = _DetailLine(
      label: strings.homeJitter,
      value: formatLatency(current ? peer.jitterMs : null),
      animate: current && peer.online && peer.jitterMs != null,
      dense: inspector,
    );
    final lastSeenRow = _DetailLine(
      label: strings.lastSeen,
      value: _formatLastSeen(peer),
      dense: inspector,
    );
    final packetLossRow = _DetailLine(
      label: strings.homePacketLoss,
      value: strings.unavailable,
      dense: inspector,
    );
    final connectedForRow = _DetailLine(
      label: strings.nodesConnectedFor,
      value: formatElapsedTime(
        current && peer.online ? peer.connectedForMs : null,
        strings: strings,
      ),
      dense: inspector,
    );
    final natRow = _DetailLine(
      label: strings.natType,
      value: !current || peer.natType.trim().toLowerCase() == 'unknown'
          ? '—'
          : dash(peer.natType),
      dense: inspector,
    );
    final networkSection = _DetailSection(
      key: const Key('peer-detail-network-card'),
      icon: Icons.lan_outlined,
      title: strings.sectionNetwork,
      inspector: inspector,
      rows: inspector
          ? [lastSeenRow, jitterRow, packetLossRow]
          : [
              lastSeenRow,
              jitterRow,
              packetLossRow,
              connectedForRow,
              natRow,
              ...endpointRows,
            ],
    );
    final endpointExtras = inspector
        ? Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [connectedForRow, natRow, ...endpointRows],
            ),
          )
        : const SizedBox.shrink();
    final speedAction =
        inspector &&
            !speedTestInHeader &&
            current &&
            onSpeedTest != null &&
            _canRunSpeedTest(peer)
        ? Padding(
            padding: const EdgeInsets.only(top: 14),
            child: SizedBox(
              width: double.infinity,
              child: FilledButton.icon(
                key: Key('node-detail-speedtest-${peer.nodeId}'),
                onPressed: () => onSpeedTest!(peer),
                style: FilledButton.styleFrom(
                  minimumSize: const Size(0, 42),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(10),
                  ),
                ),
                icon: DesktopIcon(
                  'speed-test',
                  size: 18,
                  color: Theme.of(context).colorScheme.onPrimary,
                ),
                label: Text(strings.startSpeedTest),
              ),
            ),
          )
        : const SizedBox.shrink();
    final actions =
        onEdit != null ||
            onDelete != null ||
            (current && onSpeedTest != null && !_canRunSpeedTest(peer))
        ? _DetailActions(
            peer: peer,
            strings: strings,
            busy: busy,
            onEdit: onEdit,
            onDelete: onDelete,
            onSpeedTest: current ? onSpeedTest : null,
            inspector: inspector,
          )
        : null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _DetailHeader(
          peer: peer,
          strings: strings,
          current: current,
          inspector: inspector,
          onCopy: onCopy,
          copied: copiedKey == '${peer.nodeId}:ip',
          onClose: onClose,
        ),
        SizedBox(height: inspector ? 8 : AppTokens.space12),
        _ConnectionSummary(
          peer: peer,
          strings: strings,
          current: current,
          inspector: inspector,
          onSpeedTest:
              current &&
                  !speedTestInHeader &&
                  !inspector &&
                  _canRunSpeedTest(peer)
              ? onSpeedTest
              : null,
        ),
        if (current && error != null && error.isNotEmpty) ...[
          const SizedBox(height: AppTokens.space12),
          _DetailIssueNote(peer: peer, message: error, strings: strings),
        ],
        SizedBox(height: inspector ? 10 : AppTokens.space8),
        if (inspector) ...[
          networkSection,
          speedAction,
          const SizedBox(height: 8),
        ],
        advanced,
        const SizedBox(height: AppTokens.space8),
        _PeerTrafficSection(
          counters: trafficCounters ?? TrafficCounters.fromPeer(peer),
          strings: strings,
          current: current && (trafficCounters != null || peer.online),
          localScope: trafficCounters != null,
          serviceUptimeMs: serviceUptimeMs,
          transferBytesPerSecond: transferBytesPerSecond,
          networkId: networkId,
          peerId: peer.nodeId,
          inspector: inspector,
        ),
        if (!inspector) ...[
          const SizedBox(height: AppTokens.space12),
          networkSection,
        ] else
          endpointExtras,
        if (actions != null) ...[
          const SizedBox(height: AppTokens.space12),
          actions,
        ],
      ],
    );
  }

  Widget _networkLine(
    String label,
    String? rawValue,
    String field, {
    bool dense = false,
  }) {
    final value = rawValue?.trim() ?? '';
    return _DetailLine(
      label: label,
      value: dash(value),
      dense: dense,
      copyKey: Key('node-detail-copy-$field-${peer.nodeId}'),
      onCopy: value.isEmpty || onCopy == null
          ? null
          : () => onCopy!(value, '${peer.nodeId}:$field'),
    );
  }
}

/// Header answers the three first questions: who is it, is it online, how is
/// it connected. No Node ID, no version, no raw state on the first level.
class _DetailHeader extends StatelessWidget {
  const _DetailHeader({
    required this.peer,
    required this.strings,
    required this.current,
    required this.copied,
    this.inspector = false,
    this.onCopy,
    this.onClose,
  });

  final PeerSnapshot peer;
  final AppStrings strings;
  final bool current;
  final bool copied;
  final bool inspector;
  final Future<void> Function(String value, String key)? onCopy;
  final VoidCallback? onClose;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = P2WlanColors.of(context);
    final statusLabel = !current
        ? strings.stale
        : peer.online
        ? strings.online
        : strings.offline;
    final address = peer.virtualIp.trim();
    final copy = onCopy;
    final ipText = Text(
      dash(address),
      style: theme.textTheme.bodyMedium?.copyWith(
        color: colors.textSecondary,
        fontFeatures: AppTokens.tabularFontFeatures,
      ),
    );
    return Padding(
      key: const Key('peer-detail-header'),
      padding: EdgeInsets.symmetric(vertical: inspector ? 2 : AppTokens.space4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (!inspector) ...[
            Padding(
              padding: const EdgeInsets.only(top: AppTokens.space2),
              child: Icon(
                peerDeviceIcon(peer),
                size: 22,
                color: colors.textSecondary,
              ),
            ),
            const SizedBox(width: AppTokens.space12),
          ],
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Wrap(
                  spacing: AppTokens.space10,
                  runSpacing: AppTokens.space4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(
                      dash(peer.displayName),
                      style: theme.textTheme.titleMedium?.copyWith(
                        fontSize: inspector ? 17 : null,
                        fontWeight: FontWeight.w600,
                        height: 1.25,
                      ),
                    ),
                    StatusBadge(
                      label: statusLabel,
                      compact: inspector,
                      tone: !current
                          ? StatusTone.warn
                          : peer.online
                          ? StatusTone.good
                          : StatusTone.neutral,
                    ),
                  ],
                ),
                if (copy != null && address.isNotEmpty)
                  Tooltip(
                    message: copied ? strings.copied : strings.copyVirtualIp,
                    child: TextButton.icon(
                      key: Key('node-detail-copy-ip-${peer.nodeId}'),
                      style: TextButton.styleFrom(
                        padding: const EdgeInsets.symmetric(
                          horizontal: AppTokens.space4,
                        ),
                        minimumSize: Size(
                          0,
                          inspector
                              ? AppTokens.desktopControlHeight
                              : AppTokens.minTouchTarget,
                        ),
                        tapTargetSize: inspector
                            ? MaterialTapTargetSize.shrinkWrap
                            : MaterialTapTargetSize.padded,
                      ),
                      onPressed: () => copy(address, '${peer.nodeId}:ip'),
                      icon: DesktopIcon(
                        copied ? 'status-check' : 'copy',
                        size: 16,
                        color: copied
                            ? colors.successText
                            : colors.textSecondary,
                      ),
                      label: ipText,
                      iconAlignment: IconAlignment.end,
                    ),
                  )
                else
                  ipText,
              ],
            ),
          ),
          if (onClose != null) ...[
            const SizedBox(width: 8),
            IconButton(
              key: const Key('nodes-detail-close'),
              tooltip: strings.close,
              onPressed: onClose,
              padding: EdgeInsets.zero,
              constraints: const BoxConstraints.tightFor(width: 32, height: 32),
              visualDensity: VisualDensity.compact,
              icon: Icon(
                Icons.close_rounded,
                size: 20,
                color: colors.textMuted,
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// Collapsed by default: Node ID, version, state, path decision, and the
/// copy-ping command stay out of the way until explicitly requested.
class _PeerDetailDisclosureMotion extends StatelessWidget {
  const _PeerDetailDisclosureMotion({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final duration = AppMotion.durationOf(context);
    // RenderAnimatedSize with a zero-duration controller can re-dirty itself
    // during layout when the viewport changes. Do not mount a tween when
    // animation is disabled.
    if (duration == Duration.zero) return child;
    return AnimatedSize(
      duration: duration,
      curve: AppMotion.curve,
      alignment: Alignment.topCenter,
      child: child,
    );
  }
}

class _AdvancedSection extends StatefulWidget {
  const _AdvancedSection({
    required this.peer,
    required this.strings,
    this.copiedKey,
    this.onCopy,
    this.inspector = false,
    this.initiallyExpanded = false,
  });

  final PeerSnapshot peer;
  final AppStrings strings;
  final String? copiedKey;
  final Future<void> Function(String value, String key)? onCopy;
  final bool inspector;
  final bool initiallyExpanded;

  @override
  State<_AdvancedSection> createState() => _AdvancedSectionState();
}

class _AdvancedSectionState extends State<_AdvancedSection> {
  late var _expanded = widget.initiallyExpanded;
  var _hovered = false;
  var _focused = false;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = P2WlanColors.of(context);
    final peer = widget.peer;
    final strings = widget.strings;
    return Container(
      width: double.infinity,
      decoration: widget.inspector
          ? null
          : BoxDecoration(
              color: colors.surface,
              borderRadius: BorderRadius.circular(AppTokens.radiusLg),
              border: Border.all(color: colors.border),
            ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(AppTokens.radiusLg),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            MouseRegion(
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
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(
                    color: _focused ? colors.focus : Colors.transparent,
                    width: 1.5,
                  ),
                ),
                child: Material(
                  type: MaterialType.transparency,
                  child: InkWell(
                    key: const Key('nodes-advanced-toggle'),
                    onTap: () => setState(() => _expanded = !_expanded),
                    onFocusChange: (value) {
                      if (value != _focused) setState(() => _focused = value);
                    },
                    borderRadius: BorderRadius.circular(8),
                    hoverColor: Colors.transparent,
                    focusColor: Colors.transparent,
                    highlightColor: Colors.transparent,
                    splashFactory: NoSplash.splashFactory,
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(
                        minHeight: AppTokens.minTouchTarget,
                      ),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: AppTokens.space12,
                          vertical: AppTokens.space8,
                        ),
                        child: Row(
                          children: [
                            DesktopIcon(
                              'sliders',
                              size: 18,
                              color: theme.colorScheme.primary,
                            ),
                            const SizedBox(width: AppTokens.space10),
                            Expanded(
                              child: Text(
                                strings.advancedInfo,
                                style: TextStyle(
                                  fontSize: 13,
                                  fontWeight: FontWeight.w600,
                                  color: theme.colorScheme.onSurface,
                                ),
                              ),
                            ),
                            AnimatedRotation(
                              turns: _expanded ? 0.5 : 0,
                              duration: AppMotion.durationOf(context),
                              curve: AppMotion.curve,
                              child: Icon(
                                Icons.expand_more_rounded,
                                size: 20,
                                color: theme.colorScheme.onSurfaceVariant,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
            _PeerDetailDisclosureMotion(
              child: _expanded
                  ? Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Divider(height: 1, color: colors.divider),
                        Padding(
                          padding: const EdgeInsets.fromLTRB(
                            AppTokens.space14,
                            AppTokens.space10,
                            AppTokens.space14,
                            AppTokens.space12,
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              _DetailLine(
                                label: strings.nodeId,
                                value: peer.nodeId,
                                copyKey: Key(
                                  'node-detail-copy-id-${peer.nodeId}',
                                ),
                                onCopy:
                                    peer.nodeId.trim().isEmpty ||
                                        widget.onCopy == null
                                    ? null
                                    : () => widget.onCopy!(
                                        peer.nodeId,
                                        '${peer.nodeId}:id',
                                      ),
                              ),
                              _DetailLine(
                                label: strings.version,
                                value: dash(peer.appVersion),
                              ),
                              _DetailLine(
                                label: strings.state,
                                value: dash(peer.state),
                              ),
                              if (peer
                                      .currentPathSelection
                                      ?.reason
                                      .isNotEmpty ==
                                  true)
                                _DetailLine(
                                  label: strings.pathDecision,
                                  value: peer.currentPathSelection!.reason,
                                ),
                              if (widget.onCopy != null &&
                                  peer.virtualIp.trim().isNotEmpty) ...[
                                const SizedBox(height: AppTokens.space6),
                                _CopyPingAction(
                                  peer: peer,
                                  strings: strings,
                                  copiedKey: widget.copiedKey,
                                  onCopy: widget.onCopy!,
                                ),
                              ],
                            ],
                          ),
                        ),
                      ],
                    )
                  : const SizedBox(width: double.infinity),
            ),
          ],
        ),
      ),
    );
  }
}

class _CopyPingAction extends StatelessWidget {
  const _CopyPingAction({
    required this.peer,
    required this.strings,
    required this.copiedKey,
    required this.onCopy,
  });

  final PeerSnapshot peer;
  final AppStrings strings;
  final String? copiedKey;
  final Future<void> Function(String value, String key) onCopy;

  @override
  Widget build(BuildContext context) {
    final pingKey = '${peer.nodeId}:ping';
    final copied = copiedKey == pingKey;
    return OutlinedButton.icon(
      onPressed: () => onCopy('ping ${peer.virtualIp}', pingKey),
      style: OutlinedButton.styleFrom(
        minimumSize: const Size(0, AppTokens.minTouchTarget),
      ),
      icon: Icon(
        copied ? Icons.check_circle_outline : Icons.terminal_outlined,
        size: 17,
      ),
      label: Text(strings.copyPingCommand),
    );
  }
}

class _DetailSection extends StatelessWidget {
  const _DetailSection({
    super.key,
    required this.title,
    required this.rows,
    this.icon,
    this.inspector = false,
  });

  final String title;
  final IconData? icon;
  final List<Widget> rows;
  final bool inspector;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = P2WlanColors.of(context);
    return Container(
      width: double.infinity,
      padding: inspector
          ? const EdgeInsets.symmetric(vertical: 4)
          : const EdgeInsets.all(AppTokens.space14),
      decoration: inspector
          ? null
          : BoxDecoration(
              color: colors.surface,
              borderRadius: BorderRadius.circular(AppTokens.radiusLg),
              border: Border.all(color: colors.border),
            ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              if (icon != null && !inspector) ...[
                Icon(icon, size: 18, color: theme.colorScheme.primary),
                const SizedBox(width: AppTokens.space8),
              ],
              Expanded(
                child: Text(
                  title,
                  style: TextStyle(
                    fontSize: inspector ? 16 : 13,
                    fontWeight: FontWeight.w600,
                    color: theme.colorScheme.onSurface,
                  ),
                ),
              ),
            ],
          ),
          SizedBox(height: inspector ? 4 : AppTokens.space8),
          for (var index = 0; index < rows.length; index++) ...[
            if (!inspector && index > 0)
              Divider(height: 1, color: colors.divider),
            rows[index],
          ],
        ],
      ),
    );
  }
}

class _DetailIssueNote extends StatefulWidget {
  const _DetailIssueNote({
    required this.peer,
    required this.message,
    required this.strings,
  });

  final PeerSnapshot peer;
  final String message;
  final AppStrings strings;

  @override
  State<_DetailIssueNote> createState() => _DetailIssueNoteState();
}

class _DetailIssueNoteState extends State<_DetailIssueNote> {
  var _showTechnicalDetails = false;

  @override
  Widget build(BuildContext context) {
    final colors = P2WlanColors.of(context);
    final peer = widget.peer;
    final isOffline = _peerIsOffline(peer);
    final isConnecting =
        peer.online && (peer.path == 'probing' || peer.path == 'direct_trial');
    final title = isOffline
        ? widget.strings.deviceUnavailableTitle
        : isConnecting
        ? widget.strings.connectionInProgressTitle
        : widget.strings.connectionNeedsAttentionTitle;
    final body = isOffline
        ? widget.strings.deviceUnavailableBody
        : isConnecting
        ? widget.strings.connectionInProgressBody
        : widget.strings.connectionNeedsAttentionBody;
    final surface = isOffline ? colors.neutralSurface : colors.warningSurface;
    final border = isOffline ? colors.neutralBorder : colors.warningBorder;
    final foreground = isOffline ? colors.neutralText : colors.warningText;

    return Container(
      key: const Key('peer-detail-issue-card'),
      width: double.infinity,
      padding: const EdgeInsets.all(AppTokens.space14),
      decoration: BoxDecoration(
        color: surface,
        borderRadius: BorderRadius.circular(AppTokens.radiusLg),
        border: Border.all(color: border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(
                isOffline ? Icons.cloud_off_outlined : Icons.sync_rounded,
                size: 19,
                color: foreground,
              ),
              const SizedBox(width: AppTokens.space10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: TextStyle(
                        color: foreground,
                        fontSize: 13,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: AppTokens.space4),
                    Text(
                      body,
                      style: TextStyle(
                        color: foreground,
                        fontSize: 12,
                        height: 1.4,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: AppTokens.space6),
          TextButton.icon(
            key: const Key('nodes-issue-details-toggle'),
            onPressed: () =>
                setState(() => _showTechnicalDetails = !_showTechnicalDetails),
            style: TextButton.styleFrom(
              foregroundColor: foreground,
              minimumSize: const Size(0, AppTokens.minTouchTarget),
              padding: EdgeInsets.zero,
            ),
            icon: Icon(
              _showTechnicalDetails
                  ? Icons.expand_less_rounded
                  : Icons.code_rounded,
              size: 17,
            ),
            label: Text(
              _showTechnicalDetails
                  ? widget.strings.hideTechnicalDetails
                  : widget.strings.technicalDetails,
            ),
          ),
          _PeerDetailDisclosureMotion(
            child: _showTechnicalDetails
                ? ConsoleSurface(
                    key: const Key('peer-detail-raw-error'),
                    child: SelectableText(
                      redactSensitive(widget.message),
                      style: ConsoleSurface.textStyle(
                        context,
                        fontSize: 11.5,
                        height: 1.45,
                      ),
                    ),
                  )
                : const SizedBox(width: double.infinity),
          ),
        ],
      ),
    );
  }
}

/// One prominent action (speed test when usable); everything else is a quiet
/// secondary action. Remove keeps its danger semantics.
class _DetailActions extends StatelessWidget {
  const _DetailActions({
    required this.peer,
    required this.strings,
    this.busy = false,
    this.onEdit,
    this.onDelete,
    this.onSpeedTest,
    this.inspector = false,
  });

  final PeerSnapshot peer;
  final AppStrings strings;
  final bool busy;
  final Future<void> Function(PeerSnapshot peer)? onEdit;
  final Future<bool> Function(PeerSnapshot peer)? onDelete;
  final Future<void> Function(PeerSnapshot peer)? onSpeedTest;
  final bool inspector;

  @override
  Widget build(BuildContext context) {
    if (onEdit == null && onDelete == null && onSpeedTest == null) {
      return const SizedBox.shrink();
    }
    final theme = Theme.of(context);
    final colors = P2WlanColors.of(context);
    return Container(
      key: const Key('peer-detail-actions'),
      width: double.infinity,
      padding: inspector
          ? const EdgeInsets.symmetric(vertical: AppTokens.space12)
          : const EdgeInsets.all(AppTokens.space14),
      decoration: inspector
          ? null
          : BoxDecoration(
              color: colors.surface,
              borderRadius: BorderRadius.circular(AppTokens.radiusLg),
              border: Border.all(color: colors.border),
            ),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final buttons = <Widget>[
            if (onEdit != null)
              OutlinedButton.icon(
                onPressed: busy ? null : () => onEdit!(peer),
                icon: DesktopIcon(
                  'pencil',
                  size: 17,
                  color: theme.colorScheme.onSurfaceVariant,
                ),
                label: Text(strings.renameDevice),
              ),
            if (onDelete != null)
              OutlinedButton.icon(
                onPressed: busy ? null : () => onDelete!(peer),
                style: OutlinedButton.styleFrom(
                  foregroundColor: theme.colorScheme.error,
                  side: BorderSide(
                    color: theme.colorScheme.error.withValues(alpha: 0.45),
                  ),
                ),
                icon: const Icon(Icons.delete_outline_rounded, size: 17),
                label: Text(strings.removeDevice),
              ),
          ];
          final narrow =
              constraints.maxWidth < 360 ||
              MediaQuery.textScalerOf(context).scale(13) > 17;
          final speedTestUnavailable =
              !_canRunSpeedTest(peer) && onSpeedTest != null;
          if (buttons.isEmpty && !speedTestUnavailable) {
            return const SizedBox.shrink();
          }
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                strings.sectionActions,
                style: TextStyle(
                  color: theme.colorScheme.onSurface,
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: AppTokens.space10),
              if (buttons.isNotEmpty) ...[
                if (narrow)
                  ...buttons.map(
                    (button) => Padding(
                      padding: const EdgeInsets.only(bottom: AppTokens.space8),
                      child: SizedBox(width: double.infinity, child: button),
                    ),
                  )
                else
                  Wrap(
                    spacing: AppTokens.space8,
                    runSpacing: AppTokens.space8,
                    children: buttons,
                  ),
              ],
              if (speedTestUnavailable) ...[
                if (buttons.isNotEmpty)
                  const SizedBox(height: AppTokens.space8),
                Text(
                  _speedTestUnavailableMessage(strings),
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: colors.textMuted,
                  ),
                ),
              ],
            ],
          );
        },
      ),
    );
  }
}

/// Detail dialog used by medium and wide layouts. Shares the same content as
/// the compact full-screen detail.
class DeviceDetailsDialog extends StatelessWidget {
  const DeviceDetailsDialog({
    super.key,
    this.peer,
    this.content,
    this.contextHeader,
    required this.strings,
    this.statusStore,
    this.networkId,
    this.current,
    this.trafficCounters,
    this.serviceUptimeMs,
    this.transferBytesPerSecond,
    this.copiedKey,
    this.busyPeerId,
    this.onCopy,
    this.onEdit,
    this.onDelete,
    this.onSpeedTest,
    this.fullScreen = false,
    this.desktopInspector = false,
    this.onCloseInspector,
    this.showDiagnostics = false,
  }) : assert(peer != null || content != null);

  final PeerSnapshot? peer;
  final bool fullScreen;
  final bool desktopInspector;
  final VoidCallback? onCloseInspector;
  final bool showDiagnostics;
  final Widget? content;
  final Widget? contextHeader;
  final AppStrings strings;
  final StatusStore? statusStore;
  final String? networkId;
  final bool? current;

  /// Local-device counters from its own network scope; peer counters default
  /// to TrafficCounters.fromPeer and never borrow another scope's statistics.
  final TrafficCounters? trafficCounters;
  final int? serviceUptimeMs;
  final int? transferBytesPerSecond;
  final String? copiedKey;
  final String? busyPeerId;
  final Future<void> Function(String value, String key)? onCopy;
  final Future<void> Function(PeerSnapshot peer)? onEdit;
  final Future<bool> Function(PeerSnapshot peer)? onDelete;
  final Future<void> Function(PeerSnapshot peer)? onSpeedTest;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = P2WlanColors.of(context);
    final size = MediaQuery.sizeOf(context);
    final usableWidth = size.width > 64 ? size.width - 32 : size.width;
    final usableHeight = size.height > 96 ? size.height - 48 : size.height;
    final dialogWidth = usableWidth < 640 ? usableWidth : 640.0;
    final maxDialogHeight = usableHeight < 720 ? usableHeight : 720.0;
    final alignAtEdge = desktopInspector && size.width >= 720;
    final inspectorWidth = size.width >= nodesInspectorMinWidth ? 456.0 : 392.0;

    Widget details(PeerSnapshot currentPeer) => _PeerDetailsContent(
      peer: currentPeer,
      strings: strings,
      current:
          current ??
          _primaryPeerCurrent(
            statusStore,
            currentPeer.nodeId,
            networkId: networkId,
          ),
      trafficCounters: trafficCounters,
      serviceUptimeMs: serviceUptimeMs,
      transferBytesPerSecond:
          transferBytesPerSecond ??
          (current == null
              ? _primaryPeerRate(statusStore, currentPeer.nodeId, networkId)
              : null),
      networkId: networkId,
      copiedKey: copiedKey,
      busy: busyPeerId == currentPeer.nodeId,
      onCopy: onCopy,
      onEdit: onEdit,
      onDelete: onDelete == null
          ? null
          : (selected) async {
              final close = onCloseInspector;
              if (close == null) {
                return _closeDetailOnRemoved(
                  context,
                  () => onDelete!(selected),
                );
              }
              final removed = await onDelete!(selected);
              if (removed && context.mounted) close();
              return removed;
            },
      onSpeedTest: onSpeedTest,
      inspector: desktopInspector,
      speedTestInHeader:
          desktopInspector && !fullScreen && onCloseInspector == null,
      showDiagnostics: showDiagnostics,
      onClose: desktopInspector ? onCloseInspector : null,
    );

    Widget speedShortcut() {
      final initialPeer = peer;
      final startSpeedTest = onSpeedTest;
      if (!desktopInspector ||
          initialPeer == null ||
          startSpeedTest == null ||
          content != null) {
        return const SizedBox.shrink();
      }
      Widget button(BuildContext context) {
        final candidate = statusStore == null
            ? initialPeer
            : _latestPeer(statusStore, initialPeer, networkId: networkId);
        final isCurrent =
            current ??
            _primaryPeerCurrent(
              statusStore,
              candidate.nodeId,
              networkId: networkId,
            );
        if (!isCurrent || !_canRunSpeedTest(candidate)) {
          return const SizedBox.shrink();
        }
        final actionKey = Key('node-detail-speedtest-${candidate.nodeId}');
        final compact =
            size.width < 450 || MediaQuery.textScalerOf(context).scale(14) > 24;
        if (compact) {
          return IconButton.filledTonal(
            key: actionKey,
            tooltip: strings.speedTest,
            onPressed: () => startSpeedTest(candidate),
            icon: DesktopIcon(
              'speed-test',
              size: 18,
              color: Theme.of(context).colorScheme.onSecondaryContainer,
            ),
          );
        }
        return FilledButton.tonalIcon(
          key: actionKey,
          onPressed: () => startSpeedTest(candidate),
          icon: DesktopIcon(
            'speed-test',
            size: 18,
            color: Theme.of(context).colorScheme.onSecondaryContainer,
          ),
          label: Text(strings.speedTest),
        );
      }

      return statusStore == null
          ? Builder(builder: button)
          : AnimatedBuilder(
              animation: statusStore!,
              builder: (context, _) => button(context),
            );
    }

    final scrollContent = SingleChildScrollView(
      primary: onCloseInspector == null ? null : false,
      padding: desktopInspector && onCloseInspector != null
          ? const EdgeInsets.symmetric(horizontal: 22, vertical: 18)
          : const EdgeInsets.all(AppTokens.space20),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (contextHeader != null) ...[
            contextHeader!,
            const SizedBox(height: 12),
          ],
          if (content != null && trafficCounters != null) ...[
            _PeerTrafficSection(
              counters: trafficCounters!,
              strings: strings,
              current: current ?? true,
              localScope: true,
              serviceUptimeMs: serviceUptimeMs,
              transferBytesPerSecond: transferBytesPerSecond,
              networkId: networkId,
            ),
            const SizedBox(height: 12),
          ],
          content ??
              (statusStore == null
                  ? details(peer!)
                  : AnimatedBuilder(
                      animation: statusStore!,
                      builder: (context, _) => details(
                        _latestPeer(statusStore, peer!, networkId: networkId),
                      ),
                    )),
        ],
      ),
    );
    if (fullScreen) {
      return AppStringsScope(
        strings: strings,
        child: Scaffold(
          appBar: AppBar(
            leading: AppBackButton(
              key: const Key('nodes-detail-close'),
              onPressed: () => Navigator.of(context).pop(),
            ),
            title: Text(strings.deviceDetails),
          ),
          body: SafeArea(child: scrollContent),
        ),
      );
    }

    final panelHeader = Padding(
      padding: const EdgeInsets.fromLTRB(20, 12, 10, 12),
      child: Row(
        children: [
          if (!desktopInspector)
            Container(
              width: 34,
              height: 34,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: colors.selectedSurface,
                borderRadius: BorderRadius.circular(AppTokens.radiusSm),
              ),
              child: Icon(
                Icons.devices_rounded,
                size: 18,
                color: theme.colorScheme.primary,
              ),
            ),
          if (!desktopInspector) const SizedBox(width: AppTokens.space10),
          Expanded(
            child: Text(
              strings.deviceDetails,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.titleMedium,
            ),
          ),
          if (desktopInspector) ...[
            speedShortcut(),
            const SizedBox(width: AppTokens.space4),
          ],
          IconButton(
            key: const Key('nodes-detail-close'),
            tooltip: strings.close,
            onPressed: onCloseInspector ?? () => Navigator.of(context).pop(),
            icon: const Icon(Icons.close_rounded, size: 20),
          ),
        ],
      ),
    );
    if (onCloseInspector != null) {
      if (desktopInspector) {
        return AppStringsScope(
          strings: strings,
          child: Material(
            key: const Key('nodes-detail-pane'),
            color: Colors.transparent,
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: colors.surfaceMuted,
                borderRadius: BorderRadius.circular(15),
              ),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(15),
                child: FocusTraversalGroup(child: scrollContent),
              ),
            ),
          ),
        );
      }
      return AppStringsScope(
        strings: strings,
        child: Material(
          key: const Key('nodes-detail-pane'),
          color: colors.surfaceElevated,
          child: DecoratedBox(
            decoration: BoxDecoration(
              border: BorderDirectional(
                start: BorderSide(color: colors.divider),
              ),
            ),
            child: FocusTraversalGroup(
              child: Column(
                children: [
                  panelHeader,
                  Divider(height: 1, color: colors.divider),
                  Expanded(child: scrollContent),
                ],
              ),
            ),
          ),
        ),
      );
    }
    return AppStringsScope(
      strings: strings,
      child: Dialog(
        alignment: alignAtEdge
            ? AlignmentDirectional.centerEnd
            : Alignment.center,
        insetPadding: alignAtEdge
            ? EdgeInsets.zero
            : const EdgeInsets.symmetric(
                horizontal: AppTokens.space16,
                vertical: AppTokens.space24,
              ),
        constraints: alignAtEdge
            ? BoxConstraints.tightFor(width: inspectorWidth)
            : null,
        backgroundColor: Colors.transparent,
        elevation: 0,
        shape: alignAtEdge ? const RoundedRectangleBorder() : null,
        surfaceTintColor: Colors.transparent,
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxWidth: alignAtEdge ? inspectorWidth : dialogWidth,
            maxHeight: alignAtEdge ? size.height : maxDialogHeight,
          ),
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: desktopInspector
                  ? colors.surfaceElevated
                  : colors.surfaceMuted,
              border: alignAtEdge
                  ? BorderDirectional(start: BorderSide(color: colors.border))
                  : Border.all(color: colors.border),
              borderRadius: alignAtEdge
                  ? null
                  : BorderRadius.circular(AppTokens.radiusLg),
            ),
            child: ClipRRect(
              borderRadius: alignAtEdge
                  ? BorderRadius.zero
                  : BorderRadius.circular(AppTokens.radiusLg),
              child: Column(
                mainAxisSize: alignAtEdge ? MainAxisSize.max : MainAxisSize.min,
                children: [
                  panelHeader,
                  Divider(height: 1, color: colors.divider),
                  Flexible(child: scrollContent),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Compact full-screen device detail that behaves like a mobile detail page.
class _MobilePeerDetails extends StatelessWidget {
  const _MobilePeerDetails({
    required this.peer,
    required this.strings,
    this.showDiagnostics = false,
    this.networkId,
    required this.current,
    this.transferBytesPerSecond,
    this.copiedKey,
    this.busyPeerId,
    this.onCopy,
    this.onEdit,
    this.onDelete,
    this.onSpeedTest,
  });

  final PeerSnapshot peer;
  final bool showDiagnostics;
  final AppStrings strings;
  final String? networkId;
  final bool current;
  final int? transferBytesPerSecond;
  final String? copiedKey;
  final String? busyPeerId;
  final Future<void> Function(String value, String key)? onCopy;
  final Future<bool> Function(PeerSnapshot peer)? onDelete;
  final Future<void> Function(PeerSnapshot peer)? onEdit;
  final Future<void> Function(PeerSnapshot peer)? onSpeedTest;

  @override
  Widget build(BuildContext context) {
    final colors = P2WlanColors.of(context);

    Widget details(PeerSnapshot currentPeer) => _PeerDetailsContent(
      peer: currentPeer,
      showDiagnostics: showDiagnostics,
      strings: strings,
      current: current,
      transferBytesPerSecond: transferBytesPerSecond,
      networkId: networkId,
      copiedKey: copiedKey,
      busy: busyPeerId == currentPeer.nodeId,
      onCopy: onCopy,
      onEdit: onEdit,
      onDelete: onDelete == null
          ? null
          : (selected) =>
                _closeDetailOnRemoved(context, () => onDelete!(selected)),
      onSpeedTest: onSpeedTest,
    );

    return AppStringsScope(
      strings: strings,
      child: Scaffold(
        key: const Key('nodes-mobile-detail'),
        backgroundColor: colors.surfaceMuted,
        appBar: AppBar(
          leading: const AppBackButton(key: Key('nodes-mobile-detail-back')),
          title: Text(strings.deviceDetails),
          actions: !kIsWeb && Platform.isWindows
              ? const [SizedBox(width: WindowsWindowControls.width)]
              : null,
          backgroundColor: colors.surface,
          elevation: 0,
          scrolledUnderElevation: 0,
          surfaceTintColor: Colors.transparent,
          bottom: PreferredSize(
            preferredSize: const Size.fromHeight(1),
            child: Divider(height: 1, color: colors.divider),
          ),
        ),
        body: SafeArea(
          top: false,
          child: LayoutBuilder(
            builder: (context, constraints) => SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(
                AppTokens.space16,
                AppTokens.space16,
                AppTokens.space16,
                AppTokens.space32,
              ),
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 620),
                  child: details(peer),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

bool _primaryPeerCurrent(
  StatusStore? store,
  String nodeId, {
  String? networkId,
}) =>
    store == null ||
    ((networkId == null || store.snapshot?.networkId == networkId) &&
        NetworkOverview.read(store).peers.any(
          (item) =>
              item.isPrimary && item.current && item.peer.nodeId == nodeId,
        ));

int? _primaryPeerRate(StatusStore? store, String nodeId, String? networkId) {
  if (store == null ||
      !_primaryPeerCurrent(store, nodeId, networkId: networkId)) {
    return null;
  }
  return store.peerTransferRatesBytesPerSecond[nodeId];
}

PeerSnapshot _latestPeer(
  StatusStore? store,
  PeerSnapshot fallback, {
  String? networkId,
}) {
  if (networkId != null && store?.snapshot?.networkId != networkId) {
    return fallback;
  }
  final peers = store?.snapshot?.peers;
  if (peers == null) return fallback;
  for (final peer in peers) {
    if (peer.nodeId == fallback.nodeId) return peer;
  }
  return fallback;
}

/// Closes the enclosing detail surface (dialog or mobile route) only when the
/// remove operation actually succeeded. Cancelling or a failed deletion keeps
/// the detail open. Returns whether the device was removed.
Future<bool> _closeDetailOnRemoved(
  BuildContext context,
  Future<bool> Function() remove,
) async {
  // The device may disappear from the live snapshot (and replace this
  // subtree) before the request finishes. Dismiss only the captured route.
  final route = ModalRoute.of(context);
  final navigator = Navigator.of(context);
  final removed = await remove();
  if (removed && navigator.mounted && route?.isActive == true) {
    if (route!.isCurrent) {
      navigator.pop();
    } else {
      navigator.removeRoute(route);
    }
  }
  return removed;
}
