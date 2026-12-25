import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:p2wlan_flutter_client/core/api/wake_api.dart';
import 'package:p2wlan_flutter_client/core/models/diagnostics_models.dart';
import 'package:p2wlan_flutter_client/core/state/settings_store.dart';
import 'package:p2wlan_flutter_client/features/wake/wake_catalog.dart';
import 'package:p2wlan_flutter_client/features/wake/wake_dialog.dart';
import 'package:p2wlan_flutter_client/features/wake/wake_strings.dart';

const _agentA = WakeAgent('agent-a', 'Agent A');
const _agentB = WakeAgent('agent-b', 'Agent B');
const _target = WakeTarget.device('target-device-id', 'Synthetic target');
const _strings = WakeStrings(false);

class _AuditSettings extends SettingsStore {
  final remembered = <String, String>{};
  AppSettings current = const AppSettings(
    controlServer: 'https://control.example.com',
    authToken: 'existing-secret',
    networkId: 'default',
  );

  @override
  AppSettings get settings => current;

  @override
  String? wakeAgent(String targetId) => remembered[targetId];

  @override
  Future<void> rememberWakeAgent(String targetId, String agentId) async {
    remembered[targetId] = agentId;
  }

  void switchNetwork(String networkId) {
    current = current.copyWith(networkId: networkId);
    notifyListeners();
  }

  void signOut() {
    current = current.copyWith(authToken: '');
    notifyListeners();
  }
}

class _FakeWakeApi implements WakeApi {
  _FakeWakeApi({required this.onStatus});

  Future<WakeStatus> Function(WakeTarget target)? onStatus;
  Future<WakeJob> Function(WakeTarget target, String? agentId)? onTrigger;
  Future<WakeJob> Function(String id)? onJob;
  Future<List<WakeTarget>> Function(String networkId)? onManualTargets;
  Future<List<WakeTarget>> Function(String networkId)? onDevices;
  Future<void> Function(
    String networkId, {
    String? targetId,
    required String name,
    String? mac,
    bool? enabled,
  })?
  onSaveManualTarget;
  Future<void> Function(String id)? onRemoveManualTarget;

  int statusCalls = 0;
  int jobCalls = 0;
  final sentTo = <String?>[];
  final removed = <String>[];
  final saved =
      <({String? targetId, String name, String? mac, bool? enabled})>[];
  bool closed = false;

  @override
  Future<WakeStatus> status(WakeTarget target) {
    statusCalls++;
    return onStatus!(target);
  }

  @override
  Future<WakeJob> trigger(WakeTarget target, {String? agentId}) {
    sentTo.add(agentId);
    return (onTrigger ??
        (_, _) async =>
            const WakeJob('job', WakeJobState.queued, ''))(target, agentId);
  }

  @override
  Future<WakeJob> job(String id) {
    jobCalls++;
    return (onJob ??
        (_) async => const WakeJob('job', WakeJobState.queued, ''))(id);
  }

  @override
  Future<List<WakeTarget>> manualTargets(String networkId) {
    return (onManualTargets ?? (_) async => const <WakeTarget>[])(networkId);
  }

  @override
  Future<List<WakeTarget>> devices(String networkId) {
    return (onDevices ?? (_) async => const <WakeTarget>[])(networkId);
  }

  @override
  Future<void> saveManualTarget(
    String networkId, {
    String? targetId,
    required String name,
    String? mac,
    bool? enabled,
  }) async {
    saved.add((targetId: targetId, name: name, mac: mac, enabled: enabled));
    await onSaveManualTarget?.call(
      networkId,
      targetId: targetId,
      name: name,
      mac: mac,
      enabled: enabled,
    );
  }

  @override
  Future<void> removeManualTarget(String id) async {
    removed.add(id);
    await onRemoveManualTarget?.call(id);
  }

  @override
  void close() => closed = true;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

WakeStatus _status({
  bool online = false,
  bool hasMac = true,
  List<WakeAgent> agents = const [],
  String? preferredAgentId,
}) => WakeStatus(
  online: online,
  hasMac: hasMac,
  agents: agents,
  preferredAgentId: preferredAgentId,
);

Future<void> _openDialog(
  WidgetTester tester,
  _AuditSettings settings,
  _FakeWakeApi api, {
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

Future<void> _openCatalog(
  WidgetTester tester,
  _AuditSettings settings,
  _FakeWakeApi api, {
  String networkId = 'default',
  bool includeDevices = false,
  Size? size,
  double textScale = 1,
}) async {
  if (size != null) {
    await tester.binding.setSurfaceSize(size);
    addTearDown(() => tester.binding.setSurfaceSize(null));
  }
  final hostKey = GlobalKey();
  await tester.pumpWidget(
    MaterialApp(
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(
          textScaler: TextScaler.linear(textScale),
          disableAnimations: true,
        ),
        child: child!,
      ),
      home: Builder(
        builder: (context) => Scaffold(
          body: Center(
            child: TextButton(
              key: hostKey,
              onPressed: () => showWakeCatalog(
                context,
                settingsStore: settings,
                strings: _strings,
                networkId: networkId,
                includeDevices: includeDevices,
                api: api,
              ),
              child: const Text('Open catalog'),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('Open catalog'));
  await tester.pump();
}

void main() {
  testWidgets(
    'trigger error must expose refresh recovery instead of an active confirm button',
    (tester) async {
      final settings = _AuditSettings();
      addTearDown(settings.dispose);
      final api =
          _FakeWakeApi(onStatus: (_) async => _status(agents: [_agentA]))
            ..onTrigger = (_, _) async =>
                throw const WakeApiException('wake_rate_limited');
      await _openDialog(tester, settings, api);
      await tester.tap(find.text(_strings.confirm));
      await tester.pump();
      await tester.pump();
      expect(find.text(_strings.error('wake_rate_limited')), findsOneWidget);
      expect(
        find.widgetWithText(OutlinedButton, _strings.refresh),
        findsOneWidget,
      );
      expect(find.widgetWithText(FilledButton, _strings.confirm), findsNothing);
      expect(api.sentTo.length, 1);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  test('permission and agent-unavailable errors are distinct from fallback/missing-agent', () {
    expect(
      _strings.error('wake_forbidden'),
      isNot(_strings.error('__unknown_code__')),
      reason: '403 wake_forbidden needs a permission-specific message',
    );
    expect(
      _strings.error('wake_forbidden').toLowerCase(),
      contains('permission'),
    );
    expect(
      _strings.error('wake_agent_unavailable'),
      isNot(_strings.availability(WakeAvailability.missingAgent)),
      reason:
          'an unavailable selected agent is not the same as no agent exists',
    );
  });

  testWidgets(
    'network switch invalidates in-flight wake trigger and ignores late receipt',
    (tester) async {
      final settings = _AuditSettings();
      addTearDown(settings.dispose);
      final trigger = Completer<WakeJob>();
      final api = _FakeWakeApi(
        onStatus: (_) async => _status(agents: [_agentA]),
      )..onTrigger = (_, _) => trigger.future;
      await _openDialog(tester, settings, api);
      await tester.tap(find.text(_strings.confirm));
      await tester.pump();
      expect(api.sentTo.length, 1);
      settings.switchNetwork('room-next');
      await tester.pump();
      expect(api.closed, isTrue);
      trigger.complete(
        const WakeJob('old-job', WakeJobState.queued, '', agentId: 'agent-a'),
      );
      await tester.pump();
      await tester.pump(const Duration(seconds: 3));
      expect(find.text(_strings.waitingOnline), findsNothing);
      expect(api.statusCalls, 1, reason: 'late receipt must not start polling');
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'double tap while trigger receipt is pending submits once and disables repeat',
    (tester) async {
      final settings = _AuditSettings();
      addTearDown(settings.dispose);
      final trigger = Completer<WakeJob>();
      final api = _FakeWakeApi(
        onStatus: (_) async => _status(agents: [_agentA]),
      )..onTrigger = (_, _) => trigger.future;
      await _openDialog(tester, settings, api);
      final confirm = find.text(_strings.confirm);
      await tester.tap(confirm);
      await tester.tap(confirm, warnIfMissed: false);
      await tester.pump();
      expect(api.sentTo.length, 1);
      expect(
        tester
            .widget<OutlinedButton>(
              find.widgetWithText(OutlinedButton, _strings.refresh),
            )
            .onPressed,
        isNull,
      );
      trigger.complete(const WakeJob('job', WakeJobState.queued, ''));
      await tester.pump();
      await tester.pump(const Duration(seconds: 3));
      expect(api.sentTo.length, 1);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'fake time receipt stages: queued, claimed, sent, then target online stops polling',
    (tester) async {
      final settings = _AuditSettings();
      addTearDown(settings.dispose);
      final jobs = <WakeJob>[
        const WakeJob('job', WakeJobState.claimed, ''),
        const WakeJob('job', WakeJobState.sent, ''),
      ];
      var online = false;
      final api = _FakeWakeApi(
        onStatus: (_) async => _status(
          online: online,
          agents: online ? const [] : const [_agentA],
        ),
      );
      api.onJob = (_) async => jobs.removeAt(0);
      await _openDialog(tester, settings, api);
      await tester.tap(find.text(_strings.confirm));
      await tester.pump();
      expect(
        find.text(
          _strings.job(
            const WakeJob('job', WakeJobState.queued, ''),
            manual: false,
          ),
        ),
        findsOneWidget,
      );
      await tester.pump(const Duration(seconds: 3));
      expect(
        find.text(
          _strings.job(
            const WakeJob('job', WakeJobState.claimed, ''),
            manual: false,
          ),
        ),
        findsOneWidget,
      );
      await tester.pump(const Duration(seconds: 3));
      expect(find.text(_strings.waitingOnline), findsOneWidget);
      final jobCalls = api.jobCalls;
      await tester.pump(const Duration(seconds: 3));
      expect(
        api.jobCalls,
        jobCalls,
        reason: 'sent state waits for online, not job polling',
      );
      online = true;
      await tester.pump(const Duration(seconds: 3));
      expect(
        find.text(_strings.availability(WakeAvailability.online)),
        findsOneWidget,
      );
      final statusCalls = api.statusCalls;
      await tester.pump(const Duration(seconds: 9));
      expect(api.statusCalls, statusCalls);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    '120s timeout ignores a late online status and refresh allows a fresh attempt',
    (tester) async {
      final settings = _AuditSettings();
      addTearDown(settings.dispose);
      final pendingOnline = Completer<WakeStatus>();
      var statusCount = 0;
      final api = _FakeWakeApi(
        onStatus: (_) {
          statusCount++;
          return statusCount == 1
              ? Future.value(_status(agents: [_agentA]))
              : pendingOnline.future;
        },
      );
      await _openDialog(tester, settings, api);
      await tester.tap(find.text(_strings.confirm));
      await tester.pump();
      await tester.pump(const Duration(seconds: 3));
      await tester.pump(const Duration(seconds: 117));
      expect(find.text(_strings.timedOut), findsOneWidget);
      pendingOnline.complete(_status(online: true));
      await tester.pump();
      expect(find.text(_strings.timedOut), findsOneWidget);
      expect(
        find.text(_strings.availability(WakeAvailability.online)),
        findsNothing,
      );
      api.onStatus = (_) async => _status(agents: [_agentA]);
      await tester.tap(find.widgetWithText(OutlinedButton, _strings.refresh));
      await tester.pump();
      await tester.pump();
      expect(
        find.text(_strings.availability(WakeAvailability.ready)),
        findsOneWidget,
      );
      expect(
        find.widgetWithText(FilledButton, _strings.confirm),
        findsOneWidget,
      );
      expect(api.sentTo.length, 1);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'removed target stops polling and can retry after it becomes available again',
    (tester) async {
      final settings = _AuditSettings();
      addTearDown(settings.dispose);
      var statusCount = 0;
      final api = _FakeWakeApi(
        onStatus: (_) async {
          statusCount++;
          if (statusCount == 2) {
            throw const WakeApiException('wake_not_found');
          }
          return _status(agents: [_agentA]);
        },
      );
      await _openDialog(tester, settings, api);
      await tester.tap(find.text(_strings.confirm));
      await tester.pump();
      await tester.pump(const Duration(seconds: 3));
      expect(find.text(_strings.error('wake_not_found')), findsOneWidget);
      final polls = api.statusCalls;
      await tester.pump(const Duration(seconds: 9));
      expect(api.statusCalls, polls);
      await tester.tap(find.widgetWithText(OutlinedButton, _strings.refresh));
      await tester.pump();
      await tester.pump();
      expect(
        find.widgetWithText(FilledButton, _strings.confirm),
        findsOneWidget,
      );
      await tester.tap(find.widgetWithText(FilledButton, _strings.confirm));
      await tester.pump();
      expect(api.sentTo.length, 2);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'unknown failure code and raw receipt reason never expose URL, MAC, or token',
    (tester) async {
      final settings = _AuditSettings();
      addTearDown(settings.dispose);
      const raw =
          'https://secret.example.test/hook?token=raw-secret mac=02:11:22:33:44:55';
      final api = _FakeWakeApi(
        onStatus: (_) async => _status(agents: [_agentA]),
      )..onTrigger = (_, _) async => throw const WakeApiException(raw);
      await _openDialog(tester, settings, api);
      await tester.tap(find.text(_strings.confirm));
      await tester.pump();
      await tester.pump();
      expect(find.text(_strings.error('__unknown__')), findsOneWidget);
      expect(find.textContaining('secret.example.test'), findsNothing);
      expect(find.textContaining('raw-secret'), findsNothing);
      expect(find.textContaining('02:11:22:33:44:55'), findsNothing);
      expect(find.textContaining('target-device-id'), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());

      final failedApi = _FakeWakeApi(
        onStatus: (_) async => _status(agents: [_agentA]),
      )..onJob = (_) async => const WakeJob('job', WakeJobState.failed, raw);
      await _openDialog(tester, settings, failedApi);
      await tester.tap(find.text(_strings.confirm));
      await tester.pump();
      await tester.pump(const Duration(seconds: 3));
      expect(find.text(_strings.error('__unknown__')), findsOneWidget);
      expect(find.textContaining('secret.example.test'), findsNothing);
      expect(find.textContaining('raw-secret'), findsNothing);
      expect(find.textContaining('02:11:22:33:44:55'), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'ready state discloses unknown target power capability instead of promising wake success',
    (tester) async {
      expect(
        _strings.availability(WakeAvailability.ready),
        isNot('Ready to wake'),
      );
      expect(
        WakeStrings(true).availability(WakeAvailability.ready),
        isNot('可远程唤醒'),
      );
      for (final language in WakeStrings.localeTables.keys) {
        final strings = WakeStrings.forLanguage(language);
        final hint = strings.powerUnknownHint;
        expect(hint, contains('S3'), reason: language.code);
        expect(hint, contains('S4'), reason: language.code);
        expect(hint, contains('S5'), reason: language.code);
        final lower = hint.toLowerCase();
        for (final guarantee in [
          'windows supports wake from s3',
          'windows支持从 s3',
          'windows 支持从 s3',
          'windows は s3',
          'windows는 s3',
          'windows は s3 スリープ',
        ]) {
          expect(
            lower,
            isNot(contains(guarantee)),
            reason:
                '${language.code} must not promise S3/S4 capability: $guarantee',
          );
        }
        final settings = _AuditSettings();
        addTearDown(settings.dispose);
        await _openDialog(
          tester,
          settings,
          _FakeWakeApi(onStatus: (_) async => _status(agents: [_agentA])),
          strings: strings,
        );
        expect(find.textContaining('S3'), findsOneWidget);
        expect(find.textContaining('S4'), findsOneWidget);
        expect(find.textContaining('S5'), findsOneWidget);
        expect(
          find.text(strings.availability(WakeAvailability.ready)),
          findsOneWidget,
        );
        await tester.pumpWidget(const SizedBox.shrink());
      }
    },
  );

  testWidgets(
    'catalog maps wake_forbidden safely and hides add; context switch drops late targets',
    (tester) async {
      final settings = _AuditSettings();
      addTearDown(settings.dispose);
      final permissionApi =
          _FakeWakeApi(onStatus: (_) async => _status(agents: [_agentA]))
            ..onManualTargets = (_) async =>
                throw const WakeApiException('wake_forbidden');
      await _openCatalog(tester, settings, permissionApi);
      await tester.pumpAndSettle();
      expect(find.text(_strings.error('wake_forbidden')), findsOneWidget);
      expect(find.text(_strings.error('__unknown__')), findsNothing);
      expect(find.widgetWithText(TextButton, _strings.refresh), findsOneWidget);
      expect(find.widgetWithText(FilledButton, _strings.add), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());

      final pending = Completer<List<WakeTarget>>();
      final staleApi = _FakeWakeApi(
        onStatus: (_) async => _status(agents: [_agentA]),
      )..onManualTargets = (_) => pending.future;
      await _openCatalog(tester, settings, staleApi, networkId: 'default');
      expect(staleApi.closed, isFalse);
      settings.switchNetwork('room-next');
      await tester.pump();
      expect(staleApi.closed, isTrue);
      pending.complete(const [
        WakeTarget.manual('old-target', 'Old room target', true),
      ]);
      await tester.pump();
      expect(find.text('Old room target'), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'catalog removes and re-adds targets without leaking MAC or retaining removed rows',
    (tester) async {
      final settings = _AuditSettings();
      addTearDown(settings.dispose);
      const target = WakeTarget.manual('manual-1', 'Synthetic desk', true);
      var targets = <WakeTarget>[target];
      final api = _FakeWakeApi(
        onStatus: (_) async => _status(agents: [_agentA]),
      );
      api.onManualTargets = (_) async => List.of(targets);
      api.onRemoveManualTarget = (id) async {
        targets = [];
      };
      api.onSaveManualTarget =
          (networkId, {targetId, required name, mac, enabled}) async {
            targets = [WakeTarget.manual('manual-new', name, true)];
          };
      await _openCatalog(tester, settings, api);
      await tester.pumpAndSettle();
      expect(find.text('Synthetic desk'), findsOneWidget);
      expect(find.textContaining('02:11:22:33:44:55'), findsNothing);
      await tester.tap(find.byType(PopupMenuButton<String>));
      await tester.pumpAndSettle();
      await tester.tap(find.text(_strings.remove));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, _strings.remove));
      await tester.pumpAndSettle();
      expect(api.removed, ['manual-1']);
      expect(find.text('Synthetic desk'), findsNothing);
      await tester.tap(find.widgetWithText(FilledButton, _strings.add));
      await tester.pumpAndSettle();
      final fields = find.byType(TextFormField);
      await tester.enterText(fields.at(0), 'Re-added desk');
      await tester.enterText(fields.at(1), '02:11:22:33:44:55');
      await tester.tap(find.widgetWithText(FilledButton, _strings.save));
      await tester.pumpAndSettle();
      expect(api.saved.single.name, 'Re-added desk');
      expect(find.text('Re-added desk'), findsOneWidget);
      expect(find.textContaining('02:11:22:33:44:55'), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'narrow 320x568 at 200% keeps error recovery and power-capability hint readable',
    (tester) async {
      final settings = _AuditSettings();
      addTearDown(settings.dispose);
      final api =
          _FakeWakeApi(onStatus: (_) async => _status(agents: [_agentA]))
            ..onTrigger = (_, _) async =>
                throw const WakeApiException('wake_forbidden');
      await tester.binding.setSurfaceSize(const Size(320, 568));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(
        MaterialApp(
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
      expect(find.textContaining('S3'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.ensureVisible(find.text(_strings.confirm));
      await tester.tap(find.text(_strings.confirm));
      await tester.pump();
      await tester.pump();
      expect(find.text(_strings.error('wake_forbidden')), findsOneWidget);
      final refresh = find.widgetWithText(OutlinedButton, _strings.refresh);
      expect(refresh, findsOneWidget);
      await tester.ensureVisible(refresh);
      await tester.pumpAndSettle();
      expect(tester.getRect(refresh).bottom, lessThanOrEqualTo(568));
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'trigger wake_agent_unavailable with alternatives shows safe recovery, not missing-agent copy',
    (tester) async {
      final settings = _AuditSettings();
      addTearDown(settings.dispose);
      var currentAgents = const [_agentA, _agentB];
      final api =
          _FakeWakeApi(onStatus: (_) async => _status(agents: currentAgents))
            ..onTrigger = (_, _) async => throw const WakeApiException(
              'wake_agent_unavailable',
              agents: [_agentB],
            );
      await _openDialog(tester, settings, api);
      await tester.tap(find.text(_strings.confirm));
      await tester.pumpAndSettle();
      expect(find.text(_strings.chooseAgent), findsOneWidget);
      await tester.tap(find.text(_agentA.name));
      await tester.pump();
      await tester.pump();
      expect(
        find.text(_strings.error('wake_agent_unavailable')),
        findsOneWidget,
      );
      expect(
        find.text(_strings.availability(WakeAvailability.missingAgent)),
        findsNothing,
      );
      expect(
        find.widgetWithText(OutlinedButton, _strings.refresh),
        findsOneWidget,
      );
      expect(find.widgetWithText(FilledButton, _strings.confirm), findsNothing);
      currentAgents = const [_agentB];
      await tester.tap(find.widgetWithText(OutlinedButton, _strings.refresh));
      await tester.pump();
      await tester.pump();
      expect(find.text(_agentB.name), findsWidgets);
      expect(
        find.widgetWithText(FilledButton, _strings.confirm),
        findsOneWidget,
      );
      expect(api.sentTo.length, 1);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'closing dialog while trigger is pending closes owned API and ignores late receipt',
    (tester) async {
      final settings = _AuditSettings();
      addTearDown(settings.dispose);
      final trigger = Completer<WakeJob>();
      final api = _FakeWakeApi(
        onStatus: (_) async => _status(agents: [_agentA]),
      )..onTrigger = (_, _) => trigger.future;
      await _openDialog(tester, settings, api);
      await tester.tap(find.text(_strings.confirm));
      await tester.pump();
      await tester.pumpWidget(const SizedBox.shrink());
      expect(api.closed, isTrue);
      trigger.complete(const WakeJob('late', WakeJobState.queued, ''));
      await tester.pump();
      expect(tester.takeException(), isNull);
    },
  );
  testWidgets(
    'nested agent picker Escape returns focus to wake dialog without submitting',
    (tester) async {
      final settings = _AuditSettings();
      addTearDown(settings.dispose);
      final api = _FakeWakeApi(
        onStatus: (_) async => _status(agents: [_agentA, _agentB]),
      );
      await _openDialog(tester, settings, api);
      await tester.tap(find.text(_strings.confirm));
      await tester.pumpAndSettle();
      expect(find.text(_strings.chooseAgent), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.text(_strings.chooseAgent), findsNothing);
      expect(api.sentTo, isEmpty);
      final dialog = find.byType(AlertDialog);
      expect(dialog, findsOneWidget);
      expect(FocusScope.of(tester.element(dialog)).hasFocus, isTrue);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}
