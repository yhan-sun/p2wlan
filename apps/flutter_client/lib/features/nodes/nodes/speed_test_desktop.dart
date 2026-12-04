part of '../nodes_page.dart';

class _DesktopPathBadge extends StatelessWidget {
  const _DesktopPathBadge({required this.label, required this.color});

  final String label;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 6),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(AppTokens.radiusMd),
        border: Border.all(color: color.withValues(alpha: 0.35)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 7,
            height: 7,
            decoration: BoxDecoration(color: color, shape: BoxShape.circle),
          ),
          const SizedBox(width: 6),
          Text(
            label,
            style: TextStyle(
              color: color,
              fontSize: 12,
              fontWeight: FontWeight.w700,
            ),
          ),
        ],
      ),
    );
  }
}

class _DesktopSpeedRateCards extends StatelessWidget {
  const _DesktopSpeedRateCards({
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
      _DesktopSpeedRateCard(
        icon: Icons.arrow_downward_rounded,
        label: completed
            ? strings.speedTestAverageDownload
            : strings.speedTestDownloadRate,
        value: downloadMbps,
        unit: strings.speedTestMbps,
        color: downloadColor,
      ),
      _DesktopSpeedRateCard(
        icon: Icons.arrow_upward_rounded,
        label: completed
            ? strings.speedTestAverageUpload
            : strings.speedTestUploadRate,
        value: uploadMbps,
        unit: strings.speedTestMbps,
        color: uploadColor,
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
          spacing: AppTokens.space12,
          children: [for (final card in cards) Expanded(child: card)],
        );
      },
    );
  }
}

class _DesktopSpeedRateCard extends StatelessWidget {
  const _DesktopSpeedRateCard({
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
    final badgeIconColor =
        ThemeData.estimateBrightnessForColor(color) == Brightness.dark
        ? AppTokens.colorSurface
        : AppTokens.colorDarkBg;
    return Container(
      constraints: const BoxConstraints(minHeight: 60),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.045),
        borderRadius: BorderRadius.circular(AppTokens.radiusMd),
        border: Border.all(color: color.withValues(alpha: 0.24)),
      ),
      child: Row(
        children: [
          Container(
            width: 30,
            height: 30,
            decoration: BoxDecoration(color: color, shape: BoxShape.circle),
            child: Icon(icon, color: badgeIconColor, size: 18),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  label,
                  style: TextStyle(
                    color: theme.colorScheme.onSurfaceVariant,
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 2),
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
                  style: theme.textTheme.headlineSmall?.copyWith(
                    fontSize: 24,
                    fontWeight: FontWeight.w700,
                    height: 1.12,
                    fontFeatures: AppTokens.tabularFontFeatures,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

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
    final hasRates = result != null || telemetry.measuredIntervals > 0;
    final metrics = <(String, String)>[
      (strings.speedTestLocalRtt, formatLatency(rttMs)),
      (
        strings.speedTestTransferred,
        hasRates
            ? '${formatBytes(downloadBytes)} / ${formatBytes(uploadBytes)}'
            : '—',
      ),
      (
        result?.wallElapsedMs == null
            ? strings.speedTestElapsed
            : strings.speedTestActualElapsed,
        elapsedMs > 0 || result != null
            ? '${(elapsedMs / 1000).toStringAsFixed(result?.wallElapsedMs == null ? 1 : 2)} s'
            : '—',
      ),
      if (jitterMs != null)
        (strings.speedTestPathJitter, formatLatency(jitterMs)),
      if (result?.downloadConnectMs case final ms?)
        (strings.speedTestTcpDownload, formatLatency(ms)),
      if (result?.uploadConnectMs case final ms?)
        (strings.speedTestTcpUpload, formatLatency(ms)),
    ];
    return Container(
      key: const Key('node-speedtest-summary'),
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 7),
      decoration: BoxDecoration(
        color: colors.surfaceMuted,
        borderRadius: BorderRadius.circular(AppTokens.radiusMd),
      ),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final scale = MediaQuery.textScalerOf(context).scale(13) / 13;
          final effectiveWidth = constraints.maxWidth / scale;
          final columns = effectiveWidth >= 405
              ? 3
              : effectiveWidth >= 245
              ? 2
              : 1;
          final width = constraints.maxWidth / columns;
          return Wrap(
            runSpacing: AppTokens.space8,
            children: [
              for (final (label, value) in metrics)
                SizedBox(
                  width: width,
                  child: _DesktopSummaryMetric(label: label, value: value),
                ),
            ],
          );
        },
      ),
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
              Text(
                '${strings.speedTestSampledPeak}: ↓ ${_formatSpeedNumber(download)} / ↑ ${_formatSpeedNumber(upload)} ${strings.speedTestMbps}',
                key: const Key('node-speedtest-sampled-peak'),
                style: style,
              ),
              Text(
                strings.speedTestMeasuredIntervals(telemetry.measuredIntervals),
                style: style,
              ),
            ],
          )
        else if (complete)
          Text(strings.speedTestNoLiveSamples, style: style),
        if (!compact) Text(strings.speedTestSamplingHint, style: style),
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
                    Text.rich(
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
  const _DesktopSummaryMetric({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 10),
      child: Column(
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
          const SizedBox(height: 3),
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
      ),
    );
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
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(color: color, fontSize: 12, height: 1.25),
          ),
        ),
      ],
    );
  }
}
