part of '../p15_widget_test.dart';

class _Ui08RestartStatusStore extends StatusStore {
  _Ui08RestartStatusStore._(
    SettingsStore settingsStore,
    _FakeDiagnosticsApi api,
  ) : super(
        settingsStore: settingsStore,
        diagnosticsApi: api,
        daemonController: _FakeDaemonController(api),
      );

  factory _Ui08RestartStatusStore(SettingsStore settingsStore) =>
      _Ui08RestartStatusStore._(
        settingsStore,
        _FakeDiagnosticsApi(health: true),
      );

  final stopCompleter = Completer<DaemonCommandResult>();
  var stopCalls = 0;
  var startCalls = 0;

  @override
  bool get primaryConfigurationPending => true;

  @override
  bool get daemonReachable => true;

  @override
  bool get healthReachable => true;

  @override
  bool get daemonBusy => false;

  @override
  Future<DaemonCommandResult> stopPrimaryDaemon() {
    stopCalls += 1;
    return stopCompleter.future;
  }

  @override
  Future<DaemonCommandResult> startDaemon() async {
    startCalls += 1;
    return const DaemonCommandResult(ok: true, message: '');
  }
}

void _registerUi08Tests() {
  testWidgets(
    'stale restart request after same-account room switch does not start daemon in new room',
    (tester) async {
      final api = _FakeDiagnosticsApi(health: false);
      final stores = (await tester.runAsync(() => _makeStores(api: api)))!;
      addTearDown(stores.dispose);
      final restartStore = _Ui08RestartStatusStore(stores.settingsStore);
      addTearDown(restartStore.dispose);
      await tester.pumpWidget(
        _TestApp(
          child: SettingsPage(
            settingsStore: stores.settingsStore,
            statusStore: restartStore,
            capabilities: PlatformCapabilities.fromPlatform('macos'),
            onLogout: () {},
          ),
        ),
      );
      await tester.pumpAndSettle();
      await _openCategory(tester, 'General');
      final restart = find.text('Restart and apply');
      expect(restart, findsOneWidget);
      await tester.tap(restart);
      await tester.pump();
      expect(restartStore.stopCalls, 1);
      const nextRoom = 'room-00000000000000000000000000000011';
      await tester.runAsync(
        () => stores.settingsStore.updateSettings(
          stores.settingsStore.settings.copyWith(networkId: nextRoom),
        ),
      );
      restartStore.stopCompleter.complete(
        const DaemonCommandResult(ok: true, message: ''),
      );
      await tester.pump();
      await tester.pump();
      expect(restartStore.startCalls, 0);
      expect(stores.settingsStore.settings.networkId, nextRoom);
      expect(tester.takeException(), isNull);
    },
  );

  test(
    'remembered wake agent cache stays scoped to account credentials',
    () async {
      final api = _FakeDiagnosticsApi(health: false);
      final stores = await _makeStores(api: api);
      addTearDown(stores.dispose);
      await stores.settingsStore.updateSettings(
        stores.settingsStore.settings.copyWith(
          controlServer: 'https://control.example.com',
          authToken: 'a.eyJ1c2VyX2lkIjoiYWNjb3VudC1hIn0.b',
        ),
      );
      await stores.settingsStore.rememberWakeAgent(
        'target-device-id',
        'agent-a',
      );
      expect(stores.settingsStore.wakeAgent('target-device-id'), 'agent-a');
      await stores.settingsStore.updateSettings(
        stores.settingsStore.settings.copyWith(
          controlServer: 'https://control.example.com',
          authToken: 'a.eyJ1c2VyX2lkIjoiYWNjb3VudC1iIn0.b',
        ),
      );
      expect(
        stores.settingsStore.wakeAgent('target-device-id'),
        isNull,
        reason: 'remembered agents must not cross account session cache',
      );
    },
  );
}
