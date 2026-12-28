part of '../p15_widget_test.dart';

void _registerUi21Tests() {
  testWidgets(
    'UI21: AppSelect threshold boundary and enlarged-text popup options stay usable',
    (tester) async {
      final stores = await _ui18Stores(
        tester,
        api: _FakeDiagnosticsApi(health: false),
        authToken: 'existing-secret',
      );
      addTearDown(stores.dispose);
      final settings = stores.settingsStore;
      Future<void> pumpAt(double scale) async {
        await _ui20PumpVisual(
          tester,
          child: SettingsPage(
            settingsStore: settings,
            statusStore: stores.statusStore,
            capabilities: PlatformCapabilities.fromPlatform('macos'),
          ),
          size: const Size(390, 844),
          dark: false,
          language: AppLanguage.english,
          scale: scale,
        );
        await _openCategory(tester, 'Advanced Network');
        await tester.ensureVisible(
          find.byKey(const ValueKey('settings-transport-fec')),
        );
        await tester.pumpAndSettle();
      }

      await pumpAt(1.38);
      final fec = find.byKey(const ValueKey('settings-transport-fec'));
      final selected = find.descendant(
        of: fec,
        matching: find.text('Use profile configuration'),
      );
      expect(
        tester.renderObject<RenderParagraph>(selected).maxLines,
        1,
        reason: 'below threshold keeps the previous single-line control',
      );

      await pumpAt(1.39);
      expect(
        tester.renderObject<RenderParagraph>(selected).maxLines,
        3,
        reason: 'above threshold allows multi-line selected values',
      );
      expect(tester.getSize(fec).width, greaterThan(250));

      await pumpAt(2.0);
      await tester.tap(fec);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      final menuOptions = find.byWidgetPredicate(
        (widget) =>
            widget.key is ValueKey &&
            widget.key.toString().contains('app-select-option'),
      );
      expect(menuOptions, findsAtLeastNWidgets(1));
      final firstOption = menuOptions.first;
      final firstLabel = find.descendant(
        of: firstOption,
        matching: find.text('Use profile configuration'),
      );
      expect(firstLabel, findsOneWidget);
      final optionRect = tester.getRect(firstOption);
      final labelRect = tester.getRect(firstLabel);
      expect(
        labelRect.bottom,
        lessThanOrEqualTo(optionRect.bottom + 0.5),
        reason:
            'enlarged popup label must not be clipped by a fixed item height',
      );
      expect(labelRect.top, greaterThanOrEqualTo(optionRect.top - 0.5));
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(menuOptions, findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'UI21: AppSelect keyboard open, Escape, and focus restoration on trigger',
    (tester) async {
      final stores = await _ui18Stores(
        tester,
        api: _FakeDiagnosticsApi(health: false),
        authToken: 'existing-secret',
      );
      addTearDown(stores.dispose);
      await _ui20PumpVisual(
        tester,
        child: SettingsPage(
          settingsStore: stores.settingsStore,
          statusStore: stores.statusStore,
          capabilities: PlatformCapabilities.fromPlatform('macos'),
        ),
        size: const Size(1000, 800),
        dark: false,
        language: AppLanguage.english,
        scale: 1,
      );
      await _openCategory(tester, 'Advanced Network');
      final fec = find.byKey(const ValueKey('settings-transport-fec'));
      await tester.ensureVisible(fec);
      await tester.pumpAndSettle();
      var reached = false;
      for (var i = 0; i < 80 && !reached; i++) {
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pump();
        reached = _ui21FocusWithin(tester, fec);
      }
      expect(reached, isTrue, reason: 'Tab must reach transport FEC select');
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      final menuOptions = find.byWidgetPredicate(
        (widget) =>
            widget.key is ValueKey &&
            widget.key.toString().contains('app-select-option'),
      );
      expect(menuOptions, findsAtLeastNWidgets(1));
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(menuOptions, findsNothing);
      expect(
        _ui21FocusWithin(tester, fec),
        isTrue,
        reason: 'Escape must restore focus to the select trigger',
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'UI21: speedtest dialog semantics, Tab loop, keyboard single submit, Escape focus restore',
    (tester) async {
      final base = (await tester.runAsync(_loadFixtureSnapshot))!;
      final initial = _ui15Snapshot(base, (raw) {
        raw['peers'] = [_ui15DirectPeer()];
      }, uptimeMs: 10000);
      final api = _Ui20PendingSpeedApi(snapshot: initial);
      final stores = (await tester.runAsync(
        () => _makeStores(api: api, authToken: 'existing-secret'),
      ))!;
      addTearDown(stores.dispose);
      await tester.runAsync(() => stores.statusStore.refresh());
      final semantics = tester.ensureSemantics();
      await _ui20PumpVisual(
        tester,
        child: NodesPage(
          settingsStore: stores.settingsStore,
          statusStore: stores.statusStore,
        ),
        size: const Size(1440, 900),
        dark: false,
        language: AppLanguage.english,
        scale: 1,
      );
      await _ui20OpenPeerRow(tester, 'ui15-peer');
      final action = find.byKey(const Key('node-detail-speedtest-ui15-peer'));
      await tester.ensureVisible(action);
      await tester.pumpAndSettle();
      var reachedAction = false;
      for (var i = 0; i < 120 && !reachedAction; i++) {
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pump();
        reachedAction = _ui21FocusWithin(tester, action);
      }
      expect(reachedAction, isTrue, reason: 'Tab must reach speedtest action');
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      final dialog = find.byKey(const Key('node-speedtest-dialog'));
      expect(dialog, findsOneWidget);

      final close = find.descendant(
        of: dialog,
        matching: find.byType(IconButton),
      );
      expect(close, findsOneWidget);
      final closeSemantics = tester.getSemantics(close).getSemanticsData();
      expect(closeSemantics.tooltip, 'Close');
      expect(closeSemantics.flagsCollection.isButton, isTrue);
      expect(closeSemantics.hasAction(SemanticsAction.tap), isTrue);

      final start = find.byKey(const Key('node-speedtest-start'));
      final startSemantics = tester.getSemantics(start).getSemanticsData();
      expect(startSemantics.label, contains('Start 10s test'));
      expect(startSemantics.flagsCollection.isButton, isTrue);

      for (var i = 0; i < 12; i++) {
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pump();
        expect(
          _ui21FocusWithin(tester, dialog),
          isTrue,
          reason: 'Tab must stay inside the speedtest dialog (step $i)',
        );
      }
      for (var i = 0; i < 12; i++) {
        await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
        await tester.pump();
        expect(
          _ui21FocusWithin(tester, dialog),
          isTrue,
          reason: 'Shift-Tab must stay inside the speedtest dialog (step $i)',
        );
      }

      var reachedStart = false;
      for (var i = 0; i < 12 && !reachedStart; i++) {
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pump();
        reachedStart = _ui21FocusWithin(tester, start);
      }
      expect(reachedStart, isTrue, reason: 'Tab must reach start button');
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      expect(api.pending.length, 1);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      expect(
        api.pending.length,
        1,
        reason: 'keyboard repeat/submit while pending must not start twice',
      );
      expect(
        FocusScope.of(tester.element(dialog)).hasFocus,
        isTrue,
        reason: 'disabled start must not move focus behind the dialog',
      );
      expect(
        _ui21FocusWithin(tester, action),
        isFalse,
        reason: 'focus must not return to the page behind the modal',
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      await tester.pumpAndSettle();
      expect(dialog, findsNothing);
      expect(
        action,
        findsOneWidget,
        reason: 'Escape must close only the dialog, not the device detail',
      );
      expect(api.cancelCalls, greaterThanOrEqualTo(1));
      expect(
        _ui21FocusWithin(tester, action),
        isTrue,
        reason: 'Escape must restore focus to the speedtest trigger',
      );
      api.pending.first.complete(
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
      semantics.dispose();
    },
  );
  testWidgets(
    'UI21: Escape before running closes only speedtest dialog and restores trigger focus',
    (tester) async {
      final base = (await tester.runAsync(_loadFixtureSnapshot))!;
      final initial = _ui15Snapshot(base, (raw) {
        raw['peers'] = [_ui15DirectPeer()];
      }, uptimeMs: 10000);
      final api = _Ui20PendingSpeedApi(snapshot: initial);
      final stores = (await tester.runAsync(
        () => _makeStores(api: api, authToken: 'existing-secret'),
      ))!;
      addTearDown(stores.dispose);
      await tester.runAsync(() => stores.statusStore.refresh());
      await _ui20PumpVisual(
        tester,
        child: NodesPage(
          settingsStore: stores.settingsStore,
          statusStore: stores.statusStore,
        ),
        size: const Size(1440, 900),
        dark: false,
        language: AppLanguage.english,
        scale: 1,
      );
      await _ui20OpenPeerRow(tester, 'ui15-peer');
      final action = find.byKey(const Key('node-detail-speedtest-ui15-peer'));
      await tester.ensureVisible(action);
      await tester.pumpAndSettle();
      var reached = false;
      for (var i = 0; i < 120 && !reached; i++) {
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pump();
        reached = _ui21FocusWithin(tester, action);
      }
      expect(reached, isTrue);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      final dialog = find.byKey(const Key('node-speedtest-dialog'));
      expect(dialog, findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(dialog, findsNothing);
      expect(action, findsOneWidget);
      expect(_ui21FocusWithin(tester, action), isTrue);
      expect(tester.takeException(), isNull);
    },
  );
  testWidgets(
    'UI21: diagnostics summary copy keyboard lifecycle and clipboard failure feedback',
    (tester) async {
      final snapshot = (await tester.runAsync(_loadFixtureSnapshot))!;
      final issue = _mutateSnapshot(snapshot, (raw) {
        raw['health']['reason'] =
            'authorization: Bearer SECRET; token=SUPER_SECRET';
        (raw['peers'][0]['direct'] as Map<String, dynamic>)['last_error'] =
            'current peer path failed';
        return raw;
      });
      final stores = (await tester.runAsync(
        () => _makeStores(
          api: _FakeDiagnosticsApi(health: true, snapshot: issue),
          authToken: 'existing-secret',
        ),
      ))!;
      addTearDown(stores.dispose);
      await tester.runAsync(() => stores.statusStore.refresh());
      final semantics = tester.ensureSemantics();
      var clipboardCalls = 0;
      String? captured;
      var failClipboard = false;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'Clipboard.setData') {
            clipboardCalls += 1;
            if (failClipboard) {
              throw PlatformException(
                code: 'clipboard_denied',
                message: 'synthetic clipboard failure',
              );
            }
            captured =
                (call.arguments as Map<dynamic, dynamic>)['text'] as String?;
          }
          return null;
        },
      );
      addTearDown(() {
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        );
      });
      await _ui20PumpVisual(
        tester,
        child: DiagnosticsPage(
          settingsStore: stores.settingsStore,
          statusStore: stores.statusStore,
          capabilities: PlatformCapabilities.fromPlatform('macos'),
          permissionCheck: _noopPermissionCheck,
          logPreviewLoader: _noopLogPreviewLoader,
        ),
        size: const Size(1000, 900),
        dark: false,
        language: AppLanguage.english,
        scale: 1,
      );
      final copyLabel = find.text('Copy diagnostics summary');
      await tester.ensureVisible(copyLabel);
      await tester.pumpAndSettle();
      final copyButton = find.ancestor(
        of: copyLabel,
        matching: find.byWidgetPredicate((w) => w is ButtonStyleButton),
      );
      expect(copyButton, findsOneWidget);
      final copySemantics = tester.getSemantics(copyButton).getSemanticsData();
      expect(copySemantics.label, contains('Copy diagnostics summary'));
      expect(copySemantics.flagsCollection.isButton, isTrue);
      expect(copySemantics.hasAction(SemanticsAction.tap), isTrue);
      var focusedCopy = false;
      for (var i = 0; i < 120 && !focusedCopy; i++) {
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pump();
        focusedCopy = _ui21FocusWithin(tester, copyButton);
      }
      expect(focusedCopy, isTrue, reason: 'Tab must reach diagnostics copy');
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(clipboardCalls, 1);
      expect(captured, contains('health_reason='));
      expect(captured, isNot(contains('SUPER_SECRET')));
      expect(captured, isNot(contains('SECRET')));
      expect(captured, contains('<redacted>'));
      expect(
        find.text(AppStrings.fromCode('en').diagnosticsSummaryCopied),
        findsOneWidget,
      );

      failClipboard = true;
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pumpAndSettle();
      expect(clipboardCalls, 2);
      expect(tester.takeException(), isNull);
      expect(
        find.text(AppStrings.fromCode('en').copyFailedRetry),
        findsOneWidget,
        reason: 'clipboard failure must show safe retry feedback',
      );
      semantics.dispose();
    },
  );
  testWidgets(
    'UI21: device search shortcut, semantics, clear, and keyboard detail escape restore',
    (tester) async {
      final base = (await tester.runAsync(_loadFixtureSnapshot))!;
      final snapshot = _ui15Snapshot(base, (raw) {
        raw['peers'] = [_ui15DirectPeer()];
      }, uptimeMs: 10000);
      final stores = (await tester.runAsync(
        () => _makeStores(
          api: _FakeDiagnosticsApi(health: true, snapshot: snapshot),
          authToken: 'existing-secret',
        ),
      ))!;
      addTearDown(stores.dispose);
      await tester.runAsync(() => stores.statusStore.refresh());
      final semantics = tester.ensureSemantics();
      await _ui20PumpVisual(
        tester,
        child: NodesPage(
          settingsStore: stores.settingsStore,
          statusStore: stores.statusStore,
        ),
        size: const Size(1000, 900),
        dark: false,
        language: AppLanguage.english,
        scale: 1,
      );
      await _ui20RevealText(tester, 'UI15 laptop');
      final search = find.byKey(const Key('nodes-search-field'));
      expect(search, findsOneWidget);
      final searchEditable = find.descendant(
        of: search,
        matching: find.byType(EditableText),
      );
      final searchSemantics = tester
          .getSemantics(searchEditable)
          .getSemanticsData();
      expect(
        searchSemantics.label.contains('Search') ||
            searchSemantics.hint.contains('Search'),
        isTrue,
        reason:
            'search needs an accessible name/hint: label=${searchSemantics.label} hint=${searchSemantics.hint} value=${searchSemantics.value}',
      );
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyF);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pump();
      expect(
        tester.widget<TextField>(search).focusNode!.hasFocus,
        isTrue,
        reason: 'Ctrl/Cmd+F must focus device search',
      );
      await tester.enterText(search, 'ui15');
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('node-row-ui15-peer')), findsOneWidget);
      final clear = find.byKey(const Key('nodes-search-clear'));
      expect(clear, findsOneWidget);
      final clearSemantics = tester.getSemantics(clear).getSemanticsData();
      expect(
        clearSemantics.tooltip,
        isNotEmpty,
        reason: 'clear search must expose accessible tooltip',
      );
      var reachedClear = false;
      for (var i = 0; i < 20 && !reachedClear; i++) {
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pump();
        reachedClear = _ui21FocusWithin(tester, clear);
      }
      expect(reachedClear, isTrue, reason: 'Tab must reach clear search');
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(tester.widget<TextField>(search).controller!.text, isEmpty);
      expect(tester.widget<TextField>(search).focusNode!.hasFocus, isTrue);
      await tester.enterText(search, 'ui15');
      await tester.pumpAndSettle();
      final row = find.byKey(const Key('node-row-ui15-peer'));
      await tester.ensureVisible(row);
      await tester.pumpAndSettle();
      var reachedRow = false;
      for (var i = 0; i < 40 && !reachedRow; i++) {
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pump();
        reachedRow = _ui21FocusWithin(tester, row);
      }
      expect(reachedRow, isTrue, reason: 'Tab must reach filtered device row');
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      final action = find.byKey(const Key('node-detail-speedtest-ui15-peer'));
      expect(action, findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(action, findsNothing);
      expect(search, findsOneWidget);
      expect(
        tester.widget<TextField>(search).controller!.text,
        'ui15',
        reason: 'closing detail must keep the device search query',
      );
      expect(
        _ui21FocusWithin(tester, search) || _ui21FocusWithin(tester, row),
        isTrue,
        reason: 'closing detail must restore focus inside devices list',
      );
      expect(tester.takeException(), isNull);
      semantics.dispose();
    },
  );
  testWidgets(
    'UI21 stress: bounded 120 and 500 device churn keeps lifecycle metrics bounded',
    (tester) async {
      await _ui21RunDeviceStress(tester, 120);
      await tester.pumpWidget(const SizedBox.shrink());
      await _ui21RunDeviceStress(tester, 500);
    },
  );
  testWidgets(
    'UI21: dashboard diagnostic peer AppSelect threshold, popup fit, and Escape focus',
    (tester) async {
      final base = (await tester.runAsync(_loadFixtureSnapshot))!;
      final snapshot = _ui15Snapshot(base, (raw) {
        raw['peers'] = [
          _ui15DirectPeer(nodeId: 'ui21-peer-one'),
          {
            ..._ui15DirectPeer(nodeId: 'ui21-peer-two'),
            'device_name': 'UI21 second diagnostic peer',
            'virtual_ip': '10.20.0.29',
          },
        ];
      }, uptimeMs: 10000);
      final stores = await _ui18Stores(
        tester,
        api: _FakeDiagnosticsApi(health: true, snapshot: snapshot),
        authToken: 'existing-secret',
      );
      addTearDown(stores.dispose);
      await tester.runAsync(() => stores.statusStore.refresh());
      Future<void> pumpAt(double scale) async {
        await _ui20PumpVisual(
          tester,
          child: DashboardPage(
            settingsStore: stores.settingsStore,
            statusStore: stores.statusStore,
            capabilities: PlatformCapabilities.fromPlatform('macos'),
          ),
          size: const Size(390, 844),
          dark: false,
          language: AppLanguage.english,
          scale: scale,
        );
        final details = find.byKey(const Key('home-connection-details'));
        await tester.ensureVisible(details);
        await tester.pumpAndSettle();
        if (find.byKey(const Key('home-diagnostic-peer')).evaluate().isEmpty) {
          await tester.tap(details);
          await tester.pumpAndSettle();
        }
        await tester.ensureVisible(
          find.byKey(const Key('home-diagnostic-peer')),
        );
        await tester.pumpAndSettle();
      }

      await pumpAt(1.38);
      final trigger = find.byKey(const Key('home-diagnostic-peer'));
      Finder selected() =>
          find.descendant(of: trigger, matching: find.byType(Text));
      expect(tester.widget<Text>(selected()).maxLines, 1);
      expect(tester.takeException(), isNull);
      await pumpAt(1.39);
      expect(tester.widget<Text>(selected()).maxLines, 3);
      expect(tester.takeException(), isNull);
      await pumpAt(2.0);
      expect(tester.getRect(trigger).right, lessThanOrEqualTo(390.5));
      final semantics = tester.ensureSemantics();
      var reached = false;
      for (var i = 0; i < 160 && !reached; i++) {
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pump();
        reached = _ui21FocusWithin(tester, trigger);
      }
      expect(reached, isTrue, reason: 'Tab must reach dashboard peer select');
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      final menuOptions = find.byWidgetPredicate(
        (widget) =>
            widget.key is ValueKey &&
            widget.key.toString().contains('app-select-option'),
      );
      expect(menuOptions, findsAtLeastNWidgets(2));
      final firstLabel = find.descendant(
        of: menuOptions.first,
        matching: find.textContaining('UI15 laptop'),
      );
      expect(firstLabel, findsOneWidget);
      final optionRect = tester.getRect(menuOptions.first);
      final labelRect = tester.getRect(firstLabel);
      expect(labelRect.bottom, lessThanOrEqualTo(optionRect.bottom + 0.5));
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(menuOptions, findsNothing);
      expect(
        _ui21FocusWithin(tester, trigger),
        isTrue,
        reason: 'dashboard select Escape must restore trigger focus',
      );
      expect(tester.takeException(), isNull);
      semantics.dispose();
    },
  );
  testWidgets(
    'UI21: diagnostics copy summary 5 languages 200% narrow keeps accessible label reachable',
    (tester) async {
      final snapshot = (await tester.runAsync(_loadFixtureSnapshot))!;
      final issue = _mutateSnapshot(snapshot, (raw) {
        (raw['peers'][0]['direct'] as Map<String, dynamic>)['last_error'] =
            'current peer path failed';
        return raw;
      });
      final stores = (await tester.runAsync(
        () => _makeStores(
          api: _FakeDiagnosticsApi(health: true, snapshot: issue),
          authToken: 'existing-secret',
        ),
      ))!;
      addTearDown(stores.dispose);
      await tester.runAsync(() => stores.statusStore.refresh());
      final semantics = tester.ensureSemantics();
      for (final code in ['en', 'zh-Hans', 'zh-Hant', 'ja', 'ko']) {
        final strings = AppStrings.fromCode(code);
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
          dark: code == 'en',
          language: AppLanguage.fromCode(code),
          scale: 2,
        );
        final label = find.text(strings.copyDiagnosticsSummary);
        await tester.ensureVisible(label);
        await tester.pumpAndSettle();
        final button = find.ancestor(
          of: label,
          matching: find.byWidgetPredicate((w) => w is ButtonStyleButton),
        );
        expect(button, findsOneWidget, reason: 'copy button ($code)');
        final data = tester.getSemantics(button).getSemanticsData();
        expect(
          data.label,
          contains(strings.copyDiagnosticsSummary),
          reason: 'accessible label ($code)',
        );
        expect(data.hasAction(SemanticsAction.tap), isTrue);
        expect(
          tester.getRect(button).right,
          lessThanOrEqualTo(390.5),
          reason: 'copy button reachable ($code)',
        );
        expect(tester.takeException(), isNull, reason: 'overflow ($code)');
      }
      semantics.dispose();
    },
  );
}

bool _ui21FocusWithin(WidgetTester tester, Finder scope) {
  final focusContext = FocusManager.instance.primaryFocus?.context;
  if (focusContext == null) return false;
  final scopeElement = tester.element(scope);
  if (identical(focusContext, scopeElement)) return true;
  var found = false;
  focusContext.visitAncestorElements((element) {
    if (identical(element, scopeElement)) {
      found = true;
      return false;
    }
    return true;
  });
  return found;
}

Future<void> _ui20RevealText(WidgetTester tester, String text) async {
  final finder = find.text(text);
  if (finder.evaluate().isEmpty) {
    await tester.scrollUntilVisible(
      finder,
      240,
      scrollable: find.byType(Scrollable).first,
    );
  }
  await tester.ensureVisible(finder);
  await tester.pumpAndSettle();
}

int _ui21OverlayEntries(WidgetTester tester) => find
    .byWidgetPredicate(
      (widget) => widget.runtimeType.toString() == '_OverlayEntryWidget',
    )
    .evaluate()
    .length;

Future<void> _ui21RunDeviceStress(WidgetTester tester, int peerCount) async {
  final base = (await tester.runAsync(_loadFixtureSnapshot))!;
  Map<String, dynamic> peerAt(int index, int change) {
    final nodeId = 'stress-$peerCount-$index';
    final name = 'Stress ${index.toString().padLeft(3, '0')} c$change';
    final ip = '10.22.${index ~/ 250}.${(index % 250) + 1}';
    if (index != 0 && index % 6 == 0) {
      return {
        ..._ui15RelayPeer(),
        'node_id': nodeId,
        'device_name': name,
        'virtual_ip': ip,
      };
    }
    final peer = {
      ..._ui15DirectPeer(),
      'node_id': nodeId,
      'device_name': name,
      'virtual_ip': ip,
    };
    if (index != 0 && index % 5 == 0) {
      peer['online'] = false;
      peer['state'] = 'unknown';
      peer['active_path'] = null;
      peer['active_path_type'] = null;
    }
    return peer;
  }

  DiagnosticsSnapshot snapshotAt(int change) {
    return _ui15Snapshot(base, (raw) {
      raw['peers'] = <Map<String, dynamic>>[
        for (var i = 0; i < peerCount; i++) peerAt(i, change),
      ];
    }, uptimeMs: 10000 + change * 1000);
  }

  final initialSnapshot = snapshotAt(0);
  final api = _Ui20PendingSpeedApi(snapshot: initialSnapshot);
  final stores = await _ui18Stores(
    tester,
    api: api,
    authToken: 'stress-secret',
  );
  addTearDown(stores.dispose);
  final status = stores.statusStore;
  final observed = status as _Ui18ObservedStatusStore;
  await tester.runAsync(() => status.refresh());
  final initialFetchCount = api.statusFetchCount;
  final listenersBefore = observed.activeListeners;
  var pageRebuilds = 0;
  var subtreeRebuilds = 0;
  bool underNodes(Element element) {
    if (element.widget is NodesPage) return true;
    var found = false;
    element.visitAncestorElements((ancestor) {
      if (ancestor.widget is NodesPage) {
        found = true;
        return false;
      }
      return true;
    });
    return found;
  }

  final previousHook = debugOnRebuildDirtyWidget;
  debugOnRebuildDirtyWidget = (element, builtOnce) {
    if (element.widget is NodesPage) pageRebuilds += 1;
    if (underNodes(element)) subtreeRebuilds += 1;
  };
  addTearDown(() => debugOnRebuildDirtyWidget = previousHook);

  await _ui20PumpVisual(
    tester,
    child: NodesPage(settingsStore: stores.settingsStore, statusStore: status),
    size: const Size(1000, 900),
    dark: false,
    language: AppLanguage.english,
    scale: 1,
  );
  expect(find.byKey(const Key('nodes-search-field')), findsOneWidget);
  expect(find.byKey(const Key('nodes-filter-all')), findsOneWidget);
  final firstMountListeners = observed.activeListeners;
  final overlayBaseline = _ui21OverlayEntries(tester);
  expect(firstMountListeners, greaterThan(listenersBefore));
  expect(overlayBaseline, greaterThan(0));
  await saveUi06bScreenshot(tester, 'ui21-stress-$peerCount-before');

  for (var change = 1; change <= 24; change++) {
    api.snapshot = snapshotAt(change);
    await tester.runAsync(() => status.refresh(silent: true));
    await tester.pump();
    if (change % 4 == 0) {
      await tester.tap(find.byKey(const Key('nodes-filter-online')));
      await tester.pump();
    }
    if (change % 4 == 2) {
      await tester.tap(find.byKey(const Key('nodes-filter-all')));
      await tester.pump();
    }
    if (change % 3 == 0) {
      final search = find.byKey(const Key('nodes-search-field'));
      await tester.enterText(search, 'Stress 00');
      await tester.pump();
      await tester.enterText(search, '');
      await tester.pump();
    }
    expect(tester.takeException(), isNull, reason: 'stress change $change');
  }
  final statusRequests = api.statusFetchCount - initialFetchCount;
  expect(
    statusRequests,
    24,
    reason: 'each refresh must issue exactly one status request',
  );
  expect(
    pageRebuilds,
    greaterThan(0),
    reason: 'stress must exercise page rebuilds',
  );
  expect(subtreeRebuilds, greaterThan(0));
  expect(
    subtreeRebuilds,
    lessThan(24 * (peerCount * 40 + 2000)),
    reason:
        'rebuilds must stay proportional to 24 bounded updates over $peerCount peers',
  );
  await saveUi06bScreenshot(tester, 'ui21-stress-$peerCount-after');

  for (var cycle = 0; cycle < 3; cycle++) {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    expect(
      observed.activeListeners,
      listenersBefore,
      reason: 'unmount must release all status listeners (cycle $cycle)',
    );
    expect(_ui21OverlayEntries(tester), 0);
    await _ui20PumpVisual(
      tester,
      child: NodesPage(
        settingsStore: stores.settingsStore,
        statusStore: status,
      ),
      size: const Size(1000, 900),
      dark: true,
      language: AppLanguage.english,
      scale: 1,
    );
    expect(find.byKey(const Key('nodes-search-field')), findsOneWidget);
    expect(
      observed.activeListeners,
      firstMountListeners,
      reason:
          'repeated entry must restore the same listener count (cycle $cycle)',
    );
    expect(_ui21OverlayEntries(tester), overlayBaseline);
    expect(tester.takeException(), isNull);
  }

  await _ui20OpenPeerRow(tester, 'stress-$peerCount-0');
  final action = find.byKey(Key('node-detail-speedtest-stress-$peerCount-0'));
  await tester.ensureVisible(action);
  await tester.pumpAndSettle();
  await tester.tap(action);
  await tester.pumpAndSettle();
  final dialog = find.byKey(const Key('node-speedtest-dialog'));
  expect(dialog, findsOneWidget);
  await tester.tap(find.byKey(const Key('node-speedtest-start')));
  await tester.pump();
  expect(api.pending.length, 1);
  await tester.sendKeyEvent(LogicalKeyboardKey.escape);
  await tester.pumpAndSettle();
  expect(dialog, findsNothing);
  expect(action, findsOneWidget);
  expect(api.cancelCalls, greaterThanOrEqualTo(1));
  api.pending.single.complete(
    SpeedTestResult(
      peerVirtualIp: '10.22.0.1',
      durationMs: 1000,
      downloadMbps: 1,
      uploadMbps: 1,
      downloadBytes: 1,
      uploadBytes: 1,
    ),
  );
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 50));
  expect(status.speedTestRunning, isFalse);
  final stressPeer = status.snapshot!.peers.firstWhere(
    (peer) => peer.nodeId == 'stress-$peerCount-0',
  );
  expect(
    status.speedTestResultFor(stressPeer),
    isNull,
    reason: 'late response after cancel must not apply',
  );
  await tester.sendKeyEvent(LogicalKeyboardKey.escape);
  await tester.pumpAndSettle();
  expect(action, findsNothing);
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump();
  expect(observed.activeListeners, listenersBefore);
  expect(_ui21OverlayEntries(tester), 0);
  expect(tester.takeException(), isNull);
  // ignore: avoid_print
  print(
    'UI21 stress peers=$peerCount statusRequests=$statusRequests pageRebuilds=$pageRebuilds subtreeRebuilds=$subtreeRebuilds firstMountListeners=$firstMountListeners listenersAfterUnmount=${observed.activeListeners} overlayBaseline=$overlayBaseline overlayAfterUnmount=${_ui21OverlayEntries(tester)} speedTestRequests=${api.pending.length} cancelCalls=${api.cancelCalls}',
  );
}
