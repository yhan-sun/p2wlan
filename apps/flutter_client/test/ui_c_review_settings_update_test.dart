import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as hashes;
import 'package:cryptography/cryptography.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:p2wlan_flutter_client/app/app_strings.dart';
import 'package:p2wlan_flutter_client/app/app_theme.dart';
import 'package:p2wlan_flutter_client/app/navigation.dart';
import 'package:p2wlan_flutter_client/core/capabilities/platform_capabilities.dart';
import 'package:p2wlan_flutter_client/core/security/secure_token_repository.dart';
import 'package:p2wlan_flutter_client/core/state/settings_store.dart';
import 'package:p2wlan_flutter_client/core/update/signed_client_update.dart';
import 'package:p2wlan_flutter_client/core/update/update_models.dart';
import 'package:p2wlan_flutter_client/core/update/update_preparation.dart';
import 'package:p2wlan_flutter_client/core/update/update_service.dart';
import 'package:p2wlan_flutter_client/features/settings/settings_page.dart';

import 'ui06b_screenshot_helper.dart';
import 'ui_c_review_helpers.dart';

const _target = ClientUpdateTarget.macosArm64;
const _package = [20, 40, 60, 80, 100];
const _tag = 'v1.0.5';

class _UpdateTransport implements UpdateHttpTransport {
  @override
  Future<UpdateHttpResponse> get(
    Uri uri, {
    required Map<String, String> headers,
    required Duration timeout,
    required int maxResponseBytes,
  }) async => UpdateHttpResponse(
    statusCode: 200,
    body: utf8.encode(
      jsonEncode({
        'tag_name': _tag,
        'html_url': 'https://github.com/yhan-sun/p2wlan/releases/tag/$_tag',
      }),
    ),
  );
}

class _FailingAutoDownloadStore extends SettingsStore {
  _FailingAutoDownloadStore({
    required super.settingsFile,
    required super.tokenRepository,
  });

  @override
  Future<void> updateAutoDownloadClientUpdates(bool enabled) async {
    throw StateError('fixture auto-download write failed');
  }
}

class _SignedUpdateFixture {
  _SignedUpdateFixture(this.directory, this.signer, this.keys);

  final Directory directory;
  final Ed25519 signer;
  final SimpleKeyPair keys;

  static Future<_SignedUpdateFixture> create() async {
    final dir = await Directory.systemTemp.createTemp('ui_c_review_update_');
    addTearDown(() => dir.delete(recursive: true));
    final signer = Ed25519();
    return _SignedUpdateFixture(dir, signer, await signer.newKeyPair());
  }

  Future<ClientUpdatePreparation> preparation() async {
    List<int> manifest() => utf8.encode(
      jsonEncode({
        'schema': 1,
        'channel': 'stable',
        'version': '1.0.5',
        'artifacts': [
          {
            'id': _target.manifestId,
            'name': _target.filename,
            'sha256': hashes.sha256.convert(_package).toString(),
            'size': _package.length,
          },
        ],
      }),
    );
    final raw = manifest();
    final signature = await signer.sign(raw, keyPair: keys);
    final public = signature.publicKey as SimplePublicKey;
    final service = SignedClientUpdate(
      trustedPublicKey: base64Encode(public.bytes),
      tempRoot: directory,
      transport: (uri, _) async* {
        if (uri.path.endsWith('/${SignedClientUpdate.manifestName}')) {
          yield raw;
        } else if (uri.path.endsWith('/${SignedClientUpdate.signatureName}')) {
          yield ascii.encode(base64Encode(signature.bytes));
        } else {
          yield _package;
        }
      },
    );
    return ClientUpdatePreparation(updater: service, target: _target);
  }
}

Future<void> _openCategory(WidgetTester tester, String label) async {
  final back = find.byKey(const Key('settings-category-back'));
  if (back.evaluate().isNotEmpty) {
    await tester.tap(back);
    await tester.pumpAndSettle();
  }
  final rail = find.byKey(const Key('settings-category-rail'));
  final category = rail.evaluate().isNotEmpty
      ? find.descendant(of: rail, matching: find.text(label))
      : find.text(label);
  await tester.ensureVisible(category);
  await tester.pumpAndSettle();
  await tester.tap(category);
  await tester.pumpAndSettle();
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

Future<ClientUpdatePreparation> _pumpUpdateSettings(
  WidgetTester tester, {
  required ReviewStores stores,
  required ClientUpdatePreparation preparation,
  required UpdateService updateService,
}) async {
  final caps = PlatformCapabilities.fromPlatform('macos');
  await tester.pumpWidget(
    ReviewTestApp(
      child: ClientUpdatePreparationScope(
        preparation: preparation,
        child: SettingsPage(
          settingsStore: stores.settingsStore,
          statusStore: stores.statusStore,
          capabilities: caps,
          updateService: updateService,
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  await _openCategory(tester, 'About & updates');
  await tester.tap(find.byKey(const Key('settings-check-for-updates')));
  await tester.pumpAndSettle();
  expect(
    find.byKey(const ValueKey('settings-download-update')),
    findsOneWidget,
  );
  return preparation;
}

void main() {
  setUpAll(prepareUi06bScreenshotFonts);

  testWidgets(
    'update package separates preference save failure and clears retry error',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 1000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final tempDir = await tester.runAsync(
        () => Directory.systemTemp.createTemp('ui_c_review_settings_'),
      );
      addTearDown(() => tempDir!.deleteSync(recursive: true));
      final store = _FailingAutoDownloadStore(
        settingsFile: File('${tempDir!.path}/settings.json'),
        tokenRepository: InMemorySecureTokenRepository(),
      );
      final api = ReviewDiagnosticsApi(health: false);
      final stores = await makeReviewStores(
        tester,
        api: api,
        settingsStore: store,
      );
      addTearDown(stores.dispose);
      final fixture = await tester.runAsync(_SignedUpdateFixture.create);
      final preparation = await tester.runAsync(fixture!.preparation);
      addTearDown(preparation!.dispose);
      final updateService = UpdateService(
        currentAppVersion: '1.0.4',
        transport: _UpdateTransport(),
      );
      await _pumpUpdateSettings(
        tester,
        stores: stores,
        preparation: preparation,
        updateService: updateService,
      );
      final strings = AppStrings.fromCode('en');
      expect(find.byTooltip('Copy Current version'), findsOneWidget);
      final handle = tester.ensureSemantics();
      try {
        expect(
          find.bySemanticsLabel(RegExp('Copy Current version')),
          findsOneWidget,
        );
      } finally {
        handle.dispose();
      }

      await tester.tap(
        find.byKey(const ValueKey('settings-auto-download-update')),
      );
      await tester.pumpAndSettle();
      expect(find.text(strings.failedToSaveLocalSettings), findsOneWidget);
      expect(
        find.textContaining('Could not prepare the update'),
        findsNothing,
        reason: 'a failed preference save is not an update preparation failure',
      );

      // Prepare a package, corrupt it, fail the open-folder action, then retry.
      final download = find.byKey(const ValueKey('settings-download-update'));
      await tester.ensureVisible(download);
      await tester.pumpAndSettle();
      await tester.ensureVisible(download);
      await tester.pumpAndSettle();
      await tester.tap(download);
      await tester.pump();
      await _waitFor(
        tester,
        () => preparation.packageFor(_tag) != null && !preparation.busy,
      );
      await tester.pumpAndSettle();
      expect(find.text('Open download folder'), findsOneWidget);
      final staged = preparation.packageFor(_tag)!;
      await tester.runAsync(
        () => staged.file.writeAsBytes(Uint8List.fromList([0, 0, 0])),
      );
      await tester.ensureVisible(download);
      await tester.pumpAndSettle();
      expect(tester.widget<OutlinedButton>(download).onPressed, isNotNull);
      expect(await tester.runAsync(staged.verifyAgain), isFalse);
      await tester.tap(download);
      await tester.pump();
      await _waitFor(
        tester,
        () =>
            find
                .textContaining('Could not prepare the update')
                .evaluate()
                .isNotEmpty &&
            tester.widget<OutlinedButton>(download).onPressed != null,
      );
      expect(
        find.textContaining('Could not prepare the update'),
        findsOneWidget,
      );
      await saveUi06bScreenshot(tester, 'C-review-update-package-error-en');

      await tester.ensureVisible(download);
      await tester.pumpAndSettle();
      expect(find.text('Verify and download'), findsOneWidget);
      expect(tester.widget<OutlinedButton>(download).onPressed, isNotNull);
      await tester.tap(download);
      await tester.pump();
      await _waitFor(
        tester,
        () => preparation.packageFor(_tag) != null && !preparation.busy,
      );
      await tester.pumpAndSettle();
      expect(
        find.textContaining('Could not prepare the update'),
        findsNothing,
        reason: 'a successful retry must clear the previous package error',
      );
      await saveUi06bScreenshot(tester, 'C-review-update-package-recovered-en');
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'shell keeps Settings drafts and category across sessionRevision save',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final api = ReviewDiagnosticsApi(health: false);
      final stores = await makeReviewStores(tester, api: api, language: 'en');
      addTearDown(stores.dispose);
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.lightTheme.copyWith(platform: TargetPlatform.macOS),
          home: AppStringsScope(
            strings: AppStrings.fromCode('en'),
            child: P2WlanShell(
              settingsStore: stores.settingsStore,
              statusStore: stores.statusStore,
              capabilities: PlatformCapabilities.fromPlatform('macos'),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('sidebar-settings')));
      await tester.pumpAndSettle();
      await _openCategory(tester, 'Advanced Network');
      final mtuField = find.byKey(const ValueKey('settings-field-MTU'));
      await tester.ensureVisible(mtuField);
      await tester.enterText(mtuField, '1280');
      await tester.pump();
      await _openCategory(tester, 'Account & Connection');
      await tester.tap(find.text('Change credential'));
      await tester.pump();
      final tokenField = find.byKey(
        const ValueKey('settings-field-Auth token'),
      );
      await tester.ensureVisible(tokenField);
      await tester.enterText(tokenField, 'replacement-account-token');
      await tester.pumpAndSettle();
      final save = find.byKey(const Key('settings-save-button'));
      await tester.ensureVisible(save);
      await tester.pumpAndSettle();
      await tester.tap(save);
      await tester.pump();
      await _waitFor(
        tester,
        () =>
            stores.settingsStore.settings.authToken ==
                'replacement-account-token' &&
            find.byKey(const Key('settings-save-button')).evaluate().isEmpty,
      );
      await tester.pumpAndSettle();
      await _openCategory(tester, 'Advanced Network');
      final mtuAfter = find.byKey(const ValueKey('settings-field-MTU'));
      expect(
        tester.widget<TextField>(mtuAfter).controller!.text,
        '1280',
        reason: 'own session-revision save must not recreate Settings and lose drafts',
      );
      expect(find.byKey(const Key('settings-save-button')), findsOneWidget);
      await saveUi06bScreenshot(tester, 'C-review-settings-draft-preserved-en');
      expect(tester.takeException(), isNull);
    },
  );

  test(
    'connection settings clear old account identity only on session change',
    () async {
      final tempDir = Directory.systemTemp.createTempSync(
        'ui_c_review_identity_',
      );
      addTearDown(() => tempDir.deleteSync(recursive: true));
      final store = SettingsStore(
        settingsFile: File('${tempDir.path}/settings.json'),
        tokenRepository: InMemorySecureTokenRepository(),
      );
      addTearDown(store.dispose);
      await store.load();
      Future<void> save({
        required String server,
        required String token,
        String virtualIp = '',
      }) => store.updateConnectionSettings(
        diagnosticsUrl: store.settings.diagnosticsUrl,
        controlServer: server,
        authToken: token,
        networkId: store.settings.networkId,
        virtualIp: virtualIp,
        deviceName: store.settings.deviceName,
        overlayCidr: store.settings.overlayCidr,
        tunInterface: store.settings.tunInterface,
        mtu: store.settings.mtu,
        udpBind: store.settings.udpBind,
        udpAdvertise: store.settings.udpAdvertise,
        socketPool: store.settings.socketPool,
        relayServers: store.settings.relayServers,
        closeBehavior: store.settings.closeBehavior,
      );

      await save(server: 'https://old.example.com', token: 'old-token');
      await store.updateAccountIdentity(
        email: 'old@example.com',
        username: 'old-user',
      );
      expect(store.settings.accountUsername, 'old-user');
      await save(
        server: 'https://old.example.com',
        token: 'old-token',
        virtualIp: '10.20.0.99',
      );
      expect(store.settings.accountUsername, 'old-user');

      await save(
        server: 'https://new.example.com',
        token: 'new-token',
        virtualIp: '10.20.0.99',
      );
      expect(store.settings.accountEmail, isEmpty);
      expect(store.settings.accountUsername, isEmpty);
    },
  );

  testWidgets('settings reflects an automatically offered update in status', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1280, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final api = ReviewDiagnosticsApi(health: false);
    final stores = await makeReviewStores(tester, api: api, language: 'en');
    addTearDown(stores.dispose);
    final fixture = await tester.runAsync(_SignedUpdateFixture.create);
    final preparation = await tester.runAsync(fixture!.preparation);
    addTearDown(preparation!.dispose);
    preparation.setOffer(
      UpdateCheckResult(
        status: UpdateCheckStatus.updateAvailable,
        currentAppVersion: '1.0.4',
        currentVersion: ClientReleaseVersion.tryParseAppVersion('1.0.4'),
        update: UpdateInfo(
          version: ClientReleaseVersion.tryParseTag(_tag)!,
          releaseUrl: Uri.parse(
            'https://github.com/yhan-sun/p2wlan/releases/tag/$_tag',
          ),
        ),
      ),
    );
    await tester.pumpWidget(
      ReviewTestApp(
        child: ClientUpdatePreparationScope(
          preparation: preparation,
          child: SettingsPage(
            settingsStore: stores.settingsStore,
            statusStore: stores.statusStore,
            capabilities: PlatformCapabilities.fromPlatform('macos'),
            updateService: UpdateService(
              currentAppVersion: '1.0.4',
              transport: _UpdateTransport(),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await _openCategory(tester, 'About & updates');
    expect(find.text('Update v1.0.5 available'), findsOneWidget);
    expect(find.text('Not checked'), findsNothing);
    expect(find.text('v1.0.5'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  test('loopback diagnostics URL validation is localized in all locales', () {
    const raw = 'Diagnostics URL must use localhost or a loopback address';
    for (final code in ['en', 'zh-Hans', 'zh-Hant', 'ja', 'ko']) {
      final strings = AppStrings.fromCode(code);
      final localized = strings.diagnosticsUrlError(raw);
      expect(localized, isNotEmpty);
      if (code != 'en') expect(localized, isNot(raw));
    }
  });
}
