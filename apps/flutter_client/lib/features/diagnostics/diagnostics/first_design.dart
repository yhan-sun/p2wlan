part of '../diagnostics_page.dart';

/// First-design status tile. It keeps the real DiagnosticsModel and the
/// actionable recovery widget, but removes the decorative panel frame.
class _FirstDiagnosticsStatus extends StatelessWidget {
  const _FirstDiagnosticsStatus({
    required this.model,
    required this.primary,
    required this.primaryAction,
    required this.onCopySummary,
    required this.onOpenSettings,
    required this.strings,
  });

  final DiagnosticsModel model;
  final DiagnosticIssue? primary;
  final Widget? primaryAction;
  final VoidCallback onCopySummary;
  final VoidCallback? onOpenSettings;
  final AppStrings strings;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = P2WlanColors.of(context);
    final healthy = model.overall == DiagnosticOverall.healthy;
    final controlDown =
        primary?.kind == DiagnosticIssueKind.controlDisconnected ||
        model.overall == DiagnosticOverall.unavailable;
    final title = healthy
        ? firstCopy(strings, 'healthyTitle')
        : controlDown
        ? firstCopy(strings, 'controlDownTitle')
        : primary?.title ?? model.title;
    final detail = healthy
        ? firstCopy(strings, 'healthyDetail', model.links?.online ?? 0)
        : controlDown
        ? firstCopy(strings, 'controlDownDetail')
        : primary?.detail ?? model.detail;
    final toneColor = healthy ? colors.successText : colors.warningText;
    final icon = healthy ? 'status-check' : 'status-alert';
    final action = healthy
        ? TextButton.icon(
            key: const Key('diagnostics-copy-summary'),
            onPressed: onCopySummary,
            style: TextButton.styleFrom(
              minimumSize: const Size(64, 33),
              padding: const EdgeInsets.symmetric(horizontal: 13),
              backgroundColor: colors.surfaceMuted,
              foregroundColor: colors.textPrimary,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(9),
              ),
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
            label: Text(strings.copyDiagnosticsSummary),
          )
        : primaryAction ??
              (onOpenSettings != null
                  ? TextButton.icon(
                      key: const Key('diagnostics-check-settings'),
                      onPressed: onOpenSettings,
                      style: TextButton.styleFrom(
                        minimumSize: const Size(64, 33),
                        padding: const EdgeInsets.symmetric(horizontal: 13),
                        backgroundColor: colors.surfaceMuted,
                        foregroundColor: colors.warningText,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(9),
                        ),
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      ),
                      label: Text(firstCopy(strings, 'checkSettings')),
                    )
                  : null);
    final text = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          title,
          key: const Key('diagnostics-status-title'),
          style: theme.textTheme.titleMedium?.copyWith(
            fontSize: 17,
            fontWeight: FontWeight.w600,
            height: 1.3,
            color: toneColor,
          ),
        ),
        const SizedBox(height: 5),
        Text(
          detail,
          key: const Key('diagnostics-status-detail'),
          style: theme.textTheme.bodySmall?.copyWith(
            fontSize: 13,
            height: 1.45,
            color: colors.textSecondary,
          ),
        ),
      ],
    );
    return LayoutBuilder(
      builder: (context, constraints) {
        final large = MediaQuery.textScalerOf(context).scale(13) > 18;
        final showEmblem = constraints.maxWidth >= 500 && !large;
        final stacked = constraints.maxWidth < 540 || large;
        final leading = Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (showEmblem) ...[
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: DesktopIcon(
                  icon,
                  key: const Key('diagnostics-status-mark'),
                  size: 31,
                  color: toneColor,
                ),
              ),
              const SizedBox(width: 13),
            ],
            Expanded(child: text),
          ],
        );
        return KeyedSubtree(
          key: const Key('diagnostics-system-status'),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 12),
            child: stacked
                ? Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      leading,
                      if (action != null) ...[
                        const SizedBox(height: AppTokens.space10),
                        Align(
                          alignment: AlignmentDirectional.centerStart,
                          child: action,
                        ),
                      ],
                    ],
                  )
                : Row(
                    crossAxisAlignment: CrossAxisAlignment.center,
                    children: [
                      Expanded(child: leading),
                      if (action != null) ...[
                        const SizedBox(width: AppTokens.space12),
                        action,
                      ],
                    ],
                  ),
          ),
        );
      },
    );
  }
}

class _FirstMoreInfoSection extends StatelessWidget {
  const _FirstMoreInfoSection({
    required this.canShowLogs,
    required this.onOpenLogs,
    required this.onOpenAdvanced,
  });

  final bool canShowLogs;
  final VoidCallback? onOpenLogs;
  final VoidCallback onOpenAdvanced;

  @override
  Widget build(BuildContext context) {
    final strings = AppStringsScope.of(context);
    final theme = Theme.of(context);
    final colors = P2WlanColors.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          firstCopy(strings, 'moreInfo'),
          style: theme.textTheme.titleMedium?.copyWith(
            fontSize: 17,
            fontWeight: FontWeight.w600,
            height: 1.3,
          ),
        ),
        const SizedBox(height: 15),
        if (canShowLogs || onOpenLogs != null)
          FirstHoverRow(
            key: const Key('diagnostics-recent-logs-row'),
            onTap: onOpenLogs,
            minHeight: 53,
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    firstCopy(strings, 'recentLogs'),
                    style: theme.textTheme.bodyMedium?.copyWith(
                      fontSize: 14,
                      height: 1.3,
                    ),
                  ),
                ),
                DesktopIcon(
                  'chevron-right',
                  size: 15,
                  color: colors.textSecondary,
                ),
              ],
            ),
          ),
      ],
    );
  }
}

class _FirstLogsPage extends StatelessWidget {
  const _FirstLogsPage({
    required this.showHeader,
    required this.logPreviewLoader,
    required this.openLogs,
    required this.onBack,
  });

  final bool showHeader;
  final Future<DiagnosticsLogPreview> Function()? logPreviewLoader;
  final Future<void> Function()? openLogs;
  final VoidCallback onBack;

  @override
  Widget build(BuildContext context) {
    final strings = AppStringsScope.of(context);
    return FirstPageScaffold(
      title: firstCopy(strings, 'recentLogs'),
      subtitle: '',
      showHeader: showHeader,
      maxWidth: diagnosticsPageMaxWidth,
      children: [
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: TextButton(
            key: const Key('diagnostics-logs-back'),
            onPressed: onBack,
            style: TextButton.styleFrom(
              padding: EdgeInsets.zero,
              minimumSize: const Size(44, 24),
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              visualDensity: VisualDensity.compact,
            ),
            child: Text(firstCopy(strings, 'backTroubleshooting')),
          ),
        ),
        const SizedBox(height: 16),
        _RecentLogsPanel(
          logPreviewLoader: logPreviewLoader,
          openLogs: openLogs,
        ),
      ],
    );
  }
}

class _FirstSubnetAccessPage extends StatefulWidget {
  const _FirstSubnetAccessPage({
    required this.statusStore,
    required this.settingsStore,
    required this.showHeader,
    required this.stale,
    required this.onBack,
  });

  final StatusStore statusStore;
  final SettingsStore? settingsStore;
  final bool showHeader;
  final bool stale;
  final VoidCallback onBack;

  @override
  State<_FirstSubnetAccessPage> createState() => _FirstSubnetAccessPageState();
}

class _FirstSubnetAccessPageState extends State<_FirstSubnetAccessPage> {
  Timer? _expiry;
  bool _expired = false;

  @override
  void dispose() {
    _expiry?.cancel();
    super.dispose();
  }

  void _armExpiry(SubnetRoutingSnapshot? route) {
    _expiry?.cancel();
    _expired = false;
    if (route == null || route.state != SubnetRoutingState.active) return;
    if (route.remaining <= Duration.zero) {
      _expired = true;
      return;
    }
    _expiry = Timer(route.remaining, () {
      if (mounted) setState(() => _expired = true);
    });
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([
        widget.statusStore,
        widget.statusStore.refreshActivity,
      ]),
      builder: (context, _) {
        final strings = AppStringsScope.of(context);
        final theme = Theme.of(context);
        final colors = P2WlanColors.of(context);
        final snapshot = widget.statusStore.snapshot;
        final route = snapshot?.subnetRouting;
        final snapshotStale =
            widget.stale ||
            !widget.statusStore.healthReachable ||
            widget.statusStore.snapshotStale ||
            widget.statusStore.statusSnapshotTimedOut;
        if (route?.state == SubnetRoutingState.active) _armExpiry(route);
        final status = _subnetStatus(
          strings,
          snapshot,
          route,
          snapshotStale: snapshotStale,
          expired: _expired,
        );
        final gateway = route == null || route.isGateway
            ? null
            : snapshot!.peers
                  .where((p) => p.nodeId == route.gatewayDeviceId)
                  .firstOrNull;
        final gatewayName = route == null
            ? '—'
            : route.isGateway
            ? (widget.settingsStore?.settings.deviceName.trim().isNotEmpty ==
                      true
                  ? redactSensitive(
                      widget.settingsStore!.settings.deviceName.trim(),
                    )
                  : '—')
            : gateway == null
            ? '—'
            : redactSensitive(gateway.displayName);
        final prefix = route?.prefix == null || route!.prefix!.isEmpty
            ? '—'
            : route.prefix!;
        return FirstPageScaffold(
          title: strings.subnetRouting,
          subtitle: '',
          showHeader: widget.showHeader,
          maxWidth: diagnosticsPageMaxWidth,
          actions: [
            TextButton(
              key: const Key('diagnostics-subnet-refresh'),
              onPressed: widget.statusStore.refresh,
              style: TextButton.styleFrom(
                minimumSize: const Size(64, 33),
                padding: const EdgeInsets.symmetric(horizontal: 13),
                backgroundColor: colors.surfaceMuted,
                foregroundColor: colors.textPrimary,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(9),
                ),
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
              child: Text(strings.refresh),
            ),
          ],
          children: [
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: TextButton(
                key: const Key('diagnostics-subnet-back'),
                onPressed: widget.onBack,
                style: TextButton.styleFrom(
                  padding: EdgeInsets.zero,
                  minimumSize: const Size(44, 24),
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  visualDensity: VisualDensity.compact,
                ),
                child: Text(firstCopy(strings, 'backTroubleshooting')),
              ),
            ),
            const SizedBox(height: 20),
            Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                DesktopIcon(
                  'network',
                  size: 24,
                  color: theme.colorScheme.primary,
                ),
                const SizedBox(width: 13),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        firstCopy(strings, 'personalNetwork'),
                        style: theme.textTheme.titleMedium?.copyWith(
                          fontSize: 17,
                          fontWeight: FontWeight.w600,
                          height: 1.3,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        firstCopy(strings, 'personalNetworkDetail'),
                        style: theme.textTheme.bodySmall?.copyWith(
                          fontSize: 13,
                          color: colors.textSecondary,
                          height: 1.4,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: AppTokens.space12),
                _subnetStateMark(context, status),
              ],
            ),
            const SizedBox(height: 49),
            Text(
              firstCopy(strings, 'remoteSubnet'),
              style: theme.textTheme.titleMedium?.copyWith(
                fontSize: 17,
                fontWeight: FontWeight.w600,
                height: 1.3,
              ),
            ),
            const SizedBox(height: 14),
            _subnetRow(context, firstCopy(strings, 'subnetPrefix'), prefix),
            _subnetRow(context, firstCopy(strings, 'gateway'), gatewayName),
            _subnetRow(
              context,
              firstCopy(strings, 'routingAndLease'),
              null,
              state: status,
            ),
            const SizedBox(height: 12),
            Text(
              firstCopy(strings, 'subnetDisclaimer'),
              style: theme.textTheme.bodySmall?.copyWith(
                fontSize: 13,
                height: 1.45,
                color: colors.textSecondary,
              ),
            ),
            if (route == null || snapshot == null)
              Padding(
                padding: const EdgeInsets.only(top: AppTokens.space12),
                child: Text(
                  route == null
                      ? strings.subnetUnavailableUnknownDetail
                      : strings.subnetStaleDetail,
                  style: theme.textTheme.bodySmall?.copyWith(
                    fontSize: 13,
                    height: 1.45,
                    color: colors.textSecondary,
                  ),
                ),
              ),
          ],
        );
      },
    );
  }

  Widget _subnetRow(
    BuildContext context,
    String label,
    String? value, {
    _SubnetView? state,
  }) {
    final theme = Theme.of(context);
    final colors = P2WlanColors.of(context);
    return ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 53),
      child: Row(
        children: [
          Expanded(
            child: Text(
              label,
              style: theme.textTheme.bodyMedium?.copyWith(fontSize: 14),
            ),
          ),
          const SizedBox(width: AppTokens.space12),
          Expanded(
            child: Align(
              alignment: AlignmentDirectional.centerEnd,
              child: state != null
                  ? _subnetStateMark(context, state)
                  : Text(
                      value ?? '—',
                      textAlign: TextAlign.end,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        fontSize: 13,
                        color: colors.textSecondary,
                        fontFeatures: AppTokens.tabularFontFeatures,
                      ),
                    ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _subnetStateMark(BuildContext context, _SubnetView status) {
    final colors = P2WlanColors.of(context);
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (status.dot) ...[
          Container(
            width: 7,
            height: 7,
            decoration: BoxDecoration(
              color: status.color == colors.successText
                  ? colors.successDot
                  : status.color,
              shape: BoxShape.circle,
            ),
          ),
          const SizedBox(width: 7),
        ],
        Text(
          status.label,
          key: const Key('diagnostics-subnet-state'),
          style: TextStyle(
            fontSize: 13,
            fontWeight: FontWeight.w500,
            color: status.color,
          ),
        ),
      ],
    );
  }

  _SubnetView _subnetStatus(
    AppStrings strings,
    DiagnosticsSnapshot? snapshot,
    SubnetRoutingSnapshot? route, {
    required bool snapshotStale,
    required bool expired,
  }) {
    final colors = P2WlanColors.of(context);
    if (route == null || snapshot == null) {
      return _SubnetView(strings.unavailable, colors.textSecondary, false);
    }
    final health = snapshot.health;
    if (snapshotStale || !snapshot.hasFreshPeerSnapshot) {
      return _SubnetView(strings.stale, colors.warningText, false);
    }
    if (route.state == SubnetRoutingState.active) {
      if (expired ||
          route.remaining <= Duration.zero ||
          health.reauthRequired ||
          !health.deviceLeaseHealthy) {
        return _SubnetView(strings.stale, colors.warningText, false);
      }
      final gateway = route.isGateway
          ? null
          : snapshot.peers
                .where((p) => p.nodeId == route.gatewayDeviceId)
                .firstOrNull;
      if (!route.isGateway && (gateway == null || !gateway.online)) {
        return _SubnetView(
          gateway == null ? strings.stale : strings.offline,
          colors.warningText,
          false,
        );
      }
      return _SubnetView(strings.subnetActive, colors.successText, true);
    }
    return switch (route.state) {
      SubnetRoutingState.waiting => _SubnetView(
        strings.subnetWaiting,
        colors.textSecondary,
        false,
      ),
      SubnetRoutingState.off => _SubnetView(
        strings.subnetDisabled,
        colors.textSecondary,
        false,
      ),
      SubnetRoutingState.unsupported => _SubnetView(
        strings.subnetUnsupported,
        colors.textSecondary,
        false,
      ),
      SubnetRoutingState.unavailable => _SubnetView(
        strings.subnetUnavailable,
        colors.warningText,
        false,
      ),
      SubnetRoutingState.conflict => _SubnetView(
        strings.routeConflict,
        colors.warningText,
        false,
      ),
      SubnetRoutingState.offline => _SubnetView(
        strings.offline,
        colors.warningText,
        false,
      ),
      SubnetRoutingState.permissionError => _SubnetView(
        strings.subnetPermission,
        colors.dangerText,
        false,
      ),
      SubnetRoutingState.stale => _SubnetView(
        strings.stale,
        colors.warningText,
        false,
      ),
      SubnetRoutingState.active => _SubnetView(
        strings.subnetActive,
        colors.successText,
        true,
      ),
    };
  }
}

class _SubnetView {
  const _SubnetView(this.label, this.color, this.dot);
  final String label;
  final Color color;
  final bool dot;
}
