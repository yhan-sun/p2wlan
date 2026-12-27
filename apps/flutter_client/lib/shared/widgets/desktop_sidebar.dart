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
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [
            Ui29BVisual.sidebarTop(context),
            Ui29BVisual.sidebarBottom(context),
          ],
        ),
      ),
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
                    if (index > 0)
                      const Padding(
                        padding: EdgeInsets.symmetric(
                          vertical: AppTokens.space8,
                        ),
                        child: Divider(
                          indent: AppTokens.space12,
                          endIndent: AppTokens.space12,
                        ),
                      ),
                    for (final section in group)
                      Padding(
                        padding: const EdgeInsets.only(
                          bottom: AppTokens.space4,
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
        AppTokens.space8,
        AppTokens.space16,
        AppTokens.space16,
      ),
      child: Row(
        children: [
          const SidebarBrandMark(size: 30),
          const SizedBox(width: AppTokens.space10),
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
                  fontWeight: FontWeight.w700,
                  letterSpacing: -.35,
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
        final (dotColor, dotBackground) = switch (tone) {
          StatusTone.good => (colors.connected, colors.successSurface),
          StatusTone.warn => (colors.warningDot, colors.warningSurface),
          StatusTone.bad => (colors.dangerDot, colors.dangerSurface),
          StatusTone.neutral => (
            overview.isStarting ? colors.connecting : colors.disconnected,
            colors.neutralSurface,
          ),
        };
        final radius = BorderRadius.circular(AppTokens.radiusMd);
        final border = _focused
            ? theme.colorScheme.primary
            : Colors.transparent;
        return Padding(
          padding: const EdgeInsets.all(AppTokens.space12),
          child: Semantics(
            label: '$label, $detail',
            hint: strings.openTroubleshooting,
            button: true,
            child: AnimatedContainer(
              key: const Key('desktop-sidebar-status'),
              duration: AppMotion.feedbackDurationOf(context),
              curve: AppMotion.revealCurve,
              decoration: BoxDecoration(
                color: _hover.value
                    ? Ui29BVisual.accent(context).withValues(alpha: .10)
                    : colors.surfaceElevated.withValues(alpha: .52),
                border: Border.all(
                  color: border == Colors.transparent
                      ? Ui29BVisual.panelBorder(context)
                      : border,
                ),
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
                        constraints: const BoxConstraints(minHeight: 60),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 9,
                            vertical: 9,
                          ),
                          child: Row(
                            children: [
                              SizedBox.square(
                                dimension: 22,
                                child: DecoratedBox(
                                  decoration: BoxDecoration(
                                    color: dotBackground,
                                    shape: BoxShape.circle,
                                  ),
                                  child: Center(
                                    child: SizedBox.square(
                                      dimension: 7,
                                      child: DecoratedBox(
                                        decoration: BoxDecoration(
                                          color: dotColor,
                                          shape: BoxShape.circle,
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                              const SizedBox(width: AppTokens.space8),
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
