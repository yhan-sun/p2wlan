import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:p2wlan_flutter_client/app/desktop_tray_controller.dart';
import 'package:p2wlan_flutter_client/app/lite_tray_handoff.dart';
import 'package:p2wlan_flutter_client/core/api/diagnostics_api.dart';
import 'package:p2wlan_flutter_client/core/daemon/daemon_controller.dart';
import 'package:p2wlan_flutter_client/core/models/diagnostics_models.dart';
import 'package:p2wlan_flutter_client/core/security/secure_token_repository.dart';
import 'package:p2wlan_flutter_client/core/state/settings_store.dart';
import 'package:p2wlan_flutter_client/core/state/status_store.dart';

import 'ui_c_review_helpers.dart';

const _macosHideCall = 'p2wlan/macos_window.hide';
const _windowManagerHideCall = 'window_manager.hide';
const _windowManagerDestroyCall = 'window_manager.destroy';
const _windowManagerCloseCall = 'window_manager.close';
const _windowManagerSkipTaskbarCall = 'window_manager.setSkipTaskbar';
const _windowManagerPreventCloseCall = 'window_manager.setPreventClose';

String get _platformHideCall =>
    Platform.isMacOS ? _macosHideCall : _windowManagerHideCall;
String get _otherPlatformHideCall =>
    Platform.isMacOS ? _windowManagerHideCall : _macosHideCall;
String get _platformWindowTeardownCall =>
    Platform.isMacOS ? _windowManagerDestroyCall : _windowManagerCloseCall;
String get _otherPlatformWindowTeardownCall =>
    Platform.isMacOS ? _windowManagerCloseCall : _windowManagerDestroyCall;

void _expectPlatformHide(List<String> calls) {
  expect(calls, contains(_platformHideCall));
  expect(calls, isNot(contains(_otherPlatformHideCall)));
  if (Platform.isMacOS || Platform.isWindows) {
    expect(calls, isNot(contains(_windowManagerSkipTaskbarCall)));
  } else {
    expect(calls, contains(_windowManagerSkipTaskbarCall));
    expect(
      calls.indexOf(_windowManagerHideCall),
      lessThan(calls.indexOf(_windowManagerSkipTaskbarCall)),
    );
  }
}

void _expectNoHide(List<String> calls) {
  expect(calls, isNot(contains(_macosHideCall)));
  expect(calls, isNot(contains(_windowManagerHideCall)));
  expect(calls, isNot(contains(_windowManagerSkipTaskbarCall)));
}

void _expectPlatformWindowTeardown(List<String> calls) {
  expect(calls, contains('tray_manager.destroy'));
  expect(calls, contains(_windowManagerPreventCloseCall));
  expect(calls, contains(_platformWindowTeardownCall));
  expect(calls, isNot(contains(_otherPlatformWindowTeardownCall)));
  expect(
    calls.indexOf(_windowManagerPreventCloseCall),
    lessThan(calls.indexOf(_platformWindowTeardownCall)),
  );
}

void _expectNoWindowTeardown(List<String> calls) {
  expect(calls, isNot(contains('tray_manager.destroy')));
  expect(calls, isNot(contains(_windowManagerDestroyCall)));
  expect(calls, isNot(contains(_windowManagerCloseCall)));
  expect(calls, isNot(contains('exit')));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'release-ui close behavior is preserved by model and settings store',
    () {
      expect(normalizeCloseBehavior('release-ui'), 'release-ui');
      final settings = AppSettings(closeBehavior: 'release-ui');
      expect(settings.closeBehavior, 'release-ui');
      expect(
        AppSettings.fromJson(settings.toJson()).closeBehavior,
        'release-ui',
      );
      expect(defaultCloseBehavior, 'keep-running');
      expect(normalizeCloseBehavior('invalid'), 'keep-running');
    },
  );

  test(
    'close action keeps default hide and stop-and-quit and gates release-ui',
    () {
      expect(
        DesktopTrayController.closeActionForPlatform(
          'keep-running',
          isMacOS: true,
        ),
        'hide',
      );
      expect(
        DesktopTrayController.closeActionForPlatform(
          'stop-and-quit',
          isMacOS: true,
        ),
        'quit',
      );
      expect(
        DesktopTrayController.closeActionForPlatform(
          'release-ui',
          isMacOS: true,
        ),
        'release-ui',
      );
      expect(
        DesktopTrayController.closeActionForPlatform(
          'release-ui',
          isMacOS: false,
        ),
        'hide',
      );
    },
  );

  test('handoff state reports every blocking reason', () {
    const cases = <LiteTrayHandoffState, LiteTrayHandoffBlocker>{
      LiteTrayHandoffState(handoffInProgress: true):
          LiteTrayHandoffBlocker.handoffInProgress,
      LiteTrayHandoffState(trayMenu: true): LiteTrayHandoffBlocker.trayMenu,
      LiteTrayHandoffState(notReady: true): LiteTrayHandoffBlocker.notReady,
      LiteTrayHandoffState(sessionTransition: true):
          LiteTrayHandoffBlocker.sessionTransition,
      LiteTrayHandoffState(permissionOrDaemon: true):
          LiteTrayHandoffBlocker.permissionOrDaemon,
      LiteTrayHandoffState(activeRoom: true): LiteTrayHandoffBlocker.activeRoom,
      LiteTrayHandoffState(roomInvitation: true):
          LiteTrayHandoffBlocker.roomInvitation,
      LiteTrayHandoffState(speedTest: true): LiteTrayHandoffBlocker.speedTest,
      LiteTrayHandoffState(update: true): LiteTrayHandoffBlocker.update,
      LiteTrayHandoffState(statusUncertain: true):
          LiteTrayHandoffBlocker.statusUncertain,
      LiteTrayHandoffState(unsavedSettings: true):
          LiteTrayHandoffBlocker.unsavedSettings,
      LiteTrayHandoffState(settingsBusy: true):
          LiteTrayHandoffBlocker.settingsBusy,
      LiteTrayHandoffState(dialogOpen: true): LiteTrayHandoffBlocker.dialogOpen,
    };
    for (final entry in cases.entries) {
      expect(entry.key.blocker(), entry.value);
    }
    expect(const LiteTrayHandoffState().blocker(), isNull);
  });

  test(
    'DesktopLiteTrayHandoff sends no arguments and maps native results',
    () async {
      const channel = MethodChannel(liteTrayChannelName);
      final calls = <MethodCall>[];
      var result = true;
      Object? error;
      final binding = TestWidgetsFlutterBinding.instance;
      binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
        call,
      ) async {
        calls.add(call);
        final failure = error;
        if (failure != null) throw failure;
        return result;
      });
      addTearDown(
        () => binding.defaultBinaryMessenger.setMockMethodCallHandler(
          channel,
          null,
        ),
      );
      const handoff = DesktopLiteTrayHandoff();
      expect(await handoff.handoff(), LiteTrayHandoffResult.accepted);
      expect(calls.single.method, 'handoff');
      expect(calls.single.arguments, isNull);
      result = false;
      expect(await handoff.handoff(), LiteTrayHandoffResult.rejected);
      error = PlatformException(code: 'handoff_helper_missing');
      expect(await handoff.handoff(), LiteTrayHandoffResult.failed);
      error = MissingPluginException('missing');
      expect(await handoff.handoff(), LiteTrayHandoffResult.failed);

      const missing = DesktopLiteTrayHandoff(
        channel: MethodChannel('p2wlan/lite_tray_test_missing'),
      );
      expect(await missing.handoff(), LiteTrayHandoffResult.failed);
    },
  );

  test(
    'handoff timeout covers native bounded budget and cleanup fits grace',
    () {
      const handoff = DesktopLiteTrayHandoff();
      expect(handoff.timeout, liteTrayHandoffTimeout);
      expect(liteTrayHandoffTimeout, const Duration(seconds: 6));
      expect(liteTrayCleanupDeadline, const Duration(seconds: 3));
      expect(
        liteTrayHandoffTimeout,
        greaterThan(liteTrayCleanupDeadline),
        reason: 'native cleanup failures must reach Flutter before timeout',
      );
    },
  );

  test('DesktopLiteTrayHandoff fails closed on timeout', () async {
    const channel = MethodChannel('p2wlan/lite_tray_test_timeout');
    final pending = Completer<bool>();
    final binding = TestWidgetsFlutterBinding.instance;
    binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (call) {
      return pending.future;
    });
    addTearDown(() async {
      pending.complete(false);
      binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, null);
    });
    const handoff = DesktopLiteTrayHandoff(
      channel: channel,
      timeout: Duration(milliseconds: 30),
    );
    expect(await handoff.handoff(), LiteTrayHandoffResult.failed);
  });

  test('accepted handoff destroys the Flutter tray, flushes, and exits UI without stopping network', () async {
    final h = await _Harness.create();
    await h.controller.initialize();
    h.clear();
    await h.controller.releaseUiForTesting();
    expect(h.liteCalls, hasLength(2));
    for (final call in h.liteCalls) {
      expect(call.method, 'handoff');
      expect(call.arguments, isNull);
    }
    expect(h.calls, contains('beforeReleaseUi'));
    expect(h.calls.last, 'exit');
    _expectPlatformWindowTeardown(h.calls);
    _expectNoHide(h.calls);
    expect(
      h.calls.indexOf('beforeReleaseUi'),
      lessThan(h.calls.indexOf('tray_manager.destroy')),
    );
    expect(
      h.calls.indexOf('tray_manager.destroy'),
      lessThan(h.calls.indexOf(_platformWindowTeardownCall)),
    );
    expect(
      h.calls.indexOf(_platformWindowTeardownCall),
      lessThan(h.calls.indexOf('exit')),
    );
    expect(h.calls, isNot(contains('beforeQuit')));
    expect(h.daemon.stops, 0);
    expect(h.daemon.starts, 0);
  });

  test('rejected handoff hides and reports without destroying UI or stopping network', () async {
    final h = await _Harness.create(handoff: (call) async => false);
    await h.controller.initialize();
    h.clear();
    await h.controller.releaseUiForTesting();
    _expectPlatformHide(h.calls);
    _expectNoWindowTeardown(h.calls);
    expect(h.calls, isNot(contains('beforeReleaseUi')));
    expect(h.fallbackReasons, [LiteTrayHandoffFallbackReason.rejected]);
    expect(h.daemon.stops, 0);
  });

  test('native error hides and reports; a later close can retry', () async {
    var reject = true;
    final h = await _Harness.create(
      handoff: (call) async {
        if (reject) {
          throw PlatformException(code: 'handoff_helper_missing');
        }
        return true;
      },
    );
    await h.controller.initialize();
    h.clear();
    await h.controller.releaseUiForTesting();
    expect(h.fallbackReasons, [LiteTrayHandoffFallbackReason.failed]);
    _expectPlatformHide(h.calls);
    _expectNoWindowTeardown(h.calls);
    expect(h.daemon.stops, 0);
    h.clear();
    reject = false;
    await h.controller.releaseUiForTesting();
    expect(h.calls, contains('exit'));
    _expectPlatformWindowTeardown(h.calls);
    _expectNoHide(h.calls);
  });

  test('unsafe state never calls handoff and conservatively hides', () async {
    final h = await _Harness.create(
      handoffState: () => const LiteTrayHandoffState(unsavedSettings: true),
    );
    await h.controller.initialize();
    h.clear();
    await h.controller.releaseUiForTesting();
    expect(h.liteCalls, isEmpty);
    expect(h.fallbackReasons, [LiteTrayHandoffFallbackReason.blocked]);
    _expectPlatformHide(h.calls);
    _expectNoWindowTeardown(h.calls);
    expect(h.daemon.stops, 0);
  });

  for (final entry in <String, LiteTrayHandoffState>{
    'active room': const LiteTrayHandoffState(activeRoom: true),
    'speed test': const LiteTrayHandoffState(speedTest: true),
    'update': const LiteTrayHandoffState(update: true),
    'permission operation': const LiteTrayHandoffState(
      permissionOrDaemon: true,
    ),
    'session transition': const LiteTrayHandoffState(sessionTransition: true),
    'open dialog': const LiteTrayHandoffState(dialogOpen: true),
    'room invitation': const LiteTrayHandoffState(roomInvitation: true),
    'status uncertain': const LiteTrayHandoffState(statusUncertain: true),
    'settings busy': const LiteTrayHandoffState(settingsBusy: true),
  }.entries) {
    test('${entry.key} blocks handoff before invoking channel', () async {
      final h = await _Harness.create(handoffState: () => entry.value);
      await h.controller.initialize();
      h.clear();
      await h.controller.releaseUiForTesting();
      expect(h.liteCalls, isEmpty);
      expect(h.fallbackReasons, [LiteTrayHandoffFallbackReason.blocked]);
      _expectPlatformHide(h.calls);
      _expectNoWindowTeardown(h.calls);
      expect(h.daemon.stops, 0);
    });
  }

  test('work started during handoff aborts exit and restores the Flutter tray flow', () async {
    var checks = 0;
    final h = await _Harness.create(
      handoff: (call) async => true,
      handoffState: () {
        checks += 1;
        return LiteTrayHandoffState(speedTest: checks > 1);
      },
    );
    await h.controller.initialize();
    h.clear();
    await h.controller.releaseUiForTesting();
    expect(checks, greaterThanOrEqualTo(2));
    expect(h.liteCalls, hasLength(1));
    expect(h.fallbackReasons, [LiteTrayHandoffFallbackReason.blocked]);
    _expectPlatformHide(h.calls);
    _expectNoWindowTeardown(h.calls);
    expect(h.daemon.stops, 0);
  });

  test('concurrent close attempts share one single-flight handoff', () async {
    final pending = Completer<bool>();
    final h = await _Harness.create(handoff: (call) => pending.future);
    await h.controller.initialize();
    h.clear();
    final first = h.controller.releaseUiForTesting();
    final second = h.controller.releaseUiForTesting();
    await Future<void>.delayed(Duration.zero);
    expect(h.liteCalls, hasLength(1));
    pending.complete(true);
    await Future.wait([first, second]);
    expect(h.liteCalls, hasLength(2));
    expect(h.calls.where((c) => c == 'exit'), hasLength(1));
    expect(h.calls.where((c) => c == 'tray_manager.destroy'), hasLength(1));
    expect(
      h.calls.where((c) => c == _platformWindowTeardownCall),
      hasLength(1),
    );
    expect(h.calls, isNot(contains(_otherPlatformWindowTeardownCall)));
    expect(h.daemon.stops, 0);
  });

  test(
    'accepted handoff revalidates helper before teardown and aborts on failure',
    () async {
      var calls = 0;
      final h = await _Harness.create(
        handoff: (call) async {
          calls += 1;
          return calls == 1;
        },
      );
      await h.controller.initialize();
      h.clear();
      await h.controller.releaseUiForTesting();
      expect(h.liteCalls, hasLength(2));
      expect(h.calls, contains('beforeReleaseUi'));
      _expectPlatformHide(h.calls);
      _expectNoWindowTeardown(h.calls);
      expect(h.fallbackReasons, [LiteTrayHandoffFallbackReason.failed]);
      expect(h.daemon.stops, 0);
      expect(h.daemon.starts, 0);
    },
  );

  test('late blocker after helper revalidation aborts exit safely', () async {
    var checks = 0;
    final h = await _Harness.create(
      handoff: (call) async => true,
      handoffState: () {
        checks += 1;
        return LiteTrayHandoffState(speedTest: checks == 4);
      },
    );
    await h.controller.initialize();
    h.clear();
    await h.controller.releaseUiForTesting();
    expect(checks, greaterThanOrEqualTo(4));
    expect(h.liteCalls, hasLength(2));
    _expectPlatformHide(h.calls);
    _expectNoWindowTeardown(h.calls);
    expect(h.fallbackReasons, [LiteTrayHandoffFallbackReason.blocked]);
    expect(h.daemon.stops, 0);
  });

  test('late-block retry rejected by native keeps Flutter tray safe', () async {
    var checks = 0;
    var handoffs = 0;
    final h = await _Harness.create(
      handoff: (call) async {
        handoffs += 1;
        return handoffs == 1;
      },
      handoffState: () {
        checks += 1;
        return LiteTrayHandoffState(speedTest: checks == 2);
      },
    );
    await h.controller.initialize();
    h.clear();
    await h.controller.releaseUiForTesting();
    expect(h.fallbackReasons, [LiteTrayHandoffFallbackReason.blocked]);
    h.clear();
    await h.controller.releaseUiForTesting();
    expect(h.liteCalls, hasLength(1));
    _expectPlatformHide(h.calls);
    _expectNoWindowTeardown(h.calls);
    expect(h.fallbackReasons, [LiteTrayHandoffFallbackReason.rejected]);
    expect(h.daemon.stops, 0);
  });

  test('cleanup deadline bounds hanging tray and window teardown', () async {
    final destroyHang = Completer<void>();
    final windowHang = Completer<void>();
    final h = await _Harness.create(
      cleanupDeadline: const Duration(milliseconds: 300),
      destroyHang: destroyHang,
      windowDestroyHang: windowHang,
    );
    await h.controller.initialize();
    h.clear();
    final watch = Stopwatch()..start();
    await h.controller.releaseUiForTesting();
    watch.stop();
    _expectPlatformWindowTeardown(h.calls);
    expect(h.calls.last, 'exit');
    expect(watch.elapsed, lessThan(const Duration(milliseconds: 800)));
    expect(h.fallbackReasons, isEmpty);
    expect(h.daemon.stops, 0);
    if (!destroyHang.isCompleted) destroyHang.complete();
    if (!windowHang.isCompleted) windowHang.complete();
  });

  test(
    'hanging flush is bounded and still tears down before deadline',
    () async {
      final flushHang = Completer<void>();
      final h = await _Harness.create(
        cleanupDeadline: const Duration(milliseconds: 300),
        beforeReleaseUi: () => flushHang.future,
      );
      await h.controller.initialize();
      h.clear();
      final watch = Stopwatch()..start();
      await h.controller.releaseUiForTesting();
      watch.stop();
      _expectPlatformWindowTeardown(h.calls);
      expect(h.calls.last, 'exit');
      expect(watch.elapsed, lessThan(const Duration(milliseconds: 800)));
      expect(h.fallbackReasons, isEmpty);
      if (!flushHang.isCompleted) flushHang.complete();
    },
  );

  test('tray destroy failure still exits the UI safely', () async {
    final h = await _Harness.create(destroyThrows: true);
    await h.controller.initialize();
    h.clear();
    await h.controller.releaseUiForTesting();
    expect(h.calls, contains('tray_manager.destroy'));
    expect(h.calls, contains('exit'));
    _expectPlatformWindowTeardown(h.calls);
    _expectNoHide(h.calls);
    expect(h.daemon.stops, 0);
  });

  test('flush failure is bounded and does not block UI exit', () async {
    final h = await _Harness.create(
      beforeReleaseUi: () async {
        throw StateError('flush failed');
      },
    );
    await h.controller.initialize();
    h.clear();
    await h.controller.releaseUiForTesting();
    expect(h.calls, contains('exit'));
    _expectPlatformWindowTeardown(h.calls);
    _expectNoHide(h.calls);
    expect(h.daemon.stops, 0);
  });

  test('exit failure is reported without stopping network', () async {
    final h = await _Harness.create(
      exitUiProcess: () async {
        throw StateError('exit failed');
      },
    );
    await h.controller.initialize();
    h.clear();
    await h.controller.releaseUiForTesting();
    expect(h.fallbackReasons, [LiteTrayHandoffFallbackReason.exitFailed]);
    _expectPlatformWindowTeardown(h.calls);
    _expectNoHide(h.calls);
    expect(h.daemon.stops, 0);
  });

  test('unreachable daemon status blocks handoff conservatively', () async {
    final h = await _Harness.create(health: false);
    await h.controller.initialize();
    h.clear();
    await h.controller.releaseUiForTesting();
    expect(h.liteCalls, isEmpty);
    expect(h.fallbackReasons, [LiteTrayHandoffFallbackReason.blocked]);
    _expectPlatformHide(h.calls);
    _expectNoWindowTeardown(h.calls);
    expect(h.daemon.stops, 0);
  });

  test('window close uses release-ui only on macOS and ignores duplicate close while in flight', () async {
    final pending = Completer<bool>();
    final h = await _Harness.create(handoff: (call) => pending.future);
    await h.controller.initialize();
    h.clear();
    h.controller.onWindowClose();
    h.controller.onWindowClose();
    if (Platform.isMacOS) {
      await Future<void>.delayed(Duration.zero);
      expect(h.liteCalls, hasLength(1));
      pending.complete(false);
      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);
      expect(h.fallbackReasons, [LiteTrayHandoffFallbackReason.rejected]);
    } else {
      for (var attempt = 0; attempt < 40; attempt += 1) {
        await Future<void>.delayed(Duration.zero);
        if (h.calls.contains(_platformHideCall)) break;
      }
      expect(h.liteCalls, isEmpty);
      expect(h.fallbackReasons, isEmpty);
      pending.complete(false);
      await Future<void>.delayed(Duration.zero);
    }
    _expectPlatformHide(h.calls);
    _expectNoWindowTeardown(h.calls);
    expect(h.daemon.stops, 0);
  });

  test(
    'platform channel hide and teardown contract matches actual OS',
    () async {
      final rejected = await _Harness.create(handoff: (call) async => false);
      await rejected.controller.initialize();
      rejected.clear();
      await rejected.controller.releaseUiForTesting();
      _expectPlatformHide(rejected.calls);
      _expectNoWindowTeardown(rejected.calls);
      expect(rejected.calls, isNot(contains(_windowManagerDestroyCall)));
      expect(rejected.calls, isNot(contains(_windowManagerCloseCall)));

      final accepted = await _Harness.create();
      await accepted.controller.initialize();
      accepted.clear();
      await accepted.controller.releaseUiForTesting();
      _expectPlatformWindowTeardown(accepted.calls);
      _expectNoHide(accepted.calls);
      if (Platform.isMacOS) {
        expect(rejected.calls, contains('p2wlan/macos_window.hide'));
        expect(rejected.calls, isNot(contains('window_manager.hide')));
        expect(accepted.calls, contains('window_manager.destroy'));
        expect(accepted.calls, isNot(contains('window_manager.close')));
      } else {
        expect(rejected.calls, contains('window_manager.hide'));
        expect(rejected.calls, isNot(contains('p2wlan/macos_window.hide')));
        if (Platform.isWindows) {
          expect(
            rejected.calls,
            isNot(contains('window_manager.setSkipTaskbar')),
          );
        } else {
          expect(rejected.calls, contains('window_manager.setSkipTaskbar'));
        }
        expect(accepted.calls, contains('window_manager.close'));
        expect(accepted.calls, isNot(contains('window_manager.destroy')));
        expect(accepted.calls, isNot(contains('p2wlan/macos_window.hide')));
      }
    },
  );

  test(
    'window focus and restore surface a fallback notice after native reopen',
    () async {
      var shown = 0;
      final h = await _Harness.create(onWindowShown: () => shown += 1);
      await h.controller.initialize();

      // A Dock/Finder reopen shows or restores the native window without
      // going through the Flutter tray's showWindow callback.
      h.controller.onWindowFocus();
      h.controller.onWindowRestore();

      expect(shown, 2);
    },
  );
}

class _Harness {
  _Harness._({
    required this.controller,
    required this.calls,
    required this.liteCalls,
    required this.daemon,
    required this.fallbackReasons,
  });

  final DesktopTrayController controller;
  final List<String> calls;
  final List<MethodCall> liteCalls;
  final _CountingDaemonController daemon;
  final List<LiteTrayHandoffFallbackReason> fallbackReasons;

  void clear() {
    calls.clear();
    liteCalls.clear();
    fallbackReasons.clear();
  }

  static Future<_Harness> create({
    String closeBehavior = 'release-ui',
    bool health = true,
    Future<Object?> Function(MethodCall call)? handoff,
    LiteTrayHandoffState Function()? handoffState,
    Future<void> Function()? beforeReleaseUi,
    Future<void> Function()? exitUiProcess,
    bool destroyThrows = false,
    Duration cleanupDeadline = liteTrayCleanupDeadline,
    Completer<void>? destroyHang,
    Completer<void>? windowDestroyHang,
    void Function()? onWindowShown,
  }) async {
    const liteChannel = MethodChannel(liteTrayChannelName);
    const windowChannel = MethodChannel('window_manager');
    const trayChannel = MethodChannel('tray_manager');
    const macWindowChannel = MethodChannel('p2wlan/macos_window');
    final binding = TestWidgetsFlutterBinding.instance;
    final calls = <String>[];
    final liteCalls = <MethodCall>[];
    final fallbackReasons = <LiteTrayHandoffFallbackReason>[];
    for (final name in [
      'window_manager',
      'tray_manager',
      'p2wlan/macos_window',
    ]) {
      binding.defaultBinaryMessenger.setMockMethodCallHandler(
        MethodChannel(name),
        (call) {
          calls.add('$name.${call.method}');
          if (name == 'window_manager' && call.method == 'isMinimized') {
            return Future<Object?>.value(false);
          }
          if (name == 'tray_manager' &&
              call.method == 'destroy' &&
              destroyThrows) {
            return Future<Object?>.error(
              PlatformException(code: 'destroy_failed'),
            );
          }
          if (name == 'tray_manager' &&
              call.method == 'destroy' &&
              destroyHang != null) {
            return destroyHang.future.then<Object?>((_) => null);
          }
          if (name == 'window_manager' &&
              call.method == (Platform.isMacOS ? 'destroy' : 'close') &&
              windowDestroyHang != null) {
            return windowDestroyHang.future.then<Object?>((_) => null);
          }
          return Future<Object?>.value(true);
        },
      );
    }
    binding.defaultBinaryMessenger.setMockMethodCallHandler(liteChannel, (
      call,
    ) {
      liteCalls.add(call);
      if (handoff != null) return handoff(call);
      return Future<Object?>.value(true);
    });
    addTearDown(() {
      for (final channel in [
        windowChannel,
        trayChannel,
        macWindowChannel,
        liteChannel,
      ]) {
        binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, null);
      }
    });

    final store = _FixedSettingsStore(
      AppSettings(closeBehavior: closeBehavior),
    );
    final api = ReviewDiagnosticsApi(
      health: health,
      snapshot: health ? await loadReviewSnapshot() : null,
    );
    final daemon = _CountingDaemonController(api);
    final statusStore = StatusStore(
      settingsStore: store,
      diagnosticsApi: api,
      daemonController: daemon,
    );
    await statusStore.refresh();
    final controller = DesktopTrayController(
      settingsStore: store,
      statusStore: statusStore,
      beforeQuit: () async => calls.add('beforeQuit'),
      beforeReleaseUi:
          beforeReleaseUi ??
          () async {
            calls.add('beforeReleaseUi');
          },
      handoffState: handoffState,
      liteTrayHandoff: const DesktopLiteTrayHandoff(channel: liteChannel),
      onHandoffFallback: (reason) {
        fallbackReasons.add(reason);
        calls.add('fallback.${reason.name}');
      },
      onWindowShown: onWindowShown,
      exitUiProcess:
          exitUiProcess ??
          () async {
            calls.add('exit');
          },
      cleanupDeadline: cleanupDeadline,
    );
    addTearDown(controller.dispose);
    addTearDown(statusStore.dispose);
    addTearDown(store.dispose);
    return _Harness._(
      controller: controller,
      calls: calls,
      liteCalls: liteCalls,
      daemon: daemon,
      fallbackReasons: fallbackReasons,
    );
  }
}

class _FixedSettingsStore extends SettingsStore {
  _FixedSettingsStore(this.value)
    : super(tokenRepository: InMemorySecureTokenRepository());

  final AppSettings value;

  @override
  AppSettings get settings => value;

  @override
  Future<void> load() async {}
}

class _CountingDaemonController extends DaemonController {
  _CountingDaemonController(DiagnosticsApi api) : super(diagnosticsApi: api);

  int stops = 0;
  int starts = 0;

  @override
  Future<DaemonCommandResult> stop(String diagnosticsUrl) async {
    stops += 1;
    return const DaemonCommandResult(ok: true, message: 'fake stopped');
  }

  @override
  Future<DaemonCommandResult> startIfStopped(
    AppSettings settings, {
    int? vpnSettingsRevision,
    bool interactive = true,
    bool Function()? launchAllowed,
  }) async {
    starts += 1;
    return const DaemonCommandResult(ok: true, message: 'fake started');
  }
}
