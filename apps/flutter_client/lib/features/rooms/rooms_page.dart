import 'package:p2wlan_flutter_client/shared/widgets/app_notice.dart';

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/capabilities/platform_capabilities.dart';
import '../../core/api/wake_api.dart';
import '../wake/wake_catalog.dart';
import '../wake/wake_dialog.dart';
import '../wake/wake_strings.dart';
import '../../core/rooms/room_api.dart';
import '../../core/models/diagnostics_models.dart';
import '../../core/presentation/network_overview.dart';
import '../../core/presentation/traffic_statistics.dart';
import '../../app/app_strings.dart';
import '../../app/p2wlan_colors.dart';
import '../../app/app_tokens.dart';
import '../../shared/widgets/app_disclosure.dart';
import '../../shared/widgets/app_motion.dart';
import '../../shared/widgets/desktop_card.dart';
import '../../shared/widgets/desktop_icon.dart';
import '../../shared/widgets/peer_path_indicator.dart';
import '../../shared/formatters.dart';
import '../../shared/widgets/traffic_history_scope.dart';
import '../../shared/widgets/traffic_history_section.dart';
import '../../shared/widgets/traffic_totals.dart';
import '../../shared/widgets/status_badge.dart';
import 'room_join_dialog.dart';
import 'room_field_decoration.dart';
import 'room_strings.dart';
import '../nodes/nodes_page.dart';
import '../../core/rooms/room_profiles.dart';
import '../../core/rooms/room_connectivity.dart';
import '../../core/rooms/parallel_rooms.dart';
import '../../core/state/settings_store.dart';
import '../../core/state/status_store.dart';
import '../../shared/widgets/windows_window_controls.dart';

part 'room_overview.dart';

@immutable
class RoomsHeaderActionsState {
  const RoomsHeaderActionsState({
    required this.canJoin,
    required this.canCreate,
    required this.canManage,
    this.showActions = true,
  });

  final bool canJoin;
  final bool canCreate;
  final bool canManage;
  final bool showActions;

  @override
  bool operator ==(Object other) =>
      other is RoomsHeaderActionsState &&
      other.canJoin == canJoin &&
      other.canCreate == canCreate &&
      other.canManage == canManage &&
      other.showActions == showActions;

  @override
  int get hashCode => Object.hash(canJoin, canCreate, canManage, showActions);
}

class RoomsPage extends StatefulWidget {
  const RoomsPage({
    super.key,
    required this.settingsStore,
    required this.statusStore,
    this.initialInvitation,
    this.onInvitationHandled,
    this.initialRoomId,
    this.initialDeviceId,
    this.onInitialDeviceOpened,
    this.onDeviceDetailsClosed,
    this.onRoomSelected,
    this.onRoomRefreshed,
    this.onReauthenticate,
    this.api,
    this.capabilities,
    this.embedded = false,
    this.showHeader = true,
    this.showOverviewActions = true,
    this.onHeaderActionsChanged,
    this.onBusyChanged,
  });
  final SettingsStore settingsStore;
  final StatusStore statusStore;
  final bool embedded;
  final bool showHeader;

  /// Set false when the host shell renders the overview join/create actions
  /// in its desktop title row and calls [RoomsPageState.openJoinDialog] /
  /// [RoomsPageState.openCreateDialog].
  final bool showOverviewActions;

  /// Reports which overview actions the desktop shell should render. D owns
  /// the permission/busy/ownership state; the shell only draws the buttons
  /// and calls [RoomsPageState.openJoinDialog]/[openCreateDialog]/
  /// [openManageOwnedRoom].
  final ValueChanged<RoomsHeaderActionsState>? onHeaderActionsChanged;
  final ValueChanged<bool>? onBusyChanged;
  final Uri? initialInvitation;
  final VoidCallback? onInvitationHandled;
  final String? initialRoomId;
  final String? initialDeviceId;
  final VoidCallback? onInitialDeviceOpened;
  final VoidCallback? onDeviceDetailsClosed;
  final ValueChanged<String?>? onRoomSelected;
  final ValueChanged<DateTime>? onRoomRefreshed;
  final VoidCallback? onReauthenticate;
  final RoomApi? api;
  final PlatformCapabilities? capabilities;
  @override
  RoomsPageState createState() => RoomsPageState();
}

class RoomsPageState extends State<RoomsPage> {
  /// Shell wiring hooks: B's desktop title bar may call these when it owns the
  /// overview actions, avoiding a second action row inside the page.
  bool get canJoinRoom => !_serverActionsBusy;
  bool get canCreateRoom =>
      !_serverActionsBusy && !_loading && !_rooms.any((room) => room.isOwner);
  void openJoinDialog() {
    if (canJoinRoom) _join();
  }

  void openCreateDialog() {
    if (canCreateRoom) _create();
  }

  bool get canManageOwnedRoom => !_busy && _rooms.any((room) => room.isOwner);

  void openManageOwnedRoom() {
    final owned = _rooms.where((room) => room.isOwner).firstOrNull;
    if (owned == null || _busy) return;
    _selectRoom(owned.id);
  }

  RoomsHeaderActionsState get headerActionsState => RoomsHeaderActionsState(
    canJoin: canJoinRoom,
    canCreate: canCreateRoom,
    canManage: canManageOwnedRoom,
    showActions: _rooms.isNotEmpty || _error == null,
  );

  String? get selectedRoomName {
    final id = _selectedId;
    if (id == null) return null;
    for (final room in _rooms) {
      if (room.id == id) return room.name;
    }
    return _rosters[id]?.room.name;
  }

  // Nested expansions and text selections must not read/write the outer
  // ListView scroll offset under the same PageStorage identifier.
  final _itemStorage = PageStorageBucket();
  RoomApi? _apiInstance;
  RoomApi get _api => _apiInstance!;
  List<FriendRoom> _rooms = [];
  RoomRoster? _roster;
  final Map<String, RoomRoster> _rosters = {};
  final _rosterErrors = <String, String>{};
  final _rosterUpdatedAt = <String, DateTime>{};
  String? _invitesError;
  final _localIdentities = <String, Map<String, String>>{};
  final _autoConnect = <String, bool>{};
  final _lastRecoveredAt = <String, DateTime>{};
  List<Map<String, dynamic>> _invites = [];
  String? _invitesRoomId;
  String? _selectedId;
  int _roomDetailTab = 0;
  String? _error;
  String? _operationError;
  RoomException? _authenticationError;
  int _authenticationFailureRevision = 0;
  bool _loading = true;
  bool _busy = false;

  void _setBusy(bool busy) {
    if (_busy == busy) return;
    setState(() => _busy = busy);
    widget.onBusyChanged?.call(busy);
  }

  Future<void>? _activeRefresh;
  bool get _refreshing => _activeRefresh != null;
  bool _visibleRefresh = false;
  bool _refreshQueued = false;
  Timer? _timer;
  Duration? _scheduledInterval;
  final _roomViewRevision = ValueNotifier<int>(0);
  int _generation = 0;
  Object _noticeOwner = Object();

  void _resetRoomNoticeOwner() {
    final previous = _noticeOwner;
    _noticeOwner = Object();
    clearAppNotices(owner: previous);
  }

  String? _openedInitialDevice;
  bool _deviceOpenScheduled = false;
  DateTime? _lastRoomRefreshAt;

  DateTime? get lastRoomRefreshAt => _lastRoomRefreshAt;

  RoomStrings get _strings =>
      RoomStrings.fromCode(widget.settingsStore.settings.languageCode);
  String _s(String source, [List<Object?> values = const []]) =>
      _strings.text(source, values);

  ParallelRooms get _parallel => widget.statusStore.parallelRooms;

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
    if (_authenticationError != null) {
      _timer?.cancel();
      _timer = null;
      _scheduledInterval = null;
      return;
    }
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

  bool Function() _sessionGuard() {
    final settings = widget.settingsStore;
    final status = widget.statusStore;
    final account = accountSessionKey(settings.settings);
    final revision = status.sessionRevision;
    return () =>
        mounted &&
        identical(settings, widget.settingsStore) &&
        identical(status, widget.statusStore) &&
        _sameSession &&
        accountSessionKey(settings.settings) == account &&
        status.sessionRevision == revision;
  }

  @override
  void initState() {
    super.initState();
    _parallel.addListener(_parallelChanged);
    widget.statusStore.addListener(_parallelChanged);
    final settings = widget.settingsStore.settings;
    try {
      if (settings.authToken.trim().isEmpty) {
        throw RoomException(_s("请先登录控制服务器后使用房间"), code: 'auth_expired');
      }
      _apiInstance =
          widget.api ??
          RoomApi(server: settings.controlServer, token: settings.authToken);
    } catch (error) {
      if (_isAuthenticationError(error)) {
        _authenticationError = error as RoomException;
      } else {
        _error = _message(error);
      }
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
    if (widget.initialRoomId != oldWidget.initialRoomId ||
        widget.initialDeviceId != oldWidget.initialDeviceId) {
      _openedInitialDevice = null;
      final roomId = widget.initialRoomId;
      if (roomId != null && roomId != _selectedId) {
        unawaited(_selectRoom(roomId));
      } else {
        _scheduleInitialDeviceOpen();
      }
    }
    if (widget.initialInvitation != oldWidget.initialInvitation) {
      _handleInvitation();
    }
  }

  void _handleInvitation() {
    final invitation = widget.initialInvitation;
    if (invitation == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted) return;
      final isCurrent = _sessionGuard();
      await _join(invitation.toString());
      if (isCurrent() && widget.initialInvitation == invitation) {
        widget.onInvitationHandled?.call();
      }
    });
  }

  @override
  void dispose() {
    if (_busy) widget.onBusyChanged?.call(false);
    _parallel.removeListener(_parallelChanged);
    widget.statusStore.removeListener(_parallelChanged);
    _timer?.cancel();
    _roomViewRevision.dispose();
    _generation++;
    if (widget.api == null) _apiInstance?.close();
    super.dispose();
  }

  Future<void> _loadLocalIdentity(FriendRoom room) async {
    final isCurrent = _sessionGuard();
    final settings = widget.settingsStore.settings;
    try {
      final identity = await widget.statusStore.daemonController
          .roomDeviceIdentity(selectRoomSettings(settings, room));
      if (!isCurrent()) {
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

  /// Refreshes the current room list and selected room from the desktop shell.
  Future<void> refreshRooms() async {
    if (!_busy) await _refresh();
  }

  Future<void> _refresh({bool silent = false}) {
    if (!mounted || !_sameSession || silent && _authenticationError != null) {
      return Future.value();
    }
    final current = _activeRefresh;
    // A deliberate refresh during polling adopts the same request. The
    // shell button and the room progress slot both wait for its result.
    if (!silent && !_visibleRefresh) setState(() => _visibleRefresh = true);
    if (current != null) return current;
    final completion = Completer<void>();
    _activeRefresh = completion.future;
    unawaited(
      _loadRooms(
        silent: silent,
      ).then((_) => completion.complete(), onError: completion.completeError),
    );
    return completion.future;
  }

  Future<void> _loadRooms({required bool silent}) async {
    final isCurrent = _sessionGuard();
    final generation = ++_generation;
    final authenticationFailureRevision = _authenticationFailureRevision;
    bool refreshIsCurrent() =>
        generation == _generation &&
        authenticationFailureRevision == _authenticationFailureRevision &&
        isCurrent();
    final selected = _selectedId;
    final selectedBeforeLoad = _selectedId;
    try {
      final rooms = await _api.list();
      if (!refreshIsCurrent()) return;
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
      final summaries = <String, RoomRoster>{};
      final errors = <String, String>{};
      Future<void> loadRoster(FriendRoom room) async {
        if (!refreshIsCurrent()) return;
        try {
          summaries[room.id] = await _api.roster(room.id);
        } catch (error) {
          if (!refreshIsCurrent()) return;
          if (_isAuthenticationError(error)) rethrow;
          errors[room.id] = _message(error);
        }
      }

      final requested = rooms
          .where((room) => room.id == id || room.memberCount == null)
          .toList();
      // Keep legacy-server summary requests bounded and independent: a single
      // failed roster must not hide the list or another room's details.
      for (var offset = 0; offset < requested.length; offset += 4) {
        await Future.wait(
          requested.skip(offset).take(4).map(loadRoster),
          eagerError: true,
        );
        if (!refreshIsCurrent()) return;
      }
      final roster = summaries[id];
      bool? autoConnect;
      if (roster != null && _parallel.supported && _canConnect) {
        final preference = await _parallel.connectionPreference(roster.room);
        if (!refreshIsCurrent()) return;
        autoConnect = preference.autoConnect;
      }
      List<Map<String, dynamic>>? invites;
      String? invitesError;
      if (roster?.room.isOwner == true) {
        try {
          final data = await _api.request('GET', [id!, 'invites']);
          invites = (data['invites'] as List? ?? const [])
              .map((item) => Map<String, dynamic>.from(item as Map))
              .toList();
        } catch (error) {
          if (_isAuthenticationError(error)) rethrow;
          invitesError = _message(error);
        }
      }
      if (!refreshIsCurrent()) return;
      final refreshedAt = DateTime.now();
      setState(() {
        _rooms = rooms;
        _lastRoomRefreshAt = refreshedAt;
        bool removed(String roomId) => !rooms.any((room) => room.id == roomId);
        _rosters.removeWhere((roomId, _) => removed(roomId));
        _rosterErrors.removeWhere((roomId, _) => removed(roomId));
        _rosterUpdatedAt.removeWhere((roomId, _) => removed(roomId));
        _lastRecoveredAt.removeWhere((roomId, _) => removed(roomId));
        _rosters.addAll(summaries);
        for (final roomId in summaries.keys) {
          _rosterErrors.remove(roomId);
          _rosterUpdatedAt[roomId] = refreshedAt;
        }
        _rosterErrors.addAll(errors);
        _selectedId = id;
        _roster = _rosters[id];
        if (autoConnect != null && id != null) _autoConnect[id] = autoConnect;
        if (id != _invitesRoomId || roster?.room.isOwner == false) {
          _invites = [];
        }
        _invitesRoomId = id;
        if (invites != null) _invites = invites;
        _invitesError = invitesError;
        if (errors.isEmpty && invitesError == null) _authenticationError = null;
        _error = null;
      });
      if (_selectedId != selectedBeforeLoad) _resetRoomNoticeOwner();
      if (roster != null && _canConnect) {
        unawaited(_loadLocalIdentity(roster.room));
      }
      _roomViewRevision.value++;
      widget.onRoomSelected?.call(id);
      widget.onRoomRefreshed?.call(refreshedAt);
      _scheduleInitialDeviceOpen();
    } catch (error) {
      if (refreshIsCurrent()) {
        if (_recordAuthenticationError(error, isCurrent)) return;
        setState(() {
          _error = _message(error);
          // A failed list also makes cached control-plane device presence stale.
          for (final room in _rooms) {
            _rosterErrors[room.id] = _message(error);
          }
        });
      }
    } finally {
      _activeRefresh = null;
      if (mounted && (_visibleRefresh || generation == _generation)) {
        setState(() {
          _visibleRefresh = false;
          if (generation == _generation) _loading = false;
        });
        if (generation == _generation) _scheduleInitialDeviceOpen();
      }
      final refreshQueued = _refreshQueued;
      _refreshQueued = false;
      if (isCurrent()) {
        if (refreshQueued && _authenticationError == null) {
          unawaited(_refresh());
        } else {
          _scheduleTimer();
        }
      }
    }
  }

  // Coalesce a mutation/selection refresh into at most one follow-up request.
  // The current RoomApi request owns its existing timeout; no polling wait or
  // independent retry task is created here.
  Future<void> _refreshAfterChange() async {
    if (_refreshing) {
      _refreshQueued = true;
      return;
    }
    await _refresh();
  }

  String _memberLabel(String id) {
    if (id == _apiInstance?.userId) return _s("我");
    for (final member in _roster?.members ?? <Map<String, dynamic>>[]) {
      if (member['user_id'] == id) {
        if (!member.containsKey('username')) return _s("用户名暂不可用");
        final name = (member['username'] as String? ?? '').trim();
        if (name.isNotEmpty) return name;
      }
    }
    return _s("未设置用户名");
  }

  String _connectionLabel(
    ParallelRoomSession? session, [
    DiagnosticsSnapshot? snapshot,
  ]) {
    if (session != null) {
      switch (session.phase) {
        case RoomConnectionPhase.stopping:
          return _s("断开中");
        case RoomConnectionPhase.unavailable:
          return _s("连接不可用");
        case RoomConnectionPhase.failed:
          return _s("需处理");
        case RoomConnectionPhase.starting:
          if (snapshot == null && session.snapshot == null) return _s("本机启动");
        case RoomConnectionPhase.running:
          break;
      }
    }

    final currentSnapshot = snapshot ?? session?.snapshot;
    if (currentSnapshot == null) {
      return session?.phase == RoomConnectionPhase.starting
          ? _s("本机启动")
          : (session == null ? _s("本机未连接") : _s("连接中"));
    }

    if (_snapshotStale(currentSnapshot)) return _s("状态待更新");
    return _strings.connectivityLabel(
      RoomConnectivitySummary.fromSnapshot(currentSnapshot),
    );
  }

  String _message(Object error) => _strings.error(error);

  bool _isAuthenticationError(Object error) =>
      error is RoomException && error.code == 'auth_expired';

  bool _recordAuthenticationError(Object error, bool Function() isCurrent) {
    if (!_isAuthenticationError(error) || !isCurrent()) return false;
    final failure = error as RoomException;
    setState(() {
      _authenticationFailureRevision++;
      _authenticationError = failure;
      // This result invalidates any older catalog refresh still in flight.
      _visibleRefresh = false;
      _loading = false;
      _error = null;
      _operationError = null;
      for (final room in _rooms) {
        _rosterErrors[room.id] = _strings.error(failure);
      }
    });
    _roomViewRevision.value++;
    _scheduleTimer();
    return true;
  }

  bool get _serverActionsBusy => _busy || _authenticationError != null;

  Future<void> _run(
    Future<void> Function(bool Function() isCurrent) operation, {
    String? success,
    bool requiresAuthentication = true,
  }) async {
    if (_busy ||
        !mounted ||
        requiresAuthentication && _authenticationError != null) {
      return;
    }
    if (!_sameSession) {
      setState(() => _operationError = _s("登录账号或服务器已变化，请重新登录。"));
      return;
    }
    final isCurrent = _sessionGuard();
    final owner = _noticeOwner;
    bool current() => isCurrent() && owner == _noticeOwner;
    _generation++;
    _setBusy(true);
    setState(() => _operationError = null);
    try {
      await operation(current);
      if (current() && success != null) _notify(success, owner: owner);
    } catch (error) {
      if (current()) {
        if (!_recordAuthenticationError(error, current)) {
          setState(() => _operationError = _message(error));
        }
      }
    } finally {
      if (mounted) _setBusy(false);
    }
    if (current() && _authenticationError == null) {
      await _refreshAfterChange();
    }
  }

  void _notify(String message, {Object? owner}) {
    showAppNotice(
      context,
      owner: owner ?? _noticeOwner,
      content: Text(message),
    );
  }

  bool _snapshotStale(DiagnosticsSnapshot snapshot) =>
      snapshot.peerSnapshotStale ||
      snapshot.capturedRevision != snapshot.revision;

  String _deviceDataLabel(
    Map<String, dynamic> device,
    DiagnosticsSnapshot? snapshot,
  ) => snapshot != null && _snapshotStale(snapshot)
      ? _s("状态待更新")
      : _strings.runtimeText(roomDeviceDataLabel(device, snapshot));

  /// Snapshot-level room data status. When present it is shown once next to
  /// the section heading instead of repeating the same line under every row.
  String? _sharedDeviceDataLabel(DiagnosticsSnapshot? snapshot) {
    if (snapshot == null) return null;
    if (_snapshotStale(snapshot)) return _s("状态待更新");
    if (snapshot.roomDataPlane == null) return _s("数据状态未验证");
    return null;
  }

  Future<bool> _copyText(String value, {String? success}) async {
    final isCurrent = _sessionGuard();
    final owner = _noticeOwner;
    bool current() => isCurrent() && owner == _noticeOwner;
    if (!current()) return false;
    try {
      await Clipboard.setData(ClipboardData(text: value));
    } catch (_) {
      if (current()) _notify(_s("复制失败，请手动选择并复制"), owner: owner);
      return false;
    }
    if (!current()) return false;
    if (success != null) _notify(success, owner: owner);
    return true;
  }

  Future<bool> _confirm(String title, String message) async {
    final isCurrent = _sessionGuard();
    if (!isCurrent()) return false;
    final confirmed = await showDialog<bool>(
      context: context,
      animationStyle: AppMotion.dialogStyleOf(context),
      builder: (context) => AlertDialog(
        title: Text(title),
        content: Text(message),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(_s("取消")),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(_s("确认")),
          ),
        ],
      ),
    );
    return confirmed == true && isCurrent();
  }

  Future<List<String>?> _form(
    String title,
    List<_RoomField> fields, {
    String? description,
    Future<void> Function(List<String> values, bool Function() isCurrent)?
    onSubmit,
    String? success,
  }) async {
    if (_serverActionsBusy) return null;
    if (!_sameSession) {
      setState(() => _error = _s("请先登录当前控制服务器后使用房间"));
      return null;
    }
    final isCurrent = _sessionGuard();
    final owner = _noticeOwner;
    bool current() => isCurrent() && owner == _noticeOwner;
    final result = await showDialog<List<String>>(
      context: context,
      animationStyle: AppMotion.dialogStyleOf(context),
      builder: (_) => _RoomInputDialog(
        title: title,
        fields: fields,
        description: description,
        strings: _strings,
        isCurrent: current,
        onSubmit: onSubmit == null
            ? null
            : (values) async {
                if (!current()) return;
                if (_busy) {
                  throw RoomException(
                    _s('另一项房间操作仍在进行，请稍后重试。'),
                    code: 'room_busy',
                  );
                }
                if (_authenticationError case final failure?) throw failure;
                _generation++;
                _setBusy(true);
                try {
                  await onSubmit(values, current);
                } catch (error) {
                  if (current()) _recordAuthenticationError(error, current);
                  rethrow;
                } finally {
                  if (mounted) _setBusy(false);
                }
              },
      ),
    );
    if (!current()) return null;
    if (result != null && onSubmit != null) {
      if (success != null) _notify(success, owner: owner);
      if (current()) await _refreshAfterChange();
    }
    return current() ? result : null;
  }

  _RoomField get _passwordField => _RoomField(
    _s("房间密码"),
    secret: true,
    maxLength: 72,
    hint: _s("8–72 字节，不会写入分享链接"),
    validate: (value) {
      final length = utf8.encode(value ?? '').length;
      return length < 8 || length > 72 ? _s("密码需为 8–72 字节") : null;
    },
  );
  _RoomField _nameField([String initial = '']) => _RoomField(
    _s("房间名称"),
    initial: initial,
    maxLength: 64,
    validate: (value) =>
        value == null ||
            value.trim().isEmpty ||
            value.runes.length > 64 ||
            RegExp(r'[\r\n\x00]').hasMatch(value)
        ? _s("请输入 1–64 个字符的名称")
        : null,
  );

  Future<void> _create() async {
    await _form(
      _s("创建房间"),
      [_nameField(), _passwordField],
      description: _s("每个账号可以创建一个房间。服务器会分配独立的 10.21.x.0/24 网段，不改变你的个人网络。"),
      success: _s("房间已创建"),
      onSubmit: (values, isCurrent) async {
        final room = await _api.create(values[0].trim(), values[1]);
        if (isCurrent()) _selectedId = room.id;
      },
    );
  }

  Future<void> _join([String initial = '']) async {
    if (!mounted || _serverActionsBusy) return;
    if (!_sameSession) {
      setState(() => _operationError = _s("请先登录当前控制服务器后使用房间"));
      return;
    }
    final isCurrent = _sessionGuard();
    final room = await showDialog<FriendRoom>(
      context: context,
      animationStyle: AppMotion.dialogStyleOf(context),
      builder: (_) => RoomJoinDialog(
        server: _api.server,
        initial: initial,
        languageCode: widget.settingsStore.settings.languageCode,
        isCurrent: isCurrent,
        onJoin: (request) async {
          if (!isCurrent() || _authenticationError != null) return null;
          try {
            final joined = await _api.join(
              request.code,
              password: request.password,
              invitation: request.invitation,
            );
            return isCurrent() ? joined : null;
          } catch (error) {
            if (!isCurrent()) return null;
            if (_recordAuthenticationError(error, isCurrent)) return null;
            rethrow;
          }
        },
      ),
    );
    if (room == null || !isCurrent()) return;
    await _run((isCurrent) async {
      if (isCurrent()) _selectedId = room.id;
    }, success: _s("账号已加入房间，点击“连接本机”开始互联"));
  }

  Future<void> _connect(FriendRoom? room) async {
    if (!_canConnect || _serverActionsBusy) return;
    if (_parallel.supported && room != null) {
      await _run((isCurrent) async {
        if (widget.settingsStore.settings.networkId == room.id) {
          final stopped = await widget.statusStore.stopPrimaryDaemon();
          if (!isCurrent()) return;
          if (!stopped.ok) throw RoomException(_s("旧的单房间运行时未能停止"));
          await widget.settingsStore.updateSettings(
            personalNetworkSettings(widget.settingsStore.settings),
          );
        }
        if (!isCurrent()) return;
        final result = await _parallel.connect(room);
        if (!result.ok) throw RoomException(result.message);
      }, success: _s("已连接本机，其他设备和房间保持运行"));
      return;
    }
    final name = room?.name ?? _s("个人网络");
    if (!await _confirm(
          _s("连接{0}", [name]),
          _parallel.supported
              ? _s("将启动个人网络，已连接的并行房间保持运行。")
              : _s("此平台仍使用单活动网络，将断开当前网络后连接{0}。", [name]),
        ) ||
        !mounted) {
      return;
    }
    await _run((isCurrent) async {
      final stopped = await widget.statusStore.stopPrimaryDaemon();
      if (!isCurrent()) return;
      if (!stopped.ok) throw RoomException(_s("旧网络未能停止，未切换网络"));
      final current = widget.settingsStore.settings;
      final next = room == null
          ? (isRoomNetwork(current.networkId)
                ? personalNetworkSettings(current)
                : current)
          : selectRoomSettings(current, room);
      if (room != null) roomProfileId(next);
      await widget.settingsStore.updateSettings(next);
      if (!isCurrent()) return;
      final started = await widget.statusStore.startDaemon();
      if (!started.ok) throw RoomException(started.message);
    }, success: _s("网络连接已启动"));
  }

  Future<void> _disconnectRoom(FriendRoom room) async {
    await _run(
      (isCurrent) async {
        final result =
            _parallel.session(room.id) == null &&
                widget.settingsStore.settings.networkId == room.id
            ? await widget.statusStore.stopPrimaryDaemon()
            : await _parallel.disconnect(room.id);
        if (!isCurrent()) return;
        if (!result.ok) throw RoomException(result.message);
        await _parallel.forgetConnectionIntent(room);
      },
      success: _s("已断开本机，其他设备和房间保持运行"),
      requiresAuthentication: false,
    );
  }

  Future<void> _edit(FriendRoom room, bool password) async {
    await _form(
      password ? _s("更改房间密码") : _s("重命名房间"),
      [password ? _passwordField : _nameField(room.name)],
      description: password
          ? _s("更改密码会同时撤销所有现有邀请链接。已加入成员不受影响；要阻止其再次加入，请封禁账号。")
          : null,
      success: _s("房间设置已保存"),
      onSubmit: (values, isCurrent) async {
        await _api.request(
          'PATCH',
          [room.id],
          {
            password ? 'password' : 'name': password
                ? values[0]
                : values[0].trim(),
          },
        );
      },
    );
  }

  Future<void> _issueInvite(FriendRoom room) async {
    final values = await _form(_s("生成邀请链接"), [
      _RoomField(
        _s("有效小时数"),
        initial: '24',
        number: true,
        validate: (v) => _range(v, 1, 168),
      ),
      _RoomField(
        _s("最多加入账号数"),
        initial: '10',
        number: true,
        validate: (v) => _range(v, 1, 1000),
      ),
    ], description: _s("链接持有者可免密码加入。可以随时撤销；同一账号重复加入不重复消耗次数。"));
    if (values == null || !mounted) return;
    await _run((isCurrent) async {
      final data = await _api.request(
        'POST',
        [room.id, 'invites'],
        {
          'ttl_seconds': int.parse(values[0].trim()) * 3600,
          'max_uses': int.parse(values[1].trim()),
        },
      );
      if (!isCurrent()) return;
      final token = data['invite_token'] as String? ?? '';
      final link = RoomInvitation(
        _api.server,
        room.code,
        token,
      ).toUri().toString();
      RoomInvitation.parse(link, _api.server);
      if (!mounted || !isCurrent()) return;
      await showDialog<void>(
        context: context,
        animationStyle: AppMotion.dialogStyleOf(context),
        builder: (context) => AlertDialog(
          title: Text(_s("分享房间")),
          content: SizedBox(
            width: 460,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('${room.name} · ${room.code}'),
                  const SizedBox(height: 12),
                  Text(_s("此链接仅在本次生成后显示。只发送给可信好友；好友可点击链接，或在 P2WLAN 中粘贴加入。")),
                  const SizedBox(height: 12),
                  SelectableText(link),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: Text(_s("关闭")),
            ),
            FilledButton.icon(
              onPressed: () async {
                if (!isCurrent()) return;
                final route = ModalRoute.of(context);
                final copied = await _copyText(link, success: _s("已复制"));
                if (copied &&
                    isCurrent() &&
                    context.mounted &&
                    route?.isCurrent == true) {
                  Navigator.pop(context);
                }
              },
              icon: const Icon(Icons.copy_rounded),
              label: Text(_s("复制邀请链接")),
            ),
          ],
        ),
      );
    });
  }

  String? _range(String? value, int min, int max) {
    final number = int.tryParse(value?.trim() ?? '');
    return number == null || number < min || number > max
        ? _s("请输入 {0}–{1} 的整数", [min, max])
        : null;
  }

  Future<void> _removeMember(FriendRoom room, String user, bool ban) async {
    if (!await _confirm(
          ban ? _s("封禁成员") : _s("移除成员"),
          ban
              ? _s("该账号的所有房间设备将断开，解除封禁前无法再次加入。")
              : _s("该账号的所有房间设备将断开，但持有有效密码或邀请时仍可重新加入。"),
        ) ||
        !mounted) {
      return;
    }
    await _run((isCurrent) async {
      await _api.request(ban ? 'PUT' : 'DELETE', [
        room.id,
        ban ? 'bans' : 'members',
        user,
      ]);
    }, success: ban ? _s("成员已封禁") : _s("成员已移除"));
  }

  Future<void> _changeIp(FriendRoom room, Map<String, dynamic> device) async {
    final values = await _form(_s("分配设备 IP"), [
      _RoomField(
        _s("虚拟 IP"),
        initial: device['virtual_ip'] as String? ?? '',
        maxLength: 15,
        validate: (value) => validRoomIp(value?.trim() ?? '', room.cidr)
            ? null
            : _s("请输入 {0} 中的可用主机地址", [room.cidr]),
      ),
    ], description: _s("IP 不得与其他设备重复。保存后旧连接和凭证将被撤销，该设备需要重新连接房间。"));
    if (values == null || !mounted) return;
    if (values[0].trim() == device['virtual_ip']) {
      _notify(_s("地址未变化，无需重新连接"));
      return;
    }
    await _run((isCurrent) async {
      final result = await _api.request(
        'PATCH',
        [room.id, 'devices', device['id'] as String],
        {'virtual_ip': values[0].trim()},
      );
      if (isCurrent()) {
        _notify(
          result['reconnect_required'] == false
              ? _s("地址未变化，无需重新连接")
              : _s("IP 已分配，请让该设备重新连接房间"),
        );
      }
    });
  }

  Future<void> _deleteDevice(
    FriendRoom room,
    Map<String, dynamic> device,
  ) async {
    if (!await _confirm(
          _s("删除房间设备"),
          _s("将断开该设备。其账号仍是成员，可以重新连接；要阻止重新加入，请封禁账号。"),
        ) ||
        !mounted) {
      return;
    }
    await _run((isCurrent) async {
      await _api.request('DELETE', [
        room.id,
        'devices',
        device['id'] as String,
      ]);
    }, success: _s("房间设备已删除"));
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
    final title = switch (action) {
      'disconnect' => _s("断开此设备"),
      'block' => _s("禁止此设备连接此房间"),
      'unblock' => _s("解除设备限制"),
      _ => _s("批准此设备"),
    };
    final message = switch (action) {
      'disconnect' => _s("只断开这台设备，并停止其自动恢复连接。账号仍是成员，其他设备保持连接。之后可以在该设备上手动连接。"),
      'block' => _s("这台设备将断开，解除限制前无法连接此房间。同账号其他设备不受影响。"),
      _ => _s("设备获得连接资格，但不会自动上线。请在该设备上点击“连接本机”。"),
    };
    if (!await _confirm(title, message) || !mounted) return;
    await _run((isCurrent) async {
      await _api.request('POST', [
        room.id,
        'device-access',
        access['id'] as String,
        action,
      ]);
      if (!isCurrent()) return;
      if (_isLocalDevice(room, device) &&
          (action == 'disconnect' || action == 'block')) {
        final stopped = await _parallel.disconnect(room.id);
        if (!isCurrent()) return;
        if (!stopped.ok) throw RoomException(stopped.message);
        if (widget.settingsStore.settings.networkId == room.id && _canConnect) {
          final primary = await widget.statusStore.stopPrimaryDaemon();
          if (!isCurrent()) return;
          if (!primary.ok) throw RoomException(primary.message);
        }
        await _parallel.forgetConnectionIntent(room);
      }
    }, success: _s("{0}：已完成", [title]));
  }

  Future<void> _leave(FriendRoom room) async {
    if (!await _confirm(
          room.isOwner ? _s("解散房间") : _s("退出房间"),
          room.isOwner
              ? _s("将移除所有成员并撤销房间凭证。此操作不可恢复，重新创建会获得新房间号。")
              : _s("此账号的所有设备都会退出该房间。只想让当前设备下线，请使用“断开本机”。个人网络和其他房间不受影响。"),
        ) ||
        !mounted) {
      return;
    }
    await _run((isCurrent) async {
      final result = await _parallel.disconnect(room.id);
      if (!isCurrent()) return;
      if (!result.ok) throw RoomException(_s("本地并行房间未能停止，尚未退出"));
      if (widget.settingsStore.settings.networkId == room.id) {
        if (_canConnect) {
          final stopped = await widget.statusStore.stopPrimaryDaemon();
          if (!isCurrent()) return;
          if (!stopped.ok) throw RoomException(_s("本地房间网络无法停止，尚未退出房间"));
        }
      }
      await _parallel.forgetConnectionIntent(room);
      if (!isCurrent()) return;
      await _api.request(room.isOwner ? 'DELETE' : 'POST', [
        room.id,
        if (!room.isOwner) 'leave',
      ]);
      if (!isCurrent()) return;
      if (widget.settingsStore.settings.networkId == room.id) {
        await widget.settingsStore.updateSettings(
          personalNetworkSettings(widget.settingsStore.settings),
        );
      }
      if (isCurrent()) _selectedId = null;
    }, success: room.isOwner ? _s("房间已解散") : _s("已退出房间"));
  }

  Widget _surfaceCard({required Widget child, bool selected = false}) {
    final colors = P2WlanColors.of(context);
    return Card(
      elevation: 0,
      margin: const EdgeInsets.only(bottom: 8),
      color: selected ? colors.selectedSurface : colors.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppTokens.radiusOverlay),
        side: BorderSide(color: selected ? colors.borderStrong : colors.border),
      ),
      clipBehavior: Clip.antiAlias,
      child: child,
    );
  }

  Widget _roomSection(Widget child) {
    if (!_isDesktop(context)) return _surfaceCard(child: child);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [const Divider(height: 1), child, const Divider(height: 1)],
    );
  }

  Future<void> _selectRoom(String id) async {
    final isCurrent = _sessionGuard();
    if (!isCurrent()) return;
    if (_selectedId != id) _resetRoomNoticeOwner();
    setState(() {
      _selectedId = id;
      _roomDetailTab = 0;
      _roster = _rosters[id];
      _loading = _authenticationError == null;
    });
    if (_authenticationError != null) {
      widget.onRoomSelected?.call(id);
      return;
    }
    _generation++;
    if (isCurrent()) await _refreshAfterChange();
  }

  Widget _catalogRow(int index, int columns, bool desktop) {
    if (desktop) {
      return Padding(
        padding: const EdgeInsets.only(bottom: AppTokens.space10),
        child: _roomCard(_rooms[index]),
      );
    }
    final start = index * columns;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: AppTokens.space12,
      children: [
        for (var offset = 0; offset < columns; offset++)
          Expanded(
            child: start + offset < _rooms.length
                ? _roomCard(_rooms[start + offset])
                : const SizedBox.shrink(),
          ),
      ],
    );
  }

  Widget _roomCard(FriendRoom room) {
    final roster = _rosters[room.id];
    final onlineIds = roster?.devices
        .where((d) => d['online'] == true)
        .map((d) => d['user_id'])
        .toSet();
    final total = room.memberCount ?? roster?.members.length;
    final online =
        room.onlineMemberCount ??
        roster?.members.where((m) => onlineIds!.contains(m['user_id'])).length;
    var owner = room.ownerUsername.trim();
    if (owner.isEmpty && roster != null) {
      for (final member in roster.members) {
        if (member['user_id'] == room.ownerId) {
          owner = (member['username'] as String? ?? '').trim();
        }
      }
    }
    if (room.isOwner) owner = owner.isEmpty ? _s("我") : _s("{0}（我）", [owner]);
    final session = _parallel.session(room.id);
    final snapshot = _roomSnapshot(room);
    final colors = P2WlanColors.of(context);
    final ownerLabel = _s("房主 · {0}", [owner.isEmpty ? _s("未设置用户名") : owner]);
    final stale = _rosterErrors.containsKey(room.id);
    final onlineMembers = "${stale ? '—' : online ?? '—'} / ${total ?? '—'}";
    final membership = room.isOwner ? _s("已创建") : _s("已加入");
    if (_isDesktop(context)) {
      final onlineDevices = stale
          ? null
          : roster?.devices.where((device) => device['online'] == true).length;
      final metaParts = <String>[
        membership,
        ownerLabel,
        '${total ?? '—'} ${_s("位成员")}',
        if (onlineDevices != null) '$onlineDevices ${_s("台设备在线")}',
      ];
      final index = _rooms.indexWhere((candidate) => candidate.id == room.id);
      final glyph = room.isOwner
          ? 'network'
          : index == 1
          ? 'gamepad'
          : 'home';
      final latencyText = room.isOwner
          ? null
          : stale
          ? _s("待更新")
          : _ownerLatency(
              room,
              roster,
              reportOfflineWithoutConnection: true,
            ).text;
      return Material(
        color: Colors.transparent,
        child: _RoomActionSurface(
          key: ValueKey('room-card-${room.id}'),
          label: _s("查看房间 {0}", [room.name]),
          onTap: _busy ? null : () => _selectRoom(room.id),
          child: _DesktopRoomRow(
            name: room.name,
            meta: metaParts.join(' · '),
            status: _connectionBadge(room, compact: true),
            glyph: glyph,
            latencyText: latencyText,
            copyLabel: _s("复制房间号"),
            onCopy: _busy
                ? null
                : () => _copyText(room.code, success: _s("房间号已复制")),
            lockedLabel: room.locked ? _s("已锁定新成员加入") : null,
            notes: [
              if (stale && _authenticationError == null && _error == null)
                roster == null ? _s("成员信息暂不可用，点击房间可重试") : _s("成员信息更新失败，显示上次结果"),
              if (snapshot != null && _snapshotStale(snapshot)) _s("链路信息待更新"),
              if (session?.message case final message?)
                _strings.runtimeText(message),
            ],
            action: _canConnect ? _connectionButton(room, card: true) : null,
          ),
        ),
      );
    }
    return _surfaceCard(
      child: _RoomActionSurface(
        key: ValueKey('room-card-${room.id}'),
        label: _s("查看房间 {0}", [room.name]),
        onTap: _busy ? null : () => _selectRoom(room.id),
        child: Padding(
          padding: const EdgeInsets.all(AppTokens.space12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: Wrap(
                      spacing: 10,
                      runSpacing: 6,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Text(
                          room.name,
                          style: Theme.of(context).textTheme.titleMedium
                              ?.copyWith(fontWeight: FontWeight.w700),
                        ),
                        if (room.locked)
                          Tooltip(
                            message: _s("已锁定新成员加入"),
                            child: Icon(Icons.lock_outline, size: 16),
                          ),
                      ],
                    ),
                  ),
                  Icon(
                    Icons.chevron_right_rounded,
                    color: colors.textMuted,
                    size: 20,
                  ),
                ],
              ),
              const SizedBox(height: 4),
              Wrap(
                spacing: AppTokens.space12,
                children: [
                  Text(
                    membership,
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                  Text(
                    ownerLabel,
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                  Text(
                    _s("房间号 {0}", [room.code]),
                    style: Theme.of(context).textTheme.bodySmall
                        ?.copyWith(fontFeatures: AppTokens.tabularFontFeatures),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Wrap(
                spacing: 24,
                runSpacing: 8,
                children: [
                  _roomMetric(_s("在线成员 / 总数"), onlineMembers),
                  if (!room.isOwner)
                    Tooltip(
                      message: _s("本机到房主在线设备的实测延迟；多台设备取最低值。"),
                      child: _roomMetric(
                        _s("房主延迟"),
                        stale ? _s("待更新") : _ownerLatency(room, roster).text,
                      ),
                    ),
                ],
              ),
              if (stale && _authenticationError == null && _error == null) ...[
                const SizedBox(height: 10),
                Text(
                  roster == null
                      ? _s("成员信息暂不可用，点击房间可重试")
                      : _s("成员信息更新失败，显示上次结果"),
                  style: Theme.of(context).textTheme.bodySmall
                      ?.copyWith(color: colors.warningText),
                ),
              ],
              if (snapshot != null && _snapshotStale(snapshot)) ...[
                const SizedBox(height: 10),
                Text(
                  _s("链路信息待更新"),
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ],
              if (session?.message case final message?) ...[
                const SizedBox(height: 10),
                Text(
                  _strings.runtimeText(message),
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ],
              const SizedBox(height: 10),
              LayoutBuilder(
                builder: (context, constraints) {
                  final status = Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: _connectionBadge(room),
                  );
                  if (!_canConnect) return status;
                  final button = _connectionButton(room, card: true);
                  if (constraints.maxWidth < 280 ||
                      MediaQuery.textScalerOf(context).scale(14) > 20) {
                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [status, const SizedBox(height: 10), button],
                    );
                  }
                  return Row(
                    children: [
                      Expanded(child: status),
                      const SizedBox(width: 12),
                      button,
                    ],
                  );
                },
              ),
            ],
          ),
        ),
      ),
    );
  }

  bool get _connectionBusy =>
      _busy || _parallel.busy || widget.statusStore.daemonBusy;

  ({String label, StatusTone tone}) _connectionStatus(FriendRoom room) {
    final session = _parallel.session(room.id);
    final snapshot = _roomSnapshot(room);
    final summary = snapshot == null
        ? null
        : RoomConnectivitySummary.fromSnapshot(snapshot);
    final tone = session?.phase == RoomConnectionPhase.failed
        ? StatusTone.bad
        : session?.phase == RoomConnectionPhase.unavailable ||
              snapshot != null && _snapshotStale(snapshot)
        ? StatusTone.warn
        : summary == null
        ? StatusTone.neutral
        : summary.dataWarning != null
        ? StatusTone.warn
        : summary.established > 0
        ? StatusTone.good
        : StatusTone.neutral;
    final primaryStarting =
        session == null &&
        widget.settingsStore.settings.networkId == room.id &&
        widget.statusStore.daemonStarting;
    return (
      label: primaryStarting ? _s("本机启动") : _connectionLabel(session, snapshot),
      tone: tone,
    );
  }

  Widget _connectionBadge(FriendRoom room, {bool compact = false}) {
    final status = _connectionStatus(room);
    if (!compact) {
      return StatusBadge(label: status.label, tone: status.tone);
    }
    return LayoutBuilder(
      builder: (context, constraints) {
        final textStyle = DefaultTextStyle.of(context).style.merge(
          const TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.w600,
            letterSpacing: 0,
            fontFeatures: AppTokens.tabularFontFeatures,
          ),
        );
        final painter = TextPainter(
          text: TextSpan(text: status.label, style: textStyle),
          textDirection: Directionality.of(context),
          textScaler: MediaQuery.textScalerOf(context),
          maxLines: 1,
        )..layout();
        // Compact badges are capped at 200px and a single line. Keep short
        // localized states unchanged, but let a key status that would be
        // ellipsized wrap instead (with dot + gap taking 12px).
        final maxWidth = constraints.maxWidth.isFinite
            ? constraints.maxWidth.clamp(0.0, 200.0)
            : 200.0;
        final wraps = painter.width + 12 > maxWidth;
        painter.dispose();
        return StatusBadge(
          label: status.label,
          tone: status.tone,
          compact: true,
          wrap: wraps ? true : null,
        );
      },
    );
  }

  Widget _connectionButton(FriendRoom room, {bool card = false}) {
    final connection = _parallel.session(room.id);
    final primaryConnected = connection == null && _roomSnapshot(room) != null;
    final disconnect = connection != null || primaryConnected;
    final primaryStarting =
        connection == null &&
        widget.settingsStore.settings.networkId == room.id &&
        widget.statusStore.daemonStarting;
    final transitioning =
        primaryStarting ||
        connection?.phase == RoomConnectionPhase.starting ||
        connection?.phase == RoomConnectionPhase.stopping;
    final label = primaryStarting
        ? _s("本机启动")
        : transitioning
        ? _connectionLabel(connection)
        : disconnect
        ? _s("断开本机")
        : widget.settingsStore.settings.networkId == room.id
        ? _s("重新连接本机")
        : _s("连接本机");
    final palette = P2WlanColors.of(context);
    final key = ValueKey(
      '${card ? 'room-card' : 'room-detail'}-connection-${room.id}',
    );
    final onPressed =
        _connectionBusy ||
            transitioning ||
            !disconnect && _authenticationError != null
        ? null
        : () => disconnect ? _disconnectRoom(room) : _connect(room);
    if (card && _isDesktop(context)) {
      final text = Text(
        label,
        textAlign: TextAlign.center,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w500),
      );
      final style = ButtonStyle(
        minimumSize: const WidgetStatePropertyAll(Size(0, 33)),
        padding: const WidgetStatePropertyAll(
          EdgeInsets.symmetric(horizontal: 10),
        ),
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        backgroundColor: WidgetStatePropertyAll(palette.surfaceMuted),
        foregroundColor: WidgetStatePropertyAll(palette.textPrimary),
        side: WidgetStatePropertyAll(
          BorderSide(color: palette.border.withValues(alpha: 0.55)),
        ),
        shape: WidgetStatePropertyAll(
          RoundedRectangleBorder(borderRadius: BorderRadius.circular(9)),
        ),
      );
      return disconnect
          ? OutlinedButton(
              key: key,
              style: style,
              onPressed: onPressed,
              child: text,
            )
          : FilledButton(
              key: key,
              style: style,
              onPressed: onPressed,
              child: text,
            );
    }
    return FilledButton.tonalIcon(
      style: disconnect
          ? FilledButton.styleFrom(
              backgroundColor: palette.surfaceMuted,
              foregroundColor: palette.textPrimary,
              side: BorderSide(color: palette.border),
            )
          : null,
      key: key,
      onPressed: onPressed,
      icon: Icon(disconnect ? Icons.link_off_rounded : Icons.lan_outlined),
      label: Text(label),
    );
  }

  ({String text, bool measured}) _ownerLatency(
    FriendRoom room,
    RoomRoster? roster, {
    bool reportOfflineWithoutConnection = false,
  }) {
    ({String text, bool measured}) status(String reason) =>
        (text: _s(reason), measured: false);
    if (room.isOwner) return status("我是房主");
    final snapshot = _roomSnapshot(room);
    if (snapshot == null && !reportOfflineWithoutConnection) {
      return status("连接后测量");
    }
    if (snapshot != null && _snapshotStale(snapshot)) return status("待更新");
    final ips = room.memberCount != null
        ? room.ownerDeviceIps
        : [
            for (final d in roster?.devices ?? <Map<String, dynamic>>[])
              if (d['user_id'] == room.ownerId && d['online'] == true)
                d['virtual_ip'] as String? ?? '',
          ];
    if (ips.isEmpty && (roster != null || room.memberCount != null)) {
      return status("房主离线");
    }
    if (snapshot == null) return status("连接后测量");
    if (ips.isEmpty) return status("未测得");
    if (roster == null) return status("进入房间后查看");
    final latencies =
        snapshot.peers
            .where(
              (p) =>
                  ips.contains(p.virtualIp) &&
                  (roster.devices.any(
                    (device) =>
                        device['user_id'] == room.ownerId &&
                        roomPeerForDevice(device, [p]) != null,
                  )),
            )
            .map((p) => p.latencyMs)
            .whereType<int>()
            .toList()
          ..sort();
    return latencies.isEmpty
        ? status("未测得")
        : (text: '${latencies.first} ms', measured: true);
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

  Widget _deviceList(RoomRoster roster) {
    final snapshot = _roomSnapshot(roster.room);
    final peers = snapshot != null && !_snapshotStale(snapshot)
        ? snapshot.peers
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
              d['virtual_ip'] == snapshot.virtualIp ||
              _isLocalDevice(roster.room, d),
        )) {
      devices.insert(0, {
        'node_id': snapshot.nodeId,
        'device_name': widget.settingsStore.settings.deviceName,
        'virtual_ip': snapshot.virtualIp,
        'user_id': _api.userId,
        'online': true,
      });
    }
    final devicesByUser = <String, List<Map<String, dynamic>>>{
      for (final member in roster.members)
        member['user_id'] as String? ?? '': [],
    };
    for (final device in devices) {
      (devicesByUser[device['user_id'] as String? ?? ''] ??= []).add(device);
    }
    final users = devicesByUser.keys;
    bool onlyLocalDevices(String user) {
      final owned = devicesByUser[user]!;
      return owned.isNotEmpty &&
          owned.every(
            (device) =>
                _isLocalDevice(roster.room, device) ||
                roomDeviceIsSnapshotLocal(device, snapshot),
          );
    }

    final desktop = _isDesktop(context);
    final prioritizedUsers = !desktop && MediaQuery.sizeOf(context).width < 700
        ? [
            ...users.where((user) => !onlyLocalDevices(user)),
            ...users.where(onlyLocalDevices),
          ]
        : users;
    bool hasDevices(String user) => devicesByUser[user]!.isNotEmpty;
    final orderedUsers = [
      ...prioritizedUsers.where(hasDevices),
      ...prioritizedUsers.where((user) => !hasDevices(user)),
    ];
    final desktopDevices = [
      for (final user in desktop ? users : orderedUsers)
        ...devicesByUser[user]!,
    ];
    final sharedDataLabel = _sharedDeviceDataLabel(snapshot);
    final palette = P2WlanColors.of(context);
    return _roomSection(
      LayoutBuilder(
        builder: (context, constraints) => Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: _isDesktop(context)
                  ? const EdgeInsets.all(AppTokens.space12)
                  : const EdgeInsets.fromLTRB(18, 18, 18, 14),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      _s("设备与连接 · {0}", [devices.length]),
                      style: Theme.of(context).textTheme.titleMedium,
                    ),
                  ),
                  if (sharedDataLabel != null) ...[
                    const SizedBox(width: 12),
                    Flexible(
                      child: Semantics(
                        key: const ValueKey('room-data-status-summary'),
                        label: sharedDataLabel,
                        child: Tooltip(
                          message: sharedDataLabel,
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                Icons.info_outline_rounded,
                                size: 14,
                                color: palette.textSecondary,
                              ),
                              const SizedBox(width: 4),
                              Flexible(
                                child: Text(
                                  sharedDataLabel,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: Theme.of(context).textTheme.bodySmall
                                      ?.copyWith(
                                        color: palette.textSecondary,
                                        fontWeight: FontWeight.w500,
                                      ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ),
            if (constraints.maxWidth >= 748 * _roomColumnScale(context) &&
                MediaQuery.textScalerOf(context).scale(14) < 20)
              Padding(
                padding: const EdgeInsets.fromLTRB(14, 0, 14, 8),
                child: DefaultTextStyle(
                  style: Theme.of(context).textTheme.bodySmall!
                      .copyWith(color: palette.textSecondary),
                  child: Row(
                    children: [
                      Expanded(child: Text(_s("设备"))),
                      const SizedBox(width: 16),
                      SizedBox(
                        width: 156 * _roomColumnScale(context),
                        child: Text(_s("虚拟 IP")),
                      ),
                      SizedBox(
                        width: 140 * _roomColumnScale(context),
                        child: Text(_s("连接")),
                      ),
                      const SizedBox(width: 66),
                    ],
                  ),
                ),
              ),
            if (devices.isEmpty)
              Padding(
                padding: const EdgeInsets.fromLTRB(18, 8, 18, 24),
                child: Text(
                  _s("还没有设备连接。连接房间后，设备 IP 和连接质量会显示在这里。"),
                  style: Theme.of(context).textTheme.bodyMedium
                      ?.copyWith(color: palette.textSecondary),
                ),
              ),
            if (desktop)
              for (final device in desktopDevices)
                _deviceCard(
                  roster.room,
                  device,
                  snapshot,
                  peers,
                  withinList: true,
                )
            else
              for (final user in orderedUsers) ...[
                Container(
                  padding: const EdgeInsets.fromLTRB(18, 16, 18, 8),
                  child: DefaultTextStyle.merge(
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: palette.textSecondary,
                      fontWeight: FontWeight.w600,
                    ),
                    child: MediaQuery.textScalerOf(context).scale(14) < 20
                        ? Text(
                            _s("{0} · {1} · {2} 台设备", [
                              user.isEmpty ? _s("成员信息同步中") : _memberLabel(user),
                              user == roster.room.ownerId ? _s("房主") : _s("成员"),
                              devicesByUser[user]!.length,
                            ]),
                          )
                        : Wrap(
                            spacing: 12,
                            runSpacing: 4,
                            children: [
                              Text(
                                user.isEmpty
                                    ? _s("成员信息同步中")
                                    : _memberLabel(user),
                              ),
                              Text(
                                user == roster.room.ownerId
                                    ? _s("房主")
                                    : _s("成员"),
                              ),
                              Text(
                                _s("{0} 台设备", [devicesByUser[user]!.length]),
                              ),
                            ],
                          ),
                  ),
                ),
                for (final device in devicesByUser[user]!)
                  _deviceCard(
                    roster.room,
                    device,
                    snapshot,
                    peers,
                    withinList: true,
                  ),
              ],
          ],
        ),
      ),
    );
  }

  void _scheduleInitialDeviceOpen() {
    final roomId = widget.initialRoomId;
    final deviceId = widget.initialDeviceId?.trim();
    if (!mounted ||
        roomId == null ||
        deviceId == null ||
        deviceId.isEmpty ||
        _deviceOpenScheduled ||
        _loading ||
        _error != null) {
      return;
    }
    final identity = '$roomId/$deviceId';
    if (_openedInitialDevice == identity) return;
    final roomExists = _rooms.any((room) => room.id == roomId);
    if (roomExists && _selectedId != roomId) return;
    final roster = _rosters[roomId];
    if (roomExists && (roster == null || _rosterErrors.containsKey(roomId))) {
      return;
    }
    Map<String, dynamic>? device;
    var ambiguous = false;
    for (final candidate in roster?.devices ?? <Map<String, dynamic>>[]) {
      if (candidate['id'] == deviceId ||
          roomDeviceNodeId(candidate) == deviceId) {
        if (device != null) {
          ambiguous = true;
          break;
        }
        device = candidate;
      }
    }
    if (device == null && roster != null) {
      final snapshot = _roomSnapshot(roster.room);
      for (final peer in snapshot?.peers ?? <PeerSnapshot>[]) {
        if (peer.nodeId == deviceId) {
          if (device != null) {
            ambiguous = true;
            break;
          }
          device = {
            'node_id': peer.nodeId,
            'device_name': peer.displayName,
            'virtual_ip': peer.virtualIp,
            'online': peer.online,
          };
        }
      }
    }
    _deviceOpenScheduled = true;
    final requestedDevice = device;
    final isCurrent = _sessionGuard();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _deviceOpenScheduled = false;
      if (!isCurrent() ||
          widget.initialRoomId != roomId ||
          widget.initialDeviceId?.trim() != deviceId ||
          (roomExists && _selectedId != roomId)) {
        return;
      }
      _openedInitialDevice = identity;
      widget.onInitialDeviceOpened?.call();
      if (!roomExists || requestedDevice == null || ambiguous) {
        _notify(
          !roomExists
              ? _s('该房间已不可用，请刷新房间列表。')
              : ambiguous
              ? _s('设备信息存在冲突，请刷新后重试。')
              : _s('该设备已不在此房间，请查看最新设备列表。'),
        );
        // Failed resolution ends the same navigation intent as closing a
        // detail route. Otherwise a later manual detail inherits its return.
        widget.onDeviceDetailsClosed?.call();
      } else {
        unawaited(_showRoomDeviceDetails(roster!.room, requestedDevice));
      }
    });
  }

  Future<void> _showRoomDeviceDetails(
    FriendRoom room,
    Map<String, dynamic> device,
  ) async {
    final capabilities = widget.capabilities ?? PlatformCapabilities.current();
    final mobile =
        !capabilities.canUseSystemTray ||
        MediaQuery.sizeOf(context).width < 600;
    Widget details(BuildContext dialogContext) => AnimatedBuilder(
      animation: Listenable.merge([_roomViewRevision, widget.settingsStore]),
      builder: (context, _) {
        final trafficScope = _roomTrafficScope(room);
        final snapshot = _sameSession ? _roomSnapshot(room) : null;
        final peers = snapshot != null && !_snapshotStale(snapshot)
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
        final local =
            _isLocalDevice(room, current) ||
            roomDeviceIsSnapshotLocal(current, snapshot) ||
            roomDeviceIsSnapshotLocal(current, trafficScope?.snapshot);
        final available = _sameSession && _rooms.any((r) => r.id == room.id);
        final user = current['user_id'] as String? ?? '';
        final localRate = local ? _roomTransferRate(trafficScope) : null;
        final peerRate =
            trafficScope?.isPrimary == true &&
                trafficScope?.isRunning == true &&
                identical(trafficScope?.snapshot, snapshot) &&
                peer != null
            ? widget.statusStore.peerDirectionalTransferRates[peer.nodeId]
            : null;
        return DeviceDetailsDialog(
          fullScreen: mobile,
          strings: AppStrings.fromCode(
            widget.settingsStore.settings.languageCode,
          ),
          peer: peer,
          networkId: room.id,
          current: available && trafficScope?.isRunning == true,
          trafficCounters: available && local && trafficScope?.snapshot != null
              ? TrafficCounters.fromSnapshot(trafficScope!.snapshot!)
              : null,
          serviceUptimeMs: local
              ? trafficScope?.snapshot?.reportedUptimeMs
              : null,
          transferBytesPerSecond: local
              ? (localRate == null
                    ? null
                    : localRate.uploadBytesPerSecond +
                          localRate.downloadBytesPerSecond)
              : (peerRate == null
                    ? null
                    : peerRate.uploadBytesPerSecond +
                          peerRate.downloadBytesPerSecond),
          contextHeader: Align(
            alignment: Alignment.centerLeft,
            child: Text(
              _s("{0} · {1} · {2}\n房间数据：{3}\n链路与收包状态不代表系统 ping 一定可达。", [
                room.name,
                user == room.ownerId ? _s("房主") : _s("成员"),
                _memberLabel(user),
                _deviceDataLabel(current, snapshot),
              ]),
            ),
          ),
          content: !available
              ? Text(_s("房间或登录状态已变化，请关闭详情后重试。"))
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
                      interactive: false,
                    ),
                    const SizedBox(height: 8),
                    Text(
                      local
                          ? _s("本机在此房间的连接信息")
                          : _s("当前没有可用的实时链路信息。设备连接后可查看链路与实测延迟。"),
                    ),
                    const SizedBox(height: 12),
                    SelectableText(_s("房间网段：{0}", [room.cidr])),
                    if ((current['platform'] as String? ?? '').isNotEmpty)
                      Text(_s("系统：{0}", [current['platform']])),
                    if ((current['app_version'] as String? ?? '').isNotEmpty)
                      Text(_s("版本：{0}", [current['app_version']])),
                  ],
                ),
          onCopy: (value, _) async {
            await _copyText(value, success: _s("已复制"));
          },
        );
      },
    );
    if (mobile) {
      await Navigator.of(context, rootNavigator: true).push(
        MaterialPageRoute<void>(
          settings: RouteSettings(
            name: '/rooms/${room.id}/devices/${roomDeviceNodeId(device)}',
          ),
          builder: details,
        ),
      );
    } else {
      await showDialog<void>(
        context: context,
        animationStyle: AppMotion.dialogStyleOf(context),
        builder: details,
      );
    }
    if (mounted) widget.onDeviceDetailsClosed?.call();
  }

  Widget _deviceCard(
    FriendRoom room,
    Map<String, dynamic> device,
    DiagnosticsSnapshot? snapshot,
    List<PeerSnapshot> peers, {
    bool interactive = true,
    bool withinList = false,
  }) {
    final ip = device['virtual_ip'] as String? ?? '';
    final local =
        _isLocalDevice(room, device) ||
        roomDeviceIsSnapshotLocal(device, snapshot);
    final peer = roomPeerForDevice(device, peers);
    final mappingMismatch =
        snapshot != null &&
        !_snapshotStale(snapshot) &&
        roomDeviceMappingMismatch(device, peers);
    final access = _accessFor(room, device);
    final state = access?['state'] as String? ?? 'allowed';
    final online = state == 'allowed' && _deviceOnline(device, snapshot, peers);
    final staleSnapshot = snapshot != null && _snapshotStale(snapshot);
    final latency = peer?.latencyMs;
    final colors = Theme.of(context).colorScheme;
    final green = P2WlanColors.of(context).successText;
    final statusColor = colors.onSurfaceVariant;
    final userId = device['user_id'] as String? ?? '';
    final owner = userId.isNotEmpty && userId == room.ownerId;
    final username = userId.isEmpty ? _s("成员信息同步中") : _memberLabel(userId);
    final identity = '${owner ? _s("房主") : _s("成员")} · $username';
    final latencyLabel = local
        ? _s("无需测量")
        : !online
        ? '—'
        : snapshot == null
        ? _s("连接后测量")
        : _snapshotStale(snapshot)
        ? _s("待更新")
        : latency == null
        ? _s("未测得")
        : '$latency ms';
    final canAssignIp =
        room.isOwner &&
        device['id'] is String &&
        (device['id'] as String).isNotEmpty;
    final wakeStrings = WakeStrings.fromCode(
      widget.settingsStore.settings.languageCode,
    );
    final deviceId = device['id'];
    final openWake =
        state == 'allowed' &&
            deviceId is String &&
            deviceId.isNotEmpty &&
            widget.settingsStore.settings.hasAuthenticatedConnection
        ? () => showWakeDialog(
            context,
            settingsStore: widget.settingsStore,
            strings: wakeStrings,
            target: WakeTarget.device(
              deviceId,
              device['device_name'] as String? ?? '',
            ),
          )
        : null;
    final management =
        ((room.isOwner ||
                userId == _api.userId &&
                    state != 'pending' &&
                    (state != 'blocked' ||
                        access?['blocked_by'] == _api.userId)) &&
            (access != null || room.isOwner && device['id'] is String))
        ? PopupMenuButton<String>(
            popUpAnimationStyle: AppMotion.menuStyleOf(context),
            tooltip: _s("管理设备"),
            enabled: !_serverActionsBusy,
            onSelected: (action) => action == 'wake'
                ? openWake?.call()
                : action == 'ip'
                ? _changeIp(room, device)
                : action == 'delete'
                ? _deleteDevice(room, device)
                : _controlDevice(room, device, access!, action),
            itemBuilder: (_) => [
              if (openWake != null)
                PopupMenuItem(value: 'wake', child: Text(wakeStrings.title)),
              if (canAssignIp)
                PopupMenuItem(value: 'ip', child: Text(_s("分配 IP"))),
              if (access != null) ...[
                if (state == 'allowed')
                  PopupMenuItem(value: 'disconnect', child: Text(_s("断开此设备"))),
                if (state != 'blocked' &&
                    (state != 'pending' || room.isOwner)) ...[
                  if (canAssignIp || state == 'allowed')
                    const PopupMenuDivider(),
                  PopupMenuItem(
                    value: 'block',
                    child: Text(
                      _s("禁止此设备连接此房间"),
                      style: TextStyle(
                        color: P2WlanColors.of(context).dangerText,
                      ),
                    ),
                  ),
                ],
                if (state == 'blocked' &&
                    (room.isOwner || access['blocked_by'] == _api.userId))
                  PopupMenuItem(value: 'unblock', child: Text(_s("解除设备限制"))),
              ] else if (room.isOwner) ...[
                const PopupMenuDivider(),
                PopupMenuItem(
                  value: 'delete',
                  child: Text(
                    _s("删除设备"),
                    style: TextStyle(
                      color: P2WlanColors.of(context).dangerText,
                    ),
                  ),
                ),
              ],
            ],
          )
        : openWake == null
        ? null
        : IconButton(
            key: ValueKey('room-wake-$deviceId'),
            tooltip: wakeStrings.title,
            icon: const Icon(Icons.power_settings_new_rounded, size: 18),
            onPressed: openWake,
          );
    final approval = access != null && state == 'pending' && room.isOwner
        ? TextButton.icon(
            key: ValueKey(
              'room-approve-${room.id}-${roomDeviceNodeId(device)}',
            ),
            onPressed: _serverActionsBusy
                ? null
                : () => _controlDevice(room, device, access, 'approve'),
            icon: const Icon(Icons.check_rounded, size: 17),
            label: Text(_s("批准此设备")),
          )
        : null;
    final staleRoster = _rosterErrors.containsKey(room.id);
    final desktop = _isDesktop(context);
    final status = StatusBadge(
      compact: desktop,
      label: state == 'blocked'
          ? _s("已禁止")
          : state == 'pending'
          ? _s("待审批")
          : state == 'paused'
          ? _s("已断开")
          : staleRoster && peer == null && !local
          ? _s("状态待更新")
          : online
          ? _s("在线")
          : _s("离线"),
      tone: state == 'blocked'
          ? StatusTone.bad
          : state == 'pending' || staleRoster && peer == null && !local
          ? StatusTone.warn
          : online
          ? StatusTone.good
          : StatusTone.neutral,
    );
    final ipWidget = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Flexible(
          child: SelectableText(
            ip.isEmpty ? _s("待分配") : ip,
            style: const TextStyle(
              fontFeatures: AppTokens.tabularFontFeatures,
              fontWeight: FontWeight.w500,
            ),
          ),
        ),
        if (ip.isNotEmpty)
          IconButton(
            tooltip: _s("复制 IP"),
            iconSize: 16,
            style: _desktopLayout(context)
                ? IconButton.styleFrom(
                    minimumSize: const Size.square(
                      AppTokens.desktopControlHeight,
                    ),
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  )
                : null,
            icon: const Icon(Icons.copy_rounded),
            onPressed: () async {
              await _copyText(ip, success: _s("IP 已复制"));
            },
          ),
      ],
    );
    final latencyWidget = Text(
      latencyLabel,
      style: TextStyle(
        fontFeatures: AppTokens.tabularFontFeatures,
        fontWeight: FontWeight.w500,
        color: latency == null
            ? colors.onSurfaceVariant
            : latency < 80
            ? green
            : latency < 150
            ? colors.onSurface
            : colors.error,
      ),
    );
    final roomDevicePathKey = ValueKey(
      'room-device-path-${device['id'] ?? device['public_key'] ?? ip}',
    );
    final PeerPathIndicator? peerPathWidget =
        !local && online && snapshot != null
        ? mappingMismatch
              ? PeerPathIndicator(
                  key: roomDevicePathKey,
                  kind: PeerPathKind.stale,
                  label: _s("地址待同步"),
                  compact: true,
                )
              : staleSnapshot
              ? PeerPathIndicator(
                  key: roomDevicePathKey,
                  kind: PeerPathKind.stale,
                  compact: true,
                )
              : peer != null
              ? PeerPathIndicator.fromPeer(
                  key: roomDevicePathKey,
                  peer: peer,
                  current: true,
                  compact: true,
                )
              : null
        : null;
    final pathLabel = staleRoster && peer == null && !local
        ? _s("成员信息待更新")
        : local
        ? _s("本机")
        : !online
        ? _s("未连接")
        : snapshot == null
        ? _s("本机未连接")
        : staleSnapshot
        ? _s("状态待更新")
        : mappingMismatch
        ? _s("地址待同步")
        : peer == null
        ? (online ? _s("等待发现") : _s("离线"))
        : _s("等待发现");
    final pathWidget =
        peerPathWidget ??
        Text(
          pathLabel,
          style: desktop
              ? TextStyle(color: P2WlanColors.of(context).textSecondary)
              : null,
        );
    final dataLabel = _deviceDataLabel(device, snapshot);
    final sharedDataLabel = _sharedDeviceDataLabel(snapshot);
    final dataWidget = Text(dataLabel);
    final rowSemantics = [
      _s("查看设备 {0}", [device['device_name'] ?? _s("设备")]),
      if (local) _s("本机") else identity,
      dataLabel,
    ].join(' · ');
    final content = _RoomActionSurface(
      key: ValueKey(
        'room-device-${device['id'] ?? device['public_key'] ?? ip}',
      ),
      label: interactive ? rowSemantics : null,
      onTap: interactive ? () => _showRoomDeviceDetails(room, device) : null,
      child: Padding(
        padding: EdgeInsets.symmetric(
          horizontal: 14,
          vertical: _desktopLayout(context) ? 8 : 10,
        ),
        child: LayoutBuilder(
          builder: (context, constraints) {
            final largeText = MediaQuery.textScalerOf(context).scale(14) >= 20;
            final columnScale = _roomColumnScale(context);
            final wide =
                constraints.maxWidth >= 720 * columnScale && !largeText;
            final name = Text(
              device['device_name'] ?? _s("设备"),
              style: Theme.of(context).textTheme.titleSmall
                  ?.copyWith(fontWeight: FontWeight.w600),
            );
            final header = Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                if (!largeText) ...[
                  Icon(Icons.computer_rounded, color: statusColor, size: 22),
                  const SizedBox(width: 10),
                ],
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Wrap(
                        spacing: 8,
                        runSpacing: 4,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [name, status],
                      ),
                      if (!withinList) ...[
                        const SizedBox(height: 4),
                        Text(
                          identity,
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                      ],
                      if (approval != null)
                        Align(alignment: Alignment.centerLeft, child: approval),
                    ],
                  ),
                ),
                if (!wide && management != null) management,
                if (!wide && interactive)
                  const Icon(Icons.chevron_right_rounded, size: 18),
              ],
            );
            final quality = local
                ? pathWidget
                : Wrap(
                    spacing: 12,
                    runSpacing: 4,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      pathWidget,
                      Tooltip(
                        message: _s("端到端实测延迟"),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              _s("延迟"),
                              style: Theme.of(context).textTheme.bodySmall
                                  ?.copyWith(
                                    color: P2WlanColors.of(context)
                                        .textSecondary,
                                  ),
                            ),
                            const SizedBox(width: 6),
                            Flexible(child: latencyWidget),
                          ],
                        ),
                      ),
                    ],
                  );
            final dataHint =
                dataLabel == pathLabel || dataLabel == sharedDataLabel
                ? null
                : Padding(
                    padding: const EdgeInsets.only(top: 6),
                    child: DefaultTextStyle.merge(
                      style: TextStyle(
                        fontSize: 12,
                        height: 1.4,
                        color: P2WlanColors.of(context).textSecondary,
                      ),
                      child: dataWidget,
                    ),
                  );
            if (wide) {
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      Expanded(child: header),
                      const SizedBox(width: 16),
                      SizedBox(width: 156 * columnScale, child: ipWidget),
                      SizedBox(width: 140 * columnScale, child: quality),
                      SizedBox(width: 48, child: management),
                      if (interactive)
                        const Icon(Icons.chevron_right_rounded, size: 18),
                    ],
                  ),
                  if (dataHint != null)
                    Padding(
                      padding: EdgeInsets.only(left: largeText ? 0 : 32),
                      child: dataHint,
                    ),
                ],
              );
            }
            final connectionLine = constraints.maxWidth >= 480 && !largeText
                ? Row(
                    children: [
                      Flexible(child: ipWidget),
                      const SizedBox(width: 16),
                      Expanded(child: quality),
                    ],
                  )
                : Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Semantics(label: _s("虚拟 IP"), child: ipWidget),
                      quality,
                    ],
                  );
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [header, connectionLine, ?dataHint],
            );
          },
        ),
      ),
    );
    return withinList
        ? DecoratedBox(
            decoration: BoxDecoration(
              border: Border(
                top: BorderSide(color: P2WlanColors.of(context).divider),
              ),
            ),
            child: content,
          )
        : _surfaceCard(child: content);
  }

  Widget _roomMetric(String label, String value, {bool animate = false}) {
    final theme = Theme.of(context).textTheme;
    final reading = Text(
      value,
      style: theme.bodyMedium?.copyWith(
        fontWeight: FontWeight.w600,
        fontFeatures: AppTokens.tabularFontFeatures,
      ),
    );
    return Wrap(
      spacing: 8,
      runSpacing: 4,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        Text(label, style: theme.bodySmall),
        if (animate) LiveReading(identity: value, child: reading) else reading,
      ],
    );
  }

  Widget _autoConnectToggle(FriendRoom room) => SwitchListTile.adaptive(
    title: Text(_s("启动时自动连接此房间")),
    subtitle: Text(_s("仅对本机生效；手动或远程断开后，需重新手动连接")),
    value: _autoConnect[room.id] ?? false,
    onChanged: _busy
        ? null
        : (value) => _run((isCurrent) async {
            await _parallel.setAutoConnect(room, value);
            if (isCurrent()) _autoConnect[room.id] = value;
          }, requiresAuthentication: false),
  );

  Widget _managementList(List<Widget> rows) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      for (var i = 0; i < rows.length; i++) ...[
        if (i > 0) const Divider(height: 1),
        rows[i],
      ],
    ],
  );

  Widget _managementRow({
    required Widget title,
    Widget? subtitle,
    Widget? action,
    bool actionBesideSubtitle = false,
  }) => Padding(
    padding: EdgeInsets.symmetric(
      horizontal: AppTokens.space16,
      vertical: _isDesktop(context) ? AppTokens.space8 : AppTokens.space14,
    ),
    child: LayoutBuilder(
      builder: (context, constraints) {
        final heading = DefaultTextStyle.merge(
          style: Theme.of(context).textTheme.bodyLarge,
          child: title,
        );
        final description = subtitle == null
            ? null
            : DefaultTextStyle.merge(
                style: Theme.of(context).textTheme.bodySmall,
                child: subtitle,
              );
        final information = Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            heading,
            if (description != null) ...[
              const SizedBox(height: 4),
              description,
            ],
          ],
        );
        if (action == null) return information;
        if (constraints.maxWidth < 360 ||
            MediaQuery.textScalerOf(context).scale(14) >= 20) {
          if (actionBesideSubtitle && description != null) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                heading,
                const SizedBox(height: 4),
                Row(
                  children: [
                    Expanded(child: description),
                    action,
                  ],
                ),
              ],
            );
          }
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              information,
              const SizedBox(height: 8),
              Align(alignment: Alignment.centerRight, child: action),
            ],
          );
        }
        return Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            Expanded(child: information),
            const SizedBox(width: 16),
            action,
          ],
        );
      },
    ),
  );

  NetworkScopeSnapshot? _roomTrafficScope(FriendRoom room) => !_sameSession
      ? null
      : NetworkOverview.read(widget.statusStore).scopes
            .where(
              (scope) =>
                  scope.roomId == room.id &&
                  scope.snapshot?.networkId == room.id,
            )
            .firstOrNull;

  PeerTransferRate? _roomTransferRate(NetworkScopeSnapshot? scope) {
    if (scope == null ||
        !scope.isPrimary ||
        !scope.isRunning ||
        scope.ownerRevision != widget.statusStore.sessionRevision ||
        !identical(scope.snapshot, widget.statusStore.snapshot)) {
      return null;
    }
    final peers = scope.peers.where((item) => item.online).toList();
    final rates = widget.statusStore.peerDirectionalTransferRates;
    if (peers.isEmpty || peers.any((item) => rates[item.peer.nodeId] == null)) {
      return null;
    }
    return PeerTransferRate(
      uploadBytesPerSecond: peers.fold(
        0,
        (sum, item) => sum + rates[item.peer.nodeId]!.uploadBytesPerSecond,
      ),
      downloadBytesPerSecond: peers.fold(
        0,
        (sum, item) => sum + rates[item.peer.nodeId]!.downloadBytesPerSecond,
      ),
    );
  }

  Widget _roomTrafficCard(FriendRoom room) {
    final scope = _roomTrafficScope(room);
    final snapshot = scope?.snapshot;
    final history = TrafficHistoryScope.maybeOf(context);
    if (snapshot == null) {
      // There is no current session to measure. Keep this room's saved
      // history (and any recovery action) independent of live counters.
      if (history == null ||
          history.store.error == null &&
              history.store.summary(
                    settings: history.settings,
                    networkId: room.id,
                  ) ==
                  null) {
        return const SizedBox.shrink();
      }
      return _roomSection(
        Padding(
          padding: const EdgeInsets.all(AppTokens.space12),
          child: TrafficHistorySection(networkId: room.id),
        ),
      );
    }
    final counters = TrafficCounters.fromSnapshot(snapshot);
    final rate = _roomTransferRate(scope);
    return _roomSection(
      Padding(
        key: ValueKey('room-traffic-${room.id}'),
        padding: EdgeInsets.all(_isDesktop(context) ? AppTokens.space12 : 18),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Wrap(
              spacing: 10,
              runSpacing: 6,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text(
                  _s("本机在此房间的流量"),
                  style: Theme.of(context).textTheme.titleMedium,
                ),
                if (scope?.isRunning != true)
                  StatusBadge(label: _s("上次数据"), tone: StatusTone.warn),
              ],
            ),
            const SizedBox(height: 6),
            Text(_s("当前记录"), style: Theme.of(context).textTheme.bodySmall),
            const SizedBox(height: 12),
            TrafficTotals(
              counters: counters,
              keyPrefix: 'room-traffic-${room.id}',
            ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 24,
              runSpacing: 8,
              children: [
                _roomMetric(
                  _s("服务运行时长"),
                  formatElapsedTime(
                    snapshot.reportedUptimeMs,
                    strings: AppStrings.fromCode(
                      widget.settingsStore.settings.languageCode,
                    ),
                  ),
                ),
                _roomMetric(
                  _s("当前上传速率"),
                  formatTransferRate(rate?.uploadBytesPerSecond),
                  animate: rate != null,
                ),
                _roomMetric(
                  _s("当前下载速率"),
                  formatTransferRate(rate?.downloadBytesPerSecond),
                  animate: rate != null,
                ),
                _roomMetric(
                  _s("当前合计速率"),
                  formatTransferRate(
                    rate == null
                        ? null
                        : rate.uploadBytesPerSecond +
                              rate.downloadBytesPerSecond,
                  ),
                  animate: rate != null,
                ),
              ],
            ),
            const SizedBox(height: 10),
            Text(
              _s("本机与当前设备记录的业务流量；服务重启或记录移除后重新累计。"),
              style: Theme.of(context).textTheme.bodySmall,
            ),
            if (history != null) ...[
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 18),
                child: Divider(
                  height: 1,
                  color: P2WlanColors.of(context).divider,
                ),
              ),
              TrafficHistorySection(networkId: room.id),
            ],
          ],
        ),
      ),
    );
  }

  Widget _roomConnectionOptions(FriendRoom room) => AppDisclosureSurface(
    tile: ExpansionTile(
      key: ValueKey('room-connection-options-${room.id}'),
      expansionAnimationStyle: AppMotion.expansionStyleOf(context),
      tilePadding: const EdgeInsets.symmetric(horizontal: 0, vertical: 4),
      title: Text(_s("连接与自动连接")),
      children: [
        ListTile(
          title: Text(_s("房间网段")),
          subtitle: SelectionArea(child: Text(room.cidr)),
        ),
        if (_roomSnapshot(room) case final snapshot?)
          ListTile(
            title: Text(_s("连接概况")),
            subtitle: Text(
              _snapshotStale(snapshot)
                  ? _s("链路信息待更新")
                  : _strings.connectivityDetails(
                      RoomConnectivitySummary.fromSnapshot(snapshot),
                    ),
            ),
          ),
        ListTile(
          title: Text(
            _parallel.supported
                ? _s("本机已连接 {0}/{1} 个房间；各房间独立运行。", [
                    _parallel.activeConnections,
                    _parallel.maxConnections,
                  ])
                : _s("此平台使用单活动网络，连接本房间将断开当前网络。"),
          ),
        ),
        if (_parallel.supported && _canConnect) _autoConnectToggle(room),
      ],
    ),
  );

  Widget _manualWakeTargetsButton(FriendRoom room) {
    final strings = WakeStrings.fromCode(
      widget.settingsStore.settings.languageCode,
    );
    return Align(
      alignment: Alignment.centerLeft,
      child: TextButton.icon(
        key: const ValueKey('room-manual-wake-targets'),
        onPressed: () => showWakeCatalog(
          context,
          settingsStore: widget.settingsStore,
          strings: strings,
          networkId: room.id,
        ),
        icon: const Icon(Icons.power_settings_new_rounded, size: 18),
        label: Text(strings.manualTargets),
      ),
    );
  }

  Widget _roomWorkspace(RoomRoster roster, Widget management) => LayoutBuilder(
    builder: (context, constraints) {
      final sidebar = Column(
        key: ValueKey('room-workspace-side-${roster.room.id}'),
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _roomTrafficCard(roster.room),
          const SizedBox(height: 12),
          _roomConnectionOptions(roster.room),
          if (roster.room.isOwner &&
              widget.settingsStore.settings.hasAuthenticatedConnection)
            _manualWakeTargetsButton(roster.room),
        ],
      );
      final devices = KeyedSubtree(
        key: ValueKey('room-workspace-main-${roster.room.id}'),
        child: _deviceList(roster),
      );
      final wide =
          constraints.maxWidth >= (_isDesktop(context) ? 1000 : 1120) &&
          MediaQuery.textScalerOf(context).scale(14) < 20;
      return _RoomWorkspaceLayout(
        key: ValueKey('room-workspace-${roster.room.id}'),
        wide: wide,
        devices: devices,
        sidebar: sidebar,
        management: management,
      );
    },
  );

  List<Object> _desktopOverviewItems() {
    final connected = _rooms
        .where(
          (room) =>
              _parallel.session(room.id) != null || _roomSnapshot(room) != null,
        )
        .toList();
    final joined = _rooms.where((room) => !connected.contains(room)).toList();
    return [
      if (connected.isNotEmpty) ...[
        _s("本机已连接 {0} 个房间", [connected.length]),
        ...connected,
      ],
      if (joined.isNotEmpty) ...[
        _s("已加入 {0} 个房间", [joined.length]),
        ...joined,
      ],
    ];
  }

  Widget _desktopOverviewActions() {
    final owned = _rooms.where((room) => room.isOwner).firstOrNull;
    final colors = P2WlanColors.of(context);
    VoidCallback? join() => _serverActionsBusy
        ? null
        : () {
            _join();
          };
    VoidCallback? create() => _serverActionsBusy || _loading || owned != null
        ? null
        : () {
            _create();
          };
    final joinButton = OutlinedButton.icon(
      onPressed: join(),
      icon: const Icon(Icons.login_rounded, size: 17),
      label: Text(_s("加入房间")),
      style: OutlinedButton.styleFrom(
        minimumSize: const Size(0, 33),
        padding: const EdgeInsets.symmetric(horizontal: 14),
        backgroundColor: colors.surfaceMuted,
        foregroundColor: colors.textPrimary,
        side: BorderSide(color: colors.border.withValues(alpha: 0.55)),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(9)),
      ),
    );
    final createButton = FilledButton.icon(
      onPressed: create(),
      icon: const Icon(Icons.add_rounded, size: 17),
      label: Text(_s("创建房间")),
      style: FilledButton.styleFrom(
        minimumSize: const Size(0, 33),
        padding: const EdgeInsets.symmetric(horizontal: 14),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(9)),
      ),
    );
    return Wrap(
      crossAxisAlignment: WrapCrossAlignment.center,
      spacing: 8,
      runSpacing: 6,
      children: [
        if (owned != null)
          TextButton(
            onPressed: _busy ? null : () => _selectRoom(owned.id),
            style: TextButton.styleFrom(
              visualDensity: VisualDensity.compact,
              padding: const EdgeInsets.symmetric(horizontal: 10),
            ),
            child: Text(_s("管理我的房间")),
          ),
        joinButton,
        createButton,
      ],
    );
  }

  Widget _desktopSectionHeading(String label) {
    final primary = Theme.of(context).colorScheme.primary;
    return Padding(
      padding: const EdgeInsets.only(top: 16, bottom: 4),
      child: Semantics(
        header: true,
        child: Text(
          label,
          style: TextStyle(
            fontSize: 13,
            fontWeight: FontWeight.w600,
            color: primary,
          ),
        ),
      ),
    );
  }

  Widget _desktopOverviewHeading(String label, {required bool first}) {
    final primary = Theme.of(context).colorScheme.primary;
    final heading = Semantics(
      header: true,
      child: Text(
        label,
        style: TextStyle(
          fontSize: 13,
          fontWeight: FontWeight.w600,
          color: primary,
        ),
      ),
    );
    if (!first) return _desktopSectionHeading(label);
    return Padding(
      padding: const EdgeInsets.only(top: 0, bottom: 4),
      child: LayoutBuilder(
        builder: (context, constraints) {
          if (constraints.maxWidth < 600) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                heading,
                if (widget.showOverviewActions) ...[
                  const SizedBox(height: 6),
                  _desktopOverviewActions(),
                ],
              ],
            );
          }
          return Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              heading,
              if (widget.showOverviewActions) ...[
                const SizedBox(width: 12),
                Expanded(
                  child: Align(
                    alignment: AlignmentDirectional.centerEnd,
                    child: _desktopOverviewActions(),
                  ),
                ),
              ],
            ],
          );
        },
      ),
    );
  }

  Widget _desktopRoomStats(RoomRoster roster) {
    final room = roster.room;
    final onlineDevices = roster.devices
        .where((device) => device['online'] == true)
        .length;
    final ip = _roomSnapshot(room)?.virtualIp ?? '—';
    final colors = P2WlanColors.of(context);
    Widget stat(String label, String value, String suffix, Key key) => Expanded(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            style: TextStyle(fontSize: 12, color: colors.textSecondary),
          ),
          const SizedBox(height: 4),
          Row(
            key: key,
            crossAxisAlignment: CrossAxisAlignment.baseline,
            textBaseline: TextBaseline.alphabetic,
            children: [
              Text(
                value,
                style: TextStyle(
                  fontSize: 20,
                  fontWeight: FontWeight.w600,
                  color: colors.textPrimary,
                  fontFeatures: AppTokens.tabularFontFeatures,
                ),
              ),
              if (suffix.isNotEmpty) ...[
                const SizedBox(width: 4),
                Text(
                  suffix,
                  style: TextStyle(fontSize: 12, color: colors.textSecondary),
                ),
              ],
            ],
          ),
        ],
      ),
    );
    return Padding(
      padding: const EdgeInsets.only(top: 0, bottom: 10),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          stat(
            _s("成员"),
            '${roster.members.length}',
            _s("人"),
            const Key('room-stat-members'),
          ),
          stat(
            _s("在线设备"),
            '$onlineDevices',
            _s("台"),
            const Key('room-stat-online-devices'),
          ),
          Expanded(
            flex: 2,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  _s("本机房间 IP"),
                  style: TextStyle(fontSize: 12, color: colors.textSecondary),
                ),
                const SizedBox(height: 4),
                Text(
                  ip,
                  key: const Key('room-stat-ip'),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 20,
                    fontWeight: FontWeight.w600,
                    color: colors.textPrimary,
                    fontFeatures: AppTokens.tabularFontFeatures,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _desktopRoomTabBar(FriendRoom room) {
    final colors = P2WlanColors.of(context);
    final primary = Theme.of(context).colorScheme.primary;
    final labels = [
      ('devices', _s("设备")),
      ('members', _s("成员")),
      ('manage', _s("管理")),
    ];
    return Row(
      children: [
        for (var i = 0; i < labels.length; i++)
          Padding(
            padding: const EdgeInsets.only(right: 6),
            child: _RoomActionSurface(
              key: ValueKey('room-tab-${labels[i].$1}'),
              selected: _roomDetailTab == i,
              onTap: () => setState(() => _roomDetailTab = i),
              child: SizedBox(
                height: 33,
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: Center(
                    child: Text(
                      labels[i].$2,
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: _roomDetailTab == i
                            ? FontWeight.w600
                            : FontWeight.w500,
                        color: _roomDetailTab == i
                            ? primary
                            : colors.textSecondary,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }

  Widget _desktopMembersTab(RoomRoster roster, FriendRoom room) {
    final colors = P2WlanColors.of(context);
    return Padding(
      key: ValueKey('room-members-${room.id}'),
      padding: const EdgeInsets.only(top: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final member in roster.members)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 7),
              child: Row(
                children: [
                  Container(
                    width: 32,
                    height: 32,
                    decoration: BoxDecoration(
                      color: colors.surfaceMuted,
                      shape: BoxShape.circle,
                    ),
                    alignment: Alignment.center,
                    child: DesktopIcon(
                      'users',
                      size: 16,
                      color: colors.textSecondary,
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          _memberLabel(member['user_id'] as String? ?? ''),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w500,
                            color: colors.textPrimary,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          member['role'] == 'owner' ? _s("房主") : _s("成员"),
                          style: TextStyle(
                            fontSize: 12.5,
                            color: colors.textSecondary,
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (room.isOwner && member['role'] != 'owner')
                    PopupMenuButton<bool>(
                      key: ValueKey('room-member-menu-${member['user_id']}'),
                      popUpAnimationStyle: AppMotion.menuStyleOf(context),
                      tooltip: _s("管理成员 {0}", [
                        _memberLabel(member['user_id'] as String? ?? ''),
                      ]),
                      enabled: !_serverActionsBusy,
                      onSelected: (ban) =>
                          _removeMember(room, member['user_id'] as String, ban),
                      icon: Icon(
                        Icons.more_horiz_rounded,
                        size: 20,
                        color: colors.textMuted,
                      ),
                      itemBuilder: (_) => [
                        PopupMenuItem(value: false, child: Text(_s("移除成员"))),
                        PopupMenuItem(value: true, child: Text(_s("封禁成员"))),
                      ],
                    ),
                ],
              ),
            ),
          if (!room.isOwner) ...[
            const SizedBox(height: 12),
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                key: ValueKey('room-leave-${room.id}'),
                style: TextButton.styleFrom(foregroundColor: colors.dangerText),
                onPressed: _serverActionsBusy ? null : () => _leave(room),
                icon: const Icon(Icons.logout_rounded, size: 17),
                label: Text(_s("退出房间")),
              ),
            ),
          ],
          if (roster.members.any((member) => !member.containsKey('username')))
            Padding(
              padding: const EdgeInsets.only(top: 10),
              child: Text(
                _s("当前控制服务器尚未提供用户名，更新服务器后可同步显示。"),
                style: TextStyle(fontSize: 12, color: colors.textSecondary),
              ),
            ),
        ],
      ),
    );
  }

  Widget _desktopSettingSwitch({
    required String title,
    required String description,
    required bool value,
    required ValueChanged<bool>? onChanged,
  }) {
    final colors = P2WlanColors.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 7),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w500,
                    color: colors.textPrimary,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  description,
                  style: TextStyle(
                    fontSize: 12.5,
                    height: 1.35,
                    color: colors.textSecondary,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 16),
          Switch(value: value, onChanged: onChanged),
        ],
      ),
    );
  }

  Widget _desktopManageTab(RoomRoster roster, FriendRoom room) {
    final colors = P2WlanColors.of(context);
    final expansionMotion = AppMotion.expansionStyleOf(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (room.isOwner) ...[
          const SizedBox(height: 6),
          AppDisclosureSurface(
            tile: ExpansionTile(
              key: ValueKey('room-members-${room.id}'),
              shape: const Border(),
              collapsedShape: const Border(),
              dense: true,
              tilePadding: EdgeInsets.zero,
              expansionAnimationStyle: expansionMotion,
              title: Text(
                '${_s("成员管理")} · ${roster.members.length}',
                style: const TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w500,
                ),
              ),
              children: [
                _managementList([
                  for (final member in roster.members)
                    _managementRow(
                      title: Text(
                        _memberLabel(member['user_id'] as String? ?? ''),
                      ),
                      subtitle: Text(
                        member['role'] == 'owner' ? _s("房主") : _s("成员"),
                      ),
                      actionBesideSubtitle: true,
                      action: member['role'] != 'owner'
                          ? PopupMenuButton<bool>(
                              popUpAnimationStyle: AppMotion.menuStyleOf(
                                context,
                              ),
                              tooltip: _s("管理成员 {0}", [
                                _memberLabel(
                                  member['user_id'] as String? ?? '',
                                ),
                              ]),
                              enabled: !_serverActionsBusy,
                              onSelected: (ban) => _removeMember(
                                room,
                                member['user_id'] as String,
                                ban,
                              ),
                              itemBuilder: (_) => [
                                PopupMenuItem(
                                  value: false,
                                  child: Text(_s("移除成员")),
                                ),
                                PopupMenuItem(
                                  value: true,
                                  child: Text(_s("封禁成员")),
                                ),
                              ],
                            )
                          : null,
                    ),
                ]),
              ],
            ),
          ),
          const SizedBox(height: 8),
          Text(
            _s("房间设置"),
            style: TextStyle(
              fontSize: 17,
              fontWeight: FontWeight.w600,
              color: colors.textPrimary,
            ),
          ),
          const SizedBox(height: 8),
          Column(
            key: ValueKey('room-settings-${room.id}'),
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (room.deviceControls)
                _desktopSettingSwitch(
                  title: _s("新设备需要房主审批"),
                  description: _s(
                    "已有设备保持当前权限；新设备批准后仍需在本机连接。房主身份属于账号，不绑定创建房间的设备。",
                  ),
                  value: roster.deviceApprovalRequired,
                  onChanged: _serverActionsBusy
                      ? null
                      : (value) => _run((isCurrent) async {
                          await _api.request(
                            'PUT',
                            [room.id, 'device-policy'],
                            {'require_approval': value},
                          );
                        }),
                ),
              _desktopSettingSwitch(
                title: _s("锁定新成员加入"),
                description: _s("锁定后密码和邀请都无法添加新成员"),
                value: room.locked,
                onChanged: _serverActionsBusy
                    ? null
                    : (value) => _run((isCurrent) async {
                        await _api.request(
                          'PATCH',
                          [room.id],
                          {'join_locked': value},
                        );
                      }),
              ),
              const SizedBox(height: 8),
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 6),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        _s("房间名称"),
                        style: TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w500,
                          color: colors.textPrimary,
                        ),
                      ),
                    ),
                    TextButton(
                      onPressed: _serverActionsBusy
                          ? null
                          : () => _edit(room, false),
                      child: Text(_s("重命名")),
                    ),
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 6),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        _s("房间密码"),
                        style: TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w500,
                          color: colors.textPrimary,
                        ),
                      ),
                    ),
                    TextButton(
                      onPressed: _serverActionsBusy
                          ? null
                          : () => _edit(room, true),
                      child: Text(_s("更改密码")),
                    ),
                  ],
                ),
              ),
              Padding(
                key: ValueKey('room-danger-actions-${room.id}'),
                padding: const EdgeInsets.only(top: 8),
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: TextButton.icon(
                    style: TextButton.styleFrom(
                      foregroundColor: colors.dangerText,
                    ),
                    onPressed: _serverActionsBusy ? null : () => _leave(room),
                    icon: const Icon(Icons.delete_outline, size: 17),
                    label: Text(_s("解散房间")),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          AppDisclosureSurface(
            tile: ExpansionTile(
              key: ValueKey('room-invites-${room.id}'),
              shape: const Border(),
              collapsedShape: const Border(),
              dense: true,
              tilePadding: EdgeInsets.zero,
              expansionAnimationStyle: expansionMotion,
              title: Text(
                _s("邀请管理"),
                style: const TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w500,
                ),
              ),
              children: [
                if (_invitesError != null)
                  _managementRow(
                    title: Text(_s("邀请信息更新失败")),
                    subtitle: Text(_strings.runtimeText(_invitesError!)),
                    action: TextButton(
                      onPressed: _serverActionsBusy || _refreshing
                          ? null
                          : () => _refresh(),
                      child: Text(_s("重试")),
                    ),
                  ),
                if (_invites.isEmpty && _invitesError == null)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 12),
                    child: Text(_s("尚未生成邀请；已生成链接的凭证不会再次返回。")),
                  ),
                if (_invites.isNotEmpty)
                  _managementList([
                    for (final invite in _invites)
                      _managementRow(
                        title: Text(
                          _s("已使用 {0} / {1} 次", [
                            invite['uses'],
                            invite['max_uses'],
                          ]),
                        ),
                        subtitle: Text(
                          _s("有效期至 {0}{1}", [
                            DateTime.fromMillisecondsSinceEpoch(
                              (invite['expires_at'] as num).toInt() * 1000,
                            ).toLocal(),
                            invite['revoked'] == true ? _s(" · 已撤销") : '',
                          ]),
                        ),
                        action: IconButton(
                          tooltip: _s("撤销邀请"),
                          icon: const Icon(Icons.link_off_rounded),
                          onPressed:
                              _serverActionsBusy || invite['revoked'] == true
                              ? null
                              : () async {
                                  if (await _confirm(
                                        _s("撤销邀请"),
                                        _s("链接将不能再用于加入，已加入成员不受影响。"),
                                      ) &&
                                      mounted) {
                                    await _run((isCurrent) async {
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
                  ]),
                if (roster.bannedUserIds.isNotEmpty) ...[
                  const SizedBox(height: 12),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: Text(
                      _s("封禁账号"),
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                        color: colors.textPrimary,
                      ),
                    ),
                  ),
                  _managementList([
                    for (final user in roster.bannedUserIds)
                      _managementRow(
                        title: Text(_s("已封禁账号")),
                        subtitle: SelectionArea(
                          key: ValueKey(user),
                          child: Text(user),
                        ),
                        action: Tooltip(
                          message: _s("解除账号 {0} 的封禁", [user]),
                          child: TextButton(
                            onPressed: _serverActionsBusy
                                ? null
                                : () async {
                                    if (await _confirm(
                                          _s("解除封禁"),
                                          _s(
                                            "解除账号 {0} 的封禁后，该账号仍需使用有效密码或邀请重新加入。",
                                            [user],
                                          ),
                                        ) &&
                                        mounted) {
                                      await _run((isCurrent) async {
                                        await _api.request('DELETE', [
                                          room.id,
                                          'bans',
                                          user,
                                        ]);
                                      });
                                    }
                                  },
                            child: Text(_s("解除封禁")),
                          ),
                        ),
                      ),
                  ]),
                ],
              ],
            ),
          ),
        ] else ...[
          const SizedBox(height: 10),
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              key: ValueKey('room-leave-${room.id}'),
              style: TextButton.styleFrom(foregroundColor: colors.dangerText),
              onPressed: _serverActionsBusy ? null : () => _leave(room),
              icon: const Icon(Icons.logout_rounded, size: 17),
              label: Text(_s("退出房间")),
            ),
          ),
        ],
      ],
    );
  }

  Widget _roomDetails(RoomRoster roster) => LayoutBuilder(
    builder: (context, constraints) =>
        _roomDetailsAtWidth(roster, compact: constraints.maxWidth < 620),
  );

  Widget _roomDetailActions(RoomRoster roster, {required bool compact}) {
    final room = roster.room;
    final desktop = _isDesktop(context);
    final connection = _parallel.session(room.id);
    final snapshot = _roomSnapshot(room);
    final desktopReady =
        desktop &&
        snapshot != null &&
        !_snapshotStale(snapshot) &&
        (connection == null || connection.phase == RoomConnectionPhase.running);
    final inviteLabel = Text(compact ? _s("邀请") : _s("生成邀请"));
    final inviteEnabled = !_serverActionsBusy && !room.locked;
    final inviteIcon = const Icon(Icons.person_add_alt_1_outlined, size: 18);
    return Wrap(
      crossAxisAlignment: WrapCrossAlignment.center,
      spacing: 8,
      runSpacing: 8,
      children: [
        if (desktopReady && room.isOwner)
          FilledButton.icon(
            onPressed: inviteEnabled ? () => _issueInvite(room) : null,
            icon: inviteIcon,
            label: inviteLabel,
          ),
        Semantics(
          liveRegion: true,
          child: _connectionBadge(room, compact: desktop),
        ),
        if (_canConnect) _connectionButton(room),
        if (room.isOwner && !desktopReady)
          OutlinedButton.icon(
            onPressed: inviteEnabled ? () => _issueInvite(room) : null,
            icon: inviteIcon,
            label: inviteLabel,
          ),
      ],
    );
  }

  Widget _roomDetailsAtWidth(RoomRoster roster, {required bool compact}) {
    final room = roster.room;
    final desktop = _isDesktop(context);
    final desktopTabs = desktop && MediaQuery.sizeOf(context).width >= 840;
    final connection = _parallel.session(room.id);
    final snapshot = _roomSnapshot(room);
    final primaryConnected = connection == null && snapshot != null;
    final active =
        connection != null ||
        widget.settingsStore.settings.networkId == room.id;
    final palette = P2WlanColors.of(context);
    final expansionMotion = AppMotion.expansionStyleOf(context);
    final compactHeader =
        desktop &&
        widget.embedded &&
        desktopTabs &&
        MediaQuery.textScalerOf(context).scale(14) < 18;
    final actions = _roomDetailActions(roster, compact: compact);
    final identity = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (!widget.embedded) ...[
          Wrap(
            spacing: 12,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text(room.name, style: Theme.of(context).textTheme.headlineSmall),
              Text(
                _s("已加入房间"),
                style: Theme.of(context).textTheme.bodySmall
                    ?.copyWith(color: palette.textSecondary),
              ),
            ],
          ),
        ],
        if (_canConnect &&
            connection == null &&
            !active &&
            _authenticationError == null) ...[
          const SizedBox(height: 6),
          Text(
            _s("连接本机后即可访问房间设备。"),
            key: const Key('room-joined-awaiting-local-connection'),
            style: Theme.of(context).textTheme.bodySmall,
          ),
        ],
        if (!compactHeader) ...[
          const SizedBox(height: 6),
          Wrap(
            spacing: 16,
            runSpacing: 4,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Flexible(
                    child: SelectableText(
                      _s("房间号 {0}", [room.code]),
                      style: Theme.of(context).textTheme.bodySmall?.copyWith(
                        fontFeatures: AppTokens.tabularFontFeatures,
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: _s("复制房间号"),
                    icon: const Icon(Icons.copy_rounded, size: 16),
                    onPressed: _busy
                        ? null
                        : () async {
                            await _copyText(room.code, success: _s("房间号已复制"));
                          },
                  ),
                ],
              ),
              if (snapshot != null)
                Text(
                  _s("本机 IP：{0}", [snapshot.virtualIp]),
                  style: Theme.of(context).textTheme.bodySmall
                      ?.copyWith(fontFeatures: AppTokens.tabularFontFeatures),
                ),
              if (!compact)
                Text(
                  room.cidr,
                  style: Theme.of(context).textTheme.bodySmall
                      ?.copyWith(fontFeatures: AppTokens.tabularFontFeatures),
                ),
            ],
          ),
        ],
      ],
    );
    final management = KeyedSubtree(
      key: ValueKey('room-workspace-management-${room.id}'),
      child: DesktopCard(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (roster.members.any((member) => !member.containsKey('username')))
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
                child: Text(
                  _s("当前控制服务器尚未提供用户名，更新服务器后可同步显示。"),
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ),
            AppDisclosureSurface(
              tile: ExpansionTile(
                key: ValueKey('room-members-${room.id}'),
                shape: const Border(),
                collapsedShape: const Border(),
                dense: desktop,
                tilePadding: desktop
                    ? const EdgeInsets.symmetric(horizontal: AppTokens.space12)
                    : null,
                expansionAnimationStyle: expansionMotion,
                title: Text(
                  '${room.isOwner ? _s("成员管理") : _s("房间成员")} · ${roster.members.length}',
                ),
                children: [
                  _managementList([
                    for (final member in roster.members)
                      _managementRow(
                        title: Text(
                          _memberLabel(member['user_id'] as String? ?? ''),
                        ),
                        subtitle: Text(
                          member['role'] == 'owner' ? _s("房主") : _s("成员"),
                        ),
                        actionBesideSubtitle: true,
                        action: room.isOwner && member['role'] != 'owner'
                            ? PopupMenuButton<bool>(
                                popUpAnimationStyle: AppMotion.menuStyleOf(
                                  context,
                                ),
                                tooltip: _s("管理成员 {0}", [
                                  _memberLabel(
                                    member['user_id'] as String? ?? '',
                                  ),
                                ]),
                                enabled: !_serverActionsBusy,
                                onSelected: (ban) => _removeMember(
                                  room,
                                  member['user_id'] as String,
                                  ban,
                                ),
                                itemBuilder: (_) => [
                                  PopupMenuItem(
                                    value: false,
                                    child: Text(_s("移除成员")),
                                  ),
                                  PopupMenuItem(
                                    value: true,
                                    child: Text(_s("封禁成员")),
                                  ),
                                ],
                              )
                            : null,
                      ),
                  ]),
                ],
              ),
            ),
            if (!room.isOwner)
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton.icon(
                  key: ValueKey('room-leave-${room.id}'),
                  style: TextButton.styleFrom(
                    foregroundColor: palette.textSecondary,
                  ),
                  onPressed: _serverActionsBusy ? null : () => _leave(room),
                  icon: const Icon(Icons.logout_rounded, size: 17),
                  label: Text(_s("退出房间")),
                ),
              ),
            if (room.isOwner) const Divider(height: 1),
            if (room.isOwner)
              AppDisclosureSurface(
                tile: ExpansionTile(
                  key: ValueKey('room-settings-${room.id}'),
                  shape: const Border(),
                  collapsedShape: const Border(),
                  dense: desktop,
                  tilePadding: desktop
                      ? const EdgeInsets.symmetric(
                          horizontal: AppTokens.space12,
                        )
                      : null,
                  expansionAnimationStyle: expansionMotion,
                  title: Text(_s("房间设置")),
                  children: [
                    ...[
                      const Divider(height: 28),
                      if (room.deviceControls)
                        SwitchListTile.adaptive(
                          title: Text(_s("新设备需要房主审批")),
                          subtitle: Text(
                            _s("已有设备保持当前权限；新设备批准后仍需在本机连接。房主身份属于账号，不绑定创建房间的设备。"),
                          ),
                          value: roster.deviceApprovalRequired,
                          onChanged: _serverActionsBusy
                              ? null
                              : (value) => _run((isCurrent) async {
                                  await _api.request(
                                    'PUT',
                                    [room.id, 'device-policy'],
                                    {'require_approval': value},
                                  );
                                }),
                        ),
                      SwitchListTile.adaptive(
                        title: Text(_s("锁定新成员加入")),
                        subtitle: Text(_s("锁定后密码和邀请都无法添加新成员")),
                        value: room.locked,
                        onChanged: _serverActionsBusy
                            ? null
                            : (value) => _run((isCurrent) async {
                                await _api.request(
                                  'PATCH',
                                  [room.id],
                                  {'join_locked': value},
                                );
                              }),
                      ),
                      Wrap(
                        spacing: 8,
                        children: [
                          TextButton(
                            onPressed: _serverActionsBusy
                                ? null
                                : () => _edit(room, false),
                            child: Text(_s("重命名")),
                          ),
                          TextButton(
                            onPressed: _serverActionsBusy
                                ? null
                                : () => _edit(room, true),
                            child: Text(_s("更改密码")),
                          ),
                        ],
                      ),
                      Padding(
                        key: ValueKey('room-danger-actions-${room.id}'),
                        padding: const EdgeInsets.only(top: 12),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Divider(height: 16, color: palette.divider),
                            Align(
                              alignment: Alignment.centerLeft,
                              child: TextButton.icon(
                                style: TextButton.styleFrom(
                                  foregroundColor: palette.dangerText,
                                ),
                                onPressed: _serverActionsBusy
                                    ? null
                                    : () => _leave(room),
                                icon: const Icon(
                                  Icons.delete_outline,
                                  size: 17,
                                ),
                                label: Text(_s("解散房间")),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            if (room.isOwner) const Divider(height: 1),
            if (room.isOwner)
              AppDisclosureSurface(
                tile: ExpansionTile(
                  key: ValueKey('room-invites-${room.id}'),
                  shape: const Border(),
                  collapsedShape: const Border(),
                  dense: desktop,
                  tilePadding: desktop
                      ? const EdgeInsets.symmetric(
                          horizontal: AppTokens.space12,
                        )
                      : null,
                  expansionAnimationStyle: expansionMotion,
                  title: Text(_s("邀请管理")),
                  children: [
                    if (_invitesError != null)
                      _managementRow(
                        title: Text(_s("邀请信息更新失败")),
                        subtitle: Text(_strings.runtimeText(_invitesError!)),
                        action: TextButton(
                          onPressed: _serverActionsBusy || _refreshing
                              ? null
                              : () => _refresh(),
                          child: Text(_s("重试")),
                        ),
                      ),
                    if (_invites.isEmpty && _invitesError == null)
                      Padding(
                        padding: EdgeInsets.symmetric(vertical: 12),
                        child: Text(_s("尚未生成邀请；已生成链接的凭证不会再次返回。")),
                      ),
                    if (_invites.isNotEmpty)
                      _managementList([
                        for (final invite in _invites)
                          _managementRow(
                            title: Text(
                              _s("已使用 {0} / {1} 次", [
                                invite['uses'],
                                invite['max_uses'],
                              ]),
                            ),
                            subtitle: Text(
                              _s("有效期至 {0}{1}", [
                                DateTime.fromMillisecondsSinceEpoch(
                                  (invite['expires_at'] as num).toInt() * 1000,
                                ).toLocal(),
                                invite['revoked'] == true ? _s(" · 已撤销") : '',
                              ]),
                            ),
                            action: IconButton(
                              tooltip: _s("撤销邀请"),
                              icon: const Icon(Icons.link_off_rounded),
                              onPressed:
                                  _serverActionsBusy ||
                                      invite['revoked'] == true
                                  ? null
                                  : () async {
                                      if (await _confirm(
                                            _s("撤销邀请"),
                                            _s("链接将不能再用于加入，已加入成员不受影响。"),
                                          ) &&
                                          mounted) {
                                        await _run((isCurrent) async {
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
                      ]),
                    if (roster.bannedUserIds.isNotEmpty) ...[
                      const SizedBox(height: 16),
                      Align(
                        alignment: Alignment.centerLeft,
                        child: Padding(
                          padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                          child: Text(
                            _s("封禁账号"),
                            style: Theme.of(context).textTheme.titleMedium,
                          ),
                        ),
                      ),
                      _managementList([
                        for (final user in roster.bannedUserIds)
                          _managementRow(
                            title: Text(_s("已封禁账号")),
                            subtitle: SelectionArea(
                              key: ValueKey(user),
                              child: Text(user),
                            ),
                            action: Tooltip(
                              message: _s("解除账号 {0} 的封禁", [user]),
                              child: TextButton(
                                onPressed: _serverActionsBusy
                                    ? null
                                    : () async {
                                        if (await _confirm(
                                              _s("解除封禁"),
                                              _s(
                                                "解除账号 {0} 的封禁后，该账号仍需使用有效密码或邀请重新加入。",
                                                [user],
                                              ),
                                            ) &&
                                            mounted) {
                                          await _run((isCurrent) async {
                                            await _api.request('DELETE', [
                                              room.id,
                                              'bans',
                                              user,
                                            ]);
                                          });
                                        }
                                      },
                                child: Text(_s("解除封禁")),
                              ),
                            ),
                          ),
                      ]),
                    ],
                  ],
                ),
              ),
          ],
        ),
      ),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          key: ValueKey('room-detail-heading-${room.id}'),
          padding: EdgeInsets.only(
            top: compactHeader ? 0 : 8,
            bottom: compactHeader ? 2 : 16,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (!compactHeader)
                LayoutBuilder(
                  builder: (context, constraints) {
                    final wide =
                        constraints.maxWidth >= (desktop ? 680 : 900) &&
                        MediaQuery.textScalerOf(context).scale(14) < 20;
                    return Flex(
                      direction: wide ? Axis.horizontal : Axis.vertical,
                      crossAxisAlignment: wide
                          ? CrossAxisAlignment.center
                          : CrossAxisAlignment.start,
                      children: [
                        Flexible(
                          flex: wide ? 1 : 0,
                          fit: FlexFit.tight,
                          child: identity,
                        ),
                        SizedBox(width: wide ? 24 : 0, height: wide ? 0 : 12),
                        actions,
                      ],
                    );
                  },
                )
              else if (identity.children.isNotEmpty)
                identity,
              if (connection?.message case final message?) ...[
                const SizedBox(height: 10),
                Semantics(
                  liveRegion: true,
                  child: Text(
                    _strings.runtimeText(message),
                    style: Theme.of(context).textTheme.bodySmall
                        ?.copyWith(color: palette.warningText),
                  ),
                ),
              ],
              if (connection == null &&
                  !primaryConnected &&
                  _canConnect &&
                  (!desktop || active)) ...[
                const SizedBox(height: 10),
                Text(
                  active
                      ? (_parallel.supported
                            ? _s("重新连接以启用多房间互联。")
                            : _s("当前房间网络"))
                      : _s("连接本机后即可访问房间设备。"),
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ],
              if (!_canConnect)
                Padding(
                  padding: const EdgeInsets.only(top: 10),
                  child: Text(
                    _s("此平台仅支持房间管理，不能创建本地虚拟网卡。"),
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                ),
            ],
          ),
        ),
        if (desktopTabs) ...[
          _desktopRoomStats(roster),
          _desktopRoomTabBar(room),
        ] else
          SizedBox(height: AppTokens.space12),
        if (desktopTabs) ...[
          const SizedBox(height: 4),
          if (_roomDetailTab == 0)
            _roomWorkspace(roster, const SizedBox.shrink())
          else if (_roomDetailTab == 1)
            _desktopMembersTab(roster, room)
          else
            _desktopManageTab(roster, room),
        ] else
          _roomWorkspace(roster, management),
      ],
    );
  }

  Widget _rosterIssue(FriendRoom room) {
    final cached = _rosters.containsKey(room.id);
    final updated = _rosterUpdatedAt[room.id];
    final time = updated == null
        ? ''
        : _s("（{0} 更新）", [TimeOfDay.fromDateTime(updated).format(context)]);
    return _surfaceCard(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (!cached) ...[
              Text(room.name, style: Theme.of(context).textTheme.titleLarge),
              const SizedBox(height: 8),
              Text(_s("房间号 {0} · {1}", [room.code, room.cidr])),
              const SizedBox(height: 12),
            ],
            Semantics(
              liveRegion: true,
              child: Text(
                cached
                    ? _s("房间信息更新失败，当前显示上次数据{0}。", [time])
                    : _s("暂时无法加载房间详情。"),
              ),
            ),
            const SizedBox(height: 8),
            Text(
              _strings.runtimeText(_rosterErrors[room.id]!),
              style: Theme.of(context).textTheme.bodySmall,
            ),
            const SizedBox(height: 8),
            OutlinedButton.icon(
              key: const ValueKey('retry-room-roster'),
              onPressed: _serverActionsBusy || _refreshing
                  ? null
                  : () => _selectRoom(room.id),
              icon: const Icon(Icons.refresh_rounded),
              label: Text(_s("重试加载房间")),
            ),
          ],
        ),
      ),
    );
  }

  Widget _overviewHeader() {
    final owned = _rooms.where((room) => room.isOwner).firstOrNull;
    final desktop = _isDesktop(context);
    VoidCallback? join() => _serverActionsBusy
        ? null
        : () {
            _join();
          };
    VoidCallback? create() => _serverActionsBusy || _loading || owned != null
        ? null
        : () {
            _create();
          };
    if (desktop) {
      if (_rooms.isEmpty) {
        if (_error != null) return const SizedBox.shrink();
        if (_loading) {
          return _RoomPrompt(
            key: const ValueKey('room-loading'),
            title: _s("正在加载房间"),
            actions: widget.showOverviewActions
                ? Wrap(
                    spacing: AppTokens.space8,
                    runSpacing: AppTokens.space8,
                    children: [
                      OutlinedButton.icon(
                        onPressed: null,
                        icon: const Icon(Icons.add_rounded, size: 18),
                        label: Text(_s("创建房间")),
                      ),
                      FilledButton.icon(
                        onPressed: null,
                        icon: const Icon(Icons.login_rounded, size: 18),
                        label: Text(_s("加入房间")),
                      ),
                    ],
                  )
                : const SizedBox.shrink(),
          );
        }
        final colors = P2WlanColors.of(context);
        return Padding(
          key: const ValueKey('room-empty'),
          padding: const EdgeInsets.only(top: 24, bottom: 48),
          child: Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                DesktopIcon('nav-devices', size: 54, color: colors.textMuted),
                const SizedBox(height: 18),
                Text(
                  _s("还没有加入房间"),
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 17,
                    fontWeight: FontWeight.w600,
                    color: colors.textPrimary,
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  _s("使用好友分享的房间号或邀请链接加入。"),
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 13, color: colors.textSecondary),
                ),
                if (widget.showOverviewActions) ...[
                  const SizedBox(height: 18),
                  TextButton.icon(
                    onPressed: join(),
                    icon: const DesktopIcon('chevron-right', size: 14),
                    iconAlignment: IconAlignment.end,
                    label: Text(_s("加入房间")),
                  ),
                  const SizedBox(height: 12),
                  OutlinedButton.icon(
                    onPressed: create(),
                    icon: const Icon(Icons.add_rounded, size: 17),
                    label: Text(_s("创建房间")),
                    style: OutlinedButton.styleFrom(
                      minimumSize: const Size(0, 36),
                      padding: const EdgeInsets.symmetric(horizontal: 18),
                      backgroundColor: colors.surfaceMuted,
                      foregroundColor: colors.textPrimary,
                      side: BorderSide(color: colors.border),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(9),
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        );
      }
      // Desktop actions share the first section heading row instead of taking
      // a separate line below the shell title. B can host the same callbacks
      // in the title bar through openJoinDialog/openCreateDialog.
      return const SizedBox.shrink();
    }
    final emphasizeJoin = desktop || owned != null;
    final createAction =
        (emphasizeJoin ? OutlinedButton.icon : FilledButton.icon)(
          onPressed: create(),
          icon: const Icon(Icons.add_rounded, size: 18),
          label: Text(_s("创建房间")),
        );
    final joinAction =
        (emphasizeJoin ? FilledButton.icon : OutlinedButton.icon)(
          onPressed: join(),
          icon: const Icon(Icons.login_rounded, size: 18),
          label: Text(_s("加入房间")),
        );
    final actions = Wrap(
      spacing: AppTokens.space8,
      runSpacing: AppTokens.space8,
      children: [
        if (owned != null) joinAction,
        createAction,
        if (owned == null) joinAction,
      ],
    );
    if (_rooms.isEmpty) {
      if (_error != null) return const SizedBox.shrink();
      return _RoomPrompt(
        key: ValueKey(_loading ? 'room-loading' : 'room-empty'),
        title: _loading ? _s("正在加载房间") : _s("和好友连接到同一房间"),
        message: _loading ? null : _s("输入好友发来的房间号或邀请链接。也可以创建房间，邀请其他设备加入。"),
        actions: actions,
      );
    }
    final content = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Wrap(
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: AppTokens.space12,
          runSpacing: AppTokens.space8,
          children: [
            Semantics(
              header: true,
              child: Text(
                _error != null
                    ? _s("已加入的房间")
                    : '${_s("已加入的房间")} · ${_rooms.length}',
                style: Theme.of(context).textTheme.titleMedium
                    ?.copyWith(fontWeight: FontWeight.w700),
              ),
            ),
            actions,
          ],
        ),
        if (owned != null)
          Wrap(
            spacing: AppTokens.space8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text(
                _s("每个账号可创建一个房间，你已创建“{0}”。", [owned.name]),
                style: Theme.of(context).textTheme.bodySmall,
              ),
              TextButton(
                onPressed: _busy ? null : () => _selectRoom(owned.id),
                child: Text(_s("管理我的房间")),
              ),
            ],
          ),
      ],
    );
    return Padding(
      key: const Key('rooms-summary-hero'),
      padding: const EdgeInsets.only(bottom: AppTokens.space12),
      child: content,
    );
  }

  Widget _roomRefreshButton() => IconButton(
    tooltip: _s("刷新房间"),
    onPressed: _busy || _visibleRefresh || _apiInstance == null
        ? null
        : refreshRooms,
    icon: const Icon(Icons.refresh_rounded, size: AppTokens.iconMd),
  );

  Widget _authenticationIssue() {
    final signedOut = _apiInstance == null;
    final label = signedOut
        ? AppStrings(_strings.appLanguage).signIn
        : _s("重新登录");
    return _RoomPrompt(
      key: ValueKey(signedOut ? 'room-signed-out' : 'room-session-expired'),
      icon: Icons.account_circle_outlined,
      warning: !signedOut,
      title: signedOut ? _s("请先登录控制服务器后使用房间") : _s("房间登录已失效"),
      message: [
        if (signedOut)
          _s("登录后可查看和管理房间。主网络状态请到首页查看。")
        else if (_rooms.isEmpty)
          _s("自动刷新已暂停。重新登录后可管理房间。主网络状态请到首页查看。")
        else
          _s("自动刷新已暂停，当前显示上次加载的成员信息。本机连接仍可查看和断开。"),
        if (_error case final error?) _strings.runtimeText(error),
      ].join(' '),
      actions: Wrap(
        spacing: AppTokens.space8,
        runSpacing: AppTokens.space8,
        children: [
          if (widget.onReauthenticate != null)
            FilledButton(
              onPressed: _busy ? null : widget.onReauthenticate,
              child: Text(label),
            )
          else
            Text(_s("请在设置中重新登录控制服务器。")),
          if (!signedOut)
            OutlinedButton(
              key: _selectedId != null
                  ? const ValueKey('retry-room-roster')
                  : null,
              onPressed: _busy || _refreshing ? null : () => _refresh(),
              child: Text(_visibleRefresh ? _s("验证中…") : _s("重试验证登录")),
            ),
        ],
      ),
    );
  }

  // A stale catalog requires recovery until a successful read. Dismissing
  // a one-off action message must never clear that separate data failure.
  Widget _catalogFailure() {
    final cached = _rooms.isNotEmpty;
    final title = cached ? _s("房间列表更新失败") : _s("房间列表暂时不可用");
    final reason = _strings.runtimeText(_error!);
    final repeat = reason == title || reason == _s("房间列表暂时不可用");
    return _RoomPrompt(
      key: const Key('room-recovery'),
      icon: Icons.error_outline,
      warning: true,
      title: title,
      message: cached
          ? '${_s("当前显示上次加载的房间。")} ${repeat ? "" : reason}'.trim()
          : repeat
          ? null
          : reason,
      actions: _apiInstance != null
          ? Tooltip(
              message: _s("重试加载房间列表"),
              child: OutlinedButton.icon(
                key: const ValueKey('retry-room-catalog'),
                onPressed: _busy || _refreshing ? null : refreshRooms,
                icon: const Icon(Icons.refresh_rounded, size: 16),
                label: Text(_s("重试加载房间")),
              ),
            )
          : widget.onReauthenticate != null
          ? FilledButton(
              onPressed: widget.onReauthenticate,
              child: Text(_s("重新登录")),
            )
          : Text(_s("请在设置中重新登录控制服务器。")),
    );
  }

  Widget _roomOperationFailure() => _RoomPrompt(
    key: const Key('room-operation-failure'),
    icon: Icons.error_outline,
    warning: true,
    title: _strings.runtimeText(_operationError!),
    actions: IconButton(
      tooltip: _s("关闭提示"),
      onPressed: () => setState(() => _operationError = null),
      icon: const Icon(Icons.close, size: 18),
    ),
  );

  Widget _roomProgress(BuildContext context) {
    final label = _busy ? _s("正在处理房间操作") : _s("正在加载房间");
    if (MediaQuery.disableAnimationsOf(context)) {
      return Semantics(
        liveRegion: true,
        label: label,
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: P2WlanColors.of(context).progress,
            borderRadius: BorderRadius.circular(2),
          ),
          child: const SizedBox(width: double.infinity, height: 2),
        ),
      );
    }
    return LinearProgressIndicator(
      minHeight: 2,
      borderRadius: BorderRadius.circular(2),
      semanticsLabel: label,
    );
  }

  bool _isDesktop(BuildContext context) =>
      AppTokens.isDesktopPlatform(Theme.of(context).platform);

  bool _desktopLayout(BuildContext context) =>
      _isDesktop(context) || MediaQuery.sizeOf(context).width >= 900;

  Widget _compactRoomToolbar(RoomRoster roster) {
    final room = roster.room;
    final info = _s("房间号 {0} · {1}", [room.code, room.cidr]);
    final copyBox = IconButton(
      tooltip: _s("复制房间号"),
      icon: const Icon(Icons.copy_rounded, size: 16),
      constraints: const BoxConstraints.tightFor(width: 32, height: 32),
      padding: EdgeInsets.zero,
      onPressed: _busy
          ? null
          : () async {
              await _copyText(room.code, success: _s("房间号已复制"));
            },
    );
    return LayoutBuilder(
      builder: (context, constraints) {
        final showMeta = constraints.maxWidth >= 760;
        return Row(
          children: [
            _roomBackButton(),
            const SizedBox(width: 8),
            if (showMeta)
              Expanded(
                child: Row(
                  children: [
                    Flexible(
                      child: Tooltip(
                        message: info,
                        child: Text(
                          info,
                          key: ValueKey('room-compact-meta-${room.id}'),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: Theme.of(context).textTheme.bodySmall
                              ?.copyWith(
                                fontSize: 12,
                                color: P2WlanColors.of(context).textSecondary,
                                fontFeatures: AppTokens.tabularFontFeatures,
                              ),
                        ),
                      ),
                    ),
                    copyBox,
                  ],
                ),
              )
            else
              Semantics(label: info, child: copyBox),
            const SizedBox(width: 8),
            Flexible(
              child: Align(
                alignment: AlignmentDirectional.centerEnd,
                child: _roomDetailActions(roster, compact: false),
              ),
            ),
          ],
        );
      },
    );
  }

  Widget _roomBackButton() => TextButton.icon(
    key: const ValueKey('rooms-detail-back'),
    onPressed: _busy
        ? null
        : () {
            _resetRoomNoticeOwner();
            setState(() {
              _selectedId = null;
              _roomDetailTab = 0;
              _roster = null;
              _loading = false;
            });
            _generation++;
            widget.onRoomSelected?.call(null);
          },
    icon: const Icon(Icons.arrow_back_rounded, size: 18),
    label: Text(_s("返回房间")),
  );

  RoomsHeaderActionsState? _lastReportedHeaderActions;

  void _scheduleHeaderActionsReport() {
    final next = headerActionsState;
    if (next == _lastReportedHeaderActions) return;
    _lastReportedHeaderActions = next;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) widget.onHeaderActionsChanged?.call(next);
    });
  }

  Widget _buildWithHeaderReport(BuildContext context, Widget? _) {
    _scheduleHeaderActionsReport();
    return AppStringsScope(
      strings: AppStrings.fromCode(widget.settingsStore.settings.languageCode),
      child: Scaffold(
        backgroundColor: widget.embedded && _isDesktop(context)
            ? Colors.transparent
            : null,
        appBar: widget.embedded
            ? null
            : AppBar(
                title: Text(_s("房间")),
                actions: [
                  _roomRefreshButton(),
                  if (!kIsWeb && Platform.isWindows)
                    const SizedBox(width: WindowsWindowControls.width),
                ],
              ),
        body: SafeArea(
          child: LayoutBuilder(
            builder: (context, viewport) {
              final desktop = _isDesktop(context);
              final pinnedBack = _selectedId != null;
              final compactDetailHeader =
                  pinnedBack &&
                  desktop &&
                  widget.embedded &&
                  MediaQuery.sizeOf(context).width >= 840 &&
                  MediaQuery.textScalerOf(context).scale(14) < 18;
              final padding = desktop
                  ? widget.embedded
                        ? AppTokens.desktopPageGutter(viewport.maxWidth)
                        : AppTokens.desktopPagePadding
                  : _desktopLayout(context)
                  ? 28.0
                  : 20.0;
              final showRooms = _selectedId == null && _rooms.isNotEmpty;
              final width = (viewport.maxWidth - padding * 2).clamp(
                0.0,
                desktop ? AppTokens.desktopPageMaxWidth : 1440.0,
              );
              final scale = MediaQuery.textScalerOf(context).scale(14) / 14;
              final columns = desktop
                  ? 1
                  : ((width + 16) / (340 * scale + 16)).floor().clamp(1, 4);
              final desktopItems = showRooms && desktop
                  ? _desktopOverviewItems()
                  : const <Object>[];
              final rows = showRooms
                  ? desktop
                        ? desktopItems.length
                        : (_rooms.length / columns).ceil()
                  : 0;
              final header = Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (_selectedId == null &&
                      widget.showHeader &&
                      widget.embedded)
                    Text(
                      _s("房间"),
                      style: Theme.of(context).textTheme.headlineSmall,
                    ),
                  SizedBox(
                    key: const Key('room-progress-slot'),
                    height: AppTokens.space12,
                    child: _busy || _loading || _visibleRefresh
                        ? Align(
                            alignment: Alignment.center,
                            child: _roomProgress(context),
                          )
                        : null,
                  ),
                  // Same-region issue priority is explicit: authentication
                  // blocks the whole catalog; a dismissible operation failure
                  // sits above a persistent catalog/roster load failure; a
                  // selected room's roster failure replaces the catalog prompt
                  // so the same outage is not shown twice.
                  if (_authenticationError != null)
                    _authenticationIssue()
                  else if (_selectedId == null)
                    _overviewHeader(),
                  if (_operationError != null) _roomOperationFailure(),
                  if (_error != null &&
                      _authenticationError == null &&
                      (_selectedId == null ||
                          !_rosterErrors.containsKey(_selectedId)))
                    _catalogFailure(),
                  if (_selectedId != null && _authenticationError == null)
                    for (final room in _rooms.where(
                      (room) => room.id == _selectedId,
                    ))
                      if (_rosterErrors.containsKey(room.id))
                        _rosterIssue(room),
                  if (_roster != null) _roomDetails(_roster!),
                ],
              );
              final scroll = RefreshIndicator(
                onRefresh: _refresh,
                child: ListView.builder(
                  key: PageStorageKey(('rooms', _selectedId)),
                  padding: EdgeInsets.fromLTRB(
                    padding,
                    pinnedBack ? AppTokens.space4 : AppTokens.space8,
                    padding,
                    AppTokens.space24,
                  ),
                  itemCount: rows + 1,
                  itemBuilder: (context, index) => PageStorage(
                    bucket: _itemStorage,
                    child: Center(
                      child: SizedBox(
                        width: width,
                        child: index == 0
                            ? header
                            : desktop
                            ? switch (desktopItems[index - 1]) {
                                final String heading => _desktopOverviewHeading(
                                  heading,
                                  first: index == 1,
                                ),
                                final FriendRoom room => _roomCard(room),
                                _ => const SizedBox.shrink(),
                              }
                            : _catalogRow(index - 1, columns, desktop),
                      ),
                    ),
                  ),
                ),
              );
              final content = AppEntrance(
                key: const Key('room-page-entrance'),
                identity: _selectedId ?? 'room-list',
                child: scroll,
              );
              // Keep the return action available while a long roster scrolls.
              // Always keep the same scroll host so PageStorage can restore
              // the overview's position without retaining a second roster.
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (pinnedBack)
                    Padding(
                      key: const Key('rooms-detail-toolbar'),
                      padding: EdgeInsets.fromLTRB(
                        padding,
                        compactDetailHeader ? 2 : AppTokens.space6,
                        padding,
                        compactDetailHeader ? 2 : AppTokens.space4,
                      ),
                      child: Align(
                        alignment: Alignment.topCenter,
                        child: ConstrainedBox(
                          constraints: BoxConstraints(maxWidth: width),
                          child: compactDetailHeader && _roster != null
                              ? _compactRoomToolbar(_roster!)
                              : Align(
                                  alignment: AlignmentDirectional.centerStart,
                                  child: _roomBackButton(),
                                ),
                        ),
                      ),
                    ),
                  Expanded(key: const Key('rooms-scroll-host'), child: content),
                ],
              );
            },
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: widget.settingsStore,
    builder: _buildWithHeaderReport,
  );
}

/// Uses InkWell's focus owner, so nested actions retain their own activation.
/// Wide rooms place management directly below devices, independently of
/// the statistics column. Narrow screens keep statistics before management.
class _RoomWorkspaceLayout extends StatefulWidget {
  const _RoomWorkspaceLayout({
    super.key,
    required this.wide,
    required this.devices,
    required this.sidebar,
    required this.management,
  });

  final bool wide;
  final Widget devices;
  final Widget sidebar;
  final Widget management;

  @override
  State<_RoomWorkspaceLayout> createState() => _RoomWorkspaceLayoutState();
}

class _RoomWorkspaceLayoutState extends State<_RoomWorkspaceLayout> {
  // Only the statistics/connection section changes parent on a resize.
  // Its open disclosure, focus, and data stay attached to this room.
  final _sidebarKey = GlobalKey();

  @override
  Widget build(BuildContext context) {
    final sidebar = KeyedSubtree(key: _sidebarKey, child: widget.sidebar);
    final wide = widget.wide;
    return Flex(
      direction: wide ? Axis.horizontal : Axis.vertical,
      crossAxisAlignment: wide
          ? CrossAxisAlignment.start
          : CrossAxisAlignment.stretch,
      children: [
        Flexible(
          flex: wide ? 1 : 0,
          fit: FlexFit.tight,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              widget.devices,
              const SizedBox(height: AppTokens.space16),
              if (!wide) ...[
                sidebar,
                const SizedBox(height: AppTokens.space16),
              ],
              widget.management,
            ],
          ),
        ),
        if (wide) ...[
          const SizedBox(width: AppTokens.space24),
          SizedBox(width: 340, child: sidebar),
        ],
      ],
    );
  }
}

class _RoomActionSurface extends StatefulWidget {
  const _RoomActionSurface({
    super.key,
    required this.child,
    required this.onTap,
    this.label,
    this.selected = false,
  });

  final Widget child;
  final VoidCallback? onTap;
  final String? label;
  final bool selected;

  @override
  State<_RoomActionSurface> createState() => _RoomActionSurfaceState();
}

class _RoomActionSurfaceState extends State<_RoomActionSurface> {
  var _hovered = false;
  var _pressed = false;

  @override
  Widget build(BuildContext context) {
    final palette = P2WlanColors.of(context);
    final radius = BorderRadius.circular(8);
    final duration = MediaQuery.disableAnimationsOf(context)
        ? Duration.zero
        : const Duration(milliseconds: 130);
    final rest = widget.selected
        ? palette.selectedSurface
        : palette.hoverSurface.withValues(alpha: 0);
    final hover = widget.selected
        ? palette.selectedSurface
        : palette.hoverSurface;
    final focusColor = Theme.of(context).colorScheme.primary;
    return Semantics(
      button: widget.onTap != null,
      label: widget.label,
      child: InkWell(
        onTap: widget.onTap,
        onHover: widget.onTap == null
            ? null
            : (inside) => setState(() => _hovered = inside),
        onHighlightChanged: widget.onTap == null
            ? null
            : (pressed) => setState(() => _pressed = pressed),
        borderRadius: radius,
        mouseCursor: widget.onTap == null
            ? MouseCursor.defer
            : SystemMouseCursors.click,
        splashFactory: NoSplash.splashFactory,
        hoverColor: Colors.transparent,
        focusColor: Colors.transparent,
        highlightColor: Colors.transparent,
        overlayColor: const WidgetStatePropertyAll(Colors.transparent),
        child: Builder(
          builder: (context) {
            final focused = Focus.of(context).hasPrimaryFocus;
            final target = _hovered ? hover : rest;
            final fill = _pressed
                ? Color.alphaBlend(focusColor.withValues(alpha: 0.08), target)
                : target;
            return AnimatedContainer(
              duration: duration,
              curve: Curves.easeOutCubic,
              clipBehavior: Clip.antiAlias,
              decoration: BoxDecoration(color: fill, borderRadius: radius),
              foregroundDecoration: BoxDecoration(
                borderRadius: radius,
                border: Border.all(
                  color: focused ? focusColor : Colors.transparent,
                  width: 1.5,
                ),
              ),
              child: widget.child,
            );
          },
        ),
      ),
    );
  }
}

class _RoomField {
  const _RoomField(
    this.label, {
    this.initial = '',
    this.hint,
    this.secret = false,
    this.number = false,
    this.maxLength = 128,
    this.validate,
  });
  final String label;
  final String initial;
  final String? hint;
  final bool secret;
  final bool number;
  final int maxLength;
  final String? Function(String?)? validate;
}

class _RoomInputDialog extends StatefulWidget {
  const _RoomInputDialog({
    required this.title,
    required this.fields,
    this.description,
    required this.strings,
    required this.isCurrent,
    this.onSubmit,
  });
  final String title;
  final List<_RoomField> fields;
  final String? description;
  final RoomStrings strings;
  final bool Function() isCurrent;
  final Future<void> Function(List<String> values)? onSubmit;
  @override
  State<_RoomInputDialog> createState() => _RoomInputDialogState();
}

class _RoomInputDialogState extends State<_RoomInputDialog> {
  String _s(String source, [List<Object?> values = const []]) =>
      widget.strings.text(source, values);
  bool _submitting = false;
  String? _error;
  final _visibleSecrets = <int>{};
  final _formKey = GlobalKey<FormState>();
  late final _controllers = widget.fields
      .map((field) => TextEditingController(text: field.initial))
      .toList();
  late final _focusNodes = List<FocusNode>.generate(
    widget.fields.length,
    (index) => FocusNode(debugLabel: 'room-input-$index'),
  );
  @override
  void dispose() {
    for (final controller in _controllers) {
      controller.dispose();
    }
    for (final node in _focusNodes) {
      node.dispose();
    }
    super.dispose();
  }

  void _finish(List<String>? values) {
    final route = ModalRoute.of(context);
    if (route?.isCurrent == true) {
      Navigator.pop(context, values);
    } else if (route != null) {
      Navigator.of(context).removeRoute(route, values);
    }
  }

  Future<void> _submit() async {
    if (_submitting) return;
    if (_formKey.currentState?.validate() != true) {
      var firstInvalid = 0;
      for (var i = 0; i < widget.fields.length; i++) {
        final validate = widget.fields[i].validate;
        if (validate != null && validate(_controllers[i].text) != null) {
          firstInvalid = i;
          break;
        }
      }
      if (_focusNodes.isNotEmpty) _focusNodes[firstInvalid].requestFocus();
      return;
    }
    if (!widget.isCurrent()) {
      _finish(null);
      return;
    }
    final values = _controllers.map((controller) => controller.text).toList();
    if (widget.onSubmit == null) {
      _finish(values);
      return;
    }
    FocusScope.of(context).unfocus();
    setState(() {
      _submitting = true;
      _error = null;
    });
    try {
      await widget.onSubmit!(values);
      if (mounted) _finish(widget.isCurrent() ? values : null);
    } catch (error) {
      if (!mounted) return;
      if (!widget.isCurrent()) {
        _finish(null);
        return;
      }
      setState(() {
        _submitting = false;
        _error = widget.strings.error(error);
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = P2WlanColors.of(context);
    final primary = Theme.of(context).colorScheme.primary;
    final dark = Theme.of(context).brightness == Brightness.dark;
    return PopScope<List<String>>(
      canPop: !_submitting,
      child: AlertDialog(
        backgroundColor: colors.surfaceElevated,
        surfaceTintColor: Colors.transparent,
        elevation: 20,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        insetPadding: const EdgeInsets.symmetric(horizontal: 24, vertical: 24),
        titlePadding: const EdgeInsets.fromLTRB(24, 18, 12, 2),
        contentPadding: const EdgeInsets.fromLTRB(24, 8, 24, 2),
        actionsPadding: const EdgeInsets.fromLTRB(24, 16, 24, 20),
        title: Row(
          children: [
            Expanded(
              child: Text(
                widget.title,
                style: TextStyle(
                  fontSize: 19,
                  height: 1.3,
                  fontWeight: FontWeight.w600,
                  color: colors.textPrimary,
                ),
              ),
            ),
            IconButton(
              tooltip: _s("关闭"),
              onPressed: _submitting ? null : () => _finish(null),
              constraints: const BoxConstraints.tightFor(width: 32, height: 32),
              padding: EdgeInsets.zero,
              icon: Icon(
                Icons.close_rounded,
                size: 18,
                color: colors.textMuted,
              ),
            ),
          ],
        ),
        content: SizedBox(
          width: 390,
          child: SingleChildScrollView(
            child: Form(
              key: _formKey,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (widget.description != null) ...[
                    Padding(
                      padding: const EdgeInsets.only(bottom: 16),
                      child: Text(
                        widget.description!,
                        style: TextStyle(
                          fontSize: 13,
                          height: 1.55,
                          color: colors.textSecondary,
                        ),
                      ),
                    ),
                  ],
                  for (var i = 0; i < widget.fields.length; i++)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 12),
                      child: TextFormField(
                        key: ValueKey(widget.fields[i].label),
                        controller: _controllers[i],
                        focusNode: _focusNodes[i],
                        enabled: !_submitting,
                        autofocus: i == 0,
                        obscureText:
                            widget.fields[i].secret &&
                            !_visibleSecrets.contains(i),
                        autocorrect: false,
                        enableSuggestions: !widget.fields[i].secret,
                        maxLength: widget.fields[i].maxLength,
                        maxLines: 1,
                        textInputAction: i == widget.fields.length - 1
                            ? TextInputAction.done
                            : TextInputAction.next,
                        onFieldSubmitted: (_) {
                          if (i == widget.fields.length - 1) {
                            _submit();
                          } else {
                            _focusNodes[i + 1].requestFocus();
                          }
                        },
                        keyboardType: widget.fields[i].number
                            ? TextInputType.number
                            : TextInputType.text,
                        style: TextStyle(
                          fontSize: 14,
                          color: colors.textPrimary,
                        ),
                        decoration: softRoomFieldDecoration(
                          context,
                          label: widget.fields[i].label,
                          helper: widget.fields[i].hint,
                          suffixIcon: !widget.fields[i].secret
                              ? null
                              : IconButton(
                                  tooltip: _visibleSecrets.contains(i)
                                      ? _s("隐藏房间密码")
                                      : _s("显示房间密码"),
                                  onPressed: _submitting
                                      ? null
                                      : () => setState(() {
                                          if (!_visibleSecrets.add(i)) {
                                            _visibleSecrets.remove(i);
                                          }
                                        }),
                                  icon: Icon(
                                    _visibleSecrets.contains(i)
                                        ? Icons.visibility_off_outlined
                                        : Icons.visibility_outlined,
                                    size: 18,
                                  ),
                                ),
                        ),
                        validator: widget.fields[i].validate,
                      ),
                    ),
                  if (_error != null)
                    Semantics(
                      liveRegion: true,
                      child: Text(
                        _error!,
                        style: TextStyle(
                          color: colors.dangerText,
                          fontSize: 13,
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: _submitting ? null : () => _finish(null),
            style: TextButton.styleFrom(
              minimumSize: const Size(0, 35),
              padding: const EdgeInsets.symmetric(horizontal: 14),
              foregroundColor: colors.textSecondary,
            ),
            child: Text(_s("取消")),
          ),
          FilledButton(
            onPressed: _submitting ? null : _submit,
            style: FilledButton.styleFrom(
              minimumSize: const Size(0, 35),
              padding: const EdgeInsets.symmetric(horizontal: 18),
              backgroundColor: dark ? const Color(0xFF2FAF96) : primary,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(9),
              ),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (_submitting &&
                    !MediaQuery.disableAnimationsOf(context)) ...[
                  const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                  const SizedBox(width: 8),
                ],
                Flexible(child: Text(_submitting ? _s("正在保存…") : _s("确认"))),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

double _roomColumnScale(BuildContext context) =>
    (MediaQuery.textScalerOf(context).scale(14) / 14).clamp(1.0, 1.35);
