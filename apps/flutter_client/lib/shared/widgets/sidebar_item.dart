import 'package:flutter/material.dart';

import '../../app/app_tokens.dart';
import '../../app/p2wlan_colors.dart';
import 'app_motion.dart';
import 'desktop_icon.dart';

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
  var _focused = false;
  var _hovered = false;
  var _pressed = false;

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
        : _hovered
        ? colors.hoverSurface
        : Colors.transparent;
    final fill = _pressed
        ? Color.alphaBlend(foreground.withValues(alpha: .12), background)
        : background;
    return Semantics(
      button: true,
      selected: widget.selected,
      label: widget.label,
      child: Tooltip(
        message: [widget.label, ?widget.shortcut].join('  '),
        excludeFromSemantics: true,
        child: AnimatedContainer(
          duration: AppMotion.feedbackDurationOf(context),
          curve: AppMotion.curve,
          decoration: BoxDecoration(
            color: fill,
            borderRadius: radius,
            border: Border.all(
              color: _focused
                  ? theme.colorScheme.primary
                  : widget.selected
                  ? theme.colorScheme.primary.withValues(alpha: 0.14)
                  : Colors.transparent,
            ),
          ),
          child: Material(
            type: MaterialType.transparency,
            child: InkWell(
              mouseCursor: SystemMouseCursors.click,
              borderRadius: radius,
              overlayColor: const WidgetStatePropertyAll(Colors.transparent),
              splashFactory: NoSplash.splashFactory,
              onFocusChange: (value) => setState(() => _focused = value),
              onHover: (value) => setState(() => _hovered = value),
              onHighlightChanged: (value) => setState(() => _pressed = value),
              onTap: widget.onTap,
              child: ExcludeSemantics(
                child: ConstrainedBox(
                  constraints: BoxConstraints(
                    minHeight: widget.desktopIcon != null
                        ? 42
                        : AppTokens.desktopControlHeight,
                  ),
                  child: widget.iconOnly
                      ? Center(child: _icon(foreground, AppTokens.iconMd))
                      : Padding(
                          padding: const EdgeInsetsDirectional.fromSTEB(
                            AppTokens.space6,
                            AppTokens.space4,
                            AppTokens.space12,
                            AppTokens.space4,
                          ),
                          child: Row(
                            children: [
                              SizedBox(
                                width: 3,
                                height: 18,
                                child: TweenAnimationBuilder<double>(
                                  tween: Tween(end: widget.selected ? 1 : 0),
                                  duration: AppMotion.feedbackDurationOf(
                                    context,
                                  ),
                                  curve: AppMotion.revealCurve,
                                  builder: (context, progress, child) =>
                                      Opacity(
                                        opacity: progress,
                                        child: Transform.scale(
                                          scaleY: .55 + .45 * progress,
                                          scaleX: 1,
                                          child: child,
                                        ),
                                      ),
                                  child: DecoratedBox(
                                    decoration: BoxDecoration(
                                      color: theme.colorScheme.primary,
                                      borderRadius: BorderRadius.circular(2),
                                    ),
                                  ),
                                ),
                              ),
                              const SizedBox(width: AppTokens.space6),
                              _icon(
                                foreground,
                                widget.desktopIcon == null
                                    ? AppTokens.iconSm
                                    : 17,
                              ),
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
                                                : 14,
                                            fontWeight: widget.selected
                                                ? FontWeight.w700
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
                                      color: colors.textMuted,
                                      fontFeatures:
                                          AppTokens.tabularFontFeatures,
                                    ),
                                  ),
                                ),
                            ],
                          ),
                        ),
                ),
              ),
            ),
          ),
        ),
      ),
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
