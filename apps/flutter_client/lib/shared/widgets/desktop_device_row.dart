import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app/app_strings.dart';
import '../../app/app_tokens.dart';
import '../../app/app_typography.dart';
import '../../app/p2wlan_colors.dart';
import '../../core/presentation/network_overview.dart';
import '../../features/wake/wake_strings.dart';
import '../formatters.dart';
import 'app_motion.dart';
import 'app_notice.dart';
import 'desktop_icon.dart';
import 'device_type_icon.dart';
import 'peer_path_indicator.dart';
import 'sidebar_item.dart' show SidebarHoverIntent;
import 'status_badge.dart';

const _previewBreakpoint = 450.0;
const _previewAddressWidth = 136.0;
const _previewPathWidth = 96.0;
const _previewRttWidth = 76.0;
const _previewActionWidth = 28.0;
const _previewCopyWidth = 40.0;
const _previewQuickMenuWidth = 40.0;
const _copyFeedbackDuration = AppTokens.durationCopyFeedback;
const _catalogColumnBreakpoint = 620.0;
const _catalogPadding = AppTokens.space16;
const _catalogMenuSize = 32.0;
const _catalogActionSize = 24.0;
const _directoryRowHeight = 63.0;
const _directoryHeaderHeight = 35.0;
const _directoryGap = 10.0;
const _directoryHorizontal = 8.0;
const _directoryActionWidth = 30.0;
const _rowRadius = 8.0;
const _rowHoverDuration = Duration(milliseconds: 130);

Duration _rowMotionDuration(BuildContext context) =>
    MediaQuery.disableAnimationsOf(context) ? Duration.zero : _rowHoverDuration;

Color _rowHoverWash(BuildContext context, P2WlanColors colors) =>
    Color.alphaBlend(
      colors.focus.withValues(
        alpha: Theme.of(context).brightness == Brightness.dark ? 0.10 : 0.06,
      ),
      colors.surfaceElevated,
    );

bool _showPreviewColumns(
  BuildContext context,
  double width, {
  required bool showCopy,
}) =>
    width >=
        _previewBreakpoint *
                (MediaQuery.textScalerOf(context).scale(13) / 13).clamp(
                  1,
                  1.3,
                ) +
            (showCopy
                ? _previewCopyWidth +
                      _previewQuickMenuWidth -
                      _previewActionWidth
                : 0) &&
    MediaQuery.textScalerOf(context).scale(13) <= 17;

/// Header and rows must switch columns at the exact same content width.
double _columnScale(BuildContext context) =>
    (MediaQuery.textScalerOf(context).scale(13) / 13).clamp(1.0, 1.3);

bool _showCatalogColumns(BuildContext context, double width) =>
    width >= _catalogColumnBreakpoint * _columnScale(context) &&
    MediaQuery.textScalerOf(context).scale(13) <= 17;

bool _showStatus(BuildContext context, double width) =>
    width >= 664 * _columnScale(context);

bool _showLastSeen(BuildContext context, double width) =>
    width >= 800 * _columnScale(context) && _showCatalogColumns(context, width);

/// Shared desktop catalog columns: the address lives in the identity subline.
class _DesktopCatalogColumns extends StatelessWidget {
  const _DesktopCatalogColumns({
    required this.identity,
    required this.status,
    required this.path,
    required this.latency,
    required this.actions,
    this.lastSeen,
  });

  final Widget identity;
  final Widget status;
  final Widget path;
  final Widget latency;
  final Widget actions;
  final Widget? lastSeen;

  @override
  Widget build(BuildContext context) {
    final scale = _columnScale(context);
    return LayoutBuilder(
      builder: (context, constraints) {
        final hasLastSeen = lastSeen != null;
        final columns = hasLastSeen ? 6 : 5;
        final gaps = (columns - 1) * _directoryGap * scale;
        final actionWidth = _directoryActionWidth * scale;
        final flexTotal = hasLastSeen ? 5.94 : 5.33;
        final available = (constraints.maxWidth - gaps - actionWidth).clamp(
          0.0,
          double.infinity,
        );
        final unit = available / flexTotal;
        return Row(
          spacing: _directoryGap * scale,
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            SizedBox(width: unit * 2.0, child: identity),
            SizedBox(width: unit * (hasLastSeen ? 1.0 : 1.35), child: status),
            SizedBox(width: unit * 1.18, child: path),
            SizedBox(width: unit * 0.8, child: latency),
            if (hasLastSeen) SizedBox(width: unit * 0.96, child: lastSeen),
            SizedBox(
              width: actionWidth,
              child: Align(
                alignment: AlignmentDirectional.centerEnd,
                child: actions,
              ),
            ),
          ],
        );
      },
    );
  }
}

/// Column labels for a group of [DesktopDeviceRow]s. Narrow windows keep the
/// same metrics in each row's second line.
class DesktopDeviceListHeader extends StatelessWidget {
  const DesktopDeviceListHeader({
    super.key,
    this.identityLabel,
    this.catalog = false,
    this.showCopy = false,
    this.flat = false,
  });

  final String? identityLabel;
  final bool catalog;
  final bool showCopy;

  /// Keeps the local catalog surface unframed (no card strip, fill or rule).
  final bool flat;

  @override
  Widget build(BuildContext context) {
    final strings = AppStringsScope.of(context);
    final colors = P2WlanColors.of(context);
    if (catalog) {
      return LayoutBuilder(
        builder: (context, constraints) {
          if (!_showCatalogColumns(context, constraints.maxWidth)) {
            return const SizedBox.shrink();
          }
          final identityLabelText = Text(
            identityLabel ?? strings.deviceName,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          );
          if (flat) {
            final showLastSeen = _showLastSeen(context, constraints.maxWidth);
            return Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: _directoryHorizontal,
              ),
              child: SizedBox(
                height: _directoryHeaderHeight,
                child: DefaultTextStyle(
                  style: Theme.of(context).textTheme.bodySmall!.copyWith(
                    fontSize: 12,
                    height: 1.2,
                    color: colors.textMuted,
                    fontWeight: FontWeight.w400,
                  ),
                  child: _DesktopCatalogColumns(
                    identity: Padding(
                      padding: const EdgeInsetsDirectional.only(start: 44),
                      child: identityLabelText,
                    ),
                    status: Text(strings.trayStatus),
                    path: Text(strings.connectionMethod),
                    latency: const Text('RTT'),
                    lastSeen: showLastSeen ? Text(strings.lastSeen) : null,
                    actions: const SizedBox.shrink(),
                  ),
                ),
              ),
            );
          }
          return Container(
            constraints: const BoxConstraints(minHeight: 34),
            decoration: BoxDecoration(
              color: colors.surfaceMuted.withValues(alpha: 0.56),
              borderRadius: const BorderRadius.vertical(
                top: Radius.circular(AppTokens.radiusLg - 1),
              ),
              border: Border(bottom: BorderSide(color: colors.divider)),
            ),
            padding: const EdgeInsets.symmetric(
              horizontal: _catalogPadding,
              vertical: AppTokens.space8,
            ),
            child: DefaultTextStyle(
              style: Theme.of(context).textTheme.labelSmall!.copyWith(
                color: colors.textSecondary,
                fontWeight: FontWeight.w500,
              ),
              child: _CatalogColumns(
                identity: identityLabelText,
                address: Text(strings.virtualIp),
                status: _showStatus(context, constraints.maxWidth)
                    ? Text(strings.trayStatus)
                    : null,
                lastSeen: _showLastSeen(context, constraints.maxWidth)
                    ? Text(strings.lastSeen)
                    : null,
                path: Text(strings.connectionMethod),
                latency: const Text('RTT'),
                wide: true,
              ),
            ),
          );
        },
      );
    }
    return LayoutBuilder(
      builder: (context, constraints) {
        if (!_showPreviewColumns(
          context,
          constraints.maxWidth,
          showCopy: showCopy,
        )) {
          return const SizedBox.shrink();
        }
        return DefaultTextStyle(
          style: Theme.of(context).textTheme.labelSmall!
              .copyWith(color: colors.textMuted, fontWeight: FontWeight.w500),
          child: Container(
            decoration: BoxDecoration(
              border: Border(bottom: BorderSide(color: colors.divider)),
            ),
            padding: const EdgeInsets.symmetric(
              horizontal: AppTokens.space8,
              vertical: AppTokens.space6,
            ),
            child: Row(
              children: [
                Expanded(child: Text(identityLabel ?? strings.deviceName)),
                _PreviewMetrics(
                  address: Text(strings.virtualIp),
                  path: Text(strings.path),
                  latency: const Text('RTT'),
                ),
                if (showCopy) const SizedBox(width: _previewCopyWidth),
                SizedBox(
                  width: showCopy
                      ? _previewQuickMenuWidth
                      : _previewActionWidth,
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

/// A read-only view of one scoped peer. Device commands stay with the caller
/// that owns that scope; copying only uses the address shown in this row.
class DesktopDeviceRow extends StatefulWidget {
  const DesktopDeviceRow({
    super.key,
    required this.item,
    this.onOpen,
    this.onDiagnostics,
    this.onSpeedTest,
    this.onRename,
    this.onWake,
    this.scopeLabel,
    this.selected = false,
    this.rowKey,
    this.showCopy = false,
    this.catalog = false,
    this.flat = false,
    this.firstInCatalog = false,
    this.lastInCatalog = false,
    this.useSharedPathIndicator = false,
    this.compactDirectory = false,
  });

  final NetworkPeerSnapshot item;
  final VoidCallback? onOpen;
  final VoidCallback? onDiagnostics;
  final VoidCallback? onSpeedTest;
  final VoidCallback? onRename;
  final VoidCallback? onWake;
  final String? scopeLabel;
  final bool selected;
  final Key? rowKey;
  final bool showCopy;
  final bool catalog;

  /// Local catalog rows use spacing and a pale selection surface instead of
  /// dividers or a rounded enclosing card.
  final bool flat;

  final bool firstInCatalog;
  final bool lastInCatalog;

  /// Dashboard previews opt into the shared path presentation; the Devices
  /// page is wired by its owner after C's shared component merges.
  final bool useSharedPathIndicator;

  /// Split inspector mode compacts each catalog row to a two-line, 64px row
  /// with route/latency on the right, matching the wide reference at 05.
  final bool compactDirectory;

  @override
  State<DesktopDeviceRow> createState() => _DesktopDeviceRowState();
}

class _DesktopDeviceRowState extends State<DesktopDeviceRow> {
  final _menu = MenuController();
  final _focusNode = FocusNode(debugLabel: 'Device row');
  var _menuOpen = false;
  var _surfaceHovered = false;
  var _pointerFocus = false;
  var _pointerTap = false;
  late final _hover = SidebarHoverIntent()..addListener(_onHoverChange);

  void _onHoverChange() => setState(() {});
  var _rowFocused = false;
  var _rowHasFocus = false;
  Timer? _copyFeedback;
  String? _copiedAddress;

  @override
  void initState() {
    super.initState();
    _focusNode.addListener(_handleRowFocusChange);
    _rowFocused = _focusNode.hasPrimaryFocus;
    _rowHasFocus = _focusNode.hasFocus;
  }

  void _handleRowFocusChange() {
    final focused = _focusNode.hasPrimaryFocus;
    final hasFocus = _focusNode.hasFocus;
    if (focused == _rowFocused && hasFocus == _rowHasFocus) return;
    setState(() {
      _rowFocused = focused;
      _rowHasFocus = hasFocus;
      // A dialog suspends the entire scope. Restoring the clicked row
      // must not turn a pointer interaction into a keyboard focus ring.
      if (!focused && (_focusNode.enclosingScope?.hasFocus ?? true)) {
        _pointerFocus = false;
      }
    });
  }

  @override
  void didUpdateWidget(covariant DesktopDeviceRow oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.item.identity != oldWidget.item.identity ||
        widget.item.peer.virtualIp != oldWidget.item.peer.virtualIp ||
        widget.showCopy != oldWidget.showCopy) {
      _copyFeedback?.cancel();
      _copiedAddress = null;
    }
  }

  @override
  void dispose() {
    _copyFeedback?.cancel();
    _hover.dispose();
    _focusNode.removeListener(_handleRowFocusChange);
    _focusNode.dispose();
    super.dispose();
  }

  Future<void> _copyAddress() async {
    final address = widget.item.peer.virtualIp.trim();
    if (address.isEmpty) return;
    final identity = widget.item.identity;
    bool isCurrent() =>
        widget.item.identity == identity &&
        widget.item.peer.virtualIp.trim() == address;
    final scope = AppNoticeScope.ownerOf(context);
    try {
      await Clipboard.setData(ClipboardData(text: address));
      if (!mounted ||
          !isCurrent() ||
          (scope != null && AppNoticeScope.ownerOf(context) != scope)) {
        return;
      }
      if (!widget.showCopy || widget.catalog) {
        showAppNotice(
          context,
          scope: scope,
          content: Text(AppStringsScope.of(context).copied),
        );
        return;
      }
      _copyFeedback?.cancel();
      setState(() => _copiedAddress = address);
      _copyFeedback = Timer(_copyFeedbackDuration, () {
        if (mounted) setState(() => _copiedAddress = null);
      });
    } on PlatformException {
      if (!mounted ||
          !isCurrent() ||
          (scope != null && AppNoticeScope.ownerOf(context) != scope)) {
        return;
      }
      _copyFeedback?.cancel();
      if (_copiedAddress != null) setState(() => _copiedAddress = null);
      showAppNotice(
        context,
        scope: scope,
        content: Text(AppStringsScope.of(context).copyIpFailed),
      );
    }
  }

  Widget _previewCopyButton(BuildContext context, P2WlanColors colors) {
    final strings = AppStringsScope.of(context);
    final item = widget.item;
    final address = item.peer.virtualIp.trim();
    final copied = address.isNotEmpty && _copiedAddress == address;
    return SizedBox.square(
      dimension: _previewCopyWidth,
      child: address.isEmpty
          ? null
          : Semantics(
              liveRegion: true,
              child: IconButton(
                key: Key('device-copy-${item.identity}'),
                tooltip: copied ? strings.copied : strings.copyVirtualIp,
                onPressed: _copyAddress,
                icon: AnimatedSwitcher(
                  duration: AppMotion.feedbackDurationOf(context),
                  switchInCurve: AppMotion.revealCurve,
                  switchOutCurve: AppMotion.collapseCurve,
                  layoutBuilder: AppMotion.iconLayout,
                  transitionBuilder: AppMotion.iconTransition,
                  child: Icon(
                    copied ? Icons.check_rounded : Icons.copy_outlined,
                    key: ValueKey(copied),
                    color: copied ? colors.direct : colors.textSecondary,
                    size: 16,
                  ),
                ),
              ),
            ),
    );
  }

  void _openMenu([Offset? position]) {
    _focusNode.requestFocus();
    _menu.open(position: position);
  }

  @override
  Widget build(BuildContext context) {
    final item = widget.item;
    final peer = item.peer;
    final strings = AppStringsScope.of(context);
    final colors = P2WlanColors.of(context);
    final hasAddress = peer.virtualIp.trim().isNotEmpty;
    final hasMenu =
        hasAddress ||
        widget.onOpen != null ||
        widget.onDiagnostics != null ||
        widget.onSpeedTest != null ||
        widget.onRename != null ||
        widget.onWake != null;
    final menuLabel = strings.deviceActions;
    final selected = widget.selected || _menuOpen;
    final menuItemStyle = MenuItemButton.styleFrom(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      minimumSize: const Size(0, 34),
    );
    return MenuAnchor(
      controller: _menu,
      childFocusNode: _focusNode,
      onOpen: () => setState(() => _menuOpen = true),
      onClose: () {
        if (mounted) setState(() => _menuOpen = false);
      },
      style: MenuStyle(
        alignment: AlignmentDirectional.bottomEnd,
        backgroundColor: WidgetStatePropertyAll(colors.surfaceElevated),
        elevation: const WidgetStatePropertyAll(2),
        shape: WidgetStatePropertyAll(
          RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
        ),
        padding: const WidgetStatePropertyAll(
          EdgeInsets.symmetric(vertical: 4),
        ),
      ),
      menuChildren: [
        if (widget.onOpen != null)
          MenuItemButton(
            style: menuItemStyle,
            autofocus: true,
            leadingIcon: DesktopIcon(
              'chevron-right',
              size: 16,
              color: colors.textSecondary,
            ),
            onPressed: widget.onOpen,
            child: Text(strings.deviceDetails),
          ),
        if (widget.onWake != null)
          MenuItemButton(
            style: menuItemStyle,
            leadingIcon: DesktopIcon(
              'power',
              size: 16,
              color: colors.textSecondary,
            ),
            onPressed: widget.onWake,
            child: Text(WakeStrings.forLanguage(strings.appLanguage).title),
          ),
        if (hasAddress)
          MenuItemButton(
            style: menuItemStyle,
            autofocus: widget.onOpen == null,
            leadingIcon: DesktopIcon(
              'copy',
              size: 16,
              color: colors.textSecondary,
            ),
            onPressed: _copyAddress,
            child: Text(strings.copyVirtualIp),
          ),
        if (widget.onRename != null)
          MenuItemButton(
            style: menuItemStyle,
            leadingIcon: const DesktopIcon('pencil', size: 16),
            onPressed: widget.onRename,
            child: Text(strings.renameDevice),
          ),
        if (widget.onDiagnostics != null)
          MenuItemButton(
            style: menuItemStyle,
            autofocus: widget.onOpen == null && !hasAddress,
            leadingIcon: DesktopIcon(
              'nav-diagnostics',
              size: 16,
              color: colors.textSecondary,
            ),
            onPressed: widget.onDiagnostics,
            child: Text(strings.diagnostics),
          ),
        if (widget.onSpeedTest != null)
          MenuItemButton(
            style: menuItemStyle,
            autofocus:
                widget.onOpen == null &&
                !hasAddress &&
                widget.onDiagnostics == null,
            leadingIcon: DesktopIcon(
              'speed-test',
              size: 16,
              color: colors.textSecondary,
            ),
            onPressed: widget.onSpeedTest,
            child: Text(strings.speedTest),
          ),
      ],
      builder: (context, controller, _) {
        final radius = BorderRadius.circular(_rowRadius);
        Widget row = Material(
          type: MaterialType.transparency,
          child: Semantics(
            selected: selected,
            child: InkWell(
              key: widget.rowKey,
              focusNode: _focusNode,
              onTapDown: (_) => _pointerTap = true,
              onTapCancel: () => _pointerTap = false,
              mouseCursor: widget.onOpen == null
                  ? SystemMouseCursors.basic
                  : SystemMouseCursors.click,
              onTap: widget.onOpen == null
                  ? null
                  : () {
                      final pointerFocus = _pointerTap;
                      _pointerTap = false;
                      if (_pointerFocus != pointerFocus) {
                        setState(() => _pointerFocus = pointerFocus);
                      }
                      _focusNode.requestFocus();
                      widget.onOpen!();
                    },
              onSecondaryTapDown: hasMenu
                  ? (details) => _openMenu(details.localPosition)
                  : null,
              hoverColor: Colors.transparent,
              focusColor: Colors.transparent,
              highlightColor: Colors.transparent,
              splashFactory: NoSplash.splashFactory,
              borderRadius: radius,
              child: widget.catalog
                  ? _CatalogDeviceRow(
                      item: item,
                      scopeLabel: widget.scopeLabel,
                      borderRadius: radius,
                      flat: widget.flat,
                      first: widget.firstInCatalog,
                      last: widget.lastInCatalog,
                      highlighted: selected || _rowFocused,
                      hovered: _surfaceHovered,
                      focused: _rowFocused && !_pointerFocus,
                      showActions:
                          _hover.value ||
                          (_rowHasFocus && !_pointerFocus) ||
                          _menuOpen,
                      useSharedPathIndicator: widget.useSharedPathIndicator,
                      compactDirectory: widget.compactDirectory,
                      onCopy: hasAddress ? _copyAddress : null,
                      onRename: widget.onRename,
                      menu: hasMenu
                          ? IconButton(
                              key: Key('node-actions-${peer.nodeId}'),
                              tooltip: menuLabel,
                              onPressed: () => controller.isOpen
                                  ? controller.close()
                                  : _openMenu(),
                              visualDensity: VisualDensity.standard,
                              padding: EdgeInsets.zero,
                              constraints: BoxConstraints.tightFor(
                                width: widget.flat ? 30 : _catalogMenuSize,
                                height: widget.flat ? 30 : _catalogMenuSize,
                              ),
                              style: IconButton.styleFrom(
                                foregroundColor: colors.textSecondary,
                                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                              ),
                              icon: DesktopIcon(
                                'more',
                                size: widget.flat ? 18 : 16,
                              ),
                            )
                          : null,
                    )
                  : _buildPreview(
                      context,
                      colors,
                      controller,
                      selected,
                      _rowFocused && !_pointerFocus,
                      _surfaceHovered,
                      hasMenu,
                      menuLabel,
                    ),
            ),
          ),
        );
        row = MouseRegion(
          onEnter: (_) {
            if (!_surfaceHovered) setState(() => _surfaceHovered = true);
            if (widget.catalog) _hover.update(true);
          },
          onExit: (_) {
            if (_surfaceHovered) setState(() => _surfaceHovered = false);
            if (widget.catalog) _hover.update(false);
          },
          child: row,
        );
        return CallbackShortcuts(
          bindings: {
            if (widget.catalog && !_menuOpen) ...{
              const SingleActivator(LogicalKeyboardKey.arrowDown): () =>
                  _focusNode.focusInDirection(TraversalDirection.down),
              const SingleActivator(LogicalKeyboardKey.arrowUp): () =>
                  _focusNode.focusInDirection(TraversalDirection.up),
            },
            if (hasMenu) ...{
              const SingleActivator(LogicalKeyboardKey.contextMenu): _openMenu,
              const SingleActivator(LogicalKeyboardKey.f10, shift: true):
                  _openMenu,
            },
            if (hasAddress) ...{
              const SingleActivator(LogicalKeyboardKey.keyC, meta: true):
                  _copyAddress,
              const SingleActivator(LogicalKeyboardKey.keyC, control: true):
                  _copyAddress,
            },
          },
          child: row,
        );
      },
    );
  }

  Widget _buildPreview(
    BuildContext context,
    P2WlanColors colors,
    MenuController controller,
    bool selected,
    bool focused,
    bool hovered,
    bool hasMenu,
    String menuLabel,
  ) {
    final item = widget.item;
    final peer = item.peer;
    final theme = Theme.of(context);
    final metricStyle = _metricStyle(theme, colors);
    final highlight = selected && !_focusNode.hasPrimaryFocus;
    final active = highlight || focused || hovered;
    return AnimatedContainer(
      duration: _rowMotionDuration(context),
      curve: AppMotion.curve,
      decoration: BoxDecoration(
        color: highlight || focused
            ? colors.selectedSurface
            : hovered
            ? _rowHoverWash(context, colors)
            : _rowHoverWash(context, colors).withValues(alpha: 0),
        borderRadius: active ? BorderRadius.circular(_rowRadius) : null,
        border: Border.all(
          color: focused ? colors.focus : Colors.transparent,
          width: focused ? 1.5 : 0,
        ),
      ),
      // Keep a non-null foreground decoration (empty while focused) so the
      // interactive subtree and nested focus nodes stay mounted. The
      // unfocused divider lives here so the focus ring can tween a uniform
      // border + borderRadius without a non-uniform border assertion.
      foregroundDecoration: focused
          ? const BoxDecoration()
          : BoxDecoration(
              border: Border(bottom: BorderSide(color: colors.divider)),
            ),
      padding: const EdgeInsets.symmetric(
        horizontal: AppTokens.space8,
        vertical: AppTokens.space4,
      ),
      constraints: const BoxConstraints(minHeight: 48),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final columns = _showPreviewColumns(
            context,
            constraints.maxWidth + AppTokens.space16,
            showCopy: widget.showCopy,
          );
          final address = Text(
            dash(peer.virtualIp),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: metricStyle,
          );
          final reading = item.online ? formatLatency(peer.latencyMs) : '—';
          final latency = LiveReading(
            identity: reading,
            child: Text(
              reading,
              maxLines: columns ? 1 : null,
              overflow: columns ? TextOverflow.ellipsis : TextOverflow.clip,
              style: metricStyle,
            ),
          );
          final path = _CatalogDevicePath(
            item: item,
            wrap: !columns,
            useSharedIndicator: widget.useSharedPathIndicator,
          );
          final menuWidth = widget.showCopy
              ? _previewQuickMenuWidth
              : _previewActionWidth;
          return Row(
            children: [
              _CatalogDeviceIcon(item: item),
              const SizedBox(width: AppTokens.space10),
              Expanded(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      dash(peer.displayName),
                      overflow: TextOverflow.ellipsis,
                      maxLines: columns ? 1 : 2,
                      style: theme.textTheme.titleSmall?.copyWith(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    if (widget.scopeLabel case final scope?)
                      Text(
                        scope,
                        overflow: TextOverflow.ellipsis,
                        maxLines: 1,
                        style: theme.textTheme.bodySmall?.copyWith(
                          fontSize: 11,
                          color: colors.textMuted,
                        ),
                      ),
                    if (!columns)
                      Wrap(
                        spacing: AppTokens.space8,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [address, path, latency],
                      ),
                  ],
                ),
              ),
              if (columns)
                _PreviewMetrics(address: address, path: path, latency: latency),
              if (widget.showCopy) _previewCopyButton(context, colors),
              SizedBox(
                width: menuWidth,
                child: hasMenu
                    ? IconButton(
                        tooltip: menuLabel,
                        onPressed: () {
                          if (controller.isOpen) {
                            controller.close();
                          } else {
                            _openMenu();
                          }
                        },
                        padding: EdgeInsets.zero,
                        constraints: BoxConstraints.tightFor(
                          width: menuWidth,
                          height: menuWidth,
                        ),
                        icon: DesktopIcon(
                          'more',
                          size: 16,
                          color: colors.textMuted,
                        ),
                      )
                    : null,
              ),
            ],
          );
        },
      ),
    );
  }
}

class _CatalogColumns extends StatelessWidget {
  const _CatalogColumns({
    required this.identity,
    required this.address,
    required this.status,
    required this.lastSeen,
    required this.path,
    required this.latency,
    required this.wide,
    this.tail,
  });

  final Widget identity;
  final Widget address;
  final Widget? status;
  final Widget? lastSeen;
  final Widget path;
  final Widget latency;
  final bool wide;
  final Widget? tail;

  @override
  Widget build(BuildContext context) {
    if (!wide) {
      return Row(
        children: [
          Expanded(child: identity),
          SizedBox(width: _catalogMenuSize, child: tail),
        ],
      );
    }
    final scale = _columnScale(context);
    return Row(
      spacing: AppTokens.space8,
      children: [
        Expanded(child: identity),
        SizedBox(width: 118 * scale + _catalogActionSize, child: address),
        if (status != null)
          SizedBox(
            width: (lastSeen == null ? 138 : 100) * scale,
            child: status,
          ),
        SizedBox(width: 90 * scale, child: path),
        SizedBox(width: 75 * scale, child: latency),
        if (lastSeen != null) SizedBox(width: 118 * scale, child: lastSeen),
        SizedBox(width: _catalogMenuSize, child: tail),
      ],
    );
  }
}

class _CatalogDeviceRow extends StatelessWidget {
  const _CatalogDeviceRow({
    required this.item,
    required this.scopeLabel,
    required this.borderRadius,
    required this.flat,
    required this.first,
    required this.last,
    required this.highlighted,
    required this.hovered,
    required this.showActions,
    required this.onCopy,
    required this.onRename,
    required this.menu,
    this.focused = false,
    this.useSharedPathIndicator = false,
    this.compactDirectory = false,
  });

  final NetworkPeerSnapshot item;
  final String? scopeLabel;
  final BorderRadius borderRadius;
  final bool flat;
  final bool first;
  final bool last;
  final bool highlighted;
  final bool hovered;
  final bool focused;
  final bool showActions;
  final bool useSharedPathIndicator;
  final bool compactDirectory;
  final VoidCallback? onCopy;
  final VoidCallback? onRename;
  final Widget? menu;

  @override
  Widget build(BuildContext context) {
    if (flat) return _buildFlatRow(context);
    final strings = AppStringsScope.of(context);
    final colors = P2WlanColors.of(context);
    final theme = Theme.of(context);
    final peer = item.peer;
    final largeText = MediaQuery.textScalerOf(context).scale(13) > 17;
    final caption = [
      if (peer.platform.trim().isNotEmpty) peer.platform.trim(),
      ?scopeLabel,
    ].join(' · ');
    final name = Text(
      dash(peer.displayName),
      maxLines: largeText ? null : 2,
      overflow: largeText ? TextOverflow.clip : TextOverflow.ellipsis,
      style: AppTypography.rowTitle(context),
    );
    final address = Tooltip(
      message: dash(peer.virtualIp),
      excludeFromSemantics: true,
      child: Text(
        dash(peer.virtualIp),
        maxLines: largeText ? null : 2,
        overflow: largeText ? TextOverflow.clip : TextOverflow.ellipsis,
        style: _metricStyle(theme, colors),
      ),
    );
    final latencyReading = item.online ? formatLatency(peer.latencyMs) : '—';
    final latencyValue = _DeviceValue(value: latencyReading);
    final latency = item.online && peer.latencyMs != null
        ? LiveReading(identity: latencyReading, child: latencyValue)
        : latencyValue;
    return LayoutBuilder(
      builder: (context, constraints) {
        final wide = _showCatalogColumns(context, constraints.maxWidth);
        // The active path is key status: wrap it instead of truncating the
        // label when a narrow column or large translation needs two lines.
        final path = _CatalogDevicePath(
          item: item,
          wrap: true,
          useSharedIndicator: useSharedPathIndicator,
        );
        final ownStatus = wide && _showStatus(context, constraints.maxWidth);
        final ownLastSeen = _showLastSeen(context, constraints.maxWidth);
        final status = _CatalogDeviceStatus(
          item: item,
          inlineTime: !ownLastSeen,
        );
        final directoryStatus = _CatalogDeviceStatus(
          item: item,
          inlineTime: !ownLastSeen,
        );
        final directoryIdentity = Row(
          spacing: AppTokens.space10,
          children: [
            _CatalogDeviceIcon(item: item, flat: true),
            Expanded(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (wide && constraints.maxWidth >= 700 && onRename != null)
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      spacing: AppTokens.space4,
                      children: [
                        Flexible(child: name),
                        _QuickDeviceAction(
                          key: Key('node-quick-rename-${peer.nodeId}'),
                          tooltip: strings.renameDevice,
                          icon: 'pencil',
                          flat: true,
                          onPressed: showActions ? onRename : null,
                        ),
                      ],
                    )
                  else
                    name,
                  const SizedBox(height: 1),
                  Wrap(
                    spacing: AppTokens.space8,
                    runSpacing: AppTokens.space2,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        spacing: AppTokens.space4,
                        children: [
                          address,
                          _QuickDeviceAction(
                            key: Key('node-quick-copy-${peer.nodeId}'),
                            tooltip: strings.copyVirtualIp,
                            icon: 'copy',
                            flat: true,
                            onPressed: showActions ? onCopy : null,
                          ),
                        ],
                      ),
                      if (caption.isNotEmpty)
                        Text(
                          caption,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: AppTypography.caption(context),
                        ),
                    ],
                  ),
                ],
              ),
            ),
          ],
        );
        return AnimatedContainer(
          duration: _rowMotionDuration(context),
          curve: AppMotion.curve,
          constraints: const BoxConstraints(minHeight: 46),
          decoration: BoxDecoration(
            color: highlighted
                ? colors.selectedSurface
                : hovered || focused
                ? _rowHoverWash(context, colors)
                : _rowHoverWash(context, colors).withValues(alpha: 0),
            border: focused
                ? Border.all(color: colors.focus, width: 1.5)
                : (flat || last
                      ? null
                      : Border(bottom: BorderSide(color: colors.divider))),
            borderRadius: BorderRadius.circular(_rowRadius),
          ),
          padding: EdgeInsets.symmetric(
            horizontal: flat ? 0 : _catalogPadding,
            vertical: flat ? AppTokens.space2 : AppTokens.space4,
          ),
          child: flat
              ? (wide
                    ? _DesktopCatalogColumns(
                        identity: directoryIdentity,
                        status: directoryStatus,
                        path: path,
                        latency: latency,
                        lastSeen: ownLastSeen ? _LastSeen(item: item) : null,
                        actions: menu ?? const SizedBox.shrink(),
                      )
                    : Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Expanded(
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                directoryIdentity,
                                const SizedBox(height: AppTokens.space2),
                                Padding(
                                  padding: const EdgeInsetsDirectional.only(
                                    start: 34,
                                  ),
                                  child: Wrap(
                                    spacing: AppTokens.space12,
                                    runSpacing: AppTokens.space4,
                                    crossAxisAlignment:
                                        WrapCrossAlignment.center,
                                    children: [
                                      directoryStatus,
                                      if (item.online) ...[path, latency],
                                    ],
                                  ),
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(width: AppTokens.space8),
                          SizedBox(
                            width: 40,
                            child: Align(
                              alignment: AlignmentDirectional.centerEnd,
                              child: menu ?? const SizedBox.shrink(),
                            ),
                          ),
                        ],
                      ))
              : _CatalogColumns(
                  wide: wide,
                  identity: Row(
                    spacing: AppTokens.space10,
                    children: [
                      _CatalogDeviceIcon(item: item, flat: flat),
                      Expanded(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            if (wide &&
                                constraints.maxWidth >= 700 &&
                                onRename != null)
                              Row(
                                mainAxisSize: MainAxisSize.min,
                                spacing: AppTokens.space4,
                                children: [
                                  Flexible(child: name),
                                  _QuickDeviceAction(
                                    key: Key(
                                      'node-quick-rename-${peer.nodeId}',
                                    ),
                                    tooltip: strings.renameDevice,
                                    icon: 'pencil',
                                    flat: flat,
                                    onPressed: showActions ? onRename : null,
                                  ),
                                ],
                              )
                            else
                              name,
                            if (caption.isNotEmpty &&
                                (wide || scopeLabel != null))
                              Text(
                                caption,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: AppTypography.caption(context),
                              ),
                            if (wide && !ownStatus) status,
                            if (!wide)
                              Wrap(
                                spacing: AppTokens.space12,
                                runSpacing: AppTokens.space4,
                                crossAxisAlignment: WrapCrossAlignment.center,
                                children: [
                                  address,
                                  status,
                                  if (item.online) ...[path, latency],
                                ],
                              ),
                          ],
                        ),
                      ),
                    ],
                  ),
                  address: Row(
                    children: [
                      Expanded(child: address),
                      _QuickDeviceAction(
                        key: Key('node-quick-copy-${peer.nodeId}'),
                        tooltip: strings.copyVirtualIp,
                        icon: 'copy',
                        flat: flat,
                        onPressed: showActions ? onCopy : null,
                      ),
                    ],
                  ),
                  status: ownStatus ? status : null,
                  lastSeen: ownLastSeen ? _LastSeen(item: item) : null,
                  path: path,
                  latency: latency,
                  tail: menu,
                ),
        );
      },
    );
  }
}

class _DirectoryStatusLabel extends StatelessWidget {
  const _DirectoryStatusLabel({required this.item, required this.inlineTime});

  final NetworkPeerSnapshot item;
  final bool inlineTime;

  @override
  Widget build(BuildContext context) {
    final strings = AppStringsScope.of(context);
    final theme = Theme.of(context);
    final colors = P2WlanColors.of(context);
    final (label, color, dotColor) = !item.current
        ? (strings.stale, colors.warningText, colors.warningDot)
        : item.online
        ? (strings.online, theme.colorScheme.primary, colors.successDot)
        : (strings.offline, colors.textMuted, colors.neutralDot);
    final badge = Row(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        Container(
          width: 7,
          height: 7,
          decoration: BoxDecoration(color: dotColor, shape: BoxShape.circle),
        ),
        const SizedBox(width: 7),
        Text(
          label,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            color: color,
            fontSize: 13,
            fontWeight: FontWeight.w500,
            letterSpacing: 0,
            fontFeatures: AppTokens.tabularFontFeatures,
          ),
        ),
      ],
    );
    if (!item.current || item.online) return badge;
    final error = item.peer.lastError?.trim();
    return Row(
      mainAxisSize: MainAxisSize.min,
      spacing: AppTokens.space6,
      children: [
        badge,
        if (inlineTime) Flexible(child: _LastSeen(item: item, directory: true)),
        if (error != null && error.isNotEmpty)
          Tooltip(
            message: error,
            child: Icon(
              Icons.warning_amber_rounded,
              size: 14,
              color: colors.warningText,
            ),
          ),
      ],
    );
  }
}

extension on _CatalogDeviceRow {
  Widget _buildFlatRow(BuildContext context) {
    final strings = AppStringsScope.of(context);
    final colors = P2WlanColors.of(context);
    final peer = item.peer;
    final largeText = MediaQuery.textScalerOf(context).scale(13) > 17;
    final caption = scopeLabel ?? '';
    final name = Text(
      dash(peer.displayName),
      maxLines: largeText ? null : 2,
      overflow: largeText ? TextOverflow.clip : TextOverflow.ellipsis,
      style: TextStyle(
        fontSize: 14,
        fontWeight: FontWeight.w600,
        height: 1.28,
        color: colors.textPrimary,
      ),
    );
    final address = Tooltip(
      message: dash(peer.virtualIp),
      excludeFromSemantics: true,
      child: Text(
        dash(peer.virtualIp),
        maxLines: largeText ? null : 2,
        overflow: largeText ? TextOverflow.clip : TextOverflow.ellipsis,
        style: TextStyle(
          fontSize: 13,
          height: 1.3,
          color: colors.textMuted,
          fontFeatures: AppTokens.tabularFontFeatures,
        ),
      ),
    );
    final latencyReading = item.online ? formatLatency(peer.latencyMs) : '—';
    final latencyValue = _DeviceValue(value: latencyReading, flat: true);
    final latency = item.online && peer.latencyMs != null
        ? LiveReading(identity: latencyReading, child: latencyValue)
        : latencyValue;
    final path = _CatalogDevicePath(
      item: item,
      wrap: true,
      directory: true,
      useSharedIndicator: useSharedPathIndicator,
    );
    final identity = Row(
      spacing: AppTokens.space10,
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        _CatalogDeviceIcon(item: item, flat: true),
        Expanded(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (!largeText && onRename != null)
                Row(
                  mainAxisSize: MainAxisSize.min,
                  spacing: AppTokens.space4,
                  children: [
                    Flexible(child: name),
                    _QuickDeviceAction(
                      key: Key('node-quick-rename-${peer.nodeId}'),
                      tooltip: strings.renameDevice,
                      icon: 'pencil',
                      flat: true,
                      onPressed: showActions ? onRename : null,
                    ),
                  ],
                )
              else
                name,
              const SizedBox(height: 2),
              Wrap(
                spacing: AppTokens.space8,
                runSpacing: AppTokens.space2,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    spacing: AppTokens.space4,
                    children: [
                      Flexible(child: address),
                      _QuickDeviceAction(
                        key: Key('node-quick-copy-${peer.nodeId}'),
                        tooltip: strings.copyVirtualIp,
                        icon: 'copy',
                        flat: true,
                        onPressed: showActions ? onCopy : null,
                      ),
                    ],
                  ),
                  if (caption.isNotEmpty)
                    Text(
                      caption,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 12, color: colors.textMuted),
                    ),
                ],
              ),
            ],
          ),
        ),
      ],
    );
    if (compactDirectory && !largeText) {
      final rightPath = _CatalogDevicePath(
        item: item,
        wrap: false,
        directory: true,
        useSharedIndicator: useSharedPathIndicator,
      );
      final compactIdentity = Row(
        spacing: AppTokens.space10,
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          _CatalogDeviceIcon(item: item, flat: true),
          Expanded(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  mainAxisSize: MainAxisSize.min,
                  spacing: AppTokens.space4,
                  children: [
                    Flexible(child: name),
                    _QuickDeviceAction(
                      key: Key('node-quick-rename-${peer.nodeId}'),
                      tooltip: strings.renameDevice,
                      icon: 'pencil',
                      flat: true,
                      onPressed: showActions ? onRename : null,
                    ),
                  ],
                ),
                const SizedBox(height: 2),
                Row(
                  mainAxisSize: MainAxisSize.min,
                  spacing: AppTokens.space4,
                  children: [
                    Flexible(child: address),
                    _QuickDeviceAction(
                      key: Key('node-quick-copy-${peer.nodeId}'),
                      tooltip: strings.copyVirtualIp,
                      icon: 'copy',
                      flat: true,
                      onPressed: showActions ? onCopy : null,
                    ),
                  ],
                ),
              ],
            ),
          ),
        ],
      );
      final statusLabel = !item.current
          ? strings.stale
          : item.online
          ? strings.online
          : strings.offline;
      final right = item.online
          ? Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                rightPath,
                const SizedBox(width: AppTokens.space12),
                latency,
              ],
            )
          : Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  '—',
                  style: TextStyle(
                    fontSize: 13,
                    color: colors.textMuted,
                    fontFeatures: AppTokens.tabularFontFeatures,
                  ),
                ),
                const SizedBox(width: AppTokens.space8),
                _DirectoryStatusLabel(item: item, inlineTime: false),
              ],
            );
      final dark = Theme.of(context).brightness == Brightness.dark;
      final highlight = Color.alphaBlend(
        colors.focus.withValues(alpha: dark ? 0.14 : 0.08),
        colors.surface,
      );
      final hover = _rowHoverWash(context, colors);
      return AnimatedContainer(
        duration: _rowMotionDuration(context),
        curve: AppMotion.curve,
        constraints: const BoxConstraints(minHeight: 64),
        padding: const EdgeInsets.symmetric(horizontal: _directoryHorizontal),
        decoration: BoxDecoration(
          color: highlighted
              ? highlight
              : hovered || focused
              ? hover
              : hover.withValues(alpha: 0),
          borderRadius: BorderRadius.circular(_rowRadius),
          border: Border.all(
            color: focused ? colors.focus : Colors.transparent,
            width: 1.5,
          ),
        ),
        child: Row(
          children: [
            Expanded(child: compactIdentity),
            const SizedBox(width: AppTokens.space8),
            Semantics(
              label: statusLabel,
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 190),
                child: right,
              ),
            ),
            const SizedBox(width: AppTokens.space4),
            SizedBox(
              width: _directoryActionWidth,
              child: Align(
                alignment: AlignmentDirectional.centerEnd,
                child: menu ?? const SizedBox.shrink(),
              ),
            ),
          ],
        ),
      );
    }
    return LayoutBuilder(
      builder: (context, constraints) {
        final wide = _showCatalogColumns(context, constraints.maxWidth);
        final ownLastSeen = _showLastSeen(context, constraints.maxWidth);
        final status = _DirectoryStatusLabel(
          item: item,
          inlineTime: !ownLastSeen,
        );
        final dark = Theme.of(context).brightness == Brightness.dark;
        final highlight = Color.alphaBlend(
          colors.focus.withValues(alpha: dark ? 0.14 : 0.08),
          colors.surface,
        );
        final hover = _rowHoverWash(context, colors);
        final Widget content;
        if (wide) {
          content = _DesktopCatalogColumns(
            identity: identity,
            status: status,
            path: path,
            latency: latency,
            lastSeen: ownLastSeen
                ? _LastSeen(item: item, directory: true)
                : null,
            actions: menu ?? const SizedBox.shrink(),
          );
        } else {
          content = Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    identity,
                    const SizedBox(height: AppTokens.space2),
                    Padding(
                      padding: const EdgeInsetsDirectional.only(start: 44),
                      child: Wrap(
                        spacing: AppTokens.space12,
                        runSpacing: AppTokens.space4,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          status,
                          if (item.online) ...[path, latency],
                        ],
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: AppTokens.space8),
              SizedBox(
                width: _directoryActionWidth,
                child: Align(
                  alignment: AlignmentDirectional.centerEnd,
                  child: menu ?? const SizedBox.shrink(),
                ),
              ),
            ],
          );
        }
        return AnimatedContainer(
          duration: _rowMotionDuration(context),
          curve: AppMotion.curve,
          constraints: BoxConstraints(
            minHeight: wide ? _directoryRowHeight : 54.0,
          ),
          padding: EdgeInsets.symmetric(
            horizontal: _directoryHorizontal,
            vertical: wide ? 0 : AppTokens.space6,
          ),
          decoration: BoxDecoration(
            color: highlighted
                ? highlight
                : hovered || focused
                ? hover
                : hover.withValues(alpha: 0),
            borderRadius: BorderRadius.circular(_rowRadius),
            border: Border.all(
              color: focused ? colors.focus : Colors.transparent,
              width: 1.5,
            ),
          ),
          child: content,
        );
      },
    );
  }
}

class _QuickDeviceAction extends StatelessWidget {
  const _QuickDeviceAction({
    super.key,
    required this.tooltip,
    required this.icon,
    this.flat = false,
    required this.onPressed,
  });

  final String tooltip;
  final String icon;
  final bool flat;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final colors = P2WlanColors.of(context);
    return SizedBox.square(
      dimension: _catalogActionSize,
      child: onPressed == null
          ? null
          : IconButton(
              tooltip: tooltip,
              onPressed: onPressed,
              padding: EdgeInsets.zero,
              constraints: const BoxConstraints.tightFor(
                width: _catalogActionSize,
                height: _catalogActionSize,
              ),
              visualDensity: VisualDensity.standard,
              style: IconButton.styleFrom(
                backgroundColor: flat
                    ? Colors.transparent
                    : colors.surfaceElevated,
                foregroundColor: flat
                    ? colors.textSecondary
                    : Theme.of(context).colorScheme.primary,
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(6),
                  side: flat
                      ? BorderSide.none
                      : BorderSide(color: colors.border),
                ),
              ),
              icon: DesktopIcon(icon, size: 13),
            ),
    );
  }
}

class _CatalogDeviceIcon extends StatelessWidget {
  const _CatalogDeviceIcon({required this.item, this.flat = false});

  final NetworkPeerSnapshot item;
  final bool flat;

  @override
  Widget build(BuildContext context) {
    final colors = P2WlanColors.of(context);
    final peer = item.peer;
    final normalized = '${peer.displayName} ${peer.platform}'.toLowerCase();
    final icon = !flat
        ? (peerDeviceKind(peer) == PeerDeviceKind.phone
              ? 'smartphone'
              : 'laptop')
        : peerDeviceKind(peer) == PeerDeviceKind.phone
        ? 'smartphone'
        : RegExp(r'\b(mini|imac|monitor|macbook)\b|迷你|显示器').hasMatch(normalized)
        ? 'monitor'
        : RegExp(r'\b(nas|server|studio|workstation|desktop)\b|服务器|工作站')
              .hasMatch(normalized)
        ? 'server'
        : 'laptop';
    return SizedBox(
      width: flat ? 34 : 24,
      height: flat ? 34 : 26,
      child: Center(
        child: DesktopIcon(
          icon,
          key: Key('node-device-icon-${item.peer.nodeId}'),
          size: flat ? 22 : 18,
          color: item.online ? colors.textSecondary : colors.textMuted,
        ),
      ),
    );
  }
}

class _CatalogDeviceStatus extends StatelessWidget {
  const _CatalogDeviceStatus({required this.item, required this.inlineTime});
  final bool inlineTime;

  final NetworkPeerSnapshot item;

  @override
  Widget build(BuildContext context) {
    final strings = AppStringsScope.of(context);
    final (label, tone) = !item.current
        ? (strings.stale, StatusTone.warn)
        : item.online
        ? (strings.online, StatusTone.good)
        : (strings.offline, StatusTone.neutral);
    final badge = StatusBadge(label: label, tone: tone, compact: true);
    if (!item.current || item.online) return badge;
    final error = item.peer.lastError?.trim();
    final colors = P2WlanColors.of(context);
    // Keep the status and its timestamp together even if the row's other
    // metadata wraps. Ellipsis leaves the full timestamp in the tooltip.
    return Row(
      mainAxisSize: MainAxisSize.min,
      spacing: AppTokens.space4,
      children: [
        badge,
        if (inlineTime) Flexible(child: _LastSeen(item: item)),
        if (error != null && error.isNotEmpty)
          Tooltip(
            message: error,
            child: Icon(
              Icons.warning_amber_rounded,
              size: 13,
              color: colors.warningText,
            ),
          ),
      ],
    );
  }
}

class _LastSeen extends StatelessWidget {
  const _LastSeen({required this.item, this.directory = false});

  final NetworkPeerSnapshot item;
  final bool directory;

  @override
  Widget build(BuildContext context) {
    final strings = AppStringsScope.of(context);
    final seen = item.peer.lastSeenAt;
    final elapsed = seen == null ? null : DateTime.now().difference(seen);
    final relative = strings.relativeLastSeen(elapsed);
    final label = elapsed == null || elapsed.isNegative
        ? '${strings.lastSeen}: ${strings.unavailable}'
        : '${strings.lastSeen}: $relative';
    return Tooltip(
      message: label,
      excludeFromSemantics: true,
      child: Text(
        relative,
        key: Key('node-last-seen-${item.peer.nodeId}'),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        semanticsLabel: label,
        style: Theme.of(context).textTheme.labelSmall!.copyWith(
          fontSize: directory ? 13 : null,
          color: P2WlanColors.of(context).textMuted,
          fontFeatures: AppTokens.tabularFontFeatures,
        ),
      ),
    );
  }
}

class _CatalogDevicePath extends StatelessWidget {
  const _CatalogDevicePath({
    required this.item,
    this.wrap = false,
    this.directory = false,
    this.useSharedIndicator = false,
  });

  final NetworkPeerSnapshot item;
  final bool wrap;
  final bool directory;
  final bool useSharedIndicator;

  @override
  Widget build(BuildContext context) {
    if (!item.online) return const _DeviceValue(value: '—');
    final strings = AppStringsScope.of(context);
    final colors = P2WlanColors.of(context);
    final error = item.peer.lastError?.trim();
    final Widget path;
    if (useSharedIndicator) {
      path = PeerPathIndicator.fromPeer(
        peer: item.peer,
        current: item.current,
        compact: true,
        labelStyle: directory
            ? Theme.of(context).textTheme.bodySmall!
                  .copyWith(fontSize: 13, fontWeight: FontWeight.w600)
            : Theme.of(context).textTheme.labelSmall,
      );
    } else {
      final (label, text, icon) = item.peer.isDirectVerified
          ? (strings.p2pDirectLabel, colors.direct, 'path-direct')
          : item.peer.isRelayVerified
          ? (strings.relayChipLabel, colors.relay, 'path-relay')
          : (strings.probing, colors.probing, 'path-probing');
      path = Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          DesktopIcon(icon, size: 14, color: text),
          const SizedBox(width: 4),
          Flexible(
            child: Text(
              label,
              maxLines: wrap ? null : 1,
              overflow: wrap ? TextOverflow.clip : TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.labelSmall!
                  .copyWith(color: text, fontWeight: FontWeight.w600),
            ),
          ),
        ],
      );
    }
    return Align(
      alignment: AlignmentDirectional.centerStart,
      widthFactor: 1,
      heightFactor: 1,
      child: error == null || error.isEmpty
          ? path
          : Tooltip(message: error, child: path),
    );
  }
}

class _PreviewMetrics extends StatelessWidget {
  const _PreviewMetrics({
    required this.address,
    required this.path,
    required this.latency,
  });

  final Widget address;
  final Widget path;
  final Widget latency;

  @override
  Widget build(BuildContext context) => Row(
    children: [
      SizedBox(width: _previewAddressWidth, child: address),
      SizedBox(
        width: _previewPathWidth,
        child: Padding(
          padding: const EdgeInsetsDirectional.only(end: 8),
          child: FittedBox(
            fit: BoxFit.scaleDown,
            alignment: AlignmentDirectional.centerStart,
            child: path,
          ),
        ),
      ),
      SizedBox(width: _previewRttWidth, child: latency),
    ],
  );
}

TextStyle _metricStyle(ThemeData theme, P2WlanColors colors) =>
    theme.textTheme.bodySmall!.copyWith(
      color: colors.textSecondary,
      fontFeatures: AppTokens.tabularFontFeatures,
    );

class _DeviceValue extends StatelessWidget {
  const _DeviceValue({required this.value, this.flat = false});

  final String value;
  final bool flat;

  @override
  Widget build(BuildContext context) {
    if (value.isEmpty) return const SizedBox.shrink();
    final theme = Theme.of(context);
    final colors = P2WlanColors.of(context);
    final wrap = MediaQuery.textScalerOf(context).scale(13) > 17;
    final unitStart = value.lastIndexOf(' ');
    final flatStyle = theme.textTheme.bodyMedium!.copyWith(
      fontSize: 13,
      height: 1.3,
      color: colors.textPrimary,
      fontFeatures: AppTokens.tabularFontFeatures,
    );
    return Text.rich(
      TextSpan(
        text: unitStart < 0 ? value : value.substring(0, unitStart),
        children: [
          if (unitStart >= 0)
            TextSpan(
              text: value.substring(unitStart),
              style: TextStyle(
                color: flat ? colors.textPrimary : colors.textMuted,
              ),
            ),
        ],
      ),
      maxLines: wrap ? null : 1,
      overflow: wrap ? TextOverflow.clip : TextOverflow.ellipsis,
      style: flat ? flatStyle : _metricStyle(theme, colors),
    );
  }
}
