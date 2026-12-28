import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:p2wlan_flutter_client/app/app_strings.dart';
import 'package:p2wlan_flutter_client/app/app_theme.dart';
import 'package:p2wlan_flutter_client/app/p2wlan_app.dart';
import 'package:p2wlan_flutter_client/core/api/diagnostics_api.dart';
import 'package:p2wlan_flutter_client/core/capabilities/platform_capabilities.dart';
import 'package:p2wlan_flutter_client/core/capabilities/permission_preflight.dart';
import 'package:p2wlan_flutter_client/core/daemon/daemon_controller.dart';
import 'package:p2wlan_flutter_client/core/models/diagnostics_models.dart';
import 'package:p2wlan_flutter_client/core/security/secure_token_repository.dart';
import 'package:p2wlan_flutter_client/core/state/settings_store.dart';
import 'package:p2wlan_flutter_client/core/state/status_store.dart';
import 'package:p2wlan_flutter_client/features/onboarding/onboarding_page.dart';

import 'ui06b_screenshot_helper.dart';

class _OfflineDiagnosticsApi implements DiagnosticsApi {
  @override
  void cancelSpeedTest() {}

  @override
  DiagnosticsApiException? healthFailureFor(String diagnosticsUrl) => null;

  @override
  Future<bool> fetchHealth(String diagnosticsUrl) async => false;

  @override
  Future<DiagnosticsSnapshot> fetchStatus(String diagnosticsUrl) async =>
      throw const DiagnosticsApiException('offline');

  @override
  Future<bool> requestShutdown(String diagnosticsUrl) async => false;

  @override
  Future<SpeedTestResult> runSpeedTest(
    String diagnosticsUrl, {
    required String peerVirtualIp,
    Duration duration = const Duration(seconds: 10),
  }) => throw const DiagnosticsApiException('offline');

  @override
  Future<EventsResponse> fetchEvents(
    String diagnosticsUrl, {
    int since = 0,
    int? processId,
    Duration timeout = const Duration(seconds: 30),
  }) => throw const DiagnosticsApiException('offline');

  @override
  Future<PeersPageResponse> fetchPeers(
    String diagnosticsUrl, {
    String? cursor,
    int limit = 100,
  }) => throw const DiagnosticsApiException('offline');

  @override
  Future<String> fetchLogTail(
    String diagnosticsUrl, {
    int lines = 120,
    int maxBytes = 262144,
  }) => throw const DiagnosticsApiException('offline');

  @override
  Future<RoutesResponse> verifyRoutes(String diagnosticsUrl) =>
      throw const DiagnosticsApiException('offline');

  @override
  Future<RouteRepairResponse> repairRoutes(String diagnosticsUrl) =>
      throw const DiagnosticsApiException('offline');

  @override
  void close() {}
}

/// A diagnostics API that reports the daemon as already running.
class _RunningDiagnosticsApi implements DiagnosticsApi {
  int healthChecks = 0;
  @override
  void cancelSpeedTest() {}

  @override
  DiagnosticsApiException? healthFailureFor(String diagnosticsUrl) => null;

  @override
  Future<bool> fetchHealth(String diagnosticsUrl) async {
    healthChecks++;
    return true;
  }

  @override
  Future<DiagnosticsSnapshot> fetchStatus(String diagnosticsUrl) async {
    throw const DiagnosticsApiException('no status yet');
  }

  @override
  Future<bool> requestShutdown(String diagnosticsUrl) async => true;

  @override
  Future<SpeedTestResult> runSpeedTest(
    String diagnosticsUrl, {
    required String peerVirtualIp,
    Duration duration = const Duration(seconds: 10),
  }) => throw const DiagnosticsApiException('offline');

  @override
  Future<EventsResponse> fetchEvents(
    String diagnosticsUrl, {
    int since = 0,
    int? processId,
    Duration timeout = const Duration(seconds: 30),
  }) => throw const DiagnosticsApiException('offline');

  @override
  Future<PeersPageResponse> fetchPeers(
    String diagnosticsUrl, {
    String? cursor,
    int limit = 100,
  }) => throw const DiagnosticsApiException('offline');

  @override
  Future<String> fetchLogTail(
    String diagnosticsUrl, {
    int lines = 120,
    int maxBytes = 262144,
  }) => throw const DiagnosticsApiException('offline');

  @override
  Future<RoutesResponse> verifyRoutes(String diagnosticsUrl) =>
      throw const DiagnosticsApiException('offline');

  @override
  Future<RouteRepairResponse> repairRoutes(String diagnosticsUrl) =>
      throw const DiagnosticsApiException('offline');

  @override
  void close() {}
}

/// A production-shaped status response with a VIP and one online peer. This
/// drives the real status store and onboarding model to `OnboardingStep.done`.
class _ReadyDiagnosticsApi extends _OfflineDiagnosticsApi {
  @override
  Future<bool> fetchHealth(String diagnosticsUrl) async => true;

  @override
  Future<DiagnosticsSnapshot> fetchStatus(String diagnosticsUrl) async {
    final json = jsonDecode(
      await File('../../contracts/fixtures/status.json').readAsString(),
    ) as Map<String, dynamic>;
    final path = <String, dynamic>{
      'last_success_age_ms': 1,
      'last_failure_age_ms': null,
      'consecutive_failures': 0,
      'last_error': null,
      'last_error_code': null,
      'latency_ms': 8,
      'rtt_ewma_ms': 8,
    };
    json['peers'] = [
      {
        'node_id': 'node-b',
        'device_name': 'peer-b',
        'app_version': '0.1.118',
        'virtual_ip': '10.20.0.8',
        'endpoint': '192.0.2.8:60207',
        'nat_type': 'endpoint_independent',
        'online': true,
        'last_seen': 1,
        'state': 'direct',
        'active_path': 'direct',
        'direct_type': 'direct',
        'is_relay': false,
        'bytes_sent': 0,
        'bytes_received': 0,
        'relay_server': null,
        'warning': null,
        'connected_for_ms': 1000,
        'direct': path,
        'relay': path,
        'current_path_selection': {
          'path': 'direct',
          'reason_code': 'direct_confirmed',
          'reason': 'direct path confirmed',
          'direct_confirmed': true,
          'relay_hedged': false,
        },
      },
    ];
    (json['stats'] as Map<String, dynamic>)['total_peers'] = 1;
    return DiagnosticsSnapshot.fromJson(json);
  }

  @override
  Future<RoutesResponse> verifyRoutes(String diagnosticsUrl) async {
    return const RoutesResponse(
      contractVersion: 1,
      interfaceName: 'p2wlan0',
      mtu: 1420,
      healthy: true,
      conflictCount: 0,
      entries: [],
    );
  }
}

class _DiscoverDiagnosticsApi extends _ReadyDiagnosticsApi {
  @override
  Future<DiagnosticsSnapshot> fetchStatus(String diagnosticsUrl) async {
    final source = await super.fetchStatus(diagnosticsUrl);
    final raw = Map<String, dynamic>.from(source.raw);
    raw['peers'] = [];
    return DiagnosticsSnapshot.fromJson(raw);
  }
}

/// A live-shaped response whose peer snapshot is flagged stale. Onboarding must
/// not treat its virtual IP or peer list as current evidence.
class _StaleReadyDiagnosticsApi extends _ReadyDiagnosticsApi {
  @override
  Future<DiagnosticsSnapshot> fetchStatus(String diagnosticsUrl) async {
    final source = await super.fetchStatus(diagnosticsUrl);
    final raw = Map<String, dynamic>.from(source.raw);
    raw['peer_snapshot_stale'] = true;
    return DiagnosticsSnapshot.fromJson(raw);
  }
}

/// A daemon controller whose start/stop always succeed (no real binary needed).
class _FakeDaemonController extends DaemonController {
  _FakeDaemonController({this.startOk = true})
    : super(diagnosticsApi: DiagnosticsApi());

  final bool startOk;
  int startCalls = 0;

  @override
  Future<DaemonCommandResult> start(
    AppSettings settings, {
    int? vpnSettingsRevision,
  }) async {
    startCalls++;
    return DaemonCommandResult(
      ok: startOk,
      message: 'test start result SECRET',
    );
  }

  @override
  Future<DaemonCommandResult> stop(String diagnosticsUrl) async {
    return const DaemonCommandResult(ok: true, message: 'stopped');
  }
}

class _SettingsMemory {
  _SettingsMemory(this.value);

  AppSettings value;
}

/// In-memory SettingsStore used only to make the Widget Test deterministic.
/// The production store and persistence path are covered by security_test.dart.
class _MemorySettingsStore extends SettingsStore {
  _MemorySettingsStore(this._memory)
    : super(tokenRepository: InMemorySecureTokenRepository());

  final _SettingsMemory _memory;

  @override
  AppSettings get settings => _memory.value;

  @override
  Future<void> load() async => notifyListeners();

  @override
  Future<void> markOnboardingCompleted() async {
    if (_memory.value.onboardingCompleted) return;
    _memory.value = _memory.value.copyWith(onboardingCompleted: true);
    notifyListeners();
  }
}

Future<SettingsStore> _makeSettings(WidgetTester tester, bool completed) {
  return tester
      .runAsync<SettingsStore>(() async {
        final tempDir = await Directory.systemTemp.createTemp(
          'p2wlan_onboarding_test_',
        );
        final store = SettingsStore(
          settingsFile: File('${tempDir.path}/settings.json'),
          tokenRepository: InMemorySecureTokenRepository(),
        );
        await store.load();
        await store.updateSettings(
          AppSettings(
            controlServer: 'https://control.example.com',
            authToken: 'test-account-token',
            languageCode: 'zh-Hans',
            onboardingCompleted: completed,
            deviceName: 'Onboarding test device',
          ),
        );
        return store;
      })
      .then((store) => store!);
}

StatusStore _makeStatus(
  SettingsStore settings, {
  DiagnosticsApi? api,
  DaemonController? daemonController,
}) => StatusStore(
  settingsStore: settings,
  diagnosticsApi: api ?? _OfflineDiagnosticsApi(),
  daemonController: daemonController,
);

void main() {
  setUpAll(prepareUi06bScreenshotFonts);

  testWidgets(
    'onboarding shows the active step without four truncated columns at 200%',
    (tester) async {
      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final settings = await _makeSettings(tester, false);
      final status = _makeStatus(settings);
      addTearDown(status.dispose);
      addTearDown(settings.dispose);
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.darkTheme,
          home: MediaQuery(
            data: const MediaQueryData(
              size: Size(320, 640),
              textScaler: TextScaler.linear(2),
            ),
            child: AppStringsScope(
              strings: AppStrings.fromCode('en'),
              child: OnboardingPage(
                settingsStore: settings,
                statusStore: status,
                capabilities: PlatformCapabilities.fromPlatform('macos'),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      final step = find.byKey(const Key('onboarding-current-step'));
      expect(step, findsOneWidget);
      expect(tester.widget<Text>(step).data, contains('/ 5'));
      expect(tester.widget<Text>(step).maxLines, isNull);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('onboarding startup failure is a persistent accessible result', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    try {
      final settings = await _makeSettings(tester, false);
      final status = _makeStatus(
        settings,
        daemonController: _FakeDaemonController(startOk: false),
      );
      addTearDown(status.dispose);
      addTearDown(settings.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: AppStringsScope(
            strings: AppStrings.fromCode('en'),
            child: OnboardingPage(
              settingsStore: settings,
              statusStore: status,
              capabilities: PlatformCapabilities.fromPlatform('macos'),
              permissionCheck: () async => const PermissionPreflight(
                platform: 'macos',
                state: PermissionPreflightState.elevationRequired,
                canCreateTun: false,
                canModifyRoutes: false,
                elevationSupported: true,
                reasonCode: 'elevation_required',
                message: '',
                checks: [],
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Grant & continue'));
      await tester.pumpAndSettle();
      final error = find.text(AppStrings.fromCode('en').onboardingStartFailed);
      expect(error, findsOneWidget);
      expect(
        tester
            .getSemantics(error)
            .getSemanticsData()
            .flagsCollection
            .isLiveRegion,
        isTrue,
      );
      expect(find.textContaining('SECRET'), findsNothing);
      await tester.pump(const Duration(seconds: 6));
      expect(error, findsOneWidget);
    } finally {
      semantics.dispose();
    }
  });
  testWidgets(
    'failed permission probe is unknown and can retry without starting',
    (tester) async {
      final settings = await _makeSettings(tester, false);
      final daemon = _FakeDaemonController();
      final status = _makeStatus(settings, daemonController: daemon);
      addTearDown(status.dispose);
      addTearDown(settings.dispose);
      var checks = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: AppStringsScope(
            strings: AppStrings.fromCode('en'),
            child: OnboardingPage(
              settingsStore: settings,
              statusStore: status,
              capabilities: PlatformCapabilities.fromPlatform('macos'),
              permissionCheck: () async {
                if (++checks == 1) throw StateError('private platform failure');
                return const PermissionPreflight(
                  platform: 'macos',
                  state: PermissionPreflightState.elevationRequired,
                  canCreateTun: false,
                  canModifyRoutes: false,
                  elevationSupported: true,
                  reasonCode: 'elevation_required',
                  message: '',
                  checks: [],
                );
              },
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final unavailable = find.byKey(
        const Key('onboarding-preflight-unavailable'),
      );
      expect(unavailable, findsOneWidget);
      expect(find.text('Authorization needed'), findsNothing);
      expect(find.textContaining('private platform failure'), findsNothing);
      // Only the retry-preflight action is primary while the probe is unknown.
      expect(find.text('Grant & continue'), findsNothing);
      expect(
        tester.widget(find.byKey(const Key('onboarding-retry-preflight'))),
        isA<FilledButton>(),
      );
      expect(
        find.byKey(const ValueKey('onboarding-connection-settings')),
        findsNothing,
      );
      await tester.tap(find.byKey(const Key('onboarding-retry-preflight')));
      await tester.pumpAndSettle();
      expect(checks, 2);
      expect(daemon.startCalls, 0);
      expect(unavailable, findsNothing);
      expect(find.text('Authorization needed'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'OnboardingPage shows the permission step from the real preflight when offline',
    (tester) async {
      final settings = await _makeSettings(tester, false);
      final status = _makeStatus(settings);
      await tester.pumpWidget(
        MaterialApp(
          home: AppStringsScope(
            strings: AppStrings.fromCode('zh-Hans'),
            child: OnboardingPage(
              settingsStore: settings,
              statusStore: status,
              capabilities: PlatformCapabilities.fromPlatform('macos'),
            ),
          ),
        ),
      );
      await tester.pump();

      // Permission step visible (daemon offline, preflight not satisfied).
      expect(find.text('继续授权'), findsOneWidget);
      expect(find.text('授予本机权限'), findsOneWidget);
      // The preflight evidence is rendered, not a hardcoded boolean.
      expect(find.textContaining('需要授权'), findsWidgets);

      status.dispose();
    },
  );

  testWidgets('daemon health alone does not prove TUN and route readiness', (
    tester,
  ) async {
    final settings = await _makeSettings(tester, false);
    final status = _makeStatus(settings, api: _RunningDiagnosticsApi());
    // Establish daemon reachability before the page mounts so the permission
    // step is skipped on real evidence (health probe), not on a hardcoded flag.
    await tester.runAsync(() => status.refresh());
    await tester.pumpWidget(
      MaterialApp(
        home: AppStringsScope(
          strings: AppStrings.fromCode('zh-Hans'),
          child: OnboardingPage(
            settingsStore: settings,
            statusStore: status,
            capabilities: PlatformCapabilities.fromPlatform('macos'),
          ),
        ),
      ),
    );
    await tester.pump();

    // A health response without a healthy status snapshot and route proof is
    // not enough to skip the permission step.
    expect(find.text('继续授权'), findsOneWidget);
    expect(find.text('等待分配虚拟 IP'), findsNothing);

    status.dispose();
  });

  testWidgets('tapping grant starts the daemon and advances once it is up', (
    tester,
  ) async {
    final settings = await _makeSettings(tester, false);
    final status = _makeStatus(
      settings,
      daemonController: _FakeDaemonController(),
    );
    await tester.pumpWidget(
      MaterialApp(
        home: AppStringsScope(
          strings: AppStrings.fromCode('zh-Hans'),
          child: OnboardingPage(
            settingsStore: settings,
            statusStore: status,
            capabilities: PlatformCapabilities.fromPlatform('macos'),
          ),
        ),
      ),
    );
    await tester.pump();

    expect(find.text('继续授权'), findsOneWidget);
    await tester.tap(find.text('继续授权'));
    // The daemon controller succeeds but the offline diagnostics API stays
    // unreachable, so permission cannot be marked granted from a fake launch:
    // the step must NOT advance purely from an optimistic boolean.
    await tester.pumpAndSettle();
    expect(find.text('继续授权'), findsOneWidget);

    status.dispose();
  });

  testWidgets(
    'IP waiting shows elapsed time, recovery actions and bounded timer',
    (tester) async {
      final settings = await _makeSettings(tester, false);
      final api = _RunningDiagnosticsApi();
      final status = _makeStatus(settings, api: api);
      addTearDown(status.dispose);
      addTearDown(settings.dispose);
      await tester.runAsync(status.refresh);
      var serverActions = 0;
      var loginActions = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: AppStringsScope(
            strings: AppStrings.fromCode('en'),
            child: OnboardingPage(
              settingsStore: settings,
              statusStore: status,
              capabilities: PlatformCapabilities.fromPlatform('macos'),
              permissionCheck: () async => const PermissionPreflight(
                platform: 'macos',
                state: PermissionPreflightState.satisfied,
                canCreateTun: true,
                canModifyRoutes: true,
                elevationSupported: true,
                reasonCode: 'test_permission_satisfied',
                message: '',
                checks: [],
              ),
              onOpenConnectionSettings: () => serverActions++,
              onReauthenticate: () => loginActions++,
            ),
          ),
        ),
      );
      await tester.pump();
      expect(find.text('Local service is running'), findsOneWidget);
      expect(find.textContaining('0:00 elapsed'), findsOneWidget);
      await tester.pump(const Duration(seconds: 31));
      expect(find.textContaining('0:31 elapsed'), findsOneWidget);
      expect(find.textContaining('This is taking longer'), findsOneWidget);
      final checks = api.healthChecks;
      await tester.ensureVisible(
        find.byKey(const ValueKey('onboarding-recheck')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('onboarding-recheck')));
      await tester.pumpAndSettle();
      expect(api.healthChecks, greaterThan(checks));
      await tester.ensureVisible(
        find.byKey(const ValueKey('onboarding-connection-settings')),
      );
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('onboarding-connection-settings')),
      );
      await tester.tap(find.byKey(const ValueKey('onboarding-reauthenticate')));
      expect(serverActions, 1);
      expect(loginActions, 1);
      await tester.pump(const Duration(minutes: 10));
      expect(find.textContaining('5:00+ elapsed'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'small-screen discovery actions fit large English text and remain usable',
    (tester) async {
      final settings = await _makeSettings(tester, false);
      final status = _makeStatus(settings, api: _DiscoverDiagnosticsApi());
      addTearDown(settings.dispose);
      addTearDown(status.dispose);
      await tester.binding.setSurfaceSize(const Size(320, 740));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.runAsync(status.refresh);
      var completions = 0;
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.lightTheme,
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: const TextScaler.linear(1.5)),
            child: child!,
          ),
          home: AppStringsScope(
            strings: AppStrings.fromCode('en'),
            child: OnboardingPage(
              settingsStore: settings,
              statusStore: status,
              capabilities: PlatformCapabilities.fromPlatform('macos'),
              onCompleted: () => completions++,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final skip = find.text(AppStrings.fromCode('en').onboardingSkip);
      final finish = find.text(AppStrings.fromCode('en').onboardingFinish);
      await tester.ensureVisible(skip);
      await tester.pumpAndSettle();
      expect(tester.getTopLeft(skip).dx, greaterThanOrEqualTo(0));
      expect(tester.getBottomRight(skip).dx, lessThanOrEqualTo(320));
      expect(tester.getBottomRight(finish).dx, lessThanOrEqualTo(320));
      expect(tester.takeException(), isNull);
      await tester.tap(skip);
      for (var index = 0; index < 30 && completions == 0; index++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump();
      }
      expect(completions, 1);
      expect(settings.settings.onboardingCompleted, isTrue);
    },
  );

  testWidgets('P2WlanApp shows onboarding when not yet completed', (
    tester,
  ) async {
    final settings = await _makeSettings(tester, false);
    await tester.pumpWidget(
      P2WlanApp(
        initialRefresh: false,
        autoStartPolling: false,
        settingsStore: settings,
        diagnosticsApi: _OfflineDiagnosticsApi(),
      ),
    );
    // Wait for async bootstrap (real I/O needs runAsync) to reach onboarding.
    for (var i = 0; i < 30; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 30)),
      );
      await tester.pump();
      if (find
          .byKey(const Key('onboarding-step-title'))
          .evaluate()
          .isNotEmpty) {
        break;
      }
    }
    expect(find.byKey(const Key('onboarding-step-title')), findsOneWidget);
    expect(find.text('授予本机权限'), findsOneWidget);
    expect(find.text('首页'), findsNothing);
  });

  testWidgets('P2WlanApp shows the shell once onboarding is completed', (
    tester,
  ) async {
    final settings = await _makeSettings(tester, true);
    await tester.pumpWidget(
      P2WlanApp(
        initialRefresh: false,
        autoStartPolling: false,
        settingsStore: settings,
        diagnosticsApi: _OfflineDiagnosticsApi(),
      ),
    );
    // Wait for bootstrap to reach the shell (real I/O needs runAsync).
    for (var i = 0; i < 30; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 30)),
      );
      await tester.pump();
      if (find.text('首页').evaluate().isNotEmpty) break;
    }
    expect(find.text('首页'), findsWidgets);
    expect(find.text('把这台设备接入 P2WLAN'), findsNothing);
  });

  testWidgets(
    'done completes onboarding once and persists across app restart',
    (tester) async {
      final memory = _SettingsMemory(
        const AppSettings(
          controlServer: 'https://control.example.com',
          authToken: 'test-account-token',
          languageCode: 'zh-Hans',
        ),
      );
      final settings = _MemorySettingsStore(memory);
      final status = _makeStatus(settings, api: _ReadyDiagnosticsApi());
      var completions = 0;

      await tester.runAsync(() => status.refresh());
      await tester.pumpWidget(
        MaterialApp(
          home: AppStringsScope(
            strings: AppStrings.fromCode('zh-Hans'),
            child: OnboardingPage(
              settingsStore: settings,
              statusStore: status,
              capabilities: PlatformCapabilities.fromPlatform('macos'),
              onCompleted: () => completions++,
            ),
          ),
        ),
      );
      await tester.pump();

      expect(find.text('准备就绪'), findsOneWidget);
      final finishButton = find.widgetWithText(FilledButton, '完成');
      expect(finishButton, findsOneWidget);

      // Dispatch two taps before the first completion operation settles.
      await tester.tap(finishButton);
      await tester.tap(finishButton);
      await tester.pump();

      expect(settings.settings.onboardingCompleted, isTrue);
      expect(completions, 1);

      // The actual app entry point uses the persisted setting, not a transient
      // page-local flag, to select AppShell after a restart.
      final restartedSettings = _MemorySettingsStore(memory);
      await tester.pumpWidget(
        P2WlanApp(
          initialRefresh: false,
          autoStartPolling: false,
          settingsStore: restartedSettings,
          diagnosticsApi: _OfflineDiagnosticsApi(),
        ),
      );
      for (var i = 0; i < 30; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 30)),
        );
        await tester.pump();
        if (find.text('首页').evaluate().isNotEmpty) break;
      }
      expect(find.text('首页'), findsWidgets);
      expect(find.text('把这台设备接入 P2WLAN'), findsNothing);

      status.dispose();
    },
  );

  testWidgets('OnboardingPage supports dark theme and triggers onSignOut', (
    tester,
  ) async {
    final settings = await _makeSettings(tester, false);
    final status = _makeStatus(settings);
    var signedOut = 0;

    await tester.pumpWidget(
      MaterialApp(
        themeMode: ThemeMode.dark,
        theme: AppTheme.lightTheme,
        darkTheme: AppTheme.darkTheme,
        home: AppStringsScope(
          strings: AppStrings.fromCode('zh-Hans'),
          child: OnboardingPage(
            settingsStore: settings,
            statusStore: status,
            capabilities: PlatformCapabilities.fromPlatform('macos'),
            onSignOut: () => signedOut++,
          ),
        ),
      ),
    );
    await tester.pump();

    final signOutButton = find.byKey(const Key('onboarding-sign-out'));
    expect(signOutButton, findsOneWidget);
    await tester.ensureVisible(signOutButton);
    await tester.tap(signOutButton);
    await tester.pump();
    expect(signedOut, 1);
    expect(tester.takeException(), isNull);

    status.dispose();
  });

  testWidgets(
    'OnboardingPage handles English copy at narrow 360px and 1.5x text scale',
    (tester) async {
      tester.view.physicalSize = const Size(360, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final settings = await _makeSettings(tester, false);
      final status = _makeStatus(settings);
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.darkTheme,
          home: MediaQuery(
            data: const MediaQueryData(
              size: Size(360, 640),
              textScaler: TextScaler.linear(1.5),
            ),
            child: AppStringsScope(
              strings: AppStrings.fromCode('en'),
              child: OnboardingPage(
                settingsStore: settings,
                statusStore: status,
                capabilities: PlatformCapabilities.fromPlatform('macos'),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      expect(tester.takeException(), isNull);

      status.dispose();
    },
  );

  testWidgets(
    'stale peer snapshot cannot complete onboarding or advance past virtual IP',
    (tester) async {
      tester.view.physicalSize = const Size(680, 500);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      final settings = await _makeSettings(tester, false);
      final status = _makeStatus(settings, api: _StaleReadyDiagnosticsApi());
      addTearDown(status.dispose);
      addTearDown(settings.dispose);
      await tester.runAsync(status.refresh);

      await tester.pumpWidget(
        MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: AppTheme.lightTheme,
          home: AppStringsScope(
            strings: AppStrings.fromCode('zh-Hans'),
            child: OnboardingPage(
              settingsStore: settings,
              statusStore: status,
              capabilities: PlatformCapabilities.fromPlatform('macos'),
              permissionCheck: () async => const PermissionPreflight(
                platform: 'macos',
                state: PermissionPreflightState.satisfied,
                canCreateTun: true,
                canModifyRoutes: true,
                elevationSupported: true,
                reasonCode: 'test_permission_satisfied',
                message: '',
                checks: [],
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final strings = AppStrings.fromCode('zh-Hans');
      await saveUi06bScreenshot(tester, 'onboarding-stale-zh-light-680x500');

      expect(find.text(strings.onboardingReadyTitle), findsNothing);
      expect(
        find.widgetWithText(FilledButton, strings.onboardingFinish),
        findsNothing,
      );
      expect(find.text(strings.onboardingVirtualIpTitle), findsOneWidget);
      expect(find.byKey(const ValueKey('onboarding-recheck')), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'pending permission preflight shows progress and blocks premature grant',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      final settings = await _makeSettings(tester, false);
      final status = _makeStatus(settings);
      addTearDown(status.dispose);
      addTearDown(settings.dispose);
      final permission = Completer<PermissionPreflight>();
      final strings = AppStrings.fromCode('zh-Hans');

      await tester.pumpWidget(
        MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: AppTheme.lightTheme,
          home: AppStringsScope(
            strings: strings,
            child: OnboardingPage(
              settingsStore: settings,
              statusStore: status,
              capabilities: PlatformCapabilities.fromPlatform('macos'),
              permissionCheck: () => permission.future,
            ),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 300));
      await saveUi06bScreenshot(
        tester,
        'onboarding-preflight-loading-zh-light-390x844',
      );

      final grantFinder = find.ancestor(
        of: find.text(strings.onboardingGrantContinue),
        matching: find.byType(FilledButton),
      );
      expect(grantFinder, findsOneWidget);
      expect(tester.widget<FilledButton>(grantFinder).onPressed, isNull);
      expect(find.byType(CircularProgressIndicator), findsOneWidget);

      permission.complete(
        const PermissionPreflight(
          platform: 'macos',
          state: PermissionPreflightState.elevationRequired,
          canCreateTun: false,
          canModifyRoutes: false,
          elevationSupported: true,
          reasonCode: 'elevation_required',
          message: '',
          checks: [],
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.widget<FilledButton>(grantFinder).onPressed, isNotNull);
      expect(find.byType(CircularProgressIndicator), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}
