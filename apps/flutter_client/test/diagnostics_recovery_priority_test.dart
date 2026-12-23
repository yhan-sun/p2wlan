import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:p2wlan_flutter_client/app/app_strings.dart';
import 'package:p2wlan_flutter_client/app/app_theme.dart';
import 'package:p2wlan_flutter_client/core/api/diagnostics_api.dart';
import 'package:p2wlan_flutter_client/core/models/diagnostics_models.dart';
import 'package:p2wlan_flutter_client/core/state/settings_store.dart';
import 'package:p2wlan_flutter_client/core/state/status_store.dart';
import 'package:p2wlan_flutter_client/features/diagnostics/diagnostics_model.dart';
import 'package:p2wlan_flutter_client/features/diagnostics/diagnostics_page.dart';

class _Status extends StatusStore {
  _Status(SettingsStore settings, this.data)
    : super(
        settingsStore: settings,
        diagnosticsApi: DiagnosticsApi(),
        enableEventPolling: false,
        enableFreshnessTimer: false,
      );
  final DiagnosticsSnapshot data;
  @override
  DiagnosticsSnapshot get snapshot => data;
  @override
  bool get healthReachable => true;
  @override
  bool get snapshotStale => true;
}

DiagnosticsSnapshot _snapshot({
  bool signIn = false,
  List<Map<String, dynamic>> peers = const [],
}) => DiagnosticsSnapshot.fromJson({
  'revision': 9,
  'captured_revision': 9,
  'peers': peers,
  'health': {
    'status': 'healthy',
    'reauth_required': signIn,
    'control_connected': !signIn,
  },
});

void main() {
  final strings = AppStrings.fromCode('en');
  for (final (width, scale) in [(390.0, 1.5), (1180.0, 1.0)]) {
    testWidgets('Blocking cause and its action appear together at ${width}px', (
      tester,
    ) async {
      await tester.binding.setSurfaceSize(Size(width, 844));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final settings = SettingsStore();
      final status = _Status(settings, _snapshot(signIn: true));
      addTearDown(() {
        status.dispose();
        settings.dispose();
      });
      var signIns = 0;
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.lightTheme,
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: TextScaler.linear(scale)),
            child: child!,
          ),
          home: AppStringsScope(
            strings: strings,
            child: Scaffold(
              body: DiagnosticsPage(
                statusStore: status,
                onReauthenticate: () {
                  signIns++;
                },
              ),
            ),
          ),
        ),
      );
      final hero = find.byKey(const Key('diagnostics-system-status'));
      final firstAction = find.descendant(
        of: hero,
        matching: find.byKey(const Key('diagnostics-reauthenticate')),
      );
      expect(
        find.descendant(
          of: hero,
          matching: find.text(strings.issueReauthTitle),
        ),
        findsOneWidget,
      );
      expect(firstAction.hitTestable(), findsOneWidget);
      expect(
        tester.getBottomLeft(firstAction).dy,
        lessThan(
          tester
              .getTopLeft(find.byKey(const Key('diagnostics-primary-actions')))
              .dy,
        ),
      );
      await tester.tap(firstAction);
      expect(signIns, 1);
      expect(find.text(strings.issueStaleDetail), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  test(
    'Device checks distinguish offline and unconfirmed peers from good paths',
    () {
      DiagnosticCheck devices(List<Map<String, dynamic>> peers) =>
          buildDiagnosticsModel(
            strings: strings,
            healthReachable: true,
            statusReachable: true,
            snapshotStale: false,
            snapshot: _snapshot(peers: peers),
          ).checks.last;
      final offline = devices([
        {'online': false, 'state': 'offline'},
      ]);
      expect(offline.value, strings.noOnlineDevices);
      expect(offline.severity, DiagnosticSeverity.neutral);
      final unconfirmed = devices([
        {'online': true, 'state': 'hole_punching'},
        {'online': true, 'state': 'direct', 'active_path': 'direct'},
      ]);
      expect(unconfirmed.value, strings.homeConfirmedLinksRatio(1, 2));
      expect(unconfirmed.severity, DiagnosticSeverity.neutral);
    },
  );

  test('Only the reported health check is shown when status is missing', () {
    final model = buildDiagnosticsModel(
      strings: strings,
      healthReachable: true,
      statusReachable: false,
      snapshotStale: false,
      snapshot: null,
    );
    expect(model.primaryIssue?.kind, DiagnosticIssueKind.statusUnavailable);
    expect(model.checks.single.title, strings.p2wlanService);
    expect(model.checks.single.severity, DiagnosticSeverity.neutral);
  });
}
