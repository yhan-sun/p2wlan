import 'package:flutter/material.dart';

import '../../app/app_tokens.dart';

/// Restrained timing shared by navigation, feedback and disclosure surfaces.
abstract final class AppMotion {
  static const Curve curve = Curves.easeOutCubic;
  static const Curve revealCurve = Curves.easeOutQuart;
  static const Curve collapseCurve = Curves.easeInOutCubic;
  static const _dismissDuration = AppTokens.durationDismiss;

  /// One-shot double-ring handshake curves. Callers own when a transition is
  /// confirmed; these curves only shape travel, settle and cancellation.
  static const Curve handshakeCurve = AppTokens.curveHandshake;
  static const Curve handshakeSettleCurve = AppTokens.curveHandshakeSettle;
  static const Curve handshakeCancelCurve = AppTokens.curveHandshakeCancel;

  /// True when motion must be replaced by a static, settled rendering.
  static bool prefersReducedMotion(BuildContext context) =>
      MediaQuery.disableAnimationsOf(context);

  static Duration handshakeDurationOf(BuildContext context) =>
      prefersReducedMotion(context)
      ? Duration.zero
      : AppTokens.durationHandshake;

  static Duration handshakeSettleDurationOf(BuildContext context) =>
      prefersReducedMotion(context)
      ? Duration.zero
      : AppTokens.durationHandshakeSettle;

  static Duration handshakeCancelDurationOf(BuildContext context) =>
      prefersReducedMotion(context)
      ? Duration.zero
      : AppTokens.durationHandshakeCancel;

  static Duration durationOf(BuildContext context) =>
      MediaQuery.disableAnimationsOf(context)
      ? Duration.zero
      : AppTokens.durationDisclosure;

  static Duration feedbackDurationOf(BuildContext context) =>
      MediaQuery.disableAnimationsOf(context)
      ? Duration.zero
      : AppTokens.durationFast;

  static Duration navigationDurationOf(BuildContext context) =>
      MediaQuery.disableAnimationsOf(context)
      ? Duration.zero
      : AppTokens.durationNavigation;

  static Duration dismissDurationOf(BuildContext context) =>
      MediaQuery.disableAnimationsOf(context)
      ? Duration.zero
      : _dismissDuration;

  static AnimationStyle menuStyleOf(BuildContext context) =>
      MediaQuery.disableAnimationsOf(context)
      ? AnimationStyle.noAnimation
      : const AnimationStyle(
          duration: AppTokens.durationMedium,
          reverseDuration: _dismissDuration,
          curve: curve,
          reverseCurve: collapseCurve,
        );

  static AnimationStyle panelStyleOf(BuildContext context) =>
      MediaQuery.disableAnimationsOf(context)
      ? AnimationStyle.noAnimation
      : const AnimationStyle(
          duration: AppTokens.durationPanel,
          reverseDuration: AppTokens.durationMedium,
          curve: revealCurve,
          reverseCurve: collapseCurve,
        );

  static AnimationStyle expansionStyleOf(BuildContext context) =>
      AnimationStyle(
        duration: durationOf(context),
        reverseDuration: dismissDurationOf(context),
        curve: revealCurve,
        reverseCurve: collapseCurve,
      );

  static AnimationStyle dialogStyleOf(BuildContext context) =>
      MediaQuery.disableAnimationsOf(context)
      ? AnimationStyle.noAnimation
      : const AnimationStyle(
          duration: AppTokens.durationNavigation,
          reverseDuration: _dismissDuration,
          curve: revealCurve,
          reverseCurve: collapseCurve,
        );

  /// Outgoing icons are visual decoration only, including old loading
  /// indicators. Their semantics and hit testing must stop immediately.
  static Widget iconLayout(
    Widget? currentChild,
    List<Widget> previousChildren,
  ) => Stack(
    alignment: Alignment.center,
    children: [
      for (final previous in previousChildren)
        IgnorePointer(child: ExcludeSemantics(child: previous)),
      ?currentChild,
    ],
  );

  // Keep the parent hit box and icon slot stable; only the glyph moves.
  static Widget iconTransition(Widget child, Animation<double> animation) =>
      FadeTransition(
        opacity: animation,
        child: ScaleTransition(
          scale: Tween<double>(begin: .78, end: 1).animate(animation),
          child: child,
        ),
      );
}

/// Animate the current child without retaining an outgoing interactive tree.
/// The caller owns child keys and any lifecycle or session identity boundary.
class AppEntrance extends StatefulWidget {
  const AppEntrance({
    super.key,
    required this.identity,
    required this.child,
    this.travel = 4,
  });

  final Object identity;
  final Widget child;
  final double travel;

  @override
  State<AppEntrance> createState() => _AppEntranceState();
}

class _AppEntranceState extends State<AppEntrance>
    with SingleTickerProviderStateMixin {
  late final _controller = AnimationController(vsync: this, value: 1);

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _controller.duration = AppMotion.durationOf(context);
    if (_controller.duration == Duration.zero) _controller.value = 1;
  }

  @override
  void didUpdateWidget(covariant AppEntrance oldWidget) {
    super.didUpdateWidget(oldWidget);
    _controller.duration = AppMotion.durationOf(context);
    if (_controller.duration == Duration.zero) {
      _controller.value = 1;
    } else if (oldWidget.identity != widget.identity) {
      // Rapid navigation should not dip back to the start of a fade. The
      // caller still replaces the outgoing tree immediately.
      if (!_controller.isAnimating) _controller.forward(from: 0);
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ClipRect(
    child: AnimatedBuilder(
      animation: _controller,
      child: widget.child,
      builder: (context, child) {
        final progress = AppMotion.revealCurve.transform(_controller.value);
        return Opacity(
          // The first frame remains readable without keeping the old child.
          opacity: 0.85 + 0.15 * progress,
          child: Transform.translate(
            offset: Offset(0, widget.travel * (1 - progress)),
            child: child,
          ),
        );
      },
    ),
  );
}

/// The labels always expose the actual current reading, with an interruptible
/// visual accent instead of counting through invented intermediate values.
class LiveReading extends StatefulWidget {
  const LiveReading({super.key, required this.identity, required this.child});
  final Object identity;
  final Widget child;

  @override
  State<LiveReading> createState() => _LiveReadingState();
}

class _LiveReadingState extends State<LiveReading>
    with SingleTickerProviderStateMixin {
  late final _fade = AnimationController(vsync: this, value: 1);
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _fade.duration = AppMotion.feedbackDurationOf(context);
    if (_fade.duration == Duration.zero) _fade.value = 1;
  }

  @override
  void didUpdateWidget(LiveReading oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.identity != widget.identity &&
        _fade.duration != Duration.zero) {
      _fade.forward(from: _fade.isAnimating ? _fade.value : 0);
    }
  }

  @override
  void dispose() {
    _fade.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: _fade,
    child: widget.child,
    builder: (context, child) => Opacity(
      opacity: .88 + .12 * AppMotion.curve.transform(_fade.value),
      child: Transform.translate(
        offset: Offset(0, 1.5 * (1 - AppMotion.curve.transform(_fade.value))),
        child: child,
      ),
    ),
  );
}
