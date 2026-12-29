import 'package:flutter/material.dart';

import '../../app/app_tokens.dart';
import '../../app/p2wlan_colors.dart';
import 'app_motion.dart';

/// Continuous, reversible hover fade shared by shell rows, menus and actions.
///
/// The controller is never reset to zero on a pointer exit: [animateTo]
/// reverses from the current value over [AppTokens.durationHover], so quick
/// cross-row passes and enter/leave reversals never flash or jump.
class AppHoverFade extends StatefulWidget {
  const AppHoverFade({
    super.key,
    required this.hovered,
    required this.builder,
    this.curve = AppMotion.curve,
  });

  final bool hovered;
  final Widget Function(BuildContext context, double progress) builder;
  final Curve curve;

  @override
  State<AppHoverFade> createState() => _AppHoverFadeState();
}

class _AppHoverFadeState extends State<AppHoverFade>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    value: widget.hovered ? 1 : 0,
  );
  Duration _duration = AppTokens.durationHover;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _duration = MediaQuery.disableAnimationsOf(context)
        ? Duration.zero
        : AppTokens.durationHover;
    _sync();
  }

  @override
  void didUpdateWidget(covariant AppHoverFade oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.hovered != widget.hovered) _sync();
  }

  void _sync() {
    final target = widget.hovered ? 1.0 : 0.0;
    if (_duration == Duration.zero) {
      _controller.stop();
      if (_controller.value != target) _controller.value = target;
      return;
    }
    if (_controller.value == target && !_controller.isAnimating) return;
    _controller.animateTo(target, duration: _duration, curve: widget.curve);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: _controller,
    builder: (context, _) =>
        widget.builder(context, widget.curve.transform(_controller.value)),
  );
}

/// A mouse/keyboard interactive surface with one rounded fill, a continuous
/// hover fade, transparent native ink (no square ripple/splash), and a focus
/// ring painted in the foreground so focusing never shifts layout.
class AppHoverSurface extends StatefulWidget {
  const AppHoverSurface({
    super.key,
    required this.child,
    this.onTap,
    this.focusNode,
    this.autofocus = false,
    this.canRequestFocus = true,
    this.enabled = true,
    this.onHoverChanged,
    this.onFocusChange,
    this.borderRadius,
    this.restColor = Colors.transparent,
    this.hoverColor,
    this.pressedColor,
    this.selected = false,
    this.selectedColor,
    this.selectedHoverColor,
    this.focusRingColor,
    this.focusRingWidth = 1.5,
    this.padding = EdgeInsets.zero,
    this.mouseCursor = SystemMouseCursors.click,
    this.splashFactory = NoSplash.splashFactory,
  });

  final Widget child;
  final VoidCallback? onTap;
  final FocusNode? focusNode;
  final bool autofocus;
  final bool canRequestFocus;
  final bool enabled;
  final ValueChanged<bool>? onHoverChanged;
  final ValueChanged<bool>? onFocusChange;
  final BorderRadius? borderRadius;
  final Color restColor;
  final Color? hoverColor;
  final Color? pressedColor;
  final bool selected;
  final Color? selectedColor;
  final Color? selectedHoverColor;
  final Color? focusRingColor;
  final double focusRingWidth;
  final EdgeInsetsGeometry padding;
  final MouseCursor mouseCursor;
  final InteractiveInkFeatureFactory splashFactory;

  @override
  State<AppHoverSurface> createState() => _AppHoverSurfaceState();
}

class _AppHoverSurfaceState extends State<AppHoverSurface> {
  late final FocusNode _managedFocus = FocusNode(debugLabel: 'AppHoverSurface');
  // Container inserts/removes its foreground wrapper when the focus ring
  // toggles; keep the interactive subtree (and any nested focus node/state)
  // alive across that structural change.
  final Key _contentKey = GlobalKey(debugLabel: 'AppHoverSurface content');
  FocusNode? _listeningFocus;
  bool _hovered = false;
  bool _pressed = false;
  bool _focused = false;

  FocusNode get _focusNode => widget.focusNode ?? _managedFocus;

  @override
  void initState() {
    super.initState();
    _attachFocusListener();
  }

  void _attachFocusListener() {
    final node = _focusNode;
    if (identical(node, _listeningFocus)) return;
    _listeningFocus?.removeListener(_handleFocusChanged);
    _listeningFocus = node;
    node.addListener(_handleFocusChanged);
  }

  @override
  void didUpdateWidget(covariant AppHoverSurface oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.focusNode, widget.focusNode)) {
      _attachFocusListener();
      _handleFocusChanged();
    }
    if (!widget.enabled && (_hovered || _pressed)) {
      _hovered = false;
      _pressed = false;
    }
  }

  void _handleFocusChanged() {
    // hasFocus is also true for a focused descendant. This surface paints
    // its own ring, so only its own primary focus may own that visible
    // feedback; nested buttons keep their independent keyboard focus.
    final focused = _focusNode.hasPrimaryFocus;
    if (focused == _focused) return;
    setState(() => _focused = focused);
    widget.onFocusChange?.call(focused);
  }

  @override
  void dispose() {
    _listeningFocus?.removeListener(_handleFocusChanged);
    _managedFocus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = P2WlanColors.of(context);
    final radius =
        widget.borderRadius ??
        BorderRadius.circular(AppTokens.designHoverRadius);
    final hoverColor = widget.hoverColor ?? colors.hoverSurface;
    final resting = widget.selected
        ? (widget.selectedColor ?? colors.selectedSurface)
        : widget.restColor;
    final target = widget.selected
        ? (widget.selectedHoverColor ?? resting)
        : hoverColor;
    final pressedColor =
        widget.pressedColor ?? theme.colorScheme.primary.withValues(alpha: .08);
    final child = Padding(padding: widget.padding, child: widget.child);
    return AppHoverFade(
      hovered: _hovered && widget.enabled,
      builder: (context, progress) {
        var fill = Color.lerp(resting, target, progress)!;
        if (_pressed && widget.enabled) {
          fill = Color.alphaBlend(pressedColor, fill);
        }
        return Container(
          decoration: BoxDecoration(color: fill, borderRadius: radius),
          foregroundDecoration: _focused && widget.enabled
              ? BoxDecoration(
                  borderRadius: radius,
                  border: Border.all(
                    color: widget.focusRingColor ?? theme.colorScheme.primary,
                    width: widget.focusRingWidth,
                  ),
                )
              : null,
          child: KeyedSubtree(
            key: _contentKey,
            child: Material(
              type: MaterialType.transparency,
              child: InkWell(
                focusNode: _focusNode,
                canRequestFocus: widget.canRequestFocus && widget.enabled,
                autofocus: widget.autofocus,
                onTap: widget.enabled ? widget.onTap : null,
                onHover: (inside) {
                  if (inside == _hovered) return;
                  setState(() => _hovered = inside);
                  widget.onHoverChanged?.call(inside && widget.enabled);
                },
                onHighlightChanged: (pressed) {
                  if (pressed == _pressed) return;
                  setState(() => _pressed = pressed);
                },
                mouseCursor: widget.enabled
                    ? widget.mouseCursor
                    : SystemMouseCursors.basic,
                borderRadius: radius,
                customBorder: RoundedRectangleBorder(borderRadius: radius),
                overlayColor: const WidgetStatePropertyAll(Colors.transparent),
                splashFactory: widget.splashFactory,
                highlightColor: Colors.transparent,
                hoverColor: Colors.transparent,
                focusColor: Colors.transparent,
                child: child,
              ),
            ),
          ),
        );
      },
    );
  }
}

/// Product popup menu row with the same rounded hover/focus language as
/// shell rows: 8px radius, 2px vertical inset, continuous fill fade, clipped
/// anti-aliased edges and no permanent outline/splash.
class AppPopupMenuItem<T> extends PopupMenuEntry<T> {
  const AppPopupMenuItem({
    super.key,
    required this.value,
    required this.minHeight,
    required this.child,
    this.itemKey,
    this.surfaceKey,
    this.selected = false,
    this.enabled = true,
    this.selectedColor,
    this.hoverColor,
    this.padding = const EdgeInsets.symmetric(horizontal: AppTokens.space12),
  });

  final T value;
  final double minHeight;
  final Widget child;
  final Key? itemKey;
  final Key? surfaceKey;
  final bool selected;
  final bool enabled;
  final Color? selectedColor;
  final Color? hoverColor;
  final EdgeInsetsGeometry padding;

  @override
  double get height => minHeight + AppTokens.space4;

  @override
  bool represents(T? value) => value == this.value;

  @override
  State<AppPopupMenuItem<T>> createState() => _AppPopupMenuItemState<T>();
}

class _AppPopupMenuItemState<T> extends State<AppPopupMenuItem<T>> {
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = P2WlanColors.of(context);
    final dark = theme.brightness == Brightness.dark;
    final radius = BorderRadius.circular(AppTokens.designHoverRadius);
    final selectedColor = widget.selectedColor ?? colors.selectedSurface;
    final hoverColor = widget.hoverColor ?? colors.hoverSurface;
    final selectedHoverColor = Color.alphaBlend(
      hoverColor.withValues(alpha: dark ? .22 : .48),
      selectedColor,
    );
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: AppTokens.space2),
      child: Semantics(
        button: true,
        selected: widget.selected,
        enabled: widget.enabled,
        child: Material(
          key: widget.surfaceKey,
          type: MaterialType.transparency,
          shape: RoundedRectangleBorder(borderRadius: radius),
          clipBehavior: Clip.antiAlias,
          child: AppHoverSurface(
            key: widget.itemKey,
            enabled: widget.enabled,
            selected: widget.selected,
            selectedColor: selectedColor,
            selectedHoverColor: selectedHoverColor,
            hoverColor: widget.hoverColor,
            restColor: Colors.transparent,
            borderRadius: radius,
            padding: widget.padding,
            onTap: widget.enabled
                ? () => Navigator.pop<T>(context, widget.value)
                : null,
            child: ConstrainedBox(
              constraints: BoxConstraints(minHeight: widget.minHeight),
              child: Align(
                alignment: AlignmentDirectional.centerStart,
                child: widget.child,
              ),
            ),
          ),
        ),
      ),
    );
  }
}
