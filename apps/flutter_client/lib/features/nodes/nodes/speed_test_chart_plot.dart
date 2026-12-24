part of '../nodes_page.dart';

typedef _SpeedChartFrame = ({
  double maxSpeed,
  double? revealMs,
  SpeedTestPoint? inspected,
});

/// Only animates the presentation of observed samples. Pointer, touch,
/// keyboard, and assistive actions all read from the same measured timeline.
class _SpeedChartPlot extends StatefulWidget {
  const _SpeedChartPlot({
    required this.samples,
    required this.maxSpeed,
    required this.duration,
    required this.downloadColor,
    required this.uploadColor,
    required this.gridColor,
    required this.strings,
    required this.plotRect,
    required this.painter,
  });

  final List<SpeedTestPoint> samples;
  final double maxSpeed;
  final Duration duration;
  final Color downloadColor;
  final Color uploadColor;
  final Color gridColor;
  final AppStrings strings;
  final Rect Function(Size) plotRect;
  final CustomPainter Function(_SpeedChartFrame) painter;

  @override
  State<_SpeedChartPlot> createState() => _SpeedChartPlotState();
}

class _SpeedChartPlotState extends State<_SpeedChartPlot>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;
  final _focus = FocusNode(debugLabel: 'speed test timeline');
  double _fromMax = 10;
  double _targetMax = 10;
  double? _revealFrom;
  double? _revealTo;
  int? _selectedMs;
  bool _hoverReading = false;

  @override
  void initState() {
    super.initState();
    _fromMax = _targetMax = widget.maxSpeed;
    _controller = AnimationController(
      vsync: this,
      duration: AppTokens.durationChartSampleReveal,
      value: 1,
    );
  }

  double get _progress => AppMotion.curve.transform(_controller.value);
  static double _lerp(double from, double to, double t) =>
      from + (to - from) * t;
  double? get _revealMs =>
      _revealTo == null ? null : _lerp(_revealFrom!, _revealTo!, _progress);
  double get _maxSpeed => _lerp(_fromMax, _targetMax, _progress);

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.disableAnimationsOf(context)) _controller.value = 1;
  }

  @override
  void didUpdateWidget(covariant _SpeedChartPlot oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (identical(widget.samples, oldWidget.samples) &&
        widget.maxSpeed == oldWidget.maxSpeed) {
      return;
    }
    final previous = oldWidget.samples.lastOrNull;
    final next = widget.samples.lastOrNull;
    final oldReveal = _revealMs;
    _revealFrom = null;
    _revealTo = null;
    if (previous != null &&
        next != null &&
        previous.measured &&
        next.measured &&
        next.elapsedMs > previous.elapsedMs) {
      final last = previous.elapsedMs.toDouble();
      _revealFrom = math.min(last, oldReveal ?? last);
      _revealTo = next.elapsedMs.toDouble();
    }
    if (!widget.samples.any((point) => point.measured)) {
      _selectedMs = null;
      _fromMax = _targetMax = widget.maxSpeed;
      _controller.value = 1;
      return;
    }
    _fromMax = _maxSpeed;
    _targetMax = widget.maxSpeed;
    if (MediaQuery.disableAnimationsOf(context)) {
      _controller.value = 1;
    } else if (_revealTo != null || oldWidget.maxSpeed != widget.maxSpeed) {
      _controller.forward(from: 0);
    }
  }

  @override
  void dispose() {
    _focus.dispose();
    _controller.dispose();
    super.dispose();
  }

  SpeedTestPoint? get _inspected => widget.samples
      .where((point) => point.measured && point.elapsedMs == _selectedMs)
      .firstOrNull;

  void _select(int? ms, {bool hover = false}) {
    if (_selectedMs == ms && _hoverReading == hover) return;
    setState(() {
      _selectedMs = ms;
      _hoverReading = hover;
    });
  }

  void _inspect(Offset point, Rect plot, {bool hover = false}) {
    if (!plot.contains(point)) {
      if (hover && _hoverReading) _select(null);
      return;
    }
    final ms =
        ((point.dx - plot.left) / plot.width * widget.duration.inMilliseconds)
            .round();
    var tolerance = 350;
    int? selected;
    for (final sample in widget.samples) {
      final distance = (sample.elapsedMs - ms).abs();
      if (distance <= tolerance) {
        tolerance = distance;
        // The nearest gap is not a sample and must never become a reading.
        selected = sample.measured ? sample.elapsedMs : null;
      }
    }
    _select(selected, hover: hover);
  }

  SpeedTestPoint? _neighbor(int step, {bool edge = false}) {
    final samples = widget.samples.where((point) => point.measured).toList();
    if (samples.isEmpty) return null;
    final current = samples.indexWhere((e) => e.elapsedMs == _selectedMs);
    final index = edge || current < 0
        ? (step > 0 ? 0 : samples.length - 1)
        : (current + step).clamp(0, samples.length - 1);
    return samples[index];
  }

  void _move(int step, {bool edge = false}) {
    if (_neighbor(step, edge: edge) case final sample?) {
      _select(sample.elapsedMs);
    }
  }

  String _caption(SpeedTestPoint sample) =>
      '${(sample.elapsedMs / 1000).toStringAsFixed(1)} s';

  String _reading(SpeedTestPoint sample) {
    final strings = widget.strings;
    return '${_caption(sample)}, '
        '${strings.speedTestDownload}: ${_formatSpeedNumber(sample.downloadMbps)} ${strings.speedTestMbps}, '
        '${strings.speedTestUpload}: ${_formatSpeedNumber(sample.uploadMbps)} ${strings.speedTestMbps}';
  }

  KeyEventResult _onKey(FocusNode _, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    switch (event.logicalKey) {
      case LogicalKeyboardKey.arrowLeft:
        _move(-1);
      case LogicalKeyboardKey.arrowRight:
        _move(1);
      case LogicalKeyboardKey.home:
        _move(1, edge: true);
      case LogicalKeyboardKey.end:
        _move(-1, edge: true);
      case LogicalKeyboardKey.escape when _selectedMs != null && !_hoverReading:
        _select(null);
      default:
        return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    final inspected = _inspected;
    final ready = widget.samples.any((point) => point.measured);
    final strings = widget.strings;
    final theme = Theme.of(context);
    final next = _neighbor(1);
    final previous = _neighbor(-1);
    return Semantics(
      container: true,
      label: strings.speedTestTimeline,
      value: inspected == null ? null : _reading(inspected),
      increasedValue: inspected == null || next == null ? null : _reading(next),
      decreasedValue: inspected == null || previous == null
          ? null
          : _reading(previous),
      onIncrease: next == null || next == inspected ? null : () => _move(1),
      onDecrease: previous == null || previous == inspected
          ? null
          : () => _move(-1),
      child: Focus(
        key: const Key('speed-chart-focus'),
        focusNode: _focus,
        canRequestFocus: ready,
        onKeyEvent: _onKey,
        onFocusChange: (_) => setState(() {}),
        child: LayoutBuilder(
          builder: (context, constraints) {
            final size = constraints.biggest;
            final plot = widget.plotRect(size);
            final readoutWidth = math.min(
              240.0,
              math.max(0.0, size.width - 16),
            );
            final selectedX = inspected == null
                ? 0.0
                : plot.left +
                      plot.width *
                          inspected.elapsedMs /
                          math.max(1, widget.duration.inMilliseconds);
            final readoutLeft =
                (selectedX + readoutWidth + 16 > size.width
                        ? selectedX - readoutWidth - 10
                        : selectedX + 10)
                    .clamp(8.0, math.max(8.0, size.width - readoutWidth - 8))
                    .toDouble();
            return MouseRegion(
              onHover: ready
                  ? (event) => _inspect(event.localPosition, plot, hover: true)
                  : null,
              onExit: (_) {
                if (_hoverReading) _select(null);
              },
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                // Vertical scrolling is still owned by the enclosing dialog.
                onTapUp: ready
                    ? (event) => _inspect(event.localPosition, plot)
                    : null,
                onHorizontalDragUpdate: ready
                    ? (event) => _inspect(event.localPosition, plot)
                    : null,
                excludeFromSemantics: true,
                child: DecoratedBox(
                  position: DecorationPosition.foreground,
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(AppTokens.radiusSm),
                    border: _focus.hasFocus
                        ? Border.all(color: theme.colorScheme.primary, width: 2)
                        : null,
                  ),
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      RepaintBoundary(
                        child: AnimatedBuilder(
                          animation: _controller,
                          builder: (_, _) => CustomPaint(
                            painter: widget.painter((
                              maxSpeed: math.max(
                                _maxSpeed,
                                _observedPeak(
                                  widget.samples,
                                  throughMs: _revealMs,
                                ),
                              ),
                              revealMs: _revealMs,
                              inspected: inspected,
                            )),
                          ),
                        ),
                      ),
                      if (inspected != null)
                        Positioned(
                          left: readoutLeft,
                          width: readoutWidth,
                          top: AppTokens.space10,
                          child: IgnorePointer(
                            child: ExcludeSemantics(
                              child: Align(
                                alignment: AlignmentDirectional.topStart,
                                child: DecoratedBox(
                                  decoration: BoxDecoration(
                                    color: P2WlanColors.of(context)
                                        .surfaceElevated,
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
                                      caption: _caption(inspected),
                                      download: inspected.downloadMbps,
                                      upload: inspected.uploadMbps,
                                      strings: strings,
                                      downloadColor: widget.downloadColor,
                                      uploadColor: widget.uploadColor,
                                      style: theme.textTheme.bodySmall
                                          ?.copyWith(
                                            fontWeight: FontWeight.w600,
                                            fontFeatures:
                                                AppTokens.tabularFontFeatures,
                                          ),
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}

void _drawSpeedInspection(
  Canvas canvas,
  Rect plot,
  SpeedTestPoint? sample,
  int durationMs,
  double maxSpeed,
  Color axis,
  Color download,
  Color upload,
) {
  if (sample == null) return;
  final x = plot.left + plot.width * sample.elapsedMs / durationMs;
  canvas.save();
  canvas.clipRect(plot);
  canvas.drawLine(
    Offset(x, plot.top),
    Offset(x, plot.bottom),
    Paint()
      ..color = axis.withValues(alpha: .58)
      ..strokeWidth = 1.1,
  );
  for (final item in [
    (sample.downloadMbps, download),
    (sample.uploadMbps, upload),
  ]) {
    canvas.drawCircle(
      Offset(x, plot.bottom - plot.height * item.$1 / maxSpeed),
      3.3,
      Paint()..color = item.$2,
    );
  }
  canvas.restore();
}

void _clipMeasuredSpeed(
  Canvas canvas,
  Rect plot,
  int durationMs,
  double? reveal,
) {
  canvas.clipRect(
    reveal == null
        ? plot
        : Rect.fromLTRB(
            plot.left,
            plot.top,
            plot.left + plot.width * reveal.clamp(0, durationMs) / durationMs,
            plot.bottom,
          ),
  );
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

String _speedChartTick(double value) {
  if (value == value.roundToDouble()) return value.toStringAsFixed(0);
  return value >= 1 ? value.toStringAsFixed(1) : value.toStringAsFixed(2);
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
