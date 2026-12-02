import 'package:flutter/material.dart';

import '../../app/app_strings.dart';
import '../../app/app_tokens.dart';
import '../../app/p2wlan_colors.dart';

/// Presentation only. The caller still owns the operation and reads current
/// service/configuration facts from StatusStore before rendering or retrying.
enum LocalConnectionRestartPhase {
  idle,
  stopping,
  starting,
  stopFailed,
  startFailed,
  complete,
}

class LocalConnectionRestartFeedback extends StatelessWidget {
  const LocalConnectionRestartFeedback({
    super.key,
    required this.phase,
    required this.serviceReachable,
    required this.configurationPending,
    required this.onRetry,
    this.busy = false,
    this.successMessage,
    this.onDismiss,
  });

  final LocalConnectionRestartPhase phase;
  final bool serviceReachable;
  final bool configurationPending;
  final VoidCallback? onRetry;
  final bool busy;
  final String? successMessage;
  final VoidCallback? onDismiss;

  @override
  Widget build(BuildContext context) {
    if (phase == LocalConnectionRestartPhase.idle) {
      return const SizedBox.shrink();
    }
    final strings = AppStringsScope.of(context);
    final colors = P2WlanColors.of(context);
    final failed =
        phase == LocalConnectionRestartPhase.stopFailed ||
        phase == LocalConnectionRestartPhase.startFailed;
    final waiting =
        phase == LocalConnectionRestartPhase.stopping ||
        phase == LocalConnectionRestartPhase.starting;
    final tone = failed
        ? (colors.dangerSurface, colors.dangerBorder, colors.dangerText)
        : !waiting &&
              (configurationPending ||
                  (phase == LocalConnectionRestartPhase.complete &&
                      !serviceReachable))
        ? (colors.warningSurface, colors.warningBorder, colors.warningText)
        : phase == LocalConnectionRestartPhase.complete
        ? (colors.successSurface, colors.successBorder, colors.successText)
        : (colors.neutralSurface, colors.neutralBorder, colors.neutralText);
    final message = switch (phase) {
      LocalConnectionRestartPhase.stopping => strings.restartStopping,
      LocalConnectionRestartPhase.starting => strings.restartStarting,
      LocalConnectionRestartPhase.stopFailed => strings.restartStopFailed,
      LocalConnectionRestartPhase.startFailed => strings.restartStartFailed,
      LocalConnectionRestartPhase.complete =>
        successMessage ?? strings.restartComplete,
      LocalConnectionRestartPhase.idle => '',
    };
    if (phase == LocalConnectionRestartPhase.complete) {
      final summary = configurationPending
          ? strings.restartCompletePendingConfig
          : !serviceReachable
          ? strings.restartCompleteUnconfirmed
          : message;
      return Container(
        key: const ValueKey('local-connection-restart-feedback'),
        padding: const EdgeInsets.symmetric(horizontal: 12),
        decoration: BoxDecoration(
          color: tone.$1,
          borderRadius: BorderRadius.circular(AppTokens.radiusSm),
        ),
        child: Row(
          children: [
            Icon(
              configurationPending || !serviceReachable
                  ? Icons.info_outline_rounded
                  : Icons.check_circle_outline_rounded,
              size: 17,
              color: tone.$3,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Semantics(
                liveRegion: true,
                child: Tooltip(
                  message: summary,
                  child: Text(
                    summary,
                    maxLines: MediaQuery.textScalerOf(context).scale(14) > 18
                        ? 2
                        : 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: tone.$3, fontSize: 13, height: 1.4),
                  ),
                ),
              ),
            ),
            if (onDismiss != null && !configurationPending)
              IconButton(
                key: const ValueKey('restart-dismiss-success'),
                onPressed: onDismiss,
                tooltip: MaterialLocalizations.of(context).closeButtonTooltip,
                icon: const Icon(Icons.close_rounded, size: 16),
              )
            else
              const SizedBox(height: AppTokens.minTouchTarget),
          ],
        ),
      );
    }
    return Container(
      key: const ValueKey('local-connection-restart-feedback'),
      decoration: BoxDecoration(
        color: tone.$1,
        border: Border.all(color: tone.$2),
        borderRadius: BorderRadius.circular(AppTokens.radiusMd),
      ),
      padding: const EdgeInsets.all(AppTokens.space12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Semantics(
            liveRegion: true,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(message, style: TextStyle(color: tone.$3, height: 1.4)),
                if (!waiting) ...[
                  const SizedBox(height: AppTokens.space6),
                  Text(
                    serviceReachable
                        ? strings.restartServiceReachableNote
                        : strings.restartServiceUnconfirmedNote,
                    style: TextStyle(color: tone.$3, fontSize: 12, height: 1.4),
                  ),
                  if (configurationPending)
                    Text(
                      strings.restartConfigPendingNote,
                      style: TextStyle(
                        color: tone.$3,
                        fontSize: 12,
                        height: 1.4,
                      ),
                    ),
                ],
              ],
            ),
          ),
          if (failed && onRetry != null) ...[
            const SizedBox(height: AppTokens.space8),
            OutlinedButton.icon(
              onPressed: busy ? null : onRetry,
              icon: const Icon(Icons.refresh_rounded, size: 16),
              label: Text(
                phase == LocalConnectionRestartPhase.startFailed
                    ? strings.retryStarting
                    : strings.retryStoppingAndRestarting,
              ),
            ),
          ],
        ],
      ),
    );
  }
}
