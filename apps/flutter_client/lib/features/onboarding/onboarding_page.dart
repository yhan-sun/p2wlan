import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:window_manager/window_manager.dart';

import '../../app/app_strings.dart';
import '../../app/app_tokens.dart';
import '../../app/p2wlan_colors.dart';
import '../../core/capabilities/permission_preflight.dart';
import '../../core/capabilities/platform_capabilities.dart';
import '../../core/state/settings_store.dart';
import '../../core/state/status_store.dart';
import '../../shared/permission_copy.dart';
import '../../shared/layout/ui29_b_visual.dart';
import '../../shared/widgets/p2wlan_brand.dart';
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

  /// The visible node-setup steps (auth is handled by LoginPage before this
  /// page, so onboarding starts at the permission step).
  static const _visibleSteps = [
    OnboardingStep.permission,
    OnboardingStep.daemon,
    OnboardingStep.virtualIp,
    OnboardingStep.discover,
  ];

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
    final strings = AppStringsScope.of(context);
    return AnimatedBuilder(
      animation: Listenable.merge([widget.settingsStore, widget.statusStore]),
      builder: (context, _) {
        final facts = _facts();
        final step = _model.step(facts);
        final retryPreflight =
            step == OnboardingStep.permission && _preflightUnavailable;
        final preflightProgress = _checkingPermissions && !retryPreflight;
        final size = MediaQuery.sizeOf(context);
        final showHero = size.width >= 600 && size.height >= 700;
        return Scaffold(
          backgroundColor: Colors.transparent,
          body: Stack(
            children: [
              if (_usesWindowsOnboardingChrome)
                const Positioned(
                  top: 0,
                  left: 0,
                  right: WindowsWindowControls.width,
                  height: AppTokens.desktopToolbarHeight,
                  child: DragToMoveArea(
                    key: Key('desktop-windows-drag-onboarding'),
                    child: SizedBox.expand(),
                  ),
                ),
              Ui29BBackdrop(
                showRibbon: true,
                child: SafeArea(
                  minimum: EdgeInsets.only(
                    top: _usesWindowsOnboardingChrome
                        ? AppTokens.desktopToolbarHeight
                        : 0,
                  ),
                  child: Center(
                    child: SingleChildScrollView(
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 620),
                        child: Padding(
                          padding: EdgeInsets.symmetric(
                            horizontal: MediaQuery.sizeOf(context).width < 600
                                ? 20
                                : 28,
                            vertical: 28,
                          ),
                          child: Ui29BPanel(
                            radius: 26,
                            padding: EdgeInsets.fromLTRB(
                              26,
                              showHero ? 22 : 14,
                              26,
                              showHero ? 22 : 14,
                            ),
                            shadows: Ui29BVisual.panelShadow(context),
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Row(
                                  children: [
                                    const P2WlanBrandMark(size: 28),
                                    const SizedBox(width: 10),
                                    Expanded(
                                      child: Text(
                                        strings.appName,
                                        style: Theme.of(context)
                                            .textTheme
                                            .titleMedium
                                            ?.copyWith(
                                              fontWeight: FontWeight.w700,
                                              letterSpacing: -.35,
                                            ),
                                      ),
                                    ),
                                    Container(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 10,
                                        vertical: 5,
                                      ),
                                      decoration: BoxDecoration(
                                        color: Ui29BVisual.accent(context)
                                            .withValues(alpha: .11),
                                        borderRadius: BorderRadius.circular(
                                          999,
                                        ),
                                        border: Border.all(
                                          color: Ui29BVisual.accent(context)
                                              .withValues(alpha: .26),
                                        ),
                                      ),
                                      child: Text(
                                        '${_visibleSteps.contains(step) ? _visibleSteps.indexOf(step) + 1 : _visibleSteps.length} / ${_visibleSteps.length}',
                                        style: TextStyle(
                                          color: Ui29BVisual.accent(context),
                                          fontSize: 11.5,
                                          fontWeight: FontWeight.w700,
                                          fontFeatures:
                                              AppTokens.tabularFontFeatures,
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                                if (showHero) ...[
                                  const SizedBox(height: 12),
                                  const SizedBox(
                                    height: 74,
                                    child: Center(
                                      child: P2WlanDoubleRing(
                                        width: 74 * (450 / 205),
                                        height: 74,
                                        state: P2WlanDoubleRingState.connecting,
                                        progress: 1,
                                        showNodes: false,
                                      ),
                                    ),
                                  ),
                                  const SizedBox(height: 14),
                                ] else
                                  const SizedBox(height: 10),
                                Semantics(
                                  header: true,
                                  child: Text(
                                    strings.onboardingTitle,
                                    style: Theme.of(context)
                                        .textTheme
                                        .headlineSmall,
                                  ),
                                ),
                                const SizedBox(height: AppTokens.space6),
                                Text(
                                  strings.onboardingSubtitle,
                                  style: Theme.of(context).textTheme.bodyMedium
                                      ?.copyWith(
                                        color: P2WlanColors.of(context)
                                            .textSecondary,
                                      ),
                                ),
                                const SizedBox(height: AppTokens.space24),
                                _OnboardingStepper(
                                  model: _model,
                                  step: step,
                                  visible: _visibleSteps,
                                  facts: facts,
                                  permissionGranted: facts.permissionGranted,
                                ),
                                const SizedBox(height: AppTokens.space24),
                                _StepBody(
                                  step: step,
                                  strings: strings,
                                  busy: _busy || preflightProgress,
                                  preflight: _preflight,
                                ),
                                if (retryPreflight) ...[
                                  const SizedBox(height: AppTokens.space8),
                                  Semantics(
                                    liveRegion: true,
                                    child: Text(
                                      '${strings.platformPermissions}: ${strings.unavailable}',
                                      key: const Key(
                                        'onboarding-preflight-unavailable',
                                      ),
                                    ),
                                  ),
                                ],
                                if (step == OnboardingStep.virtualIp) ...[
                                  const SizedBox(height: AppTokens.space16),
                                  ValueListenableBuilder<int>(
                                    valueListenable: _waitSeconds,
                                    builder: (context, seconds, _) =>
                                        _WaitingForIpProgress(seconds: seconds),
                                  ),
                                ],
                                if (_error != null) ...[
                                  const SizedBox(height: AppTokens.space16),
                                  Semantics(
                                    liveRegion: true,
                                    child: Text(
                                      _error!,
                                      style: TextStyle(
                                        color: P2WlanColors.of(context)
                                            .dangerText,
                                      ),
                                    ),
                                  ),
                                ],
                                const SizedBox(height: AppTokens.space24),
                                if (retryPreflight)
                                  SizedBox(
                                    width: double.infinity,
                                    child: FilledButton.icon(
                                      key: const Key(
                                        'onboarding-retry-preflight',
                                      ),
                                      onPressed: _busy || _checkingPermissions
                                          ? null
                                          : _refreshPreflight,
                                      icon:
                                          _checkingPermissions &&
                                              !MediaQuery.disableAnimationsOf(
                                                context,
                                              )
                                          ? const SizedBox.square(
                                              dimension: 16,
                                              child: CircularProgressIndicator(
                                                strokeWidth: 2,
                                              ),
                                            )
                                          : const Icon(
                                              Icons.refresh_rounded,
                                              size: 18,
                                            ),
                                      label: Text(
                                        _checkingPermissions
                                            ? strings.refreshing
                                            : strings.checkAgain,
                                      ),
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
                                        // A VIP may take a moment; virtual IP step is not
                                        // skippable but we allow "keep waiting" (no-op).
                                      } else if (_model.canSkip(step)) {
                                        _completeOnce();
                                      }
                                    },
                                  ),
                                if (step != OnboardingStep.done &&
                                    (widget.onOpenConnectionSettings != null ||
                                        widget.onReauthenticate != null)) ...[
                                  const SizedBox(height: AppTokens.space12),
                                  Wrap(
                                    spacing: AppTokens.space8,
                                    runSpacing: AppTokens.space4,
                                    children: [
                                      if (widget.onOpenConnectionSettings !=
                                          null)
                                        TextButton.icon(
                                          key: const ValueKey(
                                            'onboarding-connection-settings',
                                          ),
                                          onPressed: _busy
                                              ? null
                                              : widget.onOpenConnectionSettings,
                                          icon: const Icon(
                                            Icons.settings_outlined,
                                            size: 18,
                                          ),
                                          label: Text(
                                            strings.onboardingServerOrAccount,
                                          ),
                                        ),
                                      if (step != OnboardingStep.auth &&
                                          widget.onReauthenticate != null)
                                        TextButton.icon(
                                          key: const ValueKey(
                                            'onboarding-reauthenticate',
                                          ),
                                          onPressed: _busy
                                              ? null
                                              : widget.onReauthenticate,
                                          icon: const Icon(
                                            Icons.login_rounded,
                                            size: 18,
                                          ),
                                          label: Text(strings.signInAgain),
                                        ),
                                    ],
                                  ),
                                ],
                                if (widget.onSignOut != null) ...[
                                  const SizedBox(height: AppTokens.space12),
                                  Align(
                                    alignment: Alignment.centerLeft,
                                    child: TextButton.icon(
                                      key: const Key('onboarding-sign-out'),
                                      onPressed: _busy
                                          ? null
                                          : widget.onSignOut,
                                      icon: const Icon(
                                        Icons.logout_outlined,
                                        size: 16,
                                      ),
                                      label: Text(strings.signOut),
                                    ),
                                  ),
                                ],
                              ],
                            ),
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
      },
    );
  }

  bool get _usesWindowsOnboardingChrome =>
      !kIsWeb &&
      (widget.capabilities?.platform ?? Platform.operatingSystem) == 'windows';
}

class _OnboardingStepper extends StatelessWidget {
  const _OnboardingStepper({
    required this.model,
    required this.step,
    required this.visible,
    required this.facts,
    required this.permissionGranted,
  });

  final OnboardingModel model;
  final OnboardingStep step;
  final List<OnboardingStep> visible;
  final OnboardingFacts facts;
  final bool permissionGranted;

  bool _done(OnboardingStep s) {
    switch (s) {
      case OnboardingStep.permission:
        return !model.capabilities.canRequestElevation || permissionGranted;
      case OnboardingStep.daemon:
        return facts.daemonReachable;
      case OnboardingStep.virtualIp:
        return facts.virtualIp.trim().isNotEmpty;
      case OnboardingStep.discover:
        return facts.onlinePeerCount > 0;
      case OnboardingStep.auth:
        return facts.hasCredential;
      case OnboardingStep.done:
        return true;
    }
  }

  @override
  Widget build(BuildContext context) {
    final current = step;
    final strings = AppStringsScope.of(context);
    final activeIndex = visible.indexOf(current);
    return LayoutBuilder(
      builder: (context, constraints) {
        final scale = MediaQuery.textScalerOf(context).scale(12) / 12;
        final compact = constraints.maxWidth < 400 * scale;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              spacing: AppTokens.space8,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (final (index, item) in visible.indexed)
                  Expanded(
                    child: _StepSegment(
                      number: index + 1,
                      label: _label(item, strings),
                      state: _dotState(item, current),
                      compact: compact,
                    ),
                  ),
              ],
            ),
            if (compact && activeIndex >= 0) ...[
              const SizedBox(height: AppTokens.space8),
              ExcludeSemantics(
                child: Text(
                  '${activeIndex + 1} / ${visible.length} · ${_label(step, strings)}',
                  key: const Key('onboarding-current-step'),
                  style: Theme.of(context).textTheme.labelMedium?.copyWith(
                    color: Theme.of(context).colorScheme.primary,
                    fontFeatures: AppTokens.tabularFontFeatures,
                  ),
                ),
              ),
            ],
          ],
        );
      },
    );
  }

  String _label(OnboardingStep s, AppStrings strings) {
    switch (s) {
      case OnboardingStep.permission:
        return strings.onboardingStepPermission;
      case OnboardingStep.daemon:
        return strings.onboardingStepStart;
      case OnboardingStep.virtualIp:
        return strings.onboardingStepVirtualIp;
      case OnboardingStep.discover:
        return strings.onboardingStepDiscover;
      case OnboardingStep.auth:
        return strings.signIn;
      case OnboardingStep.done:
        return strings.onboardingStepDone;
    }
  }

  _DotState _dotState(OnboardingStep s, OnboardingStep current) {
    final done = _done(s);
    if (done && s != current) return _DotState.done;
    if (s == current) return _DotState.current;
    return _DotState.pending;
  }
}

enum _DotState { pending, current, done }

class _StepSegment extends StatelessWidget {
  const _StepSegment({
    required this.number,
    required this.label,
    required this.state,
    required this.compact,
  });
  final int number;
  final String label;
  final _DotState state;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final palette = P2WlanColors.of(context);
    final active = state == _DotState.current;
    final done = state == _DotState.done;
    final accent = Ui29BVisual.accent(context);
    final brandStops = Ui29BVisual.brandStops(context);
    final color = active ? accent : palette.textSecondary;
    return Semantics(
      selected: active,
      label: '$number · $label',
      excludeSemantics: true,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            height: 3,
            decoration: BoxDecoration(
              gradient: active
                  ? LinearGradient(colors: brandStops)
                  : done
                  ? LinearGradient(
                      colors: [
                        palette.successDot,
                        brandStops.first.withValues(alpha: .7),
                      ],
                    )
                  : null,
              color: active || done ? null : palette.border,
              borderRadius: BorderRadius.circular(3),
            ),
          ),
          if (!compact) ...[
            const SizedBox(height: AppTokens.space8),
            Row(
              children: [
                if (done)
                  Icon(Icons.check_rounded, size: 14, color: color)
                else
                  Text(
                    '$number',
                    style: theme.textTheme.labelSmall?.copyWith(color: color),
                  ),
                const SizedBox(width: AppTokens.space4),
                Expanded(
                  child: Text(
                    label,
                    style: theme.textTheme.labelMedium?.copyWith(
                      color: color,
                      fontWeight: active ? FontWeight.w600 : FontWeight.w400,
                    ),
                  ),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}

class _StepBody extends StatelessWidget {
  const _StepBody({
    required this.step,
    required this.strings,
    required this.busy,
    this.preflight,
  });

  final OnboardingStep step;
  final AppStrings strings;
  final bool busy;
  final PermissionPreflight? preflight;

  @override
  Widget build(BuildContext context) {
    final (title, subtitle) = switch (step) {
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
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            if (busy && !MediaQuery.disableAnimationsOf(context)) ...[
              const SizedBox.square(
                dimension: 16,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
              const SizedBox(width: AppTokens.space10),
            ],
            Expanded(
              child: Text(
                title,
                style: Theme.of(context).textTheme.titleMedium,
              ),
            ),
          ],
        ),
        const SizedBox(height: AppTokens.space6),
        Text(
          subtitle,
          style: Theme.of(context).textTheme.bodyMedium
              ?.copyWith(color: P2WlanColors.of(context).textMuted),
        ),
        if (step == OnboardingStep.permission && preflight != null) ...[
          const SizedBox(height: AppTokens.space12),
          _PermissionSummary(preflight: preflight!),
        ],
      ],
    );
  }
}

/// Real preflight summary for the permission step: shows what the live
/// platform check found, so the user grants permission from evidence rather
/// than a blind click.
class _PermissionSummary extends StatelessWidget {
  const _PermissionSummary({required this.preflight});

  final PermissionPreflight preflight;

  @override
  Widget build(BuildContext context) {
    final c = P2WlanColors.of(context);
    final tone = preflight.bad
        ? c.dangerText
        : preflight.warn
        ? c.probing
        : c.relay;
    final strings = AppStringsScope.of(context);
    final label = preflight.satisfied
        ? strings.onboardingPermissionSatisfied
        : strings.onboardingPermissionNeeded;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(AppTokens.space12),
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(AppTokens.radiusOverlay),
        border: Border.all(color: Theme.of(context).colorScheme.outlineVariant),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.security_rounded, size: 16, color: tone),
              const SizedBox(width: AppTokens.space6),
              Expanded(
                child: Text(label, style: TextStyle(fontSize: 12, color: tone)),
              ),
            ],
          ),
          const SizedBox(height: AppTokens.space6),
          Text(
            '${preflight.canCreateTun == true
                ? strings.onboardingTunAvailable
                : preflight.canCreateTun == null
                ? strings.onboardingTunRuntimeVerify
                : strings.onboardingTunUnavailable} · ${preflight.canModifyRoutes == true
                ? strings.onboardingRoutesAvailable
                : preflight.canModifyRoutes == null
                ? strings.onboardingRoutesRuntimeVerify
                : strings.onboardingRoutesUnavailable}',
            style: TextStyle(fontSize: 12, height: 1.35, color: tone),
          ),
          const SizedBox(height: AppTokens.space6),
          Text(
            permissionRecommendedAction(strings, preflight),
            style: TextStyle(
              fontSize: 12,
              height: 1.4,
              color: P2WlanColors.of(context).textSecondary,
            ),
          ),
        ],
      ),
    );
  }
}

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
    final primary = FilledButton(
      onPressed: busy ? null : onPrimary,
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: AppTokens.space8,
          vertical: AppTokens.space4,
        ),
        child: Text(_label, textAlign: TextAlign.center),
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
          icon: busy && !MediaQuery.disableAnimationsOf(context)
              ? const SizedBox.square(
                  dimension: 16,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Icon(Icons.refresh_rounded, size: 18),
          label: Text(strings.checkAgain),
        ),
      );
    }
    return LayoutBuilder(
      builder: (context, constraints) {
        final stacked =
            constraints.maxWidth < 360 ||
            MediaQuery.textScalerOf(context).scale(14) > 18;
        if (stacked) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              primary,
              if (skippable) ...[const SizedBox(height: 8), skip],
            ],
          );
        }
        return Row(children: [if (skippable) skip, const Spacer(), primary]);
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
              Icon(
                Icons.check_circle_outline_rounded,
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
