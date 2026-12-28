part of '../dashboard_page.dart';

class _DesktopLiveMetrics extends StatelessWidget {
  const _DesktopLiveMetrics({
    required this.counts,
    required this.peers,
    required this.complete,
    required this.rate,
    required this.rateState,
  });

  final _PeerCounts counts;
  final List<NetworkPeerSnapshot> peers;
  final bool complete;
  final PeerTransferRate? rate;
  final _TrafficRateState rateState;

  @override
  Widget build(BuildContext context) {
    final strings = AppStringsScope.of(context);
    final colors = P2WlanColors.of(context);
    final latency = [for (final item in peers) ?item.peer.latencyMs]..sort();
    final middle = latency.length ~/ 2;
    final rtt = latency.isEmpty
        ? null
        : (latency[(latency.length - 1) ~/ 2] + latency[middle]) / 2;
    final measured = rate;
    // The control can stop while this page is mounted. Keep inactive path
    // readings compact but explicitly unknown rather than reporting zero.
    if (!complete && counts.online == 0) {
      return Wrap(
        spacing: AppTokens.space16,
        runSpacing: AppTokens.space4,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Text(
            strings.homeConnectToSeeOnlineDevices,
            style: Theme.of(context).textTheme.bodySmall,
          ),
          for (final (key, label) in [
            ('direct', strings.direct),
            ('relay', strings.relay),
          ])
            Row(
              key: Key('home-live-$key'),
              mainAxisSize: MainAxisSize.min,
              spacing: AppTokens.space6,
              children: [
                Text(label, style: Theme.of(context).textTheme.bodySmall),
                const Text('—'),
              ],
            ),
        ],
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Semantics(
          header: true,
          child: Text(
            strings.homeLiveMetrics,
            style: Theme.of(context).textTheme.titleSmall
                ?.copyWith(fontWeight: FontWeight.w600),
          ),
        ),
        const SizedBox(height: AppTokens.space4),
        LayoutBuilder(
          builder: (context, constraints) {
            const gap = AppTokens.space8;
            final scale = MediaQuery.textScalerOf(context).scale(13) / 13;
            final width = constraints.maxWidth;
            final columns = switch (width / scale) {
              >= 520 => 5,
              >= 320 => 3,
              >= 200 => 2,
              _ => 1,
            };
            final metricWidth = (width - gap * (columns - 1)) / columns;
            final fields = [
              _DesktopMetric(
                key: const Key('home-live-online'),
                label: strings.onlineDevices,
                reading: _countLabel(counts.online),
                unit: strings.homeDeviceUnit,
                detail: strings.homeCurrentScopeOnline,
              ),
              _DesktopMetric(
                key: const Key('home-live-direct'),
                label: strings.direct,
                reading: _countLabel(counts.direct),
                unit: [
                  strings.homeDeviceUnit,
                  if (complete && counts.online > 0)
                    '· ${(counts.direct * 100 / counts.online).round()}%',
                ].where((value) => value.isNotEmpty).join(' '),
                detail: strings.homePeerToPeerPath,
                color: counts.direct > 0 ? colors.direct : null,
              ),
              _DesktopMetric(
                key: const Key('home-live-relay'),
                label: strings.relay,
                reading: !complete && counts.relay == 0
                    ? '—'
                    : _countLabel(counts.relay),
                unit: strings.homeDeviceUnit,
                detail: switch ((counts.relay, complete)) {
                  (> 0, _) => strings.homeUsingRelayPath,
                  (0, true) => strings.homeNoRelayPaths,
                  _ => strings.unavailable,
                },
                color: counts.relay > 0 ? colors.relay : null,
              ),
              _DesktopMetric(
                key: const Key('home-live-rate'),
                label: strings.homeLiveTraffic,
                reading: formatTransferRate(
                  measured == null
                      ? null
                      : measured.uploadBytesPerSecond +
                            measured.downloadBytesPerSecond,
                ),
                detail: _trafficRateStateMessage(strings, rateState),
                tooltip: strings.homeLiveTrafficTooltip,
                extra: measured == null
                    ? const SizedBox(height: 5)
                    : _DesktopTrafficSplit(rate: measured),
              ),
              _DesktopMetric(
                key: const Key('home-live-rtt'),
                label: strings.homeMedianRtt,
                reading: rtt == null
                    ? '—'
                    : '${rtt.toStringAsFixed(rtt == rtt.round() ? 0 : 1)} ms',
                detail: strings.homeRecentVerifiedSamples,
                tooltip: strings.homeRttSamplesTooltip(latency.length),
              ),
            ];
            return Wrap(
              spacing: gap,
              runSpacing: AppTokens.space2,
              children: [
                for (final field in fields)
                  SizedBox(width: metricWidth, child: field),
              ],
            );
          },
        ),
      ],
    );
  }

  String _countLabel(int value) => complete
      ? '$value'
      : value > 0 || counts.online > 0
      ? '≥$value'
      : '—';
}

class _DesktopMetric extends StatelessWidget {
  const _DesktopMetric({
    super.key,
    required this.label,
    required this.reading,
    required this.detail,
    this.color,
    this.unit = '',
    this.tooltip,
    this.extra,
  });

  final String label;
  final String reading;
  final String detail;
  final Color? color;
  final String unit;
  final String? tooltip;
  final Widget? extra;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = P2WlanColors.of(context);
    final unitAt = reading.indexOf(' ');
    final blank = reading == '—';
    final value = unitAt < 0 ? reading : reading.substring(0, unitAt);
    final suffix = unitAt >= 0
        ? reading.substring(unitAt)
        : blank || unit.isEmpty
        ? ''
        : ' $unit';
    final labelStyle = theme.textTheme.bodySmall?.copyWith(
      color: colors.textSecondary,
    );
    final metric = Padding(
      padding: const EdgeInsets.symmetric(vertical: AppTokens.space4),
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 40),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text(label, style: labelStyle),
            const SizedBox(height: AppTokens.space4),
            LiveReading(
              identity: (value, suffix),
              child: Text.rich(
                TextSpan(
                  text: value,
                  children: [
                    if (suffix.isNotEmpty)
                      TextSpan(
                        text: suffix,
                        style: labelStyle?.copyWith(
                          fontFeatures: AppTokens.tabularFontFeatures,
                        ),
                      ),
                  ],
                ),
                style: theme.textTheme.titleLarge?.copyWith(
                  fontSize: 19,
                  height: 1.1,
                  color: blank ? colors.textMuted : color ?? colors.textPrimary,
                  fontFeatures: AppTokens.tabularFontFeatures,
                ),
              ),
            ),
            if (extra case final child?) ...[
              const SizedBox(height: AppTokens.space6),
              child,
            ],
          ],
        ),
      ),
    );
    return Tooltip(message: tooltip ?? '$label · $detail', child: metric);
  }
}

class _DesktopTrafficSplit extends StatelessWidget {
  const _DesktopTrafficSplit({required this.rate});

  final PeerTransferRate rate;

  @override
  Widget build(BuildContext context) {
    final strings = AppStringsScope.of(context);
    final colors = P2WlanColors.of(context);
    final upload = rate.uploadBytesPerSecond;
    final download = rate.downloadBytesPerSecond;
    final total = upload + download;
    final directions = [
      (upload, colors.successDot, strings.trafficUpload),
      (download, colors.probing, strings.trafficDownload),
    ];
    final description = directions
        .map(
          (direction) => '${direction.$3} ${formatTransferRate(direction.$1)}',
        )
        .join(' · ');
    return Tooltip(
      message: description,
      excludeFromSemantics: true,
      child: Semantics(
        label: description,
        excludeSemantics: true,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SizedBox(
              height: 5,
              child: total == 0
                  ? DecoratedBox(
                      decoration: BoxDecoration(
                        color: colors.surfaceMuted,
                        borderRadius: BorderRadius.circular(3),
                      ),
                    )
                  : TweenAnimationBuilder<double>(
                      duration: AppMotion.durationOf(context),
                      curve: AppMotion.curve,
                      tween: Tween<double>(
                        begin: upload / total,
                        end: upload / total,
                      ),
                      builder: (context, fraction, _) {
                        final first = (fraction * 1000).round().clamp(0, 1000);
                        final second = 1000 - first;
                        return Row(
                          key: const Key('home-traffic-rate-split'),
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            for (final (weight, color) in [
                              (first, colors.successDot),
                              (second, colors.probing),
                            ])
                              if (weight > 0)
                                Expanded(
                                  flex: weight,
                                  child: Padding(
                                    padding: EdgeInsetsDirectional.only(
                                      end:
                                          first > 0 &&
                                              second > 0 &&
                                              color == colors.successDot
                                          ? AppTokens.space2
                                          : 0,
                                    ),
                                    child: DecoratedBox(
                                      decoration: BoxDecoration(
                                        color: color,
                                        borderRadius: BorderRadius.circular(3),
                                      ),
                                    ),
                                  ),
                                ),
                          ],
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
    );
  }
}

class _FirstHomeTrafficSection extends StatelessWidget {
  const _FirstHomeTrafficSection({
    required this.statusStore,
    required this.scopes,
    required this.selectedId,
    required this.activity,
    required this.showDetails,
    required this.onOpenDetails,
  });

  final StatusStore statusStore;
  final List<NetworkScopeSnapshot> scopes;
  final String? selectedId;
  final Widget? activity;
  final bool showDetails;
  final VoidCallback? onOpenDetails;

  @override
  Widget build(BuildContext context) {
    final strings = AppStringsScope.of(context);
    final colors = P2WlanColors.of(context);
    final theme = Theme.of(context);
    return Column(
      key: const Key('home-traffic-card'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        KeyedSubtree(
          key: const Key('home-traffic-panel'),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Wrap(
                alignment: WrapAlignment.spaceBetween,
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: AppTokens.space12,
                runSpacing: AppTokens.space4,
                children: [
                  Wrap(
                    crossAxisAlignment: WrapCrossAlignment.center,
                    spacing: 13,
                    runSpacing: 2,
                    children: [
                      Text(
                        strings.homeLiveTraffic,
                        style: theme.textTheme.titleMedium?.copyWith(
                          fontSize: 17,
                          fontWeight: FontWeight.w600,
                          height: 1.3,
                        ),
                      ),
                      Text(
                        strings.homeTrafficLastMinute,
                        style: theme.textTheme.bodySmall?.copyWith(
                          fontSize: 13,
                          color: colors.textSecondary,
                        ),
                      ),
                    ],
                  ),
                  if (showDetails)
                    TextButton.icon(
                      key: const Key('home-traffic-details'),
                      onPressed: onOpenDetails,
                      style: TextButton.styleFrom(
                        visualDensity: VisualDensity.compact,
                        padding: const EdgeInsets.symmetric(horizontal: 4),
                        foregroundColor: theme.colorScheme.primary,
                      ),
                      iconAlignment: IconAlignment.end,
                      icon: const DesktopIcon('chevron-right', size: 15),
                      label: Text(strings.trafficDetails),
                    ),
                ],
              ),
              const SizedBox(height: 11),
              ?activity,
            ],
          ),
        ),
      ],
    );
  }
}
