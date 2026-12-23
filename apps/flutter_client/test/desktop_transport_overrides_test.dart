import 'package:flutter_test/flutter_test.dart';
import 'package:p2wlan_flutter_client/core/models/diagnostics_models.dart';
import 'package:p2wlan_flutter_client/core/capabilities/platform_capabilities.dart';

void main() {
  test('legacy and malformed settings inherit the native profile', () {
    for (final raw in [
      <String, dynamic>{},
      {'desktopTransportOverrides': 'invalid'},
      {
        'desktopTransportOverrides': {
          'fec': 'unknown',
          'compression': 3,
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
  });

  test('only deliberate launch overrides become command line arguments', () {
    const overrides = (
      fec: FecOverride.off,
      compression: CompressionOverride.inherit,
      qos: QosOverride.disabled,
    );
    final settings = const AppSettings().copyWith(
      desktopTransportOverrides: overrides,
    );
    final restored = AppSettings.fromJson(settings.toJson())
        .copyWith(deviceName: 'another');
    expect(restored.desktopTransportOverrides, overrides);
    expect(desktopTransportArguments(restored.desktopTransportOverrides), [
      '--fec-mode',
      'off',
      '--qos',
      'false',
    ]);
    expect(
      desktopTransportArguments((
        fec: FecOverride.strong,
        compression: CompressionOverride.auto,
        qos: QosOverride.enabled,
      )),
      ['--fec-mode', 'strong', '--compression', 'auto', '--qos', 'true'],
    );
    final inherit = restored.copyWith(
      desktopTransportOverrides: defaultDesktopTransportOverrides,
    );
    expect(inherit.toJson(), isNot(contains('desktopTransportOverrides')));
    expect(
      desktopTransportArguments(inherit.desktopTransportOverrides),
      isEmpty,
    );
  });

  test('transport overrides belong only to desktop hosts', () {
    for (final platform in ['windows', 'macos', 'linux']) {
      expect(
        PlatformCapabilities.fromPlatform(platform)
            .canConfigureTransportOverrides,
        isTrue,
      );
    }
    for (final platform in ['android', 'ios', 'ohos', 'web']) {
      expect(
        PlatformCapabilities.fromPlatform(platform)
            .canConfigureTransportOverrides,
        isFalse,
      );
    }
    expect(
      PlatformCapabilities.fromPlatform('windows')
          .withDaemonCapabilities({'canControlLocalDaemon': false})
          .canConfigureTransportOverrides,
      isFalse,
    );
  });
}
