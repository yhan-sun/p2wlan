part of '../diagnostics_models.dart';

class SpeedTestResult {
  SpeedTestResult({
    required this.peerVirtualIp,
    required this.durationMs,
    required this.downloadMbps,
    required this.uploadMbps,
    required this.downloadBytes,
    required this.uploadBytes,
    this.downloadConnectMs,
    this.uploadConnectMs,
    this.wallElapsedMs,
    this.receiveLoss,
  });

  final String peerVirtualIp;
  final int durationMs;
  final double downloadMbps;
  final double uploadMbps;
  final int downloadBytes;
  final int uploadBytes;
  final int? downloadConnectMs;
  final int? uploadConnectMs;
  final int? wallElapsedMs;
  final SpeedTestReceiveLoss? receiveLoss;

  factory SpeedTestResult.fromJson(JsonMap json) {
    return SpeedTestResult(
      peerVirtualIp: _string(json['peer_virtual_ip']),
      durationMs: _int(json['duration_ms']),
      downloadMbps: _double(json['download_mbps']),
      uploadMbps: _double(json['upload_mbps']),
      downloadBytes: _int(json['download_bytes']),
      uploadBytes: _int(json['upload_bytes']),
      downloadConnectMs: _counterOrNull(json['download_connect_ms']),
      uploadConnectMs: _counterOrNull(json['upload_connect_ms']),
      wallElapsedMs: _counterOrNull(json['wall_elapsed_ms']),
      receiveLoss: SpeedTestReceiveLoss._decode(json['receive_loss']),
    );
  }
}

/// An estimate from the peer's incoming authenticated transport sequence,
/// before any redundancy recovery. It does not represent TCP retries.
class SpeedTestReceiveLoss {
  const SpeedTestReceiveLoss._(this.expectedPackets, this.missingPackets);

  final int expectedPackets;
  final int missingPackets;

  double get percentage => missingPackets / expectedPackets * 100;

  static SpeedTestReceiveLoss? _decode(Object? value) {
    if (value is! Map) return null;
    final expected = _counterOrNull(value['expected_packets']);
    final missing = _counterOrNull(value['missing_packets']);
    if (expected == null ||
        expected < 64 ||
        missing == null ||
        missing > expected) {
      return null;
    }
    return SpeedTestReceiveLoss._(expected, missing);
  }
}
