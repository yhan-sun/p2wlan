import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:p2wlan_flutter_client/app/app_strings.dart';
import 'package:p2wlan_flutter_client/app/app_theme.dart';
import 'package:p2wlan_flutter_client/core/api/diagnostics_api.dart';
import 'package:p2wlan_flutter_client/core/capabilities/platform_capabilities.dart';
import 'package:p2wlan_flutter_client/core/models/diagnostics_models.dart';
import 'package:p2wlan_flutter_client/core/presentation/network_overview.dart';
import 'package:p2wlan_flutter_client/core/rooms/parallel_rooms.dart';
import 'package:p2wlan_flutter_client/core/security/secure_token_repository.dart';
import 'package:p2wlan_flutter_client/core/state/settings_store.dart';
import 'package:p2wlan_flutter_client/core/state/status_store.dart';
import 'package:p2wlan_flutter_client/features/dashboard/dashboard_page.dart';
import 'package:p2wlan_flutter_client/shared/widgets/desktop_card.dart';

const _token = 'a.eyJ1c2VyX2lkIjoiZGVtby11c2VyIn0.b';

class _DStatus extends StatusStore {
  _DStatus(SettingsStore settings)
    : super(
        settingsStore: settings,
        parallelRooms: ParallelRooms(
          readSettings: () => settings.settings,
          runtimeFactory: (_) => throw UnimplementedError('synthetic only'),
          supported: false,
          refreshInterval: Duration.zero,
        ),
        diagnosticsApi: DiagnosticsApi(),
        enableEventPolling: false,
        enableFreshnessTimer: false,
      );

  DiagnosticsSnapshot? primary;
  DateTime? sampledAt;
  DateTime? sampledFrom;
  Map<String, PeerTransferRate> rates = const {};

  void setPrimary(DiagnosticsSnapshot? snapshot) {
    primary = snapshot;
    notifyListeners();
  }

  void pushSample({
    required DateTime start,
    required DateTime at,
    required int upload,
    required int download,
    required List<String> peerIds,
  }) {
    sampledFrom = start;
    sampledAt = at;
    rates = {
      for (final id in peerIds)
        id: PeerTransferRate(
          uploadBytesPerSecond: upload,
          downloadBytesPerSecond: download,
        ),
    };
    notifyListeners();
  }

  void clearRates() {
    rates = const {};
    notifyListeners();
  }

  @override
  DiagnosticsSnapshot? get snapshot => primary;
  @override
  bool get healthReachable => primary != null;
  @override
  bool get daemonReachable => primary != null;
  @override
  bool get statusReachable => primary != null;
  @override
  DateTime? get peerTransferSampleAt => sampledAt;
  @override
  DateTime? get peerTransferIntervalStartAt => sampledFrom;
  @override
  Map<String, PeerTransferRate> get peerDirectionalTransferRates =>
      Map.unmodifiable(rates);
  @override
  Map<String, int> get peerTransferRatesBytesPerSecond => Map.unmodifiable({
    for (final entry in rates.entries)
      entry.key:
          entry.value.uploadBytesPerSecond + entry.value.downloadBytesPerSecond,
  });
}

class _Fixture {
  _Fixture(this.dir, this.settings, this.status, this.peerIds);
  final Directory dir;
  final SettingsStore settings;
  final _DStatus status;
  final List<String> peerIds;

  void dispose() {
    status.dispose();
    settings.dispose();
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  }
}

Future<_Fixture> _fixture(WidgetTester tester, {bool withPeers = false}) async {
  final dir = (await tester.runAsync(
    () => Directory.systemTemp.createTemp('compact-d-dashboard-'),
  ))!;
  final settings = SettingsStore(
    settingsFile: File('${dir.path}/settings.json'),
    tokenRepository: InMemorySecureTokenRepository(),
  );
  await tester.runAsync(settings.load);
  await tester.runAsync(
    () => settings.updateSettings(
      settings.settings.copyWith(
        controlServer: 'https://control.example.com',
        languageCode: 'en',
        authToken: _token,
        deviceName: 'demo-workstation',
        onboardingCompleted: true,
      ),
    ),
  );
  final raw = jsonDecode(
    File('test/fixtures/status_connected.json').readAsStringSync(),
  ) as Map<String, dynamic>;
  raw['node_id'] = 'compact-local';
  raw['network_id'] = 'default';
  raw['virtual_ip'] = '10.20.0.10';
  final template = (raw['peers'] as List).cast<Map<String, dynamic>>();
  final air = Map<String, dynamic>.from(template[0])
    ..['node_id'] = 'peer-air'
    ..['device_name'] = 'P2WLAN Air'
    ..['virtual_ip'] = '10.20.0.11';
  final mini = Map<String, dynamic>.from(template[1])
    ..['node_id'] = 'peer-mini'
    ..['device_name'] = 'P2WLAN Mini'
    ..['virtual_ip'] = '10.20.0.12';
  raw['peers'] = withPeers ? [air, mini] : <Map<String, dynamic>>[];
  raw['stats'] = {
    ...(raw['stats'] as Map<String, dynamic>),
    'total_peers': withPeers ? 2 : 0,
    'direct_connections': withPeers ? 1 : 0,
    'relay_connections': withPeers ? 1 : 0,
    'total_bytes_sent': withPeers ? 16248 : 0,
    'total_bytes_received': withPeers ? 27428 : 0,
  };
  final status = _DStatus(settings)
    ..primary = DiagnosticsSnapshot.fromJson(raw);
  final fixture = _Fixture(
    dir,
    settings,
    status,
    withPeers ? const ['peer-air', 'peer-mini'] : const [],
  );
  addTearDown(fixture.dispose);
  return fixture;
}

Future<void> _pumpDashboard(
  WidgetTester tester,
  _Fixture fixture, {
  required bool desktop,
  Size size = const Size(1280, 900),
  double textScale = 1,
  bool disableAnimations = false,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final platform = desktop ? TargetPlatform.macOS : TargetPlatform.android;
  final theme = (desktop ? AppTheme.lightTheme : AppTheme.lightTheme).copyWith(
    platform: platform,
  );
  await tester.pumpWidget(
    MaterialApp(
      theme: theme,
      home: Builder(
        builder: (context) => MediaQuery(
          data: MediaQuery.of(context).copyWith(
            size: size,
            textScaler: TextScaler.linear(textScale),
            disableAnimations: disableAnimations,
          ),
          child: AppStringsScope(
            strings: AppStrings.fromCode('en'),
            child: Scaffold(
              body: DashboardPage(
                settingsStore: fixture.settings,
                statusStore: fixture.status,
                capabilities: PlatformCapabilities.fromPlatform(
                  desktop ? 'macos' : 'android',
                ),
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 150));
  await tester.pumpAndSettle();
}

Finder _activityState() => find.byWidgetPredicate(
  (widget) =>
      widget.key is ValueKey<String> &&
      (widget.key! as ValueKey<String>).value.startsWith(
        'home-activity-state-',
      ),
);

void main() {
  testWidgets(
    'compact desktop devices section is flat and one-line when empty',
    (tester) async {
      var opened = 0;
      final fixture = await _fixture(tester, withPeers: true);
      final peers = NetworkOverview.read(fixture.status).scopes.single.peers;
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.lightTheme,
          home: AppStringsScope(
            strings: AppStrings.fromCode('en'),
            child: Scaffold(
              body: HomeDevicesSection(
                peers: const [],
                rows: const [],
                summaryTitle: '0 online · 0 paths confirmed',
                summaryDetail: null,
                onOpenDevices: () => opened++,
                hasCurrentData: true,
                hasLastKnownDevices: false,
                scopePicker: null,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('home-devices-panel')), findsOneWidget);
      expect(find.byKey(const Key('home-device-empty')), findsOneWidget);
      expect(find.text('No other devices online'), findsOneWidget);
      expect(
        find.text('Devices appear here when they come online.'),
        findsNothing,
      );
      expect(find.textContaining('Invite another device'), findsNothing);
      expect(find.byType(DesktopCard), findsNothing);
      expect(find.byKey(const Key('home-view-all-devices')), findsOneWidget);
      await tester.tap(find.byKey(const Key('home-view-all-devices')));
      expect(opened, 1);
      expect(
        tester.getSize(find.byType(HomeDevicesSection)).height,
        lessThan(360),
        reason: 'guided empty state replaces the old one-line hint without adding rows',
      );
      expect(find.textContaining('row-'), findsNothing);
      expect(tester.takeException(), isNull);

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.lightTheme,
          home: AppStringsScope(
            strings: AppStrings.fromCode('en'),
            child: Scaffold(
              body: HomeDevicesSection(
                peers: peers,
                rows: [for (var i = 0; i < peers.length; i++) Text('row-$i')],
                summaryTitle: '2 online · 2 paths confirmed',
                summaryDetail: null,
                onOpenDevices: () => opened++,
                hasCurrentData: true,
                hasLastKnownDevices: false,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('home-device-empty')), findsNothing);
      expect(
        find.byKey(const Key('home-device-summary-title')),
        findsOneWidget,
      );
      expect(find.text('row-0'), findsOneWidget);
      expect(find.text('row-1'), findsOneWidget);
      expect(find.byType(DesktopCard), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('compact mobile lower sections are flat with one empty hint', (
    tester,
  ) async {
    final fixture = await _fixture(tester, withPeers: false);
    await _pumpDashboard(
      tester,
      fixture,
      desktop: false,
      size: const Size(390, 844),
    );
    expect(find.byKey(const Key('home-device-empty')), findsOneWidget);
    expect(find.text('No other devices online'), findsOneWidget);
    expect(find.textContaining('Invite another device'), findsNothing);
    expect(find.byKey(const Key('home-room-action')), findsNothing);
    final details = tester.widget<ExpansionTile>(
      find.byKey(const Key('home-connection-details')),
    );
    final shape = details.shape! as RoundedRectangleBorder;
    expect(shape.side, BorderSide.none);
    expect(details.backgroundColor, Colors.transparent);
    expect(details.collapsedBackgroundColor, Colors.transparent);
    expect(
      find.ancestor(
        of: find.byKey(const Key('home-device-empty')),
        matching: find.byType(DesktopCard),
      ),
      findsNothing,
    );
    // Empty traffic area is collapsed; status and totals remain.
    expect(find.byKey(const Key('home-activity-pending')), findsOneWidget);
    expect(find.byKey(const Key('home-activity-plot')), findsNothing);
    expect(find.text('0 B'), findsNWidgets(3));
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'compact desktop diagnostics is flat and does not repeat empty hint',
    (tester) async {
      final fixture = await _fixture(tester, withPeers: false);
      await _pumpDashboard(tester, fixture, desktop: true);
      final details = tester.widget<ExpansionTile>(
        find.byKey(const Key('home-connection-details')),
      );
      expect((details.shape! as RoundedRectangleBorder).side, BorderSide.none);
      expect(
        (details.collapsedShape! as RoundedRectangleBorder).side,
        BorderSide.none,
      );
      expect(details.backgroundColor, Colors.transparent);
      expect(details.collapsedBackgroundColor, Colors.transparent);
      final summary = tester.widget<Text>(
        find.byKey(const Key('home-connection-details-summary')),
      );
      expect(summary.data, 'Control server normal');
      expect(summary.data, isNot('No other devices online'));
      expect(
        find.ancestor(
          of: find.byKey(const Key('home-connection-details')),
          matching: find.byType(DesktopCard),
        ),
        findsNothing,
      );
      await tester.tap(find.byKey(const Key('home-connection-details')));
      await tester.pumpAndSettle();
      expect(details.controller!.isExpanded, isTrue);
      expect(find.text('Control server'), findsOneWidget);
      expect(find.text('NAT type'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'compact traffic collapses empty chart and keeps history height stable',
    (tester) async {
      final fixture = await _fixture(tester, withPeers: true);
      await _pumpDashboard(tester, fixture, desktop: true);
      final panel = find.byKey(const Key('home-traffic-panel'));
      expect(find.byKey(const Key('home-activity-plot')), findsNothing);
      expect(find.byKey(const Key('home-activity-pending')), findsOneWidget);
      final collapsedHeight = tester.getSize(_activityState()).height;
      expect(
        collapsedHeight,
        lessThan(56),
        reason: 'no samples collapse the former 100px empty plot',
      );

      final base = DateTime.utc(2026, 1, 1, 12, 0, 0);
      fixture.status.pushSample(
        start: base,
        at: base.add(const Duration(seconds: 10)),
        upload: 2400,
        download: 3600,
        peerIds: fixture.peerIds,
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 320));
      await tester.pumpAndSettle();
      final plot = find.byKey(const Key('home-activity-plot'));
      expect(plot, findsOneWidget);
      expect(tester.getSize(plot).height, 114);
      final measuredHeight = tester.getSize(_activityState()).height;
      final measuredTop = tester.getTopLeft(panel).dy;
      expect(measuredHeight, greaterThan(collapsedHeight));

      // Remove live rates while history remains: chart and counters keep their
      // geometry, and only the status updates.
      fixture.status.clearRates();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(plot, findsOneWidget);
      expect(find.byKey(const Key('home-activity-pending')), findsOneWidget);
      expect(
        tester.getSize(_activityState()).height,
        closeTo(measuredHeight, 0.1),
      );
      expect(tester.getTopLeft(panel).dy, closeTo(measuredTop, 0.1));

      // Unchanged polling keeps the same height; no jump on refresh.
      fixture.status.setPrimary(fixture.status.primary);
      await tester.pump();
      expect(
        tester.getSize(_activityState()).height,
        closeTo(measuredHeight, 0.1),
      );
      expect(tester.getTopLeft(panel).dy, closeTo(measuredTop, 0.1));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'compact chart reduced motion renders the settled frame immediately',
    (tester) async {
      final fixture = await _fixture(tester, withPeers: true);
      await _pumpDashboard(
        tester,
        fixture,
        desktop: true,
        disableAnimations: true,
      );
      final base = DateTime.utc(2026, 1, 1, 12, 0, 0);
      fixture.status.pushSample(
        start: base,
        at: base.add(const Duration(seconds: 10)),
        upload: 2400,
        download: 3600,
        peerIds: fixture.peerIds,
      );
      await tester.pump();
      final plot = find.byKey(const Key('home-activity-plot'));
      expect(plot, findsOneWidget);
      final painter = tester.widget<CustomPaint>(plot).painter as dynamic;
      expect((painter.animation as Animation<double>).value, 1.0);
      expect(tester.takeException(), isNull);
    },
  );
}
