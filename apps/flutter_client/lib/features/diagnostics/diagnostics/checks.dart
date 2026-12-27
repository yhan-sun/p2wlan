part of '../diagnostics_page.dart';

/// The three user-value checks: service, control service, device connections.
class _ChecksPanel extends StatelessWidget {
  const _ChecksPanel({required this.checks});

  final List<DiagnosticCheck> checks;

  @override
  Widget build(BuildContext context) {
    final strings = AppStringsScope.of(context);
    return AppPanel(
      title: strings.healthChecks,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (var index = 0; index < checks.length; index++) ...[
            _CheckRow(check: checks[index]),
            if (index != checks.length - 1)
              Divider(color: Theme.of(context).colorScheme.outlineVariant),
          ],
        ],
      ),
    );
  }
}

class _CheckRow extends StatelessWidget {
  const _CheckRow({required this.check});

  final DiagnosticCheck check;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = _tonePanelColors(context, _severityTone(check.severity));
    final title = Text(
      check.title,
      style: TextStyle(
        fontSize: 13,
        fontWeight: FontWeight.w600,
        color: theme.colorScheme.onSurface,
      ),
    );
    Text value(TextAlign align) => Text(
      check.value,
      textAlign: align,
      style: TextStyle(
        fontSize: 13,
        fontWeight: FontWeight.w600,
        color: colors.text,
        fontFeatures: AppTokens.tabularFontFeatures,
      ),
    );

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final stacked =
              constraints.maxWidth <
              MediaQuery.textScalerOf(context).scale(13) * 21;
          return Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                width: 30,
                height: 30,
                decoration: BoxDecoration(
                  color: colors.bg,
                  borderRadius: BorderRadius.circular(9),
                  border: Border.all(color: colors.border),
                ),
                alignment: Alignment.center,
                child: Icon(
                  switch (check.severity) {
                    DiagnosticSeverity.good => Icons.check_circle_outline,
                    DiagnosticSeverity.warning ||
                    DiagnosticSeverity.bad => Icons.warning_amber_rounded,
                    DiagnosticSeverity.neutral => Icons.help_outline_rounded,
                  },
                  size: 17,
                  color: colors.text,
                ),
              ),
              const SizedBox(width: AppTokens.space10),
              if (stacked)
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    spacing: AppTokens.space4,
                    children: [title, value(TextAlign.start)],
                  ),
                )
              else ...[
                Expanded(flex: 2, child: title),
                const SizedBox(width: AppTokens.space12),
                Expanded(flex: 3, child: value(TextAlign.end)),
              ],
            ],
          );
        },
      ),
    );
  }
}
