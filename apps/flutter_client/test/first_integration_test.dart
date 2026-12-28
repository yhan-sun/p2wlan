import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:p2wlan_flutter_client/app/app_theme.dart';
import 'package:p2wlan_flutter_client/app/app_tokens.dart';

void main() {
  test('path-relay right connector starts at the diamond right endpoint', () {
    final svg = File('assets/desktop_icons/path-relay.svg').readAsStringSync();
    expect(svg, contains('M6 12h2.5M15.5 12h2.4'));
    expect(svg, isNot(contains('M13.2 12h4.3')));
    expect(svg, contains('viewBox="0 0 24 24"'));
    expect(svg, contains('stroke-width="1.75"'));
  });

  test('dialog barriers match the reference light/dark overlays', () {
    expect(AppTokens.designDialogBarrierLight, const Color(0x380E1928));
    expect(AppTokens.designDialogBarrierDark, const Color(0x7003070E));
    expect(
      AppTheme.lightTheme.dialogTheme.barrierColor,
      AppTokens.designDialogBarrierLight,
    );
    expect(
      AppTheme.darkTheme.dialogTheme.barrierColor,
      AppTokens.designDialogBarrierDark,
    );
  });

  test('advanced network transport policy renders before UDP', () {
    final source = File('lib/features/settings/settings_page/advanced.dart')
        .readAsStringSync();
    final transport = source.indexOf('_DesktopTransportSection(');
    final udp = source.indexOf('title: strings.udpSubsection');
    expect(transport, greaterThanOrEqualTo(0));
    expect(udp, greaterThanOrEqualTo(0));
    expect(transport, lessThan(udp));
  });

  test('shell wires dashboard settings and diagnostics home callbacks', () {
    final source = File('lib/app/navigation.dart').readAsStringSync();
    expect(
      source,
      contains('onOpenSettings: () => _select(P2WlanSection.settings)'),
    );
    expect(source, contains('onOpenHome: () => _select(P2WlanSection.home)'));
    expect(source, contains('showWakeToolbarAction: false'));
  });
}
