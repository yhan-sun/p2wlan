import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app/app_strings.dart';
import '../../app/app_tokens.dart';
import '../../app/p2wlan_colors.dart';
import '../../core/capabilities/platform_capabilities.dart';
import '../../core/models/diagnostics_models.dart';
import '../../core/rooms/parallel_rooms.dart';
import '../../core/rooms/room_api.dart';
import '../../core/rooms/room_connectivity.dart';
import '../../core/rooms/room_profiles.dart';
import '../../core/state/settings_store.dart';
import '../../core/state/status_store.dart';
import '../../shared/widgets/app_notice.dart';
import '../../shared/widgets/device_type_icon.dart';
import '../../shared/widgets/windows_window_controls.dart';
import '../nodes/nodes_page.dart';

part 'rooms/room_actions.dart';
part 'rooms/room_detail.dart';
part 'rooms/room_dialogs.dart';
part 'rooms/room_overview.dart';

class RoomsPage extends StatefulWidget {
  const RoomsPage({
    super.key,
    required this.settingsStore,
    required this.statusStore,
    this.initialInvitation,
    this.onInvitationHandled,
    this.initialRoomId,
    this.onRoomSelected,
    this.api,
    this.capabilities,
    this.embedded = false,
    this.showHeader = true,
  });

  final SettingsStore settingsStore;
  final StatusStore statusStore;
  final bool embedded;
  final bool showHeader;
  final Uri? initialInvitation;
  final VoidCallback? onInvitationHandled;
  final String? initialRoomId;
  final ValueChanged<String?>? onRoomSelected;
  final RoomApi? api;
  final PlatformCapabilities? capabilities;

  @override
  State<RoomsPage> createState() => _RoomsPageState();
}

class _RoomsPageState extends State<RoomsPage> {
  RoomApi? _apiInstance;
  RoomApi get _api => _apiInstance!;
  List<FriendRoom> _rooms = [];
  RoomRoster? _roster;
  final Map<String, RoomRoster> _rosters = {};
  final _localIdentities = <String, Map<String, String>>{};
  final _autoConnect = <String, bool>{};
  final _lastRecoveredAt = <String, DateTime>{};
  List<Map<String, dynamic>> _invites = [];
  String? _selectedId;
  String? _error;
  String? _operationError;
  bool _loading = true;
  bool _busy = false;
  bool _refreshing = false;
  Timer? _timer;
  Duration? _scheduledInterval;
  final _roomViewRevision = ValueNotifier<int>(0);
  int _generation = 0;

  ParallelRooms get _parallel => widget.statusStore.parallelRooms;
  AppStrings get _strings =>
      AppStrings.fromCode(widget.settingsStore.settings.languageCode);

  void _update(VoidCallback fn) {
    if (mounted) setState(fn);
  }

  void _parallelChanged() {
    if (mounted) {
      setState(() {});
      _roomViewRevision.value++;
      _scheduleTimer();
    }
  }

  bool _isPeerTransitional(PeerSnapshot p) {
    if (!p.online) return false;
    final state = p.state.toLowerCase();
    if (state.contains('connect') ||
        state.contains('handshake') ||
        state.contains('prob') ||
        state.contains('punch')) {
      return true;
    }
    if (p.path == 'probing' || p.path == 'direct_trial') return true;
    if (p.path == 'relay' && !p.isRelayVerified) return true;
    if (p.path == 'direct' && !p.isDirectVerified) return true;
    return false;
  }

  bool _hasTransitionalConnection() {
    for (final session in _parallel.sessions.values) {
      if (session.phase == RoomConnectionPhase.starting) return true;
      if (session.phase == RoomConnectionPhase.running) {
        final snap = session.snapshot;
        if (snap == null) return true;
        final onlinePeers = snap.peers.where((p) => p.online);
        if (onlinePeers.any(_isPeerTransitional)) {
          return true;
        }
      }
    }
    final primaryRoomId = widget.settingsStore.settings.networkId;
    if (isRoomNetwork(primaryRoomId)) {
      if (widget.statusStore.daemonStarting) return true;
      final snap = widget.statusStore.snapshot;
      if (snap != null && snap.networkId == primaryRoomId) {
        final onlinePeers = snap.peers.where((p) => p.online);
        if (onlinePeers.any(_isPeerTransitional)) {
          return true;
        }
      }
    }
    return false;
  }

  void _scheduleTimer() {
    if (!mounted) return;
    final hasTransitional = _hasTransitionalConnection();
    final interval = hasTransitional
        ? const Duration(milliseconds: 500)
        : const Duration(seconds: 5);
    if (_timer?.isActive == true && _scheduledInterval == interval) return;
    _timer?.cancel();
    _scheduledInterval = interval;
    _timer = Timer(interval, () {
      _timer = null;
      _scheduledInterval = null;
      if (!mounted) return;
      if (!_busy && !_refreshing) {
        unawaited(_refresh(silent: true).whenComplete(_scheduleTimer));
      } else {
        _scheduleTimer();
      }
    });
  }

  bool get _canConnect =>
      (widget.capabilities ?? PlatformCapabilities.current())
          .canActAsLocalVpnNode;

  bool get _sameSession {
    if (_apiInstance == null) return false;
    try {
      return widget.settingsStore.settings.authToken == _api.token &&
          roomControlServer(widget.settingsStore.settings.controlServer) ==
              _api.server;
    } catch (_) {
      return false;
    }
  }

  @override
  void initState() {
    super.initState();
    _parallel.addListener(_parallelChanged);
    widget.statusStore.addListener(_parallelChanged);
    final settings = widget.settingsStore.settings;
    try {
      if (settings.authToken.trim().isEmpty) {
        throw const RoomException('请先登录控制服务器后使用好友房间', code: 'auth_required');
      }
      _apiInstance =
          widget.api ??
          RoomApi(server: settings.controlServer, token: settings.authToken);
    } catch (error) {
      _error = _message(error);
      _loading = false;
      return;
    }
    _selectedId =
        widget.initialRoomId ??
        (isRoomNetwork(settings.networkId) ? settings.networkId : null);
    unawaited(_refresh());
    _scheduleTimer();
    _handleInvitation();
  }

  @override
  void didUpdateWidget(covariant RoomsPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.initialInvitation != oldWidget.initialInvitation) {
      _handleInvitation();
    }
  }

  void _handleInvitation() {
    final invitation = widget.initialInvitation;
    if (invitation == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted) return;
      await _joinWithLink(invitation.toString());
      if (mounted) widget.onInvitationHandled?.call();
    });
  }

  @override
  void dispose() {
    _parallel.removeListener(_parallelChanged);
    widget.statusStore.removeListener(_parallelChanged);
    _timer?.cancel();
    _roomViewRevision.dispose();
    _generation++;
    if (widget.api == null) _apiInstance?.close();
    super.dispose();
  }

  Future<void> _loadLocalIdentity(FriendRoom room) async {
    final settings = widget.settingsStore.settings;
    try {
      final identity = await widget.statusStore.daemonController
          .roomDeviceIdentity(selectRoomSettings(settings, room));
      if (!mounted ||
          !_sameSession ||
          widget.settingsStore.settings.authToken != settings.authToken) {
        return;
      }
      if (identity != null &&
          (identity['public_key'] != _localIdentities[room.id]?['public_key'] ||
              identity['node_id'] != _localIdentities[room.id]?['node_id'])) {
        setState(() => _localIdentities[room.id] = identity);
      }
    } catch (_) {
      /* No readable local profile yet. */
    }
  }

  Future<void> _refresh({bool silent = false}) async {
    if (!mounted || !_sameSession || _refreshing) return;
    _refreshing = true;
    final generation = ++_generation;
    final selected = _selectedId;
    try {
      final rooms = await _api.list();
      if (!_sameSession) return;
      if (_parallel.supported) {
        final now = DateTime.now();
        for (final room in rooms) {
          final existingSession = _parallel.session(room.id);
          final lastRecovered = _lastRecoveredAt[room.id];
          final recoverDue =
              !silent ||
              (existingSession == null &&
                  (lastRecovered == null ||
                      now.difference(lastRecovered) >=
                          const Duration(seconds: 5)));
          if (recoverDue) {
            _lastRecoveredAt[room.id] = now;
            unawaited(_parallel.recover(room));
          }
        }
      }
      final id = rooms.any((room) => room.id == selected) ? selected : null;
      final roster = id == null ? null : await _api.roster(id);
      if (roster != null && _parallel.supported && _canConnect) {
        final preference = await _parallel.connectionPreference(roster.room);
        _autoConnect[roster.room.id] = preference.autoConnect;
      }
      if (roster != null && _canConnect) {
        unawaited(_loadLocalIdentity(roster.room));
      }
      // Older servers lack card summaries; fetch their rosters in bounded batches.
      final summaries = <String, RoomRoster>{};
      final legacy = rooms
          .where((room) => room.memberCount == null && room.id != id)
          .toList();
      for (var offset = 0; offset < legacy.length; offset += 4) {
        final batch = legacy.skip(offset).take(4);
        await Future.wait(
          batch.map((room) async {
            summaries[room.id] = await _api.roster(room.id);
          }),
        );
      }
      if (roster != null) summaries[roster.room.id] = roster;
      final invites = roster?.room.isOwner == true
          ? (await _api.request('GET', [id!, 'invites']))['invites'] as List? ??
                const []
          : const [];
      if (!mounted || generation != _generation || !_sameSession) return;
      setState(() {
        _rooms = rooms;
        _rosters.removeWhere((id, _) => !rooms.any((room) => room.id == id));
        _rosters.addAll(summaries);
        _selectedId = id;
        _roster = roster;
        _invites = invites
            .map((item) => Map<String, dynamic>.from(item as Map))
            .toList();
        _error = null;
      });
      _roomViewRevision.value++;
      widget.onRoomSelected?.call(id);
    } catch (error) {
      if (mounted && generation == _generation && _sameSession) {
        setState(() => _error = _message(error));
      }
    } finally {
      _refreshing = false;
      if (mounted && generation == _generation) {
        setState(() => _loading = false);
      }
    }
  }

  Future<void> _selectRoom(String id) async {
    setState(() {
      _selectedId = id;
      _roster = null;
      _loading = true;
    });
    _generation++;
    while (mounted && _refreshing) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    if (mounted) await _refresh();
  }

  DiagnosticsSnapshot? _roomSnapshot(FriendRoom room) {
    final session = _parallel.session(room.id);
    final snapshot = session != null
        ? (session.phase == RoomConnectionPhase.running
              ? session.snapshot
              : null)
        : (widget.settingsStore.settings.networkId == room.id &&
                  !widget.statusStore.snapshotStale &&
                  widget.statusStore.online
              ? widget.statusStore.snapshot
              : null);
    return snapshot?.networkId == room.id ? snapshot : null;
  }

  String _memberLabel(String id, AppStrings strings) {
    if (id == _apiInstance?.userId) return strings.roomsMe;
    for (final member in _roster?.members ?? <Map<String, dynamic>>[]) {
      if (member['user_id'] == id) {
        if (!member.containsKey('username')) {
          return strings.roomsUsernameUnavailable;
        }
        final name = (member['username'] as String? ?? '').trim();
        if (name.isNotEmpty) return name;
      }
    }
    return strings.roomsUsernameUnset;
  }

  String _connectionLabel(
    AppStrings strings,
    ParallelRoomSession? session, [
    DiagnosticsSnapshot? snapshot,
  ]) {
    if (session != null) {
      switch (session.phase) {
        case RoomConnectionPhase.stopping:
          return strings.roomsStateStopping;
        case RoomConnectionPhase.unavailable:
          return strings.roomsStateUnavailable;
        case RoomConnectionPhase.failed:
          return strings.roomsStateFailed;
        case RoomConnectionPhase.starting:
          if (snapshot == null && session.snapshot == null) {
            return strings.roomsStateStarting;
          }
        case RoomConnectionPhase.running:
          break;
      }
    }

    final currentSnapshot = snapshot ?? session?.snapshot;
    if (currentSnapshot == null) {
      return session?.phase == RoomConnectionPhase.starting
          ? strings.roomsStateStarting
          : (session == null
                ? strings.roomsStateNotConnected
                : strings.roomsStateConnecting);
    }

    if (currentSnapshot.peerSnapshotStale) return strings.roomsStatusStale;
    return RoomConnectivitySummary.fromSnapshot(currentSnapshot)
        .localizedLabel(strings);
  }

  String _message(Object error) => _strings.localizeRoomError(error);

  Widget _surfaceCard({required Widget child, bool selected = false}) {
    final theme = Theme.of(context);
    final colors = P2WlanColors.of(context);
    return Card(
      elevation: 0,
      margin: const EdgeInsets.only(bottom: AppTokens.space8),
      color: selected ? colors.selectedSurface : colors.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppTokens.radiusMd),
        side: BorderSide(
          color: selected ? theme.colorScheme.primary : colors.border,
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: child,
    );
  }

  @override
  Widget build(BuildContext context) {
    final strings = AppStringsScope.of(context);
    final colors = P2WlanColors.of(context);
    return AnimatedBuilder(
      animation: widget.settingsStore,
      builder: (context, _) => Scaffold(
        appBar: widget.embedded
            ? null
            : AppBar(
                title: Text(strings.roomsTitle),
                actions: [
                  IconButton(
                    tooltip: strings.roomsRefreshTooltip,
                    onPressed: _busy ? null : () => _refresh(),
                    icon: const Icon(Icons.refresh_rounded),
                  ),
                  if (!kIsWeb && Platform.isWindows)
                    const SizedBox(width: WindowsWindowControls.width),
                ],
              ),
        body: SafeArea(
          child: RefreshIndicator(
            onRefresh: _refresh,
            child: ListView(
              padding: const EdgeInsets.fromLTRB(
                AppTokens.space20,
                AppTokens.space12,
                AppTokens.space20,
                AppTokens.space24,
              ),
              children: [
                Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 1800),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        if (_selectedId == null) _overviewHeader(strings),
                        if (_rooms.isEmpty) ...[
                          const SizedBox(height: AppTokens.space8),
                          Text(
                            _parallel.supported
                                ? strings.roomsEmptyParallelHint
                                : strings.roomsEmptySingleHint,
                            style: TextStyle(color: colors.textSecondary),
                          ),
                        ],
                        const SizedBox(height: AppTokens.space12),
                        if (_selectedId != null)
                          Align(
                            alignment: Alignment.centerLeft,
                            child: TextButton.icon(
                              onPressed: _busy
                                  ? null
                                  : () {
                                      setState(() {
                                        _selectedId = null;
                                        _roster = null;
                                      });
                                      _generation++;
                                      widget.onRoomSelected?.call(null);
                                    },
                              icon: const Icon(Icons.arrow_back_rounded),
                              label: Text(strings.roomsBackToList),
                            ),
                          ),
                        if (_busy || _loading)
                          const Padding(
                            padding: EdgeInsets.symmetric(
                              vertical: AppTokens.space16,
                            ),
                            child: LinearProgressIndicator(),
                          ),
                        if (_operationError != null || _error != null)
                          Padding(
                            padding: const EdgeInsets.symmetric(
                              vertical: AppTokens.space16,
                            ),
                            child: Semantics(
                              liveRegion: true,
                              child: Container(
                                decoration: BoxDecoration(
                                  color: colors.dangerSurface,
                                  borderRadius: BorderRadius.circular(
                                    AppTokens.radiusMd,
                                  ),
                                  border: Border.all(
                                    color: colors.dangerBorder,
                                  ),
                                ),
                                child: Padding(
                                  padding: const EdgeInsets.all(
                                    AppTokens.space16,
                                  ),
                                  child: Row(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Icon(
                                        Icons.error_outline,
                                        color: colors.dangerText,
                                      ),
                                      const SizedBox(width: AppTokens.space12),
                                      Expanded(
                                        child: Text(
                                          _operationError ?? _error!,
                                          style: TextStyle(
                                            color: colors.dangerText,
                                          ),
                                        ),
                                      ),
                                      IconButton(
                                        tooltip: strings.roomsDismissNotice,
                                        onPressed: () => setState(() {
                                          _operationError = null;
                                          _error = null;
                                        }),
                                        icon: const Icon(Icons.close),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          ),
                        const SizedBox(height: AppTokens.space4),
                        if (_selectedId == null) ...[
                          _roomList(strings),
                          const SizedBox(height: AppTokens.space16),
                        ],
                        if (_roster != null) _roomDetails(_roster!, strings),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
