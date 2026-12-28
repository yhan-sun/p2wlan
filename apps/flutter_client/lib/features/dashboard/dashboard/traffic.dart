part of '../dashboard_page.dart';

/// Disconnected Home keeps only a quiet link when saved history exists.
class _TrafficHistoryEntry extends StatelessWidget {
  const _TrafficHistoryEntry({
    required this.statusStore,
    required this.selectedId,
    this.topSpacing = 0,
  });
  final StatusStore statusStore;
  final String? selectedId;
  final double topSpacing;

  @override
  Widget build(BuildContext context) {
    final history = TrafficHistoryScope.maybeOf(context);
    if (history == null) return const SizedBox.shrink();
    final scopes = _trafficScopes(
      NetworkOverview.read(statusStore),
      selectedId,
    );
    final saved = history.store.summary(
      settings: history.settings,
      networkId: _trafficNetworkId(scopes, selectedId, statusStore),
    );
    if (saved == null) return const SizedBox.shrink();
    final strings = AppStringsScope.of(context);
    return Padding(
      padding: EdgeInsets.only(top: topSpacing),
      child: Align(
        alignment: AlignmentDirectional.centerStart,
        child: TextButton.icon(
          key: const Key('home-traffic-history-entry'),
          onPressed: () => showDialog<void>(
            context: context,
            animationStyle: AppMotion.dialogStyleOf(context),
            builder: (_) => AppStringsScope(
              strings: strings,
              child: _TrafficDetailsDialog(
                statusStore: statusStore,
                selectedId: selectedId,
              ),
            ),
          ),
          icon: const Icon(Icons.history_rounded, size: 18),
          label: Text(
            '${strings.trafficViewHistory} · ${formatOptionalBytes(saved.counters.totalBytes)}',
          ),
        ),
      ),
    );
  }
}

class _TrafficOverviewSection extends StatelessWidget {
  const _TrafficOverviewSection({
    required this.statusStore,
    required this.selectedId,
  });
  final StatusStore statusStore;
  final String? selectedId;

  @override
  Widget build(BuildContext context) {
    final strings = AppStringsScope.of(context);
    final scopes = _trafficScopes(
      NetworkOverview.read(statusStore),
      selectedId,
    );
    final counters = _scopeCounters(scopes);
    final history = TrafficHistoryScope.maybeOf(context);
    final networkId = _trafficNetworkId(scopes, selectedId, statusStore);
    final saved = history?.store.summary(
      settings: history.settings,
      networkId: networkId,
    );
    final muted = Theme.of(context).colorScheme.onSurfaceVariant;
    return _DashboardSectionSurface(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  strings.trafficUsage,
                  style: Theme.of(context).textTheme.titleSmall
                      ?.copyWith(fontWeight: FontWeight.w600),
                ),
              ),
              TextButton.icon(
                key: const Key('home-traffic-details'),
                onPressed: () => showDialog<void>(
                  context: context,
                  animationStyle: AppMotion.dialogStyleOf(context),
                  builder: (_) => AppStringsScope(
                    strings: strings,
                    child: _TrafficDetailsDialog(
                      statusStore: statusStore,
                      selectedId: selectedId,
                    ),
                  ),
                ),
                style: TextButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                ),
                label: Text(strings.trafficDetailsAction),
                icon: const Icon(Icons.chevron_right_rounded, size: 17),
                iconAlignment: IconAlignment.end,
              ),
            ],
          ),
          if (scopes.length == 1 &&
              scopes.single.isPrimary &&
              (scopes.single.isRunning ||
                  (scopes.single.state == NetworkDisplayState.stale &&
                      scopes.single.snapshot != null)))
            _NetworkActivity(
              scope: scopes.single,
              store: statusStore,
              rate: _scopeRate(scopes.single, statusStore),
            ),
          const SizedBox(height: AppTokens.space6),
          TrafficTotals(counters: counters, keyPrefix: 'home-traffic-current'),
          const SizedBox(height: AppTokens.space8),
          Wrap(
            spacing: 12,
            runSpacing: 6,
            children: [
              Text(
                scopes.any((scope) => !scope.isRunning)
                    ? strings.trafficLastRecordedShort
                    : strings.trafficCurrentDeviceRecords,
                style: TextStyle(color: muted, fontSize: 12),
              ),
              if (history != null)
                Text(
                  '${strings.trafficSavedTotal}  ${formatOptionalBytes(saved?.counters.totalBytes)}',
                  key: const Key('home-traffic-history-total'),
                  style: TextStyle(
                    color: history.store.error == null
                        ? muted
                        : P2WlanColors.of(context).warningText,
                    fontSize: 12,
                    fontWeight: FontWeight.w500,
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }
}

List<NetworkScopeSnapshot> _trafficScopes(
  NetworkOverview overview,
  String? selectedId,
) => overview
    .selected(selectedId)
    .where(
      (scope) =>
          !scope.isPrimary || scope.snapshot != null || !overview.hasRooms,
    )
    .toList(growable: false);

TrafficCounters _scopeCounters(List<NetworkScopeSnapshot> scopes) =>
    TrafficCounters.combine([
      for (final scope in scopes)
        if (scope.snapshot case final snapshot?)
          TrafficCounters.fromSnapshot(snapshot)
        else
          const TrafficCounters(),
    ]);

String? _trafficNetworkId(
  List<NetworkScopeSnapshot> scopes,
  String? selectedId,
  StatusStore store,
) {
  if (selectedId == null) return null;
  if (selectedId.startsWith('room:')) return selectedId.substring(5);
  if (scopes.length == 1) {
    return scopes.single.snapshot?.networkId ??
        scopes.single.roomId ??
        store.settingsStore.settings.networkId;
  }
  // A removed selected room must never broaden into all-network history.
  return selectedId == NetworkOverview.primaryScopeId
      ? store.settingsStore.settings.networkId
      : '';
}

PeerTransferRate? _scopeRate(NetworkScopeSnapshot scope, StatusStore store) {
  if (!scope.isPrimary || !scope.isRunning || scope.snapshot == null) {
    return null;
  }
  final peers = scope.peers
      .where((item) => item.online)
      .toList(growable: false);
  if (peers.isEmpty) return null;
  final rates = store.peerDirectionalTransferRates;
  if (peers.any((item) => rates[item.peer.nodeId] == null)) return null;
  return PeerTransferRate(
    uploadBytesPerSecond: peers.fold(
      0,
      (sum, item) => sum + rates[item.peer.nodeId]!.uploadBytesPerSecond,
    ),
    downloadBytesPerSecond: peers.fold(
      0,
      (sum, item) => sum + rates[item.peer.nodeId]!.downloadBytesPerSecond,
    ),
  );
}

class _TrafficDetailsDialog extends StatelessWidget {
  const _TrafficDetailsDialog({
    required this.statusStore,
    required this.selectedId,
  });
  final StatusStore statusStore;
  final String? selectedId;

  @override
  Widget build(BuildContext context) {
    final strings = AppStringsScope.of(context);
    final muted = Theme.of(context).colorScheme.onSurfaceVariant;
    return Dialog(
      insetPadding: const EdgeInsets.all(16),
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxWidth: 660,
          maxHeight: MediaQuery.sizeOf(context).height * .88,
        ),
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      strings.trafficDetails,
                      style: const TextStyle(
                        fontSize: 20,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  IconButton(
                    onPressed: () => Navigator.of(context).pop(),
                    tooltip: strings.close,
                    icon: const Icon(Icons.close_rounded),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Flexible(
                child: SingleChildScrollView(
                  child: AnimatedBuilder(
                    animation: Listenable.merge([
                      statusStore,
                      statusStore.parallelRooms,
                      statusStore.settingsStore,
                    ]),
                    builder: (context, _) {
                      final scopes = _trafficScopes(
                        NetworkOverview.read(statusStore),
                        selectedId,
                      );
                      return Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Text(
                            strings.trafficCurrentRecords,
                            style: const TextStyle(
                              fontSize: 14,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          const SizedBox(height: 12),
                          TrafficTotals(
                            counters: _scopeCounters(scopes),
                            keyPrefix: 'traffic-detail-current',
                          ),
                          const SizedBox(height: 12),
                          Text(
                            strings.trafficResetNotice,
                            style: TextStyle(
                              fontSize: 12,
                              height: 1.5,
                              color: muted,
                            ),
                          ),
                          const SizedBox(height: 20),
                          TrafficHistorySection(
                            networkId: _trafficNetworkId(
                              scopes,
                              selectedId,
                              statusStore,
                            ),
                          ),
                          const SizedBox(height: 20),
                          const Divider(),
                          const SizedBox(height: 12),
                          Text(
                            scopes.length > 1
                                ? strings.trafficByNetwork
                                : strings.trafficConnectionInfo,
                            style: const TextStyle(
                              fontSize: 14,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          for (final scope in scopes) ...[
                            const SizedBox(height: 14),
                            _NetworkTrafficDetail(
                              scope: scope,
                              statusStore: statusStore,
                              showCounters: scopes.length > 1,
                            ),
                          ],
                          const SizedBox(height: 16),
                          Text(
                            strings.trafficHistoryDisclaimer,
                            style: TextStyle(
                              fontSize: 12,
                              height: 1.5,
                              color: muted,
                            ),
                          ),
                        ],
                      );
                    },
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _NetworkTrafficDetail extends StatelessWidget {
  const _NetworkTrafficDetail({
    required this.scope,
    required this.statusStore,
    required this.showCounters,
  });
  final NetworkScopeSnapshot scope;
  final StatusStore statusStore;
  final bool showCounters;

  @override
  Widget build(BuildContext context) {
    final strings = AppStringsScope.of(context);
    final rate = _scopeRate(scope, statusStore);
    final colors = P2WlanColors.of(context);
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: colors.surfaceMuted,
        borderRadius: BorderRadius.circular(10),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Wrap(
            spacing: 12,
            runSpacing: 4,
            children: [
              Text(
                networkScopeLabel(strings, scope),
                style: const TextStyle(fontWeight: FontWeight.w600),
              ),
              Text(
                networkDisplayStateLabel(strings, scope.state),
                style: TextStyle(color: colors.textSecondary, fontSize: 12),
              ),
            ],
          ),
          const SizedBox(height: 12),
          if (showCounters) ...[
            TrafficTotals(
              counters: scope.snapshot == null
                  ? const TrafficCounters()
                  : TrafficCounters.fromSnapshot(scope.snapshot!),
              keyPrefix: 'traffic-network-${scope.id}',
            ),
            const SizedBox(height: 12),
          ],
          Wrap(
            spacing: 16,
            runSpacing: 8,
            children: [
              Text(
                '${strings.trafficUploadRate}  ${formatTransferRate(rate?.uploadBytesPerSecond)}',
              ),
              Text(
                '${strings.trafficDownloadRate}  ${formatTransferRate(rate?.downloadBytesPerSecond)}',
              ),
              Text(
                '${strings.trafficServiceUptime}  ${formatElapsedTime(scope.isRunning ? scope.snapshot?.reportedUptimeMs : null, strings: strings)}',
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _TrafficDetailsView extends StatelessWidget {
  const _TrafficDetailsView({
    required this.statusStore,
    required this.selectedId,
    required this.showHeader,
    required this.scrollController,
    required this.onScopeChanged,
    required this.onBack,
  });

  final StatusStore statusStore;
  final String? selectedId;
  final bool showHeader;
  final ScrollController scrollController;
  final ValueChanged<String?> onScopeChanged;
  final VoidCallback onBack;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([
        statusStore,
        statusStore.settingsStore,
        statusStore.parallelRooms,
      ]),
      builder: (context, _) {
        final strings = AppStringsScope.of(context);
        final overview = NetworkOverview.read(statusStore);
        final id = overview.selected(selectedId).isEmpty ? null : selectedId;
        final scopes = _trafficScopes(overview, id);
        final counters = _scopeCounters(scopes);
        final rate = scopes.length == 1
            ? _scopeRate(scopes.single, statusStore)
            : null;
        final activityScope = scopes.length == 1 ? scopes.single : null;
        final showActivity =
            activityScope != null &&
            activityScope.isPrimary &&
            (activityScope.isRunning ||
                (activityScope.state == NetworkDisplayState.stale &&
                    activityScope.snapshot != null));
        final history = TrafficHistoryScope.maybeOf(context);
        final saved = history?.store.summary(
          settings: history.settings,
          networkId: _trafficNetworkId(scopes, id, statusStore),
        );
        final selector = overview.hasRooms
            ? NetworkScopePicker(
                overview: overview,
                selectedId: id,
                onChanged: onScopeChanged,
                inline: true,
              )
            : Align(
                alignment: AlignmentDirectional.centerEnd,
                child: Container(
                  key: const Key('traffic-network-selector'),
                  height: 33,
                  width: 142,
                  padding: const EdgeInsets.symmetric(horizontal: 13),
                  decoration: BoxDecoration(
                    color: P2WlanColors.of(context).surfaceMuted,
                    borderRadius: BorderRadius.circular(9),
                  ),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          strings.homeMainNetwork,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ),
                      Icon(
                        Icons.keyboard_arrow_down_rounded,
                        size: 16,
                        color: P2WlanColors.of(context).textSecondary,
                      ),
                    ],
                  ),
                ),
              );
        return FirstPageScaffold(
          scrollController: scrollController,
          title: strings.trafficDetails,
          subtitle: '',
          showHeader: showHeader,
          maxWidth: AppTokens.desktopPageMaxWidth,
          actions: [selector],
          children: [
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: TextButton(
                key: const Key('traffic-details-back'),
                onPressed: onBack,
                style: TextButton.styleFrom(
                  padding: EdgeInsets.zero,
                  minimumSize: const Size(44, 24),
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  visualDensity: VisualDensity.compact,
                ),
                child: Text(firstCopy(strings, 'backHome')),
              ),
            ),
            const SizedBox(height: 14),
            _FirstTrafficStats(
              title: firstCopy(strings, 'currentSession'),
              keyPrefix: 'traffic-current',
              counters: counters,
            ),
            const SizedBox(height: 28),
            Wrap(
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text(
                  firstCopy(strings, 'realtimeRate'),
                  style: Theme.of(context).textTheme.titleMedium
                      ?.copyWith(fontSize: 17, fontWeight: FontWeight.w600),
                ),
                Text(
                  strings.homeTrafficLastMinute,
                  style: TextStyle(
                    fontSize: 13,
                    color: P2WlanColors.of(context).textSecondary,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            if (showActivity)
              _NetworkActivity(
                key: ValueKey('first-details-activity-${activityScope.id}'),
                scope: activityScope,
                store: statusStore,
                rate: rate,
                detailsDesign: true,
                chartHeight: 176,
              )
            else
              Padding(
                padding: const EdgeInsets.symmetric(
                  vertical: AppTokens.space10,
                ),
                child: Text(
                  firstCopy(strings, 'awaitingSamples'),
                  key: const Key('traffic-details-pending'),
                  style: TextStyle(
                    fontSize: 13,
                    color: P2WlanColors.of(context).textSecondary,
                  ),
                ),
              ),
            const SizedBox(height: 28),
            _FirstTrafficStats(
              title: strings.trafficSavedTotal,
              keyPrefix: 'traffic-history',
              counters: saved?.counters,
            ),
            if (history?.store.error != null)
              Padding(
                padding: const EdgeInsets.only(top: 5),
                child: Text(
                  history!.store.error == 'traffic_history_capacity'
                      ? strings.trafficHistoryFull
                      : history.store.loaded
                      ? strings.trafficHistoryWriteFailed
                      : strings.trafficHistoryReadFailed,
                  style: TextStyle(
                    color: P2WlanColors.of(context).warningText,
                    fontSize: 12,
                  ),
                ),
              ),
          ],
        );
      },
    );
  }
}

class _FirstTrafficStats extends StatelessWidget {
  const _FirstTrafficStats({
    required this.title,
    required this.keyPrefix,
    required this.counters,
  });

  final String title;
  final String keyPrefix;
  final TrafficCounters? counters;

  @override
  Widget build(BuildContext context) {
    final strings = AppStringsScope.of(context);
    final theme = Theme.of(context);
    final colors = P2WlanColors.of(context);
    final items = [
      ('upload', strings.trafficUploaded, counters?.uploadBytes),
      ('download', strings.trafficDownloaded, counters?.downloadBytes),
      ('total', firstCopy(strings, 'total'), counters?.totalBytes),
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          title,
          style: theme.textTheme.titleMedium?.copyWith(
            fontSize: 17,
            fontWeight: FontWeight.w600,
            height: 1.3,
          ),
        ),
        const SizedBox(height: AppTokens.space12),
        LayoutBuilder(
          builder: (context, constraints) {
            final wide = constraints.maxWidth >= 360;
            final children = [
              for (final item in items)
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      item.$2,
                      style: TextStyle(
                        fontSize: 13,
                        color: colors.textSecondary,
                      ),
                    ),
                    const SizedBox(height: 9),
                    Text(
                      formatOptionalBytes(item.$3),
                      key: ValueKey('$keyPrefix-${item.$1}'),
                      style: const TextStyle(
                        fontSize: 24,
                        fontWeight: FontWeight.w500,
                        height: 1.2,
                        letterSpacing: -0.7,
                        fontFeatures: AppTokens.tabularFontFeatures,
                      ),
                    ),
                  ],
                ),
            ];
            if (!wide) {
              return Wrap(
                spacing: 16,
                runSpacing: 12,
                children: [
                  for (final c in children) SizedBox(width: 120, child: c),
                ],
              );
            }
            return Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (var i = 0; i < children.length; i++)
                  Expanded(child: children[i]),
              ],
            );
          },
        ),
      ],
    );
  }
}
