import AgentSignalsCore
import Foundation
import SessionAllocation
import XCTest
@testable import OrchestrationCore

/// Step 6 A0 fix round F2 (review-a0 SHOULD-1): every note a limit banner's words add is in its detail, typed — one
/// that asks Chase to act in the kind, the others in the numbers — so Corc never says "It should continue at 3:10 PM"
/// with no word that the handoff failed. Each note comes from the limit watch's own path, as the App drives it.
final class LimitBannerNoteTests: XCTestCase {
  private typealias Harness = LimitWatchHarness

  private func claude(_ configure: (Harness) -> Void) -> Harness {
    let pane = Harness()
    configure(pane)
    pane.ranOneTurn()
    pane.hitsTheLimit()
    return pane
  }

  private func codex() -> Harness {
    let pane = Harness(.codexPersonal)
    pane.codexWritesEnabled = true
    pane.ranOneTurn()
    pane.hitsTheLimit(window: .weekly, resetsAt: Harness.weeklyResetAt)
    return pane
  }

  /// The notes in the banner's kind: the ones that ask.
  private func askNotes(_ banner: PaneAutomationBanner) -> [LimitBannerNote]? {
    guard case .limit(_, _, _, _, let notes) = banner.detail.kind else { return nil }
    return notes
  }

  private func keepWorking(_ pane: Harness) {
    pane.policy = .keepWorking
    pane.isUsageOn = true
    pane.target = Harness.codexTarget
    pane.canHandOffAutomatically = true
  }

  /// ⟲ The handoff didn't finish: Chase must act, so the note is in the kind.
  func testAFailedHandOffIsInTheKind() throws {
    let pane = claude(keepWorking)
    let step = pane.watch.notingHandOffFailure("Codex didn't start").updating(with: [], facts: pane.facts)
    let banner = try XCTUnwrap(step.effects.shownBanner)

    XCTAssertTrue(banner.text.hasSuffix(" The handoff didn't finish: Codex didn't start."), banner.text)
    XCTAssertEqual(
      banner.detail.kind,
      .limit(
        account: "Claude", window: .fiveHour, next: .shouldContinue, handOffTo: nil,
        notes: [.handOffFailed(why: "Codex didn't start")]))
    XCTAssertEqual(banner.detail.numbers.notes, [])
  }

  /// ⟲ "Typing “continue”…" only says what CommandOS does: a number. "Couldn't type" asks: the kind.
  func testTheTypedContinueNotes() throws {
    let pane = codex()
    pane.tick(at: Harness.weeklyResetAt.addingTimeInterval(60))
    let typing = try XCTUnwrap(pane.banner)
    XCTAssertTrue(typing.text.hasSuffix(" Typing “continue”…"), typing.text)
    XCTAssertEqual(typing.detail.numbers.notes, [.typingContinue(.continueLine)])
    XCTAssertEqual(askNotes(typing), [])

    pane.continueOutcome(failure: "the session is not ready for pasted text")
    let failed = try XCTUnwrap(pane.banner)
    XCTAssertTrue(failed.text.hasSuffix(" Corc did not type “continue”. The session is not ready for pasted text. Continue in the pane."))
    XCTAssertEqual(askNotes(failed), [.typedContinueFailed(.notWritten("the session is not ready for pasted text"))])
    XCTAssertEqual(failed.detail.numbers.notes, [])
  }

  /// ⟲ Why Keep working waits — no failover running, no account to take the session, or the move budget — only
  /// informs: a number each.
  func testWhyKeepWorkingWaitsIsANumber() throws {
    let unavailable = try XCTUnwrap(claude { keepWorking($0); $0.canHandOffAutomatically = false }.banner)
    XCTAssertTrue(unavailable.text.hasSuffix(" \(LimitWatchText.automaticHandOffUnavailable)"), unavailable.text)
    XCTAssertEqual(unavailable.detail.numbers.notes, [.automaticHandOffUnavailable])

    let noTarget = try XCTUnwrap(claude { keepWorking($0); $0.target = nil }.banner)
    let why = "No account can take this session now — Codex: can't take a session until Type into Codex sessions is on."
    XCTAssertTrue(noTarget.text.hasSuffix(" \(why)"), noTarget.text)
    XCTAssertEqual(noTarget.detail.numbers.notes, [.noTarget(why: why)])

    let refusal = MoveBudgetRefusal.dailyBound(used: 3, limit: 3)
    let refused = try XCTUnwrap(claude { keepWorking($0); $0.automaticMove = .refused(refusal) }.banner)
    XCTAssertTrue(refused.text.hasSuffix(" This session already moved 3 of 3 times today, so it waits."), refused.text)
    XCTAssertEqual(refused.detail.numbers.notes, [.automaticMoveRefused(refusal)])

    for banner in [unavailable, noTarget, refused] {
      XCTAssertEqual(askNotes(banner), [], banner.text)
    }
  }

  /// ⟲ The split on the board: a note that only informs comes with the same occurrence; one that asks takes the next.
  func testOnlyANoteThatAsksIsANewOccurrence() throws {
    let pane = codex()
    let waiting = pane.shownBanners.count - 1
    pane.tick(at: Harness.weeklyResetAt.addingTimeInterval(60))
    pane.continueOutcome(failure: "the pane is busy")
    let shown = Array(pane.shownBanners[waiting...])
    XCTAssertEqual(shown.count, 3, "\(shown.map(\.text))")
    var board = PaneAutomationBoardState()
    var occurrences: [Int] = []
    for banner in shown {
      board.publish(banner, pane: pane.paneID)
      occurrences += board.entries(for: pane.paneID, at: pane.now).map(\.occurrence)
    }

    XCTAssertEqual(occurrences, [1, 1, 2], "Resumes · Typing “continue”… · couldn't type")
  }

  /// The public entry point maps the actual injector result to distinct, honest display notes.
  func testActualResumeWriteOutcomesKeepReturnStatusAndOneAsk() throws {
    let outcomes: [(AutomationWriteOutcome, LimitContinueFailure, String, String)] = [
      (.notWritten("no write"), .notWritten("no write"), "Corc did not type", "No write."),
      (.uncertain("paste stopped", enterSent: false), .returnWithheld("paste stopped"), "Corc stopped before sending Return for", "Paste stopped."),
      (.uncertain("turn not seen", enterSent: true), .returnUnconfirmed("turn not seen"), "Corc couldn't confirm whether", "Turn not seen."),
    ]
    for resume in [LimitResume.continueLine, .goalResume] {
      for (outcome, failure, lead, displayedReason) in outcomes {
        let pane = codex()
        pane.continueResume = resume
        pane.tick(at: Harness.weeklyResetAt.addingTimeInterval(60))
        let buttons = pane.banner?.buttons
        var board = PaneAutomationBoardState()
        for shown in pane.shownBanners { board.publish(shown, pane: pane.paneID) }
        let before = try XCTUnwrap(board.entries(for: pane.paneID, at: pane.now).first?.occurrence)
        let shownCount = pane.shownBanners.count
        pane.continueOutcome(outcome)
        let banner = try XCTUnwrap(pane.banner)
        XCTAssertEqual(banner.buttons, buttons)
        XCTAssertEqual(askNotes(banner), [.typedContinueFailed(failure, resume: resume)])
        XCTAssertTrue(banner.text.contains("\(lead) “\(resume.typedWords)”"), banner.text)
        XCTAssertTrue(banner.text.contains(displayedReason), banner.text)
        XCTAssertFalse(banner.text.contains("continued at"), banner.text)
        XCTAssertEqual(pane.typedContinues, 1)
        pane.tick(at: pane.now.addingTimeInterval(60))
        XCTAssertEqual(pane.typedContinues, 1, "no retry for \(outcome)")
        for shown in pane.shownBanners.dropFirst(shownCount) { board.publish(shown, pane: pane.paneID) }
        XCTAssertEqual(board.entries(for: pane.paneID, at: pane.now).count, 1)
        XCTAssertEqual(board.entries(for: pane.paneID, at: pane.now).first?.occurrence, before + 1)
      }
    }

    let recorded = codex()
    recorded.tick(at: Harness.weeklyResetAt.addingTimeInterval(60))
    recorded.continueOutcome(.recorded(at: recorded.now))
    XCTAssertTrue(try XCTUnwrap(recorded.banner?.text).contains("continued at"))
  }

  /// ⟲ A goal's notes are notes of the same kinds: the failure asks, in the kind; the typing only informs, in the numbers.
  func testAGoalsNotesAreInTheirKinds() throws {
    let pane = codex()
    pane.continueResume = .goalResume
    pane.tick(at: Harness.weeklyResetAt.addingTimeInterval(60))
    let typing = try XCTUnwrap(pane.banner)
    XCTAssertEqual(typing.detail.numbers.notes, [.typingContinue(.goalResume)])
    XCTAssertEqual(askNotes(typing), [])
    pane.continueOutcome(failure: "busy")
    XCTAssertEqual(askNotes(try XCTUnwrap(pane.banner)), [.typedContinueFailed(.notWritten("busy"), resume: .goalResume)])
  }

  /// ⟲ I5: a reset's time passing re-words the wait and asks nothing new, from "Resumes" or from "Resets". Any other change of what comes next is a new ask, as it was.
  func testAResetPassingIsTheSameAsk() {
    func kind(_ next: LimitBannerNext) -> PaneAutomationBannerKind { .limit(account: "Codex", window: .weekly, next: next, handOffTo: nil) }
    XCTAssertTrue(kind(.resets).isSameAsk(as: kind(.resetPassed)))
    XCTAssertTrue(kind(.resetPassed).isSameAsk(as: kind(.resets)))
    XCTAssertTrue(kind(.resumes).isSameAsk(as: kind(.resetPassed)))
    XCTAssertTrue(kind(.resetPassed).isSameAsk(as: kind(.resumes)))
    XCTAssertTrue(kind(.resetPassed).isSameAsk(as: kind(.resetPassed)))
    XCTAssertFalse(kind(.resumes).isSameAsk(as: kind(.resets)))
    XCTAssertFalse(kind(.resetPassed).isSameAsk(as: kind(.resetUnknown)))
    XCTAssertFalse(kind(.shouldContinue).isSameAsk(as: kind(.resetPassed)))
    let asks = PaneAutomationBannerKind.limit(account: "Codex", window: .weekly, next: .resetPassed, handOffTo: nil, notes: [.continueGaveUp(.continueLine)])
    XCTAssertFalse(kind(.resetPassed).isSameAsk(as: asks), "a note that asks is new")
    XCTAssertFalse(kind(.resets).isSameAsk(as: .limit(account: "Codex", window: .fiveHour, next: .resetPassed, handOffTo: nil)), "another window")
  }
}
