import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:p2wlan_flutter_client/core/models/diagnostics_models.dart';

Future<Map<String, dynamic>> _readFixture() async {
  final file = File('../../contracts/fixtures/desktop_transport_launch.json');
  final decoded = jsonDecode(await file.readAsString());
  if (decoded is! Map<String, dynamic>) {
    throw StateError('desktop_transport_launch.json must be a JSON object');
  }
  return decoded;
}

List<String> _argsFromJson(Object? raw) =>
    (raw as List<dynamic>).cast<String>();

void main() {
  test('Flutter generated desktop transport args match the shared Rust CLI contract', () async {
    final fixture = await _readFixture();
    expect(fixture['contractVersion'], 1);
    final cases = (fixture['cases'] as List<dynamic>)
        .cast<Map<String, dynamic>>();
    expect(cases, isNotEmpty);
    final observedArgs = <String>{};
    final observedQos = <String>{};
    var sawEmptyArgs = false;
    for (final testCase in cases) {
      final name = testCase['name'] as String;
      final flutter = testCase['flutter'] as Map<String, dynamic>;
      final overrides = (
        fec: FecOverride.values.byName(flutter['fec'] as String),
        compression: CompressionOverride.values.byName(
          flutter['compression'] as String,
        ),
        qos: QosOverride.values.byName(flutter['qos'] as String),
      );
      final actualArgs = desktopTransportArguments(overrides);
      final expectedArgs = _argsFromJson(testCase['args']);
      expect(actualArgs, expectedArgs, reason: name);
      expect(
        actualArgs.where(
          (arg) => arg.contains('max-tx') || arg.contains('max_tx'),
        ),
        isEmpty,
        reason: '$name: UI must not overwrite profile max_tx_mbps',
      );
      // Persisted settings round-trip to the same tuple and arguments.
      final settings = AppSettings.fromJson({
        'desktopTransportOverrides': {
          'fec': overrides.fec.name,
          'compression': overrides.compression.name,
          'qos': overrides.qos.name,
        },
      });
      expect(settings.desktopTransportOverrides, overrides, reason: name);
      expect(
        desktopTransportArguments(settings.desktopTransportOverrides),
        actualArgs,
        reason: name,
      );
      if (actualArgs.isEmpty) sawEmptyArgs = true;
      observedArgs.add(actualArgs.join(' '));
      if (actualArgs.contains('--qos')) {
        observedQos.add(actualArgs[actualArgs.indexOf('--qos') + 1]);
      }
    }
    expect(sawEmptyArgs, isTrue, reason: 'all-inherit must omit args');
    expect(observedQos, containsAll(['true', 'false']));
    for (final value in ['auto', 'off', 'light', 'strong']) {
      expect(
        observedArgs.any((args) => args.contains('--fec-mode $value')),
        isTrue,
        reason: 'missing shared contract coverage for fec $value',
      );
    }
    for (final value in ['auto', 'off']) {
      expect(
        observedArgs.any((args) => args.contains('--compression $value')),
        isTrue,
        reason: 'missing shared contract coverage for compression $value',
      );
    }
    // The shared fixture also pins Rust's profile migration and invalid
    // argument cases; make sure the cross-language test never silently
    // drops those required sections.
    expect(fixture['migrations'], isA<List<dynamic>>());
    expect(
      (fixture['migrations'] as List<dynamic>).length,
      greaterThanOrEqualTo(3),
    );
    expect(fixture['invalid_args'], isA<List<dynamic>>());
    expect(
      (fixture['invalid_args'] as List<dynamic>).length,
      greaterThanOrEqualTo(5),
    );
    expect(fixture['retry'], isA<Map<String, dynamic>>());
    expect(fixture['generated_default'], isA<Map<String, dynamic>>());
  });
}
