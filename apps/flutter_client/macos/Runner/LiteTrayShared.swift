import Foundation
import Darwin

enum LiteTrayContract {
  static let mainBundleIdentifier = "com.p2wlan.client"
  static let helperBundleIdentifier = "com.p2wlan.client.lite-tray"
  static let helperAppName = "P2WLANLiteTray.app"
  static let helperExecutableName = "p2wlan-lite-tray"
  static let helperRelativePath = "Contents/Library/LoginItems/P2WLANLiteTray.app"
  static let helperExecutableRelativePath =
    "Contents/Library/LoginItems/P2WLANLiteTray.app/Contents/MacOS/p2wlan-lite-tray"
  static let channelName = "p2wlan/lite_tray"
  static let handoffMethod = "handoff"
  static let readyLine = "READY"
  static let alreadyRunningLine = "ALREADY_RUNNING"
  static let helperLaunchTimeout: TimeInterval = 3.0
  static let handoffResponseTimeout: TimeInterval = 4.0
  static let parentExitGrace: TimeInterval = 5.0
  static let monitorInterval: TimeInterval = 0.1
  static let startupTerminationTimeout: TimeInterval = 1.0
  static let helperKillWait: TimeInterval = 0.2
  // Flutter's post-accept cleanup deadline is 3 seconds; let the helper
  // retain at least half a second of margin before it may self-clean.
  static let minimumAcceptedHelperGrace: TimeInterval = 3.5
}

enum LiteTrayHandoffError: Error, Equatable {
  case invalidArguments
  case helperMissing
  case helperLaunchFailed
  case helperTimeout
  case helperExited
  case handoffFailed
  case invalidLayout
  case invalidSignature
  case identityMismatch
}

extension LiteTrayHandoffError {
  var code: String {
    switch self {
    case .invalidArguments: return "handoff_invalid_arguments"
    case .helperMissing, .invalidLayout, .invalidSignature, .identityMismatch:
      return "handoff_helper_missing"
    case .helperLaunchFailed: return "handoff_helper_launch_failed"
    case .helperTimeout: return "handoff_helper_timeout"
    case .helperExited: return "handoff_helper_exited"
    case .handoffFailed: return "handoff_failed"
    }
  }
}

struct LiteTrayLayout: Equatable {
  let mainAppURL: URL
  let helperAppURL: URL
  let mainExecutableURL: URL
  let helperExecutableURL: URL
  let mainBundleIdentifier: String
  let helperBundleIdentifier: String
  let helperExecutableName: String

  static func fromMainApp(_ rawMainURL: URL) -> LiteTrayLayout? {
    let mainURL = rawMainURL.standardizedFileURL.resolvingSymlinksInPath()
    let helperURL = mainURL
      .appendingPathComponent(LiteTrayContract.helperRelativePath, isDirectory: true)
      .standardizedFileURL
    guard let layout = validated(mainAppURL: mainURL, helperAppURL: helperURL) else {
      return nil
    }
    return layout
  }

  static func fromHelperBundle(_ rawHelperURL: URL) -> LiteTrayLayout? {
    let helperURL = rawHelperURL.standardizedFileURL.resolvingSymlinksInPath()
    let components = helperURL.pathComponents
    guard components.count >= 5,
          Array(components.suffix(4)) == [
            "Contents", "Library", "LoginItems", LiteTrayContract.helperAppName,
          ]
    else { return nil }
    let mainPath = NSString.path(withComponents: Array(components.dropLast(4)))
    let mainURL = URL(fileURLWithPath: mainPath, isDirectory: true)
      .standardizedFileURL
      .resolvingSymlinksInPath()
    return validated(mainAppURL: mainURL, helperAppURL: helperURL)
  }

  private static func validated(
    mainAppURL: URL,
    helperAppURL: URL
  ) -> LiteTrayLayout? {
    let mainURL = mainAppURL.standardizedFileURL.resolvingSymlinksInPath()
    let helperURL = helperAppURL.standardizedFileURL.resolvingSymlinksInPath()
    let mainPrefix = mainURL.path.hasSuffix("/") ? mainURL.path : mainURL.path + "/"
    guard helperURL.path.hasPrefix(mainPrefix) else { return nil }
    let expectedHelperPath = mainURL
      .appendingPathComponent(LiteTrayContract.helperRelativePath)
      .standardizedFileURL
      .resolvingSymlinksInPath()
    guard helperURL.path == expectedHelperPath.path else { return nil }
    guard let mainInfo = infoDictionary(at: mainURL),
          let helperInfo = infoDictionary(at: helperURL)
    else { return nil }
    guard let mainIdentifier = mainInfo["CFBundleIdentifier"] as? String,
          mainIdentifier == LiteTrayContract.mainBundleIdentifier,
          let helperIdentifier = helperInfo["CFBundleIdentifier"] as? String,
          helperIdentifier == LiteTrayContract.helperBundleIdentifier,
          let mainExecutableName = mainInfo["CFBundleExecutable"] as? String,
          !mainExecutableName.isEmpty,
          (mainExecutableName as NSString).lastPathComponent == mainExecutableName,
          let helperExecutableName = helperInfo["CFBundleExecutable"] as? String,
          helperExecutableName == LiteTrayContract.helperExecutableName
    else { return nil }

    let mainExecutableURL = mainURL
      .appendingPathComponent("Contents/MacOS/\(mainExecutableName)")
      .standardizedFileURL
      .resolvingSymlinksInPath()
    let helperExecutableURL = helperURL
      .appendingPathComponent("Contents/MacOS/\(helperExecutableName)")
      .standardizedFileURL
      .resolvingSymlinksInPath()
    guard isRegularExecutable(mainExecutableURL),
          isRegularExecutable(helperExecutableURL),
          helperExecutableURL.path == mainURL
            .appendingPathComponent(LiteTrayContract.helperExecutableRelativePath)
            .standardizedFileURL
            .resolvingSymlinksInPath()
            .path
    else { return nil }

    return LiteTrayLayout(
      mainAppURL: mainURL,
      helperAppURL: helperURL,
      mainExecutableURL: mainExecutableURL,
      helperExecutableURL: helperExecutableURL,
      mainBundleIdentifier: mainIdentifier,
      helperBundleIdentifier: helperIdentifier,
      helperExecutableName: helperExecutableName
    )
  }

  private static func infoDictionary(at appURL: URL) -> [String: Any]? {
    let plistURL = appURL.appendingPathComponent("Contents/Info.plist")
    guard let data = try? Data(contentsOf: plistURL),
          let value = try? PropertyListSerialization.propertyList(
            from: data,
            options: [],
            format: nil
          ),
          let dictionary = value as? [String: Any]
    else { return nil }
    return dictionary
  }

  private static func isRegularExecutable(_ url: URL) -> Bool {
    var isDirectory: ObjCBool = false
    guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory),
          !isDirectory.boolValue,
          FileManager.default.isExecutableFile(atPath: url.path)
    else { return false }
    let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
    return (attributes?[.type] as? FileAttributeType) == .typeRegular
  }
}

enum HelperArguments {
  /// Helper accepts exactly `--parent-pid <decimal>`; no other flags, paths,
  /// environment overrides or executable selection are accepted.
  static func parseParentPID(_ arguments: [String]) -> pid_t? {
    guard arguments.count == 2,
          arguments[0] == "--parent-pid",
          !arguments[1].isEmpty,
          arguments[1].utf8.allSatisfy({ $0 >= 48 && $0 <= 57 }),
          let value = Int64(arguments[1]),
          value > 1,
          value <= Int64(Int32.max)
    else { return nil }
    return pid_t(value)
  }
}

struct LiteTrayProcessIdentity: Hashable {
  let pid: pid_t
  let startSeconds: UInt64
  let startMicroseconds: UInt64
  let executablePath: String
}

enum LiteTrayProcess {
  static func executablePath(_ pid: pid_t) -> String? {
    guard pid > 1 else { return nil }
    var buffer = [CChar](repeating: 0, count: 4096)
    let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
    guard length > 0 else { return nil }
    let path = String(cString: buffer)
    return URL(fileURLWithPath: path)
      .standardizedFileURL
      .resolvingSymlinksInPath()
      .path
  }

  static func isAlive(_ pid: pid_t) -> Bool {
    guard pid > 1 else { return false }
    var info = proc_bsdinfo()
    let size = Int32(MemoryLayout<proc_bsdinfo>.stride)
    let result = proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size)
    guard result > 0 else { return false }
    return info.pbi_pid == UInt32(pid) && info.pbi_status != UInt8(SZOMB)
  }

  /// PID alone is not an identity: compare the process start time as well so a
  /// recycled PID cannot stand in for a previous helper or parent application.
  static func identity(_ pid: pid_t) -> LiteTrayProcessIdentity? {
    guard pid > 1 else { return nil }
    var info = proc_bsdinfo()
    let size = Int32(MemoryLayout<proc_bsdinfo>.stride)
    let result = proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size)
    guard result > 0,
          info.pbi_pid == UInt32(pid),
          info.pbi_status != UInt8(SZOMB),
          let path = executablePath(pid)
    else { return nil }
    return LiteTrayProcessIdentity(
      pid: pid,
      startSeconds: UInt64(info.pbi_start_tvsec),
      startMicroseconds: UInt64(info.pbi_start_tvusec),
      executablePath: path
    )
  }

  static func isSameLiveProcess(_ identity: LiteTrayProcessIdentity) -> Bool {
    return self.identity(identity.pid) == identity
  }
}

final class SingleInstanceLock {
  let lockURL: URL
  let pidFileURL: URL
  private var fileDescriptor: Int32 = -1
  private var locked = false

  init?(directory: URL) {
    let directory = directory.standardizedFileURL
    do {
      try FileManager.default.createDirectory(
        at: directory,
        withIntermediateDirectories: true,
        attributes: [.posixPermissions: 0o700]
      )
    } catch {
      return nil
    }
    lockURL = directory.appendingPathComponent("instance.lock")
    pidFileURL = directory.appendingPathComponent("helper.pid")
  }

  @discardableResult
  func acquire() -> Bool {
    guard !locked else { return true }
    let fd = open(
      lockURL.path,
      O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW,
      S_IRUSR | S_IWUSR
    )
    guard fd >= 0 else { return false }
    if flock(fd, LOCK_EX | LOCK_NB) != 0 {
      close(fd)
      return false
    }
    // Truncate only after the exclusive lock is held; content is diagnostic
    // only and never read as authority.
    _ = ftruncate(fd, 0)
    fileDescriptor = fd
    locked = true
    writePIDFile()
    return true
  }

  func release() {
    removePIDFile()
    guard locked else {
      if fileDescriptor >= 0 { close(fileDescriptor) }
      fileDescriptor = -1
      return
    }
    _ = flock(fileDescriptor, LOCK_UN)
    close(fileDescriptor)
    fileDescriptor = -1
    locked = false
  }

  private func writePIDFile() {
    let content = Data("\(getpid())\n".utf8)
    FileManager.default.createFile(
      atPath: pidFileURL.path,
      contents: content,
      attributes: [.posixPermissions: 0o600]
    )
  }

  private func removePIDFile() {
    if let data = try? Data(contentsOf: pidFileURL),
       let text = String(data: data, encoding: .utf8),
       let pid = Int32(text.trimmingCharacters(in: .whitespacesAndNewlines)),
       pid != getpid() {
      return
    }
    try? FileManager.default.removeItem(at: pidFileURL)
  }

  static func readPID(from directory: URL) -> pid_t? {
    let url = directory.appendingPathComponent("helper.pid")
    guard let data = try? Data(contentsOf: url),
          let text = String(data: data, encoding: .utf8),
          let value = Int64(text.trimmingCharacters(in: .whitespacesAndNewlines)),
          value > 1,
          value <= Int64(Int32.max)
    else { return nil }
    return pid_t(value)
  }

  deinit { release() }

  static func defaultDirectory() -> URL? {
    #if LITE_TRAY_TESTING
    if let override = ProcessInfo.processInfo.environment[
      "P2WLAN_LITE_TRAY_TEST_STATE_DIR"
    ], override.hasPrefix("/") {
      return URL(fileURLWithPath: override, isDirectory: true)
    }
    #endif
    guard let support = FileManager.default.urls(
      for: .applicationSupportDirectory,
      in: .userDomainMask
    ).first else { return nil }
    return support
      .appendingPathComponent("P2WLAN", isDirectory: true)
      .appendingPathComponent("LiteTray", isDirectory: true)
  }
}

enum HandoffAction: Equatable {
  case waitForParent
  case activateStatusItem
  case cleanupAndExit
  case ignore
}

struct HandoffLifecycle: Equatable {
  enum State: Equatable {
    case waitingParentExit(deadline: TimeInterval)
    case active
    case openingMain
    case shuttingDown
  }

  let parentPID: pid_t
  private(set) var state: State

  init(parentPID: pid_t, grace: TimeInterval, now: TimeInterval) {
    self.parentPID = parentPID
    state = .waitingParentExit(deadline: now + grace)
  }

  var isActive: Bool {
    if case .active = state { return true }
    if case .openingMain = state { return true }
    return false
  }

  var isShuttingDown: Bool {
    if case .shuttingDown = state { return true }
    return false
  }

  mutating func arm(now: TimeInterval, grace: TimeInterval) {
    state = .waitingParentExit(deadline: now + grace)
  }

  mutating func tick(
    now: TimeInterval,
    parentAlive: Bool,
    mainAppRunning: Bool
  ) -> HandoffAction {
    switch state {
    case .waitingParentExit(let deadline):
      if !parentAlive {
        if mainAppRunning {
          state = .shuttingDown
          return .cleanupAndExit
        }
        state = .active
        return .activateStatusItem
      }
      if now >= deadline {
        state = .shuttingDown
        return .cleanupAndExit
      }
      return .waitForParent
    case .active:
      if mainAppRunning {
        state = .shuttingDown
        return .cleanupAndExit
      }
      return .ignore
    case .openingMain:
      if mainAppRunning {
        state = .shuttingDown
        return .cleanupAndExit
      }
      return .ignore
    case .shuttingDown:
      return .ignore
    }
  }

  mutating func beginOpeningMain() -> Bool {
    guard case .active = state else { return false }
    state = .openingMain
    return true
  }

  mutating func openMainFailed() {
    guard case .openingMain = state else { return }
    state = .active
  }
}

enum LiteTrayHandoffSuccessCheck: Equatable {
  case acceptable
  case helperDead
  case responseExpired
  case insufficientGrace
}

enum LiteTrayHandoffPolicy {
  static func remainingGraceLowerBound(
    launchStartedAt: TimeInterval,
    now: TimeInterval,
    grace: TimeInterval = LiteTrayContract.parentExitGrace
  ) -> TimeInterval {
    return max(0, launchStartedAt + grace - now)
  }

  /// The helper arms its parent-exit grace only after READY. Because it cannot
  /// arm before process launch, `launchStartedAt + grace` is a conservative
  /// lower bound for the takeover lifetime and is safe across retries.
  static func canReuseAcceptedHelper(
    launchStartedAt: TimeInterval,
    now: TimeInterval,
    alive: Bool,
    identityMatches: Bool,
    grace: TimeInterval = LiteTrayContract.parentExitGrace,
    minimumRemaining: TimeInterval = LiteTrayContract.minimumAcceptedHelperGrace
  ) -> Bool {
    guard alive, identityMatches else { return false }
    return remainingGraceLowerBound(
      launchStartedAt: launchStartedAt,
      now: now,
      grace: grace
    ) >= minimumRemaining
  }

  static func evaluateAcceptedSuccess(
    alive: Bool,
    identityMatches: Bool,
    launchStartedAt: TimeInterval,
    requestStartedAt: TimeInterval,
    now: TimeInterval,
    grace: TimeInterval = LiteTrayContract.parentExitGrace,
    minimumRemaining: TimeInterval = LiteTrayContract.minimumAcceptedHelperGrace,
    responseTimeout: TimeInterval = LiteTrayContract.handoffResponseTimeout
  ) -> LiteTrayHandoffSuccessCheck {
    guard alive, identityMatches else { return .helperDead }
    if now - requestStartedAt > responseTimeout {
      return .responseExpired
    }
    if remainingGraceLowerBound(
      launchStartedAt: launchStartedAt,
      now: now,
      grace: grace
    ) < minimumRemaining {
      return .insufficientGrace
    }
    return .acceptable
  }
}

struct LiteTrayStrings {
  let openApp: String
  let quitMenuBar: String
  let accessibilityLabel: String
  let tooltip: String

  static func localized(preferredLanguage: String?) -> LiteTrayStrings {
    let language = (preferredLanguage ?? "en").lowercased()
    if language.hasPrefix("zh") {
      return LiteTrayStrings(
        openApp: "打开 P2WLAN",
        quitMenuBar: "退出菜单栏（不会断网）",
        accessibilityLabel: "P2WLAN 轻量托盘",
        tooltip: "P2WLAN 轻量菜单栏"
      )
    }
    return LiteTrayStrings(
      openApp: "Open P2WLAN",
      quitMenuBar: "Quit Menu Bar (Keeps Network Running)",
      accessibilityLabel: "P2WLAN Lite Tray",
      tooltip: "P2WLAN lightweight menu bar"
    )
  }
}
