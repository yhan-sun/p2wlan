part of '../dashboard_page.dart';

/// Each measured interval can emit one pair of traces. No periodic timer,
/// synthetic packets or traffic extrapolation between samples.
class _LiveRibbon extends StatefulWidget {
  const _LiveRibbon({required this.store});
  final StatusStore store;
  @override
  State<_LiveRibbon> createState() => _LiveRibbonState();
}

class _LiveRibbonState extends State<_LiveRibbon>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  late final _pulse = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 930),
    value: 1,
  );
  DateTime? _last;
  bool _enabled = false;
  int _upload = 0, _download = 0;
  bool _direct = false, _relay = false;
  bool _measured = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _listen(widget.store);
  }

  void _listen(StatusStore store) {
    _last = store.peerTransferSampleAt;
    store.addListener(_read);
    store.peerTrafficActivity.addListener(_read);
    _read();
  }

  void _detach(StatusStore store) {
    store.removeListener(_read);
    store.peerTrafficActivity.removeListener(_read);
  }

  @override
  void didUpdateWidget(_LiveRibbon oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.store != widget.store) {
      _detach(oldWidget.store);
      _pulse.value = 1;
      _listen(widget.store);
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _enabled =
        TickerMode.valuesOf(context).enabled &&
        !AppMotion.prefersReducedMotion(context);
    if (!_enabled) _pulse.value = 1;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) _pulse.value = 1;
  }

  void _read() {
    final store = widget.store;
    final at = store.peerTransferSampleAt;
    final start = store.peerTransferIntervalStartAt;
    final fresh = at != null && (_last == null || at.isAfter(_last!));
    _last = at;
    final scope = NetworkOverview.read(store).scopes
        .where((s) => s.isPrimary)
        .firstOrNull;
    final valid =
        scope != null &&
        scope.isRunning &&
        store.healthReachable &&
        !store.daemonBusy &&
        !store.snapshotStale &&
        !store.statusSnapshotTimedOut &&
        scope.snapshot?.hasFreshPeerSnapshot == true;
    final rate = valid && start != null && at != null && at.isAfter(start)
        ? _scopeRate(scope, store)
        : null;
    final direct =
        valid && scope.peers.any((p) => p.online && p.peer.isDirectVerified);
    final relay =
        valid && scope.peers.any((p) => p.online && p.peer.isRelayVerified);
    final up = rate?.uploadBytesPerSecond ?? 0;
    final down = rate?.downloadBytesPerSecond ?? 0;
    final measured = rate != null && (direct || relay);
    if ((_direct, _relay, _upload, _download, _measured) !=
        (direct, relay, up, down, measured)) {
      setState(() {
        _direct = direct;
        _relay = relay;
        _upload = up;
        _download = down;
        _measured = measured;
      });
    }
    if (!measured ||
        (up <= 0 && down <= 0) ||
        !_enabled ||
        (WidgetsBinding.instance.lifecycleState ?? AppLifecycleState.resumed) !=
            AppLifecycleState.resumed) {
      if (_pulse.value != 1) _pulse.value = 1;
    } else if (fresh) {
      _pulse.forward(from: 0);
    }
  }

  @override
  void dispose() {
    _detach(widget.store);
    WidgetsBinding.instance.removeObserver(this);
    _pulse.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!_measured) {
      return const P2WlanDoubleRing(state: P2WlanDoubleRingState.connected);
    }
    return CustomPaint(
      key: const Key('live-transfer-ribbon'),
      painter: _SilkPainter(
        _pulse,
        _upload,
        _download,
        _direct,
        _relay,
        Theme.of(context).brightness == Brightness.dark,
      ),
    );
  }
}

class _SilkPainter extends CustomPainter {
  _SilkPainter(
    this.pulse,
    this.upload,
    this.download,
    this.direct,
    this.relay,
    this.dark,
  ) : super(repaint: pulse);
  final Animation<double> pulse;
  final int upload, download;
  final bool direct, relay, dark;

  // Two continuous strips, with a narrow waist and a rolled edge at each end.
  static Path _strip() => Path()
    ..moveTo(10, 50)
    ..cubicTo(10, 6, 48, 8, 110, 43)
    ..cubicTo(166, 75, 205, 76, 210, 50)
    ..cubicTo(210, 94, 172, 92, 110, 57)
    ..cubicTo(54, 25, 15, 24, 10, 50)
    ..close();

  static final _band = _strip();
  static final _spine =
      (Path()
            ..moveTo(10, 50)
            ..cubicTo(12, 16, 51, 17, 110, 50)
            ..cubicTo(169, 83, 208, 84, 210, 50))
          .computeMetrics()
          .first;

  @override
  void paint(Canvas canvas, Size size) {
    final scale = math.min(size.width / 220, size.height / 100);
    if (scale <= 0) return;
    canvas.save();
    canvas.translate(size.width / 2, size.height / 2);
    canvas.scale(scale);
    canvas.translate(-110, -50);
    final teal = dark ? const Color(0xff43eed7) : const Color(0xff00ac9e);
    final violet = dark ? const Color(0xffac92ff) : const Color(0xff7456ef);
    final amber = dark ? const Color(0xffffcb79) : const Color(0xffdb8526);
    final blue = dark ? const Color(0xff60c5ff) : const Color(0xff258ce6);
    void strip(bool front, int bytes) {
      final middle = relay && (!direct || !front) ? amber : blue;
      final satin = LinearGradient(
        colors: [
          teal,
          Color.lerp(teal, blue, .37)!,
          middle,
          Color.lerp(middle, violet, .58)!,
          violet,
        ],
        stops: const [0, .21, .5, .8, 1],
      ).createShader(const Rect.fromLTWH(10, 0, 200, 100));
      canvas.drawPath(_band, Paint()..shader = satin);
      canvas.save();
      canvas.clipPath(_band);
      canvas.drawRect(
        const Rect.fromLTWH(0, 0, 220, 100),
        Paint()
          ..shader = LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: const [
              Color(0x64ffffff),
              Color(0x00ffffff),
              Color(0x26001b70),
            ],
          ).createShader(const Rect.fromLTWH(0, 15, 220, 70)),
      );
      if (!front) {
        canvas.drawCircle(
          const Offset(110, 50),
          32,
          Paint()
            ..shader = const RadialGradient(
              colors: [Color(0x98092c60), Color(0x00092c60)],
            ).createShader(const Rect.fromLTWH(78, 18, 64, 64)),
        );
      }
      final t = pulse.value;
      if (bytes > 0 && t > 0 && t < 1) {
        final strength = (math.log(1 + bytes) / math.log(10000001)).clamp(
          0.0,
          1.0,
        );
        final pos = _spine
            .getTangentForOffset(_spine.length * (front ? t : 1 - t))!
            .position;
        final radius = 14 + strength * 12;
        final light = Colors.white.withValues(
          alpha: (.62 + .36 * strength) * math.sin(t * math.pi),
        );
        canvas.drawCircle(
          pos,
          radius,
          Paint()
            ..shader = RadialGradient(
              colors: [
                light,
                light.withValues(alpha: light.a * .48),
                const Color(0x00ffffff),
              ],
              stops: const [0, .34, 1],
            ).createShader(Rect.fromCircle(center: pos, radius: radius)),
        );
        final pathT = front ? t : 1 - t;
        canvas.drawPath(
          _spine.extractPath(
            math.max(0, pathT * _spine.length - 8),
            math.min(_spine.length, pathT * _spine.length + 8),
          ),
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 2
            ..strokeCap = StrokeCap.round
            ..color = light,
        );
      }
      canvas.restore();
    }

    strip(false, download);
    canvas.translate(0, 100);
    canvas.scale(1, -1);
    strip(true, upload);
    canvas.restore();
  }

  @override
  bool shouldRepaint(_SilkPainter old) =>
      (upload, download, direct, relay, dark, pulse) !=
      (old.upload, old.download, old.direct, old.relay, old.dark, old.pulse);
}
