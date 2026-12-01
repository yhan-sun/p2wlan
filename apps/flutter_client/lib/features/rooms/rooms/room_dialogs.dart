part of '../rooms_page.dart';

extension _RoomsDialogs on _RoomsPageState {
  Future<void> _showRoomDeviceDetails(
    FriendRoom room,
    Map<String, dynamic> device,
  ) async {
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => AnimatedBuilder(
        animation: _roomViewRevision,
        builder: (context, _) {
          final strings = AppStrings.fromCode(
            widget.settingsStore.settings.languageCode,
          );
          final colors = P2WlanColors.of(context);
          final snapshot = _sameSession ? _roomSnapshot(room) : null;
          final peers = snapshot != null && !snapshot.peerSnapshotStale
              ? snapshot.peers
              : <PeerSnapshot>[];
          final candidates =
              _rosters[room.id]?.devices ?? <Map<String, dynamic>>[];
          var current = device;
          for (final candidate in candidates) {
            if (device['id'] != null && candidate['id'] == device['id']) {
              current = candidate;
              break;
            }
          }
          final peer = roomPeerForDevice(current, peers);
          final local = roomDeviceIsSnapshotLocal(current, snapshot);
          final available = _sameSession && _rooms.any((r) => r.id == room.id);
          final user = current['user_id'] as String? ?? '';
          final dataLabel = localizedRoomDeviceDataLabel(
            strings,
            current,
            snapshot,
          );
          return DeviceDetailsDialog(
            strings: strings,
            peer: peer,
            contextHeader: Align(
              alignment: Alignment.centerLeft,
              child: Text(
                '${room.name} · ${user == room.ownerId ? strings.roomsOwnerRole : strings.roomsMemberRole} · ${_memberLabel(user, strings)}\n${strings.roomsDetailPingHint(dataLabel)}',
                style: TextStyle(color: colors.textSecondary, height: 1.4),
              ),
            ),
            content: !available
                ? Text(strings.roomsRoomChangedRetry)
                : peer != null
                ? null
                : Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      _deviceCard(
                        room,
                        current,
                        snapshot,
                        peers,
                        strings,
                        interactive: false,
                      ),
                      const SizedBox(height: AppTokens.space8),
                      Text(
                        local
                            ? strings.roomsLocalDeviceInfoNote
                            : strings.roomsNoRealtimeLinkNote,
                        style: TextStyle(color: colors.textSecondary),
                      ),
                      const SizedBox(height: AppTokens.space12),
                      SelectableText(
                        strings.roomsCidrLabel(room.cidr),
                        style: const TextStyle(
                          fontFeatures: AppTokens.tabularFontFeatures,
                        ),
                      ),
                      if ((current['platform'] as String? ?? '').isNotEmpty)
                        Text(
                          strings.roomsPlatformLabel(
                            current['platform'] as String,
                          ),
                        ),
                      if ((current['app_version'] as String? ?? '').isNotEmpty)
                        Text(
                          strings.roomsVersionLabel(
                            current['app_version'] as String,
                          ),
                        ),
                    ],
                  ),
            onCopy: (value, _) async {
              await Clipboard.setData(ClipboardData(text: value));
              if (mounted) _notify(strings.roomsCopied);
            },
          );
        },
      ),
    );
  }
}

class _ShareInviteDialog extends StatelessWidget {
  const _ShareInviteDialog({required this.room, required this.link});

  final FriendRoom room;
  final String link;

  @override
  Widget build(BuildContext context) {
    final strings = AppStringsScope.of(context);
    final colors = P2WlanColors.of(context);
    return AlertDialog(
      title: Text(strings.roomsShareDialogTitle),
      content: SizedBox(
        width: 460,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '${room.name} · ${room.code}',
                style: Theme.of(context).textTheme.titleSmall
                    ?.copyWith(fontFeatures: AppTokens.tabularFontFeatures),
              ),
              const SizedBox(height: AppTokens.space12),
              Text(
                strings.roomsShareDialogNotice,
                style: TextStyle(color: colors.textSecondary, height: 1.4),
              ),
              const SizedBox(height: AppTokens.space12),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(AppTokens.space12),
                decoration: BoxDecoration(
                  color: colors.surfaceMuted,
                  borderRadius: BorderRadius.circular(AppTokens.radiusSm),
                  border: Border.all(color: colors.border),
                ),
                child: SelectableText(
                  link,
                  style: const TextStyle(
                    fontFamily: 'monospace',
                    fontSize: 12,
                    height: 1.35,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(strings.roomsClose),
        ),
        FilledButton.icon(
          onPressed: () async {
            await Clipboard.setData(ClipboardData(text: link));
            if (context.mounted) Navigator.pop(context);
          },
          icon: const Icon(Icons.copy_rounded),
          label: Text(strings.roomsCopyInviteLink),
        ),
      ],
    );
  }
}

class _RoomField {
  const _RoomField(
    this.label, {
    this.fieldKey,
    this.initial = '',
    this.hint,
    this.secret = false,
    this.multiline = false,
    this.number = false,
    this.maxLength = 128,
    this.validate,
  });

  final String label;
  final String? fieldKey;
  final String initial;
  final String? hint;
  final bool secret;
  final bool multiline;
  final bool number;
  final int maxLength;
  final String? Function(String?)? validate;
}

class _RoomInputDialog extends StatefulWidget {
  const _RoomInputDialog({
    required this.title,
    required this.fields,
    this.description,
  });

  final String title;
  final List<_RoomField> fields;
  final String? description;

  @override
  State<_RoomInputDialog> createState() => _RoomInputDialogState();
}

class _RoomInputDialogState extends State<_RoomInputDialog> {
  final _formKey = GlobalKey<FormState>();
  late final _controllers = widget.fields
      .map((field) => TextEditingController(text: field.initial))
      .toList();
  late final _obscured = widget.fields.map((field) => field.secret).toList();

  @override
  void dispose() {
    for (final controller in _controllers) {
      controller.dispose();
    }
    super.dispose();
  }

  void _submit() {
    if (_formKey.currentState?.validate() == true) {
      Navigator.pop(
        context,
        _controllers.map((controller) => controller.text).toList(),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final strings = AppStringsScope.of(context);
    final colors = P2WlanColors.of(context);
    return AlertDialog(
      title: Text(widget.title),
      content: SizedBox(
        width: 460,
        child: SingleChildScrollView(
          child: Form(
            key: _formKey,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (widget.description != null) ...[
                  Text(
                    widget.description!,
                    style: TextStyle(color: colors.textSecondary, height: 1.45),
                  ),
                  const SizedBox(height: AppTokens.space20),
                ],
                for (var i = 0; i < widget.fields.length; i++)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 14),
                    child: TextFormField(
                      key: ValueKey(
                        widget.fields[i].fieldKey ?? widget.fields[i].label,
                      ),
                      controller: _controllers[i],
                      autofocus: i == 0,
                      obscureText: _obscured[i],
                      autocorrect: false,
                      enableSuggestions: !widget.fields[i].secret,
                      maxLength: widget.fields[i].maxLength,
                      maxLines: widget.fields[i].multiline ? 4 : 1,
                      keyboardType: widget.fields[i].multiline
                          ? TextInputType.multiline
                          : widget.fields[i].number
                          ? TextInputType.number
                          : TextInputType.text,
                      textInputAction: widget.fields[i].multiline
                          ? TextInputAction.newline
                          : i + 1 < widget.fields.length
                          ? TextInputAction.next
                          : TextInputAction.done,
                      onFieldSubmitted: widget.fields[i].multiline
                          ? null
                          : i + 1 == widget.fields.length
                          ? (_) => _submit()
                          : null,
                      decoration: InputDecoration(
                        labelText: widget.fields[i].label,
                        helperText: widget.fields[i].hint,
                        border: const OutlineInputBorder(),
                        suffixIcon: widget.fields[i].secret
                            ? IconButton(
                                tooltip: _obscured[i]
                                    ? strings.roomsShowPassword
                                    : strings.roomsHidePassword,
                                icon: Icon(
                                  _obscured[i]
                                      ? Icons.visibility_outlined
                                      : Icons.visibility_off_outlined,
                                  size: 18,
                                ),
                                onPressed: () => setState(
                                  () => _obscured[i] = !_obscured[i],
                                ),
                              )
                            : null,
                      ),
                      validator: widget.fields[i].validate,
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(strings.roomsCancel),
        ),
        FilledButton(
          onPressed: _submit,
          child: Text(strings.roomsConfirmAction),
        ),
      ],
    );
  }
}
