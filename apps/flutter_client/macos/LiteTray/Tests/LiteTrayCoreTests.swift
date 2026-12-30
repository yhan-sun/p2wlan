import Foundation
import Security

private var failures = 0

private func check(_ condition: Bool, _ name: String) {
  if condition {
    print("PASS \(name)")
  } else {
    print("FAIL \(name)")
    failures += 1
  }
}

private func makeTempDirectory() throws -> URL {
  let url = FileManager.default.temporaryDirectory
    .appendingPathComponent("p2wlan-lite-tray-tests-\(UUID().uuidString)", isDirectory: true)
  try FileManager.default.createDirectory(
    at: url,
    withIntermediateDirectories: true
  )
  return url
}

private func writePlist(_ dictionary: [String: Any], to url: URL) throws {
  let data = try PropertyListSerialization.data(
    fromPropertyList: dictionary,
    format: .xml,
    options: 0
  )
  try FileManager.default.createDirectory(
    at: url.deletingLastPathComponent(),
    withIntermediateDirectories: true
  )
  try data.write(to: url)
}

private func createUnsignedFixture(
  root: URL,
  helperSource: URL
) throws -> (mainURL: URL, helperURL: URL) {
  let mainURL = root.appendingPathComponent("P2WLAN.app", isDirectory: true)
  let helperURL = mainURL.appendingPathComponent(
    LiteTrayContract.helperRelativePath,
    isDirectory: true
  )
  try FileManager.default.createDirectory(
    at: mainURL.appendingPathComponent("Contents/MacOS", isDirectory: true),
    withIntermediateDirectories: true
  )
  let mainExecutable = mainURL.appendingPathComponent("Contents/MacOS/P2WLAN")
  try FileManager.default.copyItem(at: URL(fileURLWithPath: "/bin/sleep"), to: mainExecutable)
  try writePlist(
    [
      "CFBundleIdentifier": LiteTrayContract.mainBundleIdentifier,
      "CFBundleExecutable": "P2WLAN",
      "CFBundleName": "P2WLAN",
      "CFBundlePackageType": "APPL",
    ],
    to: mainURL.appendingPathComponent("Contents/Info.plist")
  )
  try FileManager.default.createDirectory(
    at: helperURL.deletingLastPathComponent(),
    withIntermediateDirectories: true
  )
  try FileManager.default.copyItem(at: helperSource, to: helperURL)
  return (mainURL, helperURL)
}

private func runCodesign(_ arguments: [String]) -> Bool {
  let process = Process()
  process.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
  process.arguments = arguments
  process.standardOutput = FileHandle.nullDevice
  process.standardError = FileHandle.nullDevice
  do {
    try process.run()
    process.waitUntilExit()
    return process.terminationStatus == 0
  } catch {
    return false
  }
}

@main
struct LiteTrayCoreTests {
  static func main() {
    let arguments = Array(CommandLine.arguments.dropFirst())
    guard let helperSourcePath = arguments.first else {
      print("FAIL missing built helper path argument")
      exit(2)
    }
    let helperSource = URL(fileURLWithPath: helperSourcePath, isDirectory: true)
    var tempDirectories: [URL] = []
    defer {
      for directory in tempDirectories {
        try? FileManager.default.removeItem(at: directory)
      }
    }

    // Helper argument parsing.
    check(HelperArguments.parseParentPID(["--parent-pid", "4321"]) == 4321, "parses fixed parent pid")
    check(HelperArguments.parseParentPID([]) == nil, "rejects empty args")
    check(HelperArguments.parseParentPID(["--parent-pid"]) == nil, "rejects missing pid value")
    check(HelperArguments.parseParentPID(["--parent-pid", "0"]) == nil, "rejects zero pid")
    check(HelperArguments.parseParentPID(["--parent-pid", "-1"]) == nil, "rejects negative pid")
    check(HelperArguments.parseParentPID(["--parent-pid", "12a"]) == nil, "rejects non-decimal pid")
    check(
      HelperArguments.parseParentPID(["--parent-pid", "12", "--path", "/tmp/x"]) == nil,
      "rejects extra path-like args"
    )

    // Single instance lock.
    do {
      let root = try makeTempDirectory()
      tempDirectories.append(root)
      let lockDirectory = root.appendingPathComponent("LiteTray", isDirectory: true)
      guard let first = SingleInstanceLock(directory: lockDirectory),
            let second = SingleInstanceLock(directory: lockDirectory)
      else {
        check(false, "creates single instance lock")
        exit(1)
      }
      check(first.acquire(), "first helper acquires lock")
      check(SingleInstanceLock.readPID(from: lockDirectory) == getpid(), "helper pid file is readable")
      check(!second.acquire(), "second helper is rejected by lock")
      first.release()
      check(SingleInstanceLock.readPID(from: lockDirectory) == nil, "helper pid file is removed on cleanup")
      check(second.acquire(), "lock becomes available after cleanup")
      second.release()
      let permissions = (try? FileManager.default.attributesOfItem(atPath: lockDirectory.path)[.posixPermissions] as? NSNumber)?.intValue
      check(permissions == 0o700, "lock directory uses user-only permissions")
    } catch {
      check(false, "lock fixture setup: \(error)")
    }

    // Handoff lifecycle: timeout, parent exit, reopen and open-menu races.
    do {
      var timeoutState = HandoffLifecycle(parentPID: 77, grace: 5, now: 100)
      check(timeoutState.tick(now: 101, parentAlive: true, mainAppRunning: true) == .waitForParent, "waits while parent UI is alive")
      check(timeoutState.tick(now: 105, parentAlive: true, mainAppRunning: true) == .cleanupAndExit, "cleans up if parent never exits")
      check(timeoutState.isShuttingDown, "timeout enters shutting down")

      var activeState = HandoffLifecycle(parentPID: 77, grace: 5, now: 100)
      check(activeState.tick(now: 102, parentAlive: false, mainAppRunning: false) == .activateStatusItem, "activates status item after parent exits")
      check(activeState.isActive, "active after parent exit")
      check(activeState.tick(now: 103, parentAlive: false, mainAppRunning: false) == .ignore, "stays active while no main app runs")
      check(activeState.beginOpeningMain(), "open menu action accepted from active")
      check(activeState.tick(now: 104, parentAlive: false, mainAppRunning: true) == .cleanupAndExit, "relinquishes when main app launches/reopens")

      var reopenState = HandoffLifecycle(parentPID: 77, grace: 5, now: 100)
      check(reopenState.tick(now: 101, parentAlive: false, mainAppRunning: true) == .cleanupAndExit, "never shows duplicate tray if reopen happens immediately")

      var openFailureState = HandoffLifecycle(parentPID: 77, grace: 5, now: 100)
      _ = openFailureState.tick(now: 101, parentAlive: false, mainAppRunning: false)
      check(openFailureState.beginOpeningMain(), "open menu action starts")
      check(openFailureState.tick(now: 102, parentAlive: false, mainAppRunning: false) == .ignore, "waits for open request while opening")
      openFailureState.openMainFailed()
      check(openFailureState.isActive, "open failure keeps helper active")

      var waitingState = HandoffLifecycle(parentPID: 77, grace: 5, now: 100)
      check(!waitingState.beginOpeningMain(), "cannot open app before takeover")

      var rearmedState = HandoffLifecycle(parentPID: 77, grace: 5, now: 100)
      rearmedState.arm(now: 104, grace: 5)
      check(
        rearmedState.tick(now: 106, parentAlive: true, mainAppRunning: false) == .waitForParent,
        "arm resets grace at READY instead of helper startup"
      )
      check(
        rearmedState.tick(now: 109, parentAlive: true, mainAppRunning: false) == .cleanupAndExit,
        "armed grace still expires after five seconds"
      )
    }

    // Handoff policy: never reuse an expiring takeover; reject late/dead answers.
    do {
      check(
        LiteTrayContract.handoffResponseTimeout == 4,
        "response timeout stays below Flutter timeout with margin"
      )
      check(
        LiteTrayContract.minimumAcceptedHelperGrace == 3.5,
        "accepted helper keeps margin above Flutter cleanup deadline"
      )
      check(
        LiteTrayHandoffPolicy.remainingGraceLowerBound(
          launchStartedAt: 100,
          now: 100.5,
          grace: 5
        ) == 4.5,
        "grace lower bound uses helper launch start"
      )
      check(
        LiteTrayHandoffPolicy.canReuseAcceptedHelper(
          launchStartedAt: 100,
          now: 101,
          alive: true,
          identityMatches: true
        ),
        "fresh live accepted helper may be reused"
      )
      check(
        !LiteTrayHandoffPolicy.canReuseAcceptedHelper(
          launchStartedAt: 100,
          now: 104.5,
          alive: true,
          identityMatches: true
        ),
        "expiring accepted helper is never reused"
      )
      check(
        !LiteTrayHandoffPolicy.canReuseAcceptedHelper(
          launchStartedAt: 100,
          now: 101,
          alive: true,
          identityMatches: false
        ),
        "identity mismatch blocks accepted helper reuse"
      )
      check(
        LiteTrayHandoffPolicy.evaluateAcceptedSuccess(
          alive: false,
          identityMatches: false,
          launchStartedAt: 100,
          requestStartedAt: 100,
          now: 100.2
        ) == .helperDead,
        "helper death before answer is rejected"
      )
      check(
        LiteTrayHandoffPolicy.evaluateAcceptedSuccess(
          alive: true,
          identityMatches: true,
          launchStartedAt: 100,
          requestStartedAt: 100,
          now: 104.1
        ) == .responseExpired,
        "late native success after response budget is rejected"
      )
      check(
        LiteTrayHandoffPolicy.evaluateAcceptedSuccess(
          alive: true,
          identityMatches: true,
          launchStartedAt: 100,
          requestStartedAt: 100,
          now: 101.6
        ) == .insufficientGrace,
        "late success with insufficient takeover grace is rejected"
      )
      check(
        LiteTrayHandoffPolicy.evaluateAcceptedSuccess(
          alive: true,
          identityMatches: true,
          launchStartedAt: 100,
          requestStartedAt: 100,
          now: 100.2
        ) == .acceptable,
        "live fresh helper within response budget is accepted"
      )
    }

    // Process identity uses PID + start time, not just path/PID.
    do {
      if let selfIdentity = LiteTrayProcess.identity(getpid()) {
        check(
          LiteTrayProcess.isSameLiveProcess(selfIdentity),
          "current process identity verifies itself"
        )
        let wrongStart = LiteTrayProcessIdentity(
          pid: selfIdentity.pid,
          startSeconds: selfIdentity.startSeconds &+ 1,
          startMicroseconds: selfIdentity.startMicroseconds,
          executablePath: selfIdentity.executablePath
        )
        check(
          !LiteTrayProcess.isSameLiveProcess(wrongStart),
          "same PID with different start time is rejected"
        )
      } else {
        check(false, "current process identity unavailable")
      }
      let child = Process()
      child.executableURL = URL(fileURLWithPath: "/bin/sleep")
      child.arguments = ["1"]
      do {
        try child.run()
        if let identity = LiteTrayProcess.identity(child.processIdentifier) {
          check(
            identity.executablePath.hasSuffix("/sleep"),
            "process identity records executable path"
          )
          check(
            LiteTrayProcess.isSameLiveProcess(identity),
            "child identity matches while alive"
          )
          child.terminate()
          child.waitUntilExit()
          check(
            !LiteTrayProcess.isSameLiveProcess(identity),
            "terminated child identity no longer matches"
          )
        } else {
          check(false, "child process identity unavailable")
          child.terminate()
          child.waitUntilExit()
        }
      } catch {
        check(false, "process identity fixture failed: \(error)")
      }
    }

    // Signing authority matching for identity-verified helper relinquish.
    do {
      let teamA = LiteTrayCodeIdentity(
        identifier: "com.p2wlan.client",
        teamIdentifier: "TEAM-A",
        isAdhoc: false
      )
      let teamB = LiteTrayCodeIdentity(
        identifier: "com.p2wlan.client",
        teamIdentifier: "TEAM-B",
        isAdhoc: false
      )
      let adhoc = LiteTrayCodeIdentity(
        identifier: "com.p2wlan.client",
        teamIdentifier: "",
        isAdhoc: true
      )
      check(teamA.matchesSigningAuthority(teamA), "same team signing identity matches")
      check(!teamA.matchesSigningAuthority(teamB), "different team signing identity rejected")
      check(!teamA.matchesSigningAuthority(adhoc), "adhoc/non-adhoc mismatch rejected")
      check(adhoc.matchesSigningAuthority(adhoc), "same adhoc identity matches fixed identifiers")
    }

    // Localized menu strings explicitly preserve network on quit.
    let zh = LiteTrayStrings.localized(preferredLanguage: "zh-Hans")
    let en = LiteTrayStrings.localized(preferredLanguage: "en-US")
    check(zh.openApp.contains("P2WLAN"), "zh open label")
    check(zh.quitMenuBar.contains("不会断网"), "zh quit label states network stays up")
    check(en.quitMenuBar.contains("Keeps Network Running"), "en quit label states network stays up")
    check(!en.quitMenuBar.localizedCaseInsensitiveContains("disconnect"), "quit label does not imply disconnect")

    // Fixed bundle layout and path containment.
    do {
      let root = try makeTempDirectory()
      tempDirectories.append(root)
      let (mainURL, helperURL) = try createUnsignedFixture(root: root, helperSource: helperSource)
      let layout = LiteTrayLayout.fromMainApp(mainURL)
      check(layout != nil, "resolves fixed helper layout from main bundle")
      check(layout?.helperExecutableURL.path == helperURL.appendingPathComponent("Contents/MacOS/p2wlan-lite-tray").standardizedFileURL.resolvingSymlinksInPath().path, "resolves fixed helper executable")
      check(layout?.mainExecutableURL.path == mainURL.appendingPathComponent("Contents/MacOS/P2WLAN").standardizedFileURL.resolvingSymlinksInPath().path, "resolves fixed main executable")
      let fromHelper = LiteTrayLayout.fromHelperBundle(helperURL)
      check(fromHelper?.mainAppURL.path == mainURL.standardizedFileURL.resolvingSymlinksInPath().path, "derives main app from fixed helper location")
      let outsideHelper = root.appendingPathComponent("Outside.app", isDirectory: true)
      try FileManager.default.copyItem(at: helperURL, to: outsideHelper)
      check(LiteTrayLayout.fromHelperBundle(outsideHelper) == nil, "rejects helper outside main app layout")
      let wrongInfoHelper = root.appendingPathComponent("WrongInfo.app", isDirectory: true)
      try FileManager.default.copyItem(at: helperURL, to: wrongInfoHelper)
      try writePlist(
        [
          "CFBundleIdentifier": "com.example.replacement",
          "CFBundleExecutable": "p2wlan-lite-tray",
        ],
        to: wrongInfoHelper.appendingPathComponent("Contents/Info.plist")
      )
      check(LiteTrayLayout.fromHelperBundle(wrongInfoHelper) == nil, "rejects wrong helper bundle identifier")
    } catch {
      check(false, "layout fixture setup: \(error)")
    }

    // Signature validation against isolated signed fixtures.
    do {
      let root = try makeTempDirectory()
      tempDirectories.append(root)
      let (mainURL, helperURL) = try createUnsignedFixture(root: root, helperSource: helperSource)
      check(
        runCodesign(["--force", "--sign", "-", "--identifier", LiteTrayContract.helperBundleIdentifier, helperURL.path]),
        "fixture helper signed ad-hoc"
      )
      check(
        runCodesign(["--force", "--sign", "-", "--identifier", LiteTrayContract.mainBundleIdentifier, mainURL.path]),
        "fixture main signed ad-hoc with nested helper"
      )
      let valid = LiteTrayValidator.validate(mainAppURL: mainURL)
      switch valid {
      case .success(let layout):
        check(layout.mainBundleIdentifier == LiteTrayContract.mainBundleIdentifier, "validator accepts signed matching fixture")
      case .failure(let error):
        check(false, "validator rejected signed matching fixture: \(error.code)")
      }

      let helperExecutable = helperURL.appendingPathComponent("Contents/MacOS/p2wlan-lite-tray")
      if let handle = try? FileHandle(forWritingTo: helperExecutable) {
        handle.seek(toFileOffset: 4096)
        handle.write(Data([0xFF]))
        try? handle.close()
      }
      switch LiteTrayValidator.validate(mainAppURL: mainURL) {
      case .failure:
        check(true, "validator rejects tampered helper")
      case .success:
        check(false, "validator accepted tampered helper")
      }

      let secondRoot = try makeTempDirectory()
      tempDirectories.append(secondRoot)
      let (secondMain, secondHelper) = try createUnsignedFixture(root: secondRoot, helperSource: helperSource)
      _ = runCodesign(["--force", "--sign", "-", "--identifier", LiteTrayContract.helperBundleIdentifier, secondHelper.path])
      _ = runCodesign(["--force", "--sign", "-", "--identifier", LiteTrayContract.mainBundleIdentifier, secondMain.path])
      try FileManager.default.removeItem(at: secondHelper)
      switch LiteTrayValidator.validate(mainAppURL: secondMain) {
      case .failure(let error):
        check(error == .helperMissing, "validator reports missing helper")
      case .success:
        check(false, "validator accepted missing helper")
      }

      let thirdRoot = try makeTempDirectory()
      tempDirectories.append(thirdRoot)
      let (thirdMain, thirdHelper) = try createUnsignedFixture(root: thirdRoot, helperSource: helperSource)
      _ = runCodesign(["--force", "--sign", "-", "--identifier", LiteTrayContract.helperBundleIdentifier, thirdHelper.path])
      _ = runCodesign(["--force", "--sign", "-", "--identifier", LiteTrayContract.mainBundleIdentifier, thirdMain.path])
      _ = runCodesign(["--force", "--sign", "-", "--identifier", "com.example.wrong-helper", thirdHelper.path])
      switch LiteTrayValidator.validate(mainAppURL: thirdMain) {
      case .failure:
        check(true, "validator rejects helper with wrong signing identifier")
      case .success:
        check(false, "validator accepted helper with wrong signing identifier")
      }
    } catch {
      check(false, "signature fixture setup: \(error)")
    }

    if failures > 0 {
      print("FAILURES \(failures)")
      exit(1)
    }
    print("ALL NATIVE CORE TESTS PASSED")
  }
}
