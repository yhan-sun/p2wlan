import Cocoa
import Darwin
import Foundation

struct LiteTrayAcceptedHelper {
  let identity: LiteTrayProcessIdentity
  let process: Process
  let launchStartedAt: TimeInterval
}

enum LiteTrayHandoffOutcome {
  case success(LiteTrayAcceptedHelper)
  case failure(LiteTrayHandoffError)
}

enum LiteTrayStartup {
  /// Only return helpers whose current process identity matches the fixed
  /// helper path inside this app bundle. Other app copies and unrelated
  /// processes are deliberately left alone.
  static func verifiedHelperIdentities(
    mainAppURL: URL = Bundle.main.bundleURL
  ) -> [LiteTrayProcessIdentity] {
    guard let layout = LiteTrayLayout.fromMainApp(mainAppURL) else { return [] }
    var result: [LiteTrayProcessIdentity] = []
    var seen = Set<LiteTrayProcessIdentity>()
    func add(_ pid: pid_t) {
      guard pid != getpid(),
            let identity = LiteTrayProcess.identity(pid),
            identity.executablePath == layout.helperExecutableURL.path,
            seen.insert(identity).inserted
      else { return }
      result.append(identity)
    }
    if let directory = SingleInstanceLock.defaultDirectory(),
       let pid = SingleInstanceLock.readPID(from: directory) {
      add(pid)
    }
    for application in NSRunningApplication.runningApplications(
      withBundleIdentifier: LiteTrayContract.helperBundleIdentifier
    ) {
      if application.isTerminated { continue }
      add(application.processIdentifier)
    }
    return result
  }

  static func terminateExistingHelpers(
    mainAppURL: URL = Bundle.main.bundleURL,
    timeout: TimeInterval = LiteTrayContract.startupTerminationTimeout
  ) {
    let identities = verifiedHelperIdentities(mainAppURL: mainAppURL)
    guard !identities.isEmpty else { return }
    let pids = Set(identities.map { $0.pid })
    let apps = NSRunningApplication.runningApplications(
      withBundleIdentifier: LiteTrayContract.helperBundleIdentifier
    )
    for app in apps where pids.contains(app.processIdentifier) {
      guard let identity = identities.first(where: {
        $0.pid == app.processIdentifier
      }),
      LiteTrayProcess.isSameLiveProcess(identity) else { continue }
      _ = app.terminate()
    }
    terminateHelperIdentities(identities, timeout: timeout)
  }

  static func terminateHelperIdentities(
    _ identities: [LiteTrayProcessIdentity],
    timeout: TimeInterval = LiteTrayContract.startupTerminationTimeout,
    now: () -> TimeInterval = {
      ProcessInfo.processInfo.systemUptime
    }
  ) {
    guard !identities.isEmpty else { return }
    let unique = Array(Set(identities))
    for identity in unique
    where LiteTrayProcess.isSameLiveProcess(identity) {
      _ = kill(identity.pid, SIGTERM)
    }
    let deadline = now() + max(0, timeout)
    while now() < deadline &&
      unique.contains(where: { LiteTrayProcess.isSameLiveProcess($0) }) {
      usleep(20_000)
    }
    for identity in unique
    where LiteTrayProcess.isSameLiveProcess(identity) {
      _ = kill(identity.pid, SIGKILL)
    }
    let killDeadline = now() + LiteTrayContract.helperKillWait
    while now() < killDeadline &&
      unique.contains(where: { LiteTrayProcess.isSameLiveProcess($0) }) {
      usleep(10_000)
    }
  }

  static func processAlive(_ pid: pid_t) -> Bool {
    return LiteTrayProcess.isAlive(pid)
  }
}

enum LiteTrayHandoffRunner {
  static func performHandoff(
    mainAppURL: URL,
    staleIdentities: [LiteTrayProcessIdentity],
    requestStartedAt: TimeInterval,
    launchTimeout: TimeInterval = LiteTrayContract.helperLaunchTimeout,
    now: @escaping () -> TimeInterval = {
      ProcessInfo.processInfo.systemUptime
    }
  ) -> LiteTrayHandoffOutcome {
    let deadline = requestStartedAt + launchTimeout
    let staleTimeout = max(
      0,
      min(LiteTrayContract.startupTerminationTimeout, deadline - now())
    )
    LiteTrayStartup.terminateHelperIdentities(
      staleIdentities,
      timeout: staleTimeout,
      now: now
    )
    guard now() < deadline else { return .failure(.helperTimeout) }

    let layout: LiteTrayLayout
    switch LiteTrayValidator.validate(mainAppURL: mainAppURL) {
    case .failure(let error):
      return .failure(error)
    case .success(let validatedLayout):
      layout = validatedLayout
    }
    guard now() < deadline else { return .failure(.helperTimeout) }

    let outputPipe = Pipe()
    let process = Process()
    process.executableURL = layout.helperExecutableURL
    process.arguments = ["--parent-pid", "\(getpid())"]
    process.standardInput = FileHandle.nullDevice
    process.standardOutput = outputPipe
    process.standardError = FileHandle.nullDevice
    let launchStartedAt = now()
    do {
      try process.run()
    } catch {
      return .failure(.helperLaunchFailed)
    }
    try? outputPipe.fileHandleForWriting.close()

    let readHandle = outputPipe.fileHandleForReading
    let fd = readHandle.fileDescriptor
    let flags = fcntl(fd, F_GETFL)
    if flags >= 0 {
      _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)
    }
    var buffer = Data()
    var ready = false
    var alreadyRunning = false
    var timedOut = false
    while true {
      let current = now()
      if current >= deadline {
        timedOut = true
        break
      }
      var descriptor = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
      let remaining = max(0.0, deadline - current)
      let timeoutMs = Int32(min(50.0, (remaining * 1000.0).rounded(.up)))
      let polled = poll(&descriptor, 1, timeoutMs)
      if polled > 0 {
        if (descriptor.revents & Int16(POLLIN | POLLHUP | POLLERR)) != 0 {
          var chunk = [UInt8](repeating: 0, count: 256)
          let count = chunk.withUnsafeMutableBytes { raw in
            read(fd, raw.baseAddress, raw.count)
          }
          if count > 0 {
            buffer.append(contentsOf: chunk.prefix(count))
            if buffer.count > 512 {
              break
            }
            while let newline = buffer.firstIndex(of: 10) {
              let lineData = buffer.subdata(in: 0..<newline)
              buffer.removeSubrange(0...newline)
              let line = String(decoding: lineData, as: UTF8.self)
                .trimmingCharacters(in: CharacterSet(charactersIn: "\r"))
              if line == LiteTrayContract.readyLine {
                ready = true
                break
              }
              if line == LiteTrayContract.alreadyRunningLine {
                alreadyRunning = true
                break
              }
            }
            if ready || alreadyRunning { break }
          } else if count == 0 {
            break
          } else if errno != EAGAIN && errno != EWOULDBLOCK && errno != EINTR {
            break
          }
        }
      } else if polled < 0 && errno != EINTR {
        break
      }
      if !process.isRunning && !ready && !alreadyRunning {
        break
      }
    }
    try? readHandle.close()

    if ready && process.isRunning,
       let identity = LiteTrayProcess.identity(process.processIdentifier),
       identity.executablePath == layout.helperExecutableURL.path {
      return .success(
        LiteTrayAcceptedHelper(
          identity: identity,
          process: process,
          launchStartedAt: launchStartedAt
        )
      )
    }
    if ready {
      cleanupLaunchedProcess(
        process,
        helperExecutablePath: layout.helperExecutableURL.path,
        now: now
      )
      return .failure(.helperExited)
    }

    cleanupLaunchedProcess(
      process,
      helperExecutablePath: layout.helperExecutableURL.path,
      now: now
    )
    if timedOut { return .failure(.helperTimeout) }
    if alreadyRunning { return .failure(.helperExited) }
    return .failure(.helperExited)
  }

  static func terminateAcceptedHelper(_ accepted: LiteTrayAcceptedHelper) {
    LiteTrayStartup.terminateHelperIdentities([accepted.identity])
  }

  private static func cleanupLaunchedProcess(
    _ process: Process,
    helperExecutablePath: String,
    now: () -> TimeInterval
  ) {
    let pid = process.processIdentifier
    if let identity = LiteTrayProcess.identity(pid),
       identity.executablePath == helperExecutablePath {
      LiteTrayStartup.terminateHelperIdentities([identity], timeout: 0.5, now: now)
      return
    }
    if process.isRunning {
      process.terminate()
    }
    let cleanupDeadline = now() + 0.5
    while process.isRunning && now() < cleanupDeadline {
      usleep(10_000)
    }
    if process.isRunning {
      _ = kill(pid, SIGKILL)
    }
  }
}
