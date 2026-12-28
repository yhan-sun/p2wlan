import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:p2wlan_flutter_client/app/app_strings.dart';
import 'package:p2wlan_flutter_client/app/app_theme.dart';
import 'package:p2wlan_flutter_client/core/api/diagnostics_api.dart';
import 'package:p2wlan_flutter_client/core/capabilities/platform_capabilities.dart';
import 'package:p2wlan_flutter_client/core/models/diagnostics_models.dart';
import 'package:p2wlan_flutter_client/core/security/secure_token_repository.dart';
import 'package:p2wlan_flutter_client/core/state/settings_store.dart';
import 'package:p2wlan_flutter_client/core/state/status_store.dart';
import 'package:p2wlan_flutter_client/features/nodes/nodes_page.dart';
import 'package:p2wlan_flutter_client/features/wake/wake_strings.dart';
import 'package:p2wlan_flutter_client/shared/widgets/peer_path_indicator.dart';

import 'ui06b_screenshot_helper.dart';

void main() {
  setUpAll(prepareUi06bScreenshotFonts);

  test('UI25 wake catalog action has complete five-language copy', () {
    final en = WakeStrings.localeTables[AppLanguage.english]!;
    expect(en.containsKey('catalogAction'), isTrue);
    for (final language in AppLanguage.values) {
      final strings = WakeStrings.forLanguage(language);
      expect(strings.catalogAction.trim(), isNotEmpty);
      expect(strings.catalogAction, endsWith('…'));
      expect(strings.title.trim(), isNotEmpty);
    }
    expect(
      WakeStrings.localeTables[AppLanguage.simplifiedChinese]!['catalogAction'],
      '远程开机…',
    );
  });

  testWidgets(
    'UI25 wide devices shows localized wake catalog action, opens without waking, restores focus, and gates permission',
    (tester) async {
      final backend = _WakeBackend();
      await HttpOverrides.runZoned(() async {
        final stores = await _pumpNodes(
          tester,
          size: const Size(1280, 800),
          language: 'zh-Hans',
          backend: backend,
        );
        final strings = AppStrings.fromCode('zh-Hans');
        final wake = WakeStrings.forLanguage(AppLanguage.simplifiedChinese);
        final trigger = find.byKey(const ValueKey('devices-remote-wake'));
        expect(trigger, findsOneWidget);
        expect(tester.widget(trigger), isA<TextButton>());
        expect(
          find.descendant(of: trigger, matching: find.text(wake.catalogAction)),
          findsOneWidget,
        );
        expect(find.bySemanticsLabel(wake.catalogAction), findsOneWidget);
        final search = tester.widget<TextField>(
          find.byKey(const Key('nodes-search-field')),
        );
        expect(search.decoration!.hintText, strings.searchDevicesPlaceholder);
        await saveUi06bScreenshot(tester, 'ui25-devices-wide-light-zh');

        // Keyboard activation opens only the catalog; opening it is not a wake
        // request and the catalog's reads stay GET-only.
        Focus.of(
          tester.element(
            find.descendant(of: trigger, matching: find.byType(Text)),
          ),
        ).requestFocus();
        await tester.pump();
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pumpAndSettle();
        expect(find.byType(AlertDialog), findsOneWidget);
        expect(find.text(wake.title), findsOneWidget);
        expect(backend.requests, isNotEmpty);
        expect(
          backend.requests.every((request) => request.method == 'GET'),
          isTrue,
        );
        expect(backend.triggerCalls, 0);
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
        expect(find.byType(AlertDialog), findsNothing);
        expect(backend.triggerCalls, 0);
        expect(_focusWithin(tester, trigger), isTrue);

        // Without an authenticated account the catalog action is absent from
        // both the wide toolbar and the narrow actions menu.
        await tester.pumpWidget(const SizedBox.shrink());
        stores.dispose();
        final signedOut = await _pumpNodes(
          tester,
          size: const Size(1280, 800),
          language: 'en-US',
          backend: backend,
          authToken: '',
        );
        expect(find.byKey(const ValueKey('devices-remote-wake')), findsNothing);
        expect(find.byKey(const Key('nodes-device-actions')), findsNothing);
        expect(backend.requests.length, 2);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
        signedOut.dispose();
      }, createHttpClient: (_) => _FakeWakeClient(backend));
    },
  );

  testWidgets(
    'UI25 narrow devices exposes localized wake action in the actions menu with keyboard focus return',
    (tester) async {
      for (final (size, language, mobile) in [
        (const Size(680, 500), 'en-US', false),
        (const Size(390, 844), 'zh-Hans', true),
      ]) {
        final backend = _WakeBackend();
        await HttpOverrides.runZoned(() async {
          final stores = await _pumpNodes(
            tester,
            size: size,
            language: language,
            mobile: mobile,
            dark: language.startsWith('en'),
            backend: backend,
          );
          final appStrings = AppStrings.fromCode(language);
          final wake = WakeStrings.forLanguage(appStrings.appLanguage);
          final search = tester.widget<TextField>(
            find.byKey(const Key('nodes-search-field')),
          );
          expect(
            search.decoration!.hintText,
            appStrings.nodesSearchPlaceholder,
          );
          expect(
            find.byKey(const ValueKey('devices-remote-wake')),
            findsNothing,
            reason:
                'narrow layouts must not use the icon-only direct wake trigger',
          );
          final menu = find.byKey(const Key('nodes-device-actions'));
          expect(menu, findsOneWidget);
          expect(
            find.descendant(
              of: menu,
              matching: find.byTooltip(appStrings.deviceActions),
            ),
            findsOneWidget,
          );
          final icon = find.descendant(
            of: menu,
            matching: find.byIcon(Icons.more_horiz_rounded),
          );
          Focus.of(tester.element(icon)).requestFocus();
          await tester.pump();
          await tester.sendKeyEvent(LogicalKeyboardKey.enter);
          await tester.pumpAndSettle();
          final item = find.byKey(const ValueKey('devices-remote-wake'));
          expect(item, findsOneWidget);
          expect(
            find.descendant(of: item, matching: find.text(wake.catalogAction)),
            findsOneWidget,
          );
          await saveUi06bScreenshot(
            tester,
            'ui25-devices-narrow-${language.startsWith('en') ? 'en-dark' : 'zh-light'}-menu',
          );
          await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
          await tester.pump();
          await tester.sendKeyEvent(LogicalKeyboardKey.enter);
          await tester.pumpAndSettle();
          expect(find.byType(AlertDialog), findsOneWidget);
          expect(find.text(wake.title), findsOneWidget);
          expect(backend.triggerCalls, 0);
          expect(
            backend.requests.every((request) => request.method == 'GET'),
            isTrue,
          );
          await tester.sendKeyEvent(LogicalKeyboardKey.escape);
          await tester.pumpAndSettle();
          expect(find.byType(AlertDialog), findsNothing);
          expect(backend.triggerCalls, 0);
          expect(_focusWithin(tester, menu), isTrue);
          expect(tester.takeException(), isNull);
          await tester.pumpWidget(const SizedBox.shrink());
          stores.dispose();
        }, createHttpClient: (_) => _FakeWakeClient(backend));
      }
    },
  );

  testWidgets(
    'UI25 small-window search, long names, copy and keyboard operations stay usable',
    (tester) async {
      final clipboard = _installClipboard(tester);
      final backend = _WakeBackend();
      await HttpOverrides.runZoned(() async {
        final stores = await _pumpNodes(
          tester,
          size: const Size(680, 500),
          language: 'en-US',
          dark: true,
          backend: backend,
          longNames: true,
        );
        final strings = AppStrings.fromCode('en-US');
        final searchFinder = find.byKey(const Key('nodes-search-field'));
        final search = tester.widget<TextField>(searchFinder);
        expect(search.decoration!.hintText, strings.nodesSearchPlaceholder);
        final searchSemantics = tester.getSemantics(searchFinder);
        expect(
          searchSemantics.label,
          contains(strings.searchDevicesPlaceholder),
        );
        final longName =
            'Storage-NAS-Office-Backup-Archive-Long-Hostname-Exceeding-Column-Width-2026';
        expect(find.text(longName), findsOneWidget);
        final longNameText = tester.widget<Text>(find.text(longName));
        expect(longNameText.overflow, TextOverflow.ellipsis);
        expect(tester.takeException(), isNull);

        // Cmd-F is the desktop search shortcut; typing a long name filters
        // without moving or losing keyboard focus.
        final semantics = tester.ensureSemantics();
        await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.keyF);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
        await tester.pump();
        expect(search.focusNode!.hasFocus, isTrue);
        await tester.enterText(searchFinder, 'Storage-NAS');
        await tester.pumpAndSettle();
        expect(find.text(longName), findsOneWidget);
        expect(find.text('direct-laptop'), findsNothing);
        await tester.tap(find.byKey(const Key('nodes-search-clear')));
        await tester.pumpAndSettle();
        expect(find.text(longName), findsOneWidget);
        semantics.dispose();

        await saveUi06bScreenshot(
          tester,
          'ui25-devices-min-window-dark-en-long-names',
        );
        final copy = find.byKey(const Key('node-local-copy-ip'));
        expect(copy, findsOneWidget);
        await tester.tap(copy);
        await tester.pumpAndSettle();
        expect(clipboard.value, '10.20.0.10');

        // 200 percent narrow text must keep the compact hint, long-name row,
        // and copy action reachable without overflow.
        await tester.pumpWidget(const SizedBox.shrink());
        stores.dispose();
        final narrow = await _pumpNodes(
          tester,
          size: const Size(390, 844),
          language: 'zh-Hans',
          mobile: true,
          textScale: 2,
          backend: backend,
          longNames: true,
        );
        expect(tester.takeException(), isNull);
        final narrowSearch = tester.widget<TextField>(
          find.byKey(const Key('nodes-search-field')),
        );
        expect(
          narrowSearch.decoration!.hintText,
          AppStrings.fromCode('zh-Hans').nodesSearchPlaceholder,
        );
        expect(find.byKey(const Key('nodes-device-actions')), findsOneWidget);
        await tester.pumpWidget(const SizedBox.shrink());
        narrow.dispose();
      }, createHttpClient: (_) => _FakeWakeClient(backend));
    },
  );
  testWidgets(
    'UI24 nodes rows use the shared path indicator for every current and stale state',
    (tester) async {
      await HttpOverrides.runZoned(() async {
        final peers = _pathPeerFixtures();
        final en = AppStrings.fromCode('en-US');
        final desktop = await _pumpNodes(
          tester,
          size: const Size(1280, 800),
          language: 'en-US',
          backend: _WakeBackend(),
          peersOverride: peers,
        );
        final desktopExpected = <String, String>{
          'path-direct': en.p2pDirectLabel,
          'path-relay': en.relayChipLabel,
          'path-pending': en.pathPendingLabel,
          'path-probing': en.probing,
          'path-unknown': en.pathUnknownLabel,
        };
        for (final entry in desktopExpected.entries) {
          final row = find.byKey(Key('node-row-${entry.key}'));
          expect(row, findsOneWidget);
          expect(
            find.descendant(of: row, matching: find.byType(PeerPathIndicator)),
            findsOneWidget,
            reason: '${entry.key} must use the shared path indicator',
          );
          expect(
            find.descendant(of: row, matching: find.text(entry.value)),
            findsOneWidget,
          );
        }
        final offlineRow = find.byKey(const Key('node-row-path-offline'));
        expect(offlineRow, findsOneWidget);
        expect(
          find.descendant(
            of: offlineRow,
            matching: find.byType(PeerPathIndicator),
          ),
          findsNothing,
        );
        expect(
          find.descendant(of: offlineRow, matching: find.text(en.offline)),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
        desktop.dispose();

        final mobile = await _pumpNodes(
          tester,
          size: const Size(390, 844),
          language: 'en-US',
          mobile: true,
          backend: _WakeBackend(),
          peersOverride: peers,
        );
        final mobileExpected = <String, (PeerPathKind, String)>{
          'path-direct': (PeerPathKind.direct, en.p2pDirectLabel),
          'path-relay': (PeerPathKind.relay, en.relayChipLabel),
          'path-pending': (PeerPathKind.pending, en.pathPendingLabel),
          'path-probing': (PeerPathKind.probing, en.probing),
          'path-unknown': (PeerPathKind.unknown, en.pathUnknownLabel),
          'path-offline': (PeerPathKind.offline, en.offline),
        };
        final semantics = tester.ensureSemantics();
        for (final entry in mobileExpected.entries) {
          final row = find.byKey(Key('node-row-${entry.key}'));
          final path = find.byKey(Key('node-path-${entry.key}'));
          expect(row, findsOneWidget);
          expect(path, findsOneWidget);
          expect(
            find.descendant(of: row, matching: find.byType(PeerPathIndicator)),
            findsOneWidget,
            reason: '${entry.key} must use one shared path indicator',
          );
          final indicator = tester.widget<PeerPathIndicator>(path);
          expect(indicator.kind, entry.value.$1, reason: entry.key);
          expect(
            find.descendant(of: row, matching: find.text(entry.value.$2)),
            findsOneWidget,
          );
          final semanticsLabel = tester.getSemantics(path).label;
          expect(
            RegExp(RegExp.escape(entry.value.$2))
                .allMatches(semanticsLabel)
                .length,
            1,
            reason: '${entry.key} path must be announced exactly once',
          );
          expect(
            find.bySemanticsLabel(RegExp(RegExp.escape(entry.value.$2))),
            findsOneWidget,
            reason: '${entry.key} path semantics must stay in one row node',
          );
        }
        semantics.dispose();
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
        mobile.dispose();

        final stale = await _pumpNodes(
          tester,
          size: const Size(390, 844),
          language: 'en-US',
          mobile: true,
          backend: _WakeBackend(),
          peersOverride: peers,
          stale: true,
        );
        for (final id in ['path-direct', 'path-offline']) {
          final row = find.byKey(Key('node-row-$id'));
          final path = find.byKey(Key('node-path-$id'));
          expect(row, findsOneWidget, reason: id);
          expect(path, findsOneWidget, reason: id);
          final indicator = tester.widget<PeerPathIndicator>(path);
          expect(indicator.kind, PeerPathKind.stale, reason: id);
          expect(
            find.descendant(of: row, matching: find.text(en.stale)),
            findsOneWidget,
            reason: id,
          );
        }
        expect(
          find.text(en.p2pDirectLabel),
          findsNothing,
          reason: 'stale scope must not borrow a previous verified path',
        );
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
        stale.dispose();
      }, createHttpClient: (_) => _FakeWakeClient(_WakeBackend()));
    },
  );
}

class _Stores {
  _Stores(this.directory, this.settingsStore, this.statusStore);
  final Directory directory;
  final SettingsStore settingsStore;
  final StatusStore statusStore;
  void dispose() {
    statusStore.dispose();
    settingsStore.dispose();
    if (directory.existsSync()) directory.deleteSync(recursive: true);
  }
}

class _FakeDiagnosticsApi extends DiagnosticsApi {
  _FakeDiagnosticsApi(this.snapshot);
  final DiagnosticsSnapshot snapshot;
  @override
  Future<bool> fetchHealth(String diagnosticsUrl) async => true;
  @override
  Future<DiagnosticsSnapshot> fetchStatus(String diagnosticsUrl) async =>
      snapshot;
}

class _FakeWakeRequest {
  _FakeWakeRequest(this.method, this.uri);
  final String method;
  final Uri uri;
  final _FakeWakeHeaders headers = _FakeWakeHeaders();
  bool followRedirects = true;
  String body = '';
  void write(Object? value) => body += '$value';
  void abort() {}
}

class _FakeWakeHeaders implements HttpHeaders {
  @override
  void set(String name, Object value, {bool preserveHeaderCase = false}) {}
  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _FakeWakeResponse extends Stream<List<int>>
    implements HttpClientResponse {
  _FakeWakeResponse(this.statusCode, this.body);
  @override
  final int statusCode;
  final Map<String, dynamic> body;
  @override
  StreamSubscription<List<int>> listen(
    void Function(List<int>)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) => Stream<List<int>>.value(utf8.encode(jsonEncode(body))).listen(
    onData,
    onError: onError,
    onDone: onDone,
    cancelOnError: cancelOnError,
  );
  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _FakeWakeClient implements HttpClient {
  _FakeWakeClient(this.backend);
  final _WakeBackend backend;
  @override
  Duration? connectionTimeout;
  @override
  Future<HttpClientRequest> openUrl(String method, Uri uri) async {
    final request = _FakeWakeRequest(method, uri);
    backend.record(method, uri);
    return _FakeWakeHttpRequest(request, backend);
  }

  @override
  void close({bool force = false}) {}
  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _FakeWakeHttpRequest implements HttpClientRequest {
  _FakeWakeHttpRequest(this._request, this._backend);
  final _FakeWakeRequest _request;
  final _WakeBackend _backend;
  @override
  bool get followRedirects => _request.followRedirects;
  @override
  set followRedirects(bool value) => _request.followRedirects = value;
  @override
  HttpHeaders get headers => _request.headers;
  @override
  void write(Object? value) => _request.write(value);
  @override
  Future<HttpClientResponse> close() async =>
      _backend.response(_request.method, _request.uri);
  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

List<Map<String, dynamic>> _pathPeerFixtures() => [
  {
    'node_id': 'path-direct',
    'device_name': 'Alpha',
    'virtual_ip': '10.20.0.41',
    'online': true,
    'state': 'direct',
    'active_path': 'direct',
    'direct': {'last_success_age_ms': 0, 'latency_ms': 12},
    'relay': <String, dynamic>{},
  },
  {
    'node_id': 'path-relay',
    'device_name': 'Beta',
    'virtual_ip': '10.20.0.42',
    'online': true,
    'state': 'relay',
    'active_path': 'relay',
    'relay_confirmed_endpoint': 'relay.example:443',
    'relay_confirmed_generation': 3,
    'direct': <String, dynamic>{},
    'relay': {'last_success_age_ms': 0, 'latency_ms': 34},
  },
  {
    'node_id': 'path-pending',
    'device_name': 'Gamma',
    'virtual_ip': '10.20.0.43',
    'online': true,
    'state': 'idle',
    'active_path': null,
    'direct': <String, dynamic>{},
    'relay': <String, dynamic>{},
  },
  {
    'node_id': 'path-probing',
    'device_name': 'Delta',
    'virtual_ip': '10.20.0.44',
    'online': true,
    'state': 'probing',
    'active_path': null,
    'direct': <String, dynamic>{},
    'relay': <String, dynamic>{},
  },
  {
    'node_id': 'path-unknown',
    'device_name': 'Epsilon',
    'virtual_ip': '10.20.0.45',
    'online': true,
    'state': 'unknown',
    'active_path': null,
    'direct': <String, dynamic>{},
    'relay': <String, dynamic>{},
  },
  {
    'node_id': 'path-offline',
    'device_name': 'Zeta',
    'virtual_ip': '10.20.0.46',
    'online': false,
    'state': 'closed',
    'active_path': null,
    'direct': <String, dynamic>{},
    'relay': <String, dynamic>{},
  },
];

class _WakeRequestRecord {
  _WakeRequestRecord(this.method, this.uri);
  final String method;
  final Uri uri;
}

class _WakeBackend {
  final requests = <_WakeRequestRecord>[];
  int triggerCalls = 0;
  void record(String method, Uri uri) {
    requests.add(_WakeRequestRecord(method, uri));
  }

  HttpClientResponse response(String method, Uri uri) {
    if (uri.path.endsWith('/api/v1/nodes')) {
      return _FakeWakeResponse(HttpStatus.ok, {'nodes': []});
    }
    if (uri.path.endsWith('/wake-targets')) {
      return _FakeWakeResponse(HttpStatus.ok, {'targets': []});
    }
    if (method == 'POST' && uri.path.endsWith('/wake')) {
      triggerCalls++;
      return _FakeWakeResponse(HttpStatus.ok, {
        'id': 'job-1',
        'state': 'queued',
      });
    }
    return _FakeWakeResponse(HttpStatus.notFound, {
      'error_code': 'unsupported',
    });
  }
}

bool _focusWithin(WidgetTester tester, Finder ancestor) {
  final focused = FocusManager.instance.primaryFocus;
  if (focused == null) return false;
  final context = focused.context;
  if (context == null) return false;
  return find
      .descendant(
        of: ancestor,
        matching: find.byElementPredicate((e) => e == context),
      )
      .evaluate()
      .isNotEmpty;
}

Future<_Stores> _pumpNodes(
  WidgetTester tester, {
  required Size size,
  required String language,
  required _WakeBackend backend,
  String authToken = 'token',
  bool dark = false,
  bool mobile = false,
  double textScale = 1,
  bool longNames = false,
  List<Map<String, dynamic>>? peersOverride,
  bool stale = false,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final snapshot = (await tester.runAsync(() async {
    final raw = jsonDecode(
      await File('test/fixtures/status_connected.json').readAsString(),
    ) as Map<String, dynamic>;
    if (longNames) {
      final peers = raw['peers'] as List<dynamic>;
      for (final peer in peers.cast<Map<String, dynamic>>()) {
        if (peer['node_id'] == 'peer-direct-001') {
          peer['device_name'] = 'Storage-NAS-Office-Backup-Archive-Long-Hostname-Exceeding-Column-Width-2026';
        } else if (peer['node_id'] == 'peer-relay-002') {
          peer['device_name'] = '会议演示超长名称的工作站发布网络-2026-12-26-远端中继节点';
        }
      }
    }
    if (peersOverride != null) raw['peers'] = peersOverride;
    return DiagnosticsSnapshot.fromJson(raw);
  }))!;
  final stores = (await tester.runAsync(() async {
    final directory = await Directory.systemTemp.createTemp('p2wlan-ui-d-');
    final settings = SettingsStore(
      settingsFile: File('${directory.path}/settings.json'),
      tokenRepository: InMemorySecureTokenRepository(),
      resolveSystemLanguageCode: () => language,
    );
    await settings.load();
    await settings.updateSettings(
      settings.settings.copyWith(
        controlServer: 'https://control.example.com',
        authToken: authToken,
        languageCode: language,
        deviceName: longNames
            ? 'demo-workstation-with-a-long-device-name-for-narrow-window'
            : 'demo-workstation',
      ),
    );
    final status = StatusStore(
      settingsStore: settings,
      diagnosticsApi: _FakeDiagnosticsApi(snapshot),
      autoRefreshInterval: const Duration(minutes: 5),
      enableFreshnessTimer: stale,
      maxSnapshotAge: const Duration(milliseconds: 100),
      enableEventPolling: false,
    );
    return _Stores(directory, settings, status);
  }))!;
  await stores.statusStore.refresh();
  if (stale) await tester.pump(const Duration(milliseconds: 400));
  final theme = (dark ? AppTheme.darkTheme : AppTheme.lightTheme).copyWith(
    platform: mobile ? TargetPlatform.android : TargetPlatform.macOS,
  );
  await tester.pumpWidget(
    MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: theme,
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(
          textScaler: TextScaler.linear(textScale),
          disableAnimations: true,
        ),
        child: child!,
      ),
      home: AppStringsScope(
        strings: AppStrings.fromCode(language),
        child: ScaffoldMessenger(
          child: Scaffold(
            body: NodesPage(
              settingsStore: stores.settingsStore,
              statusStore: stores.statusStore,
              capabilities: PlatformCapabilities.fromPlatform(
                mobile ? 'android' : 'macos',
              ),
            ),
          ),
        ),
      ),
    ),
  );
  if (stale) {
    await tester.pump();
  } else {
    await tester.pumpAndSettle();
  }
  return stores;
}

class _Clipboard {
  String? value;
}

_Clipboard _installClipboard(WidgetTester tester) {
  final clipboard = _Clipboard();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
    if (call.method == 'Clipboard.setData') {
      clipboard.value = (call.arguments as Map)['text'] as String?;
    }
    return null;
  });
  addTearDown(
    () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
  );
  return clipboard;
}
