import 'package:flutter/material.dart';

import '../../../shared/widgets/p2wlan_brand.dart';
import '../../../shared/widgets/p2wlan_connection_visual.dart';

/// Thin group-D adapter over the shared P2WLAN double-ring visual API.
///
/// Painting, one-shot handshake timing, cancellation, reduced-motion fallback,
/// offscreen/background stopping and semantics all come from group A's
/// [P2WlanConnectionVisual] / [P2WlanDoubleRing]. D only maps page-local
/// presentation flags to [P2WlanDoubleRingState] and keeps the compact layout
/// slot contract used by devices, rooms, speed test and wake surfaces.
class DualRingRibbon extends StatefulWidget {
  const DualRingRibbon({
    super.key,
    this.height = 88,
    this.active = true,
    this.startOnMount = false,
    this.playKey,
    this.semanticLabel,
    this.compact = false,
  });

  final double height;
  final bool active;
  final bool startOnMount;
  final Object? playKey;
  final String? semanticLabel;
  final bool compact;

  @override
  State<DualRingRibbon> createState() => _DualRingRibbonState();
}

class _DualRingRibbonState extends State<DualRingRibbon> {
  late P2WlanDoubleRingState _phase;
  var _connectScheduled = false;

  P2WlanDoubleRingState get _restingPhase => widget.active
      ? P2WlanDoubleRingState.connected
      : P2WlanDoubleRingState.offline;

  @override
  void initState() {
    super.initState();
    final playOnMount = widget.startOnMount && widget.active;
    _phase = playOnMount ? P2WlanDoubleRingState.idle : _restingPhase;
    if (playOnMount) _scheduleConnect();
  }

  void _scheduleConnect() {
    if (_connectScheduled) return;
    _connectScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _connectScheduled = false;
      if (!mounted) return;
      final next = _restingPhase;
      if (next != _phase) setState(() => _phase = next);
    });
  }

  @override
  void didUpdateWidget(covariant DualRingRibbon oldWidget) {
    super.didUpdateWidget(oldWidget);
    final replay =
        widget.active &&
        (widget.playKey != oldWidget.playKey ||
            (!oldWidget.active && widget.active) ||
            (widget.startOnMount && !oldWidget.startOnMount));
    if (replay) {
      if (_phase != P2WlanDoubleRingState.idle) {
        setState(() => _phase = P2WlanDoubleRingState.idle);
      }
      _scheduleConnect();
      return;
    }
    final next = _restingPhase;
    if (next != _phase) setState(() => _phase = next);
  }

  @override
  Widget build(BuildContext context) {
    final label = widget.semanticLabel;
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.hasBoundedWidth
            ? constraints.maxWidth
            : 320.0;
        return P2WlanConnectionVisual(
          phase: _phase,
          width: width,
          height: widget.height,
          animate: true,
          semanticLabel: label == null || label.isEmpty ? null : label,
        );
      },
    );
  }
}
