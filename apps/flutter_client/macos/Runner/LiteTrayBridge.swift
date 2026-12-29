import Cocoa
import Darwin
import FlutterMacOS
import Security

enum LiteTrayStartup {
  static func verifiedHelperPIDs(
    mainAppURL: URL = Bundle.main.bundleURL
  ) -> [pid_t] {
    guard let layout = LiteTrayLayout.fromMainApp(mainAppURL) else { return [] }
    var result: [pid_t] = []
    if let directory = SingleInstanceLock.defaultDirectory(),
       let pid = SingleInstanceLock.readPID(from: directory),
       pid != getpid(),
       LiteTrayProcess.isAlive(pid),
       LiteTrayProcess.executablePath(pid) == layout.helperExecutableURL.path {
      result.append(pid)
    }
    let applications = NSRunningApplication.runningApplications(
      withBundleIdentifier: LiteTrayContract.helperBundleIdentifier
    )
    for application in applications {
      let pid = application.processIdentifier
      if pid == getpid() || application.isTerminated || result.contains(pid) {
        continue
      }
      if LiteTrayProcess.executablePath(pid) == layout.helperExecutableURL.path {
        result.append(pid)
      }
    }
    return result
  }

  static func terminateExistingHelpers(
    mainAppURL: URL = Bundle.main.bundleURL,
    timeout: TimeInterval = LiteTrayContract.startupTerminationTimeout
  ) {
    let pids = verifiedHelperPIDs(mainAppURL: mainAppURL)
    guard !pids.isEmpty else { return }
    let apps = NSRunningApplication.runningApplications(
      withBundleIdentifier: LiteTrayContract.helperBundleIdentifier
    )
    for app in apps where pids.contains(app.processIdentifier) {
      _ = app.terminate()
    }
    for pid in pids where processAlive(pid) {
      _ = kill(pid, SIGTERM)
    }
    let deadline = ProcessInfo.processInfo.systemUptime + timeout
    while ProcessInfo.processInfo.systemUptime < deadline &&
      pids.contains(where: processAlive) {
      usleep(20_000)
    }
    for pid in pids where processAlive(pid) {
      _ = kill(pid, SIGKILL)
    }
    let killDeadline = ProcessInfo.processInfo.systemUptime + 0.2
    while ProcessInfo.processInfo.systemUptime < killDeadline &&
      pids.contains(where: processAlive) {
      usleep(10_000)
    }
  }

  static func terminateHelperPIDs(
    _ pids: [pid_t],
    timeout: TimeInterval = LiteTrayContract.startupTerminationTimeout
  ) {
    guard !pids.isEmpty else { return }
    for pid in pids where processAlive(pid) {
      _ = kill(pid, SIGTERM)
    }
    let deadline = ProcessInfo.processInfo.systemUptime + timeout
    while ProcessInfo.processInfo.systemUptime < deadline &&
      pids.contains(where: processAlive) {
      usleep(20_000)
    }
    for pid in pids where processAlive(pid) {
      _ = kill(pid, SIGKILL)
    }
  }

  static func processAlive(_ pid: pid_t) -> Bool {
    return LiteTrayProcess.isAlive(pid)
  }
}

final class P2wlanLiteTrayBridge {
  private enum Outcome {
    case success(pid: pid_t, process: Process)
    case failure(LiteTrayHandoffError)
  }

  private let channel: FlutterMethodChannel
  private let workQueue = DispatchQueue(
    label: "com.p2wlan.client.lite-tray-handoff",
    qos: .userInitiated
  )
  private var pendingResults: [FlutterResult] = []
  private var launching = false
  private var acceptedHelperPID: pid_t?
  private var helperProcess: Process?

  init(messenger: FlutterBinaryMessenger) {
    channel = FlutterMethodChannel(
      name: LiteTrayContract.channelName,
      binaryMessenger: messenger
    )
    channel.setMethodCallHandler { [weak self] call, result in
      self?.handle(call: call, result: result)
    }
  }

  private func handle(
    call: FlutterMethodCall,
    result: @escaping FlutterResult
  ) {
    if !Thread.isMainThread {
      DispatchQueue.main.async { [weak self] in
        self?.handle(call: call, result: result)
      }
      return
    }
    guard call.method == LiteTrayContract.handoffMethod else {
      result(FlutterMethodNotImplemented)
      return
    }
    guard call.arguments == nil else {
      result(flutterError(.invalidArguments))
      return
    }
    if let pid = acceptedHelperPID {
      if helperIsAlive(pid) {
        result(true)
        return
      }
      acceptedHelperPID = nil
      helperProcess = nil
    }
    pendingResults.append(result)
    guard !launching else { return }
    launching = true
    let mainAppURL = Bundle.main.bundleURL
    let stalePIDs = LiteTrayStartup.verifiedHelperPIDs(mainAppURL: mainAppURL)
    workQueue.async { [weak self] in
      let outcome = Self.performHandoff(
        mainAppURL: mainAppURL,
        staleHelperPIDs: stalePIDs
      )
      DispatchQueue.main.async {
        self?.finishHandoff(outcome)
      }
    }
  }

  private func finishHandoff(_ outcome: Outcome) {
    launching = false
    let results = pendingResults
    pendingResults.removeAll()
    switch outcome {
    case .success(let pid, let process):
      acceptedHelperPID = pid
      helperProcess = process
      for result in results { result(true) }
    case .failure(let error):
      acceptedHelperPID = nil
      helperProcess = nil
      let failure = flutterError(error)
      for result in results { result(failure) }
    }
  }

  private func flutterError(_ error: LiteTrayHandoffError) -> FlutterError {
    let message: String
    switch error {
    case .invalidArguments:
      message = "handoff takes no arguments."
    case .helperMissing, .invalidLayout, .invalidSignature, .identityMismatch:
      message = "The bundled P2WLAN Lite Tray helper is missing or invalid."
    case .helperLaunchFailed:
      message = "The P2WLAN Lite Tray helper could not be launched."
    case .helperTimeout:
      message = "The P2WLAN Lite Tray helper did not confirm in time."
    case .helperExited:
      message = "The P2WLAN Lite Tray helper exited before confirmation."
    }
    return FlutterError(code: error.code, message: message, details: nil)
  }

  private func helperIsAlive(_ pid: pid_t) -> Bool {
    guard let layout = LiteTrayLayout.fromMainApp(Bundle.main.bundleURL) else {
      return false
    }
    return LiteTrayProcess.isAlive(pid) &&
      LiteTrayProcess.executablePath(pid) == layout.helperExecutableURL.path
  }

  private static func performHandoff(
    mainAppURL: URL,
    staleHelperPIDs: [pid_t]
  ) -> Outcome {
    LiteTrayStartup.terminateHelperPIDs(
      staleHelperPIDs,
      timeout: LiteTrayContract.startupTerminationTimeout
    )
    let layout: LiteTrayLayout
    switch LiteTrayValidator.validate(mainAppURL: mainAppURL) {
    case .failure(let error):
      return .failure(error)
    case .success(let validatedLayout):
      layout = validatedLayout
    }
    let outputPipe = Pipe()
    let process = Process()
    process.executableURL = layout.helperExecutableURL
    process.arguments = ["--parent-pid", "\(getpid())"]
    process.standardInput = FileHandle.nullDevice
    process.standardOutput = outputPipe
    process.standardError = FileHandle.nullDevice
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
    let deadline = ProcessInfo.processInfo.systemUptime +
      LiteTrayContract.helperLaunchTimeout
    var buffer = Data()
    var ready = false
    var alreadyRunning = false
    var timedOut = false
    while true {
      let now = ProcessInfo.processInfo.systemUptime
      if now >= deadline {
        timedOut = true
        break
      }
      var descriptor = pollfd(
        fd: fd,
        events: Int16(POLLIN),
        revents: 0
      )
      let remaining = max(0.0, deadline - now)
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
    if ready && process.isRunning {
      return .success(pid: process.processIdentifier, process: process)
    }

    if process.isRunning {
      process.terminate()
    }
    let cleanupDeadline = ProcessInfo.processInfo.systemUptime + 0.5
    while process.isRunning &&
      ProcessInfo.processInfo.systemUptime < cleanupDeadline {
      usleep(10_000)
    }
    if process.isRunning {
      _ = kill(process.processIdentifier, SIGKILL)
    }
    if timedOut { return .failure(.helperTimeout) }
    if alreadyRunning { return .failure(.helperExited) }
    return .failure(.helperExited)
  }
}
