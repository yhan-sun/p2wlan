part of '../diagnostics_models.dart';

// The daemon's default Direct/Relay data-plane keepalive cadence is 25s. A
// verified RTT is displayable for three probe intervals; after that the UI
// must fail closed instead of presenting a historical number as live.
const int _rttFreshnessWindowMs = 3 * 25 * 1000;

class PeerSnapshot {
  PeerSnapshot({
    required this.nodeId,
    required this.deviceName,
    this.platform = '',
    required this.appVersion,
    required this.virtualIp,
    required this.endpoint,
    required this.natType,
    required this.online,
    required this.lastSeen,
    required this.remoteRelayLatencyMs,
    required this.state,
    required this.activePath,
    this.activePathType,
    this.activePathTypeReported = false,
    required this.directType,
    required this.isRelay,
    required this.bytesSent,
    required this.bytesReceived,
    this.bytesSentReported = true,
    this.bytesReceivedReported = true,
    required this.relayServer,
    required this.warning,
    required this.connectedForMs,
    required this.direct,
    required this.relay,
    required this.currentPathSelection,
    required this.relayConfirmedEndpoint,
    required this.relayConfirmedGeneration,
    required this.pathObservability,
  });

  final String nodeId;
  final String deviceName;

  /// Platform reported by newer daemons/control-plane snapshots. Older
  /// snapshots omit it and the UI falls back to a conservative name heuristic.
  final String platform;
  final String appVersion;
  final String virtualIp;
  final String? endpoint;
  final String natType;
  final bool online;
  final int lastSeen;

  /// RTT from the remote peer to that peer's selected relay. This is topology
  /// diagnostics only and must never be rendered as this client's peer RTT.
  final int? remoteRelayLatencyMs;
  final String state;
  final String? activePath;

  /// Daemon's explicit active-route type (e.g. `udp_direct`, `relay`).
  /// When the daemon emits the field as `null`, it explicitly says there is no
  /// active path; selector or historical confirmation evidence must not
  /// override that.
  final String? activePathType;
  final bool activePathTypeReported;
  final String directType;
  final bool isRelay;
  final int bytesSent;
  final int bytesReceived;
  final bool bytesSentReported;
  final bool bytesReceivedReported;

  int? get reportedBytesSent =>
      bytesSentReported && bytesSent >= 0 ? bytesSent : null;
  int? get reportedBytesReceived =>
      bytesReceivedReported && bytesReceived >= 0 ? bytesReceived : null;
  final String? relayServer;
  final String? warning;
  final int? connectedForMs;
  final PathHealthSnapshot direct;
  final PathHealthSnapshot relay;
  final PathSelectionSnapshot? currentPathSelection;

  /// Relay endpoint whose ingress carried the confirming forced-relay probe
  /// ACK (daemon `relay_confirmed_endpoint`).  Present ONLY after a matching
  /// encrypted relay probe ACK — never from a TCP/TLS connect, a queued
  /// registration, or a candidate RTT.
  final String? relayConfirmedEndpoint;

  /// Network generation of the relay probe ACK confirmation.
  final int? relayConfirmedGeneration;

  final PathObservabilitySnapshot pathObservability;

  factory PeerSnapshot.fromJson(JsonMap json) {
    final selectionJson = _mapOrNull(json['current_path_selection']);
    final activePathTypeReported = json.containsKey('active_path_type');
    return PeerSnapshot(
      nodeId: _string(json['node_id']),
      deviceName: _string(json['device_name']),
      platform: _string(
        json['platform'] ?? json['device_platform'] ?? json['os'],
      ),
      appVersion: _string(json['app_version']),
      virtualIp: _string(json['virtual_ip']),
      endpoint: _nullableString(json['endpoint']),
      natType: _string(json['nat_type'], 'unknown'),
      // Lifecycle evidence is fail-closed. A missing field from a partial or
      // mixed-version snapshot must not make a stale peer appear connected.
      online: _bool(json['online'], false),
      lastSeen: _int(json['last_seen']),
      remoteRelayLatencyMs: _intOrNull(json['remote_relay_latency_ms']),
      state: _string(json['state'], 'unknown'),
      activePath: _nullableString(json['active_path']),
      activePathType: _nullableString(json['active_path_type']),
      activePathTypeReported: activePathTypeReported,
      directType: _string(json['direct_type'], 'unknown'),
      isRelay: _bool(json['is_relay']),
      bytesSent: _counterOrNull(json['bytes_sent']) ?? 0,
      bytesReceived: _counterOrNull(json['bytes_received']) ?? 0,
      bytesSentReported: _counterOrNull(json['bytes_sent']) != null,
      bytesReceivedReported: _counterOrNull(json['bytes_received']) != null,
      relayServer: _nullableString(json['relay_server']),
      warning: _nullableString(json['warning']),
      connectedForMs: _intOrNull(json['connected_for_ms']),
      direct: PathHealthSnapshot.fromJson(_map(json['direct'])),
      relay: PathHealthSnapshot.fromJson(_map(json['relay'])),
      currentPathSelection: selectionJson == null
          ? null
          : PathSelectionSnapshot.fromJson(selectionJson),
      relayConfirmedEndpoint: _nullableString(json['relay_confirmed_endpoint']),
      relayConfirmedGeneration: _intOrNull(json['relay_confirmed_generation']),
      pathObservability: _pathObservabilityOrEmpty(json['path_observability']),
    );
  }

  String get displayName {
    final trimmed = deviceName.trim();
    if (trimmed.isNotEmpty) return trimmed;
    return nodeId.length <= 12 ? nodeId : nodeId.substring(0, 12);
  }

  String get path {
    if (!online) return 'offline';
    // A usable business path must carry traffic in both directions. When this
    // host received business packets but never sent any, its local VPN/TUN
    // egress is broken; showing Direct/Relay here would be a fake connection.
    final oneWayFakeDirect =
        bytesSentReported &&
        bytesSent == 0 &&
        bytesReceivedReported &&
        bytesReceived > 0;
    // A daemon-reported null/empty active_path_type is explicit "no active
    // route"; do not let a stale selector or historical confirmation claim a
    // usable Direct/Relay path over it.
    final noActiveRoute =
        activePathTypeReported &&
        (activePathType == null ||
            activePathType!.trim().isEmpty ||
            activePath == null);
    if (oneWayFakeDirect || noActiveRoute) {
      return 'probing';
    }
    // A daemon state/selection is not a usable path until the corresponding
    // encrypted evidence is present. Fail closed so a relay reconnect or a
    // candidate probe cannot be rendered as an established connection.
    if (activePath == 'relay' && _hasRelayConfirmation) return 'relay';
    if (activePath == 'direct' && state == 'direct') return 'direct';
    // Keep the confirmed relay active while Direct is only a background trial.
    // A selector snapshot may already say `direct` before the encrypted Direct
    // ACK is committed to `active_path`; it must not make the UI hide the
    // verified relay in that interval.
    if (_hasRelayConfirmation &&
        (state == 'relay' || isRelay || activePath == 'relay')) {
      return 'relay';
    }
    final selected = currentPathSelection?.path;
    if (selected == 'direct') {
      return currentPathSelection?.directConfirmed == true
          ? 'direct'
          : 'direct_trial';
    }
    if (selected == 'relay' && _hasRelayConfirmation) return 'relay';
    // The daemon may retain `state == direct` as background encrypted proof
    // while relay-first promotion is still waiting for the same-generation
    // relay ACK.  Without an active path, this is probing—not a usable Direct
    // connection and not a latency sample.
    if (state == 'direct') return 'probing';
    if (state == 'relay' || isRelay || activePath == 'relay') return 'probing';
    if (state == 'fallback_to_relay' ||
        state == 'hole_punching' ||
        state == 'connecting') {
      return 'probing';
    }
    // Roster presence and path usability are separate facts. An online peer
    // with no verified path is still online; it is probing until encrypted
    // Direct/Relay evidence arrives.
    return 'probing';
  }

  String get connectionType {
    if (!online) return 'offline';
    if (path == 'direct') {
      return directType == 'unknown' ? 'direct' : directType;
    }
    if (path == 'relay') return 'relay';
    if (path == 'direct_trial' || path == 'probing') return 'probing';
    return 'probing';
  }

  // Candidate timing and remote-to-relay RTT are not connection latency.
  PathHealthSnapshot? get _verifiedPathHealth => isDirectVerified
      ? direct
      : isRelayVerified
      ? relay
      : null;

  int? get latencyMs => _verifiedPathHealth?.displayLatencyMs;

  /// Last timed sample for the currently verified path, without smoothing.
  /// Older daemons without a sample age cannot label this sample as recent.
  int? get latestRttMs => _verifiedPathHealth?.latestRttMs;

  /// Smoothed RTT variation for the same fresh, verified path as [latencyMs].
  int? get jitterMs => latencyMs == null ? null : _verifiedPathHealth?.jitterMs;

  /// Candidate-probe RTT (UDP punch / STUN-style measurement).  This is NOT a
  /// connection latency: the peer's data path is not verified until
  /// [path] is `direct` or `relay`.  Used ONLY for the "探测中" label.
  int? get probeLatencyMs {
    if (!online) return null;
    if (path == 'direct_trial') return direct.displayLatencyMs;
    if (path == 'probing' &&
        currentPathSelection?.path == 'direct' &&
        currentPathSelection?.directConfirmed != true) {
      return direct.displayLatencyMs;
    }
    return null;
  }

  /// Whether the relay path to this peer is VERIFIED by a matching encrypted
  /// relay probe ACK (`relay_confirmed_endpoint` — daemon authority).  A
  /// transport connect, a queued registration, or a candidate RTT never sets
  /// this.
  bool get isRelayVerified => path == 'relay' && _hasRelayConfirmation;

  /// Whether the direct path to this peer is VERIFIED by a matching encrypted
  /// direct validation exchange (daemon `active_path == direct` requires the
  /// validation ACK).  Candidate probing never sets this.
  bool get isDirectVerified => path == 'direct' && state == 'direct';

  DateTime? get lastSeenAt {
    if (lastSeen <= 0) return null;
    final timestampMs = lastSeen < 10000000000 ? lastSeen * 1000 : lastSeen;
    return DateTime.fromMillisecondsSinceEpoch(timestampMs);
  }

  int get sortTimestampMs {
    final seen = lastSeenAt?.millisecondsSinceEpoch;
    if (seen != null) return seen;
    if (connectedForMs != null) {
      return DateTime.now().millisecondsSinceEpoch - connectedForMs!;
    }
    return 0;
  }

  bool get _hasRelayConfirmation =>
      relayConfirmedEndpoint != null &&
      relayConfirmedEndpoint!.isNotEmpty &&
      relayConfirmedGeneration != null;

  String? get lastError {
    if (warning case final warning?) return warning;
    return switch (path) {
      // Only the active path's own fresh error is a current path fault. A
      // fallback path's historical error (for example Direct failing before a
      // verified Relay took over) must not be presented as a current Relay
      // failure.
      'direct' => direct.visibleLastError,
      'relay' => relay.visibleLastError,
      _ => direct.visibleLastError ?? relay.visibleLastError,
    };
  }
}

class PathHealthSnapshot {
  PathHealthSnapshot({
    required this.lastSuccessAgeMs,
    required this.lastFailureAgeMs,
    required this.consecutiveFailures,
    required this.lastError,
    required this.lastErrorCode,
    required this.latencyMs,
    required this.rttEwmaMs,
    this.jitterMs,
  });

  final int? lastSuccessAgeMs;
  final int? lastFailureAgeMs;
  final int consecutiveFailures;
  final String? lastError;
  final String? lastErrorCode;
  final int? latencyMs;
  final int? rttEwmaMs;
  final int? jitterMs;

  /// The UI shows the smoothed RTT for this verified path. The raw sample is
  /// only a compatibility fallback for older daemons. Once the daemon reports
  /// that the last sample is older than the freshness window, fail closed and
  /// render `--` rather than a stale latency.
  ///
  /// This is the encrypted overlay/data-path RTT, not an ICMP echo measurement.
  int? get displayLatencyMs {
    if (lastSuccessAgeMs != null && lastSuccessAgeMs! > _rttFreshnessWindowMs) {
      return null;
    }
    return rttEwmaMs ?? latencyMs;
  }

  int? get latestRttMs {
    final age = lastSuccessAgeMs;
    final sample = latencyMs;
    if (age == null || age < 0 || age > _rttFreshnessWindowMs) return null;
    return sample != null && sample >= 0 ? sample : null;
  }

  String? get visibleLastError {
    if (_isNetworkGenerationRefresh(lastErrorCode, lastError)) return null;
    final successAge = lastSuccessAgeMs;
    final failureAge = lastFailureAgeMs;
    if (successAge != null && failureAge != null && successAge <= failureAge) {
      // The latest successful sample is newer (or same instant) than the
      // last failure: that error is historical, not a current fault.
      return null;
    }
    return lastError;
  }

  factory PathHealthSnapshot.fromJson(JsonMap json) {
    return PathHealthSnapshot(
      lastSuccessAgeMs: _intOrNull(json['last_success_age_ms']),
      lastFailureAgeMs: _intOrNull(json['last_failure_age_ms']),
      consecutiveFailures: _int(json['consecutive_failures']),
      lastError: _nullableString(json['last_error']),
      lastErrorCode: _nullableString(json['last_error_code']),
      latencyMs: _intOrNull(json['latency_ms']),
      rttEwmaMs: _intOrNull(json['rtt_ewma_ms']),
      jitterMs: _counterOrNull(json['jitter_ms']),
    );
  }
}

bool _isNetworkGenerationRefresh(String? code, String? reason) {
  const networkGenerationChanged = 'network_generation_changed';
  final normalizedCode = code?.trim();
  final normalizedReason = reason?.trim();
  return normalizedCode == networkGenerationChanged ||
      normalizedReason == networkGenerationChanged ||
      normalizedReason?.startsWith('$networkGenerationChanged:') == true;
}

class PathSelectionSnapshot {
  PathSelectionSnapshot({
    required this.path,
    required this.reasonCode,
    required this.reason,
    required this.directConfirmed,
    required this.relayHedged,
  });

  final String? path;
  final String reasonCode;
  final String reason;
  final bool directConfirmed;
  final bool relayHedged;

  factory PathSelectionSnapshot.fromJson(JsonMap json) {
    return PathSelectionSnapshot(
      path: _nullableString(json['path']),
      reasonCode: _string(json['reason_code']),
      reason: _string(json['reason']),
      directConfirmed: _bool(json['direct_confirmed']),
      relayHedged: _bool(json['relay_hedged']),
    );
  }
}
