#if DEBUG
import AgentSignalsCore
import Foundation
@testable import OrchestrationCore
import SessionAllocation
import XCTest

/// Debug ▸ Simulate … (core-three §10; V1 F3.7, F4.1–F4.3): each simulation's spool lines, read back as
/// the App reads the spool, drive the pane's state and its limit watch the way a real Claude session's
/// would — so the banners, the stale path and Show Pane, and the full-context path are reachable in
/// headed QA.
final class SignalSimulationTests: XCTestCase {
  private typealias Harness = LimitWatchHarness

  private let reading = ContextReading(
    provider: .claude, generation: 1, label: .exact, usedPercent: 42, usedTokens: 84_000, windowTokens: 200_000,
    observedAt: Harness.hitAt.addingTimeInterval(-30), source: .claudeStatusLine, reason: "Claude's status line.")

  private func pane(
    _ provider: Provider = .claude, reading: ContextReading? = nil, version: String? = "2.1.293"
  ) -> SignalSimulation.Pane {
    SignalSimulation.Pane(
      agent: "agent", generation: 1, provider: provider, transcriptPath: "/private/tmp/commandos-sim/t.jsonl",
      reportedVersion: version, reading: reading ?? self.reading)
  }

  /// A Claude pane past its first turn, at 3:05 PM, takes the simulation's lines.
  private func simulated(_ simulation: SignalSimulation) throws -> Harness {
    let harness = Harness()
    harness.ranOneTurn()
    harness.advance(to: Harness.hitAt)
    for line in try simulation.lines(for: pane(), at: Harness.hitAt).get() { harness.spool(line) }
    return harness
  }

  private func isLimitBlocked(_ state: AgentInputState) -> Bool {
    if case .limitBlocked = state { return true }
    return false
  }

  /// ⟲ (F4.1) The plain usage limit, as before: no window and no reset time.
  func testAUsageLimitHasNoResetTime() throws {
    let harness = try simulated(.usageLimit)
    XCTAssertTrue(isLimitBlocked(harness.machine.state))
    XCTAssertEqual(harness.banner?.text, "Claude usage limit reached. Resets: unknown.")
  }

  /// ⟲ (F4.2) A reset a minute away: Claude "should continue on its own at 3:06 PM"; with no turn 5 minutes
  /// past it, the stale path with Show Pane (F4.3).
  func testAResetSoonSaysWhenThenTakesTheStalePath() throws {
    let harness = try simulated(.usageLimitResettingSoon)
    XCTAssertTrue(isLimitBlocked(harness.machine.state))
    XCTAssertEqual(harness.banner?.text, "Claude 5-hour limit reached. Claude should continue on its own at 3:06 PM.")
    harness.tick(at: Harness.hitAt.addingTimeInterval(SignalSimulation.resetDelay + 300))
    XCTAssertEqual(harness.banner?.text, "Claude didn't continue on its own — check the pane and choose there.")
    XCTAssertEqual(harness.banner?.buttons.first, AutomationBannerButton("Show Pane", action: .showPane))
  }

  /// ⟲ (F4.3) Claude's stale notice: the stale path and Show Pane at once.
  func testAStaleNoticeShowsThePaneAtOnce() throws {
    let harness = try simulated(.usageLimitStale)
    XCTAssertEqual(harness.banner?.text, "Claude didn't continue on its own — check the pane and choose there.")
    XCTAssertEqual(harness.banner?.buttons.first, AutomationBannerButton("Show Pane", action: .showPane))
  }

  /// ⟲ (F4.2) Claude's auto-continue is off: it waits at its limit screen.
  func testAutoContinueOffShowsTheLimitScreen() throws {
    let harness = try simulated(.usageLimitAutoContinueOff)
    XCTAssertEqual(harness.banner?.text, "Claude is waiting at its limit screen — choose in the pane.")
  }

  /// ⟲ (F3.7) A full context: the pane is context-exhausted, with the request and the window; the limit
  /// watch shows nothing (it is F3's banner).
  func testAFullContextExhaustsThePane() throws {
    let harness = try simulated(.fullContext)
    guard case .contextExhausted(let exhaustion) = harness.machine.state else {
      return XCTFail("not a full context: \(harness.machine.state)")
    }
    XCTAssertEqual(exhaustion, ContextExhaustion(source: .failedTurn, requestTokens: 202_000, limitTokens: 200_000))
    XCTAssertNil(harness.banner)
  }

  /// ⟲ The reset's status line repeats the pane's context reading and version, so the meter, the version
  /// gate and the self-check see nothing new; only the 5-hour window reads full until the reset.
  func testTheResetStatusLineRepeatsTheContextAndTheVersion() throws {
    let lines = try SignalSimulation.usageLimitResettingSoon.lines(for: pane(), at: Harness.hitAt).get()
    guard case .statusLine(let sample) = SignalSpoolReader(agent: nil, generation: 1, subscription: .claudePersonal)
      .read(line: try XCTUnwrap(lines.first))
    else { return XCTFail("the first line is not a status line") }
    XCTAssertEqual(sample.windowTokens, 200_000)
    XCTAssertEqual(sample.usedPercentage, 42)
    XCTAssertEqual(sample.contextTokens, 84_000)
    XCTAssertEqual(sample.version, "2.1.293")
    XCTAssertEqual(sample.missingFields, [])
    XCTAssertEqual(sample.fiveHour, RateWindowSample(usedPercentage: 100, resetsAt: Harness.hitAt.addingTimeInterval(60)))
    XCTAssertNil(sample.sevenDay)
  }

  /// The Claude-only simulations refuse a Codex pane; the reset needs the pane's status-line reading and
  /// version. The plain usage limit takes any pane, as its rollout's limit (below).
  func testAPaneThatCantTakeASimulationIsRefused() throws {
    for simulation in SignalSimulation.allCases where !simulation.isAvailable(for: .codex) {
      XCTAssertEqual(simulation.input(for: pane(.codex), at: Harness.hitAt).failure, .claudeOnly, "\(simulation)")
    }
    XCTAssertEqual(
      Set(SignalSimulation.allCases.filter { $0.isAvailable(for: .codex) }), [.usageLimit, .usageLimitResettingSoon])
    let none = ContextReading(
      provider: .claude, label: .unavailable, usedPercent: nil, usedTokens: nil, windowTokens: nil, observedAt: nil,
      source: .none, reason: "No reading yet.")
    XCTAssertEqual(
      SignalSimulation.usageLimitResettingSoon.lines(for: pane(reading: none), at: Harness.hitAt).failure,
      .noStatusLineReading)
    XCTAssertEqual(
      SignalSimulation.usageLimitResettingSoon.lines(for: pane(version: nil), at: Harness.hitAt).failure,
      .noStatusLineReading)
  }

  // MARK: A Codex pane (lane-simcodex)

  /// A Claude pane gets its spool lines, exactly as `lines(for:)` writes them.
  func testAClaudePaneStillGetsItsSpoolLines() throws {
    for simulation in SignalSimulation.allCases {
      let lines = try simulation.lines(for: pane(), at: Harness.hitAt).get()
      XCTAssertEqual(try simulation.input(for: pane(), at: Harness.hitAt).get(), .spool(lines), "\(simulation)")
    }
  }

  /// A Codex pane's limit is rollout records, never a Claude hook line: that line has no `transcript_path`
  /// and the pane's self-check read it as a changed contract, which paused automation and Hand Off.
  func testACodexPaneGetsRolloutRecordsNotAClaudeHook() throws {
    for simulation in [SignalSimulation.usageLimit, .usageLimitResettingSoon] {
      guard case .rollout(let records) = try simulation.input(for: pane(.codex), at: Harness.hitAt).get() else {
        return XCTFail("\(simulation): not rollout records")
      }
      XCTAssertEqual(records.count, simulation == .usageLimit ? 2 : 3, "\(simulation)")
      XCTAssertTrue(records.allSatisfy { String(decoding: $0, as: UTF8.self).contains("\"event_msg\"") })
    }
  }

  private func codexSignals() -> AgentPaneSignals {
    AgentPaneSignals(
      .init(
        agent: "agent", generation: 1, subscription: .codexPersonal, spoolPath: "/private/tmp/commandos-sim/signals.jsonl",
        launchedAt: Harness.hitAt.addingTimeInterval(-600), launchVersion: "0.166.0", expectsStatusLine: false))
  }

  /// Folded as the pane folds its own rollout, the plain simulation is a Codex limit: the pane is limit-blocked, its
  /// self-check holds no finding, and its write gate is not the "changed in a way Corc can't read" pause.
  func testTheCodexLimitReachesTheLimitStateWithNoDrift() throws {
    guard case .rollout(let records) = try SignalSimulation.usageLimit.input(for: pane(.codex), at: Harness.hitAt).get()
    else { return XCTFail("not rollout records") }
    let step = codexSignals().foldingSimulatedRollout(records, now: Harness.hitAt)
    XCTAssertTrue(isLimitBlocked(step.signals.machine.state), "\(step.signals.machine.state)")
    if case .failed(let findings) = step.signals.selfCheck.result { XCTFail("self-check failed: \(findings)") }
    let gate = step.signals.writeGate(SignalSupport(isCodexWriteEnabled: true))
    if case .paused(.contractChanged) = gate { XCTFail("paused as a changed contract: \(gate)") }

    // The same signals through the limit watch: the Codex banner, with Hand Off to Claude offered.
    let harness = Harness(.codexPersonal)
    harness.policy = .ask
    harness.isUsageOn = true
    harness.target = Harness.claudeTarget
    harness.ranOneTurn()
    harness.advance(to: Harness.hitAt)
    for case .signal(let signal) in step.events { harness.send(signal.kind, at: signal.at) }
    XCTAssertEqual(harness.banner?.text, "Codex usage limit reached. Resets: unknown.")
    XCTAssertEqual(
      harness.banner?.buttons,
      [AutomationBannerButton("Hand Off to Claude Now", action: .handOffNow), AutomationBannerButton("Do Nothing", action: .dismiss)])
  }

  /// ⟲ headed-1107d F2: a hand-off at a simulated Codex limit didn't finish, and the owner simulated the limit again. That
  /// second limit is a new one, as the pane folds it in one drain: the banner offers the hand-off again, not the old
  /// failure. A simulated turn starts before it fails, as a real one does: with one stamp, the failure read as part of
  /// the resume its start made, and the limit was lost.
  func testASecondCodexLimitOffersTheHandOffAgain() throws {
    let harness = Harness(.codexPersonal)
    harness.policy = .ask
    harness.isUsageOn = true
    harness.target = Harness.claudeTarget
    var signals = codexSignals()
    func simulate(at time: Date) throws {
      guard case .rollout(let records) = try SignalSimulation.usageLimit.input(for: pane(.codex), at: time).get()
      else { return XCTFail("not rollout records") }
      let step = signals.foldingSimulatedRollout(records, now: time)
      signals = step.signals
      harness.drained(step, at: time)
    }
    let offer = [
      AutomationBannerButton("Hand Off to Claude Now", action: .handOffNow), AutomationBannerButton("Do Nothing", action: .dismiss),
    ]
    try simulate(at: Harness.hitAt)
    XCTAssertEqual(harness.banner?.text, "Codex usage limit reached. Resets: unknown.")
    XCTAssertEqual(harness.banner?.buttons, offer)
    harness.handOffFailed("the fresh session didn't start (Open this folder once with Claude first)")
    XCTAssertEqual(harness.banner?.buttons.contains { $0.action == .handOffNow }, false, "the failure shows, with no Hand Off")
    try simulate(at: Harness.hitAt.addingTimeInterval(260))
    XCTAssertEqual(harness.banner?.text, "Codex usage limit reached. Resets: unknown.")
    XCTAssertEqual(harness.banner?.buttons, offer)
  }

  /// The reset a minute away: the Codex limit reads the turn's window and its reset, the way a real hit's token count gives them.
  func testTheCodexResetSoonCarriesItsWindowAndReset() throws {
    guard case .rollout(let records) = try SignalSimulation.usageLimitResettingSoon.input(for: pane(.codex), at: Harness.hitAt).get()
    else { return XCTFail("not rollout records") }
    let step = codexSignals().foldingSimulatedRollout(records, now: Harness.hitAt)
    guard case .limitBlocked(let hit) = step.signals.machine.state else { return XCTFail("\(step.signals.machine.state)") }
    XCTAssertEqual(hit.window, .fiveHour)
    XCTAssertEqual(hit.resetsAt, Harness.hitAt.addingTimeInterval(SignalSimulation.resetDelay))
    if case .failed(let findings) = step.signals.selfCheck.result { XCTFail("self-check failed: \(findings)") }
  }
}

extension Result {
  fileprivate var failure: Failure? {
    if case .failure(let error) = self { return error }
    return nil
  }
}
#endif
