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
  const _ConnectionRibbon({
    required this.visual,
    this.compact = false,
    this.artwork,
  });

  final _ConnectionVisual visual;
  final bool compact;
  final Widget? artwork;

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
                  connectedArtwork: artwork,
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
    this.artwork,
    this.trailing,
  });

  final _ConnectionVisual visual;
  final Widget child;
  final Key? cardKey;
  final Widget? artwork;
  final Widget? trailing;

  double _ribbonWidth(double width) => width >= 560 ? 132 : 120;

  @override
  Widget build(BuildContext context) {
    final colors = P2WlanColors.of(context);
    final theme = Theme.of(context);
    final fade = Color.alphaBlend(
      theme.colorScheme.primary.withValues(alpha: 0.075),
      colors.surface,
    );
    return Container(
      key: cardKey ?? const Key('home-connection-card'),
      decoration: BoxDecoration(
        boxShadow: const [],
        borderRadius: BorderRadius.circular(16),
        gradient: LinearGradient(
          begin: AlignmentDirectional.centerStart,
          end: AlignmentDirectional.centerEnd,
          colors: [fade, colors.surface],
        ),
      ),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final scale = MediaQuery.textScalerOf(context).scale(13) / 13;
          final width = constraints.maxWidth;
          final inline = scale <= 1.35 ? width >= 560 : width >= 700;
          final ringWidth = _ribbonWidth(width);
          final ringHeight = ringWidth * 205 / 450;
          final ring = SizedBox(
            width: ringWidth,
            height: ringHeight,
            child: _ConnectionRibbon(
              visual: visual,
              compact: true,
              artwork: artwork,
            ),
          );
          if (inline) {
            return ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 87),
              child: Padding(
                padding: const EdgeInsetsDirectional.only(
                  start: 19,
                  end: 9,
                  top: AppTokens.space12,
                  bottom: AppTokens.space12,
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    Expanded(child: child),
                    const SizedBox(width: AppTokens.space12),
                    ring,
                    if (trailing != null) ...[
                      const SizedBox(width: AppTokens.space12),
                      trailing!,
                    ],
                  ],
                ),
              ),
            );
          }
          // Narrow / large-text fallback: never give the decorative ribbon a
          // row of its own and never stack the single action above it. Keep
          // one compact action/decoration row so the first device section
          // stays in the initial viewport; normal windows keep the inline
          // layout above unchanged.
          return Padding(
            padding: const EdgeInsets.fromLTRB(19, 14, 12, 14),
            child: trailing != null
                ? Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      child,
                      const SizedBox(height: AppTokens.space8),
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.center,
                        children: [
                          ring,
                          const SizedBox(width: AppTokens.space12),
                          Expanded(
                            child: Align(
                              alignment: AlignmentDirectional.centerEnd,
                              child: trailing!,
                            ),
                          ),
                        ],
                      ),
                    ],
                  )
                : Row(
                    crossAxisAlignment: CrossAxisAlignment.center,
                    children: [
                      Expanded(child: child),
                      const SizedBox(width: AppTokens.space12),
                      ring,
                    ],
                  ),
          );
        },
      ),
    );
  }
}
