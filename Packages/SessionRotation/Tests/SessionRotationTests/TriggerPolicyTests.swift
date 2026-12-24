import AgentStateCore
import Foundation
import SessionAllocation
import XCTest
@testable import SessionRotation

/// S3 #2–#3 — the trigger policy v2 and the safe point, one rule per test. Every input comes with the
/// observation; nothing is fixed at init.
final class TriggerPolicyTests: XCTestCase {
  private let policy = RotationTriggerPolicy()
  private let agent = AgentRef(agentID: AgentID(), generation: .first)
  private let now = Date(timeIntervalSince1970: 1_800_000_000)
  private let codex = RotationTarget(account: .codexPersonal, model: "gpt-6-sol")

  private func observation(
    fraction: Double? = nil, confidence: ContextConfidence = .exact, tokens: Int? = nil,
    input: RotationInputState = .atPrompt, settings: RotationTrigger = RotationTrigger(minimumNotice: 0),
    work: GenerationWork = .none, usage: UsagePressure? = nil, protected: [ProtectedOperation] = [],
    optedOut: Bool = false, reading: RotationReading? = nil
  ) -> RotationObservation {
    let made = reading ?? ((fraction != nil || tokens != nil) ? RotationReading(
      generation: agent.generation, fraction: fraction, usedTokens: tokens ?? fraction.map { Int($0 * 1_000_000) },
      windowTokens: fraction == nil ? nil : 1_000_000,
      confidence: confidence, source: .statusLine, isAfterLastTurnEnd: true) : nil)
    return RotationObservation(
      agent: agent, reading: made, work: work, input: input, protectedOperations: protected,
      usagePressure: usage, settings: settings, isOptedOut: optedOut)
  }

  private func decide(
    _ observation: RotationObservation, episode: RotationEpisode = .none, guards: RotationGuards = .none,
    request: RotationPlan? = nil, at time: Date? = nil
  ) -> PolicyDecision {
    policy.decide(PolicyInput(observation: observation, episode: episode, guards: guards, request: request, now: time ?? now))
  }

  private func reason(_ decision: PolicyDecision) -> RotationReason? {
    switch decision {
    case .nominal: nil
    case .waiting(_, let plan, _, _): plan.reason
    case .start(let plan, _): plan.reason
    }
  }

  private func wait(_ decision: PolicyDecision) -> RotationWait? {
    if case .waiting(_, _, let wait, _) = decision { return wait }
    return nil
  }

  // MARK: Triggers

  func testBelowThePendingThresholdIsNominal() {
    XCTAssertEqual(decide(observation(fraction: 0.69)), .nominal)
  }

  func testPendingThresholdStartsAtASafePoint() {
    XCTAssertEqual(reason(decide(observation(fraction: 0.70))), .context)
    guard case .start(_, let isForced) = decide(observation(fraction: 0.72)) else { return XCTFail("expected start") }
    XCTAssertFalse(isForced)
  }

  func testSettingsComeWithEachObservation() {  // S3 #2
    let lower = RotationTrigger(softThreshold: 0.5, minimumNotice: 0)
    XCTAssertEqual(decide(observation(fraction: 0.55)), .nominal)
    XCTAssertEqual(reason(decide(observation(fraction: 0.55, settings: lower))), .context)
  }

  func testStaleOrUnavailableReadingNeverFiresOffItsNumber() {  // I6
    XCTAssertEqual(decide(observation(fraction: 0.97, confidence: .stale)), .nominal)
    XCTAssertEqual(decide(observation(fraction: 0.97, confidence: .unavailable)), .nominal)
  }

  func testTokenCapFiresWhenSet() {  // PF4
    let capped = RotationTrigger(tokenCap: 300_000, minimumNotice: 0)
    XCTAssertEqual(decide(observation(fraction: 0.31, settings: capped)).isNominal, false)
    XCTAssertEqual(reason(decide(observation(fraction: 0.31, settings: capped))), .tokens)
    XCTAssertEqual(decide(observation(fraction: 0.31)), .nominal)
  }

  func testBudgetCarriesASessionWithNoReading() {
    let turns = GenerationWork(turns: 40, workingTime: 0, compacted: false)
    let time = GenerationWork(turns: 3, workingTime: 2 * 60 * 60, compacted: false)
    XCTAssertEqual(reason(decide(observation(work: turns))), .budget)
    XCTAssertEqual(reason(decide(observation(work: time))), .budget)
    XCTAssertEqual(decide(observation(work: GenerationWork(turns: 39, workingTime: 7_000, compacted: false))), .nominal)
  }

  func testBudgetDoesNotApplyToALiveReading() {
    let turns = GenerationWork(turns: 400, workingTime: 0, compacted: false)
    XCTAssertEqual(decide(observation(fraction: 0.2, work: turns)), .nominal)
  }

  func testCompactionIsATrigger() {
    XCTAssertEqual(reason(decide(observation(work: GenerationWork(turns: 1, workingTime: 0, compacted: true)))), .compaction)
  }

  func testUsagePressureCarriesItsTargetAndHandoff() {
    guard case .start(let near, _) = decide(observation(usage: .near(codex))) else { return XCTFail("expected start") }
    XCTAssertEqual(near, RotationPlan(reason: .usageNear, origin: .agentWritten, target: codex, initiator: .automatic))
    guard case .start(let limit, let isForced) = decide(observation(input: .limitBlocked, usage: .limit(codex))) else {
      return XCTFail("expected start")
    }
    XCTAssertEqual(limit, RotationPlan(reason: .usageLimit, origin: .commandOSBuilt, target: codex, initiator: .automatic))
    XCTAssertTrue(isForced)
  }

  // MARK: Holds

  func testMinimumNoticeHoldsAnAutomaticStart() {  // PF14
    let settings = RotationTrigger(minimumNotice: 120)
    let decision = decide(observation(fraction: 0.75, settings: settings))
    XCTAssertEqual(decision, .waiting(
      phase: .pending, plan: RotationPlan(reason: .context, origin: .agentWritten, target: nil, initiator: .automatic),
      wait: .notice(until: now.addingTimeInterval(120)), isForced: false))
    let episode = RotationEpisode(pendingSince: now)
    XCTAssertNotNil(wait(decide(observation(fraction: 0.75, settings: settings), episode: episode, at: now.addingTimeInterval(119))))
    XCTAssertEqual(reason(decide(observation(fraction: 0.75, settings: settings), episode: episode, at: now.addingTimeInterval(120))), .context)
  }

  func testRotateNowSkipsTheNoticeButNotTheSafePoint() {
    let settings = RotationTrigger(minimumNotice: 120)
    let rotateNow = RotationPlan(reason: .owner, origin: .agentWritten, target: nil, initiator: .owner)
    guard case .start = decide(observation(fraction: 0.75, settings: settings), request: rotateNow) else {
      return XCTFail("Rotate Now skips the notice")
    }
    XCTAssertEqual(wait(decide(observation(input: .busy("agent is working")), request: rotateNow)), .notAtPrompt("agent is working"))
  }

  func testNotNowHoldsUntilTheForcedThreshold() {
    let held = RotationEpisode(pendingSince: now, isHeldByOwner: true)
    XCTAssertEqual(wait(decide(observation(fraction: 0.89), episode: held)), .heldByOwner)
    guard case .start(_, let isForced) = decide(observation(fraction: 0.90), episode: held) else {
      return XCTFail("the forced threshold overrides Not Now")
    }
    XCTAssertTrue(isForced)
  }

  func testAskFirstWaitsEvenPastTheForcedThreshold() {
    let askFirst = RotationTrigger(minimumNotice: 0, mode: .askFirst)
    XCTAssertEqual(wait(decide(observation(fraction: 0.97, settings: askFirst))), .askFirst)
  }

  func testOffShowsOnlyAFullContext() {
    let off = RotationTrigger(minimumNotice: 0, mode: .off)
    XCTAssertEqual(decide(observation(fraction: 0.97, settings: off)), .nominal)
    XCTAssertEqual(decide(observation(fraction: 0.97, optedOut: true)), .nominal)
    XCTAssertEqual(wait(decide(observation(input: .contextExhausted, settings: off))), .rotationOff)
  }

  func testALargeHandoffHoldsAutomaticRotation() {  // I16
    let large = RotationGuards(successorFirstFraction: 0.72, successorFirstGeneration: agent.generation)
    XCTAssertEqual(wait(decide(observation(fraction: 0.95), guards: large)), .largeHandoff)
    let small = RotationGuards(successorFirstFraction: 0.30, successorFirstGeneration: agent.generation)
    let otherGeneration = RotationGuards(successorFirstFraction: 0.72, successorFirstGeneration: try! agent.generation.next())
    guard case .start = decide(observation(fraction: 0.95), guards: otherGeneration) else {
      return XCTFail("another generation's first reading does not hold this one")
    }
    guard case .start = decide(observation(fraction: 0.95), guards: small) else { return XCTFail("a small handoff rotates") }
  }

  func testHourlyCapCountsUsageMovesToo() {  // I16
    let three = RotationGuards(automaticStarts: [now.addingTimeInterval(-3_000), now.addingTimeInterval(-600), now.addingTimeInterval(-60)])
    XCTAssertEqual(wait(decide(observation(fraction: 0.95), guards: three)), .hourlyLimit)
    XCTAssertEqual(wait(decide(observation(usage: .near(codex)), guards: three)), .hourlyLimit)
    let oneExpired = RotationGuards(automaticStarts: [now.addingTimeInterval(-3_601), now.addingTimeInterval(-600), now.addingTimeInterval(-60)])
    guard case .start = decide(observation(fraction: 0.95), guards: oneExpired) else { return XCTFail("an hour-old start no longer counts") }
  }

  func testTwoFailuresInARowPauseUntilTryAgain() {
    let one = RotationGuards().recordingRollback(.noHandoff)
    guard case .start = decide(observation(fraction: 0.95), guards: one) else { return XCTFail("one failure does not pause") }
    let two = one.recordingRollback(.successorNotConfirmed)
    XCTAssertEqual(wait(decide(observation(fraction: 0.95), guards: two)), .pausedAfterFailures)
    guard case .start = decide(observation(fraction: 0.95), guards: two.clearingPause()) else { return XCTFail("Try Again clears it") }
  }

  func testYourInputStopsAutomaticRotationUntilTryAgain() {
    let stopped = RotationGuards().recordingRollback(.youTyped)
    XCTAssertEqual(stopped.consecutiveFailures, 0)
    XCTAssertEqual(wait(decide(observation(fraction: 0.95), guards: stopped)), .stoppedByYourInput)
  }

  // MARK: Safe point (I4)

  func testAgentWrittenHandoffNeedsThePositiveAtPromptVerdict() {
    XCTAssertEqual(wait(decide(observation(fraction: 0.95, input: .busy("permission prompt")))), .notAtPrompt("permission prompt"))
    XCTAssertEqual(wait(decide(observation(fraction: 0.95, input: .limitBlocked))), .notAtPrompt("usage limit"))
    XCTAssertEqual(wait(decide(observation(fraction: 0.95, input: .turnFailed))), .notAtPrompt("the last turn ended with an error"))
    XCTAssertEqual(wait(decide(observation(fraction: 0.95, input: .beforeFirstTurn))), .firstTurn)
    XCTAssertEqual(wait(decide(observation(fraction: 0.95, input: .exited))), .sessionEnded)
  }

  func testCodexBeforeItsFirstTurnRefusesRotateNow() {
    let rotateNow = RotationPlan(reason: .owner, origin: .agentWritten, target: nil, initiator: .owner)
    XCTAssertEqual(wait(decide(observation(input: .beforeFirstTurn), request: rotateNow)), .firstTurn)
    XCTAssertEqual(RotationWait.firstTurn.description, "This Codex session hasn't finished a turn since Corc started it.")
  }

  func testProtectedOperationsHoldUntilRotateAnyway() {
    let build = ProtectedOperation(kind: .process, name: "npm", pid: 4242)
    XCTAssertEqual(wait(decide(observation(fraction: 0.80, protected: [build]))), .backgroundProcesses([build]))
    guard case .start = decide(observation(fraction: 0.80, protected: [build]), episode: RotationEpisode(overriddenProcesses: [build.identity])) else {
      return XCTFail("Rotate Anyway passes the process it named")
    }
  }

  // MARK: Full context (fold B, I30)

  /// ⟲ Q115 (Chase, 2026-10-12): a full context always asks, Automatic too — the built handoff on the same account,
  /// forced, but waiting at the banner for Start Fresh Session, never a start of its own, notice or not.
  func testFullContextAsksOnEverySettingAndUsesTheBuiltHandoff() {
    for mode in RotationMode.allCases {
      for notice in [0, 120] as [TimeInterval] {
        let settings = RotationTrigger(minimumNotice: notice, mode: mode)
        guard case .waiting(let phase, let plan, let wait, let isForced) =
          decide(observation(input: .contextExhausted, settings: settings), at: now.addingTimeInterval(3600))
        else { return XCTFail("\(mode) \(notice): a full context never starts on its own") }
        XCTAssertEqual(phase, .pending, "\(mode)")
        XCTAssertEqual(plan, RotationPlan(reason: .contextFull, origin: .commandOSBuilt, target: nil, initiator: .automatic))
        XCTAssertEqual(wait, mode == .off ? .rotationOff : .askFirst, "\(mode)")
        XCTAssertTrue(isForced)
      }
    }
  }

  func testStartFreshSessionStartsAFullContextOnEverySetting() {  // PF17, Q115
    let startFresh = RotationPlan(reason: .contextFull, origin: .commandOSBuilt, target: nil, initiator: .owner)
    for mode in RotationMode.allCases {
      let settings = RotationTrigger(minimumNotice: 120, mode: mode)
      guard case .start(let plan, _) = decide(observation(input: .contextExhausted, settings: settings), request: startFresh)
      else { return XCTFail("\(mode): Start Fresh Session starts it") }
      XCTAssertEqual(plan, startFresh)
    }
  }

  func testAnExactCurrentReadingOverTheWindowTakesTheBuiltPathAfterAsking() {  // Gate FINAL #2, Q115
    let full = RotationReading(
      generation: agent.generation, fraction: 1.25, usedTokens: 250_000, windowTokens: 200_000,
      confidence: .exact, source: .statusLine, isAfterLastTurnEnd: true)
    guard case .waiting(_, let plan, .askFirst, _) = decide(observation(reading: full)) else {
      return XCTFail("a full window asks first")
    }
    XCTAssertEqual(plan.origin, .commandOSBuilt)
    XCTAssertEqual(plan.reason, .contextFull)
  }

  func testAnUntrustedOverWindowReadingOnlyForcesANormalRotation() {  // Gate FINAL #2
    let estimated = RotationReading(
      generation: agent.generation, fraction: 1.25, usedTokens: 250_000, windowTokens: 200_000,
      confidence: .estimated, source: .compaction, isAfterLastTurnEnd: true)
    guard case .start(let plan, let isForced) = decide(observation(reading: estimated)) else { return XCTFail("expected start") }
    XCTAssertEqual(plan.origin, .agentWritten)
    XCTAssertEqual(plan.reason, .context)
    XCTAssertTrue(isForced)
    let beforeTurnEnd = RotationReading(
      generation: agent.generation, fraction: 1.25, usedTokens: 250_000, windowTokens: 200_000,
      confidence: .exact, source: .statusLine, isAfterLastTurnEnd: false)
    XCTAssertFalse(beforeTurnEnd.showsFullWindow(of: agent.generation))
    let otherGeneration = RotationReading(
      generation: try! agent.generation.next(), fraction: 1.25, usedTokens: 250_000, windowTokens: 200_000,
      confidence: .exact, source: .statusLine, isAfterLastTurnEnd: true)
    XCTAssertFalse(otherGeneration.showsFullWindow(of: agent.generation))
  }

  func testRotateNowOnAFullContextSwitchesToTheBuiltHandoff() {
    let rotateNow = RotationPlan(reason: .owner, origin: .agentWritten, target: nil, initiator: .owner)
    guard case .start(let plan, _) = decide(observation(input: .contextExhausted), request: rotateNow) else {
      return XCTFail("expected start")
    }
    XCTAssertEqual(plan.origin, .commandOSBuilt)
  }
}

extension PolicyDecision {
  var isNominal: Bool { self == .nominal }
}
