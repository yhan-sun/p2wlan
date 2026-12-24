/// Lightweight opt-in instrumentation for hot UI derivation phases.
///
/// Production leaves [onSample] null, so measurement only adds a null check.
/// Performance tests install a collector to attribute time to named phases.
typedef UiPerfSampleCallback = void Function(String phase, int micros);

abstract final class UiPerfProbe {
  static UiPerfSampleCallback? onSample;

  static T measure<T>(String phase, T Function() action) {
    final callback = onSample;
    if (callback == null) return action();
    final stopwatch = Stopwatch()..start();
    final result = action();
    stopwatch.stop();
    callback(phase, stopwatch.elapsedMicroseconds);
    return result;
  }
}
