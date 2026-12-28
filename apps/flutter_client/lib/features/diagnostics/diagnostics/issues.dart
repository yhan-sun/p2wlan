part of '../diagnostics_page.dart';

/// User-actionable issues only, placed before the basic checks. Rendered only
/// when there is at least one issue — a healthy page never shows a redundant
/// "no issues" card. Each issue may offer one safe, real action (recheck,
/// view devices, open settings); issues without a real operation get a plain
/// explanation instead of a fabricated "auto fix".
class _IssuesPanel extends StatelessWidget {
  const _IssuesPanel({
    required this.issues,
    this.onOpenDevices,
    this.onOpenSettings,
    this.onReauthenticate,
    this.onOpenTechnicalDetails,
  });

  final List<DiagnosticIssue> issues;
  final VoidCallback? onOpenDevices;
  final VoidCallback? onOpenSettings;
  final VoidCallback? onReauthenticate;
  final VoidCallback? onOpenTechnicalDetails;

  @override
  Widget build(BuildContext context) {
    final strings = AppStringsScope.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          strings.needsAttention,
          style: TextStyle(
            fontSize: 14,
            fontWeight: FontWeight.w600,
            color: Theme.of(context).colorScheme.onSurface,
          ),
        ),
        const SizedBox(height: AppTokens.space8),
        for (var index = 0; index < issues.length; index++) ...[
          if (index != 0) const SizedBox(height: AppTokens.space10),
          _IssueRow(
            issue: issues[index],
            onOpenDevices: onOpenDevices,
            onOpenSettings: onOpenSettings,
            onReauthenticate: onReauthenticate,
            onOpenTechnicalDetails: onOpenTechnicalDetails,
          ),
        ],
      ],
    );
  }
}

class _IssueRow extends StatelessWidget {
  const _IssueRow({
    required this.issue,
    this.onOpenDevices,
    this.onOpenSettings,
    this.onReauthenticate,
    this.onOpenTechnicalDetails,
  });

  final DiagnosticIssue issue;
  final VoidCallback? onOpenDevices;
  final VoidCallback? onOpenSettings;
  final VoidCallback? onReauthenticate;
  final VoidCallback? onOpenTechnicalDetails;

  @override
  Widget build(BuildContext context) {
    final strings = AppStringsScope.of(context);
    final theme = Theme.of(context);
    final colors = _tonePanelColors(context, _severityTone(issue.severity));
    final action = _issueAction(
      context,
      issue,
      strings,
      onOpenDevices: onOpenDevices,
      onOpenSettings: onOpenSettings,
      onReauthenticate: onReauthenticate,
      onOpenTechnicalDetails: onOpenTechnicalDetails,
    );
    return Container(
      decoration: BoxDecoration(
        color: colors.bg,
        borderRadius: BorderRadius.circular(AppTokens.radiusMd),
        border: Border.all(color: colors.border),
      ),
      padding: const EdgeInsets.all(AppTokens.space12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.only(top: 1),
                child: Icon(
                  issue.severity == DiagnosticSeverity.bad
                      ? Icons.error_outline_rounded
                      : Icons.info_outline_rounded,
                  color: colors.text,
                  size: 18,
                ),
              ),
              const SizedBox(width: AppTokens.space10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      issue.title,
                      style: TextStyle(
                        color: theme.colorScheme.onSurface,
                        fontSize: 13,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      issue.detail,
                      style: TextStyle(
                        color: theme.colorScheme.onSurfaceVariant,
                        fontSize: 12,
                        height: 1.35,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          if (action != null) ...[
            const SizedBox(height: AppTokens.space10),
            Align(alignment: Alignment.centerLeft, child: action),
          ],
        ],
      ),
    );
  }
}

/// The first recovery and secondary rows use the same real navigation actions.
Widget? _issueAction(
  BuildContext context,
  DiagnosticIssue issue,
  AppStrings strings, {
  VoidCallback? onOpenDevices,
  VoidCallback? onOpenSettings,
  VoidCallback? onReauthenticate,
  VoidCallback? onOpenTechnicalDetails,
}) {
  switch (issue.kind) {
    case DiagnosticIssueKind.stale:
    case DiagnosticIssueKind.serviceUnavailable:
    case DiagnosticIssueKind.statusUnavailable:
      // The primary status card owns the one recheck action.
      return null;
    case DiagnosticIssueKind.peerPath:
      if (onOpenDevices == null) return null;
      return OutlinedButton.icon(
        onPressed: onOpenDevices,
        icon: const Icon(Icons.hub_outlined, size: 16),
        label: Text(strings.openDevices),
      );
    case DiagnosticIssueKind.reauthRequired:
      final action = onReauthenticate ?? onOpenSettings;
      if (action == null) return null;
      return OutlinedButton.icon(
        key: const Key('diagnostics-reauthenticate'),
        onPressed: action,
        icon: const Icon(Icons.login_rounded, size: 16),
        label: Text(
          onReauthenticate != null ? strings.signInAgain : strings.openSettings,
        ),
      );
    case DiagnosticIssueKind.controlDisconnected:
      if (onOpenSettings != null) {
        return TextButton.icon(
          key: const Key('diagnostics-check-settings'),
          onPressed: onOpenSettings,
          style: TextButton.styleFrom(
            minimumSize: const Size(64, 33),
            padding: const EdgeInsets.symmetric(horizontal: 13),
            backgroundColor: P2WlanColors.of(context).surfaceMuted,
            foregroundColor: P2WlanColors.of(context).warningText,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(9),
            ),
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          ),
          label: Text(firstCopy(strings, 'checkSettings')),
        );
      }
      return _technicalAction(strings, onOpenTechnicalDetails);
    case DiagnosticIssueKind.serviceHealth:
    case DiagnosticIssueKind.criticalTask:
    case DiagnosticIssueKind.relay:
      return _technicalAction(strings, onOpenTechnicalDetails);
  }
}

Widget? _technicalAction(
  AppStrings strings,
  VoidCallback? onOpenTechnicalDetails,
) {
  if (onOpenTechnicalDetails == null) return null;
  return OutlinedButton.icon(
    onPressed: onOpenTechnicalDetails,
    icon: const Icon(Icons.manage_search_rounded, size: 16),
    label: Text(strings.diagnosticsViewDetails),
  );
}
