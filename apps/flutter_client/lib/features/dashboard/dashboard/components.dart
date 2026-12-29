part of '../dashboard_page.dart';

class _ConnectionDetails extends StatelessWidget {
  const _ConnectionDetails({required this.snapshot, required this.counts});
  final DiagnosticsSnapshot snapshot;
  final _PeerCounts counts;

  @override
  Widget build(BuildContext context) {
    final strings = AppStringsScope.of(context);
    final colors = P2WlanColors.of(context);
    final overlayTone = _overlayTone(snapshot);
    final separator = strings.colonSeparator;
    final issues = <String>[
      if (!snapshot.health.controlConnected)
        '${strings.componentControlServer}$separator${_controlStatusLabel(strings, snapshot)}',
      if (overlayTone == StatusTone.bad || overlayTone == StatusTone.warn)
        '${strings.componentOverlayRoute}$separator${_overlayLabel(strings, overlayTone!)}',
      if (counts.online > 0 && counts.direct + counts.relay < counts.online)
        '${strings.componentPeerConnectivity}$separator${counts.direct + counts.relay} / ${counts.online}',
    ];
    if (issues.isEmpty && snapshot.health.status.toLowerCase() != 'healthy') {
      issues.add(strings.homeConnectionNeedsReview);
    }
    final summary = issues.isEmpty
        ? '${strings.componentControlServer} · ${strings.componentStatusNormal}'
        : issues.join(' · ');
    final shape = RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(AppTokens.designPanelRadius),
    );
    return AppDisclosureSurface(
      radius: AppTokens.designPanelRadius,
      tile: ExpansionTile(
        key: const Key('home-connection-details'),
        expansionAnimationStyle: AppMotion.expansionStyleOf(context),
        tilePadding: const EdgeInsets.symmetric(horizontal: AppTokens.space8),
        childrenPadding: const EdgeInsets.fromLTRB(
          AppTokens.space8,
          0,
          AppTokens.space8,
          AppTokens.space8,
        ),
        minTileHeight: AppTokens.minTouchTarget,
        dense: true,
        backgroundColor: Colors.transparent,
        collapsedBackgroundColor: Colors.transparent,
        shape: shape,
        collapsedShape: shape,
        clipBehavior: Clip.antiAlias,
        initiallyExpanded: snapshot.health.status.toLowerCase() != 'healthy',
        title: Wrap(
          spacing: AppTokens.space8,
          runSpacing: 2,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Text(
              strings.homeConnectionDetails,
              style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
            ),
            if (summary.isNotEmpty)
              Text(
                summary,
                key: const Key('home-connection-details-summary'),
                style: TextStyle(
                  fontSize: 12,
                  height: 1.35,
                  color: overlayTone == StatusTone.bad
                      ? colors.dangerText
                      : issues.isNotEmpty
                      ? colors.warningText
                      : Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
          ],
        ),
        children: [
          _NetworkComponentsSection(snapshot: snapshot, counts: counts),
        ],
      ),
    );
  }
}

String _controlStatusLabel(AppStrings strings, DiagnosticsSnapshot snapshot) =>
    snapshot.health.controlConnected
    ? strings.componentStatusNormal
    : snapshot.health.controlApiReachable && !snapshot.health.deviceLeaseHealthy
    ? strings.componentStatusLeaseLost
    : strings.componentStatusDisconnected;

/// Plain-language network component status. Only rows that can be judged
/// reliably from real snapshot data are shown — no fabricated states.
class _NetworkComponentsSection extends StatelessWidget {
  const _NetworkComponentsSection({
    required this.snapshot,
    required this.counts,
  });

  final DiagnosticsSnapshot snapshot;
  final _PeerCounts counts;

  @override
  Widget build(BuildContext context) {
    final strings = AppStringsScope.of(context);
    final rows = <Widget>[
      _ComponentRow(
        label: strings.componentControlServer,
        value: _controlStatusLabel(strings, snapshot),
        tone: snapshot.health.controlConnected
            ? StatusTone.good
            : StatusTone.warn,
      ),
      // Overlay route: only when the daemon reports an authoritative phase.
      if (_overlayTone(snapshot) case final tone?)
        _ComponentRow(
          label: strings.componentOverlayRoute,
          value: _overlayLabel(strings, tone),
          tone: tone,
        ),
      _ComponentRow(
        label: strings.componentPeerConnectivity,
        value: '${counts.direct + counts.relay} / ${counts.online}',
        tone: counts.online == 0
            ? StatusTone.neutral
            : counts.direct + counts.relay == counts.online
            ? StatusTone.good
            : StatusTone.warn,
      ),
    ];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (var index = 0; index < rows.length; index++) ...[
          if (index > 0) const SizedBox(height: AppTokens.space10),
          rows[index],
        ],
        const SizedBox(height: AppTokens.space12),
        const Divider(height: 1),
        const SizedBox(height: AppTokens.space12),
        _NatSummary(natProfile: snapshot.natProfile),
      ],
    );
  }
}

/// null = not judgeable from the current data (row is omitted).
StatusTone? _overlayTone(DiagnosticsSnapshot snapshot) {
  final phase = snapshot.readyPhase.toLowerCase();
  if (phase.isEmpty || phase == 'unknown') return null;
  if (phase.startsWith('connected')) return StatusTone.good;
  if (phase.contains('discover') ||
      phase.contains('connect') ||
      phase.contains('negotiat') ||
      phase.contains('pending')) {
    return StatusTone.warn;
  }
  if (phase.contains('error') || phase.contains('fail')) return StatusTone.bad;
  return null;
}

String _overlayLabel(AppStrings strings, StatusTone tone) => switch (tone) {
  StatusTone.good => strings.componentStatusNormal,
  StatusTone.warn => strings.componentStatusConnecting,
  StatusTone.bad => strings.componentStatusError,
  StatusTone.neutral => strings.componentStatusUnknown,
};

class _ComponentRow extends StatelessWidget {
  const _ComponentRow({
    required this.label,
    required this.value,
    required this.tone,
  });

  final String label;
  final String value;
  final StatusTone tone;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final text = _tonePanelColors(context, tone).text;
    return LayoutBuilder(
      builder: (context, constraints) {
        if (MediaQuery.textScalerOf(context).scale(13) > 18) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                label,
                style: TextStyle(
                  color: theme.colorScheme.onSurfaceVariant,
                  fontSize: 13,
                  height: 1.4,
                ),
              ),
              const SizedBox(height: 6),
              Row(
                children: [
                  Container(
                    width: 7,
                    height: 7,
                    decoration: BoxDecoration(
                      color: text,
                      shape: BoxShape.circle,
                    ),
                  ),
                  const SizedBox(width: 7),
                  Expanded(
                    child: Text(
                      value,
                      style: TextStyle(
                        color: text,
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        height: 1.4,
                        fontFeatures: AppTokens.tabularFontFeatures,
                      ),
                    ),
                  ),
                ],
              ),
            ],
          );
        }
        // Keep the status group anchored to the same right edge for every row.
        // It stays compact on a narrow window while remaining flush with the
        // section's right content edge on desktop.
        final statusWidth = constraints.maxWidth < 340 ? 104.0 : 124.0;
        return Row(
          children: [
            Expanded(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: theme.colorScheme.onSurfaceVariant,
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  height: 1.3,
                ),
              ),
            ),
            const SizedBox(width: AppTokens.space16),
            SizedBox(
              width: statusWidth,
              child: Align(
                alignment: Alignment.centerRight,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      width: 7,
                      height: 7,
                      decoration: BoxDecoration(
                        color: text,
                        shape: BoxShape.circle,
                      ),
                    ),
                    const SizedBox(width: 7),
                    ConstrainedBox(
                      constraints: BoxConstraints(maxWidth: statusWidth - 14),
                      child: Text(
                        value,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: text,
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                          height: 1.3,
                          fontFeatures: AppTokens.tabularFontFeatures,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}

/// NAT is context for connection checks rather than a primary health metric.
class _NatSummary extends StatelessWidget {
  const _NatSummary({required this.natProfile});
  final NatProfileSnapshot? natProfile;
  @override
  Widget build(BuildContext context) {
    final strings = AppStringsScope.of(context);
    final nat = natProfile;
    final natValue = nat == null
        ? '—'
        : strings.natTraversalTypeCompactLabel(nat.displayTraversalType);
    final tooltip = nat == null
        ? strings.natDetectionUnavailable
        : nat.displayTypeIsConservativeFallback
        ? strings.natTypeConservativeFallbackDetail
        : nat.traversalType == NatTraversalType.unknown
        ? strings.natTypeDetectionInProgressDetail
        : strings.natTraversalTypeLabel(nat.displayTraversalType);
    return Row(
      children: [
        Expanded(
          child: Text(
            strings.natType,
            style: TextStyle(
              fontSize: 12,
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
          ),
        ),
        const SizedBox(width: 12),
        Flexible(
          child: Tooltip(
            key: const Key('dashboard-nat-type'),
            message: tooltip,
            child: Text(
              natValue,
              style: TextStyle(
                fontSize: 12,
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
              textAlign: TextAlign.end,
            ),
          ),
        ),
      ],
    );
  }
}
