import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:tray_manager/tray_manager.dart';
import 'package:window_manager/window_manager.dart';

import '../core/daemon/daemon_controller.dart';
import '../core/models/diagnostics_models.dart';
import '../core/state/settings_store.dart';
import '../core/state/status_store.dart';
import '../core/rooms/parallel_rooms.dart';
import '../shared/formatters.dart';
import 'app_constants.dart';
import 'app_strings.dart';
import 'desktop_window_operations.dart';
import 'lite_tray_handoff.dart';

void writeDesktopTrayLifecycleTrace(String event) {
  final path = Platform.environment['P2WLAN_TRAY_TRACE_FILE']?.trim();
  if (path == null || path.isEmpty) return;
  try {
    File(path).writeAsStringSync(
      '${DateTime.now().toUtc().toIso8601String()} $event\n',
      mode: FileMode.append,
      flush: true,
    );
  } catch (_) {
    // Diagnostics must never change the tray lifecycle being measured.
  }
}

/// Windows tray events have used both `MouseDown` and `MouseUp` callback names
/// across tray_manager builds (the native message is a button-up notification
/// in the current plug-in). The controller accepts either left-click callback
/// and de-duplicates the pair; other desktop implementations retain the
/// established mouse-up context menu behavior.
enum DesktopTrayPointerAction { showWindow, contextMenu }

enum _LiteTrayExitOutcome { exiting, blocked, failed }

class DesktopTrayController with TrayListener, WindowListener {
  DesktopTrayController({
    required this.settingsStore,
    required this.statusStore,
    this.beforeQuit,
    this.beforeReleaseUi,
    this.handoffState,
    this.liteTrayHandoff = const DesktopLiteTrayHandoff(),
    this.onHandoffFallback,
    this.onWindowShown,
    this.exitUiProcess,
    this.cleanupDeadline = liteTrayCleanupDeadline,
  });

  final SettingsStore settingsStore;
  final StatusStore statusStore;
  final Future<void> Function()? beforeQuit;
  final Future<void> Function()? beforeReleaseUi;

  /// Flutter-owned work that must block a lite-tray handoff.
  final LiteTrayHandoffState Function()? handoffState;
  final DesktopLiteTrayHandoff liteTrayHandoff;
  final void Function(LiteTrayHandoffFallbackReason reason)? onHandoffFallback;
  final VoidCallback? onWindowShown;

  /// Test seam replacing only the final process exit; native window/tray
  /// cleanup still runs. Production falls back to `exit(0)` after destroying
  /// the window, which guarantees the Flutter process is gone.
  final Future<void> Function()? exitUiProcess;

  /// Optional seam for tests to compress the shared cleanup budget.
  final Duration cleanupDeadline;

  static const _macosWindow = MethodChannel('p2wlan/macos_window');
  static const _macosTrayIconSize = 22;
  static const _windowsTrayIconAsset = 'assets/tray_icon.ico';
  static const _linuxTrayIconAsset = 'assets/tray_icon.png';
  static const _macosBusyIconAsset = 'assets/tray_icon_macos_busy.png';
  static const _macosOnIconAsset = 'assets/tray_icon_macos_on.png';
  static const _macosOffIconAsset = 'assets/tray_icon_macos_off.png';
  static const _macosAttentionIconAsset =
      'assets/tray_icon_macos_attention.png';
  static const _quitBusyPollInterval = Duration(milliseconds: 100);
  static const _quitBusyTimeout = Duration(seconds: 20);
  static const _alreadyStoppedResult = DaemonCommandResult(
    ok: true,
    message: 'p2wlan-daemon is already stopped.',
  );

  bool _initialized = false;
  bool _quitting = false;
  bool _releasingUi = false;
  bool _menuUpdateRequested = false;
  Future<void>? _menuUpdateInFlight;
  String? _lastTrayIconAsset;
  String? _lastDesktopTitle;
  bool _macosDockBadgeCleared = false;
  bool _macosMenuPresenting = false;
  Future<DaemonCommandResult>? _stopDaemonFuture;
  Future<void>? _disposeFuture;
  Future<void>? _quitFuture;
  Timer? _windowsLeftClickDedupeTimer;
  var _windowsLeftClickHandled = false;

  static bool get isSupported {
    return !kIsWeb &&
        (Platform.isMacOS || Platform.isLinux || Platform.isWindows);
  }

  Future<void> initialize() async {
    _trace('initialize.enter initialized=$_initialized supported=$isSupported');
    if (_initialized || !isSupported) return;
    _initialized = true;
    trayManager.addListener(this);
    windowManager.addListener(this);
    settingsStore.addListener(_scheduleMenuUpdate);
    statusStore.addListener(_scheduleMenuUpdate);
    statusStore.refreshActivity.addListener(_scheduleMenuUpdate);
    statusStore.parallelRooms.addListener(_scheduleMenuUpdate);
    _trace('initialize.listeners-added');

    try {
      _trace('window.setPreventClose.begin');
      await DesktopWindowOperations.run(
        () => windowManager.setPreventClose(true),
      );
      _trace('window.setPreventClose.end');
      if (!_initialized) return;
      if (Platform.isLinux) {
        _trace('tray.setTitle.begin');
        await trayManager.setTitle(trayMenuBarTitleForTesting());
        _trace('tray.setTitle.end');
      }
      _trace('tray.updateIcon.begin');
      await _updateTrayIcon(force: true);
      _trace('tray.updateIcon.end');
      _trace('tray.queueMenu.begin');
      await _queueMenuUpdate();
      _trace('tray.queueMenu.end');
    } catch (error) {
      _trace('initialize.error ${error.runtimeType}: $error');
      debugPrint('Failed to initialize P2WLAN tray: $error');
    }
  }

  Future<void> dispose() {
    final existing = _disposeFuture;
    if (existing != null) return existing;
    if (!_initialized) return Future<void>.value();

    _initialized = false;
    _windowsLeftClickDedupeTimer?.cancel();
    _windowsLeftClickDedupeTimer = null;
    _windowsLeftClickHandled = false;
    _menuUpdateRequested = false;
    settingsStore.removeListener(_scheduleMenuUpdate);
    statusStore.removeListener(_scheduleMenuUpdate);
    statusStore.refreshActivity.removeListener(_scheduleMenuUpdate);
    statusStore.parallelRooms.removeListener(_scheduleMenuUpdate);
    windowManager.removeListener(this);
    trayManager.removeListener(this);
    final pendingUpdate = _menuUpdateInFlight;
    final future = _finishDispose(pendingUpdate);
    _disposeFuture = future;
    return future;
  }

  Future<void> _finishDispose(Future<void>? pendingUpdate) async {
    if (pendingUpdate != null) await pendingUpdate;
    _trace('tray.destroy.begin');
    try {
      await trayManager.destroy();
      _trace('tray.destroy.end');
    } catch (_) {
      _trace('tray.destroy.error');
      // Best effort cleanup on app shutdown.
    }
  }

  @override
  void onWindowClose() {
    if (_quitting || _releasingUi) return;
    switch (closeActionForTesting()) {
      case 'quit':
        unawaited(_quitApp());
      case 'release-ui':
        unawaited(_releaseUiToLiteTray());
      default:
        unawaited(_hideWindow());
    }
  }

  @visibleForTesting
  static String closeActionForPlatform(
    String behavior, {
    required bool isMacOS,
  }) {
    final normalized = normalizeCloseBehavior(behavior);
    if (normalized == 'stop-and-quit') return 'quit';
    if (normalized == 'release-ui' && isMacOS) return 'release-ui';
    return 'hide';
  }

  @visibleForTesting
  String closeActionForTesting() => closeActionForPlatform(
    settingsStore.settings.closeBehavior,
    isMacOS: Platform.isMacOS,
  );

  @override
  void onWindowFocus() {
    // Dock/Finder activation (including macOS applicationShouldHandleReopen)
    // shows the hidden window without going through the Flutter tray's
    // _showWindow callback. Deliver any pending fallback notice again.
    onWindowShown?.call();
  }

  @override
  void onWindowRestore() {
    onWindowShown?.call();
  }

  @override
  void onTrayIconMouseDown() {
    _handleTrayPointer(mouseDown: true, rightButton: false);
  }

  @override
  void onTrayIconRightMouseDown() {
    _handleTrayPointer(mouseDown: true, rightButton: true);
  }

  @override
  void onTrayIconMouseUp() {
    _handleTrayPointer(mouseDown: false, rightButton: false);
  }

  @override
  void onTrayIconRightMouseUp() {
    _handleTrayPointer(mouseDown: false, rightButton: true);
  }

  void _handleTrayPointer({
    required bool mouseDown,
    required bool rightButton,
  }) {
    final action = trayPointerActionForTesting(
      isWindows: Platform.isWindows,
      mouseDown: mouseDown,
      rightButton: rightButton,
    );
    if (Platform.isWindows && action == DesktopTrayPointerAction.showWindow) {
      // Some tray_manager Windows builds deliver a left click through both
      // callback names. Accept either one, but only restore the window once.
      if (_windowsLeftClickHandled) return;
      _windowsLeftClickHandled = true;
      _windowsLeftClickDedupeTimer?.cancel();
      _windowsLeftClickDedupeTimer = Timer(
        const Duration(milliseconds: 200),
        () {
          _windowsLeftClickHandled = false;
          _windowsLeftClickDedupeTimer = null;
        },
      );
    }

    switch (action) {
      case DesktopTrayPointerAction.showWindow:
        unawaited(_showWindow());
        break;
      case DesktopTrayPointerAction.contextMenu:
        unawaited(_openContextMenu());
        break;
      case null:
        break;
    }
  }

  /// Maps a native tray notification to one application action.
  ///
  /// On Windows, a left click is a show-window action regardless of whether
  /// the native plug-in reports it as mouse-down or mouse-up. Right-click is
  /// intentionally handled on the down callback only, so a native click does
  /// not open the context menu twice.
  @visibleForTesting
  static DesktopTrayPointerAction? trayPointerActionForTesting({
    required bool isWindows,
    required bool mouseDown,
    required bool rightButton,
  }) {
    if (isWindows) {
      if (rightButton) {
        return mouseDown ? DesktopTrayPointerAction.contextMenu : null;
      }
      return DesktopTrayPointerAction.showWindow;
    }
    return mouseDown ? null : DesktopTrayPointerAction.contextMenu;
  }

  void _scheduleMenuUpdate() {
    unawaited(_queueMenuUpdate());
  }

  Future<void> _queueMenuUpdate() {
    if (!_initialized) return Future<void>.value();
    _menuUpdateRequested = true;
    final inFlight = _menuUpdateInFlight;
    if (inFlight != null) return inFlight;

    final future = _drainMenuUpdates();
    _menuUpdateInFlight = future;
    return future;
  }

  Future<void> _drainMenuUpdates() async {
    try {
      while (_initialized && _menuUpdateRequested) {
        _menuUpdateRequested = false;
        _trace('tray.updateMenu.begin');
        try {
          await _updateMenu();
          _trace('tray.updateMenu.end');
        } catch (error) {
          _trace('tray.updateMenu.error ${error.runtimeType}: $error');
          debugPrint('Failed to update P2WLAN tray: $error');
        }
      }
    } finally {
      _menuUpdateInFlight = null;
      if (_initialized && _menuUpdateRequested) {
        unawaited(_queueMenuUpdate());
      }
    }
  }

  Future<void> _updateMenu() async {
    final taskbarTitle = desktopVisibleTitleForTesting();
    if (Platform.isMacOS) {
      // An icon-only status item needs no repeated title writes or tooltip.
      // Leave its size and attached menu alone while AppKit is tracking it.
      if (!_macosMenuPresenting) await _updateTrayIcon();
      await _updateDesktopWindowIndicators(taskbarTitle);
      return;
    }

    final strings = AppStrings.fromCode(settingsStore.settings.languageCode);
    await _updateTrayIcon();
    _trace('tray.setToolTip.begin');
    await trayManager.setToolTip('$taskbarTitle - ${_statusLabel(strings)}');
    _trace('tray.setToolTip.end');
    if (Platform.isLinux) {
      _trace('tray.setTitle.begin');
      await trayManager.setTitle(trayMenuBarTitleForTesting());
      _trace('tray.setTitle.end');
    }
    await _updateDesktopWindowIndicators(taskbarTitle);
    await _publishContextMenu();
  }

  Future<void> _publishContextMenu() async {
    _trace('tray.setContextMenu.begin');
    await trayManager.setContextMenu(buildMenuForTesting());
    _trace('tray.setContextMenu.end');
  }

  Future<void> _openContextMenu() async {
    if (!_initialized || _quitting) return;
    if (!Platform.isMacOS) {
      await trayManager.popUpContextMenu();
      return;
    }
    if (_macosMenuPresenting) return;

    // Keep one snapshot for the native popup call. Status polling must not
    // replace its item IDs while the system is delivering menu actions.
    _macosMenuPresenting = true;
    try {
      await _publishContextMenu();
      if (_initialized && !_quitting) await trayManager.popUpContextMenu();
    } catch (error) {
      debugPrint('Failed to open P2WLAN tray menu: $error');
    } finally {
      _macosMenuPresenting = false;
      if (_initialized && !_quitting) unawaited(_queueMenuUpdate());
    }
  }

  Future<void> _updateDesktopWindowIndicators(String title) async {
    final shouldUpdateTitle = _lastDesktopTitle != title;
    final shouldClearMacosDockBadge =
        Platform.isMacOS && !_macosDockBadgeCleared;
    if (!shouldUpdateTitle && !shouldClearMacosDockBadge) return;

    try {
      await DesktopWindowOperations.run(() async {
        if (shouldUpdateTitle) {
          await windowManager.setTitle(title);
          _lastDesktopTitle = title;
        }
        if (shouldClearMacosDockBadge) {
          // Do not show live metrics as a red macOS Dock badge. Calling this
          // once also clears a badge written by an older client version.
          await windowManager.setBadgeLabel();
          _macosDockBadgeCleared = true;
        }
      });
    } catch (error) {
      if (shouldUpdateTitle) {
        debugPrint('Failed to update P2WLAN taskbar title: $error');
      }
      if (shouldClearMacosDockBadge) {
        debugPrint('Failed to update P2WLAN Dock badge: $error');
      }
    }
  }

  Future<void> _updateTrayIcon({bool force = false}) async {
    final asset = trayIconAssetForTesting();
    if (!force && _lastTrayIconAsset == asset) return;
    try {
      _trace('tray.setIcon.begin asset=$asset');
      await trayManager.setIcon(
        asset,
        isTemplate: trayIconUsesTemplateForTesting(),
        iconSize: Platform.isMacOS ? _macosTrayIconSize : 18,
      );
      _lastTrayIconAsset = asset;
      _trace('tray.setIcon.end');
    } catch (error) {
      _trace('tray.setIcon.error ${error.runtimeType}: $error');
      debugPrint('Failed to update P2WLAN tray icon $asset: $error');
    }
  }

  @visibleForTesting
  Menu buildMenuForTesting() {
    final strings = AppStrings.fromCode(settingsStore.settings.languageCode);
    final snapshot = statusStore.snapshot;
    final daemonReachable =
        statusStore.daemonReachable || statusStore.parallelRooms.hasSessions;
    final busy = statusStore.daemonBusy || statusStore.parallelRooms.busy;
    final offerPersonalStart =
        statusStore.parallelRooms.hasSessions &&
        statusStore.canStartPersonalNetwork;
    final primaryControlLabel = busy
        ? strings.daemonWorking
        : daemonReachable
        ? strings.stopP2wlan
        : strings.startP2wlan;

    return Menu(
      items: [
        MenuItem(
          label: strings.openConsole,
          onClick: (_) => unawaited(_showWindow()),
        ),
        MenuItem(
          label: primaryControlLabel,
          disabled:
              busy ||
              (!daemonReachable && !statusStore.canStartPersonalNetwork),
          onClick: (_) {
            if (statusStore.daemonBusy || statusStore.parallelRooms.busy) {
              return;
            }
            final running =
                statusStore.daemonReachable ||
                statusStore.parallelRooms.hasSessions;
            if (running != daemonReachable) return;
            unawaited(running ? _stopDaemon() : _startDaemon());
          },
        ),
        if (offerPersonalStart)
          MenuItem(
            label: strings.homeStartPersonalNetwork,
            disabled: busy,
            onClick: (_) => unawaited(_startDaemon()),
          ),
        MenuItem(
          label: strings.refreshNow,
          disabled: busy || statusStore.refreshActivityVisible,
          onClick: (_) => unawaited(statusStore.refresh()),
        ),
        MenuItem.separator(),
        MenuItem(label: strings.devices, disabled: true),
        ..._deviceItems(strings, snapshot),
        for (final entry in statusStore.parallelRooms.sessions.values)
          _roomMenuItem(strings, entry, busy: busy),
        MenuItem.separator(),
        MenuItem(
          label: strings.openLogs,
          onClick: (_) => unawaited(_openLogDirectory()),
        ),
        MenuItem(
          label: strings.quitP2wlan,
          onClick: (_) => unawaited(_quitApp()),
        ),
      ],
    );
  }

  MenuItem _roomMenuItem(
    AppStrings strings,
    ParallelRoomSession entry, {
    required bool busy,
  }) {
    final id = entry.plan.room.id;
    final revision = entry.revision;
    return MenuItem(
      label:
          '${entry.plan.room.name} · ${entry.snapshot?.virtualIp ?? entry.plan.room.cidr} · ${entry.phase.name}',
      submenu: Menu(
        items: [
          MenuItem(
            label: strings.trayDisconnectRoom,
            disabled: busy,
            onClick: (_) {
              final current = statusStore.parallelRooms.sessions[id];
              if (!identical(current, entry) ||
                  current?.revision != revision ||
                  statusStore.daemonBusy ||
                  statusStore.parallelRooms.busy) {
                return;
              }
              unawaited(statusStore.parallelRooms.disconnect(id));
            },
          ),
        ],
      ),
    );
  }

  String _statusLabel(AppStrings strings) {
    if (statusStore.daemonBusy || statusStore.parallelRooms.busy) {
      return strings.daemonWorking;
    }
    final runningRooms = statusStore.parallelRooms.sessions.values
        .where((entry) => entry.phase == RoomConnectionPhase.running)
        .length;
    if (runningRooms > 0) {
      return strings.trayParallelRoomsConnected(runningRooms);
    }
    if (statusStore.parallelRooms.hasSessions) return strings.degraded;
    if (statusStore.snapshotStale) return strings.stale;
    if (!statusStore.daemonReachable) return strings.offline;
    final health = statusStore.snapshot?.health.status;
    if (health == null || health.isEmpty) return strings.degraded;
    return strings.healthStatusLabel(health);
  }

  @visibleForTesting
  String trayIconAssetForTesting() {
    if (!Platform.isMacOS) {
      return Platform.isWindows ? _windowsTrayIconAsset : _linuxTrayIconAsset;
    }
    if (statusStore.daemonBusy || statusStore.parallelRooms.busy) {
      return _macosBusyIconAsset;
    }
    if (statusStore.parallelRooms.hasSessions) {
      final entries = statusStore.parallelRooms.sessions.values;
      return entries.isNotEmpty &&
              entries.every(
                (entry) => entry.phase == RoomConnectionPhase.running,
              )
          ? _macosOnIconAsset
          : _macosAttentionIconAsset;
    }
    if (statusStore.snapshotStale) return _macosAttentionIconAsset;
    if (!statusStore.daemonReachable) return _macosOffIconAsset;
    final health = statusStore.snapshot?.health.status.toLowerCase();
    if (health == 'healthy') return _macosOnIconAsset;
    return _macosAttentionIconAsset;
  }

  @visibleForTesting
  bool trayIconUsesTemplateForTesting() => Platform.isMacOS;

  @visibleForTesting
  String desktopVisibleTitleForTesting() {
    // Keep the stable app title for the Dock/window. The macOS menu-bar item
    // intentionally uses trayMenuBarTitleForTesting() and stays icon-only;
    // connection metrics remain available in the console.
    return Platform.isMacOS ? p2wlanAppName : trayTitleForTesting();
  }

  @visibleForTesting
  String trayMenuBarTitleForTesting() {
    // Keep the macOS status item icon-only. AppKit's status-item tooltip
    // is suppressed independently; the Dock/window title remains P2WLAN.
    return Platform.isMacOS ? '' : desktopVisibleTitleForTesting();
  }

  @visibleForTesting
  String desktopVisibleBadgeForTesting() {
    // A live latency/speed badge is also connection information in the Dock.
    // Returning an empty value clears badges left by older client versions.
    return Platform.isMacOS ? '' : dockBadgeForTesting();
  }

  @visibleForTesting
  String trayTitleForTesting() {
    final snapshot = _metricsSnapshot;
    if (snapshot == null) return p2wlanAppName;
    return '$p2wlanAppName · ${formatLatency(_averageLatency(snapshot))} · ${formatTransferRate(_aggregateSpeed(snapshot))}';
  }

  @visibleForTesting
  String dockBadgeForTesting() {
    final snapshot = _metricsSnapshot;
    if (snapshot == null) return '';
    final latency = _averageLatency(snapshot);
    final speed = _aggregateSpeed(snapshot);
    if (latency == null && speed == null) return '';
    final latencyLabel = latency == null ? '—' : '${latency}ms';
    final speedLabel = speed == null
        ? '—'
        : formatTransferRate(speed).replaceAll(' ', '');
    return '$latencyLabel/$speedLabel';
  }

  DiagnosticsSnapshot? get _metricsSnapshot {
    if (!statusStore.daemonReachable || statusStore.snapshotStale) return null;
    return statusStore.snapshot;
  }

  int? _averageLatency(DiagnosticsSnapshot? snapshot) {
    if (snapshot == null) return null;
    final latencies = [
      for (final peer in snapshot.peers)
        if (peer.online && peer.latencyMs != null) peer.latencyMs!,
    ];
    if (latencies.isEmpty) return null;
    final total = latencies.fold<int>(0, (sum, value) => sum + value);
    return (total / latencies.length).round();
  }

  int? _aggregateSpeed(DiagnosticsSnapshot? snapshot) {
    if (snapshot == null) return null;
    var total = 0;
    var hasSample = false;
    for (final peer in snapshot.peers) {
      if (!peer.online) continue;
      final rate = statusStore.peerTransferRatesBytesPerSecond[peer.nodeId];
      if (rate == null) continue;
      total += rate;
      hasSample = true;
    }
    return hasSample ? total : null;
  }

  List<MenuItem> _deviceItems(
    AppStrings strings,
    DiagnosticsSnapshot? snapshot,
  ) {
    final peers = statusStore
        .stablePeerOrder(snapshot?.peers ?? const <PeerSnapshot>[])
        .where((peer) => peer.online && peer.path != 'offline')
        .toList(growable: false);
    if (peers.isEmpty) {
      return [MenuItem(label: strings.noOnlineDevices, disabled: true)];
    }
    return [
      for (final peer in peers)
        MenuItem(
          label: _peerLabel(strings, peer),
          onClick: (_) => unawaited(_copyPeerIp(peer.virtualIp)),
        ),
    ];
  }

  String _peerLabel(AppStrings strings, PeerSnapshot peer) {
    final ip = peer.virtualIp.trim().isEmpty ? '—' : peer.virtualIp.trim();
    final path = peer.path;
    // Native menu backends do not consistently render per-item images.
    // Keep the localized path as text rather than using emoji as its icon.
    return '${strings.pathLabel(path)} · ${peer.displayName} · $ip';
  }

  Future<void> _showWindow() async {
    if (!isSupported) return;
    await DesktopWindowOperations.run(() async {
      if (Platform.isMacOS) {
        await _macosWindow.invokeMethod<void>('reopen');
        return;
      }
      if (!Platform.isWindows) {
        await windowManager.setSkipTaskbar(false);
      }
      await windowManager.show();
      if (await windowManager.isMinimized()) {
        await windowManager.restore();
      }
      await windowManager.focus();
    });
    onWindowShown?.call();
  }

  Future<void> _hideWindow() async {
    if (!isSupported) return;
    await DesktopWindowOperations.run(() async {
      if (Platform.isMacOS) {
        await _macosWindow.invokeMethod<void>('hide');
        return;
      }
      await windowManager.hide();
      if (!Platform.isWindows) {
        await windowManager.setSkipTaskbar(true);
      }
    });
  }

  Future<void> _startDaemon() async {
    await _showWindow();
    await statusStore.startPersonalNetwork();
  }

  Future<DaemonCommandResult> _stopDaemon() {
    final existing = _stopDaemonFuture;
    if (existing != null) return existing;

    final future = statusStore.stopDaemon();
    _stopDaemonFuture = future;
    future.whenComplete(() {
      if (identical(_stopDaemonFuture, future)) {
        _stopDaemonFuture = null;
      }
    });
    return future;
  }

  Future<DaemonCommandResult> _stopDaemonForQuit() {
    final existing = _stopDaemonFuture;
    if (existing != null) return existing;
    return _stopDaemonForQuitAfterExternalCommand();
  }

  Future<DaemonCommandResult> _stopDaemonForQuitAfterExternalCommand() async {
    await _waitForExternalDaemonCommand();
    final existing = _stopDaemonFuture;
    if (existing != null) return existing;
    if (!statusStore.daemonBusy &&
        !statusStore.daemonReachable &&
        !statusStore.parallelRooms.hasSessions) {
      return _alreadyStoppedResult;
    }

    final result = await _stopDaemon();
    if (!result.ok &&
        !statusStore.daemonReachable &&
        !statusStore.parallelRooms.hasSessions) {
      return _alreadyStoppedResult;
    }
    return result;
  }

  Future<void> _waitForExternalDaemonCommand() async {
    if (!statusStore.daemonBusy) return;
    final deadline = DateTime.now().add(_quitBusyTimeout);
    while (statusStore.daemonBusy && DateTime.now().isBefore(deadline)) {
      await Future<void>.delayed(_quitBusyPollInterval);
    }
  }

  @visibleForTesting
  Future<DaemonCommandResult> stopDaemonForTesting() => _stopDaemon();

  @visibleForTesting
  Future<DaemonCommandResult> stopDaemonForQuitForTesting() {
    return _stopDaemonForQuit();
  }

  /// Exercise the packaged tray quit path from the Windows release harness.
  /// The harness starts the app without a virtual adapter; `_quitApp` must
  /// still tear down the tray/window and exit without trying to force-kill a
  /// nonexistent daemon.
  Future<void> quitForLifecycleTest() => _quitApp();

  Future<void> _copyPeerIp(String virtualIp) async {
    final value = virtualIp.trim();
    if (value.isEmpty) return;
    await Clipboard.setData(ClipboardData(text: value));
  }

  Future<void> _openLogDirectory() async {
    final dir = _defaultLogDir();
    await dir.create(recursive: true);
    if (Platform.isMacOS) {
      await Process.start('open', [dir.path]);
    } else if (Platform.isWindows) {
      await Process.start('explorer', [dir.path]);
    } else {
      await Process.start('xdg-open', [dir.path]);
    }
  }

  Future<void> _quitApp() {
    final existing = _quitFuture;
    if (existing != null) return existing;

    final future = _performQuit();
    _quitFuture = future;
    future.then<void>(
      (_) {
        if (!_quitting && identical(_quitFuture, future)) {
          _quitFuture = null;
        }
      },
      onError: (Object _, StackTrace _) {
        if (identical(_quitFuture, future)) _quitFuture = null;
      },
    );
    return future;
  }

  Future<void> _performQuit() async {
    if (_quitting || _releasingUi) return;
    _quitting = true;
    try {
      final stopResult = await _stopDaemonForQuit();
      if (!stopResult.ok) {
        _quitting = false;
        await _showWindow();
        await _updateMenu();
        return;
      }
      await beforeQuit?.call();
      await _destroyTrayWindowAndExit();
    } catch (_) {
      _quitting = false;
      rethrow;
    }
  }

  @visibleForTesting
  Future<void> releaseUiForTesting() => _releaseUiToLiteTray();

  LiteTrayHandoffState _currentHandoffState() {
    final app = handoffState?.call() ?? const LiteTrayHandoffState();
    return LiteTrayHandoffState(
      notReady: app.notReady,
      sessionTransition:
          app.sessionTransition ||
          statusStore.sessionChanging ||
          statusStore.accountRequiresRestart,
      unsavedSettings: app.unsavedSettings,
      settingsBusy: app.settingsBusy,
      dialogOpen: app.dialogOpen,
      activeRoom:
          app.activeRoom ||
          statusStore.parallelRooms.hasSessions ||
          statusStore.parallelRooms.busy ||
          statusStore.parallelRooms.connectionsPaused,
      roomInvitation: app.roomInvitation,
      speedTest: app.speedTest || statusStore.speedTestRunning,
      update: app.update,
      permissionOrDaemon:
          app.permissionOrDaemon ||
          statusStore.daemonBusy ||
          statusStore.daemonStarting,
      statusUncertain:
          app.statusUncertain ||
          !statusStore.daemonReachable ||
          statusStore.snapshotStale ||
          statusStore.statusSnapshotTimedOut ||
          statusStore.primaryConfigurationPending,
      trayMenu: app.trayMenu || _macosMenuPresenting,
      handoffInProgress: app.handoffInProgress,
    );
  }

  Future<void> _fallbackLiteTray(LiteTrayHandoffFallbackReason reason) async {
    _trace('lite-tray.handoff.fallback ${reason.name}');
    try {
      onHandoffFallback?.call(reason);
    } catch (_) {
      // A notification failure must never block the conservative hide.
    }
    try {
      await _hideWindow();
    } catch (error) {
      _trace('lite-tray.handoff.hide-error ${error.runtimeType}');
    }
  }

  Future<void> _releaseUiToLiteTray() async {
    if (_quitting || _releasingUi) return;
    _releasingUi = true;
    var accepted = false;
    try {
      _trace('lite-tray.handoff.begin');
      final blocker = _currentHandoffState().blocker();
      if (blocker != null) {
        _trace('lite-tray.handoff.blocked ${blocker.name}');
        await _fallbackLiteTray(LiteTrayHandoffFallbackReason.blocked);
        return;
      }
      final result = await liteTrayHandoff.handoff();
      if (result != LiteTrayHandoffResult.accepted) {
        _trace('lite-tray.handoff.${result.name}');
        await _fallbackLiteTray(
          result == LiteTrayHandoffResult.rejected
              ? LiteTrayHandoffFallbackReason.rejected
              : LiteTrayHandoffFallbackReason.failed,
        );
        return;
      }
      accepted = true;
      _trace('lite-tray.handoff.accepted');
      // Work may have started while the channel call was awaiting. The helper
      // does not show its status item until this process exits, so aborting
      // here leaves the Flutter tray in place and lets the helper self-clean.
      final lateBlocker = _currentHandoffState().blocker();
      if (lateBlocker != null) {
        _trace('lite-tray.handoff.late-blocked ${lateBlocker.name}');
        await _fallbackLiteTray(LiteTrayHandoffFallbackReason.blocked);
        return;
      }
      _quitting = true;
      final outcome = await _finishLiteTrayExit();
      if (outcome != _LiteTrayExitOutcome.exiting) {
        _quitting = false;
        _trace('lite-tray.handoff.aborted ${outcome.name}');
        await _fallbackLiteTray(
          outcome == _LiteTrayExitOutcome.blocked
              ? LiteTrayHandoffFallbackReason.blocked
              : LiteTrayHandoffFallbackReason.failed,
        );
      }
    } catch (error) {
      _trace('lite-tray.handoff.error ${error.runtimeType}');
      if (accepted) {
        _quitting = false;
        _trace('lite-tray.handoff.exit-failed');
        try {
          onHandoffFallback?.call(LiteTrayHandoffFallbackReason.exitFailed);
        } catch (_) {}
      } else {
        await _fallbackLiteTray(LiteTrayHandoffFallbackReason.failed);
      }
    } finally {
      if (!_quitting) _releasingUi = false;
    }
  }

  Future<_LiteTrayExitOutcome> _finishLiteTrayExit() async {
    final watch = Stopwatch()..start();
    Duration remaining() {
      final left = cleanupDeadline - watch.elapsed;
      return left.isNegative ? Duration.zero : left;
    }

    final stepLimit = Duration(
      microseconds: cleanupDeadline.inMicroseconds ~/ 3,
    );
    Duration stepBudget() {
      final left = remaining();
      if (left <= Duration.zero) return Duration.zero;
      return left < stepLimit ? left : stepLimit;
    }

    _trace('lite-tray.handoff.flush.begin');
    try {
      final before = beforeReleaseUi;
      if (before != null) {
        final budget = stepBudget();
        if (budget > Duration.zero) {
          await before().timeout(
            budget,
            onTimeout: () {
              _trace('lite-tray.handoff.flush.timeout');
            },
          );
        } else {
          _trace('lite-tray.handoff.flush.timeout');
        }
      }
    } catch (error) {
      _trace('lite-tray.handoff.flush.error ${error.runtimeType}');
    }

    // Work may start while flushing; do not destroy the Flutter tray until
    // Native confirms a fresh-enough helper for the irreversible exit path.
    final flushBlocker = _currentHandoffState().blocker();
    if (flushBlocker != null) {
      _trace('lite-tray.handoff.late-blocked ${flushBlocker.name}');
      return _LiteTrayExitOutcome.blocked;
    }
    final revalidateBudget = remaining();
    if (revalidateBudget <= Duration.zero) {
      _trace('lite-tray.handoff.revalidate.timeout');
      return _LiteTrayExitOutcome.failed;
    }
    LiteTrayHandoffResult revalidated;
    try {
      revalidated = await liteTrayHandoff.handoff().timeout(
        revalidateBudget,
        onTimeout: () {
          _trace('lite-tray.handoff.revalidate.timeout');
          return LiteTrayHandoffResult.failed;
        },
      );
    } catch (error) {
      _trace('lite-tray.handoff.revalidate.error ${error.runtimeType}');
      return _LiteTrayExitOutcome.failed;
    }
    if (revalidated != LiteTrayHandoffResult.accepted) {
      _trace('lite-tray.handoff.revalidate.${revalidated.name}');
      return _LiteTrayExitOutcome.failed;
    }
    _trace('lite-tray.handoff.revalidate.accepted');
    final postRevalidateBlocker = _currentHandoffState().blocker();
    if (postRevalidateBlocker != null) {
      _trace('lite-tray.handoff.late-blocked ${postRevalidateBlocker.name}');
      return _LiteTrayExitOutcome.blocked;
    }

    _trace('lite-tray.handoff.tray-destroy.begin');
    try {
      final budget = stepBudget();
      if (budget > Duration.zero) {
        await dispose().timeout(
          budget,
          onTimeout: () {
            _trace('lite-tray.handoff.tray-destroy.timeout');
          },
        );
      } else {
        _trace('lite-tray.handoff.tray-destroy.timeout');
      }
    } catch (error) {
      _trace('lite-tray.handoff.tray-destroy.error ${error.runtimeType}');
    }
    _trace('lite-tray.handoff.tray-destroy.end');

    try {
      _trace('lite-tray.handoff.window-close.begin');
      final budget = stepBudget();
      if (budget > Duration.zero) {
        await DesktopWindowOperations.run(() async {
          await windowManager.setPreventClose(false);
          if (Platform.isMacOS) {
            await windowManager.destroy();
          } else {
            await windowManager.close();
          }
        }).timeout(
          budget,
          onTimeout: () {
            _trace('lite-tray.handoff.window-close.timeout');
          },
        );
      } else {
        _trace('lite-tray.handoff.window-close.timeout');
      }
      _trace('lite-tray.handoff.window-close.end');
    } catch (error) {
      _trace('lite-tray.handoff.window-close.error ${error.runtimeType}');
    }
    final exitProcess = exitUiProcess;
    if (exitProcess != null) {
      await exitProcess();
      return _LiteTrayExitOutcome.exiting;
    }
    _trace('lite-tray.handoff.process-exit');
    exit(0);
  }

  Future<void> _destroyTrayWindowAndExit() async {
    // This also makes any Widget.dispose during engine shutdown return the
    // same Future. The tray plugin must receive exactly one destroy call per
    // controller lifetime.
    await dispose();
    _trace('window.close.begin');
    await DesktopWindowOperations.run(() async {
      await windowManager.setPreventClose(false);
      if (Platform.isMacOS) {
        // With the tray enabled, AppDelegate intentionally keeps the app alive
        // after its last window closes. Explicit Quit must terminate NSApp;
        // window.close() only removes the window and leaves an invisible app.
        // The daemon and all room runtimes have already stopped above.
        _trace('application.terminate.begin');
        await windowManager.destroy();
      } else {
        await windowManager.close();
      }
    });
    _trace('window.close.end');
  }

  void _trace(String event) => writeDesktopTrayLifecycleTrace(event);

  Directory _defaultLogDir() {
    if (Platform.isMacOS) {
      final home = Platform.environment['HOME'];
      if (home != null && home.isNotEmpty) {
        return Directory('$home/Library/Logs/p2wlan');
      }
    }
    if (Platform.isWindows) {
      final localAppData = Platform.environment['LOCALAPPDATA'];
      if (localAppData != null && localAppData.isNotEmpty) {
        return Directory('$localAppData\\p2wlan\\logs');
      }
    }
    final home = Platform.environment['HOME'];
    if (home != null && home.isNotEmpty) {
      return Directory('$home/.local/state/p2wlan');
    }
    return Directory(
      '${Directory.systemTemp.path}${Platform.pathSeparator}p2wlan',
    );
  }
}
