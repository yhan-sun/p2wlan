import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' as hashes;
import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:p2wlan_flutter_client/core/update/signed_client_update.dart';
import 'package:p2wlan_flutter_client/core/update/update_models.dart';
import 'package:p2wlan_flutter_client/core/update/update_preparation.dart';

const _target = ClientUpdateTarget.macosArm64;
const _package = [20, 40, 60, 80, 100];

UpdateCheckResult _release({String installed = '1.0.4'}) => UpdateCheckResult(
  status: UpdateCheckStatus.updateAvailable,
  currentAppVersion: installed,
  currentVersion: ClientReleaseVersion.tryParseAppVersion(installed),
  update: UpdateInfo(
    version: ClientReleaseVersion.tryParseTag('v1.0.5')!,
    releaseUrl: Uri.parse(
      'https://github.com/yhan-sun/p2wlan/releases/tag/v1.0.5',
    ),
  ),
);

Map<String, Object> _asset({
  String name = 'p2wlan-macos-arm64.dmg',
  int? size,
}) => {
  'id': 'macos-arm64-dmg',
  'name': name,
  'sha256': hashes.sha256.convert(_package).toString(),
  'size': size ?? _package.length,
};

List<int> _manifest({String version = '1.0.5', List<Object>? assets}) =>
    utf8.encode(
      jsonEncode({
        'schema': 1,
        'channel': 'stable',
        'version': version,
        'artifacts': assets ?? [_asset()],
      }),
    );

class _Harness {
  _Harness(this.directory, this.signer, this.keys);
  final Directory directory;
  final Ed25519 signer;
  final SimpleKeyPair keys;

  static Future<_Harness> create() async {
    final dir = await Directory.systemTemp.createTemp('signed-updater-test-');
    addTearDown(() => dir.delete(recursive: true));
    final signer = Ed25519();
    return _Harness(dir, signer, await signer.newKeyPair());
  }

  Future<SignedClientUpdate> service({
    required List<int> trustedManifest,
    List<int>? wireManifest,
    List<int> wirePackage = _package,
    bool untrusted = false,
  }) async {
    final signature = await signer.sign(trustedManifest, keyPair: keys);
    final public = untrusted
        ? await (await signer.newKeyPair()).extractPublicKey()
        : signature.publicKey;
    return SignedClientUpdate(
      trustedPublicKey: base64Encode((public as SimplePublicKey).bytes),
      tempRoot: directory,
      transport: (uri, _) async* {
        expect(uri.host, 'github.com');
        expect(
          uri.path,
          startsWith('/yhan-sun/p2wlan/releases/download/v1.0.5/'),
        );
        if (uri.path.endsWith('/${SignedClientUpdate.manifestName}')) {
          yield wireManifest ?? trustedManifest;
        } else if (uri.path.endsWith('/${SignedClientUpdate.signatureName}')) {
          yield ascii.encode(base64Encode(signature.bytes));
        } else {
          expect(uri.path, endsWith('/${_target.filename}'));
          for (final byte in wirePackage) {
            yield [byte];
          }
        }
      },
    );
  }
}

Matcher _fails(SignedUpdateFailure why) => throwsA(
  isA<SignedUpdateException>().having((e) => e.failure, 'failure', why),
);

void main() {
  test(
    'signed metadata and exact bytes are required, including after staging',
    () async {
      final h = await _Harness.create();
      final service = await h.service(trustedManifest: _manifest());
      final verified = await service.verifyRelease(_release(), _target);
      expect(verified.version.appVersion, '1.0.5');
      final staged = await service.download(verified);
      expect(await staged.file.readAsBytes(), _package);
      expect(await staged.verifyAgain(), isTrue);
      await staged.file.writeAsBytes([0, 0, 0, 0, 0]);
      expect(await staged.verifyAgain(), isFalse);
      await staged.discard();
      expect(await h.directory.list().isEmpty, isTrue);
    },
  );

  test('no compiled trust key or no upgrade means no update request', () async {
    final disabled = SignedClientUpdate(
      trustedPublicKey: '',
      transport: (_, _) => fail('must not access the network'),
    );
    await expectLater(
      disabled.verifyRelease(_release(), _target),
      _fails(SignedUpdateFailure.unavailable),
    );
    final h = await _Harness.create();
    final service = await h.service(trustedManifest: _manifest());
    for (final installed in ['1.0.5', '1.0.6']) {
      await expectLater(
        service.verifyRelease(_release(installed: installed), _target),
        _fails(SignedUpdateFailure.unavailable),
      );
    }
  });

  test(
    'wrong trust key and any post-signature payload change are rejected',
    () async {
      final h = await _Harness.create();
      final trusted = _manifest();
      for (final service in [
        await h.service(trustedManifest: trusted, untrusted: true),
        await h.service(
          trustedManifest: trusted,
          wireManifest: [...trusted, 32],
        ),
      ]) {
        await expectLater(
          service.verifyRelease(_release(), _target),
          _fails(SignedUpdateFailure.invalidSignature),
        );
      }
    },
  );

  test(
    'even signed manifests must match release and contain a unique safe asset',
    () async {
      final h = await _Harness.create();
      for (final raw in [
        _manifest(version: '1.0.6'),
        _manifest(assets: [_asset(name: '../payload.dmg')]),
        _manifest(assets: [_asset(), _asset()]),
        _manifest(
          assets: [_asset(size: SignedClientUpdate.maxPackageBytes + 1)],
        ),
      ]) {
        final service = await h.service(trustedManifest: raw);
        await expectLater(
          service.verifyRelease(_release(), _target),
          _fails(SignedUpdateFailure.invalidManifest),
        );
      }
      final service = await h.service(trustedManifest: _manifest(assets: []));
      await expectLater(
        service.verifyRelease(_release(), _target),
        _fails(SignedUpdateFailure.unavailable),
      );
    },
  );

  test(
    'wrong digest, truncated and over-length packages are deleted',
    () async {
      final h = await _Harness.create();
      for (final wire in [
        [0, 0, 0, 0, 0],
        _package.take(4).toList(),
        [..._package, 0],
      ]) {
        final service = await h.service(
          trustedManifest: _manifest(),
          wirePackage: wire,
        );
        final verified = await service.verifyRelease(_release(), _target);
        await expectLater(
          service.download(verified),
          _fails(SignedUpdateFailure.damagedPackage),
        );
        expect(await h.directory.list().isEmpty, isTrue);
      }
    },
  );

  test(
    'automatic preparation checks its gate again before using a download',
    () async {
      final h = await _Harness.create();
      final raw = _manifest();
      final signature = await h.signer.sign(raw, keyPair: h.keys);
      var allowed = false;
      var requests = 0;
      final service = SignedClientUpdate(
        trustedPublicKey: base64Encode(
          (signature.publicKey as SimplePublicKey).bytes,
        ),
        tempRoot: h.directory,
        transport: (uri, _) async* {
          requests++;
          if (uri.path.endsWith('/${SignedClientUpdate.manifestName}')) {
            yield raw;
          } else if (uri.path.endsWith(
            '/${SignedClientUpdate.signatureName}',
          )) {
            yield ascii.encode(base64Encode(signature.bytes));
          } else {
            if (requests == 3) allowed = false; // The network became busy.
            yield _package;
          }
        },
      );
      final preparation = ClientUpdatePreparation(
        updater: service,
        target: _target,
      );
      addTearDown(preparation.dispose);
      final release = _release();
      await preparation.prepare(release, automaticAllowed: () => allowed);
      expect(requests, 0);
      allowed = true;
      await preparation.prepare(release, automaticAllowed: () => allowed);
      expect(requests, 3);
      expect(preparation.packageFor('v1.0.5'), isNull);
      expect(await h.directory.list().isEmpty, isTrue);
      allowed = true;
      await preparation.prepare(release, automaticAllowed: () => allowed);
      expect(requests, 6);
      expect(preparation.packageFor('v1.0.5'), isNotNull);
      await preparation.prepare(release, automaticAllowed: () => allowed);
      expect(requests, 6);
    },
  );

  test('only exact HTTPS GitHub asset CDN hosts can receive redirects', () {
    for (final host in [
      'https://release-assets.githubusercontent.com/path?q=1',
      'https://objects.githubusercontent.com/path',
    ]) {
      expect(SignedClientUpdate.allowsRedirect(Uri.parse(host)), isTrue);
    }
    for (final host in [
      'http://release-assets.githubusercontent.com/path',
      'https://release-assets.githubusercontent.com.attacker.test/path',
      'https://user@objects.githubusercontent.com/path',
      'https://objects.githubusercontent.com:8443/path',
      'https://objects.githubusercontent.com/path#fragment',
      'https://127.0.0.1/file',
    ]) {
      expect(SignedClientUpdate.allowsRedirect(Uri.parse(host)), isFalse);
    }
  });
}
