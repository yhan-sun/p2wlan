import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:p2wlan_flutter_client/shared/widgets/app_motion.dart';

void main() {
  testWidgets(
    'outgoing animated icons are decoration, not duplicate semantics',
    (tester) async {
      final semantics = tester.ensureSemantics();

      Widget host(bool busy) => MaterialApp(
        home: Center(
          child: AnimatedSwitcher(
            duration: const Duration(milliseconds: 110),
            layoutBuilder: AppMotion.iconLayout,
            transitionBuilder: AppMotion.iconTransition,
            child: Semantics(
              key: ValueKey(busy),
              label: busy ? 'Refreshing' : 'Refresh available',
              child: Icon(busy ? Icons.more_horiz : Icons.refresh),
            ),
          ),
        ),
      );
      await tester.pumpWidget(host(false));
      expect(find.bySemanticsLabel('Refresh available'), findsOneWidget);
      await tester.pumpWidget(host(true));
      expect(find.byKey(const ValueKey(false)), findsOneWidget);
      expect(find.bySemanticsLabel('Refresh available'), findsNothing);
      // Advance beyond the first zero-opacity frame, then read only the new icon.
      await tester.pump(const Duration(milliseconds: 40));
      expect(find.bySemanticsLabel('Refreshing'), findsOneWidget);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey(false)), findsNothing);
      expect(tester.takeException(), isNull);
      semantics.dispose();
    },
  );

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
