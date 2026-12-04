part of '../settings_page.dart';

/// Compact two-line entry rows keep every category visible on a phone.
class _SettingsRoot extends StatelessWidget {
  const _SettingsRoot({
    required this.categories,
    required this.summaryFor,
    required this.statusFor,
    required this.hasDraft,
    required this.onSelect,
    required this.version,
  });

  final List<SettingsCategory> categories;
  final String Function(SettingsCategory category) summaryFor;
  final String? Function(SettingsCategory category) statusFor;
  final bool Function(SettingsCategory category) hasDraft;
  final ValueChanged<SettingsCategory> onSelect;
  final String version;

  @override
  Widget build(BuildContext context) {
    final desktop = _usesDesktopSettings(context);
    final rows = Column(
      children: [
        for (var index = 0; index < categories.length; index++) ...[
          if (index > 0)
            Divider(
              height: 1,
              indent: desktop ? 0 : 52,
              endIndent: desktop ? 0 : 16,
              color: P2WlanColors.of(context).divider,
            ),
          _SettingsCategoryCard(
            category: categories[index],
            summary: summaryFor(categories[index]),
            status: desktop ? statusFor(categories[index]) : null,
            hasDraft: desktop && hasDraft(categories[index]),
            onTap: () => onSelect(categories[index]),
          ),
        ],
      ],
    );
    return ListView(
      padding: const EdgeInsets.symmetric(vertical: AppTokens.space4),
      children: [
        if (desktop)
          DesktopCard(key: const Key('desktop-settings-overview'), child: rows)
        else
          _SettingsSurface(padding: EdgeInsets.zero, child: rows),
        if (desktop) ...[
          const SizedBox(height: AppTokens.space16),
          _SettingsOverviewFooter(version: version),
        ],
      ],
    );
  }
}

class _SettingsCategoryCard extends StatelessWidget {
  const _SettingsCategoryCard({
    required this.category,
    required this.summary,
    required this.status,
    required this.hasDraft,
    required this.onTap,
  });
  final SettingsCategory category;
  final String summary;
  final String? status;
  final bool hasDraft;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final strings = AppStringsScope.of(context);
    final theme = Theme.of(context);
    final largeText = MediaQuery.textScalerOf(context).scale(14) > 18;
    final desktop = _usesDesktopSettings(context);
    final colors = P2WlanColors.of(context);
    final statusLabel = hasDraft ? strings.unsavedChanges : status;
    final badge = statusLabel == null
        ? null
        : DecoratedBox(
            decoration: BoxDecoration(
              color: hasDraft ? colors.warningSurface : colors.surfaceMuted,
              borderRadius: BorderRadius.circular(AppTokens.radiusSm),
            ),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
              child: Text(
                statusLabel,
                style: theme.textTheme.labelSmall?.copyWith(
                  color: hasDraft ? colors.warningText : colors.textSecondary,
                ),
              ),
            ),
          );
    return Semantics(
      container: true,
      button: true,
      onTap: onTap,
      child: _SettingsTapSurface(
        interactionKey: ValueKey('settings-category-card-${category.name}'),
        onTap: onTap,
        overviewRow: desktop,
        radius: desktop ? 0 : AppTokens.radiusLg,
        child: LayoutBuilder(
          builder: (context, constraints) {
            final inlineBadge =
                badge != null && constraints.maxWidth >= 520 && !largeText;
            return ConstrainedBox(
              constraints: BoxConstraints(minHeight: desktop ? 64 : 76),
              child: Padding(
                padding: EdgeInsets.symmetric(
                  horizontal: desktop ? AppTokens.space16 : AppTokens.space12,
                  vertical: desktop ? AppTokens.space10 : AppTokens.space14,
                ),
                child: Row(
                  spacing: AppTokens.space12,
                  children: [
                    if (desktop)
                      _SettingsOverviewIcon(category)
                    else
                      _SettingsCategoryIcon(category),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        spacing: AppTokens.space4,
                        children: [
                          Text(
                            category.label(strings),
                            style: theme.textTheme.titleMedium,
                          ),
                          Text(
                            summary,
                            maxLines: desktop
                                ? null
                                : largeText
                                ? 2
                                : 1,
                            overflow: desktop ? null : TextOverflow.ellipsis,
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: theme.colorScheme.onSurfaceVariant,
                            ),
                          ),
                          if (badge != null && !inlineBadge) badge,
                        ],
                      ),
                    ),
                    if (inlineBadge)
                      ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 164),
                        child: badge,
                      ),
                    if (desktop)
                      DesktopIcon(
                        'chevron-right',
                        size: 15,
                        color: colors.textMuted,
                      )
                    else
                      Icon(
                        Icons.chevron_right_rounded,
                        size: 20,
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                  ],
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}

class _SettingsOverviewIcon extends StatelessWidget {
  const _SettingsOverviewIcon(this.category);

  final SettingsCategory category;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = P2WlanColors.of(context);
    final dark = theme.brightness == Brightness.dark;
    final (name, background, foreground) = switch (category) {
      SettingsCategory.general => (
        'sliders',
        colors.selectedSurface,
        theme.colorScheme.primary,
      ),
      SettingsCategory.accountNetwork => (
        'shield',
        dark ? colors.surfaceMuted : const Color(0xFFEAF2F7),
        dark ? colors.probing : const Color(0xFF35688B),
      ),
      SettingsCategory.advancedNetwork => (
        'network',
        colors.warningSurface,
        colors.relay,
      ),
      SettingsCategory.developer => (
        'activity',
        dark ? colors.surfaceMuted : AppTokens.colorDesktopHover,
        colors.textMuted,
      ),
    };
    return DecoratedBox(
      decoration: BoxDecoration(
        color: background,
        borderRadius: BorderRadius.circular(AppTokens.radiusMd),
      ),
      child: SizedBox.square(
        dimension: 36,
        child: Center(child: DesktopIcon(name, size: 17, color: foreground)),
      ),
    );
  }
}

class _SettingsOverviewFooter extends StatelessWidget {
  const _SettingsOverviewFooter({required this.version});

  final String version;

  @override
  Widget build(BuildContext context) {
    final strings = AppStringsScope.of(context);
    final theme = Theme.of(context);
    final colors = P2WlanColors.of(context);
    final mac = theme.platform == TargetPlatform.macOS;
    final style = theme.textTheme.bodySmall?.copyWith(color: colors.textMuted);

    Widget keycap(String text) => DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(5),
        border: Border.all(color: DesktopCard.borderOf(context)),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
        child: Text(text, style: style),
      ),
    );

    return Padding(
      key: const Key('desktop-settings-shortcuts'),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 2),
      child: Wrap(
        alignment: WrapAlignment.spaceBetween,
        runSpacing: AppTokens.space8,
        spacing: AppTokens.space16,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Wrap(
            spacing: AppTokens.space8,
            runSpacing: AppTokens.space6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              const DesktopIcon('keyboard', size: 17),
              keycap(mac ? '⌘ 1–4' : 'Ctrl+1–4'),
              Text(strings.settingsSwitchPages, style: style),
              keycap(mac ? '⌘ R' : 'Ctrl+R'),
              Text(strings.refresh, style: style),
            ],
          ),
          Text(
            '$p2wlanAppName  $version',
            style: style?.copyWith(fontFeatures: AppTokens.tabularFontFeatures),
          ),
        ],
      ),
    );
  }
}

String _desktopSettingsDescription(
  SettingsCategory category,
  AppStrings strings,
) => switch (category) {
  SettingsCategory.general => strings.settingsNavSubtitleGeneral,
  SettingsCategory.accountNetwork => strings.settingsNavSubtitleAccount,
  SettingsCategory.advancedNetwork => strings.settingsNavSubtitleAdvanced,
  SettingsCategory.developer => strings.settingsNavSubtitleDeveloper,
};

class _SettingsCategoryIcon extends StatelessWidget {
  const _SettingsCategoryIcon(this.category);
  final SettingsCategory category;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Icon(
      category.icon,
      size: 21,
      color: theme.colorScheme.onSurfaceVariant,
    );
  }
}

/// Desktop sidebar navigation for the Settings section. Deliberately weaker
/// than the global product sidebar: no logo, no footer, no big icons, a narrow
/// width, and a subtle selected surface.
class _SettingsCategoryRail extends StatelessWidget {
  const _SettingsCategoryRail({
    required this.categories,
    required this.selected,
    required this.hasDraft,
    required this.onSelect,
  });

  final List<SettingsCategory> categories;
  final SettingsCategory selected;
  final bool Function(SettingsCategory) hasDraft;
  final ValueChanged<SettingsCategory> onSelect;

  @override
  Widget build(BuildContext context) {
    final strings = AppStringsScope.of(context);
    return SizedBox(
      key: const Key('settings-category-rail'),
      width: 180,
      child: ListView(
        padding: const EdgeInsetsDirectional.only(end: AppTokens.space12),
        children: [
          for (final category in categories)
            _CategoryRailItem(
              label: category.label(strings),
              icon: category.icon,
              selected: category == selected,
              dirty: hasDraft(category),
              onTap: () => onSelect(category),
            ),
        ],
      ),
    );
  }
}

class _CategoryRailItem extends StatelessWidget {
  const _CategoryRailItem({
    required this.label,
    required this.icon,
    required this.selected,
    required this.dirty,
    required this.onTap,
  });

  final String label;
  final IconData icon;
  final bool selected;
  final bool dirty;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = P2WlanColors.of(context);
    final foreground = selected
        ? theme.colorScheme.primary
        : colors.textSecondary;
    return Padding(
      padding: const EdgeInsets.only(bottom: AppTokens.space4),
      child: Semantics(
        container: true,
        selected: selected,
        button: true,
        onTap: onTap,
        child: _SettingsTapSurface(
          onTap: onTap,
          selected: selected,
          radius: AppTokens.radiusSm,
          child: Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: AppTokens.space8,
              vertical: AppTokens.space8,
            ),
            child: Row(
              children: [
                Icon(icon, size: AppTokens.iconSm, color: foreground),
                const SizedBox(width: AppTokens.space8),
                Expanded(
                  child: Text(
                    label,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                      color: foreground,
                    ),
                  ),
                ),
                if (dirty) ...[
                  const SizedBox(width: AppTokens.space6),
                  Tooltip(
                    message: AppStringsScope.of(context).unsavedChanges,
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        color: colors.warningText,
                        shape: BoxShape.circle,
                      ),
                      child: const SizedBox.square(dimension: 6),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// A single category's detail: title, optional restart notice / error, the
/// category content, then the dirty save bar. Scrollable.
class _CategoryDetailView extends StatelessWidget {
  const _CategoryDetailView({
    required this.category,
    required this.state,
    required this.strings,
    required this.credentialState,
    this.onBack,
    this.headerAction,
    this.showHeader = true,
  });

  final SettingsCategory category;
  final _SettingsPageState state;
  final AppStrings strings;
  final String credentialState;
  final VoidCallback? onBack;
  final Widget? headerAction;
  final bool showHeader;

  @override
  Widget build(BuildContext context) {
    final statusSensitive =
        category == SettingsCategory.advancedNetwork ||
        category == SettingsCategory.developer ||
        state.widget.statusStore.primaryConfigurationPending;
    if (!statusSensitive) return _buildDetail(context);
    return AnimatedBuilder(
      animation: state._statusViewNotifier,
      builder: (context, _) => _buildDetail(context),
    );
  }

  Widget _buildDetail(BuildContext context) {
    final desktop = _usesDesktopSettings(context);
    // Flutter adds a desktop scrollbar inside the viewport's trailing edge.
    final endInset = desktop ? AppTokens.space16 : AppTokens.space2;
    final dirty =
        state._categoryDirty(category) || state._savingCategory == category;
    final content = _categoryContent(category, state, strings, credentialState);
    final subtitle = _categorySubtitle(category, strings);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (showHeader)
          Padding(
            padding: EdgeInsetsDirectional.fromSTEB(
              AppTokens.space2,
              AppTokens.space2,
              endInset,
              AppTokens.space8,
            ),
            child: _DetailHeader(
              title: category.label(strings),
              onBack: onBack,
              trailing: headerAction,
            ),
          ),
        Expanded(
          child: ListView(
            key: PageStorageKey('settings-${category.name}'),
            keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
            padding: EdgeInsetsDirectional.fromSTEB(
              AppTokens.space2,
              AppTokens.space2,
              endInset,
              desktop ? AppTokens.space4 : AppTokens.space16,
            ),
            children: [
              // Keep Back reachable while long descriptions and forms scroll,
              // including short windows with accessibility text scaling.
              if (showHeader && subtitle != null && subtitle.isNotEmpty)
                Padding(
                  padding: EdgeInsetsDirectional.only(
                    start: onBack == null
                        ? 0
                        : _DetailHeader.leadingExtent(desktop: desktop),
                    bottom: AppTokens.space12,
                  ),
                  child: Text(
                    subtitle,
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                    ),
                  ),
                ),
              if (state._formErrorCategory == category &&
                  state._formError != null) ...[
                _SettingsErrorNotice(message: state._formError!),
                const SizedBox(height: AppTokens.space12),
              ],
              if (state._currentRestartPhase !=
                      LocalConnectionRestartPhase.idle &&
                  !(state._currentRestartPhase ==
                          LocalConnectionRestartPhase.complete &&
                      state
                          .widget
                          .statusStore
                          .primaryConfigurationPending)) ...[
                LocalConnectionRestartFeedback(
                  phase: state._currentRestartPhase,
                  serviceReachable: state.widget.statusStore.healthReachable,
                  configurationPending:
                      state.widget.statusStore.primaryConfigurationPending,
                  busy: state._saving || state.widget.statusStore.daemonBusy,
                  onRetry: state._restartDaemonToApply,
                  onDismiss: () => state._updateState(
                    () =>
                        state._restartPhase = LocalConnectionRestartPhase.idle,
                  ),
                ),
                const SizedBox(height: AppTokens.space12),
              ],
              if (state.widget.statusStore.primaryConfigurationPending &&
                  (state._currentRestartPhase ==
                          LocalConnectionRestartPhase.idle ||
                      state._currentRestartPhase ==
                          LocalConnectionRestartPhase.complete)) ...[
                _PendingRestartNotice(
                  busy: state._saving || state.widget.statusStore.daemonBusy,
                  canRestart: state._capabilities.canControlLocalDaemon,
                  onRestart: state._restartDaemonToApply,
                ),
                const SizedBox(height: AppTokens.space12),
              ],
              ExcludeFocus(
                excluding: state._saving,
                child: AbsorbPointer(absorbing: state._saving, child: content),
              ),
            ],
          ),
        ),
        _SettingsSaveSlot(
          key: const Key('settings-save-slot'),
          child: dirty
              ? Padding(
                  padding: EdgeInsetsDirectional.fromSTEB(
                    AppTokens.space2,
                    AppTokens.space10,
                    endInset,
                    AppTokens.space2,
                  ),
                  child: AnimatedBuilder(
                    animation: state._statusViewNotifier,
                    builder: (context, _) => _SaveBar(
                      busy: state._saving,
                      restartRequired: state._draftNeedsRestart(category),
                      onUndo: () => state._resetCategory(category),
                      onSave: () => state._saveCategory(category),
                    ),
                  ),
                )
              : const SizedBox(width: double.infinity),
        ),
      ],
    );
  }

  String? _categorySubtitle(SettingsCategory category, AppStrings strings) {
    return switch (category) {
      SettingsCategory.accountNetwork => strings.settingsSubtitleAccountNetwork,
      SettingsCategory.advancedNetwork => strings.advancedNetworkSubtitle,
      SettingsCategory.developer => strings.settingsDeveloperHint,
      _ => null,
    };
  }
}

/// A real secondary route for compact mobile settings. It covers the shell's
/// root app bar and bottom navigation, gives Android predictive/system back a
/// native route to pop, and still edits the parent Settings page's controllers
/// so drafts survive returning to the category root.
class _MobileSettingsCategoryPage extends StatelessWidget {
  const _MobileSettingsCategoryPage({
    required this.category,
    required this.state,
  });

  final SettingsCategory category;
  final _SettingsPageState state;

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: Listenable.merge([
        state._detailViewNotifier,
        state.widget.settingsStore,
      ]),
      builder: (context, _) {
        final strings = AppStrings.fromCode(
          state.widget.settingsStore.settings.languageCode,
        );
        final colors = P2WlanColors.of(context);
        return AppStringsScope(
          strings: strings,
          child: Scaffold(
            key: const Key('settings-mobile-category-page'),
            backgroundColor: colors.surfaceMuted,
            appBar: AppBar(
              key: const Key('settings-mobile-category-app-bar'),
              leading: const AppBackButton(
                key: Key('settings-mobile-category-back'),
              ),
              title: Text(category.label(strings)),
              centerTitle: false,
              actions: !kIsWeb && Platform.isWindows
                  ? const [SizedBox(width: WindowsWindowControls.width)]
                  : null,
              elevation: 0,
              scrolledUnderElevation: 0,
              surfaceTintColor: Colors.transparent,
              backgroundColor: colors.surface,
              bottom: PreferredSize(
                preferredSize: const Size.fromHeight(1),
                child: Divider(height: 1, color: colors.divider),
              ),
            ),
            body: SafeArea(
              top: false,
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(
                    maxWidth: settingsPageMaxWidth,
                  ),
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(16, 20, 16, 20),
                    child: _CategoryDetailView(
                      category: category,
                      state: state,
                      strings: strings,
                      credentialState: state._describeCredential(strings),
                      showHeader: false,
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

Widget _categoryContent(
  SettingsCategory category,
  _SettingsPageState state,
  AppStrings strings,
  String credentialState,
) {
  return switch (category) {
    SettingsCategory.general => _GeneralSection(state: state, strings: strings),
    SettingsCategory.accountNetwork => _AccountSection(
      state: state,
      strings: strings,
      credentialState: credentialState,
    ),
    SettingsCategory.advancedNetwork => _AdvancedNetworkSection(
      state: state,
      strings: strings,
    ),
    SettingsCategory.developer => _DeveloperSection(
      state: state,
      strings: strings,
    ),
  };
}

/// The responsive shell: desktop uses category rail + inline detail; medium and
/// compact use a root list. Mobile opens a real full-screen route; medium
/// desktop opens the detail in-place. Drafts stay in the page state and survive
/// either presentation.
class _SettingsShell extends StatelessWidget {
  const _SettingsShell({
    required this.layout,
    required this.categories,
    required this.selected,
    required this.onSelect,
    required this.onBack,
    required this.strings,
    required this.credentialState,
    required this.state,
  });

  final _SettingsLayout layout;
  final List<SettingsCategory> categories;
  final SettingsCategory? selected;
  final ValueChanged<SettingsCategory> onSelect;
  final VoidCallback onBack;
  final AppStrings strings;
  final String credentialState;
  final _SettingsPageState state;

  @override
  Widget build(BuildContext context) {
    final desktop = _usesDesktopSettings(context);
    if (layout == _SettingsLayout.expanded && (!desktop || selected != null)) {
      final current = selected ?? categories.first;
      return Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _SettingsCategoryRail(
            categories: categories,
            selected: current,
            hasDraft: state._categoryHasDraft,
            onSelect: onSelect,
          ),
          VerticalDivider(
            width: 1,
            color: Theme.of(context).colorScheme.outlineVariant,
          ),
          const SizedBox(width: AppTokens.space24),
          Expanded(
            child: AppEntrance(
              identity: current,
              child: _CategoryDetailView(
                category: current,
                state: state,
                strings: strings,
                credentialState: credentialState,
                onBack: desktop ? onBack : null,
                headerAction: desktop ? state.widget.desktopDetailAction : null,
              ),
            ),
          ),
        ],
      );
    }
    final current = selected;
    if (current == null) {
      return AppEntrance(
        identity: 'root',
        child: _SettingsRoot(
          categories: categories,
          summaryFor: (category) => desktop
              ? _desktopSettingsDescription(category, strings)
              : state._categorySummary(category, strings),
          statusFor: (category) =>
              state._desktopCategoryStatus(category, strings),
          hasDraft: state._categoryHasDraft,
          onSelect: onSelect,
          version: state._clientVersionLabel(strings),
        ),
      );
    }
    return LayoutBuilder(
      builder: (context, constraints) {
        final showLabels =
            constraints.maxWidth >= 460 &&
            MediaQuery.textScalerOf(context).scale(14) <= 18;
        return AppEntrance(
          identity: current,
          child: _CategoryDetailView(
            category: current,
            state: state,
            strings: strings,
            credentialState: credentialState,
            onBack: onBack,
            headerAction: desktop
                ? Row(
                    mainAxisSize: MainAxisSize.min,
                    spacing: AppTokens.space6,
                    children: [
                      _SettingsCategoryPicker(
                        categories: categories,
                        selected: current,
                        onSelect: onSelect,
                        hasDraft: state._categoryHasDraft,
                        showLabel: showLabels,
                      ),
                      ?state.widget.desktopDetailAction,
                    ],
                  )
                : null,
          ),
        );
      },
    );
  }
}

/// Compact desktop details keep a direct path to the other categories without
/// taking over the available form width with a permanent second sidebar.
class _SettingsCategoryPicker extends StatefulWidget {
  const _SettingsCategoryPicker({
    required this.categories,
    required this.selected,
    required this.onSelect,
    required this.hasDraft,
    required this.showLabel,
  });

  final List<SettingsCategory> categories;
  final SettingsCategory selected;
  final ValueChanged<SettingsCategory> onSelect;
  final bool Function(SettingsCategory) hasDraft;
  final bool showLabel;

  @override
  State<_SettingsCategoryPicker> createState() =>
      _SettingsCategoryPickerState();
}

class _SettingsCategoryPickerState extends State<_SettingsCategoryPicker> {
  final _focus = FocusNode(debugLabel: 'Settings category switch');
  final _anchor = GlobalKey();
  var _open = false;

  @override
  void dispose() {
    _focus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final strings = AppStringsScope.of(context);
    final theme = Theme.of(context);
    final colors = P2WlanColors.of(context);
    const controlKey = Key('settings-category-picker');
    const controlHeight = 34.0;
    const radius = BorderRadius.all(Radius.circular(8));
    final availableWidth = MediaQuery.sizeOf(context).width - AppTokens.space32;
    final textScale = MediaQuery.textScalerOf(context).scale(14) / 14;
    final menuWidth = (238 + (textScale - 1).clamp(0, 1) * 100)
        .clamp(0.0, availableWidth.clamp(0.0, 338.0))
        .toDouble();
    return MenuAnchor(
      childFocusNode: _focus,
      reservedPadding: const EdgeInsets.all(AppTokens.space8),
      crossAxisUnconstrained: false,
      onOpen: () => setState(() => _open = true),
      onClose: () {
        if (mounted) setState(() => _open = false);
      },
      style: MenuStyle(
        alignment: AlignmentDirectional.bottomEnd,
        backgroundColor: WidgetStatePropertyAll(colors.surfaceElevated),
        surfaceTintColor: const WidgetStatePropertyAll(Colors.transparent),
        elevation: const WidgetStatePropertyAll(3),
        shadowColor: WidgetStatePropertyAll(
          Colors.black.withValues(
            alpha: theme.brightness == Brightness.dark ? .24 : .14,
          ),
        ),
        padding: const WidgetStatePropertyAll(EdgeInsets.all(AppTokens.space4)),
        side: WidgetStatePropertyAll(BorderSide(color: colors.border)),
        shape: const WidgetStatePropertyAll(
          RoundedRectangleBorder(borderRadius: radius),
        ),
        fixedSize: WidgetStatePropertyAll(Size(menuWidth, double.infinity)),
      ),
      menuChildren: [
        for (final category in widget.categories)
          Semantics(
            selected: widget.selected == category,
            child: MenuItemButton(
              key: ValueKey('settings-picker-${category.name}'),
              autofocus: widget.selected == category,
              leadingIcon: Icon(
                widget.selected == category
                    ? Icons.check_rounded
                    : category.icon,
                size: 17,
                color: widget.selected == category
                    ? theme.colorScheme.primary
                    : colors.textMuted,
              ),
              style: MenuItemButton.styleFrom(
                backgroundColor: widget.selected == category
                    ? colors.selectedSurface
                    : null,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(5),
                ),
              ),
              onPressed: () => widget.onSelect(category),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(category.label(strings)),
                  if (widget.hasDraft(category))
                    Text(
                      strings.unsavedChanges,
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: colors.warningText,
                      ),
                    ),
                ],
              ),
            ),
          ),
      ],
      builder: (context, controller, _) {
        void toggle() {
          if (controller.isOpen) {
            controller.close();
            return;
          }
          final renderBox = _anchor.currentContext?.findRenderObject();
          if (renderBox is! RenderBox || !renderBox.hasSize) {
            controller.open();
            return;
          }
          final ltr = Directionality.of(context) == TextDirection.ltr;
          controller.open(
            position: Offset(
              ltr ? renderBox.size.width - menuWidth : 0,
              renderBox.size.height + 5,
            ),
          );
        }

        final chevron = AnimatedRotation(
          turns: _open ? 0.5 : 0,
          duration: AppMotion.feedbackDurationOf(context),
          curve: AppMotion.curve,
          child: const DesktopIcon('chevron-down', size: 13),
        );
        return Tooltip(
          key: _anchor,
          message: strings.settingsSwitchCategory,
          excludeFromSemantics: true,
          waitDuration: const Duration(milliseconds: 400),
          child: Semantics(
            label: strings.settingsSwitchCategory,
            expanded: _open,
            child: widget.showLabel
                ? OutlinedButton(
                    key: controlKey,
                    focusNode: _focus,
                    onPressed: toggle,
                    style: OutlinedButton.styleFrom(
                      minimumSize: const Size(0, controlHeight),
                      padding: const EdgeInsets.symmetric(horizontal: 9),
                      backgroundColor: colors.surfaceElevated,
                      shape: const RoundedRectangleBorder(borderRadius: radius),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      spacing: AppTokens.space6,
                      children: [Text(strings.settingsCategories), chevron],
                    ),
                  )
                : IconButton(
                    key: controlKey,
                    focusNode: _focus,
                    onPressed: toggle,
                    style: IconButton.styleFrom(
                      fixedSize: const Size.square(controlHeight),
                      minimumSize: const Size.square(controlHeight),
                      padding: EdgeInsets.zero,
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      backgroundColor: colors.surfaceElevated,
                      side: BorderSide(color: colors.border),
                      shape: const RoundedRectangleBorder(borderRadius: radius),
                    ),
                    icon: chevron,
                  ),
          ),
        );
      },
    );
  }
}
