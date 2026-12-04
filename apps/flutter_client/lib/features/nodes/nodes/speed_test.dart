part of '../nodes_page.dart';

class _SpeedTestDialog extends StatefulWidget {
  const _SpeedTestDialog({
    required this.peer,
    required this.statusStore,
    required this.strings,
  });

  final PeerSnapshot peer;
  final StatusStore statusStore;
  final AppStrings strings;

  @override
  State<_SpeedTestDialog> createState() => _SpeedTestDialogState();
}

class _SpeedTestDialogState extends State<_SpeedTestDialog> {
  static const _testDuration = SpeedTestTelemetry.duration;
  static const _sampleInterval = Duration(milliseconds: 200);

  Timer? _sampleTimer;
  int? _sampleRunId;
  int? _observedRunId;
  var _disposed = false;
  var _desktopDialog = false;
  var _wasRunning = false;
  SpeedTestResult? _observedResult;
  String? _observedError;
  String? _observedPath;
  bool? _observedEligibility;
  int? _observedPathRttMs;
  int? _observedPathJitterMs;
  late final SpeedTestTelemetry _telemetry;

  @override
  void initState() {
    super.initState();
    _telemetry = SpeedTestTelemetry(
      maxSamples:
          (_testDuration.inMilliseconds / _sampleInterval.inMilliseconds)
              .ceil() +
          1,
    );
    widget.statusStore.addListener(_handleStatusChanged);
    if (_runningForPeer) {
      _resetTelemetry();
    } else {
      _recordExistingResult();
    }
    _syncSamplingTimer();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final desktop = _isDesktopDialog(context);
    if (_desktopDialog == desktop) return;
    _desktopDialog = desktop;
  }

  @override
  void dispose() {
    _disposed = true;
    _sampleTimer?.cancel();
    widget.statusStore.removeListener(_handleStatusChanged);
    if (_runningForPeer) {
      final store = widget.statusStore;
      final runId = store.speedTestRunId;
      scheduleMicrotask(() {
        if (store.speedTestRunning && store.speedTestRunId == runId) {
          store.cancelSpeedTest();
        }
      });
    }
    _telemetry.dispose();
    super.dispose();
  }

  void _handleStatusChanged() {
    if (_disposed || !mounted) return;
    final running = _runningForPeer;
    final runChanged =
        running && _observedRunId != widget.statusStore.speedTestRunId;
    if (runChanged) _resetTelemetry();
    final result = widget.statusStore.speedTestResultFor(widget.peer);
    final error = widget.statusStore.speedTestErrorFor(widget.peer);
    if (!running) _recordExistingResult();
    _syncSamplingTimer();
    if (!mounted) return;
    final eligible = _canRunCurrentPeer;
    final path = _currentPeer.path;
    final directPeer = _freshDirectPeer;
    final changed =
        _observedPath != path ||
        _observedEligibility != eligible ||
        _observedPathRttMs != directPeer?.latencyMs ||
        _observedPathJitterMs != directPeer?.jitterMs ||
        runChanged ||
        _wasRunning != running ||
        !identical(_observedResult, result) ||
        _observedError != error;
    if (changed) {
      setState(() {});
    }
    _observedPath = path;
    _observedEligibility = eligible;
    _observedPathRttMs = directPeer?.latencyMs;
    _observedPathJitterMs = directPeer?.jitterMs;
    _wasRunning = running;
    _observedResult = result;
    _observedError = error;
  }

  void _recordExistingResult() {
    final result = widget.statusStore.speedTestResultFor(widget.peer);
    if (result != null && !identical(_telemetry.result, result)) {
      _telemetry.recordResult(
        result,
        _currentPeer.latencyMs,
        runId: widget.statusStore.speedTestRunId,
      );
    }
  }

  void _syncSamplingTimer() {
    if (_runningForPeer) {
      _sampleTimer ??= Timer.periodic(
        _sampleInterval,
        (_) => unawaited(_captureSample()),
      );
    } else {
      _sampleTimer?.cancel();
      _sampleTimer = null;
    }
  }

  bool _isDesktopDialog(BuildContext context) {
    final desktopPlatform =
        Platform.isMacOS || Platform.isWindows || Platform.isLinux;
    return desktopPlatform &&
        MediaQuery.sizeOf(context).width >= AppBreakpoints.compactMaxWidth;
  }

  Future<void> _captureSample() async {
    if (_disposed || !_runningForPeer) return;
    final runId = widget.statusStore.speedTestRunId;
    _telemetry.tick(widget.statusStore.speedTestElapsed, runId: runId);
    if (_sampleRunId == runId) return;
    _sampleRunId = runId;
    try {
      final peer = await widget.statusStore.fetchSpeedTestPeerSnapshot(
        widget.peer,
      );
      if (_disposed ||
          !mounted ||
          !_runningForPeer ||
          runId != widget.statusStore.speedTestRunId) {
        return;
      }
      final elapsed = widget.statusStore.speedTestElapsed;
      if (peer != null) {
        _telemetry.recordPeer(peer, elapsed, runId: runId);
      } else {
        _telemetry.recordUnavailable(elapsed, runId: runId);
      }
    } finally {
      if (_sampleRunId == runId) _sampleRunId = null;
    }
  }

  PeerSnapshot? get _latestPeer {
    for (final peer in widget.statusStore.snapshot?.peers ?? <PeerSnapshot>[]) {
      if (peer.nodeId == widget.peer.nodeId &&
          peer.virtualIp == widget.peer.virtualIp) {
        return peer;
      }
    }
    return null;
  }

  PeerSnapshot get _currentPeer => _latestPeer ?? widget.peer;

  PeerSnapshot? get _freshDirectPeer {
    final peer = _latestPeer;
    return peer != null &&
            widget.statusStore.healthReachable &&
            !widget.statusStore.snapshotStale &&
            peer.isDirectVerified
        ? peer
        : null;
  }

  bool get _canRunCurrentPeer {
    final peer = _latestPeer;
    return peer != null &&
        widget.statusStore.healthReachable &&
        !widget.statusStore.snapshotStale &&
        _canRunSpeedTest(peer);
  }

  void _resetTelemetry() {
    _observedRunId = widget.statusStore.speedTestRunId;
    _telemetry.reset(runId: _observedRunId!, peer: _currentPeer);
  }

  bool get _runningForPeer =>
      widget.statusStore.speedTestRunning &&
      widget.statusStore.speedTestMatches(widget.peer);

  bool get _runningElsewhere =>
      widget.statusStore.speedTestRunning && !_runningForPeer;

  void _run() {
    if (!_canRunCurrentPeer ||
        widget.statusStore.speedTestRunning ||
        widget.statusStore.snapshotStale) {
      return;
    }
    unawaited(widget.statusStore.runSpeedTest(_currentPeer));
    _syncSamplingTimer();
  }

  @override
  Widget build(BuildContext context) {
    if (_desktopDialog) return _buildDesktopDialog(context);
    return ListenableBuilder(
      listenable: _telemetry,
      builder: (context, _) => _buildMobileDialog(context),
    );
  }

  Widget _buildMobileDialog(BuildContext context) {
    final strings = widget.strings;
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final result = widget.statusStore.speedTestResultFor(widget.peer);
    final error = widget.statusStore.speedTestErrorFor(widget.peer);
    final eligible = _canRunCurrentPeer;
    final elapsed = _runningForPeer
        ? widget.statusStore.speedTestElapsed
        : Duration.zero;
    final cappedElapsed = elapsed > _testDuration ? _testDuration : elapsed;
    final progress =
        cappedElapsed.inMilliseconds / _testDuration.inMilliseconds;
    final dialogSize = MediaQuery.sizeOf(context);
    final viewInsets = MediaQuery.viewInsetsOf(context);
    final safePadding = MediaQuery.paddingOf(context);
    final maxWidth = dialogSize.width > 560
        ? 520.0
        : math.max(280.0, dialogSize.width - 32);
    final maxHeight = math.max(
      240.0,
      math.min(
        640.0,
        dialogSize.height - viewInsets.vertical - safePadding.vertical - 48,
      ),
    );
    final chartSamples = _telemetry.samples;

    return Dialog(
      key: const Key('node-speedtest-dialog'),
      insetPadding: const EdgeInsets.symmetric(
        horizontal: AppTokens.space16,
        vertical: AppTokens.space24,
      ),
      backgroundColor: colorScheme.surface,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppTokens.radiusLg),
      ),
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: maxWidth, maxHeight: maxHeight),
        child: SingleChildScrollView(
          primary: false,
          padding: const EdgeInsets.fromLTRB(20, 18, 20, 14),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          strings.speedTestTitle,
                          style: TextStyle(
                            color: colorScheme.onSurface,
                            fontSize: 17,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        const SizedBox(height: AppTokens.space4),
                        Text(
                          strings.speedTestPeer(widget.peer.displayName),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: colorScheme.onSurfaceVariant,
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: AppTokens.space12),
                  Flexible(
                    child: Text(
                      _rowPathLabel(strings, _currentPeer),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      textAlign: TextAlign.end,
                      style: TextStyle(
                        color: colorScheme.onSurfaceVariant,
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: strings.close,
                    onPressed: () => Navigator.of(context).pop(),
                    visualDensity: VisualDensity.compact,
                    icon: const Icon(Icons.close_rounded, size: 20),
                  ),
                ],
              ),
              const SizedBox(height: AppTokens.space16),
              _MobileSpeedTestLinkInfo(
                peer: widget.peer,
                path: _connectionLabel(strings, _currentPeer),
                pathColor: _rowStatusColor(context, _currentPeer),
                strings: strings,
              ),
              if (_runningForPeer ||
                  chartSamples.isNotEmpty ||
                  result != null) ...[
                const SizedBox(height: AppTokens.space14),
                _SpeedTestChart(
                  samples: chartSamples,
                  maxSpeed: _telemetry.chartMaxMbps,
                  duration: _testDuration,
                  downloadColor: colorScheme.primary,
                  uploadColor: P2WlanColors.of(context).probing,
                  strings: strings,
                ),
                const SizedBox(height: AppTokens.space8),
                _SpeedSampleDetails(
                  telemetry: _telemetry,
                  strings: strings,
                  running: false,
                  complete: result != null,
                ),
              ],
              _SpeedExtraMeasurements(
                result: result,
                jitterMs: _freshDirectPeer?.jitterMs,
                strings: strings,
              ),
              const SizedBox(height: 18),
              if (!_runningForPeer &&
                  error == null &&
                  result == null &&
                  !eligible)
                _SpeedTestMessage(
                  icon: Icons.info_outline_rounded,
                  message: _speedTestUnavailableMessage(strings),
                  color: colorScheme.onSurfaceVariant,
                )
              else if (_runningElsewhere)
                _SpeedTestMessage(
                  icon: Icons.hourglass_top_rounded,
                  message: strings.speedTestRunningOn(
                    widget.statusStore.speedTestPeerVirtualIp ?? '',
                  ),
                  color: colorScheme.onSurfaceVariant,
                )
              else if (_runningForPeer) ...[
                LinearProgressIndicator(value: progress),
                const SizedBox(height: AppTokens.space10),
                Row(
                  children: [
                    const SizedBox.square(
                      dimension: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    ),
                    const SizedBox(width: 9),
                    Expanded(
                      child: Text(
                        strings.speedTesting,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: colorScheme.onSurface,
                          fontSize: 13,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    const SizedBox(width: AppTokens.space8),
                    Text(
                      strings.speedTestProgress(cappedElapsed.inSeconds),
                      style: TextStyle(
                        color: colorScheme.onSurfaceVariant,
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                        fontFeatures: AppTokens.tabularFontFeatures,
                      ),
                    ),
                  ],
                ),
              ] else if (error != null && error.isNotEmpty)
                _SpeedTestMessage(
                  icon: Icons.error_outline_rounded,
                  message: strings.speedTestFailed(error),
                  color: colorScheme.error,
                )
              else if (result != null)
                _SpeedTestResult(
                  result: result,
                  latencyMs: _freshDirectPeer?.latencyMs,
                  strings: strings,
                )
              else
                _SpeedTestMessage(
                  icon: Icons.speed_rounded,
                  message: strings.speedTestDuration,
                  color: colorScheme.onSurfaceVariant,
                ),
              const SizedBox(height: AppTokens.space20),
              LayoutBuilder(
                builder: (context, constraints) {
                  final startButton = FilledButton.icon(
                    key: const Key('node-speedtest-start'),
                    onPressed: eligible && !widget.statusStore.speedTestRunning
                        ? _run
                        : null,
                    icon: const Icon(Icons.speed_rounded, size: 18),
                    label: Text(
                      result != null || error != null
                          ? strings.retrySpeedTest
                          : strings.startSpeedTest,
                    ),
                  );
                  if (constraints.maxWidth < 340) {
                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        SizedBox(width: double.infinity, child: startButton),
                        const SizedBox(height: AppTokens.space4),
                        Align(
                          alignment: Alignment.center,
                          child: TextButton(
                            onPressed: () => Navigator.of(context).pop(),
                            child: Text(strings.close),
                          ),
                        ),
                      ],
                    );
                  }
                  return OverflowBar(
                    alignment: MainAxisAlignment.end,
                    spacing: AppTokens.space8,
                    overflowSpacing: AppTokens.space4,
                    overflowAlignment: OverflowBarAlignment.end,
                    children: [
                      TextButton(
                        onPressed: () => Navigator.of(context).pop(),
                        child: Text(strings.close),
                      ),
                      startButton,
                    ],
                  );
                },
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildDesktopDialog(BuildContext context) {
    final strings = widget.strings;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final colors = P2WlanColors.of(context);
    final result = widget.statusStore.speedTestResultFor(widget.peer);
    final error = widget.statusStore.speedTestErrorFor(widget.peer);
    final eligible = _canRunCurrentPeer;
    final size = MediaQuery.sizeOf(context);
    final width = math.min(752.0, math.max(0.0, size.width - 32));
    final height = math.min(730.0, math.max(0.0, size.height - 36));
    final chartHeight = _desktopChartHeight(
      width: width,
      dialogHeight: height,
      scale: MediaQuery.textScalerOf(context).scale(13) / 13,
    );
    final peer = _currentPeer;
    final active = _runningForPeer;
    final downloadColor = scheme.primary;
    final uploadColor = colors.probing;
    final horizontal = width < 560 ? AppTokens.space14 : AppTokens.space20;
    void close() => Navigator.of(context).pop();

    return Dialog(
      key: const Key('node-speedtest-dialog'),
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 18),
      clipBehavior: Clip.antiAlias,
      backgroundColor: colors.surfaceElevated,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppTokens.radiusLg),
      ),
      child: SizedBox(
        width: width,
        child: ConstrainedBox(
          constraints: BoxConstraints(maxHeight: height),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                key: const Key('node-speedtest-header'),
                padding: EdgeInsets.fromLTRB(horizontal, 14, horizontal, 12),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  spacing: AppTokens.space8,
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        spacing: AppTokens.space4,
                        children: [
                          Semantics(
                            header: true,
                            child: Text(
                              strings.speedTestTitle,
                              style: theme.textTheme.titleLarge?.copyWith(
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                          Wrap(
                            key: const Key('node-speedtest-link-info'),
                            spacing: AppTokens.space10,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            runSpacing: AppTokens.space4,
                            children: [
                              Text(
                                peer.displayName,
                                style: theme.textTheme.bodyMedium,
                              ),
                              Tooltip(
                                message: strings.virtualIp,
                                child: Text(
                                  dash(peer.virtualIp),
                                  semanticsLabel:
                                      '${strings.virtualIp}: ${dash(peer.virtualIp)}',
                                  style: theme.textTheme.bodySmall?.copyWith(
                                    color: colors.textSecondary,
                                    fontFeatures: AppTokens.tabularFontFeatures,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                    _DesktopPathBadge(
                      label: _rowPathLabel(strings, peer),
                      color: _rowStatusColor(context, peer),
                    ),
                    IconButton(
                      tooltip: strings.close,
                      onPressed: close,
                      visualDensity: VisualDensity.compact,
                      icon: const Icon(Icons.close_rounded, size: 20),
                    ),
                  ],
                ),
              ),
              Flexible(
                child: SingleChildScrollView(
                  key: const Key('node-speedtest-scroll'),
                  primary: false,
                  padding: EdgeInsets.fromLTRB(horizontal, 0, horizontal, 7),
                  child: ListenableBuilder(
                    listenable: _telemetry,
                    builder: (context, _) => Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      spacing: AppTokens.space8,
                      children: [
                        DecoratedBox(
                          key: const Key('node-speedtest-instrument'),
                          decoration: BoxDecoration(
                            color: Color.alphaBlend(
                              scheme.primary.withValues(alpha: 0.028),
                              colors.surfaceElevated,
                            ),
                            border: Border.all(color: colors.divider),
                            borderRadius: BorderRadius.circular(
                              AppTokens.radiusMd,
                            ),
                          ),
                          child: Padding(
                            padding: const EdgeInsets.fromLTRB(14, 11, 14, 4),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                _DesktopSpeedRates(
                                  downloadMbps:
                                      result?.downloadMbps ??
                                      (active && _telemetry.hasCurrentEstimate
                                          ? _telemetry.currentDownloadMbps
                                          : null),
                                  uploadMbps:
                                      result?.uploadMbps ??
                                      (active && _telemetry.hasCurrentEstimate
                                          ? _telemetry.currentUploadMbps
                                          : null),
                                  completed: result != null,
                                  strings: strings,
                                  downloadColor: downloadColor,
                                  uploadColor: uploadColor,
                                ),
                                Padding(
                                  padding: const EdgeInsets.symmetric(
                                    vertical: 8,
                                  ),
                                  child: Divider(
                                    height: 1,
                                    color: colors.divider,
                                  ),
                                ),
                                if (result != null &&
                                    !active &&
                                    _telemetry.measuredIntervals == 0)
                                  Padding(
                                    key: const Key('node-speedtest-no-samples'),
                                    padding: const EdgeInsets.only(
                                      bottom: AppTokens.space8,
                                    ),
                                    child: _DesktopSpeedNotice(
                                      icon: Icons.info_outline_rounded,
                                      message: strings.speedTestNoLiveSamples,
                                      color: colors.textSecondary,
                                    ),
                                  )
                                else
                                  _DesktopSpeedTestChart(
                                    samples: _telemetry.samples,
                                    maxSpeed: _telemetry.chartMaxMbps,
                                    duration: _testDuration,
                                    height: chartHeight,
                                    downloadColor: downloadColor,
                                    uploadColor: uploadColor,
                                    axisColor: colors.textSecondary,
                                    gridColor: scheme.outlineVariant,
                                    strings: strings,
                                  ),
                              ],
                            ),
                          ),
                        ),
                        if (active || _telemetry.measuredIntervals > 0)
                          _SpeedSampleDetails(
                            telemetry: _telemetry,
                            strings: strings,
                            running: active,
                            complete: result != null,
                            compact: true,
                          ),
                        _DesktopSpeedSummary(
                          telemetry: _telemetry,
                          result: result,
                          rttMs: _freshDirectPeer?.latencyMs,
                          jitterMs: _freshDirectPeer?.jitterMs,
                          strings: strings,
                        ),
                        if (_runningElsewhere)
                          _DesktopSpeedNotice(
                            icon: Icons.hourglass_top_rounded,
                            message: strings.speedTestRunningOn(
                              widget.statusStore.speedTestPeerVirtualIp ?? '',
                            ),
                            color: colors.textSecondary,
                          )
                        else if (error != null && error.isNotEmpty)
                          _DesktopSpeedNotice(
                            icon: Icons.error_outline_rounded,
                            message: strings.speedTestFailed(error),
                            color: scheme.error,
                          )
                        else if (!eligible && result == null)
                          _DesktopSpeedNotice(
                            icon: Icons.info_outline_rounded,
                            message: _speedTestUnavailableMessage(strings),
                            color: colors.textSecondary,
                          ),
                      ],
                    ),
                  ),
                ),
              ),
              DecoratedBox(
                key: const Key('node-speedtest-footer'),
                decoration: BoxDecoration(
                  color: Color.alphaBlend(
                    scheme.primary.withValues(alpha: 0.018),
                    colors.surfaceElevated,
                  ),
                  border: Border(top: BorderSide(color: colors.divider)),
                ),
                child: Padding(
                  padding: EdgeInsets.symmetric(
                    horizontal: horizontal,
                    vertical: 7,
                  ),
                  child: Align(
                    alignment: AlignmentDirectional.centerEnd,
                    child: FilledButton.icon(
                      key: const Key('node-speedtest-start'),
                      onPressed:
                          eligible && !widget.statusStore.speedTestRunning
                          ? _run
                          : null,
                      icon: Icon(
                        active
                            ? Icons.hourglass_top_rounded
                            : Icons.speed_rounded,
                        size: 17,
                      ),
                      label: Text(
                        active || _runningElsewhere
                            ? strings.speedTesting
                            : result != null || error != null
                            ? strings.retrySpeedTest
                            : strings.startSpeedTest,
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  static double _desktopChartHeight({
    required double width,
    required double dialogHeight,
    required double scale,
  }) {
    final preferred = width < 650 ? 184.0 : 208.0;
    // Reserve the header, rate readouts, measurement rows and fixed footer.
    final reserve = 446.0 + math.max(0.0, scale - 1) * 95;
    return (dialogHeight - reserve).clamp(116.0, preferred).toDouble();
  }
}

class SpeedTestPoint {
  const SpeedTestPoint({
    required this.elapsedMs,
    required this.downloadMbps,
    required this.uploadMbps,
    this.measured = true,
  });

  const SpeedTestPoint.gap(int elapsedMs)
    : this(
        elapsedMs: elapsedMs,
        downloadMbps: 0,
        uploadMbps: 0,
        measured: false,
      );

  final int elapsedMs;
  final bool measured;
  final double downloadMbps;
  final double uploadMbps;
}

String _formatSpeedNumber(double value) {
  if (!value.isFinite || value <= 0) return '0.0';
  if (value >= 1000) return value.toStringAsFixed(0);
  return value >= 10 ? value.toStringAsFixed(1) : value.toStringAsFixed(2);
}

String _formatSpeed(double value) {
  if (!value.isFinite || value <= 0) return '0 Mbps';
  if (value >= 1000) return '${value.toStringAsFixed(0)} Mbps';
  if (value >= 10) return '${value.toStringAsFixed(1)} Mbps';
  return '${value.toStringAsFixed(2)} Mbps';
}

String _formatAxisSpeed(double value) {
  if (value >= 100) return value.toStringAsFixed(0);
  if (value >= 10) return value.toStringAsFixed(1);
  if (value >= 1) return value.toStringAsFixed(1);
  return value.toStringAsFixed(2);
}
