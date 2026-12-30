import Cocoa
import FlutterMacOS

@main
class AppDelegate: FlutterAppDelegate {
  private var usesFlutterTray: Bool {
    let raw = ProcessInfo.processInfo.environment["P2WLAN_ENABLE_FLUTTER_TRAY"]?
      .trimmingCharacters(in: .whitespacesAndNewlines)
      .lowercased()
    // The Flutter tray is bundled with the desktop app and is enabled by
    // default. Only an explicit false-like environment value selects the
    // standalone/native-tray development path.
    guard let raw, !raw.isEmpty else { return true }
    return raw != "0" && raw != "false" && raw != "no" && raw != "off"
  }

  override func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
    return !usesFlutterTray
  }

  override func applicationShouldHandleReopen(
    _ sender: NSApplication,
    hasVisibleWindows flag: Bool
  ) -> Bool {
    guard let window = mainFlutterWindow as? MainFlutterWindow else { return true }
    // Launch Services already handles activation for a Dock/Finder reopen.
    // Handle only the main window, not panels or transient AppKit windows.
    window.presentMainWindow(requestActivation: false)
    return false
  }

  override func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool {
    return true
  }

  override func applicationWillFinishLaunching(_ notification: Notification) {
    super.applicationWillFinishLaunching(notification)
    // A reopened app owns the only tray. Relinquish any verified Lite Tray
    // helper from a previous release-ui handoff before Flutter starts.
    LiteTrayStartup.terminateExistingHelpers(mainAppURL: Bundle.main.bundleURL)
  }

  override func applicationDidFinishLaunching(_ notification: Notification) {
    (mainFlutterWindow as? MainFlutterWindow)?.installPasteMenuRouterIfNeeded()
  }
}
