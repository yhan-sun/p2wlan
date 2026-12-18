part of '../nodes_page.dart';

class _DesktopSpeedTestChart extends StatefulWidget {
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
  State<_DesktopSpeedTestChart> createState() => _DesktopSpeedTestChartState();
}

class _DesktopSpeedTestChartState extends State<_DesktopSpeedTestChart>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;
  int? _inspectionMs;
  double _fromMaxSpeed = 10;
  double _targetMaxSpeed = 10;
  double? _revealFromMs;
  double? _revealToMs;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 134),
      value: 1,
    );
    _fromMaxSpeed = widget.maxSpeed;
    _targetMaxSpeed = widget.maxSpeed;
  }

  double get _progress => AppMotion.curve.transform(_controller.value);
  double? get _revealMs => _revealToMs == null
      ? null
      : _lerp(_revealFromMs!, _revealToMs!, _progress);

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.disableAnimationsOf(context)) _controller.value = 1;
  }

  @override
  void didUpdateWidget(covariant _DesktopSpeedTestChart oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (identical(widget.samples, oldWidget.samples) &&
        widget.maxSpeed == oldWidget.maxSpeed) {
      return;
    }
    final previous = oldWidget.samples.lastOrNull;
    final next = widget.samples.lastOrNull;
    final oldReveal = _revealMs;
    _revealFromMs = null;
    _revealToMs = null;
    if (previous != null &&
        next != null &&
        previous.measured &&
        next.measured &&
        next.elapsedMs > previous.elapsedMs) {
      final last = previous.elapsedMs.toDouble();
      _revealFromMs = math.min(last, oldReveal ?? last);
      _revealToMs = next.elapsedMs.toDouble();
    }
    if (!widget.samples.any((point) => point.measured)) {
      _inspectionMs = null;
      _fromMaxSpeed = widget.maxSpeed;
      _targetMaxSpeed = widget.maxSpeed;
      _controller.value = 1;
      return;
    }
    _fromMaxSpeed = _lerp(_fromMaxSpeed, _targetMaxSpeed, _progress);
    _targetMaxSpeed = widget.maxSpeed;
    if (MediaQuery.disableAnimationsOf(context)) {
      _controller.value = 1;
    } else if (_revealToMs != null || oldWidget.maxSpeed != widget.maxSpeed) {
      _controller.forward(from: 0);
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  SpeedTestPoint? get _inspected {
    for (final point in widget.samples) {
      if (point.elapsedMs == _inspectionMs && point.measured) return point;
    }
    return null;
  }

  void _inspect(double x, Size size) {
    final plot = _desktopPlotRect(size);
    int? selected;
    var tolerance = 350;
    if (x >= plot.left && x <= plot.right) {
      final at = ((x - plot.left) / plot.width * widget.duration.inMilliseconds)
          .round();
      for (final point in widget.samples) {
        final distance = (point.elapsedMs - at).abs();
        if (distance <= tolerance) {
          tolerance = distance;
          selected = point.measured ? point.elapsedMs : null;
        }
      }
    }
    if (selected != _inspectionMs) setState(() => _inspectionMs = selected);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final inspected = _inspected;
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
                text: widget.strings.speedTestTimeline,
                children: [
                  TextSpan(
                    text: '  ·  ${widget.strings.speedTestMbps}',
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
                  color: widget.downloadColor,
                  label: widget.strings.speedTestDownload,
                ),
                const SizedBox(width: 16),
                _ChartLegendItem(
                  color: widget.uploadColor,
                  label: widget.strings.speedTestUpload,
                  dashed: true,
                ),
                const SizedBox(width: AppTokens.space10),
                Tooltip(
                  message: widget.strings.speedTestSamplingHint,
                  waitDuration: const Duration(milliseconds: 350),
                  child: Icon(
                    Icons.info_outline_rounded,
                    size: 15,
                    color: widget.axisColor,
                  ),
                ),
              ],
            ),
          ],
        ),
        const SizedBox(height: 6),
        Container(
          key: const Key('node-speedtest-chart'),
          height: widget.height,
          width: double.infinity,
          padding: const EdgeInsets.fromLTRB(4, 4, 4, 0),
          child: LayoutBuilder(
            builder: (context, constraints) {
              final size = constraints.biggest;
              final plot = _desktopPlotRect(size);
              final readingWidth = math.min(
                240.0,
                math.max(0.0, size.width - 16),
              );
              final inspectedX = inspected == null
                  ? 0.0
                  : plot.left +
                        plot.width *
                            inspected.elapsedMs /
                            widget.duration.inMilliseconds;
              final readingX =
                  (inspectedX + readingWidth + 16 > size.width
                          ? inspectedX - readingWidth - 10
                          : inspectedX + 10)
                      .clamp(8.0, math.max(8.0, size.width - readingWidth - 8))
                      .toDouble();
              return MouseRegion(
                onHover: (event) => _inspect(event.localPosition.dx, size),
                onExit: (_) {
                  if (_inspectionMs != null) {
                    setState(() => _inspectionMs = null);
                  }
                },
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    RepaintBoundary(
                      child: AnimatedBuilder(
                        animation: _controller,
                        builder: (context, _) => CustomPaint(
                          painter: _DesktopSpeedTestChartPainter(
                            samples: widget.samples,
                            // Do not clip a newly measured spike.
                            maxSpeed: math.max(
                              _lerp(_fromMaxSpeed, _targetMaxSpeed, _progress),
                              _observedPeak(
                                widget.samples,
                                throughMs: _revealMs,
                              ),
                            ),
                            tickCeiling: widget.maxSpeed,
                            revealMs: _revealMs,
                            duration: widget.duration,
                            downloadColor: widget.downloadColor,
                            uploadColor: widget.uploadColor,
                            axisColor: widget.axisColor,
                            gridColor: widget.gridColor,
                            inspected: inspected,
                          ),
                        ),
                      ),
                    ),
                    if (inspected != null)
                      Positioned(
                        left: readingX,
                        width: readingWidth,
                        top: 10,
                        child: IgnorePointer(
                          child: Align(
                            alignment: AlignmentDirectional.topStart,
                            child: DecoratedBox(
                              decoration: BoxDecoration(
                                color: P2WlanColors.of(context).surfaceElevated,
                                border: Border.all(color: widget.gridColor),
                                borderRadius: BorderRadius.circular(
                                  AppTokens.radiusSm,
                                ),
                              ),
                              child: Padding(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 9,
                                  vertical: 5,
                                ),
                                child: _SpeedSampleReadout(
                                  key: const Key(
                                    'node-speedtest-chart-reading',
                                  ),
                                  caption:
                                      '${(inspected.elapsedMs / 1000).toStringAsFixed(1)} s',
                                  download: inspected.downloadMbps,
                                  upload: inspected.uploadMbps,
                                  strings: widget.strings,
                                  downloadColor: widget.downloadColor,
                                  uploadColor: widget.uploadColor,
                                  style: theme.textTheme.bodySmall?.copyWith(
                                    fontWeight: FontWeight.w600,
                                    fontFeatures: AppTokens.tabularFontFeatures,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              );
            },
          ),
        ),
      ],
    );
  }

  static double _lerp(double from, double to, double t) {
    return from + (to - from) * t;
  }
}

double _observedPeak(List<SpeedTestPoint> samples, {double? throughMs}) {
  var peak = 0.0;
  for (final sample in samples) {
    if (sample.measured &&
        (throughMs == null || sample.elapsedMs <= throughMs)) {
      peak = math.max(peak, math.max(sample.downloadMbps, sample.uploadMbps));
    }
  }
  return peak;
}

String _desktopTick(double value) {
  if (value == value.roundToDouble()) return value.toStringAsFixed(0);
  return value >= 1 ? value.toStringAsFixed(1) : value.toStringAsFixed(2);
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
    final axisPaint = Paint()
      ..color = axisColor.withValues(alpha: 0.58)
      ..strokeWidth = 1.1;

    for (final tick in SpeedTestCurve.axisTicks(tickCeiling)) {
      // Keep the labels steady as the visible domain animates. A new tick
      // joins only when its actual value has entered the visible plot.
      if (tick > safeMax * (1 + 1e-10)) continue;
      final y = chart.bottom - chart.height * (tick / safeMax).clamp(0, 1);
      canvas.drawLine(Offset(chart.left, y), Offset(chart.right, y), gridPaint);
      _drawText(
        canvas,
        _desktopTick(tick),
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
    final reveal = revealMs;
    canvas.clipRect(
      reveal == null
          ? chart
          : Rect.fromLTRB(
              chart.left,
              chart.top,
              chart.left +
                  chart.width * reveal.clamp(0, durationMs) / durationMs,
              chart.bottom,
            ),
    );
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
    if (inspected case final sample?) {
      final x = chart.left + chart.width * sample.elapsedMs / durationMs;
      canvas.drawLine(Offset(x, chart.top), Offset(x, chart.bottom), axisPaint);
      for (final channel in [
        (sample.downloadMbps, downloadColor),
        (sample.uploadMbps, uploadColor),
      ]) {
        canvas.drawCircle(
          Offset(x, chart.bottom - chart.height * channel.$1 / safeMax),
          3.3,
          Paint()..color = channel.$2,
        );
      }
    }
    canvas.restore();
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

/// Draw only observed intervals. A counter reset or a missing observation
/// breaks the path; zero, when actually measured, is still a valid point.
void _drawMeasuredSpeed(
  Canvas canvas,
  Rect chart,
  List<SpeedTestPoint> samples,
  double scale,
  int durationMs,
  Color color,
  double Function(SpeedTestPoint) reading, {
  bool dashed = false,
}) {
  final path = Path();
  final dots = <Offset>[];
  for (final segment in SpeedTestCurve.segments(samples, reading)) {
    Offset project(double x, double value) => Offset(
      chart.left + chart.width * x.clamp(0, durationMs) / durationMs,
      chart.bottom - chart.height * value.clamp(0, scale) / scale,
    );
    final start = project(segment.points.first.dx, segment.points.first.dy);
    final trace = Path()..moveTo(start.dx, start.dy);
    for (final (first, second, end) in segment.spans) {
      final c1 = project(first.dx, first.dy);
      final c2 = project(second.dx, second.dy);
      final next = project(end.dx, end.dy);
      trace.cubicTo(c1.dx, c1.dy, c2.dx, c2.dy, next.dx, next.dy);
    }
    final end = project(segment.points.last.dx, segment.points.last.dy);
    path.addPath(trace, Offset.zero);
    if (segment.spans.isNotEmpty) {
      final area = Path.from(trace)
        ..lineTo(end.dx, chart.bottom)
        ..lineTo(start.dx, chart.bottom)
        ..close();
      canvas.drawPath(
        area,
        Paint()
          ..shader = LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [
              color.withValues(alpha: 0.19),
              color.withValues(alpha: 0.012),
            ],
          ).createShader(chart),
      );
    }
    dots.add(end);
  }
  final stroke = Paint()
    ..color = color
    ..style = PaintingStyle.stroke
    ..strokeWidth = 2.2
    ..strokeCap = StrokeCap.round
    ..strokeJoin = StrokeJoin.round;
  if (dashed) {
    for (final segment in path.computeMetrics()) {
      for (var start = 0.0; start < segment.length; start += 13) {
        canvas.drawPath(
          segment.extractPath(start, math.min(start + 8, segment.length)),
          stroke,
        );
      }
    }
  } else {
    canvas.drawPath(path, stroke);
  }
  final dot = Paint()..color = color;
  for (final point in dots) {
    canvas.drawCircle(point, 2.8, dot);
  }
}
