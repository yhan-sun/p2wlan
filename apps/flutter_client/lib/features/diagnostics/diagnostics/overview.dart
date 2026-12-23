part of '../diagnostics_page.dart';

/// First visual layer: "is P2WLAN OK right now?" answered with an overall
/// state, a user-facing title, and a plain-language detail line.
///
/// The conclusion stays readable while refreshing. Recheck and support actions
/// follow the actionable issues, keeping the result ahead of its tools.
class _SystemStatusCard extends StatelessWidget {
  const _SystemStatusCard({
    required this.model,
    required this.primary,
    required this.primaryAction,
  });

  final DiagnosticsModel model;
  final DiagnosticIssue? primary;
  final Widget? primaryAction;

  @override
  Widget build(BuildContext context) {
    final strings = AppStringsScope.of(context);
    final theme = Theme.of(context);
    final tone = switch (model.overall) {
      DiagnosticOverall.healthy => StatusTone.good,
      DiagnosticOverall.idle || DiagnosticOverall.probing => StatusTone.neutral,
      DiagnosticOverall.attention =>
        model.issues.any((issue) => issue.severity == DiagnosticSeverity.bad)
            ? StatusTone.bad
            : StatusTone.warn,
      DiagnosticOverall.unavailable => StatusTone.neutral,
      DiagnosticOverall.stale => StatusTone.warn,
    };
    final colors = _tonePanelColors(context, tone);
    final icon = switch (model.overall) {
      DiagnosticOverall.healthy => Icons.check_circle_outline,
      DiagnosticOverall.idle => Icons.devices_outlined,
      DiagnosticOverall.probing => Icons.sync_rounded,
      DiagnosticOverall.attention => Icons.warning_amber_rounded,
      DiagnosticOverall.unavailable => Icons.monitor_heart_outlined,
      DiagnosticOverall.stale => Icons.schedule_rounded,
    };
    final links = model.links;
    final rtt = links?.medianRtt;
    final caption = theme.textTheme.bodySmall?.copyWith(
      color: theme.colorScheme.onSurfaceVariant,
      fontFeatures: AppTokens.tabularFontFeatures,
    );
    return Padding(
      key: const Key('diagnostics-system-status'),
      padding: const EdgeInsets.symmetric(vertical: AppTokens.space4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: AppTokens.space12,
            runSpacing: AppTokens.space4,
            children: [
              Text(
                primary == null ? strings.systemStatus : model.title,
                style: caption,
              ),
              Text(strings.diagnosticsScopeDefaultLocal, style: caption),
            ],
          ),
          const SizedBox(height: AppTokens.space8),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(icon, size: 20, color: colors.text),
              const SizedBox(width: AppTokens.space8),
              Expanded(
                child: Semantics(
                  header: true,
                  child: Text(
                    primary?.title ?? model.title,
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: AppTokens.space4),
          Text(
            primary?.detail ?? model.detail,
            style: theme.textTheme.bodyMedium?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
          if (primaryAction != null) ...[
            const SizedBox(height: AppTokens.space8),
            primaryAction!,
          ],
          if (links != null && links.online > 0 && links.confirmed > 0) ...[
            const SizedBox(height: AppTokens.space8),
            Wrap(
              key: const Key('diagnostics-current-quality'),
              spacing: AppTokens.space16,
              runSpacing: AppTokens.space4,
              children: [
                if (links.confirmed == links.online)
                  Tooltip(
                    message: strings.confirmedPathsTooltip,
                    child: Text(
                      strings.homeConfirmedLinksRatio(
                        links.confirmed,
                        links.online,
                      ),
                      style: caption,
                    ),
                  ),
                Tooltip(
                  message: strings.homeRttSamplesTooltip(links.samples),
                  child: Text(
                    '${strings.homeMedianRtt}  ${_diagnosticMillis(rtt, strings.componentStatusUnknown)}',
                    style: caption,
                  ),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}

class _DiagnosticsActions extends StatelessWidget {
  const _DiagnosticsActions({
    required this.refreshing,
    required this.onRecheck,
    this.onCopySummary,
  });

  final bool refreshing;
  final VoidCallback? onRecheck;
  final VoidCallback? onCopySummary;

  @override
  Widget build(BuildContext context) {
    final strings = AppStringsScope.of(context);
    return Wrap(
      key: const Key('diagnostics-primary-actions'),
      spacing: 12,
      runSpacing: 4,
      children: [
        OutlinedButton.icon(
          onPressed: onRecheck,
          icon: refreshing
              ? const SizedBox.square(
                  dimension: 16,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Icon(Icons.refresh_rounded, size: 16),
          label: Text(refreshing ? strings.rechecking : strings.checkAgain),
        ),
        if (onCopySummary != null)
          TextButton.icon(
            onPressed: onCopySummary,
            icon: const Icon(Icons.copy_all_outlined, size: 17),
            label: Text(strings.copyDiagnosticsSummary),
          ),
      ],
    );
  }
}

String _diagnosticMillis(num? milliseconds, String unknown) =>
    milliseconds == null
    ? unknown
    : '${milliseconds.toStringAsFixed(milliseconds % 1 == 0 ? 0 : 1)} ms';
