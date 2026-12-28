import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:p2wlan_flutter_client/app/p2wlan_app.dart';
import 'package:p2wlan_flutter_client/core/api/diagnostics_api.dart';
import 'package:p2wlan_flutter_client/core/daemon/daemon_controller.dart';
import 'package:p2wlan_flutter_client/core/models/diagnostics_models.dart';
import 'package:p2wlan_flutter_client/core/presentation/network_overview.dart';
import 'package:p2wlan_flutter_client/core/security/secure_token_repository.dart';
import 'package:p2wlan_flutter_client/core/state/settings_store.dart';
import 'package:p2wlan_flutter_client/core/state/status_store.dart';
import 'package:p2wlan_flutter_client/features/dashboard/dashboard_page.dart';

const _roomId = 'room-00000000000000000000000000000001';
const _personalId = 'my-personal-network';
const _configured = AppSettings(
  authToken: 'a.eyJ1c2VyX2lkIjoidGVzdC11c2VyIn0.b',
  controlServer: 'https://control.example.test',
  onboardingCompleted: true,
  networkId: _roomId,
  overlayCidr: '10.34.0.0/24',
  virtualIp: '10.34.0.14',
  personalNetworkId: _personalId,
  personalOverlayCidr: '10.55.0.0/24',
  personalVirtualIp: '10.55.0.25',
  languageCode: 'en',
);

void main() {
  test('safe default and strictly boolean local preference', () {
    expect(AppSettings.fromJson({}).autoStartPersonalNetwork, isFalse);
    expect(
      AppSettings.fromJson({'autoStartPersonalNetwork': 'true'})
          .autoStartPersonalNetwork,
      isFalse,
    );
    expect(
      AppSettings.fromJson(
        _configured.copyWith(autoStartPersonalNetwork: true).toJson(),
      ).autoStartPersonalNetwork,
      isTrue,
    );
    expect(_configured.toJson(), isNot(contains('autoStartPersonalNetwork')));
  });

  test(
    'toggle persists across SettingsStore reload and keeps room identity',
    () async {
      final root = await Directory.systemTemp.createTemp(
        'p2-personal-preference-',
      );
      addTearDown(() => root.deleteSync(recursive: true));
      final file = File('${root.path}/settings.json');
      final store = SettingsStore(
        settingsFile: file,
        tokenRepository: InMemorySecureTokenRepository(),
      );
      await store.load();
      addTearDown(store.dispose);
      await store.updateSettings(_configured);
      final selectedBefore = store.settings.networkId;
      await store.updateAutoStartPersonalNetwork(true);
      expect(store.settings.networkId, selectedBefore);
      final restored = SettingsStore(
        settingsFile: file,
        tokenRepository: InMemorySecureTokenRepository(),
      );
      addTearDown(restored.dispose);
      await restored.load();
      expect(restored.settings.autoStartPersonalNetwork, isTrue);
      expect(restored.settings.personalNetworkId, _personalId);
      await restored.updateAutoStartPersonalNetwork(false);
      expect(restored.settings.autoStartPersonalNetwork, isFalse);
    },
  );

  testWidgets(
    'ordinary cold launch during a saved room uses only the personal profile',
    (tester) async {
      final api = _StatusApi();
      final controller = _Controller(api);
      final settings = _LoadedSettings(
        _configured.copyWith(autoStartPersonalNetwork: true),
      );
      await _open(tester, settings, api, controller);
      expect(controller.launches, hasLength(1));
      final launch = controller.launches.single;
      expect(launch.networkId, _personalId);
      expect(launch.overlayCidr, '10.55.0.0/24');
      expect(launch.virtualIp, '10.55.0.25');
      expect(controller.interactive, [false]);
      expect(controller.stops, 0);
      expect(settings.settings.networkId, _roomId);
      expect(settings.settings.virtualIp, '10.34.0.14');

      final store = tester
          .widget<DashboardPage>(find.byType(DashboardPage))
          .statusStore;
      expect(store.primaryNetworkId, _personalId);
      expect(store.primaryConfigurationPending, isFalse);
      expect(NetworkOverview.read(store).scopes.single.roomId, isNull);

      final stop = store.stopPrimaryDaemon();
      await tester.pumpAndSettle();
      expect((await stop).ok, isTrue);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(controller.launches, hasLength(1));
      expect(controller.stops, 1);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  for (final entry in <String, AppSettings>{
    'preference off': _configured,
    'first-run setup incomplete': _configured.copyWith(
      autoStartPersonalNetwork: true,
      onboardingCompleted: false,
    ),
    'no authenticated session': _configured.copyWith(
      autoStartPersonalNetwork: true,
      authToken: '',
    ),
    'expired token': _configured.copyWith(
      autoStartPersonalNetwork: true,
      authToken: 'a.eyJleHAiOjF9.b',
    ),
  }.entries) {
    testWidgets('cold launch does not start with ${entry.key}', (tester) async {
      final api = _StatusApi();
      final controller = _Controller(api);
      await _open(tester, _LoadedSettings(entry.value), api, controller);
      expect(controller.launches, isEmpty);
      expect(controller.stops, 0);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets(
    'installed personal service owns startup even with a saved room',
    (tester) async {
      final api = _StatusApi();
      final controller = _Controller(api);
      await _open(
        tester,
        _LoadedSettings(_configured.copyWith(autoStartPersonalNetwork: true)),
        api,
        controller,
        serviceInstalled: true,
      );
      expect(controller.launches, isEmpty);
      expect(controller.stops, 0);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'desktop login and personal preference do not duplicate the start',
    (tester) async {
      final api = _StatusApi();
      final controller = _Controller(api);
      await _open(
        tester,
        _LoadedSettings(_configured.copyWith(autoStartPersonalNetwork: true)),
        api,
        controller,
        loginStartup: true,
      );
      expect(controller.launches, hasLength(1));
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  test(
    'in-flight personal launch is not displayed as the saved legacy room',
    () async {
      final settings = _LoadedSettings(_configured);
      final api = _StatusApi();
      final controller = _Controller(api);
      final store = StatusStore(
        settingsStore: settings,
        diagnosticsApi: api,
        daemonController: controller,
        enableEventPolling: false,
        startupCatalogRefreshTimeout: Duration.zero,
      );
      addTearDown(store.dispose);
      NetworkScopeSnapshot? during;
      controller.onAdmission = () {
        expect(store.daemonStarting, isTrue);
        expect(store.primaryNetworkId, _roomId);
        expect(store.primaryStartingNetworkId, _personalId);
        during = NetworkOverview.read(store).scopes.single;
      };
      final result = await store.startPersonalNetwork();
      expect(result.ok, isTrue);
      expect(during?.state, NetworkDisplayState.starting);
      expect(during?.roomId, isNull);
      expect(store.primaryStartingNetworkId, isNull);
      expect(store.primaryNetworkId, _personalId);
      expect(settings.settings.networkId, _roomId);
    },
  );

  test(
    'a discovered competing room remains real, not the personal launch intent',
    () async {
      final settings = _LoadedSettings(_configured);
      final api = _StatusApi();
      final controller = _Controller(api);
      final store = StatusStore(
        settingsStore: settings,
        diagnosticsApi: api,
        daemonController: controller,
        enableEventPolling: false,
        startupCatalogRefreshTimeout: Duration.zero,
      );
      addTearDown(store.dispose);
      NetworkScopeSnapshot? during;
      controller.waitAdmission = () async {
        api.network = _roomId;
        await store.refresh();
        during = NetworkOverview.read(store).scopes.single;
      };
      final result = await store.startPersonalNetwork();
      expect(result.ok, isFalse);
      expect(during?.snapshot?.networkId, _roomId);
      expect(during?.roomId, _roomId);
      expect(during?.state, NetworkDisplayState.running);
      expect(store.primaryStartingNetworkId, isNull);
      expect(controller.launches, isEmpty);
      expect(controller.stops, 0);
    },
  );

  test(
    'running legacy room remains occupied even when status is stale',
    () async {
      final settings = _LoadedSettings(_configured);
      final api = _StatusApi()..network = _roomId;
      final controller = _Controller(api);
      final store = StatusStore(
        settingsStore: settings,
        diagnosticsApi: api,
        daemonController: controller,
        enableEventPolling: false,
      );
      addTearDown(store.dispose);
      await store.refresh();
      api.timeoutStatus = true;
      await store.refresh();
      expect(store.snapshot!.networkId, _roomId);
      expect(store.statusSnapshotTimedOut, isTrue);
      expect(store.canStartPersonalNetwork, isFalse);
      expect((await store.startPersonalNetwork()).ok, isFalse);
      expect(controller.launches, isEmpty);
      expect(controller.stops, 0);
    },
  );

  for (final changesNetwork in [false, true]) {
    test(
      'launch fence distinguishes target changes from ordinary preferences ($changesNetwork)',
      () async {
        final settings = _LoadedSettings(_configured);
        final api = _StatusApi();
        final controller = _Controller(api);
        final store = StatusStore(
          settingsStore: settings,
          diagnosticsApi: api,
          daemonController: controller,
          enableEventPolling: false,
          startupCatalogRefreshTimeout: Duration.zero,
        );
        addTearDown(store.dispose);
        controller.onAdmission = () {
          settings.value = changesNetwork
              ? settings.value.copyWith(personalNetworkId: 'different-personal')
              : settings.value.copyWith(themeMode: 'dark');
        };
        final result = await store.startPersonalNetwork();
        expect(result.ok, !changesNetwork);
        expect(controller.launches, hasLength(changesNetwork ? 0 : 1));
        expect(controller.stops, 0);
      },
    );
  }

  for (final winner in [_roomId, _personalId]) {
    test(
      'Android idle intent acknowledges dispatch, not successful start (winner=$winner)',
      () async {
        final api = _StatusApi();
        final transport = _RacingAndroidTransport(() => api.network = winner);
        final controller = DaemonController(
          diagnosticsApi: api,
          androidVpnTransport: transport,
        );
        final result = await controller.startAndroidPersonalForTesting(
          _configured.copyWith(networkId: _personalId),
        );
        expect(result.ok, winner == _personalId);
        expect(transport.dispatched, 1);
        expect(transport.stops, 0);
        expect(transport.permissionRequests, 0);
        expect(api.network, winner);
      },
    );
  }

  test(
    'desktop native launch refuses a live primary before resolving binary',
    () async {
      final api = _StatusApi()..network = _roomId;
      final controller = DaemonController(diagnosticsApi: api);
      final personal = _configured.copyWith(networkId: _personalId);
      final result = await controller.startIfStopped(
        personal,
        interactive: false,
      );
      expect(result.ok, isFalse);
      expect(result.message, contains('already active or busy'));
    },
  );
  test('desktop native launch refuses an unknown diagnostics state', () async {
    final api = _StatusApi()..timeoutStatus = true;
    final controller = DaemonController(diagnosticsApi: api);
    final personal = _configured.copyWith(networkId: _personalId);
    final result = await controller.startIfStopped(
      personal,
      interactive: false,
    );
    expect(result.ok, isFalse);
    expect(result.message, contains('already active or busy'));
  });
}

Future<void> _open(
  WidgetTester tester,
  SettingsStore settings,
  DiagnosticsApi api,
  DaemonController daemon, {
  bool serviceInstalled = false,
  bool loginStartup = false,
}) async {
  await tester.pumpWidget(
    P2WlanApp(
      initialRefresh: false,
      autoStartPolling: false,
      autoCheckForUpdates: false,
      settingsStore: settings,
      diagnosticsApi: api,
      daemonController: daemon,
      installedPersonalServiceProbe: () async => serviceInstalled,
      connectAfterLoginStartup: loginStartup,
    ),
  );
  await tester.pumpAndSettle();
  await tester.pump(const Duration(seconds: 7));
  await tester.pumpAndSettle();
}

class _LoadedSettings extends SettingsStore {
  _LoadedSettings(this.value);
  AppSettings value;
  @override
  AppSettings get settings => value;
  @override
  Future<void> load() async {}
}

class _StatusApi extends DiagnosticsApi {
  String? network;
  bool timeoutStatus = false;

  @override
  Future<bool> fetchHealth(String diagnosticsUrl) async {
    return network != null;
  }

  @override
  DiagnosticsApiException? healthFailureFor(String diagnosticsUrl) =>
      network == null && timeoutStatus
      ? const DiagnosticsApiException(
          'Fake health timeout',
          reasonCode: 'health_timeout',
        )
      : null;

  @override
  Future<DiagnosticsSnapshot> fetchStatus(String diagnosticsUrl) async {
    if (timeoutStatus) {
      throw const DiagnosticsApiException(
        'Fake status timeout',
        reasonCode: 'status_snapshot_timeout',
      );
    }
    return DiagnosticsSnapshot.fromJson({
      'network_id': network,
      'node_id': 'fake-node',
      'virtual_ip': '10.55.0.25',
      'process_id': 101,
      'runtime_incarnation': 1,
      'revision': 1,
      'captured_revision': 1,
      'health': {'status': 'healthy'},
      'peers': [],
    });
  }

  @override
  Future<RoutesResponse> verifyRoutes(String diagnosticsUrl) async =>
      const RoutesResponse(
        contractVersion: 1,
        interfaceName: 'fake0',
        mtu: 1420,
        healthy: true,
        conflictCount: 0,
        entries: [],
      );
}

class _Controller implements DaemonController {
  _Controller(this.api);
  final _StatusApi api;
  final launches = <AppSettings>[];
  final interactive = <bool>[];
  int stops = 0;
  void Function()? onAdmission;
  Future<void> Function()? waitAdmission;

  @override
  Future<DaemonCommandResult> startIfStopped(
    AppSettings settings, {
    int? vpnSettingsRevision,
    bool interactive = true,
    bool Function()? launchAllowed,
  }) async {
    onAdmission?.call();
    if (waitAdmission case final wait?) await wait();
    if (launchAllowed?.call() == false) {
      return const DaemonCommandResult(
        ok: false,
        message: 'fake admission refused',
      );
    }
    launches.add(settings);
    this.interactive.add(interactive);
    api.network = settings.networkId;
    return const DaemonCommandResult(ok: true, message: 'fake started');
  }

  @override
  Future<DaemonCommandResult> stop(String diagnosticsUrl) async {
    stops++;
    api.network = null;
    return const DaemonCommandResult(ok: true, message: 'fake stopped');
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnsupportedError(
    'Unexpected daemon operation: ${invocation.memberName}',
  );
}

class _RacingAndroidTransport
    implements AndroidVpnTransport, AndroidIdleStartingTransport {
  _RacingAndroidTransport(this.dispatch);
  final void Function() dispatch;
  int dispatched = 0;
  int stops = 0;
  int permissionRequests = 0;

  @override
  Future<bool> startIfIdle(String requestJson) async {
    dispatched++;
    dispatch();
    return true;
  }

  @override
  Future<bool> start(String requestJson) async =>
      throw StateError('replacing start not allowed');

  @override
  Future<bool> stop() async {
    stops++;
    return true;
  }

  @override
  Future<bool> prepareVpn() async {
    permissionRequests++;
    return false;
  }

  @override
  Future<AndroidVpnStatus> status() async => const AndroidVpnStatus(
    serviceRunning: false,
    nativeRunning: false,
    nativeReady: false,
  );
}
