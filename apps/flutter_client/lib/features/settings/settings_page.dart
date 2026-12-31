import 'dart:async';
import 'dart:io';

import 'package:p2wlan_flutter_client/shared/widgets/app_notice.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

import '../update/update_prompt.dart';
import 'username_settings.dart';

import '../../app/app_constants.dart';
import '../../app/app_strings.dart';
import '../../app/app_tokens.dart';
import '../../app/p2wlan_colors.dart';
import '../../core/api/control_api.dart';
import '../../shared/control_error_copy.dart';
import '../../core/api/diagnostics_api.dart';
import '../../core/build_info.dart';
import '../../core/capabilities/platform_capabilities.dart';
import '../../core/diagnostics/session_log_bundle.dart';
import '../../core/diagnostics/support_status_capture.dart';
import '../../core/models/diagnostics_models.dart';
import '../../core/platform/native_platform.dart';
import '../../core/platform/windows_startup_registration.dart';
import '../../core/rooms/room_profiles.dart';
import '../../core/state/settings_store.dart';
import '../../core/state/status_store.dart';
import '../../core/update/update_preparation.dart';
import '../../core/update/update_models.dart';
import '../../core/update/update_service.dart';
import '../../shared/layout/app_breakpoints.dart';
import '../../shared/layout/ui29_b_visual.dart';
import '../../shared/widgets/app_disclosure.dart';
import '../../shared/widgets/app_motion.dart';
import '../../shared/widgets/app_select.dart';
import '../../shared/widgets/desktop_icon.dart';
import '../../shared/widgets/local_connection_restart_feedback.dart';
import '../../shared/widgets/page_heading.dart';
import '../../shared/widgets/sidebar_nav_list.dart';
import '../../shared/widgets/windows_window_controls.dart';

part 'settings_page/categories.dart';
part 'settings_page/common.dart';
part 'settings_page/layout.dart';
part 'settings_page/interaction.dart';
part 'settings_page/general.dart';
part 'settings_page/appearance.dart';
part 'settings_page/account.dart';
part 'settings_page/application.dart';
part 'settings_page/advanced.dart';
part 'settings_page/developer.dart';
part 'settings_page/actions.dart';
part 'settings_page/update_package.dart';
part 'settings_page/validation.dart';

typedef _SettingsStatusProjection = ({
  bool daemonBusy,
  bool daemonReachable,
  bool refreshActivityVisible,
  bool primaryConfigurationPending,
  String daemonBuildSignature,
});

/// Draft validation failures are stored by kind, not localized text, so a
/// language switch re-renders the same error in the current locale.
enum _SettingsDraftError {
  deviceNameRequired,
  serverUrlInvalid,
  serverCredentialNeeded,
  networkIdRequired,
  virtualIpInvalid,
  mtuInvalid,
  overlayCidrInvalid,
  udpBindInvalid,
  udpAdvertiseInvalid,
}

extension _SettingsDraftErrorMessage on _SettingsDraftError {
  String message(AppStrings strings) => switch (this) {
    _SettingsDraftError.deviceNameRequired =>
      strings.settingsDeviceNameRequiredDraft,
    _SettingsDraftError.serverUrlInvalid =>
      strings.settingsServerUrlInvalidDraft,
    _SettingsDraftError.serverCredentialNeeded =>
      strings.settingsServerCredentialNeededDraft,
    _SettingsDraftError.networkIdRequired =>
      strings.settingsNetworkIdRequiredDraft,
    _SettingsDraftError.virtualIpInvalid =>
      strings.settingsVirtualIpInvalidDraft,
    _SettingsDraftError.mtuInvalid => strings.settingsMtuInvalidDraft,
    _SettingsDraftError.overlayCidrInvalid =>
      strings.settingsOverlayCidrInvalidDraft,
    _SettingsDraftError.udpBindInvalid => strings.settingsUdpBindInvalidDraft,
    _SettingsDraftError.udpAdvertiseInvalid =>
      strings.settingsUdpAdvertiseInvalidDraft,
  };
}

/// Raw diagnostics URL failure; [AppStrings.diagnosticsUrlError] produces the
/// safe copy for the active locale whenever the field is rendered.
class _SettingsDiagnosticsError {
  const _SettingsDiagnosticsError(this.raw);

  final String raw;

  String message(AppStrings strings) => strings.diagnosticsUrlError(raw);
}

/// Persistent category save failures keep their type and raw model message;
/// only the active locale decides the visible copy.
sealed class _SettingsFormError {
  const _SettingsFormError();

  String message(AppStrings strings);

  factory _SettingsFormError.validation(String raw) =>
      _SettingsValidationFormError(raw);
}

final class _SettingsValidationFormError extends _SettingsFormError {
  const _SettingsValidationFormError(this.raw);

  final String raw;

  @override
  String message(AppStrings strings) =>
      strings.localizeSettingsValidationError(raw);
}

final class _SettingsCredentialRestoreFormError extends _SettingsFormError {
  const _SettingsCredentialRestoreFormError();

  @override
  String message(AppStrings strings) => strings.credentialSaveRestoreFailed;
}

final class _SettingsSaveFormError extends _SettingsFormError {
  const _SettingsSaveFormError();

  @override
  String message(AppStrings strings) => strings.settingsSaveFailed;
}

/// Lets the app shell unwind Settings' medium-width in-place root/detail
/// navigation before handling a system back gesture as product-level
/// navigation.
///
/// Compact mobile details use a real Navigator route and therefore unwind
/// natively before this controller is consulted. Unsaved drafts remain owned
/// by the still-mounted Settings page state behind that route.
class SettingsPageController {
  bool Function()? _backHandler;

  bool maybeGoBack() => _backHandler?.call() ?? false;

  void _attach(bool Function() handler) => _backHandler = handler;

  void _detach(bool Function() handler) {
    if (_backHandler == handler) _backHandler = null;
  }
}

class SettingsPage extends StatefulWidget {
  const SettingsPage({
    super.key,
    required this.settingsStore,
    required this.statusStore,
    this.capabilities,
    this.controlApi,
    this.sessionLogBundleLoader,
    this.updateService,
    this.onLogout,
    this.onOpenTroubleshooting,
    this.onReauthenticate,
    this.onDirtyChanged,
    this.onOperationBusyChanged,
    this.controller,
    this.startupRegistration,
    this.showHeader = true,
    this.desktopOverviewHeader,
    this.desktopDetailAction,
    this.desktopDetailDragSurface,
    this.desktopDetailTopInset = AppTokens.space16,
  });

  final SettingsStore settingsStore;
  final StatusStore statusStore;

  /// Platform capability override (used by tests to simulate mobile). Defaults
  /// to the current runtime platform.
  final PlatformCapabilities? capabilities;

  /// Optional auth client override used by tests and embedded shells. When
  /// omitted, the page owns a client for account profiles and support logs.
  final ControlApi? controlApi;

  /// Test seam: replaces the on-disk log bundle read while preserving upload
  /// confirmation, upload API redaction and error handling.
  final Future<CurrentSessionLogBundle> Function()? sessionLogBundleLoader;

  /// Optional update service override used by tests. Production callers can
  /// omit it to use the fixed GitHub Releases client.
  final UpdateService? updateService;

  final VoidCallback? onLogout;
  final VoidCallback? onOpenTroubleshooting;
  final VoidCallback? onReauthenticate;

  /// Notifies the host shell when the page transitions between clean and dirty
  /// (any category has unsaved drafts). The shell uses this to guard against
  /// silently losing settings when the user navigates away.
  final ValueChanged<bool>? onDirtyChanged;

  /// Notifies the host as in-flight settings operations start or finish, so a
  /// lite-tray handoff can conservatively wait or fall back to hide.
  final ValueChanged<bool>? onOperationBusyChanged;

  final SettingsPageController? controller;

  /// Optional Windows login-startup implementation. Tests inject this to
  /// exercise the setting without touching the host registry.
  final StartupRegistration? startupRegistration;

  final bool showHeader;

  /// In the desktop shell the overview uses the app heading, but a detail
  /// already has its own title. Its refresh control travels into that row.
  final Widget? desktopOverviewHeader;
  final Widget? desktopDetailAction;

  /// Windows caption drag surface kept mounted when compact detail replaces
  /// the overview header, so the window remains draggable from the top edge.
  final Widget? desktopDetailDragSurface;
  final double desktopDetailTopInset;

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  late final PlatformCapabilities _capabilities;
  late final ControlApi _controlApi;
  late final bool _ownsControlApi;
  late final UpdateService _updateService;
  late final StartupRegistration _startupRegistration;
  late final TextEditingController _diagnosticsUrlController;
  late final TextEditingController _controlServerController;
  late final TextEditingController _authTokenController;
  late final TextEditingController _networkIdController;
  late final TextEditingController _virtualIpController;
  late final TextEditingController _deviceNameController;
  late final TextEditingController _overlayCidrController;
  late final TextEditingController _tunInterfaceController;
  late final TextEditingController _mtuController;
  late final TextEditingController _udpBindController;
  late final TextEditingController _udpAdvertiseController;
  late final TextEditingController _relayServersController;
  late final UsernameSettingsController _usernameController;

  final _fieldErrors = <TextEditingController, _SettingsDraftError>{};
  final _fieldFocus = <TextEditingController, FocusNode>{};
  FocusNode _focusFor(TextEditingController controller) =>
      _fieldFocus.putIfAbsent(controller, () => FocusNode());

  void _clearFieldError(TextEditingController controller) {
    if (_fieldErrors.containsKey(controller)) {
      _updateState(() => _fieldErrors.remove(controller));
    }
  }

  String? _fieldErrorText(
    TextEditingController controller,
    AppStrings strings,
  ) => _fieldErrors[controller]?.message(strings);

  _SettingsDiagnosticsError? _diagnosticsError;
  _SettingsFormError? _formError;
  SettingsCategory? _formErrorCategory;
  var _saving = false;
  SettingsCategory? _savingCategory;
  var _saveRun = 0;
  var _reloadingDrafts = false;
  String? _observedAccountSession;
  String? _activeSaveTargetAccountSession;
  int? _activeSaveRun;
  var _restartPhase = LocalConnectionRestartPhase.idle;
  (int, String, String)? _restartOwner;
  LocalConnectionRestartPhase get _currentRestartPhase =>
      _restartOwner ==
          (
            widget.statusStore.sessionRevision,
            widget.settingsStore.settings.diagnosticsUrl,
            widget.settingsStore.settings.networkId,
          )
      ? _restartPhase
      : LocalConnectionRestartPhase.idle;
  var _socketPool = defaultSocketPool;
  var _desktopTransportOverrides = defaultDesktopTransportOverrides;
  var _closeBehavior = defaultCloseBehavior;
  var _showTokenField = false;
  var _uploadingLogs = false;
  var _checkingForUpdates = false;
  final _busySources = <String>{};
  var _lastNotifiedBusy = false;
  UpdateCheckResult? _updateCheckResult;
  String? _immediateSaved;
  (String, Future<void> Function())? _failedPreference;

  /// Stored as the original typed error so the notice re-localizes on rebuild.
  Object? _logUploadError;
  var _nativeBuildInfoLoading = false;
  NativeBuildInfo? _nativeBuildInfo;
  String? _nativeBuildInfoError;
  var _vpnEngineStatusLoading = false;
  VpnEngineStatusSnapshot? _vpnEngineStatus;
  String? _vpnEngineStatusError;

  /// Rebuilds a full-screen mobile category route when draft-only state
  /// changes. Settings/status stores and text controllers have their own
  /// listenables; toggles and async busy/error state flow through this one.
  final _detailViewNotifier = ValueNotifier<int>(0);
  late final ValueNotifier<_SettingsStatusProjection> _statusViewNotifier;

  /// Currently open category in the medium-width root-detail layout.
  /// Null = the settings root. In the desktop rail layout it always maps to a
  /// concrete category (defaulting to the first visible one). Not persisted.
  SettingsCategory? _selectedCategory;
  var _expandedSettings = false;
  final _overviewEntryFocus = <SettingsCategory, FocusNode>{};
  final _categoryBackFocus = FocusNode(debugLabel: 'Back to settings');

  FocusNode _overviewFocusFor(SettingsCategory category) =>
      _overviewEntryFocus.putIfAbsent(
        category,
        () => FocusNode(debugLabel: 'Settings category: ${category.name}'),
      );

  /// Lets the touch layout distinguish in-place details from its wide rail.
  var _lastLayoutWidth = double.infinity;

  void _updateState(VoidCallback fn) {
    if (!mounted) return;
    setState(fn);
    _notifyDirty();
    _notifyBusy();
    _detailViewNotifier.value += 1;
  }

  void _setBusySource(String source, bool busy) {
    if (!mounted) return;
    final changed = busy
        ? _busySources.add(source)
        : _busySources.remove(source);
    if (changed) _notifyBusy();
  }

  bool get _operationBusy =>
      _busySources.isNotEmpty ||
      _saving ||
      _checkingForUpdates ||
      _uploadingLogs ||
      _nativeBuildInfoLoading ||
      _vpnEngineStatusLoading ||
      _reloadingDrafts;

  void _notifyBusy() {
    final busy = _operationBusy;
    if (busy == _lastNotifiedBusy) return;
    _lastNotifiedBusy = busy;
    widget.onOperationBusyChanged?.call(busy);
  }

  void _rememberAccountProfile(AccountProfile profile) {
    final email = profile.email.trim();
    final username = profile.username.trim();
    final current = widget.settingsStore.settings;
    if ((email.isEmpty || email.toLowerCase() == current.accountEmail) &&
        (username.isEmpty || username == current.accountUsername)) {
      return;
    }
    unawaited(
      widget.settingsStore
          .updateAccountIdentity(
            email: email,
            username: username.isEmpty ? null : username,
          )
          .catchError((_) {}),
    );
  }

  @override
  void initState() {
    super.initState();
    _capabilities = widget.capabilities ?? PlatformCapabilities.current();
    _startupRegistration =
        widget.startupRegistration ?? WindowsStartupRegistration();
    _ownsControlApi = widget.controlApi == null;
    _controlApi = widget.controlApi ?? ControlApi();
    _updateService = widget.updateService ?? UpdateService();
    _statusViewNotifier = ValueNotifier(_statusProjection(widget.statusStore));
    widget.settingsStore.addListener(_onSettingsChanged);
    widget.statusStore.addListener(_onStatusChanged);
    widget.statusStore.refreshActivity.addListener(_onStatusChanged);
    final settings = widget.settingsStore.settings;
    _observedAccountSession = accountSessionKey(settings);
    _usernameController = UsernameSettingsController(
      username: settings.accountUsername,
    )..addListener(_notifyDirty);
    _diagnosticsUrlController = TextEditingController(
      text: settings.diagnosticsUrl,
    );
    _controlServerController = TextEditingController(
      text: settings.controlServer,
    );
    // The token field is intentionally NOT prefilled with the stored token: the
    // settings UI must not display the credential. It starts empty; leaving it
    // empty on save (managed mode) preserves the current token, while
    // re-entering a value updates it. Clearing is a separate logout action.
    _authTokenController = TextEditingController();
    _networkIdController = TextEditingController(text: settings.networkId);
    _virtualIpController = TextEditingController(text: settings.virtualIp);
    _deviceNameController = TextEditingController(text: settings.deviceName);
    _overlayCidrController = TextEditingController(text: settings.overlayCidr);
    _tunInterfaceController = TextEditingController(
      text: settings.effectiveTunInterface,
    );
    _mtuController = TextEditingController(text: settings.mtu.toString());
    _udpBindController = TextEditingController(text: settings.udpBind);
    _udpAdvertiseController = TextEditingController(
      text: settings.udpAdvertise,
    );
    _relayServersController = TextEditingController(
      text: settings.relayServers,
    );
    _socketPool = normalizeSocketPool(settings.socketPool);
    _desktopTransportOverrides = settings.desktopTransportOverrides;
    _closeBehavior = normalizeCloseBehavior(settings.closeBehavior);
    widget.controller?._attach(_handleBackRequest);
    // Live dirty detection: any controller edit triggers a rebuild so the
    // category save bar appears/disappears without needing an explicit submit.
    for (final controller in [
      _diagnosticsUrlController,
      _controlServerController,
      _authTokenController,
      _networkIdController,
      _virtualIpController,
      _deviceNameController,
      _overlayCidrController,
      _tunInterfaceController,
      _mtuController,
      _udpBindController,
      _udpAdvertiseController,
      _relayServersController,
    ]) {
      controller.addListener(_onDraftChanged);
    }
    // Notify the host shell of the initial dirty state (always false on init).
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _notifyDirty();
    });
  }

  @override
  void didUpdateWidget(covariant SettingsPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    final settingsOwnerChanged =
        oldWidget.settingsStore != widget.settingsStore;
    if (oldWidget.statusStore != widget.statusStore || settingsOwnerChanged) {
      // Any in-flight save belongs to the previous owner. Invalidate its
      // completion receipt and release the replacement UI immediately.
      _saveRun += 1;
      _saving = false;
      _savingCategory = null;
      _activeSaveTargetAccountSession = null;
      _activeSaveRun = null;
      _restartPhase = LocalConnectionRestartPhase.idle;
      _restartOwner = null;
      if (settingsOwnerChanged) {
        _observedAccountSession = accountSessionKey(
          widget.settingsStore.settings,
        );
        clearAppNotices();
        _clearAccountBoundFeedback();
        _reloadDraftsFromSettings();
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _notifyDirty();
        });
      }
    }
    if (settingsOwnerChanged) {
      oldWidget.settingsStore.removeListener(_onSettingsChanged);
      widget.settingsStore.addListener(_onSettingsChanged);
    }
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller?._detach(_handleBackRequest);
      widget.controller?._attach(_handleBackRequest);
    }
    if (oldWidget.statusStore != widget.statusStore) {
      oldWidget.statusStore.removeListener(_onStatusChanged);
      oldWidget.statusStore.refreshActivity.removeListener(_onStatusChanged);
      widget.statusStore.addListener(_onStatusChanged);
      widget.statusStore.refreshActivity.addListener(_onStatusChanged);
      _statusViewNotifier.value = _statusProjection(widget.statusStore);
      if (!settingsOwnerChanged) _syncAccountSession();
    }
  }

  void _onSettingsChanged() {
    _syncAccountSession();
  }

  void _onStatusChanged() {
    _syncAccountSession();
    _statusViewNotifier.value = _statusProjection(widget.statusStore);
  }

  void _syncAccountSession() {
    final accountSession = accountSessionKey(widget.settingsStore.settings);
    if (accountSession == _observedAccountSession) return;
    _observedAccountSession = accountSession;
    if (_saving &&
        _activeSaveRun == _saveRun &&
        _activeSaveTargetAccountSession == accountSession) {
      // This page's own Account & Connection save transitioned the session.
      // Its completion resets only that category and keeps other drafts, but
      // feedback/notices from the previous account must still disappear.
      clearAppNotices();
      _clearAccountBoundFeedback();
      return;
    }
    _saveRun += 1;
    _saving = false;
    _savingCategory = null;
    _activeSaveTargetAccountSession = null;
    _activeSaveRun = null;
    _restartPhase = LocalConnectionRestartPhase.idle;
    _restartOwner = null;
    clearAppNotices();
    _clearAccountBoundFeedback();
    _reloadDraftsFromSettings();
    if (mounted) {
      _detailViewNotifier.value += 1;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _notifyDirty();
      });
    }
  }

  void _clearAccountBoundFeedback() {
    _logUploadError = null;
    _immediateSaved = null;
    _failedPreference = null;
    _diagnosticsError = null;
    _formError = null;
    _formErrorCategory = null;
    _fieldErrors.clear();
  }

  _SettingsStatusProjection _statusProjection(StatusStore store) {
    final build = store.daemonController.lastDaemonBuildInfo;
    return (
      daemonBusy: store.daemonBusy,
      daemonReachable: store.daemonReachable,
      refreshActivityVisible: store.refreshActivityVisible,
      primaryConfigurationPending: store.primaryConfigurationPending,
      daemonBuildSignature: build == null
          ? ''
          : [
              build.appVersion,
              build.daemonVersion,
              build.gitCommit,
              build.buildId,
              build.dirtyLabel,
              build.diffHash,
              build.profile,
            ].join('|'),
    );
  }

  void _onDraftChanged() {
    if (!mounted || _reloadingDrafts) return;
    _notifyDirty();
    _updateState(() {});
  }

  bool _lastNotifiedDirty = false;

  void _notifyDirty() {
    final dirty = _anyCategoryDirty;
    if (dirty != _lastNotifiedDirty) {
      _lastNotifiedDirty = dirty;
      widget.onDirtyChanged?.call(dirty);
    }
    _notifyBusy();
  }

  /// True when any visible category has unsaved drafts (excludes immediate-save
  /// language/theme which never count as dirty).
  bool get _anyCategoryDirty {
    // Keep the leave guard active through persistence and the subsequent
    // status refresh, until the category's save operation has completed.
    if (_savingCategory != null) return true;
    if (_usernameController.isDirty) return true;
    for (final category in _visibleCategories) {
      if (_categoryDirty(category)) return true;
    }
    return false;
  }

  @override
  void dispose() {
    if (_lastNotifiedBusy) {
      _lastNotifiedBusy = false;
      widget.onOperationBusyChanged?.call(false);
    }
    widget.controller?._detach(_handleBackRequest);
    widget.settingsStore.removeListener(_onSettingsChanged);
    widget.statusStore.removeListener(_onStatusChanged);
    widget.statusStore.refreshActivity.removeListener(_onStatusChanged);
    if (_ownsControlApi) _controlApi.close();
    for (final controller in [
      _diagnosticsUrlController,
      _controlServerController,
      _authTokenController,
      _networkIdController,
      _virtualIpController,
      _deviceNameController,
      _overlayCidrController,
      _tunInterfaceController,
      _mtuController,
      _udpBindController,
      _udpAdvertiseController,
      _relayServersController,
    ]) {
      controller.removeListener(_onDraftChanged);
    }
    for (final focus in _fieldFocus.values) {
      focus.dispose();
    }
    _categoryBackFocus.dispose();
    for (final focus in _overviewEntryFocus.values) {
      focus.dispose();
    }
    _diagnosticsUrlController.dispose();
    _controlServerController.dispose();
    _authTokenController.dispose();
    _networkIdController.dispose();
    _virtualIpController.dispose();
    _deviceNameController.dispose();
    _overlayCidrController.dispose();
    _tunInterfaceController.dispose();
    _mtuController.dispose();
    _udpBindController.dispose();
    _udpAdvertiseController.dispose();
    _relayServersController.dispose();
    _usernameController.removeListener(_notifyDirty);
    _usernameController.dispose();
    _detailViewNotifier.dispose();
    _statusViewNotifier.dispose();
    super.dispose();
  }

  bool _handleBackRequest() {
    final category = _selectedCategory;
    if (!mounted || _expandedSettings || category == null) return false;
    _updateState(() => _selectedCategory = null);
    _restoreOverviewFocus(category);
    return true;
  }

  void _restoreOverviewFocus(SettingsCategory category) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted ||
          _expandedSettings ||
          _selectedCategory != null ||
          ModalRoute.of(context)?.isCurrent == false) {
        return;
      }
      final target = _overviewEntryFocus[category];
      if (target?.context != null) target!.requestFocus();
    });
  }

  void _selectInlineCategory(SettingsCategory category) {
    if (_selectedCategory == category) return;
    final keyboardInitiated =
        !_expandedSettings &&
        _overviewEntryFocus[category]?.hasFocus == true &&
        FocusManager.instance.highlightMode == FocusHighlightMode.traditional;
    if (!_expandedSettings) FocusManager.instance.primaryFocus?.unfocus();
    _updateState(() => _selectedCategory = category);
    if (keyboardInitiated) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted &&
            !_expandedSettings &&
            _selectedCategory == category &&
            _categoryBackFocus.context != null) {
          _categoryBackFocus.requestFocus();
        }
      });
    }
  }

  Future<void> _openMobileCategory(SettingsCategory category) async {
    final route = _SettingsCategoryRoute(
      duration: AppMotion.durationOf(context),
      settings: RouteSettings(name: '/settings/${category.name}'),
      builder: (_) =>
          _MobileSettingsCategoryPage(category: category, state: this),
    );
    final troubleshoot = await Navigator.of(
      context,
      rootNavigator: true,
    ).push<bool>(route);
    if (troubleshoot == true) {
      // Wait for the native route to release its listeners before replacing
      // the underlying Settings page. The shell still owns the leave guard.
      await route.completed;
      if (mounted) widget.onOpenTroubleshooting?.call();
      return;
    }
    // Its route and keyboard state belong to Navigator; the category's
    // draft still belongs to this settings page.
    await route.completed;
    if (mounted) {
      _updateState(() {});
      _restoreOverviewFocus(category);
    }
  }

  /// Describes credential state for display without ever revealing the token.
  String _describeCredential(AppStrings strings) {
    final settings = widget.settingsStore.settings;
    return settings.authToken.trim().isEmpty
        ? strings.credentialNotSaved
        : strings.credentialSaved;
  }

  /// Short summary shown on a category row so the settings home answers "find
  /// a setting" without opening every detail.
  String _categorySummary(
    SettingsCategory category,
    AppStrings strings, {
    required bool desktop,
    UpdateCheckResult? offeredUpdate,
  }) {
    final settings = widget.settingsStore.settings;
    final theme = switch (AppThemeMode.fromCode(settings.themeMode)) {
      AppThemeMode.system => strings.themeSystem,
      AppThemeMode.light => strings.themeLight,
      AppThemeMode.dark => strings.themeDark,
    };
    return switch (category) {
      SettingsCategory.general =>
        '${strings.languageLabel(settings.languageCode)} · '
            '${desktop ? strings.deviceName : theme}',
      SettingsCategory.appearance => theme,
      SettingsCategory.about => _developerSummary(strings, offeredUpdate),
      SettingsCategory.accountNetwork => _accountSummary(strings),
      SettingsCategory.advancedNetwork =>
        _capabilities.canConfigureTransportOverrides &&
                settings.desktopTransportOverrides !=
                    defaultDesktopTransportOverrides
            ? strings.transportOverridesTitle
            : _usesDefaultNetworkSettings
            ? strings.settingsSummaryDefaultAuto
            : strings.settingsSummaryCustomMtu(settings.mtu),
      SettingsCategory.developer =>
        desktop
            ? [
                strings.diagnosticsOverview,
                if (_capabilities.canOpenLocalLogs) strings.settingsLogsGroup,
              ].join(' · ')
            : _developerSummary(strings, offeredUpdate),
    };
  }

  bool _categoryHasDraft(SettingsCategory category) =>
      _categoryDirty(category) ||
      _savingCategory == category ||
      (category == SettingsCategory.accountNetwork &&
          _usernameController.isDirty);

  String _accountSummary(AppStrings strings) {
    final settings = widget.settingsStore.settings;
    final account = settings.accountUsername.trim().isNotEmpty
        ? settings.accountUsername.trim()
        : settings.accountEmail.trim().isNotEmpty
        ? settings.accountEmail.trim()
        : settings.hasAuthenticatedConnection
        ? strings.settingsSignedIn
        : strings.settingsNotSignedIn;
    final server = Uri.tryParse(settings.controlServer);
    final host = server == null || server.host.isEmpty
        ? strings.settingsNoServerConfigured
        : '${server.host}${server.hasPort ? ':${server.port}' : ''}';
    return '$account · $host';
  }

  bool get _usesDefaultNetworkSettings {
    final settings = widget.settingsStore.settings;
    const defaults = AppSettings();
    return settings.mtu == defaults.mtu &&
        settings.overlayCidr == defaults.overlayCidr &&
        settings.effectiveTunInterface == defaults.effectiveTunInterface &&
        settings.udpBind == defaults.udpBind &&
        settings.udpAdvertise == defaults.udpAdvertise &&
        settings.socketPool == defaults.socketPool &&
        settings.relayServers == defaults.relayServers;
  }

  String _clientVersionLabel(AppStrings strings) {
    final version = widget
        .statusStore
        .daemonController
        .clientBuildInfo
        .appVersion
        .trim();
    return version.isEmpty || version.toLowerCase() == 'unknown'
        ? strings.settingsVersionUnavailable
        : version;
  }

  String _developerSummary(
    AppStrings strings,
    UpdateCheckResult? offeredUpdate,
  ) {
    final version = _clientVersionLabel(strings);
    final result = _updateCheckResult ?? offeredUpdate;
    final update = _checkingForUpdates
        ? strings.checkingForUpdates
        : result == null
        ? strings.updateNotChecked
        : switch (result.status) {
            UpdateCheckStatus.upToDate => strings.updateUpToDate,
            UpdateCheckStatus.updateAvailable => strings.updateAvailableStatus(
              result.update!.version.tag,
            ),
            UpdateCheckStatus.developmentBuild =>
              strings.updateDevelopmentBuild,
            UpdateCheckStatus.invalidRelease ||
            UpdateCheckStatus.networkError => strings.updateCheckFailed,
          };
    return '$version · $update';
  }

  List<SettingsCategory> get _visibleCategories =>
      visibleSettingsCategories(_capabilities);

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      // Settings changes affect locale/theme/persisted values across the whole
      // page. Fast status polling is listened to only by the few rows/details
      // that actually display daemon state (see layout.dart), so typing in a
      // normal settings form is not rebuilt several times per second.
      animation: widget.settingsStore,
      builder: (context, _) {
        final strings = AppStrings.fromCode(
          widget.settingsStore.settings.languageCode,
        );
        // Provide the page's own string scope so shared widgets (rows, save
        // bar, root, rail) resolve to the same locale as the page state, even
        // when the surrounding host scope differs.
        return AppNoticeScope(
          owner: accountSessionKey(widget.settingsStore.settings),
          child: AppStringsScope(strings: strings, child: _buildBody(strings)),
        );
      },
    );
  }

  Widget _buildBody(AppStrings strings) {
    final credentialState = _describeCredential(strings);
    return LayoutBuilder(
      builder: (context, constraints) {
        _lastLayoutWidth = constraints.maxWidth;
        final isNarrow = constraints.maxWidth < 480;
        final desktop = _usesDesktopSettings(context);
        final categories = visibleSettingsCategories(
          _capabilities,
          desktop: desktop,
        );
        final expanded = desktop
            ? MediaQuery.sizeOf(context).width >=
                      AppBreakpoints.desktopSidebarMinWidth &&
                  constraints.maxWidth >= _settingsDesktopSidebarBreakpoint &&
                  MediaQuery.textScalerOf(context).scale(14) <= 20
            : _capabilities.canUseSystemTray &&
                  constraints.maxWidth >= _settingsTouchSidebarBreakpoint;
        if (_expandedSettings &&
            !expanded &&
            _selectedCategory == null &&
            _categoryHasDraft(categories.first)) {
          // The implicit General detail contained an active draft. Treat it
          // as a selection on resize, not as a new visit to compact Settings.
          _selectedCategory = categories.first;
        }
        _expandedSettings = expanded;
        final selected = _normalizeSelection(categories);
        final showOverviewHeading = expanded || selected == null;
        final horizontalInset = desktop
            ? AppTokens.desktopPageGutter(constraints.maxWidth)
            : isNarrow
            ? AppTokens.space16
            : AppTokens.desktopPagePadding;
        final layout = expanded
            ? _SettingsLayout.expanded
            : _SettingsLayout.rootDetail;
        final body = Ui29BBackdrop(
          child: Padding(
            padding: EdgeInsets.fromLTRB(
              horizontalInset,
              desktop
                  ? showOverviewHeading
                        ? AppTokens.space16
                        : widget.desktopDetailTopInset
                  : isNarrow
                  ? AppTokens.space20
                  : AppTokens.space24,
              horizontalInset,
              desktop ? AppTokens.space12 : AppTokens.space20,
            ),
            child: Align(
              alignment: const Alignment(0, -1),
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  maxWidth: desktop
                      ? AppTokens.desktopPageMaxWidth
                      : settingsPageMaxWidth,
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (widget.showHeader &&
                        (desktop
                            ? showOverviewHeading
                            : selected == null && !expanded)) ...[
                      PageHeading(
                        title: strings.settings,
                        subtitle: strings.settingsSubtitle,
                        compact: isNarrow,
                      ),
                      const SizedBox(height: AppTokens.space16),
                    ],
                    Expanded(
                      child: _SettingsShell(
                        layout: layout,
                        categories: categories,
                        selected: selected,
                        onSelect: (category) {
                          if (!desktop &&
                              layout == _SettingsLayout.rootDetail &&
                              !_capabilities.canUseSystemTray) {
                            _openMobileCategory(category);
                          } else {
                            _selectInlineCategory(category);
                          }
                        },
                        onBack: _handleBackRequest,
                        strings: strings,
                        credentialState: credentialState,
                        state: this,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
        final overviewHeader = widget.desktopOverviewHeader;
        if (overviewHeader == null) return body;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (showOverviewHeading)
              overviewHeader
            else if (widget.desktopDetailDragSurface != null)
              widget.desktopDetailDragSurface!,
            Expanded(key: const ValueKey('settings-page-body'), child: body),
          ],
        );
      },
    );
  }

  /// Resolves the current selection against the available capabilities.
  SettingsCategory? _normalizeSelection(List<SettingsCategory> categories) {
    final selected = _selectedCategory;
    if (selected != null && categories.contains(selected)) return selected;
    return null;
  }
}
