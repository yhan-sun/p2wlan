part of '../diagnostics_page.dart';

/// First design connection checks: local service, control server, virtual
/// adapter and device paths. Values are derived from real diagnostics facts;
/// unknown/stale/unreachable states stay distinct.
class _FirstConnectionChecks extends StatelessWidget {
  const _FirstConnectionChecks({
    required this.model,
    required this.snapshot,
    required this.healthReachable,
    required this.stale,
    required this.onOpenPaths,
  });

  final DiagnosticsModel model;
  final DiagnosticsSnapshot? snapshot;
  final bool healthReachable;
  final bool stale;
  final VoidCallback? onOpenPaths;

  @override
  Widget build(BuildContext context) {
    final strings = AppStringsScope.of(context);
    final theme = Theme.of(context);
    final colors = P2WlanColors.of(context);
    final service = model.checks
        .where((c) => c.title == strings.p2wlanService)
        .firstOrNull;
    final health = snapshot?.health;
    final serviceGood = service?.severity == DiagnosticSeverity.good;
    final serviceValue = serviceGood
        ? strings.daemonRunning
        : service?.value ?? strings.unavailable;
    final controlGood = health?.controlConnected == true && !stale;
    final controlReauth = health?.reauthRequired == true;
    final controlValue = controlReauth
        ? strings.issueReauthTitle
        : controlGood
        ? strings.statusNormal
        : firstCopy(strings, 'unreachable');
    final adapterReady =
        snapshot != null && health?.deviceLeaseHealthy == true && !stale;
    final adapterValue = adapterReady
        ? firstCopy(strings, 'ready')
        : firstCopy(strings, 'waitingUpdate');
    final waitingPaths =
        stale ||
        snapshot == null ||
        !healthReachable ||
        health?.controlConnected != true ||
        model.links == null ||
        model.links!.online == 0;
    final links = model.links;
    final pathsValue = waitingPaths || links == null
        ? firstCopy(strings, 'waitingUpdate')
        : [
            firstCopy(strings, 'directPaths', links.direct),
            firstCopy(strings, 'relayPaths', links.relay),
          ].join('  ');
    Widget row({
      required Key key,
      required String icon,
      required String label,
      required String value,
      required Color color,
      bool showDot = true,
      bool showChevron = false,
      VoidCallback? onTap,
    }) {
      final labelText = Text(
        label,
        style: theme.textTheme.bodyMedium?.copyWith(fontSize: 14, height: 1.3),
      );
      final valueRow = Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (showDot) ...[
            Container(
              width: 7,
              height: 7,
              decoration: BoxDecoration(
                color: color == colors.successText ? colors.successDot : color,
                shape: BoxShape.circle,
              ),
            ),
            const SizedBox(width: 7),
          ],
          Flexible(
            child: Text(
              value,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              textAlign: TextAlign.end,
              style: theme.textTheme.bodyMedium?.copyWith(
                fontSize: 13,
                color: color,
                fontWeight: FontWeight.w500,
                fontFeatures: AppTokens.tabularFontFeatures,
              ),
            ),
          ),
          if (showChevron) ...[
            const SizedBox(width: 8),
            DesktopIcon('chevron-right', size: 15, color: color),
          ],
        ],
      );
      final content = Padding(
        padding: const EdgeInsets.symmetric(vertical: 12),
        child: LayoutBuilder(
          builder: (context, constraints) {
            final stack =
                constraints.maxWidth < 600 ||
                MediaQuery.textScalerOf(context).scale(13) > 17;
            if (stack) {
              return Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  DesktopIcon(icon, size: 18, color: colors.textSecondary),
                  const SizedBox(width: AppTokens.space12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        labelText,
                        const SizedBox(height: 4),
                        valueRow,
                      ],
                    ),
                  ),
                ],
              );
            }
            return Row(
              children: [
                DesktopIcon(icon, size: 18, color: colors.textSecondary),
                const SizedBox(width: AppTokens.space12),
                Expanded(child: labelText),
                const SizedBox(width: AppTokens.space12),
                Expanded(
                  child: Align(
                    alignment: AlignmentDirectional.centerEnd,
                    child: valueRow,
                  ),
                ),
              ],
            );
          },
        ),
      );
      return FirstHoverRow(
        key: key,
        onTap: onTap,
        minHeight: 53,
        child: content,
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          firstCopy(strings, 'connectionChecks'),
          style: theme.textTheme.titleMedium?.copyWith(
            fontSize: 17,
            fontWeight: FontWeight.w600,
            height: 1.3,
          ),
        ),
        const SizedBox(height: 14),
        row(
          key: const Key('diagnostics-check-local-service'),
          icon: 'monitor',
          label: firstCopy(strings, 'localNetworkService'),
          value: serviceValue,
          color: serviceGood ? colors.successText : colors.warningText,
          showDot: serviceGood,
        ),
        row(
          key: const Key('diagnostics-check-control-server'),
          icon: 'server',
          label: firstCopy(strings, 'controlServer'),
          value: controlValue,
          color: controlGood ? colors.successText : colors.textSecondary,
          showDot: controlGood,
        ),
        row(
          key: const Key('diagnostics-check-virtual-adapter'),
          icon: 'network',
          label: strings.virtualAdapter,
          value: adapterValue,
          color: adapterReady ? colors.successText : colors.textSecondary,
          showDot: adapterReady,
        ),
        row(
          key: const Key('diagnostics-check-device-paths'),
          icon: 'path-direct',
          label: strings.peerPaths,
          value: pathsValue,
          color: waitingPaths ? colors.textSecondary : colors.successText,
          showDot: false,
          showChevron: !waitingPaths && onOpenPaths != null,
          onTap: waitingPaths ? null : onOpenPaths,
        ),
      ],
    );
  }
}
