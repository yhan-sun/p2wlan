part of '../nodes_page.dart';

class _MobileSpeedTestDialogFrame extends StatelessWidget {
  const _MobileSpeedTestDialogFrame({
    required this.strings,
    required this.child,
  });

  final AppStrings strings;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Dialog(
      key: const Key('node-speedtest-dialog'),
      // Starting, finishing and scrolling the test never move the close
      // control. Short viewports scroll the content, not the header.
      alignment: Alignment.topCenter,
      insetPadding: const EdgeInsets.symmetric(
        horizontal: AppTokens.space16,
        vertical: AppTokens.space24,
      ),
      backgroundColor: theme.colorScheme.surface,
      surfaceTintColor: Colors.transparent,
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppTokens.radiusLg),
      ),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 520, maxHeight: 640),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 10, 20, 0),
              child: SizedBox(
                height: 34,
                child: DualRingRibbon(
                  height: 34,
                  compact: true,
                  active: true,
                  startOnMount: true,
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsetsDirectional.fromSTEB(20, 12, 12, 4),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: Container(
                      alignment: AlignmentDirectional.centerStart,
                      constraints: const BoxConstraints(minHeight: 48),
                      child: Semantics(
                        header: true,
                        child: Text(
                          strings.speedTestTitle,
                          style: theme.textTheme.titleMedium?.copyWith(
                            fontSize: 18,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: AppTokens.space8),
                  SizedBox.square(
                    dimension: 48,
                    child: IconButton(
                      tooltip: strings.close,
                      onPressed: () => Navigator.of(context).pop(),
                      icon: const Icon(Icons.close_rounded, size: 20),
                    ),
                  ),
                ],
              ),
            ),
            Flexible(
              child: SingleChildScrollView(
                primary: false,
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
                child: child,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _MobileSpeedTestLinkInfo extends StatelessWidget {
  const _MobileSpeedTestLinkInfo({
    required this.peer,
    required this.path,
    required this.pathColor,
    required this.current,
    required this.strings,
  });

  final PeerSnapshot peer;
  final String path;
  final Color pathColor;
  final bool current;
  final AppStrings strings;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      key: const Key('node-speedtest-link-info'),
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerHighest.withValues(
          alpha: 0.28,
        ),
        borderRadius: BorderRadius.circular(AppTokens.radiusMd),
        border: Border.all(color: theme.colorScheme.outlineVariant),
      ),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final address = _MobileSpeedTestLinkValue(
            icon: Icons.computer_outlined,
            label: strings.virtualIp,
            value: current ? dash(peer.virtualIp) : '—',
          );
          final route = _MobileSpeedTestLinkValue(
            icon: Icons.route_outlined,
            label: strings.path,
            value: path,
            valueColor: pathColor,
          );
          // Give both fields enough room for an IPv4 address or a short
          // translated path. The breakpoint must not react to live labels.
          final textWidth = MediaQuery.textScalerOf(context).scale(14) * 7.2;
          if (constraints.maxWidth < 2 * (18 + 8 + textWidth) + 21) {
            return Column(
              children: [
                address,
                const Divider(height: AppTokens.space16, thickness: 1),
                route,
              ],
            );
          }
          return Row(
            children: [
              Expanded(child: address),
              Container(
                width: 1,
                height: 34,
                margin: const EdgeInsets.symmetric(horizontal: 10),
                color: theme.colorScheme.outlineVariant,
              ),
              Expanded(child: route),
            ],
          );
        },
      ),
    );
  }
}

class _MobileSpeedTestLinkValue extends StatelessWidget {
  const _MobileSpeedTestLinkValue({
    required this.icon,
    required this.label,
    required this.value,
    this.valueColor,
  });

  final IconData icon;
  final String label;
  final String value;
  final Color? valueColor;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Row(
      children: [
        Icon(icon, size: 18, color: theme.colorScheme.onSurfaceVariant),
        const SizedBox(width: 8),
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
              const SizedBox(height: 2),
              Text(
                value,
                style: TextStyle(
                  color: valueColor ?? theme.colorScheme.onSurface,
                  fontSize: 14,
                  fontWeight: FontWeight.w700,
                  fontFeatures: AppTokens.tabularFontFeatures,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _SpeedTestChart extends StatelessWidget {
  const _SpeedTestChart({
    required this.samples,
    required this.maxSpeed,
    required this.duration,
    required this.downloadColor,
    required this.uploadColor,
    required this.strings,
  });

  final List<SpeedTestPoint> samples;
  final double maxSpeed;
  final Duration duration;
  final Color downloadColor;
  final Color uploadColor;
  final AppStrings strings;

  @override
  Widget build(BuildContext context) {
    final latest = samples.lastOrNull;
    final colorScheme = Theme.of(context).colorScheme;
    return LayoutBuilder(
      builder: (context, constraints) {
        final chartHeight = constraints.maxWidth < 320 ? 132.0 : 150.0;
        final legendValueStyle = TextStyle(
          color: colorScheme.onSurface,
          fontSize: 12,
          fontWeight: FontWeight.w700,
          fontFeatures: AppTokens.tabularFontFeatures,
        );
        double legendTextWidth(String text) => TextPainter.computeWidth(
          text: TextSpan(
            text: text,
            style: DefaultTextStyle.of(context).style.merge(legendValueStyle),
          ),
          textScaler: MediaQuery.textScalerOf(context),
          textDirection: Directionality.of(context),
        );
        const legendGap = AppTokens.space12;
        final columnWidth = (constraints.maxWidth - legendGap) / 2;
        // Reserve room for the digits and the unit independent of live values.
        // Only a width or font change can choose a different layout.
        final stackLegends = columnWidth < legendTextWidth('000000');
        final splitUnit =
            (stackLegends ? constraints.maxWidth : columnWidth) <
            legendTextWidth('000000 ${strings.speedTestMbps}');
        final downloadLegend = _SpeedTestLegend(
          color: downloadColor,
          label: strings.speedTestDownload,
          value: latest?.measured == true ? latest!.downloadMbps : null,
          unit: strings.speedTestMbps,
          splitUnit: splitUnit,
          valueStyle: legendValueStyle,
        );
        final uploadLegend = _SpeedTestLegend(
          color: uploadColor,
          label: strings.speedTestUpload,
          value: latest?.measured == true ? latest!.uploadMbps : null,
          unit: strings.speedTestMbps,
          splitUnit: splitUnit,
          valueStyle: legendValueStyle,
        );
        const legendKey = Key('node-speedtest-legend');
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (stackLegends)
              Column(
                key: legendKey,
                crossAxisAlignment: CrossAxisAlignment.start,
                spacing: AppTokens.space8,
                children: [downloadLegend, uploadLegend],
              )
            else
              Row(
                key: legendKey,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(child: downloadLegend),
                  const SizedBox(width: legendGap),
                  Expanded(child: uploadLegend),
                ],
              ),
            const SizedBox(height: AppTokens.space8),
            Container(
              key: const Key('node-speedtest-chart'),
              // Keep the plotting area fixed so the y-axis never makes the
              // dialog jump as the measured speed changes. This compact height
              // also leaves room for the result metrics on phone-sized dialogs.
              height: chartHeight,
              width: double.infinity,
              padding: const EdgeInsets.fromLTRB(4, 4, 4, 0),
              decoration: BoxDecoration(
                color: colorScheme.surfaceContainerHighest.withValues(
                  alpha: 0.32,
                ),
                borderRadius: BorderRadius.circular(AppTokens.radiusMd),
                border: Border.all(color: colorScheme.outlineVariant),
              ),
              child: _SpeedChartPlot(
                samples: samples,
                maxSpeed: maxSpeed,
                duration: duration,
                strings: strings,
                downloadColor: downloadColor,
                uploadColor: uploadColor,
                gridColor: colorScheme.outlineVariant,
                plotRect: _mobilePlotRect,
                painter: (frame) => _SpeedTestChartPainter(
                  samples: samples,
                  maxSpeed: frame.maxSpeed,
                  tickCeiling: maxSpeed,
                  revealMs: frame.revealMs,
                  inspected: frame.inspected,
                  duration: duration,
                  downloadColor: downloadColor,
                  uploadColor: uploadColor,
                  gridColor: colorScheme.outlineVariant,
                  labelColor: colorScheme.onSurfaceVariant,
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}

class _SpeedTestLegend extends StatelessWidget {
  const _SpeedTestLegend({
    required this.color,
    required this.label,
    required this.value,
    required this.unit,
    required this.splitUnit,
    required this.valueStyle,
  });

  final Color color;
  final String label;
  final double? value;
  final String unit;
  final bool splitUnit;
  final TextStyle valueStyle;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final number = value == null ? '—' : _formatSpeedNumber(value!);
    final labelStyle = valueStyle.copyWith(
      color: colorScheme.onSurfaceVariant,
      fontWeight: FontWeight.w600,
    );
    return MergeSemantics(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: 2,
        children: [
          Row(
            children: [
              Container(
                width: 8,
                height: 8,
                decoration: BoxDecoration(color: color, shape: BoxShape.circle),
              ),
              const SizedBox(width: 6),
              Expanded(child: Text(label, style: labelStyle)),
            ],
          ),
          Text(
            splitUnit || value == null ? number : '$number $unit',
            style: valueStyle,
          ),
          if (splitUnit) Text(unit, style: labelStyle),
        ],
      ),
    );
  }
}

Rect _mobilePlotRect(Size size) => Rect.fromLTRB(
  42,
  8,
  math.max(43, size.width - 8),
  math.max(9, size.height - 26),
);

class _SpeedTestChartPainter extends CustomPainter {
  _SpeedTestChartPainter({
    required this.samples,
    required this.maxSpeed,
    required this.tickCeiling,
    required this.revealMs,
    required this.inspected,
    required this.duration,
    required this.downloadColor,
    required this.uploadColor,
    required this.gridColor,
    required this.labelColor,
  });

  final List<SpeedTestPoint> samples;
  final double maxSpeed;
  final double tickCeiling;
  final double? revealMs;
  final SpeedTestPoint? inspected;
  final Duration duration;
  final Color downloadColor;
  final Color uploadColor;
  final Color gridColor;
  final Color labelColor;

  @override
  void paint(Canvas canvas, Size size) {
    final chart = _mobilePlotRect(size);
    final safeMax = maxSpeed.isFinite && maxSpeed > 0 ? maxSpeed : 10.0;
    final gridPaint = Paint()
      ..color = gridColor.withValues(alpha: 0.72)
      ..strokeWidth = 1;
    final axisPaint = Paint()
      ..color = gridColor
      ..strokeWidth = 1.2;

    for (final tick in SpeedTestCurve.axisTicks(tickCeiling)) {
      if (tick > safeMax * (1 + 1e-10)) continue;
      final fraction = (tick / safeMax).clamp(0, 1);
      final y = chart.bottom - chart.height * fraction;
      canvas.drawLine(Offset(chart.left, y), Offset(chart.right, y), gridPaint);
      _drawText(
        canvas,
        _speedChartTick(tick),
        Offset(0, y - 7),
        width: chart.left - 6,
        align: TextAlign.right,
      );
    }
    canvas.drawLine(
      Offset(chart.left, chart.top),
      Offset(chart.left, chart.bottom),
      axisPaint,
    );
    canvas.drawLine(
      Offset(chart.left, chart.bottom),
      Offset(chart.right, chart.bottom),
      axisPaint,
    );

    final durationMs = math.max(1, duration.inMilliseconds);
    for (var index = 0; index <= 2; index++) {
      final fraction = index / 2;
      final x = chart.left + chart.width * fraction;
      final seconds = durationMs * fraction / 1000;
      _drawText(
        canvas,
        '${seconds.toStringAsFixed(seconds == seconds.roundToDouble() ? 0 : 1)}s',
        Offset(
          index == 0
              ? x
              : index == 2
              ? x - 44
              : x - 22,
          chart.bottom + 6,
        ),
        width: 44,
        align: index == 0
            ? TextAlign.left
            : index == 2
            ? TextAlign.right
            : TextAlign.center,
      );
    }

    canvas.save();
    _clipMeasuredSpeed(canvas, chart, durationMs, revealMs);
    _drawMeasuredSpeed(
      canvas,
      chart,
      samples,
      safeMax,
      durationMs,
      downloadColor,
      (sample) => sample.downloadMbps,
    );
    _drawMeasuredSpeed(
      canvas,
      chart,
      samples,
      safeMax,
      durationMs,
      uploadColor,
      (sample) => sample.uploadMbps,
      dashed: true,
    );
    canvas.restore();
    _drawSpeedInspection(
      canvas,
      chart,
      inspected,
      durationMs,
      safeMax,
      labelColor,
      downloadColor,
      uploadColor,
    );
  }

  void _drawText(
    Canvas canvas,
    String text,
    Offset offset, {
    required double width,
    required TextAlign align,
  }) {
    final painter = TextPainter(
      text: TextSpan(
        text: text,
        style: TextStyle(
          color: labelColor,
          fontFamily: AppTokens.primaryFontFamily,
          fontFamilyFallback: AppTokens.fontFamilyFallback,
          fontSize: 9,
          fontWeight: FontWeight.w600,
          fontFeatures: AppTokens.tabularFontFeatures,
        ),
      ),
      textDirection: TextDirection.ltr,
      textAlign: align,
      maxLines: 1,
    )..layout(maxWidth: width);
    painter.paint(canvas, offset);
    painter.dispose();
  }

  @override
  bool shouldRepaint(covariant _SpeedTestChartPainter old) =>
      !identical(samples, old.samples) ||
      maxSpeed != old.maxSpeed ||
      tickCeiling != old.tickCeiling ||
      revealMs != old.revealMs ||
      inspected != old.inspected ||
      duration != old.duration ||
      downloadColor != old.downloadColor ||
      uploadColor != old.uploadColor ||
      gridColor != old.gridColor ||
      labelColor != old.labelColor;
}

class _SpeedTestMessage extends StatelessWidget {
  const _SpeedTestMessage({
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
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(icon, size: 19, color: color),
        const SizedBox(width: 9),
        Expanded(
          child: Text(
            message,
            style: TextStyle(color: color, fontSize: 13, height: 1.35),
          ),
        ),
      ],
    );
  }
}

class _SpeedTestResult extends StatelessWidget {
  const _SpeedTestResult({
    required this.result,
    required this.latencyMs,
    required this.strings,
  });

  final SpeedTestResult result;
  final int? latencyMs;
  final AppStrings strings;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        if (constraints.maxWidth < 400) {
          return Column(
            children: [
              Row(
                children: [
                  Expanded(
                    child: _MobileSpeedTestMetric(
                      label: strings.latency,
                      value: formatLatency(latencyMs),
                    ),
                  ),
                  const SizedBox(width: AppTokens.space8),
                  Expanded(
                    child: _MobileSpeedTestMetric(
                      label: strings.speedTestDownload,
                      value: '${result.downloadMbps.toStringAsFixed(1)} Mbps',
                    ),
                  ),
                ],
              ),
              const SizedBox(height: AppTokens.space8),
              Row(
                children: [
                  Expanded(
                    child: _MobileSpeedTestMetric(
                      label: strings.speedTestUpload,
                      value: '${result.uploadMbps.toStringAsFixed(1)} Mbps',
                    ),
                  ),
                  const SizedBox(width: AppTokens.space8),
                  Expanded(
                    child: _MobileSpeedTestMetric(
                      label: strings.speedTestTransferred,
                      value:
                          '${formatBytes(result.downloadBytes)} / ${formatBytes(result.uploadBytes)}',
                      detail:
                          '${strings.speedTestElapsed}: ${formatDuration(Duration(milliseconds: result.durationMs))}',
                    ),
                  ),
                ],
              ),
            ],
          );
        }
        return Wrap(
          spacing: 18,
          runSpacing: 2,
          children: [
            MetricTile(
              label: strings.latency,
              value: formatLatency(latencyMs),
              minWidth: 100,
              maxWidth: 130,
            ),
            MetricTile(
              label: strings.speedTestDownload,
              value: '${result.downloadMbps.toStringAsFixed(1)} Mbps',
              minWidth: 130,
              maxWidth: 180,
            ),
            MetricTile(
              label: strings.speedTestUpload,
              value: '${result.uploadMbps.toStringAsFixed(1)} Mbps',
              minWidth: 130,
              maxWidth: 180,
            ),
            MetricTile(
              label: strings.speedTestTransferred,
              value:
                  '${formatBytes(result.downloadBytes)} / ${formatBytes(result.uploadBytes)}',
              detail:
                  '${strings.speedTestElapsed}: ${formatDuration(Duration(milliseconds: result.durationMs))}',
              minWidth: 200,
              maxWidth: 260,
            ),
          ],
        );
      },
    );
  }
}

class _MobileSpeedTestMetric extends StatelessWidget {
  const _MobileSpeedTestMetric({
    required this.label,
    required this.value,
    this.detail,
  });

  final String label;
  final String value;
  final String? detail;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(right: 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            style: TextStyle(
              color: colorScheme.onSurfaceVariant,
              fontSize: 11,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 3),
          Text(
            value,
            style: TextStyle(
              color: colorScheme.onSurface,
              fontSize: 13,
              fontWeight: FontWeight.w700,
              fontFeatures: AppTokens.tabularFontFeatures,
            ),
          ),
          if (detail != null) ...[
            const SizedBox(height: 2),
            Text(
              detail!,
              style: TextStyle(
                color: colorScheme.onSurfaceVariant,
                fontSize: 10,
                fontWeight: FontWeight.w500,
                fontFeatures: AppTokens.tabularFontFeatures,
              ),
            ),
          ],
        ],
      ),
    );
  }
}
