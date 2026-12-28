part of '../nodes_page.dart';

class _DesktopDevices extends StatelessWidget {
  const _DesktopDevices({
    required this.state,
    required this.overview,
    required this.scopes,
    required this.selectedScopeId,
    required this.allPeers,
    required this.visiblePeers,
    required this.snapshot,
    required this.settings,
    required this.canManageDevices,
    required this.showLocal,
    required this.primaryStale,
  });

  final _NodesPageState state;
  final NetworkOverview overview;
  final List<NetworkScopeSnapshot> scopes;
  final String? selectedScopeId;
  final List<NetworkPeerSnapshot> allPeers;
  final List<NetworkPeerSnapshot> visiblePeers;
  final DiagnosticsSnapshot? snapshot;
  final AppSettings settings;
  final bool canManageDevices;
  final bool showLocal;
  final bool primaryStale;

  @override
  Widget build(BuildContext context) {
    final strings = stringsOf(context);
    final colors = P2WlanColors.of(context);
    final theme = Theme.of(context);
    final query = state._searchController.text.trim();
    final canRename =
        canManageDevices &&
        settings.hasAuthenticatedConnection &&
        !isRoomNetwork(settings.networkId) &&
        snapshot?.networkId == settings.networkId &&
        state._busyPeerId == null;
    final scopePicker = overview.hasRooms
        ? state._scopePicker(overview, selectedScopeId)
        : null;
    final header = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (state.widget.showHeader) ...[
          PageHeading(
            title: strings.devices,
            subtitle: strings.shellDevicesSubtitle,
            toolbar: scopePicker,
          ),
          const SizedBox(height: AppTokens.space16),
        ] else if (scopePicker != null) ...[
          scopePicker,
          const SizedBox(height: AppTokens.space12),
        ],
        state._toolbar(allPeers, overview.hasRooms, desktop: true),
        if (!_desktopNodeFilters.contains(state._filter))
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: TextButton.icon(
              key: const Key('nodes-clear-path-filter'),
              onPressed: state._clearPeerFilter,
              icon: const Icon(Icons.close_rounded, size: 14),
              label: Text(
                '${_filterLabel(strings, state._filter)} · ${visiblePeers.length}',
              ),
            ),
          ),
        if (primaryStale) ...[
          const SizedBox(height: AppTokens.space8),
          Row(
            children: [
              Icon(
                Icons.history_rounded,
                size: AppTokens.iconSm,
                color: colors.warningText,
              ),
              const SizedBox(width: AppTokens.space8),
              Text(
                strings.stale,
                style: theme.textTheme.bodySmall!.copyWith(
                  color: colors.warningText,
                ),
              ),
            ],
          ),
        ],
        if (showLocal) ...[
          const SizedBox(height: AppTokens.space16),
          _DesktopLocalDeviceCard(
            snapshot: snapshot,
            settings: settings,
            snapshotStale: primaryStale,
            daemonReachable: state.widget.statusStore.daemonReachable,
            onEdit: () => state._editLocalNode(snapshot),
            onCopy: snapshot?.virtualIp.trim().isNotEmpty == true
                ? () => state._copy(snapshot!.virtualIp.trim(), 'local:ip')
                : null,
          ),
        ],
        if (overview.hasRooms)
          _NetworkScopesSummary(
            scopes: scopes,
            selectedId: selectedScopeId,
            onOpenRoom: state.widget.onOpenRoom,
          ),
        const SizedBox(height: AppTokens.space12),
        _DesktopCatalogHeading(
          items: allPeers,
          scopeConnections: overview.hasRooms && selectedScopeId == null,
        ),
        const SizedBox(height: AppTokens.space12),
      ],
    );
    // Empty-state actions keep distinct meanings: no devices at all points to
    // rooms/pairing; an empty search clears the query; an empty filter clears
    // the filter. Only the filtered variants share a compact notice component.
    final Widget? emptyState = allPeers.isEmpty
        ? _EmptyNetworkDevices(
            scopes: scopes,
            onOpenRooms: state.widget.onOpenRooms,
          )
        : visiblePeers.isEmpty
        ? _NodesEmptyState(
            icon: query.isNotEmpty
                ? Icons.search_off_rounded
                : Icons.filter_alt_off_rounded,
            title: query.isNotEmpty
                ? strings.noSearchResultsTitle
                : strings.noFilterResultsTitle,
            body: query.isNotEmpty
                ? strings.noSearchResultsBody
                : strings.noFilterResultsBody,
            actionLabel: query.isNotEmpty
                ? strings.clearSearch
                : strings.clearFilter,
            onAction: query.isNotEmpty
                ? state._clearPeerSearch
                : state._clearPeerFilter,
          )
        : null;
    final rowIndexes = {
      for (final (index, item) in visiblePeers.indexed) item.identity: index,
    };

    return SafeArea(
      child: LayoutBuilder(
        builder: (context, constraints) {
          final gutter = AppTokens.desktopPageGutter(constraints.maxWidth);
          final maxWidth = math.min(
            math.max(0, constraints.maxWidth - gutter * 2),
            AppTokens.desktopPageMaxWidth,
          );
          final horizontalPadding = (constraints.maxWidth - maxWidth) / 2;
          return CustomScrollView(
            controller: state._scrollController,
            slivers: [
              SliverPadding(
                padding: EdgeInsets.fromLTRB(
                  horizontalPadding,
                  AppTokens.space12,
                  horizontalPadding,
                  AppTokens.space24,
                ),
                sliver: SliverMainAxisGroup(
                  slivers: [
                    SliverToBoxAdapter(child: header),
                    if (emptyState != null)
                      SliverToBoxAdapter(child: DesktopCard(child: emptyState))
                    else
                      DecoratedSliver(
                        decoration: DesktopCard.decorationOf(context),
                        sliver: SliverPadding(
                          padding: const EdgeInsets.all(1),
                          sliver: SliverMainAxisGroup(
                            slivers: [
                              const SliverToBoxAdapter(
                                child: DesktopDeviceListHeader(catalog: true),
                              ),
                              SliverList.builder(
                                itemCount: visiblePeers.length,
                                findChildIndexCallback: (key) => switch (key) {
                                  ValueKey<String>(:final value) =>
                                    rowIndexes[value],
                                  _ => null,
                                },
                                itemBuilder: (context, index) {
                                  final item = visiblePeers[index];
                                  final peer = item.peer;
                                  return DesktopDeviceRow(
                                    key: ValueKey(item.identity),
                                    rowKey: Key(
                                      'node-row-${item.isPrimary ? peer.nodeId : item.identity}',
                                    ),
                                    item: item,
                                    catalog: true,
                                    useSharedPathIndicator: true,
                                    firstInCatalog: index == 0,
                                    lastInCatalog:
                                        index == visiblePeers.length - 1,
                                    scopeLabel: overview.hasRooms
                                        ? item.roomName ??
                                              strings.homeCurrentNetwork
                                        : null,
                                    selected:
                                        item.isPrimary &&
                                        state._selectedDesktopPeerId ==
                                            peer.nodeId,
                                    onOpen: () => state._openNetworkPeer(item),
                                    onWake: settings.hasAuthenticatedConnection
                                        ? () => state._openPeerWake(item)
                                        : null,
                                    onDiagnostics: item.isPrimary
                                        ? () => state._openPeer(
                                            peer,
                                            showDiagnostics: true,
                                          )
                                        : null,
                                    onSpeedTest:
                                        item.isPrimary &&
                                            item.current &&
                                            _canRunSpeedTest(peer)
                                        ? () => state._showSpeedTest(peer)
                                        : null,
                                    onRename:
                                        canRename &&
                                            item.isPrimary &&
                                            item.current &&
                                            item.roomId == null
                                        ? () => state._editDesktopPeer(item)
                                        : null,
                                  );
                                },
                              ),
                            ],
                          ),
                        ),
                      ),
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

class _DesktopCatalogHeading extends StatelessWidget {
  const _DesktopCatalogHeading({
    required this.items,
    required this.scopeConnections,
  });

  final List<NetworkPeerSnapshot> items;
  final bool scopeConnections;

  @override
  Widget build(BuildContext context) {
    final strings = stringsOf(context);
    final theme = Theme.of(context);
    final colors = P2WlanColors.of(context);
    final online = items.where((item) => item.online).length;
    final offline = items.where((item) => item.current && !item.online).length;
    final stale = items.length - online - offline;
    final counts = [
      strings.nodesOnlineCountTag(online),
      strings.nodesOfflineCountTag(offline),
      if (stale > 0) strings.nodesStaleCountTag(stale),
    ];
    return Wrap(
      alignment: WrapAlignment.spaceBetween,
      crossAxisAlignment: WrapCrossAlignment.center,
      spacing: AppTokens.space16,
      runSpacing: AppTokens.space4,
      children: [
        Semantics(
          header: true,
          child: Text(
            scopeConnections
                ? strings.nodesDeviceConnectionsHeader
                : strings.nodesOtherDevicesHeader,
            style: theme.textTheme.titleMedium!.copyWith(
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
        Text(
          counts.join('  ·  '),
          key: const Key('nodes-summary'),
          style: theme.textTheme.bodySmall!.copyWith(
            color: colors.textMuted,
            fontFeatures: AppTokens.tabularFontFeatures,
          ),
        ),
      ],
    );
  }
}

class _DesktopLocalDeviceCard extends StatelessWidget {
  const _DesktopLocalDeviceCard({
    required this.snapshot,
    required this.settings,
    required this.snapshotStale,
    required this.daemonReachable,
    required this.onEdit,
    required this.onCopy,
  });

  final DiagnosticsSnapshot? snapshot;
  final AppSettings settings;
  final bool snapshotStale;
  final bool daemonReachable;
  final VoidCallback onEdit;
  final VoidCallback? onCopy;

  @override
  Widget build(BuildContext context) {
    final strings = stringsOf(context);
    final theme = Theme.of(context);
    final colors = P2WlanColors.of(context);
    final primary = theme.colorScheme.primary;
    final largeText = MediaQuery.textScalerOf(context).scale(13) > 17;
    final (status, tone) = snapshotStale
        ? (strings.stale, StatusTone.warn)
        : snapshot != null
        ? snapshot!.health.controlConnected
              ? (strings.online, StatusTone.good)
              : (strings.needsAttention, StatusTone.warn)
        : daemonReachable
        ? (strings.unavailable, StatusTone.neutral)
        : (strings.offline, StatusTone.neutral);
    final platform = switch (Platform.operatingSystem) {
      'macos' => 'macOS',
      'windows' => 'Windows',
      'linux' => 'Linux',
      _ => '',
    };
    final virtualIp = dash(snapshot?.virtualIp ?? '');
    final dark = theme.brightness == Brightness.dark;
    final heroActive =
        snapshot?.health.controlConnected == true && !snapshotStale;
    final identity = Row(
      spacing: AppTokens.space12,
      children: [
        Container(
          width: 42,
          height: 42,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: [
                primary.withValues(alpha: dark ? 0.30 : 0.14),
                colors.probing.withValues(alpha: dark ? 0.16 : 0.08),
              ],
            ),
            borderRadius: BorderRadius.circular(13),
            border: Border.all(
              color: primary.withValues(alpha: dark ? 0.42 : 0.24),
            ),
          ),
          child: DesktopIcon(
            'monitor',
            size: 21,
            color: dark ? const Color(0xFF8CEEDB) : primary,
          ),
        ),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            spacing: AppTokens.space4,
            children: [
              Text(
                dash(settings.deviceName),
                maxLines: largeText ? null : 2,
                overflow: largeText ? TextOverflow.clip : TextOverflow.ellipsis,
                style: theme.textTheme.titleMedium!.copyWith(
                  fontWeight: FontWeight.w600,
                ),
              ),
              Wrap(
                spacing: AppTokens.space8,
                runSpacing: AppTokens.space2,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Text(
                    strings.thisDeviceTitle,
                    style: theme.textTheme.labelSmall!.copyWith(
                      color: primary,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  if (platform.isNotEmpty)
                    Text(
                      platform,
                      style: theme.textTheme.bodySmall!.copyWith(
                        color: colors.textMuted,
                      ),
                    ),
                  Semantics(
                    label: '${strings.virtualIp}: $virtualIp',
                    excludeSemantics: true,
                    child: Text(
                      virtualIp,
                      maxLines: largeText ? null : 1,
                      overflow: largeText
                          ? TextOverflow.clip
                          : TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall!.copyWith(
                        color: colors.textSecondary,
                        fontFeatures: AppTokens.tabularFontFeatures,
                      ),
                    ),
                  ),
                  if (onCopy != null)
                    IconButton(
                      key: const Key('node-local-copy-ip'),
                      tooltip:
                          '${strings.thisDeviceTitle} · ${strings.copyVirtualIp}',
                      onPressed: onCopy,
                      padding: EdgeInsets.zero,
                      constraints: const BoxConstraints.tightFor(
                        width: 32,
                        height: 32,
                      ),
                      style: AppButtonStyles.compactIcon(context),
                      icon: const DesktopIcon('copy', size: 14),
                    ),
                ],
              ),
            ],
          ),
        ),
      ],
    );
    final badge = StatusBadge(label: status, tone: tone, compact: true);
    final edit = OutlinedButton.icon(
      key: const Key('nodes-edit-local'),
      onPressed: onEdit,
      style: AppButtonStyles.compactOutlined(
        context,
        minWidth: 104,
        side: BorderSide(color: DesktopCard.borderOf(context)),
      ),
      icon: const DesktopIcon('pencil', size: 14),
      label: Text(strings.editDeviceButton),
    );
    return Container(
      key: const Key('nodes-local-row'),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: AlignmentDirectional.topStart,
          end: AlignmentDirectional.bottomEnd,
          colors: [
            Color.alphaBlend(
              primary.withValues(alpha: dark ? 0.18 : 0.08),
              colors.surfaceElevated,
            ),
            Color.alphaBlend(
              colors.probing.withValues(alpha: dark ? 0.10 : 0.045),
              colors.surfaceElevated,
            ),
          ],
        ),
        border: Border.all(
          color: Color.alphaBlend(
            primary.withValues(alpha: dark ? 0.28 : 0.16),
            colors.border,
          ),
        ),
        borderRadius: BorderRadius.circular(AppTokens.radiusLg),
        boxShadow: [
          BoxShadow(
            color: Color.fromARGB(dark ? 54 : 18, 11, 31, 36),
            blurRadius: 18,
            offset: const Offset(0, 6),
          ),
        ],
      ),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 44),
        child: LayoutBuilder(
          builder: (context, constraints) {
            final showRibbon = constraints.maxWidth >= 700 && !largeText;
            if (constraints.maxWidth >= 430 && !largeText) {
              return Row(
                spacing: AppTokens.space14,
                children: [
                  Expanded(child: identity),
                  badge,
                  edit,
                  if (showRibbon)
                    SizedBox(
                      width: 184,
                      height: 58,
                      child: DualRingRibbon(
                        height: 58,
                        active: heroActive,
                        compact: true,
                        semanticLabel: strings.thisDeviceTitle,
                      ),
                    ),
                ],
              );
            }
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: AppTokens.space12,
              children: [
                identity,
                if (showRibbon)
                  SizedBox(
                    height: 42,
                    child: DualRingRibbon(
                      height: 42,
                      active: heroActive,
                      compact: true,
                      semanticLabel: strings.thisDeviceTitle,
                    ),
                  ),
                Wrap(
                  alignment: WrapAlignment.spaceBetween,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  spacing: AppTokens.space16,
                  runSpacing: AppTokens.space8,
                  children: [badge, edit],
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}
