import 'dart:async';

import 'package:flutter/material.dart';

import '../../../app/app_strings.dart';
import '../../../app/app_tokens.dart';
import '../../../core/models/diagnostics_models.dart';
import '../../../core/security/redactor.dart';
import '../../../shared/widgets/info_card.dart';
import '../../../shared/widgets/status_badge.dart';

/// Read-only. Never use an advertised route or a healthy overlay as a
/// substitute for the daemon's decision to activate this particular subnet.
class SubnetRoutingPanel extends StatefulWidget {
  const SubnetRoutingPanel({
    super.key,
    required this.snapshot,
    required this.stale,
  });

  final DiagnosticsSnapshot snapshot;
  final bool stale;

  @override
  State<SubnetRoutingPanel> createState() => _SubnetRoutingPanelState();
}

class _SubnetRoutingPanelState extends State<SubnetRoutingPanel> {
  Timer? _expiry;
  bool _expired = false;

  @override
  void initState() {
    super.initState();
    _armExpiry();
  }

  @override
  void didUpdateWidget(SubnetRoutingPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.snapshot.subnetRouting != widget.snapshot.subnetRouting) {
      _armExpiry();
    }
  }

  void _armExpiry() {
    _expiry?.cancel();
    _expired = false;
    final route = widget.snapshot.subnetRouting;
    if (route == null || route.state != SubnetRoutingState.active) return;
    _expiry = Timer(route.remaining, () {
      if (mounted && identical(route, widget.snapshot.subnetRouting)) {
        setState(() => _expired = true);
      }
    });
  }

  @override
  void dispose() {
    _expiry?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final snapshot = widget.snapshot;
    final route = snapshot.subnetRouting;
    if (route == null || snapshot.networkId != defaultNetworkId) {
      return const SizedBox.shrink();
    }
    final s = AppStringsScope.of(context);
    final theme = Theme.of(context);
    final gateway = route.isGateway
        ? null
        : snapshot.peers
              .where((p) => p.nodeId == route.gatewayDeviceId)
              .firstOrNull;
    final status = _status(snapshot, route, gateway);
    final (label, detail, tone) = switch (status) {
      SubnetRoutingState.unsupported => (
        s.subnetUnsupported,
        s.subnetUnsupportedDetail,
        StatusTone.neutral,
      ),
      SubnetRoutingState.off => (
        s.subnetDisabled,
        s.subnetDisabledDetail,
        StatusTone.neutral,
      ),
      SubnetRoutingState.waiting => (
        s.subnetWaiting,
        _waitingDetail(s, route),
        StatusTone.neutral,
      ),
      SubnetRoutingState.active => (
        s.subnetActive,
        route.isGateway
            ? s.subnetGatewayDetail
            : s.subnetClientDetail(redactSensitive(gateway!.displayName)),
        StatusTone.good,
      ),
      SubnetRoutingState.unavailable => (
        s.subnetUnavailable,
        _unavailableDetail(s, route, gateway),
        StatusTone.warn,
      ),
      SubnetRoutingState.conflict => (
        s.routeConflict,
        _conflictDetail(s, route),
        StatusTone.warn,
      ),
      SubnetRoutingState.stale => (
        s.stale,
        _staleDetail(s, route),
        StatusTone.warn,
      ),
      SubnetRoutingState.offline => (
        s.offline,
        s.subnetOfflineDetail,
        StatusTone.warn,
      ),
      SubnetRoutingState.permissionError => (
        s.subnetPermission,
        _permissionDetail(s, route),
        StatusTone.bad,
      ),
    };
    final showPrefix =
        status == SubnetRoutingState.active ||
        status == SubnetRoutingState.conflict;
    return AppPanel(
      key: const Key('diagnostics-subnet-routing'),
      title: s.subnetRouting,
      trailing: StatusBadge(label: label, tone: tone),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (showPrefix && route.prefix != null) ...[
            SelectableText(
              route.prefix!,
              style: TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.w600,
                color: theme.colorScheme.onSurface,
                fontFeatures: AppTokens.tabularFontFeatures,
              ),
            ),
            const SizedBox(height: AppTokens.space6),
          ],
          Text(
            detail,
            style: TextStyle(
              fontSize: 13,
              height: 1.45,
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
  }

  String _waitingDetail(AppStrings s, SubnetRoutingSnapshot route) {
    if (route.reason == 'device_session_required') {
      return s.subnetSessionWaitingDetail;
    }
    if (route.isGateway) return s.subnetGatewayWaitingDetail;
    return s.subnetWaitingDetail;
  }

  String _unavailableDetail(
    AppStrings s,
    SubnetRoutingSnapshot route,
    PeerSnapshot? gateway,
  ) {
    if (route.isGateway) return s.subnetGatewayUnavailableDetail;
    if (gateway == null || gateway.nodeId == widget.snapshot.nodeId) {
      return s.subnetUnavailableUnknownDetail;
    }
    return s.subnetUnavailableOnlineDetail(
      redactSensitive(gateway.displayName),
    );
  }

  String _conflictDetail(AppStrings s, SubnetRoutingSnapshot route) {
    return switch (route.reason) {
      'local_conflict' => s.subnetLocalConflictDetail,
      'vpn_conflict' => s.subnetVpnConflictDetail,
      'invalid_gateway' => s.subnetInvalidGatewayDetail,
      'invalid_prefix' ||
      'subnet_invalid_prefix' => s.subnetInvalidPrefixDetail,
      'subnet_conflict' => s.subnetAccountConflictDetail,
      _ => s.subnetConflictDetail,
    };
  }

  String _staleDetail(AppStrings s, SubnetRoutingSnapshot route) {
    return switch (route.reason) {
      'subnet_insecure_control' => s.subnetHttpsDetail,
      'subnet_invalid_prefix' => s.subnetInvalidPrefixDetail,
      'subnet_unsupported' => s.subnetServerUnsupportedDetail,
      'subnet_invalid_catalog' => s.subnetInvalidCatalogDetail,
      'subnet_lan_not_connected' ||
      'subnet_invalid_interface' => s.subnetLanInterfaceDetail,
      _ => s.subnetStaleDetail,
    };
  }

  String _permissionDetail(AppStrings s, SubnetRoutingSnapshot route) {
    return switch (route.reason) {
      'subnet_insecure_control' => s.subnetHttpsDetail,
      'subnet_forbidden' => s.subnetForbiddenDetail,
      'subnet_invalid_session' ||
      'device_session_required' => s.subnetSessionInvalidDetail,
      'subnet_lan_not_connected' ||
      'subnet_invalid_interface' => s.subnetLanInterfaceDetail,
      _ => s.subnetPermissionDetail,
    };
  }

  SubnetRoutingState _status(
    DiagnosticsSnapshot snapshot,
    SubnetRoutingSnapshot route,
    PeerSnapshot? gateway,
  ) {
    if (widget.stale || !snapshot.hasFreshPeerSnapshot) {
      return SubnetRoutingState.stale;
    }
    if (route.state == SubnetRoutingState.unavailable) {
      if (!route.isGateway &&
          gateway != null &&
          gateway.nodeId != snapshot.nodeId &&
          !gateway.online) {
        return SubnetRoutingState.offline;
      }
      return SubnetRoutingState.unavailable;
    }
    if (route.state != SubnetRoutingState.active) return route.state;
    if (_expired ||
        route.remaining <= Duration.zero ||
        snapshot.health.reauthRequired ||
        !snapshot.health.deviceLeaseHealthy) {
      return SubnetRoutingState.stale;
    }
    if (route.isGateway) {
      if (route.gatewayDeviceId != null &&
          route.gatewayDeviceId != snapshot.nodeId) {
        return SubnetRoutingState.stale;
      }
    } else {
      if (gateway == null || gateway.nodeId == snapshot.nodeId) {
        return SubnetRoutingState.stale;
      }
      if (!gateway.online) return SubnetRoutingState.offline;
    }
    return SubnetRoutingState.active;
  }
}
