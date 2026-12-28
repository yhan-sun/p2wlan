import 'package:p2wlan_flutter_client/shared/widgets/app_notice.dart';

import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app/app_constants.dart';
import '../../app/app_strings.dart';
import '../../app/app_tokens.dart';
import '../../app/p2wlan_colors.dart';
import '../../core/capabilities/permission_preflight.dart';
import '../../core/capabilities/platform_capabilities.dart';
import '../../core/capabilities/windows_permission_diagnostics.dart';
import '../../core/daemon/diagnostics_auth.dart';
import '../../core/models/diagnostics_models.dart';
import '../../core/presentation/network_overview.dart';
import '../../core/security/redactor.dart';
import '../../core/state/settings_store.dart';
import '../../core/state/status_store.dart';
import '../../shared/formatters.dart';
import '../../shared/permission_copy.dart';
import '../../shared/log_tail.dart';
import '../../shared/log_presentation.dart';
import '../../shared/network_overview_presentation.dart';
import '../../shared/widgets/console_surface.dart';
import '../../shared/widgets/info_card.dart';
import '../../shared/widgets/local_connection_restart_feedback.dart';
import '../../shared/widgets/page_scaffold.dart';
import '../../app/ui_perf_probe.dart';
import '../../shared/widgets/status_badge.dart';
import 'diagnostics/subnet_routing_panel.dart';
import 'diagnostics_model.dart';

part 'diagnostics/actions.dart';
part 'diagnostics/advanced.dart';
part 'diagnostics/checks.dart';
part 'diagnostics/overview.dart';
part 'diagnostics/visuals.dart';
part 'diagnostics/rooms.dart';
part 'diagnostics/issues.dart';
part 'diagnostics/network.dart';
part 'diagnostics/platform_panel.dart';
part 'diagnostics/status_panels.dart';
part 'diagnostics/raw_json.dart';
part 'diagnostics/recent_logs.dart';
part 'diagnostics/helpers.dart';

class DiagnosticsPage extends StatefulWidget {
  const DiagnosticsPage({
    super.key,
    required this.statusStore,
    this.settingsStore,
    this.showHeader = true,
    this.capabilities,
    this.permissionCheck,
    this.logPreviewLoader,
    this.openLogs,
    this.onOpenDevices,
    this.onOpenSettings,
    this.onReauthenticate,
    this.onOpenRooms,
    this.onOpenRoom,
  });

  final StatusStore statusStore;

  /// Provides the diagnostics URL / TUN / MTU settings used by the network
  /// diagnostics (route verify, repair, daemon restart) inside Advanced.
  final SettingsStore? settingsStore;

  final bool showHeader;

  /// Platform capability override (primarily for tests); defaults to the
  /// current runtime platform.
  final PlatformCapabilities? capabilities;

  /// Test seam: replaces the real platform permission preflight. When null the
  /// real preflight runs (and only runs once the advanced section is expanded).
  final Future<PermissionPreflight> Function()? permissionCheck;

  /// Test seam: replaces the bounded log-tail loader. When null the real
  /// loader runs (and only runs once the advanced section is expanded).
  final Future<DiagnosticsLogPreview> Function()? logPreviewLoader;

  /// Test seam: replaces the "open logs directory" action. When null the
  /// platform launcher (open/explorer/xdg-open) runs, with errors surfaced as
  /// a localized message instead of an uncaught exception.
  final Future<void> Function()? openLogs;

  /// Shell callback for the "view devices" issue action.
  final VoidCallback? onOpenDevices;

  /// Shell callback for the "open settings" (reauth) issue action.
  final VoidCallback? onOpenSettings;
  final VoidCallback? onReauthenticate;
  final VoidCallback? onOpenRooms;
  final ValueChanged<String>? onOpenRoom;

  @override
  State<DiagnosticsPage> createState() => _DiagnosticsPageState();
}

class _DiagnosticsPageState extends State<DiagnosticsPage> {
  late final PlatformCapabilities _capabilities;
  var _advancedExpanded = false;
  var _roomsExpanded = false;
  final _modelCache = DiagnosticsModelCache();
  final _advancedKey = GlobalKey();
  final _advancedFocus = FocusNode(debugLabel: 'Advanced diagnostics');

  @override
  void dispose() {
    _advancedFocus.dispose();
    super.dispose();
  }

  void _openAdvanced() {
    setState(() => _advancedExpanded = true);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_advancedExpanded) return;
      final target = _advancedKey.currentContext;
      if (target != null) {
        _advancedFocus.requestFocus();
        Scrollable.ensureVisible(
          target,
          duration: MediaQuery.disableAnimationsOf(context)
              ? Duration.zero
              : AppTokens.durationMedium,
          alignment: 0,
        );
      }
    });
  }

  @override
  void initState() {
    super.initState();
    _capabilities = widget.capabilities ?? PlatformCapabilities.current();
  }

  @override
  Widget build(BuildContext context) {
    final strings = AppStringsScope.of(context);
    return AnimatedBuilder(
      animation: Listenable.merge([
        widget.statusStore,
        widget.statusStore.refreshActivity,
        widget.settingsStore,
        widget.statusStore.parallelRooms,
      ]),
      builder: (context, _) {
        final statusStore = widget.statusStore;
        final snapshot = statusStore.snapshot;
        final overview = NetworkOverview.read(statusStore);
        final stale =
            statusStore.snapshotStale || statusStore.statusSnapshotTimedOut;
        final model = UiPerfProbe.measure(
          'diagnostics.model',
          () => _modelCache.resolve(
            strings: strings,
            healthReachable: statusStore.healthReachable,
            statusReachable: statusStore.statusReachable,
            snapshotStale: stale,
            snapshot: snapshot,
          ),
        );
        final canLocal =
            _capabilities.canActAsLocalVpnNode &&
            _capabilities.canControlLocalDaemon;
        final refreshing = statusStore.refreshActivityVisible;
        // The overview already explains these conditions. Keep distinct
        // recovery issues without repeating the same warning and retry.
        final primary = model.primaryIssue;
        final visibleIssues = model.issues.where((issue) {
          if (identical(issue, primary)) return false;
          return !(model.overall == DiagnosticOverall.unavailable &&
                  issue.kind == DiagnosticIssueKind.serviceUnavailable) &&
              !(model.overall == DiagnosticOverall.stale &&
                  issue.kind == DiagnosticIssueKind.stale);
        }).toList();
        return PageScaffold(
          title: strings.troubleshooting,
          subtitle: strings.diagnosticsSubtitle,
          showHeader: widget.showHeader,
          maxWidth: diagnosticsPageMaxWidth,
          children: [
            _SystemStatusCard(
              model: model,
              primary: primary,
              primaryAction: primary == null
                  ? null
                  : _issueAction(
                      primary,
                      strings,
                      onOpenDevices: widget.onOpenDevices,
                      onOpenSettings: widget.onOpenSettings,
                      onReauthenticate: widget.onReauthenticate,
                      onOpenTechnicalDetails: _openAdvanced,
                    ),
            ),
            // Issues only appear when there is something to do; a healthy page
            // never shows a redundant "no issues" card (the status card above
            // already says everything is fine).
            if (visibleIssues.isNotEmpty) ...[
              const SizedBox(height: AppTokens.space14),
              _IssuesPanel(
                issues: visibleIssues,
                onOpenDevices: widget.onOpenDevices,
                onOpenSettings: widget.onOpenSettings,
                onReauthenticate: widget.onReauthenticate,
                onOpenTechnicalDetails: _openAdvanced,
              ),
            ],
            const SizedBox(height: AppTokens.space12),
            _DiagnosticsActions(
              refreshing: refreshing,
              onRecheck: refreshing ? null : statusStore.refresh,
              onCopySummary: model.issues.isEmpty
                  ? null
                  : () => _copySummary(context, statusStore),
            ),
            if (overview.hasRooms) ...[
              const SizedBox(height: AppTokens.space16),
              _RoomConnectionsPanel(
                scopes: overview.rooms.toList(),
                open: _roomsExpanded,
                onToggle: () =>
                    setState(() => _roomsExpanded = !_roomsExpanded),
                onOpenRoom: widget.onOpenRoom,
                onOpenRooms: widget.onOpenRooms,
              ),
            ],
            if (model.checks.isNotEmpty) ...[
              const SizedBox(height: AppTokens.space14),
              _ChecksPanel(checks: model.checks),
            ],
            const SizedBox(height: AppTokens.space14),
            _AdvancedDisclosure(
              headingKey: _advancedKey,
              focusNode: _advancedFocus,
              open: _advancedExpanded,
              onToggle: () =>
                  setState(() => _advancedExpanded = !_advancedExpanded),
              children: _buildAdvancedChildren(
                statusStore: statusStore,
                snapshot: snapshot,
                links: model.links,
                canLocal: canLocal,
                showSupportTools: model.issues.isEmpty,
              ),
            ),
          ],
        );
      },
    );
  }

  /// Lazy advanced section: nothing below is constructed (or run) until the
  /// user expands the disclosure. Network route verification, permission
  /// preflight, log tail reads, and the raw JSON builder are all skipped while
  /// collapsed.
  List<Widget> _buildAdvancedChildren({
    required StatusStore statusStore,
    required DiagnosticsSnapshot? snapshot,
    required DiagnosticLinks? links,
    required bool canLocal,
    required bool showSupportTools,
  }) {
    if (!_advancedExpanded) return const [];
    final children = <Widget>[];
    final current = _currentDiagnosticSnapshot(statusStore);

    // 1. Network & routes first: this is where the former Tunnels page lives.
    //    Only constructed when the advanced section is open, so route verify
    //    never fires on page load.
    final settingsStore = widget.settingsStore;
    if (settingsStore != null && _capabilities.canActAsLocalVpnNode) {
      children.add(
        _NetworkDiagnosticsSection(
          key: ValueKey((
            statusStore,
            settingsStore,
            statusStore.sessionRevision,
            settingsStore.settings.diagnosticsUrl,
          )),
          isCurrentOwner: () =>
              identical(widget.statusStore, statusStore) &&
              identical(widget.settingsStore, settingsStore),
          settingsStore: settingsStore,
          statusStore: statusStore,
          capabilities: _capabilities,
        ),
      );
      children.add(const SizedBox(height: AppTokens.space14));
    }

    // A route advertisement alone does not mean this host accepted it.
    // Legacy daemons and room instances do not have a personal subnet panel.
    if (snapshot != null && snapshot.subnetRouting != null) {
      children.add(
        SubnetRoutingPanel(
          snapshot: snapshot,
          stale:
              !statusStore.healthReachable ||
              statusStore.snapshotStale ||
              statusStore.statusSnapshotTimedOut,
        ),
      );
      children.add(const SizedBox(height: AppTokens.space14));
    }

    // 2. Technical runtime.
    children.add(
      _RuntimeDetailsPanel(
        statusStore: statusStore,
        snapshot: current,
        links: links,
      ),
    );

    // 3. Platform permissions (local only).
    if (canLocal) {
      children.add(const SizedBox(height: AppTokens.space14));
      children.add(
        _PlatformPanel(
          key: ValueKey((statusStore, statusStore.sessionRevision)),
          permissionCheck: widget.permissionCheck,
          current: current,
          statusStore: statusStore,
          daemonReachable: statusStore.daemonReachable,
          daemonBusy: statusStore.daemonBusy,
        ),
      );
    }

    // 4. Protocol / MTU + critical tasks (require a snapshot).
    if (current != null) {
      children.add(const SizedBox(height: AppTokens.space14));
      children.add(_ProtocolMtuPanel(snapshot: current));
      children.add(const SizedBox(height: AppTokens.space14));
      children.add(_TaskPanel(snapshot: current));
    }

    // 5. Logs (local only).
    if (_capabilities.canOpenLocalLogs) {
      children.add(const SizedBox(height: AppTokens.space14));
      children.add(
        _RecentLogsPanel(
          logPreviewLoader: widget.logPreviewLoader,
          openLogs: widget.openLogs,
        ),
      );
    }

    // 6. Support tools: copy diagnostics summary (kept, but demoted here).
    if (showSupportTools) {
      children.add(const SizedBox(height: AppTokens.space14));
      children.add(_SupportTools(statusStore: statusStore));
    }

    // 7. Raw JSON stays the lowest-level disclosure.
    children.add(const SizedBox(height: AppTokens.space14));
    children.add(_RawJson(statusStore: statusStore, snapshot: snapshot));
    return children;
  }
}
