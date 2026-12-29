import 'dart:async';

import 'package:flutter/material.dart';

import '../../app/app_tokens.dart';
import '../../app/p2wlan_colors.dart';
import '../layout/ui29_b_visual.dart';
import 'p2wlan_brand.dart';
import 'app_hover.dart';
import 'app_motion.dart';
import 'desktop_icon.dart';

/// Delays only hover paint. Presses, focus and activation are never delayed.
class SidebarHoverIntent extends ValueNotifier<bool> {
  SidebarHoverIntent() : super(false);

  static const _enterDelay = AppTokens.durationHoverEnter;
  static const _exitDelay = AppTokens.durationHoverExit;

  Timer? _pending;
  bool _inside = false;

  void update(bool inside) {
    if (_inside == inside) return;
    _inside = inside;
    _pending?.cancel();
    _pending = null;
    if (value == inside) return;
    _pending = Timer(inside ? _enterDelay : _exitDelay, () {
      _pending = null;
      value = inside;
    });
  }

  @override
  void dispose() {
    _pending?.cancel();
    super.dispose();
  }
}

/// The navigation interaction used by the labeled sidebar and the compact rail.
class SidebarItem extends StatefulWidget {
  const SidebarItem({
    super.key,
    required this.icon,
    required this.label,
    required this.selected,
    required this.onTap,
    this.iconOnly = false,
    this.showSelectionBackground = true,
    this.shortcut,
    this.desktopIcon,
  });

  static const tooltipDelay = AppTokens.durationTooltipWait;

  /// Hover overlay shared by the sidebar and tests: a quiet tint of the
  /// semantic hover surface; rest uses the same RGB at alpha 0.
  static Color hoverTint(P2WlanColors colors, {required bool dark}) =>
      colors.hoverSurface.withValues(alpha: dark ? .12 : .55);

  /// Shared selected-row wash. Navigation hosts paint this once as a sliding
  /// highlight and opt out of each row's own fill.
  static Color selectedBackgroundColor(Color accent) =>
      accent.withValues(alpha: .11);

  final IconData icon;
  final String label;
  final bool selected;
  final bool iconOnly;

  /// When false the parent navigation list paints the shared selection
  /// highlight, so this row keeps its own surfaces transparent (including on
  /// hover) to avoid a second fill or a hover color change.
  final bool showSelectionBackground;
  final String? shortcut;
  final String? desktopIcon;
  final VoidCallback onTap;

  @override
  State<SidebarItem> createState() => _SidebarItemState();
}

class _SidebarItemState extends State<SidebarItem> {
  final _tooltipKey = GlobalKey<TooltipState>();
  var _focused = false;
  var _pointerInside = false;
  var _focusHintShown = false;

  void _onHoverChanged(bool inside) {
    _pointerInside = inside;
  }

  void _onFocusChanged(bool focused) {
    setState(() => _focused = focused);
    if (!focused && _focusHintShown) {
      _focusHintShown = false;
      if (!_pointerInside) Tooltip.dismissAllToolTips();
    }
    if (!focused || !widget.iconOnly || _pointerInside) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted ||
          !_focused ||
          !widget.iconOnly ||
          _pointerInside ||
          FocusManager.instance.highlightMode !=
              FocusHighlightMode.traditional) {
        return;
      }
      _focusHintShown =
          _tooltipKey.currentState?.ensureTooltipVisible() ?? false;
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = P2WlanColors.of(context);
    final largeText = MediaQuery.textScalerOf(context).scale(13) > 17;
    final accent = Ui29BVisual.accent(context);
    final dark = theme.brightness == Brightness.dark;
    // First design: selected rows use an 11% teal wash and teal label/icon;
    // rest rows are transparent. Keep the hover overlay's RGB constant at rest
    // (alpha 0) so the color tween never interpolates through black.
    final foreground = widget.selected ? accent : colors.textSecondary;
    final textColor = widget.selected ? accent : colors.textSecondary;
    final radius = BorderRadius.circular(AppTokens.designHoverRadius);
    final hoverTint = SidebarItem.hoverTint(colors, dark: dark);
    final selectedBackground = SidebarItem.selectedBackgroundColor(accent);
    final ownSelectedFill = widget.showSelectionBackground
        ? selectedBackground
        : Colors.transparent;
    final row = AppHoverSurface(
      onTap: widget.onTap,
      onFocusChange: _onFocusChanged,
      onHoverChanged: _onHoverChanged,
      borderRadius: radius,
      restColor: hoverTint.withValues(alpha: 0),
      hoverColor: hoverTint,
      selected: widget.selected,
      selectedColor: ownSelectedFill,
      // Hovering a selected row must not mix a second wash into the shared
      // selection surface: the pixels stay identical before/during/after.
      selectedHoverColor: ownSelectedFill,
      focusRingWidth: 1.5,
      child: ExcludeSemantics(
        child: ConstrainedBox(
          constraints: BoxConstraints(
            minHeight: AppTokens.isDesktopPlatform(theme.platform)
                ? AppTokens.desktopSidebarNavHeight
                : AppTokens.minTouchTarget,
          ),
          child: widget.iconOnly
              ? Center(child: _icon(foreground, AppTokens.iconMd))
              : Padding(
                  padding: const EdgeInsetsDirectional.fromSTEB(13, 0, 10, 0),
                  child: Row(
                    children: [
                      _icon(foreground, 19),
                      const SizedBox(width: 13),
                      Expanded(
                        child: AnimatedDefaultTextStyle(
                          duration: AppMotion.feedbackDurationOf(context),
                          curve: AppMotion.curve,
                          style:
                              (theme.textTheme.labelLarge ?? const TextStyle())
                                  .copyWith(
                                    color: textColor,
                                    fontSize: 14,
                                    height: 1.2,
                                    fontWeight: widget.selected
                                        ? FontWeight.w600
                                        : FontWeight.w500,
                                  ),
                          child: Text(
                            widget.label,
                            maxLines: largeText ? null : 1,
                            overflow: largeText
                                ? TextOverflow.clip
                                : TextOverflow.ellipsis,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
        ),
      ),
    );
    return Semantics(
      button: true,
      selected: widget.selected,
      label: widget.label,
      child: widget.iconOnly
          ? Tooltip(
              key: _tooltipKey,
              message: [widget.label, ?widget.shortcut].join('  '),
              excludeFromSemantics: true,
              waitDuration: SidebarItem.tooltipDelay,
              ignorePointer: true,
              child: row,
            )
          : row,
    );
  }

  Widget _icon(Color color, double size) => widget.desktopIcon == null
      ? Icon(widget.icon, size: size, color: color)
      : DesktopIcon(widget.desktopIcon!, size: size, color: color);
}

/// The P2WLAN loop from the app icon, rendered in a single color at small sizes.
class SidebarBrandMark extends StatelessWidget {
  const SidebarBrandMark({super.key, this.size = 29});

  final double size;

  @override
  Widget build(BuildContext context) => P2WlanBrandMark(size: size);
}
