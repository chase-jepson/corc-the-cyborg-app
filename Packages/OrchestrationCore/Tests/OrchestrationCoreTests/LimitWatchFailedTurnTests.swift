import AgentSignalsCore
import Foundation
import SessionAllocation
import XCTest
@testable import OrchestrationCore

/// Core-three F4 #1, I31 — each failed-turn kind has its own banner: a usage limit (the limit watch's),
/// a full context (F3's path: the limit watch shows nothing), any other error (a hold reason only, until
/// the next clean turn end). Every kind holds every write — AgentSignalsCore's verdict, tested there.
final class LimitWatchFailedTurnTests: XCTestCase {
  private typealias Harness = LimitWatchHarness

  /// ⟲ A usage limit gets the limit banner on the `.limit` slot, and tells the arbiter.
  func testAUsageLimitGetsTheLimitBanner() {
    let pane = Harness()
    pane.ranOneTurn()
    pane.hitsTheLimit()
    XCTAssertEqual(FailedTurnBanner(pane.machine.state), .usageLimit(
      UsageLimitHit(subscription: .claudePersonal, window: .fiveHour, resetsAt: Harness.resetAt, observedAt: Harness.hitAt)))
    XCTAssertEqual(pane.banner?.source, .limit)
    XCTAssertEqual(pane.banner?.text, "Claude 5-hour limit reached. Claude should continue on its own at 3:10 PM.")
    XCTAssertEqual(pane.limitHits.count, 1)
  }

  /// ⟲ "Prompt is too long" is F3's: the limit watch publishes no banner, sends no notice and tells no
  /// arbiter — even when a limit wait was running.
  func testAFullContextIsLeftToRotation() {
    let pane = Harness()
    pane.ranOneTurn()
    pane.advance(by: 30)
    pane.send(.promptSubmitted(promptID: "p2", markers: []))
    let full = ContextExhaustion(source: .failedTurn, requestTokens: 1_012_345, limitTokens: 1_000_000)
    pane.send(.turnFailed(TurnFailure(error: "invalid_request", kind: .contextExhausted(full))))
    XCTAssertEqual(FailedTurnBanner(pane.machine.state), .contextFull)
    XCTAssertNil(pane.banner)
    XCTAssertEqual(pane.shownBanners, [])
    XCTAssertEqual(pane.notices, [])
    XCTAssertEqual(pane.limitHits, [])

    let waiting = Harness()
    waiting.ranOneTurn()
    waiting.hitsTheLimit()
    waiting.advance(by: 30)
    waiting.send(.turnFailed(TurnFailure(error: "invalid_request", kind: .contextExhausted(full))))
    XCTAssertNil(waiting.banner, "a full context ends the limit banner: rotation shows its own")
    XCTAssertFalse(waiting.watch.isWaiting)
  }

  /// ⟲ review-install L1: a teammate's `rate_limit` — its `StopFailure` carries `agent_id` — is the teammate's:
  /// no limit banner, no notice and no word to the arbiter on the lead, which stays at its prompt. The lead's own
  /// next request would hit the same limit, with its own `StopFailure`.
  func testATeammatesRateLimitShowsNothingOnTheLead() throws {
    let pane = Harness()
    pane.ranOneTurn()
    pane.advance(by: 30)
    let atPrompt = pane.machine.state
    let stdin: [String: Any] = [
      "hook_event_name": "StopFailure", "session_id": "s1", "prompt_id": "p1", "error": "rate_limit",
      "last_assistant_message": "You've hit your limit", "agent_id": "fake-teammate-0002", "agent_type": "lane-x",
    ]
    pane.spool(
      ClaudeHookProjection.line(
        stdin: try JSONSerialization.data(withJSONObject: stdin), event: "StopFailure", agent: "agent", generation: 1,
        at: pane.now))

    XCTAssertEqual(pane.machine.state, atPrompt)
    XCTAssertNil(pane.banner)
    XCTAssertEqual(pane.shownBanners, [])
    XCTAssertEqual(pane.notices, [])
    XCTAssertEqual(pane.limitHits, [])
    XCTAssertFalse(pane.watch.isWaiting)
  }

  /// ⟲ Any other error: the hold reason, word for word, no buttons — until the next clean turn end.
  func testAnyOtherErrorIsAHoldReasonUntilTheNextCleanTurnEnd() {
    let pane = Harness()
    pane.ranOneTurn()
    pane.advance(by: 30)
    pane.send(.promptSubmitted(promptID: "p2", markers: []))
    pane.send(.turnFailed(TurnFailure(error: "overloaded", kind: .other)))
    XCTAssertEqual(FailedTurnBanner(pane.machine.state), .lastTurnFailed)
    XCTAssertEqual(pane.banner?.text, "The last turn ended with an error — type in the pane to retry.")
    XCTAssertEqual(pane.banner?.buttons, [])
    XCTAssertEqual(pane.banner?.source, .limit)
    XCTAssertEqual(pane.notices, [])
    XCTAssertEqual(pane.limitHits, [])
    pane.ticks(for: 10 * 60)
    XCTAssertEqual(pane.banner?.text, "The last turn ended with an error — type in the pane to retry.")
    pane.send(.promptSubmitted(promptID: "p3", markers: []), ownerProven: true)
    pane.send(.turnEnded(TurnEnd(promptID: "p3")))
    XCTAssertNil(pane.banner)
  }

  /// An error CommandOS cannot classify reads as the last turn failing (fail closed).
  func testAnUnknownErrorIsTheLastTurnFailing() {
    let pane = Harness()
    pane.ranOneTurn()
    pane.send(.turnFailed(TurnFailure(error: "something_new", kind: .other)))
    XCTAssertEqual(pane.banner?.text, "The last turn ended with an error — type in the pane to retry.")
  }

  /// A pane that is fine shows nothing from the limit watch.
  func testAWorkingPaneShowsNothing() {
    let pane = Harness()
    pane.ranOneTurn()
    pane.send(.promptSubmitted(promptID: "p2", markers: []))
    pane.ticks(for: 60)
    XCTAssertNil(pane.banner)
    XCTAssertEqual(pane.shownBanners, [])
  }

  /// ⟲ Resume is for a limit-blocked pane. A pane with no turn since its start says so, in words true of a relaunched one too, whose conversation has turns from before (#89).
  func testResumeIsOfferedOnlyAtALimit() {
    let hit = UsageLimitHit(subscription: .codexPersonal, window: .weekly, resetsAt: nil, observedAt: Harness.hitAt)
    XCTAssertNil(LimitWatchPane.resumeRefusal(.limitBlocked(hit)))
    XCTAssertEqual(LimitWatchPane.resumeRefusal(.starting), "This session hasn't finished a turn since Corc started it.")
    XCTAssertEqual(LimitWatchPane.resumeRefusal(.atPrompt(since: Harness.hitAt)), "This session isn't at a usage limit.")
  }
}
