import 'package:flutter/material.dart';

import '../../app/app_tokens.dart';
import '../../app/p2wlan_colors.dart';

/// Bare framed desktop surface for custom lists and dense layouts.
///
/// Owns only background, border, radius and padding; callers provide their own
/// heading/layout. Use [AppPanel] when a titled section with standard padding
/// is enough; do not nest cards for the same section.
class DesktopCard extends StatelessWidget {
  const DesktopCard({
    super.key,
    required this.child,
    this.padding = EdgeInsets.zero,
    this.borderColor,
  });

  final Widget child;
  final EdgeInsetsGeometry padding;
  final Color? borderColor;

  static Color borderOf(BuildContext context) =>
      Theme.of(context).brightness == Brightness.light
      ? AppTokens.colorDesktopBorder
      : P2WlanColors.of(context).border;

  static BoxDecoration decorationOf(
    BuildContext context, {
    Color? borderColor,
  }) {
    return BoxDecoration(
      // Status belongs to the content, not a full-width background tint.
      color: P2WlanColors.of(context).surfaceElevated,
      border: Border.all(color: borderColor ?? borderOf(context)),
      borderRadius: BorderRadius.circular(AppTokens.designPanelRadius),
    );
  }

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      decoration: decorationOf(context, borderColor: borderColor),
      child: Material(
        type: MaterialType.transparency,
        borderRadius: BorderRadius.circular(AppTokens.designPanelRadius),
        clipBehavior: Clip.antiAlias,
        child: Padding(padding: padding, child: child),
      ),
    );
  }
}
