import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:p2wlan_flutter_client/app/app_strings.dart';
import 'package:p2wlan_flutter_client/app/lite_tray_handoff.dart';
import 'package:p2wlan_flutter_client/app/navigation.dart';
import 'package:p2wlan_flutter_client/app/p2wlan_app.dart';
import 'package:p2wlan_flutter_client/core/daemon/daemon_controller.dart';
import 'package:p2wlan_flutter_client/core/models/diagnostics_models.dart';
import 'package:p2wlan_flutter_client/core/security/secure_token_repository.dart';
import 'package:p2wlan_flutter_client/core/state/settings_store.dart';

import 'ui_c_review_helpers.dart';

String get _platformHideCall =>
    Platform.isMacOS ? 'p2wlan/macos_window.hide' : 'window_manager.hide';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'window close respects platform release-ui gate and fallback notice',
    (tester) async {
      final binding = TestWidgetsFlutterBinding.instance;
      final calls = <String>[];
      final liteCalls = <MethodCall>[];
      for (final name in [
        'window_manager',
        'tray_manager',
        'p2wlan/macos_window',
      ]) {
        binding.defaultBinaryMessenger.setMockMethodCallHandler(
          MethodChannel(name),
          (call) async {
            calls.add('$name.${call.method}');
            if (name == 'window_manager' && call.method == 'isMinimized') {
              return false;
            }
            return true;
          },
        );
      }
      const liteChannel = MethodChannel(liteTrayChannelName);
      binding.defaultBinaryMessenger.setMockMethodCallHandler(liteChannel, (
        call,
      ) async {
        liteCalls.add(call);
        return false;
      });
      addTearDown(() {
        for (final name in [
          'window_manager',
          'tray_manager',
          'p2wlan/macos_window',
          liteTrayChannelName,
        ]) {
          binding.defaultBinaryMessenger.setMockMethodCallHandler(
            MethodChannel(name),
            null,
          );
        }
      });

      final tempDir = Directory.systemTemp.createTempSync('lite_tray_notice_');
      addTearDown(() {
        if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
      });
      final tokenRepository = InMemorySecureTokenRepository();
      final settingsFile = File('${tempDir.path}/settings.json');
      final store = SettingsStore(
        settingsFile: settingsFile,
        tokenRepository: tokenRepository,
      );
      await tester.runAsync(() async {
        await store.load();
        await store.updateSettings(
          store.settings.copyWith(
            controlServer: 'https://control.example.com',
            authToken: 'notice-session-token',
            onboardingCompleted: true,
            closeBehavior: 'release-ui',
            languageCode: 'en',
          ),
        );
      });
      final snapshot = (await tester.runAsync(loadReviewSnapshot))!;
      final api = _CountingReviewApi(health: true, snapshot: snapshot);
      final daemon = _OccupiedDaemonController(api);
      await tester.pumpWidget(
        P2WlanApp(
          initialRefresh: true,
          autoStartPolling: false,
          autoCheckForUpdates: false,
          enableDesktopTray: true,
          settingsStore: store,
          diagnosticsApi: api,
          daemonController: daemon,
        ),
      );
      for (var attempt = 0; attempt < 60; attempt += 1) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump();
        if (find.byType(P2WlanShell).evaluate().isNotEmpty &&
            api.statusCalls > 0 &&
            calls.contains('tray_manager.setIcon')) {
          break;
        }
      }
      await tester.pump(const Duration(milliseconds: 20));
      await binding.defaultBinaryMessenger.handlePlatformMessage(
        'window_manager',
        const StandardMethodCodec().encodeMethodCall(
          const MethodCall('onEvent', {'eventName': 'close'}),
        ),
        (_) {},
      );
      for (var attempt = 0; attempt < 40; attempt += 1) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump();
        if (Platform.isMacOS) {
          if (liteCalls.isNotEmpty &&
              calls.contains(_platformHideCall) &&
              find
                  .text(AppStrings.fromCode('en').liteTrayReleaseFailedNotice)
                  .evaluate()
                  .isNotEmpty) {
            break;
          }
        } else if (calls.contains(_platformHideCall)) {
          break;
        }
      }
      if (Platform.isMacOS) {
        expect(liteCalls, hasLength(1));
        expect(liteCalls.single.method, 'handoff');
        expect(calls, contains('p2wlan/macos_window.hide'));
        expect(calls, isNot(contains('window_manager.hide')));
        expect(calls, isNot(contains('window_manager.setSkipTaskbar')));
        expect(
          find.text(AppStrings.fromCode('en').liteTrayReleaseFailedNotice),
          findsOneWidget,
        );
        // A Dock/Finder reopen shows the hidden native window without the
        // Flutter tray callback. The pending fallback notice must reappear
        // after it expires while the window is hidden.
        await tester.pump(const Duration(seconds: 7));
        expect(
          find.text(AppStrings.fromCode('en').liteTrayReleaseFailedNotice),
          findsNothing,
        );
        await binding.defaultBinaryMessenger.handlePlatformMessage(
          'window_manager',
          const StandardMethodCodec().encodeMethodCall(
            const MethodCall('onEvent', {'eventName': 'focus'}),
          ),
          (_) {},
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 20));
        expect(
          find.text(AppStrings.fromCode('en').liteTrayReleaseFailedNotice),
          findsOneWidget,
        );
      } else {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump();
        expect(liteCalls, isEmpty);
        expect(calls, contains('window_manager.hide'));
        expect(calls, isNot(contains('p2wlan/macos_window.hide')));
        if (Platform.isWindows) {
          expect(calls, isNot(contains('window_manager.setSkipTaskbar')));
        } else {
          expect(calls, contains('window_manager.setSkipTaskbar'));
          expect(
            calls.indexOf('window_manager.hide'),
            lessThan(calls.indexOf('window_manager.setSkipTaskbar')),
          );
        }
        expect(
          find.text(AppStrings.fromCode('en').liteTrayReleaseFailedNotice),
          findsNothing,
        );
      }
      expect(calls, isNot(contains('tray_manager.destroy')));
      expect(calls, isNot(contains('window_manager.destroy')));
      expect(calls, isNot(contains('window_manager.close')));
      expect(daemon.stops, 0);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 7));
      expect(tester.takeException(), isNull);
    },
  );
}

class _CountingReviewApi extends ReviewDiagnosticsApi {
  _CountingReviewApi({required super.health, super.snapshot});

  int healthCalls = 0;
  int statusCalls = 0;

  @override
  Future<bool> fetchHealth(String diagnosticsUrl) {
    healthCalls += 1;
    return super.fetchHealth(diagnosticsUrl);
  }

  @override
  Future<DiagnosticsSnapshot> fetchStatus(String diagnosticsUrl) {
    statusCalls += 1;
    return super.fetchStatus(diagnosticsUrl);
  }
}

class _OccupiedDaemonController extends ReviewDaemonController {
  _OccupiedDaemonController(this.api) : super(api);

  final ReviewDiagnosticsApi api;
  int startAttempts = 0;
  int launches = 0;
  int stops = 0;

  @override
  Future<DaemonCommandResult> startIfStopped(
    AppSettings settings, {
    int? vpnSettingsRevision,
    bool interactive = true,
    bool Function()? launchAllowed,
  }) async {
    startAttempts += 1;
    if (await api.fetchHealth(settings.diagnosticsUrl)) {
      return const DaemonCommandResult(
        ok: false,
        message: 'The primary network is already active or busy.',
      );
    }
    launches += 1;
    return super.startIfStopped(
      settings,
      vpnSettingsRevision: vpnSettingsRevision,
      interactive: interactive,
      launchAllowed: launchAllowed,
    );
  }

  @override
  Future<DaemonCommandResult> stop(String diagnosticsUrl) async {
    stops += 1;
    return const DaemonCommandResult(ok: true, message: 'fake stopped');
  }
}
