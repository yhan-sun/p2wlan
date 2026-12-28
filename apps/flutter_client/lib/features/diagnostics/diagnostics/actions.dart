part of '../diagnostics_page.dart';

/// Support-friendly summary, offered from Advanced → Support tools. Everything
/// that could carry a credential is passed through [redactSensitive] before it
/// reaches the clipboard.
Future<void> _copySummary(BuildContext context, StatusStore statusStore) async {
  final strings = AppStringsScope.of(context);
  final snapshot = _currentDiagnosticSnapshot(statusStore);
  final health = snapshot?.health;
  final links = DiagnosticLinks.fromSnapshot(snapshot);
  final lines = [
    'P2WLAN diagnostics',
    'platform=${Platform.operatingSystem}',
    'health_endpoint=${statusStore.healthReachable}',
    'status_endpoint=${statusStore.statusReachable}',
    'snapshot_current=${snapshot != null}',
    'service_health=${health?.status ?? "n/a"}',
    'control_connected=${health?.controlConnected ?? "n/a"}',
    'reauth_required=${health?.reauthRequired ?? "n/a"}',
    if (links != null)
      'online=${links.online} direct=${links.direct} relay=${links.relay}',
    if (statusStore.lastError != null) 'last_error=${statusStore.lastError}',
    if (health?.reason != null) 'health_reason=${health!.reason}',
  ];
  final safeSummary = redactSensitive(lines.join('\n'));
  await _copyDiagnosticsText(
    context,
    safeSummary,
    success: strings.diagnosticsSummaryCopied,
  );
}

Future<bool> _copyDiagnosticsText(
  BuildContext context,
  String text, {
  required String success,
  Duration? duration,
}) async {
  final strings = AppStringsScope.of(context);
  final scope = AppNoticeScope.ownerOf(context);
  var copied = false;
  try {
    await Clipboard.setData(ClipboardData(text: text));
    copied = true;
  } catch (_) {
    copied = false;
  }
  if (!context.mounted) return copied;
  if (scope != null && AppNoticeScope.ownerOf(context) != scope) {
    return copied;
  }
  final content = Text(copied ? success : strings.copyFailedRetry);
  if (duration != null) {
    showAppNotice(context, scope: scope, content: content, duration: duration);
  } else {
    showAppNotice(context, scope: scope, content: content);
  }
  return copied;
}
