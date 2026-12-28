import 'package:flutter/material.dart';

import '../../app/app_strings.dart';
import '../../app/app_tokens.dart';
import '../../app/navigation_model.dart';
import '../../app/p2wlan_colors.dart';
import '../../core/state/status_store.dart';
import '../../core/presentation/network_overview.dart';
import '../network_overview_presentation.dart';
import '../layout/ui29_b_visual.dart';
import 'app_motion.dart';
import 'desktop_icon.dart';
import 'sidebar_item.dart';
import 'status_badge.dart';

/// Expanded desktop side navigation: brand header, primary sections grouped
/// by quiet dividers, and a lightweight network status footer.
///
/// The footer reads the existing [StatusStore] snapshot — no extra polling,
/// no duplicate network fetch. It navigates to Troubleshooting on tap.
class DesktopSidebar extends StatelessWidget {
  const DesktopSidebar({
    super.key,
    required this.selected,
    required this.strings,
    required this.statusStore,
    required this.onSelect,
    required this.onFooterTap,
    this.shortcuts = const {},
  });

  static const width = AppTokens.desktopSidebarWidth;

  final P2WlanSection? selected;
  final AppStrings strings;
  final StatusStore statusStore;
  final ValueChanged<P2WlanSection> onSelect;
  final VoidCallback onFooterTap;
  final Map<P2WlanSection, String> shortcuts;

  @override
  Widget build(BuildContext context) {
    return Container(
      key: const Key('desktop-sidebar-surface'),
      width: width,
      color: Ui29BVisual.sidebarSurface(context),
      child: SafeArea(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _SidebarBrandHeader(strings: strings),
            Expanded(
              child: ListView(
                padding: const EdgeInsets.symmetric(
                  horizontal: AppTokens.space12,
                ),
                children: [
                  for (final (index, group)
                      in P2WlanSection.sidebarGroups.indexed) ...[
                    if (index > 0) const SizedBox(height: AppTokens.space10),
                    for (final section in group)
                      Padding(
                        padding: const EdgeInsets.only(
                          bottom: AppTokens.space2,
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
  const _SidebarBrandHeader({required this.strings});

  final AppStrings strings;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      key: const Key('desktop-sidebar-brand'),
      padding: const EdgeInsets.fromLTRB(
        AppTokens.space20,
        AppTokens.space10,
        AppTokens.space12,
        AppTokens.space16,
      ),
      child: Row(
        children: [
          const SidebarBrandMark(size: 24),
          const SizedBox(width: AppTokens.space8),
          Expanded(
            // The wordmark is an identifier, not a navigation label. Keep
            // its complete spelling at large text without stealing rail space.
            child: FittedBox(
              fit: BoxFit.scaleDown,
              alignment: AlignmentDirectional.centerStart,
              child: Text(
                strings.appName,
                maxLines: 1,
                style: theme.textTheme.titleMedium?.copyWith(
                  color: theme.colorScheme.onSurface,
                  fontSize: 17,
                  height: 1,
                  fontWeight: FontWeight.w700,
                  letterSpacing: -.25,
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
  late final _hover = SidebarHoverIntent()..addListener(_onHoverChanged);
  bool _focused = false;

  void _onHoverChanged() => setState(() {});

  @override
  void dispose() {
    _hover.dispose();
    super.dispose();
  }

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
        final radius = BorderRadius.circular(AppTokens.radiusSm);
        return Padding(
          padding: const EdgeInsets.fromLTRB(
            AppTokens.space12,
            AppTokens.space8,
            AppTokens.space12,
            AppTokens.space12,
          ),
          child: Semantics(
            label: '$label, $detail',
            hint: strings.openTroubleshooting,
            button: true,
            child: AnimatedContainer(
              key: const Key('desktop-sidebar-status'),
              duration: AppMotion.feedbackDurationOf(context),
              curve: AppMotion.revealCurve,
              decoration: BoxDecoration(
                color: _hover.value ? colors.hoverSurface : colors.surfaceMuted,
                border: _focused
                    ? Border.all(color: theme.colorScheme.primary, width: 2)
                    : null,
                borderRadius: radius,
              ),
              child: Tooltip(
                message: '$label\n$detail\n${strings.openTroubleshooting}',
                excludeFromSemantics: true,
                waitDuration: SidebarItem.tooltipDelay,
                ignorePointer: true,
                child: Material(
                  type: MaterialType.transparency,
                  child: InkWell(
                    onTap: widget.onTap,
                    onHover: _hover.update,
                    onFocusChange: (focused) =>
                        setState(() => _focused = focused),
                    mouseCursor: SystemMouseCursors.click,
                    borderRadius: radius,
                    overlayColor: const WidgetStatePropertyAll(
                      Colors.transparent,
                    ),
                    child: ExcludeSemantics(
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(minHeight: 48),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 8,
                          ),
                          child: Row(
                            children: [
                              SizedBox.square(
                                dimension: 8,
                                child: DecoratedBox(
                                  decoration: BoxDecoration(
                                    color: dotColor,
                                    shape: BoxShape.circle,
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
                                      label,
                                      style: theme.textTheme.labelMedium
                                          ?.copyWith(
                                            fontWeight: FontWeight.w600,
                                          ),
                                    ),
                                    const SizedBox(height: AppTokens.space2),
                                    Text(
                                      detail,
                                      style: theme.textTheme.labelSmall
                                          ?.copyWith(
                                            color: colors.textSecondary,
                                            fontFeatures:
                                                AppTokens.tabularFontFeatures,
                                          ),
                                    ),
                                  ],
                                ),
                              ),
                              if (MediaQuery.textScalerOf(context).scale(13) <=
                                  18)
                                DesktopIcon(
                                  'chevron-right',
                                  size: 14,
                                  color: colors.textSecondary,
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
          ),
        );
      },
    );
  }
}
