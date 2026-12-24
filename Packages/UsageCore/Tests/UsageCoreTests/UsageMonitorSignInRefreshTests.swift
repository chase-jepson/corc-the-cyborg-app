import Foundation
import SessionAllocation
import XCTest
@testable import UsageCore

/// Provider parity PP4, review M1 (R2): when a sign-in session ends, its account is read again AT ONCE.
/// "Refresh now" starts no probe within 30 s of the last one, and a sign-in that ends 20 s after the
/// ask's refresh would otherwise keep "not signed in" through the failure backoff (5–30 minutes).
/// The opt-in lives in memory, so no defaults suite is made.
@MainActor
final class UsageMonitorSignInRefreshTests: XCTestCase {
  private let t0 = Date(timeIntervalSince1970: 1_790_000_040)
  private var clock: TestClock!
  private var runner: ScriptedRunner!
  private var script: OutcomeScript!
  private var monitors: [UsageMonitor] = []
  private let signedIn = ProbeOutcome.reading(
    UsageReading(
      plan: "max", fiveHour: nil, weekly: UsageWindow(usedPercent: 10, resetsAt: nil),
      observedAt: Date(timeIntervalSince1970: 1_790_000_040), source: .live))

  override func setUp() async throws {
    clock = TestClock(t0)
    runner = ScriptedRunner(stdout: Data())
    script = OutcomeScript(.failure(.notSignedIn))
  }

  override func tearDown() async throws {
    monitors.forEach { $0.stop() }
    monitors = []
  }

  private func monitor(isEnabled: Bool = true) -> UsageMonitor {
    let script = script!
    let probe = UsageAccountProbe(
      subscription: .claudePersonal,
      makeCommand: {
        ProbeCommand(
          executableURL: URL(fileURLWithPath: "/private/tmp/usage-tests/claude"), arguments: [], environment: [:],
          workingDirectory: URL(fileURLWithPath: "/private/tmp"), standardInput: Data(), timeout: 1,
          isAnswered: { _ in true })
      },
      parse: { _, _ in script.outcome })
    let box = OptInBox(isEnabled: isEnabled)
    let monitor = UsageMonitor(
      probes: [probe], runner: runner, optIn: UsageOptIn(load: { box.isEnabled }, save: { box.isEnabled = $0 }),
      clock: clock.usageClock)
    monitors.append(monitor)
    return monitor
  }

  /// ⟲ Inside the refresh debounce, "Refresh now" starts nothing, but a sign-in's end probes the
  /// account now, and the new reading clears "not signed in".
  func testASignInEndProbesInsideTheRefreshDebounce() async {
    let monitor = monitor()
    await monitor.refresh()
    XCTAssertEqual(monitor.account(for: .claudePersonal)?.failure, .notSignedIn)
    script.outcome = signedIn
    clock.advance(20)

    await monitor.refresh()
    XCTAssertEqual(runner.runCount, 1, "Refresh now is debounced for 30 s")

    await monitor.refreshAfterSignIn(.claudePersonal)
    XCTAssertEqual(runner.runCount, 2)
    XCTAssertNil(monitor.account(for: .claudePersonal)?.failure)
    XCTAssertEqual(ReadinessSignalMapper.signal(for: monitor.account(for: .claudePersonal)), .signedIn)
  }

  /// ⟲ A failure backoff does not hold it back either.
  func testASignInEndProbesDuringAFailureBackoff() async {
    let monitor = monitor()
    _ = await monitor.step(.claudePersonal)
    XCTAssertEqual(monitor.account(for: .claudePersonal)?.failure, .notSignedIn)
    script.outcome = signedIn
    clock.advance(60)

    await monitor.refreshAfterSignIn(.claudePersonal)

    XCTAssertEqual(runner.runCount, 2)
    XCTAssertNil(monitor.account(for: .claudePersonal)?.failure)
  }

  /// ⟲ A probe still running when the sign-in ends started before it: wait for it, then probe again.
  func testAProbeRunningAtTheSignInEndIsFollowedByANewOne() async {
    let monitor = monitor()
    runner.hold()
    let early = Task { await monitor.refresh() }
    await runner.waitForRuns(1)
    let afterSignIn = Task { await monitor.refreshAfterSignIn(.claudePersonal) }
    await Task.yield()
    script.outcome = signedIn
    runner.release()
    await early.value
    await afterSignIn.value

    XCTAssertEqual(runner.runCount, 2)
    XCTAssertNil(monitor.account(for: .claudePersonal)?.failure)
  }

  /// With usage off nothing probes, as for every other refresh.
  func testUsageOffProbesNothing() async {
    let monitor = monitor(isEnabled: false)
    await monitor.refreshAfterSignIn(.claudePersonal)
    XCTAssertEqual(runner.runCount, 0)
  }
}
