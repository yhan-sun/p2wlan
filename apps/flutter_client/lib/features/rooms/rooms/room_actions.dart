part of '../rooms_page.dart';

extension _RoomsActions on _RoomsPageState {
  Future<void> _run(
    Future<void> Function() operation, {
    String? success,
  }) async {
    if (_busy || !mounted) return;
    if (!_sameSession) {
      _update(() => _operationError = _strings.roomsSessionChanged);
      return;
    }
    _generation++;
    _update(() {
      _busy = true;
      _operationError = null;
    });
    try {
      await operation();
      if (mounted && _sameSession && success != null) _notify(success);
    } catch (error) {
      if (mounted && _sameSession) {
        _update(() => _operationError = _message(error));
      }
    } finally {
      _update(() => _busy = false);
    }
    while (mounted && _refreshing) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    if (mounted) await _refresh();
  }

  void _notify(String message) {
    showAppNotice(context, content: Text(message));
  }

  Future<bool> _confirm(String title, String message) async {
    final strings = _strings;
    return await showDialog<bool>(
          context: context,
          builder: (context) => AlertDialog(
            title: Text(title),
            content: Text(message),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: Text(strings.roomsCancel),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(context, true),
                child: Text(strings.roomsConfirmAction),
              ),
            ],
          ),
        ) ??
        false;
  }

  Future<List<String>?> _form(
    String title,
    List<_RoomField> fields, {
    String? description,
  }) async {
    if (!_sameSession) {
      _update(() => _error = _strings.roomsSessionFormRequired);
      return null;
    }
    return showDialog<List<String>>(
      context: context,
      builder: (_) => AppStringsScope(
        strings: _strings,
        child: _RoomInputDialog(
          title: title,
          fields: fields,
          description: description,
        ),
      ),
    );
  }

  _RoomField get _passwordField {
    final strings = _strings;
    return _RoomField(
      strings.roomsFieldPasswordLabel,
      fieldKey: '房间密码',
      secret: true,
      maxLength: 72,
      hint: strings.roomsFieldPasswordHint,
      validate: (value) {
        final length = utf8.encode(value ?? '').length;
        return length < 8 || length > 72 ? strings.roomsPasswordInvalid : null;
      },
    );
  }

  _RoomField _nameField([String initial = '']) {
    final strings = _strings;
    return _RoomField(
      strings.roomsFieldNameLabel,
      fieldKey: '房间名称',
      initial: initial,
      maxLength: 64,
      validate: (value) =>
          value == null ||
              value.trim().isEmpty ||
              value.runes.length > 64 ||
              RegExp(r'[\r\n\x00]').hasMatch(value)
          ? strings.roomsNameInvalid
          : null,
    );
  }

  Future<void> _create() async {
    final strings = _strings;
    final values = await _form(strings.roomsCreateTitle, [
      _nameField(),
      _passwordField,
    ], description: strings.roomsCreateDescription);
    if (values == null || !mounted) return;
    await _run(() async {
      _selectedId = (await _api.create(values[0].trim(), values[1])).id;
    }, success: strings.roomsCreatedSuccess);
  }

  Future<void> _join() async {
    final strings = _strings;
    final values = await _form(strings.roomsJoinByCodeTitle, [
      _RoomField(
        strings.roomsFieldCodeLabel,
        fieldKey: '房间号',
        maxLength: 8,
        number: true,
        validate: (value) => RegExp(r'^[0-9]{8}$').hasMatch(value?.trim() ?? '')
            ? null
            : strings.roomsCodeInvalid,
      ),
      _passwordField,
    ], description: strings.roomsJoinByCodeDescription);
    if (values == null || !mounted) return;
    await _run(() async {
      _selectedId = (await _api.join(values[0].trim(), password: values[1])).id;
    }, success: strings.roomsJoinedSuccess);
  }

  Future<void> _joinWithLink([String initial = '']) async {
    if (!mounted || _busy) return;
    final strings = _strings;
    final values = await _form(strings.roomsJoinByLinkTitle, [
      _RoomField(
        strings.roomsFieldInviteLinkLabel,
        fieldKey: '邀请链接',
        initial: initial,
        multiline: true,
        maxLength: 4096,
        validate: (value) {
          try {
            RoomInvitation.parse(value ?? '', _api.server);
            return null;
          } catch (error) {
            return _message(error);
          }
        },
      ),
    ], description: strings.roomsJoinByLinkDescription);
    if (values == null || !mounted) return;
    await _run(() async {
      final invite = RoomInvitation.parse(values[0], _api.server);
      _selectedId = (await _api.join(invite.code, invitation: invite.token)).id;
    }, success: strings.roomsJoinedSuccess);
  }

  Future<void> _connect(FriendRoom? room) async {
    if (!_canConnect || _busy) return;
    final strings = _strings;
    if (_parallel.supported && room != null) {
      await _run(() async {
        if (widget.settingsStore.settings.networkId == room.id) {
          final stopped = await widget.statusStore.stopPrimaryDaemon();
          if (!stopped.ok) {
            throw const RoomException(
              '旧的单房间运行时未能停止',
              code: 'old_single_runtime_stop_failed',
            );
          }
          await widget.settingsStore.updateSettings(
            personalNetworkSettings(widget.settingsStore.settings),
          );
        }
        if (!mounted || !_sameSession) return;
        final result = await _parallel.connect(room);
        if (!result.ok) throw RoomException(result.message);
      }, success: strings.roomsConnectedSuccess);
      return;
    }
    final name = room?.name ?? strings.roomsPersonalNetworkName;
    if (!await _confirm(
          strings.roomsConnectConfirmTitle(name),
          strings.roomsConnectConfirmBody(name, _parallel.supported),
        ) ||
        !mounted) {
      return;
    }
    await _run(() async {
      final stopped = await widget.statusStore.stopPrimaryDaemon();
      if (!stopped.ok) {
        throw const RoomException(
          '旧网络未能停止，未切换网络',
          code: 'old_network_stop_failed',
        );
      }
      if (!mounted || !_sameSession) return;
      final current = widget.settingsStore.settings;
      final next = room == null
          ? (isRoomNetwork(current.networkId)
                ? personalNetworkSettings(current)
                : current)
          : selectRoomSettings(current, room);
      if (room != null) roomProfileId(next);
      await widget.settingsStore.updateSettings(next);
      if (!mounted || !_sameSession) return;
      final started = await widget.statusStore.startDaemon();
      if (!started.ok) throw RoomException(started.message);
    }, success: strings.roomsPrimaryConnectedSuccess);
  }

  Future<void> _disconnectRoom(FriendRoom room) async {
    final strings = _strings;
    await _run(() async {
      final result =
          _parallel.session(room.id) == null &&
              widget.settingsStore.settings.networkId == room.id
          ? await widget.statusStore.stopPrimaryDaemon()
          : await _parallel.disconnect(room.id);
      if (!result.ok) throw RoomException(result.message);
      await _parallel.forgetConnectionIntent(room);
    }, success: strings.roomsDisconnectedSuccess);
  }

  Future<void> _copyRoomCode(FriendRoom room) async {
    await Clipboard.setData(ClipboardData(text: room.code));
    if (mounted) _notify(_strings.roomsCodeCopied);
  }

  Future<void> _edit(FriendRoom room, bool password) async {
    final strings = _strings;
    final values = await _form(
      password ? strings.roomsChangePasswordTitle : strings.roomsRenameTitle,
      [password ? _passwordField : _nameField(room.name)],
      description: password ? strings.roomsChangePasswordDescription : null,
    );
    if (values == null || !mounted) return;
    await _run(() async {
      await _api.request(
        'PATCH',
        [room.id],
        {
          password ? 'password' : 'name': password
              ? values[0]
              : values[0].trim(),
        },
      );
    }, success: strings.roomsSettingsSaved);
  }

  Future<void> _issueInvite(FriendRoom room) async {
    final strings = _strings;
    final values = await _form(strings.roomsIssueInviteTitle, [
      _RoomField(
        strings.roomsFieldInviteHoursLabel,
        initial: '24',
        number: true,
        validate: (v) => _range(v, 1, 168),
      ),
      _RoomField(
        strings.roomsFieldInviteMaxUsesLabel,
        initial: '10',
        number: true,
        validate: (v) => _range(v, 1, 1000),
      ),
    ], description: strings.roomsIssueInviteDescription);
    if (values == null || !mounted) return;
    await _run(() async {
      final data = await _api.request(
        'POST',
        [room.id, 'invites'],
        {
          'ttl_seconds': int.parse(values[0].trim()) * 3600,
          'max_uses': int.parse(values[1].trim()),
        },
      );
      final token = data['invite_token'] as String? ?? '';
      final link = RoomInvitation(
        _api.server,
        room.code,
        token,
      ).toUri().toString();
      RoomInvitation.parse(link, _api.server);
      if (!mounted) return;
      await showDialog<void>(
        context: context,
        builder: (context) => AppStringsScope(
          strings: _strings,
          child: _ShareInviteDialog(room: room, link: link),
        ),
      );
    });
  }

  String? _range(String? value, int min, int max) {
    final number = int.tryParse(value?.trim() ?? '');
    return number == null || number < min || number > max
        ? _strings.roomsIntegerRangeInvalid(min, max)
        : null;
  }

  Future<void> _removeMember(FriendRoom room, String user, bool ban) async {
    final strings = _strings;
    if (!await _confirm(
          ban ? strings.roomsBanMemberTitle : strings.roomsRemoveMemberTitle,
          strings.roomsRemoveMemberConfirm(ban),
        ) ||
        !mounted) {
      return;
    }
    await _run(() async {
      await _api.request(ban ? 'PUT' : 'DELETE', [
        room.id,
        ban ? 'bans' : 'members',
        user,
      ]);
    }, success: strings.roomsMemberRemovedSuccess(ban));
  }

  Future<void> _changeIp(FriendRoom room, Map<String, dynamic> device) async {
    final strings = _strings;
    final values = await _form(strings.roomsAssignIpTitle, [
      _RoomField(
        strings.roomsFieldVirtualIpLabel,
        initial: device['virtual_ip'] as String? ?? '',
        maxLength: 15,
        validate: (value) => validRoomIp(value?.trim() ?? '', room.cidr)
            ? null
            : strings.roomsHostIpInvalid(room.cidr),
      ),
    ], description: strings.roomsAssignIpDescription);
    if (values == null || !mounted) return;
    if (values[0].trim() == device['virtual_ip']) {
      _notify(strings.roomsIpUnchanged);
      return;
    }
    await _run(() async {
      final result = await _api.request(
        'PATCH',
        [room.id, 'devices', device['id'] as String],
        {'virtual_ip': values[0].trim()},
      );
      if (mounted && _sameSession) {
        _notify(
          result['reconnect_required'] == false
              ? strings.roomsIpUnchanged
              : strings.roomsIpAssignedReconnect,
        );
      }
    });
  }

  Future<void> _deleteDevice(
    FriendRoom room,
    Map<String, dynamic> device,
  ) async {
    final strings = _strings;
    if (!await _confirm(
          strings.roomsDeleteDeviceTitle,
          strings.roomsDeleteDeviceBody,
        ) ||
        !mounted) {
      return;
    }
    await _run(() async {
      await _api.request('DELETE', [
        room.id,
        'devices',
        device['id'] as String,
      ]);
    }, success: strings.roomsDeleteDeviceSuccess);
  }

  Map<String, dynamic>? _accessFor(
    FriendRoom room,
    Map<String, dynamic> device,
  ) {
    for (final access
        in _rosters[room.id]?.deviceAccess ?? <Map<String, dynamic>>[]) {
      if ((device['id'] != null && access['device_id'] == device['id']) ||
          (device['public_key'] != null &&
              access['public_key'] == device['public_key'])) {
        return access;
      }
    }
    return null;
  }

  bool _isLocalDevice(FriendRoom room, Map<String, dynamic> device) {
    final identity = _localIdentities[room.id];
    if (identity == null) return false;
    return (identity['node_id']!.isNotEmpty &&
            (device['id'] == identity['node_id'] ||
                device['node_id'] == identity['node_id'])) ||
        (identity['public_key'] != null &&
            _accessFor(room, device)?['public_key'] == identity['public_key']);
  }

  Future<void> _controlDevice(
    FriendRoom room,
    Map<String, dynamic> device,
    Map<String, dynamic> access,
    String action,
  ) async {
    final strings = _strings;
    if (!await _confirm(
          strings.roomsDeviceControlTitle(action),
          strings.roomsDeviceControlBody(action),
        ) ||
        !mounted) {
      return;
    }
    await _run(() async {
      await _api.request('POST', [
        room.id,
        'device-access',
        access['id'] as String,
        action,
      ]);
      if (_isLocalDevice(room, device) &&
          (action == 'disconnect' || action == 'block')) {
        final stopped = await _parallel.disconnect(room.id);
        if (!stopped.ok) throw RoomException(stopped.message);
        if (widget.settingsStore.settings.networkId == room.id && _canConnect) {
          final primary = await widget.statusStore.stopPrimaryDaemon();
          if (!primary.ok) throw RoomException(primary.message);
        }
        await _parallel.forgetConnectionIntent(room);
      }
    }, success: strings.roomsDeviceControlDone(action));
  }

  Future<void> _leave(FriendRoom room) async {
    final strings = _strings;
    if (!await _confirm(
          strings.roomsLeaveConfirmTitle(room.isOwner),
          strings.roomsLeaveConfirmBody(room.isOwner),
        ) ||
        !mounted) {
      return;
    }
    await _run(() async {
      final result = await _parallel.disconnect(room.id);
      if (!result.ok) {
        throw const RoomException(
          '本地并行房间未能停止，尚未退出',
          code: 'parallel_room_stop_failed',
        );
      }
      if (widget.settingsStore.settings.networkId == room.id) {
        if (_canConnect) {
          final stopped = await widget.statusStore.stopPrimaryDaemon();
          if (!stopped.ok) {
            throw const RoomException(
              '本地房间网络无法停止，尚未退出房间',
              code: 'local_room_stop_failed',
            );
          }
        }
      }
      await _parallel.forgetConnectionIntent(room);
      await _api.request(room.isOwner ? 'DELETE' : 'POST', [
        room.id,
        if (!room.isOwner) 'leave',
      ]);
      if (widget.settingsStore.settings.networkId == room.id) {
        await widget.settingsStore.updateSettings(
          personalNetworkSettings(widget.settingsStore.settings),
        );
      }
      _selectedId = null;
    }, success: strings.roomsLeaveSuccess(room.isOwner));
  }
}
