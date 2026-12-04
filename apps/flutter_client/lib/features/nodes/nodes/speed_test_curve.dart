part of '../nodes_page.dart';

/// Shape-preserving chart geometry in milliseconds / Mbps. The smooth path
/// includes every measured point, never overshoots adjacent readings, and
/// never draws a bridge across missing or invalid samples.
abstract final class SpeedTestCurve {
  /// Use at most five divisions labeled with readable round numbers.
  static List<double> axisTicks(double ceiling) {
    if (!ceiling.isFinite || ceiling <= 0) return const [0];
    final target = ceiling / 5;
    if (target <= 0) return const [0];
    final magnitude = math
        .pow(10, (math.log(target) / math.ln10).floor())
        .toDouble();
    if (magnitude <= 0) return const [0];
    final base = target / magnitude;
    final multiple = const [
      1.0,
      2.0,
      2.5,
      5.0,
      10.0,
    ].firstWhere((candidate) => candidate >= base - 1e-10, orElse: () => 10);
    final step = magnitude * multiple;
    return [
      for (
        var line = 0;
        line <= 5 && step * line <= ceiling * (1 + 1e-10);
        line++
      )
        step * line,
    ];
  }

  static Iterable<({List<Offset> points, List<(Offset, Offset, Offset)> spans})>
  segments(
    List<SpeedTestPoint> samples,
    double Function(SpeedTestPoint) reading,
  ) sync* {
    var points = <Offset>[];
    for (final sample in samples) {
      final value = reading(sample);
      if (!sample.measured ||
          !value.isFinite ||
          value < 0 ||
          (points.isNotEmpty && sample.elapsedMs <= points.last.dx)) {
        if (points.isNotEmpty) {
          yield (points: points, spans: _spans(points));
          points = <Offset>[];
        }
        continue;
      }
      points.add(Offset(sample.elapsedMs.toDouble(), value));
    }
    if (points.isNotEmpty) yield (points: points, spans: _spans(points));
  }

  static List<(Offset, Offset, Offset)> _spans(List<Offset> points) {
    if (points.length < 2) return const [];
    final slopes = [
      for (var i = 1; i < points.length; i++)
        (points[i].dy - points[i - 1].dy) / (points[i].dx - points[i - 1].dx),
    ];
    final tangents = [
      slopes.first,
      for (var i = 1; i < points.length - 1; i++)
        _tangent(
          slopes[i - 1],
          slopes[i],
          points[i].dx - points[i - 1].dx,
          points[i + 1].dx - points[i].dx,
        ),
      slopes.last,
    ];
    final spans = <(Offset, Offset, Offset)>[];
    for (var i = 0; i < points.length - 1; i++) {
      final a = points[i];
      final b = points[i + 1];
      final dx = (b.dx - a.dx) / 3;
      final low = math.min(a.dy, b.dy);
      final high = math.max(a.dy, b.dy);
      final c1 = (a.dy + tangents[i] * dx).clamp(low, high).toDouble();
      final c2 = (b.dy - tangents[i + 1] * dx).clamp(low, high).toDouble();
      // Ordered controls keep the curve monotone even for abrupt samples.
      final rising = a.dy <= b.dy;
      final reverse = rising ? c1 > c2 : c1 < c2;
      final middle = (c1 + c2) / 2;
      spans.add((
        Offset(a.dx + dx, reverse ? middle : c1),
        Offset(b.dx - dx, reverse ? middle : c2),
        b,
      ));
    }
    return spans;
  }

  static double _tangent(double a, double b, double before, double after) {
    if (a == 0 || b == 0 || a.sign != b.sign) return 0;
    final w1 = 2 * after + before;
    final w2 = after + 2 * before;
    return (w1 + w2) / (w1 / a + w2 / b);
  }
}
