part of '../diagnostics_models.dart';

enum SubnetRoutingState {
  unsupported,
  off,
  waiting,
  active,
  conflict,
  stale,
  offline,
  unavailable,
  permissionError,
}

/// A single local daemon decision, not a Control catalog entry. A published
/// prefix is not evidence that this client installed a route or enabled SNAT.
class SubnetRoutingSnapshot {
  SubnetRoutingSnapshot._(
    this.state,
    this.prefix,
    this.gatewayDeviceId,
    this.isGateway,
    this.reason,
    this._lease,
  );

  final SubnetRoutingState state;
  final String? prefix;
  final String? gatewayDeviceId;
  final bool isGateway;
  final String? reason;
  final Duration _lease;
  final Stopwatch _age = Stopwatch()..start();

  // Reopening Advanced must not give a cached snapshot a fresh lease.
  Duration get remaining => _lease - _age.elapsed;

  static SubnetRoutingSnapshot? parse(Object? value) {
    if (value is! Map<String, dynamic>) return null;
    final prefix = _privatePrefix(value['prefix']);
    final id = value['gateway_device_id'];
    final gateway = id is String && id.trim().isNotEmpty ? id : null;
    final seconds = value['remaining_seconds'];
    final role = value['role'];
    final validLease = seconds is int && seconds > 0 && seconds <= 30;
    final reason = value['reason'];
    final state = switch (value['state']) {
      'unsupported' => SubnetRoutingState.unsupported,
      'off' => SubnetRoutingState.off,
      'waiting' || 'stale'
          when reason == 'gateway_offline' ||
              reason == 'subnet_gateway_offline' =>
        SubnetRoutingState.unavailable,
      'permission_error' when reason == 'subnet_gateway_offline' =>
        SubnetRoutingState.unavailable,
      'waiting' => SubnetRoutingState.waiting,
      'conflict' => SubnetRoutingState.conflict,
      'permission_error' => SubnetRoutingState.permissionError,
      'offline' => SubnetRoutingState.offline,
      'active'
          when validLease &&
              prefix != null &&
              (role == 'gateway' || (role == 'client' && gateway != null)) =>
        SubnetRoutingState.active,
      _ => SubnetRoutingState.stale,
    };
    return SubnetRoutingSnapshot._(
      state,
      prefix,
      gateway,
      role == 'gateway',
      reason is String ? reason : null,
      validLease ? Duration(seconds: seconds) : Duration.zero,
    );
  }

  static String? _privatePrefix(Object? raw) {
    if (raw is! String || raw.length > 18) return null;
    final parts = raw.split('/');
    if (parts.length != 2) return null;
    final ip = InternetAddress.tryParse(parts.first);
    final bits = int.tryParse(parts.last);
    if (ip == null ||
        ip.type != InternetAddressType.IPv4 ||
        bits == null ||
        bits < 8 ||
        bits > 32 ||
        ip.address != parts.first ||
        bits.toString() != parts.last) {
      return null;
    }
    final bytes = ip.rawAddress;
    final private =
        bytes[0] == 10 ||
        (bytes[0] == 172 && bytes[1] >= 16 && bytes[1] <= 31 && bits >= 12) ||
        (bytes[0] == 192 && bytes[1] == 168 && bits >= 16);
    final address = bytes.fold<int>(0, (n, byte) => (n << 8) | byte);
    return private && (address & ((1 << (32 - bits)) - 1)) == 0 ? raw : null;
  }
}
