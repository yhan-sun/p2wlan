part of '../dashboard_page.dart';

/// Visual truth for the Home connection centerpiece. The text/state contract
/// stays with the existing connection copy; this enum only selects the ribbon
/// shape, palette and one-shot motion, never network facts.
enum _ConnectionVisual {
  connected,
  connecting,
  attention,
  stale,
  offline,
  error,
}

_ConnectionVisual _connectionVisualFor({
  required StatusTone tone,
  required bool transitioning,
  required bool online,
  required NetworkDisplayState? state,
  required bool hasSnapshot,
}) {
  if (transitioning) return _ConnectionVisual.connecting;
  if (state == NetworkDisplayState.stale) return _ConnectionVisual.stale;
  if (state == NetworkDisplayState.unavailable || tone == StatusTone.bad) {
    return _ConnectionVisual.error;
  }
  if (state == NetworkDisplayState.attention || tone == StatusTone.warn) {
    return _ConnectionVisual.attention;
  }
  if (online) return _ConnectionVisual.connected;
  if (!hasSnapshot) return _ConnectionVisual.offline;
  return _ConnectionVisual.offline;
}

List<Color> _ribbonGradient(
  _ConnectionVisual visual,
  Brightness brightness,
  P2WlanColors colors,
) {
  final dark = brightness == Brightness.dark;
  return switch (visual) {
    _ConnectionVisual.connected =>
      dark
          ? const [Color(0xFF49F5DC), Color(0xFF6FC7FF), Color(0xFFA892FF)]
          : const [Color(0xFF00A79D), Color(0xFF2E7DE8), Color(0xFF7651E8)],
    _ConnectionVisual.connecting =>
      dark
          ? const [Color(0xFF57DFE8), Color(0xFF62AFFF), Color(0xFF8D9DFF)]
          : const [Color(0xFF0B9DA8), Color(0xFF3A83E8), Color(0xFF6C75E8)],
    _ConnectionVisual.attention =>
      dark
          ? const [Color(0xFFFFD27A), Color(0xFFF3B25C), Color(0xFF8FC7FF)]
          : const [Color(0xFFB47A16), Color(0xFFD2922D), Color(0xFF3F89D8)],
    _ConnectionVisual.stale =>
      dark
          ? [colors.offline, colors.textSecondary, const Color(0xFFA9A3D8)]
          : [colors.offline, colors.textSecondary, const Color(0xFF8C86C8)],
    _ConnectionVisual.error =>
      dark
          ? [colors.dangerText, colors.warningText, colors.offline]
          : [colors.dangerText, colors.warningText, colors.offline],
    _ConnectionVisual.offline => [
      colors.offline,
      colors.textMuted,
      colors.offline,
    ],
  };
}

class _ConnectionRibbon extends StatefulWidget {
  const _ConnectionRibbon({required this.visual, this.compact = false});

  final _ConnectionVisual visual;
  final bool compact;

  @override
  State<_ConnectionRibbon> createState() => _ConnectionRibbonState();
}

class _ConnectionRibbonState extends State<_ConnectionRibbon>
    with SingleTickerProviderStateMixin {
  static const _settle = Duration(milliseconds: 1100);
  static const _retarget = Duration(milliseconds: 760);
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: _settle,
  );
  bool _started = false;
  bool _wasTickerEnabled = true;

  double _energyFor(_ConnectionVisual visual) => switch (visual) {
    _ConnectionVisual.connected => 1,
    _ConnectionVisual.attention => .9,
    _ConnectionVisual.stale => .44,
    _ConnectionVisual.connecting => .34,
    _ConnectionVisual.offline => .12,
    _ConnectionVisual.error => .08,
  };

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final reduce = MediaQuery.disableAnimationsOf(context);
    final ticker = TickerMode.valuesOf(context).enabled;
    final target = _energyFor(widget.visual);
    if (reduce || !ticker) {
      _controller.stop();
      _controller.value = target;
      _started = true;
    } else if (!_started) {
      _started = true;
      if (widget.visual == _ConnectionVisual.connected) {
        // One-shot handshake on first appearance; it settles to a static ring.
        _controller.value = 0;
        _controller.forward();
      } else {
        _controller.value = target;
      }
    } else if (!_wasTickerEnabled) {
      // TickerMode was disabled while offstage/backgrounded. Resume on the
      // settled state rather than keeping an animation alive offscreen.
      _controller.stop();
      _controller.value = target;
    }
    _wasTickerEnabled = ticker;
  }

  @override
  void didUpdateWidget(covariant _ConnectionRibbon oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.visual == widget.visual) return;
    final target = _energyFor(widget.visual);
    if (MediaQuery.disableAnimationsOf(context) ||
        !TickerMode.valuesOf(context).enabled) {
      _controller.stop();
      _controller.value = target;
      return;
    }
    _controller.animateTo(target, duration: _retarget, curve: AppMotion.curve);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = P2WlanColors.of(context);
    final gradient = _ribbonGradient(widget.visual, theme.brightness, colors);
    return RepaintBoundary(
      key: const Key('home-connection-ribbon'),
      child: ExcludeSemantics(
        child: SizedBox.expand(
          child: CustomPaint(
            key: const Key('home-connection-ribbon-canvas'),
            painter: _ConnectionRibbonPainter(
              visual: widget.visual,
              brightness: theme.brightness,
              gradient: gradient,
              animation: _controller,
              compact: widget.compact,
            ),
          ),
        ),
      ),
    );
  }
}

class _ConnectionRibbonPainter extends CustomPainter {
  _ConnectionRibbonPainter({
    required this.visual,
    required this.brightness,
    required this.gradient,
    required this.animation,
    required this.compact,
  }) : super(repaint: animation);

  final _ConnectionVisual visual;
  final Brightness brightness;
  final List<Color> gradient;
  final Animation<double> animation;
  final bool compact;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.width < 12 || size.height < 12) return;
    final energy = animation.value.clamp(0.0, 1.0);
    final w = size.width;
    final h = size.height;
    final cx = w / 2;
    final cy = h / 2;
    final left = Offset(w * .09, cy);
    final right = Offset(w * .91, cy);
    final reach = right.dx - left.dx;
    final accent = gradient[1];
    final dark = brightness == Brightness.dark;
    final lineRect = Offset.zero & size;

    canvas.save();
    canvas.clipRect(lineRect);

    // Soft brand glow behind the ribbon; never a hard block of colour.
    final glowRect = Rect.fromCenter(
      center: Offset(cx, cy),
      width: w * .78,
      height: h * 1.08,
    );
    canvas.drawRect(
      lineRect,
      Paint()
        ..shader = RadialGradient(
          colors: [
            accent.withValues(alpha: dark ? .20 : .12),
            accent.withValues(alpha: 0),
          ],
        ).createShader(glowRect),
    );

    final layers = compact ? 16 : 26;
    final disconnected =
        visual == _ConnectionVisual.offline ||
        visual == _ConnectionVisual.error;
    final dashed =
        visual == _ConnectionVisual.stale ||
        visual == _ConnectionVisual.connecting;
    final visibility = switch (visual) {
      _ConnectionVisual.connected => 1.0,
      _ConnectionVisual.attention => .92,
      _ConnectionVisual.connecting => .76,
      _ConnectionVisual.stale => .62,
      _ConnectionVisual.offline => .58,
      _ConnectionVisual.error => .58,
    };
    final ribbonEnergy = disconnected ? .55 + .45 * energy : .28 + .72 * energy;
    final stroke = compact ? 1.05 : 1.3;
    final layerFade = dark ? .76 : .74;

    for (var i = 0; i < layers; i++) {
      final f = i / (layers - 1);
      final alpha =
          (visibility *
                  layerFade *
                  (.08 + .92 * math.pow(1 - f, 1.35)) *
                  ribbonEnergy)
              .clamp(0.0, 1.0);
      final colors = [
        for (final color in gradient) color.withValues(alpha: alpha),
      ];
      final pen = Paint()
        ..shader = LinearGradient(colors: colors).createShader(lineRect)
        ..style = PaintingStyle.stroke
        ..strokeWidth = stroke
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round;
      final path = disconnected
          ? _lobePath(
              h,
              anchor: i.isEven ? left : right,
              mirror: i.isEven,
              cx: cx,
              cy: cy,
              reach: reach,
              f: f,
            )
          : _figureEightPath(h, cx: cx, cy: cy, left: left, right: right, f: f);
      if (i < 5 && visual == _ConnectionVisual.connected && !disconnected) {
        // A few wide, very translucent under-strokes give the ribbon depth
        // without a blur pass or per-frame layer allocation.
        canvas.drawPath(
          path,
          Paint()
            ..shader = LinearGradient(
              colors: [
                for (final color in gradient)
                  color.withValues(alpha: alpha * .24),
              ],
            ).createShader(lineRect)
            ..style = PaintingStyle.stroke
            ..strokeWidth = stroke * 4.2
            ..strokeCap = StrokeCap.round
            ..strokeJoin = StrokeJoin.round,
        );
      }
      final strokePath = dashed ? _dashPath(path) : path;
      canvas.drawPath(strokePath, pen);
    }

    if (visual == _ConnectionVisual.connected && energy < .999) {
      _paintPulse(canvas, w, h, cx, cy, left, right, energy, dark);
    }

    _paintEndpoints(canvas, w, h, left, right, cx, cy, reach, energy, dark);

    if (visual == _ConnectionVisual.stale) {
      final slash = Paint()
        ..color = gradient[0].withValues(alpha: .72)
        ..strokeWidth = compact ? 1.6 : 2.0
        ..strokeCap = StrokeCap.round;
      final r = compact ? 5.0 : 6.5;
      canvas.drawLine(
        Offset(cx - r, cy + r * .85),
        Offset(cx + r, cy - r * .85),
        slash,
      );
    }
    if (visual == _ConnectionVisual.error) {
      final slash = Paint()
        ..color = gradient[0].withValues(alpha: .78)
        ..strokeWidth = compact ? 1.6 : 1.9
        ..strokeCap = StrokeCap.round;
      final r = compact ? 4.5 : 5.5;
      canvas.drawLine(Offset(cx - r, cy - r), Offset(cx + r, cy + r), slash);
      canvas.drawLine(Offset(cx - r, cy + r), Offset(cx + r, cy - r), slash);
    }
    if (visual == _ConnectionVisual.attention) {
      final amber = gradient[0];
      final r = compact ? 3.4 : 4.2;
      final path = Path()
        ..moveTo(cx, cy - r)
        ..lineTo(cx + r, cy)
        ..lineTo(cx, cy + r)
        ..lineTo(cx - r, cy)
        ..close();
      canvas.drawPath(path, Paint()..color = amber.withValues(alpha: .95));
      canvas.drawCircle(
        Offset(cx, cy),
        r * .32,
        Paint()..color = Colors.white.withValues(alpha: .92),
      );
    }

    canvas.restore();
  }

  Path _dashPath(Path source) {
    final result = Path();
    for (final metric in source.computeMetrics()) {
      var distance = 0.0;
      while (distance < metric.length) {
        final end = math.min(distance + 5.0, metric.length);
        result.addPath(metric.extractPath(distance, end), Offset.zero);
        distance += 9.2;
      }
    }
    return result;
  }

  Path _figureEightPath(
    double h, {
    required double cx,
    required double cy,
    required Offset left,
    required Offset right,
    required double f,
  }) {
    final reach = right.dx - left.dx;
    final amp = h * (.34 + .11 * (1 - f));
    final ctrlX = reach * (.13 + .035 * f);
    final ctrlY = amp * (1.0 - .10 * f);
    return Path()
      ..moveTo(left.dx, cy)
      ..cubicTo(left.dx + ctrlX, cy - ctrlY, cx - ctrlX, cy - ctrlY, cx, cy)
      ..cubicTo(
        cx + ctrlX,
        cy - ctrlY,
        right.dx - ctrlX,
        cy - ctrlY,
        right.dx,
        cy,
      )
      ..cubicTo(right.dx - ctrlX, cy + ctrlY, cx + ctrlX, cy + ctrlY, cx, cy)
      ..cubicTo(
        cx - ctrlX,
        cy + ctrlY,
        left.dx + ctrlX,
        cy + ctrlY,
        left.dx,
        cy,
      )
      ..close();
  }

  Path _lobePath(
    double h, {
    required Offset anchor,
    required bool mirror,
    required double cx,
    required double cy,
    required double reach,
    required double f,
  }) {
    final direction = mirror ? 1.0 : -1.0;
    final amp = h * (.34 + .11 * (1 - f));
    final ctrlX = reach * (.13 + .035 * f);
    final ctrlY = amp * (1.0 - .10 * f);
    final inner = cx + direction * reach * .035;
    return Path()
      ..moveTo(anchor.dx, cy)
      ..cubicTo(
        anchor.dx + direction * ctrlX,
        cy - ctrlY,
        inner - direction * ctrlX * .5,
        cy - ctrlY,
        inner,
        cy,
      )
      ..cubicTo(
        inner - direction * ctrlX * .5,
        cy + ctrlY,
        anchor.dx + direction * ctrlX,
        cy + ctrlY,
        anchor.dx,
        cy,
      )
      ..close();
  }

  void _paintPulse(
    Canvas canvas,
    double w,
    double h,
    double cx,
    double cy,
    Offset left,
    Offset right,
    double progress,
    bool dark,
  ) {
    final reach = right.dx - left.dx;
    final ctrlX = reach * .15;
    final ctrlY = h * .38;
    final t = progress * 2;
    final Offset point;
    if (progress <= .5) {
      final p = Curves.easeInOut.transform(t);
      point = _cubic(
        left,
        Offset(left.dx + ctrlX, cy - ctrlY),
        Offset(cx - ctrlX, cy - ctrlY),
        Offset(cx, cy),
        p,
      );
    } else {
      final p = Curves.easeInOut.transform((progress - .5) * 2);
      point = _cubic(
        Offset(cx, cy),
        Offset(cx + ctrlX, cy - ctrlY),
        Offset(right.dx - ctrlX, cy - ctrlY),
        right,
        p,
      );
    }
    final glow = Paint()
      ..shader = RadialGradient(
        colors: [
          Colors.white.withValues(alpha: dark ? .85 : .92),
          gradient[0].withValues(alpha: dark ? .38 : .26),
          gradient[0].withValues(alpha: 0),
        ],
      ).createShader(Rect.fromCircle(center: point, radius: compact ? 13 : 18));
    canvas.drawCircle(point, compact ? 13 : 18, glow);
    canvas.drawCircle(
      point,
      compact ? 2.1 : 2.7,
      Paint()..color = Colors.white.withValues(alpha: .98),
    );
  }

  Offset _cubic(Offset p0, Offset p1, Offset p2, Offset p3, double t) {
    final mt = 1 - t;
    return Offset(
      mt * mt * mt * p0.dx +
          3 * mt * mt * t * p1.dx +
          3 * mt * t * t * p2.dx +
          t * t * t * p3.dx,
      mt * mt * mt * p0.dy +
          3 * mt * mt * t * p1.dy +
          3 * mt * t * t * p2.dy +
          t * t * t * p3.dy,
    );
  }

  void _paintEndpoints(
    Canvas canvas,
    double w,
    double h,
    Offset left,
    Offset right,
    double cx,
    double cy,
    double reach,
    double energy,
    bool dark,
  ) {
    final connected =
        visual == _ConnectionVisual.connected ||
        visual == _ConnectionVisual.attention;
    final r = compact ? 4.6 : 5.8;
    final endpoints = <Offset>[left, right];
    if (connected) {
      final grow = .82 + .18 * energy;
      for (final (index, point) in endpoints.indexed) {
        final color = index == 0 ? gradient[0] : gradient.last;
        canvas.drawCircle(
          point,
          r * 2.8 * grow,
          Paint()
            ..shader =
                RadialGradient(
                  colors: [
                    color.withValues(alpha: dark ? .40 : .24),
                    color.withValues(alpha: 0),
                  ],
                ).createShader(
                  Rect.fromCircle(center: point, radius: r * 2.8 * grow),
                ),
        );
        canvas.drawCircle(
          point,
          r * 1.24 * grow,
          Paint()
            ..color = color.withValues(alpha: .98)
            ..style = PaintingStyle.stroke
            ..strokeWidth = compact ? 2.2 : 2.8,
        );
        canvas.drawCircle(point, r * .78 * grow, Paint()..color = Colors.white);
      }
    } else {
      final color = gradient[0];
      final inner = visual == _ConnectionVisual.connecting;
      for (final point in endpoints) {
        canvas.drawCircle(
          point,
          r,
          Paint()
            ..color = color.withValues(alpha: .72)
            ..style = PaintingStyle.stroke
            ..strokeWidth = compact ? 1.4 : 1.7,
        );
        if (inner) {
          canvas.drawCircle(
            point,
            r * .40,
            Paint()..color = color.withValues(alpha: .65),
          );
        }
      }
      if (inner) {
        final offset = reach * .16;
        for (final point in [
          Offset(cx - offset, cy),
          Offset(cx + offset, cy),
        ]) {
          canvas.drawCircle(
            point,
            r * .74,
            Paint()
              ..color = gradient[1].withValues(alpha: .8)
              ..style = PaintingStyle.stroke
              ..strokeWidth = compact ? 1.3 : 1.6,
          );
          canvas.drawCircle(
            point,
            r * .22,
            Paint()..color = Colors.white.withValues(alpha: .9),
          );
        }
      }
    }
  }

  @override
  bool shouldRepaint(covariant _ConnectionRibbonPainter oldDelegate) =>
      oldDelegate.visual != visual ||
      oldDelegate.brightness != brightness ||
      oldDelegate.compact != compact ||
      !_sameGradient(oldDelegate.gradient, gradient);

  bool _sameGradient(List<Color> left, List<Color> right) {
    if (left.length != right.length) return false;
    for (var i = 0; i < left.length; i++) {
      if (left[i] != right[i]) return false;
    }
    return true;
  }
}

class _ConnectionHeroSurface extends StatelessWidget {
  const _ConnectionHeroSurface({
    required this.visual,
    required this.child,
    this.cardKey,
  });

  final _ConnectionVisual visual;
  final Widget child;
  final Key? cardKey;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = P2WlanColors.of(context);
    final dark = theme.brightness == Brightness.dark;
    final accent = _ribbonGradient(visual, theme.brightness, colors)[1];
    final connected =
        visual == _ConnectionVisual.connected ||
        visual == _ConnectionVisual.attention ||
        visual == _ConnectionVisual.connecting;
    final gradient = switch (visual) {
      _ConnectionVisual.connected || _ConnectionVisual.connecting =>
        dark
            ? const [Color(0xFF0A1D2B), Color(0xFF102747), Color(0xFF1D1E49)]
            : const [Color(0xFFFFFFFF), Color(0xFFF0FAF8), Color(0xFFF1F3FF)],
      _ConnectionVisual.attention =>
        dark
            ? const [Color(0xFF251F2D), Color(0xFF1A283B), Color(0xFF1B2344)]
            : const [Color(0xFFFFFDF8), Color(0xFFFFF6E8), Color(0xFFF2FAF7)],
      _ConnectionVisual.stale =>
        dark
            ? const [Color(0xFF202630), Color(0xFF252D38), Color(0xFF292C3D)]
            : const [Color(0xFFFAFBFD), Color(0xFFF0F4F8)],
      _ConnectionVisual.offline =>
        dark
            ? [colors.surfaceElevated, colors.surface, colors.surfaceMuted]
            : [colors.surface, colors.surface, colors.surfaceMuted],
      _ConnectionVisual.error =>
        dark
            ? const [Color(0xFF2A2023), Color(0xFF1F252B), Color(0xFF1E242B)]
            : const [Color(0xFFFFFCFA), Color(0xFFFFF5F0), Color(0xFFFBFDFC)],
    };
    final glow = switch (visual) {
      _ConnectionVisual.error => colors.dangerText,
      _ConnectionVisual.attention => colors.warningText,
      _ => accent,
    };
    final border = connected
        ? accent.withValues(alpha: dark ? .34 : .18)
        : visual == _ConnectionVisual.error
        ? colors.dangerBorder
        : visual == _ConnectionVisual.attention
        ? colors.warningBorder
        : colors.border;
    return Container(
      key: cardKey ?? const Key('home-connection-card'),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: gradient,
        ),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: border),
        boxShadow: dark
            ? const []
            : [
                BoxShadow(
                  color: glow.withValues(alpha: .11),
                  blurRadius: 28,
                  offset: const Offset(0, 12),
                ),
                BoxShadow(
                  color: Colors.black.withValues(alpha: .04),
                  blurRadius: 6,
                  offset: const Offset(0, 2),
                ),
              ],
      ),
      clipBehavior: Clip.antiAlias,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final scale = MediaQuery.textScalerOf(context).scale(13) / 13;
          final width = constraints.maxWidth;
          final wide = width >= 860 && scale <= 1.35;
          final showRibbon = width >= 520;
          final ribbonWidth = !showRibbon
              ? 0.0
              : wide
              ? 300.0
              : (width * .31).clamp(140.0, 220.0).toDouble();
          final ribbonHeight = wide ? 138.0 : (showRibbon ? 108.0 : 0.0);
          final padding = wide ? 18.0 : 16.0;
          return Stack(
            children: [
              Positioned.fill(
                child: IgnorePointer(
                  child: ExcludeSemantics(
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        gradient: RadialGradient(
                          center: const Alignment(.72, -.25),
                          radius: 1.25,
                          colors: [
                            glow.withValues(alpha: dark ? .15 : .10),
                            glow.withValues(alpha: 0),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
              if (!showRibbon)
                Positioned(
                  right: -20,
                  top: -10,
                  width: 152,
                  height: 88,
                  child: IgnorePointer(
                    child: ExcludeSemantics(
                      child: Opacity(
                        opacity: dark ? .58 : .52,
                        child: _ConnectionRibbon(visual: visual, compact: true),
                      ),
                    ),
                  ),
                ),
              Padding(
                padding: EdgeInsets.all(padding),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    Expanded(child: child),
                    if (showRibbon) ...[
                      SizedBox(width: wide ? 20 : 12),
                      SizedBox(
                        width: ribbonWidth,
                        height: ribbonHeight,
                        child: _ConnectionRibbon(
                          visual: visual,
                          compact: !wide,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}
