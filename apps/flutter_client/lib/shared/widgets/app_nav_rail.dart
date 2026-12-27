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

/// Compact desktop and medium non-desktop navigation.
///
/// This is intentionally not Material's [NavigationRail]. A desktop-sized
/// window should keep a quiet, native-style navigation surface: labels are
/// horizontal when present, and compact desktop shows only icon buttons with
/// tooltips. It never uses the stock icon-above-label presentation.
class AppNavRail extends StatelessWidget {
  const AppNavRail({
    super.key,
    required this.selected,
    required this.iconOnly,
    required this.strings,
    required this.statusStore,
    required this.onSelect,
    required this.onFooterTap,
    this.shortcuts = const {},
  });

  /// Labeled width for non-desktop medium layouts.
  static const expandedWidth = 156.0;

  /// Compact desktop width: icon buttons and a bottom status entry.
  static const compactWidth = AppTokens.desktopRailWidth;

  /// Current section; secondary/non-primary sections render no selection.
  final P2WlanSection? selected;
  final bool iconOnly;
  final AppStrings strings;
  final StatusStore statusStore;
  final ValueChanged<P2WlanSection> onSelect;
  final VoidCallback onFooterTap;
  final Map<P2WlanSection, String> shortcuts;

  @override
  Widget build(BuildContext context) {
    return Container(
      key: const Key('app-nav-rail-surface'),
      width: iconOnly ? compactWidth : expandedWidth,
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
            _RailBrand(strings: strings, iconOnly: iconOnly),
            Expanded(
              child: ListView(
                padding: const EdgeInsets.fromLTRB(
                  AppTokens.space8,
                  0,
                  AppTokens.space8,
                  AppTokens.space8,
                ),
                children: [
                  for (final (index, group)
                      in P2WlanSection.sidebarGroups.indexed) ...[
                    if (index > 0)
                      const Padding(
                        padding: EdgeInsets.symmetric(vertical: 5),
                        child: Divider(indent: 8, endIndent: 8),
                      ),
                    for (final section in group)
                      SidebarItem(
                        key: ValueKey(section),
                        icon: section.icon,
                        desktopIcon: section.desktopIcon,
                        shortcut: shortcuts[section],
                        iconOnly: iconOnly,
                        selected: selected == section,
                        label: strings.sectionLabel(section.name),
                        onTap: () => onSelect(section),
                      ),
                  ],
                ],
              ),
            ),
            if (iconOnly)
              _CompactRailStatus(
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

class _RailBrand extends StatelessWidget {
  const _RailBrand({required this.strings, required this.iconOnly});

  final AppStrings strings;
  final bool iconOnly;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    const mark = SidebarBrandMark(size: 26);
    if (iconOnly) {
      return Tooltip(
        message: strings.appName,
        child: SizedBox(
          key: const Key('compact-sidebar-brand'),
          height: 52,
          child: Center(child: mark),
        ),
      );
    }
    return SizedBox(
      key: const Key('rail-brand'),
      height: 52,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: AppTokens.space12),
        child: Row(
          children: [
            mark,
            const SizedBox(width: AppTokens.space8),
            Flexible(
              child: FittedBox(
                fit: BoxFit.scaleDown,
                alignment: AlignmentDirectional.centerStart,
                child: Text(
                  strings.appName,
                  maxLines: 1,
                  style: TextStyle(
                    color: theme.colorScheme.onSurface,
                    fontSize: 15,
                    fontWeight: FontWeight.w700,
                    letterSpacing: -.35,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _CompactRailStatus extends StatefulWidget {
  const _CompactRailStatus({
    required this.strings,
    required this.statusStore,
    required this.onTap,
  });

  final AppStrings strings;
  final StatusStore statusStore;
  final VoidCallback onTap;

  @override
  State<_CompactRailStatus> createState() => _CompactRailStatusState();
}

class _CompactRailStatusState extends State<_CompactRailStatus> {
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
    return AnimatedBuilder(
      animation: Listenable.merge([
        widget.statusStore,
        widget.statusStore.parallelRooms,
      ]),
      builder: (context, _) {
        final (tone, label, detail) = _status(strings, widget.statusStore);
        final colors = P2WlanColors.of(context);
        final radius = BorderRadius.circular(AppTokens.radiusMd);
        final dotColor = switch (tone) {
          StatusTone.good => colors.connected,
          StatusTone.warn => colors.warningDot,
          StatusTone.bad => colors.dangerDot,
          StatusTone.neutral => colors.disconnected,
        };
        return Container(
          key: const Key('compact-sidebar-status'),
          decoration: BoxDecoration(
            border: Border(top: BorderSide(color: theme.colorScheme.outline)),
          ),
          child: Tooltip(
            message: [
              strings.openTroubleshooting,
              '$label · $detail',
            ].join(': '),
            excludeFromSemantics: true,
            waitDuration: SidebarItem.tooltipDelay,
            ignorePointer: true,
            child: Semantics(
              label: '$label, $detail',
              hint: strings.openTroubleshooting,
              button: true,
              child: SizedBox(
                height: 48,
                child: Material(
                  type: MaterialType.transparency,
                  child: InkWell(
                    onTap: widget.onTap,
                    onFocusChange: (focused) =>
                        setState(() => _focused = focused),
                    hoverColor: Colors.transparent,
                    focusColor: Colors.transparent,
                    mouseCursor: SystemMouseCursors.click,
                    onHover: _hover.update,
                    child: AnimatedContainer(
                      key: const Key('compact-sidebar-status-target'),
                      duration: AppMotion.feedbackDurationOf(context),
                      curve: AppMotion.curve,
                      margin: const EdgeInsets.symmetric(
                        horizontal: AppTokens.space8,
                        vertical: AppTokens.space6,
                      ),
                      decoration: BoxDecoration(
                        borderRadius: radius,
                        color: _hover.value
                            ? colors.hoverSurface
                            : colors.surfaceMuted,
                        border: Border.all(
                          width: 2,
                          color: _focused ? colors.focus : Colors.transparent,
                        ),
                      ),
                      child: Center(
                        child: Stack(
                          clipBehavior: Clip.none,
                          children: [
                            DesktopIcon(
                              'nav-diagnostics',
                              size: AppTokens.iconMd,
                              color: colors.textSecondary,
                            ),
                            PositionedDirectional(
                              end: -4,
                              top: -2,
                              child: _StatusDot(color: dotColor),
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
      },
    );
  }

  (StatusTone, String, String) _status(AppStrings strings, StatusStore store) {
    return networkOverviewStatus(strings, NetworkOverview.read(store));
  }
}

class _StatusDot extends StatelessWidget {
  const _StatusDot({required this.color});

  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 8,
      height: 8,
      decoration: BoxDecoration(color: color, shape: BoxShape.circle),
    );
  }
}
