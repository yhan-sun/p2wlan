part of '../nodes_page.dart';

class _DesktopSpeedTestChart extends StatelessWidget {
  const _DesktopSpeedTestChart({
    required this.samples,
    required this.maxSpeed,
    required this.duration,
    required this.height,
    required this.downloadColor,
    required this.uploadColor,
    required this.axisColor,
    required this.gridColor,
    required this.strings,
  });

  final List<SpeedTestPoint> samples;
  final double maxSpeed;
  final Duration duration;
  final double height;
  final Color downloadColor;
  final Color uploadColor;
  final Color axisColor;
  final Color gridColor;
  final AppStrings strings;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Wrap(
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: AppTokens.space12,
          runSpacing: AppTokens.space6,
          children: [
            Text.rich(
              TextSpan(
                text: strings.speedTestTimeline,
                children: [
                  TextSpan(
                    text: '  ·  ${strings.speedTestMbps}',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
              style: theme.textTheme.labelLarge?.copyWith(
                fontWeight: FontWeight.w600,
              ),
            ),
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                _ChartLegendItem(
                  color: downloadColor,
                  label: strings.speedTestDownload,
                ),
                const SizedBox(width: 16),
                _ChartLegendItem(
                  color: uploadColor,
                  label: strings.speedTestUpload,
                  dashed: true,
                ),
                const SizedBox(width: AppTokens.space10),
                Tooltip(
                  message: strings.speedTestSamplingHint,
                  waitDuration: const Duration(milliseconds: 350),
                  child: Icon(
                    Icons.info_outline_rounded,
                    size: 15,
                    color: axisColor,
                  ),
                ),
              ],
            ),
          ],
        ),
        const SizedBox(height: 6),
        Container(
          key: const Key('node-speedtest-chart'),
          height: height,
          width: double.infinity,
          padding: const EdgeInsets.fromLTRB(4, 4, 4, 0),
          child: _SpeedChartPlot(
            samples: samples,
            maxSpeed: maxSpeed,
            duration: duration,
            strings: strings,
            downloadColor: downloadColor,
            uploadColor: uploadColor,
            gridColor: gridColor,
            plotRect: _desktopPlotRect,
            painter: (frame) => _DesktopSpeedTestChartPainter(
              samples: samples,
              maxSpeed: frame.maxSpeed,
              tickCeiling: maxSpeed,
              revealMs: frame.revealMs,
              inspected: frame.inspected,
              duration: duration,
              downloadColor: downloadColor,
              uploadColor: uploadColor,
              axisColor: axisColor,
              gridColor: gridColor,
            ),
          ),
        ),
      ],
    );
  }
}

Rect _desktopPlotRect(Size size) => Rect.fromLTRB(
  48,
  8,
  math.max(49, size.width - 12),
  math.max(9, size.height - 28),
);

class _ChartLegendItem extends StatelessWidget {
  const _ChartLegendItem({
    required this.color,
    required this.label,
    this.dashed = false,
  });

  final Color color;
  final String label;
  final bool dashed;

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (dashed)
          Row(
            mainAxisSize: MainAxisSize.min,
            spacing: 3,
            children: [_line(7), _line(7)],
          )
        else
          _line(17),
        const SizedBox(width: 6),
        Text(
          label,
          style: TextStyle(
            color: Theme.of(context).colorScheme.onSurfaceVariant,
            fontSize: 12,
            fontWeight: FontWeight.w600,
          ),
        ),
      ],
    );
  }

  Widget _line(double width) => Container(
    width: width,
    height: 2.5,
    decoration: BoxDecoration(
      color: color,
      borderRadius: BorderRadius.circular(2),
    ),
  );
}

class _DesktopSpeedTestChartPainter extends CustomPainter {
  _DesktopSpeedTestChartPainter({
    required this.samples,
    required this.maxSpeed,
    required this.tickCeiling,
    required this.duration,
    required this.downloadColor,
    required this.uploadColor,
    required this.axisColor,
    required this.gridColor,
    this.inspected,
    this.revealMs,
  });

  final List<SpeedTestPoint> samples;
  final double maxSpeed;
  final double tickCeiling;
  final Duration duration;
  final Color downloadColor;
  final Color uploadColor;
  final Color axisColor;
  final Color gridColor;
  final SpeedTestPoint? inspected;
  final double? revealMs;

  @override
  void paint(Canvas canvas, Size size) {
    final chart = _desktopPlotRect(size);
    final safeMax = maxSpeed.isFinite && maxSpeed > 0 ? maxSpeed : 10.0;
    final gridPaint = Paint()
      ..color = gridColor.withValues(alpha: 0.62)
      ..strokeWidth = 1;

    for (final tick in SpeedTestCurve.axisTicks(tickCeiling)) {
      // Keep the labels steady as the visible domain animates. A new tick
      // joins only when its actual value has entered the visible plot.
      if (tick > safeMax * (1 + 1e-10)) continue;
      final y = chart.bottom - chart.height * (tick / safeMax).clamp(0, 1);
      canvas.drawLine(Offset(chart.left, y), Offset(chart.right, y), gridPaint);
      _drawText(
        canvas,
        _speedChartTick(tick),
        Offset(0, y - 7),
        width: chart.left - 8,
        align: TextAlign.right,
      );
    }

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
              ? x - 48
              : x - 24,
          chart.bottom + 7,
        ),
        width: 48,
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
      axisColor,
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
          color: axisColor,
          fontFamily: AppTokens.primaryFontFamily,
          fontFamilyFallback: AppTokens.fontFamilyFallback,
          fontSize: 10,
          fontWeight: FontWeight.w500,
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
  bool shouldRepaint(covariant _DesktopSpeedTestChartPainter old) =>
      !identical(old.samples, samples) ||
      old.maxSpeed != maxSpeed ||
      old.tickCeiling != tickCeiling ||
      old.duration != duration ||
      old.downloadColor != downloadColor ||
      old.uploadColor != uploadColor ||
      old.axisColor != axisColor ||
      old.gridColor != gridColor ||
      old.inspected != inspected ||
      old.revealMs != revealMs;
}
