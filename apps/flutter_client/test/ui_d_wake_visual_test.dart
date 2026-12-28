import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:p2wlan_flutter_client/app/app_theme.dart';
import 'package:p2wlan_flutter_client/core/api/wake_api.dart';
import 'package:p2wlan_flutter_client/core/models/diagnostics_models.dart';
import 'package:p2wlan_flutter_client/core/state/settings_store.dart';
import 'package:p2wlan_flutter_client/features/wake/wake_dialog.dart';
import 'package:p2wlan_flutter_client/features/wake/wake_strings.dart';

import 'ui06b_screenshot_helper.dart';

const _agentA = WakeAgent('agent-a', 'Agent A');
const _agentB = WakeAgent('agent-b', 'Agent B');
const _target = WakeTarget.device('target', 'Target');

class _Settings extends SettingsStore {
  @override
  AppSettings get settings => const AppSettings(
    controlServer: 'https://example.com',
    authToken: 'test-session',
  );
}

class _Api implements WakeApi {
  _Api(this.current);
  final WakeStatus current;

  @override
  Future<WakeStatus> status(WakeTarget target) async => current;

  @override
  Future<WakeJob> trigger(WakeTarget target, {String? agentId}) async =>
      const WakeJob('job', WakeJobState.queued, '');

  @override
  Future<WakeJob> job(String id) async =>
      const WakeJob('job', WakeJobState.sent, '');

  @override
  void close() {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  setUpAll(prepareUi06bScreenshotFonts);

  for (final fixture in [
    (name: 'light-zh', dark: false, language: 'zh-Hans', zh: true),
    (name: 'dark-en', dark: true, language: 'en', zh: false),
  ]) {
    testWidgets('UI29 D wake dialog real screenshot ${fixture.name}', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(560, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final settings = _Settings();
      addTearDown(settings.dispose);
      final strings = WakeStrings(fixture.zh);
      await tester.pumpWidget(
        MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: fixture.dark
              ? AppTheme.darkThemeFor(
                  fixture.language,
                  operatingSystem: 'macos',
                )
              : AppTheme.lightThemeFor(
                  fixture.language,
                  operatingSystem: 'macos',
                ),
          home: WakeDialog(
            settingsStore: settings,
            strings: strings,
            target: _target,
            api: _Api(
              const WakeStatus(
                online: false,
                hasMac: true,
                agents: [_agentA, _agentB],
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text(strings.confirm), findsOneWidget);
      await saveUi06bScreenshot(tester, 'ui29d-wake-dialog-${fixture.name}');
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }
}
