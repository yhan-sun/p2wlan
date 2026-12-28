import 'package:flutter/material.dart';

import '../../app/app_tokens.dart';
import '../../app/p2wlan_colors.dart';
import '../../shared/widgets/page_scaffold.dart';

/// C-owned interaction motion for First-design rows. Hover paint eases over
/// 130ms in both directions, retargets from the current value on rapid enter/
/// exit, and never uses an ink ripple or a persistent border.
const firstHoverDuration = Duration(milliseconds: 130);
const firstHoverRadius = 8.0;

/// C-owned desktop page body: delegates to the shared PageScaffold everywhere
/// the shared header is shown, and on the desktop shell (where the shell owns
/// the title bar) omits PageScaffold's 14px top padding so the first row starts
/// at the header edge as in the reference. This keeps the first row inside the
/// scroll sliver's hit-test bounds (a painted transform would not).
class FirstPageScaffold extends StatelessWidget {
  const FirstPageScaffold({
    super.key,
    required this.title,
    required this.subtitle,
    required this.children,
    this.showHeader = true,
    this.maxWidth = PageScaffold.defaultPageMaxWidth,
    this.actions = const [],
    this.scrollController,
    this.toolbar,
  });

  final String title;
  final String subtitle;
  final List<Widget> children;
  final bool showHeader;
  final double maxWidth;
  final List<Widget> actions;
  final ScrollController? scrollController;
  final Widget? toolbar;

  @override
  Widget build(BuildContext context) {
    final desktop = AppTokens.isDesktopPlatform(Theme.of(context).platform);
    return PageScaffold(
      title: title,
      subtitle: subtitle,
      showHeader: showHeader,
      maxWidth: maxWidth,
      actions: actions,
      scrollController: scrollController,
      toolbar: toolbar,
      desktopFlushWithShell: !showHeader && desktop,
      children: children,
    );
  }
}

/// Interactive row surface shared by home and troubleshooting. The rounded
/// hover fill spans the content width plus an 8px inner-padding overhang on
/// each side (inside the page gutter), while the child stays aligned to the
/// page gutter. No splash/highlight overlays are used.
class FirstHoverRow extends StatefulWidget {
  const FirstHoverRow({
    super.key,
    required this.child,
    this.onTap,
    this.focusNode,
    this.onFocusChange,
    this.padding = EdgeInsets.zero,
    this.minHeight = 0,
    this.borderRadius = firstHoverRadius,
    this.horizontalInset = 8.0,
  });

  final Widget child;
  final VoidCallback? onTap;
  final FocusNode? focusNode;
  final ValueChanged<bool>? onFocusChange;
  final EdgeInsetsGeometry padding;
  final double minHeight;
  final double borderRadius;

  /// Hover/focus fill overhang into the page gutter, so the row text keeps its
  /// page-gutter alignment while the rounded highlight has 8px inner spacing.
  final double horizontalInset;

  @override
  State<FirstHoverRow> createState() => _FirstHoverRowState();
}

class _FirstHoverRowState extends State<FirstHoverRow>
    with SingleTickerProviderStateMixin {
  late final AnimationController _hover = AnimationController(
    vsync: this,
    duration: firstHoverDuration,
  );
  bool _inside = false;
  bool _focused = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final reduced = MediaQuery.disableAnimationsOf(context);
    _hover.duration = reduced ? Duration.zero : firstHoverDuration;
    if (reduced) _hover.value = _inside ? 1 : 0;
  }

  @override
  void dispose() {
    _hover.dispose();
    super.dispose();
  }

  void _setHover(bool inside) {
    if (_inside == inside || widget.onTap == null) return;
    _inside = inside;
    final reduced = MediaQuery.disableAnimationsOf(context);
    _hover.duration = reduced ? Duration.zero : firstHoverDuration;
    if (reduced) {
      _hover.value = inside ? 1 : 0;
    } else if (inside) {
      _hover.forward();
    } else {
      _hover.reverse();
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = P2WlanColors.of(context);
    final dark = theme.brightness == Brightness.dark;
    final radius = BorderRadius.circular(widget.borderRadius);
    final baseTint = colors.hoverSurface.withValues(alpha: dark ? .12 : .55);
    final focusBorder = Border.all(
      color: theme.colorScheme.primary,
      width: 1.5,
    );
    final interactive = widget.onTap != null;
    return AnimatedBuilder(
      animation: _hover,
      builder: (context, _) {
        final t = _hover.value.clamp(0.0, 1.0);
        return Stack(
          clipBehavior: Clip.none,
          children: [
            Positioned(
              left: -widget.horizontalInset,
              right: -widget.horizontalInset,
              top: 0,
              bottom: 0,
              child: IgnorePointer(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: baseTint.withValues(alpha: baseTint.a * t),
                    borderRadius: radius,
                    border: _focused && interactive ? focusBorder : null,
                  ),
                ),
              ),
            ),
            Material(
              type: MaterialType.transparency,
              child: InkWell(
                focusNode: widget.focusNode,
                canRequestFocus: interactive,
                onTap: widget.onTap,
                onHover: interactive ? _setHover : null,
                onFocusChange: (focused) {
                  setState(() => _focused = focused);
                  widget.onFocusChange?.call(focused);
                },
                mouseCursor: interactive
                    ? SystemMouseCursors.click
                    : MouseCursor.defer,
                splashFactory: NoSplash.splashFactory,
                overlayColor: const WidgetStatePropertyAll(Colors.transparent),
                hoverColor: Colors.transparent,
                highlightColor: Colors.transparent,
                focusColor: Colors.transparent,
                borderRadius: radius,
                child: ConstrainedBox(
                  constraints: BoxConstraints(minHeight: widget.minHeight),
                  child: Padding(
                    padding: widget.padding,
                    child: Align(
                      alignment: AlignmentDirectional.centerStart,
                      child: widget.child,
                    ),
                  ),
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}
