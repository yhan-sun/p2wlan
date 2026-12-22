part of '../dashboard_page.dart';

class _InlineNat extends StatelessWidget {
  const _InlineNat({required this.snapshot});

  final DiagnosticsSnapshot snapshot;

  @override
  Widget build(BuildContext context) {
    final strings = AppStringsScope.of(context);
    final profile = snapshot.natProfile;
    if (profile == null) return const SizedBox.shrink();
    final label = strings.natTraversalTypeCompactLabel(
      profile.displayTraversalType,
    );
    return Text(
      'NAT · $label',
      key: const Key('home-inline-nat'),
      style: Theme.of(context).textTheme.bodySmall
          ?.copyWith(color: P2WlanColors.of(context).textSecondary),
    );
  }
}

typedef _TrafficPoint = ({DateTime start, DateTime at, int up, int down});

/// Interval averages from the actual counter deltas. Missing intervals remain
/// empty; a slow but valid sample covers its measured interval, not a dot.
class _NetworkActivity extends StatefulWidget {
  const _NetworkActivity({
    required this.scope,
    required this.store,
    required this.rate,
  });

  final NetworkScopeSnapshot scope;
  final StatusStore store;
  final PeerTransferRate? rate;

  @override
  State<_NetworkActivity> createState() => _NetworkActivityState();
}

class _NetworkActivityState extends State<_NetworkActivity>
    with SingleTickerProviderStateMixin {
  late final _motion = AnimationController(vsync: this, value: 1);
  final _focus = FocusNode(debugLabel: 'traffic timeline');
  bool _keyboardFocused = false;
  List<_TrafficPoint> _points = const [];
  Object? _owner;
  int? _uptime;
  DateTime? _inspection;
  bool _inspectionGap = false;
  bool _hadChart = false;
  double _fromEnd = 0, _toEnd = 0, _fromPeak = 1, _toPeak = 1;
  static const _window = Duration(seconds: 60);

  double get _progress => AppMotion.curve.transform(_motion.value);
  double get _end => _fromEnd + (_toEnd - _fromEnd) * _progress;
  double get _peak => _fromPeak + (_toPeak - _fromPeak) * _progress;

  @override
  void initState() {
    super.initState();
    _observe();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _motion.duration = AppMotion.durationOf(context);
    if (_motion.duration == Duration.zero) _motion.value = 1;
  }

  @override
  void didUpdateWidget(_NetworkActivity oldWidget) {
    super.didUpdateWidget(oldWidget);
    _observe();
  }

  @override
  void dispose() {
    _motion.dispose();
    _focus.dispose();
    super.dispose();
  }

  void _clear() {
    _points = const [];
    _inspection = null;
    _inspectionGap = false;
    _motion.value = 1;
    _fromEnd = _toEnd = 0;
    _fromPeak = _toPeak = 1;
  }

  void _observe() {
    final scope = widget.scope;
    final snapshot = scope.snapshot;
    final rate = widget.rate;
    final at = widget.store.peerTransferSampleAt;
    final start = widget.store.peerTransferIntervalStartAt;
    if (!scope.isPrimary ||
        !scope.isRunning ||
        snapshot == null ||
        !snapshot.hasFreshPeerSnapshot ||
        rate == null ||
        at == null) {
      _clear();
      _owner = null;
      _uptime = null;
      return;
    }
    final owner = (
      widget.store,
      scope.ownerRevision,
      snapshot.networkId,
      snapshot.nodeId,
      snapshot.networkGeneration,
      snapshot.runtimeIncarnation,
      snapshot.processId,
    );
    if (owner != _owner ||
        (_uptime ?? 0) > snapshot.uptimeMs ||
        (_points.isNotEmpty && at.isBefore(_points.last.at))) {
      _clear();
    }
    _owner = owner;
    _uptime = snapshot.uptimeMs;
    if (_points.isNotEmpty && _points.last.at == at) return;
    if (start == null || !at.isAfter(start)) return;
    _hadChart = true;
    final old = _points.lastOrNull;
    final cutoff = at.subtract(_window);
    _points = [
      for (final point in _points.skip(_points.length >= 61 ? 1 : 0))
        if (point.at.isAfter(cutoff)) point,
      (
        start: start,
        at: at,
        up: rate.uploadBytesPerSecond,
        down: rate.downloadBytesPerSecond,
      ),
    ];
    if (_inspected == null) _inspection = null;
    final peak = _points.fold<int>(
      1,
      (value, point) => math.max(value, math.max(point.up, point.down)),
    );
    // Smooth the rolling time window and scale, never the reported values.
    // Interrupted animations start from the currently painted frame.
    final animate =
        old != null &&
        start == old.at &&
        at.difference(old.at) < _window &&
        _motion.duration != null &&
        _motion.duration != Duration.zero;
    _fromEnd = animate ? _end : at.microsecondsSinceEpoch.toDouble();
    _fromPeak = animate ? _peak : peak.toDouble();
    _toEnd = at.microsecondsSinceEpoch.toDouble();
    _toPeak = peak.toDouble();
    if (animate) {
      _motion.forward(from: 0);
    } else {
      _motion.value = 1;
    }
  }

  _TrafficPoint? get _inspected {
    for (final point in _points) {
      if (point.at == _inspection) return point;
    }
    return null;
  }

  void _inspect(double x, double width) {
    DateTime? selected;
    if (width > 0 && x >= 0 && x <= width) {
      final time = _end - _window.inMicroseconds * (1 - x / width);
      for (final point in _points.reversed) {
        if (time >= point.start.microsecondsSinceEpoch &&
            time <= point.at.microsecondsSinceEpoch) {
          selected = point.at;
          break;
        }
      }
    }
    final gap = width > 0 && x >= 0 && x <= width && selected == null;
    if (selected != _inspection || gap != _inspectionGap) {
      setState(() {
        _inspection = selected;
        _inspectionGap = gap;
      });
    }
  }

  void _leave() {
    if (_inspection != null || _inspectionGap) {
      setState(() {
        _inspection = null;
        _inspectionGap = false;
      });
    }
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent || _points.isEmpty) {
      return KeyEventResult.ignored;
    }
    if (event.logicalKey == LogicalKeyboardKey.escape) {
      _leave();
      return KeyEventResult.handled;
    }
    if (event.logicalKey != LogicalKeyboardKey.arrowLeft &&
        event.logicalKey != LogicalKeyboardKey.arrowRight) {
      return KeyEventResult.ignored;
    }
    final index = _points.indexWhere((point) => point.at == _inspection);
    final delta = event.logicalKey == LogicalKeyboardKey.arrowLeft ? -1 : 1;
    final next = index < 0
        ? _points.length - 1
        : (index + delta).clamp(0, _points.length - 1);
    setState(() {
      _inspection = _points[next].at;
      _inspectionGap = false;
    });
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    final strings = AppStringsScope.of(context);
    final colors = P2WlanColors.of(context);
    final style = Theme.of(context).textTheme.bodySmall?.copyWith(
      color: colors.textSecondary,
      fontFeatures: AppTokens.tabularFontFeatures,
    );
    final current = widget.rate;
    if (current == null) {
      final pending = Text(
        strings.homeAwaitingRateSamples,
        key: const Key('home-activity-pending'),
        style: style,
      );
      // A lost sample must clear its live reading immediately, but must not
      // yank the rest of a populated dashboard up and down on every poll.
      if (!_hadChart && !widget.scope.peers.any((peer) => peer.online)) {
        return pending;
      }
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Wrap(
            spacing: AppTokens.space16,
            runSpacing: AppTokens.space4,
            children: [
              for (final (icon, label, color) in [
                ('arrow-up', strings.trafficUpload, colors.direct),
                ('arrow-down', strings.trafficDownload, colors.probing),
              ])
                Row(
                  mainAxisSize: MainAxisSize.min,
                  spacing: AppTokens.space4,
                  children: [
                    DesktopIcon(icon, size: 14, color: color),
                    Text('$label  —', style: style),
                  ],
                ),
              Text(
                formatElapsedTime(_window.inMilliseconds, strings: strings),
                style: style,
              ),
            ],
          ),
          const SizedBox(height: AppTokens.space8),
          DecoratedBox(
            decoration: BoxDecoration(
              color: colors.surfaceMuted.withValues(alpha: .35),
              borderRadius: BorderRadius.circular(6),
            ),
            child: SizedBox(height: 78, child: Center(child: pending)),
          ),
          // Space normally occupied by the timeline labels.
          SizedBox(
            height:
                MediaQuery.textScalerOf(context).scale(12) + AppTokens.space4,
          ),
        ],
      );
    }
    final selected = _inspected;
    final directions = [
      (
        'arrow-up',
        strings.trafficUpload,
        _inspectionGap ? null : selected?.up ?? current.uploadBytesPerSecond,
        colors.direct,
      ),
      (
        'arrow-down',
        strings.trafficDownload,
        _inspectionGap
            ? null
            : selected?.down ?? current.downloadBytesPerSecond,
        colors.probing,
      ),
    ];
    final label = _inspectionGap
        ? strings.unavailable
        : selected == null
        ? formatElapsedTime(_window.inMilliseconds, strings: strings)
        : '${formatDateTime(selected.start)} – ${formatDateTime(selected.at)}';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Wrap(
          spacing: AppTokens.space16,
          runSpacing: AppTokens.space4,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            for (final direction in directions)
              Row(
                mainAxisSize: MainAxisSize.min,
                spacing: AppTokens.space4,
                children: [
                  DesktopIcon(direction.$1, size: 14, color: direction.$4),
                  Flexible(
                    child: LiveReading(
                      identity: formatTransferRate(direction.$3),
                      child: Text(
                        '${direction.$2}  ${formatTransferRate(direction.$3)}',
                        style: style,
                      ),
                    ),
                  ),
                ],
              ),
            Text(label, key: const Key('home-activity-time'), style: style),
          ],
        ),
        if (_points.isNotEmpty) ...[
          const SizedBox(height: AppTokens.space8),
          LayoutBuilder(
            builder: (context, constraints) {
              final width = constraints.maxWidth;
              final last = _points.last.at;
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Focus(
                    key: const Key('home-activity-focus'),
                    focusNode: _focus,
                    onKeyEvent: _onKey,
                    onFocusChange: (focused) {
                      if (!mounted) return;
                      setState(
                        () => _keyboardFocused =
                            focused &&
                            FocusManager.instance.highlightMode ==
                                FocusHighlightMode.traditional,
                      );
                      if (!focused) _leave();
                    },
                    child: MouseRegion(
                      onHover: (event) =>
                          _inspect(event.localPosition.dx, width),
                      onExit: (_) => _leave(),
                      child: GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTapDown: (event) {
                          _focus.requestFocus();
                          _inspect(event.localPosition.dx, width);
                        },
                        onHorizontalDragUpdate: (event) =>
                            _inspect(event.localPosition.dx, width),
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            color: colors.surfaceMuted.withValues(alpha: .35),
                            borderRadius: BorderRadius.circular(6),
                            border: _keyboardFocused
                                ? Border.all(color: colors.direct)
                                : null,
                          ),
                          child: ClipRRect(
                            borderRadius: BorderRadius.circular(6),
                            child: Stack(
                              children: [
                                RepaintBoundary(
                                  child: CustomPaint(
                                    key: const Key('home-activity-plot'),
                                    size: const Size(double.infinity, 78),
                                    painter: _ActivityPainter(
                                      points: _points,
                                      window: _window,
                                      up: colors.direct,
                                      down: colors.probing,
                                      divider: colors.divider,
                                      animation: _motion,
                                      fromEnd: _fromEnd,
                                      toEnd: _toEnd,
                                      fromPeak: _fromPeak,
                                      toPeak: _toPeak,
                                      inspection: selected?.at,
                                    ),
                                  ),
                                ),
                                if (selected != null &&
                                    width >= 260 &&
                                    MediaQuery.textScalerOf(context)
                                            .scale(12) <=
                                        16)
                                  AnimatedBuilder(
                                    animation: _motion,
                                    builder: (context, _) {
                                      const cardWidth = 170.0;
                                      final x =
                                          width *
                                          (1 -
                                              (_end -
                                                      selected
                                                          .at
                                                          .microsecondsSinceEpoch) /
                                                  _window.inMicroseconds);
                                      final left =
                                          (x > width - cardWidth - 12
                                                  ? x - cardWidth - 10
                                                  : x + 10)
                                              .clamp(
                                                4.0,
                                                width - cardWidth - 4,
                                              );
                                      return Positioned(
                                        top: 5,
                                        left: left,
                                        width: cardWidth,
                                        child: IgnorePointer(
                                          child: ExcludeSemantics(
                                            child: DecoratedBox(
                                              key: const Key(
                                                'home-activity-hover',
                                              ),
                                              decoration: BoxDecoration(
                                                color: colors.surfaceElevated,
                                                border: Border.all(
                                                  color: colors.divider,
                                                ),
                                                borderRadius:
                                                    BorderRadius.circular(6),
                                              ),
                                              child: Padding(
                                                padding:
                                                    const EdgeInsets.symmetric(
                                                      horizontal: 8,
                                                      vertical: 4,
                                                    ),
                                                child: Column(
                                                  crossAxisAlignment:
                                                      CrossAxisAlignment.start,
                                                  children: [
                                                    for (final direction
                                                        in directions)
                                                      Row(
                                                        children: [
                                                          DesktopIcon(
                                                            direction.$1,
                                                            size: 13,
                                                            color: direction.$4,
                                                          ),
                                                          const SizedBox(
                                                            width: 5,
                                                          ),
                                                          Expanded(
                                                            child: Text(
                                                              direction.$2,
                                                              style: style,
                                                              overflow:
                                                                  TextOverflow
                                                                      .ellipsis,
                                                            ),
                                                          ),
                                                          Text(
                                                            formatTransferRate(
                                                              direction.$3,
                                                            ),
                                                            style: style,
                                                          ),
                                                        ],
                                                      ),
                                                  ],
                                                ),
                                              ),
                                            ),
                                          ),
                                        ),
                                      );
                                    },
                                  ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: AppTokens.space4),
                  Wrap(
                    alignment: WrapAlignment.spaceBetween,
                    spacing: AppTokens.space8,
                    children: [
                      Text(
                        formatDateTime(last.subtract(_window)),
                        style: style,
                      ),
                      Text(formatDateTime(last), style: style),
                    ],
                  ),
                ],
              );
            },
          ),
        ],
      ],
    );
  }
}

/// Actual interval averages; rounded steps keep changes honest, and the subtle
/// fills make low/sparse traffic visible without invented point samples.
class _ActivityPainter extends CustomPainter {
  _ActivityPainter({
    required this.points,
    required this.window,
    required this.up,
    required this.down,
    required this.divider,
    required this.animation,
    required this.fromEnd,
    required this.toEnd,
    required this.fromPeak,
    required this.toPeak,
    required this.inspection,
  }) : super(repaint: animation);

  final List<_TrafficPoint> points;
  final Duration window;
  final Color up, down, divider;
  final Animation<double> animation;
  final double fromEnd, toEnd, fromPeak, toPeak;
  final DateTime? inspection;

  @override
  void paint(Canvas canvas, Size size) {
    if (points.isEmpty || size.width < 8 || size.height < 12) return;
    final progress = AppMotion.curve.transform(animation.value);
    final end = fromEnd + (toEnd - fromEnd) * progress;
    final peak = fromPeak + (toPeak - fromPeak) * progress;
    final middle = size.height / 2;
    double x(DateTime at) =>
        size.width *
        (1 - (end - at.microsecondsSinceEpoch) / window.inMicroseconds);
    canvas.save();
    canvas.clipRect(Offset.zero & size);
    final rule = Paint()..strokeWidth = 1;
    for (final fraction in [.18, .5, .82]) {
      rule.color = divider.withValues(alpha: fraction == .5 ? 1 : .55);
      canvas.drawLine(
        Offset(0, size.height * fraction),
        Offset(size.width, size.height * fraction),
        rule,
      );
    }
    for (final upload in [true, false]) {
      final color = upload ? up : down;
      final pen = Paint()
        ..color = color
        ..strokeWidth = 1.4
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round
        ..style = PaintingStyle.stroke;
      final fill = Paint()..color = color.withValues(alpha: .12);
      final run = <({double left, double right, double y})>[];
      void drawRun() {
        if (run.isEmpty) return;
        final trace = Path()..moveTo(run.first.left, run.first.y);
        for (var i = 1; i < run.length; i++) {
          final before = run[i - 1];
          final after = run[i];
          // Only round the joint in screen space. Keep plateaus on their
          // measured interval averages; never join across a missing interval.
          final radius = math.min(
            4.0,
            math.min(
              (before.right - before.left) * .25,
              (after.right - after.left) * .25,
            ),
          );
          final edge = after.left;
          trace.lineTo(edge - radius, before.y);
          trace.cubicTo(edge, before.y, edge, after.y, edge + radius, after.y);
        }
        trace.lineTo(run.last.right, run.last.y);
        final area = Path.from(trace)
          ..lineTo(run.last.right, middle)
          ..lineTo(run.first.left, middle)
          ..close();
        canvas.drawPath(area, fill);
        canvas.drawPath(trace, pen);
        run.clear();
      }

      DateTime? previousAt;
      for (final sample in points) {
        final left = x(sample.start);
        final right = x(sample.at);
        if (right < 0 || left > size.width) continue;
        final value = upload ? sample.up : sample.down;
        final y =
            middle +
            (upload ? -1 : 1) * (middle - 5) * (value / peak).clamp(0.0, 1.0);
        if (previousAt != sample.start) drawRun();
        run.add((left: left, right: right, y: y));
        previousAt = sample.at;
      }
      drawRun();
    }
    if (inspection != null) {
      final point = points
          .where((sample) => sample.at == inspection)
          .firstOrNull;
      if (point != null) {
        final left = x(point.start).clamp(0.0, size.width);
        final right = x(point.at).clamp(0.0, size.width);
        final stripe = Paint()..color = divider.withValues(alpha: .28);
        canvas.drawRect(Rect.fromLTRB(left, 0, right, size.height), stripe);
        canvas.drawLine(
          Offset(right, 0),
          Offset(right, size.height),
          Paint()
            ..color = divider
            ..strokeWidth = 1.5,
        );
      }
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(_ActivityPainter old) =>
      points != old.points ||
      window != old.window ||
      up != old.up ||
      down != old.down ||
      divider != old.divider ||
      fromEnd != old.fromEnd ||
      toEnd != old.toEnd ||
      fromPeak != old.fromPeak ||
      toPeak != old.toPeak ||
      inspection != old.inspection;
}
