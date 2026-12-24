import Foundation
import SessionAllocation
import XCTest
@testable import UsageCore

/// Provider parity PP1 #1 (A6) — the monitor keeps the newest probe's failure TYPED on `AccountUsage`,
/// because `UsageState` keeps only its text. The opt-in lives in memory, so no defaults suite is made.
@MainActor
final class UsageMonitorFailureTests: XCTestCase {
  private let t0 = Date(timeIntervalSince1970: 1_790_000_040)
  private var clock: TestClock!
  private var runner: ScriptedRunner!
  private var monitors: [UsageMonitor] = []

  override func setUp() async throws {
    clock = TestClock(t0)
    runner = ScriptedRunner(stdout: Data())
  }

  override func tearDown() async throws {
    monitors.forEach { $0.stop() }
    monitors = []
  }

  /// A Claude account whose next probe answers with `script.outcome`.
  private func scriptedProbe(_ script: OutcomeScript) -> UsageAccountProbe {
    UsageAccountProbe(
      subscription: .claudePersonal,
      makeCommand: {
        ProbeCommand(
          executableURL: URL(fileURLWithPath: "/private/tmp/usage-tests/claude"), arguments: [], environment: [:],
          workingDirectory: URL(fileURLWithPath: "/private/tmp"), standardInput: Data(), timeout: 1,
          isAnswered: { _ in true })
      },
      parse: { _, _ in script.outcome })
  }

  /// A monitor with usage ON, kept in memory.
  private func monitor(_ probe: UsageAccountProbe) -> UsageMonitor {
    let switchBox = OptInBox(isEnabled: true)
    let optIn = UsageOptIn(load: { switchBox.isEnabled }, save: { switchBox.isEnabled = $0 })
    let monitor = UsageMonitor(probes: [probe], runner: runner, optIn: optIn, clock: clock.usageClock)
    monitors.append(monitor)
    return monitor
  }

  /// ⟲ A "not signed in" probe reaches `AccountUsage` typed, beside its text, and readiness reads it.
  func testNotSignedInProbeIsExposedTyped() async {
    let monitor = monitor(scriptedProbe(OutcomeScript(.failure(.notSignedIn))))
    _ = await monitor.step(.claudePersonal)
    let account = monitor.account(for: .claudePersonal)
    XCTAssertEqual(account?.state, .unavailable(reason: "not signed in"))
    XCTAssertEqual(account?.failure, .notSignedIn)
    XCTAssertEqual(ReadinessSignalMapper.signal(for: account), .noSubscriptionSignIn)
  }

  /// ⟲ A failure from building the command (the config folder is gone) is typed too.
  func testCommandFailureIsExposedTyped() async {
    let probe = UsageAccountProbe(
      subscription: .claudePersonal, makeCommand: { () throws(UsageFailure) in throw .configDirMissing },
      parse: { _, _ in .unsupported })
    let monitor = monitor(probe)
    _ = await monitor.step(.claudePersonal)
    XCTAssertEqual(monitor.account(for: .claudePersonal)?.failure, .configDirMissing)
    XCTAssertEqual(runner.runCount, 0)
  }

  /// ⟲ Turning usage off hides the failure with the rest of the account's result.
  func testTurningUsageOffHidesTheFailure() async {
    let monitor = monitor(scriptedProbe(OutcomeScript(.failure(.notSignedIn))))
    _ = await monitor.step(.claudePersonal)
    monitor.setEnabled(false)
    let account = monitor.account(for: .claudePersonal)
    XCTAssertEqual(account?.state, .off)
    XCTAssertNil(account?.failure)
    XCTAssertEqual(ReadinessSignalMapper.signal(for: account), .unknown)
  }

  /// ⟲ A later reading clears the failure: only the newest probe counts.
  func testALaterReadingClearsTheFailure() async {
    let script = OutcomeScript(.failure(.notSignedIn))
    let monitor = monitor(scriptedProbe(script))
    _ = await monitor.step(.claudePersonal)
    XCTAssertEqual(monitor.account(for: .claudePersonal)?.failure, .notSignedIn)

    script.outcome = .reading(
      UsageReading(plan: "max", fiveHour: nil, weekly: UsageWindow(usedPercent: 20), observedAt: t0, source: .live))
    clock.advance(PollPolicy().backoffSteps[0])
    _ = await monitor.step(.claudePersonal)
    XCTAssertEqual(runner.runCount, 2)
    XCTAssertNil(monitor.account(for: .claudePersonal)?.failure)
    XCTAssertEqual(ReadinessSignalMapper.signal(for: monitor.account(for: .claudePersonal)), .signedIn)
  }
}

/// The outcome a scripted probe answers with; a test may change it between probes.
final class OutcomeScript: @unchecked Sendable {
  private let lock = NSLock()
  private var current: ProbeOutcome

  init(_ outcome: ProbeOutcome) { current = outcome }

  var outcome: ProbeOutcome {
    get { lock.withLock { current } }
    set { lock.withLock { current = newValue } }
  }
}

/// The "Show usage" switch, in memory.
final class OptInBox {
  var isEnabled: Bool

  init(isEnabled: Bool) { self.isEnabled = isEnabled }
}
