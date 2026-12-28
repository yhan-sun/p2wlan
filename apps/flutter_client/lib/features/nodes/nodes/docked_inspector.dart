part of '../nodes_page.dart';

/// Keep room for a real catalog (not a sliver under an overlay). The width is
/// the content area after shell chrome and sidebar, not the window width.
bool _hasSplitSpace(BuildContext context, double width) =>
    width >= 820 && MediaQuery.textScalerOf(context).scale(13) <= 17;

class _InspectorSelection {
  const _InspectorSelection({
    required this.nodeId,
    required this.networkId,
    required this.store,
    required this.ownerRevision,
    required this.accountKey,
    required this.showDiagnostics,
    required this.restoreFocus,
  });

  final String nodeId;
  final String networkId;
  final StatusStore store;
  final int ownerRevision;
  final String accountKey;
  final bool showDiagnostics;
  final FocusNode? restoreFocus;
}

class _DeviceWorkspace extends StatelessWidget {
  const _DeviceWorkspace({
    required this.catalog,
    required this.inspector,
    required this.onLayout,
  });

  final Widget catalog;
  final Widget? inspector;
  final ValueChanged<double> onLayout;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final pane = inspector;
      final width = constraints.maxWidth;
      onLayout(width);
      // An already-open inspector survives a window resize. A narrower
      // workspace takes it in place; an inspector *opened* there still uses
      // the regular dialog. Preserve the underlying list and scroll offset.
      final detailOnly = pane != null && !_hasSplitSpace(context, width);
      final gutter = width >= 760 ? 33.0 : AppTokens.desktopPageGutter(width);
      final maxWidth = math.min(math.max(0, width - gutter * 2), 1040.0);
      final sideInset = pane == null || detailOnly
          ? 0.0
          : (width - maxWidth) / 2;
      final paneWidth = pane == null
          ? 0.0
          : detailOnly
          ? width
          : 326.0;
      final paneTop = detailOnly
          ? 0.0
          : math.min(150.0, constraints.maxHeight * 0.3);
      final centeredPane = pane == null
          ? null
          : ClipRect(
              child: TweenAnimationBuilder<double>(
                tween: Tween(begin: 0, end: 1),
                duration:
                    AppMotion.panelStyleOf(context).duration ?? Duration.zero,
                curve: AppMotion.revealCurve,
                child: pane,
                builder: (_, progress, child) => Opacity(
                  opacity: .9 + .1 * progress,
                  child: Transform.translate(
                    offset: Offset(8 * (1 - progress), 0),
                    child: child,
                  ),
                ),
              ),
            );
      return Stack(
        fit: StackFit.expand,
        children: [
          PositionedDirectional(
            start: 0,
            end: 0,
            top: 0,
            bottom: 0,
            child: ExcludeFocus(
              excluding: detailOnly,
              child: Offstage(offstage: detailOnly, child: catalog),
            ),
          ),
          if (pane != null)
            if (detailOnly)
              PositionedDirectional(
                end: 0,
                top: 0,
                bottom: 0,
                width: paneWidth,
                child: centeredPane!,
              )
            else
              PositionedDirectional(
                end: sideInset,
                top: paneTop,
                width: paneWidth,
                child: ConstrainedBox(
                  constraints: BoxConstraints(
                    maxHeight: math.min(
                      366.0,
                      math.max(0.0, constraints.maxHeight - paneTop - 24),
                    ),
                  ),
                  child: centeredPane!,
                ),
              ),
        ],
      );
    },
  );
}
