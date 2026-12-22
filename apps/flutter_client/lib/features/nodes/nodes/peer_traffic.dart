part of '../nodes_page.dart';

/// Pure presentation of counters and an optional rate from one owning scope.
class _PeerTrafficSection extends StatelessWidget {
  const _PeerTrafficSection({
    required this.counters,
    required this.strings,
    required this.current,
    this.transferBytesPerSecond,
    this.localScope = false,
    this.serviceUptimeMs,
    this.networkId,
    this.peerId,
    this.inspector = false,
  });

  final TrafficCounters counters;
  final AppStrings strings;
  final bool current;
  final int? transferBytesPerSecond;
  final bool localScope;
  final int? serviceUptimeMs;
  final String? networkId;
  final String? peerId;
  final bool inspector;

  @override
  Widget build(BuildContext context) => _DetailSection(
    key: const Key('peer-detail-traffic-card'),
    title: strings.nodesCurrentRecordedTraffic,
    icon: Icons.swap_vert_rounded,
    inspector: inspector,
    rows: [
      Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: TrafficTotals(counters: counters, keyPrefix: 'peer-traffic'),
      ),
      _DetailLine(
        label: strings.nodesCurrentCombinedRate,
        value: formatTransferRate(current ? transferBytesPerSecond : null),
        animate: current && transferBytesPerSecond != null,
      ),
      if (localScope)
        _DetailLine(
          label: strings.trafficServiceUptime,
          value: formatElapsedTime(
            current ? serviceUptimeMs : null,
            strings: strings,
          ),
        ),
      Padding(
        padding: const EdgeInsets.only(top: 8, bottom: 10),
        child: Text(
          strings.nodesTrafficFootnote(
            localScope: localScope,
            current: current,
          ),
          style: TextStyle(
            fontSize: 12,
            height: 1.45,
            color: Theme.of(context).colorScheme.onSurfaceVariant,
          ),
        ),
      ),
      if (networkId != null)
        Padding(
          padding: const EdgeInsets.only(top: 12),
          child: TrafficHistorySection(
            networkId: networkId,
            peerId: localScope ? null : peerId,
          ),
        ),
    ],
  );
}
