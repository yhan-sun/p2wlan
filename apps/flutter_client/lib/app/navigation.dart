import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:window_manager/window_manager.dart';

import '../app/app_strings.dart';
import '../app/app_tokens.dart';
import '../app/navigation_model.dart';
import 'session_ui_state.dart';
import '../app/p2wlan_colors.dart';
import '../core/capabilities/platform_capabilities.dart';
import '../core/models/diagnostics_models.dart';
import '../core/presentation/network_overview.dart';
import '../core/state/settings_store.dart';
import '../core/state/status_store.dart';
import '../core/update/update_models.dart';
import '../core/update/update_service.dart';
import '../features/dashboard/dashboard_page.dart';
import '../features/diagnostics/diagnostics_page.dart';
import '../features/nodes/nodes_page.dart';
import '../features/rooms/rooms_page.dart';
import '../features/settings/settings_page.dart';
import '../features/update/update_banner.dart';
import '../shared/layout/app_breakpoints.dart';
import '../shared/layout/ui29_b_visual.dart';
import '../shared/network_overview_presentation.dart';
import '../shared/widgets/app_back_button.dart';
import '../shared/widgets/app_nav_rail.dart';
import '../shared/widgets/app_motion.dart';
import '../shared/widgets/app_notice.dart';
import '../shared/widgets/desktop_sidebar.dart';
import '../shared/widgets/desktop_icon.dart';
import '../shared/widgets/status_badge.dart';
import '../shared/widgets/windows_window_controls.dart';

class P2WlanShell extends StatefulWidget {
  const P2WlanShell({
    super.key,
    required this.settingsStore,
    required this.statusStore,
    this.onLogout,
    this.onReauthenticate,
    this.roomInvitation,
    this.onRoomInvitationHandled,
    this.capabilities,
    this.updateService,
    this.updateResult,
    this.onOpenUpdate,
    this.onDismissUpdate,
  });

  final SettingsStore settingsStore;
  final StatusStore statusStore;
  final VoidCallback? onLogout;
  final VoidCallback? onReauthenticate;
  final Uri? roomInvitation;
  final VoidCallback? onRoomInvitationHandled;

  /// Platform capability override (primarily for tests); defaults to the
  /// current runtime platform.
  final PlatformCapabilities? capabilities;
  final UpdateService? updateService;
  final UpdateCheckResult? updateResult;
  final VoidCallback? onOpenUpdate;
  final VoidCallback? onDismissUpdate;

  @override
  State<P2WlanShell> createState() => _P2WlanShellState();
}

class _P2WlanShellState extends State<P2WlanShell> {
  var _section = P2WlanSection.home;

  bool get _usesMacosChrome => _usesMacosChromeFor(widget.capabilities);
  bool get _usesWindowsChrome => _usesWindowsChromeFor(widget.capabilities);

  bool _homeDetailOpen = false;
  String? _selectedRoomId;
  String? _pendingRoomDeviceId;
  P2WlanSection? _roomDeviceReturnSection;
  final _uiState = SessionUiState();
  var _roomsPageKey = GlobalKey<RoomsPageState>();
  (StatusStore, int)? _roomsOwner;
  DateTime? _roomsSampledAt;
  bool _roomsRefreshRequested = false;

  VoidCallback? _closeDeviceInspector;

  /// Last primary (bottom-bar) section, kept so the mobile bar keeps a valid
  /// selection while a secondary section (troubleshooting) is open — no fake
  /// extra destination, never an out-of-range index.
  var _lastPrimarySection = P2WlanSection.home;

  /// Whether the Settings page currently has unsaved drafts across any
  /// category. Set by the SettingsPage via [onDirtyChanged]; when true,
  /// navigating away from Settings prompts a discard confirmation.
  var _settingsDirty = false;
  late final SettingsPageController _settingsController;

  @override
  void initState() {
    super.initState();
    _settingsController = SettingsPageController();
    _uiState.synchronize(
      widget.statusStore.sessionRevision,
      owner: widget.statusStore,
    );
    if (widget.roomInvitation != null) {
      _section = _lastPrimarySection = P2WlanSection.interconnect;
    }
    widget.settingsStore.addListener(_handleSettingsChanged);
    widget.statusStore.addListener(_handleSessionChanged);
  }

  @override
  void didUpdateWidget(covariant P2WlanShell oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.roomInvitation != null &&
        widget.roomInvitation != oldWidget.roomInvitation) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _select(P2WlanSection.interconnect);
      });
    }
    if (oldWidget.settingsStore != widget.settingsStore) {
      oldWidget.settingsStore.removeListener(_handleSettingsChanged);
      widget.settingsStore.addListener(_handleSettingsChanged);
    }
    if (oldWidget.statusStore != widget.statusStore) {
      oldWidget.statusStore.removeListener(_handleSessionChanged);
      widget.statusStore.addListener(_handleSessionChanged);
      _handleSessionChanged();
    }
  }

  @override
  void dispose() {
    widget.settingsStore.removeListener(_handleSettingsChanged);
    widget.statusStore.removeListener(_handleSessionChanged);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    _uiState.synchronize(
      widget.statusStore.sessionRevision,
      owner: widget.statusStore,
    );
    final roomsOwner = (widget.statusStore, widget.statusStore.sessionRevision);
    if (_roomsOwner != roomsOwner) {
      // Scope the refresh handle to the same owner as the page. A GlobalKey
      // reused across shell epochs would reparent the old room state.
      _roomsOwner = roomsOwner;
      _roomsPageKey = GlobalKey<RoomsPageState>();
      _roomsSampledAt = null;
      _roomsRefreshRequested = false;
    }
    final strings = AppStrings.fromCode(
      widget.settingsStore.settings.languageCode,
    );
    return LayoutBuilder(
      builder: (context, constraints) {
        final breakpoint = AppBreakpoints.of(constraints.maxWidth);
        // Desktop navigation is platform-aware: the smallest supported
        // desktop window still keeps the labeled sidebar, while a narrower
        // development/test surface gets the compact icon-only sidebar.
        // Non-desktop tablets keep the labeled rail until the regular expanded
        // content breakpoint.
        final useDesktopSidebar =
            breakpoint == AppBreakpoint.expanded ||
            (_isDesktopShell &&
                constraints.maxWidth >= AppBreakpoints.desktopSidebarMinWidth);
        // Phones get the four-item bottom bar; desktop windows keep desktop
        // interaction even when squeezed below the compact width.
        final useBottomNav =
            breakpoint == AppBreakpoint.compact && !_isDesktopShell;

        final shellBody = _isDesktopShell
            ? _buildDesktopWorkspace(
                strings,
                useDesktopSidebar,
                shortWindow:
                    constraints.maxHeight < 540 ||
                    (constraints.maxHeight < 680 &&
                        MediaQuery.textScalerOf(context).scale(14) > 18),
              )
            : Row(
                children: [
                  if (!useBottomNav) ...[
                    _buildNavigation(strings, useDesktopSidebar),
                    const VerticalDivider(width: 1),
                  ],
                  // Rotation changes the chrome, not the live page. In
                  // particular, a mobile Settings route edits the same state
                  // as its overview even while that overview is offstage.
                  Expanded(
                    key: const Key('mobile-shell-content'),
                    child: _buildBody(showPageHeader: !useBottomNav),
                  ),
                ],
              );
        return PopScope<Object?>(
          canPop: _section == P2WlanSection.home,
          onPopInvokedWithResult: (didPop, result) {
            if (!didPop) _handleSystemBack();
          },
          child: CallbackShortcuts(
            bindings: _isDesktopShell ? _desktopBindings : const {},
            child: Focus(
              autofocus: _isDesktopShell,
              skipTraversal: true,
              child: Scaffold(
                backgroundColor: _isDesktopShell ? Colors.transparent : null,
                appBar: _isDesktopShell
                    ? null
                    : _buildTopBar(strings, useBottomNav, useDesktopSidebar),
                body: _isDesktopShell
                    ? shellBody
                    : Column(
                        children: [
                          ?_updateBanner(),
                          Expanded(child: shellBody),
                        ],
                      ),
                bottomNavigationBar: useBottomNav
                    ? _buildBottomNav(strings)
                    : null,
              ),
            ),
          ),
        );
      },
    );
  }

  void _handleSettingsChanged() {
    if (mounted) {
      setState(() {});
    }
  }

  void _handleSessionChanged() {
    if (!mounted ||
        !_uiState.synchronize(
          widget.statusStore.sessionRevision,
          owner: widget.statusStore,
        )) {
      return;
    }
    setState(() {
      _pendingRoomDeviceId = null;
      _roomDeviceReturnSection = null;
      _selectedRoomId = null;
      _roomsSampledAt = null;
      // The mounted Settings page owns its draft state across its own session
      // transition; receive its onDirtyChanged callback instead of clearing it.
      if (_section != P2WlanSection.settings) _settingsDirty = false;
    });
  }

  SingleActivator _desktopShortcut(LogicalKeyboardKey key) => SingleActivator(
    key,
    meta: defaultTargetPlatform == TargetPlatform.macOS,
    control: defaultTargetPlatform != TargetPlatform.macOS,
    includeRepeats: false,
  );

  static const _navigationKeys = [
    LogicalKeyboardKey.digit1,
    LogicalKeyboardKey.digit2,
    LogicalKeyboardKey.digit3,
    LogicalKeyboardKey.digit4,
  ];

  Map<ShortcutActivator, VoidCallback> get _desktopBindings => {
    for (final (index, section) in P2WlanSection.primary.indexed)
      _desktopShortcut(_navigationKeys[index]): () => _select(section),
    _desktopShortcut(LogicalKeyboardKey.keyR): _refresh,
    _desktopShortcut(LogicalKeyboardKey.keyD): () =>
        _select(P2WlanSection.troubleshooting),
    const SingleActivator(LogicalKeyboardKey.f5, includeRepeats: false):
        _refresh,
  };

  String _shortcutLabel(String key) =>
      defaultTargetPlatform == TargetPlatform.macOS ? '⌘$key' : 'Ctrl+$key';

  void _refresh() {
    if (_isDesktopShell && _section == P2WlanSection.interconnect) {
      _refreshRooms();
    } else if (!widget.statusStore.refreshActivityVisible) {
      widget.statusStore.refresh();
    }
  }

  Future<void> _refreshRooms() async {
    final pageKey = _roomsPageKey;
    final page = pageKey.currentState;
    if (page == null || _roomsRefreshRequested) return;
    setState(() => _roomsRefreshRequested = true);
    try {
      await page.refreshRooms();
    } finally {
      if (mounted && pageKey == _roomsPageKey) {
        setState(() => _roomsRefreshRequested = false);
      }
    }
  }

  Widget? _updateBanner() {
    final result = widget.updateResult;
    final onOpen = widget.onOpenUpdate;
    final onDismiss = widget.onDismissUpdate;
    if (result == null ||
        onOpen == null ||
        onDismiss == null ||
        !(widget.capabilities ?? PlatformCapabilities.current())
            .canOpenExternalUrls) {
      return null;
    }
    return UpdateBanner(result: result, onOpen: onOpen, onDismiss: onDismiss);
  }

  Widget _buildDesktopWorkspace(
    AppStrings strings,
    bool labeled, {
    required bool shortWindow,
  }) {
    final sidebarWidth = labeled
        ? DesktopSidebar.width
        : AppNavRail.compactWidth;
    final update = _updateBanner();
    final settings = _section == P2WlanSection.settings;
    final heading = _buildDesktopHeader(
      strings,
      shortWindow: shortWindow,
      compactRail: !labeled,
    );
    return Ui29BBackdrop(
      child: Row(
        children: [
          SizedBox(
            width: sidebarWidth,
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [
                    Ui29BVisual.sidebarTop(context),
                    Ui29BVisual.sidebarBottom(context),
                  ],
                ),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  // AppKit draws its real traffic lights over this reserved area.
                  if (_usesMacosChrome)
                    const SizedBox(
                      key: Key('desktop-native-chrome-slot'),
                      height: 44,
                    ),
                  if (_usesWindowsChrome)
                    const DragToMoveArea(
                      child: SizedBox(
                        key: Key('desktop-windows-drag-sidebar'),
                        height: AppTokens.desktopToolbarHeight,
                      ),
                    ),
                  Expanded(child: _buildNavigation(strings, labeled)),
                ],
              ),
            ),
          ),
          VerticalDivider(width: 1, color: Ui29BVisual.panelBorder(context)),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (!settings) heading,
                if (update != null) _DesktopHeaderWidth(child: update),
                Expanded(
                  child: _buildBody(
                    showPageHeader: false,
                    settingsOverviewHeader: settings ? heading : null,
                    settingsDetailRefresh: settings
                        ? _ShellRefresh(
                            statusStore: widget.statusStore,
                            tooltip:
                                '${strings.refresh}  ${_shortcutLabel('R')}',
                            desktop: true,
                            onRefresh: _refresh,
                          )
                        : null,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildDesktopHeader(
    AppStrings strings, {
    required bool shortWindow,
    required bool compactRail,
  }) {
    final (title, subtitle) = switch (_section) {
      P2WlanSection.home => (strings.shellHomeTitle, strings.shellHomeSubtitle),
      P2WlanSection.devices => (strings.devices, strings.shellDevicesSubtitle),
      P2WlanSection.interconnect => (
        strings.sectionLabel(_section.name),
        strings.shellRoomsSubtitle,
      ),
      P2WlanSection.settings => (
        strings.settings,
        strings.shellSettingsSubtitle,
      ),
      P2WlanSection.troubleshooting => (
        strings.troubleshooting,
        strings.diagnosticsSubtitle,
      ),
    };
    final colors = P2WlanColors.of(context);
    final theme = Theme.of(context);
    final rooms = _section == P2WlanSection.interconnect;
    final settings = _section == P2WlanSection.settings;
    final header = Padding(
      padding: EdgeInsets.only(
        // Keep right-hand Windows controls clear. The narrow macOS rail is
        // smaller than the traffic lights, so its content must clear them too.
        top: _usesWindowsChrome
            ? 0
            : compactRail && _usesMacosChrome
            ? 44
            : shortWindow
            ? AppTokens.space12
            : AppTokens.space24,
      ),
      child: _DesktopHeaderWidth(
        child: LayoutBuilder(
          builder: (context, constraints) {
            final compact = constraints.maxWidth < 440;
            final largeText = MediaQuery.textScalerOf(context).scale(14) > 18;
            final diagnosing = _section == P2WlanSection.troubleshooting;
            final headingStyle = theme.textTheme.headlineSmall!.copyWith(
              color: colors.textPrimary,
              fontSize: shortWindow || compact
                  ? 22
                  : AppTokens.desktopTitleSize,
              fontWeight: FontWeight.w600,
            );
            final heading = Semantics(
              header: true,
              hint: subtitle,
              child: Text(
                title,
                maxLines: compact || largeText ? 2 : 1,
                overflow: TextOverflow.ellipsis,
                style: headingStyle,
              ),
            );
            final titleWidth = _textWidth(context, title, headingStyle);
            const gap = AppTokens.space12;
            const actionSize = AppTokens.desktopControlHeight;
            const actionPadding = EdgeInsets.symmetric(
              horizontal: AppTokens.space10,
              vertical: AppTokens.space6,
            );
            final actionStyle = theme.textButtonTheme.style?.textStyle?.resolve(
              {},
            );
            final labelWidth =
                _textWidth(context, strings.openTroubleshooting, actionStyle) +
                actionPadding.horizontal +
                AppTokens.iconSm +
                AppTokens.space8;
            final availableForDetails =
                constraints.maxWidth - titleWidth - gap - actionSize;
            final showLabel =
                !diagnosing && availableForDetails >= labelWidth + gap;
            // Settings has its own Diagnostics category; the workspace
            // shortcut and status button remain available.
            final showDiagnostics =
                !diagnosing && !settings && (showLabel || !compact);
            // Allocate freshness text from the space not needed by the title
            // or actions. A new/stale sample can never move either button.
            final availableForSample =
                availableForDetails -
                (showDiagnostics ? (showLabel ? labelWidth : actionSize) : 0) -
                (diagnosing ? actionSize + AppTokens.space8 : 0) -
                gap;
            return ConstrainedBox(
              key: const Key('desktop-page-heading'),
              constraints: const BoxConstraints(minHeight: 44),
              child: Row(
                children: [
                  if (diagnosing) ...[
                    AppBackButton(onPressed: _handleSystemBack),
                    const SizedBox(width: AppTokens.space8),
                  ],
                  Expanded(
                    child: _usesWindowsChrome
                        ? DragToMoveArea(child: heading)
                        : heading,
                  ),
                  if (!settings &&
                      !largeText &&
                      !shortWindow &&
                      availableForSample >= 128)
                    ConstrainedBox(
                      constraints: BoxConstraints(
                        maxWidth: availableForSample.clamp(128, 200).toDouble(),
                      ),
                      child: _ShellSampleTime(
                        statusStore: widget.statusStore,
                        forRooms: rooms,
                        roomsSampledAt: _roomsSampledAt,
                      ),
                    ),
                  const SizedBox(width: gap),
                  if (showDiagnostics)
                    Tooltip(
                      key: const Key('shell-desktop-diagnostics'),
                      message:
                          '${strings.openTroubleshooting}  ${_shortcutLabel('D')}',
                      child: showLabel
                          ? TextButton.icon(
                              onPressed: () =>
                                  _select(P2WlanSection.troubleshooting),
                              style: TextButton.styleFrom(
                                foregroundColor: colors.textSecondary,
                                padding: actionPadding,
                              ),
                              icon: const DesktopIcon(
                                'nav-diagnostics',
                                size: AppTokens.iconSm,
                              ),
                              label: Text(strings.openTroubleshooting),
                            )
                          : IconButton(
                              onPressed: () =>
                                  _select(P2WlanSection.troubleshooting),
                              icon: const DesktopIcon('nav-diagnostics'),
                            ),
                    ),
                  _ShellRefresh(
                    statusStore: widget.statusStore,
                    tooltip: '${strings.refresh}  ${_shortcutLabel('R')}',
                    desktop: true,
                    onRefresh: _refresh,
                    forRooms: rooms,
                    roomsRefreshing: _roomsRefreshRequested,
                  ),
                ],
              ),
            );
          },
        ),
      ),
    );
    if (!_usesWindowsChrome) return header;
    // The caption bar area itself is the drag surface. Previously only the
    // page heading below the 48px inset was draggable, which made the hit area
    // appear shifted downward at high DPI (Issue #279).
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const DragToMoveArea(
          child: SizedBox(
            key: Key('desktop-windows-drag-top'),
            height: AppTokens.desktopToolbarHeight,
            width: double.infinity,
          ),
        ),
        header,
      ],
    );
  }

  double _textWidth(BuildContext context, String text, TextStyle? style) {
    final painter = TextPainter(
      text: TextSpan(text: text, style: style),
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
      maxLines: 1,
    )..layout();
    final width = painter.width.ceilToDouble();
    painter.dispose();
    return width;
  }

  Widget _buildNavigation(AppStrings strings, bool useDesktopSidebar) {
    final selected = P2WlanSection.primary.contains(_section) ? _section : null;
    final shortcuts = <P2WlanSection, String>{
      if (_isDesktopShell)
        for (final (index, section) in P2WlanSection.primary.indexed)
          section: _shortcutLabel('${index + 1}'),
    };
    if (useDesktopSidebar) {
      return DesktopSidebar(
        selected: selected,
        strings: strings,
        statusStore: widget.statusStore,
        shortcuts: shortcuts,
        onSelect: _select,
        onFooterTap: () => _select(P2WlanSection.troubleshooting),
      );
    }
    return AppNavRail(
      selected: selected,
      // Desktop compact windows use an icon-only sidebar. Non-desktop medium
      // layouts keep labels, but the rail renders them horizontally.
      iconOnly: _isDesktopShell,
      strings: strings,
      statusStore: widget.statusStore,
      shortcuts: shortcuts,
      onSelect: _select,
      onFooterTap: () => _select(P2WlanSection.troubleshooting),
    );
  }

  PreferredSizeWidget _buildTopBar(
    AppStrings strings,
    bool isMobileLayout,
    bool hasSidebarFooter,
  ) {
    // Expanded desktop: the sidebar footer already carries the network status.
    // Home: the hero itself is the strong status expression, so the top bar
    // adds no duplicate badge there either. Other sections (Devices,
    // Troubleshooting, Settings) keep the global badge on medium and compact
    // desktop because they have no footer.
    final showStatusBadge = !hasSidebarFooter && _section != P2WlanSection.home;
    final diagnosing = _section == P2WlanSection.troubleshooting;
    return AppBar(
      backgroundColor: Theme.of(context).scaffoldBackgroundColor,
      leading: diagnosing ? AppBackButton(onPressed: _handleSystemBack) : null,
      title: isMobileLayout
          ? Text(_appBarTitle(strings))
          : Text(
              strings.appName,
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w500,
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
      actions: isMobileLayout
          ? [
              if (diagnosing)
                _ShellRefresh(
                  statusStore: widget.statusStore,
                  tooltip: strings.refresh,
                )
              else
                _MobileShellMenu(
                  statusStore: widget.statusStore,
                  onOpenTroubleshooting: () =>
                      _select(P2WlanSection.troubleshooting),
                ),
              if (_usesWindowsChrome)
                const SizedBox(width: WindowsWindowControls.width),
            ]
          : [
              _ShellStatusActions(
                statusStore: widget.statusStore,
                showStatusBadge: showStatusBadge,
                showTroubleshootingAction: !hasSidebarFooter && !diagnosing,
                onOpenTroubleshooting: () =>
                    _select(P2WlanSection.troubleshooting),
              ),
              const SizedBox(width: 8),
            ],
    );
  }

  Widget _buildBody({
    required bool showPageHeader,
    Widget? settingsOverviewHeader,
    Widget? settingsDetailRefresh,
  }) {
    final roomsKey = _roomsPageKey;
    final page = switch (_section) {
      P2WlanSection.home => DashboardPage(
        uiState: _uiState.home,
        settingsStore: widget.settingsStore,
        statusStore: widget.statusStore,
        showHeader: showPageHeader,
        capabilities: widget.capabilities,
        onOpenDevices: () => _select(P2WlanSection.devices),
        onOpenPeer: _openPeerFromHome,
        onOpenTroubleshooting: () => _select(P2WlanSection.troubleshooting),
        onOpenRooms: () => _select(P2WlanSection.interconnect),
        onOpenRoom: _openRoom,
        onOpenRoomDevice: _openRoomDeviceFromHome,
        onReauthenticate: widget.onReauthenticate,
      ),
      P2WlanSection.devices => NodesPage(
        uiState: _uiState.devices,
        settingsStore: widget.settingsStore,
        statusStore: widget.statusStore,
        showHeader: showPageHeader,
        capabilities: widget.capabilities,
        onInspectorCloseChanged: (close) => _closeDeviceInspector = close,
        onOpenRooms: () => _select(P2WlanSection.interconnect),
        onOpenRoom: _openRoom,
        onOpenRoomDevice: _openRoomDevice,
      ),
      P2WlanSection.troubleshooting => DiagnosticsPage(
        settingsStore: widget.settingsStore,
        statusStore: widget.statusStore,
        capabilities: widget.capabilities,
        showHeader: showPageHeader,
        onOpenDevices: () => _select(P2WlanSection.devices),
        onOpenSettings: () => _select(P2WlanSection.settings),
        onReauthenticate: widget.onReauthenticate,
        onOpenRooms: () => _select(P2WlanSection.interconnect),
        onOpenRoom: _openRoom,
      ),
      P2WlanSection.interconnect => RoomsPage(
        key: roomsKey,
        onRoomRefreshed: (sampledAt) {
          if (!mounted ||
              _section != P2WlanSection.interconnect ||
              roomsKey != _roomsPageKey) {
            return;
          }
          setState(() => _roomsSampledAt = sampledAt);
        },
        initialInvitation: widget.roomInvitation,
        initialRoomId: _selectedRoomId,
        initialDeviceId: _pendingRoomDeviceId,
        onInitialDeviceOpened: () => _pendingRoomDeviceId = null,
        onDeviceDetailsClosed: _handleRoomDeviceDetailsClosed,
        onRoomSelected: (id) => _selectedRoomId = id,
        onInvitationHandled: widget.onRoomInvitationHandled,
        onReauthenticate: widget.onReauthenticate,
        settingsStore: widget.settingsStore,
        statusStore: widget.statusStore,
        capabilities: widget.capabilities,
        embedded: true,
        showHeader: showPageHeader,
      ),
      P2WlanSection.settings => SettingsPage(
        settingsStore: widget.settingsStore,
        statusStore: widget.statusStore,
        controller: _settingsController,
        onOpenTroubleshooting: () => _select(P2WlanSection.troubleshooting),
        capabilities: widget.capabilities,
        onLogout: widget.onLogout,
        onReauthenticate: widget.onReauthenticate == null
            ? null
            : _requestReauthentication,
        onDirtyChanged: (dirty) => _settingsDirty = dirty,
        updateService: widget.updateService,
        showHeader: showPageHeader,
        desktopOverviewHeader: settingsOverviewHeader,
        desktopDetailAction: settingsDetailRefresh,
        desktopDetailDragSurface: _usesWindowsChrome
            ? const DragToMoveArea(
                child: SizedBox(
                  key: Key('desktop-windows-drag-top'),
                  height: AppTokens.desktopToolbarHeight,
                  width: double.infinity,
                ),
              )
            : null,
        desktopDetailTopInset: _usesWindowsChrome
            ? AppTokens.space16
            : AppTokens.space20,
      ),
    };
    // Settings preserves its state across sessionRevision changes: it reloads
    // account-bound drafts and invalidates in-flight saves itself in
    // didUpdateWidget/_syncAccountSession, so an own Account & Connection or
    // Diagnostics URL save does not discard other category drafts or reset the
    // open mobile category route.
    final identity = (
      _section,
      widget.statusStore,
      _section == P2WlanSection.settings
          ? null
          : widget.statusStore.sessionRevision,
    );
    return SizedBox.expand(
      // Navigation feedback stays in the bars. Swap live content in place:
      // no full-window opacity layer, moving hit boxes or outgoing listeners.
      child: ClipRect(
        key: const Key('shell-page-content'),
        child: KeyedSubtree(key: ValueKey(identity), child: page),
      ),
    );
  }

  String _appBarTitle(AppStrings strings) {
    return strings.sectionLabel(_section.name);
  }

  void _select(P2WlanSection section) {
    // Leave guard: if Settings has unsaved drafts and the user is navigating
    // to a different section, confirm before discarding.
    if (_section == P2WlanSection.settings &&
        section != P2WlanSection.settings &&
        _settingsDirty) {
      _showDiscardGuard(section);
      return;
    }
    _doSelect(section);
  }

  void _doSelect(P2WlanSection section) {
    setState(() {
      _section = section;
      if (section != P2WlanSection.interconnect) {
        _roomsSampledAt = null;
        _pendingRoomDeviceId = null;
        _roomDeviceReturnSection = null;
      }
      if (P2WlanSection.mobilePrimary.contains(section)) {
        _lastPrimarySection = section;
      }
    });
  }

  void _openPeerFromHome(PeerSnapshot peer) => _openHomeDetail(
    NetworkOverview.read(widget.statusStore).peers
        .where((item) => item.isPrimary && item.peer.nodeId == peer.nodeId)
        .firstOrNull,
  );

  void _openRoomDeviceFromHome(String roomId, String deviceId) =>
      _openHomeDetail(
        NetworkOverview.read(widget.statusStore).peers
            .where(
              (item) =>
                  !item.isPrimary &&
                  item.roomId == roomId &&
                  item.peer.nodeId == deviceId,
            )
            .firstOrNull,
      );

  Future<void> _openHomeDetail(NetworkPeerSnapshot? selection) async {
    if (!mounted || _section != P2WlanSection.home || _homeDetailOpen) return;
    if (selection == null) {
      showAppNotice(
        context,
        content: Text(AppStringsScope.of(context).deviceUnavailableBody),
      );
      return;
    }
    _homeDetailOpen = true;
    try {
      final capabilities =
          widget.capabilities ?? PlatformCapabilities.current();
      await showNetworkPeerDetails(
        context,
        settingsStore: widget.settingsStore,
        statusStore: widget.statusStore,
        selection: selection,
        mobile:
            !capabilities.canUseSystemTray ||
            MediaQuery.sizeOf(context).width < 600,
      );
    } finally {
      _homeDetailOpen = false;
    }
  }

  void _openRoom(String roomId) {
    _pendingRoomDeviceId = null;
    _roomDeviceReturnSection = null;
    _selectedRoomId = roomId;
    _select(P2WlanSection.interconnect);
  }

  void _openRoomDevice(String roomId, String deviceId) {
    _roomDeviceReturnSection = _section;
    _selectedRoomId = roomId;
    _pendingRoomDeviceId = deviceId;
    _select(P2WlanSection.interconnect);
  }

  void _handleRoomDeviceDetailsClosed() {
    final origin = _roomDeviceReturnSection;
    _roomDeviceReturnSection = null;
    if (mounted && origin != null && _section == P2WlanSection.interconnect) {
      _doSelect(origin);
    }
  }

  Future<void> _requestReauthentication() async {
    final onReauthenticate = widget.onReauthenticate;
    if (onReauthenticate == null) return;
    if (_settingsDirty) {
      final strings = AppStringsScope.of(context);
      final discard = await showDialog<bool>(
        context: context,
        animationStyle: AppMotion.dialogStyleOf(context),
        builder: (context) => AlertDialog(
          title: Text(strings.discardSettingsTitle),
          content: Text(strings.discardSettingsBody),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(false),
              child: Text(strings.continueEditing),
            ),
            FilledButton(
              onPressed: () => Navigator.of(context).pop(true),
              child: Text(strings.discardChanges),
            ),
          ],
        ),
      );
      if (!mounted || discard != true) return;
    }
    onReauthenticate();
  }

  void _handleSystemBack() {
    final closeInspector = _closeDeviceInspector;
    if (_section == P2WlanSection.devices && closeInspector != null) {
      closeInspector();
      return;
    }
    // Medium-width Settings categories are in-place details, so they unwind
    // before the shell moves between primary sections. Compact mobile
    // categories are real routes and are popped by Navigator first.
    if (_section == P2WlanSection.settings &&
        _settingsController.maybeGoBack()) {
      return;
    }

    // Contextual troubleshooting returns to the primary section that opened
    // it. Primary destinations return Home; only a second back on Home leaves
    // the app, matching Android's expected task behavior.
    if (_section == P2WlanSection.troubleshooting) {
      _select(_lastPrimarySection);
    } else if (_section != P2WlanSection.home) {
      _select(P2WlanSection.home);
    }
  }

  void _showDiscardGuard(P2WlanSection targetSection) {
    final strings = AppStrings.fromCode(
      widget.settingsStore.settings.languageCode,
    );
    showDialog<void>(
      context: context,
      animationStyle: AppMotion.dialogStyleOf(context),
      builder: (context) => AlertDialog(
        title: Text(strings.discardSettingsTitle),
        content: Text(strings.discardSettingsBody),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: Text(strings.continueEditing),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(context).colorScheme.error,
              foregroundColor: Theme.of(context).colorScheme.onError,
            ),
            onPressed: () {
              Navigator.of(context).pop();
              _settingsDirty = false;
              _doSelect(targetSection);
            },
            child: Text(strings.discardChanges),
          ),
        ],
      ),
    );
  }

  int _bottomNavIndex() {
    final index = P2WlanSection.mobilePrimary.indexOf(_section);
    if (index != -1) return index;
    // Secondary sections keep the last primary selection highlighted.
    final last = P2WlanSection.mobilePrimary.indexOf(_lastPrimarySection);
    return last == -1 ? 0 : last;
  }

  Widget _buildBottomNav(AppStrings strings) {
    return NavigationBar(
      animationDuration: AppMotion.navigationDurationOf(context),
      selectedIndex: _bottomNavIndex(),
      onDestinationSelected: (index) =>
          _select(P2WlanSection.mobilePrimary[index]),
      destinations: [
        for (final item in P2WlanSection.mobilePrimary)
          NavigationDestination(
            icon: MouseRegion(
              cursor: SystemMouseCursors.click,
              child: Builder(
                builder: (context) => DesktopIcon(
                  item.desktopIcon,
                  size: 22,
                  color:
                      IconTheme.of(context).color ??
                      Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
            ),
            label: strings.sectionLabel(item.name),
          ),
      ],
    );
  }
}

bool get _isDesktopShell =>
    !kIsWeb && AppTokens.isDesktopPlatform(defaultTargetPlatform);

bool _usesMacosChromeFor(PlatformCapabilities? capabilities) =>
    !kIsWeb && (capabilities?.platform ?? Platform.operatingSystem) == 'macos';

bool _usesWindowsChromeFor(PlatformCapabilities? capabilities) =>
    !kIsWeb &&
    (capabilities?.platform ?? Platform.operatingSystem) == 'windows';

class _DesktopHeaderWidth extends StatelessWidget {
  const _DesktopHeaderWidth({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) => Padding(
      padding: EdgeInsets.symmetric(
        horizontal: AppTokens.desktopPageGutter(constraints.maxWidth),
      ),
      child: Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(
            maxWidth: AppTokens.desktopPageMaxWidth,
          ),
          child: SizedBox(width: double.infinity, child: child),
        ),
      ),
    ),
  );
}

/// Compact mobile only: low-weight overflow menu in the top bar. Keeps the
/// shell quiet — the bottom bar stays at exactly four destinations and
/// troubleshooting is entered from here and from Home's issue banner.
class _MobileShellMenu extends StatelessWidget {
  const _MobileShellMenu({
    required this.statusStore,
    required this.onOpenTroubleshooting,
  });

  final StatusStore statusStore;
  final VoidCallback onOpenTroubleshooting;

  @override
  Widget build(BuildContext context) {
    final strings = AppStringsScope.of(context);
    final theme = Theme.of(context);
    return PopupMenuButton<_MobileMenuAction>(
      icon: const Icon(Icons.more_horiz_rounded),
      popUpAnimationStyle: AppMotion.menuStyleOf(context),
      tooltip: strings.menu,
      color: P2WlanColors.of(context).surfaceElevated,
      surfaceTintColor: Colors.transparent,
      shadowColor: const Color(0x240F172A),
      elevation: AppTokens.elevationMenu,
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppTokens.radiusLg),
        side: BorderSide(color: P2WlanColors.of(context).border),
      ),
      onSelected: (action) => switch (action) {
        _MobileMenuAction.troubleshooting => onOpenTroubleshooting(),
        _MobileMenuAction.refresh => statusStore.refresh(),
      },
      itemBuilder: (context) => [
        PopupMenuItem(
          value: _MobileMenuAction.troubleshooting,
          height: AppTokens.minTouchTarget,
          child: Row(
            children: [
              DesktopIcon(
                P2WlanSection.troubleshooting.desktopIcon,
                size: 18,
                color: theme.colorScheme.onSurfaceVariant,
              ),
              const SizedBox(width: 12),
              Flexible(child: Text(strings.troubleshooting)),
            ],
          ),
        ),
        const PopupMenuDivider(),
        PopupMenuItem(
          value: _MobileMenuAction.refresh,
          height: AppTokens.minTouchTarget,
          enabled: !statusStore.refreshActivityVisible,
          child: Row(
            children: [
              Icon(
                Icons.refresh,
                size: 18,
                color: theme.colorScheme.onSurfaceVariant,
              ),
              const SizedBox(width: 12),
              Flexible(child: Text(strings.refresh)),
            ],
          ),
        ),
      ],
    );
  }
}

enum _MobileMenuAction { troubleshooting, refresh }

class _ShellStatusActions extends StatelessWidget {
  const _ShellStatusActions({
    required this.statusStore,
    this.showStatusBadge = true,
    this.showTroubleshootingAction = false,
    this.onOpenTroubleshooting,
  });

  final StatusStore statusStore;
  final bool showStatusBadge;
  final bool showTroubleshootingAction;
  final VoidCallback? onOpenTroubleshooting;

  @override
  Widget build(BuildContext context) {
    final strings = AppStringsScope.of(context);
    return AnimatedBuilder(
      animation: Listenable.merge([statusStore, statusStore.parallelRooms]),
      builder: (context, _) {
        final (tone, label, _) = networkOverviewStatus(
          strings,
          NetworkOverview.read(statusStore),
        );
        return Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (showStatusBadge)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8),
                child: Center(
                  child: StatusBadge(label: label, tone: tone),
                ),
              ),
            if (showTroubleshootingAction && onOpenTroubleshooting != null)
              IconButton(
                key: const Key('shell-open-troubleshooting'),
                tooltip: strings.openTroubleshooting,
                onPressed: onOpenTroubleshooting,
                icon: const DesktopIcon('nav-diagnostics'),
              ),
            _ShellRefresh(statusStore: statusStore, tooltip: strings.refresh),
          ],
        );
      },
    );
  }
}

class _ShellRefresh extends StatelessWidget {
  const _ShellRefresh({
    required this.statusStore,
    required this.tooltip,
    this.desktop = false,
    this.onRefresh,
    this.forRooms = false,
    this.roomsRefreshing = false,
  });

  final StatusStore statusStore;
  final String tooltip;
  final bool desktop;
  final VoidCallback? onRefresh;
  final bool forRooms;
  final bool roomsRefreshing;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: statusStore.refreshActivity,
    builder: (context, _) {
      final colors = P2WlanColors.of(context);
      final refreshing = forRooms
          ? roomsRefreshing
          : statusStore.refreshActivityVisible;
      final strings = AppStringsScope.of(context);
      return IconButton(
        key: const Key('shell-refresh'),
        tooltip: refreshing ? strings.refreshing : tooltip,
        onPressed: refreshing ? null : onRefresh ?? statusStore.refresh,
        style: desktop
            ? IconButton.styleFrom(
                fixedSize: const Size.square(AppTokens.desktopControlHeight),
                minimumSize: const Size.square(AppTokens.desktopControlHeight),
                padding: EdgeInsets.zero,
                foregroundColor: colors.textPrimary,
                backgroundColor: Colors.transparent,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(AppTokens.radiusSm),
                ),
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              )
            : null,
        icon: SizedBox.square(
          dimension: AppTokens.iconMd,
          child: Center(
            child: AnimatedSwitcher(
              duration: AppMotion.feedbackDurationOf(context),
              switchInCurve: AppMotion.revealCurve,
              switchOutCurve: AppMotion.collapseCurve,
              layoutBuilder: AppMotion.iconLayout,
              transitionBuilder: AppMotion.iconTransition,
              child: refreshing
                  ? SizedBox.square(
                      key: const ValueKey(true),
                      dimension: AppTokens.iconSm,
                      child: MediaQuery.disableAnimationsOf(context)
                          ? Icon(
                              Icons.more_horiz,
                              size: AppTokens.iconSm,
                              color: colors.progress,
                            )
                          : CircularProgressIndicator(
                              strokeWidth: 2,
                              color: colors.progress,
                            ),
                    )
                  : KeyedSubtree(
                      key: const ValueKey(false),
                      child: desktop
                          ? DesktopIcon(
                              'refresh',
                              size: AppTokens.iconSm,
                              color: colors.textPrimary,
                            )
                          : const Icon(
                              Icons.refresh_rounded,
                              size: AppTokens.iconMd,
                            ),
                    ),
            ),
          ),
        ),
      );
    },
  );
}

class _ShellSampleTime extends StatelessWidget {
  const _ShellSampleTime({
    required this.statusStore,
    required this.forRooms,
    this.roomsSampledAt,
  });

  final StatusStore statusStore;
  final bool forRooms;
  final DateTime? roomsSampledAt;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: statusStore,
    builder: (context, _) {
      final sampledAt = forRooms
          ? roomsSampledAt
          : statusStore.snapshot == null || statusStore.snapshotStale
          ? null
          : statusStore.lastSuccessfulStatusAt;
      if (sampledAt == null) return const SizedBox.shrink();

      final strings = AppStringsScope.of(context);
      final time = MaterialLocalizations.of(context).formatTimeOfDay(
        TimeOfDay.fromDateTime(sampledAt.toLocal()),
        alwaysUse24HourFormat: MediaQuery.alwaysUse24HourFormatOf(context),
      );
      return Text(
        strings.updatedAtTime(time),
        key: const Key('shell-last-sampled'),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: Theme.of(context).textTheme.labelSmall?.copyWith(
          color: P2WlanColors.of(context).textMuted,
          fontFeatures: AppTokens.tabularFontFeatures,
        ),
      );
    },
  );
}
