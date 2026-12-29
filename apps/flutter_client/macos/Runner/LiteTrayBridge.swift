import Cocoa
import FlutterMacOS

final class P2wlanLiteTrayBridge {
  private struct PendingRequest {
    let result: FlutterResult
    let startedAt: TimeInterval
  }

  private static let pendingCapacity = 16

  private let channel: FlutterMethodChannel
  private let workQueue = DispatchQueue(
    label: "com.p2wlan.client.lite-tray-handoff",
    qos: .userInitiated
  )
  private var pendingRequests: [PendingRequest] = []
  private var launching = false
  private var acceptedHelper: LiteTrayAcceptedHelper?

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
    guard pendingRequests.count < Self.pendingCapacity else {
      result(flutterError(.handoffFailed))
      return
    }

    let now = ProcessInfo.processInfo.systemUptime
    var staleIdentities = Set<LiteTrayProcessIdentity>()
    if let accepted = acceptedHelper {
      let currentIdentity = LiteTrayProcess.identity(accepted.identity.pid)
      let identityMatches = currentIdentity == accepted.identity
      let alive = identityMatches && accepted.process.isRunning
      if LiteTrayHandoffPolicy.canReuseAcceptedHelper(
        launchStartedAt: accepted.launchStartedAt,
        now: now,
        alive: alive,
        identityMatches: identityMatches
      ) {
        result(true)
        return
      }
      // Never hand back an expiring or dead takeover. Keep only a verified
      // replacement target, then launch a fresh helper with a new READY grace.
      if alive && identityMatches {
        staleIdentities.insert(accepted.identity)
      }
      acceptedHelper = nil
    }

    pendingRequests.append(PendingRequest(result: result, startedAt: now))
    guard !launching else { return }
    launching = true

    let requestStartedAt =
      pendingRequests.map { $0.startedAt }.min() ?? now
    let mainAppURL = Bundle.main.bundleURL
    let verified = LiteTrayStartup.verifiedHelperIdentities(
      mainAppURL: mainAppURL
    )
    staleIdentities.formUnion(verified)
    let stale = Array(staleIdentities)
    workQueue.async { [weak self] in
      let outcome = LiteTrayHandoffRunner.performHandoff(
        mainAppURL: mainAppURL,
        staleIdentities: stale,
        requestStartedAt: requestStartedAt
      )
      DispatchQueue.main.async {
        self?.finishHandoff(outcome, requestStartedAt: requestStartedAt)
      }
    }
  }

  private func finishHandoff(
    _ outcome: LiteTrayHandoffOutcome,
    requestStartedAt: TimeInterval
  ) {
    launching = false
    let requests = pendingRequests
    pendingRequests.removeAll()
    let now = ProcessInfo.processInfo.systemUptime
    switch outcome {
    case .success(let accepted):
      let currentIdentity = LiteTrayProcess.identity(accepted.identity.pid)
      let identityMatches = currentIdentity == accepted.identity
      let alive = identityMatches && accepted.process.isRunning
      let check = LiteTrayHandoffPolicy.evaluateAcceptedSuccess(
        alive: alive,
        identityMatches: identityMatches,
        launchStartedAt: accepted.launchStartedAt,
        requestStartedAt: requestStartedAt,
        now: now
      )
      if check == .acceptable {
        acceptedHelper = accepted
        for request in requests { request.result(true) }
      } else {
        acceptedHelper = nil
        let error: LiteTrayHandoffError =
          check == .helperDead ? .helperExited : .helperTimeout
        workQueue.async {
          LiteTrayHandoffRunner.terminateAcceptedHelper(accepted)
        }
        let failure = flutterError(error)
        for request in requests { request.result(failure) }
      }
    case .failure(let error):
      acceptedHelper = nil
      let failure = flutterError(error)
      for request in requests { request.result(failure) }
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
    case .handoffFailed:
      message = "The P2WLAN Lite Tray handoff could not be completed."
    }
    return FlutterError(code: error.code, message: message, details: nil)
  }
}
