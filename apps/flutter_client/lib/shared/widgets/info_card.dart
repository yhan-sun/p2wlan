import 'package:flutter/material.dart';

import '../../app/p2wlan_colors.dart';
import '../../app/app_tokens.dart';

/// Section container with a title row and optional trailing action.
///
/// Use for grouped page content that needs a heading and consistent padding.
/// For a bare framed surface (custom list/metric layout) use [DesktopCard];
/// [MetricTile] is the compact numeric summary, and [InfoCard] remains the
/// compatibility alias for [AppPanel].
class AppPanel extends StatelessWidget {
  const AppPanel({
    super.key,
    required this.title,
    required this.child,
    this.trailing,
    this.headerPadding = const EdgeInsets.fromLTRB(
      AppTokens.space16,
      AppTokens.space16,
      AppTokens.space16,
      0,
    ),
    this.contentPadding = const EdgeInsets.fromLTRB(
      AppTokens.space16,
      0,
      AppTokens.space16,
      AppTokens.space16,
    ),
    this.flushContent = false,
  });

  final String title;
  final Widget child;
  final Widget? trailing;
  final EdgeInsetsGeometry headerPadding;
  final EdgeInsetsGeometry contentPadding;
  final bool flushContent;

  @override
  Widget build(BuildContext context) {
    final effectiveContentPadding = flushContent
        ? EdgeInsets.zero
        : contentPadding;

    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final c = P2WlanColors.of(context);

    return Container(
      decoration: BoxDecoration(
        color: c.surface,
        borderRadius: BorderRadius.circular(AppTokens.radiusLg),
        border: Border.all(color: c.border, width: 1),
        boxShadow: isDark ? const [] : AppTokens.shadowBorder,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: headerPadding,
            child: _PanelHeader(title: title, trailing: trailing),
          ),
          const SizedBox(height: AppTokens.space12),
          Padding(padding: effectiveContentPadding, child: child),
        ],
      ),
    );
  }
}

class _PanelHeader extends StatelessWidget {
  const _PanelHeader({required this.title, required this.trailing});

  final String title;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final titleWidget = Text(
      title,
      style: TextStyle(
        fontSize: 14,
        fontWeight: FontWeight.w600,
        color: Theme.of(context).colorScheme.onSurface,
        letterSpacing: 0,
      ),
    );

    final trailingWidget = trailing;
    if (trailingWidget == null) return titleWidget;

    return LayoutBuilder(
      builder: (context, constraints) {
        if (constraints.maxWidth < 360 ||
            MediaQuery.textScalerOf(context).scale(14) > 18) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              titleWidget,
              const SizedBox(height: AppTokens.space8),
              Align(alignment: Alignment.centerLeft, child: trailingWidget),
            ],
          );
        }
        return Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Expanded(child: titleWidget),
            const SizedBox(width: AppTokens.space12),
            trailingWidget,
          ],
        );
      },
    );
  }
}

/// Compatibility alias for [AppPanel]. New code should use [AppPanel] directly.
class InfoCard extends StatelessWidget {
  const InfoCard({
    super.key,
    required this.title,
    required this.child,
    this.trailing,
  });

  final String title;
  final Widget child;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    return AppPanel(title: title, trailing: trailing, child: child);
  }
}

/// Compact label/value summary with tabular figures.
///
/// Use inside overview rows or panels for one measured fact. It does not draw
/// a card border or a heading; compose with [AppPanel] or [DesktopCard].
class MetricTile extends StatelessWidget {
  const MetricTile({
    super.key,
    required this.label,
    required this.value,
    this.detail,
    this.minWidth = 140,
    this.maxWidth = 300,
  });

  final String label;
  final String value;
  final String? detail;
  final double minWidth;
  final double maxWidth;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return ConstrainedBox(
      constraints: BoxConstraints(minWidth: minWidth, maxWidth: maxWidth),
      child: Padding(
        padding: const EdgeInsets.only(right: 16, bottom: 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w500,
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 3),
            Text(
              value,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w600,
                color: theme.colorScheme.onSurface,
                fontFeatures: AppTokens.tabularFontFeatures,
              ),
            ),
            if (detail != null) ...[
              const SizedBox(height: 2),
              Text(
                detail!,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w400,
                  color: theme.colorScheme.onSurfaceVariant,
                  fontFeatures: AppTokens.tabularFontFeatures,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
