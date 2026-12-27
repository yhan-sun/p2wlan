part of '../diagnostics_page.dart';

/// Compact double-ring status emblem for the diagnostics hero. Decorative
/// only: tone, text and actions already carry the real status contract.
class _DiagnosticStatusMark extends StatelessWidget {
  const _DiagnosticStatusMark({required this.tone});

  final StatusTone tone;

  @override
  Widget build(BuildContext context) {
    final colors = P2WlanColors.of(context);
    final dark = Theme.of(context).brightness == Brightness.dark;
    final palette = switch (tone) {
      StatusTone.good =>
        dark
            ? const [Color(0xFF43E8D2), Color(0xFF6EBDFF), Color(0xFF9B8BFF)]
            : const [Color(0xFF00A79D), Color(0xFF2E7DE8), Color(0xFF7651E8)],
      StatusTone.warn =>
        dark
            ? const [Color(0xFFFFD27A), Color(0xFFF1AE5A), Color(0xFF83C1FF)]
            : const [Color(0xFFB47A16), Color(0xFFCB8B28), Color(0xFF3F89D8)],
      StatusTone.bad =>
        dark
            ? [colors.dangerText, colors.warningText, colors.probing]
            : [colors.dangerText, colors.warningText, colors.probing],
      StatusTone.neutral => [
        colors.textPrimary,
        colors.textSecondary,
        colors.offline,
      ],
    };
    return RepaintBoundary(
      key: const Key('diagnostics-status-mark'),
      child: ExcludeSemantics(
        child: SizedBox(
          width: 112,
          height: 72,
          child: CustomPaint(
            painter: _DiagnosticStatusMarkPainter(
              tone: tone,
              gradient: palette,
              dark: dark,
            ),
          ),
        ),
      ),
    );
  }
}

class _DiagnosticStatusMarkPainter extends CustomPainter {
  const _DiagnosticStatusMarkPainter({
    required this.tone,
    required this.gradient,
    required this.dark,
  });

  final StatusTone tone;
  final List<Color> gradient;
  final bool dark;

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final h = size.height;
    final cx = w / 2;
    final cy = h / 2;
    final left = Offset(w * .07, cy);
    final right = Offset(w * .93, cy);
    final reach = right.dx - left.dx;
    final accent = gradient[1];
    final rect = Offset.zero & size;
    canvas.save();
    canvas.clipRect(rect);
    canvas.drawRect(
      rect,
      Paint()
        ..shader =
            RadialGradient(
              colors: [
                accent.withValues(alpha: dark ? .20 : .10),
                accent.withValues(alpha: 0),
              ],
            ).createShader(
              Rect.fromCenter(
                center: Offset(cx, cy),
                width: w * .8,
                height: h * 1.1,
              ),
            ),
    );
    final layers = 14;
    final dashed = tone == StatusTone.neutral;
    final visibility = switch (tone) {
      StatusTone.good => 1.0,
      StatusTone.warn => .9,
      StatusTone.bad => .86,
      StatusTone.neutral => .56,
    };
    final rectShader = Offset.zero & size;
    for (var i = 0; i < layers; i++) {
      final f = i / (layers - 1);
      final alpha = (visibility * (.07 + .64 * math.pow(1 - f, 1.3))).clamp(
        0.0,
        1.0,
      );
      final pen = Paint()
        ..shader = LinearGradient(
          colors: [
            for (final color in gradient) color.withValues(alpha: alpha),
          ],
        ).createShader(rectShader)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.05
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round;
      final amp = h * (.34 + .10 * (1 - f));
      final ctrlX = reach * (.14 + .035 * f);
      final ctrlY = amp * (1 - .10 * f);
      final path = Path()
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
      final drawPath = dashed ? _dash(path) : path;
      canvas.drawPath(drawPath, pen);
    }
    final filled = tone == StatusTone.good;
    final r = 3.6;
    for (final (index, point) in [left, right].indexed) {
      final color = index == 0 ? gradient[0] : gradient.last;
      if (filled) {
        canvas.drawCircle(
          point,
          r * 2.7,
          Paint()
            ..shader = RadialGradient(
              colors: [
                color.withValues(alpha: dark ? .38 : .22),
                color.withValues(alpha: 0),
              ],
            ).createShader(Rect.fromCircle(center: point, radius: r * 2.7)),
        );
        canvas.drawCircle(
          point,
          r,
          Paint()
            ..color = color
            ..style = PaintingStyle.stroke
            ..strokeWidth = 2,
        );
        canvas.drawCircle(point, r * .55, Paint()..color = Colors.white);
      } else {
        canvas.drawCircle(
          point,
          r * .86,
          Paint()
            ..color = color.withValues(alpha: .8)
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1.4,
        );
      }
    }
    if (tone == StatusTone.warn || tone == StatusTone.bad) {
      final color = tone == StatusTone.bad ? gradient[0] : gradient[0];
      final mark = Paint()
        ..color = color.withValues(alpha: .95)
        ..strokeWidth = 1.7
        ..strokeCap = StrokeCap.round;
      canvas.drawLine(Offset(cx, cy - 4.5), Offset(cx, cy + 1.2), mark);
      canvas.drawCircle(Offset(cx, cy + 4.6), 1.05, Paint()..color = color);
    } else if (tone == StatusTone.good) {
      canvas.drawCircle(
        Offset(cx, cy),
        2.7,
        Paint()..color = gradient[1].withValues(alpha: .95),
      );
      canvas.drawCircle(Offset(cx, cy), 1.15, Paint()..color = Colors.white);
    }
    canvas.restore();
  }

  Path _dash(Path source) {
    final result = Path();
    for (final metric in source.computeMetrics()) {
      var distance = 0.0;
      while (distance < metric.length) {
        final end = math.min(distance + 3.2, metric.length);
        result.addPath(metric.extractPath(distance, end), Offset.zero);
        distance += 5.8;
      }
    }
    return result;
  }

  @override
  bool shouldRepaint(covariant _DiagnosticStatusMarkPainter oldDelegate) =>
      oldDelegate.tone != tone || oldDelegate.dark != dark;
}
