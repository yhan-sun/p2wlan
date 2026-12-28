part of '../dashboard_page.dart';

/// Online devices preview: a few quiet rows, whole rows tappable into the
/// selected device's detail surface. The right metrics read left-to-right as
/// speed, latency, then connection path without turning every row into a card.
class _OnlineDevicesSection extends StatelessWidget {
  const _OnlineDevicesSection({
    required this.peers,
    required this.peerTransferRates,
    required this.onOpenDevices,
    this.onOpenPeer,
    this.current = true,
  });

  final List<PeerSnapshot> peers;
  final Map<String, int> peerTransferRates;
  final VoidCallback? onOpenDevices;
  final ValueChanged<PeerSnapshot>? onOpenPeer;
  final bool current;

  @override
  Widget build(BuildContext context) {
    final strings = AppStringsScope.of(context);
    final theme = Theme.of(context);
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Wrap(
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: AppTokens.space12,
          runSpacing: AppTokens.space2,
          children: [
            Text(
              strings.devices,
              style: theme.textTheme.titleSmall?.copyWith(
                fontWeight: FontWeight.w600,
              ),
            ),
            TextButton.icon(
              key: const Key('home-view-all-devices'),
              onPressed: onOpenDevices,
              style: TextButton.styleFrom(
                visualDensity: VisualDensity.compact,
                padding: const EdgeInsets.symmetric(horizontal: 8),
              ),
              iconAlignment: IconAlignment.end,
              icon: const Icon(Icons.chevron_right_rounded, size: 16),
              label: Text(strings.viewAllDevices),
            ),
          ],
        ),
        if (peers.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: AppTokens.space6),
            child: Text(
              current
                  ? strings.noDevicesOnline
                  : strings.homeConnectToSeeOnlineDevices,
              key: const Key('home-device-empty'),
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
                fontSize: 12,
                height: 1.3,
              ),
            ),
          )
        else
          for (var index = 0; index < peers.length; index++) ...[
            if (index > 0)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: AppTokens.space2),
                child: Divider(height: 1),
              ),
            _DeviceRow(
              peer: peers[index],
              current: current,
              speedBytesPerSecond: peerTransferRates[peers[index].nodeId],
              onTap: onOpenPeer == null
                  ? onOpenDevices
                  : () => onOpenPeer!(peers[index]),
            ),
          ],
      ],
    );
  }
}

/// Compact desktop devices preview: a flat summary/header row, the existing
/// aligned device rows, and one quiet description line when no device is
/// online. No card frame, nested surface, or repeated empty hint.
class HomeDevicesSection extends StatelessWidget {
  const HomeDevicesSection({
    super.key,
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
    final empty = peers.isEmpty;
    final emptyMessage = hasCurrentData
        ? strings.noDevicesOnline
        : hasLastKnownDevices
        ? strings.homeStaleNote
        : strings.homeConnectToSeeOnlineDevices;
    return Column(
      key: const Key('home-devices-panel'),
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Wrap(
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: AppTokens.space12,
          runSpacing: AppTokens.space2,
          children: [
            Wrap(
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: 13,
              runSpacing: 2,
              children: [
                Semantics(
                  header: true,
                  child: Text(
                    summaryTitle,
                    key: const Key('home-device-summary-title'),
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontSize: 17,
                      fontWeight: FontWeight.w600,
                      height: 1.3,
                    ),
                  ),
                ),
                if (summaryDetail != null)
                  Text(
                    summaryDetail!,
                    key: const Key('home-device-summary-detail'),
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: colors.textSecondary,
                      fontSize: 13,
                    ),
                  ),
              ],
            ),
            if (!empty && (scopePicker != null || onOpenDevices != null))
              Wrap(
                alignment: WrapAlignment.end,
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: AppTokens.space8,
                children: [
                  ?scopePicker,
                  if (onOpenDevices != null)
                    TextButton.icon(
                      key: const Key('home-view-all-devices'),
                      onPressed: onOpenDevices,
                      style: TextButton.styleFrom(
                        visualDensity: VisualDensity.compact,
                        padding: const EdgeInsets.symmetric(horizontal: 4),
                        foregroundColor: theme.colorScheme.primary,
                      ),
                      label: Text(strings.openDevices),
                      icon: const DesktopIcon('chevron-right', size: 15),
                      iconAlignment: IconAlignment.end,
                    ),
                ],
              ),
          ],
        ),
        if (empty)
          if (hasCurrentData)
            _FirstEmptyDevicesBlock(
              title: emptyMessage,
              body: firstCopy(strings, 'emptyDevicesBody'),
              ctaLabel: strings.openDevices,
              ctaKey: const Key('home-view-all-devices'),
              onCta: onOpenDevices,
            )
          else
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 50),
              child: Text(
                emptyMessage,
                key: const Key('home-device-empty'),
                textAlign: TextAlign.center,
                style: theme.textTheme.bodySmall?.copyWith(
                  fontSize: 13,
                  color: colors.textSecondary,
                  height: 1.45,
                ),
              ),
            )
        else ...[
          const SizedBox(height: 13),
          const DesktopDeviceListHeader(catalog: true, flat: true),
          const SizedBox(height: 3),
          Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: rows,
          ),
        ],
      ],
    );
  }
}

class _DeviceRow extends StatelessWidget {
  const _DeviceRow({
    required this.peer,
    required this.speedBytesPerSecond,
    this.onTap,
    this.roomName,
    this.scopeIdentity,
    this.current = true,
  });

  final String? roomName;
  final String? scopeIdentity;
  final bool current;
  final PeerSnapshot peer;
  final int? speedBytesPerSecond;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final pathKind = peerPathKind(peer, current: current);
    final statusColor = peerPathColor(P2WlanColors.of(context), pathKind);
    final pathIndicator = PeerPathIndicator(kind: pathKind, compact: true);
    return SizedBox(
      width: double.infinity,
      child: InkWell(
        key: Key('home-device-row-${scopeIdentity ?? peer.nodeId}'),
        onTap: onTap,
        borderRadius: BorderRadius.circular(AppTokens.radiusMd),
        child: ConstrainedBox(
          constraints: const BoxConstraints(
            minHeight: AppTokens.minTouchTarget,
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: LayoutBuilder(
              builder: (context, constraints) {
                final colors = P2WlanColors.of(context);
                final stackMetrics =
                    constraints.maxWidth < 480 ||
                    MediaQuery.textScalerOf(context).scale(12) > 16;
                final leading = Stack(
                  clipBehavior: Clip.none,
                  children: [
                    Container(
                      width: 32,
                      height: 32,
                      decoration: BoxDecoration(
                        color: colors.selectedSurface,
                        borderRadius: BorderRadius.circular(AppTokens.radiusSm),
                      ),
                      child: Icon(
                        key: Key('home-device-icon-${peer.nodeId}'),
                        peerDeviceIcon(peer),
                        size: 17,
                        color: theme.colorScheme.primary,
                      ),
                    ),
                    Positioned(
                      right: -1,
                      bottom: -1,
                      child: ExcludeSemantics(
                        child: Container(
                          width: 9,
                          height: 9,
                          decoration: BoxDecoration(
                            color: statusColor,
                            shape: BoxShape.circle,
                            border: Border.all(
                              color: colors.surface,
                              width: 1.5,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                );
                final identity = Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      peer.displayName,
                      maxLines: stackMetrics ? null : 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: theme.colorScheme.onSurface,
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                        height: 1.2,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      stackMetrics
                          ? dash(peer.virtualIp)
                          : [dash(peer.virtualIp), ?roomName].join(' · '),
                      maxLines: stackMetrics ? null : 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: theme.colorScheme.onSurfaceVariant,
                        fontSize: 12,
                        height: 1.2,
                        fontFeatures: AppTokens.tabularFontFeatures,
                      ),
                    ),
                    if (roomName != null && stackMetrics)
                      Text(
                        roomName!,
                        style: TextStyle(
                          color: theme.colorScheme.onSurfaceVariant,
                          fontSize: 12,
                          height: 1.3,
                        ),
                      ),
                  ],
                );
                final chevron = Icon(
                  Icons.chevron_right_rounded,
                  size: 19,
                  color: theme.colorScheme.onSurfaceVariant,
                );
                final metrics = Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (current && speedBytesPerSecond != null)
                      _HomeMetricText(
                        value: formatTransferRate(
                          current ? speedBytesPerSecond : null,
                        ),
                        width: 64,
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    if (current && speedBytesPerSecond != null)
                      const SizedBox(width: 8),
                    if (current && peer.latencyMs != null) ...[
                      _HomeMetricText(
                        value: formatLatency(peer.latencyMs),
                        width: 52,
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                      const SizedBox(width: 6),
                    ],
                    SizedBox(
                      width: 70,
                      child: Align(
                        alignment: Alignment.centerRight,
                        child: pathIndicator,
                      ),
                    ),
                  ],
                );

                if (stackMetrics) {
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Row(
                        children: [
                          leading,
                          const SizedBox(width: AppTokens.space10),
                          Expanded(child: identity),
                          chevron,
                        ],
                      ),
                      const SizedBox(height: 6),
                      Padding(
                        padding: const EdgeInsets.only(left: 42),
                        child: Wrap(
                          spacing: 12,
                          runSpacing: 4,
                          children: [
                            pathIndicator,
                            if (current && peer.latencyMs != null)
                              Text(
                                formatLatency(peer.latencyMs),
                                style: TextStyle(
                                  fontSize: 12,
                                  color: theme.colorScheme.onSurfaceVariant,
                                ),
                              ),
                            if (current && speedBytesPerSecond != null)
                              Text(
                                formatTransferRate(
                                  current ? speedBytesPerSecond : null,
                                ),
                                style: TextStyle(
                                  fontSize: 12,
                                  color: theme.colorScheme.onSurfaceVariant,
                                ),
                              ),
                          ],
                        ),
                      ),
                    ],
                  );
                }

                return Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    leading,
                    const SizedBox(width: AppTokens.space10),
                    Expanded(child: identity),
                    SizedBox(
                      width: current && speedBytesPerSecond != null ? 220 : 140,
                      child: Align(
                        alignment: Alignment.centerRight,
                        child: metrics,
                      ),
                    ),
                    SizedBox(width: constraints.maxWidth < 520 ? 4 : 8),
                    chevron,
                  ],
                );
              },
            ),
          ),
        ),
      ),
    );
  }
}

class _HomeMetricText extends StatelessWidget {
  const _HomeMetricText({
    required this.value,
    required this.width,
    required this.color,
  });

  final String value;
  final double width;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: width,
      child: LiveReading(
        identity: value,
        child: Text(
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
        ),
      ),
    );
  }
}

class _FirstEmptyDevicesBlock extends StatelessWidget {
  const _FirstEmptyDevicesBlock({
    required this.title,
    required this.body,
    required this.ctaLabel,
    required this.ctaKey,
    required this.onCta,
    this.topPadding = 67,
  });

  final String title;
  final String body;
  final String ctaLabel;
  final Key ctaKey;
  final VoidCallback? onCta;
  final double topPadding;

  @override
  Widget build(BuildContext context) {
    final colors = P2WlanColors.of(context);
    final theme = Theme.of(context);
    return Padding(
      padding: EdgeInsets.fromLTRB(10, topPadding, 10, 50),
      child: Column(
        children: [
          DesktopIcon('nav-devices', size: 35, color: colors.textPrimary),
          const SizedBox(height: 10.5),
          Text(
            title,
            key: const Key('home-device-empty'),
            textAlign: TextAlign.center,
            style: theme.textTheme.titleMedium?.copyWith(
              fontSize: 17,
              fontWeight: FontWeight.w600,
              height: 1.3,
            ),
          ),
          const SizedBox(height: 8),
          Text(
            body,
            textAlign: TextAlign.center,
            style: theme.textTheme.bodySmall?.copyWith(
              fontSize: 13,
              color: colors.textSecondary,
              height: 1.45,
            ),
          ),
          const SizedBox(height: 15.5),
          if (onCta != null)
            TextButton.icon(
              key: ctaKey,
              onPressed: onCta,
              style: TextButton.styleFrom(
                visualDensity: VisualDensity.compact,
                padding: const EdgeInsets.symmetric(horizontal: 4),
                foregroundColor: theme.colorScheme.primary,
              ),
              iconAlignment: IconAlignment.start,
              icon: const DesktopIcon('chevron-right', size: 15),
              label: Text(ctaLabel),
            ),
        ],
      ),
    );
  }
}

class _FirstStoppedDevices extends StatelessWidget {
  const _FirstStoppedDevices({
    required this.strings,
    required this.colors,
    required this.onOpenSettings,
    required this.onOpenDevices,
  });

  final AppStrings strings;
  final P2WlanColors colors;
  final VoidCallback? onOpenSettings;
  final VoidCallback? onOpenDevices;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      key: const Key('home-stopped-devices'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Semantics(
          header: true,
          child: Text(
            strings.onlineDevices,
            key: const Key('home-device-section-title'),
            style: theme.textTheme.titleMedium?.copyWith(
              fontSize: 17,
              fontWeight: FontWeight.w600,
              height: 1.3,
            ),
          ),
        ),
        _FirstEmptyDevicesBlock(
          title: firstCopy(strings, 'stoppedDevicesTitle'),
          body: firstCopy(strings, 'stoppedDevicesBody'),
          ctaLabel: strings.openSettings,
          ctaKey: const Key('home-stopped-open-settings'),
          onCta: onOpenSettings,
          topPadding: 64,
        ),
      ],
    );
  }
}
