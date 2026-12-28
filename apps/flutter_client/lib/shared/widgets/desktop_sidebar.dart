import 'package:flutter/material.dart';

import '../../app/app_strings.dart';
import '../../app/app_tokens.dart';
import '../../app/navigation_model.dart';
import '../../app/p2wlan_colors.dart';
import '../../core/state/status_store.dart';
import '../../core/presentation/network_overview.dart';
import '../network_overview_presentation.dart';
import '../layout/ui29_b_visual.dart';
import 'desktop_icon.dart';
import 'app_hover.dart';
import 'sidebar_item.dart';
import 'status_badge.dart';

/// Expanded desktop side navigation from the first design draft: brand at the
/// top, four primary rows, and a quiet footer status. The surface owns only
/// presentation; [StatusStore] remains the single source of network truth.
class DesktopSidebar extends StatelessWidget {
  const DesktopSidebar({
    super.key,
    required this.selected,
    required this.strings,
    required this.statusStore,
    required this.onSelect,
    required this.onFooterTap,
    this.shortcuts = const {},
    this.brandTopPadding = 58,
  });

  static const width = AppTokens.desktopSidebarWidth;

  final P2WlanSection? selected;
  final AppStrings strings;
  final StatusStore statusStore;
  final ValueChanged<P2WlanSection> onSelect;
  final VoidCallback onFooterTap;
  final Map<P2WlanSection, String> shortcuts;

  /// Gap above the brand row inside this widget. The shell subtracts the
  /// platform title-bar slot so the visual brand top stays 58 logical px.
  final double brandTopPadding;

  @override
  Widget build(BuildContext context) {
    return Container(
      key: const Key('desktop-sidebar-surface'),
      width: width,
      decoration: BoxDecoration(gradient: Ui29BVisual.sidebarGradient(context)),
      child: SafeArea(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _SidebarBrandHeader(strings: strings, topPadding: brandTopPadding),
            Expanded(
              child: ListView(
                padding: const EdgeInsets.symmetric(
                  horizontal: AppTokens.desktopSidebarPadding,
                ),
                children: [
                  for (final (index, group)
                      in P2WlanSection.sidebarGroups.indexed) ...[
                    if (index > 0)
                      const SizedBox(height: AppTokens.desktopSidebarGroupGap),
                    for (final section in group)
                      Padding(
                        padding: const EdgeInsets.only(
                          bottom: AppTokens.desktopSidebarNavGap,
                        ),
                        child: SidebarItem(
                          key: ValueKey('sidebar-${section.name}'),
                          icon: section.icon,
                          desktopIcon: section.desktopIcon,
                          label: strings.sectionLabel(section.name),
                          selected: selected == section,
                          shortcut: shortcuts[section],
                          onTap: () => onSelect(section),
                        ),
                      ),
                  ],
                ],
              ),
            ),
            _SidebarFooter(
              strings: strings,
              statusStore: statusStore,
              onTap: onFooterTap,
            ),
          ],
        ),
      ),
    );
  }
}

class _SidebarBrandHeader extends StatelessWidget {
  const _SidebarBrandHeader({required this.strings, required this.topPadding});

  final AppStrings strings;
  final double topPadding;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      key: const Key('desktop-sidebar-brand'),
      padding: EdgeInsets.fromLTRB(22, topPadding, 22, 25),
      child: Row(
        children: [
          const SidebarBrandMark(size: 29),
          const SizedBox(width: 10),
          Expanded(
            // The wordmark is an identifier, not a navigation label. Keep
            // complete spelling at large text without stealing rail space.
            child: FittedBox(
              fit: BoxFit.scaleDown,
              alignment: AlignmentDirectional.centerStart,
              child: Text(
                strings.appName,
                maxLines: 1,
                style: theme.textTheme.titleMedium?.copyWith(
                  color: theme.colorScheme.onSurface,
                  fontSize: 19,
                  height: 1,
                  fontWeight: FontWeight.w700,
                  letterSpacing: -.65,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _SidebarFooter extends StatefulWidget {
  const _SidebarFooter({
    required this.strings,
    required this.statusStore,
    required this.onTap,
  });

  final AppStrings strings;
  final StatusStore statusStore;
  final VoidCallback onTap;

  @override
  State<_SidebarFooter> createState() => _SidebarFooterState();
}

class _SidebarFooterState extends State<_SidebarFooter> {
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final strings = widget.strings;
    final statusStore = widget.statusStore;
    return AnimatedBuilder(
      animation: Listenable.merge([statusStore, statusStore.parallelRooms]),
      builder: (context, _) {
        final overview = NetworkOverview.read(statusStore);
        final (tone, label, detail) = networkOverviewStatus(strings, overview);
        final colors = P2WlanColors.of(context);
        final dotColor = switch (tone) {
          StatusTone.good => colors.connected,
          StatusTone.warn => colors.warningDot,
          StatusTone.bad => colors.dangerDot,
          StatusTone.neutral =>
            overview.isStarting ? colors.connecting : colors.disconnected,
        };
        final ok = tone == StatusTone.good;
        final dark = theme.brightness == Brightness.dark;
        final radius = BorderRadius.circular(AppTokens.designHoverRadius);
        final hoverTint = SidebarItem.hoverTint(colors, dark: dark);
        return Padding(
          padding: const EdgeInsets.fromLTRB(
            AppTokens.desktopSidebarPadding + 1,
            0,
            AppTokens.desktopSidebarPadding + 1,
            AppTokens.desktopSidebarFooterBottom,
          ),
          child: Semantics(
            label: '$label, $detail',
            hint: strings.openTroubleshooting,
            button: true,
            child: KeyedSubtree(
              key: const Key('desktop-sidebar-status'),
              child: Tooltip(
                message: '$label\n$detail\n${strings.openTroubleshooting}',
                excludeFromSemantics: true,
                waitDuration: SidebarItem.tooltipDelay,
                ignorePointer: true,
                child: AppHoverSurface(
                  onTap: widget.onTap,
                  borderRadius: radius,
                  restColor: hoverTint.withValues(alpha: 0),
                  hoverColor: hoverTint,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 4,
                  ),
                  child: ExcludeSemantics(
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(minHeight: 36),
                      child: Row(
                        children: [
                          SizedBox.square(
                            dimension: 7,
                            child: Stack(
                              clipBehavior: Clip.none,
                              alignment: Alignment.center,
                              children: [
                                if (ok)
                                  Positioned(
                                    left: -5,
                                    top: -5,
                                    width: 17,
                                    height: 17,
                                    child: DecoratedBox(
                                      decoration: BoxDecoration(
                                        color:
                                            Theme.of(context).brightness ==
                                                Brightness.dark
                                            ? AppTokens.designMintDark
                                            : AppTokens.designMintLight,
                                        shape: BoxShape.circle,
                                      ),
                                    ),
                                  ),
                                Container(
                                  width: 7,
                                  height: 7,
                                  decoration: BoxDecoration(
                                    color: dotColor,
                                    shape: BoxShape.circle,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  label,
                                  style: theme.textTheme.labelMedium?.copyWith(
                                    fontSize: 13,
                                    height: 1.25,
                                    fontWeight: FontWeight.w600,
                                    color: colors.textPrimary,
                                  ),
                                ),
                                const SizedBox(height: 2),
                                Text(
                                  detail,
                                  style: theme.textTheme.labelSmall?.copyWith(
                                    fontSize: 12,
                                    height: 1.25,
                                    color: colors.textMuted,
                                    fontFeatures: AppTokens.tabularFontFeatures,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          if (MediaQuery.textScalerOf(context).scale(13) <= 18)
                            DesktopIcon(
                              'chevron-right',
                              size: 15,
                              color: colors.textMuted,
                            ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}
