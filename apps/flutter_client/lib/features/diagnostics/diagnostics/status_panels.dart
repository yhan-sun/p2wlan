part of '../diagnostics_page.dart';

class _ProtocolMtuPanel extends StatelessWidget {
  const _ProtocolMtuPanel({required this.snapshot});

  final DiagnosticsSnapshot? snapshot;

  @override
  Widget build(BuildContext context) {
    final strings = AppStringsScope.of(context);
    final protocol = _map(snapshot?.raw['protocol']);
    final mtu = _map(snapshot?.raw['mtu']);
    if (protocol.isEmpty && mtu.isEmpty) {
      return AppPanel(
        title: strings.protocolAndMtu,
        child: Text(
          strings.diagnosticsNoProtocolOrMtu,
          style: TextStyle(fontSize: 13, color: themeTextSecondary(context)),
        ),
      );
    }
    return AppPanel(
      title: strings.protocolAndMtu,
      child: Wrap(
        spacing: 24,
        runSpacing: 12,
        children: [
          if (protocol.isNotEmpty) ...[
            MetricTile(
              label: strings.diagnosticsDataPlane,
              value: _value(protocol['data_plane'], strings),
            ),
            MetricTile(
              label: strings.diagnosticsHandshake,
              value: _value(protocol['handshake'], strings),
            ),
            MetricTile(
              label: strings.diagnosticsAead,
              value: _value(protocol['aead'], strings),
            ),
            MetricTile(
              label: strings.diagnosticsSecurityAudit,
              value: _value(protocol['security_audit'], strings),
            ),
          ],
          if (mtu.isNotEmpty) ...[
            MetricTile(
              label: strings.diagnosticsRuntimeMtu,
              value: _value(mtu['configured_mtu'], strings),
            ),
            MetricTile(
              label: strings.protocolProfileLabel,
              value: _value(mtu['profile'], strings),
            ),
            MetricTile(
              label: strings.diagnosticsRelaySafeMtu,
              value: _value(mtu['relay_safe_mtu'], strings),
            ),
            MetricTile(
              label: strings.diagnosticsAutoPmtu,
              value: _value(mtu['automatic_pmtu'], strings),
            ),
          ],
        ],
      ),
    );
  }
}

class _TaskPanel extends StatelessWidget {
  const _TaskPanel({required this.snapshot});

  final DiagnosticsSnapshot? snapshot;

  @override
  Widget build(BuildContext context) {
    final strings = AppStringsScope.of(context);
    final tasks =
        snapshot?.health.criticalTasks ?? const <TaskStatusSnapshot>[];
    return AppPanel(
      title: strings.criticalTasks,
      child: tasks.isEmpty
          ? Text(
              strings.diagnosticsNoCriticalTasks,
              style: TextStyle(
                fontSize: 13,
                color: themeTextSecondary(context),
              ),
            )
          : Column(children: [for (final task in tasks) _TaskRow(task: task)]),
    );
  }
}

class _TaskRow extends StatelessWidget {
  const _TaskRow({required this.task});

  final TaskStatusSnapshot task;

  @override
  Widget build(BuildContext context) {
    final strings = AppStringsScope.of(context);
    final ok = task.error == null && (task.running || task.finished);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 7),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final badge = StatusBadge(
            label: ok ? strings.statusOk : strings.statusWarn,
            tone: ok ? StatusTone.good : StatusTone.warn,
          );
          final name = Text(
            task.name,
            style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
          );
          final error = task.error == null
              ? null
              : redactSensitive(task.error!);
          if (constraints.maxWidth < 380 && error != null) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(child: name),
                    const SizedBox(width: AppTokens.space10),
                    badge,
                  ],
                ),
                const SizedBox(height: AppTokens.space4),
                Text(
                  error,
                  style: TextStyle(
                    fontSize: 12,
                    color: P2WlanColors.of(context).dangerText,
                  ),
                ),
              ],
            );
          }
          return Row(
            children: [
              Expanded(child: name),
              if (error != null)
                Expanded(
                  child: Text(
                    error,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12,
                      color: P2WlanColors.of(context).dangerText,
                    ),
                  ),
                ),
              badge,
            ],
          );
        },
      ),
    );
  }
}
