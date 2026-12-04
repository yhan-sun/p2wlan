import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:p2wlan_flutter_client/app/app_strings.dart';
import 'package:p2wlan_flutter_client/core/models/diagnostics_models.dart';
import 'package:p2wlan_flutter_client/core/presentation/network_overview.dart';
import 'package:p2wlan_flutter_client/shared/widgets/desktop_device_row.dart';

void main() {
  for (final (width, scale) in [(720.0, 1.0), (400.0, 1.0), (300.0, 2.0)]) {
    testWidgets('Offline and last seen share a line at ${width}px, ${scale}x', (
      tester,
    ) async {
      final strings = AppStrings.fromCode('zh-Hans');
      final raw = <String, dynamic>{
        'node_id': 'test',
        'device_name': 'Mac mini',
        'virtual_ip': '10.20.0.20',
        'platform': 'macOS',
        'online': false,
        'last_seen': DateTime.now()
            .subtract(const Duration(days: 3, hours: 2))
            .millisecondsSinceEpoch,
        'direct': {'last_error': 'Example error'},
      };
      final peer = PeerSnapshot.fromJson(raw);
      var detailOpens = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: MediaQuery(
              data: MediaQueryData(textScaler: TextScaler.linear(scale)),
              child: AppStringsScope(
                strings: strings,
                child: Align(
                  alignment: Alignment.topLeft,
                  child: SizedBox(
                    width: width,
                    child: DesktopDeviceRow(
                      catalog: true,
                      onOpen: () => detailOpens++,
                      item: NetworkPeerSnapshot(
                        scopeId: NetworkOverview.primaryScopeId,
                        roomId: null,
                        roomName: null,
                        profileId: null,
                        ownerRevision: 0,
                        snapshotRevision: 0,
                        networkGeneration: 0,
                        runtimeIncarnation: null,
                        processId: null,
                        peer: peer,
                        current: true,
                        transferBytesPerSecond: null,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );

      final status = find.text(strings.offline);
      final timestamp = find.byKey(const Key('node-last-seen-test'));
      final elapsed = strings.relativeLastSeen(const Duration(days: 3));
      final label = '${strings.lastSeen}: $elapsed';
      expect(
        tester.getCenter(status).dy,
        closeTo(tester.getCenter(timestamp).dy, 2),
      );
      expect(
        tester.getTopRight(status).dx,
        lessThan(tester.getTopLeft(timestamp).dx),
      );
      expect(find.byTooltip(label), findsOneWidget);
      expect(find.byTooltip('Example error'), findsOneWidget);
      expect(
        find.bySemanticsLabel(RegExp(RegExp.escape(label))),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);

      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      expect(detailOpens, 1);
    });
  }
}
