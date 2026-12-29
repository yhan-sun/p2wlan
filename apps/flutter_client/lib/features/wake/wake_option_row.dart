import 'package:flutter/material.dart';

import '../../app/app_tokens.dart';
import '../../app/p2wlan_colors.dart';
import '../../shared/widgets/app_motion.dart';
import '../../shared/widgets/desktop_icon.dart';

/// Continuous, reversible hover wash shared by wake catalog and agent rows.
/// The ephemeral focus ring preserves keyboard navigation without adding a
/// resting border, and the ink splash is disabled so no square ripple can
/// escape the rounded row surface.
const Duration wakeRowHoverDuration = Duration(milliseconds: 130);

class WakeOptionRow extends StatefulWidget {
  const WakeOptionRow({
    super.key,
    this.rowKey,
    required this.leadingIcon,
    required this.title,
    this.subtitle,
    this.trailing,
    this.selected = false,
    this.enabled = true,
    this.onTap,
    this.padding = const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
  });

  final Key? rowKey;
  final String leadingIcon;
  final String title;
  final String? subtitle;
  final Widget? trailing;
  final bool selected;
  final bool enabled;
  final VoidCallback? onTap;
  final EdgeInsetsGeometry padding;

  @override
  State<WakeOptionRow> createState() => _WakeOptionRowState();
}

class _WakeOptionRowState extends State<WakeOptionRow> {
  final FocusNode _rowFocusNode = FocusNode(debugLabel: 'WakeOptionRow');
  var _hovered = false;
  var _focused = false;

  @override
  void initState() {
    super.initState();
    FocusManager.instance.addListener(_syncPrimaryFocus);
    _rowFocusNode.addListener(_syncPrimaryFocus);
  }

  @override
  void dispose() {
    FocusManager.instance.removeListener(_syncPrimaryFocus);
    _rowFocusNode.removeListener(_syncPrimaryFocus);
    _rowFocusNode.dispose();
    super.dispose();
  }

  /// Only the row itself paints the row ring. A nested trailing button (for
  /// example the manual target actions menu) owns its own single focus ring.
  void _syncPrimaryFocus() {
    final focused = _rowFocusNode.hasPrimaryFocus;
    if (focused != _focused && mounted) setState(() => _focused = focused);
  }

  @override
  Widget build(BuildContext context) {
    final colors = P2WlanColors.of(context);
    final dark = Theme.of(context).brightness == Brightness.dark;
    final radius = BorderRadius.circular(8);
    final wash = Color.alphaBlend(
      colors.focus.withValues(alpha: dark ? 0.10 : 0.06),
      colors.surfaceElevated,
    );
    final duration = AppMotion.prefersReducedMotion(context)
        ? Duration.zero
        : wakeRowHoverDuration;
    final active = widget.enabled && (widget.onTap != null);
    return MouseRegion(
      onEnter: (_) {
        if (active && !_hovered) setState(() => _hovered = true);
      },
      onExit: (_) {
        if (_hovered) setState(() => _hovered = false);
      },
      child: AnimatedContainer(
        duration: duration,
        curve: AppMotion.curve,
        decoration: BoxDecoration(
          color: widget.selected
              ? colors.selectedSurface
              : _hovered || _focused
              ? wash
              : wash.withValues(alpha: 0),
          borderRadius: radius,
          border: Border.all(
            color: _focused && active ? colors.focus : Colors.transparent,
            width: 1.5,
          ),
        ),
        child: Material(
          type: MaterialType.transparency,
          child: InkWell(
            key: widget.rowKey,
            focusNode: _rowFocusNode,
            canRequestFocus: active,
            onTap: active ? widget.onTap : null,
            onFocusChange: (_) => _syncPrimaryFocus(),
            borderRadius: radius,
            hoverColor: Colors.transparent,
            focusColor: Colors.transparent,
            highlightColor: Colors.transparent,
            splashFactory: NoSplash.splashFactory,
            mouseCursor: active
                ? SystemMouseCursors.click
                : SystemMouseCursors.basic,
            child: Padding(
              padding: widget.padding,
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  SizedBox(
                    width: 28,
                    height: 28,
                    child: Center(
                      child: DesktopIcon(
                        widget.leadingIcon,
                        size: 19,
                        color: widget.selected
                            ? colors.focus
                            : colors.textSecondary,
                      ),
                    ),
                  ),
                  const SizedBox(width: AppTokens.space10),
                  Expanded(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          widget.title,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w500,
                            height: 1.3,
                            color: active
                                ? colors.textPrimary
                                : colors.textMuted,
                          ),
                        ),
                        if (widget.subtitle != null) ...[
                          const SizedBox(height: 2),
                          Text(
                            widget.subtitle!,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 12,
                              height: 1.3,
                              color: colors.textMuted,
                              fontFeatures: AppTokens.tabularFontFeatures,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                  if (widget.trailing != null) ...[
                    const SizedBox(width: AppTokens.space4),
                    widget.trailing!,
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
