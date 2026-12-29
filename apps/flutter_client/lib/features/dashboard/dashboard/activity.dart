part of '../dashboard_page.dart';

typedef _TrafficPoint = ({DateTime start, DateTime at, int up, int down});

/// Sub-sample timestamp jitter is not a missing interval. Active polling
/// samples about once a second and true missing/expired intervals leave at
/// least one poll uncovered, so a small tolerance keeps pivot rounding and
/// clock jitter contiguous without bridging real gaps.
const _trafficJitterTolerance = Duration(milliseconds: 100);

bool _trafficIntervalsContiguous(DateTime previousEnd, DateTime nextStart) =>
    nextStart.difference(previousEnd) <= _trafficJitterTolerance;

const _trafficPlotInset = 7.0;

/// Interval averages from the actual counter deltas. Missing intervals remain
/// empty; a slow but valid sample covers its measured interval, not a dot.
class _NetworkActivity extends StatefulWidget {
  const _NetworkActivity({
    super.key,
    required this.scope,
    required this.store,
    required this.rate,
    this.ignoreSampleAtOrBefore,
    this.homeDesign = false,
    this.detailsDesign = false,
    this.chartHeight,
  });

  final NetworkScopeSnapshot scope;
  final StatusStore store;
  final PeerTransferRate? rate;
  final bool homeDesign;
  final bool detailsDesign;
  final double? chartHeight;

  /// A sample already in the store at or before this instant predates the
  /// current activity scope/session/network generation and must not seed a
  /// new graph after a reset.
  final DateTime? ignoreSampleAtOrBefore;

  @override
  State<_NetworkActivity> createState() => _NetworkActivityState();
}

class _NetworkActivityState extends State<_NetworkActivity>
    with SingleTickerProviderStateMixin {
  late final _motion = AnimationController(vsync: this, value: 1);
  final _focus = FocusNode(debugLabel: 'traffic timeline');
  bool _keyboardFocused = false;
  bool _keyboardInspection = false;
  List<_TrafficPoint> _points = const [];
  Object? _baseOwner;
  Object? _owner;
  int? _uptime;
  DateTime? _inspection;
  bool _inspectionGap = false;
  double _fromEnd = 0, _toEnd = 0, _fromPeak = 1, _toPeak = 1;
  static const _window = Duration(seconds: 60);
  static const _chartHeight = 88.0;
  double _axisCeiling(int bytes) {
    const kb = 1024.0;
    final unit = bytes >= kb * kb * kb
        ? kb * kb * kb
        : bytes >= kb * kb
        ? kb * kb
        : kb;
    final value = math.max(1.0, bytes / unit);
    final magnitude = math
        .pow(10, (math.log(value) / math.ln10).floor())
        .toDouble();
    final step = value / magnitude;
    return (step <= 1
            ? 1
            : step <= 2
            ? 2
            : step <= 5
            ? 5
            : 10) *
        magnitude *
        unit;
  }

  double get _progress => AppMotion.curve.transform(_motion.value);
  double get _end => _fromEnd + (_toEnd - _fromEnd) * _progress;
  double get _peak => _fromPeak + (_toPeak - _fromPeak) * _progress;

  @override
  void initState() {
    super.initState();
    widget.store.peerTrafficActivity.addListener(_onTrafficActivity);
    _observe();
  }

  void _onTrafficActivity() {
    if (!mounted) return;
    setState(_observe);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _motion.duration = MediaQuery.disableAnimationsOf(context)
        ? Duration.zero
        : AppTokens.durationChartWindow;
    if (_motion.duration == Duration.zero) _motion.value = 1;
  }

  @override
  void didUpdateWidget(_NetworkActivity oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.store != widget.store) {
      oldWidget.store.peerTrafficActivity.removeListener(_onTrafficActivity);
      widget.store.peerTrafficActivity.addListener(_onTrafficActivity);
    }
    _observe();
  }

  @override
  void dispose() {
    widget.store.peerTrafficActivity.removeListener(_onTrafficActivity);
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
    final store = widget.store;
    if (!scope.isPrimary) {
      _clear();
      _baseOwner = null;
      _owner = null;
      _uptime = null;
      return;
    }
    final baseOwner = (
      store,
      scope.id,
      scope.roomId,
      scope.profileId,
      scope.name,
      scope.ownerRevision,
      store.sessionRevision,
    );
    if (_baseOwner != null && _baseOwner != baseOwner) {
      _clear();
      _owner = null;
      _uptime = null;
    }
    _baseOwner = baseOwner;
    if (snapshot != null) {
      final owner = (
        store,
        scope.id,
        scope.roomId,
        scope.profileId,
        scope.ownerRevision,
        store.sessionRevision,
        snapshot.networkId,
        snapshot.nodeId,
        snapshot.networkGeneration,
        snapshot.runtimeIncarnation,
        snapshot.processId,
      );
      if (_owner != null && _owner != owner) {
        _clear();
        _uptime = null;
      }
      if (_uptime != null && snapshot.uptimeMs < _uptime!) {
        _clear();
      }
      _owner = owner;
      _uptime = snapshot.uptimeMs;
    }
    final fresh =
        scope.isRunning &&
        snapshot != null &&
        snapshot.hasFreshPeerSnapshot &&
        !store.snapshotStale &&
        !store.statusSnapshotTimedOut;
    if (!fresh) {
      // Keep prior samples for the same owner while the rate is unavailable
      // or stale. Current readings stay unknown and no fake point is added.
      return;
    }
    final rate = widget.rate;
    final at = store.peerTransferSampleAt;
    final start = store.peerTransferIntervalStartAt;
    if (rate == null || at == null || start == null || !at.isAfter(start)) {
      return;
    }
    final floor = widget.ignoreSampleAtOrBefore;
    if (floor != null && !at.isAfter(floor)) return;
    if (_points.isNotEmpty && !at.isAfter(_points.last.at)) {
      // Duplicate or tiny out-of-order jitter is ignored; owner, uptime and
      // generation resets above already clear real session boundaries.
      if (_points.last.at.difference(at) <= _trafficJitterTolerance) return;
      _clear();
    }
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
    if (_inspection != null && _inspected == null) {
      _inspection = null;
      _inspectionGap = false;
    }
    final observedPeak = _points.fold<int>(
      1,
      (value, point) => math.max(value, math.max(point.up, point.down)),
    );
    final peak = _axisCeiling(observedPeak);
    // Smooth the rolling time window and scale, never the reported values.
    // Interrupted animations start from the currently painted frame.
    final animate =
        old != null &&
        start == old.at &&
        at.difference(old.at) < _window &&
        _motion.duration != null &&
        _motion.duration != Duration.zero;
    _fromEnd = animate ? _end : at.microsecondsSinceEpoch.toDouble();
    _fromPeak = animate ? _peak : peak;
    _toEnd = at.microsecondsSinceEpoch.toDouble();
    _toPeak = peak;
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
    final plotWidth = width - _trafficPlotInset * 2;
    if (plotWidth > 0 && x >= 0 && x <= width) {
      final clamped = x.clamp(_trafficPlotInset, width - _trafficPlotInset);
      final fraction = (clamped - _trafficPlotInset) / plotWidth;
      final time = _end - _window.inMicroseconds * (1 - fraction);
      for (final point in _points.reversed) {
        if (time >= point.start.microsecondsSinceEpoch &&
            time <= point.at.microsecondsSinceEpoch) {
          selected = point.at;
          break;
        }
      }
    }
    final gap = plotWidth > 0 && x >= 0 && x <= width && selected == null;
    if (selected != _inspection ||
        gap != _inspectionGap ||
        _keyboardInspection) {
      setState(() {
        _inspection = selected;
        _inspectionGap = gap;
        _keyboardInspection = false;
      });
    }
  }

  void _leave() {
    if (_inspection != null || _inspectionGap) {
      setState(() {
        _inspection = null;
        _inspectionGap = false;
        _keyboardInspection = false;
      });
    }
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if ((event is! KeyDownEvent && event is! KeyRepeatEvent) ||
        _points.isEmpty) {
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
      _keyboardInspection = true;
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
    final sampleAt = widget.store.peerTransferSampleAt;
    final floor = widget.ignoreSampleAtOrBefore;
    final effectiveRate =
        floor != null && sampleAt != null && !sampleAt.isAfter(floor)
        ? null
        : widget.rate;
    final state = _trafficRateState(
      scope: widget.scope,
      store: widget.store,
      rate: effectiveRate,
      hasHistory: _points.isNotEmpty,
    );
    final measured = state == _TrafficRateState.measured;
    final current = measured ? effectiveRate : null;
    final selected = _inspected;
    final designMode = widget.homeDesign || widget.detailsDesign;
    final stateMessage = _trafficRateStateMessage(strings, state);
    final effectiveStateMessage =
        widget.homeDesign &&
            _points.isEmpty &&
            widget.scope.peers.isEmpty &&
            (state == _TrafficRateState.unavailable ||
                state == _TrafficRateState.noSample)
        ? firstCopy(strings, 'awaitingSamples')
        : stateMessage;
    final stateBadge = Semantics(
      liveRegion: true,
      child: Text(
        effectiveStateMessage,
        key: const Key('home-activity-pending'),
        style: style?.copyWith(color: colors.textSecondary),
      ),
    );
    final chartHeight = widget.chartHeight ?? _chartHeight;
    final counters = widget.scope.snapshot == null
        ? null
        : TrafficCounters.fromSnapshot(widget.scope.snapshot!);
    return LayoutBuilder(
      builder: (context, constraints) {
        final textScale = MediaQuery.textScalerOf(context).scale(12) / 12;
        final showAxis = !designMode && constraints.maxWidth >= 255 * textScale;
        final axisWidth = showAxis ? 72 * textScale : 0.0;
        final width = constraints.maxWidth - axisWidth;
        final showOverlay = width >= 245 && textScale <= 1.35;
        final inlineInspection = !showOverlay || _keyboardInspection;
        final directions = [
          (
            'arrow-up',
            strings.trafficUpload,
            _inspectionGap
                ? null
                : (inlineInspection ? selected?.up : null) ??
                      current?.uploadBytesPerSecond,
            colors.direct,
          ),
          (
            'arrow-down',
            strings.trafficDownload,
            _inspectionGap
                ? null
                : (inlineInspection ? selected?.down : null) ??
                      current?.downloadBytesPerSecond,
            colors.probing,
          ),
        ];
        final label = _inspectionGap
            ? strings.unavailable
            : selected != null && inlineInspection
            ? '${formatDateTime(selected.start)} – ${formatDateTime(selected.at)}'
            : strings.homeTrafficLastMinute;
        final chartReady = _points.isNotEmpty;
        final footerHeight =
            MediaQuery.textScalerOf(context).scale(12) * 1.35 +
            AppTokens.space2;
        final ratesWrap = Wrap(
          spacing: designMode ? 28 : AppTokens.space16,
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
                      child: Text.rich(
                        TextSpan(
                          text: '${direction.$2}  ',
                          children: [
                            TextSpan(
                              text: formatTransferRate(direction.$3),
                              style: style?.copyWith(
                                color: colors.textPrimary,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ],
                        ),
                        style: style,
                      ),
                    ),
                  ),
                ],
              ),
            if (!designMode && chartReady)
              Text(label, key: const Key('home-activity-time'), style: style),
            if (!designMode && !chartReady) stateBadge,
          ],
        );
        final sessionTotal = Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              firstCopy(strings, 'currentSession'),
              style: style?.copyWith(color: colors.textSecondary),
            ),
            const SizedBox(width: AppTokens.space8),
            Text(
              formatOptionalBytes(counters?.totalBytes),
              key: const Key('home-traffic-current-total'),
              style: style?.copyWith(
                color: colors.textPrimary,
                fontWeight: FontWeight.w500,
                fontFeatures: AppTokens.tabularFontFeatures,
              ),
            ),
          ],
        );
        final sessionSplit = Wrap(
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: AppTokens.space8,
          runSpacing: AppTokens.space2,
          children: [
            Text(
              firstCopy(strings, 'currentSession'),
              style: style?.copyWith(color: colors.textSecondary),
            ),
            Text(
              '${strings.trafficUpload} ${formatOptionalBytes(counters?.uploadBytes)}    ${strings.trafficDownload} ${formatOptionalBytes(counters?.downloadBytes)}',
              style: style?.copyWith(
                color: colors.textSecondary,
                fontFeatures: AppTokens.tabularFontFeatures,
              ),
            ),
          ],
        );
        if (widget.homeDesign && !chartReady) {
          return KeyedSubtree(
            key: ValueKey('home-activity-state-${state.name}'),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [stateBadge, const SizedBox(height: 19), sessionSplit],
            ),
          );
        }
        return KeyedSubtree(
          key: ValueKey('home-activity-state-${state.name}'),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (widget.homeDesign)
                Wrap(
                  alignment: WrapAlignment.spaceBetween,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  spacing: AppTokens.space12,
                  runSpacing: AppTokens.space4,
                  children: [ratesWrap, if (chartReady) sessionTotal],
                )
              else if (widget.detailsDesign)
                ratesWrap
              else
                ratesWrap,
              if (chartReady) ...[
                SizedBox(height: widget.detailsDesign ? 0 : AppTokens.space6),
                SizedBox(
                  height: chartHeight,
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      SizedBox(
                        width: width,
                        child: Stack(
                          children: [
                            Opacity(
                              opacity: measured ? 1 : .55,
                              child: _timeline(
                                context,
                                width,
                                selected,
                                showOverlay,
                                style,
                                strings,
                                colors,
                                statusMessage: measured ? null : stateMessage,
                              ),
                            ),
                            if (!measured)
                              Positioned.fill(
                                child: IgnorePointer(
                                  child: Center(
                                    child: DecoratedBox(
                                      decoration: BoxDecoration(
                                        color: colors.surfaceElevated
                                            .withValues(alpha: .9),
                                        borderRadius: BorderRadius.circular(4),
                                      ),
                                      child: Padding(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 10,
                                          vertical: 4,
                                        ),
                                        child: stateBadge,
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),
                      if (showAxis)
                        SizedBox(
                          width: axisWidth,
                          height: chartHeight,
                          child: Padding(
                            padding: const EdgeInsetsDirectional.only(start: 8),
                            child: Column(
                              mainAxisAlignment: MainAxisAlignment.spaceBetween,
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                for (final value in [_toPeak, _toPeak / 2, 0.0])
                                  Text(
                                    formatTransferRate(value.round()),
                                    style: style?.copyWith(
                                      color: colors.textMuted,
                                      fontSize: 10,
                                    ),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                              ],
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
                SizedBox(height: widget.detailsDesign ? 6 : AppTokens.space2),
                SizedBox(
                  height: footerHeight,
                  child: Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: SizedBox(
                      width: width,
                      child: designMode
                          ? Row(
                              mainAxisAlignment: MainAxisAlignment.spaceBetween,
                              children: [
                                for (var i = 0; i < 5; i++)
                                  Text(
                                    _clockLabel(
                                      _points.last.at.subtract(
                                        Duration(
                                          milliseconds:
                                              (_window.inMilliseconds *
                                                      (4 - i) /
                                                      4)
                                                  .round(),
                                        ),
                                      ),
                                    ),
                                    key: i == 0
                                        ? const Key('home-activity-time')
                                        : null,
                                    style: style,
                                  ),
                              ],
                            )
                          : Wrap(
                              alignment: WrapAlignment.spaceBetween,
                              spacing: AppTokens.space8,
                              children: [
                                Text(
                                  formatDateTime(
                                    _points.last.at.subtract(_window),
                                  ),
                                  style: style,
                                ),
                                if (width >= 300 * textScale)
                                  Text(
                                    formatDateTime(
                                      _points.last.at.subtract(
                                        const Duration(seconds: 30),
                                      ),
                                    ),
                                    style: style,
                                  ),
                                Text(
                                  formatDateTime(_points.last.at),
                                  style: style,
                                ),
                              ],
                            ),
                    ),
                  ),
                ),
              ],
            ],
          ),
        );
      },
    );
  }

  String _clockLabel(DateTime value) {
    final local = value.toLocal();
    String two(int n) => n.toString().padLeft(2, '0');
    return '${two(local.hour)}:${two(local.minute)}:${two(local.second)}';
  }

  Widget _timeline(
    BuildContext context,
    double width,
    _TrafficPoint? selected,
    bool showOverlay,
    TextStyle? style,
    AppStrings strings,
    P2WlanColors colors, {
    String? statusMessage,
  }) {
    return Semantics(
      label: strings.homeTrafficChartHint,
      value: selected == null
          ? statusMessage
          : '${formatDateTime(selected.start)} – ${formatDateTime(selected.at)}, '
                '${strings.trafficUpload}: ${formatTransferRate(selected.up)}, '
                '${strings.trafficDownload}: ${formatTransferRate(selected.down)}',
      child: Focus(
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
          onHover: (event) => _inspect(event.localPosition.dx, width),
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
                border: _keyboardFocused
                    ? Border.all(color: colors.direct, width: 1.5)
                    : null,
                borderRadius: BorderRadius.circular(AppTokens.radiusSm),
              ),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(
                  _keyboardFocused
                      ? AppTokens.radiusSm - 1
                      : AppTokens.radiusSm,
                ),
                child: Stack(
                  children: [
                    RepaintBoundary(
                      child: CustomPaint(
                        key: const Key('home-activity-plot'),
                        size: Size(
                          double.infinity,
                          widget.chartHeight ?? _chartHeight,
                        ),
                        painter: _ActivityPainter(
                          points: _points,
                          window: _window,
                          up: colors.direct,
                          down: colors.probing,
                          divider: colors.divider,
                          markerBackground: Theme.of(context)
                              .scaffoldBackgroundColor,
                          animation: _motion,
                          fromEnd: _fromEnd,
                          toEnd: _toEnd,
                          fromPeak: _fromPeak,
                          toPeak: _toPeak,
                          inspection: selected?.at,
                        ),
                      ),
                    ),
                    if (selected != null && showOverlay)
                      AnimatedBuilder(
                        animation: _motion,
                        builder: (context, _) {
                          const cardWidth = 180.0;
                          final center =
                              (selected.start.microsecondsSinceEpoch +
                                  selected.at.microsecondsSinceEpoch) /
                              2;
                          final plotWidth = math.max(
                            1.0,
                            width - _trafficPlotInset * 2,
                          );
                          final x =
                              _trafficPlotInset +
                              plotWidth *
                                  (1 -
                                      (_end - center) / _window.inMicroseconds);
                          final left =
                              (x > width - cardWidth - 12
                                      ? x - cardWidth - 12
                                      : x + 12)
                                  .clamp(4.0, width - cardWidth - 4);
                          return Positioned(
                            top: 6,
                            left: left,
                            width: cardWidth,
                            child: IgnorePointer(
                              child: ExcludeSemantics(
                                child: TweenAnimationBuilder<double>(
                                  tween: Tween<double>(begin: 0, end: 1),
                                  duration: AppMotion.feedbackDurationOf(
                                    context,
                                  ),
                                  curve: AppMotion.curve,
                                  builder: (context, progress, child) =>
                                      Opacity(
                                        opacity: progress,
                                        child: Transform.translate(
                                          offset: Offset(0, 2 * (1 - progress)),
                                          child: child,
                                        ),
                                      ),
                                  child: _hoverCard(
                                    selected,
                                    style,
                                    strings,
                                    colors,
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
    );
  }

  Widget _hoverCard(
    _TrafficPoint point,
    TextStyle? style,
    AppStrings strings,
    P2WlanColors colors,
  ) {
    return DecoratedBox(
      key: const Key('home-activity-hover'),
      decoration: BoxDecoration(
        color: colors.surfaceElevated,
        border: Border.all(color: colors.divider),
        borderRadius: BorderRadius.circular(8),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: .06),
            blurRadius: 10,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 6),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: 3,
          children: [
            Text(
              '${formatDateTime(point.start)} – ${formatDateTime(point.at)}',
              style: style?.copyWith(fontSize: 10, color: colors.textMuted),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            for (final (icon, label, value, color) in [
              ('arrow-up', strings.trafficUpload, point.up, colors.direct),
              (
                'arrow-down',
                strings.trafficDownload,
                point.down,
                colors.probing,
              ),
            ])
              Row(
                spacing: 5,
                children: [
                  DesktopIcon(icon, size: 13, color: color),
                  Expanded(
                    child: Text(
                      label,
                      style: style,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  Text(
                    formatTransferRate(value),
                    style: style?.copyWith(
                      color: colors.textPrimary,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ),
          ],
        ),
      ),
    );
  }
}

/// Actual interval averages, smooth visual interpolation within measured runs.
/// The hover markers always report the original interval, not the interpolant.
class _ActivityPainter extends CustomPainter {
  _ActivityPainter({
    required this.points,
    required this.window,
    required this.up,
    required this.down,
    required this.divider,
    required this.markerBackground,
    required this.animation,
    required this.fromEnd,
    required this.toEnd,
    required this.fromPeak,
    required this.toPeak,
    required this.inspection,
  }) : super(repaint: animation);

  final List<_TrafficPoint> points;
  final Duration window;
  final Color up, down, divider, markerBackground;
  final Animation<double> animation;
  final double fromEnd, toEnd, fromPeak, toPeak;
  final DateTime? inspection;

  @override
  void paint(Canvas canvas, Size size) {
    if (points.isEmpty ||
        size.width <= _trafficPlotInset * 2 ||
        size.height <= _trafficPlotInset * 2) {
      return;
    }
    final progress = AppMotion.curve.transform(animation.value);
    final end = fromEnd + (toEnd - fromEnd) * progress;
    final peak = fromPeak + (toPeak - fromPeak) * progress;
    const inset = _trafficPlotInset;
    final bottom = size.height - inset;
    final plotRight = size.width - inset;
    final plotWidth = plotRight - inset;
    double y(double value) =>
        bottom - (bottom - inset) * (value / peak).clamp(0.0, 1.0);
    final last = points.last;
    final previous = points.length > 1 ? points[points.length - 2] : null;
    final animatingAppend =
        previous != null &&
        previous.at == last.start &&
        fromEnd != toEnd &&
        progress < 1;
    double visualY(_TrafficPoint point, bool upload) {
      var value = (upload ? point.up : point.down).toDouble();
      if (animatingAppend && point.at == last.at) {
        final oldValue = (upload ? previous.up : previous.down).toDouble();
        value = oldValue + (value - oldValue) * progress;
      }
      return y(value);
    }

    double x(DateTime at) =>
        inset +
        plotWidth *
            (1 - (end - at.microsecondsSinceEpoch) / window.inMicroseconds);
    canvas.save();
    canvas.clipRect(Offset.zero & size);
    final rule = Paint()..strokeWidth = 1;
    for (final fraction in [0.0, .33, .66, 1.0]) {
      final level = inset + (bottom - inset) * fraction;
      rule.color = divider.withValues(
        alpha: fraction == 1 ? .72 : (fraction == 0 ? .5 : .34),
      );
      _dashedLine(
        canvas,
        Offset(0, level),
        Offset(size.width, level),
        rule,
        dash: fraction == 1 ? 0 : 3.2,
      );
    }
    final verticalRule = Paint()
      ..strokeWidth = 1
      ..color = divider.withValues(alpha: .16);
    for (final fraction in [.25, .5, .75]) {
      final tickX = inset + plotWidth * fraction;
      _dashedLine(
        canvas,
        Offset(tickX, inset),
        Offset(tickX, bottom),
        verticalRule,
        dash: 2.6,
      );
    }

    // Both directions share a conventional positive scale. Each curve passes
    // through the genuine interval-average midpoint; monotone cubic segments
    // stay within the adjacent observed values and never bridge a gap. Only
    // the latest valid endpoint carries the marker.
    for (final upload in [false, true]) {
      final color = upload ? up : down;
      final pen = Paint()
        ..color = color
        ..strokeWidth = 1.85
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round
        ..style = PaintingStyle.stroke;
      final glow = Paint()
        ..color = color.withValues(alpha: .15)
        ..strokeWidth = 5.2
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round
        ..style = PaintingStyle.stroke;
      final fill = Paint()
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [
            color.withValues(alpha: .18),
            color.withValues(alpha: .035),
            color.withValues(alpha: 0),
          ],
        ).createShader(Rect.fromLTRB(inset, inset, plotRight, bottom));
      final run = <({double left, double right, double y})>[];
      void drawRun({required bool marker}) {
        if (run.isEmpty) return;
        final first = run.first;
        final trace = Path()..moveTo(first.left, first.y);
        var previous = Offset((first.left + first.right) / 2, first.y);
        trace.lineTo(previous.dx, previous.dy);
        for (final sample in run.skip(1)) {
          final next = Offset((sample.left + sample.right) / 2, sample.y);
          final control = (next.dx + previous.dx) / 2;
          trace.cubicTo(
            control,
            previous.dy,
            control,
            next.dy,
            next.dx,
            next.dy,
          );
          previous = next;
        }
        trace.lineTo(run.last.right, run.last.y);
        final area = Path.from(trace)
          ..lineTo(run.last.right, bottom)
          ..lineTo(first.left, bottom)
          ..close();
        canvas.drawPath(area, fill);
        canvas.drawPath(trace, glow);
        canvas.drawPath(trace, pen);
        if (marker) {
          final endPoint = Offset(run.last.right, run.last.y);
          canvas.drawCircle(
            endPoint,
            5.2,
            Paint()..color = color.withValues(alpha: .16),
          );
          canvas.drawCircle(endPoint, 2.5, Paint()..color = color);
          canvas.drawCircle(
            endPoint,
            .9,
            Paint()..color = markerBackground.withValues(alpha: .92),
          );
        }
        run.clear();
      }

      DateTime? previousAt;
      for (final sample in points) {
        final left = x(sample.start);
        final right = x(sample.at);
        if (right < 0 || left > plotRight) continue;
        if (previousAt != null &&
            !_trafficIntervalsContiguous(previousAt, sample.start)) {
          drawRun(marker: false);
        }
        run.add((left: left, right: right, y: visualY(sample, upload)));
        previousAt = sample.at;
      }
      drawRun(marker: true);
    }
    if (inspection != null) {
      final point = points
          .where((sample) => sample.at == inspection)
          .firstOrNull;
      if (point != null) {
        final center = ((x(point.start) + x(point.at)) / 2).clamp(
          inset,
          plotRight,
        );
        canvas.drawLine(
          Offset(center, inset),
          Offset(center, bottom),
          Paint()
            ..color = divider.withValues(alpha: .8)
            ..strokeWidth = 1.25,
        );
        for (final (upload, color) in [(false, down), (true, up)]) {
          final mark = Offset(center, visualY(point, upload));
          canvas.drawCircle(
            mark,
            8.0,
            Paint()..color = color.withValues(alpha: .14),
          );
          canvas.drawCircle(mark, 4.2, Paint()..color = markerBackground);
          canvas.drawCircle(mark, 2.6, Paint()..color = color);
        }
      }
    }
    canvas.restore();
  }

  void _dashedLine(
    Canvas canvas,
    Offset start,
    Offset end,
    Paint paint, {
    double dash = 0,
  }) {
    if (dash <= 0) {
      canvas.drawLine(start, end, paint);
      return;
    }
    final distance = (end - start).distance;
    if (distance <= 0) return;
    final direction = (end - start) / distance;
    var offset = 0.0;
    while (offset < distance) {
      final segmentEnd = math.min(offset + dash, distance);
      canvas.drawLine(
        start + direction * offset,
        start + direction * segmentEnd,
        paint,
      );
      offset += dash * 2;
    }
  }

  @override
  bool shouldRepaint(_ActivityPainter old) =>
      points != old.points ||
      window != old.window ||
      up != old.up ||
      down != old.down ||
      divider != old.divider ||
      markerBackground != old.markerBackground ||
      fromEnd != old.fromEnd ||
      toEnd != old.toEnd ||
      fromPeak != old.fromPeak ||
      toPeak != old.toPeak ||
      inspection != old.inspection;
}
