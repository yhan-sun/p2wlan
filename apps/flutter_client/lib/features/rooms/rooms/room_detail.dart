part of '../rooms_page.dart';

extension _RoomsDetail on _RoomsPageState {
  bool _deviceOnline(
    Map<String, dynamic> device,
    DiagnosticsSnapshot? snapshot,
    List<PeerSnapshot> peers,
  ) {
    if (roomDeviceIsSnapshotLocal(device, snapshot)) return true;
    final peer = roomPeerForDevice(device, peers);
    if (peer != null) return peer.online;
    return device['online'] == true;
  }

  Widget _stateBadge(String label, Color color) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
    decoration: BoxDecoration(
      color: color.withValues(alpha: 0.12),
      borderRadius: BorderRadius.circular(20),
    ),
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(Icons.circle, size: 6, color: color),
        const SizedBox(width: 5),
        Text(
          label,
          style: TextStyle(
            color: color,
            fontSize: 12,
            fontWeight: FontWeight.w600,
          ),
        ),
      ],
    ),
  );

  Widget _deviceMetric(String label, String value) => SizedBox(
    width: 96,
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label, style: Theme.of(context).textTheme.bodySmall),
        const SizedBox(height: AppTokens.space8),
        Text(
          value,
          style: const TextStyle(
            fontWeight: FontWeight.w600,
            fontFeatures: AppTokens.tabularFontFeatures,
          ),
        ),
      ],
    ),
  );

  Widget _deviceList(RoomRoster roster, AppStrings strings) {
    final colors = P2WlanColors.of(context);
    final snapshot = _roomSnapshot(roster.room);
    final peers = snapshot?.peerSnapshotStale == false
        ? snapshot!.peers
        : <PeerSnapshot>[];
    final devices = [
      for (final device in roster.devices) {...device},
    ];
    for (final access in roster.deviceAccess) {
      if (!devices.any(
        (device) =>
            device['id'] == access['device_id'] && access['device_id'] != '',
      )) {
        devices.add({
          'device_name': access['device_name'],
          'user_id': access['user_id'],
          'platform': access['platform'],
          'public_key': access['public_key'],
          'online': false,
        });
      }
    }
    for (final peer in peers) {
      if (!devices.any(
        (d) =>
            roomDeviceNodeId(d) == peer.nodeId ||
            (peer.virtualIp.isNotEmpty && d['virtual_ip'] == peer.virtualIp),
      )) {
        devices.add({
          'node_id': peer.nodeId,
          'device_name': peer.displayName,
          'virtual_ip': peer.virtualIp,
          'online': peer.online,
        });
      }
    }
    if (snapshot != null &&
        snapshot.virtualIp.isNotEmpty &&
        !devices.any(
          (d) =>
              roomDeviceNodeId(d) == snapshot.nodeId ||
              d['virtual_ip'] == snapshot.virtualIp,
        )) {
      devices.insert(0, {
        'node_id': snapshot.nodeId,
        'device_name': widget.settingsStore.settings.deviceName,
        'virtual_ip': snapshot.virtualIp,
        'user_id': _api.userId,
        'online': true,
      });
    }
    final pendingCount = roster.room.isOwner
        ? roster.deviceAccess.where((a) => a['state'] == 'pending').length
        : 0;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          strings.roomsDevicesAndLinksHeader(devices.length),
          style: Theme.of(context).textTheme.titleMedium,
        ),
        const SizedBox(height: AppTokens.space8),
        if (pendingCount > 0) ...[
          Container(
            margin: const EdgeInsets.only(bottom: AppTokens.space12),
            padding: const EdgeInsets.symmetric(
              horizontal: AppTokens.space12,
              vertical: AppTokens.space10,
            ),
            decoration: BoxDecoration(
              color: colors.warningSurface,
              borderRadius: BorderRadius.circular(AppTokens.radiusSm),
              border: Border.all(color: colors.warningBorder),
            ),
            child: Row(
              children: [
                Icon(
                  Icons.pending_actions_rounded,
                  size: 16,
                  color: colors.warningText,
                ),
                const SizedBox(width: AppTokens.space8),
                Expanded(
                  child: Text(
                    strings.roomsPendingApprovalNotice(pendingCount),
                    style: TextStyle(color: colors.warningText, fontSize: 13),
                  ),
                ),
              ],
            ),
          ),
        ],
        if (devices.isEmpty)
          Padding(
            padding: const EdgeInsets.all(AppTokens.space20),
            child: Text(
              strings.roomsNoDevicesYet,
              style: TextStyle(color: colors.textSecondary),
            ),
          ),
        for (final user in <String>{
          ...roster.members.map((member) => member['user_id'] as String? ?? ''),
          ...devices.map((device) => device['user_id'] as String? ?? ''),
        }) ...[
          Padding(
            padding: const EdgeInsets.symmetric(vertical: AppTokens.space12),
            child: Text(
              '${user.isEmpty ? strings.roomsMemberSyncing : _memberLabel(user, strings)} · ${user == roster.room.ownerId ? strings.roomsOwnerRole : strings.roomsMemberRole} · ${strings.roomsUserDeviceCount(devices.where((d) => (d['user_id'] ?? '') == user).length)}',
              style: Theme.of(context).textTheme.titleSmall,
            ),
          ),
          if (!devices.any((d) => (d['user_id'] ?? '') == user))
            Padding(
              padding: const EdgeInsets.only(bottom: AppTokens.space8),
              child: Text(
                strings.roomsUserNoDevices,
                style: TextStyle(color: colors.textSecondary),
              ),
            ),
          for (final device in devices.where(
            (d) => (d['user_id'] ?? '') == user,
          ))
            _deviceCard(roster.room, device, snapshot, peers, strings),
        ],
      ],
    );
  }

  Widget _deviceCard(
    FriendRoom room,
    Map<String, dynamic> device,
    DiagnosticsSnapshot? snapshot,
    List<PeerSnapshot> peers,
    AppStrings strings, {
    bool interactive = true,
  }) {
    final ip = device['virtual_ip'] as String? ?? '';
    final local =
        _isLocalDevice(room, device) ||
        roomDeviceIsSnapshotLocal(device, snapshot);
    final peer = roomPeerForDevice(device, peers);
    final mappingMismatch =
        snapshot != null &&
        !snapshot.peerSnapshotStale &&
        roomDeviceMappingMismatch(device, peers);
    final access = _accessFor(room, device);
    final state = access?['state'] as String? ?? 'allowed';
    final online = state == 'allowed' && _deviceOnline(device, snapshot, peers);
    final path = local
        ? strings.roomsLocalTag
        : !online
        ? strings.roomsStateNotConnected
        : snapshot == null
        ? strings.roomsLocalNotConnected
        : snapshot.peerSnapshotStale
        ? strings.roomsStatusStale
        : mappingMismatch
        ? strings.roomsSyncingAddress
        : peer == null
        ? (online ? strings.roomsWaitingDiscovery : strings.offline)
        : switch (peer.path) {
            'direct' => strings.roomsPathDirect,
            'relay' => strings.roomsPathRelay,
            'offline' => strings.offline,
            _ => strings.roomsStateHandshaking,
          };
    final latency = peer?.latencyMs;
    final themeColors = Theme.of(context).colorScheme;
    final palette = P2WlanColors.of(context);
    final statusColor = online ? palette.direct : themeColors.onSurfaceVariant;
    final userId = device['user_id'] as String? ?? '';
    final owner = userId.isNotEmpty && userId == room.ownerId;
    final username = userId.isEmpty
        ? strings.roomsMemberSyncing
        : _memberLabel(userId, strings);
    final identity =
        '${owner ? strings.roomsOwnerRole : strings.roomsMemberRole} · $username';
    final latencyLabel = local
        ? strings.roomsNoMeasureLocal
        : !online
        ? '—'
        : snapshot == null
        ? strings.roomsConnectToMeasure
        : snapshot.peerSnapshotStale
        ? strings.roomsPendingRefresh
        : latency == null
        ? strings.roomsNotMeasured
        : '$latency ms';
    final badgeText = state == 'blocked'
        ? strings.roomsDeviceBadgeBlocked
        : state == 'pending'
        ? strings.roomsDeviceBadgePending
        : state == 'paused'
        ? strings.roomsDeviceBadgePaused
        : online
        ? strings.roomsDeviceBadgeOnline
        : strings.offline;
    return _surfaceCard(
      child: InkWell(
        key: ValueKey(
          'room-device-${device['id'] ?? device['public_key'] ?? ip}',
        ),
        hoverColor: interactive ? palette.hoverSurface : null,
        onTap: interactive ? () => _showRoomDeviceDetails(room, device) : null,
        borderRadius: BorderRadius.circular(AppTokens.radiusMd),
        child: Padding(
          padding: const EdgeInsets.all(AppTokens.space16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Container(
                    width: 32,
                    height: 32,
                    decoration: BoxDecoration(
                      color: online
                          ? palette.successSurface
                          : palette.surfaceMuted,
                      borderRadius: BorderRadius.circular(AppTokens.radiusSm),
                    ),
                    child: Icon(
                      deviceIconForPlatform(
                        device['platform'] as String?,
                        device['device_name'] as String?,
                        isLocal: local,
                      ),
                      size: 18,
                      color: statusColor,
                    ),
                  ),
                  const SizedBox(width: AppTokens.space10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '${device['device_name'] ?? strings.roomsDeviceFallbackName}${local ? strings.roomsLocalParenTag : ''}',
                          style: Theme.of(context).textTheme.titleSmall,
                        ),
                        const SizedBox(height: AppTokens.space4),
                        Text(
                          identity,
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: AppTokens.space8),
                  _stateBadge(badgeText, statusColor),
                  if (interactive) ...[
                    const SizedBox(width: AppTokens.space6),
                    Icon(
                      Icons.chevron_right_rounded,
                      size: 18,
                      color: themeColors.onSurfaceVariant,
                    ),
                  ],
                  if ((room.isOwner ||
                          userId == _api.userId &&
                              state != 'pending' &&
                              (state != 'blocked' ||
                                  access?['blocked_by'] == _api.userId)) &&
                      (access != null ||
                          room.isOwner && device['id'] is String))
                    PopupMenuButton<String>(
                      tooltip: strings.roomsManageDeviceTooltip,
                      enabled: !_busy,
                      onSelected: (action) => action == 'ip'
                          ? _changeIp(room, device)
                          : action == 'delete'
                          ? _deleteDevice(room, device)
                          : _controlDevice(room, device, access!, action),
                      itemBuilder: (_) => [
                        if (room.isOwner &&
                            device['id'] is String &&
                            (device['id'] as String).isNotEmpty)
                          PopupMenuItem(
                            value: 'ip',
                            child: Text(strings.roomsAssignIpAction),
                          ),
                        if (access != null) ...[
                          if (state == 'allowed')
                            PopupMenuItem(
                              value: 'disconnect',
                              child: Text(
                                strings.roomsDeviceControlTitle('disconnect'),
                              ),
                            ),
                          if (state != 'blocked' &&
                              (state != 'pending' || room.isOwner))
                            PopupMenuItem(
                              value: 'block',
                              child: Text(
                                strings.roomsDeviceControlTitle('block'),
                              ),
                            ),
                          if (state == 'blocked' &&
                              (room.isOwner ||
                                  access['blocked_by'] == _api.userId))
                            PopupMenuItem(
                              value: 'unblock',
                              child: Text(
                                strings.roomsDeviceControlTitle('unblock'),
                              ),
                            ),
                          if (state == 'pending' && room.isOwner)
                            PopupMenuItem(
                              value: 'approve',
                              child: Text(
                                strings.roomsDeviceControlTitle('approve'),
                              ),
                            ),
                        ] else if (room.isOwner)
                          PopupMenuItem(
                            value: 'delete',
                            child: Text(strings.roomsDeleteDeviceMenu),
                          ),
                      ],
                    ),
                ],
              ),
              const SizedBox(height: AppTokens.space12),
              Wrap(
                spacing: 24,
                runSpacing: 12,
                children: [
                  SizedBox(
                    width: 180,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          strings.roomsFieldVirtualIpLabel,
                          style: const TextStyle(fontSize: 12),
                        ),
                        Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Flexible(
                              child: SelectableText(
                                ip.isEmpty ? strings.roomsVirtualIpPending : ip,
                                style: const TextStyle(
                                  fontWeight: FontWeight.w600,
                                  fontFeatures: AppTokens.tabularFontFeatures,
                                ),
                              ),
                            ),
                            if (ip.isNotEmpty)
                              IconButton(
                                tooltip: strings.roomsCopyIpTooltip,
                                visualDensity: VisualDensity.compact,
                                iconSize: 16,
                                icon: const Icon(Icons.copy_rounded),
                                onPressed: () async {
                                  await Clipboard.setData(
                                    ClipboardData(text: ip),
                                  );
                                  if (mounted) _notify(strings.roomsIpCopied);
                                },
                              ),
                          ],
                        ),
                      ],
                    ),
                  ),
                  _deviceMetric(strings.roomsConnectionFieldLabel, path),
                  _deviceMetric(
                    strings.roomsDataPlaneFieldLabel,
                    localizedRoomDeviceDataLabel(strings, device, snapshot),
                  ),
                  SizedBox(
                    width: 110,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          strings.roomsLatencyFieldLabel,
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                        const SizedBox(height: AppTokens.space8),
                        Text(
                          latencyLabel,
                          style: TextStyle(
                            fontWeight: FontWeight.w600,
                            fontFeatures: AppTokens.tabularFontFeatures,
                            color: latency == null
                                ? themeColors.onSurfaceVariant
                                : latency < 80
                                ? palette.direct
                                : latency < 150
                                ? themeColors.onSurface
                                : palette.dangerText,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _roomDetails(RoomRoster roster, AppStrings strings) {
    final colors = P2WlanColors.of(context);
    final room = roster.room;
    final connection = _parallel.session(room.id);
    final activeSnapshot = _roomSnapshot(room);
    final primaryConnected = connection == null && activeSnapshot != null;
    final active =
        connection != null ||
        widget.settingsStore.settings.networkId == room.id;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _surfaceCard(
          child: Padding(
            padding: const EdgeInsets.all(AppTokens.space20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        room.name,
                        style: Theme.of(context).textTheme.headlineSmall,
                      ),
                    ),
                    const SizedBox(width: AppTokens.space12),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 5,
                      ),
                      decoration: BoxDecoration(
                        color: connection != null || primaryConnected
                            ? colors.successSurface
                            : colors.neutralSurface,
                        borderRadius: BorderRadius.circular(20),
                        border: Border.all(
                          color: connection != null || primaryConnected
                              ? colors.successBorder
                              : colors.neutralBorder,
                        ),
                      ),
                      child: Text(
                        _connectionLabel(strings, connection, activeSnapshot),
                        style: Theme.of(context).textTheme.labelMedium
                            ?.copyWith(
                              color: connection != null || primaryConnected
                                  ? colors.successText
                                  : colors.neutralText,
                            ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: AppTokens.space8),
                SelectableText(
                  '${strings.roomsCodeLabel(room.code)}  ·  ${room.cidr}',
                  style: const TextStyle(
                    fontFeatures: AppTokens.tabularFontFeatures,
                  ),
                ),
                if (activeSnapshot != null) ...[
                  const SizedBox(height: AppTokens.space8),
                  Text(
                    strings.isZh
                        ? '本机 IP：${activeSnapshot.virtualIp}'
                        : 'Local IP: ${activeSnapshot.virtualIp}',
                    style: const TextStyle(
                      fontFeatures: AppTokens.tabularFontFeatures,
                    ),
                  ),
                  if (!activeSnapshot.peerSnapshotStale)
                    Text(
                      RoomConnectivitySummary.fromSnapshot(activeSnapshot)
                          .localizedDetails(strings),
                      style: TextStyle(
                        color: colors.textSecondary,
                        fontFeatures: AppTokens.tabularFontFeatures,
                      ),
                    ),
                ],
                const SizedBox(height: AppTokens.space8),
                Text(
                  _parallel.supported
                      ? strings.roomsActiveSummary(
                          _parallel.activeConnections,
                          _parallel.maxConnections,
                        )
                      : strings.roomsSingleActiveWarning,
                  style: TextStyle(color: colors.textSecondary),
                ),
                const SizedBox(height: AppTokens.space16),
                Wrap(
                  spacing: AppTokens.space8,
                  runSpacing: AppTokens.space8,
                  children: [
                    if (_canConnect)
                      FilledButton.icon(
                        onPressed: _busy
                            ? null
                            : () => connection != null || primaryConnected
                                  ? _disconnectRoom(room)
                                  : _connect(room),
                        icon: Icon(
                          connection == null && !primaryConnected
                              ? Icons.lan_outlined
                              : Icons.link_off,
                        ),
                        label: Text(
                          connection != null || primaryConnected
                              ? strings.roomsDisconnect
                              : active
                              ? strings.roomsReconnect
                              : strings.roomsConnect,
                        ),
                      ),
                    OutlinedButton.icon(
                      onPressed: _busy ? null : () => _copyRoomCode(room),
                      icon: const Icon(Icons.copy_rounded),
                      label: Text(strings.roomsCopyCode),
                    ),
                    if (!room.isOwner)
                      TextButton.icon(
                        onPressed: _busy ? null : () => _leave(room),
                        icon: const Icon(Icons.exit_to_app_rounded),
                        label: Text(strings.roomsLeave),
                      ),
                    if (room.isOwner)
                      OutlinedButton.icon(
                        onPressed: _busy || room.locked
                            ? null
                            : () => _issueInvite(room),
                        icon: const Icon(Icons.link_rounded),
                        label: Text(strings.roomsGenerateInvite),
                      ),
                  ],
                ),
                if (connection == null && !primaryConnected) ...[
                  const SizedBox(height: AppTokens.space12),
                  Text(
                    active
                        ? (_parallel.supported
                              ? strings.roomsHintReconnectParallel
                              : strings.roomsHintCurrentNetwork)
                        : strings.roomsHintJoinedConnect,
                    style: TextStyle(color: colors.textSecondary),
                  ),
                ],
                if (connection?.message case final message?) ...[
                  const SizedBox(height: AppTokens.space12),
                  Semantics(
                    liveRegion: true,
                    child: Container(
                      width: double.infinity,
                      padding: const EdgeInsets.symmetric(
                        horizontal: AppTokens.space12,
                        vertical: AppTokens.space10,
                      ),
                      decoration: BoxDecoration(
                        color: colors.dangerSurface,
                        borderRadius: BorderRadius.circular(AppTokens.radiusSm),
                        border: Border.all(color: colors.dangerBorder),
                      ),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Icon(
                            Icons.info_outline_rounded,
                            size: 16,
                            color: colors.dangerText,
                          ),
                          const SizedBox(width: AppTokens.space8),
                          Expanded(
                            child: Text(
                              message,
                              style: TextStyle(color: colors.dangerText),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
                if (!_canConnect) ...[
                  const SizedBox(height: AppTokens.space8),
                  Text(
                    strings.roomsPlatformCannotConnect,
                    style: TextStyle(color: colors.textSecondary),
                  ),
                ],
              ],
            ),
          ),
        ),
        if (_parallel.supported && _canConnect)
          SwitchListTile.adaptive(
            contentPadding: const EdgeInsets.symmetric(
              horizontal: AppTokens.space4,
            ),
            title: Text(strings.roomsAutoConnect),
            subtitle: Text(strings.roomsAutoConnectSubtitle),
            value: _autoConnect[room.id] ?? false,
            onChanged: _busy
                ? null
                : (value) => _run(() async {
                    await _parallel.setAutoConnect(room, value);
                    _autoConnect[room.id] = value;
                  }),
          ),
        const SizedBox(height: AppTokens.space16),
        _deviceList(roster, strings),
        if (roster.members.any((member) => !member.containsKey('username')))
          Padding(
            padding: const EdgeInsets.symmetric(vertical: AppTokens.space8),
            child: Text(
              strings.roomsLegacyUsernameHint,
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ),
        const SizedBox(height: AppTokens.space12),
        ExpansionTile(
          shape: const Border(),
          collapsedShape: const Border(),
          title: Text(
            strings.roomsMemberListHeader(room.isOwner, roster.members.length),
          ),
          children: [
            for (final member in roster.members)
              _surfaceCard(
                child: ListTile(
                  leading: Icon(
                    member['role'] == 'owner'
                        ? Icons.star_outline_rounded
                        : Icons.person_outline_rounded,
                  ),
                  title: Text(
                    _memberLabel(member['user_id'] as String? ?? '', strings),
                  ),
                  subtitle: Text(
                    member['role'] == 'owner'
                        ? strings.roomsOwnerRole
                        : strings.roomsMemberRole,
                  ),
                  trailing: room.isOwner && member['role'] != 'owner'
                      ? PopupMenuButton<bool>(
                          enabled: !_busy,
                          onSelected: (ban) => _removeMember(
                            room,
                            member['user_id'] as String,
                            ban,
                          ),
                          itemBuilder: (_) => [
                            PopupMenuItem(
                              value: false,
                              child: Text(strings.roomsRemoveMemberTitle),
                            ),
                            PopupMenuItem(
                              value: true,
                              child: Text(strings.roomsBanMemberTitle),
                            ),
                          ],
                        )
                      : null,
                ),
              ),
          ],
        ),
        if (room.isOwner)
          ExpansionTile(
            shape: const Border(),
            collapsedShape: const Border(),
            title: Text(strings.roomsSettingsTitle),
            children: [
              const Divider(height: 28),
              if (room.deviceControls)
                SwitchListTile.adaptive(
                  contentPadding: const EdgeInsets.symmetric(
                    horizontal: AppTokens.space4,
                  ),
                  title: Text(strings.roomsApprovalTitle),
                  subtitle: Text(strings.roomsApprovalSubtitle),
                  value: roster.deviceApprovalRequired,
                  onChanged: _busy
                      ? null
                      : (value) => _run(() async {
                          await _api.request(
                            'PUT',
                            [room.id, 'device-policy'],
                            {'require_approval': value},
                          );
                        }),
                ),
              SwitchListTile.adaptive(
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: AppTokens.space4,
                ),
                title: Text(strings.roomsLockJoiningTitle),
                subtitle: Text(strings.roomsLockJoiningSubtitle),
                value: room.locked,
                onChanged: _busy
                    ? null
                    : (value) => _run(() async {
                        await _api.request(
                          'PATCH',
                          [room.id],
                          {'join_locked': value},
                        );
                      }),
              ),
              Padding(
                padding: const EdgeInsets.only(bottom: AppTokens.space8),
                child: Wrap(
                  spacing: AppTokens.space8,
                  runSpacing: AppTokens.space8,
                  children: [
                    TextButton(
                      onPressed: _busy ? null : () => _edit(room, false),
                      child: Text(strings.roomsRename),
                    ),
                    TextButton(
                      onPressed: _busy ? null : () => _edit(room, true),
                      child: Text(strings.roomsChangePassword),
                    ),
                    TextButton.icon(
                      style: TextButton.styleFrom(
                        foregroundColor: colors.dangerText,
                      ),
                      onPressed: _busy ? null : () => _leave(room),
                      icon: const Icon(Icons.delete_outline),
                      label: Text(strings.roomsDisband),
                    ),
                  ],
                ),
              ),
            ],
          ),
        if (room.isOwner)
          ExpansionTile(
            shape: const Border(),
            collapsedShape: const Border(),
            title: Text(strings.roomsInvitesTitle),
            children: [
              if (_invites.isEmpty)
                Padding(
                  padding: const EdgeInsets.symmetric(
                    vertical: AppTokens.space12,
                  ),
                  child: Text(strings.roomsInvitesEmpty),
                ),
              for (final invite in _invites)
                _surfaceCard(
                  child: ListTile(
                    title: Text(
                      strings.roomsInviteUsage(
                        invite['uses'],
                        invite['max_uses'],
                      ),
                    ),
                    subtitle: Text(
                      strings.roomsInviteExpiry(
                        DateTime.fromMillisecondsSinceEpoch(
                          (invite['expires_at'] as num).toInt() * 1000,
                        ).toLocal().toString(),
                        invite['revoked'] == true,
                      ),
                    ),
                    trailing: IconButton(
                      tooltip: strings.roomsRevokeInvite,
                      icon: const Icon(Icons.link_off_rounded),
                      onPressed: _busy || invite['revoked'] == true
                          ? null
                          : () async {
                              if (await _confirm(
                                    strings.roomsRevokeInvite,
                                    strings.roomsRevokeInviteConfirm,
                                  ) &&
                                  mounted) {
                                await _run(() async {
                                  await _api.request('DELETE', [
                                    room.id,
                                    'invites',
                                    invite['id'] as String,
                                  ]);
                                });
                              }
                            },
                    ),
                  ),
                ),
              if (roster.bannedUserIds.isNotEmpty) ...[
                const SizedBox(height: AppTokens.space16),
                Text(
                  strings.roomsBannedTitle,
                  style: Theme.of(context).textTheme.titleMedium,
                ),
                for (final user in roster.bannedUserIds)
                  _surfaceCard(
                    child: ListTile(
                      title: Text(strings.roomsBannedMember),
                      trailing: TextButton(
                        onPressed: _busy
                            ? null
                            : () async {
                                if (await _confirm(
                                      strings.roomsUnban,
                                      strings.roomsUnbanConfirm,
                                    ) &&
                                    mounted) {
                                  await _run(() async {
                                    await _api.request('DELETE', [
                                      room.id,
                                      'bans',
                                      user,
                                    ]);
                                  });
                                }
                              },
                        child: Text(strings.roomsUnban),
                      ),
                    ),
                  ),
              ],
            ],
          ),
      ],
    );
  }
}
