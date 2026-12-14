import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:p2wlan_flutter_client/app/app_strings.dart';
import 'package:p2wlan_flutter_client/app/app_theme.dart';
import 'package:p2wlan_flutter_client/core/api/diagnostics_api.dart';
import 'package:p2wlan_flutter_client/core/capabilities/platform_capabilities.dart';
import 'package:p2wlan_flutter_client/core/models/diagnostics_models.dart';
import 'package:p2wlan_flutter_client/core/state/settings_store.dart';
import 'package:p2wlan_flutter_client/core/state/status_store.dart';
import 'package:p2wlan_flutter_client/features/diagnostics/diagnostics/subnet_routing_panel.dart';
import 'package:p2wlan_flutter_client/features/diagnostics/diagnostics_page.dart';
import 'package:p2wlan_flutter_client/shared/widgets/status_badge.dart';

const _prefix = '192.168.50.0/24';
const _active = {
  'state': 'active',
  'role': 'client',
  'prefix': _prefix,
  'gateway_device_id': 'gw',
  'remaining_seconds': 20,
};

DiagnosticsSnapshot _snapshot(
  Object? route, {
  String network = 'default',
  bool stale = false,
  bool online = true,
  bool authorized = true,
  String name = 'Home router',
}) => DiagnosticsSnapshot.fromJson({
  'network_id': network,
  'node_id': 'local',
  'virtual_ip': '10.20.0.1',
  'peer_snapshot_stale': stale,
  'subnet_routing': ?route,
  'health': {
    'status': 'healthy',
    'control_connected': true,
    'device_lease_healthy': authorized,
  },
  'peers': [
    {'node_id': 'gw', 'device_name': name, 'online': online},
  ],
});

class _Store extends StatusStore {
  _Store(SettingsStore settings)
    : super(
        settingsStore: settings,
        diagnosticsApi: DiagnosticsApi(),
        enableEventPolling: false,
      );
  DiagnosticsSnapshot? sample;
  bool timedOut = false;
  @override
  DiagnosticsSnapshot? get snapshot => sample;
  @override
  bool get healthReachable => true;
  @override
  bool get statusSnapshotTimedOut => timedOut;

  void update(DiagnosticsSnapshot? value) {
    sample = value;
    notifyListeners();
  }
}

Future<void> _show(
  WidgetTester tester,
  DiagnosticsSnapshot snapshot, {
  bool stale = false,
  AppLanguage language = AppLanguage.english,
  bool dark = false,
  double scale = 1,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      theme: dark ? AppTheme.darkTheme : AppTheme.lightTheme,
      home: AppStringsScope(
        strings: AppStrings(language),
        child: Scaffold(
          body: MediaQuery(
            data: MediaQueryData(textScaler: TextScaler.linear(scale)),
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(16),
              child: SubnetRoutingPanel(snapshot: snapshot, stale: stale),
            ),
          ),
        ),
      ),
    ),
  );
}

void main() {
  test('no personal subnet in legacy or non-personal snapshots', () {
    for (final value in [null, false, 'active', <Object>[]]) {
      expect(_snapshot(value).subnetRouting, isNull);
    }
    for (final network in ['', 'room-test', 'custom']) {
      expect(_snapshot(_active, network: network).subnetRouting, isNull);
    }
  });

  test('an advertisement or malformed decision is never active', () {
    for (final patch in <Map<String, Object?>>[
      {'prefix': '0.0.0.0/0'},
      {'prefix': '192.168.1.1/24'},
      {'prefix': 'example.com'},
      {'prefix': '8.8.8.8/32'},
      {'prefix': '::/0'},
      {'prefix': 123},
      {'state': 'advertised'},
      {'state': null},
      {'role': null},
      {'role': 'new-role'},
      {'gateway_device_id': '  '},
      {'remaining_seconds': -1},
      {'remaining_seconds': 31},
      {'remaining_seconds': '5'},
      {'remaining_seconds': 0.5},
      {'remaining_seconds': null},
    ]) {
      final snapshot = _snapshot({..._active, ...patch});
      expect(
        snapshot.subnetRouting?.state,
        SubnetRoutingState.stale,
        reason: '$patch',
      );
    }
  });

  testWidgets('Advanced uses the scoped payload, not the overlay health', (
    tester,
  ) async {
    final settings = SettingsStore();
    final store = _Store(settings);
    addTearDown(settings.dispose);
    addTearDown(store.dispose);
    store.update(_snapshot(_active));
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: DiagnosticsPage(
            statusStore: store,
            capabilities: PlatformCapabilities.fromPlatform('fuchsia'),
          ),
        ),
      ),
    );
    const panel = Key('diagnostics-subnet-routing');
    expect(find.byKey(panel), findsNothing);
    final disclosure = find.byKey(const Key('diagnostics-advanced'));
    await tester.ensureVisible(disclosure);
    await tester.pumpAndSettle();
    await tester.tap(disclosure);
    await tester.pumpAndSettle();
    expect(find.byKey(panel), findsOneWidget);
    expect(find.text(_prefix), findsOneWidget);
    expect(find.textContaining('Home router'), findsOneWidget);
    store.timedOut = true;
    store.update(store.sample);
    await tester.pump();
    expect(find.text(_prefix), findsNothing);
    expect(find.textContaining('could not be verified'), findsOneWidget);
    store.update(_snapshot(null));
    await tester.pump();
    expect(find.byKey(panel), findsNothing);
    store.update(_snapshot(_active, network: 'room-test'));
    await tester.pump();
    expect(find.byKey(panel), findsNothing);
  });

  testWidgets(
    'leases expire even without polling, superseded timers cannot downgrade a new decision',
    (tester) async {
      await _show(tester, _snapshot({..._active, 'remaining_seconds': 1}));
      expect(find.text('Active'), findsOneWidget);
      await tester.pump(const Duration(milliseconds: 500));
      await _show(tester, _snapshot({..._active, 'remaining_seconds': 2}));
      await tester.pump(const Duration(milliseconds: 700));
      expect(find.text('Active'), findsOneWidget);
      await tester.pump(const Duration(seconds: 2));
      expect(find.textContaining('could not be verified'), findsOneWidget);
      expect(find.text(_prefix), findsNothing);
      expect(find.textContaining('Home router'), findsNothing);
    },
  );

  testWidgets(
    'no green status or address left on stale, absent, or offline gateway',
    (tester) async {
      for (final (snapshot, stale) in [
        (_snapshot(_active), true),
        (_snapshot(_active, stale: true), false),
        (_snapshot(_active, authorized: false), false),
        (_snapshot({..._active, 'gateway_device_id': 'missing'}), false),
        (_snapshot({..._active, 'role': 'gateway'}), false),
        (_snapshot(_active, online: false), false),
      ]) {
        await _show(tester, snapshot, stale: stale);
        expect(
          tester.widget<StatusBadge>(find.byType(StatusBadge)).tone,
          StatusTone.warn,
        );
        expect(find.text(_prefix), findsNothing);
        expect(find.textContaining('Home router'), findsNothing);
      }
      expect(find.textContaining('gateway is offline'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'each denial explains the next step without printing raw reason strings',
    (tester) async {
      for (final (state, reason, expected) in [
        ('off', '', 'routing is off'),
        ('unsupported', '', 'does not support'),
        ('waiting', '', 'Waiting for the route'),
        ('permission_error', '', 'management permissions'),
        ('waiting', 'gateway_offline', 'gateway is offline'),
        ('conflict', 'local_conflict', 'your local network'),
        ('conflict', 'vpn_conflict', 'Another VPN'),
        ('conflict', 'raw-private-reason', 'overlaps another network'),
      ]) {
        await _show(
          tester,
          _snapshot({..._active, 'state': state, 'reason': reason}),
        );
        expect(find.textContaining(expected), findsOneWidget);
        expect(find.textContaining('raw-private-reason'), findsNothing);
        expect(
          find.text(_prefix),
          state == 'conflict' ? findsOneWidget : findsNothing,
        );
        expect(
          tester.widget<StatusBadge>(find.byType(StatusBadge)).tone,
          isNot(StatusTone.good),
        );
      }
    },
  );

  testWidgets(
    'a local gateway publishes a single host without naming another peer',
    (tester) async {
      const host = '172.16.0.5/32';
      await _show(
        tester,
        _snapshot({
          ..._active,
          'role': 'gateway',
          'gateway_device_id': 'local',
          'prefix': host,
        }),
      );
      expect(find.text(host), findsOneWidget);
      expect(find.textContaining('This device is the gateway'), findsOneWidget);
      expect(find.textContaining('Home router'), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('five locales fit a narrow screen at 200% in light and dark', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 740);
    addTearDown(tester.view.reset);
    for (final lang in AppLanguage.values) {
      final s = AppStrings(lang);
      for (final dark in [false, true]) {
        for (final state in [
          'active',
          'conflict',
          'permission_error',
          'waiting',
          'offline',
          'unsupported',
          'off',
          'stale',
        ]) {
          await _show(
            tester,
            _snapshot({..._active, 'state': state}, name: 'A' * 80),
            language: lang,
            dark: dark,
            scale: 2,
          );
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull, reason: '$lang $dark $state');
          expect(find.text(s.subnetRouting), findsOneWidget);
          if (state == 'active') {
            expect(find.textContaining('A' * 80), findsOneWidget);
          }
        }
      }
    }
  });
}
