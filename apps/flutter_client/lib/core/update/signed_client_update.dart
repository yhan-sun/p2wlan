import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as hashes;
import 'package:cryptography/cryptography.dart';

import 'update_models.dart';
import 'update_service.dart';

enum SignedUpdateFailure {
  unavailable,
  invalidSignature,
  invalidManifest,
  unexpectedResponse,
  damagedPackage,
}

class SignedUpdateException implements Exception {
  const SignedUpdateException(this.failure);

  final SignedUpdateFailure failure;
}

/// Only IDs recognized by this client can be selected from a signed manifest.
/// Archive distributions have no installer and are intentionally absent.
enum ClientUpdateTarget {
  macosArm64('macos-arm64-dmg', 'p2wlan-macos-arm64.dmg'),
  macosX64('macos-x64-dmg', 'p2wlan-macos-x64.dmg'),
  windowsX64('windows-x64-setup', 'p2wlan-windows-x64-setup.exe'),
  linuxX64('linux-x64-tar', 'p2wlan-linux-x64.tar.gz'),
  androidArm64('android-arm64-apk', 'p2wlan-android-arm64-release.apk');

  const ClientUpdateTarget(this.manifestId, this.filename);
  final String manifestId;
  final String filename;

  static ClientUpdateTarget? get current => switch (Abi.current()) {
    Abi.macosArm64 => macosArm64,
    Abi.macosX64 => macosX64,
    Abi.windowsX64 => windowsX64,
    Abi.linuxX64 => linuxX64,
    Abi.androidArm64 => androidArm64,
    _ => null,
  };
}

/// Carries a package description that was verified against the baked-in key.
class VerifiedClientUpdate {
  const VerifiedClientUpdate._(
    this.version,
    this.target,
    this.size,
    this.digest,
  );

  final ClientReleaseVersion version;
  final ClientUpdateTarget target;
  final int size;
  final String digest;

  Uri get uri => SignedClientUpdate.assetUri(version, target.filename);
}

/// A verified download in a new private temp directory. Keep it outside
/// executable directories; handing it to an installer is a separate action.
class StagedClientUpdate {
  const StagedClientUpdate._(this.update, this.file, this._directory);

  final VerifiedClientUpdate update;
  final File file;
  final Directory _directory;

  Future<bool> verifyAgain() async {
    try {
      if (await FileSystemEntity.type(file.path, followLinks: false) !=
              FileSystemEntityType.file ||
          await file.length() != update.size) {
        return false;
      }
      return (await hashes.sha256.bind(file.openRead()).first).toString() ==
          update.digest;
    } on FileSystemException {
      return false;
    }
  }

  Future<void> discard() async {
    try {
      await _directory.delete(recursive: true);
    } on FileSystemException {
      if (await _directory.exists()) rethrow;
    }
  }
}

typedef UpdateByteStream = Stream<List<int>> Function(
  Uri uri,
  Duration timeout,
);

/// The new version announcement is not a trust root. We only use it to find
/// the two sidecars at a fixed location, and verify the exact manifest bytes.
class SignedClientUpdate {
  SignedClientUpdate({
    String trustedPublicKey = const String.fromEnvironment(
      'P2WLAN_CLIENT_UPDATE_PUBLIC_KEY',
    ),
    UpdateByteStream? transport,
    this.tempRoot,
  }) : _key = _decodeBase64(trustedPublicKey, 32),
       _transport = transport ?? _readGitHub;

  static const manifestName = 'CLIENT-UPDATE-v1.json';
  static const signatureName = 'CLIENT-UPDATE-v1.json.sig';
  static const maxPackageBytes = 512 * 1024 * 1024;
  static const _manifestLimit = 32 * 1024;
  static const _checkTimeout = Duration(seconds: 10);
  static const _downloadTimeout = Duration(minutes: 10);
  static final _sha256 = RegExp(r'^[a-f0-9]{64}$');

  final List<int>? _key;
  final UpdateByteStream _transport;
  final Directory? tempRoot;

  bool get configured => _key?.any((byte) => byte != 0) == true;

  static Uri assetUri(ClientReleaseVersion version, String asset) => Uri.https(
    'github.com',
    '/${UpdateService.repositoryOwner}/${UpdateService.repositoryName}/releases/download/${version.tag}/$asset',
  );

  Future<VerifiedClientUpdate> verifyRelease(
    UpdateCheckResult release,
    ClientUpdateTarget target,
  ) async {
    final announced = release.update;
    final installed = release.currentVersion;
    final key = _key;
    if (!configured ||
        key == null ||
        !release.hasUpdate ||
        announced == null ||
        installed == null ||
        announced.version.compareTo(installed) <= 0 ||
        !UpdateService.isAllowedReleaseUrl(
          announced.releaseUrl,
          announced.version,
        )) {
      throw const SignedUpdateException(SignedUpdateFailure.unavailable);
    }

    final raw = await _readSmall(
      assetUri(announced.version, manifestName),
      _manifestLimit,
    );
    final signatureFile = await _readSmall(
      assetUri(announced.version, signatureName),
      128,
    );
    final signature = _decodeBase64(
      ascii.decode(signatureFile, allowInvalid: true).trim(),
      64,
    );
    if (signature == null ||
        !await Ed25519().verify(
          raw,
          signature: Signature(
            signature,
            publicKey: SimplePublicKey(key, type: KeyPairType.ed25519),
          ),
        )) {
      throw const SignedUpdateException(SignedUpdateFailure.invalidSignature);
    }
    return _parse(raw, announced.version, target);
  }

  static VerifiedClientUpdate _parse(
    List<int> raw,
    ClientReleaseVersion version,
    ClientUpdateTarget target,
  ) {
    const invalid = SignedUpdateException(SignedUpdateFailure.invalidManifest);
    final Object? json;
    try {
      json = jsonDecode(utf8.decode(raw));
    } on FormatException {
      throw invalid;
    }
    if (json is! Map<String, dynamic> ||
        json['schema'] is! int ||
        json['schema'] != 1 ||
        json['channel'] != 'stable' ||
        json['version'] != version.appVersion ||
        json['artifacts'] is! List ||
        (json['artifacts'] as List).length > 32) {
      throw invalid;
    }
    final ids = <String>{};
    final names = <String>{};
    VerifiedClientUpdate? selected;
    for (final asset in json['artifacts'] as List) {
      if (asset is! Map<String, dynamic>) throw invalid;
      final id = asset['id'];
      final name = asset['name'];
      final size = asset['size'];
      final digest = asset['sha256'];
      if (id is! String ||
          !ids.add(id) ||
          name is! String ||
          !names.add(name) ||
          size is! int ||
          size <= 0 ||
          size > maxPackageBytes ||
          digest is! String ||
          !_sha256.hasMatch(digest) ||
          digest.length != 64) {
        throw invalid;
      }
      if (id == target.manifestId) {
        if (name != target.filename) throw invalid;
        selected = VerifiedClientUpdate._(version, target, size, digest);
      }
    }
    return selected ??
        (throw const SignedUpdateException(SignedUpdateFailure.unavailable));
  }

  Future<StagedClientUpdate> download(
    VerifiedClientUpdate update, {
    bool Function()? continueDownload,
  }) async {
    if (continueDownload?.call() == false) {
      throw const SignedUpdateException(SignedUpdateFailure.unavailable);
    }
    final directory = await (tempRoot ?? Directory.systemTemp).createTemp(
      'p2wlan-update-',
    );
    final file = File(
      '${directory.path}${Platform.pathSeparator}${update.target.filename}',
    );
    final staged = StagedClientUpdate._(update, file, directory);
    try {
      await file.create(exclusive: true);
      final out = await file.open(mode: FileMode.writeOnly);
      try {
        var remaining = update.size;
        final deadline = Stopwatch()..start();
        await for (final bytes in _transport(
          update.uri,
          _downloadTimeout,
        ).timeout(_downloadTimeout)) {
          if (continueDownload?.call() == false) {
            throw const SignedUpdateException(SignedUpdateFailure.unavailable);
          }
          if (deadline.elapsed >= _downloadTimeout ||
              bytes.length > remaining) {
            throw const SignedUpdateException(
              SignedUpdateFailure.damagedPackage,
            );
          }
          remaining -= bytes.length;
          await out.writeFrom(bytes);
        }
        if (remaining != 0) {
          throw const SignedUpdateException(SignedUpdateFailure.damagedPackage);
        }
      } finally {
        await out.close();
      }
      if (!await staged.verifyAgain()) {
        throw const SignedUpdateException(SignedUpdateFailure.damagedPackage);
      }
      return staged;
    } catch (_) {
      await staged.discard();
      rethrow;
    }
  }

  Future<List<int>> _readSmall(Uri uri, int maximum) async {
    final result = BytesBuilder(copy: true);
    final deadline = Stopwatch()..start();
    await for (final bytes in _transport(
      uri,
      _checkTimeout,
    ).timeout(_checkTimeout)) {
      if (deadline.elapsed >= _checkTimeout ||
          bytes.length > maximum - result.length) {
        throw const SignedUpdateException(
          SignedUpdateFailure.unexpectedResponse,
        );
      }
      result.add(bytes);
    }
    return result.takeBytes();
  }

  static List<int>? _decodeBase64(String value, int length) {
    final encodedLength = ((length + 2) ~/ 3) * 4;
    if (value.length != encodedLength) return null;
    try {
      final decoded = base64.decode(value);
      return decoded.length == length && base64.encode(decoded) == value
          ? decoded
          : null;
    } on FormatException {
      return null;
    }
  }

  static bool allowsRedirect(Uri uri) =>
      uri.scheme == 'https' &&
      uri.userInfo.isEmpty &&
      uri.port == 443 &&
      uri.fragment.isEmpty &&
      const {
        'release-assets.githubusercontent.com',
        'objects.githubusercontent.com',
      }.contains(uri.host);

  static Stream<List<int>> _readGitHub(Uri original, Duration timeout) async* {
    final client = HttpClient()
      ..connectionTimeout = timeout
      ..autoUncompress = false;
    try {
      var uri = original;
      for (var hop = 0; hop < 4; hop++) {
        final request = await client.getUrl(uri).timeout(timeout);
        request.followRedirects = false;
        request.headers.set(HttpHeaders.userAgentHeader, 'P2WLAN updater');
        request.headers.set(HttpHeaders.acceptEncodingHeader, 'identity');
        final response = await request.close().timeout(timeout);
        if (response.statusCode == HttpStatus.ok &&
            response.compressionState ==
                HttpClientResponseCompressionState.notCompressed) {
          yield* response.timeout(timeout);
          return;
        }
        if (response.statusCode == HttpStatus.notFound) {
          throw const SignedUpdateException(SignedUpdateFailure.unavailable);
        }
        if (!const [301, 302, 303, 307, 308].contains(response.statusCode)) {
          break;
        }
        final location = response.headers.value(HttpHeaders.locationHeader);
        if (location == null || location.length > 8192) break;
        final next = uri.resolve(location);
        if (!allowsRedirect(next)) break;
        // Never buffer a redirect response, nor forward any user credentials.
        request.abort();
        uri = next;
      }
      throw const SignedUpdateException(SignedUpdateFailure.unexpectedResponse);
    } on SignedUpdateException {
      rethrow;
    } on Object {
      throw const SignedUpdateException(SignedUpdateFailure.unexpectedResponse);
    } finally {
      client.close(force: true);
    }
  }
}
