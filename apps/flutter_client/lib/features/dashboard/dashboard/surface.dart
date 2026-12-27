part of '../dashboard_page.dart';

/// Devices lead the overview. Wide windows use the spare horizontal space
/// for traffic; narrow windows or enlarged text stack it below the devices.
class _DashboardDetailsLayout extends StatelessWidget {
  const _DashboardDetailsLayout({required this.devices, required this.traffic});

  final Widget devices;
  final Widget traffic;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final main = KeyedSubtree(
        key: const Key('home-devices-panel'),
        child: devices,
      );
      final aside = KeyedSubtree(
        key: const Key('home-traffic-panel'),
        child: traffic,
      );
      final wide =
          constraints.maxWidth >= 900 &&
          MediaQuery.textScalerOf(context).scale(14) <= 18;
      // Keep the same element tree when changing orientation or text size.
      // Replacing Row with Column would discard the live chart's samples,
      // inspected interval, and keyboard focus.
      return Flex(
        direction: wide ? Axis.horizontal : Axis.vertical,
        crossAxisAlignment: wide
            ? CrossAxisAlignment.start
            : CrossAxisAlignment.stretch,
        children: [
          Flexible(flex: wide ? 7 : 0, fit: FlexFit.tight, child: main),
          SizedBox(
            width: wide ? AppTokens.space16 : 0,
            height: wide ? 0 : AppTokens.space16,
          ),
          Flexible(flex: wide ? 3 : 0, fit: FlexFit.tight, child: aside),
        ],
      );
    },
  );
}

/// Supporting Home sections use the same restrained surface treatment as the
/// rest of the product. On wide layouts they form the dashboard's two-column
/// information grid; on narrow layouts they stack with unchanged reading
/// order.
class _DashboardSectionSurface extends StatelessWidget {
  const _DashboardSectionSurface({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = P2WlanColors.of(context);
    final dark = theme.brightness == Brightness.dark;
    return Container(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: dark
              ? const [Color(0xFF161D22), Color(0xFF121A1F)]
              : const [Color(0xFFFFFFFF), Color(0xFFF8FBFC)],
        ),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: colors.border),
        boxShadow: dark
            ? const []
            : [
                BoxShadow(
                  color: Colors.black.withValues(alpha: .035),
                  blurRadius: 14,
                  offset: const Offset(0, 5),
                ),
              ],
      ),
      clipBehavior: Clip.antiAlias,
      child: Padding(
        padding: const EdgeInsets.all(AppTokens.space16),
        child: child,
      ),
    );
  }
}

/// Groups the live chart and its real counters into one quiet material deck.
/// The chart and summary keep their own keys/state and are only wrapped.
class _TrafficDeck extends StatelessWidget {
  const _TrafficDeck({this.activity, this.summary});

  final Widget? activity;
  final Widget? summary;

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final colors = P2WlanColors.of(context);
    return Container(
      key: const Key('home-traffic-card'),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: dark
              ? const [Color(0xFF151D24), Color(0xFF10181E)]
              : const [Color(0xFFFFFFFF), Color(0xFFF6FBFA)],
        ),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: colors.border),
        boxShadow: dark
            ? const []
            : [
                BoxShadow(
                  color: Colors.black.withValues(alpha: .035),
                  blurRadius: 14,
                  offset: const Offset(0, 5),
                ),
              ],
      ),
      clipBehavior: Clip.antiAlias,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            ?activity,
            if (activity != null && summary != null)
              const SizedBox(height: AppTokens.space8),
            ?summary,
          ],
        ),
      ),
    );
  }
}

/// Manual daemon recovery command behind progressive disclosure: only a quiet
/// "manual start needed" header by default; the terminal block appears on
/// demand, never on a healthy page.
class _ManualCommandCard extends StatefulWidget {
  const _ManualCommandCard({required this.command});

  final String command;

  @override
  State<_ManualCommandCard> createState() => _ManualCommandCardState();
}

class _ManualCommandCardState extends State<_ManualCommandCard> {
  final _commandKey = GlobalKey();
  var _expanded = false;

  @override
  Widget build(BuildContext context) {
    final strings = AppStringsScope.of(context);
    final command = KeyedSubtree(
      key: _commandKey,
      child: _expanded
          ? Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    strings.manualLaunchCommandBody,
                    style: const TextStyle(
                      fontSize: 12,
                      color: AppTokens.colorConsoleText,
                      height: 1.35,
                    ),
                  ),
                  const SizedBox(height: AppTokens.space10),
                  SelectableText(
                    widget.command,
                    style: const TextStyle(
                      fontSize: 12,
                      height: 1.35,
                      color: AppTokens.colorConsoleText,
                      fontFeatures: AppTokens.tabularFontFeatures,
                    ),
                  ),
                  const SizedBox(height: AppTokens.space8),
                  Align(
                    alignment: Alignment.centerRight,
                    child: TextButton.icon(
                      key: const Key('home-manual-command-copy'),
                      onPressed: () => _copy(context, strings),
                      icon: const Icon(Icons.copy_rounded, size: 16),
                      label: Text(strings.copyLaunchCommand),
                    ),
                  ),
                ],
              ),
            )
          : const SizedBox(width: double.infinity),
    );
    return DecoratedBox(
      decoration: BoxDecoration(
        color: AppTokens.colorConsoleBg,
        borderRadius: BorderRadius.circular(AppTokens.radiusMd),
        border: Border.all(color: AppTokens.colorConsoleBorder),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    strings.manualStartNeeded,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w700,
                      color: AppTokens.colorConsoleText,
                    ),
                  ),
                ),
                TextButton(
                  key: const Key('home-manual-command-toggle'),
                  onPressed: () => setState(() => _expanded = !_expanded),
                  style: TextButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        _expanded ? strings.hideCommand : strings.viewCommand,
                      ),
                      Icon(
                        _expanded
                            ? Icons.keyboard_arrow_up_rounded
                            : Icons.keyboard_arrow_down_rounded,
                        size: 16,
                      ),
                    ],
                  ),
                ),
              ],
            ),
            if (MediaQuery.disableAnimationsOf(context))
              command
            else
              AnimatedSize(
                duration: AppMotion.durationOf(context),
                curve: AppMotion.curve,
                alignment: Alignment.topCenter,
                child: command,
              ),
          ],
        ),
      ),
    );
  }

  Future<void> _copy(BuildContext context, AppStrings strings) async {
    final scope = AppNoticeScope.ownerOf(context);
    await Clipboard.setData(ClipboardData(text: widget.command));
    if (!context.mounted) return;
    showAppNotice(
      context,
      scope: scope,
      content: Text(strings.copiedLaunchCommand),
    );
  }
}
