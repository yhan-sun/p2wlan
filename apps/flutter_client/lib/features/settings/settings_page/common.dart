part of '../settings_page.dart';

const _settingsControlWidth = 248.0;

/// A preference row: label + optional description on the left, value/control on
/// the right, with a hairline divider below. The whole row is the touch target
/// (>= 44px), and a chevron hints that it opens a detail/edit surface.
class _PreferenceRow extends StatelessWidget {
  const _PreferenceRow({
    required this.label,
    this.subtitle,
    this.value,
    this.onTap,
    this.trailing,
    this.showDivider = true,
    this.inlineControl = false,
    this.controlHasLabel = false,
    this.labelTooltip,
  });

  final String label;
  final String? labelTooltip;
  final String? subtitle;
  final String? value;
  final VoidCallback? onTap;
  final Widget? trailing;
  final bool showDivider;
  final bool inlineControl;
  final bool controlHasLabel;

  @override
  Widget build(BuildContext context) {
    final colors = P2WlanColors.of(context);
    final desktop = _usesDesktopSettings(context);
    final compactWidth =
        MediaQuery.sizeOf(context).width < 520 ||
        MediaQuery.textScalerOf(context).scale(14) >= 18;
    final rowInset = desktop && !compactWidth ? 10.0 : (desktop ? 0.0 : 4.0);
    final titleStyle = TextStyle(
      fontSize: 14,
      height: 1.35,
      fontWeight: FontWeight.w500,
      color: colors.textPrimary,
    );
    final descriptionStyle = TextStyle(
      fontSize: 13,
      height: 1.4,
      color: colors.textSecondary,
    );
    final hasTrailing = trailing != null;
    final labelText = Text(label, style: titleStyle);
    final labelContent = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        ExcludeSemantics(
          excluding: controlHasLabel,
          child: Semantics(
            container: true,
            hint: labelTooltip,
            child: labelTooltip == null
                ? labelText
                : Tooltip(
                    message: labelTooltip!,
                    waitDuration: const Duration(milliseconds: 400),
                    child: labelText,
                  ),
          ),
        ),
        if (subtitle != null && subtitle!.isNotEmpty) ...[
          const SizedBox(height: 2),
          Semantics(
            container: true,
            child: Text(subtitle!, style: descriptionStyle),
          ),
        ],
      ],
    );
    final Widget trailingContent;
    if (hasTrailing) {
      trailingContent = trailing!;
    } else {
      trailingContent = Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Flexible(
            child: Text(
              value ?? '',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              textAlign: TextAlign.end,
              style: TextStyle(
                fontSize: 13,
                color: colors.textSecondary,
                fontFeatures: AppTokens.tabularFontFeatures,
              ),
            ),
          ),
          if (onTap != null) ...[
            const SizedBox(width: 4),
            Icon(
              Icons.chevron_right_rounded,
              size: 18,
              color: colors.textMuted,
            ),
          ],
        ],
      );
    }
    final content = Semantics(
      button: onTap != null,
      child: _SettingsTapSurface(
        onTap: onTap,
        outlineOnHover: false,
        radius: 8,
        child: Container(
          constraints: BoxConstraints(minHeight: desktop ? 48 : 56),
          padding: EdgeInsets.symmetric(
            horizontal: rowInset,
            vertical: desktop ? 4 : 8,
          ),
          child: LayoutBuilder(
            builder: (context, constraints) {
              final largeText = MediaQuery.textScalerOf(context).scale(14) > 18;
              if (inlineControl) {
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    MergeSemantics(
                      child: Row(
                        children: [
                          Expanded(
                            child: ExcludeSemantics(
                              excluding: controlHasLabel,
                              child: Semantics(
                                container: true,
                                child: Text(label, style: titleStyle),
                              ),
                            ),
                          ),
                          const SizedBox(width: 12),
                          trailingContent,
                        ],
                      ),
                    ),
                    if (subtitle != null && subtitle!.isNotEmpty) ...[
                      const SizedBox(height: 2),
                      Text(subtitle!, style: descriptionStyle),
                    ],
                  ],
                );
              }
              final stack =
                  trailing != null && (constraints.maxWidth < 360 || largeText);
              if (stack) {
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    labelContent,
                    const SizedBox(height: 8),
                    Align(
                      alignment: AlignmentDirectional.centerStart,
                      child: trailingContent,
                    ),
                  ],
                );
              }
              return Row(
                children: [
                  Expanded(child: labelContent),
                  const SizedBox(width: 12),
                  if (hasTrailing)
                    ConstrainedBox(
                      constraints: const BoxConstraints(
                        maxWidth: _settingsControlWidth,
                      ),
                      child: trailingContent,
                    )
                  else
                    Flexible(
                      child: Align(
                        alignment: Alignment.centerRight,
                        child: trailingContent,
                      ),
                    ),
                ],
              );
            },
          ),
        ),
      ),
    );
    // `showDivider` is retained for callers; the first design has no row
    // dividers and communicates grouping with spacing and section headings.
    return content;
  }
}

/// Settings inputs read as inline values at rest; a soft rounded fill fades in
/// only on hover/focus (130 ms, reversible), and focus adds the teal ring.
class _SettingsFieldFrame extends StatefulWidget {
  const _SettingsFieldFrame({required this.child});
  final Widget child;
  @override
  State<_SettingsFieldFrame> createState() => _SettingsFieldFrameState();
}

class _SettingsFieldFrameState extends State<_SettingsFieldFrame>
    with SingleTickerProviderStateMixin {
  late final AnimationController _highlight = AnimationController(
    vsync: this,
    duration: _dHoverFadeDuration,
  );
  var _hovered = false;
  var _focused = false;

  void _animate() {
    final target = _hovered || _focused ? 1.0 : 0.0;
    if (MediaQuery.disableAnimationsOf(context)) {
      _highlight.value = target;
      return;
    }
    _highlight.animateTo(
      target,
      duration: _dHoverFadeDuration,
      curve: Curves.easeOutCubic,
    );
  }

  @override
  void dispose() {
    _highlight.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = P2WlanColors.of(context);
    final radius = BorderRadius.circular(8);
    final focusColor = Theme.of(context).colorScheme.primary;
    return Focus(
      canRequestFocus: false,
      skipTraversal: true,
      onFocusChange: (value) {
        if (_focused == value) return;
        setState(() => _focused = value);
        _animate();
      },
      child: MouseRegion(
        onEnter: (_) {
          _hovered = true;
          _animate();
        },
        onExit: (_) {
          _hovered = false;
          _animate();
        },
        child: AnimatedBuilder(
          animation: _highlight,
          builder: (context, child) => DecoratedBox(
            decoration: BoxDecoration(
              color: Color.lerp(
                Colors.transparent,
                colors.surfaceMuted.withValues(alpha: 0.7),
                _highlight.value,
              ),
              borderRadius: radius,
              border: Border.all(
                color: _focused ? focusColor : Colors.transparent,
                width: 1.5,
              ),
            ),
            child: child,
          ),
          child: widget.child,
        ),
      ),
    );
  }
}

class _SettingsSurface extends StatelessWidget {
  const _SettingsSurface({
    required this.child,
    this.padding = const EdgeInsets.all(AppTokens.space6),
  });

  final Widget child;
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) => Padding(padding: padding, child: child);
}

/// A fixed, in-content route back to the settings overview. The category
/// and its description share an edge so the depth remains clear when scrolling.
class _DetailHeader extends StatelessWidget {
  const _DetailHeader({
    required this.title,
    this.onBack,
    this.backFocus,
    this.trailing,
  });

  final String title;
  final VoidCallback? onBack;
  final FocusNode? backFocus;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final strings = AppStringsScope.of(context);
    final desktop = _usesDesktopSettings(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (onBack != null || trailing != null) ...[
          Row(
            children: [
              Expanded(
                child: Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: onBack == null
                      ? null
                      : TextButton.icon(
                          key: const Key('settings-category-back'),
                          focusNode: backFocus,
                          onPressed: onBack,
                          icon: const BackButtonIcon(),
                          label: Text(strings.backToSettingsOverview),
                          style: TextButton.styleFrom(
                            padding: const EdgeInsetsDirectional.fromSTEB(
                              0,
                              4,
                              8,
                              4,
                            ),
                            minimumSize: const Size(
                              0,
                              AppTokens.desktopControlHeight,
                            ),
                            alignment: AlignmentDirectional.centerStart,
                          ),
                        ),
                ),
              ),
              if (trailing != null) ...[
                const SizedBox(width: AppTokens.space8),
                trailing!,
              ],
            ],
          ),
          const SizedBox(height: AppTokens.space6),
        ],
        Semantics(
          header: true,
          child: Text(
            title,
            style: desktop
                ? theme.textTheme.titleLarge
                : theme.textTheme.titleMedium,
          ),
        ),
      ],
    );
  }
}

/// Groups related preferences under a quiet heading on the open page.
class _SettingsGroup extends StatelessWidget {
  const _SettingsGroup({
    required this.title,
    required this.children,
    this.subtitle,
    this.headingStatus,
    this.headingAction,
    this.titleTooltip,
  });
  final String title;
  final String? titleTooltip;
  final String? subtitle;
  final String? headingStatus;
  final Widget? headingAction;
  final List<Widget> children;
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final desktop = _usesDesktopSettings(context);
    final compactWidth =
        MediaQuery.sizeOf(context).width < 520 ||
        MediaQuery.textScalerOf(context).scale(14) >= 18;
    final colors = P2WlanColors.of(context);
    final titleStyle = TextStyle(
      fontSize: desktop ? 17 : 16,
      height: 1.25,
      fontWeight: FontWeight.w600,
      letterSpacing: -0.35,
      color: colors.textPrimary,
    );
    final titleText = Text(title, style: titleStyle);
    final titleWidget = titleTooltip == null
        ? titleText
        : Tooltip(
            message: titleTooltip!,
            waitDuration: const Duration(milliseconds: 400),
            child: titleText,
          );
    final heading = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (headingStatus case final message?)
          Row(
            children: [
              Expanded(child: Semantics(header: true, child: titleWidget)),
              const SizedBox(width: 8),
              Flexible(
                child: Semantics(
                  container: true,
                  liveRegion: true,
                  child: Text(
                    message,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.labelMedium?.copyWith(
                      color: theme.colorScheme.primary,
                    ),
                  ),
                ),
              ),
            ],
          )
        else
          Row(
            children: [
              Expanded(child: Semantics(header: true, child: titleWidget)),
              ?headingAction,
            ],
          ),
        if (subtitle != null) ...[
          const SizedBox(height: 4),
          Text(
            subtitle!,
            style: TextStyle(
              fontSize: 13,
              height: 1.4,
              color: colors.textSecondary,
            ),
          ),
        ],
      ],
    );
    return Padding(
      padding: EdgeInsets.only(top: desktop ? 16 : 14, bottom: desktop ? 2 : 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: EdgeInsets.fromLTRB(
              desktop && !compactWidth ? 10 : 0,
              0,
              0,
              desktop ? 4 : 6,
            ),
            child: heading,
          ),
          ...children,
        ],
      ),
    );
  }
}

class _SettingsValue extends StatelessWidget {
  const _SettingsValue({
    required this.label,
    required this.value,
    this.pathButton = false,
  });
  final String label;
  final String value;
  final bool pathButton;

  Future<void> _copy(BuildContext context) async {
    final strings = AppStringsScope.of(context);
    final scope = AppNoticeScope.ownerOf(context);
    await Clipboard.setData(ClipboardData(text: value));
    if (context.mounted) {
      showAppNotice(context, scope: scope, content: Text(strings.copied));
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = P2WlanColors.of(context);
    final strings = AppStringsScope.of(context);
    if (pathButton) {
      return _PreferenceRow(
        label: label,
        labelTooltip: value,
        showDivider: false,
        trailing: Tooltip(
          message: value,
          excludeFromSemantics: true,
          child: OutlinedButton(
            onPressed: () => _copy(context),
            style: OutlinedButton.styleFrom(
              minimumSize: const Size(0, 33),
              padding: const EdgeInsets.symmetric(horizontal: 14),
              backgroundColor: colors.surfaceMuted,
              foregroundColor: colors.textPrimary,
              side: BorderSide.none,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(9),
              ),
            ),
            child: Text(strings.settingsCopyPathLabel),
          ),
        ),
      );
    }
    return _PreferenceRow(
      label: label,
      showDivider: false,
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Flexible(
            child: SelectableText(
              value,
              key: PageStorageKey('settings-value-$label-$value'),
              maxLines: 1,
              textAlign: TextAlign.end,
              style: TextStyle(
                fontSize: 13,
                color: colors.textSecondary,
                fontFeatures: AppTokens.tabularFontFeatures,
              ),
            ),
          ),
          const SizedBox(width: 4),
          Tooltip(
            message: strings.copyLabeled(label),
            excludeFromSemantics: true,
            child: Semantics(
              label: strings.copyLabeled(label),
              button: true,
              child: IconButton(
                onPressed: () => _copy(context),
                constraints: const BoxConstraints.tightFor(
                  width: 32,
                  height: 32,
                ),
                padding: EdgeInsets.zero,
                icon: const Icon(Icons.copy_outlined, size: 16),
                color: colors.textMuted,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Settings text inputs follow the open-page hierarchy: a soft rounded
/// control on the right, label and helper on the left for desktop.
class _SettingsField extends StatelessWidget {
  const _SettingsField({
    required this.controller,
    required this.label,
    this.helper,
    this.hintText,
    this.keyboardType,
    this.obscureText = false,
    this.errorText,
    this.onSubmitted,
    this.textInputAction,
    this.focusNode,
    this.onChanged,
    this.asPreference = false,
  });

  final TextEditingController controller;
  final String label;
  final String? helper;
  final String? hintText;
  final TextInputType? keyboardType;
  final bool obscureText;
  final String? errorText;
  final ValueChanged<String>? onSubmitted;
  final TextInputAction? textInputAction;
  final FocusNode? focusNode;
  final ValueChanged<String>? onChanged;
  final bool asPreference;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = P2WlanColors.of(context);
    final desktop = _usesDesktopSettings(context);
    final keepVisibleLabelInSemantics = theme.platform == TargetPlatform.macOS;
    final field = TextField(
      key: ValueKey('settings-field-$label'),
      controller: controller,
      focusNode: focusNode,
      onChanged: onChanged,
      keyboardType: keyboardType,
      textInputAction: textInputAction,
      obscureText: obscureText,
      autocorrect: false,
      enableSuggestions: false,
      smartDashesType: SmartDashesType.disabled,
      smartQuotesType: SmartQuotesType.disabled,
      onSubmitted: onSubmitted,
      onTapOutside: (_) => FocusManager.instance.primaryFocus?.unfocus(),
      style: TextStyle(fontSize: desktop ? 13 : 14, color: colors.textPrimary),
      textAlign: TextAlign.start,
      decoration: InputDecoration(
        labelText: desktop ? null : label,
        floatingLabelBehavior: FloatingLabelBehavior.always,
        floatingLabelStyle: const TextStyle(
          fontSize: 16,
          fontWeight: FontWeight.w600,
        ),
        filled: false,
        fillColor: null,
        isDense: desktop,
        constraints: desktop
            ? const BoxConstraints(minHeight: 33)
            : const BoxConstraints(minHeight: 48),
        contentPadding: desktop
            ? const EdgeInsets.symmetric(horizontal: 13, vertical: 8)
            : null,
        border: desktop ? InputBorder.none : null,
        enabledBorder: desktop ? InputBorder.none : null,
        focusedBorder: desktop ? InputBorder.none : null,
        hintText: hintText,
        hintStyle: desktop
            ? TextStyle(fontSize: 13, color: colors.textMuted)
            : null,
        helper: desktop
            ? null
            : helper == null
            ? null
            : Text(
                helper!,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: colors.textSecondary,
                ),
              ),
        errorText: errorText,
        errorMaxLines: 3,
        errorStyle: TextStyle(fontSize: 12, color: colors.dangerText),
      ),
    );
    final inputField = desktop ? _SettingsFieldFrame(child: field) : field;
    final labeledField = Semantics(
      container: true,
      label: label,
      hint: helper,
      child: inputField,
    );
    final trailingOrInline = desktop
        ? _PreferenceRow(
            label: label,
            labelTooltip: asPreference ? null : helper,
            subtitle: asPreference ? helper : null,
            controlHasLabel: !keepVisibleLabelInSemantics,
            trailing: SizedBox(
              width: _settingsControlWidth,
              child: labeledField,
            ),
            showDivider: false,
          )
        : field;
    if (desktop) return trailingOrInline;
    return Align(
      alignment: AlignmentDirectional.centerStart,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 640),
        child: trailingOrInline,
      ),
    );
  }
}

/// The "unsaved changes" bar. Appears only while a category has edits that are
/// not yet persisted, and disappears once saving succeeds (dirty is recomputed
/// against the store).
class _SaveBar extends StatelessWidget {
  const _SaveBar({
    required this.busy,
    required this.onSave,
    required this.onUndo,
    this.restartRequired = false,
  });

  final bool busy;
  final VoidCallback onSave;
  final VoidCallback onUndo;
  final bool restartRequired;

  @override
  Widget build(BuildContext context) {
    final strings = AppStringsScope.of(context);
    final theme = Theme.of(context);
    return Container(
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(AppTokens.radiusMd),
        border: Border.all(color: theme.colorScheme.outlineVariant),
      ),
      padding: const EdgeInsets.symmetric(
        horizontal: AppTokens.space12,
        vertical: AppTokens.space10,
      ),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final label = Semantics(
            liveRegion: true,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  busy ? strings.settingsSavingChanges : strings.unsavedChanges,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: theme.colorScheme.onSurface,
                  ),
                ),
                if (restartRequired) ...[
                  const SizedBox(height: 2),
                  Text(
                    strings.settingsReconnectImpact,
                    style: TextStyle(
                      fontSize: 12,
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ],
            ),
          );
          final save = FilledButton.icon(
            key: const Key('settings-save-button'),
            onPressed: busy ? null : onSave,
            icon: busy
                ? const SizedBox.square(
                    dimension: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.save_outlined, size: 16),
            label: IndexedStack(
              index: busy ? 1 : 0,
              alignment: Alignment.center,
              children: [
                Text(strings.saveChanges),
                Text(strings.settingsSavingEllipsis),
              ],
            ),
          );
          final undo = TextButton(
            key: const Key('settings-undo-button'),
            onPressed: busy ? null : onUndo,
            child: Text(strings.settingsUndo),
          );
          final largeText = MediaQuery.textScalerOf(context).scale(14) > 18;
          if (largeText &&
              _usesDesktopSettings(context) &&
              constraints.maxWidth >= 400) {
            // Preserve space for the form at large text sizes. The buttons
            // can still wrap if a translated label needs a wider target.
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                label,
                const SizedBox(height: AppTokens.space8),
                Wrap(
                  alignment: WrapAlignment.end,
                  spacing: AppTokens.space8,
                  runSpacing: AppTokens.space4,
                  children: [undo, save],
                ),
              ],
            );
          }
          if (constraints.maxWidth < 400 || largeText) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                label,
                const SizedBox(height: 12),
                save,
                const SizedBox(height: 4),
                Align(alignment: Alignment.centerRight, child: undo),
              ],
            );
          }
          final actions = Wrap(
            alignment: WrapAlignment.end,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: AppTokens.space8,
            runSpacing: AppTokens.space4,
            children: [undo, save],
          );
          if (constraints.maxWidth <
              (_usesDesktopSettings(context) ? 560 : 620)) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                label,
                const SizedBox(height: AppTokens.space10),
                actions,
              ],
            );
          }
          return Row(
            children: [
              Expanded(child: label),
              const SizedBox(width: AppTokens.space14),
              Flexible(flex: 2, child: actions),
            ],
          );
        },
      ),
    );
  }
}

/// Restrained error surface shown near the top of a category detail when a
/// save fails validation. Not a giant red banner.
class _SettingsErrorNotice extends StatelessWidget {
  const _SettingsErrorNotice({super.key, required this.message});

  final String message;

  @override
  Widget build(BuildContext context) {
    final c = P2WlanColors.of(context);
    return Semantics(
      liveRegion: true,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: c.dangerSurface,
          borderRadius: BorderRadius.circular(AppTokens.radiusMd),
          border: Border.all(color: c.dangerBorder),
        ),
        child: Padding(
          padding: const EdgeInsets.all(AppTokens.space12),
          child: Text(
            message,
            style: TextStyle(color: c.dangerText, fontSize: 13, height: 1.35),
          ),
        ),
      ),
    );
  }
}

/// Pending-restart notice. Kept lightweight; a restart button is offered only
/// when the local daemon can actually be controlled.
class _PendingRestartNotice extends StatelessWidget {
  const _PendingRestartNotice({
    required this.busy,
    required this.onRestart,
    required this.canRestart,
  });

  final bool busy;
  final bool canRestart;
  final Future<void> Function() onRestart;

  @override
  Widget build(BuildContext context) {
    final strings = AppStringsScope.of(context);
    final colors = P2WlanColors.of(context);
    final message = Semantics(
      liveRegion: true,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            strings.restartRequired,
            style: TextStyle(
              color: colors.warningText,
              fontSize: 13,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 3),
          Text(
            canRestart
                ? strings.settingsReconnectInterruptsBriefly
                : strings.restartWillApplyLater,
            style: TextStyle(
              color: colors.warningText,
              fontSize: 12,
              height: 1.35,
            ),
          ),
        ],
      ),
    );
    return Container(
      decoration: BoxDecoration(
        color: colors.warningSurface,
        borderRadius: BorderRadius.circular(AppTokens.radiusMd),
      ),
      padding: const EdgeInsets.all(AppTokens.space12),
      child: LayoutBuilder(
        builder: (context, constraints) {
          if (!canRestart) return message;
          final action = TextButton.icon(
            onPressed: busy ? null : onRestart,
            icon: busy
                ? const SizedBox.square(
                    dimension: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.restart_alt_rounded, size: 17),
            label: Text(strings.restartNow),
          );
          if (constraints.maxWidth < 420 ||
              MediaQuery.textScalerOf(context).scale(14) > 18) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                message,
                const SizedBox(height: AppTokens.space10),
                action,
              ],
            );
          }
          return Row(
            children: [
              Expanded(child: message),
              const SizedBox(width: AppTokens.space14),
              action,
            ],
          );
        },
      ),
    );
  }
}
