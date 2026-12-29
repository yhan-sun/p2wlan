part of '../settings_page.dart';

/// Application: close-window behavior and per-user desktop login startup.
class _ApplicationSection extends StatelessWidget {
  const _ApplicationSection({
    required this.state,
    required this.strings,
    this.includeStartup = true,
    this.includeWake = true,
  });

  final _SettingsPageState state;
  final AppStrings strings;
  final bool includeStartup;
  final bool includeWake;

  @override
  Widget build(BuildContext context) {
    final saving = state._saving;
    final releaseUiSupported = state._capabilities.canReleaseUiToLiteTray;
    final closeBehavior = normalizeCloseBehavior(state._closeBehavior);
    final showReleaseUiHelper =
        releaseUiSupported && closeBehavior == 'release-ui';
    final closeBehaviorValue =
        releaseUiSupported || closeBehavior != 'release-ui'
        ? closeBehavior
        : defaultCloseBehavior;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (includeStartup) ...[
          if (state._startupRegistration.isSupported) ...[
            _StartupRegistrationPreference(
              registration: state._startupRegistration,
              strings: strings,
              onBusyChanged: (busy) =>
                  state._setBusySource('startup-registration', busy),
            ),
            if (!_usesDesktopSettings(context))
              const SizedBox(height: AppTokens.space16),
          ],
          if (state._capabilities.canAutoStartPersonalNetwork)
            _PersonalStartupPreference(
              store: state.widget.settingsStore,
              strings: strings,
              onBusyChanged: (busy) =>
                  state._setBusySource('startup-network', busy),
            ),
          if (state._capabilities.canUseSystemTray)
            _PreferenceRow(
              showDivider: false,
              label: strings.closeBehavior,
              subtitle: showReleaseUiHelper
                  ? strings.closeBehaviorReleaseUiHelper
                  : strings.closeBehaviorHelper,
              trailing: AppSelect<String>(
                width: _settingsControlWidth,
                key: const ValueKey('settings-close-behavior-select'),
                menuTitle: strings.closeBehavior,
                value: closeBehaviorValue,
                options: [
                  AppSelectOption(
                    value: 'keep-running',
                    label: strings.closeBehaviorKeepRunning,
                  ),
                  if (releaseUiSupported)
                    AppSelectOption(
                      value: 'release-ui',
                      label: strings.closeBehaviorReleaseUi,
                    ),
                  AppSelectOption(
                    value: 'stop-and-quit',
                    label: strings.closeBehaviorStopAndQuit,
                  ),
                ],
                onChanged: saving
                    ? null
                    : (value) => state._updateState(
                        () => state._closeBehavior = value,
                      ),
              ),
            ),
        ],
        if (includeWake && state._capabilities.canConfigureWakeTarget)
          _WakeTargetPreference(
            store: state.widget.settingsStore,
            strings: strings,
            onBusyChanged: (busy) => state._setBusySource('wake-target', busy),
          ),
      ],
    );
  }
}

class _PersonalStartupPreference extends StatefulWidget {
  const _PersonalStartupPreference({
    required this.store,
    required this.strings,
    this.onBusyChanged,
  });

  final SettingsStore store;
  final AppStrings strings;
  final ValueChanged<bool>? onBusyChanged;

  @override
  State<_PersonalStartupPreference> createState() =>
      _PersonalStartupPreferenceState();
}

class _PersonalStartupPreferenceState
    extends State<_PersonalStartupPreference> {
  bool? _pendingValue;
  bool _saveFailed = false;

  Future<void> _save(bool enabled) async {
    if (_pendingValue != null) return;
    setState(() {
      _pendingValue = enabled;
      _saveFailed = false;
    });
    widget.onBusyChanged?.call(true);
    try {
      await widget.store.updateAutoStartPersonalNetwork(enabled);
    } on Object {
      if (mounted) setState(() => _saveFailed = true);
    } finally {
      if (mounted) setState(() => _pendingValue = null);
      widget.onBusyChanged?.call(false);
    }
  }

  @override
  void dispose() {
    widget.onBusyChanged?.call(false);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.store,
    builder: (context, _) => Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _PreferenceRow(
          label: widget.strings.settingsAutoStartPersonalNetwork,
          subtitle: widget.strings.settingsAutoStartPersonalNetworkHelper,
          inlineControl: true,
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            spacing: AppTokens.space4,
            children: [
              SizedBox.square(
                dimension: AppTokens.iconSm,
                child: _pendingValue == null
                    ? null
                    : Semantics(
                        key: const Key('settings-personal-at-launch-saving'),
                        liveRegion: true,
                        label: widget.strings.settingsSavingChanges,
                        child: ExcludeSemantics(
                          child: MediaQuery.disableAnimationsOf(context)
                              ? Icon(
                                  Icons.more_horiz_rounded,
                                  size: AppTokens.iconSm,
                                  color: P2WlanColors.of(context).progress,
                                )
                              : CircularProgressIndicator(
                                  strokeWidth: 2,
                                  color: P2WlanColors.of(context).progress,
                                ),
                        ),
                      ),
              ),
              Switch(
                key: const ValueKey('settings-personal-at-launch-switch'),
                value:
                    _pendingValue ??
                    widget.store.settings.autoStartPersonalNetwork,
                onChanged: _pendingValue == null ? _save : null,
              ),
            ],
          ),
        ),
        if (_saveFailed)
          _SettingsErrorNotice(
            message: widget.strings.settingsAutoStartPersonalNetworkError,
          ),
      ],
    ),
  );
}

enum _StartupPreferenceFailure { read, update }

class _StartupRegistrationPreference extends StatefulWidget {
  const _StartupRegistrationPreference({
    required this.registration,
    required this.strings,
    this.onBusyChanged,
  });

  final StartupRegistration registration;
  final AppStrings strings;
  final ValueChanged<bool>? onBusyChanged;

  @override
  State<_StartupRegistrationPreference> createState() =>
      _StartupRegistrationPreferenceState();
}

class _StartupRegistrationPreferenceState
    extends State<_StartupRegistrationPreference> {
  var _enabled = false;
  var _loading = true;
  _StartupPreferenceFailure? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    widget.onBusyChanged?.call(true);
    try {
      final enabled = await widget.registration.isEnabled();
      if (!mounted) return;
      setState(() {
        _enabled = enabled;
        _loading = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = _StartupPreferenceFailure.read;
      });
    } finally {
      widget.onBusyChanged?.call(false);
    }
  }

  @override
  void dispose() {
    widget.onBusyChanged?.call(false);
    super.dispose();
  }

  Future<void> _setEnabled(bool enabled) async {
    setState(() {
      _loading = true;
      _error = null;
    });
    widget.onBusyChanged?.call(true);
    try {
      await widget.registration.setEnabled(enabled);
      final confirmed = await widget.registration.isEnabled();
      if (!mounted) return;
      setState(() {
        _enabled = confirmed;
        _loading = false;
        if (confirmed != enabled) {
          _error = _StartupPreferenceFailure.update;
        }
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = _StartupPreferenceFailure.update;
      });
    } finally {
      widget.onBusyChanged?.call(false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = P2WlanColors.of(context);
    final desktop = _usesDesktopSettings(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _PreferenceRow(
          label: _startupLabel(widget.strings),
          subtitle: _startupHelper(widget.strings),
          inlineControl: true,
          trailing: Switch(
            key: const ValueKey('settings-start-at-login-switch'),
            value: _enabled,
            onChanged: _loading ? null : _setEnabled,
            materialTapTargetSize: desktop
                ? MaterialTapTargetSize.shrinkWrap
                : null,
            inactiveThumbColor: desktop && !_loading ? colors.textMuted : null,
            trackOutlineColor: desktop
                ? WidgetStateProperty.resolveWith((states) {
                    if (states.contains(WidgetState.disabled) ||
                        states.contains(WidgetState.selected)) {
                      return null;
                    }
                    return colors.textMuted;
                  })
                : null,
          ),
        ),
        if (_error case final error?) ...[
          const SizedBox(height: 12),
          _SettingsErrorNotice(
            message: switch (error) {
              _StartupPreferenceFailure.read => _startupReadError(
                widget.strings,
              ),
              _StartupPreferenceFailure.update => _startupUpdateError(
                widget.strings,
              ),
            },
          ),
        ],
      ],
    );
  }
}

String _startupLabel(AppStrings strings) => strings.settingsLaunchAtLogin;

String _startupHelper(AppStrings strings) =>
    strings.settingsLaunchAtLoginHelper;

String _startupReadError(AppStrings strings) =>
    strings.settingsLaunchAtLoginReadError;

String _startupUpdateError(AppStrings strings) =>
    strings.settingsLaunchAtLoginUpdateError;

class _WakeTargetPreference extends StatefulWidget {
  const _WakeTargetPreference({
    required this.store,
    required this.strings,
    this.onBusyChanged,
  });

  final SettingsStore store;
  final AppStrings strings;
  final ValueChanged<bool>? onBusyChanged;

  @override
  State<_WakeTargetPreference> createState() => _WakeTargetPreferenceState();
}

class _WakeTargetPreferenceState extends State<_WakeTargetPreference> {
  bool _saving = false;

  @override
  void dispose() {
    widget.onBusyChanged?.call(false);
    super.dispose();
  }

  Future<void> _save(bool value) async {
    setState(() => _saving = true);
    widget.onBusyChanged?.call(true);
    final strings = widget.strings;
    final store = widget.store;
    final owner = accountSessionKey(store.settings);
    try {
      await store.updateWakeAllowRemote(value);
      if (!mounted ||
          !identical(widget.store, store) ||
          accountSessionKey(store.settings) != owner) {
        return;
      }
      showAppNotice(
        context,
        content: Text(strings.settingsSavedRestartRequired),
      );
    } catch (_) {
      if (!mounted ||
          !identical(widget.store, store) ||
          accountSessionKey(store.settings) != owner) {
        return;
      }
      showAppNotice(
        context,
        content: Text(strings.settingsRemoteWakeSaveError),
      );
    } finally {
      if (mounted) setState(() => _saving = false);
      widget.onBusyChanged?.call(false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final strings = widget.strings;
    return ListenableBuilder(
      listenable: widget.store,
      builder: (context, _) => _PreferenceRow(
        label: strings.settingsAllowRemoteWake,
        subtitle: strings.settingsAllowRemoteWakeHelper,
        inlineControl: true,
        trailing: Switch(
          key: const ValueKey('settings-allow-remote-wake'),
          value: wakeAllowRemoteSetting(widget.store.settings) ?? false,
          onChanged: _saving ? null : _save,
        ),
      ),
    );
  }
}
