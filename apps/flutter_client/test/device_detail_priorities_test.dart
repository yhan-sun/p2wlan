import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:p2wlan_flutter_client/app/app_strings.dart';
import 'package:p2wlan_flutter_client/app/app_theme.dart';
import 'package:p2wlan_flutter_client/core/models/diagnostics_models.dart';
import 'package:p2wlan_flutter_client/features/nodes/nodes_page.dart';

PeerSnapshot _peer({int age = 100, bool probing = false}) =>
    PeerSnapshot.fromJson({
      'node_id': 'peer-a',
      'device_name': 'Game laptop',
      'virtual_ip': '10.20.0.11',
      'online': true,
      'active_path': probing ? null : 'direct',
      'state': probing ? 'hole_punching' : 'direct',
      'direct_type': 'public_udp',
      'direct': {
        'last_success_age_ms': age,
        'rtt_ewma_ms': 30,
        'latency_ms': 96,
        'jitter_ms': 14,
      },
    });

void main() {
  for (final entry in [
    (size: const Size(1180, 760), scale: 1.0, desktop: true),
    (size: const Size(390, 844), scale: 1.5, desktop: false),
    (size: const Size(320, 740), scale: 2.0, desktop: false),
  ]) {
    testWidgets('Connection tasks precede traffic at ${entry.size}', (
      tester,
    ) async {
      tester.view.physicalSize = entry.size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final copies = <String>[];
      final measured = <String>[];
      final strings = AppStrings.fromCode('en');
      Future<void> render(PeerSnapshot peer, {bool current = true}) async {
        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.lightTheme,
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context)
                  .copyWith(textScaler: TextScaler.linear(entry.scale)),
              child: child!,
            ),
            home: Scaffold(
              body: DeviceDetailsDialog(
                strings: strings,
                peer: peer,
                current: current,
                desktopInspector: entry.desktop,
                fullScreen: !entry.desktop,
                onCopy: (value, _) async => copies.add(value),
                onSpeedTest: (peer) async => measured.add(peer.nodeId),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
      }

      await render(_peer());
      final copy = find.byKey(const Key('node-detail-copy-ip-peer-a'));
      final summary = find.byKey(const Key('peer-detail-connection-summary'));
      final advanced = find.byKey(const Key('nodes-advanced-toggle'));
      final traffic = find.byKey(const Key('peer-detail-traffic-card'));
      expect(
        find.descendant(
          of: find.byKey(const Key('peer-detail-header')),
          matching: copy,
        ),
        findsOneWidget,
      );
      expect(copy.hitTestable(), findsOneWidget);
      expect(
        tester.getTopLeft(copy).dy,
        lessThan(tester.getTopLeft(summary).dy),
      );
      expect(
        tester.getTopLeft(advanced).dy,
        lessThan(tester.getTopLeft(traffic).dy),
      );
      expect(
        find.descendant(of: summary, matching: find.text('30 ms')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: summary, matching: find.textContaining('96 ms')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: summary, matching: find.textContaining('14 ms')),
        findsOneWidget,
      );
      await tester.tap(copy);
      await tester.pumpAndSettle();
      expect(copies, ['10.20.0.11']);
      final speedTest = find.byKey(const Key('node-detail-speedtest-peer-a'));
      expect(speedTest.hitTestable(), findsOneWidget);
      await tester.tap(speedTest);
      await tester.pumpAndSettle();
      expect(measured, ['peer-a']);
      for (final sample in [
        (peer: _peer(), current: false),
        (peer: _peer(age: 75001), current: true),
        (peer: _peer(probing: true), current: true),
      ]) {
        await render(sample.peer, current: sample.current);
        for (final ms in ['30 ms', '96 ms', '14 ms']) {
          expect(
            find.descendant(of: summary, matching: find.textContaining(ms)),
            findsNothing,
          );
        }
      }
      expect(tester.takeException(), isNull);
    });
  }
}
