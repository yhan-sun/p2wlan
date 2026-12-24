part of '../p15_widget_test.dart';

class _Ui16GateSettingsStore extends SettingsStore {
  _Ui16GateSettingsStore({super.settingsFile, super.tokenRepository});
  Completer<void>? saveGate;
  bool gateAfterWrite = false;
  bool gateEntered = false;

  @override
  Future<void> updateConnectionSettings({
    required String diagnosticsUrl,
    required String controlServer,
    required String authToken,
    required String networkId,
    required String virtualIp,
    required String deviceName,
    required String overlayCidr,
    required String tunInterface,
    required int mtu,
    required String udpBind,
    required String udpAdvertise,
    required String socketPool,
    required String relayServers,
    DesktopTransportOverrides? desktopTransportOverrides,
    required String closeBehavior,
  }) async {
    await super.updateConnectionSettings(
      diagnosticsUrl: diagnosticsUrl,
      controlServer: controlServer,
      authToken: authToken,
      networkId: networkId,
      virtualIp: virtualIp,
      deviceName: deviceName,
      overlayCidr: overlayCidr,
      tunInterface: tunInterface,
      mtu: mtu,
      udpBind: udpBind,
      udpAdvertise: udpAdvertise,
      socketPool: socketPool,
      relayServers: relayServers,
      desktopTransportOverrides: desktopTransportOverrides,
      closeBehavior: closeBehavior,
    );
    if (gateAfterWrite) {
      gateEntered = true;
      final gate = saveGate;
      if (gate != null) await gate.future;
    }
  }
}

Future<_Stores> _ui16Stores(
  WidgetTester tester, {
  required _FakeDiagnosticsApi api,
  SecureTokenRepository? tokenRepository,
  SettingsStore Function(File file, SecureTokenRepository tokens)?
  settingsFactory,
}) async => (await tester.runAsync(() async {
  final tempDir = await Directory.systemTemp.createTemp('ui16_');
  final repo = tokenRepository ?? InMemorySecureTokenRepository();
  final settingsFile = File('${tempDir.path}/settings.json');
  final settings = settingsFactory != null
      ? settingsFactory(settingsFile, repo)
      : SettingsStore(settingsFile: settingsFile, tokenRepository: repo);
  await settings.load();
  await settings.updateSettings(
    settings.settings.copyWith(
      controlServer: 'https://control.example.com',
      diagnosticsUrl: 'http://127.0.0.1:39277',
      languageCode: 'en',
      authToken: '',
      deviceName: 'UI16 device',
    ),
  );
  final status = StatusStore(
    settingsStore: settings,
    diagnosticsApi: api,
    daemonController: _FakeDaemonController(api),
    autoRefreshInterval: const Duration(minutes: 5),
    enableFreshnessTimer: false,
  );
  return _Stores(tempDir, settings, status, repo);
}))!;

bool _ui16SelectEnabled(WidgetTester tester, Key key) {
  final segmented = find.descendant(
    of: find.byKey(key),
    matching: find.byType(SegmentedButton<String>),
  );
  if (segmented.evaluate().isNotEmpty) {
    return tester
            .widget<SegmentedButton<String>>(segmented)
            .onSelectionChanged !=
        null;
  }
  final buttons = find.descendant(
    of: find.byKey(key),
    matching: find.byType(OutlinedButton),
  );
  for (final element in buttons.evaluate()) {
    if ((element.widget as OutlinedButton).onPressed != null) return true;
  }
  return false;
}

Future<void> _ui16PumpSettings(
  WidgetTester tester,
  _Stores stores, {
  PlatformCapabilities? capabilities,
  bool settle = true,
}) async {
  tester.view.physicalSize = const Size(1000, 1800);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(
    _TestApp(
      child: SettingsPage(
        settingsStore: stores.settingsStore,
        statusStore: stores.statusStore,
        capabilities:
            capabilities ?? PlatformCapabilities.fromPlatform('macos'),
      ),
    ),
  );
  if (settle) {
    await tester.pumpAndSettle();
  } else {
    await tester.pump();
  }
}

Future<void> _ui16Select(WidgetTester tester, String key, String option) async {
  await _openAppSelect(tester, ValueKey(key));
  await tester.pumpAndSettle();
  await tester.tap(find.text(option).last);
  await tester.pumpAndSettle();
}

bool _ui16NoNotice(WidgetTester tester) {
  final strings = AppStrings.fromCode('en');
  for (final text in [
    strings.diagnosticsUrlSaved,
    strings.settingsSavedRestartRequired,
    strings.settingsSaveFailed,
  ]) {
    if (find.text(text).evaluate().isNotEmpty) return false;
  }
  return true;
}

void _registerUi16Tests() {
  testWidgets(
    'Settings transport Auto/Off preserves fields on failure retry and reopen',
    (tester) async {
      final repo = _PausedSettingsTokenRepository();
      addTearDown(repo.release);
      final api = _FakeDiagnosticsApi(health: false);
      final stores = await _ui16Stores(tester, api: api, tokenRepository: repo);
      addTearDown(stores.dispose);
      await _ui16PumpSettings(tester, stores);
      await _openCategory(tester, 'Advanced Network');
      const fecKey = 'settings-transport-fec';
      const compressionKey = 'settings-transport-compression';
      const qosKey = 'settings-transport-qos';

      await _ui16Select(tester, fecKey, 'Automatic');
      await _ui16Select(tester, compressionKey, 'Off');
      await _ui16Select(tester, qosKey, 'Off');
      await _tapSave(tester);
      await _waitFor(
        tester,
        () =>
            stores.settingsStore.settings.desktopTransportOverrides ==
            (
              fec: FecOverride.auto,
              compression: CompressionOverride.off,
              qos: QosOverride.disabled,
            ),
      );
      await _waitForSaveComplete(tester, const ValueKey(fecKey));
      expect(
        desktopTransportArguments(
          stores.settingsStore.settings.desktopTransportOverrides,
        ),
        ['--fec-mode', 'auto', '--compression', 'off', '--qos', 'false'],
      );

      // Reopen from disk: explicit Auto/Off/disabled survive.
      final reopened = SettingsStore(
        settingsFile: File('${stores.tempDir.path}/settings.json'),
        tokenRepository: InMemorySecureTokenRepository(),
      );
      addTearDown(reopened.dispose);
      await tester.runAsync(reopened.load);
      expect(reopened.settings.desktopTransportOverrides, (
        fec: FecOverride.auto,
        compression: CompressionOverride.off,
        qos: QosOverride.disabled,
      ));

      // Modify only FEC, fail persistence, keep draft and all other fields,
      // then retry without reselecting.
      await _ui16Select(tester, fecKey, 'Strong');
      repo.pauseNextWrite();
      await _tapSave(tester);
      await _waitFor(tester, () => repo.waiting);
      repo.release(fail: true);
      await _waitFor(
        tester,
        () => find
            .text(AppStrings.fromCode('en').settingsSaveFailed)
            .evaluate()
            .isNotEmpty,
      );
      expect(stores.settingsStore.settings.desktopTransportOverrides, (
        fec: FecOverride.auto,
        compression: CompressionOverride.off,
        qos: QosOverride.disabled,
      ));
      expect(
        find.descendant(
          of: find.byKey(const ValueKey(fecKey)),
          matching: find.text('Strong'),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byKey(const ValueKey(compressionKey)),
          matching: find.text('Off'),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byKey(const ValueKey(qosKey)),
          matching: find.text('Off'),
        ),
        findsOneWidget,
      );
      expect(find.byKey(const Key('settings-save-button')), findsOneWidget);
      await _tapSave(tester);
      await _waitFor(
        tester,
        () =>
            stores.settingsStore.settings.desktopTransportOverrides ==
            (
              fec: FecOverride.strong,
              compression: CompressionOverride.off,
              qos: QosOverride.disabled,
            ),
      );
      await _waitForSaveComplete(tester, const ValueKey(fecKey));
      expect(
        desktopTransportArguments(
          stores.settingsStore.settings.desktopTransportOverrides,
        ),
        ['--fec-mode', 'strong', '--compression', 'off', '--qos', 'false'],
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'saving transport override while daemon runs marks restart pending without live activation claim',
    (tester) async {
      final snapshot = (await tester.runAsync(_loadFixtureSnapshot))!;
      final api = _FakeDiagnosticsApi(health: true, snapshot: snapshot);
      final stores = await _ui16Stores(tester, api: api);
      addTearDown(stores.dispose);
      await tester.runAsync(() => stores.statusStore.refresh());
      await _ui16PumpSettings(tester, stores);
      await _openCategory(tester, 'Advanced Network');
      final strings = AppStrings.fromCode('en');
      expect(find.text(strings.transportOverridesDescription), findsOneWidget);
      await _ui16Select(tester, 'settings-transport-fec', 'Off');
      await _tapSave(tester);
      await _waitFor(
        tester,
        () =>
            stores.settingsStore.settings.desktopTransportOverrides.fec ==
            FecOverride.off,
      );
      expect(stores.statusStore.primaryConfigurationPending, isTrue);
      await _waitFor(
        tester,
        () => find.text(strings.restartRequired).evaluate().isNotEmpty,
      );
      expect(find.text(strings.restartRequired), findsWidgets);
      expect(stores.statusStore.snapshot!.processId, snapshot.processId);
      expect(
        desktopTransportArguments(
          stores.settingsStore.settings.desktopTransportOverrides,
        ),
        ['--fec-mode', 'off'],
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'replaced SettingsStore/StatusStore drops old transport save receipt and reloads new draft',
    (tester) async {
      final repoA = _PausedSettingsTokenRepository();
      addTearDown(repoA.release);
      final apiA = _FakeDiagnosticsApi(health: false);
      final storesA = await _ui16Stores(
        tester,
        api: apiA,
        tokenRepository: repoA,
      );
      addTearDown(storesA.dispose);
      await tester.runAsync(
        () => storesA.settingsStore.updateSettings(
          storesA.settingsStore.settings.copyWith(
            deviceName: 'Owner A',
            desktopTransportOverrides: (
              fec: FecOverride.auto,
              compression: CompressionOverride.off,
              qos: QosOverride.enabled,
            ),
          ),
        ),
      );
      await _ui16PumpSettings(tester, storesA);
      await _openCategory(tester, 'Advanced Network');
      const fecKey = 'settings-transport-fec';
      expect(
        find.descendant(
          of: find.byKey(const ValueKey(fecKey)),
          matching: find.text('Automatic'),
        ),
        findsOneWidget,
      );
      await _ui16Select(tester, fecKey, 'Off');
      repoA.pauseNextWrite();
      await _tapSave(tester);
      await _waitFor(tester, () => repoA.waiting);

      final apiB = _FakeDiagnosticsApi(health: false);
      final storesB = await _ui16Stores(tester, api: apiB);
      addTearDown(storesB.dispose);
      await tester.runAsync(
        () => storesB.settingsStore.updateSettings(
          storesB.settingsStore.settings.copyWith(
            deviceName: 'Owner B',
            desktopTransportOverrides: defaultDesktopTransportOverrides,
          ),
        ),
      );
      await _ui16PumpSettings(tester, storesB, settle: false);
      // New owner's settings are loaded; the old save's paused state cannot
      // keep the replacement UI disabled or carry over owner A's draft.
      expect(
        find.descendant(
          of: find.byKey(const ValueKey(fecKey)),
          matching: find.text('Use profile configuration'),
        ),
        findsOneWidget,
      );
      expect(_ui16SelectEnabled(tester, const ValueKey(fecKey)), isTrue);
      await _ui16Select(tester, fecKey, 'Strong');
      expect(
        find.descendant(
          of: find.byKey(const ValueKey(fecKey)),
          matching: find.text('Strong'),
        ),
        findsOneWidget,
      );

      repoA.release();
      await _waitFor(
        tester,
        () =>
            storesA.settingsStore.settings.desktopTransportOverrides.fec ==
            FecOverride.off,
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(_ui16NoNotice(tester), isTrue);
      expect(
        find.descendant(
          of: find.byKey(const ValueKey(fecKey)),
          matching: find.text('Strong'),
        ),
        findsOneWidget,
      );
      expect(find.byKey(const Key('settings-save-button')), findsOneWidget);
      expect(
        storesB.settingsStore.settings.desktopTransportOverrides,
        defaultDesktopTransportOverrides,
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'room switch during transport save drops stale receipt and refresh',
    (tester) async {
      late _Ui16GateSettingsStore gateStore;
      final api = _FakeDiagnosticsApi(
        health: true,
        snapshot: await tester.runAsync(_loadFixtureSnapshot),
      );
      final stores = await _ui16Stores(
        tester,
        api: api,
        settingsFactory: (file, tokens) => gateStore = _Ui16GateSettingsStore(
          settingsFile: file,
          tokenRepository: tokens,
        ),
      );
      addTearDown(stores.dispose);
      await tester.runAsync(() => stores.statusStore.refresh());
      await _ui16PumpSettings(tester, stores);
      await _openCategory(tester, 'Advanced Network');
      await _ui16Select(tester, 'settings-transport-fec', 'Off');
      final gate = Completer<void>();
      gateStore.gateAfterWrite = true;
      gateStore.saveGate = gate;
      await _tapSave(tester);
      await _waitFor(tester, () => gateStore.gateEntered);
      expect(
        stores.settingsStore.settings.desktopTransportOverrides.fec,
        FecOverride.off,
      );
      const nextRoom = 'room-00000000000000000000000000000011';
      await tester.runAsync(
        () => stores.settingsStore.updateSettings(
          stores.settingsStore.settings.copyWith(
            networkId: nextRoom,
            overlayCidr: '10.21.1.0/24',
            virtualIp: '',
          ),
        ),
      );
      expect(stores.settingsStore.settings.networkId, nextRoom);
      final fetchesBefore = api.statusFetchCount;
      gate.complete();
      await _waitFor(
        tester,
        () => _ui16SelectEnabled(
          tester,
          const ValueKey('settings-transport-fec'),
        ),
      );
      await tester.pump();
      expect(_ui16NoNotice(tester), isTrue);
      expect(api.statusFetchCount, fetchesBefore);
      expect(stores.settingsStore.settings.networkId, nextRoom);
      expect(
        stores.settingsStore.settings.desktopTransportOverrides.fec,
        FecOverride.off,
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'daemon process replacement during transport save drops old success receipt',
    (tester) async {
      late _Ui16GateSettingsStore gateStore;
      final initial = (await tester.runAsync(_loadFixtureSnapshot))!;
      final api = _FakeDiagnosticsApi(health: true, snapshot: initial);
      final stores = await _ui16Stores(
        tester,
        api: api,
        settingsFactory: (file, tokens) => gateStore = _Ui16GateSettingsStore(
          settingsFile: file,
          tokenRepository: tokens,
        ),
      );
      addTearDown(stores.dispose);
      await tester.runAsync(() => stores.statusStore.refresh());
      await _ui16PumpSettings(tester, stores);
      await _openCategory(tester, 'Advanced Network');
      await _ui16Select(tester, 'settings-transport-fec', 'Off');
      final gate = Completer<void>();
      gateStore.gateAfterWrite = true;
      gateStore.saveGate = gate;
      await _tapSave(tester);
      await _waitFor(tester, () => gateStore.gateEntered);

      final raw = jsonDecode(jsonEncode(initial.raw)) as Map<String, dynamic>;
      raw['process_id'] = (initial.processId ?? 0) + 100;
      raw['runtime_incarnation'] = (initial.runtimeIncarnation ?? 1) + 1;
      raw['revision'] = initial.revision + 1;
      raw['captured_revision'] = initial.revision + 1;
      raw['uptime_ms'] = initial.uptimeMs + 1000;
      raw['captured_at_ms'] = initial.uptimeMs + 1000;
      final replacement = DiagnosticsSnapshot.fromJson(raw);
      api.snapshot = replacement;
      await tester.runAsync(() => stores.statusStore.refresh());
      expect(stores.statusStore.snapshot?.processId, replacement.processId);
      final fetchesBefore = api.statusFetchCount;
      gate.complete();
      await _waitFor(
        tester,
        () => _ui16SelectEnabled(
          tester,
          const ValueKey('settings-transport-fec'),
        ),
      );
      await tester.pump();
      expect(_ui16NoNotice(tester), isTrue);
      expect(api.statusFetchCount, fetchesBefore);
      expect(tester.takeException(), isNull);
    },
  );
}
