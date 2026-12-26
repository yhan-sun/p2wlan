import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:p2wlan_flutter_client/app/app_strings.dart';
import 'package:p2wlan_flutter_client/app/app_theme.dart';
import 'package:p2wlan_flutter_client/core/api/diagnostics_api.dart';
import 'package:p2wlan_flutter_client/core/daemon/daemon_controller.dart';
import 'package:p2wlan_flutter_client/core/models/diagnostics_models.dart';
import 'package:p2wlan_flutter_client/core/rooms/parallel_rooms.dart';
import 'package:p2wlan_flutter_client/core/security/secure_token_repository.dart';
import 'package:p2wlan_flutter_client/core/state/settings_store.dart';
import 'package:p2wlan_flutter_client/core/state/status_store.dart';

class ReviewDiagnosticsApi extends DiagnosticsApi {
  ReviewDiagnosticsApi({required this.health, this.snapshot, this.statusError});

  bool health;
  DiagnosticsSnapshot? snapshot;
  Object? statusError;

  @override
  Future<bool> fetchHealth(String diagnosticsUrl) async => health;

  @override
  Future<DiagnosticsSnapshot> fetchStatus(String diagnosticsUrl) async {
    final error = statusError;
    if (error != null) throw error;
    return snapshot!;
  }

  @override
  Future<RoutesResponse> verifyRoutes(String diagnosticsUrl) async {
    throw const DiagnosticsApiException('fixture route verify failed');
  }

  @override
  void close() {}
}

class ReviewDaemonController extends DaemonController {
  ReviewDaemonController(DiagnosticsApi api) : super(diagnosticsApi: api);

  @override
  Future<DaemonCommandResult> startIfStopped(
    AppSettings settings, {
    int? vpnSettingsRevision,
    bool interactive = true,
    bool Function()? launchAllowed,
  }) async => const DaemonCommandResult(ok: true, message: 'fixture');

  @override
  Future<DaemonCommandResult> start(
    AppSettings settings, {
    int? vpnSettingsRevision,
  }) async => const DaemonCommandResult(ok: true, message: 'fixture');

  @override
  Future<DaemonCommandResult> stop(String diagnosticsUrl) async =>
      const DaemonCommandResult(ok: true, message: 'fixture');
}

class ReviewStores {
  ReviewStores(this.tempDir, this.settingsStore, this.statusStore);

  final Directory tempDir;
  final SettingsStore settingsStore;
  final StatusStore statusStore;

  void dispose() {
    statusStore.dispose();
    settingsStore.dispose();
    if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
  }
}

Future<DiagnosticsSnapshot> loadReviewSnapshot({
  Map<String, dynamic> Function(Map<String, dynamic> raw)? mutate,
}) async {
  final raw = jsonDecode(
    await File('test/fixtures/status_connected.json').readAsString(),
  ) as Map<String, dynamic>;
  return DiagnosticsSnapshot.fromJson(mutate == null ? raw : mutate(raw));
}

Future<ReviewStores> makeReviewStores(
  WidgetTester tester, {
  required ReviewDiagnosticsApi api,
  String language = 'en',
  String authToken = '',
  SettingsStore? settingsStore,
}) async {
  final tempDir = Directory.systemTemp.createTempSync('ui_c_review_');
  final store =
      settingsStore ??
      SettingsStore(
        settingsFile: File('${tempDir.path}/settings.json'),
        tokenRepository: InMemorySecureTokenRepository(),
      );
  await tester.runAsync(store.load);
  await tester.runAsync(
    () => store.updateSettings(
      store.settings.copyWith(
        controlServer: 'https://control.example.com',
        diagnosticsUrl: 'http://127.0.0.1:39277',
        languageCode: language,
        authToken: authToken,
        deviceName: 'review-workstation',
      ),
    ),
  );
  final parallel = ParallelRooms(
    readSettings: () => store.settings,
    runtimeFactory: (_) => throw UnimplementedError('fixture'),
    supported: false,
    refreshInterval: Duration.zero,
  );
  final status = StatusStore(
    settingsStore: store,
    diagnosticsApi: api,
    daemonController: ReviewDaemonController(api),
    parallelRooms: parallel,
    autoRefreshInterval: const Duration(minutes: 5),
    enableFreshnessTimer: false,
  );
  await tester.runAsync(status.refresh);
  return ReviewStores(tempDir, store, status);
}

class ReviewTestApp extends StatelessWidget {
  const ReviewTestApp({super.key, required this.child, this.strings});

  final Widget child;
  final AppStrings? strings;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      theme: AppTheme.lightTheme.copyWith(platform: TargetPlatform.macOS),
      darkTheme: AppTheme.darkTheme.copyWith(platform: TargetPlatform.macOS),
      themeMode: ThemeMode.light,
      home: AppStringsScope(
        strings: strings ?? AppStrings.fromCode(AppLanguage.english.code),
        child: ScaffoldMessenger(child: Scaffold(body: child)),
      ),
    );
  }
}
