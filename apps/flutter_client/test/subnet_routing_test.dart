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
  String gateway = 'gw',
  bool includeGateway = true,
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
    if (includeGateway)
      {'node_id': gateway, 'device_name': name, 'online': online},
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

  test('longest canonical private prefixes stay valid and overlong or invalid ones stay non-active', () {
    for (final prefix in [
      '192.168.255.255/32',
      '172.31.255.255/32',
      '10.255.255.255/32',
    ]) {
      final snapshot = _snapshot({..._active, 'prefix': prefix});
      expect(
        snapshot.subnetRouting?.state,
        SubnetRoutingState.active,
        reason: prefix,
      );
      expect(snapshot.subnetRouting?.prefix, prefix);
    }
    for (final prefix in [
      '192.168.255.255/33',
      '192.168.255.255/032',
      '192.168.255.255/32 ',
      '192.168.256.0/24',
      '172.15.0.0/16',
      '192.167.0.0/16',
      '192.168.255.255',
    ]) {
      expect(
        _snapshot({..._active, 'prefix': prefix}).subnetRouting?.state,
        SubnetRoutingState.stale,
        reason: prefix,
      );
    }
  });

  testWidgets(
    'route loss with an online gateway is unavailable, never a false gateway-offline claim',
    (tester) async {
      await _show(
        tester,
        _snapshot({..._active, 'state': 'stale', 'reason': 'gateway_offline'}),
      );
      expect(
        tester.widget<StatusBadge>(find.byType(StatusBadge)).tone,
        StatusTone.warn,
      );
      expect(find.text('Route unavailable'), findsOneWidget);
      expect(find.textContaining('gateway is offline'), findsNothing);
      expect(find.textContaining('is online'), findsOneWidget);
      expect(
        find.textContaining('subnet route is unavailable'),
        findsOneWidget,
      );
      expect(find.text(_prefix), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());

      await _show(
        tester,
        _snapshot({
          ..._active,
          'state': 'stale',
          'reason': 'gateway_offline',
        }, includeGateway: false),
      );
      expect(find.textContaining('gateway is offline'), findsNothing);
      expect(
        find.textContaining(
          'Could not confirm the gateway or its subnet route',
        ),
        findsOneWidget,
      );
      expect(find.text(_prefix), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());

      await _show(
        tester,
        _snapshot({
          ..._active,
          'state': 'stale',
          'reason': 'gateway_offline',
          'role': 'gateway',
          'gateway_device_id': 'local',
        }),
      );
      expect(find.textContaining('gateway is offline'), findsNothing);
      expect(
        find.textContaining(
          'This device is the gateway, but Control did not confirm its published subnet lease',
        ),
        findsOneWidget,
      );
      await tester.pumpWidget(const SizedBox.shrink());

      await _show(
        tester,
        _snapshot({
          ..._active,
          'state': 'stale',
          'reason': 'gateway_offline',
        }, online: false),
      );
      expect(find.textContaining('gateway is offline'), findsOneWidget);
      expect(find.text('Route unavailable'), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());

      await _show(tester, _snapshot({..._active, 'state': 'offline'}));
      expect(find.textContaining('gateway is offline'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'waiting feedback distinguishes local device session and gateway publishing',
    (tester) async {
      await _show(
        tester,
        _snapshot({
          ..._active,
          'state': 'waiting',
          'reason': 'device_session_required',
          'role': 'gateway',
          'gateway_device_id': 'local',
        }),
      );
      expect(
        find.textContaining('Waiting for this device\'s network session'),
        findsOneWidget,
      );
      expect(
        find.textContaining('gateway is online and sharing'),
        findsNothing,
      );
      await tester.pumpWidget(const SizedBox.shrink());

      await _show(
        tester,
        _snapshot({
          ..._active,
          'state': 'waiting',
          'reason': null,
          'role': 'gateway',
          'gateway_device_id': 'local',
        }),
      );
      expect(
        find.textContaining('Waiting to publish this subnet'),
        findsOneWidget,
      );
      expect(
        find.textContaining('gateway is online and sharing'),
        findsNothing,
      );
      await tester.pumpWidget(const SizedBox.shrink());

      await _show(
        tester,
        _snapshot({..._active, 'state': 'waiting', 'reason': null}),
      );
      expect(find.textContaining('Waiting for the route'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'reason-specific failures do not mislabel Control, session, conflict, or interface causes',
    (tester) async {
      for (final (state, reason, expected, forbidden) in [
        (
          'permission_error',
          'subnet_insecure_control',
          'HTTPS',
          'management permissions',
        ),
        ('stale', 'subnet_insecure_control', 'HTTPS', 'could not be verified'),
        (
          'permission_error',
          'subnet_forbidden',
          'personal-network device session',
          'management permissions',
        ),
        (
          'permission_error',
          'subnet_invalid_session',
          'device session is invalid',
          'management permissions',
        ),
        (
          'permission_error',
          'device_session_required',
          'device session is invalid',
          'management permissions',
        ),
        (
          'permission_error',
          'subnet_lan_not_connected',
          'gateway LAN interface',
          'management permissions',
        ),
        (
          'stale',
          'subnet_unsupported',
          'Control does not support subnet route leases',
          'could not be verified',
        ),
        (
          'stale',
          'subnet_invalid_catalog',
          'invalid subnet route catalog',
          'could not be verified',
        ),
        (
          'conflict',
          'invalid_gateway',
          'gateway device ID is invalid',
          'overlaps another network',
        ),
        (
          'conflict',
          'invalid_prefix',
          'subnet prefix is invalid',
          'overlaps another network',
        ),
        (
          'conflict',
          'subnet_conflict',
          'subnet limit',
          'overlaps another network',
        ),
        (
          'permission_error',
          'raw-private-reason',
          'management permissions',
          'raw-private-reason',
        ),
        (
          'stale',
          'raw-private-reason',
          'could not be verified',
          'raw-private-reason',
        ),
        (
          'conflict',
          'raw-private-reason',
          'overlaps another network',
          'raw-private-reason',
        ),
      ]) {
        await _show(
          tester,
          _snapshot({..._active, 'state': state, 'reason': reason}),
          language: AppLanguage.english,
        );
        expect(
          find.textContaining(expected),
          findsOneWidget,
          reason: '$state/$reason',
        );
        expect(
          find.textContaining(forbidden),
          findsNothing,
          reason: '$state/$reason',
        );
        expect(
          find.textContaining('raw-private-reason'),
          findsNothing,
          reason: '$state/$reason',
        );
      }
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'active copy states route/lease state without claiming verified end-to-end reachability',
    (tester) async {
      await _show(tester, _snapshot(_active));
      expect(find.text('Active'), findsOneWidget);
      expect(find.textContaining('Home router'), findsOneWidget);
      expect(
        find.textContaining('End-to-end reachability is not verified'),
        findsOneWidget,
      );
      expect(
        find.textContaining(
          'depends on the gateway LAN, firewall, and target service',
        ),
        findsOneWidget,
      );
      await tester.pumpWidget(const SizedBox.shrink());

      await _show(
        tester,
        _snapshot({
          ..._active,
          'role': 'gateway',
          'gateway_device_id': 'local',
        }),
      );
      expect(find.textContaining('This device is the gateway'), findsOneWidget);
      expect(
        find.textContaining('End-to-end LAN reachability is not verified'),
        findsOneWidget,
      );
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'gateway switching, disconnect, reconnect, and superseded timers stay truthful',
    (tester) async {
      await _show(
        tester,
        _snapshot({..._active, 'remaining_seconds': 1}, name: 'Home router'),
      );
      expect(find.text('Active'), findsOneWidget);
      expect(find.textContaining('Home router'), findsOneWidget);
      await tester.pump(const Duration(milliseconds: 400));

      await _show(
        tester,
        _snapshot(
          {..._active, 'gateway_device_id': 'gw2', 'remaining_seconds': 2},
          gateway: 'gw2',
          name: 'Office router',
        ),
      );
      await tester.pump(const Duration(milliseconds: 700));
      expect(find.text('Active'), findsOneWidget);
      expect(find.textContaining('Office router'), findsOneWidget);
      expect(find.textContaining('Home router'), findsNothing);

      await _show(
        tester,
        _snapshot(
          {..._active, 'gateway_device_id': 'gw2', 'remaining_seconds': 20},
          gateway: 'gw2',
          name: 'Office router',
          online: false,
        ),
      );
      expect(find.text('Offline'), findsOneWidget);
      expect(find.textContaining('gateway is offline'), findsOneWidget);
      expect(find.text(_prefix), findsNothing);
      expect(find.textContaining('Office router'), findsNothing);

      await _show(
        tester,
        _snapshot(
          {..._active, 'gateway_device_id': 'gw2', 'remaining_seconds': 1},
          gateway: 'gw2',
          name: 'Office router',
        ),
      );
      expect(find.text('Active'), findsOneWidget);
      expect(find.text(_prefix), findsOneWidget);
      expect(find.textContaining('Office router'), findsOneWidget);
      await tester.pump(const Duration(seconds: 2));
      expect(find.textContaining('could not be verified'), findsOneWidget);
      expect(find.text(_prefix), findsNothing);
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
            _snapshot({
              ..._active,
              'state': state,
              'prefix': '192.168.255.255/32',
            }, name: 'A' * 80),
            language: lang,
            dark: dark,
            scale: 2,
          );
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull, reason: '$lang $dark $state');
          expect(find.text(s.subnetRouting), findsOneWidget);
          if (state == 'active' || state == 'conflict') {
            expect(
              find.text('192.168.255.255/32'),
              findsOneWidget,
              reason: '$lang $dark $state',
            );
          } else {
            expect(
              find.text('192.168.255.255/32'),
              findsNothing,
              reason: '$lang $dark $state',
            );
          }
          if (state == 'active') {
            expect(find.textContaining('A' * 80), findsOneWidget);
          }
        }
      }
    }
  });
}
