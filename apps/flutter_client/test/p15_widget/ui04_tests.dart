part of '../p15_widget_test.dart';

void _registerUi04Tests() {
  testWidgets(
    'desktop home keeps network identity and the first two devices stable',
    (tester) async {
      tester.view.physicalSize = const Size(680, 500);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final stores = await _ui03Stores(tester);
      await tester.pumpWidget(
        _DesignSystemHost(dark: false, child: _ui03Page(stores, 'dashboard')),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      final connection = find.byKey(const Key('home-connection-heading'));
      final devices = find.byKey(const Key('home-devices-panel'));
      expect(connection, findsOneWidget);
      expect(devices, findsOneWidget);
      expect(
        tester.getTopLeft(connection).dy,
        lessThan(tester.getTopLeft(devices).dy),
      );
      final rows = find.byWidgetPredicate(
        (widget) =>
            widget.key is ValueKey<String> &&
            (widget.key! as ValueKey<String>).value.startsWith(
              'home-device-row-',
            ),
      );
      expect(rows, findsNWidgets(2));
      final before = rowOrder(tester, rows);
      final beforeConnection = tester.getTopLeft(connection);
      final beforeDevices = tester.getTopLeft(devices);

      // Updating a reading or adding a device does not move the identity,
      // primary action, or the first two device positions.
      final api = stores.statusStore.diagnosticsApi as _FakeDiagnosticsApi;
      final base = (await tester.runAsync(_loadFixtureSnapshot))!;
      final peers = [
        ...(base.raw['peers'] as List<dynamic>),
        {
          ...(base.raw['peers'] as List<dynamic>).first as Map<String, dynamic>,
          'node_id': 'node-extra',
          'device_name': 'extra-device',
          'virtual_ip': '10.20.0.99',
        },
      ];
      final raw = jsonDecode(jsonEncode(base.raw)) as Map<String, dynamic>;
      raw['peers'] = peers;
      (raw['stats'] as Map<String, dynamic>)['total_peers'] = peers.length;
      api.snapshot = DiagnosticsSnapshot.fromJson(raw);
      await tester.runAsync(stores.statusStore.refresh);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.byKey(const Key('home-connection-heading')), findsOneWidget);
      expect(find.byKey(const Key('home-devices-panel')), findsOneWidget);
      expect(tester.getTopLeft(connection), beforeConnection);
      expect(tester.getTopLeft(devices), beforeDevices);
      final rowsAfter = find.byWidgetPredicate(
        (widget) =>
            widget.key is ValueKey<String> &&
            (widget.key! as ValueKey<String>).value.startsWith(
              'home-device-row-',
            ),
      );
      final after = rowOrder(tester, rowsAfter);
      expect(after.take(2), before);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.macOS),
  );

  testWidgets(
    'settings save failure uses one persistent inline notice without a duplicate snackbar',
    (tester) async {
      final repository = _PausedSettingsTokenRepository();
      addTearDown(repository.release);
      final stores = await _pumpSettings(
        tester,
        api: _FakeDiagnosticsApi(health: false),
        tokenRepository: repository,
        physicalSize: const Size(800, 900),
      );
      await _openCategory(tester, 'General');
      await tester.enterText(
        _settingsTextField('Device name'),
        'Unsaved device name',
      );
      await tester.pump();
      repository.pauseNextWrite();
      await _tapSave(tester);
      await _waitFor(tester, () => repository.waiting);
      repository.release(fail: true);
      final strings = AppStrings.fromCode('en');
      await _waitFor(
        tester,
        () => find.text(strings.settingsSaveFailed).evaluate().isNotEmpty,
      );
      await tester.pump();
      expect(find.text(strings.settingsSaveFailed), findsOneWidget);
      final notice = find.byKey(const Key('settings-save-error'));
      expect(notice, findsOneWidget);
      expect(
        tester
            .getSemantics(notice)
            .getSemanticsData()
            .flagsCollection
            .isLiveRegion,
        isTrue,
      );
      expect(find.byType(SnackBar), findsNothing);
      expect(
        stores.settingsStore.settings.deviceName,
        isNot('Unsaved device name'),
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('diagnostics first screen exposes one primary issue action', (
    tester,
  ) async {
    final stores = await _ui03Stores(tester, health: false);
    await tester.pumpWidget(
      _DesignSystemHost(dark: false, child: _ui03Page(stores, 'diagnostics')),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    final primary = find.byKey(const Key('diagnostics-primary-actions'));
    expect(primary, findsOneWidget);
    final primaryButtons = find.descendant(
      of: primary,
      matching: find.byWidgetPredicate(
        (widget) =>
            widget is FilledButton ||
            widget is OutlinedButton ||
            widget is TextButton,
      ),
    );
    expect(primaryButtons, findsAtLeastNWidgets(1));
    // The advanced technical surface stays collapsed until requested.
    expect(find.byKey(const Key('diagnostics-advanced')), findsOneWidget);
    expect(find.text('Check routes'), findsNothing);
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));
}

List<String> rowOrder(WidgetTester tester, Finder rows) => [
  for (final element in rows.evaluate())
    ((element.widget.key! as ValueKey<String>).value),
];
