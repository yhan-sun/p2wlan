import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:p2wlan_flutter_client/core/api/wake_api.dart';
import 'package:p2wlan_flutter_client/core/models/diagnostics_models.dart';
import 'package:p2wlan_flutter_client/core/state/settings_store.dart';
import 'package:p2wlan_flutter_client/features/wake/wake_catalog.dart';
import 'package:p2wlan_flutter_client/features/wake/wake_strings.dart';

const _strings = WakeStrings(false);
const _longName =
    'Design Archive Workstation — Studio North Wing (registered only)';

class _IntegrationSettings extends SettingsStore {
  AppSettings current = const AppSettings(
    controlServer: 'https://control.example.com',
    authToken: 'existing-secret',
    networkId: 'default',
  );

  @override
  AppSettings get settings => current;

  @override
  String? wakeAgent(String targetId) => null;

  @override
  Future<void> rememberWakeAgent(String targetId, String agentId) async {}
}

class _IntegrationWakeApi implements WakeApi {
  _IntegrationWakeApi({required this.devicesList});

  final List<WakeTarget> devicesList;

  @override
  Future<List<WakeTarget>> devices(String networkId) async => devicesList;

  @override
  Future<List<WakeTarget>> manualTargets(String networkId) async => const [];

  @override
  Future<WakeStatus> status(WakeTarget target) async => const WakeStatus(
    online: false,
    hasMac: true,
    agents: [WakeAgent('mac-mini-agent', 'Mac mini')],
    preferredAgentId: 'mac-mini-agent',
  );

  @override
  Future<WakeJob> trigger(WakeTarget target, {String? agentId}) async =>
      WakeJob('job', WakeJobState.sent, '', agentId: agentId);

  @override
  Future<WakeJob> job(String id) async =>
      const WakeJob('job', WakeJobState.sent, '');

  @override
  void close() {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Color? _rowFill(WidgetTester tester, Finder row) {
  final scope = find.ancestor(
    of: row,
    matching: find.byType(AnimatedContainer),
  );
  for (final box in tester.widgetList<DecoratedBox>(
    find.descendant(of: scope, matching: find.byType(DecoratedBox)),
  )) {
    final decoration = box.decoration;
    if (decoration is BoxDecoration &&
        decoration.borderRadius == BorderRadius.circular(8) &&
        decoration.color != null) {
      return decoration.color;
    }
  }
  return null;
}

void main() {
  for (final dark in [false, true]) {
    testWidgets(
      '866x575 single registered long-name wake target has no manual group and continuous hover dark=$dark',
      (tester) async {
        tester.view.physicalSize = const Size(866, 575);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final settings = _IntegrationSettings();
        addTearDown(settings.dispose);
        final api = _IntegrationWakeApi(
          devicesList: const [WakeTarget.device('single-long', _longName)],
        );
        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData(
              brightness: dark ? Brightness.dark : Brightness.light,
              useMaterial3: true,
            ),
            home: Builder(
              builder: (context) => Scaffold(
                body: Center(
                  child: TextButton(
                    key: const Key('integration-open-wake'),
                    onPressed: () => showWakeCatalog(
                      context,
                      settingsStore: settings,
                      strings: _strings,
                      networkId: 'default',
                      includeDevices: true,
                      api: api,
                    ),
                    child: const Text('Open'),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.tap(find.byKey(const Key('integration-open-wake')));
        await tester.pumpAndSettle();
        final row = find.byKey(const Key('wake-catalog-target-single-long'));
        expect(row, findsOneWidget);
        expect(find.text(_longName), findsOneWidget);
        // The manual section stays visible by design, but with no hand-filled
        // target rows for this single-registration fixture.
        expect(
          find.byKey(const Key('wake-catalog-manual-title')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('wake-catalog-target-manual-1')),
          findsNothing,
        );
        expect(
          find.byKey(const Key('wake-catalog-empty-manual')),
          findsOneWidget,
        );
        final rect = tester.getRect(row);
        expect(rect.left, greaterThanOrEqualTo(0));
        expect(rect.right, lessThanOrEqualTo(866));

        final rest = _rowFill(tester, row)!;
        expect(rest.a, 0);
        final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
        addTearDown(mouse.removePointer);
        await mouse.addPointer(location: Offset.zero);
        await mouse.moveTo(rect.center);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 65));
        final mid = _rowFill(tester, row)!;
        expect(mid.a, greaterThan(0), reason: '65 ms mid-fade must be visible');
        expect(mid.a, lessThan(1), reason: 'must not snap to full hover');
        expect(
          tester.getRect(row),
          rect,
          reason: 'hover must not move geometry',
        );
        await tester.pump(const Duration(milliseconds: 70));
        final settled = _rowFill(tester, row)!;
        expect(settled.a, closeTo(1, .001));
        await mouse.moveTo(const Offset(4, 4));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 40));
        final leaving = _rowFill(tester, row)!;
        expect(leaving.a, greaterThan(0));
        expect(leaving.a, lessThan(1));
        await tester.pumpAndSettle();
        expect(_rowFill(tester, row)!.a, 0);
        expect(tester.getRect(row), rect);
        expect(tester.takeException(), isNull);
      },
    );
  }
}
