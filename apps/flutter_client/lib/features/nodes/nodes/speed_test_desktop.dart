part of '../nodes_page.dart';

class _SpeedResultReveal extends StatelessWidget {
  const _SpeedResultReveal({required this.completed, required this.child});

  final bool completed;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final reducedMotion = MediaQuery.disableAnimationsOf(context);
    return TweenAnimationBuilder<double>(
      key: ValueKey<bool>(completed),
      tween: Tween(begin: completed && !reducedMotion ? 0 : 1, end: 1),
      duration: reducedMotion
          ? Duration.zero
          : const Duration(milliseconds: 460),
      curve: Curves.easeOutCubic,
      builder: (context, value, child) => Opacity(
        opacity: 0.72 + 0.28 * value,
        child: Transform.translate(
          offset: Offset(0, (1 - value) * 6),
          child: child,
        ),
      ),
      child: child,
    );
  }
}

class _DesktopSpeedRates extends StatelessWidget {
  const _DesktopSpeedRates({
    required this.downloadMbps,
    required this.uploadMbps,
    required this.completed,
    required this.strings,
    required this.downloadColor,
    required this.uploadColor,
  });

  final double? downloadMbps;
  final double? uploadMbps;
  final bool completed;
  final AppStrings strings;
  final Color downloadColor;
  final Color uploadColor;

  @override
  Widget build(BuildContext context) {
    final cards = [
      _DesktopSpeedRate(
        icon: Icons.arrow_upward_rounded,
        label: completed
            ? strings.speedTestAverageUpload
            : strings.speedTestUploadRate,
        value: uploadMbps,
        unit: strings.speedTestMbps,
        color: uploadColor,
      ),
      _DesktopSpeedRate(
        icon: Icons.arrow_downward_rounded,
        label: completed
            ? strings.speedTestAverageDownload
            : strings.speedTestDownloadRate,
        value: downloadMbps,
        unit: strings.speedTestMbps,
        color: downloadColor,
      ),
    ];
    return LayoutBuilder(
      builder: (context, constraints) {
        final scale = MediaQuery.textScalerOf(context).scale(14) / 14;
        if (constraints.maxWidth < 370 * scale) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: AppTokens.space8,
            children: cards,
          );
        }
        return Row(
          children: [
            Expanded(child: cards[0]),
            Container(
              width: 1,
              height: 39 * scale,
              color: P2WlanColors.of(context).divider,
            ),
            const SizedBox(width: AppTokens.space16),
            Expanded(child: cards[1]),
          ],
        );
      },
    );
  }
}

class _DesktopSpeedRate extends StatelessWidget {
  const _DesktopSpeedRate({
    required this.icon,
    required this.label,
    required this.value,
    required this.unit,
    required this.color,
  });

  final IconData icon;
  final String label;
  final double? value;
  final String unit;
  final Color color;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: AppTokens.space4,
      children: [
        Row(
          spacing: AppTokens.space6,
          children: [
            Icon(icon, color: color, size: 15),
            Expanded(
              child: Text(
                label,
                style: theme.textTheme.labelMedium?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ],
        ),
        Text.rich(
          TextSpan(
            text: value == null ? '—' : _formatSpeedNumber(value!),
            children: [
              if (value != null)
                TextSpan(
                  text: ' $unit',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
            ],
          ),
          style: theme.textTheme.headlineMedium?.copyWith(
            fontSize: 31,
            fontWeight: FontWeight.w700,
            height: 1.11,
            letterSpacing: -0.7,
            fontFeatures: AppTokens.tabularFontFeatures,
          ),
        ),
      ],
    );
  }
}

String _receiveLossReading(SpeedTestReceiveLoss? loss) {
  if (loss == null) return '—';
  final percentage = loss.percentage;
  if (loss.missingPackets != 0 && percentage < 0.01) return '<0.01%';
  return '${percentage.toStringAsFixed(percentage == 0 ? 0 : 2)}%';
}

String _receiveLossHint(AppStrings strings, SpeedTestReceiveLoss? loss) =>
    loss == null
    ? strings.speedTestLossUnavailable
    : strings.speedTestLossCoverage(loss.missingPackets, loss.expectedPackets);

int _desktopSummaryColumns(int count, double effectiveWidth) {
  if (count <= 1) return 1;
  const minCell = 150.0;
  for (var columns = math.min(count, 4); columns >= 2; columns--) {
    final fits = effectiveWidth >= columns * minCell;
    final remainder = count % columns;
    if (fits && remainder != 1) return columns;
  }
  return 1;
}

typedef _DesktopSummaryEntry = ({
  Key key,
  String label,
  String value,
  String? hint,
});

class _DesktopSpeedSummary extends StatelessWidget {
  const _DesktopSpeedSummary({
    required this.telemetry,
    required this.result,
    required this.rttMs,
    required this.jitterMs,
    required this.strings,
  });

  final SpeedTestTelemetry telemetry;
  final SpeedTestResult? result;
  final int? rttMs;
  final int? jitterMs;
  final AppStrings strings;

  @override
  Widget build(BuildContext context) {
    final downloadBytes = result?.downloadBytes ?? telemetry.downloadBytes;
    final uploadBytes = result?.uploadBytes ?? telemetry.uploadBytes;
    final elapsedMs =
        result?.wallElapsedMs ?? result?.durationMs ?? telemetry.elapsedMs;
    final colors = P2WlanColors.of(context);
    final theme = Theme.of(context);
    final hasRates = result != null || telemetry.measuredIntervals > 0;
    final connectionMetrics = <_DesktopSummaryEntry>[
      (
        key: const Key('node-speedtest-metric-rtt'),
        label: strings.speedTestLocalRtt,
        value: formatLatency(rttMs),
        hint: null,
      ),
      if (result != null)
        (
          key: const Key('node-speedtest-metric-loss'),
          label: strings.speedTestReceiveLoss,
          value: _receiveLossReading(result!.receiveLoss),
          hint: _receiveLossHint(strings, result!.receiveLoss),
        ),
      if (jitterMs != null)
        (
          key: const Key('node-speedtest-metric-jitter'),
          label: strings.speedTestPathJitter,
          value: formatLatency(jitterMs),
          hint: null,
        ),
      if (result?.downloadConnectMs case final ms?)
        (
          key: const Key('node-speedtest-metric-tcp-download'),
          label: strings.speedTestTcpDownload,
          value: formatLatency(ms),
          hint: null,
        ),
      if (result?.uploadConnectMs case final ms?)
        (
          key: const Key('node-speedtest-metric-tcp-upload'),
          label: strings.speedTestTcpUpload,
          value: formatLatency(ms),
          hint: null,
        ),
    ];
    final transferMetrics = <_DesktopSummaryEntry>[
      (
        key: const Key('node-speedtest-metric-upload-bytes'),
        label: strings.speedTestUpload,
        value: hasRates ? formatBytes(uploadBytes) : '—',
        hint: null,
      ),
      (
        key: const Key('node-speedtest-metric-download-bytes'),
        label: strings.speedTestDownload,
        value: hasRates ? formatBytes(downloadBytes) : '—',
        hint: null,
      ),
      (
        key: const Key('node-speedtest-metric-elapsed'),
        label: result?.wallElapsedMs == null
            ? strings.speedTestElapsed
            : strings.speedTestActualElapsed,
        value: elapsedMs > 0 || result != null
            ? '${(elapsedMs / 1000).toStringAsFixed(result?.wallElapsedMs == null ? 1 : 2)} s'
            : '—',
        hint: null,
      ),
    ];
    Widget metricGroup({
      required Key key,
      required String title,
      required List<_DesktopSummaryEntry> metrics,
    }) => Column(
      key: key,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: AppTokens.space4,
      children: [
        Semantics(
          header: true,
          child: Text(
            title,
            style: theme.textTheme.labelMedium?.copyWith(
              color: colors.textSecondary,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
        LayoutBuilder(
          builder: (context, constraints) {
            final scale = MediaQuery.textScalerOf(context).scale(13) / 13;
            final effectiveWidth = constraints.maxWidth / scale;
            final columns = _desktopSummaryColumns(
              metrics.length,
              effectiveWidth,
            );
            final width = constraints.maxWidth / columns;
            return Wrap(
              runSpacing: AppTokens.space4,
              children: [
                for (final (index, metric) in metrics.indexed)
                  SizedBox(
                    width: width,
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        border: index % columns == 0
                            ? null
                            : BorderDirectional(
                                start: BorderSide(color: colors.divider),
                              ),
                      ),
                      child: Padding(
                        padding: EdgeInsetsDirectional.only(
                          start: index % columns == 0 ? 0 : AppTokens.space10,
                          end: AppTokens.space8,
                        ),
                        child: _DesktopSummaryMetric(
                          key: metric.key,
                          label: metric.label,
                          value: metric.value,
                          hint: metric.hint,
                        ),
                      ),
                    ),
                  ),
              ],
            );
          },
        ),
      ],
    );
    return Column(
      key: const Key('node-speedtest-summary'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: AppTokens.space6,
      children: [
        metricGroup(
          key: const Key('node-speedtest-group-connection'),
          title: strings.speedTestConnectionMeasurements,
          metrics: connectionMetrics,
        ),
        metricGroup(
          key: const Key('node-speedtest-group-transfer'),
          title: strings.speedTestTransferred,
          metrics: transferMetrics,
        ),
      ],
    );
  }
}

class _SpeedSampleDetails extends StatelessWidget {
  const _SpeedSampleDetails({
    required this.telemetry,
    required this.strings,
    required this.running,
    required this.complete,
    this.compact = false,
  });

  final SpeedTestTelemetry telemetry;
  final AppStrings strings;
  final bool running;
  final bool complete;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final style = Theme.of(context).textTheme.bodySmall?.copyWith(
      color: Theme.of(context).colorScheme.onSurfaceVariant,
      fontFeatures: AppTokens.tabularFontFeatures,
    );
    final download = telemetry.peakDownloadMbps;
    final upload = telemetry.peakUploadMbps;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: AppTokens.space6,
      children: [
        if (running) ...[
          LinearProgressIndicator(
            key: const Key('node-speedtest-progress'),
            value:
                telemetry.elapsedMs /
                SpeedTestTelemetry.duration.inMilliseconds,
            borderRadius: BorderRadius.circular(3),
          ),
          Text(
            strings.speedTestProgress(telemetry.elapsedMs ~/ 1000),
            style: style,
          ),
        ],
        if (download != null && upload != null)
          Wrap(
            spacing: AppTokens.space16,
            runSpacing: AppTokens.space4,
            children: [
              _SpeedSampleReadout(
                key: const Key('node-speedtest-sampled-peak'),
                caption: strings.speedTestSampledPeak,
                download: download,
                upload: upload,
                strings: strings,
                style: style,
              ),
              Text(
                strings.speedTestMeasuredIntervals(telemetry.measuredIntervals),
                style: style,
              ),
            ],
          )
        else if (complete)
          Text(_speedTestNoLiveSamplesText(strings), style: style),
        if (!compact) Text(strings.speedTestSamplingHint, style: style),
      ],
    );
  }
}

/// Directional values use shape and a spoken label, not color or font glyphs.
class _SpeedSampleReadout extends StatelessWidget {
  const _SpeedSampleReadout({
    super.key,
    required this.caption,
    required this.download,
    required this.upload,
    required this.strings,
    required this.style,
    this.downloadColor,
    this.uploadColor,
  });

  final String caption;
  final double download;
  final double upload;
  final AppStrings strings;
  final TextStyle? style;
  final Color? downloadColor;
  final Color? uploadColor;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    Widget direction(String icon, String label, double rate, Color color) {
      final value = '${_formatSpeedNumber(rate)} ${strings.speedTestMbps}';
      return Semantics(
        label: '$label: $value',
        excludeSemantics: true,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            DesktopIcon(icon, size: 14, color: color),
            const SizedBox(width: 3),
            Text(_formatSpeedNumber(rate), style: style),
          ],
        ),
      );
    }

    return Wrap(
      spacing: AppTokens.space6,
      runSpacing: AppTokens.space4,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        Text(caption, style: style),
        direction(
          'arrow-down',
          strings.speedTestDownload,
          download,
          downloadColor ?? colors.primary,
        ),
        direction(
          'arrow-up',
          strings.speedTestUpload,
          upload,
          uploadColor ?? colors.tertiary,
        ),
        ExcludeSemantics(child: Text(strings.speedTestMbps, style: style)),
      ],
    );
  }
}

/// TCP connect times are from the existing throughput connections. Jitter
/// comes from verified path probes, not the smoothing of the throughput plot.
class _SpeedExtraMeasurements extends StatelessWidget {
  const _SpeedExtraMeasurements({
    required this.result,
    required this.jitterMs,
    required this.strings,
  });

  final SpeedTestResult? result;
  final int? jitterMs;
  final AppStrings strings;

  @override
  Widget build(BuildContext context) {
    final metrics = <(String, String)>[
      if (result != null)
        (
          strings.speedTestReceiveLoss,
          _receiveLossReading(result!.receiveLoss),
        ),
      if (jitterMs != null)
        (strings.speedTestPathJitter, formatLatency(jitterMs)),
      if (result?.downloadConnectMs case final ms?)
        (strings.speedTestTcpDownload, formatLatency(ms)),
      if (result?.uploadConnectMs case final ms?)
        (strings.speedTestTcpUpload, formatLatency(ms)),
      if (result?.wallElapsedMs case final ms?)
        (strings.speedTestActualElapsed, '${(ms / 1000).toStringAsFixed(2)} s'),
    ];
    if (metrics.isEmpty) return const SizedBox.shrink();
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(top: AppTokens.space12),
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: P2WlanColors.of(context).surfaceMuted,
          borderRadius: BorderRadius.circular(AppTokens.radiusMd),
        ),
        child: Padding(
          padding: const EdgeInsets.all(AppTokens.space12),
          child: Column(
            key: const Key('node-speedtest-extra-measurements'),
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: AppTokens.space8,
            children: [
              Semantics(
                header: true,
                child: Text(
                  strings.speedTestConnectionMeasurements,
                  style: theme.textTheme.titleSmall,
                ),
              ),
              Wrap(
                spacing: AppTokens.space20,
                runSpacing: AppTokens.space8,
                children: [
                  for (final (label, reading) in metrics)
                    Tooltip(
                      message: label == strings.speedTestReceiveLoss
                          ? _receiveLossHint(strings, result?.receiveLoss)
                          : '',
                      child: Text.rich(
                        TextSpan(
                          children: [
                            TextSpan(
                              text: '$label  ',
                              style: theme.textTheme.bodySmall,
                            ),
                            TextSpan(
                              text: reading,
                              style: theme.textTheme.labelLarge?.copyWith(
                                fontFeatures: AppTokens.tabularFontFeatures,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _DesktopSummaryMetric extends StatelessWidget {
  const _DesktopSummaryMetric({
    super.key,
    required this.label,
    required this.value,
    this.hint,
  });

  final String label;
  final String value;
  final String? hint;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final metric = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          style: TextStyle(
            color: theme.colorScheme.onSurfaceVariant,
            fontSize: 11,
            fontWeight: FontWeight.w500,
          ),
        ),
        const SizedBox(height: 2),
        Text(
          value,
          style: TextStyle(
            color: theme.colorScheme.onSurface,
            fontSize: 13,
            fontWeight: FontWeight.w700,
            fontFeatures: AppTokens.tabularFontFeatures,
          ),
        ),
      ],
    );
    return hint == null ? metric : Tooltip(message: hint, child: metric);
  }
}

class _DesktopSpeedNotice extends StatelessWidget {
  const _DesktopSpeedNotice({
    required this.icon,
    required this.message,
    required this.color,
  });

  final IconData icon;
  final String message;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Icon(icon, size: 17, color: color),
        const SizedBox(width: 7),
        Expanded(
          child: Text(
            message,
            style: TextStyle(color: color, fontSize: 12, height: 1.3),
          ),
        ),
      ],
    );
  }
}
