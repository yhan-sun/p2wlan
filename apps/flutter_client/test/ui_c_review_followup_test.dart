import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:p2wlan_flutter_client/app/app_strings.dart';
import 'package:p2wlan_flutter_client/app/app_theme.dart';
import 'package:p2wlan_flutter_client/app/p2wlan_app.dart';
import 'package:p2wlan_flutter_client/core/api/control_api.dart';
import 'package:p2wlan_flutter_client/core/build_info.dart';
import 'package:p2wlan_flutter_client/core/capabilities/platform_capabilities.dart';
import 'package:p2wlan_flutter_client/core/diagnostics/session_log_bundle.dart';
import 'package:p2wlan_flutter_client/core/models/diagnostics_models.dart';
import 'package:p2wlan_flutter_client/core/platform/windows_startup_registration.dart';
import 'package:p2wlan_flutter_client/core/security/secure_token_repository.dart';
import 'package:p2wlan_flutter_client/core/state/settings_store.dart';
import 'package:p2wlan_flutter_client/core/update/update_models.dart';
import 'package:p2wlan_flutter_client/core/update/update_service.dart';
import 'package:p2wlan_flutter_client/features/settings/settings_page.dart';

import 'ui06b_screenshot_helper.dart';
import 'ui_c_review_helpers.dart';

class _ControllableSettingsStore extends SettingsStore {
  _ControllableSettingsStore({
    required super.settingsFile,
    required super.tokenRepository,
  });

  bool failConnectionSave = false;
  bool failNextLanguageSave = false;

  @override
  Future<void> updateConnectionSettings({
    required String diagnosticsUrl,
    required String controlServer,
    required String authToken,
    required String networkId,
    required String virtualIp,
    required String deviceName,
    required String overlayCidr,
    required String tunInterface,
    required int mtu,
    required String udpBind,
    required String udpAdvertise,
    required String socketPool,
    required String relayServers,
    DesktopTransportOverrides? desktopTransportOverrides,
    required String closeBehavior,
  }) async {
    if (failConnectionSave) {
      throw StateError('fixture settings save failure');
    }
    await super.updateConnectionSettings(
      diagnosticsUrl: diagnosticsUrl,
      controlServer: controlServer,
      authToken: authToken,
      networkId: networkId,
      virtualIp: virtualIp,
      deviceName: deviceName,
      overlayCidr: overlayCidr,
      tunInterface: tunInterface,
      mtu: mtu,
      udpBind: udpBind,
      udpAdvertise: udpAdvertise,
      socketPool: socketPool,
      relayServers: relayServers,
      desktopTransportOverrides: desktopTransportOverrides,
      closeBehavior: closeBehavior,
    );
  }

  @override
  Future<void> updateLanguageCode(String languageCode) async {
    if (failNextLanguageSave) {
      failNextLanguageSave = false;
      throw StateError('fixture language save failure');
    }
    await super.updateLanguageCode(languageCode);
  }
}

class _QuietStartupRegistration implements StartupRegistration {
  const _QuietStartupRegistration();

  @override
  bool get isSupported => false;

  @override
  Future<bool> isEnabled() async => false;

  @override
  Future<void> setEnabled(bool enabled) async {}
}

class _FlakyStartupRegistration implements StartupRegistration {
  var failRead = true;
  var enabled = false;

  @override
  bool get isSupported => true;

  @override
  Future<bool> isEnabled() async {
    if (failRead) {
      failRead = false;
      throw const StartupRegistrationException();
    }
    return enabled;
  }

  @override
  Future<void> setEnabled(bool enabled) async {
    this.enabled = enabled;
  }
}

class _UploadControlApi extends ControlApi {
  _UploadControlApi(this.attempts);

  final List<Future<SupportLogUploadResult> Function()> attempts;
  var calls = 0;

  @override
  Future<SupportLogUploadResult> uploadSupportLogs({
    required String controlServer,
    required String authToken,
    required String deviceName,
    required ClientBuildInfo clientBuild,
    required DaemonBuildInfo? daemonBuild,
    required Iterable<SessionLogFile> files,
    String? mainStatusSummary,
    Iterable<String> roomProfileIds = const [],
    Iterable<String> omittedRoomProfileIds = const [],
  }) {
    calls += 1;
    return attempts[calls - 1]();
  }
}

class _SettingsHost extends StatelessWidget {
  const _SettingsHost({
    required this.stores,
    this.controlApi,
    this.startupRegistration,
    this.updateService,
  });

  final ReviewStores stores;
  final ControlApi? controlApi;
  final StartupRegistration? startupRegistration;
  final UpdateService? updateService;

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: stores.settingsStore,
      builder: (context, _) => MaterialApp(
        theme: AppTheme.lightTheme.copyWith(platform: TargetPlatform.macOS),
        home: AppStringsScope(
          strings: AppStrings.fromCode(
            stores.settingsStore.settings.languageCode,
          ),
          child: ScaffoldMessenger(
            child: Scaffold(
              body: SettingsPage(
                settingsStore: stores.settingsStore,
                statusStore: stores.statusStore,
                capabilities: PlatformCapabilities.fromPlatform('macos'),
                controlApi: controlApi,
                startupRegistration:
                    startupRegistration ?? const _QuietStartupRegistration(),
                updateService: updateService,
                sessionLogBundleLoader: () async =>
                    const CurrentSessionLogBundle(
                      files: [
                        SessionLogFile(
                          name: 'p2wlan-client.log',
                          content: 'synthetic review follow-up log line',
                        ),
                      ],
                    ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

Future<void> _pumpHost(
  WidgetTester tester,
  ReviewStores stores, {
  ControlApi? controlApi,
  StartupRegistration? startupRegistration,
  UpdateService? updateService,
}) async {
  tester.view.physicalSize = const Size(1280, 1000);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(
    _SettingsHost(
      stores: stores,
      controlApi: controlApi,
      startupRegistration: startupRegistration,
      updateService: updateService,
    ),
  );
  await tester.pumpAndSettle();
}

Future<void> _openCategory(WidgetTester tester, String name) async {
  final target = find.byKey(ValueKey('settings-rail-$name'));
  await tester.ensureVisible(target);
  await tester.pumpAndSettle();
  await tester.tap(target);
  await tester.pumpAndSettle();
}

Finder _field(String label) => find.byWidgetPredicate(
  (widget) =>
      widget is TextField &&
      (widget.key == ValueKey('settings-field-$label') ||
          widget.decoration?.labelText == label),
);

Future<void> _tapSave(WidgetTester tester) async {
  final save = find.byKey(const Key('settings-save-button'));
  expect(save, findsOneWidget);
  await tester.ensureVisible(save);
  await tester.pumpAndSettle();
  await tester.tap(save);
  await tester.pump();
}

Future<void> _waitFor(WidgetTester tester, bool Function() condition) async {
  for (var i = 0; i < 80 && !condition(); i += 1) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 25)),
    );
    await tester.pump();
  }
  expect(condition(), isTrue);
}

Future<void> _switchLanguageExternally(
  WidgetTester tester,
  ReviewStores stores,
  String code,
) async {
  await tester.runAsync(() => stores.settingsStore.updateLanguageCode(code));
  await tester.pumpAndSettle();
}

Future<void> _chooseLanguage(WidgetTester tester, String label) async {
  final select = find.byKey(const ValueKey('settings-language-select'));
  await tester.ensureVisible(select);
  await tester.pumpAndSettle();
  await tester.tap(
    find.descendant(of: select, matching: find.byType(OutlinedButton)),
  );
  await tester.pumpAndSettle();
  await tester.tap(find.text(label).last);
  await tester.pump();
}

Future<void> _confirmLogUpload(WidgetTester tester, AppStrings strings) async {
  await tester.ensureVisible(
    find.byKey(const Key('settings-upload-current-session-logs')),
  );
  await tester.pumpAndSettle();
  await tester.tap(
    find.byKey(const Key('settings-upload-current-session-logs')),
  );
  await tester.pumpAndSettle();
  await tester.tap(find.text(strings.uploadLogsConfirm));
  await tester.pump();
}

const _updateTag = 'v1.0.6';
const _updateUrl = 'https://github.com/yhan-sun/p2wlan/releases/tag/v1.0.6';

UpdateCheckResult _availableUpdate() => UpdateCheckResult(
  status: UpdateCheckStatus.updateAvailable,
  currentAppVersion: '1.0.5',
  currentVersion: ClientReleaseVersion.tryParseAppVersion('1.0.5'),
  update: UpdateInfo(
    version: ClientReleaseVersion.tryParseTag(_updateTag)!,
    releaseUrl: Uri.parse(_updateUrl),
  ),
);

class _ReleaseTransport implements UpdateHttpTransport {
  @override
  Future<UpdateHttpResponse> get(
    Uri uri, {
    required Map<String, String> headers,
    required Duration timeout,
    required int maxResponseBytes,
  }) async => UpdateHttpResponse(
    statusCode: 200,
    body: utf8.encode(
      jsonEncode({'tag_name': _updateTag, 'html_url': _updateUrl}),
    ),
  );
}

Future<ReviewStores> _appendStores(
  WidgetTester tester, {
  SettingsStore? settingsStore,
  String language = 'en',
  String authToken = '',
}) async {
  final stores = await makeReviewStores(
    tester,
    api: ReviewDiagnosticsApi(health: false),
    language: language,
    authToken: authToken,
    settingsStore: settingsStore,
  );
  addTearDown(stores.dispose);
  return stores;
}

void main() {
  setUpAll(prepareUi06bScreenshotFonts);

  testWidgets(
    'settings field error re-localizes while preserving draft and save action',
    (tester) async {
      final stores = await _appendStores(tester);
      await _pumpHost(tester, stores);
      await _openCategory(tester, 'advancedNetwork');
      final mtu = _field('MTU');
      await tester.enterText(mtu, '1280');
      await tester.pumpAndSettle();
      await _openCategory(tester, 'general');
      final device = _field('Device name');
      await tester.enterText(device, '');
      await tester.pumpAndSettle();
      await _tapSave(tester);
      await tester.pumpAndSettle();
      final en = AppStrings.fromCode('en');
      expect(
        tester.widget<TextField>(device).decoration!.errorText,
        en.settingsDeviceNameRequiredDraft,
      );
      expect(find.byKey(const Key('settings-save-button')), findsOneWidget);

      await _switchLanguageExternally(tester, stores, 'zh-Hans');
      final zh = AppStrings.fromCode('zh-Hans');
      final zhDevice = _field(zh.deviceName);
      expect(
        tester.widget<TextField>(zhDevice).decoration!.errorText,
        zh.settingsDeviceNameRequiredDraft,
      );
      expect(find.text(en.settingsDeviceNameRequiredDraft), findsNothing);
      expect(tester.widget<TextField>(zhDevice).controller!.text, '');
      expect(find.byKey(const Key('settings-save-button')), findsOneWidget);
      await saveUi06bScreenshot(
        tester,
        'C-followup-settings-zh-validation-retry',
      );

      await _openCategory(tester, 'advancedNetwork');
      expect(tester.widget<TextField>(_field(zh.mtu)).controller!.text, '1280');
      expect(find.byKey(const Key('settings-save-button')), findsOneWidget);
      await _openCategory(tester, 'general');
      expect(
        tester.widget<TextField>(_field(zh.deviceName)).decoration!.errorText,
        zh.settingsDeviceNameRequiredDraft,
      );
      await tester.enterText(_field(zh.deviceName), 'Recovered device');
      await tester.pumpAndSettle();
      await _tapSave(tester);
      await _waitFor(
        tester,
        () => stores.settingsStore.settings.deviceName == 'Recovered device',
      );
      await tester.pumpAndSettle();
      expect(
        tester.widget<TextField>(_field(zh.deviceName)).decoration!.errorText,
        isNull,
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'settings form save error re-localizes and retry keeps the draft',
    (tester) async {
      final tempDir = await tester.runAsync(
        () => Directory.systemTemp.createTemp('ui_c_review_followup_'),
      );
      addTearDown(() => tempDir!.deleteSync(recursive: true));
      final store = _ControllableSettingsStore(
        settingsFile: File('${tempDir!.path}/settings.json'),
        tokenRepository: InMemorySecureTokenRepository(),
      )..failConnectionSave = true;
      final stores = await _appendStores(tester, settingsStore: store);
      await _pumpHost(tester, stores);
      await _openCategory(tester, 'general');
      await tester.enterText(_field('Device name'), 'Unsaved recovery name');
      await tester.pumpAndSettle();
      await _tapSave(tester);
      await tester.pumpAndSettle();
      final en = AppStrings.fromCode('en');
      expect(find.text(en.settingsSaveFailed), findsOneWidget);
      expect(find.byKey(const Key('settings-save-button')), findsOneWidget);
      expect(
        tester.widget<TextField>(_field('Device name')).controller!.text,
        'Unsaved recovery name',
      );

      await _switchLanguageExternally(tester, stores, 'zh-Hans');
      final zh = AppStrings.fromCode('zh-Hans');
      expect(find.text(en.settingsSaveFailed), findsNothing);
      expect(find.text(zh.settingsSaveFailed), findsOneWidget);
      expect(
        tester.widget<TextField>(_field(zh.deviceName)).controller!.text,
        'Unsaved recovery name',
      );
      expect(find.byKey(const Key('settings-save-button')), findsOneWidget);

      store.failConnectionSave = false;
      await _tapSave(tester);
      await _waitFor(
        tester,
        () =>
            stores.settingsStore.settings.deviceName == 'Unsaved recovery name',
      );
      await tester.pumpAndSettle();
      expect(find.text(zh.settingsSaveFailed), findsNothing);
      expect(
        tester.widget<TextField>(_field(zh.deviceName)).decoration!.errorText,
        isNull,
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'settings diagnostics URL error re-localizes and keeps the invalid draft',
    (tester) async {
      final stores = await _appendStores(tester);
      await _pumpHost(tester, stores);
      await _openCategory(tester, 'developer');
      await tester.enterText(
        _field('Diagnostics URL'),
        'ftp://127.0.0.1:39277',
      );
      await tester.pumpAndSettle();
      await _tapSave(tester);
      await tester.pumpAndSettle();
      final en = AppStrings.fromCode('en');
      expect(
        tester
            .widget<TextField>(_field('Diagnostics URL'))
            .decoration!
            .errorText,
        'Diagnostics URL must use http or https',
      );
      expect(find.byKey(const Key('settings-save-button')), findsOneWidget);

      await _switchLanguageExternally(tester, stores, 'zh-Hans');
      final zh = AppStrings.fromCode('zh-Hans');
      final zhUrl = _field(zh.diagnosticsUrl);
      expect(
        tester.widget<TextField>(zhUrl).decoration!.errorText,
        zh.diagnosticsUrlError('Diagnostics URL must use http or https'),
      );
      expect(
        tester.widget<TextField>(zhUrl).controller!.text,
        'ftp://127.0.0.1:39277',
      );
      expect(find.byKey(const Key('settings-save-button')), findsOneWidget);

      await tester.enterText(zhUrl, 'http://127.0.0.1:39278');
      await tester.pumpAndSettle();
      await _tapSave(tester);
      await _waitFor(
        tester,
        () =>
            stores.settingsStore.settings.diagnosticsUrl ==
            'http://127.0.0.1:39278/status',
      );
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<TextField>(_field(zh.diagnosticsUrl))
            .decoration!
            .errorText,
        isNull,
      );
      expect(en.settingsSaveFailed, isNotEmpty);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'settings immediate preference error re-localizes and retries the failed preference',
    (tester) async {
      final tempDir = await tester.runAsync(
        () => Directory.systemTemp.createTemp('ui_c_review_followup_pref_'),
      );
      addTearDown(() => tempDir!.deleteSync(recursive: true));
      final store = _ControllableSettingsStore(
        settingsFile: File('${tempDir!.path}/settings.json'),
        tokenRepository: InMemorySecureTokenRepository(),
      )..failNextLanguageSave = true;
      final stores = await _appendStores(tester, settingsStore: store);
      await _pumpHost(tester, stores);
      await _openCategory(tester, 'general');
      await tester.enterText(
        _field('Device name'),
        'Draft survives preference',
      );
      await tester.pumpAndSettle();
      await _chooseLanguage(tester, '简体中文');
      await tester.pumpAndSettle();
      final retry = find.byKey(const Key('settings-retry-preference'));
      await _waitFor(tester, () => retry.evaluate().isNotEmpty);
      final en = AppStrings.fromCode('en');
      expect(find.text(en.failedToSaveLocalSettings), findsOneWidget);
      expect(stores.settingsStore.settings.languageCode, 'en');

      await _switchLanguageExternally(tester, stores, 'zh-Hans');
      final zh = AppStrings.fromCode('zh-Hans');
      expect(find.text(en.failedToSaveLocalSettings), findsNothing);
      expect(find.text(zh.failedToSaveLocalSettings), findsOneWidget);
      expect(retry, findsOneWidget);
      expect(
        tester.widget<TextField>(_field(zh.deviceName)).controller!.text,
        'Draft survives preference',
      );
      expect(find.byKey(const Key('settings-save-button')), findsOneWidget);

      await tester.ensureVisible(retry);
      await tester.pumpAndSettle();
      await tester.tap(retry);
      await tester.pump();
      await _waitFor(tester, () => retry.evaluate().isEmpty);
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump();
      expect(stores.settingsStore.settings.languageCode, 'zh-Hans');
      expect(find.text(zh.failedToSaveLocalSettings), findsNothing);
      expect(
        tester.widget<TextField>(_field(zh.deviceName)).controller!.text,
        'Draft survives preference',
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'settings log upload error re-localizes and retry clears the notice',
    (tester) async {
      final stores = await _appendStores(tester, authToken: 'existing-secret');
      final api = _UploadControlApi([
        () async => throw const ControlApiException(
          '控制服务器 TLS 握手失败：https://secret.example.test',
          code: ControlApiErrorCode.networkTls,
        ),
        () async => const SupportLogUploadResult(
          uploadId: 'review-upload',
          instances: 1,
        ),
      ]);
      await _pumpHost(tester, stores, controlApi: api);
      await _openCategory(tester, 'developer');
      final en = AppStrings.fromCode('en');
      await _confirmLogUpload(tester, en);
      await _waitFor(tester, () => api.calls == 1);
      await tester.pump(const Duration(milliseconds: 200));
      await tester.pump();
      expect(find.text(en.loginErrorTlsBody), findsOneWidget);
      expect(
        tester
            .widget<OutlinedButton>(
              find.byKey(const Key('settings-upload-current-session-logs')),
            )
            .onPressed,
        isNotNull,
      );

      await _switchLanguageExternally(tester, stores, 'zh-Hans');
      final zh = AppStrings.fromCode('zh-Hans');
      expect(find.text(en.loginErrorTlsBody), findsNothing);
      expect(find.text(zh.loginErrorTlsBody), findsOneWidget);
      expect(
        tester
            .widget<OutlinedButton>(
              find.byKey(const Key('settings-upload-current-session-logs')),
            )
            .onPressed,
        isNotNull,
      );

      await _confirmLogUpload(tester, zh);
      await _waitFor(tester, () => api.calls == 2);
      await tester.pump(const Duration(milliseconds: 200));
      await tester.pump();
      expect(find.text(zh.loginErrorTlsBody), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'settings login-startup read error re-localizes and toggle retries',
    (tester) async {
      final stores = await _appendStores(tester);
      final registration = _FlakyStartupRegistration();
      await _pumpHost(tester, stores, startupRegistration: registration);
      await _openCategory(tester, 'general');
      final en = AppStrings.fromCode('en');
      final zh = AppStrings.fromCode('zh-Hans');
      final toggle = find.byKey(
        const ValueKey('settings-start-at-login-switch'),
      );
      await tester.ensureVisible(toggle);
      await tester.pumpAndSettle();
      expect(find.text(en.settingsLaunchAtLoginReadError), findsOneWidget);

      await _switchLanguageExternally(tester, stores, 'zh-Hans');
      await tester.ensureVisible(toggle);
      await tester.pumpAndSettle();
      expect(find.text(en.settingsLaunchAtLoginReadError), findsNothing);
      expect(find.text(zh.settingsLaunchAtLoginReadError), findsOneWidget);

      await tester.tap(toggle);
      await tester.pump();
      await _waitFor(
        tester,
        () => find.text(zh.settingsLaunchAtLoginReadError).evaluate().isEmpty,
      );
      await tester.pumpAndSettle();
      expect(registration.enabled, isTrue);
      expect(tester.widget<Switch>(toggle).value, isTrue);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'settings update open dedupes, reports failure once, retries and survives disposal',
    (tester) async {
      final stores = await _appendStores(tester);
      final launchers = <Completer<bool>>[];
      final service = UpdateService(
        currentAppVersion: '1.0.5',
        transport: _ReleaseTransport(),
        launcher: (uri) {
          expect(uri.toString(), _updateUrl);
          final completer = Completer<bool>();
          launchers.add(completer);
          return completer.future;
        },
        canOpenExternalUrls: true,
        releaseOpenTimeout: const Duration(milliseconds: 80),
      );
      await _pumpHost(tester, stores, updateService: service);
      await _openCategory(tester, 'about');
      await tester.tap(find.byKey(const Key('settings-check-for-updates')));
      await tester.pumpAndSettle();
      final view = find.byKey(const Key('settings-view-update'));
      expect(view, findsOneWidget);

      await tester.tap(view);
      await tester.pump();
      await tester.tap(view);
      await tester.pump();
      expect(launchers, hasLength(1));
      launchers.single.complete(false);
      await tester.pump();
      await tester.pumpAndSettle();
      final en = AppStrings.fromCode('en');
      expect(find.text(en.updateOpenFailed), findsOneWidget);
      expect(view, findsOneWidget);

      await tester.tap(view);
      await tester.pump();
      expect(launchers, hasLength(2));
      launchers.last.complete(true);
      await tester.pump();
      await tester.pumpAndSettle();
      expect(
        find.text(en.updateOpenFailed),
        findsOneWidget,
        reason: 'success must not add another failure notice',
      );

      await tester.tap(view);
      await tester.pump();
      expect(launchers, hasLength(3));
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      expect(
        await service.openReleaseOnce(_availableUpdate().update!),
        UpdateReleaseOpenResult.alreadyOpening,
      );
      expect(launchers, hasLength(3));
      // The never-returning launcher times out after the page is gone; the
      // disposed page shows no notice and the shared slot becomes retryable.
      await tester.pump(const Duration(milliseconds: 120));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      final retry = service.openReleaseOnce(_availableUpdate().update!);
      expect(launchers, hasLength(4));
      launchers.last.complete(true);
      expect(await retry, UpdateReleaseOpenResult.opened);
    },
  );

  testWidgets(
    'settings and update banner share one in-flight open and recover on retry',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 1000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final tempDir = await tester.runAsync(
        () => Directory.systemTemp.createTemp('ui_c_review_shared_open_'),
      );
      addTearDown(() => tempDir!.deleteSync(recursive: true));
      final settings = SettingsStore(
        settingsFile: File('${tempDir!.path}/settings.json'),
        tokenRepository: InMemorySecureTokenRepository(),
      );
      await tester.runAsync(settings.load);
      await tester.runAsync(
        () => settings.updateSettings(
          settings.settings.copyWith(
            controlServer: 'https://control.example.com',
            authToken: 'review-account-token',
            languageCode: 'en',
            onboardingCompleted: true,
            deviceName: 'Review workstation',
          ),
        ),
      );
      final launchers = <Completer<bool>>[];
      final service = UpdateService(
        currentAppVersion: '1.0.5',
        transport: _ReleaseTransport(),
        launcher: (uri) {
          final completer = Completer<bool>();
          launchers.add(completer);
          return completer.future;
        },
        canOpenExternalUrls: true,
      );
      await tester.pumpWidget(
        P2WlanApp(
          initialRefresh: false,
          autoStartPolling: false,
          settingsStore: settings,
          updateService: service,
          autoCheckForUpdates: true,
          automaticUpdateInterval: Duration.zero,
        ),
      );
      await _waitFor(
        tester,
        () => find
            .byKey(const Key('automatic-update-banner'))
            .evaluate()
            .isNotEmpty,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('sidebar-settings')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('settings-rail-about')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('settings-check-for-updates')));
      await tester.pumpAndSettle();
      final settingsView = find.byKey(const Key('settings-view-update'));
      final bannerOpen = find.byKey(const Key('automatic-update-open-button'));
      expect(settingsView, findsOneWidget);
      expect(bannerOpen, findsOneWidget);

      await tester.tap(settingsView);
      await tester.pump();
      expect(launchers, hasLength(1));
      await tester.tap(bannerOpen);
      await tester.pump();
      expect(
        launchers,
        hasLength(1),
        reason: 'the banner shares the settings in-flight guard',
      );
      launchers.single.complete(false);
      await tester.pump();
      await tester.pumpAndSettle();
      final en = AppStrings.fromCode('en');
      expect(find.text(en.updateOpenFailed), findsOneWidget);
      expect(find.byKey(const Key('automatic-update-banner')), findsOneWidget);
      await saveUi06bScreenshot(
        tester,
        'C-followup-update-open-inflight-failure-en',
      );

      await tester.tap(bannerOpen);
      await tester.pump();
      expect(launchers, hasLength(2));
      await tester.tap(settingsView);
      await tester.pump();
      expect(
        launchers,
        hasLength(2),
        reason: 'settings shares the banner in-flight guard',
      );
      launchers.last.complete(true);
      await tester.pump();
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('automatic-update-banner')), findsNothing);

      await tester.tap(settingsView);
      await tester.pump();
      expect(launchers, hasLength(3));
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      launchers.last.complete(false);
      await tester.pump();
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      final retry = service.openReleaseOnce(_availableUpdate().update!);
      expect(launchers, hasLength(4));
      launchers.last.complete(true);
      expect(await retry, UpdateReleaseOpenResult.opened);
      expect(tester.takeException(), isNull);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.macOS),
  );
}
