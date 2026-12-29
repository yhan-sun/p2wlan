import Cocoa
import Darwin
import Foundation

@main
struct LiteTrayExecutable {
  static func main() {
    let arguments = Array(CommandLine.arguments.dropFirst())
    guard let parentPID = HelperArguments.parseParentPID(arguments) else {
      exit(64)
    }
    guard let layout = LiteTrayLayout.fromHelperBundle(Bundle.main.bundleURL) else {
      exit(65)
    }
    guard parentPID != getpid(),
          let parentIdentity = LiteTrayProcess.identity(parentPID),
          parentIdentity.executablePath == layout.mainExecutableURL.path
    else {
      exit(66)
    }
    guard let lockDirectory = SingleInstanceLock.defaultDirectory(),
          let lock = SingleInstanceLock(directory: lockDirectory)
    else {
      exit(67)
    }
    if !lock.acquire() {
      let line = "\(LiteTrayContract.alreadyRunningLine)\n"
      FileHandle.standardOutput.write(Data(line.utf8))
      exit(73)
    }
    let application = NSApplication.shared
    let delegate = LiteTrayDelegate(
      layout: layout,
      parentPID: parentPID,
      parentIdentity: parentIdentity,
      lock: lock
    )
    application.delegate = delegate
    application.setActivationPolicy(.accessory)
    application.run()
  }
}

final class LiteTrayDelegate: NSObject, NSApplicationDelegate {
  private let layout: LiteTrayLayout
  private let parentPID: pid_t
  private let parentIdentity: LiteTrayProcessIdentity
  private let helperIdentity: LiteTrayCodeIdentity?
  private let lock: SingleInstanceLock
  private let strings: LiteTrayStrings
  private var statusItem: NSStatusItem?
  private var timer: Timer?
  private var workspaceObserver: NSObjectProtocol?
  private var signalSources: [DispatchSourceSignal] = []
  private var lifecycle: HandoffLifecycle
  private var verifiedMainApps: [LiteTrayProcessIdentity: Bool] = [:]
  private var readySent = false
  private var openingStarted: TimeInterval?
  private var shuttingDown = false

  init(
    layout: LiteTrayLayout,
    parentPID: pid_t,
    parentIdentity: LiteTrayProcessIdentity,
    lock: SingleInstanceLock
  ) {
    self.layout = layout
    self.parentPID = parentPID
    self.parentIdentity = parentIdentity
    helperIdentity = LiteTrayValidator.currentProcessIdentity(
      expectedIdentifier: LiteTrayContract.helperBundleIdentifier
    )
    self.lock = lock
    strings = LiteTrayStrings.localized(
      preferredLanguage: Locale.preferredLanguages.first
    )
    lifecycle = HandoffLifecycle(
      parentPID: parentPID,
      grace: LiteTrayContract.parentExitGrace,
      now: ProcessInfo.processInfo.systemUptime
    )
    super.init()
  }

  func applicationDidFinishLaunching(_ notification: Notification) {
    #if !LITE_TRAY_TESTING
    installStatusItem()
    #endif
    installSignalSources()
    installWorkspaceObserver()
    let timer = Timer(
      timeInterval: LiteTrayContract.monitorInterval,
      repeats: true
    ) { [weak self] _ in
      self?.tick()
    }
    RunLoop.main.add(timer, forMode: .common)
    self.timer = timer
    sendReady()
    // The five-second parent-exit grace belongs to the confirmed handoff,
    // not to the helper's earlier AppKit startup time.
    lifecycle.arm(
      now: ProcessInfo.processInfo.systemUptime,
      grace: LiteTrayContract.parentExitGrace
    )
  }

  private func installStatusItem() {
    let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    if let button = item.button {
      button.image = loadStatusImage()
      button.image?.isTemplate = true
      button.toolTip = strings.tooltip
      button.setAccessibilityLabel(strings.accessibilityLabel)
    }
    let menu = NSMenu()
    let openItem = NSMenuItem(
      title: strings.openApp,
      action: #selector(openMainApp),
      keyEquivalent: ""
    )
    openItem.target = self
    openItem.isEnabled = true
    menu.addItem(openItem)
    menu.addItem(NSMenuItem.separator())
    let quitItem = NSMenuItem(
      title: strings.quitMenuBar,
      action: #selector(quitMenuBar),
      keyEquivalent: ""
    )
    quitItem.target = self
    quitItem.isEnabled = true
    menu.addItem(quitItem)
    menu.autoenablesItems = false
    item.menu = menu
    // The item is not shown until the old Flutter UI has fully exited.
    item.isVisible = false
    statusItem = item
  }

  private func loadStatusImage() -> NSImage? {
    if let url = Bundle.main.url(forResource: "tray_icon", withExtension: "png"),
       let image = NSImage(contentsOf: url) {
      image.size = NSSize(width: 18, height: 18)
      image.isTemplate = true
      return image
    }
    if #available(macOS 11.0, *),
       let image = NSImage(
         systemSymbolName: "network",
         accessibilityDescription: strings.accessibilityLabel
       ) {
      image.isTemplate = true
      return image
    }
    return nil
  }

  private func installSignalSources() {
    for number in [SIGTERM, SIGINT] {
      signal(number, SIG_IGN)
      let source = DispatchSource.makeSignalSource(
        signal: number,
        queue: .main
      )
      source.setEventHandler { [weak self] in
        self?.shutdownAndExit()
      }
      source.resume()
      signalSources.append(source)
    }
  }

  private func installWorkspaceObserver() {
    workspaceObserver = NSWorkspace.shared.notificationCenter.addObserver(
      forName: NSWorkspace.didLaunchApplicationNotification,
      object: nil,
      queue: .main
    ) { [weak self] _ in
      self?.tick()
    }
  }

  private func sendReady() {
    guard !readySent else { return }
    let data = Data("\(LiteTrayContract.readyLine)\n".utf8)
    do {
      try FileHandle.standardOutput.write(contentsOf: data)
    } catch {
      shutdownAndExit()
      return
    }
    readySent = true
  }

  private func parentIsAlive() -> Bool {
    return LiteTrayProcess.identity(parentPID) == parentIdentity
  }

  private func pruneVerifiedMainApps(
    keeping current: Set<LiteTrayProcessIdentity>
  ) {
    verifiedMainApps = verifiedMainApps.filter {
      current.contains($0.key)
    }
  }

  private func verifyMainApplication(
    _ application: NSRunningApplication,
    candidate: LiteTrayProcessIdentity
  ) -> Bool {
    guard let helperIdentity,
          let bundleURL = application.bundleURL,
          let mainLayout = LiteTrayValidator.verifiedMainAppLayout(
            at: bundleURL,
            matching: helperIdentity
          ),
          candidate.executablePath == mainLayout.mainExecutableURL.path
    else { return false }
    return true
  }

  /// Relinquish only when a live main app passes the fixed layout and the
  /// signing-authority check against this helper. Bundle ID/path alone is not
  /// enough, and a failed validation leaves the helper untouched (safe fallback).
  private func mainAppIsRunning() -> Bool {
    let apps = NSRunningApplication.runningApplications(
      withBundleIdentifier: LiteTrayContract.mainBundleIdentifier
    )
    var currentIdentities = Set<LiteTrayProcessIdentity>()
    for application in apps {
      if application.processIdentifier == getpid() || application.isTerminated {
        continue
      }
      guard let candidate = LiteTrayProcess.identity(
        application.processIdentifier
      ) else { continue }
      currentIdentities.insert(candidate)
      if candidate == parentIdentity { continue }
      if let cached = verifiedMainApps[candidate] {
        if cached {
          pruneVerifiedMainApps(keeping: currentIdentities)
          return true
        }
        continue
      }
      if verifiedMainApps.count >= 64 {
        pruneVerifiedMainApps(keeping: currentIdentities)
      }
      guard verifiedMainApps.count < 64 else { continue }
      let verified = verifyMainApplication(application, candidate: candidate)
      verifiedMainApps[candidate] = verified
      if verified {
        pruneVerifiedMainApps(keeping: currentIdentities)
        return true
      }
    }
    pruneVerifiedMainApps(keeping: currentIdentities)
    return false
  }

  private func tick() {
    guard readySent, !shuttingDown else { return }
    let now = ProcessInfo.processInfo.systemUptime
    if case .openingMain = lifecycle.state {
      if let started = openingStarted, now - started >= LiteTrayContract.parentExitGrace {
        lifecycle.openMainFailed()
        openingStarted = nil
      }
    }
    let action = lifecycle.tick(
      now: now,
      parentAlive: parentIsAlive(),
      mainAppRunning: mainAppIsRunning()
    )
    switch action {
    case .activateStatusItem:
      statusItem?.isVisible = true
    case .cleanupAndExit:
      shutdownAndExit()
    case .waitForParent, .ignore:
      break
    }
  }

  @objc private func openMainApp() {
    guard !shuttingDown, lifecycle.beginOpeningMain() else { return }
    openingStarted = ProcessInfo.processInfo.systemUptime
    let configuration = NSWorkspace.OpenConfiguration()
    configuration.activates = true
    NSWorkspace.shared.openApplication(
      at: layout.mainAppURL,
      configuration: configuration
    ) { [weak self] _, error in
      DispatchQueue.main.async {
        guard let self, !self.shuttingDown else { return }
        if error != nil {
          self.lifecycle.openMainFailed()
          self.openingStarted = nil
          return
        }
        self.shutdownAndExit()
      }
    }
  }

  @objc private func quitMenuBar() {
    shutdownAndExit()
  }

  private func shutdownAndExit() {
    guard !shuttingDown else { return }
    shuttingDown = true
    timer?.invalidate()
    timer = nil
    if let observer = workspaceObserver {
      NSWorkspace.shared.notificationCenter.removeObserver(observer)
      workspaceObserver = nil
    }
    for source in signalSources {
      source.cancel()
    }
    signalSources.removeAll()
    if let item = statusItem {
      item.isVisible = false
      NSStatusBar.system.removeStatusItem(item)
      statusItem = nil
    }
    lock.release()
    exit(0)
  }
}
