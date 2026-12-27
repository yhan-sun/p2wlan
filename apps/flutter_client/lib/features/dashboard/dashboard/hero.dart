part of '../dashboard_page.dart';

/// Mobile/web home state. These builds are remote-management clients and do
/// not own a local desktop daemon or diagnostics endpoint. Keep that boundary
/// explicit instead of rendering the desktop "service unavailable" recovery
/// state against a localhost URL that can never exist on the phone.
class _RemoteOnlyHero extends StatelessWidget {
  const _RemoteOnlyHero({this.onOpenDevices});

  final VoidCallback? onOpenDevices;

  @override
  Widget build(BuildContext context) {
    final strings = AppStringsScope.of(context);
    final theme = Theme.of(context);
    return _HeroSurface(
      visual: _ConnectionVisual.stale,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  strings.mobileModeTitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: theme.colorScheme.onSurface,
                    fontSize: 15,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              const SizedBox(width: AppTokens.space12),
              StatusBadge(
                label: strings.mobileModeBadge,
                tone: StatusTone.neutral,
              ),
            ],
          ),
          const SizedBox(height: AppTokens.space12),
          Text(
            strings.mobileModeDetail,
            style: TextStyle(
              color: theme.colorScheme.onSurfaceVariant,
              fontSize: 13,
              height: 1.45,
            ),
          ),
          if (onOpenDevices != null) ...[
            const SizedBox(height: AppTokens.space14),
            Align(
              alignment: Alignment.centerRight,
              child: OutlinedButton.icon(
                key: const Key('mobile-home-open-devices'),
                onPressed: onOpenDevices,
                icon: const Icon(Icons.devices_other_rounded, size: 17),
                label: Text(strings.mobileModeOpenDevices),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// Home hero: quiet status, Virtual IP, key metrics, and daemon recovery
/// actions. One surface — the only strong container on Home.
class _NetworkHero extends StatelessWidget {
  const _NetworkHero({
    required this.snapshot,
    required this.status,
    required this.counts,
    required this.canControlLocalDaemon,
    required this.daemonBusy,
    required this.initialProbePending,
    required this.configuredRoom,
    required this.isolatedStart,
    required this.statusStore,
    required this.onStopDaemon,
    this.onOpenRooms,
    this.issueBanner,
  });

  final DiagnosticsSnapshot? snapshot;
  final _NetworkStatus status;
  final _PeerCounts counts;
  final bool canControlLocalDaemon;
  final bool daemonBusy;
  final bool initialProbePending;
  final bool configuredRoom;
  final bool isolatedStart;
  final StatusStore statusStore;
  final Future<void> Function() onStopDaemon;
  final VoidCallback? onOpenRooms;
  final Widget? issueBanner;

  @override
  Widget build(BuildContext context) {
    final strings = AppStringsScope.of(context);
    final theme = Theme.of(context);
    final hasSnapshot = snapshot != null;
    final startupPending =
        initialProbePending &&
        (daemonBusy || status == _NetworkStatus.unavailable);

    final showStop =
        canControlLocalDaemon &&
        switch (status) {
          _NetworkStatus.healthy ||
          _NetworkStatus.degraded ||
          _NetworkStatus.stale => true,
          _ => false,
        };

    final header = hasSnapshot
        ? Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: AppTokens.space16,
            runSpacing: AppTokens.space8,
            children: [
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    status == _NetworkStatus.healthy
                        ? Icons.check_circle_outline_rounded
                        : Icons.info_outline_rounded,
                    size: 20,
                    color: status == _NetworkStatus.healthy
                        ? P2WlanColors.of(context).successText
                        : P2WlanColors.of(context).warningText,
                  ),
                  const SizedBox(width: AppTokens.space8),
                  Flexible(
                    child: Text(
                      status == _NetworkStatus.healthy
                          ? strings.homeLocalNetworkConnected
                          : status == _NetworkStatus.stale
                          ? strings.homeLastKnownConnection
                          : _networkStatusLabel(
                              strings,
                              status,
                              canControlLocalDaemon,
                            ),
                      key: const Key('home-connection-heading'),
                      style: TextStyle(
                        color: theme.colorScheme.onSurface,
                        fontSize: 16,
                        fontWeight: FontWeight.w600,
                        height: 1.35,
                      ),
                    ),
                  ),
                ],
              ),
            ],
          )
        : Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: AppTokens.space12,
            runSpacing: AppTokens.space10,
            children: [
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    Icons.hub_outlined,
                    size: 19,
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                  const SizedBox(width: AppTokens.space8),
                  Flexible(
                    child: Text(
                      strings.homeNetworkTitle,
                      style: TextStyle(
                        color: theme.colorScheme.onSurface,
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        height: 1.4,
                      ),
                    ),
                  ),
                ],
              ),
              StatusBadge(
                label: startupPending
                    ? strings.componentStatusConnecting
                    : _networkStatusLabel(
                        strings,
                        status,
                        canControlLocalDaemon,
                      ),
                tone: _networkStatusTone(status),
              ),
            ],
          );

    final showStartGuide =
        status == _NetworkStatus.stopped && canControlLocalDaemon;
    final showRoomGuide = showStartGuide && onOpenRooms != null;

    final longVirtualIp = hasSnapshot && snapshot!.virtualIp.trim().length > 15;
    final ipBlock = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (hasSnapshot) ...[
          Wrap(
            spacing: AppTokens.space12,
            runSpacing: AppTokens.space4,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              _VirtualIpBlock(
                virtualIp: snapshot!.virtualIp,
                stale: status == _NetworkStatus.stale,
              ),
            ],
          ),
          if (status == _NetworkStatus.stale) ...[
            const SizedBox(height: AppTokens.space6),
            const _StaleNote(),
          ],
        ] else ...[
          Text(
            startupPending
                ? strings.homeConnectingP2wlan
                : showRoomGuide
                ? strings.homeConnectThisDevice
                : showStartGuide
                ? strings.homeStoppedTitle
                : status == _NetworkStatus.unavailable
                ? strings.issueStatusUnavailableTitle
                : strings.homeUnavailableTitle,
            style: TextStyle(
              color: theme.colorScheme.onSurface,
              fontSize: 24,
              fontWeight: FontWeight.w700,
              height: 1.35,
            ),
          ),
          const SizedBox(height: AppTokens.space6),
          Text(
            startupPending
                ? strings.homeWaitLocalServiceReadyHint
                : showRoomGuide
                ? strings.homeChooseRoomHint
                : showStartGuide
                ? strings.homeStoppedDetail
                : status == _NetworkStatus.unavailable
                ? strings.issueStatusUnavailableDetail
                : strings.homeUnavailableDetail,
            style: TextStyle(
              color: theme.colorScheme.onSurfaceVariant,
              fontSize: 13,
              height: 1.6,
            ),
          ),
        ],
      ],
    );

    final showActions =
        canControlLocalDaemon &&
        status == _NetworkStatus.stopped &&
        issueBanner == null;
    final showPersonal =
        canControlLocalDaemon &&
        isolatedStart &&
        !showActions &&
        _showPersonalStart(statusStore) &&
        (snapshot != null || issueBanner != null);

    final visual = startupPending
        ? _ConnectionVisual.connecting
        : status == _NetworkStatus.healthy && hasSnapshot
        ? _ConnectionVisual.connected
        : status == _NetworkStatus.stale
        ? _ConnectionVisual.stale
        : status == _NetworkStatus.degraded
        ? _ConnectionVisual.attention
        : status == _NetworkStatus.unavailable
        ? _ConnectionVisual.error
        : _ConnectionVisual.offline;
    return _HeroSurface(
      emphasized: !hasSnapshot,
      visual: visual,
      preferStacked: longVirtualIp,
      top: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          header,
          const SizedBox(height: AppTokens.space8),
          ipBlock,
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (issueBanner != null) ...[
            issueBanner!,
            const SizedBox(height: AppTokens.space8),
          ],
          if (hasSnapshot && status != _NetworkStatus.stale)
            _HomeMetrics(counts: counts),
          if (showStop)
            Align(
              alignment: AlignmentDirectional.centerEnd,
              child: _StopDaemonButton(
                daemonBusy: daemonBusy,
                onStopDaemon: onStopDaemon,
              ),
            ),
          if (showActions) ...[
            const SizedBox(height: AppTokens.space16),
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: _HomeActions(
                store: statusStore,
                configuredRoom: configuredRoom,
                isolatedStart: isolatedStart,
                onOpenRooms: onOpenRooms,
              ),
            ),
          ] else if (showPersonal) ...[
            const SizedBox(height: AppTokens.space16),
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: _PersonalNetworkStart(store: statusStore),
            ),
          ],
        ],
      ),
    );
  }
}

/// The primary Home surface: quiet elevation, product color, and generous
/// spacing without the heavy default Material Card treatment.
class _HeroSurface extends StatelessWidget {
  const _HeroSurface({
    required this.child,
    this.top,
    this.emphasized = false,
    this.visual = _ConnectionVisual.connected,
    this.preferStacked = false,
  });

  final Widget child;
  final Widget? top;
  final bool emphasized;
  final _ConnectionVisual visual;
  final bool preferStacked;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = P2WlanColors.of(context);
    final dark = theme.brightness == Brightness.dark;
    final accent = _ribbonGradient(visual, theme.brightness, colors)[1];
    final List<Color> gradient;
    if (emphasized) {
      gradient = [colors.surface, colors.selectedSurface];
    } else if (visual == _ConnectionVisual.connected ||
        visual == _ConnectionVisual.connecting) {
      gradient = dark
          ? const [Color(0xFF17252A), Color(0xFF142A2D), Color(0xFF1A2538)]
          : const [Color(0xFFFFFFFF), Color(0xFFF1FAF8), Color(0xFFF2F4FF)];
    } else if (visual == _ConnectionVisual.attention) {
      gradient = [
        colors.surface,
        Color.lerp(colors.surface, colors.warningSurface, .55)!,
      ];
    } else {
      gradient = [colors.surface, colors.surfaceMuted];
    }
    return Container(
      key: const ValueKey('home-hero-card'),
      decoration: BoxDecoration(
        color: colors.surface,
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: gradient,
        ),
        borderRadius: BorderRadius.circular(AppTokens.radiusLg),
        border: Border.all(
          color:
              emphasized ||
                  visual == _ConnectionVisual.connected ||
                  visual == _ConnectionVisual.connecting
              ? accent.withValues(alpha: dark ? .32 : .16)
              : colors.border,
        ),
        boxShadow: dark ? const [] : AppTokens.shadowBorder,
      ),
      clipBehavior: Clip.antiAlias,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final scale = MediaQuery.textScalerOf(context).scale(13) / 13;
          final width = constraints.maxWidth;
          final showInlineRibbon = width >= 600 && scale <= 1.35;
          final ribbonWidth = showInlineRibbon
              ? (width * .24).clamp(132.0, 180.0).toDouble()
              : 0.0;
          // Normal phones place the ring beside the status/IP block; only
          // large text, long values, or insufficient width fall back to a
          // dedicated band above the content.
          final sideBySide =
              !showInlineRibbon &&
              top != null &&
              !preferStacked &&
              scale <= 1.35 &&
              width >= 340;
          final sideRibbonWidth = width < 380 ? 100.0 : 112.0;
          final compactRibbonWidth = width < 300 ? 104.0 : 128.0;
          final content = top == null
              ? child
              : Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    top!,
                    const SizedBox(height: AppTokens.space8),
                    child,
                  ],
                );
          Widget ring(double ringWidth) => SizedBox(
            width: ringWidth,
            height: ringWidth * 205 / 450,
            child: _ConnectionRibbon(visual: visual, compact: true),
          );
          return Stack(
            children: [
              Positioned.fill(
                child: IgnorePointer(
                  child: ExcludeSemantics(
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        gradient: RadialGradient(
                          center: const Alignment(.78, -.3),
                          radius: 1.2,
                          colors: [
                            accent.withValues(alpha: dark ? .16 : .08),
                            accent.withValues(alpha: 0),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.all(AppTokens.space16),
                child: showInlineRibbon
                    ? Row(
                        crossAxisAlignment: CrossAxisAlignment.center,
                        children: [
                          Expanded(child: content),
                          const SizedBox(width: AppTokens.space12),
                          ring(ribbonWidth),
                        ],
                      )
                    : sideBySide
                    ? Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Row(
                            crossAxisAlignment: CrossAxisAlignment.center,
                            children: [
                              Expanded(child: top!),
                              const SizedBox(width: AppTokens.space8),
                              ring(sideRibbonWidth),
                            ],
                          ),
                          const SizedBox(height: AppTokens.space8),
                          child,
                        ],
                      )
                    : Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Align(
                            alignment: AlignmentDirectional.centerEnd,
                            child: ring(compactRibbonWidth),
                          ),
                          const SizedBox(height: AppTokens.space8),
                          if (top != null) ...[
                            top!,
                            const SizedBox(height: AppTokens.space8),
                          ],
                          child,
                        ],
                      ),
              ),
            ],
          );
        },
      ),
    );
  }
}

/// Virtual IP with a stable copy target and bounded inline confirmation.
class _VirtualIpBlock extends StatefulWidget {
  const _VirtualIpBlock({
    required this.virtualIp,
    this.compact = false,
    this.stale = false,
    this.inline = false,
  });

  final String virtualIp;
  final bool compact;
  final bool stale;
  final bool inline;

  @override
  State<_VirtualIpBlock> createState() => _VirtualIpBlockState();
}

class _VirtualIpBlockState extends State<_VirtualIpBlock> {
  Timer? _resetCopy;
  var _copied = false;
  var _copyRevision = 0;

  @override
  void didUpdateWidget(covariant _VirtualIpBlock oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.virtualIp != widget.virtualIp) {
      _copyRevision++;
      _resetCopy?.cancel();
      _copied = false;
    }
  }

  @override
  void dispose() {
    _copyRevision++;
    _resetCopy?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final strings = AppStringsScope.of(context);
    final theme = Theme.of(context);
    final label = Text(
      widget.stale ? strings.homeLastRecordedVirtualIp : strings.virtualIpLabel,
      style: TextStyle(
        color: theme.colorScheme.onSurfaceVariant,
        fontSize: 12,
        fontWeight: FontWeight.w500,
      ),
    );
    final address = Semantics(
      key: const Key('home-virtual-ip-feedback'),
      button: true,
      liveRegion: _copied,
      label: strings.copyVirtualIp,
      value: _copied ? strings.copied : null,
      child: Tooltip(
        excludeFromSemantics: true,
        message: _copied ? strings.copied : strings.copyVirtualIp,
        child: Material(
          type: MaterialType.transparency,
          child: InkWell(
            key: const Key('home-virtual-ip'),
            onTap: _copy,
            borderRadius: BorderRadius.circular(AppTokens.radiusSm),
            child: ConstrainedBox(
              constraints: BoxConstraints(
                minHeight: widget.compact
                    ? AppTokens.space24
                    : AppTokens.minTouchTarget,
              ),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Flexible(
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        alignment: Alignment.centerLeft,
                        child: Text(
                          dash(widget.virtualIp),
                          maxLines: 1,
                          style: TextStyle(
                            color: theme.colorScheme.onSurface,
                            fontSize: widget.inline
                                ? 13
                                : widget.compact
                                ? 16
                                : 24,
                            fontWeight: FontWeight.w600,
                            height: 1.1,
                            fontFeatures: AppTokens.tabularFontFeatures,
                          ),
                        ),
                      ),
                    ),
                    SizedBox(
                      width: widget.compact
                          ? AppTokens.space8
                          : AppTokens.space12,
                    ),
                    AnimatedSwitcher(
                      duration: AppMotion.feedbackDurationOf(context),
                      switchInCurve: AppMotion.revealCurve,
                      switchOutCurve: AppMotion.collapseCurve,
                      layoutBuilder: AppMotion.iconLayout,
                      transitionBuilder: AppMotion.iconTransition,
                      child: Icon(
                        _copied ? Icons.check_rounded : Icons.copy_rounded,
                        key: ValueKey(_copied),
                        size: 17,
                        color: _copied
                            ? P2WlanColors.of(context).successText
                            : theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
    if (widget.inline) {
      return Wrap(
        spacing: AppTokens.space6,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [label, address],
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        label,
        SizedBox(height: widget.compact ? AppTokens.space2 : AppTokens.space6),
        address,
      ],
    );
  }

  Future<void> _copy() async {
    final revision = ++_copyRevision;
    final scope = AppNoticeScope.ownerOf(context);
    try {
      await Clipboard.setData(ClipboardData(text: widget.virtualIp));
    } on PlatformException {
      if (!mounted || revision != _copyRevision) return;
      if (scope != null && AppNoticeScope.ownerOf(context) != scope) return;
      _resetCopy?.cancel();
      setState(() => _copied = false);
      final strings = AppStringsScope.of(context);
      showAppNotice(
        context,
        scope: scope,
        content: Text(strings.copyFailedRetry),
      );
      return;
    }
    if (!mounted || revision != _copyRevision) return;
    if (scope != null && AppNoticeScope.ownerOf(context) != scope) return;
    _resetCopy?.cancel();
    setState(() => _copied = true);
    _resetCopy = Timer(AppTokens.durationCopyFeedback, () {
      if (mounted) setState(() => _copied = false);
    });
  }
}

/// Full-label stop action grouped with the local connection status. It intentionally stays
/// a text button on phones: the destructive action must remain discoverable
/// and must not collapse into an unlabeled icon at compact widths.
class _StopDaemonButton extends StatelessWidget {
  const _StopDaemonButton({
    required this.daemonBusy,
    required this.onStopDaemon,
    this.compact = false,
  });

  final bool daemonBusy;
  final Future<void> Function() onStopDaemon;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final strings = AppStringsScope.of(context);
    if (compact) {
      return _DesktopGhostDanger(
        key: const Key('dashboard-stop-button'),
        onPressed: daemonBusy ? null : onStopDaemon,
        pending: daemonBusy,
        label: daemonBusy ? strings.daemonWorking : strings.disconnectAction,
      );
    }
    return TextButton.icon(
      key: const Key('dashboard-stop-button'),
      onPressed: daemonBusy ? null : onStopDaemon,
      style: TextButton.styleFrom(
        foregroundColor: Theme.of(context).colorScheme.onSurfaceVariant,
        minimumSize: const Size(
          AppTokens.minTouchTarget,
          AppTokens.minTouchTarget,
        ),
        padding: const EdgeInsets.symmetric(horizontal: 8),
        visualDensity: VisualDensity.standard,
      ),
      icon: daemonBusy
          ? _ButtonSpinner(
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            )
          : const Icon(Icons.stop_rounded, size: 17),
      label: Text(daemonBusy ? strings.daemonWorking : strings.stopP2wlan),
    );
  }
}

/// Last-known data kept with an explicit stale note; polling stays automatic.
class _StaleNote extends StatelessWidget {
  const _StaleNote();

  @override
  Widget build(BuildContext context) {
    final strings = AppStringsScope.of(context);
    final c = P2WlanColors.of(context);
    return Wrap(
      crossAxisAlignment: WrapCrossAlignment.center,
      spacing: 7,
      runSpacing: 4,
      children: [
        Container(
          width: 7,
          height: 7,
          decoration: BoxDecoration(
            color: c.warningDot,
            shape: BoxShape.circle,
          ),
        ),
        Text(
          strings.homeStaleNote,
          style: TextStyle(
            color: c.warningText,
            fontSize: 12,
            fontWeight: FontWeight.w600,
            height: 1.2,
          ),
        ),
      ],
    );
  }
}

/// Presence and confirmed paths use distinct labels in the primary summary.
class _HomeMetrics extends StatelessWidget {
  const _HomeMetrics({required this.counts});

  final _PeerCounts counts;

  @override
  Widget build(BuildContext context) {
    final strings = AppStringsScope.of(context);
    return Wrap(
      spacing: AppTokens.space16,
      runSpacing: AppTokens.space6,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        _MetricCell(
          key: const Key('dashboard-count-online'),
          value: '${counts.online}',
          label: strings.onlineDevices,
        ),
        _MetricCell(
          key: const Key('dashboard-count-available'),
          value: '${counts.direct + counts.relay}',
          label: strings.confirmedPaths,
          tooltip: strings.confirmedPathsTooltip,
        ),
        _PathBreakdown(
          key: const Key('dashboard-count-direct'),
          value: counts.direct,
          label: strings.direct,
        ),
        _PathBreakdown(
          key: const Key('dashboard-count-relay'),
          value: counts.relay,
          label: strings.relay,
        ),
      ],
    );
  }
}

class _PathBreakdown extends StatelessWidget {
  const _PathBreakdown({super.key, required this.value, required this.label});
  final int value;
  final String label;

  @override
  Widget build(BuildContext context) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      Text(
        '$value',
        style: const TextStyle(
          fontSize: 12,
          fontWeight: FontWeight.w600,
          fontFeatures: AppTokens.tabularFontFeatures,
        ),
      ),
      const SizedBox(width: 4),
      Text(
        label,
        style: TextStyle(
          fontSize: 12,
          color: Theme.of(context).colorScheme.onSurfaceVariant,
        ),
      ),
    ],
  );
}

class _MetricCell extends StatelessWidget {
  const _MetricCell({
    super.key,
    required this.value,
    required this.label,
    this.tooltip,
  });

  final String value;
  final String label;
  final String? tooltip;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final content = Wrap(
      spacing: AppTokens.space4,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        Text(
          value,
          style: TextStyle(
            color: theme.colorScheme.onSurface,
            fontSize: 14,
            fontWeight: FontWeight.w600,
            fontFeatures: AppTokens.tabularFontFeatures,
          ),
        ),
        const SizedBox(height: 2),
        FittedBox(
          fit: BoxFit.scaleDown,
          child: Text(
            label,
            maxLines: 1,
            textAlign: TextAlign.center,
            style: TextStyle(
              color: theme.colorScheme.onSurfaceVariant,
              fontSize: 13,
              fontWeight: FontWeight.w500,
            ),
          ),
        ),
      ],
    );
    return tooltip == null
        ? content
        : Tooltip(message: tooltip!, child: content);
  }
}
