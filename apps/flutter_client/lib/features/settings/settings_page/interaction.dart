part of '../settings_page.dart';

/// One focus/hover owner for settings category cards and the desktop rail.
/// The caller owns the single semantic button and its selected state.
class _SettingsTapSurface extends StatefulWidget {
  const _SettingsTapSurface({
    required this.child,
    required this.onTap,
    this.focusNode,
    this.interactionKey,
    this.selected = false,
    this.outlineOnHover = true,
    this.radius = 12,
  });

  final Widget child;
  final VoidCallback onTap;
  final FocusNode? focusNode;
  final Key? interactionKey;
  final bool selected;
  final bool outlineOnHover;
  final double radius;

  @override
  State<_SettingsTapSurface> createState() => _SettingsTapSurfaceState();
}

class _SettingsTapSurfaceState extends State<_SettingsTapSurface> {
  var _focused = false;
  late final _hover = SidebarHoverIntent()..addListener(_hoverChanged);

  void _hoverChanged() => setState(() {});

  @override
  void dispose() {
    _hover.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = P2WlanColors.of(context);
    final radius = BorderRadius.circular(widget.radius);
    final hoverFill = widget.outlineOnHover
        ? colors.hoverSurface
        : colors.hoverSurface.withValues(alpha: 0.65);
    final accent = Ui29BVisual.accent(context);
    final focusColor = Theme.of(context).colorScheme.primary;
    final border = _focused
        ? focusColor
        : widget.selected
        ? accent.withValues(alpha: .40)
        : _hover.value && widget.outlineOnHover
        ? accent.withValues(alpha: .22)
        : Colors.transparent;
    return Material(
      animationDuration: AppMotion.feedbackDurationOf(context),
      color: widget.selected
          ? accent.withValues(alpha: .14)
          : _hover.value
          ? hoverFill
          : hoverFill.withValues(alpha: 0),
      shape: RoundedRectangleBorder(
        borderRadius: radius,
        side: BorderSide(color: border, width: 1.5),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        key: widget.interactionKey,
        focusNode: widget.focusNode,
        excludeFromSemantics: true,
        onTap: widget.onTap,
        onHover: _hover.update,
        onFocusChange: (value) => setState(() => _focused = value),
        mouseCursor: SystemMouseCursors.click,
        splashFactory: MediaQuery.disableAnimationsOf(context)
            ? NoSplash.splashFactory
            : InkRipple.splashFactory,
        hoverColor: Colors.transparent,
        focusColor: Colors.transparent,
        borderRadius: radius,
        child: widget.child,
      ),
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
