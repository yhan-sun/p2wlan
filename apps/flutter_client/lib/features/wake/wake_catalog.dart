import 'dart:async';

import 'package:flutter/material.dart';

import '../../app/app_tokens.dart';
import '../../app/p2wlan_colors.dart';
import '../../core/api/wake_api.dart';
import '../../core/models/diagnostics_models.dart';
import '../../core/rooms/room_profiles.dart';
import '../../core/state/settings_store.dart';
import '../../shared/widgets/app_motion.dart';
import '../../shared/widgets/desktop_icon.dart';
import '../nodes/nodes/device_modal.dart';
import 'wake_dialog.dart';
import 'wake_option_row.dart';
import 'wake_strings.dart';

Future<void> showWakeCatalog(
  BuildContext context, {
  required SettingsStore settingsStore,
  required WakeStrings strings,
  required String networkId,
  bool includeDevices = false,
  WakeApi? api,
}) => showDialog<void>(
  context: context,
  animationStyle: AppMotion.dialogStyleOf(context),
  builder: (_) => _WakeCatalog(
    settingsStore: settingsStore,
    strings: strings,
    networkId: networkId,
    includeDevices: includeDevices,
    api: api,
  ),
);

class _WakeCatalog extends StatefulWidget {
  const _WakeCatalog({
    required this.settingsStore,
    required this.strings,
    required this.networkId,
    required this.includeDevices,
    this.api,
  });

  final SettingsStore settingsStore;
  final WakeStrings strings;
  final String networkId;
  final bool includeDevices;
  final WakeApi? api;

  @override
  State<_WakeCatalog> createState() => _WakeCatalogState();
}

class _WakeCatalogState extends State<_WakeCatalog> {
  late final AppSettings _settings;
  late final String _sessionKey;
  late final String _networkId;
  late final WakeApi _api;
  bool _valid = true;
  bool _busy = true;
  String? _error;
  List<WakeTarget> _devices = const [];
  List<WakeTarget> _manual = const [];

  WakeStrings get _s => widget.strings;
  bool get _live => mounted && _valid;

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
    _api.close();
    setState(() {
      _valid = false;
      _busy = false;
      _devices = [];
      _manual = [];
      _error = sameAccount ? 'context_changed' : 'auth_expired';
    });
  }

  @override
  void dispose() {
    widget.settingsStore.removeListener(_settingsChanged);
    if (_valid) _api.close();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final lists = await Future.wait([
        if (widget.includeDevices) _api.devices(widget.networkId),
        _api.manualTargets(widget.networkId),
      ]);
      if (!_live) return;
      setState(() {
        _devices = widget.includeDevices ? lists.first : const [];
        _manual = lists.last;
      });
    } on WakeApiException catch (error) {
      if (_live) setState(() => _error = error.code);
    } finally {
      if (_live) setState(() => _busy = false);
    }
  }

  Future<void> _edit([WakeTarget? target]) async {
    final data = await showDialog<({String name, String? mac, bool? enabled})>(
      context: context,
      animationStyle: AppMotion.dialogStyleOf(context),
      builder: (_) => _TargetEditor(strings: _s, target: target),
    );
    if (!_live || data == null) return;
    await _change(
      () => _api.saveManualTarget(
        widget.networkId,
        targetId: target?.id,
        name: data.name,
        mac: data.mac,
        enabled: data.enabled,
      ),
    );
  }

  Future<void> _remove(WakeTarget target) async {
    final colors = P2WlanColors.of(context);
    final confirmed = await showDialog<bool>(
      context: context,
      animationStyle: AppMotion.dialogStyleOf(context),
      builder: (dialogContext) => DeviceModalFrame(
        title: _s.remove,
        closeTooltip: _s.close,
        onClose: () => Navigator.pop(dialogContext, false),
        actions: [
          deviceSoftAction(
            label: _s.cancel,
            onPressed: () => Navigator.pop(dialogContext, false),
          ),
          Builder(
            builder: (context) => FilledButton(
              onPressed: () => Navigator.pop(dialogContext, true),
              style: devicePrimaryButtonStyle(context),
              child: Text(_s.remove),
            ),
          ),
        ],
        child: Text(
          _s.removeNamed(target.name),
          style: TextStyle(
            fontSize: 13,
            height: 1.5,
            color: colors.textSecondary,
          ),
        ),
      ),
    );
    if (_live && confirmed == true) {
      await _change(() => _api.removeManualTarget(target.id));
    }
  }

  Future<void> _change(Future<void> Function() change) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await change();
      if (_live) await _load();
    } on WakeApiException catch (error) {
      if (_live) {
        setState(() {
          _error = error.code;
          _busy = false;
        });
      }
    }
  }

  void _open(WakeTarget target) {
    unawaited(
      showWakeDialog(
        context,
        settingsStore: widget.settingsStore,
        strings: _s,
        target: target,
      ),
    );
  }

  Widget _sectionHeader(
    BuildContext context,
    String label,
    Key key, {
    double top = 0,
  }) => Padding(
    key: key,
    padding: EdgeInsets.fromLTRB(10, top, 10, 6),
    child: Text(
      label,
      style: TextStyle(
        fontSize: 12,
        fontWeight: FontWeight.w600,
        height: 1.3,
        letterSpacing: .2,
        color: P2WlanColors.of(context).textMuted,
      ),
    ),
  );

  Widget _emptyNote(BuildContext context, String label, Key key) => Padding(
    key: key,
    padding: const EdgeInsets.fromLTRB(10, 2, 10, 8),
    child: Text(
      label,
      style: TextStyle(
        fontSize: 13,
        height: 1.45,
        color: P2WlanColors.of(context).textMuted,
      ),
    ),
  );

  Widget _manualRow(WakeTarget target, P2WlanColors colors) => WakeOptionRow(
    rowKey: Key('wake-catalog-target-${target.id}'),
    leadingIcon: 'power',
    title: target.name,
    enabled: !_busy,
    onTap: () => _open(target),
    trailing: SizedBox(
      width: 32,
      height: 32,
      child: PopupMenuButton<String>(
        padding: EdgeInsets.zero,
        tooltip: _s.actionsLabel,
        popUpAnimationStyle: AppMotion.menuStyleOf(context),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
        color: colors.surfaceElevated,
        surfaceTintColor: Colors.transparent,
        elevation: 2,
        enabled: !_busy,
        icon: DesktopIcon('more', size: 18, color: colors.textSecondary),
        itemBuilder: (_) => [
          PopupMenuItem(value: 'edit', child: Text(_s.edit)),
          PopupMenuItem(value: 'remove', child: Text(_s.remove)),
        ],
        onSelected: (value) {
          if (value == 'edit') {
            unawaited(_edit(target));
          } else {
            unawaited(_remove(target));
          }
        },
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final colors = P2WlanColors.of(context);
    final sections = <Widget>[];
    if (_error case final error?) {
      sections.add(
        Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: Semantics(
            liveRegion: true,
            child: Text(
              _s.error(error),
              style: TextStyle(
                fontSize: 13,
                height: 1.45,
                color: colors.dangerText,
              ),
            ),
          ),
        ),
      );
    }
    if (_busy) {
      sections.add(
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 4),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(4),
            child: const LinearProgressIndicator(minHeight: 3),
          ),
        ),
      );
    }
    if (_valid && (!_busy || _devices.isNotEmpty || _manual.isNotEmpty)) {
      final showDevices =
          widget.includeDevices && (_error == null || _devices.isNotEmpty);
      final showManual =
          widget.includeDevices && (_error == null || _manual.isNotEmpty);
      if (showDevices) {
        sections.add(
          _sectionHeader(
            context,
            _s.devices,
            const Key('wake-catalog-devices-title'),
          ),
        );
        if (_devices.isEmpty) {
          sections.add(
            _emptyNote(
              context,
              _s.noDevices,
              const Key('wake-catalog-empty-devices'),
            ),
          );
        } else {
          for (final target in _devices) {
            sections.add(
              WakeOptionRow(
                rowKey: Key('wake-catalog-target-${target.id}'),
                leadingIcon: 'monitor',
                title: target.name,
                enabled: !_busy,
                onTap: () => _open(target),
                trailing: DesktopIcon(
                  'chevron-right',
                  size: 16,
                  color: colors.textMuted,
                ),
              ),
            );
          }
        }
      }
      if (widget.includeDevices && showManual) {
        sections.add(
          _sectionHeader(
            context,
            _s.manualTargets,
            const Key('wake-catalog-manual-title'),
            top: showDevices ? 14 : 0,
          ),
        );
      }
      if (_error == null && _manual.isEmpty) {
        sections.add(
          _emptyNote(
            context,
            _s.noTargets,
            const Key('wake-catalog-empty-manual'),
          ),
        );
      }
      for (final target in _manual) {
        sections.add(_manualRow(target, colors));
      }
    }
    final canAdd =
        _live &&
        !_busy &&
        !const {
          'https_required',
          'unsupported',
          'wake_forbidden',
          'auth_expired',
          'context_changed',
        }.contains(_error);
    return DeviceModalFrame(
      title: widget.includeDevices ? _s.title : _s.manualTargets,
      closeTooltip: _s.close,
      onClose: () => Navigator.pop(context),
      actions: [
        deviceSoftAction(
          label: _s.close,
          onPressed: () => Navigator.pop(context),
        ),
        if (_live && !_busy && _error != null)
          deviceSoftAction(label: _s.refresh, onPressed: _load),
        if (canAdd)
          devicePrimaryAction(label: _s.add, onPressed: () => _edit()),
      ],
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: sections,
      ),
    );
  }
}

class _TargetEditor extends StatefulWidget {
  const _TargetEditor({required this.strings, this.target});

  final WakeStrings strings;
  final WakeTarget? target;

  @override
  State<_TargetEditor> createState() => _TargetEditorState();
}

class _TargetEditorState extends State<_TargetEditor> {
  final _form = GlobalKey<FormState>();
  String _name = '';
  String? _mac;
  late bool _enabled = widget.target?.enabled ?? true;

  void _save() {
    final form = _form.currentState;
    if (form == null || !form.validate()) return;
    form.save();
    Navigator.pop(context, (
      name: _name,
      mac: _mac,
      enabled: widget.target == null ? null : _enabled,
    ));
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.strings;
    final colors = P2WlanColors.of(context);
    return DeviceModalFrame(
      title: widget.target == null ? s.add : s.edit,
      closeTooltip: s.close,
      onClose: () => Navigator.pop(context),
      actions: [
        deviceSoftAction(
          label: s.cancel,
          onPressed: () => Navigator.pop(context),
        ),
        devicePrimaryAction(label: s.save, onPressed: _save),
      ],
      child: Form(
        key: _form,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            DeviceFieldLabel(s.name),
            TextFormField(
              initialValue: widget.target?.name,
              decoration: deviceInputDecoration(context)
                  .copyWith(counterText: ''),
              maxLength: 64,
              validator: (value) {
                final name = value?.trim() ?? '';
                return name.isEmpty ||
                        name.runes.length > 64 ||
                        RegExp(r'[\x00-\x1f\x7f-\x9f]').hasMatch(name)
                    ? s.invalidName
                    : null;
              },
              onSaved: (value) => _name = value?.trim() ?? '',
            ),
            const SizedBox(height: AppTokens.space12),
            DeviceFieldLabel(s.mac),
            TextFormField(
              decoration: deviceInputDecoration(
                context,
                helperText: widget.target == null ? null : s.keepMac,
              ).copyWith(counterText: ''),
              autocorrect: false,
              enableSuggestions: false,
              maxLength: 17,
              validator: (value) {
                final raw = value?.trim() ?? '';
                if (raw.isEmpty && widget.target != null) return null;
                return _normalizeMac(raw) == null ? s.invalidMac : null;
              },
              onSaved: (value) => _mac = _normalizeMac(value?.trim() ?? ''),
            ),
            if (widget.target != null) ...[
              const SizedBox(height: AppTokens.space4),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(8),
                ),
                title: Text(
                  s.enableTarget,
                  style: TextStyle(fontSize: 13, color: colors.textPrimary),
                ),
                value: _enabled,
                onChanged: (value) => setState(() => _enabled = value),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

String? _normalizeMac(String input) {
  if (!RegExp(r'^(?:[0-9a-fA-F]{2}[:-]){5}[0-9a-fA-F]{2}$').hasMatch(input)) {
    return null;
  }
  final mac = input.replaceAll('-', ':').toLowerCase();
  final firstByte = int.parse(mac.substring(0, 2), radix: 16);
  if (firstByte.isOdd || mac == '00:00:00:00:00:00') return null;
  return mac;
}
