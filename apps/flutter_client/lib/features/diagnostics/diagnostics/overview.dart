part of '../diagnostics_page.dart';

/// First visual layer: "is P2WLAN OK right now?" answered with an overall
/// state, a user-facing title, and a plain-language detail line.
///
/// The conclusion stays readable while refreshing. Recheck and support actions
/// follow the actionable issues, keeping the result ahead of its tools.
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
        TextButton.icon(
          onPressed: onRecheck,
          style: TextButton.styleFrom(
            minimumSize: const Size(64, 33),
            padding: const EdgeInsets.symmetric(horizontal: 13),
            backgroundColor: P2WlanColors.of(context).surfaceMuted,
            foregroundColor: P2WlanColors.of(context).textPrimary,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(9),
            ),
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          ),
          icon: refreshing
              ? const SizedBox.square(
                  dimension: 16,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const DesktopIcon('refresh', size: 16),
          label: Text(refreshing ? strings.rechecking : strings.checkAgain),
        ),
        if (onCopySummary != null)
          TextButton.icon(
            onPressed: onCopySummary,
            style: TextButton.styleFrom(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(11),
              ),
            ),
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
