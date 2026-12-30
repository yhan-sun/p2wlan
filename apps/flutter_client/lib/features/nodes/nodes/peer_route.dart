part of '../nodes_page.dart';

/// Open the actual peer details over the current screen. The originating
/// catalog is neither mounted nor selected by this route.
Future<void> showNetworkPeerDetails(
  BuildContext context, {
  required SettingsStore settingsStore,
  required StatusStore statusStore,
  required NetworkPeerSnapshot selection,
  required bool mobile,
  bool showDiagnostics = false,
  ControlApi? controlApi,
  ValueChanged<String>? onRemoved,
}) async {
  final scope = NetworkOverview.read(statusStore).scopes
      .where((item) => item.id == selection.scopeId)
      .firstOrNull;
  final networkId = scope?.snapshot?.networkId;
  if (networkId == null) {
    showAppNotice(
      context,
      content: Text(stringsOf(context).deviceUnavailableBody),
    );
    return;
  }
  final account = accountSessionKey(settingsStore.settings);
  final session = statusStore.sessionRevision;
  final strings = stringsOf(context);
  Widget body(BuildContext _) => _NetworkPeerDetailRoute(
    selection: selection,
    networkId: networkId,
    account: account,
    session: session,
    settingsStore: settingsStore,
    statusStore: statusStore,
    strings: strings,
    mobile: mobile,
    showDiagnostics: showDiagnostics,
    controlApi: controlApi,
    onRemoved: onRemoved,
  );
  if (mobile) {
    await Navigator.of(context, rootNavigator: true).push(
      MaterialPageRoute<void>(
        settings: RouteSettings(name: '/devices/${selection.peer.nodeId}'),
        builder: body,
      ),
    );
    return;
  }
  await showGeneralDialog<void>(
    context: context,
    barrierDismissible: true,
    barrierLabel: MaterialLocalizations.of(context).modalBarrierDismissLabel,
    barrierColor: Theme.of(context).colorScheme.scrim.withValues(alpha: .14),
    transitionDuration: AppMotion.navigationDurationOf(context),
    transitionBuilder: (_, animation, _, child) {
      final progress = animation.drive(
        CurveTween(curve: AppMotion.revealCurve),
      );
      return FadeTransition(
        opacity: progress,
        child: SlideTransition(
          position: progress.drive(
            Tween(begin: const Offset(.045, 0), end: Offset.zero),
          ),
          child: child,
        ),
      );
    },
    pageBuilder: (context, _, _) => body(context),
  );
}

class _NetworkPeerDetailRoute extends StatefulWidget {
  const _NetworkPeerDetailRoute({
    required this.selection,
    required this.networkId,
    required this.account,
    required this.session,
    required this.settingsStore,
    required this.statusStore,
    required this.strings,
    required this.mobile,
    required this.showDiagnostics,
    this.controlApi,
    this.onRemoved,
  });

  final NetworkPeerSnapshot selection;
  final String networkId;
  final String account;
  final int session;
  final SettingsStore settingsStore;
  final StatusStore statusStore;
  final AppStrings strings;
  final bool mobile;
  final bool showDiagnostics;
  final ControlApi? controlApi;
  final ValueChanged<String>? onRemoved;

  @override
  State<_NetworkPeerDetailRoute> createState() =>
      _NetworkPeerDetailRouteState();
}

class _NetworkPeerDetailRouteState extends State<_NetworkPeerDetailRoute>
    with _PeerActions<_NetworkPeerDetailRoute> {
  @override
  ValueChanged<bool>? get onPeerOperationBusyChanged => null;
  @override
  SettingsStore get _actionSettingsStore => widget.settingsStore;
  @override
  StatusStore get _actionStatusStore => widget.statusStore;
  ControlApi? _ownedControlApi;
  @override
  ControlApi get _controlApi =>
      widget.controlApi ?? (_ownedControlApi ??= ControlApi());
  bool _speedTestOpen = false;

  @override
  void _peerRemoved(String nodeId) => widget.onRemoved?.call(nodeId);

  @override
  void dispose() {
    _ownedControlApi?.close();
    super.dispose();
  }

  bool get _sameAccount =>
      mounted &&
      widget.session == widget.statusStore.sessionRevision &&
      widget.account == accountSessionKey(widget.settingsStore.settings);

  NetworkPeerSnapshot? _latest() {
    if (!_sameAccount) return null;
    final selection = widget.selection;
    final scope = NetworkOverview.read(widget.statusStore).scopes
        .where(
          (item) =>
              item.id == selection.scopeId &&
              item.snapshot?.networkId == widget.networkId,
        )
        .firstOrNull;
    final candidates = scope?.peers
        .where(
          (item) =>
              item.identity == selection.identity &&
              item.ownerRevision == selection.ownerRevision &&
              item.networkGeneration == selection.networkGeneration &&
              item.runtimeIncarnation == selection.runtimeIncarnation &&
              item.processId == selection.processId,
        )
        .take(2)
        .toList();
    return candidates?.length == 1 ? candidates!.single : null;
  }

  bool _acceptsAction() => _latest()?.current == true;

  Future<void> _speed(PeerSnapshot peer) async {
    if (!_acceptsAction() || !widget.selection.isPrimary || _speedTestOpen) {
      return;
    }
    setState(() => _speedTestOpen = true);
    try {
      await _showSpeedTest(peer, fromInspector: !widget.mobile);
    } finally {
      if (mounted) setState(() => _speedTestOpen = false);
    }
  }

  @override
  Widget build(BuildContext context) => AppStringsScope(
    strings: widget.strings,
    child: AnimatedBuilder(
      animation: Listenable.merge([
        widget.settingsStore,
        widget.statusStore,
        widget.statusStore.parallelRooms,
      ]),
      builder: (context, _) {
        final item = _latest();
        final strings = widget.strings;
        if (item == null) {
          return DeviceDetailsDialog(
            strings: strings,
            fullScreen: widget.mobile,
            desktopInspector: !widget.mobile,
            content: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                StatusBadge(label: strings.stale, tone: StatusTone.warn),
                const SizedBox(height: AppTokens.space12),
                Text(strings.deviceUnavailableBody),
              ],
            ),
          );
        }
        final personal = item.isPrimary && item.roomId == null;
        // Keep the existing confirmation flow; ControlApi remains the
        // authority for authorization and rejects expired or absent tokens.
        final editable = personal && item.current;
        final canSpeed = item.isPrimary && item.current;
        Future<void> copy(String value, String key) async {
          if (_latest() != null) await _copy(value, key);
        }

        Future<void> edit(PeerSnapshot peer) async {
          if (_acceptsAction()) {
            await _editPeer(peer, acceptsPeer: _acceptsAction);
          }
        }

        Future<bool> remove(PeerSnapshot peer) async =>
            _acceptsAction() &&
            await _deletePeer(peer, acceptsPeer: _acceptsAction);
        if (widget.mobile && item.isPrimary) {
          return _MobilePeerDetails(
            peer: item.peer,
            strings: strings,
            networkId: widget.networkId,
            current: item.current,
            transferBytesPerSecond: item.transferBytesPerSecond,
            showDiagnostics: widget.showDiagnostics,
            copiedKey: _copiedKey,
            busyPeerId: _busyPeerId,
            onCopy: copy,
            onEdit: editable ? edit : null,
            onDelete: editable ? remove : null,
            onSpeedTest: canSpeed ? _speed : null,
          );
        }
        return Visibility(
          visible: !_speedTestOpen,
          maintainState: true,
          child: DeviceDetailsDialog(
            peer: item.peer,
            strings: strings,
            networkId: widget.networkId,
            current: item.current,
            transferBytesPerSecond: item.transferBytesPerSecond,
            copiedKey: _copiedKey,
            busyPeerId: _busyPeerId,
            fullScreen: widget.mobile,
            desktopInspector: !widget.mobile && item.isPrimary,
            showDiagnostics: widget.showDiagnostics,
            contextHeader: item.roomName == null
                ? null
                : Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: Text(
                      item.roomName!,
                      style: Theme.of(context).textTheme.titleSmall,
                    ),
                  ),
            onCopy: copy,
            onEdit: editable ? edit : null,
            onDelete: editable ? remove : null,
            onSpeedTest: canSpeed ? _speed : null,
          ),
        );
      },
    ),
  );
}
