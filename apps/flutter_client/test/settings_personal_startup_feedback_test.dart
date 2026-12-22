import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:p2wlan_flutter_client/core/api/diagnostics_api.dart';
import 'package:p2wlan_flutter_client/core/capabilities/platform_capabilities.dart';
import 'package:p2wlan_flutter_client/core/models/diagnostics_models.dart';
import 'package:p2wlan_flutter_client/core/platform/desktop_startup_registration.dart';
import 'package:p2wlan_flutter_client/core/state/settings_store.dart';
import 'package:p2wlan_flutter_client/core/state/status_store.dart';
import 'package:p2wlan_flutter_client/features/settings/settings_page.dart';

void main() {
  for (final textScale in [1.0, 2.0]) {
    testWidgets(
      'personal startup shows a pending change and rolls it back if saving fails ($textScale×)',
      (tester) async {
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final store = _DeferredSettings();
        final status = StatusStore(
          settingsStore: store,
          diagnosticsApi: DiagnosticsApi(),
          enableEventPolling: false,
        );
        addTearDown(store.dispose);
        addTearDown(status.dispose);
        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData(platform: TargetPlatform.android),
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context).copyWith(
                disableAnimations: true,
                textScaler: TextScaler.linear(textScale),
              ),
              child: child!,
            ),
            home: SettingsPage(
              settingsStore: store,
              statusStore: status,
              capabilities: PlatformCapabilities.fromPlatform('android'),
              startupRegistration: DesktopStartupRegistration(
                platformOverride: DesktopStartupPlatform.unsupported,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('General'));
        await tester.pumpAndSettle();
        final toggle = find.byKey(
          const ValueKey('settings-personal-at-launch-switch'),
        );
        final saving = find.byKey(
          const Key('settings-personal-at-launch-saving'),
        );
        await tester.ensureVisible(toggle);
        await tester.pumpAndSettle();
        final bounds = tester.getRect(toggle);

        await tester.tap(toggle);
        await tester.pumpAndSettle();
        expect(store.settings.autoStartPersonalNetwork, isFalse);
        expect(tester.widget<Switch>(toggle).value, isTrue);
        expect(tester.widget<Switch>(toggle).onChanged, isNull);
        expect(tester.getRect(toggle), bounds);
        expect(saving, findsOneWidget);
        expect(find.byType(CircularProgressIndicator), findsNothing);
        store.pending.completeError(StateError('write failed'));
        await tester.pumpAndSettle();
        expect(tester.widget<Switch>(toggle).value, isFalse);
        expect(tester.widget<Switch>(toggle).onChanged, isNotNull);
        expect(saving, findsNothing);
        expect(
          find.text(
            "Couldn't save automatic personal network startup. Try again.",
          ),
          findsOneWidget,
        );

        store.pending = Completer<void>();
        await tester.tap(toggle);
        await tester.pumpAndSettle();
        expect(saving, findsOneWidget);
        store.pending.complete();
        await tester.pumpAndSettle();
        expect(store.settings.autoStartPersonalNetwork, isTrue);
        expect(tester.widget<Switch>(toggle).value, isTrue);
        expect(saving, findsNothing);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }
}

class _DeferredSettings extends SettingsStore {
  AppSettings _testSettings = const AppSettings(languageCode: 'en');
  Completer<void> pending = Completer<void>();

  @override
  AppSettings get settings => _testSettings;

  @override
  Future<void> updateAutoStartPersonalNetwork(bool enabled) async {
    await pending.future;
    _testSettings = _testSettings.copyWith(autoStartPersonalNetwork: enabled);
    notifyListeners();
  }
}
