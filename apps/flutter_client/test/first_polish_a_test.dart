import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:p2wlan_flutter_client/core/api/wake_api.dart';
import 'package:p2wlan_flutter_client/core/models/diagnostics_models.dart';
import 'package:p2wlan_flutter_client/core/state/settings_store.dart';
import 'package:p2wlan_flutter_client/features/wake/wake_catalog.dart';
import 'package:p2wlan_flutter_client/features/wake/wake_dialog.dart';
import 'package:p2wlan_flutter_client/features/wake/wake_strings.dart';
import 'package:p2wlan_flutter_client/shared/widgets/desktop_icon.dart';

const _strings = WakeStrings(false);

class _PolishSettings extends SettingsStore {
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

class _PolishWakeApi implements WakeApi {
  _PolishWakeApi({
    List<WakeTarget> devices = const [],
    List<WakeTarget> manual = const [],
  }) : devicesList = List.of(devices),
       manualList = List.of(manual);

  List<WakeTarget> devicesList;
  List<WakeTarget> manualList;
  static const agents = [WakeAgent('agent-mac', 'Mac mini')];
  int statusCalls = 0;
  final saved =
      <({String? targetId, String name, String? mac, bool? enabled})>[];
  final removed = <String>[];

  @override
  Future<WakeStatus> status(WakeTarget target) async {
    statusCalls++;
    return WakeStatus(
      online: false,
      hasMac: true,
      agents: agents,
      preferredAgentId: agents.isEmpty ? null : agents.first.id,
    );
  }

  @override
  Future<List<WakeTarget>> devices(String networkId) async =>
      List.of(devicesList);

  @override
  Future<List<WakeTarget>> manualTargets(String networkId) async =>
      List.of(manualList);

  @override
  Future<void> saveManualTarget(
    String networkId, {
    String? targetId,
    required String name,
    String? mac,
    bool? enabled,
  }) async {
    saved.add((targetId: targetId, name: name, mac: mac, enabled: enabled));
    manualList = [WakeTarget.manual('manual-new', name, true)];
  }

  @override
  Future<void> removeManualTarget(String id) async {
    removed.add(id);
    manualList = manualList.where((target) => target.id != id).toList();
  }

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

Future<void> _openCatalog(
  WidgetTester tester,
  _PolishSettings settings,
  _PolishWakeApi api, {
  bool includeDevices = true,
  bool reduceMotion = false,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(disableAnimations: reduceMotion),
        child: child!,
      ),
      home: Builder(
        builder: (innerContext) => Scaffold(
          body: Center(
            child: TextButton(
              key: const Key('polish-open-catalog'),
              onPressed: () => showWakeCatalog(
                innerContext,
                settingsStore: settings,
                strings: _strings,
                networkId: 'default',
                includeDevices: includeDevices,
                api: api,
              ),
              child: const Text('Open'),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.byKey(const Key('polish-open-catalog')));
  await tester.pumpAndSettle();
}

Finder _rowDecorationScope(WidgetTester tester, Key rowKey) => find.ancestor(
  of: find.byKey(rowKey),
  matching: find.byType(AnimatedContainer),
);

Color? _rowColor(WidgetTester tester, Key rowKey) {
  final scope = _rowDecorationScope(tester, rowKey);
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
  testWidgets(
    'polish A: wake catalog registered rows use aligned SVG, spacing and 130ms hover',
    (tester) async {
      final settings = _PolishSettings();
      addTearDown(settings.dispose);
      final api = _PolishWakeApi(
        devices: const [
          WakeTarget.device('dev-1', 'ThinkPad X1'),
          WakeTarget.device('dev-2', 'Studio PC'),
        ],
        manual: const [WakeTarget.manual('manual-1', 'Home desk', true)],
      );
      await _openCatalog(tester, settings, api);
      expect(find.byType(AlertDialog), findsOneWidget);
      const firstKey = Key('wake-catalog-target-dev-1');
      const secondKey = Key('wake-catalog-target-dev-2');
      const manualKey = Key('wake-catalog-target-manual-1');
      final firstRow = find.byKey(firstKey);
      final devicesTitle = find.byKey(const Key('wake-catalog-devices-title'));
      final manualTitle = find.byKey(const Key('wake-catalog-manual-title'));
      expect(firstRow, findsOneWidget);
      expect(find.byKey(secondKey), findsOneWidget);
      expect(find.byKey(manualKey), findsOneWidget);
      expect(find.text('ThinkPad X1'), findsOneWidget);
      expect(find.text('Home desk'), findsOneWidget);

      final firstRect = tester.getRect(firstRow);
      final icon = find.descendant(
        of: firstRow,
        matching: find.byWidgetPredicate(
          (widget) => widget is DesktopIcon && widget.name == 'monitor',
        ),
      );
      expect(icon, findsOneWidget);
      expect(
        tester.getRect(icon).left - firstRect.left,
        greaterThanOrEqualTo(10),
      );
      final devicesTitleText = tester.getRect(
        find.descendant(of: devicesTitle, matching: find.byType(Text)),
      );
      expect(firstRect.top - devicesTitleText.bottom, inInclusiveRange(4, 12));
      final lastDeviceRect = tester.getRect(find.byKey(secondKey));
      final manualTitleText = tester.getRect(
        find.descendant(of: manualTitle, matching: find.byType(Text)),
      );
      expect(
        manualTitleText.top - lastDeviceRect.bottom,
        greaterThanOrEqualTo(10),
      );
      final manualIcon = find.descendant(
        of: find.byKey(manualKey),
        matching: find.byWidgetPredicate(
          (widget) => widget is DesktopIcon && widget.name == 'power',
        ),
      );
      expect(manualIcon, findsOneWidget);
      expect(
        tester.getRect(manualIcon).left -
            tester.getRect(find.byKey(manualKey)).left,
        greaterThanOrEqualTo(10),
      );

      final ink = tester.widget<InkWell>(firstRow);
      expect(ink.borderRadius, BorderRadius.circular(8));
      expect(ink.splashFactory, NoSplash.splashFactory);
      final animations = tester.widgetList<AnimatedContainer>(
        find.descendant(of: firstRow, matching: find.byType(AnimatedContainer)),
      );
      final scopeAnimations = tester.widgetList<AnimatedContainer>(
        _rowDecorationScope(tester, firstKey),
      );
      expect(
        [...animations, ...scopeAnimations].any(
          (widget) =>
              widget.duration == const Duration(milliseconds: 130) &&
              widget.curve == Curves.easeOutCubic,
        ),
        isTrue,
      );

      final rest = _rowColor(tester, firstKey)!;
      expect(rest.a, 0);
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      addTearDown(mouse.removePointer);
      await mouse.addPointer(location: const Offset(2, 2));
      await mouse.moveTo(firstRect.center);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 65));
      final mid = _rowColor(tester, firstKey)!;
      expect(mid.a, greaterThan(rest.a));
      await tester.pump(const Duration(milliseconds: 70));
      final settled = _rowColor(tester, firstKey)!;
      expect(settled.a, greaterThan(mid.a));
      expect(tester.getRect(firstRow), firstRect);
      await mouse.moveTo(tester.getCenter(find.byKey(secondKey)));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 65));
      expect(tester.getRect(firstRow), firstRect);
      await mouse.moveTo(firstRect.center);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 140));
      expect(_rowColor(tester, firstKey)!.a, 1);
      await mouse.moveTo(const Offset(2, 2));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 65));
      final leaving = _rowColor(tester, firstKey)!;
      expect(leaving.a, greaterThan(0));
      await tester.pump(const Duration(milliseconds: 70));
      expect(_rowColor(tester, firstKey)!.a, 0);
      expect(tester.getRect(firstRow), firstRect);
      expect(tester.takeException(), isNull);

      // Registered devices still open the real WakeDialog.
      await tester.tap(firstRow);
      await tester.pumpAndSettle();
      expect(find.byType(WakeDialog), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.byKey(firstKey), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'polish A: empty registered directory keeps manual wake and add reachable',
    (tester) async {
      final settings = _PolishSettings();
      addTearDown(settings.dispose);
      final api = _PolishWakeApi(
        manual: const [WakeTarget.manual('manual-1', 'Home desk', true)],
      );
      await _openCatalog(tester, settings, api);
      expect(
        find.byKey(const Key('wake-catalog-empty-devices')),
        findsOneWidget,
      );
      expect(find.text(_strings.noDevices), findsOneWidget);
      expect(
        find.byKey(const Key('wake-catalog-manual-title')),
        findsOneWidget,
      );
      expect(
        find.byKey(const Key('wake-catalog-target-manual-1')),
        findsOneWidget,
      );
      expect(find.widgetWithText(FilledButton, _strings.add), findsOneWidget);

      await tester.tap(find.byKey(const Key('wake-catalog-target-manual-1')));
      await tester.pumpAndSettle();
      expect(find.byType(WakeDialog), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(
        find.byKey(const Key('wake-catalog-target-manual-1')),
        findsOneWidget,
      );

      await tester.tap(find.widgetWithText(FilledButton, _strings.add));
      await tester.pumpAndSettle();
      final fields = find.byType(TextFormField);
      expect(fields, findsNWidgets(2));
      await tester.enterText(fields.at(0), 'Desk after empty');
      await tester.enterText(fields.at(1), '02:11:22:33:44:55');
      await tester.tap(find.widgetWithText(FilledButton, _strings.save));
      await tester.pumpAndSettle();
      expect(api.saved.single.name, 'Desk after empty');
      expect(find.text('Desk after empty'), findsOneWidget);
      expect(find.textContaining('02:11:22:33:44:55'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('polish A: wake catalog hover respects reduced motion', (
    tester,
  ) async {
    final settings = _PolishSettings();
    addTearDown(settings.dispose);
    final api = _PolishWakeApi(
      devices: const [WakeTarget.device('dev-1', 'ThinkPad X1')],
    );
    await _openCatalog(tester, settings, api, reduceMotion: true);
    const rowKey = Key('wake-catalog-target-dev-1');
    final row = find.byKey(rowKey);
    final animations = tester
        .widgetList<AnimatedContainer>(
          find.ancestor(of: row, matching: find.byType(AnimatedContainer)),
        )
        .where((widget) {
          final decoration = widget.decoration;
          return decoration is BoxDecoration &&
              decoration.borderRadius == BorderRadius.circular(8);
        });
    expect(animations, isNotEmpty);
    expect(
      animations.map((widget) => widget.duration).toList(),
      everyElement(Duration.zero),
    );
    final rest = _rowColor(tester, rowKey)!;
    expect(rest.a, 0);
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    addTearDown(mouse.removePointer);
    await mouse.addPointer(location: const Offset(2, 2));
    await mouse.moveTo(tester.getCenter(row));
    await tester.pump();
    expect(_rowColor(tester, rowKey)!.a, greaterThan(0));
    await mouse.moveTo(const Offset(2, 2));
    await tester.pump();
    expect(_rowColor(tester, rowKey)!.a, 0);
    expect(tester.takeException(), isNull);
  });
}
