import AgentSignalsCore
import Foundation
import SessionAllocation
import XCTest
@testable import OrchestrationCore

/// lane-cl2's question: does a turn Claude starts on its own — a background task finished, so Claude
/// submitted its `<task-notification>` with no key pressed (V1h V2) — end a limit wait as "resumed"? No.
/// Claude submits that turn whether or not its limit has lifted, so the start proves nothing: the turn
/// fails on the same limit while it is in force. Only how the turn ends tells — a clean end is a resume;
/// a failure on the limit keeps the same wait. So the start changes nothing, and no "continued" goes out
/// before the limit is known to be over. (Codex is unchanged: it has no such turn.)
///
/// review-flag1 OOS-1: the same holds for a Claude prompt with no proof it is the owner's — a cron fire is a
/// plain `UserPromptSubmit` — while the owner's own proven prompt still resumes at once, quietly.
final class LimitWatchBackgroundTaskTests: XCTestCase {
  private typealias Harness = LimitWatchHarness

  private func limited() -> Harness {
    let pane = Harness()
    pane.ranOneTurn()
    pane.hitsTheLimit()
    return pane
  }

  private func continuedNotices(_ pane: Harness) -> [LimitNotice] {
    pane.notices.filter { $0.kind == .continued }
  }

  /// ⟲ A background task's turn starts at the limit — by its hook line, or by its transcript record when
  /// the line was lost — or a prompt with no owner proof (a cron fire): the wait and its banner stay, and
  /// nothing says "continued". When that turn fails on the limit, it is the same wait: no second limit
  /// notification.
  func testABackgroundTaskTurnStartIsNoResume() {
    let starts: [AgentSignal.Kind] = [
      .automaticPrompt(promptID: "bg1"), .automaticPromptRecorded(promptID: "bg1"),
      .promptSubmitted(promptID: "cron1", markers: []),
    ]
    for start in starts {
      let pane = limited()
      let waiting = pane.banner
      pane.advance(by: 60)
      pane.send(start)
      XCTAssertTrue(pane.watch.isWaiting, "\(start)")
      XCTAssertEqual(pane.banner, waiting, "\(start)")
      XCTAssertEqual(continuedNotices(pane), [], "\(start)")

      pane.advance(by: 1)
      pane.failsOnTheLimit()
      XCTAssertTrue(pane.watch.isWaiting, "\(start)")
      XCTAssertEqual(pane.banner, waiting, "\(start)")
      XCTAssertEqual(pane.notices.filter { $0.kind == .limitHit }.count, 1, "\(start)")
      XCTAssertEqual(continuedNotices(pane), [], "\(start)")
      XCTAssertEqual(pane.typedContinues, 0)
    }
  }

  /// ⟲ The same turn after the reset, ending clean: the limit is over. The wait ends with one "continued"
  /// notification, and the banner goes.
  func testABackgroundTaskTurnThatEndsCleanEndsTheWait() {
    for start in [AgentSignal.Kind.automaticPrompt(promptID: "bg1"), .promptSubmitted(promptID: "bg1", markers: [])] {
      let pane = limited()
      pane.tick(at: Harness.resetAt.addingTimeInterval(60))
      pane.send(start)
      XCTAssertTrue(pane.watch.isWaiting, "\(start)")
      pane.advance(by: 30)
      pane.send(.turnEnded(TurnEnd(promptID: "bg1")))
      XCTAssertFalse(pane.watch.isWaiting, "\(start)")
      XCTAssertNil(pane.banner, "\(start)")
      XCTAssertEqual(continuedNotices(pane).map(\.body), ["claude·personal·opus 2 continued at 3:11 PM."], "\(start)")
      XCTAssertEqual(pane.typedContinues, 0)
    }
  }

  /// ⟲ The owner's own proven prompt still ends the wait at once, with no "continued": they did it.
  func testTheOwnersProvenPromptStillResumesAtOnce() {
    let pane = limited()
    pane.advance(by: 60)
    pane.send(.promptSubmitted(promptID: "p3", markers: []), ownerProven: true)
    XCTAssertFalse(pane.watch.isWaiting)
    XCTAssertEqual(continuedNotices(pane), [])
  }
}
