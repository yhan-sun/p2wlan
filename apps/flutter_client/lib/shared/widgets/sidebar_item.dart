import 'dart:async';

import 'package:flutter/material.dart';

import '../../app/app_tokens.dart';
import '../../app/p2wlan_colors.dart';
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
    this.shortcut,
    this.desktopIcon,
  });

  static const tooltipDelay = AppTokens.durationTooltipWait;

  final IconData icon;
  final String label;
  final bool selected;
  final bool iconOnly;
  final String? shortcut;
  final String? desktopIcon;
  final VoidCallback onTap;

  @override
  State<SidebarItem> createState() => _SidebarItemState();
}

class _SidebarItemState extends State<SidebarItem> {
  late final _hover = SidebarHoverIntent()..addListener(_onHoverChanged);
  final _tooltipKey = GlobalKey<TooltipState>();
  var _focused = false;
  var _pressed = false;
  var _pointerInside = false;
  var _focusHintShown = false;

  void _onHoverChanged() => setState(() {});

  void _onHover(bool inside) {
    _pointerInside = inside;
    _hover.update(inside);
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
  void dispose() {
    _hover.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = P2WlanColors.of(context);
    final largeText = MediaQuery.textScalerOf(context).scale(13) > 17;
    final foreground = widget.selected
        ? theme.colorScheme.primary
        : colors.textSecondary;
    final radius = BorderRadius.circular(AppTokens.radiusMd);
    final background = widget.selected
        ? colors.selectedSurface
        : _hover.value
        ? colors.hoverSurface
        // Both sidebar variants paint this same base below the row. Keeping
        // the endpoints opaque avoids lerping RGB through transparent black.
        : colors.surfaceMuted;
    final fill = _pressed
        ? Color.alphaBlend(foreground.withValues(alpha: .12), background)
        : widget.selected && _hover.value
        ? Color.alphaBlend(foreground.withValues(alpha: .05), background)
        : background;
    final row = AnimatedContainer(
      duration: AppMotion.feedbackDurationOf(context),
      curve: AppMotion.curve,
      decoration: BoxDecoration(
        color: fill,
        borderRadius: radius,
        border: Border.all(
          color: _focused ? theme.colorScheme.primary : Colors.transparent,
        ),
      ),
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          mouseCursor: SystemMouseCursors.click,
          borderRadius: radius,
          overlayColor: const WidgetStatePropertyAll(Colors.transparent),
          splashFactory: NoSplash.splashFactory,
          onFocusChange: _onFocusChanged,
          onHover: _onHover,
          onHighlightChanged: (value) => setState(() => _pressed = value),
          onTap: widget.onTap,
          child: ExcludeSemantics(
            child: Stack(
              alignment: AlignmentDirectional.centerStart,
              children: [
                ConstrainedBox(
                  constraints: BoxConstraints(
                    minHeight: AppTokens.isDesktopPlatform(theme.platform)
                        ? AppTokens.desktopNavHeight - 2 * AppTokens.borderWidth
                        : AppTokens.minTouchTarget,
                  ),
                  child: widget.iconOnly
                      ? Center(child: _icon(foreground, AppTokens.iconMd))
                      : Padding(
                          padding: const EdgeInsetsDirectional.fromSTEB(
                            AppTokens.space10,
                            AppTokens.space4,
                            AppTokens.space10,
                            AppTokens.space4,
                          ),
                          child: Row(
                            children: [
                              _icon(foreground, AppTokens.iconSm),
                              const SizedBox(width: AppTokens.space10),
                              Expanded(
                                child: AnimatedDefaultTextStyle(
                                  duration: AppMotion.feedbackDurationOf(
                                    context,
                                  ),
                                  curve: AppMotion.curve,
                                  style:
                                      (theme.textTheme.labelLarge ??
                                              const TextStyle())
                                          .copyWith(
                                            color: foreground,
                                            fontSize: widget.desktopIcon == null
                                                ? null
                                                : 13,
                                            fontWeight: FontWeight.w500,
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
                              if (widget.shortcut != null &&
                                  MediaQuery.textScalerOf(context).scale(11) <=
                                      14)
                                Padding(
                                  padding: const EdgeInsetsDirectional.only(
                                    start: 4,
                                  ),
                                  child: Text(
                                    widget.shortcut!,
                                    style: theme.textTheme.labelSmall?.copyWith(
                                      color: widget.selected
                                          ? foreground
                                          : colors.textMuted,
                                      fontFeatures:
                                          AppTokens.tabularFontFeatures,
                                    ),
                                  ),
                                ),
                            ],
                          ),
                        ),
                ),
                PositionedDirectional(
                  start: 2,
                  top: 9,
                  bottom: 9,
                  child: IgnorePointer(
                    child: AnimatedContainer(
                      duration: AppMotion.feedbackDurationOf(context),
                      curve: AppMotion.curve,
                      width: 2,
                      decoration: BoxDecoration(
                        color: widget.selected
                            ? theme.colorScheme.primary
                            : theme.colorScheme.primary.withValues(alpha: 0),
                        borderRadius: BorderRadius.circular(2),
                      ),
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
  const SidebarBrandMark({super.key, this.size = 28});

  final double size;

  @override
  Widget build(BuildContext context) => DesktopIcon(
    'infinity',
    size: size,
    color: Theme.of(context).colorScheme.primary,
  );
}
