part of 'app_strings.dart';

/// Complete bilingual copy for friend rooms, invitations, member controls,
/// room diagnostics, and room error localization.
extension AppStringsRooms on AppStrings {
  String get roomsLoginRequired => isZh
      ? '请先登录控制服务器后使用好友房间'
      : 'Sign in to the control server before using friend rooms.';
  String get roomsSessionChanged => isZh
      ? '登录账号或服务器已变化，请重新登录。'
      : 'Your signed-in account or server changed. Sign in again.';
  String get roomsSessionFormRequired => isZh
      ? '请先登录当前控制服务器后使用好友房间'
      : 'Sign in to the active control server before using friend rooms.';
  String get roomsOperationFailedGeneric => isZh
      ? '操作未完成，请检查连接后重试'
      : 'Action failed. Check your connection and retry.';

  String get roomsMe => isZh ? '我' : 'Me';
  String roomsOwnerSelf(String owner) => isZh ? '$owner（我）' : '$owner (You)';
  String get roomsUsernameUnavailable =>
      isZh ? '用户名暂不可用' : 'Username unavailable';
  String get roomsUsernameUnset => isZh ? '未设置用户名' : 'No username';
  String get roomsMemberSyncing => isZh ? '成员信息同步中' : 'Syncing member';

  String get roomsCancel => isZh ? '取消' : 'Cancel';
  String get roomsClose => isZh ? '关闭' : 'Close';
  String get roomsCopied => isZh ? '已复制' : 'Copied';
  String get roomsIpCopied => isZh ? 'IP 已复制' : 'IP copied';
  String get roomsCopyIpTooltip => isZh ? '复制 IP' : 'Copy IP';
  String get roomsManageDeviceTooltip => isZh ? '管理设备' : 'Manage device';

  String get roomsFieldPasswordLabel => isZh ? '房间密码' : 'Room password';
  String get roomsFieldPasswordHint =>
      isZh ? '8–72 字节，不会写入分享链接' : '8-72 bytes; never written into share links';
  String get roomsPasswordInvalid =>
      isZh ? '密码需为 8–72 字节' : 'Password must be 8-72 bytes';
  String get roomsFieldNameLabel => isZh ? '房间名称' : 'Room name';
  String get roomsNameInvalid =>
      isZh ? '请输入 1–64 个字符的名称' : 'Enter a 1-64 character name';
  String get roomsFieldCodeLabel => isZh ? '房间号' : 'Room code';
  String get roomsCodeInvalid =>
      isZh ? '请输入 8 位房间号' : 'Enter an 8-digit room code';
  String get roomsFieldInviteLinkLabel => isZh ? '邀请链接' : 'Invite link';
  String get roomsFieldVirtualIpLabel => isZh ? '虚拟 IP' : 'Virtual IP';
  String get roomsFieldInviteHoursLabel => isZh ? '有效小时数' : 'Valid hours';
  String get roomsFieldInviteMaxUsesLabel =>
      isZh ? '最多加入账号数' : 'Max account joins';
  String roomsIntegerRangeInvalid(int min, int max) =>
      isZh ? '请输入 $min–$max 的整数' : 'Enter an integer from $min to $max';
  String roomsHostIpInvalid(String cidr) =>
      isZh ? '请输入 $cidr 中的可用主机地址' : 'Enter a valid host address inside $cidr';

  String get roomsCreateTitle => isZh ? '创建好友房间' : 'Create friend room';
  String get roomsCreateDescription => isZh
      ? '每个账号可以创建一个房间。服务器会分配独立的 10.21.x.0/24 网段，不改变你的个人网络。'
      : 'Each account can own one room. The server assigns a dedicated 10.21.x.0/24 subnet without modifying your personal network.';
  String get roomsCreatedSuccess => isZh ? '房间已创建' : 'Room created';

  String get roomsJoinByCodeTitle => isZh ? '通过房间号加入' : 'Join by room code';
  String get roomsJoinByCodeDescription => isZh
      ? '加入后可在房间列表中连接此网络。加入多个房间不会自动把不同房间桥接在一起。'
      : 'Connect to this room after joining. Joining multiple rooms never bridges traffic between them.';
  String get roomsJoinByLinkTitle => isZh ? '通过邀请链接加入' : 'Join via invite link';
  String get roomsJoinByLinkDescription => isZh
      ? '仅加入当前控制服务器上的房间。确认前不会发送邀请，也不会自动切换服务器。'
      : 'Joins only on your active control server. Nothing is sent or switched before you confirm.';
  String get roomsJoinedSuccess =>
      isZh ? '账号已加入房间，点击“连接本机”开始互联' : 'Joined room. Select Connect to start.';

  String get roomsPersonalNetworkName => isZh ? '个人网络' : 'Personal network';
  String roomsConnectConfirmTitle(String name) =>
      isZh ? '连接$name' : 'Connect to $name';
  String roomsConnectConfirmBody(String name, bool parallelSupported) {
    if (parallelSupported) {
      return isZh
          ? '将启动个人网络，已连接的并行房间保持运行。'
          : 'Starts your personal network while connected parallel rooms remain active.';
    }
    return isZh
        ? '此平台仍使用单活动网络，将断开当前网络后连接$name。'
        : 'This platform supports one active network at a time and will switch from your current network to $name.';
  }

  String get roomsConnectedSuccess => isZh ? '已连接房间' : 'Room connected';
  String get roomsPrimaryConnectedSuccess =>
      isZh ? '网络连接已启动' : 'Network connection started';
  String get roomsDisconnectedSuccess => isZh
      ? '已断开本机，其他设备和房间保持运行'
      : 'Disconnected this device. Other devices and rooms stay online.';

  String get roomsRenameTitle => isZh ? '重命名房间' : 'Rename room';
  String get roomsChangePasswordTitle =>
      isZh ? '更改房间密码' : 'Change room password';
  String get roomsChangePasswordDescription => isZh
      ? '更改密码会同时撤销所有现有邀请链接。已加入成员不受影响；要阻止其再次加入，请封禁账号。'
      : 'Changing the password revokes all existing invites without removing current members. Ban an account to block rejoining.';
  String get roomsSettingsSaved => isZh ? '房间设置已保存' : 'Room settings saved';

  String get roomsIssueInviteTitle => isZh ? '生成邀请链接' : 'Generate invite link';
  String get roomsIssueInviteDescription => isZh
      ? '链接持有者可免密码加入。可以随时撤销；同一账号重复加入不重复消耗次数。'
      : 'Anyone with this link can join without a password. Links can be revoked anytime; repeated joins by the same account reuse one slot.';
  String get roomsShareDialogTitle => isZh ? '分享房间' : 'Share room';
  String get roomsShareDialogNotice => isZh
      ? '此链接仅在本次生成后显示。只发送给可信好友；好友可点击链接，或在 P2WLAN 中粘贴加入。'
      : 'This invite token is shown only once. Share only with trusted friends.';
  String get roomsCopyInviteLink => isZh ? '复制邀请链接' : 'Copy invite link';
  String get roomsShowPassword => isZh ? '显示密码' : 'Show password';
  String get roomsHidePassword => isZh ? '隐藏密码' : 'Hide password';

  String get roomsRemoveMemberTitle => isZh ? '移除成员' : 'Remove member';
  String get roomsBanMemberTitle => isZh ? '封禁成员' : 'Ban member';
  String roomsRemoveMemberConfirm(bool ban) => ban
      ? (isZh
            ? '该账号的所有房间设备将断开，解除封禁前无法再次加入。'
            : 'All devices under this account will disconnect and cannot rejoin until unbanned.')
      : (isZh
            ? '该账号的所有房间设备将断开，但持有有效密码或邀请时仍可重新加入。'
            : 'All devices under this account will disconnect, though valid credentials or invites still allow rejoining.');
  String roomsMemberRemovedSuccess(bool ban) => ban
      ? (isZh ? '成员已封禁' : 'Member banned')
      : (isZh ? '成员已移除' : 'Member removed');

  String get roomsAssignIpTitle => isZh ? '分配设备 IP' : 'Assign device IP';
  String get roomsAssignIpAction => isZh ? '分配 IP' : 'Assign IP';
  String get roomsAssignIpDescription => isZh
      ? 'IP 不得与其他设备重复。保存后旧连接和凭证将被撤销，该设备需要重新连接房间。'
      : 'IP must be unique in the room. Saving revokes the old credential and requires that device to reconnect.';
  String get roomsIpUnchanged =>
      isZh ? '地址未变化，无需重新连接' : 'IP unchanged; no reconnect needed';
  String get roomsIpAssignedReconnect => isZh
      ? 'IP 已分配，请让该设备重新连接房间'
      : 'IP assigned; reconnect that device to apply';

  String get roomsDeleteDeviceMenu => isZh ? '删除设备' : 'Remove device';
  String get roomsDeleteDeviceTitle => isZh ? '删除房间设备' : 'Remove room device';
  String get roomsDeleteDeviceBody => isZh
      ? '将断开该设备。其账号仍是成员，可以重新连接；要阻止重新加入，请封禁账号。'
      : 'Disconnects this device while keeping membership intact. Ban the account to prevent rejoining.';
  String get roomsDeleteDeviceSuccess =>
      isZh ? '房间设备已删除' : 'Room device removed';

  String roomsDeviceControlTitle(String action) => switch (action) {
    'disconnect' => isZh ? '断开此设备' : 'Disconnect device',
    'block' => isZh ? '禁止此设备连接此房间' : 'Block device in room',
    'unblock' => isZh ? '解除设备限制' : 'Unblock device',
    _ => isZh ? '批准此设备' : 'Approve device',
  };
  String roomsDeviceControlBody(String action) => switch (action) {
    'disconnect' => isZh ? '只断开这台设备，并停止其自动恢复连接。账号仍是成员，其他设备保持连接。之后可以在该设备上手动连接。' : 'Disconnects only this device and pauses auto-reconnect while keeping other devices connected.',
    'block' => isZh ? '这台设备将断开，解除限制前无法连接此房间。同账号其他设备不受影响。' : 'Disconnects this device and blocks it from connecting to this room until unblocked.',
    _ => isZh ? '设备获得连接资格，但不会自动上线。请在该设备上点击“连接本机”。' : 'Grants room access; click Connect on that device to bring it online.',
  };
  String roomsDeviceControlDone(String action) => isZh
      ? '${roomsDeviceControlTitle(action)}：已完成'
      : '${roomsDeviceControlTitle(action)}: done';

  String roomsLeaveConfirmTitle(bool isOwner) =>
      isOwner ? roomsDisband : roomsLeave;
  String roomsLeaveConfirmBody(bool isOwner) => isOwner
      ? (isZh
            ? '将移除所有成员并撤销房间凭证。此操作不可恢复，重新创建会获得新房间号。'
            : 'Removes all members and revokes room credentials permanently. Recreating generates a new room code.')
      : (isZh
            ? '此账号的所有设备都会退出该房间。只想让当前设备下线，请使用“断开本机”。个人网络和其他房间不受影响。'
            : 'All devices on this account will leave the room. Use Disconnect to take only this device offline.');
  String roomsLeaveSuccess(bool isOwner) => isOwner
      ? (isZh ? '房间已解散' : 'Room disbanded')
      : (isZh ? '已退出房间' : 'Left room');

  String get roomsStateStopping => isZh ? '断开中' : 'Stopping';
  String get roomsStateUnavailable => isZh ? '连接不可用' : 'Unavailable';
  String get roomsStateFailed => isZh ? '需处理' : 'Action needed';
  String get roomsStateStarting => isZh ? '本机启动' : 'Starting';
  String get roomsStateNotConnected => isZh ? '未连接' : 'Disconnected';
  String get roomsStateConnecting => isZh ? '连接中' : 'Connecting';
  String get roomsStatusStale => isZh ? '状态待更新' : 'Status updating';
  String get roomsStateWaitingFriends => isZh ? '等待好友' : 'Waiting for friends';
  String get roomsStateEncrypting => isZh ? '建立加密会话' : 'Establishing session';
  String get roomsStateProbing => isZh ? '直连探测' : 'Probing direct';
  String get roomsStateHandshaking => isZh ? '建立连接中' : 'Connecting';
  String get roomsStatePartial => isZh ? '部分链路已建立' : 'Partially connected';
  String get roomsStateMixed => isZh ? '直连与中继' : 'Direct & Relay';
  String get roomsStateDirect => isZh ? '直连已建立' : 'Direct ready';
  String get roomsStateRelay => isZh ? '中继已建立' : 'Relay ready';
  String roomsSummaryLine({
    required int online,
    required int established,
    required int direct,
    required int relay,
    required int pending,
  }) => isZh
      ? '在线 $online · 链路已建立 $established · 直连 $direct / 中继 $relay / 待建链 $pending'
      : 'Online $online · Ready $established · Direct $direct / Relay $relay / Pending $pending';

  String get roomsOwnerRole => isZh ? '房主' : 'Owner';
  String get roomsMemberRole => isZh ? '成员' : 'Member';
  String get roomsLocalTag => isZh ? '本机' : 'This device';
  String get roomsLocalParenTag => isZh ? '（本机）' : ' (this device)';
  String get roomsLocalNotConnected => isZh ? '本机未连接' : 'Not connected';
  String get roomsSyncingAddress => isZh ? '地址待同步' : 'Syncing IP';
  String get roomsWaitingDiscovery => isZh ? '等待发现' : 'Discovering';
  String get roomsPathDirect => isZh ? '直连' : 'Direct';
  String get roomsPathRelay => isZh ? '中继' : 'Relay';
  String get roomsNoMeasureLocal => isZh ? '无需测量' : 'N/A';
  String get roomsDeviceBadgeBlocked => isZh ? '已禁止' : 'Blocked';
  String get roomsDeviceBadgePending => isZh ? '待审批' : 'Pending';
  String get roomsDeviceBadgePaused => isZh ? '已断开' : 'Paused';
  String get roomsDeviceBadgeOnline => isZh ? '在线' : 'Online';
  String get roomsDeviceFallbackName => isZh ? '设备' : 'Device';
  String get roomsVirtualIpPending => isZh ? '待分配' : 'Unassigned';
  String get roomsConnectionFieldLabel => isZh ? '连接' : 'Path';
  String get roomsDataPlaneFieldLabel => isZh ? '房间数据' : 'Room data';
  String get roomsLatencyFieldLabel => isZh ? '端到端延迟' : 'Latency';
  String roomsDevicesAndLinksHeader(int count) =>
      isZh ? '设备与连接 · $count' : 'Devices & links · $count';
  String get roomsNoDevicesYet => isZh
      ? '还没有设备连接。连接房间后，设备 IP 和连接质量会显示在这里。'
      : 'No devices yet. Virtual IPs and link quality appear once connected.';
  String roomsUserDeviceCount(int count) =>
      isZh ? '$count 台设备' : (count == 1 ? '1 device' : '$count devices');
  String get roomsUserNoDevices => isZh ? '尚无设备连接' : 'No connected devices';
  String get roomsLocalDeviceInfoNote =>
      isZh ? '本机在此房间的连接信息' : 'Connection info for this device in the room';
  String get roomsNoRealtimeLinkNote => isZh
      ? '当前没有可用的实时链路信息。设备连接后可查看链路与实测延迟。'
      : 'No live link metrics yet. Connect to inspect path quality and RTT.';
  String get roomsRoomChangedRetry => isZh
      ? '房间或登录状态已变化，请关闭详情后重试。'
      : 'Room or session state changed. Close details and retry.';
  String roomsCidrLabel(String cidr) => isZh ? '房间网段：$cidr' : 'Subnet: $cidr';
  String roomsPlatformLabel(String platform) =>
      isZh ? '系统：$platform' : 'OS: $platform';
  String roomsVersionLabel(String version) =>
      isZh ? '版本：$version' : 'Version: $version';
  String roomsDetailPingHint(String label) => isZh
      ? '房间数据：$label\n链路与收包状态不代表系统 ping 一定可达。'
      : 'Room data: $label\nTunnel link state does not guarantee OS ICMP ping reachability.';

  String get roomsLegacyUsernameHint => isZh
      ? '当前控制服务器尚未提供用户名，更新服务器后可同步显示。'
      : 'Control server did not provide usernames; upgrade the server to sync member names.';
  String roomsMemberListHeader(bool isOwner, int count) => isZh
      ? '${isOwner ? '成员管理' : '房间成员'} · $count'
      : '${isOwner ? 'Manage members' : 'Members'} · $count';
  String roomsInviteUsage(Object uses, Object maxUses) =>
      isZh ? '已使用 $uses / $maxUses 次' : 'Used $uses / $maxUses times';
  String roomsInviteExpiry(String when, bool revoked) => isZh
      ? '有效期至 $when${revoked ? ' · 已撤销' : ''}'
      : 'Expires $when${revoked ? ' · Revoked' : ''}';
  String roomsPendingApprovalNotice(int count) => isZh
      ? '有 $count 台设备等待房主审批，请在下方设备列表中批准或拒绝。'
      : '$count device request(s) awaiting owner approval below.';

  String get roomsDataUnverified => isZh ? '数据状态未验证' : 'Data path unverified';
  String get roomsDataAuthValid => isZh ? '房间授权有效' : 'Authorized';
  String get roomsDataMemberSyncing => isZh ? '成员授权待同步' : 'Syncing member auth';
  String get roomsDataSourceRejected => isZh ? '源地址被拒绝' : 'Source IP rejected';
  String get roomsDataIpMappingBad => isZh ? '地址映射异常' : 'IP mapping mismatch';
  String get roomsDataLocalIpSyncing =>
      isZh ? '本机地址待同步' : 'Local IP out of sync';
  String get roomsDataAclDenied => isZh ? '访问规则已阻止' : 'Blocked by ACL';
  String get roomsDataAuthExpired => isZh ? '房间授权已过期' : 'Authorization expired';
  String get roomsDataAuthPending => isZh ? '房间授权待同步' : 'Syncing room auth';
  String get roomsDataPacketRejected => isZh ? '房间数据包被拒绝' : 'Packet rejected';
  String get roomsDataRecentRx => isZh ? '近期已收房间数据' : 'Recent RX verified';
  String get roomsDataNotRxYet => isZh ? '尚未验证收包' : 'No RX verified yet';

  String localizeRoomError(Object error) {
    if (error is! RoomException) return roomsOperationFailedGeneric;
    return switch (error.code) {
      'server_invalid' => isZh ? '控制服务器地址无效' : 'Invalid control server URL',
      'auth_required' => isZh ? '请先登录' : 'Please sign in first',
      'timeout' =>
        isZh
            ? '房间服务请求超时，请刷新后确认操作结果'
            : 'Room request timed out. Refresh to check state.',
      'network' =>
        isZh
            ? '无法访问房间服务，请检查网络和服务器版本'
            : 'Cannot reach room service. Check network and server version.',
      'response_too_large' =>
        isZh ? '房间服务响应超过大小限制' : 'Room service response exceeded size limit.',
      'invalid_response' =>
        isZh ? '服务器响应格式无效' : 'Invalid server response format',
      'room_unsupported' =>
        isZh
            ? '当前服务器不支持此版本的好友房间'
            : 'This server does not support friend rooms v1.',
      'invite_too_long' => isZh ? '邀请链接过长' : 'Invite link is too long',
      'invite_format_invalid' =>
        isZh ? '请输入完整的 P2WLAN 房间邀请链接' : 'Enter a valid P2WLAN invite link.',
      'invite_server_mismatch' =>
        isZh ? '邀请来自其他控制服务器。请先在设置中确认并登录该服务器，当前登录凭证不会被发送过去。' : 'This invite belongs to another control server. Switch and sign in there first.',
      'invite_credential_invalid' =>
        isZh ? '邀请链接中的房间号或凭证无效' : 'Invalid room code or token in invite link.',
      'room_device_blocked' =>
        isZh ? '此设备已被禁止连接该房间，请解除限制后重试' : 'This device is blocked in this room.',
      'room_device_pending' =>
        isZh
            ? '此设备正在等待房主审批，请批准后在本机重新连接'
            : 'This device is pending owner approval.',
      'room_device_paused' =>
        isZh
            ? '此设备已被远程断开，请在本机手动连接'
            : 'This device was disconnected remotely; reconnect manually.',
      'room_exists' =>
        isZh ? '每个账号最多创建一个房间' : 'Each account may create at most one room.',
      'room_join' => isZh ? '无法加入：房间号、密码或邀请无效，房间已锁定，或账号已被封禁' : 'Unable to join: check room code, credentials, lock state, or ban status.',
      'room_access' =>
        isZh
            ? '无权操作该房间，或你已不再是成员'
            : 'No permission for this room, or you are no longer a member.',
      'room_invalid' => isZh ? '输入无效，请检查名称、密码、IP 或邀请设置' : 'Invalid input. Check room name, password, IP, or invite parameters.',
      'room_ip_conflict' => isZh ? '该 IP 无法分配，请检查网段或选择未占用的地址' : 'Cannot assign this IP; choose a free address inside the room subnet.',
      'room_device_state_conflict' =>
        isZh
            ? '此设备状态已变化，申请可能已被处理，请查看最新状态'
            : 'Device state changed concurrently; refresh to inspect.',
      'room_invite_limit' =>
        isZh
            ? '有效邀请已达上限，请先撤销不再使用的邀请'
            : 'Active invite limit reached. Revoke unused invites first.',
      'room_conflict' =>
        isZh
            ? '操作与当前房间状态冲突，请刷新后重试'
            : 'Operation conflicts with current room state. Refresh and retry.',
      'room_exhausted' =>
        isZh
            ? '服务器没有可用子网或房间 IP，请联系管理员'
            : 'Server has no free room subnets or IPs available.',
      'room_rate_limit' =>
        isZh
            ? '加入尝试过于频繁，请一分钟后重试'
            : 'Too many join attempts. Wait a minute and retry.',
      'auth_expired' =>
        isZh ? '登录状态已失效，请重新登录' : 'Session expired. Please sign in again.',
      'old_single_runtime_stop_failed' =>
        isZh ? '旧的单房间运行时未能停止' : 'Failed to stop previous single-room runtime.',
      'old_network_stop_failed' =>
        isZh
            ? '旧网络未能停止，未切换网络'
            : 'Failed to stop previous network; network unchanged.',
      'parallel_room_stop_failed' =>
        isZh
            ? '本地并行房间未能停止，尚未退出'
            : 'Failed to stop parallel room locally; did not leave room.',
      'local_room_stop_failed' =>
        isZh
            ? '本地房间网络无法停止，尚未退出房间'
            : 'Failed to stop local room network; did not leave room.',
      _ =>
        error.message.isNotEmpty ? error.message : roomsOperationFailedGeneric,
    };
  }
}
