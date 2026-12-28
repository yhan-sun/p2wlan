part of '../dashboard_page.dart';

/// The account's personal network is independent of the visible scope.
bool _showPersonalStart(StatusStore store, {bool viewingRooms = false}) {
  final active = store.snapshot;
  if (active != null) return isRoomNetwork(store.primaryNetworkId);
  return viewingRooms || !store.healthReachable || store.daemonStarting;
}

class _PersonalNetworkStart extends StatelessWidget {
  const _PersonalNetworkStart({
    required this.store,
    this.prominent = false,
    this.isolatedStart = true,
    this.reportFailure = false,
  });

  final StatusStore store;
  final bool prominent;
  final bool isolatedStart;
  final bool reportFailure;

  @override
  Widget build(BuildContext context) {
    final strings = AppStringsScope.of(context);
    final primaryColor = Theme.of(context).colorScheme.primary;
    final pending =
        store.daemonBusy ||
        (store.snapshot == null && store.startupCatalogSettling) ||
        (store.lastFetchedAt == null && store.refreshing);
    final allowed = isolatedStart
        ? store.canStartPersonalNetwork
        : !store.daemonReachable;
    final action = !pending && allowed ? () => _start(context) : null;
    final busy = store.daemonStarting;
    final icon = busy
        ? _ButtonSpinner(color: prominent ? null : primaryColor)
        : const _HomeActionIcon('power');
    final label = Text(
      busy
          ? strings.daemonWorking
          : prominent && isolatedStart
          ? firstCopy(strings, 'startMainNetwork')
          : strings.homeStartPersonalNetwork,
    );
    const key = Key('dashboard-start-button');
    final button = prominent
        ? FilledButton.icon(
            key: key,
            onPressed: action,
            style: FilledButton.styleFrom(
              minimumSize: const Size(64, 33),
              padding: const EdgeInsets.symmetric(horizontal: 13),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(9),
              ),
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
            icon: icon,
            label: label,
          )
        : OutlinedButton.icon(
            key: key,
            onPressed: action,
            icon: icon,
            label: label,
          );
    final legacyOccupied =
        store.snapshot != null && isRoomNetwork(store.primaryNetworkId);
    if (action != null || !legacyOccupied || pending) return button;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        button,
        const SizedBox(height: AppTokens.space4),
        Text(
          strings.homePersonalLegacyOccupied,
          style: Theme.of(context).textTheme.bodySmall
              ?.copyWith(color: P2WlanColors.of(context).textSecondary),
        ),
      ],
    );
  }

  Future<void> _start(BuildContext context) async {
    final owner = store.sessionRevision;
    final result = isolatedStart
        ? await store.startPersonalNetwork()
        : await store.startDaemon();
    if (result.ok ||
        !reportFailure ||
        !context.mounted ||
        owner != store.sessionRevision) {
      return;
    }
    final strings = AppStringsScope.of(context);
    showAppNotice(
      context,
      content: Text(
        result.failureCode == null
            ? strings.daemonOperationFailed
            : daemonStartupFailurePresentation(strings, result),
      ),
    );
  }
}

/// Room selection and the two explicitly named start operations on stopped
/// Home. Selecting a scope does not change which network either action starts.
class _HomeActions extends StatelessWidget {
  const _HomeActions({
    required this.store,
    required this.configuredRoom,
    this.isolatedStart = true,
    this.onOpenRooms,
  });

  final StatusStore store;
  final bool configuredRoom;
  final bool isolatedStart;
  final VoidCallback? onOpenRooms;

  @override
  Widget build(BuildContext context) {
    final strings = AppStringsScope.of(context);
    final initialProbePending =
        store.daemonBusy ||
        (store.snapshot == null && store.startupCatalogSettling) ||
        (store.lastFetchedAt == null && store.refreshing);
    return Wrap(
      spacing: AppTokens.space12,
      runSpacing: AppTokens.space12,
      children: [
        if (onOpenRooms != null)
          FilledButton.icon(
            key: const Key('home-open-rooms'),
            onPressed: onOpenRooms,
            icon: const _HomeActionIcon('log-in'),
            label: Text(strings.homeChooseRoom),
          ),
        if (isolatedStart || !configuredRoom)
          _PersonalNetworkStart(
            store: store,
            prominent: onOpenRooms == null,
            isolatedStart: isolatedStart,
          ),
        if (configuredRoom)
          OutlinedButton(
            key: Key(
              isolatedStart
                  ? 'dashboard-start-configured-room-button'
                  : 'dashboard-start-button',
            ),
            onPressed: initialProbePending ? null : store.startDaemon,
            child: Text(strings.homeConnectConfiguredRoom),
          ),
      ],
    );
  }
}

/// Keeps the filled, outlined and disabled button's own foreground color.
class _HomeActionIcon extends StatelessWidget {
  const _HomeActionIcon(this.name);

  final String name;

  @override
  Widget build(BuildContext context) {
    final iconTheme = IconTheme.of(context);
    return DesktopIcon(
      name,
      size: iconTheme.size ?? 18,
      color: iconTheme.color,
    );
  }
}

class _ButtonSpinner extends StatelessWidget {
  const _ButtonSpinner({this.color});

  final Color? color;

  @override
  Widget build(BuildContext context) {
    if (MediaQuery.disableAnimationsOf(context)) {
      return Icon(
        Icons.more_horiz_rounded,
        size: AppTokens.iconSm,
        color: color ?? Theme.of(context).colorScheme.onPrimary,
      );
    }
    return SizedBox.square(
      dimension: 14,
      child: CircularProgressIndicator(
        strokeWidth: 2,
        valueColor: AlwaysStoppedAnimation<Color>(
          color ?? Theme.of(context).colorScheme.onPrimary,
        ),
      ),
    );
  }
}
