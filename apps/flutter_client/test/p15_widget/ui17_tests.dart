part of '../p15_widget_test.dart';

void _registerUi17Tests() {
  testWidgets(
    'same-store account switch during transport save drops old receipt and preserves new account',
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

      await tester.runAsync(
        () => stores.settingsStore.updateSettings(
          stores.settingsStore.settings.copyWith(
            authToken: 'next-account-token',
            accountEmail: 'next@example.com',
            accountUsername: 'next',
          ),
        ),
      );
      expect(stores.settingsStore.settings.authToken, 'next-account-token');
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
      expect(stores.settingsStore.settings.authToken, 'next-account-token');
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'same-store account switch during failed transport save drops old error and retry works',
    (tester) async {
      final repo = _PausedSettingsTokenRepository();
      addTearDown(repo.release);
      final api = _FakeDiagnosticsApi(health: false);
      final stores = await _ui16Stores(tester, api: api, tokenRepository: repo);
      addTearDown(stores.dispose);
      await _ui16PumpSettings(tester, stores);
      await _openCategory(tester, 'Advanced Network');
      await _ui16Select(tester, 'settings-transport-fec', 'Off');
      repo.pauseNextWrite();
      await _tapSave(tester);
      await _waitFor(tester, () => repo.waiting);
      unawaited(
        stores.settingsStore.updateSettings(
          stores.settingsStore.settings.copyWith(
            authToken: 'next-account-token',
            accountEmail: 'next@example.com',
            accountUsername: 'next',
          ),
        ),
      );
      repo.release(fail: true);
      await _waitFor(
        tester,
        () => stores.settingsStore.settings.authToken == 'next-account-token',
      );
      await _waitFor(
        tester,
        () => _ui16SelectEnabled(
          tester,
          const ValueKey('settings-transport-fec'),
        ),
      );
      await tester.pump();
      expect(_ui16NoNotice(tester), isTrue);
      expect(stores.settingsStore.settings.authToken, 'next-account-token');

      await _ui16Select(tester, 'settings-transport-fec', 'Strong');
      await _tapSave(tester);
      await _waitFor(
        tester,
        () =>
            stores.settingsStore.settings.desktopTransportOverrides.fec ==
            FecOverride.strong,
      );
      await _waitFor(
        tester,
        () => _ui16SelectEnabled(
          tester,
          const ValueKey('settings-transport-fec'),
        ),
      );
      await tester.pump();
      expect(stores.settingsStore.settings.authToken, 'next-account-token');
      expect(
        stores.settingsStore.settings.desktopTransportOverrides.fec,
        FecOverride.strong,
      );
      expect(tester.takeException(), isNull);
    },
  );
}
