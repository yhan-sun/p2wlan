import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:p2wlan_flutter_client/shared/widgets/app_motion.dart';

void main() {
  testWidgets('live readings convey actual values without a replacement tree', (
    tester,
  ) async {
    Widget host(String reading, {bool reduced = false}) => MaterialApp(
      home: MediaQuery(
        data: MediaQueryData(disableAnimations: reduced),
        child: Center(
          child: LiveReading(identity: reading, child: Text(reading)),
        ),
      ),
    );
    final reading = find.byType(LiveReading);
    double opacity() => tester
        .widget<Opacity>(
          find.descendant(of: reading, matching: find.byType(Opacity)),
        )
        .opacity;
    await tester.pumpWidget(host('2 KB/s'));
    expect(opacity(), 1);
    await tester.pumpWidget(host('18 KB/s'));
    expect(find.text('2 KB/s'), findsNothing);
    expect(find.text('18 KB/s'), findsOneWidget);
    expect(opacity(), lessThan(1));
    await tester.pump(const Duration(milliseconds: 50));
    final during = opacity();
    expect(during, greaterThan(.88));
    await tester.pumpWidget(host('8 KB/s'));
    expect(find.text('18 KB/s'), findsNothing);
    expect(opacity(), closeTo(during, .001));
    await tester.pumpAndSettle();
    expect(opacity(), 1);
    await tester.pumpWidget(host('—', reduced: true));
    expect(opacity(), 1);
    expect(find.text('—'), findsOneWidget);
    expect(tester.binding.transientCallbackCount, 0);
  });
}
