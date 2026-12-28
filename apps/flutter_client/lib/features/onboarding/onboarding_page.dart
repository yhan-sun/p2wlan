import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:window_manager/window_manager.dart';

import '../../app/app_constants.dart';
import '../../app/app_strings.dart';
import '../../app/app_tokens.dart';
import '../../app/p2wlan_colors.dart';
import '../../core/capabilities/permission_preflight.dart';
import '../../core/capabilities/platform_capabilities.dart';
import '../../core/models/diagnostics_models.dart';
import '../../core/state/settings_store.dart';
import '../../core/state/status_store.dart';
import '../../shared/permission_copy.dart';
import '../../shared/layout/ui29_b_visual.dart';
import '../../shared/widgets/p2wlan_brand.dart';
import '../../shared/widgets/app_select.dart';
import '../../shared/widgets/desktop_icon.dart';
import '../../shared/widgets/windows_window_controls.dart';
import 'onboarding_model.dart';

/// Resumable first-run / node-setup flow for a local P2WLAN node.
///
/// Rendered by [P2WlanApp] once the user is authenticated but the device has
/// not yet completed onboarding. Every step is *derived* from live facts
/// (permission acknowledged, daemon reachable, virtual IP assigned, peers
/// online), so an interrupted flow resumes at the correct step on the next
/// launch instead of restarting. Mobile/web never reach this page (their
/// capability marks onboarding complete / they use the remote flow).
class OnboardingPage extends StatefulWidget {
  const OnboardingPage({
    super.key,
    required this.settingsStore,
    required this.statusStore,
    this.capabilities,
    this.onCompleted,
    this.onSignOut,
    this.permissionCheck,
    this.onOpenConnectionSettings,
    this.onReauthenticate,
  });

  final SettingsStore settingsStore;
  final StatusStore statusStore;
  final PlatformCapabilities? capabilities;
  final VoidCallback? onCompleted;
  final VoidCallback? onSignOut;
  final VoidCallback? onOpenConnectionSettings;
  final VoidCallback? onReauthenticate;

  /// Test seam: replaces the live permission preflight. When null the real
  /// preflight runs.
  final Future<PermissionPreflight> Function()? permissionCheck;

  @override
  State<OnboardingPage> createState() => _OnboardingPageState();
}

class _OnboardingPageState extends State<OnboardingPage> {
  late final OnboardingModel _model = OnboardingModel(
    capabilities: widget.capabilities ?? PlatformCapabilities.current(),
  );
  PermissionPreflight? _preflight;
  int _preflightRevision = 0;
  bool _preflightUnavailable = false;
  bool _checkingPermissions = false;
  bool _busy = false;
  bool _completing = false;
  bool _completionNotified = false;
  String? _languageCode;
  String? _error;
  Timer? _waitTimer;
  bool _waitingForIp = false;
  final _waitSeconds = ValueNotifier<int>(0);
  static const _maxWaitSeconds = 300;

  @override
  void initState() {
    super.initState();
    widget.settingsStore.addListener(_syncWaitTimer);
    widget.statusStore.addListener(_syncWaitTimer);
    _refreshPreflight();
    _syncWaitTimer();
  }

  @override
  void didUpdateWidget(covariant OnboardingPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.settingsStore != widget.settingsStore) {
      oldWidget.settingsStore.removeListener(_syncWaitTimer);
      widget.settingsStore.addListener(_syncWaitTimer);
    }
    if (oldWidget.statusStore != widget.statusStore) {
      oldWidget.statusStore.removeListener(_syncWaitTimer);
      widget.statusStore.addListener(_syncWaitTimer);
    }
    _syncWaitTimer();
  }

  @override
  void dispose() {
    widget.settingsStore.removeListener(_syncWaitTimer);
    widget.statusStore.removeListener(_syncWaitTimer);
    _waitTimer?.cancel();
    _waitSeconds.dispose();
    super.dispose();
  }

  // This timer only updates presentation; the status store owns connection
  // facts. It stops at five minutes, on leaving this stage, or on disposal.
  void _syncWaitTimer() {
    final waiting = _model.step(_facts()) == OnboardingStep.virtualIp;
    if (waiting == _waitingForIp) return;
    _waitingForIp = waiting;
    _waitTimer?.cancel();
    _waitTimer = null;
    _waitSeconds.value = 0;
    if (!waiting) return;
    _waitTimer = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (!mounted || !_waitingForIp) {
        timer.cancel();
        return;
      }
      _waitSeconds.value++;
      if (_waitSeconds.value >= _maxWaitSeconds) {
        timer.cancel();
        _waitTimer = null;
      }
    });
  }

  Future<void> _recheckConnection() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await widget.statusStore.refresh();
      if (mounted) await _refreshPreflight();
    } catch (_) {
      if (mounted) {
        final strings = AppStringsScope.of(context);
        setState(() => _error = strings.onboardingRefreshFailed);
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// Re-run the live permission preflight. The result (not an in-memory
  /// boolean) is what drives the permission step.
  Future<void> _refreshPreflight() async {
    final revision = ++_preflightRevision;
    setState(() => _checkingPermissions = true);
    PermissionPreflight? result;
    try {
      result = await (widget.permissionCheck ?? runPermissionPreflight)();
    } catch (_) {
      // A local platform probe can fail without proving denial of permission.
      // Keep the raw platform exception out of the UI.
    }
    if (!mounted || revision != _preflightRevision) return;
    setState(() {
      _preflight = result;
      _preflightUnavailable = result == null;
      _checkingPermissions = false;
    });
    _syncWaitTimer();
  }

  OnboardingFacts _facts() {
    final settings = widget.settingsStore.settings;
    final snapshot = widget.statusStore.snapshot;
    // Stale or partially captured snapshots still contain an old virtual IP
    // and peer list. They are not current evidence for onboarding progress.
    final snapshotCurrent =
        snapshot != null &&
        !widget.statusStore.snapshotStale &&
        snapshot.hasFreshPeerSnapshot;
    final onlinePeers = snapshotCurrent
        ? snapshot.peers.where((p) => p.online).length
        : 0;
    final daemonReachable =
        widget.statusStore.healthReachable ||
        (snapshotCurrent && widget.statusStore.daemonReachable);
    return OnboardingFacts(
      hasCredential: settings.hasAuthenticatedConnection,
      // Runtime proof must include a healthy, current daemon snapshot and an
      // actual route verification. Health alone is not evidence that TUN/route
      // setup succeeded, and stale facts must not grant the step.
      permissionGranted:
          (_preflight?.satisfied ?? false) ||
          (daemonReachable &&
              widget.statusStore.routeHealthy &&
              snapshotCurrent &&
              snapshot.virtualIp.trim().isNotEmpty &&
              snapshot.health.status == 'healthy'),
      daemonReachable: daemonReachable,
      virtualIp: snapshotCurrent ? snapshot.virtualIp : '',
      onlinePeerCount: onlinePeers,
    );
  }

  Future<void> _completeOnce() async {
    if (_completing || _completionNotified) return;
    final strings = AppStringsScope.of(context);

    if (widget.settingsStore.settings.onboardingCompleted) {
      _completionNotified = true;
      widget.onCompleted?.call();
      return;
    }

    _completing = true;
    if (mounted) {
      setState(() {
        _busy = true;
        _error = null;
      });
    }
    try {
      await widget.settingsStore.markOnboardingCompleted();
      if (!mounted) return;
      _completionNotified = true;
      widget.onCompleted?.call();
    } catch (error) {
      if (mounted) {
        setState(() => _error = strings.onboardingCompleteFailed);
      }
    } finally {
      _completing = false;
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  /// Start the daemon. The permission step and the daemon step both land here:
  /// granting permission IS the real elevation that happens when the daemon
  /// is launched (local encrypted config + sudo/UAC/pkexec), and once the daemon is
  /// reachable the permission fact is true by definition.
  Future<void> _startDaemon() async {
    if (_busy) return;
    final strings = AppStringsScope.of(context);
    setState(() => _busy = true);
    try {
      final result = await widget.statusStore.startDaemon();
      if (!mounted) return;
      if (!result.ok) {
        setState(
          () => _error = daemonStartupFailurePresentation(
            strings,
            result,
            failureCode: widget.statusStore.lastDaemonFailureCode,
          ),
        );
      }
      await widget.statusStore.refresh();
      if (mounted) await _refreshPreflight();
    } catch (_) {
      if (mounted) setState(() => _error ??= strings.onboardingStartFailed);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _onPrimaryAction(OnboardingStep step) async {
    if (_busy || _checkingPermissions) return;
    _error = null;
    switch (step) {
      case OnboardingStep.permission:
      case OnboardingStep.daemon:
        await _startDaemon();
        break;
      case OnboardingStep.virtualIp:
        await _recheckConnection();
        break;
      case OnboardingStep.discover:
      case OnboardingStep.done:
        await _completeOnce();
        break;
      case OnboardingStep.auth:
        widget.onReauthenticate?.call();
        break;
    }
  }

  @override
  Widget build(BuildContext context) {
    final scopedStrings = AppStringsScope.of(context);
    final strings = AppStrings.fromCode(
      _languageCode ?? scopedStrings.appLanguage.code,
    );
    return AppStringsScope(
      strings: strings,
      child: AnimatedBuilder(
        animation: Listenable.merge([widget.settingsStore, widget.statusStore]),
        builder: (context, _) {
          final facts = _facts();
          final step = _model.step(facts);
          final retryPreflight =
              step == OnboardingStep.permission && _preflightUnavailable;
          final theme = Theme.of(context);
          final colors = P2WlanColors.of(context);
          final size = MediaQuery.sizeOf(context);
          final desktop = AppTokens.isDesktopPlatform(theme.platform);
          final wide = desktop && size.width >= 900;
          final compactWide = !wide && size.width >= 600;
          final narrow = size.width < 400;
          final (title, subtitle) = _stepCopy(step, strings);

          final stepRows = _OnboardingStepRows(
            step: step,
            done: (s) => _stepDone(s, facts, step),
            strings: strings,
            preflight: _preflight,
          );

          final article = Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Semantics(
                header: true,
                child: Text(
                  title,
                  key: const Key('onboarding-step-title'),
                  style: TextStyle(
                    color: colors.textPrimary,
                    fontSize: 24,
                    height: 1.2,
                    fontWeight: FontWeight.w600,
                    letterSpacing: -.65,
                  ),
                ),
              ),
              const SizedBox(height: 11),
              Text(
                subtitle,
                style: TextStyle(
                  fontSize: 13,
                  height: 1.75,
                  color: colors.textMuted,
                ),
              ),
              const SizedBox(height: 16),
              stepRows,
              if (retryPreflight) ...[
                const SizedBox(height: 10),
                Semantics(
                  liveRegion: true,
                  child: Text(
                    '${strings.platformPermissions}: ${strings.unavailable}',
                    key: const Key('onboarding-preflight-unavailable'),
                    style: TextStyle(fontSize: 12, color: colors.dangerText),
                  ),
                ),
              ],
              if (step == OnboardingStep.virtualIp) ...[
                const SizedBox(height: 12),
                ValueListenableBuilder<int>(
                  valueListenable: _waitSeconds,
                  builder: (context, seconds, _) =>
                      _WaitingForIpProgress(seconds: seconds),
                ),
              ],
              if (_error != null) ...[
                const SizedBox(height: 12),
                Semantics(
                  liveRegion: true,
                  child: Text(
                    _error!,
                    style: TextStyle(color: colors.dangerText),
                  ),
                ),
              ],
              const SizedBox(height: 24),
              if (retryPreflight)
                SizedBox(
                  width: double.infinity,
                  child: FilledButton.icon(
                    key: const Key('onboarding-retry-preflight'),
                    onPressed: _busy || _checkingPermissions
                        ? null
                        : _refreshPreflight,
                    icon:
                        _checkingPermissions &&
                            !MediaQuery.disableAnimationsOf(context)
                        ? const SizedBox.square(
                            dimension: 16,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: Colors.white,
                            ),
                          )
                        : const DesktopIcon(
                            'refresh',
                            size: 18,
                            color: Colors.white,
                          ),
                    label: Text(
                      _checkingPermissions
                          ? strings.refreshing
                          : strings.checkAgain,
                    ),
                    style: _primaryStyle(context, desktop),
                  ),
                )
              else
                _PrimaryAction(
                  step: step,
                  strings: strings,
                  busy: _busy || _checkingPermissions,
                  skippable: _model.canSkip(step),
                  onPrimary: () => _onPrimaryAction(step),
                  onSkip: () {
                    if (step == OnboardingStep.virtualIp) {
                      // A VIP may take a moment; virtual IP is not skippable.
                    } else if (_model.canSkip(step)) {
                      _completeOnce();
                    }
                  },
                ),
              if (step != OnboardingStep.done &&
                  (widget.onOpenConnectionSettings != null ||
                      widget.onReauthenticate != null)) ...[
                const SizedBox(height: 12),
                Wrap(
                  spacing: AppTokens.space8,
                  runSpacing: AppTokens.space4,
                  children: [
                    if (widget.onOpenConnectionSettings != null)
                      TextButton.icon(
                        key: const ValueKey('onboarding-connection-settings'),
                        onPressed: _busy
                            ? null
                            : widget.onOpenConnectionSettings,
                        icon: const DesktopIcon('settings', size: 18),
                        label: Text(strings.onboardingServerOrAccount),
                      ),
                    if (step != OnboardingStep.auth &&
                        widget.onReauthenticate != null)
                      TextButton.icon(
                        key: const ValueKey('onboarding-reauthenticate'),
                        onPressed: _busy ? null : widget.onReauthenticate,
                        icon: const DesktopIcon('log-in', size: 18),
                        label: Text(strings.signInAgain),
                      ),
                  ],
                ),
              ],
              if (widget.onSignOut != null) ...[
                const SizedBox(height: 8),
                Align(
                  alignment: Alignment.centerLeft,
                  child: TextButton.icon(
                    key: const Key('onboarding-sign-out'),
                    onPressed: _busy ? null : widget.onSignOut,
                    icon: const DesktopIcon('power', size: 16),
                    label: Text(strings.signOut),
                  ),
                ),
              ],
            ],
          );

          final controls = _OnboardingLanguageSelect(
            strings: strings,
            submitting: _busy,
            onChanged: (code) {
              setState(() => _languageCode = code);
              unawaited(widget.settingsStore.updateLanguageCode(code));
            },
          );

          final windowsDrag = _usesWindowsOnboardingChrome
              ? const Positioned(
                  top: 0,
                  left: 0,
                  right: WindowsWindowControls.width,
                  height: AppTokens.desktopToolbarHeight,
                  child: DragToMoveArea(
                    key: Key('desktop-windows-drag-onboarding'),
                    child: SizedBox.expand(),
                  ),
                )
              : null;
          final safeTop = _usesWindowsOnboardingChrome
              ? AppTokens.desktopToolbarHeight
              : 0.0;

          if (wide) {
            return Scaffold(
              backgroundColor: Colors.transparent,
              body: Stack(
                children: [
                  ?windowsDrag,
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Expanded(
                        flex: 45,
                        child: _OnboardingSplash(strings: strings),
                      ),
                      Expanded(
                        flex: 55,
                        child: ColoredBox(
                          key: const Key('onboarding-form-panel'),
                          color: Ui29BVisual.workspaceSurface(context),
                          child: Stack(
                            children: [
                              Positioned(top: 23, right: 30, child: controls),
                              Positioned.fill(
                                child: LayoutBuilder(
                                  builder: (context, constraints) {
                                    final largeText =
                                        MediaQuery.textScalerOf(context)
                                            .scale(14) >
                                        18;
                                    final comfortable =
                                        !largeText &&
                                        constraints.maxHeight >= 620;
                                    final topPad = comfortable ? 24.0 : 72.0;
                                    return SingleChildScrollView(
                                      key: const Key('onboarding-wide-scroll'),
                                      padding: EdgeInsets.fromLTRB(
                                        24,
                                        topPad,
                                        24,
                                        24,
                                      ),
                                      child: ConstrainedBox(
                                        constraints: BoxConstraints(
                                          minHeight:
                                              (constraints.maxHeight -
                                                      topPad -
                                                      24)
                                                  .clamp(0.0, double.infinity),
                                        ),
                                        child: Center(
                                          child: ConstrainedBox(
                                            constraints: const BoxConstraints(
                                              maxWidth: AppTokens
                                                  .designLoginFormWidth,
                                            ),
                                            child: article,
                                          ),
                                        ),
                                      ),
                                    );
                                  },
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            );
          }

          final horizontal = narrow ? 20.0 : 24.0;
          return Scaffold(
            backgroundColor: Colors.transparent,
            body: Stack(
              children: [
                ?windowsDrag,
                ColoredBox(
                  color: Ui29BVisual.workspaceSurface(context),
                  child: SafeArea(
                    minimum: EdgeInsets.only(top: safeTop),
                    child: SingleChildScrollView(
                      key: const Key('onboarding-compact-scroll'),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          if (compactWide) ...[
                            Padding(
                              padding: const EdgeInsets.fromLTRB(24, 16, 24, 0),
                              child: Row(
                                children: [
                                  Expanded(
                                    child: _OnboardingBrandLockup(
                                      strings: strings,
                                    ),
                                  ),
                                  controls,
                                ],
                              ),
                            ),
                            Padding(
                              padding: const EdgeInsets.fromLTRB(
                                24,
                                16,
                                24,
                                16,
                              ),
                              child: Center(
                                child: ConstrainedBox(
                                  constraints: const BoxConstraints(
                                    maxWidth: 420,
                                  ),
                                  child: article,
                                ),
                              ),
                            ),
                          ] else ...[
                            _OnboardingMobileHeader(
                              strings: strings,
                              controls: controls,
                            ),
                            Padding(
                              padding: EdgeInsets.fromLTRB(
                                horizontal,
                                narrow ? 16 : 24,
                                horizontal,
                                narrow ? 20 : 28,
                              ),
                              child: Center(
                                child: ConstrainedBox(
                                  constraints: const BoxConstraints(
                                    maxWidth: 420,
                                  ),
                                  child: article,
                                ),
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  ButtonStyle _primaryStyle(
    BuildContext context,
    bool desktop,
  ) => FilledButton.styleFrom(
    backgroundColor: P2WlanColors.actionFor(context),
    foregroundColor: Colors.white,
    minimumSize: Size(
      0,
      desktop ? AppTokens.designLoginButtonHeight : AppTokens.minTouchTarget,
    ),
    padding: const EdgeInsets.symmetric(horizontal: 18),
    shape: RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(AppTokens.designButtonRadius),
    ),
    textStyle:
        Theme.of(context).textTheme.labelLarge?.copyWith(
          fontSize: 14,
          fontWeight: FontWeight.w600,
          height: 1.2,
        ) ??
        const TextStyle(fontSize: 14, fontWeight: FontWeight.w600, height: 1.2),
  );

  bool _stepDone(
    OnboardingStep s,
    OnboardingFacts facts,
    OnboardingStep current,
  ) {
    return switch (s) {
      OnboardingStep.permission =>
        !_model.capabilities.canRequestElevation || facts.permissionGranted,
      OnboardingStep.daemon => facts.daemonReachable,
      OnboardingStep.virtualIp => facts.virtualIp.trim().isNotEmpty,
      OnboardingStep.discover => facts.onlinePeerCount > 0,
      OnboardingStep.auth => facts.hasCredential,
      OnboardingStep.done => current == OnboardingStep.done,
    };
  }

  (String, String) _stepCopy(OnboardingStep step, AppStrings strings) {
    return switch (step) {
      OnboardingStep.auth => (
        strings.onboardingAuthTitle,
        strings.onboardingAuthSubtitle,
      ),
      OnboardingStep.permission => (
        strings.onboardingPermissionTitle,
        strings.onboardingPermissionSubtitle,
      ),
      OnboardingStep.daemon => (
        strings.onboardingDaemonTitle,
        strings.onboardingDaemonSubtitle,
      ),
      OnboardingStep.virtualIp => (
        strings.onboardingVirtualIpTitle,
        strings.onboardingVirtualIpSubtitle,
      ),
      OnboardingStep.discover => (
        strings.onboardingDiscoverTitle,
        strings.onboardingDiscoverSubtitle,
      ),
      OnboardingStep.done => (
        strings.onboardingReadyTitle,
        strings.onboardingReadySubtitle,
      ),
    };
  }

  bool get _usesWindowsOnboardingChrome =>
      !kIsWeb &&
      (widget.capabilities?.platform ?? Platform.operatingSystem) == 'windows';
}

class _OnboardingStepRows extends StatelessWidget {
  const _OnboardingStepRows({
    required this.step,
    required this.done,
    required this.strings,
    required this.preflight,
  });

  final OnboardingStep step;
  final bool Function(OnboardingStep) done;
  final AppStrings strings;
  final PermissionPreflight? preflight;

  static const _rows = [
    OnboardingStep.permission,
    OnboardingStep.daemon,
    OnboardingStep.virtualIp,
    OnboardingStep.discover,
    OnboardingStep.done,
  ];

  String _label(OnboardingStep s) => switch (s) {
    OnboardingStep.permission => strings.onboardingStepPermission,
    OnboardingStep.daemon => strings.onboardingStepStart,
    OnboardingStep.virtualIp => strings.onboardingStepVirtualIp,
    OnboardingStep.discover => strings.onboardingStepDiscover,
    OnboardingStep.done => strings.onboardingStepDone,
    OnboardingStep.auth => strings.signIn,
  };

  String _status(OnboardingStep s) {
    if (s == OnboardingStep.permission) {
      if (preflight == null) return _waitingLabel(strings.appLanguage);
      return preflight!.satisfied || done(s)
          ? strings.onboardingPermissionSatisfied
          : strings.onboardingPermissionNeeded;
    }
    if (done(s)) return _completedLabel(strings.appLanguage);
    return _waitingLabel(strings.appLanguage);
  }

  @override
  Widget build(BuildContext context) {
    final colors = P2WlanColors.of(context);
    final theme = Theme.of(context);
    final accent = Ui29BVisual.accent(context);
    final permissionTooltip = preflight == null
        ? null
        : '${preflight!.satisfied ? strings.onboardingPermissionSatisfied : strings.onboardingPermissionNeeded}\n'
              '${preflight!.canCreateTun == true
                  ? strings.onboardingTunAvailable
                  : preflight!.canCreateTun == null
                  ? strings.onboardingTunRuntimeVerify
                  : strings.onboardingTunUnavailable}\n'
              '${preflight!.canModifyRoutes == true
                  ? strings.onboardingRoutesAvailable
                  : preflight!.canModifyRoutes == null
                  ? strings.onboardingRoutesRuntimeVerify
                  : strings.onboardingRoutesUnavailable}';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final row in _rows)
          ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 53),
            child: Align(
              alignment: Alignment.center,
              child:
                  row == OnboardingStep.permission && permissionTooltip != null
                  ? Tooltip(
                      message: permissionTooltip,
                      child: _rowContent(row, colors, theme, accent),
                    )
                  : _rowContent(row, colors, theme, accent),
            ),
          ),
        if (MediaQuery.textScalerOf(context).scale(14) > 18 ||
            MediaQuery.sizeOf(context).width < 360) ...[
          const SizedBox(height: 8),
          ExcludeSemantics(
            child: Text(
              '${(_rows.contains(step) ? _rows.indexOf(step) : 0) + 1} / ${_rows.length} · ${_label(step)}',
              key: const Key('onboarding-current-step'),
              style: Theme.of(context).textTheme.labelMedium?.copyWith(
                color: accent,
                fontFeatures: AppTokens.tabularFontFeatures,
              ),
            ),
          ),
        ],
      ],
    );
  }

  Widget _rowContent(
    OnboardingStep row,
    P2WlanColors colors,
    ThemeData theme,
    Color accent,
  ) => Row(
    children: [
      DesktopIcon(
        row == OnboardingStep.permission ? 'shield' : 'clock',
        size: 18,
        color: colors.textSecondary,
      ),
      const SizedBox(width: 12),
      Expanded(
        child: Text(
          _label(row),
          style: theme.textTheme.bodyLarge?.copyWith(
            color: colors.textPrimary,
            fontSize: 14,
            height: 1.3,
          ),
        ),
      ),
      const SizedBox(width: 12),
      Flexible(
        child: Text(
          _status(row),
          textAlign: TextAlign.right,
          softWrap: true,
          style: TextStyle(
            color: row == OnboardingStep.permission || done(row)
                ? accent
                : colors.textMuted,
            fontSize: 13,
            height: 1.3,
            fontWeight: FontWeight.w500,
          ),
        ),
      ),
    ],
  );
}

class _OnboardingLanguageSelect extends StatelessWidget {
  const _OnboardingLanguageSelect({
    required this.strings,
    required this.submitting,
    required this.onChanged,
  });

  final AppStrings strings;
  final bool submitting;
  final ValueChanged<String> onChanged;

  @override
  Widget build(BuildContext context) => AppSelect<String>(
    width: 142,
    tooltip: strings.languageSelectorTooltip,
    menuTitle: strings.language,
    value: strings.appLanguage.code,
    options: [
      for (final language in AppLanguage.values)
        AppSelectOption(
          value: language.code,
          label: strings.languageLabel(language.code),
        ),
    ],
    onChanged: submitting ? null : onChanged,
  );
}

class _OnboardingSplash extends StatelessWidget {
  const _OnboardingSplash({required this.strings});

  final AppStrings strings;

  @override
  Widget build(BuildContext context) {
    final colors = P2WlanColors.of(context);
    final dark = Theme.of(context).brightness == Brightness.dark;
    final fade = dark ? AppTokens.designFadeDark : AppTokens.designFadeLight;
    final side = dark ? AppTokens.designSideDark : AppTokens.designSideLight;
    return DecoratedBox(
      key: const Key('onboarding-brand-panel'),
      decoration: BoxDecoration(
        gradient: RadialGradient(
          center: const Alignment(-0.2, -0.24),
          radius: 1.05,
          colors: [fade, side],
          stops: const [0, .78],
        ),
      ),
      child: Stack(
        fit: StackFit.expand,
        children: [
          Positioned(
            top: 53,
            left: 30,
            child: _OnboardingBrandLockup(strings: strings),
          ),
          Positioned.fill(
            child: LayoutBuilder(
              builder: (context, constraints) => SingleChildScrollView(
                child: ConstrainedBox(
                  constraints: BoxConstraints(minHeight: constraints.maxHeight),
                  child: Center(
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(16, 24, 16, 24),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Ui29BBrandReveal(
                            key: Key('onboarding-brand-ring'),
                            width: 240,
                            height: 240 * (100 / 220),
                            showNodes: false,
                          ),
                          const SizedBox(height: 32),
                          Text(
                            _authTagline(strings.appLanguage),
                            maxLines: 3,
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              color: colors.textPrimary,
                              fontSize: 24,
                              height: 1.2,
                              fontWeight: FontWeight.w600,
                              letterSpacing: -.65,
                            ),
                          ),
                          const SizedBox(height: 11),
                          Text(
                            _authBrandBody(strings.appLanguage),
                            maxLines: 4,
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              color: colors.textMuted,
                              fontSize: 13,
                              height: 1.75,
                            ),
                          ),
                          const SizedBox(height: 16),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _OnboardingBrandLockup extends StatelessWidget {
  const _OnboardingBrandLockup({required this.strings});

  final AppStrings strings;

  @override
  Widget build(BuildContext context) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      const P2WlanBrandMark(size: 29),
      const SizedBox(width: 10),
      Flexible(
        child: Text(
          p2wlanAppName,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontSize: 19,
            height: 1,
            fontWeight: FontWeight.w700,
            letterSpacing: -.65,
            color: P2WlanColors.of(context).textPrimary,
          ),
        ),
      ),
    ],
  );
}

class _OnboardingMobileHeader extends StatelessWidget {
  const _OnboardingMobileHeader({
    required this.strings,
    required this.controls,
  });

  final AppStrings strings;
  final Widget controls;

  @override
  Widget build(BuildContext context) {
    final colors = P2WlanColors.of(context);
    final dark = Theme.of(context).brightness == Brightness.dark;
    final fade = dark ? AppTokens.designFadeDark : AppTokens.designFadeLight;
    final side = dark ? AppTokens.designSideDark : AppTokens.designSideLight;
    return Container(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [fade, side],
        ),
      ),
      padding: const EdgeInsets.fromLTRB(20, 14, 20, 24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            runSpacing: 10,
            spacing: 12,
            children: [
              _OnboardingBrandLockup(strings: strings),
              controls,
            ],
          ),
          const SizedBox(height: 18),
          const Center(
            child: Ui29BBrandReveal(
              key: Key('onboarding-compact-ring'),
              width: 190,
              height: 190 * (100 / 220),
              showNodes: false,
            ),
          ),
          const SizedBox(height: 16),
          Text(
            _authTagline(strings.appLanguage),
            maxLines: 3,
            textAlign: TextAlign.center,
            style: TextStyle(
              color: colors.textPrimary,
              fontSize: 20,
              height: 1.25,
              fontWeight: FontWeight.w600,
              letterSpacing: -.4,
            ),
          ),
          const SizedBox(height: 8),
          Text(
            _authBrandBody(strings.appLanguage),
            maxLines: 3,
            textAlign: TextAlign.center,
            style: TextStyle(
              color: colors.textMuted,
              fontSize: 13,
              height: 1.6,
            ),
          ),
        ],
      ),
    );
  }
}

String _waitingLabel(AppLanguage language) => switch (language) {
  AppLanguage.simplifiedChinese => '等待',
  AppLanguage.traditionalChinese => '等待',
  AppLanguage.english => 'Waiting',
  AppLanguage.japanese => '待機中',
  AppLanguage.korean => '대기 중',
};

String _completedLabel(AppLanguage language) => switch (language) {
  AppLanguage.simplifiedChinese => '已完成',
  AppLanguage.traditionalChinese => '已完成',
  AppLanguage.english => 'Done',
  AppLanguage.japanese => '完了',
  AppLanguage.korean => '완료',
};

String _authTagline(AppLanguage language) => switch (language) {
  AppLanguage.simplifiedChinese => '让远方的设备，近在手边。',
  AppLanguage.traditionalChinese => '讓遠方的裝置，近在手邊。',
  AppLanguage.english => 'Keep distant devices close at hand.',
  AppLanguage.japanese => '離れたデバイスを、すぐ手の届く場所へ。',
  AppLanguage.korean => '멀리 있는 기기를 가까이에서.',
};

String _authBrandBody(AppLanguage language) => switch (language) {
  AppLanguage.simplifiedChinese => '连接你的电脑、手机和家庭服务器。',
  AppLanguage.traditionalChinese => '連接你的電腦、手機和家庭伺服器。',
  AppLanguage.english => 'Connect your computers, phone and home servers.',
  AppLanguage.japanese => 'パソコン、スマートフォン、自宅サーバーをつなぎます。',
  AppLanguage.korean => '컴퓨터, 휴대폰, 홈 서버를 연결하세요.',
};

class _PrimaryAction extends StatelessWidget {
  const _PrimaryAction({
    required this.step,
    required this.strings,
    required this.busy,
    required this.skippable,
    required this.onPrimary,
    required this.onSkip,
  });

  final OnboardingStep step;
  final AppStrings strings;
  final bool busy;
  final bool skippable;
  final VoidCallback onPrimary;
  final VoidCallback onSkip;

  String get _label => switch (step) {
    OnboardingStep.permission => strings.onboardingGrantContinue,
    OnboardingStep.daemon => strings.startP2wlan,
    OnboardingStep.virtualIp => strings.continueAction,
    OnboardingStep.discover => strings.onboardingFinish,
    OnboardingStep.done => strings.onboardingFinish,
    OnboardingStep.auth => strings.signIn,
  };

  @override
  Widget build(BuildContext context) {
    final waiting = step == OnboardingStep.virtualIp;
    final desktop = AppTokens.isDesktopPlatform(Theme.of(context).platform);
    final primaryStyle = FilledButton.styleFrom(
      backgroundColor: P2WlanColors.actionFor(context),
      foregroundColor: Colors.white,
      minimumSize: Size(
        0,
        desktop ? AppTokens.designLoginButtonHeight : AppTokens.minTouchTarget,
      ),
      padding: const EdgeInsets.symmetric(horizontal: 18),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppTokens.designButtonRadius),
      ),
      textStyle:
          Theme.of(context).textTheme.labelLarge?.copyWith(
            fontSize: 14,
            fontWeight: FontWeight.w600,
            height: 1.2,
          ) ??
          const TextStyle(
            fontSize: 14,
            fontWeight: FontWeight.w600,
            height: 1.2,
          ),
    );
    final primary = FilledButton(
      onPressed: busy ? null : onPrimary,
      style: primaryStyle,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          if (busy && !MediaQuery.disableAnimationsOf(context)) ...[
            const SizedBox.square(
              dimension: 15,
              child: CircularProgressIndicator(
                strokeWidth: 2,
                color: Colors.white,
              ),
            ),
            const SizedBox(width: 8),
          ],
          Flexible(child: Text(_label, textAlign: TextAlign.center)),
        ],
      ),
    );
    final skip = TextButton(
      onPressed: busy ? null : onSkip,
      child: Text(strings.onboardingSkip, textAlign: TextAlign.center),
    );
    if (waiting) {
      return SizedBox(
        width: double.infinity,
        child: FilledButton.icon(
          key: const ValueKey('onboarding-recheck'),
          onPressed: busy ? null : onPrimary,
          style: primaryStyle,
          icon: busy && !MediaQuery.disableAnimationsOf(context)
              ? const SizedBox.square(
                  dimension: 16,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: Colors.white,
                  ),
                )
              : const DesktopIcon('refresh', size: 18, color: Colors.white),
          label: Text(strings.checkAgain),
        ),
      );
    }
    if (!skippable) {
      return SizedBox(width: double.infinity, child: primary);
    }
    return LayoutBuilder(
      builder: (context, constraints) {
        final stacked =
            constraints.maxWidth < 360 ||
            MediaQuery.textScalerOf(context).scale(14) > 18;
        if (stacked) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [primary, const SizedBox(height: 8), skip],
          );
        }
        return Row(children: [skip, const Spacer(), primary]);
      },
    );
  }
}

class _WaitingForIpProgress extends StatelessWidget {
  const _WaitingForIpProgress({required this.seconds});

  final int seconds;

  @override
  Widget build(BuildContext context) {
    final strings = AppStringsScope.of(context);
    final theme = Theme.of(context);
    final elapsed =
        '${seconds ~/ 60}:${(seconds % 60).toString().padLeft(2, '0')}${seconds >= 300 ? '+' : ''}';
    return Container(
      key: const ValueKey('onboarding-ip-progress'),
      width: double.infinity,
      padding: const EdgeInsets.all(AppTokens.space16),
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(AppTokens.radiusMd),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              DesktopIcon(
                'status-check',
                size: 18,
                color: theme.colorScheme.primary,
              ),
              const SizedBox(width: AppTokens.space8),
              Expanded(child: Text(strings.onboardingLocalServiceRunning)),
            ],
          ),
          const SizedBox(height: AppTokens.space12),
          Text(
            strings.onboardingWaitingVirtualIpElapsed(elapsed),
            style: theme.textTheme.bodyMedium?.copyWith(
              fontFeatures: AppTokens.tabularFontFeatures,
            ),
          ),
          const SizedBox(height: AppTokens.space8),
          Text(
            seconds >= 30
                ? strings.onboardingWaitingVirtualIpLongHint
                : strings.onboardingWaitingVirtualIpNextHint,
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
  }
}
