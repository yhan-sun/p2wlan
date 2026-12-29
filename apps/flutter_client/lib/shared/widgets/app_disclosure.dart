import 'package:flutter/material.dart';

import '../../app/app_tokens.dart';
import '../../app/p2wlan_colors.dart';

/// Rounded hover/focus surface for a collapsible [ExpansionTile] row.
///
/// The [tile] keeps its own key, controller, expansion animation and
/// semantics. Its default square ListTile hover/focus ink is suppressed and
/// replaced by one soft fill that eases over 130 ms plus a single 1.5 px
/// rounded keyboard-focus border. Children keep the original theme.
class AppDisclosureSurface extends StatefulWidget {
  const AppDisclosureSurface({
    super.key,
    required this.tile,
    this.radius = 8,
    this.hoverAlpha = .65,
  });

  final ExpansionTile tile;
  final double radius;
  final double hoverAlpha;

  @override
  State<AppDisclosureSurface> createState() => _AppDisclosureSurfaceState();
}

class _AppDisclosureSurfaceState extends State<AppDisclosureSurface>
    with SingleTickerProviderStateMixin {
  static const _hoverDuration = Duration(milliseconds: 130);

  late final AnimationController _hover = AnimationController(
    vsync: this,
    duration: _hoverDuration,
  );
  final _headerKey = GlobalKey();
  Element? _headerElement;
  double? _headerHeight;
  var _hovered = false;
  var _focused = false;
  var _measureScheduled = false;

  @override
  void initState() {
    super.initState();
    FocusManager.instance.addListener(_handleFocusChange);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final reduced = MediaQuery.disableAnimationsOf(context);
    _hover.duration = reduced ? Duration.zero : _hoverDuration;
    if (reduced) _hover.value = _hovered ? 1 : 0;
  }

  @override
  void didUpdateWidget(covariant AppDisclosureSurface oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.tile.enabled && _hovered) {
      _hovered = false;
      _hover.value = 0;
    }
  }

  @override
  void dispose() {
    FocusManager.instance.removeListener(_handleFocusChange);
    _hover.dispose();
    super.dispose();
  }

  bool _isHeaderFocus() {
    final header = _headerElement;
    final root = _headerKey.currentContext;
    final node = FocusManager.instance.primaryFocus;
    final context = node?.context;
    if (header == null || root is! Element || context is! Element) {
      return false;
    }
    if (identical(context, header)) return true;
    var inHeader = false;
    context.visitAncestorElements((element) {
      if (identical(element, header)) {
        inHeader = true;
        return false;
      }
      if (identical(element, root)) return false;
      return true;
    });
    return inHeader;
  }

  void _handleFocusChange() {
    final focused = _isHeaderFocus();
    if (_focused == focused || !mounted) return;
    setState(() => _focused = focused);
  }

  void _setHover(bool inside) {
    final next = inside && widget.tile.enabled;
    if (_hovered == next) return;
    _hovered = next;
    if (MediaQuery.disableAnimationsOf(context)) {
      _hover.value = next ? 1 : 0;
      return;
    }
    _hover.animateTo(
      next ? 1 : 0,
      duration: _hoverDuration,
      curve: Curves.easeOutCubic,
    );
  }

  void _updateHoverAt(Offset localPosition) {
    final height =
        _headerHeight ?? widget.tile.minTileHeight ?? AppTokens.minTouchTarget;
    _setHover(localPosition.dy >= 0 && localPosition.dy <= height);
  }

  void _scheduleHeaderMeasure() {
    if (_measureScheduled) return;
    _measureScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _measureScheduled = false;
      if (!mounted) return;
      final root = _headerKey.currentContext;
      if (root is! Element) return;
      Element? header;
      void visit(Element element) {
        if (header != null) return;
        if (element.widget is ListTile) {
          header = element;
          return;
        }
        element.visitChildren(visit);
      }

      root.visitChildren(visit);
      _headerElement = header;
      final box = header?.findRenderObject();
      if (box is! RenderBox || !box.hasSize) return;
      final next = box.size.height;
      if ((next - (_headerHeight ?? 0)).abs() <= 0.25) {
        _handleFocusChange();
        return;
      }
      setState(() => _headerHeight = next);
      _handleFocusChange();
    });
  }

  ExpansionTile _buildTile(ThemeData originalTheme) {
    final tile = widget.tile;
    return ExpansionTile(
      key: tile.key,
      leading: tile.leading,
      title: tile.title,
      subtitle: tile.subtitle,
      onExpansionChanged: tile.onExpansionChanged,
      trailing: tile.trailing,
      showTrailingIcon: tile.showTrailingIcon,
      initiallyExpanded: tile.initiallyExpanded,
      maintainState: tile.maintainState,
      tilePadding: tile.tilePadding,
      expandedCrossAxisAlignment: tile.expandedCrossAxisAlignment,
      expandedAlignment: tile.expandedAlignment,
      childrenPadding: tile.childrenPadding,
      backgroundColor: tile.backgroundColor,
      collapsedBackgroundColor: tile.collapsedBackgroundColor,
      textColor: tile.textColor,
      collapsedTextColor: tile.collapsedTextColor,
      iconColor: tile.iconColor,
      collapsedIconColor: tile.collapsedIconColor,
      shape: tile.shape,
      collapsedShape: tile.collapsedShape,
      clipBehavior: tile.clipBehavior,
      controlAffinity: tile.controlAffinity,
      controller: tile.controller,
      dense: tile.dense,
      splashColor: tile.splashColor,
      visualDensity: tile.visualDensity,
      minTileHeight: tile.minTileHeight,
      enableFeedback: tile.enableFeedback,
      enabled: tile.enabled,
      expansionAnimationStyle: tile.expansionAnimationStyle,
      internalAddSemanticForOnTap: tile.internalAddSemanticForOnTap,
      statesController: tile.statesController,
      children: [
        for (final child in tile.children)
          Theme(data: originalTheme, child: child),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final originalTheme = Theme.of(context);
    final colors = P2WlanColors.of(context);
    final radius = BorderRadius.circular(widget.radius);
    final hover = colors.hoverSurface.withValues(alpha: widget.hoverAlpha);
    final focusColor = originalTheme.colorScheme.primary;
    final headerHeight =
        _headerHeight ?? widget.tile.minTileHeight ?? AppTokens.minTouchTarget;
    _scheduleHeaderMeasure();
    return MouseRegion(
      onEnter: (event) => _updateHoverAt(event.localPosition),
      onHover: (event) => _updateHoverAt(event.localPosition),
      onExit: (_) => _setHover(false),
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          Positioned(
            left: 0,
            right: 0,
            top: 0,
            height: headerHeight,
            child: IgnorePointer(
              child: AnimatedBuilder(
                animation: _hover,
                builder: (context, _) => DecoratedBox(
                  key: const ValueKey('app-disclosure-surface'),
                  decoration: BoxDecoration(
                    color: Color.lerp(
                      Colors.transparent,
                      hover,
                      _hover.value.clamp(0, 1),
                    ),
                    borderRadius: radius,
                    border: _focused
                        ? Border.all(color: focusColor, width: 1.5)
                        : null,
                  ),
                ),
              ),
            ),
          ),
          Theme(
            data: originalTheme.copyWith(
              hoverColor: Colors.transparent,
              focusColor: Colors.transparent,
              splashColor: Colors.transparent,
              highlightColor: Colors.transparent,
            ),
            child: KeyedSubtree(
              key: _headerKey,
              child: _buildTile(originalTheme),
            ),
          ),
        ],
      ),
    );
  }
}
