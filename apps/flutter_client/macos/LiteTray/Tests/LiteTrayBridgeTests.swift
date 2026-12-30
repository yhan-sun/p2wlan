import Foundation

private var bridgeFailures = 0

private func bridgeCheck(_ condition: Bool, _ name: String) {
  if condition {
    print("PASS \(name)")
  } else {
    print("FAIL \(name)")
    bridgeFailures += 1
  }
}

private func now() -> TimeInterval {
  return ProcessInfo.processInfo.systemUptime
}

@main
struct LiteTrayBridgeTests {
  static func main() {
    let arguments = Array(CommandLine.arguments.dropFirst())
    guard let mode = arguments.first else {
      print("FAIL missing bridge test mode")
      exit(2)
    }
    var launchTimeout = 3.0
    if let index = arguments.firstIndex(of: "--timeout"),
       index + 1 < arguments.count,
       let parsed = Double(arguments[index + 1]),
       parsed > 0 {
      launchTimeout = parsed
    }

    let mainAppURL = Bundle.main.bundleURL
    switch mode {
    case "late-retry":
      let first = LiteTrayHandoffRunner.performHandoff(
        mainAppURL: mainAppURL,
        staleIdentities: [],
        requestStartedAt: now()
      )
      guard case .success(let accepted1) = first else {
        bridgeCheck(false, "first handoff succeeds")
        break
      }
      bridgeCheck(
        LiteTrayProcess.isSameLiveProcess(accepted1.identity),
        "accepted helper identity is live"
      )
      bridgeCheck(
        !LiteTrayHandoffPolicy.canReuseAcceptedHelper(
          launchStartedAt: accepted1.launchStartedAt,
          now: accepted1.launchStartedAt + 4.5,
          alive: true,
          identityMatches: true
        ),
        "expiring accepted helper is not reused after late-block retry"
      )
      let second = LiteTrayHandoffRunner.performHandoff(
        mainAppURL: mainAppURL,
        staleIdentities: [accepted1.identity],
        requestStartedAt: now()
      )
      guard case .success(let accepted2) = second else {
        bridgeCheck(false, "second handoff launches a fresh helper")
        LiteTrayHandoffRunner.terminateAcceptedHelper(accepted1)
        break
      }
      bridgeCheck(
        accepted2.identity.pid != accepted1.identity.pid,
        "fresh handoff uses a new helper PID"
      )
      bridgeCheck(
        !LiteTrayProcess.isSameLiveProcess(accepted1.identity),
        "old helper is terminated before replacement returns"
      )
      bridgeCheck(
        LiteTrayProcess.isSameLiveProcess(accepted2.identity),
        "replacement helper is live"
      )
      LiteTrayHandoffRunner.terminateAcceptedHelper(accepted2)
      bridgeCheck(
        !LiteTrayProcess.isSameLiveProcess(accepted2.identity),
        "accepted helper cleanup releases the lock"
      )
      bridgeCheck(
        LiteTrayHandoffPolicy.evaluateAcceptedSuccess(
          alive: false,
          identityMatches: false,
          launchStartedAt: accepted2.launchStartedAt,
          requestStartedAt: now(),
          now: now()
        ) == .helperDead,
        "helper death before response is rejected"
      )
      bridgeCheck(
        LiteTrayHandoffPolicy.evaluateAcceptedSuccess(
          alive: true,
          identityMatches: true,
          launchStartedAt: accepted2.launchStartedAt,
          requestStartedAt: now() - 4.5,
          now: now()
        ) == .responseExpired,
        "late response after timeout budget is rejected"
      )
      bridgeCheck(
        LiteTrayHandoffPolicy.evaluateAcceptedSuccess(
          alive: true,
          identityMatches: true,
          launchStartedAt: now() - 2.0,
          requestStartedAt: now() - 2.0,
          now: now()
        ) == .insufficientGrace,
        "success with insufficient takeover grace is rejected"
      )
      print("BRIDGE_OK \(mode)")

    case "expect-timeout":
      let startedAt = now()
      let outcome = LiteTrayHandoffRunner.performHandoff(
        mainAppURL: mainAppURL,
        staleIdentities: [],
        requestStartedAt: startedAt,
        launchTimeout: launchTimeout
      )
      let elapsed = now() - startedAt
      switch outcome {
      case .success(let accepted):
        bridgeCheck(false, "hanging helper must not be accepted")
        LiteTrayHandoffRunner.terminateAcceptedHelper(accepted)
      case .failure(let error):
        bridgeCheck(error == .helperTimeout, "hanging helper returns helperTimeout")
      }
      bridgeCheck(elapsed < 2.5, "helper timeout stays bounded")
      print("BRIDGE_OK \(mode)")

    case "expect-exit":
      let outcome = LiteTrayHandoffRunner.performHandoff(
        mainAppURL: mainAppURL,
        staleIdentities: [],
        requestStartedAt: now(),
        launchTimeout: launchTimeout
      )
      switch outcome {
      case .success(let accepted):
        bridgeCheck(false, "helper exiting before READY must not be accepted")
        LiteTrayHandoffRunner.terminateAcceptedHelper(accepted)
      case .failure(let error):
        bridgeCheck(error == .helperExited, "early helper exit returns helperExited")
      }
      print("BRIDGE_OK \(mode)")

    default:
      bridgeCheck(false, "unknown bridge test mode \(mode)")
    }

    if bridgeFailures > 0 {
      print("BRIDGE_FAILURES \(bridgeFailures)")
      exit(1)
    }
    print("ALL BRIDGE TESTS PASSED")
  }
}
