part of '../settings_page.dart';

/// Field feedback belongs to the draft; the store validates persisted values.
extension _SettingsDraftValidation on _SettingsPageState {
  List<TextEditingController> _categoryControllers(SettingsCategory category) =>
      switch (category) {
        SettingsCategory.appearance || SettingsCategory.about => const [],
        SettingsCategory.general => [_deviceNameController],
        SettingsCategory.accountNetwork => [
          _controlServerController,
          _networkIdController,
          _virtualIpController,
        ],
        SettingsCategory.advancedNetwork => [
          _mtuController,
          _overlayCidrController,
          _udpBindController,
          _udpAdvertiseController,
        ],
        SettingsCategory.developer => [_diagnosticsUrlController],
      };

  bool _validateCategory(SettingsCategory category, AppStrings strings) {
    final errors = <TextEditingController, String>{};
    switch (category) {
      case SettingsCategory.general:
        if (_deviceNameController.text.trim().isEmpty) {
          errors[_deviceNameController] =
              strings.settingsDeviceNameRequiredDraft;
        }
      case SettingsCategory.accountNetwork:
        try {
          final server = normalizeControlServer(_controlServerController.text);
          final current = widget.settingsStore.settings;
          if (server.isEmpty) {
            errors[_controlServerController] =
                strings.settingsServerUrlInvalidDraft;
          } else if (_authTokenController.text.trim().isEmpty &&
              current.authToken.trim().isNotEmpty &&
              server != normalizeControlServer(current.controlServer)) {
            errors[_controlServerController] =
                strings.settingsServerCredentialNeededDraft;
          }
        } on FormatException {
          errors[_controlServerController] =
              strings.settingsServerUrlInvalidDraft;
        }
        if (_networkIdController.text.trim().isEmpty) {
          errors[_networkIdController] = strings.settingsNetworkIdRequiredDraft;
        }
        final ip = _virtualIpController.text.trim();
        if (ip.isNotEmpty && !_draftIpv4Valid(ip)) {
          errors[_virtualIpController] = strings.settingsVirtualIpInvalidDraft;
        }
      case SettingsCategory.advancedNetwork:
        final mtuText = _mtuController.text.trim();
        final mtu = int.tryParse(mtuText);
        if (!RegExp(r'^\d+$').hasMatch(mtuText) ||
            mtu == null ||
            mtu < 576 ||
            mtu > 65535) {
          errors[_mtuController] = strings.settingsMtuInvalidDraft;
        }
        final cidr = _overlayCidrController.text.trim().split('/');
        final prefix = cidr.length == 2 ? int.tryParse(cidr[1]) : null;
        if (cidr.length != 2 ||
            !_draftIpv4Valid(cidr[0]) ||
            prefix == null ||
            prefix < 0 ||
            prefix > 32) {
          errors[_overlayCidrController] =
              strings.settingsOverlayCidrInvalidDraft;
        }
        if (!_draftSocketValid(_udpBindController.text, allowPortZero: true)) {
          errors[_udpBindController] = strings.settingsUdpBindInvalidDraft;
        }
        final advertise = _udpAdvertiseController.text.trim();
        if (advertise.isNotEmpty &&
            (!_draftSocketValid(advertise, allowPortZero: false) ||
                advertise.startsWith('0.0.0.0:') ||
                advertise.startsWith('[::]:'))) {
          errors[_udpAdvertiseController] =
              strings.settingsUdpAdvertiseInvalidDraft;
        }
      case SettingsCategory.appearance:
      case SettingsCategory.about:
      case SettingsCategory.developer:
        // Keep localized Diagnostics URL validation and running-daemon guard.
        break;
    }
    _updateState(() {
      for (final controller in _categoryControllers(category)) {
        _fieldErrors.remove(controller);
      }
      _fieldErrors.addAll(errors);
    });
    if (errors.isNotEmpty) {
      _focusFor(errors.keys.first).requestFocus();
      return false;
    }
    return true;
  }
}

bool _draftIpv4Valid(String value) {
  final parts = value.split('.');
  return parts.length == 4 &&
      parts.every((part) {
        final number = int.tryParse(part);
        return RegExp(r'^\d{1,3}$').hasMatch(part) &&
            number != null &&
            number >= 0 &&
            number <= 255;
      });
}

bool _draftSocketValid(String raw, {required bool allowPortZero}) {
  final value = raw.trim();
  final bracket = value.startsWith('[');
  final hostEnd = bracket ? value.indexOf(']') : value.lastIndexOf(':');
  if (hostEnd < 1) return false;
  final portStart = bracket ? hostEnd + 2 : hostEnd + 1;
  if (bracket && (hostEnd + 1 >= value.length || value[hostEnd + 1] != ':')) {
    return false;
  }
  final host = value.substring(bracket ? 1 : 0, hostEnd);
  final portText = value.substring(portStart);
  final port = int.tryParse(portText);
  // Match the store's supported literal IPv4 / IPv6 socket representation.
  return (_draftIpv4Valid(host) || (bracket && host.contains(':'))) &&
      RegExp(r'^\d+$').hasMatch(portText) &&
      port != null &&
      port >= (allowPortZero ? 0 : 1) &&
      port <= 65535;
}
