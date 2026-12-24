import AgentSignalsCore
import Foundation
import SessionAllocation
import XCTest
@testable import OrchestrationCore

/// #86 I9: the "continue" check reads the watch AFTER this drain's events fold in. I4: a refused check says why.
final class LimitContinueFoldTests: XCTestCase {
  private let busy = LimitContinueHold.pane(why: "a key is held.")

  /// A Codex pane whose limit hit arrives in ONE drain, late: its reset and jitter passed before the drain.
  private func lateHit(asking check: @escaping (LimitWatchPane) -> (hold: LimitContinueHold?, resume: LimitResume)) -> LimitWatchHarness {
    let pane = LimitWatchHarness(.codexPersonal)
    pane.codexWritesEnabled = true
    pane.ranOneTurn()
    pane.continueCheck = check
    pane.advance(to: LimitWatchHarness.weeklyResetAt.addingTimeInterval(3_600))
    let hit = UsageLimitHit(
      subscription: .codexPersonal, window: .weekly, resetsAt: LimitWatchHarness.weeklyResetAt, observedAt: LimitWatchHarness.hitAt)
    pane.sendInOneDrain([.limitReported(hit)])
    return pane
  }

  /// The check is asked on the folded watch (it holds this drain's pending reset), and its hold keeps the key: no typed "continue", no
  /// spent reset, a wait for the pane.
  func testACheckOnTheFoldedWatchHoldsALateHitsContinue() {
    var asked: [Date?] = []
    let pane = lateHit {
      asked.append($0.schedule.pending?.continueDue)
      return (self.busy, .continueLine)
    }
    XCTAssertEqual(asked.count, 1)
    XCTAssertNotNil(asked.first ?? nil, "the check saw the hit this drain learned")
    XCTAssertEqual(pane.typedContinues, 0)
    XCTAssertNotNil(pane.watch.schedule.pending, "the wait is still open")
    XCTAssertTrue(pane.watch.schedule.resumed.isEmpty, "the reset key is not spent")
  }

  /// With no hold the late hit's continue is typed in that drain, as before; the key is spent at emit time, by design (I14: once per
  /// reset), so a write the injector refuses afterwards is not retried and `notingContinueOutcome` says why.
  func testAFreePaneTypesALateHitsContinueOnceAndSpendsTheKeyAtEmit() {
    let pane = lateHit { _ in (nil, .continueLine) }
    XCTAssertEqual(pane.typedContinues, 1)
    XCTAssertEqual(pane.watch.schedule.resumed.count, 1)
    pane.continueOutcome(failure: "Corc automation is off.")
    pane.ticks(for: 600)
    XCTAssertEqual(pane.typedContinues, 1, "a refused write is not retried for this reset")
  }

  /// A drain with NO limit events, the hold coming from the App-path closure: the same banners, writes and notices as the old path, where
  /// the hold sits in the facts. Busy at the due time, then free.
  func testADrainWithNoLimitEventsHoldsTheSameThroughTheCheckAsThroughTheFacts() {
    func run(viaCheck: Bool) -> [String] {
      let pane = LimitWatchHarness(.codexPersonal)
      pane.codexWritesEnabled = true
      var isBusy = true
      let hold: () -> LimitContinueHold? = { isBusy ? self.busy : nil }
      if viaCheck { pane.continueCheck = { _ in (hold(), .continueLine) } }
      pane.ranOneTurn()
      pane.hitsTheLimit(window: .weekly, resetsAt: LimitWatchHarness.weeklyResetAt)
      pane.continueHold = viaCheck ? nil : hold()
      pane.tick(at: LimitWatchHarness.weeklyResetAt.addingTimeInterval(130))
      pane.tick(at: LimitWatchHarness.weeklyResetAt.addingTimeInterval(200))
      isBusy = false
      pane.continueHold = nil
      pane.ticks(for: 60)
      return pane.shownBanners.map(\.text) + ["typed \(pane.typedContinues)", "notices \(pane.notices.count)"]
    }
    let viaCheck = run(viaCheck: true)
    XCTAssertEqual(viaCheck, run(viaCheck: false))
    XCTAssertTrue(viaCheck.contains { $0.contains("once this session can take it") }, "the hold showed: \(viaCheck)")
    XCTAssertTrue(viaCheck.contains("typed 1"), "and the write came once the pane was free")
  }

  /// A late hit held at its first look: the banner says it types "once this session can take it", not that it gave up.
  func testALateHitHeldAtFirstLookSaysItWaitsOnThePane() throws {
    let pane = lateHit { _ in (self.busy, .continueLine) }
    let text = try XCTUnwrap(pane.banner?.text)
    XCTAssertTrue(text.contains("once this session can take it"), text)
    XCTAssertFalse(text.contains("couldn't type"), text)
  }

  /// LOW-1: a hit learned an hour after its reset still waits the full pane wait from its first look; free within it, it types once.
  func testALateHitBusyAtFirstLookThenFreeWithinTheWaitTypesOnce() {
    let late = lateBusyThenFree(busyFor: 300)
    XCTAssertEqual(late.typedContinues, 1)
    XCTAssertEqual(late.watch.schedule.resumed.count, 1)
  }

  /// LOW-1: still busy more than the pane wait after its first look, it gives up as before.
  func testALateHitBusyPastThePaneWaitFromItsFirstLookGivesUp() {
    let late = lateBusyThenFree(busyFor: 700)
    XCTAssertEqual(late.typedContinues, 0)
    XCTAssertNotNil(late.banner, "the owner resumes; the banner stays")
    XCTAssertTrue(late.watch.schedule.resumed.isEmpty, "the reset key is not spent")
  }

  /// A late hit (an hour past its reset) whose pane is busy for `busyFor` seconds from the first look, then free.
  private func lateBusyThenFree(busyFor: TimeInterval) -> LimitWatchHarness {
    var isBusy = true
    let pane = lateHit { _ in (isBusy ? self.busy : nil, .continueLine) }
    pane.ticks(for: busyFor)
    isBusy = false
    pane.ticks(for: 30)
    return pane
  }

  /// LOW-2: "Ask me" chosen while the wait is open keeps the reset key and types nothing; back to Wait, the "continue" is typed once.
  func testAskMeMidWaitKeepsTheKeyAndWaitIsTypedOnceAfter() {
    let pane = LimitWatchHarness(.codexPersonal)
    pane.codexWritesEnabled = true
    pane.ranOneTurn()
    pane.hitsTheLimit(window: .fiveHour, resetsAt: LimitWatchHarness.resetAt)
    pane.policy = .ask
    pane.tick(at: LimitWatchHarness.resetAt.addingTimeInterval(150))
    pane.ticks(for: 60)
    XCTAssertEqual(pane.typedContinues, 0)
    XCTAssertTrue(pane.watch.schedule.resumed.isEmpty, "Ask me spends no reset key")
    pane.policy = .waitAndResume
    pane.ticks(for: 600)
    XCTAssertEqual(pane.typedContinues, 1)
  }

  /// I4: each switch's refusal has words; all on is no refusal.
  func testTheSwitchRefusalSaysWhich() {
    let on = ResumeCapabilities(codexWritesEnabled: true, codexLimitContinue: true)
    XCTAssertNil(LimitWatchPane.continueSwitchRefusal(provider: .codex, capabilities: on, policy: .waitAndResume))
    XCTAssertEqual(
      LimitWatchPane.continueSwitchRefusal(provider: .claude, capabilities: on, policy: .waitAndResume), "this isn't a Codex session")
    XCTAssertEqual(
      LimitWatchPane.continueSwitchRefusal(provider: nil, capabilities: on, policy: .waitAndResume), "the session's account isn't known")
    XCTAssertNotNil(
      LimitWatchPane.continueSwitchRefusal(
        provider: .codex, capabilities: ResumeCapabilities(codexWritesEnabled: false, codexLimitContinue: true), policy: .waitAndResume))
    XCTAssertNotNil(
      LimitWatchPane.continueSwitchRefusal(
        provider: .codex, capabilities: ResumeCapabilities(codexWritesEnabled: true, codexLimitContinue: false), policy: .waitAndResume))
    XCTAssertEqual(
      LimitWatchPane.continueSwitchRefusal(provider: .codex, capabilities: on, policy: .ask),
      "“When a session hits its limit” is set to Ask me")
  }

  /// I4: the note a refusal makes shows on the banner.
  func testARefusedSwitchLeavesANoteOnTheBanner() throws {
    let pane = lateHit { _ in (nil, .continueLine) }
    let why = try XCTUnwrap(
      LimitWatchPane.continueSwitchRefusal(
        provider: .codex, capabilities: ResumeCapabilities(codexWritesEnabled: true, codexLimitContinue: false), policy: .waitAndResume))
    pane.continueOutcome(failure: why)
    XCTAssertTrue(try XCTUnwrap(pane.banner?.text).contains("Corc did not type “continue”. Typing “continue” after a limit is off. Continue in the pane."))
  }
}
