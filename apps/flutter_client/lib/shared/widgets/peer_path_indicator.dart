import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../app/app_strings.dart';
import '../../app/p2wlan_colors.dart';
import '../../core/models/diagnostics_models.dart';

/// Shared presentation of a peer's verified path state.
///
/// Fact mapping stays with the authoritative [PeerSnapshot] getters. This
/// component only chooses presentation: line style + nodes + localized text,
/// so color is never the only distinction and the glyph is never announced.
enum PeerPathKind { direct, relay, pending, unknown, stale }

/// Maps verified snapshot facts to a path presentation state.
///
/// [current] must reflect the owning scope's snapshot freshness. A stale or
/// inactive scope is never relabeled as a current path from old peer fields.
PeerPathKind peerPathKind(PeerSnapshot peer, {bool current = true}) {
  if (!current) return PeerPathKind.stale;
  if (!peer.online || peer.path == 'offline') return PeerPathKind.unknown;
  if (peer.isDirectVerified) return PeerPathKind.direct;
  if (peer.isRelayVerified) return PeerPathKind.relay;
  return PeerPathKind.pending;
}

String peerPathLabel(AppStrings strings, PeerPathKind kind) => switch (kind) {
  PeerPathKind.direct => strings.p2pDirectLabel,
  PeerPathKind.relay => strings.relayChipLabel,
  PeerPathKind.pending => strings.probing,
  PeerPathKind.unknown => strings.offline,
  PeerPathKind.stale => strings.stale,
};

Color peerPathColor(P2WlanColors colors, PeerPathKind kind) => switch (kind) {
  PeerPathKind.direct => colors.direct,
  PeerPathKind.relay => colors.relay,
  PeerPathKind.pending => colors.probing,
  PeerPathKind.unknown => colors.offline,
  PeerPathKind.stale => colors.offline,
};

/// Decorative vector path: solid direct, relay with a middle node, dashed
/// pending, dotted unknown, dotted + slash for stale. Never speaks by itself.
class PeerPathGlyph extends StatelessWidget {
  const PeerPathGlyph({
    super.key,
    required this.kind,
    this.size = const Size(40, 18),
    this.color,
  });

  final PeerPathKind kind;
  final Size size;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final colors = P2WlanColors.of(context);
    return ExcludeSemantics(
      child: SizedBox(
        width: size.width,
        height: size.height,
        child: CustomPaint(
          painter: _PeerPathGlyphPainter(
            kind: kind,
            color: color ?? peerPathColor(colors, kind),
          ),
        ),
      ),
    );
  }
}

class _PeerPathGlyphPainter extends CustomPainter {
  const _PeerPathGlyphPainter({required this.kind, required this.color});

  final PeerPathKind kind;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.width < 8 || size.height < 8) return;
    final cy = size.height / 2;
    final compact = size.height <= 14;
    final radius = compact ? 2.2 : 2.8;
    final strokeWidth = compact ? 1.5 : 1.8;
    final inset = compact ? 3.5 : 4.5;
    final left = inset;
    final right = size.width - inset;
    final lineStart = left + radius;
    final lineEnd = right - radius;
    if (lineEnd <= lineStart) return;

    final line = Paint()
      ..color = color
      ..strokeWidth = strokeWidth
      ..strokeCap = StrokeCap.round
      ..style = PaintingStyle.stroke;

    switch (kind) {
      case PeerPathKind.direct:
        canvas.drawLine(Offset(lineStart, cy), Offset(lineEnd, cy), line);
        _drawEndpoint(canvas, left, cy, radius, strokeWidth, filled: true);
        _drawEndpoint(canvas, right, cy, radius, strokeWidth, filled: true);
      case PeerPathKind.relay:
        canvas.drawLine(Offset(lineStart, cy), Offset(lineEnd, cy), line);
        _drawEndpoint(canvas, left, cy, radius, strokeWidth, filled: true);
        _drawEndpoint(canvas, right, cy, radius, strokeWidth, filled: true);
        final nodeWidth = compact ? 4.8 : 6.4;
        final nodeRect = RRect.fromRectAndRadius(
          Rect.fromCenter(
            center: Offset((left + right) / 2, cy),
            width: nodeWidth,
            height: nodeWidth,
          ),
          Radius.circular(compact ? 1 : 1.4),
        );
        canvas.drawRRect(nodeRect, Paint()..color = color);
      case PeerPathKind.pending:
        _drawDashed(
          canvas,
          lineStart,
          lineEnd,
          cy,
          line,
          dash: compact ? 2.4 : 3.0,
          gap: compact ? 2.2 : 2.6,
        );
        _drawEndpoint(canvas, left, cy, radius, strokeWidth, filled: false);
        _drawEndpoint(canvas, right, cy, radius, strokeWidth, filled: false);
      case PeerPathKind.unknown:
        _drawDashed(
          canvas,
          lineStart,
          lineEnd,
          cy,
          line,
          dash: compact ? 1.0 : 1.25,
          gap: compact ? 2.0 : 2.4,
        );
        _drawEndpoint(canvas, left, cy, radius, strokeWidth, filled: false);
        _drawEndpoint(canvas, right, cy, radius, strokeWidth, filled: false);
      case PeerPathKind.stale:
        _drawDashed(
          canvas,
          lineStart,
          lineEnd,
          cy,
          line,
          dash: compact ? 1.0 : 1.25,
          gap: compact ? 2.0 : 2.4,
        );
        _drawEndpoint(canvas, left, cy, radius, strokeWidth, filled: false);
        _drawEndpoint(canvas, right, cy, radius, strokeWidth, filled: false);
        final cx = (left + right) / 2;
        canvas.drawLine(
          Offset(cx - radius * 0.9, cy + radius * 1.25),
          Offset(cx + radius * 0.9, cy - radius * 1.25),
          line,
        );
    }
  }

  void _drawEndpoint(
    Canvas canvas,
    double cx,
    double cy,
    double radius,
    double strokeWidth, {
    required bool filled,
  }) {
    final paint = Paint()..color = color;
    if (!filled) {
      paint
        ..style = PaintingStyle.stroke
        ..strokeWidth = strokeWidth;
    }
    canvas.drawCircle(Offset(cx, cy), radius, paint);
  }

  void _drawDashed(
    Canvas canvas,
    double start,
    double end,
    double y,
    Paint paint, {
    required double dash,
    required double gap,
  }) {
    var x = start;
    while (x < end) {
      final next = math.min(x + dash, end);
      canvas.drawLine(Offset(x, y), Offset(next, y), paint);
      x = next + gap;
    }
  }

  @override
  bool shouldRepaint(covariant _PeerPathGlyphPainter oldDelegate) =>
      oldDelegate.kind != kind || oldDelegate.color != color;
}

/// Glyph plus one localized label. The combined semantics node reads the path
/// once; the visual text is excluded from semantics to prevent duplication.
class PeerPathIndicator extends StatelessWidget {
  const PeerPathIndicator({
    super.key,
    required this.kind,
    this.label,
    this.compact = false,
    this.semanticLabel,
    this.labelStyle,
  });

  PeerPathIndicator.fromPeer({
    Key? key,
    required PeerSnapshot peer,
    bool current = true,
    bool compact = false,
    String? label,
    String? semanticLabel,
    TextStyle? labelStyle,
  }) : this(
         key: key,
         kind: peerPathKind(peer, current: current),
         label: label,
         compact: compact,
         semanticLabel: semanticLabel,
         labelStyle: labelStyle,
       );

  final PeerPathKind kind;
  final String? label;
  final bool compact;
  final String? semanticLabel;
  final TextStyle? labelStyle;

  @override
  Widget build(BuildContext context) {
    final strings = AppStringsScope.of(context);
    final colors = P2WlanColors.of(context);
    final text = label ?? peerPathLabel(strings, kind);
    final tone = peerPathColor(colors, kind);
    final base =
        labelStyle ??
        Theme.of(context).textTheme.bodySmall ??
        const TextStyle(fontSize: 12);
    final style = base.copyWith(
      color: tone,
      fontWeight: labelStyle?.fontWeight ?? FontWeight.w600,
      height: labelStyle?.height ?? 1.2,
      fontSize: compact ? (labelStyle?.fontSize ?? 11) : labelStyle?.fontSize,
    );
    return Semantics(
      label: semanticLabel ?? text,
      excludeSemantics: true,
      child: Wrap(
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: compact ? 4 : 6,
        runSpacing: 2,
        children: [
          PeerPathGlyph(
            kind: kind,
            size: compact ? const Size(24, 12) : const Size(40, 18),
          ),
          Text(text, style: style),
        ],
      ),
    );
  }
}
