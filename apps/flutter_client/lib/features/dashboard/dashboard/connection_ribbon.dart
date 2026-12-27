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

  static const _designWidth = 450.0;
  static const _designHeight = 205.0;
  static const _center = Offset(220, 102);
  static const _left = Offset(48, 102);
  static const _right = Offset(392, 102);

  final _ConnectionVisual visual;
  final Brightness brightness;
  final List<Color> gradient;
  final Animation<double> animation;
  final bool compact;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final scale = math.min(
      size.width / _designWidth,
      size.height / _designHeight,
    );
    if (scale <= 0) return;
    final energy = animation.value.clamp(0.0, 1.0);
    final dark = brightness == Brightness.dark;
    canvas.save();
    // The 450x205 design box already reserves margins for both endpoint nodes
    // (x=48/392). Fit rather than fill so neither end is ever clipped.
    canvas.translate(
      (size.width - _designWidth * scale) / 2,
      (size.height - _designHeight * scale) / 2,
    );
    canvas.scale(scale);

    final opacity = switch (visual) {
      _ConnectionVisual.connected => .9 * (.44 + .56 * energy),
      _ConnectionVisual.connecting => .28 + .58 * energy,
      _ConnectionVisual.attention => .58,
      _ConnectionVisual.stale => .38,
      _ConnectionVisual.offline => .24,
      _ConnectionVisual.error => .32,
    };
    final dashed = visual == _ConnectionVisual.stale;
    final filled =
        visual == _ConnectionVisual.connected ||
        visual == _ConnectionVisual.attention;
    final halo = visual == _ConnectionVisual.connected;
    final nodeStroke = gradient.first;

    // 30 crisp vector strands (same optical family as the shared A-group
    // double ring); no blur under-strokes and no oversized glow block.
    const layers = 30;
    for (var i = 0; i < layers; i++) {
      final strandOpacity = ((.85 - i * .021) * opacity).clamp(0.0, 1.0);
      final pen = Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.3
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round
        ..shader = LinearGradient(
          stops: const [0.0, .5, 1.0],
          colors: [
            for (final color in gradient)
              color.withValues(alpha: strandOpacity),
          ],
        ).createShader(const Rect.fromLTRB(48, 0, 392, 205));
      final path = _strandPath(i.toDouble());
      canvas.drawPath(dashed ? _dashPath(path) : path, pen);
    }

    for (final center in const [_left, _right]) {
      if (halo) {
        canvas.drawCircle(
          center,
          12,
          Paint()..color = nodeStroke.withValues(alpha: .14),
        );
      }
      if (filled) {
        canvas.drawCircle(center, 7, Paint()..color = Colors.white);
        canvas.drawCircle(
          center,
          7,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 3.2
            ..color = nodeStroke,
        );
        canvas.drawCircle(center, 2.4, Paint()..color = nodeStroke);
      } else {
        canvas.drawCircle(
          center,
          7,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 3
            ..color = nodeStroke.withValues(
              alpha: visual == _ConnectionVisual.offline ? .78 : .92,
            ),
        );
      }
    }

    if ((visual == _ConnectionVisual.connected && energy < .999) ||
        visual == _ConnectionVisual.connecting) {
      _paintPulse(canvas, energy);
    }

    if (visual == _ConnectionVisual.stale) {
      final slash = Paint()
        ..color = gradient[0].withValues(alpha: .78)
        ..strokeWidth = 2.4
        ..strokeCap = StrokeCap.round;
      const r = 8.0;
      canvas.drawLine(
        Offset(_center.dx - r, _center.dy + r * .85),
        Offset(_center.dx + r, _center.dy - r * .85),
        slash,
      );
    }
    if (visual == _ConnectionVisual.error) {
      final slash = Paint()
        ..color = gradient[0].withValues(alpha: .82)
        ..strokeWidth = 2.4
        ..strokeCap = StrokeCap.round;
      const r = 7.5;
      canvas.drawLine(
        Offset(_center.dx - r, _center.dy - r),
        Offset(_center.dx + r, _center.dy + r),
        slash,
      );
      canvas.drawLine(
        Offset(_center.dx - r, _center.dy + r),
        Offset(_center.dx + r, _center.dy - r),
        slash,
      );
    }
    if (visual == _ConnectionVisual.attention) {
      final amber = gradient[0];
      const r = 6.5;
      final path = Path()
        ..moveTo(_center.dx, _center.dy - r)
        ..lineTo(_center.dx + r, _center.dy)
        ..lineTo(_center.dx, _center.dy + r)
        ..lineTo(_center.dx - r, _center.dy)
        ..close();
      canvas.drawPath(
        path,
        Paint()..color = amber.withValues(alpha: dark ? 1.0 : .95),
      );
      canvas.drawCircle(
        _center,
        r * .32,
        Paint()..color = Colors.white.withValues(alpha: .94),
      );
    }

    canvas.restore();
  }

  Path _strandPath(double i) {
    final a = 25 + i * 1.4;
    final b = 205 - a;
    return Path()
      ..moveTo(220, 102)
      ..cubicTo(140 - i * 2, a, 63, a - 53, 48, 102)
      ..cubicTo(132, b + 48, 220, 102, 220, 102)
      ..cubicTo(376, a - 55, 392, 102, 392, 102)
      ..cubicTo(297 + i * 2, b + 42, 220, 102, 220, 102);
  }

  Path _dashPath(Path source) {
    final result = Path();
    final dash = compact ? 4.5 : 5.5;
    final gap = compact ? 4.0 : 5.0;
    for (final metric in source.computeMetrics()) {
      var distance = 0.0;
      while (distance < metric.length) {
        final end = math.min(distance + dash, metric.length);
        result.addPath(metric.extractPath(distance, end), Offset.zero);
        distance += dash + gap;
      }
    }
    return result;
  }

  void _paintPulse(Canvas canvas, double progress) {
    final ctrlX = 344 * .15;
    final ctrlY = 205 * .38;
    final Offset point;
    if (progress <= .5) {
      final p = Curves.easeInOut.transform(progress * 2);
      point = _cubic(
        _left,
        Offset(_left.dx + ctrlX, _center.dy - ctrlY),
        Offset(_center.dx - ctrlX, _center.dy - ctrlY),
        _center,
        p,
      );
    } else {
      final p = Curves.easeInOut.transform((progress - .5) * 2);
      point = _cubic(
        _center,
        Offset(_center.dx + ctrlX, _center.dy - ctrlY),
        Offset(_right.dx - ctrlX, _center.dy - ctrlY),
        _right,
        p,
      );
    }
    final accent = gradient.first;
    final head = gradient.last;
    canvas.drawCircle(
      point,
      11,
      Paint()..color = accent.withValues(alpha: .20),
    );
    canvas.drawCircle(
      point,
      5.5,
      Paint()..color = Colors.white.withValues(alpha: .96),
    );
    canvas.drawCircle(point, 2.4, Paint()..color = head);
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
        // Avoid the heavy tinted drop shadow on light cards; the hairline
        // border and soft radial tint already separate the surface.
        boxShadow: const [],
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
          final ribbonHeight = showRibbon ? ribbonWidth * 205 / 450 : 0.0;
          final padding = wide ? 18.0 : 16.0;
          final showCompactRing = !showRibbon && scale <= 1.35;
          final compactRingWidth = 136.0;
          final compactRingHeight = compactRingWidth * 205 / 450;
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
              if (showCompactRing)
                Positioned(
                  right: 12,
                  bottom: 10,
                  width: compactRingWidth,
                  height: compactRingHeight,
                  child: IgnorePointer(
                    child: ExcludeSemantics(
                      child: _ConnectionRibbon(visual: visual, compact: true),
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
