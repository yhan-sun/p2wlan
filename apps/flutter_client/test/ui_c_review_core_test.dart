import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:p2wlan_flutter_client/app/app_strings.dart';
import 'package:p2wlan_flutter_client/core/api/diagnostics_api.dart';
import 'package:p2wlan_flutter_client/core/capabilities/permission_preflight.dart';
import 'package:p2wlan_flutter_client/core/capabilities/platform_capabilities.dart';
import 'package:p2wlan_flutter_client/core/models/diagnostics_models.dart';
import 'package:p2wlan_flutter_client/features/diagnostics/diagnostics_page.dart';
import 'package:p2wlan_flutter_client/features/nodes/nodes_page.dart';

import 'ui06b_screenshot_helper.dart';
import 'ui_c_review_helpers.dart';

void main() {
  setUpAll(prepareUi06bScreenshotFonts);

  testWidgets(
    'speed test disables start and marks stale after timeout/stale/clear',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final snapshot = await tester.runAsync(loadReviewSnapshot);
      final api = ReviewDiagnosticsApi(health: true, snapshot: snapshot);
      final stores = await makeReviewStores(tester, api: api, language: 'en');
      addTearDown(stores.dispose);
      final strings = AppStrings.fromCode('en');
      await tester.pumpWidget(
        ReviewTestApp(
          strings: strings,
          child: NodesPage(
            settingsStore: stores.settingsStore,
            statusStore: stores.statusStore,
            capabilities: PlatformCapabilities.fromPlatform('macos'),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('node-row-peer-direct-001')));
      await tester.pumpAndSettle();
      final action = find.byKey(
        const Key('node-detail-speedtest-peer-direct-001'),
      );
      await tester.ensureVisible(action);
      await tester.pumpAndSettle();
      await tester.tap(action);
      await tester.pumpAndSettle();
      final dialog = find.byKey(const Key('node-speedtest-dialog'));
      expect(dialog, findsOneWidget);
      final start = find.byKey(const Key('node-speedtest-start'));
      expect(tester.widget<FilledButton>(start).onPressed, isNotNull);

      // /status timeout keeps the old snapshot but is not fresh: Start must stop
      // and the dialog must not claim a current direct path or old IP.
      api.statusError = const DiagnosticsApiException(
        'status snapshot timed out',
        reasonCode: 'status_snapshot_timeout',
      );
      await tester.runAsync(stores.statusStore.refresh);
      await tester.pumpAndSettle();
      expect(tester.widget<FilledButton>(start).onPressed, isNull);
      expect(find.text(strings.staleSnapshotMessage), findsOneWidget);
      expect(find.text(strings.speedTestUnavailable), findsNothing);
      expect(
        find.descendant(of: dialog, matching: find.text(strings.stale)),
        findsOneWidget,
      );
      expect(find.textContaining('Testing '), findsNothing);

      // A stale peer snapshot is likewise presented as stale, not direct.
      api.statusError = null;
      api.snapshot = await tester.runAsync(
        () => loadReviewSnapshot(
          mutate: (raw) => {
            ...raw,
            'revision': 1,
            'captured_revision': 1,
            'peer_snapshot_stale': true,
          },
        ),
      );
      await tester.runAsync(stores.statusStore.refresh);
      await tester.pumpAndSettle();
      expect(tester.widget<FilledButton>(start).onPressed, isNull);
      expect(find.text(strings.staleSnapshotMessage), findsOneWidget);
      expect(
        find.descendant(of: dialog, matching: find.text(strings.stale)),
        findsOneWidget,
      );
      await tester.ensureVisible(find.text(strings.staleSnapshotMessage));
      await saveUi06bScreenshot(tester, 'C-review-speedtest-stale-en');

      // Clearing the peer from a fresh snapshot also removes the old peer's
      // verified path/IP and explains the peer is unavailable.
      api.snapshot = await tester.runAsync(
        () => loadReviewSnapshot(
          mutate: (raw) => {
            ...raw,
            'revision': 2,
            'captured_revision': 2,
            'peers': <dynamic>[],
            'stats': {
              ...(raw['stats'] as Map<String, dynamic>),
              'total_peers': 0,
            },
          },
        ),
      );
      await tester.runAsync(stores.statusStore.refresh);
      await tester.pumpAndSettle();
      expect(tester.widget<FilledButton>(start).onPressed, isNull);
      expect(find.text(strings.staleSnapshotMessage), findsOneWidget);
      expect(find.text('10.20.0.11'), findsNothing);
      expect(
        find.descendant(of: dialog, matching: find.text('—')),
        findsAtLeastNWidgets(1),
      );
      expect(tester.takeException(), isNull);
    },
  );

  test(
    'speed test telemetry keeps missing byte counters as a gap, not zero',
    () async {
      final snapshot = await loadReviewSnapshot();
      final rawPeer = (snapshot.raw['peers'] as List<dynamic>)
          .cast<Map<String, dynamic>>()
          .firstWhere((peer) => peer['node_id'] == 'peer-direct-001');
      PeerSnapshot peerWith({int? sent, int? received}) {
        final raw = jsonDecode(jsonEncode(rawPeer)) as Map<String, dynamic>;
        if (sent == null) {
          raw.remove('bytes_sent');
        } else {
          raw['bytes_sent'] = sent;
        }
        if (received == null) {
          raw.remove('bytes_received');
        } else {
          raw['bytes_received'] = received;
        }
        return PeerSnapshot.fromJson(raw);
      }

      final telemetry = SpeedTestTelemetry(maxSamples: 16);
      addTearDown(telemetry.dispose);
      telemetry.reset(runId: 7, peer: peerWith(sent: 1000, received: 2000));
      telemetry.recordPeer(
        peerWith(sent: 1000, received: 2000),
        const Duration(milliseconds: 100),
        runId: 7,
      );
      telemetry.recordPeer(
        peerWith(sent: 1500, received: 2500),
        const Duration(milliseconds: 300),
        runId: 7,
      );
      expect(telemetry.measuredIntervals, 1);
      expect(telemetry.peakDownloadMbps, isNotNull);

      // Omitted counters inherit the PeerSnapshot zero defaults; telemetry must
      // not turn that into a measured 0.0 Mbps interval.
      telemetry.recordPeer(
        peerWith(),
        const Duration(milliseconds: 500),
        runId: 7,
      );
      expect(telemetry.measuredIntervals, 1);
      expect(telemetry.samples.last.measured, isFalse);
      expect(
        telemetry.samples.where(
          (point) => point.measured && point.elapsedMs == 500,
        ),
        isEmpty,
      );

      // A later reported snapshot re-baselines; the next interval is measured.
      telemetry.recordPeer(
        peerWith(sent: 1600, received: 2700),
        const Duration(milliseconds: 700),
        runId: 7,
      );
      telemetry.recordPeer(
        peerWith(sent: 1700, received: 2900),
        const Duration(milliseconds: 900),
        runId: 7,
      );
      expect(telemetry.measuredIntervals, 2);
      expect(telemetry.samples.last.measured, isTrue);
    },
  );

  testWidgets('diagnostics localizes booleans and log-read errors in zh', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1280, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final snapshot = await tester.runAsync(
      () => loadReviewSnapshot(
        mutate: (raw) => {
          ...raw,
          'mtu': {
            'configured_mtu': 1280,
            'profile': 'adaptive',
            'relay_safe_mtu': 1200,
            'automatic_pmtu': true,
          },
        },
      ),
    );
    final api = ReviewDiagnosticsApi(health: true, snapshot: snapshot);
    final stores = await makeReviewStores(
      tester,
      api: api,
      language: 'zh-Hans',
    );
    addTearDown(stores.dispose);
    final strings = AppStrings.fromCode('zh-Hans');
    await tester.pumpWidget(
      ReviewTestApp(
        strings: strings,
        child: DiagnosticsPage(
          settingsStore: stores.settingsStore,
          statusStore: stores.statusStore,
          capabilities: PlatformCapabilities.fromPlatform('macos'),
          permissionCheck: () async => const PermissionPreflight(
            platform: 'macOS',
            state: PermissionPreflightState.satisfied,
            canCreateTun: true,
            canModifyRoutes: true,
            elevationSupported: true,
            reasonCode: 'ready',
            message: 'ok',
            checks: [],
          ),
          logPreviewLoader: () async => const DiagnosticsLogPreview(
            path: '/tmp/p2wlan-daemon.log',
            content: '',
            shownLineCount: 0,
            error: 'Failed to read /tmp/p2wlan-daemon.log: FileSystemException',
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final disclosure = find.byKey(const Key('diagnostics-advanced'));
    await tester.ensureVisible(disclosure);
    await tester.pumpAndSettle();
    await tester.tap(disclosure);
    await tester.pumpAndSettle();

    await tester.ensureVisible(find.text(strings.diagnosticsAutoPmtu));
    await tester.pumpAndSettle();
    expect(find.text(strings.yes), findsWidgets);
    expect(find.text('yes'), findsNothing);
    expect(find.text('true'), findsNothing);
    await saveUi06bScreenshot(tester, 'C-review-diagnostics-zh-localized');
    expect(find.text(strings.cannotReadLogs), findsAtLeastNWidgets(1));
    expect(find.textContaining('Failed to read'), findsNothing);
    await tester.ensureVisible(find.text(strings.cannotReadLogs).last);
    await tester.pumpAndSettle();
    await saveUi06bScreenshot(tester, 'C-review-diagnostics-zh-log-error');
    expect(tester.takeException(), isNull);
  });
}
