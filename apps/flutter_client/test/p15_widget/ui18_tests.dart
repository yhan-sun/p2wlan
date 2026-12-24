part of '../p15_widget_test.dart';

class _Ui18SilentStatusStore extends StatusStore {
  _Ui18SilentStatusStore({
    required super.settingsStore,
    required super.diagnosticsApi,
    required super.daemonController,
    super.autoRefreshInterval = const Duration(minutes: 5),
    super.enableFreshnessTimer = false,
  });

  int suppressedNotifications = 0;

  @override
  void notifyListeners() {
    suppressedNotifications += 1;
  }
}

class _Ui18HangingStatusApi extends _FakeDiagnosticsApi {
  _Ui18HangingStatusApi() : super(health: true);
  final pending = Completer<DiagnosticsSnapshot>();

  @override
  Future<DiagnosticsSnapshot> fetchStatus(String diagnosticsUrl) =>
      pending.future;
}

class _Ui18ObservedSettingsStore extends SettingsStore {
  _Ui18ObservedSettingsStore({super.settingsFile, super.tokenRepository});
  int activeListeners = 0;

  @override
  void addListener(VoidCallback listener) {
    activeListeners += 1;
    super.addListener(listener);
  }

  @override
  void removeListener(VoidCallback listener) {
    activeListeners -= 1;
    super.removeListener(listener);
  }
}

class _Ui18ObservedStatusStore extends StatusStore {
  _Ui18ObservedStatusStore({
    required super.settingsStore,
    required super.diagnosticsApi,
    required super.daemonController,
    super.autoRefreshInterval = const Duration(minutes: 5),
    super.enableFreshnessTimer = false,
  });
  int activeListeners = 0;

  @override
  void addListener(VoidCallback listener) {
    activeListeners += 1;
    super.addListener(listener);
  }

  @override
  void removeListener(VoidCallback listener) {
    activeListeners -= 1;
    super.removeListener(listener);
  }
}

Future<_Stores> _ui18Stores(
  WidgetTester tester, {
  required _FakeDiagnosticsApi api,
  bool silentStatus = false,
  String authToken = '',
  SettingsStore Function(File file, SecureTokenRepository tokens)?
  settingsFactory,
  StatusStore Function(
    SettingsStore settingsStore,
    DiagnosticsApi diagnosticsApi,
    DaemonController daemonController,
  )?
  statusFactory,
}) async => (await tester.runAsync(() async {
  final tempDir = await Directory.systemTemp.createTemp('ui18_');
  final repo = InMemorySecureTokenRepository();
  final file = File('${tempDir.path}/settings.json');
  final settings = settingsFactory != null
      ? settingsFactory(file, repo)
      : SettingsStore(settingsFile: file, tokenRepository: repo);
  await settings.load();
  await settings.updateSettings(
    settings.settings.copyWith(
      controlServer: 'https://old.example.com',
      diagnosticsUrl: 'http://127.0.0.1:39277',
      languageCode: 'en',
      authToken: authToken,
      deviceName: 'UI18 old device',
      accountEmail: 'old@example.com',
      accountUsername: 'old-user',
    ),
  );
  final status = statusFactory != null
      ? statusFactory(settings, api, _FakeDaemonController(api))
      : silentStatus
      ? _Ui18SilentStatusStore(
          settingsStore: settings,
          diagnosticsApi: api,
          daemonController: _FakeDaemonController(api),
          autoRefreshInterval: const Duration(minutes: 5),
          enableFreshnessTimer: false,
        )
      : _Ui18ObservedStatusStore(
          settingsStore: settings,
          diagnosticsApi: api,
          daemonController: _FakeDaemonController(api),
          autoRefreshInterval: const Duration(minutes: 5),
          enableFreshnessTimer: false,
        );
  return _Stores(tempDir, settings, status, repo);
}))!;

Future<void> _ui18SwitchAccount(
  WidgetTester tester,
  _Stores stores, {
  required String token,
  String server = 'https://new.example.com',
  String deviceName = 'UI18 new device',
}) async {
  await tester.runAsync(
    () => stores.settingsStore.updateSettings(
      stores.settingsStore.settings.copyWith(
        controlServer: server,
        authToken: token,
        deviceName: deviceName,
        accountEmail: 'new@example.com',
        accountUsername: 'new-user',
      ),
    ),
  );
  await tester.pump();
}

void _registerUi18Tests() {
  testWidgets(
    'UI18: silent status store account switch clears old transport/token drafts and save action',
    (tester) async {
      final api = _FakeDiagnosticsApi(health: false);
      final stores = await _ui18Stores(
        tester,
        api: api,
        silentStatus: true,
        authToken: 'old-account-token',
      );
      addTearDown(stores.dispose);
      await _ui16PumpSettings(tester, stores);
      await _openCategory(tester, 'Advanced Network');
      await _ui16Select(tester, 'settings-transport-fec', 'Off');
      await _openCategory(tester, 'Account & Connection');
      await tester.tap(find.text('Change credential'));
      await tester.pump();
      final tokenField = _settingsTextField('Auth token');
      expect(tokenField, findsOneWidget);
      await tester.enterText(tokenField, 'old-secret-draft');
      await tester.pump();
      expect(find.byKey(const Key('settings-save-button')), findsOneWidget);

      await _ui18SwitchAccount(tester, stores, token: 'new-account-token');
      await tester.pumpAndSettle();

      expect(
        (stores.statusStore as _Ui18SilentStatusStore).suppressedNotifications,
        greaterThan(0),
      );
      expect(stores.settingsStore.settings.authToken, 'new-account-token');
      expect(
        find.byKey(const Key('settings-save-button')),
        findsNothing,
        reason:
            'old account draft must not remain submittable after owner switch',
      );
      expect(find.text('old-secret-draft'), findsNothing);
      expect(_settingsTextField('Auth token'), findsNothing);
      await _openCategory(tester, 'Advanced Network');
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('settings-transport-fec')),
          matching: find.text('Use profile configuration'),
        ),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'UI18: account switch during in-flight transport save unlocks immediately and late old save cannot clobber new save',
    (tester) async {
      late _Ui16GateSettingsStore gateStore;
      final api = _FakeDiagnosticsApi(health: false);
      final stores = await _ui18Stores(
        tester,
        api: api,
        authToken: 'old-account-token',
        settingsFactory: (file, tokens) => gateStore = _Ui16GateSettingsStore(
          settingsFile: file,
          tokenRepository: tokens,
        ),
      );
      addTearDown(stores.dispose);
      await _ui16PumpSettings(tester, stores);
      await _openCategory(tester, 'Advanced Network');
      await _ui16Select(tester, 'settings-transport-fec', 'Off');
      final oldGate = Completer<void>();
      gateStore.gateAfterWrite = true;
      gateStore.saveGate = oldGate;
      await _tapSave(tester);
      await _waitFor(tester, () => gateStore.gateEntered);

      await _ui18SwitchAccount(tester, stores, token: 'new-account-token');
      expect(
        _ui16SelectEnabled(tester, const ValueKey('settings-transport-fec')),
        isTrue,
        reason:
            'new owner must be usable while old save promise is still pending',
      );

      await _ui16Select(tester, 'settings-transport-fec', 'Strong');
      final newGate = Completer<void>();
      gateStore.gateEntered = false;
      gateStore.saveGate = newGate;
      gateStore.gateAfterWrite = true;
      await _tapSave(tester);
      await _waitFor(
        tester,
        () => gateStore.gateEntered && gateStore.saveGate == newGate,
      );

      oldGate.complete();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(
        _ui16SelectEnabled(tester, const ValueKey('settings-transport-fec')),
        isFalse,
        reason: 'late old finally must not clear the new in-flight save',
      );

      newGate.complete();
      await _waitFor(
        tester,
        () => _ui16SelectEnabled(
          tester,
          const ValueKey('settings-transport-fec'),
        ),
      );
      await tester.pump();
      expect(stores.settingsStore.settings.authToken, 'new-account-token');
      expect(
        stores.settingsStore.settings.desktopTransportOverrides.fec,
        FecOverride.strong,
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'UI18: real status store notify chain clears drafts without polling or next status event',
    (tester) async {
      final api = _Ui18HangingStatusApi();
      final stores = await _ui18Stores(
        tester,
        api: api,
        authToken: 'old-account-token',
      );
      addTearDown(stores.dispose);
      await _ui16PumpSettings(tester, stores);
      await _openCategory(tester, 'Advanced Network');
      await _ui16Select(tester, 'settings-transport-fec', 'Off');
      await _openCategory(tester, 'Account & Connection');
      await tester.tap(find.text('Change credential'));
      await tester.pump();
      await tester.enterText(
        _settingsTextField('Auth token'),
        'old-secret-draft',
      );
      await tester.pump();
      expect(find.byKey(const Key('settings-save-button')), findsOneWidget);

      await _ui18SwitchAccount(tester, stores, token: 'new-account-token');
      await tester.pump();

      expect(api.statusFetchCount, 0);
      expect(find.byKey(const Key('settings-save-button')), findsNothing);
      expect(find.text('old-secret-draft'), findsNothing);
      expect(_settingsTextField('Auth token'), findsNothing);
      await _openCategory(tester, 'Advanced Network');
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('settings-transport-fec')),
          matching: find.text('Use profile configuration'),
        ),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'UI18: same-account unsaved edits survive status and identity refreshes',
    (tester) async {
      final api = _FakeDiagnosticsApi(health: false);
      final stores = await _ui18Stores(
        tester,
        api: api,
        authToken: 'same-account-token',
      );
      addTearDown(stores.dispose);
      await _ui16PumpSettings(tester, stores);
      await _openCategory(tester, 'Advanced Network');
      await _ui16Select(tester, 'settings-transport-fec', 'Off');
      await _openCategory(tester, 'General');
      await tester.enterText(
        _settingsTextField('Device name'),
        'UI18 unsaved device',
      );
      await tester.pump();
      await tester.runAsync(() => stores.statusStore.refresh(silent: true));
      await tester.runAsync(
        () => stores.settingsStore.updateAccountIdentity(
          email: 'same-updated@example.com',
          username: 'same-user',
        ),
      );
      await tester.pump();
      expect(
        tester
            .widget<TextField>(_settingsTextField('Device name'))
            .controller!
            .text,
        'UI18 unsaved device',
      );
      expect(find.byKey(const Key('settings-save-button')), findsOneWidget);
      await _openCategory(tester, 'Advanced Network');
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('settings-transport-fec')),
          matching: find.text('Off'),
        ),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'UI18: settings store listener is attached and removed across store replacement and disposal',
    (tester) async {
      var dirtyCallbacks = 0;
      void onDirty(bool _) => dirtyCallbacks += 1;
      final api = _FakeDiagnosticsApi(health: false);
      final stores1 = await _ui18Stores(
        tester,
        api: api,
        authToken: 'one-token',
        settingsFactory: (file, tokens) => _Ui18ObservedSettingsStore(
          settingsFile: file,
          tokenRepository: tokens,
        ),
        statusFactory: (settingsStore, diagnosticsApi, daemonController) =>
            _Ui18ObservedStatusStore(
              settingsStore: settingsStore,
              diagnosticsApi: diagnosticsApi,
              daemonController: daemonController,
              autoRefreshInterval: const Duration(minutes: 5),
              enableFreshnessTimer: false,
            ),
      );
      addTearDown(stores1.dispose);
      final settings1 = stores1.settingsStore as _Ui18ObservedSettingsStore;
      final status1 = stores1.statusStore as _Ui18ObservedStatusStore;
      final baselineSettings1 = settings1.activeListeners;
      expect(status1.activeListeners, 0);

      tester.view.physicalSize = const Size(1000, 1800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        _TestApp(
          child: SettingsPage(
            settingsStore: settings1,
            statusStore: status1,
            capabilities: PlatformCapabilities.fromPlatform('macos'),
            onDirtyChanged: onDirty,
          ),
        ),
      );
      await tester.pumpAndSettle();
      final pageSettingsListeners =
          settings1.activeListeners - baselineSettings1;
      expect(pageSettingsListeners, greaterThan(0));
      expect(status1.activeListeners, 1);

      // Replace only StatusStore on the same SettingsStore.
      final status2 = _Ui18ObservedStatusStore(
        settingsStore: settings1,
        diagnosticsApi: api,
        daemonController: _FakeDaemonController(api),
        autoRefreshInterval: const Duration(minutes: 5),
        enableFreshnessTimer: false,
      );
      final baselineWithBoth = settings1.activeListeners;
      await tester.pumpWidget(
        _TestApp(
          child: SettingsPage(
            settingsStore: settings1,
            statusStore: status2,
            capabilities: PlatformCapabilities.fromPlatform('macos'),
            onDirtyChanged: onDirty,
          ),
        ),
      );
      await tester.pump();
      expect(status1.activeListeners, 0);
      expect(status2.activeListeners, 1);
      expect(
        settings1.activeListeners,
        baselineWithBoth,
        reason: 'status-only replacement must not duplicate settings listener',
      );

      // Replace both stores; old settings listener must be removed.
      final repo2 = InMemorySecureTokenRepository();
      final temp2 = await tester.runAsync(
        () => Directory.systemTemp.createTemp('ui18_repl_'),
      );
      final settings2 = _Ui18ObservedSettingsStore(
        settingsFile: File('${temp2!.path}/settings.json'),
        tokenRepository: repo2,
      );
      await tester.runAsync(() async {
        await settings2.load();
        await settings2.updateSettings(
          settings2.settings.copyWith(
            controlServer: 'https://two.example.com',
            diagnosticsUrl: 'http://127.0.0.1:39277',
            languageCode: 'en',
            authToken: 'two-token',
            deviceName: 'UI18 two',
          ),
        );
      });
      final status3 = _Ui18ObservedStatusStore(
        settingsStore: settings2,
        diagnosticsApi: api,
        daemonController: _FakeDaemonController(api),
        autoRefreshInterval: const Duration(minutes: 5),
        enableFreshnessTimer: false,
      );
      addTearDown(() {
        status2.dispose();
        status3.dispose();
        settings2.dispose();
        temp2.deleteSync(recursive: true);
      });
      final baselineSettings2 = settings2.activeListeners;
      await tester.pumpWidget(
        _TestApp(
          child: SettingsPage(
            settingsStore: settings2,
            statusStore: status3,
            capabilities: PlatformCapabilities.fromPlatform('macos'),
            onDirtyChanged: onDirty,
          ),
        ),
      );
      await tester.pump();
      expect(status2.activeListeners, 0);
      expect(status3.activeListeners, 1);
      expect(settings1.activeListeners, baselineSettings1 + 1);
      expect(
        settings2.activeListeners,
        baselineSettings2 + pageSettingsListeners,
      );

      await tester.pumpWidget(_TestApp(child: const SizedBox.shrink()));
      await tester.pump();
      expect(status3.activeListeners, 0);
      expect(settings2.activeListeners, baselineSettings2);
      expect(settings1.activeListeners, baselineSettings1 + 1);
      final callbacksAfterDispose = dirtyCallbacks;
      await tester.runAsync(
        () => settings2.updateSettings(
          settings2.settings.copyWith(authToken: 'after-dispose'),
        ),
      );
      status3.notifyListeners();
      await tester.pump();
      expect(dirtyCallbacks, callbacksAfterDispose);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'UI18: own Account & Connection save keeps another category draft',
    (tester) async {
      final api = _FakeDiagnosticsApi(health: false);
      final stores = await _ui18Stores(
        tester,
        api: api,
        authToken: 'old-account-token',
      );
      addTearDown(stores.dispose);
      await _ui16PumpSettings(tester, stores);
      await _openCategory(tester, 'Advanced Network');
      await _ui16Select(tester, 'settings-transport-fec', 'Off');
      await _openCategory(tester, 'Account & Connection');
      await tester.tap(find.text('Change credential'));
      await tester.pump();
      await tester.enterText(
        _settingsTextField('Auth token'),
        'replacement-account-token',
      );
      await tester.pump();
      await _tapSave(tester);
      await _waitFor(
        tester,
        () =>
            stores.settingsStore.settings.authToken ==
            'replacement-account-token',
      );
      await _waitFor(
        tester,
        () => find.byKey(const Key('settings-save-button')).evaluate().isEmpty,
      );
      await _openCategory(tester, 'Advanced Network');
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('settings-transport-fec')),
          matching: find.text('Off'),
        ),
        findsOneWidget,
        reason:
            'saving Account & Connection must not reset another category draft',
      );
      expect(tester.takeException(), isNull);
    },
  );
}
