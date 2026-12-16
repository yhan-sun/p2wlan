import 'dart:async';

import 'package:flutter/widgets.dart';

import 'signed_client_update.dart';
import 'update_models.dart';

/// Owns at most one pending download and one verified temporary package.
class ClientUpdatePreparation extends ChangeNotifier {
  ClientUpdatePreparation({
    SignedClientUpdate? updater,
    ClientUpdateTarget? target,
  }) : _updater = updater ?? SignedClientUpdate(),
       _target = target ?? ClientUpdateTarget.current;

  final SignedClientUpdate _updater;
  final ClientUpdateTarget? _target;
  var _disposed = false;
  var _busy = false;
  String? _failedTag;
  String? _attemptedAutomatically;
  StagedClientUpdate? _staged;
  var _handedOff = false;
  UpdateCheckResult? _offer;

  bool get available =>
      _updater.configured &&
      _target != null &&
      _target != ClientUpdateTarget.androidArm64;
  bool get busy => _busy;
  UpdateCheckResult? get offer => _offer;
  bool failedFor(String tag) => tag == _failedTag;
  StagedClientUpdate? packageFor(String tag) =>
      _staged?.update.version.tag == tag ? _staged : null;

  void setOffer(UpdateCheckResult result) {
    if (_disposed) return;
    if (result.status == UpdateCheckStatus.upToDate && _offer != null) {
      _offer = null;
      _failedTag = null;
      _attemptedAutomatically = null;
      if (!_handedOff) unawaited(_discard(_staged));
      _staged = null;
      _handedOff = false;
      notifyListeners();
      return;
    }
    final tag = result.update?.version.tag;
    if (!result.hasUpdate || tag == _offer?.update?.version.tag) return;
    _offer = result;
    notifyListeners();
  }

  Future<void> prepare(
    UpdateCheckResult result, {
    bool Function()? automaticAllowed,
  }) async {
    final target = _target;
    final tag = result.update?.version.tag;
    final discoveredTag = _offer?.update?.version.tag;
    bool stillAllowed() =>
        !_disposed &&
        (discoveredTag == null ||
            _offer?.update?.version.tag == discoveredTag) &&
        (automaticAllowed?.call() ?? true);
    if (!available ||
        !stillAllowed() ||
        target == null ||
        tag == null ||
        _busy ||
        packageFor(tag) != null) {
      return;
    }
    if (automaticAllowed != null) {
      if (_attemptedAutomatically == tag) return;
      _attemptedAutomatically = tag;
    }
    _busy = true;
    _failedTag = null;
    notifyListeners();
    try {
      final verified = await _updater.verifyRelease(result, target);
      if (!stillAllowed()) return;
      final package = await _updater.download(
        verified,
        continueDownload: stillAllowed,
      );
      if (!stillAllowed()) {
        await _discard(package);
        return;
      }
      if (!_handedOff) unawaited(_discard(_staged));
      _staged = package;
      _handedOff = false;
    } on Object {
      if (stillAllowed()) _failedTag = tag;
    } finally {
      if (automaticAllowed != null && !stillAllowed()) {
        _attemptedAutomatically = null;
      }
      _busy = false;
      if (!_disposed) notifyListeners();
    }
  }

  Future<Uri?> directoryFor(String tag) async {
    final package = packageFor(tag);
    if (package == null || _disposed) return null;
    if (!await package.verifyAgain()) {
      if (_disposed || !identical(package, _staged)) return null;
      _staged = null;
      _failedTag = tag;
      notifyListeners();
      await _discard(package);
      return null;
    }
    if (_disposed || !identical(package, _staged)) return null;
    _handedOff = true;
    return package.file.parent.uri;
  }

  static Future<void> _discard(StagedClientUpdate? package) async {
    try {
      await package?.discard();
    } on Object {
      // Failure to clean a private temp directory must not trigger execution
      // or resurrect an unverified result.
    }
  }

  @override
  void dispose() {
    _disposed = true;
    if (!_handedOff) unawaited(_discard(_staged));
    super.dispose();
  }
}

class ClientUpdatePreparationScope
    extends InheritedNotifier<ClientUpdatePreparation> {
  const ClientUpdatePreparationScope({
    super.key,
    required ClientUpdatePreparation preparation,
    required super.child,
  }) : super(notifier: preparation);

  static ClientUpdatePreparation? maybeOf(BuildContext context) => context
      .dependOnInheritedWidgetOfExactType<ClientUpdatePreparationScope>()
      ?.notifier;
}
