import 'package:flutter/material.dart';

import '../../app/app_tokens.dart';
import '../../app/p2wlan_colors.dart';

/// Shared dark/neutral console surface for raw diagnostics, JSON, log tails
/// and technical error payloads.
///
/// Owns the product console background, border, radius, padding and monospace
/// text style so technical output does not reproduce ad-hoc colored boxes.
class ConsoleSurface extends StatelessWidget {
  const ConsoleSurface({
    super.key,
    required this.child,
    this.minHeight,
    this.horizontalScroll = false,
    this.padding = const EdgeInsets.all(AppTokens.space12),
  });

  final Widget child;
  final double? minHeight;
  final bool horizontalScroll;
  final EdgeInsetsGeometry padding;

  /// Monospace body style for console content; callers may only vary size.
  static TextStyle textStyle(
    BuildContext context, {
    double fontSize = 12.5,
    double height = 1.4,
  }) {
    final colors = P2WlanColors.of(context);
    return TextStyle(
      color: colors.consoleText,
      fontFamily: 'monospace',
      fontSize: fontSize,
      height: height,
      fontFeatures: AppTokens.tabularFontFeatures,
    );
  }

  @override
  Widget build(BuildContext context) {
    final colors = P2WlanColors.of(context);
    final content = horizontalScroll
        ? SingleChildScrollView(scrollDirection: Axis.horizontal, child: child)
        : child;
    return Container(
      width: double.infinity,
      constraints: minHeight == null
          ? null
          : BoxConstraints(minHeight: minHeight!),
      padding: padding,
      decoration: BoxDecoration(
        color: colors.consoleSurface,
        borderRadius: BorderRadius.circular(AppTokens.radiusControl),
        border: Border.all(color: colors.consoleBorder),
      ),
      child: content,
    );
  }
}
