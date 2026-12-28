import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:p2wlan_flutter_client/core/models/diagnostics_models.dart';
import 'package:p2wlan_flutter_client/core/security/secure_token_repository.dart';
import 'package:p2wlan_flutter_client/core/state/settings_store.dart';

class _Tokens implements SecureTokenRepository {
  String? token;
  bool failNextWrite = false;

  @override
  Future<String?> read() async => token;

  @override
  Future<void> write(String value) async {
    if (failNextWrite) {
      failNextWrite = false;
      throw const SecureTokenStorageException('synthetic write failure');
    }
    token = value;
  }

  @override
  Future<void> clear() async => token = null;
}

void main() {
  test('new default transport override inherits profile without arguments', () {
    expect(
      const AppSettings().desktopTransportOverrides,
      defaultDesktopTransportOverrides,
    );
    expect(
      desktopTransportArguments(const AppSettings().desktopTransportOverrides),
      isEmpty,
    );
    expect(
      AppSettings.fromJson({
        'desktopTransportOverrides': {
          'fec': 'inherit',
          'compression': 'inherit',
          'qos': 'inherit',
        },
      }).desktopTransportOverrides,
      defaultDesktopTransportOverrides,
    );
  });
  test(
    'legacy, missing, malformed and zero-like override values inherit profile',
    () {
      for (final raw in [
        <String, dynamic>{},
        {'desktopTransportOverrides': null},
        {'desktopTransportOverrides': 'invalid'},
        {
          'desktopTransportOverrides': {
            'fec': '',
            'compression': null,
            'qos': false,
          },
        },
      ]) {
        final settings = AppSettings.fromJson(raw);
        expect(
          settings.desktopTransportOverrides,
          defaultDesktopTransportOverrides,
        );
        expect(
          desktopTransportArguments(settings.desktopTransportOverrides),
          isEmpty,
        );
        expect(settings.toJson(), isNot(contains('desktopTransportOverrides')));
      }
      expect(
        AppSettings.fromJson({
          'desktopTransportOverrides': {
            'fec': 'off',
            'compression': 'auto',
            'qos': 'disabled',
          },
        }).desktopTransportOverrides,
        (
          fec: FecOverride.off,
          compression: CompressionOverride.auto,
          qos: QosOverride.disabled,
        ),
      );
    },
  );

  test('Auto and Off map explicitly and never touch bandwidth-limit profile mapping', () {
    const explicit = (
      fec: FecOverride.auto,
      compression: CompressionOverride.auto,
      qos: QosOverride.enabled,
    );
    expect(desktopTransportArguments(explicit), [
      '--fec-mode',
      'auto',
      '--compression',
      'auto',
      '--qos',
      'true',
    ]);
    const off = (
      fec: FecOverride.off,
      compression: CompressionOverride.off,
      qos: QosOverride.disabled,
    );
    expect(desktopTransportArguments(off), [
      '--fec-mode',
      'off',
      '--compression',
      'off',
      '--qos',
      'false',
    ]);
    for (final args in [
      desktopTransportArguments(explicit),
      desktopTransportArguments(off),
      desktopTransportArguments((
        fec: FecOverride.strong,
        compression: CompressionOverride.inherit,
        qos: QosOverride.inherit,
      )),
      desktopTransportArguments(defaultDesktopTransportOverrides),
    ]) {
      expect(args, isNot(contains('--max-tx-mbps')));
      expect(args, isNot(contains('max_tx_mbps')));
    }
    // A one-field change keeps the other two fields in the tuple.
    const base = (
      fec: FecOverride.light,
      compression: CompressionOverride.off,
      qos: QosOverride.enabled,
    );
    final changed = (
      fec: FecOverride.strong,
      compression: base.compression,
      qos: base.qos,
    );
    expect(changed.compression, CompressionOverride.off);
    expect(changed.qos, QosOverride.enabled);
    final restored = AppSettings.fromJson(
      const AppSettings()
          .copyWith(desktopTransportOverrides: explicit)
          .toJson(),
    );
    expect(restored.desktopTransportOverrides, explicit);
    expect(desktopTransportArguments(restored.desktopTransportOverrides), [
      '--fec-mode',
      'auto',
      '--compression',
      'auto',
      '--qos',
      'true',
    ]);
  });

  test('SettingsStore reopens explicit overrides, preserves other fields and retries failed write', () async {
    final dir = await Directory.systemTemp.createTemp('ui16-config-');
    addTearDown(() => dir.deleteSync(recursive: true));
    final file = File('${dir.path}/settings.json');
    final tokens = _Tokens();
    final store = SettingsStore(settingsFile: file, tokenRepository: tokens);
    addTearDown(store.dispose);
    await store.load();
    const override = (
      fec: FecOverride.off,
      compression: CompressionOverride.auto,
      qos: QosOverride.disabled,
    );
    await store.updateConnectionSettings(
      diagnosticsUrl: 'http://127.0.0.1:39277',
      controlServer: 'https://control.example.com',
      authToken: '',
      networkId: 'net-ui16',
      virtualIp: '10.20.0.9',
      deviceName: 'UI16 config',
      overlayCidr: '10.20.0.0/16',
      tunInterface: 'p2wlan0',
      mtu: 1380,
      udpBind: '0.0.0.0:39270',
      udpAdvertise: '',
      socketPool: 'off',
      relayServers: '',
      desktopTransportOverrides: override,
      closeBehavior: 'stop-and-quit',
    );
    final reopened = SettingsStore(settingsFile: file, tokenRepository: tokens);
    addTearDown(reopened.dispose);
    await reopened.load();
    expect(reopened.settings.desktopTransportOverrides, override);
    expect(reopened.settings.mtu, 1380);
    expect(reopened.settings.networkId, 'net-ui16');
    expect(reopened.settings.udpBind, '0.0.0.0:39270');
    expect(reopened.settings.closeBehavior, 'stop-and-quit');

    final before = reopened.settings.toJson();
    final beforeFile = await file.readAsString();
    tokens.failNextWrite = true;
    const failed = (
      fec: FecOverride.strong,
      compression: CompressionOverride.off,
      qos: QosOverride.enabled,
    );
    await expectLater(
      reopened.updateConnectionSettings(
        diagnosticsUrl: reopened.settings.diagnosticsUrl,
        controlServer: reopened.settings.controlServer,
        authToken: '',
        networkId: reopened.settings.networkId,
        virtualIp: reopened.settings.virtualIp,
        deviceName: reopened.settings.deviceName,
        overlayCidr: reopened.settings.overlayCidr,
        tunInterface: reopened.settings.tunInterface,
        mtu: reopened.settings.mtu,
        udpBind: reopened.settings.udpBind,
        udpAdvertise: reopened.settings.udpAdvertise,
        socketPool: reopened.settings.socketPool,
        relayServers: reopened.settings.relayServers,
        desktopTransportOverrides: failed,
        closeBehavior: reopened.settings.closeBehavior,
      ),
      throwsA(isA<SecureTokenStorageException>()),
    );
    expect(reopened.settings.toJson(), before);
    expect(await file.readAsString(), beforeFile);
    await reopened.updateConnectionSettings(
      diagnosticsUrl: reopened.settings.diagnosticsUrl,
      controlServer: reopened.settings.controlServer,
      authToken: '',
      networkId: reopened.settings.networkId,
      virtualIp: reopened.settings.virtualIp,
      deviceName: reopened.settings.deviceName,
      overlayCidr: reopened.settings.overlayCidr,
      tunInterface: reopened.settings.tunInterface,
      mtu: reopened.settings.mtu,
      udpBind: reopened.settings.udpBind,
      udpAdvertise: reopened.settings.udpAdvertise,
      socketPool: reopened.settings.socketPool,
      relayServers: reopened.settings.relayServers,
      desktopTransportOverrides: failed,
      closeBehavior: reopened.settings.closeBehavior,
    );
    expect(reopened.settings.desktopTransportOverrides, failed);
    final third = SettingsStore(settingsFile: file, tokenRepository: tokens);
    addTearDown(third.dispose);
    await third.load();
    expect(third.settings.desktopTransportOverrides, failed);
    expect(jsonDecode(await file.readAsString())['desktopTransportOverrides'], {
      'fec': 'strong',
      'compression': 'off',
      'qos': 'enabled',
    });
  });
}
