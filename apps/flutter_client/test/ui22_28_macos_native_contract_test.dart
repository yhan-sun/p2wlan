import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:p2wlan_flutter_client/core/capabilities/platform_capabilities.dart';
import 'package:p2wlan_flutter_client/shared/layout/app_breakpoints.dart';

String _read(String relativePath) => File(relativePath).readAsStringSync();

void main() {
  group('macOS native window and menu contract', () {
    test('main window keeps the 680x500 minimum, integrated titlebar and lifecycle actions', () {
      final swift = _read('macos/Runner/MainFlutterWindow.swift');
      expect(swift, contains('self.title = "P2WLAN"'));
      expect(swift, contains('self.titleVisibility = .hidden'));
      expect(swift, contains('self.titlebarAppearsTransparent = true'));
      expect(swift, contains('self.styleMask.insert(.fullSizeContentView)'));
      expect(swift, contains('self.isMovableByWindowBackground = true'));
      expect(
        swift,
        contains('self.contentMinSize = NSSize(width: 680, height: 500)'),
      );
      // Native minimum window must remain compatible with Flutter's compact
      // and labeled-sidebar breakpoints.
      expect(AppBreakpoints.compactMaxWidth, lessThan(680));
      expect(AppBreakpoints.desktopSidebarMinWidth, greaterThan(680));

      expect(swift, contains('name: "p2wlan/macos_window"'));
      expect(swift, contains('case "reopen":'));
      expect(swift, contains('case "hide":'));
      expect(swift, contains('orderOut(nil)'));
      expect(
        swift,
        contains(
          'if !isKeyWindow && attachedSheet == nil && NSApp.modalWindow == nil',
        ),
      );
      expect(swift, contains('presentMainWindow(requestActivation: false)'));
      expect(swift, contains('NSApp.activate()'));
      expect(swift, contains('NSApp.activate(ignoringOtherApps: true)'));
      expect(swift, contains('if isMiniaturized {\n      deminiaturize(nil)'));
      final appDelegate = _read('macos/Runner/AppDelegate.swift');
      expect(appDelegate, contains('applicationShouldHandleReopen'));
      expect(
        appDelegate,
        contains('window.presentMainWindow(requestActivation: false)'),
      );
      expect(
        appDelegate,
        contains('applicationShouldTerminateAfterLastWindowClosed'),
      );
      expect(appDelegate, contains('applicationSupportsSecureRestorableState'));
    });

    test('standard Edit, App, View and Window menu shortcuts stay intact', () {
      final xib = _read('macos/Runner/Base.lproj/MainMenu.xib');
      for (final selector in const [
        'undo:',
        'redo:',
        'cut:',
        'copy:',
        'paste:',
        'pasteAsPlainText:',
        'delete:',
        'selectAll:',
        'performFindPanelAction:',
        'toggleFullScreen:',
        'performMiniaturize:',
        'performZoom:',
        'arrangeInFront:',
        'hide:',
        'hideOtherApplications:',
        'unhideAllApplications:',
        'terminate:',
      ]) {
        expect(xib, contains('action selector="$selector"'), reason: selector);
      }
      for (final shortcut in const [
        'keyEquivalent="q"',
        'keyEquivalent="h"',
        'keyEquivalent="z"',
        'keyEquivalent="Z"',
        'keyEquivalent="x"',
        'keyEquivalent="c"',
        'keyEquivalent="v"',
        'keyEquivalent="V"',
        'keyEquivalent="a"',
        'keyEquivalent="f"',
        'keyEquivalent="m"',
      ]) {
        expect(xib, contains(shortcut), reason: shortcut);
      }
      expect(xib, contains('title="Enter Full Screen" keyEquivalent="f"'));
      expect(xib, contains('control="YES" command="YES"'));
      expect(xib, contains('title="Zoom"'));
      expect(xib, contains('title="Paste and Match Style" keyEquivalent="V"'));
      expect(xib, contains('option="YES" command="YES"'));
      expect(xib, contains('title="Minimize" keyEquivalent="m"'));
    });

    test('macOS capabilities match the desktop VPN/tray/wake boundary', () {
      final caps = PlatformCapabilities.fromPlatform('macos');
      expect(caps.platform, 'macos');
      expect(caps.canControlLocalDaemon, isTrue);
      expect(caps.canUseSystemTray, isTrue);
      expect(caps.canActAsLocalVpnNode, isTrue);
      expect(caps.canConfigureWakeTarget, isFalse);
      expect(caps.canConfigureTransportOverrides, isTrue);
      expect(caps.canAutoStartPersonalNetwork, isTrue);
      expect(caps.canReceiveRoomLinks, isTrue);
      expect(caps.canOpenExternalUrls, isTrue);
    });
  });
}
