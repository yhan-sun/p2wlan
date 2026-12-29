import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:p2wlan_flutter_client/app/app_strings.dart';
import 'package:p2wlan_flutter_client/app/app_theme.dart';
import 'package:p2wlan_flutter_client/core/api/control_api.dart';
import 'package:p2wlan_flutter_client/core/capabilities/platform_capabilities.dart';
import 'package:p2wlan_flutter_client/core/platform/desktop_startup_registration.dart';
import 'package:p2wlan_flutter_client/features/settings/settings_page.dart';

import 'ui_c_review_helpers.dart';

void main() {
  testWidgets(
    'Settings reports unsaved drafts and auto-start permission busy',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final stores = await makeReviewStores(
        tester,
        api: ReviewDiagnosticsApi(health: false),
        language: 'en',
      );
      addTearDown(stores.dispose);
      final registration = _DelayedStartupRegistration();
      final dirty = <bool>[];
      final busy = <bool>[];
      final strings = AppStrings.fromCode('en');
      await tester.pumpWidget(
        MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: AppTheme.lightThemeFor(
            'en',
            operatingSystem: 'macos',
          ).copyWith(platform: TargetPlatform.macOS),
          home: AppStringsScope(
            strings: strings,
            child: Scaffold(
              body: SettingsPage(
                settingsStore: stores.settingsStore,
                statusStore: stores.statusStore,
                controlApi: _NoopControlApi(),
                capabilities: PlatformCapabilities.fromPlatform('macos'),
                startupRegistration: registration,
                onDirtyChanged: dirty.add,
                onOperationBusyChanged: busy.add,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final general = find.byKey(const ValueKey('settings-rail-general'));
      await tester.ensureVisible(general);
      await tester.pumpAndSettle();
      await tester.tap(general);
      await tester.pumpAndSettle();

      final deviceField = find.byKey(
        const ValueKey('settings-field-Device name'),
      );
      await tester.ensureVisible(deviceField);
      await tester.pumpAndSettle();
      await tester.enterText(deviceField, 'Unsaved device');
      await tester.pump();
      expect(dirty, isNotEmpty);
      expect(dirty.last, isTrue);

      busy.clear();
      final startupSwitch = find.byKey(
        const ValueKey('settings-start-at-login-switch'),
      );
      await tester.ensureVisible(startupSwitch);
      await tester.pumpAndSettle();
      await tester.tap(startupSwitch);
      await tester.pump();
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      expect(registration.updates, 1);
      expect(busy, isNotEmpty);
      expect(busy.last, isTrue);
      registration.finish();
      await tester.pumpAndSettle();
      expect(busy.last, isFalse);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    },
  );

  testWidgets(
    'unsupported platform falls back display when release-ui is stored',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final stores = await makeReviewStores(
        tester,
        api: ReviewDiagnosticsApi(health: false),
        language: 'en',
      );
      addTearDown(stores.dispose);
      await tester.runAsync(
        () => stores.settingsStore.updateSettings(
          stores.settingsStore.settings.copyWith(closeBehavior: 'release-ui'),
        ),
      );
      final strings = AppStrings.fromCode('en');
      await tester.pumpWidget(
        MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: AppTheme.lightThemeFor(
            'en',
            operatingSystem: 'macos',
          ).copyWith(platform: TargetPlatform.macOS),
          home: AppStringsScope(
            strings: strings,
            child: Scaffold(
              body: SettingsPage(
                settingsStore: stores.settingsStore,
                statusStore: stores.statusStore,
                controlApi: _NoopControlApi(),
                capabilities: PlatformCapabilities.fromPlatform('windows'),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final general = find.byKey(const ValueKey('settings-rail-general'));
      await tester.ensureVisible(general);
      await tester.pumpAndSettle();
      await tester.tap(general);
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('settings-close-behavior-select')),
        findsOneWidget,
      );
      expect(find.text('Keep running in background'), findsOneWidget);
      expect(find.text('Release UI to lite tray'), findsNothing);
      expect(stores.settingsStore.settings.closeBehavior, 'release-ui');
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    },
  );
}

class _NoopControlApi extends ControlApi {
  @override
  Future<AccountProfile> accountProfile({
    required String controlServer,
    required String authToken,
    String? username,
  }) async => AccountProfile(
    email: 'review@example.com',
    username: username ?? 'Review User',
  );
}

class _DelayedStartupRegistration implements StartupRegistration {
  final _complete = Completer<void>();
  bool _enabled = false;
  int updates = 0;

  void finish() => _complete.complete();

  @override
  bool get isSupported => true;

  @override
  Future<bool> isEnabled() async => _enabled;

  @override
  Future<void> setEnabled(bool enabled) async {
    updates += 1;
    await _complete.future;
    _enabled = enabled;
  }
}
