import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:p2wlan_flutter_client/app/lite_tray_handoff.dart';
import 'package:p2wlan_flutter_client/app/navigation.dart';
import 'package:p2wlan_flutter_client/app/p2wlan_app.dart';
import 'package:p2wlan_flutter_client/core/daemon/daemon_controller.dart';
import 'package:p2wlan_flutter_client/core/models/diagnostics_models.dart';
import 'package:p2wlan_flutter_client/core/security/secure_token_repository.dart';
import 'package:p2wlan_flutter_client/core/state/settings_store.dart';
import 'package:p2wlan_flutter_client/features/auth/login_page.dart';

import 'ui_c_review_helpers.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'reopening the UI after release reuses the running session without login or network restart',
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
        return true;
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

      final tempDir = Directory.systemTemp.createTempSync('lite_tray_reopen_');
      addTearDown(() {
        if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
      });
      final settingsFile = File('${tempDir.path}/settings.json');
      final tokenRepository = InMemorySecureTokenRepository();
      final seedStore = SettingsStore(
        settingsFile: settingsFile,
        tokenRepository: tokenRepository,
      );
      await tester.runAsync(() async {
        await seedStore.load();
        await seedStore.updateSettings(
          seedStore.settings.copyWith(
            deviceName: 'Reopen device',
            controlServer: 'https://control.example.com',
            authToken: 'reopen-session-token',
            onboardingCompleted: true,
            autoStartPersonalNetwork: true,
            closeBehavior: 'release-ui',
          ),
        );
      });
      seedStore.dispose();

      final snapshot = (await tester.runAsync(loadReviewSnapshot))!;
      final api = ReviewDiagnosticsApi(health: true, snapshot: snapshot);
      final daemon = _OccupiedDaemonController(api);
      final reopenedStore = SettingsStore(
        settingsFile: settingsFile,
        tokenRepository: tokenRepository,
      );
      await tester.pumpWidget(
        P2WlanApp(
          initialRefresh: false,
          autoStartPolling: false,
          autoCheckForUpdates: false,
          enableDesktopTray: true,
          settingsStore: reopenedStore,
          diagnosticsApi: api,
          daemonController: daemon,
        ),
      );
      for (var attempt = 0; attempt < 40; attempt += 1) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 30)),
        );
        await tester.pump();
        if (find.byType(P2WlanShell).evaluate().isNotEmpty ||
            find.byType(LoginPage).evaluate().isNotEmpty) {
          break;
        }
      }
      for (
        var attempt = 0;
        attempt < 20 && daemon.startAttempts == 0;
        attempt += 1
      ) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump();
      }
      await tester.pump(const Duration(milliseconds: 50));

      expect(find.byType(LoginPage), findsNothing);
      expect(find.byType(P2WlanShell), findsOneWidget);
      expect(
        daemon.launches,
        0,
        reason: 'running daemon must not be restarted',
      );
      expect(daemon.stops, 0, reason: 'release/reopen must never stop network');
      expect(daemon.startAttempts, lessThanOrEqualTo(1));
      expect(reopenedStore.settings.authToken, 'reopen-session-token');
      expect(reopenedStore.settings.closeBehavior, 'release-ui');
      expect(reopenedStore.settings.autoStartPersonalNetwork, isTrue);
      expect(reopenedStore.settings.deviceName, 'Reopen device');
      expect(calls, contains('tray_manager.setIcon'));
      expect(liteCalls, isEmpty);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 200)),
      );
      await tester.pump();
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 100)),
      );
      await tester.pump();
      final persisted = SettingsStore(
        settingsFile: settingsFile,
        tokenRepository: tokenRepository,
      );
      addTearDown(persisted.dispose);
      await tester.runAsync(persisted.load);
      expect(persisted.settings.authToken, 'reopen-session-token');
      expect(persisted.settings.closeBehavior, 'release-ui');
      expect(persisted.settings.deviceName, 'Reopen device');
      expect(tester.takeException(), isNull);
    },
  );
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
