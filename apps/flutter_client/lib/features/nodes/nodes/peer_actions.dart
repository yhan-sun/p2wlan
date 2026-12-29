part of '../nodes_page.dart';

/// The catalog and standalone peer route use the same control-plane actions,
/// confirmations, clipboard feedback and error handling.
mixin _PeerActions<T extends StatefulWidget> on State<T> {
  SettingsStore get _actionSettingsStore;
  StatusStore get _actionStatusStore;
  ControlApi get _controlApi;
  ValueChanged<bool>? get onPeerOperationBusyChanged;
  void _peerRemoved(String nodeId);

  String? _copiedKey;
  Timer? _copyFeedbackTimer;
  String? _busyPeerId;

  @override
  void dispose() {
    _copyFeedbackTimer?.cancel();
    super.dispose();
  }

  Future<void> _copy(String value, String key) async {
    if (value.trim().isEmpty) return;
    final store = _actionStatusStore;
    final revision = store.sessionRevision;
    bool isCurrent() =>
        _actionStatusStore == store && store.sessionRevision == revision;
    try {
      await Clipboard.setData(ClipboardData(text: value));
    } catch (_) {
      if (mounted && isCurrent()) {
        _showSnack(stringsOf(context).copyFailedRetry);
      }
      return;
    }
    if (!mounted || !isCurrent()) return;
    setState(() => _copiedKey = key);
    showAppNotice(context, content: Text(stringsOf(context).copied));
    _copyFeedbackTimer?.cancel();
    _copyFeedbackTimer = Timer(AppTokens.durationCopyFeedback, () {
      if (mounted && _copiedKey == key) setState(() => _copiedKey = null);
    });
  }

  void _showSnack(String message) {
    if (!mounted) return;
    showAppNotice(context, content: Text(message));
  }

  bool _acceptsAccount(AppSettings settings) =>
      mounted &&
      accountSessionKey(settings) ==
          accountSessionKey(_actionSettingsStore.settings);

  Future<void> _editPeer(
    PeerSnapshot peer, {
    bool Function()? acceptsPeer,
  }) async {
    if (_busyPeerId != null) return;
    final strings = stringsOf(context);
    final settings = _actionSettingsStore.settings;
    final revision = _actionStatusStore.sessionRevision;
    bool isCurrent() =>
        _acceptsAccount(settings) &&
        revision == _actionStatusStore.sessionRevision;
    final result = await _promptDeviceName(
      initialName: peer.displayName,
      title: strings.renameDevice,
    );
    if (result == null ||
        !isCurrent() ||
        acceptsPeer?.call() == false ||
        _busyPeerId != null) {
      return;
    }
    setState(() => _busyPeerId = peer.nodeId);
    onPeerOperationBusyChanged?.call(true);
    try {
      final savedName = await _controlApi.renameDevice(
        controlServer: settings.controlServer,
        authToken: settings.authToken,
        deviceId: peer.nodeId,
        deviceName: result,
      );
      if (!isCurrent()) return;
      _showSnack(strings.deviceNameSynced(savedName));
      await _actionStatusStore.refresh();
    } catch (error) {
      if (!isCurrent()) return;
      _showSnack(strings.deviceRenameFailed);
    } finally {
      if (mounted && _busyPeerId == peer.nodeId) {
        setState(() => _busyPeerId = null);
        onPeerOperationBusyChanged?.call(false);
      }
    }
  }

  /// Removes a device from the control plane. Returns true only when the
  /// control-plane deletion succeeded and the peer is now hidden; false when
  /// the user cancelled or the deletion failed.
  Future<bool> _deletePeer(
    PeerSnapshot peer, {
    bool Function()? acceptsPeer,
  }) async {
    if (_busyPeerId != null) return false;
    final strings = stringsOf(context);
    final settings = _actionSettingsStore.settings;
    final revision = _actionStatusStore.sessionRevision;
    bool isCurrent() =>
        _acceptsAccount(settings) &&
        revision == _actionStatusStore.sessionRevision;
    final confirmed = await showDialog<bool>(
      context: context,
      animationStyle: AppMotion.dialogStyleOf(context),
      builder: (dialogContext) => DeviceModalFrame(
        title: strings.removeDevice,
        closeTooltip: strings.close,
        onClose: () => Navigator.of(dialogContext).pop(false),
        actions: [
          deviceSoftAction(
            label: strings.cancel,
            onPressed: () => Navigator.of(dialogContext).pop(false),
          ),
          FilledButton.icon(
            style: AppButtonStyles.dangerFilled(context),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            icon: const Icon(Icons.delete_outline_rounded, size: 17),
            label: Text(strings.removeDevice),
          ),
        ],
        child: _RemoveDeviceDialogContent(peer: peer, strings: strings),
      ),
    );
    if (confirmed != true ||
        !isCurrent() ||
        acceptsPeer?.call() == false ||
        _busyPeerId != null) {
      return false;
    }
    setState(() => _busyPeerId = peer.nodeId);
    onPeerOperationBusyChanged?.call(true);
    try {
      await _controlApi.deleteDevice(
        controlServer: settings.controlServer,
        authToken: settings.authToken,
        deviceId: peer.nodeId,
      );
      if (!isCurrent()) return false;
      _peerRemoved(peer.nodeId);
      await _actionStatusStore.refresh();
      if (!isCurrent()) return false;
      _showSnack(strings.deviceRemoved(peer.displayName));
      return true;
    } catch (error) {
      if (!isCurrent()) return false;
      _showSnack(strings.deviceRemoveFailed);
      return false;
    } finally {
      if (mounted && _busyPeerId == peer.nodeId) {
        setState(() => _busyPeerId = null);
        onPeerOperationBusyChanged?.call(false);
      }
    }
  }

  Future<void> _showSpeedTest(
    PeerSnapshot peer, {
    bool fromInspector = false,
  }) async {
    await showDialog<void>(
      context: context,
      animationStyle: AppMotion.dialogStyleOf(context),
      // The hidden device inspector already dims the page behind this route.
      barrierColor: fromInspector ? Colors.transparent : null,
      builder: (dialogContext) => _SpeedTestDialog(
        peer: peer,
        statusStore: _actionStatusStore,
        strings: stringsOf(context),
      ),
    );
  }

  Future<String?> _promptDeviceName({
    required String initialName,
    required String title,
  }) async {
    final strings = stringsOf(context);
    String? error;
    final result = await showDialog<String>(
      context: context,
      animationStyle: AppMotion.dialogStyleOf(context),
      builder: (dialogContext) {
        return _DialogTextControllers(
          initialTexts: [initialName],
          builder: (context, controllers) {
            final controller = controllers.single;
            return StatefulBuilder(
              builder: (context, setDialogState) {
                void submit() {
                  final name = controller.text.trim();
                  if (name.isEmpty) {
                    setDialogState(() {
                      error = strings.deviceNameRequired;
                    });
                    return;
                  }
                  Navigator.of(dialogContext).pop(name);
                }

                return DeviceModalFrame(
                  title: title,
                  closeTooltip: strings.close,
                  onClose: () => Navigator.of(dialogContext).pop(),
                  actions: [
                    deviceSoftAction(
                      label: strings.cancel,
                      onPressed: () => Navigator.of(dialogContext).pop(),
                    ),
                    devicePrimaryAction(label: strings.save, onPressed: submit),
                  ],
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      DeviceFieldLabel(strings.deviceName),
                      TextField(
                        controller: controller,
                        autofocus: true,
                        textInputAction: TextInputAction.done,
                        style: const TextStyle(fontSize: 14),
                        decoration: deviceInputDecoration(
                          context,
                          errorText: error,
                        ),
                        onChanged: (_) {
                          if (error != null) setDialogState(() => error = null);
                        },
                        onSubmitted: (_) => submit(),
                      ),
                    ],
                  ),
                );
              },
            );
          },
        );
      },
    );
    final name = result?.trim();
    if (name == null || name.isEmpty) return null;
    return name;
  }
}

/// Owns prompt controllers for the lifetime of the dialog route, including its
/// exit animation, so mouse focus/hover rebuilds cannot touch disposed state.
class _DialogTextControllers extends StatefulWidget {
  const _DialogTextControllers({
    required this.initialTexts,
    required this.builder,
  });

  final List<String> initialTexts;
  final Widget Function(
    BuildContext context,
    List<TextEditingController> controllers,
  )
  builder;

  @override
  State<_DialogTextControllers> createState() => _DialogTextControllersState();
}

class _DialogTextControllersState extends State<_DialogTextControllers> {
  late final List<TextEditingController> _controllers = widget.initialTexts
      .map((text) => TextEditingController(text: text))
      .toList();

  @override
  void dispose() {
    for (final controller in _controllers) {
      controller.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.builder(context, _controllers);
}
