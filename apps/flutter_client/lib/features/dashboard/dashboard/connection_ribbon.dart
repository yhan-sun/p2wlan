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

/// Maps C presentation states onto the shared A-group double-ring states.
///
/// `stale` is painted by a static C-owned dashed fallback below because the
/// shared API (v1) has no dashed/stale ring state; the shared ring and motion
/// are never drawn underneath it. `error` reuses the shared offline ring plus
/// a small C-owned X marker; no second ring or animation is layered.
P2WlanDoubleRingState _doubleRingStateFor(_ConnectionVisual visual) =>
    switch (visual) {
      _ConnectionVisual.connected => P2WlanDoubleRingState.connected,
      _ConnectionVisual.connecting => P2WlanDoubleRingState.connecting,
      _ConnectionVisual.attention => P2WlanDoubleRingState.degraded,
      _ConnectionVisual.offline ||
      _ConnectionVisual.error => P2WlanDoubleRingState.offline,
      _ConnectionVisual.stale => P2WlanDoubleRingState.idle,
    };

const _connectingProgress = .55;

class _ConnectionRibbon extends StatelessWidget {
  const _ConnectionRibbon({required this.visual, this.compact = false});

  final _ConnectionVisual visual;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = P2WlanColors.of(context);
    final gradient = _ribbonGradient(visual, theme.brightness, colors);
    return RepaintBoundary(
      key: const Key('home-connection-ribbon'),
      child: ExcludeSemantics(
        child: LayoutBuilder(
          builder: (context, constraints) {
            if (!constraints.hasBoundedWidth || !constraints.hasBoundedHeight) {
              return const SizedBox.shrink();
            }
            final width = constraints.maxWidth;
            final height = constraints.maxHeight;
            if (width < 12 || height < 12) return const SizedBox.shrink();
            if (visual == _ConnectionVisual.stale) {
              return CustomPaint(
                key: const Key('home-connection-ribbon-canvas'),
                painter: _StaleConnectionPainter(
                  gradient: gradient,
                  compact: compact,
                ),
              );
            }
            return Stack(
              fit: StackFit.expand,
              children: [
                P2WlanConnectionVisual(
                  key: const Key('home-connection-ribbon-canvas'),
                  phase: _doubleRingStateFor(visual),
                  progress: visual == _ConnectionVisual.connecting
                      ? _connectingProgress
                      : 1.0,
                  width: width,
                  height: height,
                  animate: true,
                ),
                if (visual == _ConnectionVisual.attention)
                  IgnorePointer(
                    child: CustomPaint(
                      painter: _ConnectionStateMarkerPainter(
                        kind: _ConnectionMarker.attention,
                        color: gradient.first,
                      ),
                    ),
                  ),
                if (visual == _ConnectionVisual.error)
                  IgnorePointer(
                    child: CustomPaint(
                      painter: _ConnectionStateMarkerPainter(
                        kind: _ConnectionMarker.error,
                        color: gradient.first,
                      ),
                    ),
                  ),
              ],
            );
          },
        ),
      ),
    );
  }
}

enum _ConnectionMarker { attention, error }

/// Tiny static state marker over the shared ring; never animates or repaints.
class _ConnectionStateMarkerPainter extends CustomPainter {
  const _ConnectionStateMarkerPainter({
    required this.kind,
    required this.color,
  });

  final _ConnectionMarker kind;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final scale = math.min(size.width / 450, size.height / 205);
    if (scale <= 0) return;
    canvas.save();
    canvas.translate(
      (size.width - 450 * scale) / 2,
      (size.height - 205 * scale) / 2,
    );
    canvas.scale(scale);
    const center = Offset(220, 102);
    if (kind == _ConnectionMarker.attention) {
      const r = 6.5;
      final path = Path()
        ..moveTo(center.dx, center.dy - r)
        ..lineTo(center.dx + r, center.dy)
        ..lineTo(center.dx, center.dy + r)
        ..lineTo(center.dx - r, center.dy)
        ..close();
      canvas.drawPath(path, Paint()..color = color);
      canvas.drawCircle(
        center,
        r * .32,
        Paint()..color = Colors.white.withValues(alpha: .94),
      );
    } else {
      final slash = Paint()
        ..color = color
        ..strokeWidth = 2.4
        ..strokeCap = StrokeCap.round;
      const r = 7.5;
      canvas.drawLine(
        Offset(center.dx - r, center.dy - r),
        Offset(center.dx + r, center.dy + r),
        slash,
      );
      canvas.drawLine(
        Offset(center.dx - r, center.dy + r),
        Offset(center.dx + r, center.dy - r),
        slash,
      );
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _ConnectionStateMarkerPainter oldDelegate) =>
      oldDelegate.kind != kind || oldDelegate.color != color;
}

/// Static dashed ring for stale presentation. Shared API v1 has no dashed
/// state, so this replaces (never overlays) the shared ring for `stale` only.
class _StaleConnectionPainter extends CustomPainter {
  const _StaleConnectionPainter({
    required this.gradient,
    required this.compact,
  });

  final List<Color> gradient;
  final bool compact;

  static const _designWidth = 450.0;
  static const _designHeight = 205.0;
  static const _center = Offset(220, 102);
  static const _left = Offset(48, 102);
  static const _right = Offset(392, 102);

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final scale = math.min(
      size.width / _designWidth,
      size.height / _designHeight,
    );
    if (scale <= 0) return;
    canvas.save();
    canvas.translate(
      (size.width - _designWidth * scale) / 2,
      (size.height - _designHeight * scale) / 2,
    );
    canvas.scale(scale);

    const opacity = .38;
    for (var i = 0; i < 30; i++) {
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
      canvas.drawPath(_dashPath(path), pen);
    }
    final nodeStroke = gradient.first;
    for (final center in const [_left, _right]) {
      canvas.drawCircle(
        center,
        7,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 3
          ..color = nodeStroke.withValues(alpha: .92),
      );
    }
    final slash = Paint()
      ..color = gradient.first.withValues(alpha: .78)
      ..strokeWidth = 2.4
      ..strokeCap = StrokeCap.round;
    const r = 8.0;
    canvas.drawLine(
      Offset(_center.dx - r, _center.dy + r * .85),
      Offset(_center.dx + r, _center.dy - r * .85),
      slash,
    );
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

  @override
  bool shouldRepaint(covariant _StaleConnectionPainter oldDelegate) {
    if (oldDelegate.compact != compact ||
        oldDelegate.gradient.length != gradient.length) {
      return true;
    }
    for (var i = 0; i < gradient.length; i++) {
      if (oldDelegate.gradient[i] != gradient[i]) return true;
    }
    return false;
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
