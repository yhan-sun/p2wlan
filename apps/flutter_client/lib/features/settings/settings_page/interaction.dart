part of '../settings_page.dart';

const _dHoverFadeDuration = Duration(milliseconds: 130);

/// One focus/hover owner for settings category cards, rail items and rows.
/// The hover fill fades continuously in both directions (130 ms), reverses
/// from the current value, never changes layout, and uses no ink ripple.
class _SettingsTapSurface extends StatefulWidget {
  const _SettingsTapSurface({
    required this.child,
    required this.onTap,
    this.focusNode,
    this.interactionKey,
    this.selected = false,
    this.showSelectionBackground = true,
    this.outlineOnHover = true,
    this.radius = 8,
  });

  final Widget child;
  final VoidCallback? onTap;
  final FocusNode? focusNode;
  final Key? interactionKey;
  final bool selected;
  final bool showSelectionBackground;
  final bool outlineOnHover;
  final double radius;

  @override
  State<_SettingsTapSurface> createState() => _SettingsTapSurfaceState();
}

class _SettingsTapSurfaceState extends State<_SettingsTapSurface>
    with SingleTickerProviderStateMixin {
  late final AnimationController _hover = AnimationController(
    vsync: this,
    duration: _dHoverFadeDuration,
  );
  FocusNode? _managedFocusNode;
  var _focused = false;
  var _pressed = false;
  var _hovered = false;

  FocusNode get _surfaceFocusNode =>
      widget.focusNode ??
      (_managedFocusNode ??= FocusNode(canRequestFocus: widget.onTap != null));

  @override
  void initState() {
    super.initState();
    _surfaceFocusNode.canRequestFocus = widget.onTap != null;
  }

  @override
  void didUpdateWidget(covariant _SettingsTapSurface oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.focusNode != widget.focusNode ||
        oldWidget.onTap != widget.onTap) {
      _surfaceFocusNode.canRequestFocus = widget.onTap != null;
    }
    if (oldWidget.selected != widget.selected) {
      // A row that just stopped being selected must not reveal a hover fade
      // that was suppressed while it was selected. Snap to the pointer state
      // so the shared highlight is the only moving selection surface.
      final target = _hovered ? 1.0 : 0.0;
      _hover.stop();
      _hover.value = target;
    }
  }

  void _setHover(bool inside) {
    _hovered = inside;
    if (MediaQuery.disableAnimationsOf(context)) {
      _hover.value = inside ? 1 : 0;
      return;
    }
    // animateTo starts from the current value, so crossing rows or re-entering
    // mid-fade never snaps and immediately reverses.
    _hover.animateTo(
      inside ? 1 : 0,
      duration: _dHoverFadeDuration,
      curve: Curves.easeOutCubic,
    );
  }

  @override
  void dispose() {
    _managedFocusNode?.dispose();
    _hover.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = P2WlanColors.of(context);
    final radius = BorderRadius.circular(widget.radius);
    final focusColor = Theme.of(context).colorScheme.primary;
    final hoverColor = widget.outlineOnHover
        ? colors.hoverSurface
        : colors.hoverSurface.withValues(alpha: 0.65);
    final selectedFill = widget.showSelectionBackground
        ? colors.selectedSurface
        : Colors.transparent;
    // Rest keeps the hover RGB at zero alpha so transparent-to-color fades
    // never pass through black, and selected rows keep the exact same fill
    // while hovered (or transparent when a shared highlight paints behind).
    final rest = widget.selected
        ? selectedFill
        : hoverColor.withValues(alpha: 0);
    final hover = widget.selected ? selectedFill : hoverColor;
    return AnimatedBuilder(
      animation: _hover,
      child: InkWell(
        key: widget.interactionKey,
        focusNode: _surfaceFocusNode,
        excludeFromSemantics: true,
        canRequestFocus: widget.onTap != null,
        onTap: widget.onTap,
        onHover: widget.onTap == null ? null : _setHover,
        onHighlightChanged: widget.onTap == null
            ? null
            : (value) => setState(() => _pressed = value),
        onFocusChange: (value) {
          final focused = value && _surfaceFocusNode.hasPrimaryFocus;
          if (_focused != focused) setState(() => _focused = focused);
        },
        mouseCursor: widget.onTap == null
            ? MouseCursor.defer
            : SystemMouseCursors.click,
        splashFactory: NoSplash.splashFactory,
        hoverColor: Colors.transparent,
        focusColor: Colors.transparent,
        highlightColor: Colors.transparent,
        overlayColor: const WidgetStatePropertyAll(Colors.transparent),
        borderRadius: radius,
        child: widget.child,
      ),
      builder: (context, child) {
        final fill = Color.lerp(rest, hover, _hover.value)!;
        final pressedFill = _pressed
            ? Color.alphaBlend(focusColor.withValues(alpha: 0.08), fill)
            : fill;
        return Material(
          animationDuration: Duration.zero,
          type: MaterialType.canvas,
          color: pressedFill,
          shape: RoundedRectangleBorder(
            borderRadius: radius,
            side: BorderSide(
              color: _focused ? focusColor : Colors.transparent,
              width: 1.5,
            ),
          ),
          clipBehavior: Clip.antiAlias,
          child: child,
        );
      },
    );
  }
}

class _SettingsSaveSlot extends StatefulWidget {
  const _SettingsSaveSlot({super.key, required this.child});

  final Widget child;

  @override
  State<_SettingsSaveSlot> createState() => _SettingsSaveSlotState();
}

class _SettingsSaveSlotState extends State<_SettingsSaveSlot> {
  // Reparent the current bar when reduced motion bypasses AnimatedSize.
  final _contentKey = GlobalKey();

  @override
  Widget build(BuildContext context) {
    final duration = AppMotion.durationOf(context);
    final child = KeyedSubtree(key: _contentKey, child: widget.child);
    if (duration == Duration.zero) return child;
    return AnimatedSize(
      duration: duration,
      curve: AppMotion.curve,
      alignment: Alignment.bottomCenter,
      child: child,
    );
  }
}

/// Preserve native mobile route/back behavior while respecting reduced motion.
class _SettingsCategoryRoute extends MaterialPageRoute<bool> {
  _SettingsCategoryRoute({
    required this.duration,
    required super.builder,
    super.settings,
  });

  final Duration duration;

  @override
  Duration get transitionDuration => duration;

  @override
  Duration get reverseTransitionDuration => duration;
}
