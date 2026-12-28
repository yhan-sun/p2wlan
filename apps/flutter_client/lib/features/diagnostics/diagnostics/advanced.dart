part of '../diagnostics_page.dart';

/// Progressive disclosure for the technical section. Defaults to collapsed;
/// the open state lives only in the page state, never persisted. Children are
/// only constructed when [open] is true (the page passes an empty list while
/// collapsed), so nothing inside runs until the user expands it.
class _AdvancedDisclosure extends StatelessWidget {
  const _AdvancedDisclosure({
    required this.headingKey,
    required this.focusNode,
    required this.open,
    required this.onToggle,
    required this.children,
  });

  final Key headingKey;
  final FocusNode focusNode;
  final bool open;
  final VoidCallback onToggle;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final strings = AppStringsScope.of(context);
    final theme = Theme.of(context);
    final trailingLabel = open
        ? strings.disclosureCollapse
        : strings.disclosureExpand;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Semantics(
          key: headingKey,
          container: true,
          button: true,
          expanded: open,
          child: Container(
            decoration: BoxDecoration(
              color: theme.colorScheme.surfaceContainerHighest,
              gradient: LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: [
                  theme.colorScheme.surfaceContainerHighest,
                  theme.colorScheme.surface,
                ],
              ),
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: theme.colorScheme.outlineVariant),
              boxShadow: theme.brightness == Brightness.dark
                  ? const []
                  : [
                      BoxShadow(
                        color: Colors.black.withValues(alpha: .03),
                        blurRadius: 12,
                        offset: const Offset(0, 4),
                      ),
                    ],
            ),
            clipBehavior: Clip.antiAlias,
            child: Material(
              color: Colors.transparent,
              child: InkWell(
                key: const Key('diagnostics-advanced'),
                focusNode: focusNode,
                onTap: onToggle,
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: AppTokens.space16,
                    vertical: AppTokens.space14,
                  ),
                  child: Row(
                    children: [
                      Container(
                        width: 32,
                        height: 32,
                        decoration: BoxDecoration(
                          color: theme.colorScheme.primary.withValues(
                            alpha: .10,
                          ),
                          borderRadius: BorderRadius.circular(10),
                        ),
                        alignment: Alignment.center,
                        child: Icon(
                          Icons.tune_rounded,
                          size: 18,
                          color: theme.colorScheme.primary,
                        ),
                      ),
                      const SizedBox(width: AppTokens.space12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              strings.advancedDiagnostics,
                              style: TextStyle(
                                fontSize: 15,
                                fontWeight: FontWeight.w600,
                                color: theme.colorScheme.onSurface,
                              ),
                            ),
                            const SizedBox(height: 3),
                            Text(
                              strings.advancedDiagnosticsSubtitle,
                              style: TextStyle(
                                fontSize: 12,
                                height: 1.35,
                                color: theme.colorScheme.onSurfaceVariant,
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: AppTokens.space12),
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            trailingLabel,
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                              color: theme.colorScheme.primary,
                            ),
                          ),
                          const SizedBox(width: AppTokens.space4),
                          Icon(
                            open ? Icons.expand_less : Icons.expand_more,
                            size: 20,
                            color: theme.colorScheme.primary,
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
        if (open)
          Padding(
            padding: const EdgeInsets.fromLTRB(2, 10, 2, 2),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: children,
            ),
          ),
      ],
    );
  }
}

/// Technical endpoint/runtime metrics in a compact KV layout — a quiet
/// technical runtime, not an instrumentation dashboard. Raw error strings only
/// appear here (redacted), never in the default view.
class _RuntimeDetailsPanel extends StatelessWidget {
  const _RuntimeDetailsPanel({
    required this.statusStore,
    required this.snapshot,
    required this.links,
  });

  final StatusStore statusStore;
  final DiagnosticsSnapshot? snapshot;
  final DiagnosticLinks? links;

  @override
  Widget build(BuildContext context) {
    final strings = AppStringsScope.of(context);
    final health = snapshot?.health;
    final nat = snapshot?.natProfile?.traversalType;
    final unknown = strings.componentStatusUnknown;
    final rows = <Widget>[
      _KvRow(
        label: strings.healthEndpoint,
        value: statusStore.healthReachable
            ? strings.reachable
            : strings.offline,
      ),
      if (statusStore.lastHealthError != null)
        _KvRow(
          label: strings.diagnosticsHealthEndpointError,
          value: redactSensitive(statusStore.lastHealthError!),
        ),
      _KvRow(
        label: strings.statusEndpoint,
        value: strings.endpointStatusLabel(
          statusReachable: statusStore.statusReachable,
          healthReachable: statusStore.healthReachable,
        ),
      ),
      if (statusStore.lastStatusError != null)
        _KvRow(
          label: strings.diagnosticsStatusEndpointError,
          value: redactSensitive(statusStore.lastStatusError!),
        ),
      _KvRow(
        label: strings.serviceHealth,
        value: health == null ? '—' : strings.healthStatusLabel(health.status),
      ),
      _KvRow(
        label: strings.controlConnected,
        value: strings.optionalBoolLabel(health?.controlConnected),
      ),
      _KvRow(
        label: strings.controlApiReachable,
        value: strings.optionalBoolLabel(health?.controlApiReachable),
      ),
      _KvRow(
        label: strings.deviceLeaseHealthy,
        value: strings.optionalBoolLabel(health?.deviceLeaseHealthy),
      ),
      if (health?.lastDeviceLeaseSuccessSecsAgo case final age?)
        _KvRow(
          label: strings.lastDeviceLeaseSuccess,
          value: formatDuration(Duration(seconds: age)),
        ),
      _KvRow(
        label: strings.natType,
        value: nat == null || nat == NatTraversalType.unknown
            ? unknown
            : strings.natTraversalTypeCompactLabel(nat),
      ),
      _KvRow(
        label: strings.directPaths,
        value: links?.direct.toString() ?? unknown,
      ),
      _KvRow(
        label: strings.relayPaths,
        value: links?.relay.toString() ?? unknown,
      ),
      _KvRow(
        label: switch (strings.appLanguage) {
          AppLanguage.simplifiedChinese => '抖动中位数',
          AppLanguage.traditionalChinese => '抖動中位數',
          AppLanguage.japanese => 'ジッターの中央値',
          AppLanguage.korean => '지터 중앙값',
          AppLanguage.english => 'Median jitter',
        },
        value: _diagnosticMillis(links?.medianJitter, unknown),
      ),
      // A cumulative packet counter is not a measured loss ratio.
      _KvRow(label: strings.homePacketLoss, value: unknown),
      _KvRow(
        label: strings.udpSockets,
        value: snapshot?.raw['udp_socket_count'] is int
            ? formatInt(snapshot!.udpSocketCount)
            : unknown,
      ),
      _KvRow(
        label: strings.socketPoolActive,
        value: snapshot?.raw['udp_socket_pool_active'] is bool
            ? strings.optionalBoolLabel(snapshot?.udpSocketPoolActive)
            : unknown,
      ),
      _KvRow(
        label: strings.relay,
        value: snapshot?.raw['relay_connected'] is! bool
            ? unknown
            : snapshot?.relayConnected == true
            ? strings.connected
            : strings.notConnected,
      ),
      _KvRow(
        label: strings.lastRefresh,
        value: formatDateTime(statusStore.lastFetchedAt),
      ),
      _KvRow(
        label: strings.requestDuration,
        value: formatDuration(statusStore.lastRequestDuration),
      ),
      if (statusStore.lastError != null)
        _KvRow(
          label: strings.lastError,
          value: redactSensitive(
            strings.statusMessage(statusStore.lastError) ??
                statusStore.lastError!,
          ),
        ),
      if (health?.reason != null)
        _KvRow(
          label: strings.healthReason,
          value: redactSensitive(health!.reason!),
        ),
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _AdvancedSectionHeader(title: strings.runtimeDetails),
        const SizedBox(height: AppTokens.space10),
        _AdvancedSubsection(rows: rows),
      ],
    );
  }
}

/// Support tools: the diagnostics summary copy, demoted out of the default
/// view. Everything is redacted before it reaches the clipboard.
class _SupportTools extends StatelessWidget {
  const _SupportTools({required this.statusStore});

  final StatusStore statusStore;

  @override
  Widget build(BuildContext context) {
    final strings = AppStringsScope.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _AdvancedSectionHeader(title: strings.supportTools),
        const SizedBox(height: AppTokens.space10),
        _AdvancedSubsection(
          rows: const [],
          footer: OutlinedButton.icon(
            onPressed: () => _copySummary(context, statusStore),
            icon: const Icon(Icons.copy_all_outlined, size: 17),
            label: Text(strings.copyDiagnosticsSummary),
          ),
        ),
      ],
    );
  }
}
