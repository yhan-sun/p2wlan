import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import '../../app/app_tokens.dart';
import '../../app/p2wlan_colors.dart';

/// Connection presentation states for the reusable double-ring artwork.
///
/// These shapes do not own connection truth. Callers map their authoritative
/// path/session state to these presentation phases.
enum P2WlanDoubleRingState { idle, connecting, connected, degraded, offline }

/// Original P2WLAN infinity mark for static brand lockups.
///
/// This is the restored pre-replacement identity: the original blue -> green
/// infinity silhouette on a transparent, box-free canvas (no tile, glow,
/// endpoint nodes or center dot). It is intended for real 16 / 20 / 24 / 32 /
/// 48 px slots in both light and dark surfaces; [opticalSizes] exposes those
/// canonical sizes to callers. Pass [color] for a single-tone lockup (or set
/// [useBrandGradient] to false). [secondaryColor] is retained for API
/// compatibility but the recovered single-path mark does not paint a secondary
/// layer. [semanticLabel] is optional so decorative wordmarks never speak
/// twice, and connection animation stays owned by [P2WlanDoubleRing].
class P2WlanBrandMark extends StatelessWidget {
  const P2WlanBrandMark({
    super.key,
    this.size = 24,
    this.color,
    this.secondaryColor,
    this.useBrandGradient = true,
    this.semanticLabel,
  });

  /// Canonical native sizes covered by the shared brand-mark contract.
  static const List<double> opticalSizes = <double>[16, 20, 24, 32, 48];

  final double size;
  final Color? color;
  final Color? secondaryColor;
  final bool useBrandGradient;
  final String? semanticLabel;

  @override
  Widget build(BuildContext context) {
    final brightness = Theme.of(context).brightness;
    final dark = brightness == Brightness.dark;
    final fallback = dark
        ? AppTokens.colorDarkTextPrimary
        : AppTokens.colorTextPrimary;
    final mark = SizedBox.square(
      dimension: size,
      child: CustomPaint(
        painter: _P2WlanBrandMarkPainter(
          size: size,
          foreground: color ?? fallback,
          gradient: useBrandGradient && color == null ? _brandMarkStops : null,
        ),
      ),
    );
    if (semanticLabel == null) return ExcludeSemantics(child: mark);
    return Semantics(
      label: semanticLabel,
      image: true,
      excludeSemantics: true,
      child: mark,
    );
  }
}

/// Deterministic vector double-ring ribbon with two endpoint nodes.
///
/// This is the static building block for login/dashboard/path visuals. It has
/// no ticker and never changes network state. [progress] is exposed for
/// connecting reveals; use [P2WlanConnectionVisual] when a one-shot handshake
/// transition is needed. Decorative by default; provide [semanticLabel] only
/// when the artwork itself carries accessible information.
class P2WlanDoubleRing extends StatelessWidget {
  const P2WlanDoubleRing({
    super.key,
    this.width = 450,
    this.height = 205,
    this.state = P2WlanDoubleRingState.idle,
    this.progress = 1.0,
    this.showNodes = true,
    this.semanticLabel,
    this.semanticValue,
  });

  final double width;
  final double height;
  final P2WlanDoubleRingState state;
  final double progress;
  final bool showNodes;
  final String? semanticLabel;
  final String? semanticValue;

  @override
  Widget build(BuildContext context) {
    final brightness = Theme.of(context).brightness;
    final colors = P2WlanColors.of(context);
    final artwork = SizedBox(
      width: width,
      height: height,
      child: RepaintBoundary(
        child: CustomPaint(
          painter: _P2WlanDoubleRingPainter(
            state: state,
            progress: progress.clamp(0.0, 1.0),
            showNodes: showNodes,
            brightness: brightness,
            colors: colors,
          ),
        ),
      ),
    );
    if (semanticLabel == null) return ExcludeSemantics(child: artwork);
    return Semantics(
      label: semanticLabel,
      value: semanticValue,
      image: true,
      excludeSemantics: true,
      child: artwork,
    );
  }
}

/// Deterministic one-shot handshake light trail over the double-ring path.
///
/// Drive [progress] from 0 to 1 once when a connection confirmation settles.
/// The trail fades in, travels through both loops and fades out by 1.0; start
/// and end frames are visually the static [P2WlanDoubleRing]. Reverse the
/// progress with [AppMotion.handshakeCancelCurve] for an interrupted attempt.
class P2WlanHandshakeTrace extends StatelessWidget {
  const P2WlanHandshakeTrace({
    super.key,
    required this.progress,
    this.width = 450,
    this.height = 205,
    this.color,
  });

  final double progress;
  final double width;
  final double height;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final value = progress.clamp(0.0, 1.0);
    if (value <= 0 || value >= 1) {
      return ExcludeSemantics(
        child: SizedBox(width: width, height: height),
      );
    }
    final dark = Theme.of(context).brightness == Brightness.dark;
    final stops = _brandStops(dark);
    final accent = color ?? stops.last;
    return ExcludeSemantics(
      child: SizedBox(
        width: width,
        height: height,
        child: CustomPaint(
          painter: _P2WlanHandshakeTracePainter(
            progress: value,
            accent: accent,
            highlight: stops.first,
          ),
        ),
      ),
    );
  }
}

List<Color> _brandStops(bool dark) => dark
    ? const [
        AppTokens.colorBrandStart,
        AppTokens.colorBrandMid,
        AppTokens.colorBrandEnd,
      ]
    : const [
        AppTokens.colorBrandDeepStart,
        AppTokens.colorBrandDeepMid,
        AppTokens.colorBrandDeepEnd,
      ];

/// Original P2WLAN brand mark gradient (blue -> green) shared by the app,
/// Dock and tray identity. Kept independent from the connection-ribbon tokens.
const List<Color> _brandMarkStops = <Color>[
  Color(0xFF46AEEB),
  Color(0xFF6EE192),
];

// ---------------------------------------------------------------------------
// Painters
// ---------------------------------------------------------------------------

class _P2WlanBrandMarkPainter extends CustomPainter {
  const _P2WlanBrandMarkPainter({
    required this.size,
    required this.foreground,
    required this.gradient,
  });

  final double size;
  final Color foreground;
  final List<Color>? gradient;

  // Original P2WLAN silhouette, normalised from the 290×190 artwork box
  // (viewBox 111 161 290 190). The mark is box-free and transparent; square
  // callers get the 29:19 visual centered vertically so wordmark and icon keep
  // one optical baseline.
  static const double _viewWidth = 322;
  static const double _viewHeight = 211;
  static const double _stroke = 50;
  static const double _offsetX = 16;
  static const double _offsetY = 10.5;

  Path _markPath() {
    Offset p(double x, double y) =>
        Offset(x - 111 + _offsetX, y - 161 + _offsetY);
    final start = p(256, 256);
    final path = Path()..moveTo(start.dx, start.dy);
    for (final c in const [
      [(282.0, 166.0), (372.0, 188.0), (372.0, 256.0)],
      [(372.0, 324.0), (282.0, 346.0), (256.0, 256.0)],
      [(230.0, 166.0), (140.0, 188.0), (140.0, 256.0)],
      [(140.0, 324.0), (230.0, 346.0), (256.0, 256.0)],
    ]) {
      final c1 = p(c[0].$1, c[0].$2);
      final c2 = p(c[1].$1, c[1].$2);
      final end = p(c[2].$1, c[2].$2);
      path.cubicTo(c1.dx, c1.dy, c2.dx, c2.dy, end.dx, end.dy);
    }
    return path;
  }

  @override
  void paint(Canvas canvas, Size canvasSize) {
    if (canvasSize.isEmpty) return;
    final scale = canvasSize.width / _viewWidth;
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = _stroke
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..isAntiAlias = true;
    if (gradient != null) {
      paint.shader = ui.Gradient.linear(
        const Offset(_offsetX, 0),
        const Offset(_viewWidth - _offsetX, 0),
        gradient!,
      );
    } else {
      paint.color = foreground;
    }
    canvas.save();
    canvas.translate(0, (canvasSize.height - _viewHeight * scale) / 2);
    canvas.scale(scale);
    canvas.drawPath(_markPath(), paint);
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _P2WlanBrandMarkPainter oldDelegate) =>
      oldDelegate.size != size ||
      oldDelegate.foreground != foreground ||
      oldDelegate.gradient != gradient;
}

class _P2WlanDoubleRingPainter extends CustomPainter {
  const _P2WlanDoubleRingPainter({
    required this.state,
    required this.progress,
    required this.showNodes,
    required this.brightness,
    required this.colors,
  });

  static const _designWidth = 220.0;
  static const _designHeight = 100.0;
  static const _center = Offset(110, 50);

  final P2WlanDoubleRingState state;
  final double progress;
  final bool showNodes;
  final Brightness brightness;
  final P2WlanColors colors;

  ({
    List<Color> stops,
    double ribbonOpacity,
    Color nodeStroke,
    Color nodeFill,
    bool nodeFilled,
    bool nodeHalo,
    bool connectingDot,
  })
  get _palette {
    final dark = brightness == Brightness.dark;
    const brand = [
      AppTokens.colorBrandStart,
      AppTokens.colorBrandMid,
      AppTokens.colorBrandEnd,
    ];
    return switch (state) {
      P2WlanDoubleRingState.idle => (
        stops: brand,
        ribbonOpacity: 0.42,
        nodeStroke: brand.first,
        nodeFill: dark ? const Color(0xFF0A1B2B) : Colors.white,
        nodeFilled: false,
        nodeHalo: false,
        connectingDot: false,
      ),
      P2WlanDoubleRingState.connecting => (
        stops: brand,
        ribbonOpacity: 0.28 + 0.58 * progress,
        nodeStroke: brand.first,
        nodeFill: dark ? const Color(0xFF0A1B2B) : Colors.white,
        nodeFilled: progress >= 0.98,
        nodeHalo: false,
        connectingDot: progress > 0 && progress < 0.98,
      ),
      P2WlanDoubleRingState.connected => (
        stops: brand,
        ribbonOpacity: 0.9,
        nodeStroke: brand.first,
        nodeFill: brightness == Brightness.dark
            ? AppTokens.colorBrandNode
            : Colors.white,
        nodeFilled: true,
        nodeHalo: true,
        connectingDot: false,
      ),
      P2WlanDoubleRingState.degraded => (
        stops: [colors.warningDot, colors.warningText, colors.warningDot],
        ribbonOpacity: 0.55,
        nodeStroke: colors.warningText,
        nodeFill: brightness == Brightness.dark
            ? colors.warningSurface
            : Colors.white,
        nodeFilled: true,
        nodeHalo: false,
        connectingDot: false,
      ),
      P2WlanDoubleRingState.offline => (
        stops: [colors.offline, colors.offline, colors.offline],
        ribbonOpacity: 0.24,
        nodeStroke: colors.offline,
        nodeFill: colors.surface,
        nodeFilled: false,
        nodeHalo: false,
        connectingDot: false,
      ),
    };
  }

  Path _strandPath(int i) {
    final t = i / 34.0;
    final a = t * 31 + 4;
    final b = 47 - t * 20;
    return Path()
      ..moveTo(10, 50)
      ..cubicTo(12, 50 - b, 52, 5 + a, 110, 50)
      ..cubicTo(168, 95 - a, 208, 50 + b, 210, 50)
      ..cubicTo(208, 50 - b, 168, 5 + a, 110, 50)
      ..cubicTo(52, 95 - a, 12, 50 + b, 10, 50);
  }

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

    final palette = _palette;
    final strandOpacity = (0.38 * palette.ribbonOpacity).clamp(0.0, 1.0);
    for (var i = 0; i < 35; i++) {
      final paint = Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.1
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round
        ..shader = ui.Gradient.linear(
          const Offset(10, 50),
          const Offset(210, 50),
          [
            for (final stop in palette.stops)
              stop.withValues(alpha: stop.a * strandOpacity),
          ],
          const [0.0, 0.48, 1.0],
        );
      canvas.drawPath(_strandPath(i), paint);
    }

    if (showNodes && state != P2WlanDoubleRingState.connected) {
      for (final center in const [Offset(10, 50), Offset(210, 50)]) {
        if (palette.nodeHalo) {
          canvas.drawCircle(
            center,
            12,
            Paint()..color = palette.nodeStroke.withValues(alpha: 0.14),
          );
        }
        canvas.drawCircle(
          center,
          7,
          Paint()
            ..style = palette.nodeFilled
                ? PaintingStyle.fill
                : PaintingStyle.stroke
            ..strokeWidth = palette.nodeFilled ? 0 : 3
            ..color = palette.nodeFilled
                ? palette.nodeFill
                : palette.nodeStroke,
        );
        if (palette.nodeFilled) {
          canvas.drawCircle(
            center,
            7,
            Paint()
              ..style = PaintingStyle.stroke
              ..strokeWidth = 3.2
              ..color = palette.nodeStroke,
          );
          canvas.drawCircle(center, 2.4, Paint()..color = palette.nodeStroke);
        }
      }
    }

    if (palette.connectingDot) {
      final point = _ringPoint(progress * math.pi * 2);
      canvas.drawCircle(
        point,
        10,
        Paint()..color = palette.stops.first.withValues(alpha: 0.18),
      );
      canvas.drawCircle(point, 5.5, Paint()..color = palette.nodeFill);
      canvas.drawCircle(
        point,
        5.5,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2.6
          ..color = palette.nodeStroke,
      );
      canvas.drawCircle(point, 2, Paint()..color = palette.stops.last);
    }
    canvas.restore();
  }

  Offset _ringPoint(double t) => Offset(
    _center.dx + 100 * math.sin(t),
    _center.dy + 42 * math.sin(t) * math.cos(t),
  );

  @override
  bool shouldRepaint(covariant _P2WlanDoubleRingPainter oldDelegate) =>
      oldDelegate.state != state ||
      oldDelegate.progress != progress ||
      oldDelegate.showNodes != showNodes ||
      oldDelegate.brightness != brightness ||
      oldDelegate.colors != colors;
}

class _P2WlanHandshakeTracePainter extends CustomPainter {
  const _P2WlanHandshakeTracePainter({
    required this.progress,
    required this.accent,
    required this.highlight,
  });

  final double progress;
  final Color accent;
  final Color highlight;

  Offset _point(double t) =>
      Offset(220 + 172 * math.sin(t), 102 + 120 * math.sin(t) * math.cos(t));

  Path _trailPath() {
    final tail = math.max(0.0, progress - 0.18);
    const steps = 44;
    final path = Path();
    for (var i = 0; i <= steps; i++) {
      final u = tail + (progress - tail) * (i / steps);
      final point = _point(u * math.pi * 2);
      if (i == 0) {
        path.moveTo(point.dx, point.dy);
      } else {
        path.lineTo(point.dx, point.dy);
      }
    }
    return path;
  }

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

    final envelope = math.sin(progress * math.pi).clamp(0.0, 1.0);
    if (envelope <= 0) {
      canvas.restore();
      return;
    }
    final trail = _trailPath();
    final glow = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 12
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..color = accent.withValues(alpha: 0.12 * envelope);
    final mid = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 5.5
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..color = accent.withValues(alpha: 0.34 * envelope);
    final core = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.2
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..color = Color.lerp(
        highlight,
        Colors.white,
        0.45,
      )!.withValues(alpha: 0.95 * envelope);
    canvas.drawPath(trail, glow);
    canvas.drawPath(trail, mid);
    canvas.drawPath(trail, core);

    final head = _point(progress * math.pi * 2);
    canvas.drawCircle(
      head,
      8,
      Paint()..color = accent.withValues(alpha: 0.22 * envelope),
    );
    canvas.drawCircle(
      head,
      4,
      Paint()..color = Colors.white.withValues(alpha: 0.96 * envelope),
    );
    canvas.drawCircle(
      head,
      2,
      Paint()..color = highlight.withValues(alpha: 0.95 * envelope),
    );
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _P2WlanHandshakeTracePainter oldDelegate) =>
      oldDelegate.progress != progress ||
      oldDelegate.accent != accent ||
      oldDelegate.highlight != highlight;
}
