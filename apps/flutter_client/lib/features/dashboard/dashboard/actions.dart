part of '../dashboard_page.dart';

/// Room selection is the stopped Home's main entry. The configured primary
/// network remains available through the original daemon authority.
class _HomeActions extends StatelessWidget {
  const _HomeActions({
    required this.status,
    required this.daemonBusy,
    required this.initialProbePending,
    required this.canControlLocalDaemon,
    required this.configuredRoom,
    required this.onStartDaemon,
    this.onOpenRooms,
  });

  final _NetworkStatus status;
  final bool daemonBusy;
  final bool initialProbePending;
  final bool canControlLocalDaemon;
  final bool configuredRoom;
  final Future<void> Function() onStartDaemon;
  final VoidCallback? onOpenRooms;

  @override
  Widget build(BuildContext context) {
    final strings = AppStringsScope.of(context);
    final hasRoomEntry = onOpenRooms != null;
    final onStart = daemonBusy || initialProbePending ? null : onStartDaemon;
    final startLabel = daemonBusy
        ? strings.daemonWorking
        : !hasRoomEntry
        ? strings.startP2wlan
        : configuredRoom
        ? strings.homeConnectConfiguredRoom
        : strings.homeStartPersonalNetwork;
    final Widget configuredStart = hasRoomEntry
        ? OutlinedButton.icon(
            key: const Key('dashboard-start-button'),
            onPressed: onStart,
            icon: daemonBusy
                ? _ButtonSpinner(color: Theme.of(context).colorScheme.primary)
                : const _HomeActionIcon('power'),
            label: Text(startLabel),
          )
        : FilledButton.icon(
            key: const Key('dashboard-start-button'),
            onPressed: onStart,
            icon: daemonBusy
                ? const _ButtonSpinner()
                : const _HomeActionIcon('power'),
            label: Text(startLabel),
          );

    // Status detection is automatic and intentionally has no foreground
    // refresh action. Polling may rebuild this widget, but it never turns into
    // a visible "syncing" task or asks the user to initiate data refresh.
    return switch (status) {
      _NetworkStatus.stopped when canControlLocalDaemon =>
        hasRoomEntry
            ? Wrap(
                spacing: AppTokens.space12,
                runSpacing: AppTokens.space12,
                children: [
                  FilledButton.icon(
                    key: const Key('home-open-rooms'),
                    onPressed: onOpenRooms,
                    icon: const _HomeActionIcon('log-in'),
                    label: Text(strings.homeChooseRoom),
                  ),
                  configuredStart,
                ],
              )
            : configuredStart,
      _ => const SizedBox.shrink(),
    };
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
