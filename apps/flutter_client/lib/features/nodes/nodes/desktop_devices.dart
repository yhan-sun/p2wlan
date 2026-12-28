part of '../nodes_page.dart';

const _directoryPageInset = 8.0;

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
    final tight = MediaQuery.textScalerOf(context).scale(13) > 17;
    final canRename =
        canManageDevices &&
        settings.hasAuthenticatedConnection &&
        !isRoomNetwork(settings.networkId) &&
        snapshot?.networkId == settings.networkId &&
        state._busyPeerId == null;
    final scopePicker = overview.hasRooms
        ? state._scopePicker(overview, selectedScopeId)
        : null;
    final scopeConnections = overview.hasRooms && selectedScopeId == null;
    final header = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (state.widget.showHeader) ...[
          PageHeading(
            title: strings.devices,
            subtitle: strings.shellDevicesSubtitle,
            toolbar: scopePicker,
          ),
          const SizedBox(height: AppTokens.space12),
        ] else if (scopePicker != null) ...[
          scopePicker,
          const SizedBox(height: AppTokens.space8),
        ],
        if (showLocal)
          _DesktopLocalDeviceRow(
            snapshot: snapshot,
            settings: settings,
            snapshotStale: primaryStale,
            daemonReachable: state.widget.statusStore.daemonReachable,
            onEdit: () => state._editLocalNode(snapshot),
            onCopy: snapshot?.virtualIp.trim().isNotEmpty == true
                ? () => state._copy(snapshot!.virtualIp.trim(), 'local:ip')
                : null,
          ),
        if (overview.hasRooms) ...[
          if (showLocal) const SizedBox(height: AppTokens.space8),
          _NetworkScopesSummary(
            scopes: scopes,
            selectedId: selectedScopeId,
            onOpenRoom: state.widget.onOpenRoom,
          ),
        ],
        if (showLocal) SizedBox(height: tight ? 14 : 24),
        _DesktopCatalogHeading(
          items: allPeers,
          scopeConnections: scopeConnections,
        ),
        if (allPeers.isNotEmpty) ...[
          SizedBox(height: tight ? 8 : 12),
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
            const SizedBox(height: AppTokens.space6),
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
          SizedBox(height: tight ? 8 : 15),
        ] else if (primaryStale) ...[
          const SizedBox(height: AppTokens.space6),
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
      ],
    );
    // Empty-state actions keep distinct meanings: no devices at all points to
    // rooms/pairing; an empty search clears the query; an empty filter clears
    // the filter. Only the filtered variants share a compact notice component.
    final Widget? emptyState = allPeers.isEmpty
        ? _EmptyNetworkDevices(
            scopes: scopes,
            onOpenRooms: state.widget.onOpenRooms,
            compact: true,
          )
        : visiblePeers.isEmpty
        ? _NodesEmptyState(
            compact: true,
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
          final gutter = constraints.maxWidth >= 760
              ? 33.0
              : AppTokens.desktopPageGutter(constraints.maxWidth);
          final maxWidth = math.min(
            math.max(0, constraints.maxWidth - gutter * 2),
            1040.0,
          );
          final horizontalPadding = (constraints.maxWidth - maxWidth) / 2;
          final splitInspector =
              state._inspector != null &&
              _hasSplitSpace(context, constraints.maxWidth);
          return CustomScrollView(
            controller: state._scrollController,
            slivers: [
              SliverPadding(
                padding: EdgeInsets.fromLTRB(
                  horizontalPadding,
                  state.widget.showHeader ? AppTokens.space12 : 0,
                  horizontalPadding,
                  AppTokens.space24,
                ),
                sliver: SliverMainAxisGroup(
                  slivers: [
                    SliverToBoxAdapter(child: header),
                    if (emptyState != null)
                      SliverToBoxAdapter(child: emptyState)
                    else
                      SliverPadding(
                        padding: EdgeInsetsDirectional.only(
                          end: splitInspector ? 351 : 0,
                        ),
                        sliver: SliverMainAxisGroup(
                          slivers: [
                            const SliverToBoxAdapter(
                              child: DesktopDeviceListHeader(
                                catalog: true,
                                flat: true,
                              ),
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
                                  flat: true,
                                  compactDirectory: splitInspector,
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

String _desktopPeerCounts(AppStrings strings, List<NetworkPeerSnapshot> items) {
  final online = items.where((item) => item.online).length;
  final offline = items.where((item) => item.current && !item.online).length;
  final stale = items.length - online - offline;
  return [
    strings.nodesOnlineCountTag(online),
    strings.nodesOfflineCountTag(offline),
    if (stale > 0) strings.nodesStaleCountTag(stale),
  ].join('  ·  ');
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
    final counts = _desktopPeerCounts(strings, items);
    return Wrap(
      crossAxisAlignment: WrapCrossAlignment.center,
      spacing: AppTokens.space8,
      runSpacing: AppTokens.space2,
      children: [
        Semantics(
          header: true,
          child: Text(
            scopeConnections
                ? strings.nodesDeviceConnectionsHeader
                : strings.nodesOtherDevicesHeader,
            style: theme.textTheme.titleMedium!.copyWith(
              fontSize: 17,
              height: 1.3,
              fontWeight: FontWeight.w600,
              color: colors.textPrimary,
            ),
          ),
        ),
        if (items.isNotEmpty)
          Text(
            counts,
            key: const Key('nodes-summary'),
            style: theme.textTheme.bodySmall!.copyWith(
              fontSize: 13,
              color: colors.textMuted,
              fontWeight: FontWeight.w400,
              fontFeatures: AppTokens.tabularFontFeatures,
            ),
          ),
      ],
    );
  }
}

class _DesktopLocalDeviceRow extends StatelessWidget {
  const _DesktopLocalDeviceRow({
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
    final statusColor = switch (tone) {
      StatusTone.good => primary,
      StatusTone.warn => colors.warningText,
      StatusTone.bad => colors.dangerText,
      StatusTone.neutral => colors.textMuted,
    };
    final dotColor = switch (tone) {
      StatusTone.good => colors.successDot,
      StatusTone.warn => colors.warningDot,
      StatusTone.bad => colors.dangerDot,
      StatusTone.neutral => colors.neutralDot,
    };
    final platform = switch (Platform.operatingSystem) {
      'macos' => 'macOS',
      'windows' => 'Windows',
      'linux' => 'Linux',
      _ => '',
    };
    final virtualIp = dash(snapshot?.virtualIp ?? '');
    final badge = Semantics(
      label: status,
      excludeSemantics: true,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Container(
            width: 7,
            height: 7,
            decoration: BoxDecoration(color: dotColor, shape: BoxShape.circle),
          ),
          const SizedBox(width: 7),
          Text(
            status,
            style: TextStyle(
              color: statusColor,
              fontSize: 13,
              fontWeight: FontWeight.w500,
              height: 1.25,
              fontFeatures: AppTokens.tabularFontFeatures,
            ),
          ),
        ],
      ),
    );
    final copyButton = onCopy == null
        ? null
        : largeText
        ? IconButton(
            key: const Key('node-local-copy-ip'),
            tooltip: '${strings.thisDeviceTitle} · ${strings.copyVirtualIp}',
            onPressed: onCopy,
            padding: EdgeInsets.zero,
            constraints: const BoxConstraints.tightFor(width: 32, height: 32),
            style: AppButtonStyles.compactIcon(context),
            icon: const DesktopIcon('copy', size: 14),
          )
        : SizedBox(
            width: 32,
            height: 24,
            child: OverflowBox(
              minWidth: 32,
              maxWidth: 32,
              minHeight: 32,
              maxHeight: 32,
              alignment: AlignmentDirectional.centerStart,
              child: IconButton(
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
            ),
          );
    final name = Text(
      dash(settings.deviceName),
      maxLines: largeText ? null : 1,
      overflow: largeText ? TextOverflow.clip : TextOverflow.ellipsis,
      style: theme.textTheme.titleMedium!.copyWith(
        fontSize: 17,
        fontWeight: FontWeight.w600,
        height: 1.25,
      ),
    );
    final metaStyle = TextStyle(
      fontSize: 13,
      height: 1.35,
      color: colors.textMuted,
      fontWeight: FontWeight.w400,
    );
    final identity = Row(
      spacing: AppTokens.space10,
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        SizedBox(
          width: 34,
          height: 34,
          child: Center(
            child: DesktopIcon('monitor-local', size: 27, color: primary),
          ),
        ),
        Expanded(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (largeText)
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [name, const SizedBox(height: 2), badge],
                )
              else
                Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    Flexible(child: name),
                    const SizedBox(width: AppTokens.space8),
                    badge,
                  ],
                ),
              const SizedBox(height: 3),
              Wrap(
                spacing: 10,
                runSpacing: AppTokens.space2,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Text(strings.thisDeviceTitle, style: metaStyle),
                  if (platform.isNotEmpty) Text(platform, style: metaStyle),
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    spacing: AppTokens.space4,
                    children: [
                      Flexible(
                        child: Semantics(
                          label: '${strings.virtualIp}: $virtualIp',
                          excludeSemantics: true,
                          child: Text(
                            virtualIp,
                            maxLines: largeText ? null : 2,
                            overflow: largeText
                                ? TextOverflow.clip
                                : TextOverflow.ellipsis,
                            style: metaStyle.copyWith(
                              fontFeatures: AppTokens.tabularFontFeatures,
                            ),
                          ),
                        ),
                      ),
                      ?copyButton,
                    ],
                  ),
                ],
              ),
            ],
          ),
        ),
      ],
    );
    final edit = TextButton.icon(
      key: const Key('nodes-edit-local'),
      onPressed: onEdit,
      style: TextButton.styleFrom(
        foregroundColor: primary,
        minimumSize: const Size(0, 33),
        padding: const EdgeInsets.symmetric(horizontal: AppTokens.space4),
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        visualDensity: VisualDensity.compact,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(9)),
      ),
      icon: const DesktopIcon('pencil', size: 16),
      label: Text(
        strings.editDeviceButton,
        style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w500),
      ),
    );
    return Padding(
      key: const Key('nodes-local-row'),
      padding: const EdgeInsets.symmetric(horizontal: _directoryPageInset),
      child: ConstrainedBox(
        constraints: BoxConstraints(minHeight: largeText ? 44 : 66),
        child: LayoutBuilder(
          builder: (context, constraints) {
            final inline = constraints.maxWidth >= 430 && !largeText;
            if (inline) {
              return Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  Expanded(child: identity),
                  const SizedBox(width: AppTokens.space12),
                  edit,
                ],
              );
            }
            return Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [
                identity,
                const SizedBox(height: AppTokens.space2),
                Align(alignment: AlignmentDirectional.centerEnd, child: edit),
              ],
            );
          },
        ),
      ),
    );
  }
}
