part of '../p15_widget_test.dart';

void _registerNodesDetailTests() {
  testWidgets('Nodes detail rotates without a resize tween in Reduce Motion', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final snapshot = (await tester.runAsync(_loadFixtureSnapshot))!;
    final stores = (await tester.runAsync(
      () => _makeStores(
        api: _FakeDiagnosticsApi(health: true, snapshot: snapshot),
      ),
    ))!;
    addTearDown(stores.dispose);
    await stores.statusStore.refresh();
    await tester.pumpWidget(
      MaterialApp(
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(
            disableAnimations: true,
            textScaler: TextScaler.linear(1.5),
          ),
          child: child!,
        ),
        home: AppStringsScope(
          strings: AppStrings.fromCode('en'),
          child: Scaffold(
            body: NodesPage(
              settingsStore: stores.settingsStore,
              statusStore: stores.statusStore,
              capabilities: PlatformCapabilities.fromPlatform('android'),
            ),
          ),
        ),
      ),
    );
    final row = find.byKey(const Key('node-row-peer-direct-001'));
    await tester.ensureVisible(row);
    await tester.tap(row);
    await tester.pumpAndSettle();

    final detail = find.byKey(const Key('nodes-mobile-detail'));
    final animatedSize = find.descendant(
      of: detail,
      matching: find.byType(AnimatedSize),
    );
    tester.view.physicalSize = const Size(568, 320);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(animatedSize, findsNothing);
    final advanced = find.byKey(const Key('nodes-advanced-toggle'));
    await tester.ensureVisible(advanced);
    await tester.tap(advanced);
    await tester.pumpAndSettle();
    expect(
      find.byKey(const Key('node-detail-copy-id-peer-direct-001')),
      findsOneWidget,
    );

    tester.view.physicalSize = const Size(390, 844);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(
      find.byKey(const Key('node-detail-copy-id-peer-direct-001')),
      findsOneWidget,
    );
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'Nodes filter by path, traverse rows and dismiss the side inspector',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final snapshot = (await tester.runAsync(_loadFixtureSnapshot))!;
      final stores = (await tester.runAsync(
        () => _makeStores(
          api: _FakeDiagnosticsApi(health: true, snapshot: snapshot),
        ),
      ))!;
      addTearDown(stores.dispose);
      await stores.statusStore.refresh();
      await tester.pumpWidget(
        _TestApp(
          child: NodesPage(
            settingsStore: stores.settingsStore,
            statusStore: stores.statusStore,
            capabilities: PlatformCapabilities.fromPlatform('macos'),
          ),
        ),
      );
      final direct = find.byKey(const Key('node-row-peer-direct-001'));
      final relay = find.byKey(const Key('node-row-peer-relay-002'));
      expect(tester.getSize(direct).height, lessThanOrEqualTo(52));
      expect(find.text('Last seen'), findsOneWidget);
      tester.widget<InkWell>(direct).focusNode!.requestFocus();
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pumpAndSettle();
      expect(tester.widget<InkWell>(relay).focusNode!.hasPrimaryFocus, isTrue);
      await tester.tap(find.byKey(const Key('nodes-path-filter')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('nodes-filter-relay')));
      await tester.pumpAndSettle();
      expect(direct, findsNothing);
      expect(relay, findsOneWidget);
      await tester.tap(find.byKey(const Key('nodes-clear-path-filter')));
      await tester.pumpAndSettle();
      await tester.tap(direct);
      await tester.pumpAndSettle();
      final header = find.byKey(const Key('peer-detail-header'));
      expect(tester.getTopLeft(header).dx, greaterThan(800));
      expect(
        find.descendant(
          of: header,
          matching: find.byKey(
            const Key('node-detail-copy-ip-peer-direct-001'),
          ),
        ),
        findsOneWidget,
      );
      expect(find.text('Jitter'), findsOneWidget);
      expect(find.text('Packet loss'), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(header, findsNothing);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'Nodes desktop rows copy addresses and open the diagnostics inspector from the keyboard',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final snapshot = (await tester.runAsync(_loadFixtureSnapshot))!;
      final stores = (await tester.runAsync(
        () => _makeStores(
          api: _FakeDiagnosticsApi(health: true, snapshot: snapshot),
        ),
      ))!;
      addTearDown(stores.dispose);
      final copied = <String>[];
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'Clipboard.setData') {
            copied.add((call.arguments as Map)['text'] as String);
          }
          return null;
        },
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        ),
      );

      await stores.statusStore.refresh();
      await tester.pumpWidget(
        _TestApp(
          child: NodesPage(
            settingsStore: stores.settingsStore,
            statusStore: stores.statusStore,
          ),
        ),
      );
      final row = find.byKey(const Key('node-row-peer-direct-001'));
      final rowFocus = tester.widget<InkWell>(row).focusNode!;
      rowFocus.requestFocus();
      await tester.pump();
      expect(find.byTooltip('Copy virtual IP'), findsOneWidget);
      expect(find.byTooltip('Rename'), findsNothing);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyC);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();
      expect(copied, ['10.20.0.11']);

      Future<void> openMenuWithKeyboard() async {
        await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.f10);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
        await tester.pumpAndSettle();
      }

      final detailsAction = find.widgetWithText(
        MenuItemButton,
        'Device details',
      );
      await openMenuWithKeyboard();
      expect(detailsAction, findsOneWidget);
      expect(rowFocus.hasPrimaryFocus, isFalse);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(detailsAction, findsNothing);
      expect(rowFocus.hasPrimaryFocus, isTrue);

      await openMenuWithKeyboard();
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      final pane = find.byKey(const Key('nodes-detail-pane'));
      final header = find.byKey(const Key('peer-detail-header'));
      expect(find.byType(Dialog), findsNothing);
      expect(pane, findsOneWidget);
      expect(tester.getTopLeft(header).dx, greaterThan(800));
      expect(
        find.descendant(of: pane, matching: find.text('Node ID')),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('Nodes desktop hover and keyboard actions keep the row aligned', (
    tester,
  ) async {
    final snapshot = (await tester.runAsync(_loadFixtureSnapshot))!;
    final stores = (await tester.runAsync(
      () => _makeStores(
        api: _FakeDiagnosticsApi(health: true, snapshot: snapshot),
        authToken: 'account-token',
      ),
    ))!;
    addTearDown(stores.dispose);
    final control = _RenameDeviceControlApi();
    final messenger = tester.binding.defaultBinaryMessenger;
    final copies = <String>[];
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        copies.add((call.arguments as Map)['text'] as String);
      }
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
    );

    await stores.statusStore.refresh();
    await tester.pumpWidget(
      _TestApp(
        child: NodesPage(
          settingsStore: stores.settingsStore,
          statusStore: stores.statusStore,
          controlApi: control,
        ),
      ),
    );
    final row = find.byKey(const Key('node-row-peer-direct-001'));
    final copy = find.descendant(
      of: row,
      matching: find.byTooltip('Copy virtual IP'),
    );
    final rename = find.descendant(of: row, matching: find.byTooltip('Rename'));
    final name = find.descendant(of: row, matching: find.text('direct-laptop'));
    final address = find.descendant(of: row, matching: find.text('10.20.0.11'));
    final initialName = tester.getRect(name);
    final initialAddress = tester.getRect(address);
    final initialRow = tester.getRect(row);
    expect(copy, findsNothing);
    expect(rename, findsNothing);

    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    addTearDown(mouse.removePointer);
    await mouse.addPointer(location: Offset.zero);
    final otherRow = find.byKey(const Key('node-row-peer-relay-002'));
    for (final target in [row, otherRow, row, otherRow]) {
      await mouse.moveTo(tester.getCenter(target));
      await tester.pump(const Duration(milliseconds: 12));
      expect(copy, findsNothing);
      expect(rename, findsNothing);
      expect(tester.getRect(row), initialRow);
    }
    await mouse.moveTo(initialRow.center);
    await tester.pump(const Duration(milliseconds: 65));
    await tester.pumpAndSettle();
    expect(copy, findsOneWidget);
    expect(rename, findsOneWidget);
    expect(tester.getRect(name), initialName);
    expect(tester.getRect(address), initialAddress);
    expect(tester.getRect(row), initialRow);
    await tester.tap(copy);
    await tester.pumpAndSettle();
    expect(copies, ['10.20.0.11']);
    expect(find.text('Copied'), findsOneWidget);
    expect(find.byType(Dialog), findsNothing);

    FocusManager.instance.primaryFocus?.unfocus();
    await mouse.moveTo(Offset.zero);
    await tester.pump(const Duration(milliseconds: 40));
    await tester.pumpAndSettle();
    expect(copy, findsNothing);
    expect(rename, findsNothing);

    tester.widget<InkWell>(row).focusNode!.requestFocus();
    await tester.pumpAndSettle();
    expect(copy, findsOneWidget);
    expect(rename, findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    final dialog = find.byType(AlertDialog);
    expect(dialog, findsOneWidget);
    await tester.enterText(
      find.descendant(of: dialog, matching: find.byType(TextField)),
      'Travel Laptop',
    );
    await tester.tap(find.widgetWithText(FilledButton, 'Save'));
    await tester.pumpAndSettle();
    expect(control.renames, [('peer-direct-001', 'Travel Laptop')]);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Nodes detail copies connection values and full node identity', (
    tester,
  ) async {
    final copied = <String>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          copied.add((call.arguments as Map)['text'] as String);
        }
        return null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );
    await _pumpPeerDetail(tester);
    for (final field in ['ip', 'endpoint']) {
      final action = find.byKey(Key('node-detail-copy-$field-peer-direct-001'));
      await tester.ensureVisible(action);
      await tester.pumpAndSettle();
      await tester.tap(action);
      await tester.pumpAndSettle();
      expect(find.text('Copied'), findsOneWidget);
    }
    final advanced = find.byKey(const Key('nodes-advanced-toggle'));
    await tester.ensureVisible(advanced);
    await tester.pumpAndSettle();
    await tester.tap(advanced);
    await tester.pumpAndSettle();
    final copyId = find.byKey(const Key('node-detail-copy-id-peer-direct-001'));
    await tester.ensureVisible(copyId);
    await tester.pumpAndSettle();
    await tester.tap(copyId);
    await tester.pumpAndSettle();
    expect(copied, ['10.20.0.11', '198.51.100.21:61111', 'peer-direct-001']);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });

  testWidgets(
    'Nodes detail keeps missing connection facts unknown and has no empty copy actions',
    (tester) async {
      await _pumpPeerDetail(
        tester,
        editPeer: (peer) {
          peer['virtual_ip'] = '';
          peer['endpoint'] = null;
          peer['relay_server'] = null;
          peer['nat_type'] = 'unknown';
          peer.remove('connected_for_ms');
        },
      );
      expect(find.text('Connected for'), findsOneWidget);
      expect(find.text('NAT type'), findsOneWidget);
      expect(find.text('0 s'), findsNothing);
      for (final field in ['ip', 'endpoint', 'relay']) {
        expect(
          find.byKey(Key('node-detail-copy-$field-peer-direct-001')),
          findsNothing,
        );
      }
      expect(find.text('Copy virtual IP'), findsNothing);
      final advanced = find.byKey(const Key('nodes-advanced-toggle'));
      await tester.ensureVisible(advanced);
      await tester.pumpAndSettle();
      await tester.tap(advanced);
      await tester.pumpAndSettle();
      expect(find.text('Copy ping command'), findsNothing);
      expect(
        find.byKey(const Key('node-detail-copy-id-peer-direct-001')),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Nodes detail clears current connection duration when its snapshot becomes stale',
    (tester) async {
      final stores = await _pumpPeerDetail(tester);
      expect(find.text('34s'), findsOneWidget);
      final api = stores.statusStore.diagnosticsApi as _FakeDiagnosticsApi;
      api.health = false;
      await stores.statusStore.refresh();
      await tester.pumpAndSettle();
      expect(find.text('34s'), findsNothing);
      expect(find.text('Stale'), findsWidgets);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Nodes detail uses reported traffic and the snapshot network for history',
    (tester) async {
      await _pumpPeerDetail(tester);
      expect(
        tester.widget<Text>(find.byKey(const Key('peer-traffic-upload'))).data,
        '11.8 KB',
      );
      expect(
        tester
            .widget<Text>(find.byKey(const Key('peer-traffic-download')))
            .data,
        '21.6 KB',
      );
      expect(
        tester.widget<Text>(find.byKey(const Key('peer-traffic-total'))).data,
        '33.4 KB',
      );
      final history = tester.widget<TrafficHistorySection>(
        find.byType(TrafficHistorySection),
      );
      expect(history.networkId, 'default');
      expect(history.peerId, 'peer-direct-001');
      expect(find.text('Current recorded traffic'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Nodes detail distinguishes a reported zero from missing traffic',
    (tester) async {
      await _pumpPeerDetail(
        tester,
        editPeer: (peer) {
          peer['bytes_sent'] = 0;
          peer.remove('bytes_received');
        },
      );
      expect(
        tester.widget<Text>(find.byKey(const Key('peer-traffic-upload'))).data,
        '0 B',
      );
      expect(
        tester
            .widget<Text>(find.byKey(const Key('peer-traffic-download')))
            .data,
        '—',
      );
      expect(
        tester.widget<Text>(find.byKey(const Key('peer-traffic-total'))).data,
        '—',
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Nodes detail keeps explicit local scope traffic separate from peer counters',
    (tester) async {
      tester.view.physicalSize = const Size(800, 1000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.lightTheme,
          home: Scaffold(
            body: DeviceDetailsDialog(
              strings: AppStrings.fromCode('en'),
              content: const Text('Local device in this room'),
              networkId: 'room-a',
              current: true,
              trafficCounters: const TrafficCounters(
                uploadBytes: 1024,
                downloadBytes: 2048,
              ),
              serviceUptimeMs: 90000,
              transferBytesPerSecond: 4096,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        tester.widget<Text>(find.byKey(const Key('peer-traffic-total'))).data,
        '3.0 KB',
      );
      expect(find.text('4 KB/s'), findsOneWidget);
      expect(find.text(formatElapsedTime(90000)), findsOneWidget);
      final history = tester.widget<TrafficHistorySection>(
        find.byType(TrafficHistorySection),
      );
      expect(history.networkId, 'room-a');
      expect(history.peerId, isNull);
      expect(tester.takeException(), isNull);
    },
  );

  for (final variant in [
    (const Size(320, 740), 2.0, 'en'),
    (const Size(390, 844), 1.5, 'zh-Hans'),
  ]) {
    testWidgets(
      'Nodes detail retains connection facts with large text ${variant.$3}',
      (tester) async {
        await _pumpPeerDetail(
          tester,
          size: variant.$1,
          textScale: variant.$2,
          language: variant.$3,
          mobile: true,
        );
        final strings = AppStrings.fromCode(variant.$3);
        expect(find.byKey(const Key('nodes-mobile-detail')), findsOneWidget);
        final ip = find.byKey(const Key('node-detail-copy-ip-peer-direct-001'));
        await tester.ensureVisible(ip);
        await tester.pumpAndSettle();
        expect(ip.hitTestable(), findsOneWidget);
        final advanced = find.byKey(const Key('nodes-advanced-toggle'));
        await tester.ensureVisible(advanced);
        await tester.pumpAndSettle();
        await tester.tap(advanced);
        await tester.pumpAndSettle();
        final identity = find.byKey(
          const Key('node-detail-copy-id-peer-direct-001'),
        );
        await tester.ensureVisible(identity);
        await tester.pumpAndSettle();
        expect(identity.hitTestable(), findsOneWidget);
        expect(find.text(strings.nodeId), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );
  }
}

class _RenameDeviceControlApi extends ControlApi {
  final renames = <(String, String)>[];

  @override
  Future<String> renameDevice({
    required String controlServer,
    required String authToken,
    required String deviceId,
    required String deviceName,
  }) async {
    renames.add((deviceId, deviceName));
    return deviceName;
  }
}

Future<_Stores> _pumpPeerDetail(
  WidgetTester tester, {
  void Function(Map<String, dynamic> peer)? editPeer,
  Size size = const Size(800, 1200),
  double textScale = 1,
  String language = 'en',
  bool mobile = false,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final snapshot = (await tester.runAsync(() async {
    final original = await _loadFixtureSnapshot();
    final raw = jsonDecode(jsonEncode(original.raw)) as Map<String, dynamic>;
    editPeer?.call((raw['peers'] as List).first as Map<String, dynamic>);
    return DiagnosticsSnapshot.fromJson(raw);
  }))!;
  final stores = (await tester.runAsync(
    () => _makeStores(
      api: _FakeDiagnosticsApi(health: true, snapshot: snapshot),
      deviceName: 'Demo workstation',
    ),
  ))!;
  addTearDown(stores.dispose);
  await stores.statusStore.refresh();
  await tester.pumpWidget(
    MaterialApp(
      theme: AppTheme.lightTheme,
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context)
            .copyWith(textScaler: TextScaler.linear(textScale)),
        child: child!,
      ),
      home: AppStringsScope(
        strings: AppStrings.fromCode(language),
        child: Scaffold(
          body: NodesPage(
            settingsStore: stores.settingsStore,
            statusStore: stores.statusStore,
            capabilities: mobile
                ? PlatformCapabilities.fromPlatform('android')
                : null,
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  final row = find.byKey(const Key('node-row-peer-direct-001'));
  await tester.ensureVisible(row);
  await tester.pumpAndSettle();
  await tester.tap(row);
  await tester.pumpAndSettle();
  return stores;
}
