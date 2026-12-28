import 'package:p2wlan_flutter_client/shared/widgets/app_notice.dart';

import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app/app_constants.dart';
import '../../app/app_strings.dart';
import '../../app/app_theme.dart';
import '../../app/app_tokens.dart';
import '../../app/p2wlan_colors.dart';
import '../../app/session_ui_state.dart';
import '../../core/api/control_api.dart';
import '../../core/api/wake_api.dart';
import '../wake/wake_catalog.dart';
import '../wake/wake_dialog.dart';
import '../wake/wake_strings.dart';
import '../../core/capabilities/platform_capabilities.dart';
import '../../core/models/diagnostics_models.dart';
import '../../core/presentation/network_overview.dart';
import '../../core/presentation/traffic_statistics.dart';
import '../../shared/network_overview_presentation.dart';
import '../../shared/widgets/network_scope_picker.dart';
import '../../core/security/redactor.dart';
import '../../core/rooms/room_profiles.dart';
import '../../core/state/settings_store.dart';
import '../../core/state/status_store.dart';
import '../../shared/formatters.dart';
import '../../shared/layout/app_breakpoints.dart';
import '../../shared/widgets/app_back_button.dart';
import '../../shared/widgets/app_motion.dart';
import '../../shared/widgets/desktop_card.dart';
import '../../shared/widgets/desktop_device_row.dart';
import '../../shared/widgets/desktop_icon.dart';
import '../../shared/widgets/peer_path_indicator.dart';
import '../../shared/widgets/device_type_icon.dart';
import '../../shared/widgets/console_surface.dart';
import '../../shared/widgets/info_card.dart';
import '../../shared/widgets/page_heading.dart';
import '../../shared/widgets/page_scaffold.dart';
import '../../shared/widgets/status_badge.dart';
import '../../shared/widgets/traffic_history_section.dart';
import '../../shared/widgets/traffic_totals.dart';
import '../../shared/widgets/windows_window_controls.dart';
import 'nodes/dual_ring_art.dart';

part 'nodes/local_node.dart';
part 'nodes/toolbar.dart';
part 'nodes/peer_list.dart';
part 'nodes/peer_detail.dart';
part 'nodes/peer_traffic.dart';
part 'nodes/peer_dialogs.dart';
part 'nodes/helpers.dart';
part 'nodes/speed_test.dart';
part 'nodes/speed_test_telemetry.dart';
part 'nodes/speed_test_desktop.dart';
part 'nodes/speed_test_desktop_chart.dart';
part 'nodes/speed_test_chart_plot.dart';
part 'nodes/speed_test_curve.dart';
part 'nodes/speed_test_mobile.dart';
part 'nodes/remote_only.dart';
part 'nodes/network_scope.dart';
part 'nodes/desktop_devices.dart';
part 'nodes/docked_inspector.dart';
part 'nodes/peer_actions.dart';
part 'nodes/peer_route.dart';

class NodesPage extends StatefulWidget {
  const NodesPage({
    super.key,
    required this.settingsStore,
    required this.statusStore,
    this.showHeader = true,
    this.controlApi,
    this.capabilities,
    this.onInspectorCloseChanged,
    this.onOpenRooms,
    this.onOpenRoom,
    this.onOpenRoomDevice,
    this.uiState,
  });

  final SettingsStore settingsStore;
  final StatusStore statusStore;
  final bool showHeader;

  /// Control-plane API override (primarily for tests); defaults to a real
  /// [ControlApi].
  final ControlApi? controlApi;

  /// Platform capability override. Mobile clients do not own a local daemon
  /// or TUN, so they render an explicit remote-management state instead of a
  /// fabricated offline local node.
  final PlatformCapabilities? capabilities;

  /// A desktop pane has no Navigator route. The shell consumes system Back
  /// here before leaving Devices; narrow dialogs and mobile routes pop first.
  final ValueChanged<VoidCallback?>? onInspectorCloseChanged;
  final VoidCallback? onOpenRooms;
  final ValueChanged<String>? onOpenRoom;
  final void Function(String roomId, String deviceId)? onOpenRoomDevice;
  final DevicesUiState? uiState;

  @override
  State<NodesPage> createState() => _NodesPageState();
}

class _NodesPageState extends State<NodesPage> with _PeerActions<NodesPage> {
  @override
  SettingsStore get _actionSettingsStore => widget.settingsStore;
  @override
  StatusStore get _actionStatusStore => widget.statusStore;
  @override
  void _peerRemoved(String nodeId) {
    if (mounted) setState(() => _hiddenPeerIds.add(nodeId));
  }

  @override
  late final ControlApi _controlApi;
  final _hiddenPeerIds = <String>{};
  final _searchController = TextEditingController();
  final _searchFocusNode = FocusNode();
  String? _selectedScopeId;
  var _filter = _NodeFilter.all;
  var _sort = _NodeSort.recommended;
  String? _selectedDesktopPeerId;
  _InspectorSelection? _inspector;
  double _desktopContentWidth = 0;
  late final ScrollController _scrollController;

  @override
  void initState() {
    super.initState();
    _controlApi = widget.controlApi ?? ControlApi();
    final saved = widget.uiState;
    _selectedScopeId = saved?.scopeId;
    _searchController.text = saved?.query ?? '';
    _filter = _NodeFilter.values.firstWhere(
      (value) => value.name == saved?.filter,
      orElse: () => _NodeFilter.all,
    );
    _sort = _NodeSort.values.firstWhere(
      (value) => value.name == saved?.sort,
      orElse: () => _NodeSort.recommended,
    );
    _scrollController = ScrollController(
      initialScrollOffset: saved?.scrollOffset ?? 0,
    )..addListener(_saveUiState);
    _searchController.addListener(_saveUiState);
    widget.statusStore.addListener(_pruneHiddenPeers);
  }

  @override
  void didUpdateWidget(covariant NodesPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.statusStore != widget.statusStore) {
      oldWidget.statusStore.removeListener(_pruneHiddenPeers);
      widget.statusStore.addListener(_pruneHiddenPeers);
    }
  }

  @override
  void dispose() {
    _saveUiState();
    if (_inspector != null) widget.onInspectorCloseChanged?.call(null);
    _scrollController.dispose();
    widget.statusStore.removeListener(_pruneHiddenPeers);
    _searchController.dispose();
    _searchFocusNode.dispose();
    _controlApi.close();
    super.dispose();
  }

  void _saveUiState() {
    final saved = widget.uiState;
    if (saved == null) return;
    saved.scopeId = _selectedScopeId;
    saved.query = _searchController.text;
    saved.filter = _filter.name;
    saved.sort = _sort.name;
    if (_scrollController.hasClients) {
      saved.scrollOffset = _scrollController.offset;
    }
  }

  void _pruneHiddenPeers() {
    final snapshot = widget.statusStore.snapshot;
    if (!mounted || snapshot == null) return;
    final currentPeerIds = snapshot.peers.map((peer) => peer.nodeId).toSet();
    final before = _hiddenPeerIds.length;
    _hiddenPeerIds.removeWhere((nodeId) => !currentPeerIds.contains(nodeId));
    var changed = _hiddenPeerIds.length != before;
    if (changed) setState(() {});
  }

  void _focusSearch() {
    if (_scrollController.hasClients) {
      _scrollController.jumpTo(_scrollController.position.minScrollExtent);
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _searchFocusNode.requestFocus();
    });
  }

  @override
  Widget build(BuildContext context) {
    return CallbackShortcuts(
      bindings: {
        if (_inspector != null)
          const SingleActivator(
            LogicalKeyboardKey.escape,
            includeRepeats: false,
          ): _closeDockedInspector,
        const SingleActivator(LogicalKeyboardKey.keyF, control: true):
            _focusSearch,
        const SingleActivator(LogicalKeyboardKey.keyF, meta: true):
            _focusSearch,
      },
      child: Focus(
        autofocus: true,
        child: AnimatedBuilder(
          animation: Listenable.merge([
            widget.statusStore,
            widget.settingsStore,
            widget.statusStore.parallelRooms,
          ]),
          builder: (context, _) {
            final settings = widget.settingsStore.settings;
            final capabilities =
                widget.capabilities ?? PlatformCapabilities.current();
            final remoteOnly = !capabilities.canActAsLocalVpnNode;
            final desktop = capabilities.canUseSystemTray && !remoteOnly;
            final snapshot = widget.statusStore.snapshot;
            final overview = NetworkOverview.read(widget.statusStore);
            final selectedId = overview.selected(_selectedScopeId).isEmpty
                ? null
                : _selectedScopeId;
            final scopes = overview.selected(selectedId);
            final primaryStale = overview.scopes.any(
              (scope) =>
                  scope.isPrimary && scope.state == NetworkDisplayState.stale,
            );
            final allPeers = [
              for (final scope in scopes)
                for (final item in scope.peers)
                  if (!item.isPrimary ||
                      !_hiddenPeerIds.contains(item.peer.nodeId))
                    item,
            ];
            final query = _searchController.text;
            final matching = _applySearch(allPeers, query);
            final visiblePeers = _applySort(
              _filter == _NodeFilter.all
                  ? matching
                  : matching
                        .where((item) => _networkFilterMatches(_filter, item))
                        .toList(growable: false),
              _sort,
            );
            final showPrimary =
                (selectedId == null ||
                    selectedId == NetworkOverview.primaryScopeId) &&
                scopes.any((scope) => scope.isPrimary);
            if (desktop) {
              final catalog = _DesktopDevices(
                state: this,
                overview: overview,
                scopes: scopes,
                selectedScopeId: selectedId,
                allPeers: allPeers,
                visiblePeers: visiblePeers,
                snapshot: snapshot,
                settings: settings,
                canManageDevices: capabilities.canManageRemoteDevices,
                showLocal:
                    showPrimary && (!overview.hasRooms || snapshot != null),
                primaryStale: showPrimary && primaryStale,
              );
              return _deviceWorkspace(context, catalog, allPeers);
            }
            return PageScaffold(
              scrollController: _scrollController,
              title: stringsOf(context).devices,
              subtitle: '',
              showHeader: widget.showHeader,
              maxWidth: nodesPageMaxWidth,
              toolbar: overview.hasRooms
                  ? _scopePicker(overview, selectedId)
                  : null,
              children: [
                if (remoteOnly && settings.hasAuthenticatedConnection)
                  _wakeCatalogButton(),
                if (remoteOnly)
                  _RemoteOnlyNodesState(onOpenRooms: widget.onOpenRooms),
                if (!remoteOnly)
                  _NodesDevicePanel(
                    children: [
                      Padding(
                        padding: const EdgeInsets.all(AppTokens.space14),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            _toolbar(allPeers, overview.hasRooms),
                            if (showPrimary && primaryStale) ...[
                              const SizedBox(height: AppTokens.space8),
                              Row(
                                children: [
                                  Container(
                                    width: 7,
                                    height: 7,
                                    decoration: BoxDecoration(
                                      color: P2WlanColors.of(context)
                                          .warningDot,
                                      shape: BoxShape.circle,
                                    ),
                                  ),
                                  const SizedBox(width: 7),
                                  Text(
                                    stringsOf(context).stale,
                                    style: TextStyle(
                                      color: P2WlanColors.of(context)
                                          .warningText,
                                      fontSize: 12,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ],
                              ),
                            ],
                          ],
                        ),
                      ),
                      const Divider(height: 1),
                      if (showPrimary &&
                          (!overview.hasRooms || snapshot != null)) ...[
                        _LocalNodePanel(
                          snapshot: snapshot,
                          settings: settings,
                          snapshotStale: primaryStale,
                          daemonReachable: widget.statusStore.daemonReachable,
                          onEdit: () => _editLocalNode(snapshot),
                        ),
                        const Divider(height: 1),
                      ],
                      if (overview.hasRooms)
                        _NetworkScopesSummary(
                          scopes: scopes,
                          selectedId: selectedId,
                          onOpenRoom: widget.onOpenRoom,
                        ),
                      if (!overview.hasRooms &&
                          snapshot != null &&
                          MediaQuery.textScalerOf(context).scale(12) <= 16)
                        Padding(
                          padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                          child: SizedBox(
                            height: 44,
                            child: DualRingRibbon(
                              height: 44,
                              compact: true,
                              active:
                                  snapshot.health.controlConnected &&
                                  !primaryStale,
                              semanticLabel: stringsOf(context).thisDeviceTitle,
                            ),
                          ),
                        ),
                      _NodesSectionLabel(
                        showMetrics: visiblePeers.isNotEmpty,
                        showCompactTitle: !overview.hasRooms,
                        title: overview.hasRooms
                            ? stringsOf(context).devices
                            : stringsOf(context).nodesOtherDevicesHeader,
                      ),
                      if (allPeers.isEmpty)
                        _EmptyNetworkDevices(
                          scopes: scopes,
                          onOpenRooms: widget.onOpenRooms,
                        )
                      else if (visiblePeers.isEmpty)
                        _NodesEmptyState(
                          icon: query.trim().isNotEmpty
                              ? Icons.search_off_rounded
                              : Icons.filter_alt_off_rounded,
                          title: query.trim().isNotEmpty
                              ? stringsOf(context).noSearchResultsTitle
                              : stringsOf(context).noFilterResultsTitle,
                          body: query.trim().isNotEmpty
                              ? stringsOf(context).noSearchResultsBody
                              : stringsOf(context).noFilterResultsBody,
                          actionLabel: query.trim().isNotEmpty
                              ? stringsOf(context).clearSearch
                              : stringsOf(context).clearFilter,
                          onAction: query.trim().isNotEmpty
                              ? _clearPeerSearch
                              : _clearPeerFilter,
                        )
                      else
                        LayoutBuilder(
                          builder: (context, constraints) {
                            return _PeerList(
                              peers: visiblePeers,
                              compact:
                                  constraints.maxWidth < 500 ||
                                  MediaQuery.textScalerOf(context).scale(12) >
                                      16,
                              showScope: overview.hasRooms,
                              onTap: _openNetworkPeer,
                              onWake: settings.hasAuthenticatedConnection
                                  ? _openPeerWake
                                  : null,
                            );
                          },
                        ),
                      const SizedBox(height: AppTokens.space6),
                    ],
                  ),
              ],
            );
          },
        ),
      ),
    );
  }

  Widget _scopePicker(NetworkOverview overview, String? selectedId) =>
      NetworkScopePicker(
        overview: overview,
        selectedId: selectedId,
        onChanged: (id) {
          // Selecting a scope is deliberate navigation within Devices.
          _clearDockedInspector(restoreFocus: false);
          setState(() {
            _selectedScopeId = id;
            _saveUiState();
          });
        },
      );

  Widget _toolbar(
    List<NetworkPeerSnapshot> allPeers,
    bool scopeConnections, {
    bool desktop = false,
  }) => _NodeToolbar(
    searchController: _searchController,
    searchFocusNode: _searchFocusNode,
    filter: _filter,
    sort: _sort,
    totalCount: allPeers.length,
    onlineCount: allPeers.where((item) => item.online).length,
    scopeConnections: scopeConnections,
    desktop: desktop,
    onFilterChanged: (filter) => setState(() {
      _filter = filter;
      _saveUiState();
    }),
    onSortChanged: (sort) => setState(() {
      _sort = sort;
      _saveUiState();
    }),
    onQueryChanged: () => setState(() {}),
    onClearSearch: _clearPeerSearch,
    onOpenWakeCatalog: widget.settingsStore.settings.hasAuthenticatedConnection
        ? _openWakeCatalog
        : null,
  );

  void _clearPeerSearch() => setState(_searchController.clear);

  void _clearPeerFilter() => setState(() {
    _filter = _NodeFilter.all;
    _saveUiState();
  });

  Widget _wakeCatalogButton() => Align(
    alignment: Alignment.centerLeft,
    child: TextButton.icon(
      key: const ValueKey('devices-remote-wake'),
      onPressed: _openWakeCatalog,
      icon: const Icon(Icons.power_settings_new_rounded, size: 18),
      label: Text(
        WakeStrings.forLanguage(stringsOf(context).appLanguage).catalogAction,
      ),
    ),
  );

  void _openWakeCatalog() {
    final settings = widget.settingsStore.settings;
    unawaited(
      showWakeCatalog(
        context,
        settingsStore: widget.settingsStore,
        strings: WakeStrings.forLanguage(stringsOf(context).appLanguage),
        networkId: personalNetworkSettings(settings).networkId,
        includeDevices: true,
      ),
    );
  }

  void _openPeerWake(NetworkPeerSnapshot item) {
    unawaited(
      showWakeDialog(
        context,
        settingsStore: widget.settingsStore,
        strings: WakeStrings.forLanguage(stringsOf(context).appLanguage),
        target: WakeTarget.device(item.peer.nodeId, item.peer.displayName),
      ),
    );
  }

  void _openNetworkPeer(NetworkPeerSnapshot item) {
    if (!item.isPrimary) {
      final roomId = item.roomId;
      if (roomId != null) {
        if (widget.onOpenRoomDevice != null) {
          widget.onOpenRoomDevice!(roomId, item.peer.nodeId);
        } else {
          widget.onOpenRoom?.call(roomId);
        }
      }
      return;
    }
    // The canonical peer dialog and all of its diagnostics remain bound to
    // the primary StatusStore. Parallel-room peers never enter this flow.
    _openPeer(item.peer);
  }

  void _openPeer(PeerSnapshot peer, {bool showDiagnostics = false}) {
    final capabilities = widget.capabilities ?? PlatformCapabilities.current();
    final mobile =
        !capabilities.canUseSystemTray ||
        MediaQuery.sizeOf(context).width < 600;
    if (!mobile &&
        capabilities.canActAsLocalVpnNode &&
        (_inspector != null || _hasSplitSpace(context, _desktopContentWidth))) {
      _openDockedInspector(peer, showDiagnostics: showDiagnostics);
      return;
    }
    if (!mobile) setState(() => _selectedDesktopPeerId = peer.nodeId);
    unawaited(
      _openPeerAndNotify(
        peer,
        mobile: mobile,
        showDiagnostics: showDiagnostics,
      ),
    );
  }

  void _openDockedInspector(
    PeerSnapshot peer, {
    required bool showDiagnostics,
  }) {
    final store = widget.statusStore;
    final snapshot = store.snapshot;
    if (snapshot == null ||
        !snapshot.peers.any((item) => item.nodeId == peer.nodeId)) {
      return;
    }
    final selection = _InspectorSelection(
      nodeId: peer.nodeId,
      networkId: snapshot.networkId,
      store: store,
      ownerRevision: store.sessionRevision,
      accountKey: accountSessionKey(widget.settingsStore.settings),
      showDiagnostics: showDiagnostics,
      restoreFocus: FocusManager.instance.primaryFocus,
    );
    setState(() {
      _inspector = selection;
      _selectedDesktopPeerId = peer.nodeId;
    });
    widget.onInspectorCloseChanged?.call(_closeDockedInspector);
  }

  void _closeDockedInspector() => _clearDockedInspector(restoreFocus: true);

  void _clearDockedInspector({required bool restoreFocus}) {
    final selection = _inspector;
    if (selection == null) return;
    widget.onInspectorCloseChanged?.call(null);
    setState(() {
      _inspector = null;
      _selectedDesktopPeerId = null;
    });
    if (restoreFocus) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || _inspector != null) return;
        final oldFocus = selection.restoreFocus;
        if (oldFocus?.context != null && oldFocus!.canRequestFocus) {
          oldFocus.requestFocus();
        } else {
          _searchFocusNode.requestFocus();
        }
      });
    }
  }

  bool _ownsInspector(_InspectorSelection selection) =>
      mounted &&
      identical(_inspector, selection) &&
      identical(selection.store, widget.statusStore) &&
      selection.ownerRevision == widget.statusStore.sessionRevision &&
      selection.accountKey ==
          accountSessionKey(widget.settingsStore.settings) &&
      selection.networkId == widget.statusStore.snapshot?.networkId;

  Widget _deviceWorkspace(
    BuildContext context,
    Widget catalog,
    List<NetworkPeerSnapshot> allPeers,
  ) {
    final selection = _inspector;
    final selected = selection != null && _ownsInspector(selection)
        ? allPeers
              .where(
                (item) =>
                    item.isPrimary && item.peer.nodeId == selection.nodeId,
              )
              .firstOrNull
        : null;
    if (selection != null && selected == null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !identical(_inspector, selection)) return;
        _clearDockedInspector(restoreFocus: false);
      });
    }
    bool acceptsAction() {
      if (selection == null || selected == null || !_ownsInspector(selection)) {
        return false;
      }
      return NetworkOverview.read(widget.statusStore).peers.any(
        (item) =>
            item.isPrimary &&
            item.current &&
            item.peer.nodeId == selected.peer.nodeId &&
            item.networkGeneration == selected.networkGeneration &&
            item.runtimeIncarnation == selected.runtimeIncarnation &&
            item.processId == selected.processId,
      );
    }

    return _DeviceWorkspace(
      catalog: catalog,
      onLayout: (width) => _desktopContentWidth = width,
      inspector: selected == null || selection == null
          ? null
          : DeviceDetailsDialog(
              key: ValueKey((
                selection.networkId,
                selection.nodeId,
                selection.showDiagnostics,
              )),
              peer: selected.peer,
              strings: stringsOf(context),
              networkId: selection.networkId,
              current: selected.current,
              transferBytesPerSecond: selected.transferBytesPerSecond,
              copiedKey: _copiedKey,
              busyPeerId: _busyPeerId,
              onCopy: (value, key) async {
                if (_ownsInspector(selection)) await _copy(value, key);
              },
              onEdit: selected.current
                  ? (peer) async {
                      if (acceptsAction()) {
                        await _editPeer(peer, acceptsPeer: acceptsAction);
                      }
                    }
                  : null,
              onDelete: selected.current
                  ? (peer) async =>
                        acceptsAction() &&
                        await _deletePeer(peer, acceptsPeer: acceptsAction)
                  : null,
              onSpeedTest: (peer) async {
                if (acceptsAction()) await _showSpeedTest(peer);
              },
              onCloseInspector: _closeDockedInspector,
              desktopInspector: true,
              showDiagnostics: selection.showDiagnostics,
            ),
    );
  }

  Future<void> _openPeerAndNotify(
    PeerSnapshot peer, {
    required bool mobile,
    required bool showDiagnostics,
  }) async {
    await _showPeerDetails(
      peer,
      mobile: mobile,
      showDiagnostics: showDiagnostics,
    );
    if (!mounted) return;
    if (!mobile) setState(() => _selectedDesktopPeerId = null);
  }

  Future<void> _editLocalNode(DiagnosticsSnapshot? snapshot) async {
    final strings = stringsOf(context);
    final settings = widget.settingsStore.settings;
    final initialName = settings.deviceName.trim().isEmpty
        ? await resolveDefaultDeviceName()
        : settings.deviceName.trim();
    final initialVirtualIp = settings.virtualIp.trim().isNotEmpty
        ? settings.virtualIp.trim()
        : snapshot?.virtualIp.trim() ?? '';
    if (!_acceptsAccount(settings)) return;
    final result = await _promptLocalNodeProfile(
      initialName: initialName,
      initialVirtualIp: initialVirtualIp,
    );
    if (result == null || !_acceptsAccount(settings)) return;

    final nodeId = snapshot?.nodeId.trim() ?? '';
    final canSync = settings.authToken.trim().isNotEmpty && nodeId.isNotEmpty;
    var savedName = result.deviceName;
    var savedVirtualIp = result.virtualIp;
    try {
      if (canSync) {
        final saved = await _controlApi.updateDevice(
          controlServer: settings.controlServer,
          authToken: settings.authToken,
          deviceId: nodeId,
          deviceName: result.deviceName,
          virtualIp: result.virtualIp,
        );
        savedName = saved.deviceName.trim().isEmpty
            ? result.deviceName
            : saved.deviceName;
        savedVirtualIp = saved.virtualIp.trim().isEmpty
            ? result.virtualIp
            : saved.virtualIp;
      }
      if (!_acceptsAccount(settings)) return;
      await widget.settingsStore.updateSettings(
        settings.copyWith(deviceName: savedName, virtualIp: savedVirtualIp),
      );
      await widget.statusStore.refresh();
      if (!_acceptsAccount(settings)) return;
      _showSnack(
        canSync
            ? strings.nodeSynced(savedName, dash(savedVirtualIp))
            : strings.nodeSaved(savedName, dash(savedVirtualIp)),
      );
    } catch (error) {
      if (!_acceptsAccount(settings)) return;
      _showSnack(strings.deviceSaveFailed);
    }
  }

  void _editDesktopPeer(NetworkPeerSnapshot selected) {
    bool acceptsPeer() {
      final settings = widget.settingsStore.settings;
      if (!settings.hasAuthenticatedConnection ||
          isRoomNetwork(settings.networkId)) {
        return false;
      }
      return NetworkOverview.read(widget.statusStore).scopes.any(
        (scope) =>
            scope.isPrimary &&
            scope.roomId == null &&
            scope.snapshot?.networkId == settings.networkId &&
            scope.peers.any(
              (peer) =>
                  peer.current &&
                  peer.identity == selected.identity &&
                  peer.ownerRevision == selected.ownerRevision &&
                  peer.networkGeneration == selected.networkGeneration &&
                  peer.runtimeIncarnation == selected.runtimeIncarnation &&
                  peer.processId == selected.processId,
            ),
      );
    }

    if (acceptsPeer()) {
      unawaited(_editPeer(selected.peer, acceptsPeer: acceptsPeer));
    }
  }

  Future<void> _showPeerDetails(
    PeerSnapshot peer, {
    required bool mobile,
    required bool showDiagnostics,
  }) async {
    final selected = NetworkOverview.read(widget.statusStore).peers
        .where((item) => item.isPrimary && item.peer.nodeId == peer.nodeId)
        .firstOrNull;
    if (selected == null) return;
    await showNetworkPeerDetails(
      context,
      settingsStore: widget.settingsStore,
      statusStore: widget.statusStore,
      selection: selected,
      mobile: mobile,
      showDiagnostics: showDiagnostics,
      controlApi: _controlApi,
      onRemoved: _peerRemoved,
    );
  }

  Future<_LocalNodeProfileResult?> _promptLocalNodeProfile({
    required String initialName,
    required String initialVirtualIp,
  }) async {
    final strings = stringsOf(context);
    String? nameError;
    String? ipError;
    final result = await showDialog<_LocalNodeProfileResult>(
      context: context,
      animationStyle: AppMotion.dialogStyleOf(context),
      builder: (dialogContext) {
        return _DialogTextControllers(
          initialTexts: [initialName, initialVirtualIp],
          builder: (context, controllers) {
            final nameController = controllers[0];
            final ipController = controllers[1];
            return StatefulBuilder(
              builder: (context, setDialogState) {
                void submit() {
                  final name = nameController.text.trim();
                  final virtualIp = ipController.text.trim();
                  if (name.isEmpty) {
                    setDialogState(() {
                      nameError = strings.deviceNameRequired;
                      ipError = null;
                    });
                    return;
                  }
                  final parsedIp = virtualIp.isEmpty
                      ? null
                      : InternetAddress.tryParse(virtualIp);
                  if (virtualIp.isNotEmpty &&
                      parsedIp?.type != InternetAddressType.IPv4) {
                    setDialogState(() {
                      nameError = null;
                      ipError = strings.virtualIpFormatHint;
                    });
                    return;
                  }
                  Navigator.of(dialogContext).pop(
                    _LocalNodeProfileResult(
                      deviceName: name,
                      virtualIp: virtualIp,
                    ),
                  );
                }

                return AlertDialog(
                  title: Text(strings.editThisDevice),
                  content: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 420),
                    child: SingleChildScrollView(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          TextField(
                            controller: nameController,
                            autofocus: true,
                            textInputAction: TextInputAction.next,
                            decoration: InputDecoration(
                              labelText: strings.deviceName,
                              errorText: nameError,
                            ),
                            onChanged: (_) {
                              if (nameError != null) {
                                setDialogState(() => nameError = null);
                              }
                            },
                          ),
                          const SizedBox(height: AppTokens.space12),
                          TextField(
                            controller: ipController,
                            textInputAction: TextInputAction.done,
                            decoration: InputDecoration(
                              labelText: strings.requestedVirtualIp,
                              helperText: strings.requestedVirtualIpHelper,
                              errorText: ipError,
                            ),
                            keyboardType: TextInputType.number,
                            onChanged: (_) {
                              if (ipError != null) {
                                setDialogState(() => ipError = null);
                              }
                            },
                            onSubmitted: (_) => submit(),
                          ),
                        ],
                      ),
                    ),
                  ),
                  actions: [
                    TextButton(
                      onPressed: () => Navigator.of(dialogContext).pop(),
                      child: Text(strings.cancel),
                    ),
                    FilledButton(onPressed: submit, child: Text(strings.save)),
                  ],
                );
              },
            );
          },
        );
      },
    );
    return result;
  }
}

AppStrings stringsOf(BuildContext context) => AppStringsScope.of(context);
