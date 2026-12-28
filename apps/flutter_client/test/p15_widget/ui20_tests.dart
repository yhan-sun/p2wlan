part of '../p15_widget_test.dart';

class _Ui20ShellSettingsStore extends SettingsStore {
  _Ui20ShellSettingsStore({super.settingsFile, super.tokenRepository});
  int activeListeners = 0;
  Completer<void>? pendingTheme;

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

  @override
  Future<void> updateThemeMode(String themeMode) {
    final pending = Completer<void>();
    pendingTheme = pending;
    return pending.future;
  }
}

class _Ui20PendingSpeedApi extends _FakeDiagnosticsApi {
  _Ui20PendingSpeedApi({required DiagnosticsSnapshot snapshot})
    : super(health: true, snapshot: snapshot);
  final pending = <Completer<SpeedTestResult>>[];
  int runCalls = 0;
  int cancelCalls = 0;

  @override
  Future<SpeedTestResult> runSpeedTest(
    String diagnosticsUrl, {
    required String peerVirtualIp,
    Duration duration = const Duration(seconds: 10),
  }) {
    runCalls += 1;
    final request = Completer<SpeedTestResult>();
    pending.add(request);
    return request.future;
  }

  @override
  void cancelSpeedTest() {
    cancelCalls += 1;
  }
}

double _ui20Contrast(Color a, Color b) {
  final first = a.computeLuminance();
  final second = b.computeLuminance();
  final high = first > second ? first : second;
  final low = first > second ? second : first;
  return (high + 0.05) / (low + 0.05);
}

Color _ui20EffectiveBackground(BuildContext context, Color? raw) {
  final surface = Theme.of(context).colorScheme.surface;
  if (raw == null) return surface;
  return raw.a < 1.0 ? Color.alphaBlend(raw, surface) : raw;
}

void _expectUi20StartDisabled(
  WidgetTester tester,
  Finder start, {
  String? reason,
}) {
  final button = tester.widget<FilledButton>(start);
  expect(button.onPressed, isNull, reason: reason ?? 'start stays disabled');
  final scheme = Theme.of(tester.element(start)).colorScheme;
  final material = tester.widget<Material>(
    find.descendant(of: start, matching: find.byType(Material)).first,
  );
  expect(material.color, isNotNull, reason: 'disabled surface resolves');
  final background = _ui20EffectiveBackground(
    tester.element(start),
    material.color,
  );
  final rich = find.descendant(of: start, matching: find.byType(RichText));
  expect(rich, findsWidgets);
  for (final element in rich.evaluate()) {
    final text = element.widget as RichText;
    final color = text.text.style?.color;
    expect(color, isNotNull, reason: 'disabled label/icon color resolves');
    expect(
      color,
      scheme.onSurfaceVariant,
      reason: 'disabled label/icon reuses semantic foreground',
    );
    expect(
      _ui20Contrast(color!, background),
      greaterThanOrEqualTo(4.5),
      reason:
          'disabled label/icon contrast for "${text.text.toPlainText()}" '
          'on $background was ${_ui20Contrast(color, background)}',
    );
  }
  final handle = tester.ensureSemantics();
  try {
    final data = tester.getSemantics(start).getSemanticsData();
    expect(data.flagsCollection.isButton, isTrue);
    expect(
      data.flagsCollection.isEnabled,
      Tristate.isFalse,
      reason: 'disabled action keeps its accessibility enabled state',
    );
    expect(
      data.hasAction(SemanticsAction.tap),
      isFalse,
      reason: 'disabled action exposes no tap action to screen readers',
    );
  } finally {
    handle.dispose();
  }
}

void _expectUi20StartEnabled(
  WidgetTester tester,
  Finder start, {
  String? reason,
}) {
  final button = tester.widget<FilledButton>(start);
  expect(button.onPressed, isNotNull, reason: reason ?? 'retry stays enabled');
  final material = tester.widget<Material>(
    find.descendant(of: start, matching: find.byType(Material)).first,
  );
  expect(material.color, isNotNull);
  final background = _ui20EffectiveBackground(
    tester.element(start),
    material.color,
  );
  for (final element
      in find
          .descendant(of: start, matching: find.byType(RichText))
          .evaluate()) {
    final text = element.widget as RichText;
    final color = text.text.style?.color;
    expect(color, isNotNull);
    expect(
      _ui20Contrast(color!, background),
      greaterThanOrEqualTo(4.5),
      reason:
          'enabled label/icon contrast for "${text.text.toPlainText()}" '
          'was ${_ui20Contrast(color, background)}',
    );
  }
  final handle = tester.ensureSemantics();
  try {
    final data = tester.getSemantics(start).getSemanticsData();
    expect(data.flagsCollection.isButton, isTrue);
    expect(data.flagsCollection.isEnabled, Tristate.isTrue);
    expect(data.hasAction(SemanticsAction.tap), isTrue);
  } finally {
    handle.dispose();
  }
}

void _registerUi20Tests() {
  testWidgets(
    'UI20: shell account switch drops old settings receipt/notice and recycles listeners',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 1000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final stores = await _ui18Stores(
        tester,
        api: _FakeDiagnosticsApi(health: false),
        authToken: 'old-secret',
        settingsFactory: (file, repo) =>
            _Ui20ShellSettingsStore(settingsFile: file, tokenRepository: repo),
        statusFactory: (settings, diagnosticsApi, daemonController) =>
            _Ui18ObservedStatusStore(
              settingsStore: settings,
              diagnosticsApi: diagnosticsApi,
              daemonController: daemonController,
              autoRefreshInterval: const Duration(minutes: 5),
              enableFreshnessTimer: false,
            ),
      );
      addTearDown(stores.dispose);
      final settings = stores.settingsStore as _Ui20ShellSettingsStore;
      final status = stores.statusStore as _Ui18ObservedStatusStore;
      final settingsBaseline = settings.activeListeners;
      final statusBaseline = status.activeListeners;
      await tester.pumpWidget(
        _TestApp(
          child: Theme(
            data: AppTheme.lightTheme.copyWith(platform: TargetPlatform.macOS),
            child: P2WlanShell(
              settingsStore: settings,
              statusStore: status,
              capabilities: PlatformCapabilities.fromPlatform('macos'),
              onLogout: () {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Settings').last);
      await tester.pumpAndSettle();
      await _openCategory(tester, 'General');
      await tester.enterText(
        _settingsTextField('Device name'),
        'ui20-old-draft-sentinel',
      );
      await tester.pump();
      await _openCategory(tester, 'Appearance');
      await tester.tap(find.text('Dark').hitTestable().last);
      await tester.pump();
      expect(settings.pendingTheme, isNotNull);
      final rail = find.byKey(const Key('settings-category-rail'));
      expect(rail, findsOneWidget);
      showAppNotice(
        tester.element(rail),
        content: const Text('ui20-old-notice-sentinel'),
      );
      await tester.pump();
      expect(find.text('ui20-old-notice-sentinel'), findsOneWidget);
      final settingsWithPage = settings.activeListeners;
      final statusWithPage = status.activeListeners;
      expect(settingsWithPage, greaterThan(settingsBaseline));

      final oldPending = settings.pendingTheme!;
      int? stableSettingsListeners;
      for (var i = 0; i < 5; i += 1) {
        await tester.runAsync(
          () => settings.updateSettings(
            settings.settings.copyWith(
              controlServer: 'https://new$i.example.com',
              authToken: 'new-secret-$i',
              deviceName: 'new-device-$i',
              accountEmail: 'new$i@example.com',
              accountUsername: 'new$i',
            ),
          ),
        );
        await tester.pumpAndSettle();
        if (i == 0) {
          expect(find.text('ui20-old-notice-sentinel'), findsNothing);
          expect(find.text('ui20-old-draft-sentinel'), findsNothing);
          if (!oldPending.isCompleted) {
            oldPending.completeError(StateError('ui20-old-save-failed'));
          }
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 200));
          expect(
            find.text(AppStrings.fromCode('en').failedToSaveLocalSettings),
            findsNothing,
          );
          expect(find.textContaining('ui20-old-'), findsNothing);
        }
        stableSettingsListeners ??= settings.activeListeners;
        expect(
          settings.activeListeners,
          stableSettingsListeners,
          reason: 'settings listeners must stay stable after switch $i',
        );
        expect(
          status.activeListeners,
          statusWithPage,
          reason: 'status listeners must stay stable after switch $i',
        );
      }
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
      expect(settings.activeListeners, settingsBaseline);
      expect(status.activeListeners, statusBaseline);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'UI20: same-revision path transitions drive speedtest cancel, retry and page disposal',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final base = (await tester.runAsync(_loadFixtureSnapshot))!;
      final initial = _ui15Snapshot(base, (raw) {
        raw['peers'] = [_ui15DirectPeer()];
      }, uptimeMs: 10000);
      final api = _Ui20PendingSpeedApi(snapshot: initial);
      final stores = await _ui18Stores(
        tester,
        api: api,
        authToken: 'existing-secret',
        statusFactory: (settings, diagnosticsApi, daemonController) =>
            _Ui18ObservedStatusStore(
              settingsStore: settings,
              diagnosticsApi: diagnosticsApi,
              daemonController: daemonController,
              autoRefreshInterval: const Duration(minutes: 5),
              enableFreshnessTimer: false,
            ),
      );
      addTearDown(stores.dispose);
      final status = stores.statusStore as _Ui18ObservedStatusStore;
      final baselineStatusListeners = status.activeListeners;
      await tester.runAsync(() => status.refresh());
      await tester.pumpWidget(
        _TestApp(
          child: NodesPage(
            settingsStore: stores.settingsStore,
            statusStore: status,
          ),
        ),
      );
      await tester.pumpAndSettle();
      await _ui20OpenPeerRow(tester, 'ui15-peer');
      final action = find.byKey(const Key('node-detail-speedtest-ui15-peer'));
      await tester.ensureVisible(action);
      await tester.pumpAndSettle();
      final statusBeforeDialog = status.activeListeners;
      await tester.tap(action);
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('node-speedtest-dialog')), findsOneWidget);
      expect(status.activeListeners, statusBeforeDialog + 1);
      await tester.tap(find.byKey(const Key('node-speedtest-start')));
      await tester.pump();
      expect(api.pending.length, 1);
      expect(status.speedTestRunning, isTrue);

      // Same revision: direct -> relay; in-flight test is cancelled and dropped.
      api.snapshot = _ui15Snapshot(base, (raw) {
        raw['peers'] = [_ui15RelayPeer()];
      }, uptimeMs: 11000);
      await tester.runAsync(() => status.refresh(silent: true));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(status.speedTestRunning, isFalse);
      expect(api.cancelCalls, greaterThanOrEqualTo(1));
      expect(find.byKey(const Key('node-speedtest-dialog')), findsOneWidget);
      final startButton = find.byKey(const Key('node-speedtest-start'));
      expect(tester.widget<FilledButton>(startButton).onPressed, isNull);
      api.pending[0].complete(
        SpeedTestResult(
          peerVirtualIp: '10.20.0.11',
          durationMs: 1000,
          downloadMbps: 11,
          uploadMbps: 5,
          downloadBytes: 1000,
          uploadBytes: 500,
        ),
      );
      await tester.pump();
      expect(status.speedTestResultFor(status.snapshot!.peers.single), isNull);

      // Same revision: relay -> unavailable; still no stale speedtest or crash.
      api.snapshot = _ui15Snapshot(base, (raw) {
        raw['peers'] = [
          {
            ..._ui15DirectPeer(),
            'online': false,
            'state': 'unknown',
            'active_path': null,
            'active_path_type': null,
          },
        ];
      }, uptimeMs: 12000);
      await tester.runAsync(() => status.refresh(silent: true));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(status.speedTestRunning, isFalse);
      expect(find.byKey(const Key('node-speedtest-dialog')), findsOneWidget);
      expect(tester.widget<FilledButton>(startButton).onPressed, isNull);

      // Same revision recovery: unavailable -> direct; retry starts a new run.
      api.snapshot = _ui15Snapshot(base, (raw) {
        raw['peers'] = [_ui15DirectPeer(latency: 15)];
      }, uptimeMs: 13000);
      await tester.runAsync(() => status.refresh(silent: true));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(tester.widget<FilledButton>(startButton).onPressed, isNotNull);
      await tester.tap(startButton);
      await tester.pump();
      expect(api.runningCalls(), 2);
      expect(status.speedTestRunning, isTrue);
      api.pending[1].complete(
        SpeedTestResult(
          peerVirtualIp: '10.20.0.11',
          durationMs: 1000,
          downloadMbps: 42,
          uploadMbps: 21,
          downloadBytes: 2000,
          uploadBytes: 1000,
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(status.speedTestRunning, isFalse);
      final recoveredResult = status.speedTestResultFor(
        status.snapshot!.peers.single,
      );
      expect(recoveredResult?.downloadMbps, 42);
      expect(tester.widget<FilledButton>(startButton).onPressed, isNotNull);

      // Start another run and destroy the route/page while it is pending.
      await tester.tap(startButton);
      await tester.pump();
      expect(api.runningCalls(), 3);
      final lastPending = api.pending[2];
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(api.cancelCalls, greaterThanOrEqualTo(2));
      lastPending.complete(
        SpeedTestResult(
          peerVirtualIp: '10.20.0.11',
          durationMs: 1000,
          downloadMbps: 99,
          uploadMbps: 99,
          downloadBytes: 3000,
          uploadBytes: 3000,
        ),
      );
      await tester.pump();
      expect(status.activeListeners, baselineStatusListeners);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'UI20 visual: settings transport 200 percent narrow/min-window zh/en light/dark + Escape',
    (tester) async {
      final stores = await _ui18Stores(
        tester,
        api: _FakeDiagnosticsApi(health: false),
        authToken: 'existing-secret',
      );
      addTearDown(stores.dispose);
      final settings = stores.settingsStore;
      Future<void> setLanguage(AppLanguage language) => tester.runAsync(
        () => settings.updateSettings(
          settings.settings.copyWith(languageCode: language.code),
        ),
      );

      await setLanguage(AppLanguage.simplifiedChinese);
      await _ui20PumpVisual(
        tester,
        child: SettingsPage(
          settingsStore: settings,
          statusStore: stores.statusStore,
          capabilities: PlatformCapabilities.fromPlatform('macos'),
        ),
        size: const Size(390, 844),
        dark: false,
        language: AppLanguage.simplifiedChinese,
        scale: 2,
      );
      final zh = AppStrings(AppLanguage.simplifiedChinese);
      await _openCategory(tester, zh.settingsSectionAdvancedNetwork);
      final fec = find.byKey(const ValueKey('settings-transport-fec'));
      await tester.ensureVisible(find.text(zh.transportOverridesTitle));
      await tester.pumpAndSettle();
      expect(fec, findsOneWidget);
      await saveUi06bScreenshot(
        tester,
        'ui20-settings-transport-narrow-200-zh-light',
      );
      expect(tester.takeException(), isNull);
      await tester.tap(fec);
      await tester.pumpAndSettle();
      expect(find.text(zh.transportFecStrong), findsWidgets);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.text(zh.transportFecStrong), findsNothing);
      expect(tester.takeException(), isNull);

      await setLanguage(AppLanguage.english);
      await _ui20PumpVisual(
        tester,
        child: SettingsPage(
          settingsStore: settings,
          statusStore: stores.statusStore,
          capabilities: PlatformCapabilities.fromPlatform('macos'),
        ),
        size: const Size(390, 844),
        dark: true,
        language: AppLanguage.english,
        scale: 2,
      );
      const en = AppStrings(AppLanguage.english);
      await _openCategory(tester, 'Advanced Network');
      await tester.ensureVisible(find.text(en.transportOverridesTitle));
      await tester.pumpAndSettle();
      expect(fec, findsOneWidget);
      await saveUi06bScreenshot(
        tester,
        'ui20-settings-transport-narrow-200-en-dark',
      );
      final narrowSelected = find.descendant(
        of: fec,
        matching: find.text('Use profile configuration'),
      );
      expect(
        tester.renderObject<RenderParagraph>(narrowSelected).didExceedMaxLines,
        isFalse,
        reason: '200% narrow must show the full selected override value',
      );
      expect(tester.takeException(), isNull);

      await _ui20PumpVisual(
        tester,
        child: SettingsPage(
          settingsStore: settings,
          statusStore: stores.statusStore,
          capabilities: PlatformCapabilities.fromPlatform('macos'),
        ),
        size: const Size(800, 600),
        dark: true,
        language: AppLanguage.english,
        scale: 2,
      );
      await _openCategory(tester, 'Advanced Network');
      await tester.ensureVisible(find.text(en.transportOverridesTitle));
      await tester.pumpAndSettle();
      expect(fec, findsOneWidget);
      await saveUi06bScreenshot(
        tester,
        'ui20-settings-transport-minwindow-200-en-dark',
      );
      final wideSelected = find.descendant(
        of: fec,
        matching: find.text('Use profile configuration'),
      );
      expect(
        tester.renderObject<RenderParagraph>(wideSelected).didExceedMaxLines,
        isFalse,
        reason: 'min-window 200% must not truncate the selected value',
      );
      expect(en.transportOverridesTitle, isNotEmpty);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'UI20 visual: speed test narrow 200 percent running/error, double tap, Escape cancel',
    (tester) async {
      final base = (await tester.runAsync(_loadFixtureSnapshot))!;
      final snapshot = _ui15Snapshot(base, (raw) {
        raw['peers'] = [_ui15DirectPeer()];
      }, uptimeMs: 10000);
      final pending = _Ui20PendingSpeedApi(snapshot: snapshot);
      final stores = (await tester.runAsync(
        () => _makeStores(api: pending, authToken: 'existing-secret'),
      ))!;
      addTearDown(stores.dispose);
      await tester.runAsync(
        () => stores.settingsStore.updateSettings(
          stores.settingsStore.settings.copyWith(
            languageCode: AppLanguage.simplifiedChinese.code,
          ),
        ),
      );
      await tester.runAsync(() => stores.statusStore.refresh());
      await _ui20PumpVisual(
        tester,
        child: NodesPage(
          settingsStore: stores.settingsStore,
          statusStore: stores.statusStore,
        ),
        size: const Size(390, 844),
        dark: false,
        language: AppLanguage.simplifiedChinese,
        scale: 2,
      );
      await tester.tap(find.byKey(const Key('node-row-ui15-peer')));
      await tester.pumpAndSettle();
      final action = find.byKey(const Key('node-detail-speedtest-ui15-peer'));
      await tester.ensureVisible(action);
      await tester.pumpAndSettle();
      await tester.tap(action);
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('node-speedtest-dialog')), findsOneWidget);
      final start = find.byKey(const Key('node-speedtest-start'));
      await tester.ensureVisible(start);
      await tester.pumpAndSettle();
      await tester.tap(start);
      await tester.pump();
      expect(pending.pending.length, 1);
      await tester.tap(start, warnIfMissed: false);
      await tester.pump();
      expect(
        pending.pending.length,
        1,
        reason: 'repeated tap while pending must not start a second run',
      );
      await tester.ensureVisible(start);
      await tester.pump();
      expect(stores.statusStore.speedTestRunning, isTrue);
      _expectUi20StartDisabled(
        tester,
        start,
        reason: '200% zh-light running start must stay disabled and readable',
      );
      await saveUi06bScreenshot(
        tester,
        'ui20-speedtest-narrow-200-zh-light-running',
      );
      expect(tester.takeException(), isNull);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('node-speedtest-dialog')), findsNothing);
      expect(pending.cancelCalls, greaterThanOrEqualTo(1));
      pending.pending.first.complete(
        SpeedTestResult(
          peerVirtualIp: '10.20.0.11',
          durationMs: 1000,
          downloadMbps: 10,
          uploadMbps: 5,
          downloadBytes: 1000,
          uploadBytes: 500,
        ),
      );
      await tester.pump();
      expect(tester.takeException(), isNull);

      final failing = _FakeDiagnosticsApi(
        health: true,
        snapshot: snapshot,
        speedTestError: const DiagnosticsApiException(
          'ui20 synthetic weak link',
        ),
      );
      final errorStores = (await tester.runAsync(
        () => _makeStores(api: failing, authToken: 'existing-secret'),
      ))!;
      addTearDown(errorStores.dispose);
      await tester.runAsync(() => errorStores.statusStore.refresh());
      await _ui20PumpVisual(
        tester,
        child: NodesPage(
          settingsStore: errorStores.settingsStore,
          statusStore: errorStores.statusStore,
        ),
        size: const Size(390, 844),
        dark: true,
        language: AppLanguage.english,
        scale: 2,
      );
      await _ui20OpenPeerRow(tester, 'ui15-peer');
      final errorAction = find.byKey(
        const Key('node-detail-speedtest-ui15-peer'),
      );
      await tester.ensureVisible(errorAction);
      await tester.pumpAndSettle();
      await tester.tap(errorAction);
      await tester.pumpAndSettle();
      final errorStart = find.byKey(const Key('node-speedtest-start'));
      await tester.ensureVisible(errorStart);
      await tester.pumpAndSettle();
      await tester.tap(errorStart);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pumpAndSettle();
      expect(find.textContaining('Speed test failed'), findsOneWidget);
      expect(find.text('Run again'), findsOneWidget);
      _expectUi20StartEnabled(
        tester,
        errorStart,
        reason: 'error retry action stays enabled and readable',
      );
      await tester.ensureVisible(find.textContaining('Speed test failed'));
      await tester.pumpAndSettle();
      await saveUi06bScreenshot(
        tester,
        'ui20-speedtest-narrow-200-en-dark-error',
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'UI20 visual: speed test disabled start contrast at 390 200 percent zh/en light/dark',
    (tester) async {
      final base = (await tester.runAsync(_loadFixtureSnapshot))!;
      final snapshot = _ui15Snapshot(base, (raw) {
        raw['peers'] = [_ui15DirectPeer()];
      }, uptimeMs: 10000);
      for (final (code, dark, language) in [
        ('zh-light', false, AppLanguage.simplifiedChinese),
        ('zh-dark', true, AppLanguage.simplifiedChinese),
        ('en-light', false, AppLanguage.english),
        ('en-dark', true, AppLanguage.english),
      ]) {
        final pending = _Ui20PendingSpeedApi(snapshot: snapshot);
        final stores = (await tester.runAsync(
          () => _makeStores(api: pending, authToken: 'existing-secret'),
        ))!;
        addTearDown(stores.dispose);
        await tester.runAsync(
          () => stores.settingsStore.updateSettings(
            stores.settingsStore.settings.copyWith(languageCode: language.code),
          ),
        );
        await tester.runAsync(() => stores.statusStore.refresh());
        await _ui20PumpVisual(
          tester,
          child: NodesPage(
            settingsStore: stores.settingsStore,
            statusStore: stores.statusStore,
          ),
          size: const Size(390, 844),
          dark: dark,
          language: language,
          scale: 2,
        );
        await _ui20OpenPeerRow(tester, 'ui15-peer');
        final action = find.byKey(const Key('node-detail-speedtest-ui15-peer'));
        await tester.ensureVisible(action);
        await tester.pumpAndSettle();
        await tester.tap(action);
        await tester.pumpAndSettle();
        final start = find.byKey(const Key('node-speedtest-start'));
        await tester.ensureVisible(start);
        await tester.pumpAndSettle();
        await tester.tap(start);
        await tester.pump();
        expect(pending.pending.length, 1);
        await tester.tap(start, warnIfMissed: false);
        await tester.pump();
        expect(
          pending.pending.length,
          1,
          reason: '$code repeated tap must not start a second run',
        );
        await tester.ensureVisible(start);
        await tester.pump();
        _expectUi20StartDisabled(tester, start, reason: '$code running');
        await saveUi06bScreenshot(
          tester,
          'ui20-speedtest-narrow-200-$code-running',
        );
        expect(tester.takeException(), isNull);
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
        expect(pending.cancelCalls, greaterThanOrEqualTo(1));
        pending.pending.first.complete(
          SpeedTestResult(
            peerVirtualIp: '10.20.0.11',
            durationMs: 1000,
            downloadMbps: 10,
            uploadMbps: 5,
            downloadBytes: 1000,
            uploadBytes: 500,
          ),
        );
        await tester.pump();
        expect(tester.takeException(), isNull);
      }
    },
  );

  testWidgets(
    'UI20 visual: desktop speed test disabled running and error retry contrast',
    (tester) async {
      final base = (await tester.runAsync(_loadFixtureSnapshot))!;
      final snapshot = _ui15Snapshot(base, (raw) {
        raw['peers'] = [_ui15DirectPeer()];
      }, uptimeMs: 10000);
      for (final (code, dark, language) in [
        ('zh-light', false, AppLanguage.simplifiedChinese),
        ('en-dark', true, AppLanguage.english),
      ]) {
        final strings = AppStrings(language);
        final pending = _Ui20PendingSpeedApi(snapshot: snapshot);
        final stores = (await tester.runAsync(
          () => _makeStores(api: pending, authToken: 'existing-secret'),
        ))!;
        addTearDown(stores.dispose);
        await tester.runAsync(
          () => stores.settingsStore.updateSettings(
            stores.settingsStore.settings.copyWith(languageCode: language.code),
          ),
        );
        await tester.runAsync(() => stores.statusStore.refresh());
        await _ui20PumpVisual(
          tester,
          child: NodesPage(
            settingsStore: stores.settingsStore,
            statusStore: stores.statusStore,
          ),
          size: const Size(1000, 800),
          dark: dark,
          language: language,
          scale: 1,
        );
        await _ui20OpenPeerRow(tester, 'ui15-peer');
        final action = find.byKey(const Key('node-detail-speedtest-ui15-peer'));
        await tester.ensureVisible(action);
        await tester.pumpAndSettle();
        await tester.tap(action);
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('node-speedtest-footer')),
          findsOneWidget,
          reason: '$code desktop dialog uses the desktop footer/start layout',
        );
        final start = find.byKey(const Key('node-speedtest-start'));
        await tester.ensureVisible(start);
        await tester.pumpAndSettle();
        await tester.tap(start);
        await tester.pump();
        expect(pending.pending.length, 1);
        _expectUi20StartDisabled(
          tester,
          start,
          reason: '$code desktop running',
        );
        await saveUi06bScreenshot(
          tester,
          'ui29d-speedtest-desktop-$code-running',
        );
        expect(tester.takeException(), isNull);
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
        pending.pending.first.complete(
          SpeedTestResult(
            peerVirtualIp: '10.20.0.11',
            durationMs: 1000,
            downloadMbps: 10,
            uploadMbps: 5,
            downloadBytes: 1000,
            uploadBytes: 500,
          ),
        );
        await tester.pump();

        final failing = _FakeDiagnosticsApi(
          health: true,
          snapshot: snapshot,
          speedTestError: const DiagnosticsApiException(
            'ui29d synthetic weak link',
          ),
        );
        final errorStores = (await tester.runAsync(
          () => _makeStores(api: failing, authToken: 'existing-secret'),
        ))!;
        addTearDown(errorStores.dispose);
        await tester.runAsync(
          () => errorStores.settingsStore.updateSettings(
            errorStores.settingsStore.settings.copyWith(
              languageCode: language.code,
            ),
          ),
        );
        await tester.runAsync(() => errorStores.statusStore.refresh());
        await _ui20PumpVisual(
          tester,
          child: NodesPage(
            settingsStore: errorStores.settingsStore,
            statusStore: errorStores.statusStore,
          ),
          size: const Size(1000, 800),
          dark: dark,
          language: language,
          scale: 1,
        );
        await _ui20OpenPeerRow(tester, 'ui15-peer');
        final errorAction = find.byKey(
          const Key('node-detail-speedtest-ui15-peer'),
        );
        await tester.ensureVisible(errorAction);
        await tester.pumpAndSettle();
        await tester.tap(errorAction);
        await tester.pumpAndSettle();
        final errorStart = find.byKey(const Key('node-speedtest-start'));
        await tester.ensureVisible(errorStart);
        await tester.pumpAndSettle();
        await tester.tap(errorStart);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        await tester.pumpAndSettle();
        expect(
          find.text(strings.retrySpeedTest),
          findsWidgets,
          reason: '$code desktop error exposes retry',
        );
        _expectUi20StartEnabled(
          tester,
          errorStart,
          reason: '$code desktop error retry stays enabled and readable',
        );
        await tester.ensureVisible(errorStart);
        await tester.pumpAndSettle();
        await saveUi06bScreenshot(
          tester,
          'ui29d-speedtest-desktop-$code-error',
        );
        expect(tester.takeException(), isNull);
      }
    },
  );

  testWidgets(
    'UI20 visual: subnet and diagnostics 200 percent narrow zh-light/en-dark',
    (tester) async {
      DiagnosticsSnapshot subnetSnapshot() => DiagnosticsSnapshot.fromJson({
        'network_id': 'default',
        'node_id': 'local',
        'virtual_ip': '10.20.0.1',
        'peer_snapshot_stale': false,
        'health': {
          'status': 'healthy',
          'control_connected': true,
          'device_lease_healthy': true,
        },
        'subnet_routing': {
          'state': 'active',
          'role': 'client',
          'prefix': '192.168.50.0/24',
          'gateway_device_id': 'gw',
          'remaining_seconds': 20,
        },
        'peers': [
          {
            'node_id': 'gw',
            'device_name': 'Home router',
            'online': true,
            'virtual_ip': '10.20.0.2',
          },
        ],
      });
      for (final dark in [false, true]) {
        final language = dark
            ? AppLanguage.english
            : AppLanguage.simplifiedChinese;
        final stores = (await tester.runAsync(
          () => _makeStores(
            api: _FakeDiagnosticsApi(health: true, snapshot: subnetSnapshot()),
            authToken: 'existing-secret',
          ),
        ))!;
        addTearDown(stores.dispose);
        await tester.runAsync(
          () => stores.settingsStore.updateSettings(
            stores.settingsStore.settings.copyWith(languageCode: language.code),
          ),
        );
        await tester.runAsync(() => stores.statusStore.refresh());
        await _ui20PumpVisual(
          tester,
          child: DiagnosticsPage(
            settingsStore: stores.settingsStore,
            statusStore: stores.statusStore,
            capabilities: PlatformCapabilities.fromPlatform('macos'),
            permissionCheck: _noopPermissionCheck,
            logPreviewLoader: _noopLogPreviewLoader,
          ),
          size: const Size(390, 844),
          dark: dark,
          language: language,
          scale: 2,
        );
        final advanced = find.byKey(const Key('diagnostics-advanced'));
        await tester.ensureVisible(advanced);
        await tester.pumpAndSettle();
        await tester.tap(advanced);
        await tester.pumpAndSettle();
        final subnet = find.byKey(const Key('diagnostics-subnet-routing'));
        await tester.ensureVisible(subnet);
        await tester.pumpAndSettle();
        expect(subnet, findsOneWidget);
        await saveUi06bScreenshot(
          tester,
          dark
              ? 'ui20-subnet-diagnostics-narrow-200-en-dark'
              : 'ui20-subnet-diagnostics-narrow-200-zh-light',
        );
        expect(tester.takeException(), isNull);
      }
    },
  );
}

extension on _Ui20PendingSpeedApi {
  int runningCalls() => runCalls;
}

Future<void> _ui20OpenPeerRow(WidgetTester tester, String nodeId) async {
  final row = find.byKey(Key('node-row-$nodeId'));
  if (row.evaluate().isEmpty) {
    await tester.scrollUntilVisible(
      row,
      240,
      scrollable: find.byType(Scrollable).first,
    );
  }
  await tester.ensureVisible(row);
  await tester.pumpAndSettle();
  await tester.tap(row);
  await tester.pumpAndSettle();
}

Future<void> _ui20PumpVisual(
  WidgetTester tester, {
  required Widget child,
  required Size size,
  required bool dark,
  required AppLanguage language,
  double scale = 1,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final theme = (dark ? AppTheme.darkTheme : AppTheme.lightTheme).copyWith(
    platform: TargetPlatform.macOS,
  );
  await tester.pumpWidget(
    MaterialApp(
      key: UniqueKey(),
      debugShowCheckedModeBanner: false,
      theme: theme,
      builder: (context, navigatorChild) => AppStringsScope(
        strings: AppStrings(language),
        child: MediaQuery(
          data: MediaQueryData(
            size: size,
            textScaler: TextScaler.linear(scale),
          ),
          child: navigatorChild ?? const SizedBox.shrink(),
        ),
      ),
      home: Scaffold(
        body: KeyedSubtree(key: UniqueKey(), child: child),
      ),
    ),
  );
  await tester.pumpAndSettle();
}
