import 'dart:async';

import 'package:flutter/services.dart';

const liteTrayChannelName = 'p2wlan/lite_tray';
const liteTrayHandoffMethod = 'handoff';

/// Native bounds its launch/reply path below this value (3s work plus a
/// bounded failure cleanup and response guard); Flutter waits long enough to
/// receive the native failure instead of abandoning a late accepted helper.
const liteTrayHandoffTimeout = Duration(seconds: 6);

/// Total budget for the post-accept cleanup/revalidation path. Native only
/// returns an already-accepted helper when its conservative remaining grace is
/// at least 3.5s, leaving margin above this 3s deadline.
const liteTrayCleanupDeadline = Duration(seconds: 3);

/// Stable, non-localized reasons for refusing or aborting a UI handoff.
enum LiteTrayHandoffBlocker {
  notReady,
  sessionTransition,
  unsavedSettings,
  settingsBusy,
  dialogOpen,
  activeRoom,
  roomInvitation,
  speedTest,
  update,
  permissionOrDaemon,
  statusUncertain,
  trayMenu,
  handoffInProgress,
}

/// Stable fallback reasons used to select user-visible but generic copy.
enum LiteTrayHandoffFallbackReason { blocked, rejected, failed, exitFailed }

enum LiteTrayHandoffResult { accepted, rejected, failed }

/// Snapshot of Flutter-owned work that requires the UI lifecycle to remain up.
class LiteTrayHandoffState {
  const LiteTrayHandoffState({
    this.notReady = false,
    this.sessionTransition = false,
    this.unsavedSettings = false,
    this.settingsBusy = false,
    this.dialogOpen = false,
    this.activeRoom = false,
    this.roomInvitation = false,
    this.speedTest = false,
    this.update = false,
    this.permissionOrDaemon = false,
    this.statusUncertain = false,
    this.trayMenu = false,
    this.handoffInProgress = false,
  });

  final bool notReady;
  final bool sessionTransition;
  final bool unsavedSettings;
  final bool settingsBusy;
  final bool dialogOpen;
  final bool activeRoom;
  final bool roomInvitation;
  final bool speedTest;
  final bool update;
  final bool permissionOrDaemon;
  final bool statusUncertain;
  final bool trayMenu;
  final bool handoffInProgress;

  LiteTrayHandoffBlocker? blocker() {
    if (handoffInProgress) return LiteTrayHandoffBlocker.handoffInProgress;
    if (trayMenu) return LiteTrayHandoffBlocker.trayMenu;
    if (notReady) return LiteTrayHandoffBlocker.notReady;
    if (sessionTransition) {
      return LiteTrayHandoffBlocker.sessionTransition;
    }
    if (permissionOrDaemon) {
      return LiteTrayHandoffBlocker.permissionOrDaemon;
    }
    if (activeRoom) return LiteTrayHandoffBlocker.activeRoom;
    if (roomInvitation) return LiteTrayHandoffBlocker.roomInvitation;
    if (speedTest) return LiteTrayHandoffBlocker.speedTest;
    if (update) return LiteTrayHandoffBlocker.update;
    if (statusUncertain) return LiteTrayHandoffBlocker.statusUncertain;
    if (unsavedSettings) return LiteTrayHandoffBlocker.unsavedSettings;
    if (settingsBusy) return LiteTrayHandoffBlocker.settingsBusy;
    if (dialogOpen) return LiteTrayHandoffBlocker.dialogOpen;
    return null;
  }
}

/// Single bounded call to the native helper's `handoff` method.
class DesktopLiteTrayHandoff {
  const DesktopLiteTrayHandoff({
    this.channel = const MethodChannel(liteTrayChannelName),
    this.timeout = liteTrayHandoffTimeout,
  });

  final MethodChannel channel;
  final Duration timeout;

  Future<LiteTrayHandoffResult> handoff() async {
    try {
      final result = await channel
          .invokeMethod<bool>(liteTrayHandoffMethod)
          .timeout(timeout);
      return result == true
          ? LiteTrayHandoffResult.accepted
          : LiteTrayHandoffResult.rejected;
    } on MissingPluginException {
      return LiteTrayHandoffResult.failed;
    } on PlatformException {
      return LiteTrayHandoffResult.failed;
    } on TimeoutException {
      return LiteTrayHandoffResult.failed;
    } catch (_) {
      return LiteTrayHandoffResult.failed;
    }
  }
}
