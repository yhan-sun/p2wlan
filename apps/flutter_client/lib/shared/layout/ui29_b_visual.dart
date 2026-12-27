import 'package:flutter/material.dart';

import '../../app/app_tokens.dart';
import '../../app/p2wlan_colors.dart';
import '../widgets/app_motion.dart';
import '../widgets/p2wlan_brand.dart';

/// B-group layout/surface helpers shared by auth, onboarding, shell, settings
/// and update surfaces.
///
/// Brand mark and double-ring artwork now come from group A's shared
/// `p2wlan_brand.dart` / `p2wlan_connection_visual.dart` API; this file keeps
/// only B-owned surface, backdrop, action and reveal-composition helpers.
abstract final class Ui29BVisual {
  static const ribbonTeal = AppTokens.colorBrandStart;
  static const ribbonBlue = AppTokens.colorBrandMid;
  static const ribbonViolet = AppTokens.colorBrandEnd;
  static const lightAccent = Color(0xFF007A6C);
  static const darkAccent = Color(0xFF63EDD9);
  static const lightActionStart = Color(0xFF007267);
  static const lightActionEnd = Color(0xFF235E9A);
  static const darkActionStart = Color(0xFF5BE7D2);
  static const darkActionEnd = Color(0xFF8B9EFF);
  static const darkActionForeground = Color(0xFF061C1A);
  static const lightCanvasTop = Color(0xFFF1F6FC);
  static const lightCanvasBottom = Color(0xFFF8F7FD);
  static const darkCanvasTop = Color(0xFF0A111D);
  static const darkCanvasBottom = Color(0xFF101426);
  static const heroTop = Color(0xFF081E2C);
  static const heroMid = Color(0xFF102B52);
  static const heroEnd = Color(0xFF27245C);

  static bool isDark(BuildContext context) =>
      Theme.of(context).brightness == Brightness.dark;

  static Color accent(BuildContext context) =>
      isDark(context) ? darkAccent : lightAccent;

  static List<Color> brandStops(BuildContext context) => isDark(context)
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

  static LinearGradient actionGradient(BuildContext context) => LinearGradient(
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
    colors: isDark(context)
        ? const [darkActionStart, darkActionEnd]
        : const [lightActionStart, lightActionEnd],
  );

  static const LinearGradient ribbonGradient = LinearGradient(
    colors: [ribbonTeal, ribbonBlue, ribbonViolet],
  );

  static const LinearGradient heroGradient = LinearGradient(
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
    colors: [heroTop, heroMid, heroEnd],
    stops: [0, .58, 1],
  );

  static Color panelBorder(BuildContext context) =>
      isDark(context) ? const Color(0x26FFFFFF) : const Color(0x1412223B);

  static Color panelSurface(BuildContext context) =>
      P2WlanColors.of(context).surface;

  static Color sidebarTop(BuildContext context) =>
      isDark(context) ? const Color(0xFF111C2E) : const Color(0xFFF7FAFE);

  static Color sidebarBottom(BuildContext context) =>
      isDark(context) ? const Color(0xFF0B1220) : const Color(0xFFEEF4FA);

  /// Offset-zero ambient shadows keep real blurred depth while avoiding hard
  /// offset bands when Flutter's test harness disables shadow rasterization.
  static List<BoxShadow> panelShadow(BuildContext context) => [
    BoxShadow(
      color: isDark(context)
          ? const Color(0x26000000)
          : const Color(0x1216325C),
      blurRadius: 24,
    ),
    BoxShadow(
      color: accent(context).withValues(alpha: isDark(context) ? .06 : .05),
      blurRadius: 18,
    ),
  ];
}

/// Static, non-animated ambient backdrop with restrained teal/blue/violet
/// glows and an optional fully-inset shared double-ring motif. It never runs a
/// ticker and stays off the hit-test path.
class Ui29BBackdrop extends StatelessWidget {
  const Ui29BBackdrop({
    super.key,
    required this.child,
    this.showRibbon = false,
    this.glow = true,
  });

  final Widget child;
  final bool showRibbon;
  final bool glow;

  @override
  Widget build(BuildContext context) {
    final dark = Ui29BVisual.isDark(context);
    final accent = Ui29BVisual.accent(context);
    return Stack(
      fit: StackFit.expand,
      children: [
        DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: dark
                  ? const [
                      Ui29BVisual.darkCanvasTop,
                      Ui29BVisual.darkCanvasBottom,
                    ]
                  : const [
                      Ui29BVisual.lightCanvasTop,
                      Ui29BVisual.lightCanvasBottom,
                    ],
            ),
          ),
        ),
        if (glow) ...[
          Positioned(
            right: -120,
            top: -150,
            child: IgnorePointer(
              child: _GlowOrb(
                size: 420,
                color: accent.withValues(alpha: dark ? .16 : .11),
              ),
            ),
          ),
          Positioned(
            left: -140,
            bottom: -180,
            child: IgnorePointer(
              child: _GlowOrb(
                size: 440,
                color: Ui29BVisual.ribbonViolet.withValues(
                  alpha: dark ? .12 : .10,
                ),
              ),
            ),
          ),
          if (showRibbon)
            Positioned(
              right: 20,
              top: 28,
              width: 260,
              height: 118.45,
              child: IgnorePointer(
                child: Opacity(
                  opacity: dark ? .16 : .11,
                  child: const P2WlanDoubleRing(
                    width: 260,
                    height: 118.45,
                    state: P2WlanDoubleRingState.idle,
                    showNodes: false,
                  ),
                ),
              ),
            ),
        ],
        child,
      ],
    );
  }
}

class _GlowOrb extends StatelessWidget {
  const _GlowOrb({required this.size, required this.color});

  final double size;
  final Color color;

  @override
  Widget build(BuildContext context) => Container(
    width: size,
    height: size,
    decoration: BoxDecoration(
      shape: BoxShape.circle,
      gradient: RadialGradient(
        colors: [color, color.withValues(alpha: 0)],
        stops: const [0, 1],
      ),
    ),
  );
}

/// One-shot decorative double-ring reveal composed from A's shared
/// [P2WlanDoubleRing] and [P2WlanHandshakeTrace] (see API.md §3/§5).
///
/// The caller-provided geometry must contain the full ring bounds. The
/// animation is driven by the shared handshake curve/duration, runs once,
/// settles immediately for reduced motion / TickerMode-disabled / background,
/// and never loops. It carries no network-state meaning and is decorative.
class Ui29BBrandReveal extends StatefulWidget {
  const Ui29BBrandReveal({
    super.key,
    required this.width,
    required this.height,
    this.showNodes = true,
    this.animate = true,
  });

  final double width;
  final double height;
  final bool showNodes;
  final bool animate;

  @override
  State<Ui29BBrandReveal> createState() => _Ui29BBrandRevealState();
}

class _Ui29BBrandRevealState extends State<Ui29BBrandReveal>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    value: 0,
  );
  var _started = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final reduced = AppMotion.prefersReducedMotion(context);
    final tickerEnabled = TickerMode.valuesOf(context).enabled;
    if (reduced || !widget.animate || !tickerEnabled) {
      _finishStatic();
      return;
    }
    if (!_started) {
      _started = true;
      final duration = AppMotion.handshakeDurationOf(context);
      if (duration == Duration.zero) {
        _finishStatic();
        return;
      }
      _controller.duration = duration;
      _controller.forward(from: 0).whenCompleteOrCancel(() {
        if (mounted && !_controller.isAnimating) _controller.value = 1;
      });
    }
  }

  void _finishStatic() {
    _controller.stop();
    _controller.value = 1;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) {
      // Background: settle statically and do not replay on resume.
      _finishStatic();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _controller,
      builder: (context, _) {
        final raw = widget.animate ? _controller.value : 1.0;
        final progress = AppMotion.handshakeCurve.transform(
          raw.clamp(0.0, 1.0),
        );
        return SizedBox(
          width: widget.width,
          height: widget.height,
          child: Stack(
            fit: StackFit.expand,
            children: [
              P2WlanDoubleRing(
                width: widget.width,
                height: widget.height,
                state: P2WlanDoubleRingState.connecting,
                progress: progress,
                showNodes: widget.showNodes,
              ),
              if (progress > 0 && progress < 1)
                P2WlanHandshakeTrace(
                  progress: progress,
                  width: widget.width,
                  height: widget.height,
                ),
            ],
          ),
        );
      },
    );
  }
}

/// Soft elevated panel used by B surfaces. Keeps semantic surfaces from the
/// theme, adding only depth, hairline border and offset-zero ambient shadow.
class Ui29BPanel extends StatelessWidget {
  const Ui29BPanel({
    super.key,
    required this.child,
    this.padding = EdgeInsets.zero,
    this.radius = 22,
    this.color,
    this.borderColor,
    this.shadows,
  });

  final Widget child;
  final EdgeInsetsGeometry padding;
  final double radius;
  final Color? color;
  final Color? borderColor;
  final List<BoxShadow>? shadows;

  @override
  Widget build(BuildContext context) {
    final colors = P2WlanColors.of(context);
    final r = BorderRadius.circular(radius);
    return DecoratedBox(
      decoration: BoxDecoration(
        color: color ?? colors.surfaceElevated,
        borderRadius: r,
        border: Border.all(
          color: borderColor ?? Ui29BVisual.panelBorder(context),
        ),
        boxShadow: shadows,
      ),
      child: ClipRRect(
        borderRadius: r,
        child: Padding(padding: padding, child: child),
      ),
    );
  }
}

/// Styled wrapper around an existing FilledButton so callers keep Material
/// semantics and tests keep finding FilledButton, while the brand gradient and
/// subtle ambient elevation live on the surrounding surface.
class Ui29BGradientAction extends StatelessWidget {
  const Ui29BGradientAction({
    super.key,
    required this.child,
    this.enabled = true,
    this.radius = 14,
  });

  final Widget child;
  final bool enabled;
  final double radius;

  @override
  Widget build(BuildContext context) => AnimatedOpacity(
    duration: MediaQuery.disableAnimationsOf(context)
        ? Duration.zero
        : AppMotion.feedbackDurationOf(context),
    opacity: enabled ? 1 : .62,
    child: DecoratedBox(
      decoration: BoxDecoration(
        gradient: Ui29BVisual.actionGradient(context),
        borderRadius: BorderRadius.circular(radius),
        boxShadow: enabled
            ? [
                BoxShadow(
                  color: Ui29BVisual.accent(context).withValues(alpha: .18),
                  blurRadius: 14,
                ),
              ]
            : null,
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(radius),
        child: child,
      ),
    ),
  );
}
