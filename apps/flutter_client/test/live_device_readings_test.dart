import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:p2wlan_flutter_client/core/api/diagnostics_api.dart';
import 'package:p2wlan_flutter_client/core/capabilities/platform_capabilities.dart';
import 'package:p2wlan_flutter_client/core/models/diagnostics_models.dart';
import 'package:p2wlan_flutter_client/core/state/settings_store.dart';
import 'package:p2wlan_flutter_client/core/state/status_store.dart';
import 'package:p2wlan_flutter_client/features/nodes/nodes_page.dart';
import 'package:p2wlan_flutter_client/shared/widgets/app_motion.dart';

void main() {
  for (final (platform, width, prefix) in [
    (TargetPlatform.android, 390.0, 'RTT '),
    (TargetPlatform.android, 700.0, ''),
    (TargetPlatform.macOS, 1140.0, ''),
  ]) {
    testWidgets(
      'Devices uses current readings and leaves stationary labels alone ($width)',
      (tester) async {
        final status = await _openDevices(
          tester,
          platform: platform,
          width: width,
        );
        final initial = '${prefix}22 ms';
        final next = '${prefix}35 ms';
        expect(_opacity(tester, initial), 1);
        expect(_reading('10.20.0.2'), findsNothing);
        if (platform == TargetPlatform.android) {
          expect(_opacity(tester, '24 KB/s'), 1);
        }

        status.publish(rtt: 35, rate: 34 * 1024 + 12);
        await tester.pump();
        expect(find.text(initial), findsNothing);
        expect(find.text(next), findsOneWidget);
        expect(_opacity(tester, next), lessThan(1));
        if (platform == TargetPlatform.android) {
          expect(find.text('24 KB/s'), findsNothing);
          expect(_opacity(tester, '34.0 KB/s'), lessThan(1));
        }
        await tester.pumpAndSettle();
        expect(_opacity(tester, next), 1);

        // A slightly different raw rate with the exact same formatted reading
        // must not restart the effect. Neither should the unchanged RTT.
        status.publish(rtt: 35, rate: 34 * 1024 + 13);
        await tester.pump();
        expect(_opacity(tester, next), 1);
        if (platform == TargetPlatform.android) {
          expect(_opacity(tester, '34.0 KB/s'), 1);
        }

        status.publish(rtt: 35, rate: 34 * 1024 + 13, stale: true);
        await tester.pump();
        expect(find.text(next), findsNothing);
        expect(find.byType(LiveReading), findsNothing);
        expect(tester.takeException(), isNull);
      },
    );
  }

  for (final reduce in [false, true]) {
    testWidgets(
      'device detail updates RTT, jitter and rate only (reduced motion=$reduce)',
      (tester) async {
        final status = await _openDevices(tester, reduceMotion: reduce);
        await tester.tap(find.byKey(const Key('node-row-live-peer')));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('peer-detail-connection-summary')),
          findsOneWidget,
        );
        expect(_opacity(tester, '22 ms'), 1);
        expect(_opacity(tester, '7 ms'), 1);
        expect(_opacity(tester, '24 KB/s'), 1);
        expect(_reading('10.20.0.2'), findsNothing);

        status.publish(rtt: 37, jitter: 12, rate: 40 * 1024);
        await tester.pump();
        expect(find.text('22 ms'), findsNothing);
        expect(find.text('7 ms'), findsNothing);
        expect(find.text('24 KB/s'), findsNothing);
        for (final value in ['37 ms', '12 ms', '40 KB/s']) {
          expect(find.text(value), findsOneWidget);
          expect(_opacity(tester, value), reduce ? 1 : lessThan(1));
        }
        await tester.pumpAndSettle();
        expect(_opacity(tester, '37 ms'), 1);
        expect(tester.takeException(), isNull);
      },
    );
  }
}

Finder _reading(String value) =>
    find.ancestor(of: find.text(value), matching: find.byType(LiveReading));

double _opacity(WidgetTester tester, String value) => tester
    .widget<Opacity>(
      find
          .descendant(of: _reading(value).first, matching: find.byType(Opacity))
          .first,
    )
    .opacity;

Future<_LiveStatus> _openDevices(
  WidgetTester tester, {
  TargetPlatform platform = TargetPlatform.android,
  double width = 390,
  bool reduceMotion = false,
}) async {
  tester.view.physicalSize = Size(width, 1000);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final settings = SettingsStore();
  final status = _LiveStatus(settings);
  addTearDown(settings.dispose);
  addTearDown(status.dispose);
  await tester.pumpWidget(
    MaterialApp(
      theme: ThemeData(platform: platform),
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(disableAnimations: reduceMotion),
        child: child!,
      ),
      home: Material(
        child: NodesPage(
          settingsStore: settings,
          statusStore: status,
          capabilities: PlatformCapabilities.fromPlatform(
            platform.name.toLowerCase(),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return status;
}

class _LiveStatus extends StatusStore {
  _LiveStatus(SettingsStore settings)
    : super(
        settingsStore: settings,
        diagnosticsApi: DiagnosticsApi(),
        enableEventPolling: false,
      );
  DiagnosticsSnapshot _current = _device(rtt: 22, jitter: 7);
  int _rate = 24 * 1024;
  bool _stale = false;

  @override
  DiagnosticsSnapshot get snapshot => _current;
  @override
  bool get healthReachable => true;
  @override
  bool get online => true;
  @override
  bool get snapshotStale => _stale;
  @override
  Map<String, int> get peerTransferRatesBytesPerSecond => {'live-peer': _rate};

  void publish({
    required int rtt,
    int jitter = 7,
    required int rate,
    bool stale = false,
  }) {
    _current = _device(rtt: rtt, jitter: jitter);
    _rate = rate;
    _stale = stale;
    notifyListeners();
  }
}

DiagnosticsSnapshot _device({required int rtt, required int jitter}) =>
    DiagnosticsSnapshot.fromJson({
      'node_id': 'local',
      'network_id': 'default',
      'virtual_ip': '10.20.0.1',
      'process_id': 123,
      'runtime_incarnation': 1,
      'revision': 1,
      'captured_revision': 1,
      'health': {'status': 'healthy', 'control_connected': true},
      'peers': [
        {
          'node_id': 'live-peer',
          'device_name': 'Live device',
          'virtual_ip': '10.20.0.2',
          'online': true,
          'active_path': 'direct',
          'state': 'direct',
          'connected_for_ms': 121000,
          'direct': {
            'last_success_age_ms': 0,
            'latency_ms': rtt,
            'jitter_ms': jitter,
          },
        },
      ],
    });
