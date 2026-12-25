import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:p2wlan_flutter_client/core/api/wake_api.dart';
import 'package:p2wlan_flutter_client/core/models/diagnostics_models.dart';
import 'package:p2wlan_flutter_client/core/state/settings_store.dart';
import 'package:p2wlan_flutter_client/features/wake/wake_dialog.dart';
import 'package:p2wlan_flutter_client/features/wake/wake_strings.dart';

import 'ui06b_screenshot_helper.dart';

const _agentA = WakeAgent('agent-a', 'Agent A');
const _agentB = WakeAgent('agent-b', 'Agent B');
const _target = WakeTarget.device('target', 'Target');
const _strings = WakeStrings(false);

class _Settings extends SettingsStore {
  final remembered = <String, String>{};
  AppSettings current = const AppSettings(
    controlServer: 'https://example.com',
    authToken: 'test-session',
  );

  @override
  AppSettings get settings => current;

  @override
  String? wakeAgent(String targetId) => remembered[targetId];

  @override
  Future<void> rememberWakeAgent(String targetId, String agentId) async {
    remembered[targetId] = agentId;
  }

  void signOut() {
    current = current.copyWith(authToken: '');
    notifyListeners();
  }
}

class _Api implements WakeApi {
  _Api(this.current);

  WakeStatus current;
  WakeJob result = const WakeJob('job', WakeJobState.sent, '');
  final sentTo = <String?>[];
  String? acceptedAgentId;
  bool closed = false;
  int statusCalls = 0;

  @override
  Future<WakeStatus> status(WakeTarget target) async {
    statusCalls++;
    return current;
  }

  @override
  Future<WakeJob> trigger(WakeTarget target, {String? agentId}) async {
    sentTo.add(agentId);
    return WakeJob('job', WakeJobState.queued, '', agentId: acceptedAgentId);
  }

  @override
  Future<WakeJob> job(String id) async => result;

  @override
  void close() => closed = true;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

WakeStatus _status({
  bool online = false,
  bool hasMac = true,
  List<WakeAgent> agents = const [],
}) => WakeStatus(online: online, hasMac: hasMac, agents: agents);

Future<void> _open(
  WidgetTester tester,
  _Settings settings,
  _Api api, {
  WakeStrings strings = _strings,
  WakeTarget target = _target,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      home: WakeDialog(
        settingsStore: settings,
        strings: strings,
        target: target,
        api: api,
      ),
    ),
  );
  await tester.pump();
}

Future<void> _close(WidgetTester tester) => tester.pumpWidget(const SizedBox());

void main() {
  setUpAll(prepareUi06bScreenshotFonts);
  for (final zh in [false, true]) {
    final strings = WakeStrings(zh);
    for (final status in [
      _status(online: true, hasMac: false),
      _status(agents: [_agentA]),
      _status(hasMac: false, agents: [_agentA]),
      _status(),
    ]) {
      testWidgets('shows ${status.availability.name} with zh=$zh', (
        tester,
      ) async {
        final settings = _Settings();
        addTearDown(settings.dispose);
        await _open(tester, settings, _Api(status), strings: strings);
        expect(
          find.text(strings.availability(status.availability)),
          findsOneWidget,
        );
        expect(
          find.text(strings.confirm),
          status.availability == WakeAvailability.ready
              ? findsOneWidget
              : findsNothing,
        );
        await _close(tester);
      });
    }
  }

  testWidgets('multi-agent choice persists and sent waits for online', (
    tester,
  ) async {
    final settings = _Settings();
    addTearDown(settings.dispose);
    final api = _Api(_status(agents: [_agentA, _agentB]));
    await _open(tester, settings, api);
    await tester.tap(find.text(_strings.confirm));
    await tester.pumpAndSettle();
    expect(find.text(_strings.chooseAgent), findsOneWidget);
    expect(find.text(_strings.sameLan), findsWidgets);
    await tester.tap(find.text(_agentB.name));
    await tester.pumpAndSettle();
    expect(api.sentTo, [_agentB.id]);
    expect(settings.remembered[_target.id], _agentB.id);
    await tester.pump(const Duration(seconds: 3));
    expect(find.text(_strings.waitingOnline), findsOneWidget);
    expect(
      find.text(_strings.availability(WakeAvailability.online)),
      findsNothing,
    );
    api.current = _status(online: true);
    await tester.pump(const Duration(seconds: 3));
    expect(
      find.text(_strings.availability(WakeAvailability.online)),
      findsOneWidget,
    );
    await _close(tester);

    final reopened = _Api(_status(agents: [_agentA, _agentB]));
    await _open(tester, settings, reopened);
    await tester.tap(find.text(_strings.confirm));
    await tester.pump();
    expect(reopened.sentTo, [_agentB.id]);
    await _close(tester);
  });

  testWidgets('dedup shows and remembers the assigned agent', (tester) async {
    final settings = _Settings();
    addTearDown(settings.dispose);
    settings.remembered[_target.id] = _agentA.id;
    final api = _Api(_status(agents: [_agentA, _agentB]))
      ..acceptedAgentId = _agentB.id;
    await _open(tester, settings, api);
    await tester.tap(find.text(_strings.confirm));
    await tester.pump();
    expect(api.sentTo, [_agentA.id]);
    expect(find.text(_strings.assignedAgent(_agentB.name)), findsOneWidget);
    expect(find.text(_strings.existingJob), findsOneWidget);
    expect(settings.remembered[_target.id], _agentB.id);
    await _close(tester);
  });

  for (final zh in [false, true]) {
    testWidgets('stops online polling after 120 seconds, zh=$zh', (
      tester,
    ) async {
      final strings = WakeStrings(zh);
      final settings = _Settings();
      addTearDown(settings.dispose);
      final api = _Api(_status(agents: [_agentA]));
      await _open(tester, settings, api, strings: strings);
      await tester.tap(find.text(strings.confirm));
      await tester.pump();
      await tester.pump(const Duration(seconds: 3));
      expect(find.text(strings.waitingOnline), findsOneWidget);
      await tester.pump(const Duration(seconds: 117));
      expect(find.text(strings.timedOut), findsOneWidget);
      final polls = api.statusCalls;
      await tester.pump(const Duration(seconds: 9));
      expect(api.statusCalls, polls);
      await _close(tester);
    });
  }

  testWidgets('manual target reports packet sent and ends polling', (
    tester,
  ) async {
    final settings = _Settings();
    addTearDown(settings.dispose);
    final api = _Api(_status(agents: [_agentA]));
    await _open(
      tester,
      settings,
      api,
      target: const WakeTarget.manual('manual', 'Target', true),
    );
    await tester.tap(find.text(_strings.confirm));
    await tester.pump();
    await tester.pump(const Duration(seconds: 3));
    expect(find.text(_strings.manualSent), findsOneWidget);
    expect(api.statusCalls, 1);
    expect(
      find.text(_strings.availability(WakeAvailability.online)),
      findsNothing,
    );
    await _close(tester);
  });

  testWidgets('sign-out closes the owned API and cancels polling', (
    tester,
  ) async {
    final settings = _Settings();
    addTearDown(settings.dispose);
    final api = _Api(_status(agents: [_agentA]));
    await _open(tester, settings, api);
    await tester.tap(find.text(_strings.confirm));
    await tester.pump();
    settings.signOut();
    await tester.pump(const Duration(seconds: 120));
    expect(api.closed, isTrue);
    expect(api.statusCalls, 1);
    expect(find.text(_strings.error('auth_expired')), findsOneWidget);
    await _close(tester);
  });

  testWidgets('cancel agent selection leaves ready state without submission', (
    tester,
  ) async {
    final settings = _Settings();
    addTearDown(settings.dispose);
    final api = _Api(_status(agents: [_agentA, _agentB]));
    await _open(tester, settings, api);
    await tester.tap(find.text(_strings.confirm));
    await tester.pumpAndSettle();
    expect(find.text(_strings.submitting), findsNothing);
    await tester.tap(find.text(_strings.cancel));
    await tester.pumpAndSettle();
    expect(api.sentTo, isEmpty);
    expect(
      find.text(_strings.availability(WakeAvailability.ready)),
      findsOneWidget,
    );
    expect(
      tester
          .widget<FilledButton>(
            find.widgetWithText(FilledButton, _strings.confirm),
          )
          .onPressed,
      isNotNull,
    );
    await _close(tester);
  });

  testWidgets(
    'large text narrow dialog keeps actions and duplicate agent names distinguishable',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(320, 568));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final settings = _Settings();
      addTearDown(settings.dispose);
      const agents = [
        WakeAgent('first-device-id', 'Shared workstation'),
        WakeAgent('second-device-id', 'Shared workstation'),
      ];
      final api = _Api(_status(agents: agents));
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData.dark(useMaterial3: true),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(
              textScaler: const TextScaler.linear(2),
              disableAnimations: true,
            ),
            child: child!,
          ),
          home: WakeDialog(
            settingsStore: settings,
            strings: _strings,
            target: _target,
            api: api,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      await tester.tap(find.text(_strings.confirm));
      await tester.pumpAndSettle();
      expect(find.text(agents.first.id), findsOneWidget);
      expect(find.text(agents.last.id), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.ensureVisible(find.text(agents.last.id));
      await tester.tap(find.text(agents.last.id));
      await tester.pumpAndSettle();
      expect(api.sentTo, [agents.last.id]);
      final refresh = tester.widget<OutlinedButton>(
        find.widgetWithText(OutlinedButton, _strings.refresh),
      );
      expect(refresh.onPressed, isNull);
      expect(tester.takeException(), isNull);
      await _close(tester);
    },
  );
  testWidgets('failed job keeps one refresh recovery without resubmitting', (
    tester,
  ) async {
    final settings = _Settings();
    addTearDown(settings.dispose);
    final api = _Api(_status(agents: [_agentA]))
      ..result = const WakeJob('job', WakeJobState.failed, 'send_failed');
    await _open(tester, settings, api);
    await tester.tap(find.text(_strings.confirm));
    await tester.pump();
    await tester.pump(const Duration(seconds: 3));
    expect(api.sentTo.length, 1);
    expect(find.text(_strings.error('send_failed')), findsOneWidget);
    final refresh = find.widgetWithText(OutlinedButton, _strings.refresh);
    expect(refresh, findsOneWidget);
    expect(tester.widget<OutlinedButton>(refresh).onPressed, isNotNull);
    final calls = api.statusCalls;
    api.current = _status(agents: [_agentA]);
    await tester.tap(refresh);
    await tester.pumpAndSettle();
    expect(api.statusCalls, greaterThan(calls));
    expect(api.sentTo.length, 1, reason: 'refresh must not resubmit wake');
    expect(tester.takeException(), isNull);
    await _close(tester);
  });

  testWidgets(
    'UI06B wake error dialog focuses inside, cancels on Escape, and captures synthetic screenshot',
    (tester) async {
      tester.view.physicalSize = const Size(640, 720);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final settings = _Settings();
      addTearDown(settings.dispose);
      final api = _Api(_status(agents: [_agentA]))
        ..result = const WakeJob('job', WakeJobState.failed, 'send_failed');
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: Center(
                child: TextButton(
                  onPressed: () => showDialog<void>(
                    context: context,
                    builder: (_) => WakeDialog(
                      settingsStore: settings,
                      strings: _strings,
                      target: _target,
                      api: api,
                    ),
                  ),
                  child: const Text('Open wake dialog'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Open wake dialog'));
      await tester.pumpAndSettle();
      await tester.tap(find.text(_strings.confirm));
      await tester.pump();
      await tester.pump(const Duration(seconds: 3));
      final dialog = find.byType(AlertDialog);
      expect(dialog, findsOneWidget);
      expect(find.text(_strings.error('send_failed')), findsOneWidget);
      expect(FocusScope.of(tester.element(dialog)).hasFocus, isTrue);
      await saveUi06bScreenshot(tester, 'error-dialog-wake-failed');
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      expect(api.sentTo.length, 1, reason: 'Escape must not resubmit wake');
      expect(tester.takeException(), isNull);
      await _close(tester);
    },
  );
}
