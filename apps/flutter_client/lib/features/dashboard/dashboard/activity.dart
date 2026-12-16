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

typedef _TrafficPoint = ({DateTime at, int up, int down});

/// A bounded view of a single runtime's *observed*, directional peer rates.
/// No independent polling, no timers and no extrapolation between refreshes.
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

class _NetworkActivityState extends State<_NetworkActivity> {
  List<_TrafficPoint> _points = const [];
  Object? _owner;
  int? _uptime;

  @override
  void initState() {
    super.initState();
    _observe();
  }

  @override
  void didUpdateWidget(_NetworkActivity oldWidget) {
    super.didUpdateWidget(oldWidget);
    _observe();
  }

  void _observe() {
    final scope = widget.scope;
    final snapshot = scope.snapshot;
    final rate = widget.rate;
    final at = widget.store.peerTransferSampleAt;
    if (!scope.isPrimary ||
        !scope.isRunning ||
        snapshot == null ||
        !snapshot.hasFreshPeerSnapshot ||
        rate == null ||
        at == null) {
      _points = const [];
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
      _points = const [];
    }
    _owner = owner;
    _uptime = snapshot.uptimeMs;
    if (_points.isNotEmpty && _points.last.at == at) return;
    // Background resumes and missing samples leave a visible gap. Keep a
    // hard cap even if manual refreshes are faster than the normal 1Hz.
    _points = [
      for (final point in _points.skip(_points.length >= 61 ? 1 : 0))
        if (at.difference(point.at) <= _window) point,
      (
        at: at,
        up: rate.uploadBytesPerSecond,
        down: rate.downloadBytesPerSecond,
      ),
    ];
  }

  static const _window = Duration(seconds: 60);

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
      return Text(
        strings.homeAwaitingRateSamples,
        key: const Key('home-activity-pending'),
        style: style,
      );
    }
    final directions = [
      (
        Icons.arrow_upward_rounded,
        strings.trafficUpload,
        current.uploadBytesPerSecond,
        colors.direct,
      ),
      (
        Icons.arrow_downward_rounded,
        strings.trafficDownload,
        current.downloadBytesPerSecond,
        colors.probing,
      ),
    ];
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
                  Icon(direction.$1, size: 16, color: direction.$4),
                  Flexible(
                    child: Text(
                      '${direction.$2}  ${formatTransferRate(direction.$3)}',
                      style: style,
                    ),
                  ),
                ],
              ),
            if (_points.isNotEmpty)
              Text(
                formatElapsedTime(_window.inMilliseconds, strings: strings),
                style: style,
              ),
          ],
        ),
        if (_points.isNotEmpty)
          RepaintBoundary(
            child: CustomPaint(
              key: const Key('home-activity-plot'),
              size: const Size(double.infinity, 72),
              painter: _ActivityPainter(
                points: _points,
                window: _window,
                up: colors.direct,
                down: colors.probing,
                divider: colors.divider,
              ),
            ),
          ),
      ],
    );
  }
}

/// Shared scale, mirrored around zero. Isolated samples are dots, not
/// made-up line segments extending to either edge of the chart.
class _ActivityPainter extends CustomPainter {
  const _ActivityPainter({
    required this.points,
    required this.window,
    required this.up,
    required this.down,
    required this.divider,
  });

  final List<_TrafficPoint> points;
  final Duration window;
  final Color up;
  final Color down;
  final Color divider;

  @override
  void paint(Canvas canvas, Size size) {
    if (points.isEmpty || size.width < 8 || size.height < 12) return;
    var peak = 1;
    for (final sample in points) {
      if (sample.up > peak) peak = sample.up;
      if (sample.down > peak) peak = sample.down;
    }
    final middle = size.height / 2;
    final rule = Paint()
      ..color = divider
      ..strokeWidth = 1;
    canvas.drawLine(Offset(0, middle), Offset(size.width, middle), rule);
    final end = points.last.at;
    for (final upload in [true, false]) {
      final pen = Paint()
        ..color = upload ? up : down
        ..strokeWidth = 1.7
        ..strokeCap = StrokeCap.round;
      Offset? previous;
      DateTime? lastAt;
      for (final sample in points) {
        final x =
            size.width -
            3 -
            (size.width - 6) *
                end.difference(sample.at).inMicroseconds /
                window.inMicroseconds;
        final delta = (middle - 6) * (upload ? sample.up : sample.down) / peak;
        final point = Offset(x, middle + (upload ? -1 : 1) * (delta + 2.5));
        if (previous != null &&
            lastAt != null &&
            sample.at.difference(lastAt) <= const Duration(seconds: 5)) {
          canvas.drawLine(previous, point, pen);
        } else {
          canvas.drawCircle(point, 1.7, pen);
        }
        previous = point;
        lastAt = sample.at;
      }
      if (previous != null) canvas.drawCircle(previous, 2.5, pen);
    }
  }

  @override
  bool shouldRepaint(_ActivityPainter oldDelegate) =>
      points != oldDelegate.points ||
      window != oldDelegate.window ||
      up != oldDelegate.up ||
      down != oldDelegate.down ||
      divider != oldDelegate.divider;
}
