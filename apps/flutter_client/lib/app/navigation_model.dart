import 'package:flutter/material.dart';

/// User-level sections of the P2WLAN client.
///
/// Information architecture:
///
///   Desktop and mobile primary: Home / Devices / Interconnect / Settings
///
/// Troubleshooting carries the full technical surface (route verification,
/// repair, daemon restart, permissions, logs, raw data) behind its Advanced
/// section. It remains routable from contextual actions and the mobile
/// overflow menu, but is not a permanent left navigation item.
///
/// "Hide complexity, don't remove capability."
enum P2WlanSection {
  home(Icons.home_outlined, 'nav-overview'),
  devices(Icons.devices_outlined, 'nav-devices'),
  interconnect(Icons.lan_outlined, 'nav-networks'),
  troubleshooting(Icons.monitor_heart_outlined, 'nav-diagnostics'),
  settings(Icons.settings_outlined, 'nav-settings');

  const P2WlanSection(this.icon, this.desktopIcon);

  final IconData icon;

  /// Stable SVG identity as the desktop sidebar expands and collapses.
  final String desktopIcon;

  /// Primary user-level destinations, in display order.
  static const List<P2WlanSection> primary = [
    home,
    devices,
    interconnect,
    settings,
  ];

  /// Permanent compact (phone) bottom-bar destinations — four.
  /// Troubleshooting is deliberately absent: it is entered from the shell
  /// overflow menu today and from Home's "check issues" path.
  static const List<P2WlanSection> mobilePrimary = [
    home,
    devices,
    interconnect,
    settings,
  ];

  /// Desktop sidebar grouping.
  static const List<List<P2WlanSection>> sidebarGroups = [
    [home, devices, interconnect],
    [settings],
  ];
}
