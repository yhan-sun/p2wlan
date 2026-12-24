import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';

import '../../app/p2wlan_colors.dart';

/// Typed index of locally packaged IconPark line icons.
///
/// Keys are the names used by [DesktopIcon]; values are the bundled SVG file
/// basenames. `test/ui05_design_system_test.dart` verifies every packaged file
/// is indexed and every literal call site resolves, so a renamed asset fails
/// tests instead of silently rendering an empty slot.
abstract final class DesktopIcons {
  static const Map<String, String> assetNames = {
    'activity': 'activity',
    'arrow-down': 'arrow-down',
    'arrow-right': 'arrow-right',
    'arrow-up-down': 'arrow-up-down',
    'arrow-up': 'arrow-up',
    'chevron-down': 'chevron-down',
    'chevron-right': 'chevron-right',
    'clock': 'clock',
    'copy': 'copy',
    'gamepad': 'gamepad',
    'globe': 'globe',
    'home': 'home',
    'infinity': 'infinity',
    'keyboard': 'keyboard',
    'laptop': 'laptop',
    'layers': 'layers',
    'link': 'link',
    'log-in': 'log-in',
    'monitor': 'monitor',
    'monitor-local': 'monitor-local',
    'more': 'more',
    'nav-devices': 'nav-devices',
    'nav-diagnostics': 'nav-diagnostics',
    'nav-networks': 'nav-networks',
    'nav-overview': 'nav-overview',
    'nav-settings': 'nav-settings',
    'network': 'network',
    'path-direct': 'path-direct',
    'path-probing': 'path-probing',
    'path-relay': 'path-relay',
    'path-unavailable': 'path-unavailable',
    'pencil': 'pencil',
    'plus': 'plus',
    'power': 'power',
    'refresh': 'refresh',
    'search': 'search',
    'server': 'server',
    'settings': 'settings',
    'shield': 'shield',
    'sliders': 'sliders',
    'smartphone': 'smartphone',
    'status-alert': 'status-alert',
    'status-check': 'status-check',
    'status-info': 'status-info',
    'users': 'users',
  };

  /// Size-dependent aliases kept for legacy call sites.
  static String? assetFor(String name, {double? size}) {
    final asset = switch ((name, size)) {
      ('monitor', 23.0) => 'monitor-local',
      ('chevron-right', 14.0) => 'chevron-right-muted',
      _ => assetNames[name],
    };
    return asset;
  }

  static bool hasAsset(String name, {double? size}) =>
      assetFor(name, size: size) != null;
}

/// Line artwork shared by the desktop pages and sidebar.
class DesktopIcon extends StatelessWidget {
  const DesktopIcon(this.name, {super.key, this.size = 18, this.color});

  final String name;
  final double size;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final foreground = color ?? P2WlanColors.of(context).textMuted;
    final asset = DesktopIcons.assetFor(name, size: size);
    if (asset == null) {
      assert(false, 'Unknown DesktopIcon "$name"');
      return SizedBox.square(dimension: size);
    }
    final file = asset == 'chevron-right-muted' ? 'chevron-right-muted' : asset;
    return SvgPicture.asset(
      'assets/desktop_icons/$file.svg',
      width: size,
      height: size,
      theme: SvgTheme(currentColor: foreground),
      colorFilter: ColorFilter.mode(foreground, BlendMode.srcIn),
      excludeFromSemantics: true,
    );
  }
}
