part of '../nodes_page.dart';

/// Speed-test completion is distinct from an incomplete capture. The shared
/// live-sample string can read as a failure; keep the completed-result wording
/// explicit in every supported language.
String _speedTestNoLiveSamplesText(AppStrings strings) =>
    switch (strings.appLanguage) {
      AppLanguage.simplifiedChinese => '本次测速已完成；实时采样曲线未在此处保留，上方显示最终均速。',
      AppLanguage.traditionalChinese => '本次測速已完成；即時採樣曲線未在此處保留，上方顯示最終均速。',
      AppLanguage.english => 'This test is complete. Its live sample trace is not kept here; the final averages are shown above.',
      AppLanguage.japanese =>
        'このテストは完了しています。リアルタイムのサンプル曲線はここに保持されていないため、上の最終平均を表示しています。',
      AppLanguage.korean =>
        '테스트가 완료되었습니다. 실시간 샘플 곡선은 여기에 보관되지 않아 위의 최종 평균을 표시합니다.',
    };

/// High-contrast disabled treatment for the speed-test start action.
///
/// The action stays disabled (`onPressed: null`) while a run is pending; this
/// only reuses the theme's semantic foreground/outline colors and removes the
/// color fade so the pending state is legible immediately in light and dark.
ButtonStyle _speedTestStartButtonStyle(BuildContext context) {
  final scheme = Theme.of(context).colorScheme;
  return FilledButton.styleFrom(
    disabledForegroundColor: scheme.onSurfaceVariant,
    animationDuration: Duration.zero,
  );
}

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
  final FocusNode _dialogFocus = FocusNode(debugLabel: 'SpeedTestDialog');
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
    widget.statusStore.speedTestActivity.addListener(_handleStatusChanged);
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
    _dialogFocus.dispose();
    widget.statusStore.removeListener(_handleStatusChanged);
    widget.statusStore.speedTestActivity.removeListener(_handleStatusChanged);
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
    if (!running && !_currentPeerFresh && _telemetry.samples.isNotEmpty) {
      _resetTelemetry();
    }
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

  bool get _snapshotFresh {
    final store = widget.statusStore;
    return store.healthReachable &&
        !store.snapshotStale &&
        !store.statusSnapshotTimedOut &&
        store.snapshot?.hasFreshPeerSnapshot == true;
  }

  bool get _currentPeerFresh => _snapshotFresh && _latestPeer != null;

  PeerSnapshot? get _freshDirectPeer {
    final peer = _latestPeer;
    return peer != null && _snapshotFresh && peer.isDirectVerified
        ? peer
        : null;
  }

  bool get _canRunCurrentPeer {
    final peer = _latestPeer;
    return peer != null && _snapshotFresh && _canRunSpeedTest(peer);
  }

  String _currentConnectionLabel(AppStrings strings) => _currentPeerFresh
      ? _connectionLabel(strings, _currentPeer)
      : strings.stale;

  String _currentRowPathLabel(AppStrings strings) =>
      _currentPeerFresh ? _rowPathLabel(strings, _currentPeer) : strings.stale;

  Color _currentPathColor(BuildContext context) => _currentPeerFresh
      ? _rowStatusColor(context, _currentPeer)
      : P2WlanColors.of(context).warningText;

  String _currentUnavailableMessage(AppStrings strings) {
    final store = widget.statusStore;
    if (!store.healthReachable ||
        store.snapshotStale ||
        store.statusSnapshotTimedOut ||
        store.snapshot?.hasFreshPeerSnapshot != true) {
      return strings.staleSnapshotMessage;
    }
    if (_latestPeer == null) return strings.speedTestUnavailable;
    return _speedTestUnavailableMessage(strings);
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
    if (!_canRunCurrentPeer || widget.statusStore.speedTestRunning) {
      return;
    }
    unawaited(widget.statusStore.runSpeedTest(_currentPeer));
    _syncSamplingTimer();
    // The focused start action becomes disabled while the run is pending.
    // Keep keyboard focus inside the modal route instead of returning it to
    // the page behind the dialog.
    _dialogFocus.requestFocus();
  }

  /// Close always dismisses the route. Cancel additionally aborts the
  /// in-flight run owned by this dialog; closing a completed or failed result
  /// must never clear that stored result.
  void _closeDialog() {
    if (_runningForPeer) widget.statusStore.cancelSpeedTest();
    Navigator.of(context).pop();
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
    final chartSamples = _telemetry.samples;

    final frame = _MobileSpeedTestDialogFrame(
      strings: strings,
      onClose: _closeDialog,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            strings.speedTestPeer(widget.peer.displayName),
            style: theme.textTheme.bodyMedium?.copyWith(
              color: colorScheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: AppTokens.space16),
          _MobileSpeedTestLinkInfo(
            peer: widget.peer,
            path: _currentConnectionLabel(strings),
            pathColor: _currentPathColor(context),
            current: _currentPeerFresh,
            strings: strings,
          ),
          if (_runningForPeer || chartSamples.isNotEmpty || result != null) ...[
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
          if (!_runningForPeer && error == null && result == null && !eligible)
            _SpeedTestMessage(
              icon: Icons.info_outline_rounded,
              message: _currentUnavailableMessage(strings),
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
            LinearProgressIndicator(
              value: progress,
              semanticsLabel: strings.speedTesting,
            ),
            const SizedBox(height: AppTokens.space10),
            Row(
              children: [
                Expanded(
                  child: Text(
                    strings.speedTesting,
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
                style: _speedTestStartButtonStyle(context),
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
                return SizedBox(width: double.infinity, child: startButton);
              }
              return Align(
                alignment: AlignmentDirectional.centerEnd,
                child: startButton,
              );
            },
          ),
        ],
      ),
    );
    return Focus(
      focusNode: _dialogFocus,
      canRequestFocus: true,
      skipTraversal: true,
      includeSemantics: false,
      child: frame,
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
    final width = math.min(620.0, math.max(0.0, size.width - 32));
    final height = math.min(700.0, math.max(0.0, size.height - 36));
    final chartHeight = _desktopChartHeight(
      width: width,
      dialogHeight: height,
      scale: MediaQuery.textScalerOf(context).scale(13) / 13,
    );
    final peer = _currentPeer;
    final active = _runningForPeer;
    final downloadColor = scheme.primary;
    final uploadColor = colors.probing;
    final horizontal = width < 560 ? AppTokens.space16 : 24.0;

    final dialog = Dialog(
      key: const Key('node-speedtest-dialog'),
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 18),
      clipBehavior: Clip.antiAlias,
      backgroundColor: colors.surfaceElevated,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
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
                padding: EdgeInsets.fromLTRB(horizontal, 20, 16, 8),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  spacing: AppTokens.space8,
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        spacing: 8,
                        children: [
                          Semantics(
                            header: true,
                            child: Text(
                              strings.speedTestTitle,
                              style: theme.textTheme.titleLarge?.copyWith(
                                fontSize: 19,
                                fontWeight: FontWeight.w600,
                                height: 1.25,
                              ),
                            ),
                          ),
                          Wrap(
                            key: const Key('node-speedtest-link-info'),
                            spacing: 10,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            runSpacing: 4,
                            children: [
                              Text(
                                peer.displayName,
                                style: TextStyle(
                                  fontSize: 13,
                                  color: colors.textMuted,
                                ),
                              ),
                              Text(
                                '·',
                                style: TextStyle(
                                  fontSize: 13,
                                  color: colors.textMuted,
                                ),
                              ),
                              Tooltip(
                                message: strings.virtualIp,
                                child: Text(
                                  _currentPeerFresh
                                      ? dash(peer.virtualIp)
                                      : '—',
                                  semanticsLabel:
                                      '${strings.virtualIp}: ${_currentPeerFresh ? dash(peer.virtualIp) : '—'}',
                                  style: TextStyle(
                                    fontSize: 13,
                                    color: colors.textMuted,
                                    fontFeatures: AppTokens.tabularFontFeatures,
                                  ),
                                ),
                              ),
                              Text(
                                '·',
                                style: TextStyle(
                                  fontSize: 13,
                                  color: colors.textMuted,
                                ),
                              ),
                              Text(
                                _currentRowPathLabel(strings),
                                style: TextStyle(
                                  fontSize: 13,
                                  fontWeight: FontWeight.w500,
                                  color: _currentPathColor(context),
                                ),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                    IconButton(
                      tooltip: strings.close,
                      onPressed: _closeDialog,
                      visualDensity: VisualDensity.compact,
                      padding: EdgeInsets.zero,
                      constraints: const BoxConstraints.tightFor(
                        width: 32,
                        height: 32,
                      ),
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
                            color: colors.surfaceMuted.withValues(alpha: 0.55),
                            borderRadius: BorderRadius.circular(14),
                          ),
                          child: Padding(
                            padding: const EdgeInsets.fromLTRB(14, 11, 14, 4),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                _SpeedResultReveal(
                                  completed: result != null,
                                  child: _DesktopSpeedRates(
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
                                      message: _speedTestNoLiveSamplesText(
                                        strings,
                                      ),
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
                            message: _currentUnavailableMessage(strings),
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
                    vertical: 12,
                  ),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.end,
                    children: [
                      TextButton(
                        key: Key(
                          active
                              ? 'node-speedtest-cancel'
                              : 'node-speedtest-close',
                        ),
                        onPressed: _closeDialog,
                        style: deviceSoftButtonStyle(context),
                        child: Text(active ? strings.cancel : strings.close),
                      ),
                      const SizedBox(width: 12),
                      FilledButton.icon(
                        key: const Key('node-speedtest-start'),
                        style: devicePrimaryButtonStyle(context)
                            .merge(_speedTestStartButtonStyle(context)),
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
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
    return Focus(
      focusNode: _dialogFocus,
      canRequestFocus: true,
      skipTraversal: true,
      includeSemantics: false,
      child: dialog,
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
