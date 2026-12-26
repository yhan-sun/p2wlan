part of '../nodes_page.dart';

/// Owns measured peer-counter intervals for one speed test. The daemon's
/// final aggregate is deliberately not a point on the sampled time series.
class SpeedTestTelemetry extends ChangeNotifier {
  SpeedTestTelemetry({required this.maxSamples}) : assert(maxSamples > 0);

  static const duration = Duration(seconds: 10);
  static const _maxSampleGapMs = 650;
  final int maxSamples;
  final _samples = <SpeedTestPoint>[];
  var _publishedSamples = const <SpeedTestPoint>[];
  int? _runId;
  String? _nodeId;
  String? _peerIp;
  var _disposed = false;
  PeerSnapshot? _lastPeer;
  int? _lastObservedMs;
  int? _baselineMs;
  double _currentDownloadMbps = 0;
  double _currentUploadMbps = 0;
  double _peakDownloadMbps = 0;
  double _peakUploadMbps = 0;
  double _chartMaxMbps = 10;
  int _elapsedMs = 0;
  int _sampledMs = 0;
  int _measuredIntervals = 0;
  int _downloadBytes = 0;
  int _uploadBytes = 0;
  int? _rttMs;
  SpeedTestResult? _result;

  List<SpeedTestPoint> get samples => _publishedSamples;
  double get currentDownloadMbps => _currentDownloadMbps;
  double get currentUploadMbps => _currentUploadMbps;
  bool get hasCurrentEstimate => _samples.isNotEmpty && _samples.last.measured;
  double? get peakDownloadMbps =>
      _measuredIntervals == 0 ? null : _peakDownloadMbps;
  double? get peakUploadMbps =>
      _measuredIntervals == 0 ? null : _peakUploadMbps;
  int get measuredIntervals => _measuredIntervals;
  double get chartMaxMbps => _chartMaxMbps;
  int get elapsedMs => _elapsedMs;
  int get downloadBytes => _result?.downloadBytes ?? _downloadBytes;
  int get uploadBytes => _result?.uploadBytes ?? _uploadBytes;
  int? get rttMs => _rttMs;
  SpeedTestResult? get result => _result;
  double get averageDownloadMbps =>
      _result?.downloadMbps ?? _bytesToMbps(_downloadBytes, _sampledMs);
  double get averageUploadMbps =>
      _result?.uploadMbps ?? _bytesToMbps(_uploadBytes, _sampledMs);

  void reset({required int runId, required PeerSnapshot peer}) {
    if (_disposed) return;
    _runId = runId;
    _nodeId = peer.nodeId;
    _peerIp = peer.virtualIp;
    _samples.clear();
    _lastPeer = null;
    _lastObservedMs = null;
    _baselineMs = null;
    _currentDownloadMbps = 0;
    _currentUploadMbps = 0;
    _peakDownloadMbps = 0;
    _peakUploadMbps = 0;
    _chartMaxMbps = 10;
    _elapsedMs = 0;
    _sampledMs = 0;
    _measuredIntervals = 0;
    _downloadBytes = 0;
    _uploadBytes = 0;
    _rttMs = peer.latencyMs;
    _result = null;
    _append(const SpeedTestPoint.gap(0));
    _publish();
  }

  bool _accepts(int runId) => !_disposed && runId == _runId && _result == null;

  void tick(Duration elapsed, {required int runId}) {
    if (!_accepts(runId)) return;
    final next = elapsed.inMilliseconds.clamp(0, duration.inMilliseconds);
    if (next <= _elapsedMs) return;
    _elapsedMs = next;
    final baseline = _baselineMs;
    if (baseline != null && next - baseline > _maxSampleGapMs) {
      // A blocked read may take much longer than one chart interval.
      // Expire the current reading without waiting for the request to finish.
      _markGap(next);
    } else {
      notifyListeners();
    }
  }

  bool _observe(Duration elapsed, int runId) {
    final ms = elapsed.inMilliseconds;
    if (!_accepts(runId) ||
        ms < 0 ||
        ms > duration.inMilliseconds ||
        ms < (_samples.lastOrNull?.elapsedMs ?? 0) ||
        (_lastObservedMs != null && ms <= _lastObservedMs!)) {
      return false;
    }
    _lastObservedMs = ms;
    _elapsedMs = math.max(_elapsedMs, ms);
    return true;
  }

  void recordUnavailable(Duration elapsed, {required int runId}) {
    if (!_observe(elapsed, runId)) {
      tick(elapsed, runId: runId);
      return;
    }
    _markGap(elapsed.inMilliseconds);
  }

  void recordPeer(PeerSnapshot peer, Duration elapsed, {required int runId}) {
    if (!_observe(elapsed, runId)) return;
    final ms = elapsed.inMilliseconds;
    if (peer.nodeId != _nodeId ||
        peer.virtualIp != _peerIp ||
        !peer.online ||
        !peer.isDirectVerified) {
      _markGap(ms);
      return;
    }
    final sentTotal = peer.reportedBytesSent;
    final receivedTotal = peer.reportedBytesReceived;
    if (sentTotal == null || receivedTotal == null) {
      // Missing counters are not a measured zero. Leave a gap and wait for a
      // snapshot that actually reports both byte counters.
      _markGap(ms);
      return;
    }
    final previous = _lastPeer;
    final previousSent = previous?.reportedBytesSent;
    final previousReceived = previous?.reportedBytesReceived;
    if (previous != null &&
        (previousSent == null || previousReceived == null)) {
      _markGap(ms, rebaseline: peer, recordBaseline: true);
      return;
    }
    final interval = ms - (_baselineMs ?? ms);
    final sentDelta = sentTotal - (previousSent ?? sentTotal);
    final receivedDelta = receivedTotal - (previousReceived ?? receivedTotal);
    _rttMs = peer.latencyMs ?? _rttMs;
    if (previous == null ||
        interval <= 0 ||
        interval > _maxSampleGapMs ||
        sentDelta < 0 ||
        receivedDelta < 0) {
      _markGap(ms, rebaseline: peer, recordBaseline: true);
      return;
    }
    _lastPeer = peer;
    _baselineMs = ms;
    _currentUploadMbps = _bytesToMbps(sentDelta, interval);
    _currentDownloadMbps = _bytesToMbps(receivedDelta, interval);
    _peakUploadMbps = math.max(_peakUploadMbps, _currentUploadMbps);
    _peakDownloadMbps = math.max(_peakDownloadMbps, _currentDownloadMbps);
    _sampledMs += interval;
    _measuredIntervals++;
    _uploadBytes += sentDelta;
    _downloadBytes += receivedDelta;
    _append(
      SpeedTestPoint(
        elapsedMs: ms,
        downloadMbps: _currentDownloadMbps,
        uploadMbps: _currentUploadMbps,
      ),
    );
    final peak = math.max(_peakDownloadMbps, _peakUploadMbps);
    if (peak > _chartMaxMbps) {
      _chartMaxMbps = math.max(_chartMaxMbps, _niceScale(peak * 1.08));
    }
    _publish();
  }

  void _markGap(
    int ms, {
    PeerSnapshot? rebaseline,
    bool recordBaseline = false,
  }) {
    _lastPeer = rebaseline;
    _baselineMs = rebaseline == null ? null : ms;
    _currentUploadMbps = 0;
    _currentDownloadMbps = 0;
    if (_samples.isEmpty || _samples.last.measured || recordBaseline) {
      _append(SpeedTestPoint.gap(ms));
      _publish();
    } else {
      notifyListeners();
    }
  }

  void recordResult(
    SpeedTestResult value,
    int? fallbackRttMs, {
    required int runId,
  }) {
    if (_disposed ||
        _result != null ||
        (_runId != null && runId != _runId) ||
        (_peerIp != null && _peerIp != value.peerVirtualIp)) {
      return;
    }
    _runId = runId;
    _result = value;
    _elapsedMs = value.durationMs.clamp(0, duration.inMilliseconds);
    _rttMs ??= fallbackRttMs;
    notifyListeners();
  }

  static double _bytesToMbps(int bytes, int elapsedMs) {
    if (bytes <= 0 || elapsedMs <= 0) return 0;
    return bytes * 8 / (elapsedMs * 1000);
  }

  void _append(SpeedTestPoint point) {
    if (_samples.isNotEmpty && point.elapsedMs == _samples.last.elapsedMs) {
      _samples[_samples.length - 1] = point;
      return;
    }
    _samples.add(point);
    if (_samples.length > maxSamples) _samples.removeAt(0);
  }

  static double _niceScale(double value) {
    if (!value.isFinite || value <= 0) return 10;
    final magnitude = math
        .pow(10, (math.log(value) / math.ln10).floor())
        .toDouble();
    final normalized = value / magnitude;
    final step = const <double>[
      1,
      1.25,
      1.5,
      2,
      2.5,
      3,
      4,
      5,
      6,
      8,
      10,
    ].firstWhere((candidate) => candidate >= normalized, orElse: () => 10);
    return step * magnitude;
  }

  void _publish() {
    _publishedSamples = List.unmodifiable(_samples);
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}
