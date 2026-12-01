part of '../rooms_page.dart';

extension _RoomsOverview on _RoomsPageState {
  Widget _overviewHeader(AppStrings strings) {
    final ownsRoom = _rooms.any((room) => room.isOwner);
    final createButton = FilledButton.icon(
      onPressed: _busy || ownsRoom ? null : _create,
      icon: const Icon(Icons.add_rounded),
      label: Text(strings.roomsCreate),
    );
    final actions = Wrap(
      spacing: AppTokens.space8,
      runSpacing: AppTokens.space8,
      children: [
        if (ownsRoom)
          Tooltip(message: strings.roomsLimitReachedHint, child: createButton)
        else
          createButton,
        OutlinedButton.icon(
          onPressed: _busy ? null : _join,
          icon: const Icon(Icons.meeting_room_outlined),
          label: Text(strings.roomsJoin),
        ),
        OutlinedButton.icon(
          onPressed: _busy ? null : () => _joinWithLink(),
          icon: const Icon(Icons.link_rounded),
          label: Text(strings.roomsPasteInvite),
        ),
      ],
    );
    if (!widget.showHeader) return actions;
    final title = Text(
      strings.roomsTitle,
      style: Theme.of(context).textTheme.titleLarge,
    );
    return SizedBox(
      width: double.infinity,
      child: Wrap(
        alignment: WrapAlignment.spaceBetween,
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: AppTokens.space16,
        runSpacing: AppTokens.space10,
        children: [title, actions],
      ),
    );
  }

  Widget _roomList(AppStrings strings) {
    final colors = P2WlanColors.of(context);
    if (_rooms.isEmpty) {
      if (_loading) return const SizedBox.shrink();
      return Container(
        padding: const EdgeInsets.all(AppTokens.space32),
        decoration: BoxDecoration(
          color: colors.surface,
          borderRadius: BorderRadius.circular(AppTokens.radiusLg),
          border: Border.all(color: colors.border),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 44,
              height: 44,
              decoration: BoxDecoration(
                color: colors.selectedSurface,
                borderRadius: BorderRadius.circular(AppTokens.radiusMd),
              ),
              child: Icon(
                Icons.meeting_room_outlined,
                color: Theme.of(context).colorScheme.primary,
              ),
            ),
            const SizedBox(height: AppTokens.space12),
            Text(
              strings.roomsEmptyList,
              textAlign: TextAlign.center,
              style: Theme.of(context).textTheme.bodyMedium
                  ?.copyWith(color: colors.textSecondary, height: 1.45),
            ),
          ],
        ),
      );
    }
    return LayoutBuilder(
      builder: (context, constraints) {
        const gap = 12.0;
        final columns = ((constraints.maxWidth + gap) / 292).floor().clamp(
          1,
          6,
        );
        final width = (constraints.maxWidth - gap * (columns - 1)) / columns;
        return Wrap(
          spacing: 12,
          runSpacing: 12,
          children: [
            for (final room in _rooms)
              SizedBox(width: width, child: _roomCard(room, strings)),
          ],
        );
      },
    );
  }

  Widget _roomCard(FriendRoom room, AppStrings strings) {
    final theme = Theme.of(context);
    final colors = P2WlanColors.of(context);
    final roster = _rosters[room.id];
    final onlineIds = roster?.devices
        .where((d) => d['online'] == true)
        .map((d) => d['user_id'])
        .toSet();
    final total = room.memberCount ?? roster?.members.length;
    final online =
        room.onlineMemberCount ??
        roster?.members.where((m) => onlineIds!.contains(m['user_id'])).length;
    final pendingCount = room.isOwner && roster != null
        ? roster.deviceAccess.where((a) => a['state'] == 'pending').length
        : 0;
    var owner = room.ownerUsername.trim();
    if (owner.isEmpty && roster != null) {
      for (final member in roster.members) {
        if (member['user_id'] == room.ownerId) {
          owner = (member['username'] as String? ?? '').trim();
        }
      }
    }
    if (room.isOwner) {
      owner = owner.isEmpty ? strings.roomsMe : strings.roomsOwnerSelf(owner);
    }
    final session = _parallel.session(room.id);
    final activeSnapshot = _roomSnapshot(room);
    final connected = session != null || activeSnapshot != null;
    return Material(
      color: Colors.transparent,
      borderRadius: BorderRadius.circular(AppTokens.radiusLg),
      clipBehavior: Clip.antiAlias,
      child: Ink(
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(AppTokens.radiusLg),
          border: Border.all(
            color: connected ? colors.successBorder : colors.border,
          ),
          gradient: connected
              ? LinearGradient(
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                  stops: const [0, 0.55, 1],
                  colors: [
                    colors.surface,
                    colors.surfaceMuted,
                    colors.successSurface,
                  ],
                )
              : null,
          color: connected ? null : colors.surface,
        ),
        child: InkWell(
          key: ValueKey('room-card-${room.id}'),
          borderRadius: BorderRadius.circular(AppTokens.radiusLg),
          hoverColor: colors.hoverSurface,
          onTap: _busy ? null : () => _selectRoom(room.id),
          child: Padding(
            padding: const EdgeInsets.all(AppTokens.space16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Container(
                      width: 30,
                      height: 30,
                      decoration: BoxDecoration(
                        color: connected
                            ? colors.successSurface
                            : colors.selectedSurface,
                        borderRadius: BorderRadius.circular(AppTokens.radiusSm),
                      ),
                      child: Icon(
                        Icons.meeting_room_outlined,
                        size: 17,
                        color: connected
                            ? colors.direct
                            : theme.colorScheme.primary,
                      ),
                    ),
                    const SizedBox(width: AppTokens.space10),
                    Expanded(
                      child: Text(
                        room.name,
                        style: theme.textTheme.titleMedium,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    if (pendingCount > 0) ...[
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 7,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: colors.warningSurface,
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(color: colors.warningBorder),
                        ),
                        child: Text(
                          '${strings.roomsDeviceBadgePending} $pendingCount',
                          style: TextStyle(
                            color: colors.warningText,
                            fontSize: 11,
                            fontWeight: FontWeight.w600,
                            fontFeatures: AppTokens.tabularFontFeatures,
                          ),
                        ),
                      ),
                      const SizedBox(width: AppTokens.space4),
                    ],
                    Icon(
                      Icons.chevron_right_rounded,
                      color: colors.textSecondary,
                    ),
                  ],
                ),
                const SizedBox(height: AppTokens.space8),
                Text(
                  strings.roomsOwnerPrefix(owner),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: colors.textSecondary,
                  ),
                ),
                const SizedBox(height: AppTokens.space12),
                Wrap(
                  spacing: 24,
                  runSpacing: 12,
                  children: [
                    _deviceMetric(
                      strings.roomsOnlineTotalLabel,
                      '${online ?? '—'} / ${total ?? '—'}',
                    ),
                    Tooltip(
                      message: strings.roomsOwnerLatencyTooltip,
                      child: _deviceMetric(
                        strings.roomsOwnerLatencyLabel,
                        _ownerLatency(room, roster, strings),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: AppTokens.space12),
                Row(
                  children: [
                    Expanded(
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Flexible(
                            child: Text(
                              strings.roomsCodeLabel(room.code),
                              style: theme.textTheme.bodySmall?.copyWith(
                                fontFeatures: AppTokens.tabularFontFeatures,
                                color: colors.textSecondary,
                              ),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                          const SizedBox(width: 2),
                          IconButton(
                            tooltip: strings.roomsCopyCode,
                            visualDensity: VisualDensity.compact,
                            constraints: const BoxConstraints.tightFor(
                              width: 28,
                              height: 28,
                            ),
                            padding: EdgeInsets.zero,
                            iconSize: 14,
                            icon: Icon(
                              Icons.copy_rounded,
                              color: colors.textMuted,
                            ),
                            onPressed: _busy ? null : () => _copyRoomCode(room),
                          ),
                        ],
                      ),
                    ),
                    if (room.locked) ...[
                      Tooltip(
                        message: strings.roomsLockedTooltip,
                        child: Icon(
                          Icons.lock_outline,
                          size: 16,
                          color: colors.textSecondary,
                        ),
                      ),
                      const SizedBox(width: AppTokens.space6),
                    ],
                    Text(
                      _connectionLabel(strings, session, activeSnapshot),
                      style: theme.textTheme.labelMedium?.copyWith(
                        color: connected ? colors.direct : colors.textSecondary,
                      ),
                    ),
                  ],
                ),
                if (activeSnapshot != null) ...[
                  const SizedBox(height: AppTokens.space8),
                  Text(
                    activeSnapshot.peerSnapshotStale
                        ? strings.roomsLinkInfoStale
                        : RoomConnectivitySummary.fromSnapshot(activeSnapshot)
                              .localizedDetails(strings),
                    style: theme.textTheme.bodySmall?.copyWith(
                      fontFeatures: AppTokens.tabularFontFeatures,
                      color: colors.textSecondary,
                    ),
                  ),
                ],
                if (session?.message case final message?) ...[
                  const SizedBox(height: AppTokens.space8),
                  Text(
                    message,
                    maxLines: 3,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: colors.dangerText,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }

  String _ownerLatency(
    FriendRoom room,
    RoomRoster? roster,
    AppStrings strings,
  ) {
    if (room.isOwner) return strings.roomsIamOwner;
    final snapshot = _roomSnapshot(room);
    if (snapshot == null) return strings.roomsConnectToMeasure;
    if (snapshot.peerSnapshotStale) return strings.roomsPendingRefresh;
    final ips = room.memberCount != null
        ? room.ownerDeviceIps
        : [
            for (final d in roster?.devices ?? <Map<String, dynamic>>[])
              if (d['user_id'] == room.ownerId && d['online'] == true)
                d['virtual_ip'] as String? ?? '',
          ];
    if (ips.isEmpty) {
      return roster != null || room.memberCount != null
          ? strings.roomsOwnerOffline
          : strings.roomsNotMeasured;
    }
    final latencies =
        snapshot.peers
            .where(
              (p) =>
                  ips.contains(p.virtualIp) &&
                  (roster?.devices.any(
                        (device) =>
                            device['user_id'] == room.ownerId &&
                            roomPeerForDevice(device, [p]) != null,
                      ) ??
                      false),
            )
            .map((p) => p.latencyMs)
            .whereType<int>()
            .toList()
          ..sort();
    return latencies.isEmpty
        ? strings.roomsNotMeasured
        : '${latencies.first} ms';
  }
}
