import 'dart:async';

import 'package:flutter/material.dart';

import '../../app/p2wlan_colors.dart';
import '../../shared/widgets/app_motion.dart';
import '../../shared/widgets/desktop_icon.dart';
import '../nodes/nodes/device_modal.dart';
import '../../core/api/wake_api.dart';
import '../../core/models/diagnostics_models.dart';
import '../../core/rooms/room_profiles.dart';
import '../../core/state/settings_store.dart';
import 'wake_option_row.dart';
import 'wake_strings.dart';

Future<void> showWakeDialog(
  BuildContext context, {
  required SettingsStore settingsStore,
  required WakeStrings strings,
  required WakeTarget target,
}) => showDialog<void>(
  context: context,
  animationStyle: AppMotion.dialogStyleOf(context),
  builder: (_) => WakeDialog(
    settingsStore: settingsStore,
    strings: strings,
    target: target,
  ),
);

class WakeDialog extends StatefulWidget {
  const WakeDialog({
    super.key,
    required this.settingsStore,
    required this.strings,
    required this.target,
    this.api,
  });

  final SettingsStore settingsStore;
  final WakeStrings strings;
  final WakeTarget target;
  final WakeApi? api;

  @override
  State<WakeDialog> createState() => _WakeDialogState();
}

class _WakeDialogState extends State<WakeDialog> {
  late final AppSettings _settings;
  late final String _sessionKey;
  late final String _networkId;
  late final WakeApi _api;
  WakeStatus? _status;
  WakeJob? _job;
  Timer? _poll;
  Timer? _deadline;
  String? _error;
  String? _jobAgent;
  bool _trackingExisting = false;
  bool _busy = true;
  bool _pickingAgent = false;
  bool _timedOut = false;
  bool _valid = true;

  WakeStrings get _s => widget.strings;
  bool get _live => mounted && _valid;
  String? get _preferredAgent =>
      widget.settingsStore.wakeAgent(widget.target.id);

  @override
  void initState() {
    super.initState();
    _settings = widget.settingsStore.settings;
    _sessionKey = accountSessionKey(_settings);
    _networkId = _settings.networkId;
    _api =
        widget.api ??
        WakeApi(server: _settings.controlServer, token: _settings.authToken);
    widget.settingsStore.addListener(_settingsChanged);
    unawaited(_load());
  }

  void _settingsChanged() {
    if (!_valid) return;
    final next = widget.settingsStore.settings;
    final sameAccount = accountSessionKey(next) == _sessionKey;
    final sameNetwork = next.networkId == _networkId;
    if (sameAccount && sameNetwork) return;
    _stopPolling();
    _api.close();
    setState(() {
      _valid = false;
      _busy = false;
      _status = null;
      _job = null;
      _jobAgent = null;
      _trackingExisting = false;
      _timedOut = false;
      _error = sameAccount ? 'context_changed' : 'auth_expired';
    });
  }

  @override
  void dispose() {
    widget.settingsStore.removeListener(_settingsChanged);
    _stopPolling();
    if (_valid) _api.close();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _busy = true;
      _error = null;
      _status = null;
      _timedOut = false;
      _job = null;
      _jobAgent = null;
      _trackingExisting = false;
    });
    try {
      final status = await _api.status(widget.target);
      if (_live) setState(() => _status = status);
    } on WakeApiException catch (error) {
      if (_live) setState(() => _error = error.code);
    } finally {
      if (_live) setState(() => _busy = false);
    }
  }

  WakeAgent? get _chosenAgent {
    final agents = _status?.agents ?? const <WakeAgent>[];
    if (agents.length == 1) return agents.single;
    for (final preferred in [_preferredAgent, _status?.preferredAgentId]) {
      for (final agent in agents) {
        if (agent.id == preferred) return agent;
      }
    }
    return null;
  }

  Future<WakeAgent?> _pickAgent(List<WakeAgent> agents) {
    final nameCounts = <String, int>{};
    for (final agent in agents) {
      nameCounts.update(agent.name, (count) => count + 1, ifAbsent: () => 1);
    }
    final preferredId = _chosenAgent?.id;
    return showDialog<WakeAgent>(
      context: context,
      animationStyle: AppMotion.dialogStyleOf(context),
      builder: (dialogContext) => DeviceModalFrame(
        title: _s.chooseAgent,
        closeTooltip: _s.close,
        onClose: () => Navigator.pop(dialogContext),
        width: 434,
        contentMaxWidth: 374,
        actions: [
          Builder(
            builder: (context) => TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              style: deviceSoftButtonStyle(context),
              child: Text(_s.cancel),
            ),
          ),
        ],
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Builder(
              builder: (context) => Text(
                _s.sameLan,
                style: TextStyle(
                  fontSize: 13,
                  height: 1.55,
                  color: P2WlanColors.of(context).textMuted,
                ),
              ),
            ),
            const SizedBox(height: 12),
            for (final agent in agents)
              WakeOptionRow(
                rowKey: Key('wake-agent-${agent.id}'),
                leadingIcon: 'monitor',
                title: agent.name.isEmpty ? agent.id : agent.name,
                subtitle:
                    agent.name.isNotEmpty && (nameCounts[agent.name] ?? 0) > 1
                    ? agent.id
                    : null,
                selected: agent.id == preferredId,
                trailing: agent.id == preferredId
                    ? DesktopIcon(
                        'status-check',
                        color: P2WlanColors.of(dialogContext).successText,
                      )
                    : null,
                onTap: () => Navigator.pop(dialogContext, agent),
              ),
          ],
        ),
      ),
    );
  }

  Future<void> _trigger({bool choose = false}) async {
    final status = _status;
    if (!_live ||
        _busy ||
        _pickingAgent ||
        _deadline != null ||
        status == null ||
        status.availability != WakeAvailability.ready) {
      return;
    }
    var agent = choose ? null : _chosenAgent;
    if (agent == null) {
      setState(() => _pickingAgent = true);
      try {
        agent = await _pickAgent(status.agents);
      } finally {
        if (_live) setState(() => _pickingAgent = false);
      }
    }
    if (!_live || agent == null) return;
    setState(() {
      _busy = true;
      _error = null;
      _job = null;
      _jobAgent = null;
      _trackingExisting = false;
      _timedOut = false;
    });
    try {
      final job = await _api.trigger(widget.target, agentId: agent.id);
      if (!_live) return;
      final assigned = job.agentId ?? agent.id;
      final trackedExisting = assigned != agent.id;
      final assignedName = _agentName(status.agents, assigned);
      setState(() {
        _job = job;
        _jobAgent = assignedName;
        _trackingExisting = trackedExisting;
      });
      unawaited(_remember(assigned));
      if (_terminal(job)) return;
      _deadline = Timer(const Duration(seconds: 120), () {
        _stopPolling();
        if (_live) setState(() => _timedOut = true);
      });
      _schedulePoll();
    } on WakeApiException catch (error) {
      if (!_live) return;
      setState(() {
        _error = error.code;
        if (error.code == 'already_online') {
          _status = const WakeStatus(online: true, hasMac: true, agents: []);
        } else if (error.agents case final agents?) {
          _status = WakeStatus(
            online: false,
            hasMac: true,
            agents: agents,
            preferredAgentId: status.preferredAgentId,
          );
        }
      });
    } finally {
      if (_live) setState(() => _busy = false);
    }
  }

  String _agentName(List<WakeAgent> agents, String id) {
    for (final agent in agents) {
      if (agent.id == id && agent.name.isNotEmpty) return agent.name;
    }
    return id;
  }

  Future<void> _remember(String agentId) async {
    try {
      await widget.settingsStore.rememberWakeAgent(widget.target.id, agentId);
    } catch (_) {
      // Saving a preference cannot change the outcome of an accepted task.
    }
  }

  bool _terminal(WakeJob job) =>
      job.state == WakeJobState.failed ||
      job.state == WakeJobState.expired ||
      widget.target.manual && job.state == WakeJobState.sent;

  void _schedulePoll() {
    _poll = Timer(const Duration(seconds: 3), _pollOnce);
  }

  void _stopPolling() {
    _poll?.cancel();
    _deadline?.cancel();
    _deadline = null;
  }

  Future<void> _pollOnce() async {
    final deadline = _deadline;
    final lastJob = _job;
    if (!_live || deadline == null || lastJob == null) return;
    bool active() => _live && identical(_deadline, deadline);
    try {
      if (!widget.target.manual) {
        final status = await _api.status(widget.target);
        if (!active()) return;
        setState(() => _status = status);
        if (status.online) {
          setState(_stopPolling);
          return;
        }
      }
      if (lastJob.state != WakeJobState.sent) {
        final job = await _api.job(lastJob.id);
        if (!active()) return;
        setState(() => _job = job);
        if (_terminal(job)) {
          setState(_stopPolling);
          return;
        }
      }
    } on WakeApiException catch (error) {
      if (!active()) return;
      if (const {
        'auth_expired',
        'wake_not_found',
        'target_blocked',
      }.contains(error.code)) {
        setState(() {
          _stopPolling();
          _error = error.code;
        });
        return;
      }
    }
    if (active()) _schedulePoll();
  }

  @override
  Widget build(BuildContext context) {
    final availability = _status?.availability;
    final canSend =
        _live &&
        _error == null &&
        !_busy &&
        _deadline == null &&
        !_timedOut &&
        _job == null &&
        widget.target.enabled &&
        availability == WakeAvailability.ready;
    final showPowerHint =
        canSend && _status != null && availability == WakeAvailability.ready;
    final statusText = switch ((_error, _timedOut, availability, _job, _busy)) {
      (final error?, _, _, _, _) => _s.error(error),
      (_, true, _, _, _) =>
        widget.target.manual ? _s.manualTimedOut : _s.timedOut,
      (_, _, WakeAvailability.online, _, _) => _s.availability(
        WakeAvailability.online,
      ),
      (_, _, _, final job?, _) => _s.job(job, manual: widget.target.manual),
      (_, _, _, _, true) => _status == null ? _s.loading : _s.submitting,
      (_, _, final value?, _, _) =>
        widget.target.enabled ? _s.availability(value) : _s.disabled,
      _ => _s.loading,
    };
    final theme = Theme.of(context);
    final colors = P2WlanColors.of(context);
    final (statusIcon, statusColor) = switch ((
      _error,
      _timedOut,
      availability,
      _job?.state,
      _busy,
      _deadline != null,
    )) {
      ('already_online', _, _, _, _, _) => ('status-check', colors.successText),
      (String(), _, _, _, _, _) => ('status-info', colors.warningText),
      (_, true, _, _, _, _) => ('clock', colors.warningText),
      (_, _, WakeAvailability.online, _, _, _) => (
        'status-check',
        colors.successText,
      ),
      (_, _, _, WakeJobState.failed || WakeJobState.expired, _, _) => (
        'status-alert',
        colors.warningText,
      ),
      (_, _, _, _, true, _) ||
      (_, _, _, _, _, true) => ('clock', colors.progress),
      (_, _, _, WakeJobState.sent, _, _) => (
        'arrow-right',
        colors.textSecondary,
      ),
      (_, _, WakeAvailability.ready, _, _, _) when widget.target.enabled => (
        'power',
        colors.textPrimary,
      ),
      _ => ('status-info', colors.textSecondary),
    };
    final agent = _chosenAgent;
    final agents = _status?.agents ?? const <WakeAgent>[];
    final targetName = widget.target.name.trim().isEmpty
        ? widget.target.id
        : widget.target.name;
    final agentName = agent != null
        ? (agent.name.isEmpty ? agent.id : agent.name)
        : '—';
    final textTheme = theme.textTheme;
    final descStyle = TextStyle(
      fontSize: 13,
      height: 1.55,
      color: colors.textMuted,
    );
    return DeviceModalFrame(
      title: _s.title,
      closeTooltip: _s.close,
      onClose: () => Navigator.of(context).pop(),
      width: 434,
      contentMaxWidth: 374,
      actions: [
        Builder(
          builder: (context) => TextButton(
            onPressed: () => Navigator.of(context).pop(),
            style: deviceSoftButtonStyle(context),
            child: Text(_pickingAgent ? _s.close : _s.cancel),
          ),
        ),
        if (canSend)
          Builder(
            builder: (context) => FilledButton(
              onPressed: _pickingAgent ? null : _trigger,
              style: devicePrimaryButtonStyle(context),
              child: Text(_s.confirm),
            ),
          )
        else if (_live)
          Builder(
            builder: (context) => OutlinedButton(
              onPressed: _busy || _deadline != null ? null : _load,
              style:
                  OutlinedButton.styleFrom(
                    foregroundColor: colors.textPrimary,
                    backgroundColor: colors.surfaceMuted,
                    minimumSize: const Size(0, 36),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 8,
                    ),
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    visualDensity: VisualDensity.compact,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(9),
                    ),
                    textStyle: Theme.of(context).textTheme.bodySmall
                        ?.copyWith(fontSize: 13, fontWeight: FontWeight.w500),
                  ).copyWith(
                    // Keep the soft borderless resting surface while restoring the
                    // keyboard-only focus ring that BorderSide.none overrode.
                    side: WidgetStateProperty.resolveWith(
                      (states) =>
                          states.contains(WidgetState.focused) &&
                              !states.contains(WidgetState.disabled)
                          ? BorderSide(color: colors.focus, width: 2)
                          : BorderSide.none,
                    ),
                  ),
              child: Text(_s.refresh),
            ),
          ),
      ],
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(_s.description, style: descStyle),
          const SizedBox(height: 16),
          DeviceFieldLabel(_s.targetDevice),
          DeviceReadOnlyField(
            value: Text(
              targetName,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 14,
                height: 1.3,
                color: colors.textPrimary,
              ),
            ),
          ),
          if (canSend) ...[
            const SizedBox(height: 16),
            DeviceFieldLabel(_s.wakeAgentLabel),
            DeviceReadOnlyField(
              value: Row(
                children: [
                  Flexible(
                    child: Text(
                      agentName,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 14,
                        height: 1.3,
                        color: colors.textPrimary,
                      ),
                    ),
                  ),
                  if (agent != null) ...[
                    const SizedBox(width: 10),
                    Text(
                      '·',
                      style: TextStyle(fontSize: 13, color: colors.textMuted),
                    ),
                    const SizedBox(width: 10),
                    Text(
                      _s.agentOnline,
                      style: TextStyle(
                        fontSize: 14,
                        height: 1.3,
                        color: colors.textPrimary,
                      ),
                    ),
                  ],
                ],
              ),
              trailing: agents.length > 1
                  ? DesktopIcon(
                      'chevron-down',
                      size: 16,
                      color: colors.textMuted,
                    )
                  : null,
            ),
          ],
          const SizedBox(height: 14),
          Text(_s.note, style: descStyle),
          if (canSend) ...[
            const SizedBox(height: 6),
            Text(_s.sameLan, style: descStyle),
          ],
          const SizedBox(height: 14),
          Semantics(
            liveRegion: true,
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.only(top: 1),
                  child: DesktopIcon(statusIcon, color: statusColor, size: 18),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    statusText,
                    style: textTheme.bodyMedium?.copyWith(
                      fontSize: 13,
                      height: 1.45,
                      color: colors.textPrimary,
                    ),
                  ),
                ),
              ],
            ),
          ),
          if (showPowerHint)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(
                _s.powerUnknownHint,
                style: descStyle.copyWith(fontSize: 12),
              ),
            ),
          if (_jobAgent case final assigned?)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text(
                _s.assignedAgent(assigned),
                style: descStyle.copyWith(fontSize: 12),
              ),
            ),
          if (_live && _trackingExisting)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(
                _s.existingJob,
                style: descStyle.copyWith(fontSize: 12),
              ),
            ),
          if (canSend && agents.length > 1 && _chosenAgent != null) ...[
            const SizedBox(height: 8),
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: TextButton(
                onPressed: _pickingAgent ? null : () => _trigger(choose: true),
                style: TextButton.styleFrom(
                  padding: EdgeInsets.zero,
                  minimumSize: const Size(0, 32),
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  visualDensity: VisualDensity.compact,
                  foregroundColor: theme.colorScheme.primary,
                ),
                child: Text(_s.chooseAndWake),
              ),
            ),
          ],
        ],
      ),
    );
  }
}
