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
            style: Theme.of(context).textTheme.titleMedium,
          ),
        ),
        const SizedBox(height: AppTokens.space8),
        LayoutBuilder(
          builder: (context, constraints) {
            const gap = AppTokens.space12;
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
            return DecoratedBox(
              decoration: BoxDecoration(
                border: Border(top: BorderSide(color: colors.divider)),
              ),
              child: Wrap(
                spacing: gap,
                runSpacing: AppTokens.space4,
                children: [
                  for (final field in fields)
                    SizedBox(width: metricWidth, child: field),
                ],
              ),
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
      padding: const EdgeInsets.all(AppTokens.space8),
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 44),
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

class _DesktopTrafficSummary extends StatelessWidget {
  const _DesktopTrafficSummary({
    required this.statusStore,
    required this.scopes,
    required this.selectedId,
  });

  final StatusStore statusStore;
  final List<NetworkScopeSnapshot> scopes;
  final String? selectedId;

  @override
  Widget build(BuildContext context) {
    final strings = AppStringsScope.of(context);
    final colors = P2WlanColors.of(context);
    final history = TrafficHistoryScope.maybeOf(context);
    final saved = history?.store.summary(
      settings: history.settings,
      networkId: _trafficNetworkId(scopes, selectedId, statusStore),
    );
    final historical = scopes.any((scope) => !scope.isRunning);
    final counters = _scopeCounters(scopes);
    final theme = Theme.of(context);
    final titleBlock = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          historical ? strings.trafficLastRecorded : strings.trafficUsage,
          style: theme.textTheme.titleSmall,
        ),
        if (!historical)
          Text(
            strings.trafficCurrentSessionTotal,
            style: theme.textTheme.bodySmall?.copyWith(
              fontSize: 11,
              color: colors.textMuted,
            ),
          ),
      ],
    );
    Widget totalWidget(
      String id,
      String label,
      int? value, {
      Color? color,
      double? labelWidth,
    }) => _DesktopTrafficTotal(
      id: id,
      label: label,
      value: value,
      color: color,
      labelWidth: labelWidth,
    );
    Widget buildDetails({required bool singleLine}) => TextButton.icon(
      key: const Key('home-traffic-details'),
      style: TextButton.styleFrom(
        visualDensity: VisualDensity.compact,
        padding: const EdgeInsets.symmetric(horizontal: 8),
      ),
      label: Text(
        strings.trafficDetails,
        maxLines: singleLine ? 1 : null,
        overflow: singleLine ? TextOverflow.ellipsis : null,
      ),
      icon: DesktopIcon(
        'chevron-right',
        size: AppTokens.iconSm,
        color: theme.colorScheme.primary,
      ),
      iconAlignment: IconAlignment.end,
      onPressed: () => showDialog<void>(
        context: context,
        animationStyle: AppMotion.dialogStyleOf(context),
        builder: (_) => AppStringsScope(
          strings: strings,
          child: _TrafficDetailsDialog(
            statusStore: statusStore,
            selectedId: selectedId,
          ),
        ),
      ),
    );
    return Container(
      key: const Key('home-traffic-panel'),
      padding: const EdgeInsets.only(top: AppTokens.space4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          LayoutBuilder(
            builder: (context, constraints) {
              final scale = MediaQuery.textScalerOf(context).scale(13) / 13;
              final wide = constraints.maxWidth >= 700 * scale;
              if (wide) {
                // Stable flex columns: positions stay identical across
                // languages and themes because they do not depend on the
                // intrinsic width of the translated labels.
                return Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    Expanded(flex: 3, child: titleBlock),
                    Expanded(
                      flex: 2,
                      child: Align(
                        alignment: AlignmentDirectional.centerStart,
                        child: totalWidget(
                          'upload',
                          strings.trafficUpload,
                          counters.uploadBytes,
                          color: colors.successDot,
                          labelWidth: 60,
                        ),
                      ),
                    ),
                    Expanded(
                      flex: 2,
                      child: Align(
                        alignment: AlignmentDirectional.centerStart,
                        child: totalWidget(
                          'download',
                          strings.trafficDownload,
                          counters.downloadBytes,
                          color: colors.probing,
                          labelWidth: 60,
                        ),
                      ),
                    ),
                    Expanded(
                      flex: 2,
                      child: Align(
                        alignment: AlignmentDirectional.centerStart,
                        child: totalWidget(
                          'total',
                          strings.trafficTotal,
                          counters.totalBytes,
                          labelWidth: 60,
                        ),
                      ),
                    ),
                    const SizedBox(width: AppTokens.space8),
                    // Fixed trailing slot keeps metric columns identical
                    // across languages and both themes.
                    SizedBox(
                      width: 136,
                      child: Align(
                        alignment: AlignmentDirectional.centerEnd,
                        child: buildDetails(singleLine: true),
                      ),
                    ),
                  ],
                );
              }
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Wrap(
                    alignment: WrapAlignment.spaceBetween,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    spacing: AppTokens.space12,
                    runSpacing: AppTokens.space4,
                    children: [titleBlock, buildDetails(singleLine: false)],
                  ),
                  const SizedBox(height: AppTokens.space8),
                  Wrap(
                    alignment: WrapAlignment.start,
                    spacing: AppTokens.space16,
                    runSpacing: AppTokens.space4,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      totalWidget(
                        'upload',
                        strings.trafficUpload,
                        counters.uploadBytes,
                        color: colors.successDot,
                      ),
                      totalWidget(
                        'download',
                        strings.trafficDownload,
                        counters.downloadBytes,
                        color: colors.probing,
                      ),
                      totalWidget(
                        'total',
                        strings.trafficTotal,
                        counters.totalBytes,
                      ),
                    ],
                  ),
                ],
              );
            },
          ),
          if (history != null)
            Padding(
              padding: const EdgeInsets.only(top: AppTokens.space4),
              child: Text(
                '${strings.trafficSavedTotal}  ${formatOptionalBytes(saved?.counters.totalBytes)}',
                key: const Key('home-traffic-history-total'),
                style: theme.textTheme.bodySmall?.copyWith(
                  color: history.store.error == null
                      ? colors.textSecondary
                      : colors.warningText,
                  fontFeatures: AppTokens.tabularFontFeatures,
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _DesktopTrafficTotal extends StatelessWidget {
  const _DesktopTrafficTotal({
    required this.id,
    required this.label,
    required this.value,
    this.color,
    this.labelWidth,
  });

  final String id;
  final String label;
  final int? value;
  final Color? color;
  final double? labelWidth;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = P2WlanColors.of(context);
    return Wrap(
      spacing: AppTokens.space6,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        if (color case final dot?)
          DecoratedBox(
            decoration: BoxDecoration(color: dot, shape: BoxShape.circle),
            child: const SizedBox.square(dimension: 6),
          ),
        if (labelWidth != null)
          SizedBox(
            width: labelWidth,
            child: Text(
              label,
              maxLines: 1,
              style: theme.textTheme.bodySmall?.copyWith(
                color: colors.textMuted,
              ),
            ),
          )
        else
          Text(
            label,
            style: theme.textTheme.bodySmall?.copyWith(color: colors.textMuted),
          ),
        LiveReading(
          identity: formatOptionalBytes(value),
          child: Text(
            formatOptionalBytes(value),
            key: ValueKey('home-traffic-current-$id'),
            style: theme.textTheme.bodySmall?.copyWith(
              color: colors.textPrimary,
              fontWeight: FontWeight.w600,
              fontFeatures: AppTokens.tabularFontFeatures,
            ),
          ),
        ),
      ],
    );
  }
}
