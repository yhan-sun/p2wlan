import 'package:flutter/material.dart';

import '../../app/app_strings.dart';
import '../../app/p2wlan_colors.dart';
import '../../core/presentation/traffic_statistics.dart';
import 'traffic_history_scope.dart';
import 'traffic_totals.dart';

class TrafficHistorySection extends StatelessWidget {
  const TrafficHistorySection({super.key, this.networkId, this.peerId});

  final String? networkId;
  final String? peerId;

  @override
  Widget build(BuildContext context) {
    final scope = TrafficHistoryScope.maybeOf(context);
    if (scope == null) return const SizedBox.shrink();
    final strings = AppStringsScope.of(context);
    final store = scope.store;
    final summary = store.summary(
      settings: scope.settings,
      networkId: networkId,
      peerId: peerId,
    );
    final muted = Theme.of(context).colorScheme.onSurfaceVariant;
    final start = summary?.startedAt.toLocal();
    final since = start == null
        ? null
        : '${start.year}-${start.month.toString().padLeft(2, '0')}-${start.day.toString().padLeft(2, '0')}';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          strings.trafficSavedTotal,
          style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
        ),
        const SizedBox(height: 12),
        TrafficTotals(
          counters: summary?.counters ?? const TrafficCounters(),
          keyPrefix: 'traffic-history',
        ),
        const SizedBox(height: 8),
        Text(
          since == null
              ? strings.trafficHistoryWaiting
              : strings.trafficHistorySince(since),
          style: TextStyle(fontSize: 12, height: 1.45, color: muted),
        ),
        if (store.error != null) ...[
          const SizedBox(height: 8),
          Text(
            store.error == 'traffic_history_capacity'
                ? strings.trafficHistoryFull
                : store.loaded
                ? strings.trafficHistoryWriteFailed
                : strings.trafficHistoryReadFailed,
            style: TextStyle(
              color: P2WlanColors.of(context).warningText,
              fontSize: 12,
              height: 1.4,
            ),
          ),
          if (store.error != 'traffic_history_capacity')
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                onPressed: store.loading || store.saving
                    ? null
                    : () async {
                        if (store.loaded) {
                          await store.flush();
                        } else {
                          await store.load();
                        }
                        scope.onRefresh();
                      },
                icon: const Icon(Icons.refresh_rounded, size: 16),
                label: Text(
                  store.loaded ? strings.retrySaving : strings.retryLoading,
                ),
              ),
            ),
        ],
      ],
    );
  }
}
