import SessionAllocation
import XCTest
@testable import UsageCore

/// review-pp5 LOW-1, end to end: the sign-in check said "signed out", then Chase signed in from a
/// terminal. The next usage reading is newer, so it counts at once — the Settings row reads "signed in"
/// and New Session stops asking — and the account is checked again, so the check agrees too. Usage runs
/// on a hand-moved clock and the check on a gated fake runner: no process, no real time.
@MainActor
final class SignInRecencyTests: XCTestCase {
  private let t0 = Date(timeIntervalSince1970: 1_790_000_040)
  private let claudePath = "/private/tmp/bin/claude"

  private func checkProbe() -> SignInProbe {
    SignInProbe(
      subscription: .claudePersonal,
      makeCommand: { [claudePath] in
        SignInCommand(
          executableURL: URL(fileURLWithPath: claudePath), arguments: ClaudeSignInCommand.arguments,
          environment: [:], workingDirectory: URL(fileURLWithPath: "/private/tmp"), timeout: 5)
      },
      parse: { exitCode, stdout, _ in ClaudeSignInParser.signal(exitCode: exitCode, stdout: stdout) })
  }

  /// Reads the plan, observed when the probe finishes — as the real parsers date a reading.
  private func usageProbe() -> UsageAccountProbe {
    UsageAccountProbe(
      subscription: .claudePersonal,
      makeCommand: {
        ProbeCommand(
          executableURL: URL(fileURLWithPath: "/private/tmp/usage-tests/claude"), arguments: [], environment: [:],
          workingDirectory: URL(fileURLWithPath: "/private/tmp"), standardInput: Data(), timeout: 1,
          isAnswered: { _ in true })
      },
      parse: { _, observedAt in
        .reading(
          UsageReading(plan: "max", fiveHour: nil, weekly: UsageWindow(usedPercent: 20), observedAt: observedAt, source: .live))
      })
  }

  /// What the Settings row and the launch forms read for the account (`ProviderReadinessSource`).
  private func readiness(usage: UsageMonitor, signIn: SignInMonitor) -> AccountReadiness {
    let account = usage.account(for: .claudePersonal)
    return AccountReadiness(
      AccountReadinessFacts(
        isInstalled: true, hasAccountFolder: true, usage: ReadinessSignalMapper.signal(for: account),
        usageAt: ReadinessSignalMapper.signalDate(for: account, policy: usage.freshnessPolicy),
        signInCheck: signIn.signal(for: .claudePersonal),
        signInCheckAt: signIn.checkedAt(for: .claudePersonal)))
  }

  private func waitUntil(_ label: String, _ condition: () -> Bool) async {
    for _ in 0..<500 where !condition() {
      try? await Task.sleep(for: .milliseconds(10))
    }
    XCTAssertTrue(condition(), "timed out waiting: \(label)")
  }

  /// ⟲ The terminal sign-in: after the next usage reading, readiness is "ready" at once, New Session
  /// does not ask, and the check runs again and agrees.
  func testSignInFromATerminalIsBelievedAfterTheNextUsageReading() async {
    let clock = TestClock(t0)
    let signedOut = SignInRunResult(
      exitCode: 1, stdout: Data(#"{"loggedIn":false,"authMethod":"none"}"#.utf8), stderr: Data())
    let signedIn = SignInRunResult(
      exitCode: 0, stdout: Data(#"{"loggedIn":true,"authMethod":"claude.ai"}"#.utf8), stderr: Data())
    let checks = GatedSignInRunner(results: [claudePath: [signedOut, signedIn]])
    let signIn = SignInMonitor(probes: [checkProbe()], runner: checks, runsChecks: true, now: { clock.now })
    let switchBox = OptInBox(isEnabled: true)
    let usage = UsageMonitor(
      probes: [usageProbe()],
      runner: ScriptedRunner(stdout: Data()),
      optIn: UsageOptIn(load: { switchBox.isEnabled }, save: { switchBox.isEnabled = $0 }), clock: clock.usageClock)
    defer { usage.stop() }
    usage.didFinishProbe = { signIn.usageDidRead($0) }

    // At launch the check says "signed out" and usage has no reading yet.
    await signIn.checkAll()
    XCTAssertEqual(readiness(usage: usage, signIn: signIn), .signedOut)

    // Chase signs in from a terminal; two minutes later usage reads the plan — newer than the check even
    // as a snapshot up to 60 s old (review-pp5 LOW-A). The re-check is held, so the reading alone must
    // decide.
    checks.close()
    clock.advance(120)
    _ = await usage.step(.claudePersonal)
    let afterReading = readiness(usage: usage, signIn: signIn)
    XCTAssertEqual(afterReading, .ready, "a reading newer than the check still read signed out")
    XCTAssertEqual(
      LaunchProviderChoice.start(
        provider: .claude, readiness: LaunchReadiness(providers: ProviderReadiness(accounts: [.claudePersonal: afterReading]))),
      .quiet)

    // And the check runs again, so it agrees on its own.
    await waitUntil("the account was checked again") { checks.runCount == 2 }
    checks.open()
    await waitUntil("the new check answered") { signIn.signal(for: .claudePersonal) == .signedIn }
    XCTAssertEqual(readiness(usage: usage, signIn: signIn), .ready)
  }

  /// ⟲ Review-lows INFO-1, LOW-A's trade-off pinned: a reading within a minute of a "signed out" check
  /// may be a snapshot from before it, so it does not beat the check — readiness stays "signed out" and
  /// New Session still asks. The reading turned usage to "signed in", so the account is checked again,
  /// and once that check answers, readiness is "ready".
  func testAReadingWithinAMinuteOfASignedOutCheckWaitsForTheReCheck() async {
    let clock = TestClock(t0)
    let signedOut = SignInRunResult(
      exitCode: 1, stdout: Data(#"{"loggedIn":false,"authMethod":"none"}"#.utf8), stderr: Data())
    let signedIn = SignInRunResult(
      exitCode: 0, stdout: Data(#"{"loggedIn":true,"authMethod":"claude.ai"}"#.utf8), stderr: Data())
    let checks = GatedSignInRunner(results: [claudePath: [signedOut, signedIn]])
    let signIn = SignInMonitor(probes: [checkProbe()], runner: checks, runsChecks: true, now: { clock.now })
    let switchBox = OptInBox(isEnabled: true)
    let usage = UsageMonitor(
      probes: [usageProbe()], runner: ScriptedRunner(stdout: Data()),
      optIn: UsageOptIn(load: { switchBox.isEnabled }, save: { switchBox.isEnabled = $0 }), clock: clock.usageClock)
    defer { usage.stop() }
    usage.didFinishProbe = { signIn.usageDidRead($0) }
    await signIn.checkAll()
    XCTAssertEqual(readiness(usage: usage, signIn: signIn), .signedOut)

    checks.close()
    clock.advance(60)
    _ = await usage.step(.claudePersonal)
    let afterReading = readiness(usage: usage, signIn: signIn)
    XCTAssertEqual(afterReading, .signedOut, "a reading that may be from before the check beat it")
    XCTAssertNotEqual(
      LaunchProviderChoice.start(
        provider: .claude, readiness: LaunchReadiness(providers: ProviderReadiness(accounts: [.claudePersonal: afterReading]))),
      .quiet, "New Session must still ask")

    await waitUntil("the account was checked again") { checks.runCount == 2 }
    checks.open()
    await waitUntil("the new check answered") { signIn.signal(for: .claudePersonal) == .signedIn }
    XCTAssertEqual(readiness(usage: usage, signIn: signIn), .ready)
  }
}
