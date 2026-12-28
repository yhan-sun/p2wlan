import 'package:flutter/material.dart';

import 'app_tokens.dart';
import 'p2wlan_colors.dart';

/// Semantic text styles built from the theme and product palette.
///
/// Feature pages and shared widgets pick one of these roles before writing a
/// local `copyWith(fontSize: ...)` so hierarchy, weight and color stay
/// consistent across desktop and mobile.
abstract final class AppTypography {
  /// Page/section subtitle under a heading.
  static TextStyle pageSubtitle(BuildContext context) =>
      Theme.of(context).textTheme.bodySmall!
          .copyWith(color: P2WlanColors.of(context).textSecondary);

  /// Title inside a panel, dialog section or list group.
  static TextStyle sectionTitle(BuildContext context) =>
      Theme.of(context).textTheme.titleSmall!.copyWith(
        fontSize: 14,
        fontWeight: FontWeight.w600,
        color: P2WlanColors.of(context).textPrimary,
        letterSpacing: 0,
      );

  /// Primary row title (device name, setting value).
  static TextStyle rowTitle(BuildContext context) =>
      Theme.of(context).textTheme.bodyMedium!.copyWith(
        fontSize: 14,
        fontWeight: FontWeight.w600,
        color: P2WlanColors.of(context).textPrimary,
      );

  /// Secondary caption: platform, scope, helper metadata.
  static TextStyle caption(BuildContext context) =>
      Theme.of(context).textTheme.bodySmall!
          .copyWith(color: P2WlanColors.of(context).textMuted);

  /// Numeric metric with tabular figures to avoid width jitter on refresh.
  static TextStyle metric(BuildContext context, {double fontSize = 13}) =>
      Theme.of(context).textTheme.bodyMedium!.copyWith(
        fontSize: fontSize,
        fontWeight: FontWeight.w500,
        color: P2WlanColors.of(context).textPrimary,
        fontFeatures: AppTokens.tabularFontFeatures,
      );

  /// Compact field/row label.
  static TextStyle label(BuildContext context) =>
      Theme.of(context).textTheme.labelMedium!
          .copyWith(color: P2WlanColors.of(context).textSecondary);
}
