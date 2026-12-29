import 'package:flutter/material.dart';

import '../../app/app_tokens.dart';
import 'app_motion.dart';
import 'p2wlan_brand.dart';

/// Shared double-ring connection visual with a one-shot handshake trace.
///
/// The caller owns authoritative connection state and passes the presentation
/// [phase]. Entering [P2WlanDoubleRingState.connected] plays the light trail
/// once; leaving it cancels/reverses an in-flight trail. The animation is
/// interruptible, does not loop, stops when offscreen or backgrounded, and
/// renders a static settled double ring when reduced motion is requested.
/// Page content never rebuilds: only the artwork's painter repaints.
class P2WlanConnectionVisual extends StatefulWidget {
  const P2WlanConnectionVisual({
    super.key,
    required this.phase,
    this.progress = 1.0,
    this.width = 450,
    this.height = 205,
    this.animate = true,
    this.showNodes = true,
    this.connectedArtwork,
    this.semanticLabel,
    this.semanticValue,
  });

  final P2WlanDoubleRingState phase;

  /// Reveal progress for [P2WlanDoubleRingState.connecting]; ignored by the
  /// static settled states. Values outside 0..1 are clamped by the painter.
  final double progress;
  final double width;
  final double height;

  /// `false` is the explicit static fallback: no ticker, no handshake trace.
  final bool animate;
  final bool showNodes;
  final Widget? connectedArtwork;
  final String? semanticLabel;
  final String? semanticValue;

  @override
  State<P2WlanConnectionVisual> createState() => _P2WlanConnectionVisualState();
}

class _P2WlanConnectionVisualState extends State<P2WlanConnectionVisual>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  late final AnimationController _handshake = AnimationController(
    vsync: this,
    value: 1.0,
  );
  final ValueNotifier<bool> _traceVisible = ValueNotifier(false);
  bool _reducedMotion = false;
  bool _tickerEnabled = true;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reducedMotion = AppMotion.prefersReducedMotion(context);
    _tickerEnabled = TickerMode.valuesOf(context).enabled;
    if (_reducedMotion || !_tickerEnabled) {
      _handshake.stop();
      _handshake.value = 1.0;
      _setTraceVisible(false);
    }
  }

  @override
  void didUpdateWidget(covariant P2WlanConnectionVisual oldWidget) {
    super.didUpdateWidget(oldWidget);
    final nowConnected = widget.phase == P2WlanDoubleRingState.connected;
    final wasConnected = oldWidget.phase == P2WlanDoubleRingState.connected;
    if (nowConnected && !wasConnected) {
      _playHandshake();
    } else if (!nowConnected && wasConnected) {
      _cancelHandshake();
    } else if (!nowConnected && _handshake.isAnimating) {
      _cancelHandshake();
    }
    if (!widget.animate && _handshake.isAnimating) {
      _finishStatic();
    }
  }

  void _playHandshake() {
    if (!widget.animate ||
        _reducedMotion ||
        !_tickerEnabled ||
        !_isAppResumed) {
      _finishStatic();
      return;
    }
    final duration = AppMotion.handshakeDurationOf(context);
    if (duration == Duration.zero) {
      _finishStatic();
      return;
    }
    _handshake.stop();
    _handshake.duration = duration;
    _handshake.value = 0;
    _setTraceVisible(true);
    _handshake.forward().whenCompleteOrCancel(() {
      if (mounted && !_handshake.isAnimating) _setTraceVisible(false);
    });
  }

  void _cancelHandshake() {
    if (!widget.animate || _reducedMotion) {
      _finishStatic();
      return;
    }
    if (_handshake.value <= 0 ||
        (_handshake.value >= 1 && !_handshake.isAnimating)) {
      _setTraceVisible(false);
      return;
    }
    final duration = AppMotion.handshakeCancelDurationOf(context);
    if (duration == Duration.zero) {
      _finishStatic();
      return;
    }
    _setTraceVisible(true);
    _handshake
        .animateBack(
          0,
          duration: duration,
          curve: AppMotion.handshakeCancelCurve,
        )
        .whenCompleteOrCancel(() {
          if (mounted && !_handshake.isAnimating) _setTraceVisible(false);
        });
  }

  void _finishStatic() {
    _handshake.stop();
    _handshake.value = 1.0;
    _setTraceVisible(false);
  }

  void _setTraceVisible(bool visible) {
    if (_traceVisible.value != visible) _traceVisible.value = visible;
  }

  bool get _isAppResumed {
    final state = WidgetsBinding.instance.lifecycleState;
    return state == null || state == AppLifecycleState.resumed;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) {
      // Stop while backgrounded and settle; do not replay when resumed.
      _finishStatic();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _traceVisible.dispose();
    _handshake.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final artwork = SizedBox(
      width: widget.width,
      height: widget.height,
      child: Stack(
        fit: StackFit.expand,
        children: [
          if (widget.phase == P2WlanDoubleRingState.connected &&
              widget.connectedArtwork != null)
            widget.connectedArtwork!
          else
            P2WlanDoubleRing(
              width: widget.width,
              height: widget.height,
              state: widget.phase,
              progress: widget.progress,
              showNodes: widget.showNodes,
            ),
          ValueListenableBuilder<bool>(
            valueListenable: _traceVisible,
            builder: (context, visible, child) {
              if (!visible) return const SizedBox.shrink();
              return AnimatedBuilder(
                animation: _handshake,
                builder: (context, child) => P2WlanHandshakeTrace(
                  progress: _handshake.value,
                  width: widget.width,
                  height: widget.height,
                ),
              );
            },
          ),
        ],
      ),
    );
    if (widget.semanticLabel == null) return ExcludeSemantics(child: artwork);
    return Semantics(
      label: widget.semanticLabel,
      value: widget.semanticValue,
      image: true,
      excludeSemantics: true,
      child: artwork,
    );
  }
}

/// Convenience for validation/boards: the shared handshake duration when motion
/// is allowed, or zero when the platform asks for reduced motion.
Duration p2wlanHandshakeDurationFor(BuildContext context) =>
    AppMotion.prefersReducedMotion(context)
    ? Duration.zero
    : AppTokens.durationHandshake;
