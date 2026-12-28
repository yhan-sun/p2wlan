part of '../settings_page.dart';

/// Advanced Network: real technical fields, lightly grouped (virtual network /
/// UDP / relay). Only reachable when the device can act as a local VPN node.
class _AdvancedNetworkSection extends StatelessWidget {
  const _AdvancedNetworkSection({required this.state, required this.strings});

  final _SettingsPageState state;
  final AppStrings strings;

  @override
  Widget build(BuildContext context) {
    final saving = state._saving;
    final daemonBusy = state.widget.statusStore.daemonBusy;
    final desktop = _usesDesktopSettings(context);
    final gap = SizedBox(height: desktop ? 8 : 16);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _SettingsGroup(
          title: strings.virtualNetwork,
          children: [
            _SettingsField(
              controller: state._tunInterfaceController,
              label: strings.interfaceName,
              helper: strings.interfaceNameHelper,
              textInputAction: TextInputAction.next,
            ),
            gap,
            _SettingsField(
              controller: state._mtuController,
              focusNode: state._focusFor(state._mtuController),
              errorText: state._fieldErrorText(state._mtuController, strings),
              onChanged: (_) => state._clearFieldError(state._mtuController),
              label: strings.mtu,
              helper: strings.mtuHelper,
              keyboardType: TextInputType.number,
              textInputAction: TextInputAction.next,
            ),
            Padding(
              padding: EdgeInsets.only(left: desktop ? 10 : 0),
              child: Align(
                alignment: Alignment.centerLeft,
                child: TextButton(
                  key: const ValueKey('settings-mtu-default'),
                  onPressed: saving
                      ? null
                      : () {
                          state._mtuController.text = defaultMtu.toString();
                          state._clearFieldError(state._mtuController);
                        },
                  child: Text(strings.settingsUseDefaultMtu(defaultMtu)),
                ),
              ),
            ),
            gap,
            _SettingsField(
              controller: state._overlayCidrController,
              focusNode: state._focusFor(state._overlayCidrController),
              errorText: state._fieldErrorText(
                state._overlayCidrController,
                strings,
              ),
              onChanged: (_) =>
                  state._clearFieldError(state._overlayCidrController),
              label: strings.overlayCidr,
              helper: strings.overlayCidrHelper,
              textInputAction: TextInputAction.next,
            ),
            gap,
          ],
        ),
        if (state._capabilities.canConfigureTransportOverrides)
          _DesktopTransportSection(
            state: state,
            strings: strings,
            enabled: !saving && !daemonBusy,
          ),
        _SettingsGroup(
          title: strings.udpSubsection,
          children: [
            _SettingsField(
              controller: state._udpBindController,
              focusNode: state._focusFor(state._udpBindController),
              errorText: state._fieldErrorText(
                state._udpBindController,
                strings,
              ),
              onChanged: (_) =>
                  state._clearFieldError(state._udpBindController),
              label: strings.udpBind,
              helper: strings.udpBindHelper,
              textInputAction: TextInputAction.next,
            ),
            gap,
            _SettingsField(
              controller: state._udpAdvertiseController,
              focusNode: state._focusFor(state._udpAdvertiseController),
              errorText: state._fieldErrorText(
                state._udpAdvertiseController,
                strings,
              ),
              onChanged: (_) =>
                  state._clearFieldError(state._udpAdvertiseController),
              label: strings.udpAdvertise,
              helper: strings.udpAdvertiseHelper,
              textInputAction: TextInputAction.next,
            ),
            gap,
            _PreferenceRow(
              label: strings.socketPool,
              labelTooltip: desktop ? strings.socketPoolHelper : null,
              subtitle: desktop ? null : strings.socketPoolHelper,
              trailing: AppSelect<String>(
                width: 248,
                key: const ValueKey('settings-socket-pool-select'),
                menuTitle: strings.socketPool,
                value: state._socketPool,
                options: [
                  AppSelectOption(value: 'off', label: strings.socketPoolOff),
                  AppSelectOption(value: '2', label: strings.socketPool2),
                  AppSelectOption(value: '3', label: strings.socketPool3),
                  AppSelectOption(value: '4', label: strings.socketPool4),
                ],
                onChanged: saving || daemonBusy
                    ? null
                    : (value) =>
                          state._updateState(() => state._socketPool = value),
              ),
            ),
            gap,
          ],
        ),
        _SettingsGroup(
          title: strings.relaySubsection,
          children: [
            _SettingsField(
              controller: state._relayServersController,
              label: strings.relayCandidates,
              helper: strings.relayCandidatesHelper,
              textInputAction: TextInputAction.done,
              onSubmitted: saving
                  ? null
                  : (_) =>
                        state._saveCategory(SettingsCategory.advancedNetwork),
            ),
          ],
        ),
      ],
    );
  }
}

/// These preferences are optional launch overrides, not a claim of the
/// running daemon's current profile; inherit preserves native CLI edits.
class _DesktopTransportSection extends StatelessWidget {
  const _DesktopTransportSection({
    required this.state,
    required this.strings,
    required this.enabled,
  });

  final _SettingsPageState state;
  final AppStrings strings;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    final current = state._desktopTransportOverrides;
    final desktop = _usesDesktopSettings(context);
    final largeText = MediaQuery.textScalerOf(context).scale(13) > 18;
    final gap = SizedBox(height: desktop ? 6 : 12);
    return _SettingsGroup(
      title: strings.transportOverridesTitle,
      titleTooltip: desktop ? strings.transportOverridesDescription : null,
      children: [
        if (!desktop) ...[
          Text(
            strings.transportOverridesDescription,
            style: Theme.of(context).textTheme.bodySmall?.copyWith(
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 12),
        ],
        _PreferenceRow(
          label: strings.transportFec,
          labelTooltip: desktop ? strings.transportFecHelper : null,
          subtitle: desktop ? null : strings.transportFecHelper,
          trailing: AppSelect<FecOverride>(
            key: const ValueKey('settings-transport-fec'),
            width: 248,
            expanded: largeText,
            menuTitle: strings.transportFec,
            value: current.fec,
            options: [
              for (final mode in FecOverride.values)
                AppSelectOption(
                  value: mode,
                  label: switch (mode) {
                    FecOverride.inherit => strings.transportInherit,
                    FecOverride.auto => strings.transportAuto,
                    FecOverride.off => strings.transportOff,
                    FecOverride.light => strings.transportFecLight,
                    FecOverride.strong => strings.transportFecStrong,
                  },
                ),
            ],
            onChanged: enabled
                ? (value) => state._updateState(() {
                    state._desktopTransportOverrides = (
                      fec: value,
                      compression: current.compression,
                      qos: current.qos,
                    );
                  })
                : null,
          ),
        ),
        gap,
        _PreferenceRow(
          label: strings.transportCompression,
          labelTooltip: desktop ? strings.transportCompressionHelper : null,
          subtitle: desktop ? null : strings.transportCompressionHelper,
          trailing: AppSelect<CompressionOverride>(
            key: const ValueKey('settings-transport-compression'),
            width: 248,
            expanded: largeText,
            menuTitle: strings.transportCompression,
            value: current.compression,
            options: [
              for (final mode in CompressionOverride.values)
                AppSelectOption(
                  value: mode,
                  label: switch (mode) {
                    CompressionOverride.inherit => strings.transportInherit,
                    CompressionOverride.auto => strings.transportAuto,
                    CompressionOverride.off => strings.transportOff,
                  },
                ),
            ],
            onChanged: enabled
                ? (value) => state._updateState(() {
                    state._desktopTransportOverrides = (
                      fec: current.fec,
                      compression: value,
                      qos: current.qos,
                    );
                  })
                : null,
          ),
        ),
        gap,
        _PreferenceRow(
          label: strings.transportQos,
          labelTooltip: desktop ? strings.transportQosHelper : null,
          subtitle: desktop ? null : strings.transportQosHelper,
          trailing: AppSelect<QosOverride>(
            key: const ValueKey('settings-transport-qos'),
            width: 248,
            expanded: largeText,
            menuTitle: strings.transportQos,
            value: current.qos,
            options: [
              for (final mode in QosOverride.values)
                AppSelectOption(
                  value: mode,
                  label: switch (mode) {
                    QosOverride.inherit => strings.transportInherit,
                    QosOverride.enabled => strings.transportOn,
                    QosOverride.disabled => strings.transportOff,
                  },
                ),
            ],
            onChanged: enabled
                ? (value) => state._updateState(() {
                    state._desktopTransportOverrides = (
                      fec: current.fec,
                      compression: current.compression,
                      qos: value,
                    );
                  })
                : null,
          ),
        ),
      ],
    );
  }
}
