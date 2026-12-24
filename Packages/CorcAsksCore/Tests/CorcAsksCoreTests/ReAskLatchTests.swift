import AgentSignalsCore
import Foundation
import OrchestrationCore
import SessionRotation
import XCTest
@testable import CorcAsksCore

/// review-u2 MUST-1: the coordinator asks again in the SAME showing after Rotate Anyway when a process or a sub-agent
/// appeared since (`RotationCoordinator`'s `.rotateAnyway`: only what the banner named passes, so it holds again and the
/// banner names the newcomer). The banner kind is the same, so the occurrence is too; the answered latch must still drop,
/// or the re-ask hides in the bubble and its Rotate Anyway, Cancel and Not Now do nothing in the cell.
final class ReAskLatchTests: XCTestCase {
  /// The banners the coordinator's statuses give (`RotationBanners`), published in turn into one board slot.
  private func board(_ banners: [PaneAutomationBanner]) -> PaneAutomationBoardState { Ask.board(banners) }

  private func processes(_ operations: [ProtectedOperation]) throws -> PaneAutomationBanner {
    try XCTUnwrap(
      Ask.rotation(RotationStatus(phase: .awaitingSafePoint, reason: .context, wait: .backgroundProcesses(operations))))
  }

  private func subAgents(_ dependents: SessionDependents) throws -> PaneAutomationBanner {
    try XCTUnwrap(Ask.rotation(Ask.pending(.context, wait: .subAgentsRunning(dependents))))
  }

  /// One cycle: the first banner is answered with Rotate Anyway, then the coordinator re-publishes the re-ask; the book
  /// folds it. Returns the live sources and the book after the fold.
  private func reAsked(_ first: PaneAutomationBanner, _ again: PaneAutomationBanner) throws -> (AskSources, CorcAskBook) {
    var slot = board([first])
    let before = Ask.sources([Ask.pane(board: slot)])
    let ask = try XCTUnwrap(Ask.only(before))
    let anyway = try XCTUnwrap(ask.buttons.first { $0.route == Ask.onBanner(.rotateAnyway) })
    let answered = AskAnswer.perform(.bubble(ask.id, anyway.route), live: before, book: CorcAskBook()).book
    slot.publish(again, pane: Ask.api)
    let after = Ask.sources([Ask.pane(board: slot)])
    XCTAssertEqual(try XCTUnwrap(Ask.only(after)).id, ask.id, "the re-ask is the same showing")
    return (after, answered.updated(with: after))
  }

  /// ⟲ P1: a process born since (npm, then npm + node): the bubble shows the re-ask, and Rotate Anyway, Cancel and Not
  /// Now from the cell run.
  func testAReAskedBackgroundProcessesBannerIsAnswerableAgain() throws {
    let (live, book) = try reAsked(try processes([Ask.npm]), try processes([Ask.npm, Ask.node]))
    XCTAssertEqual(book.answered, [])
    XCTAssertEqual(book.visible(CorcAskFeed.asks(from: live)).count, 1, "the bubble shows the re-ask")
    for action in [AutomationBannerAction.rotateAnyway, .cancelRotation] {
      let click = AskClick.banner(pane: Ask.api, source: .rotation, occurrence: 1, action: action)
      XCTAssertEqual(AskAnswer.perform(click, live: live, book: book).outcome, .run(Ask.onBanner(action)), "\(action)")
    }
  }

  /// ⟲ P2: more sub-agents since: the same, with Not Now.
  func testAReAskedSubAgentsBannerIsAnswerableAgain() throws {
    let more = SessionDependents(teammates: 2, subAgents: 3)
    let (live, book) = try reAsked(try subAgents(Ask.deps), try subAgents(more))
    XCTAssertEqual(book.answered, [])
    XCTAssertEqual(book.visible(CorcAskFeed.asks(from: live)).count, 1)
    for action in [AutomationBannerAction.rotateAnyway, .notNow] {
      let click = AskClick.banner(pane: Ask.api, source: .rotation, occurrence: 1, action: action)
      XCTAssertEqual(AskAnswer.perform(click, live: live, book: book).outcome, .run(Ask.onBanner(action)), "\(action)")
    }
  }

  /// ⟲ The banner-value rule for every other answer (Rotate Now here): latched while the slot holds the banner it
  /// answered, dropped on any other value.
  func testTheValueRuleKeepsOtherAnswersLatchedUntilTheBannerChanges() throws {
    let due = try XCTUnwrap(Ask.rotation(Ask.pending(.context), percent: 72))
    var slot = board([due])
    let before = Ask.sources([Ask.pane(board: slot)])
    let ask = try XCTUnwrap(Ask.only(before))
    let answered = AskAnswer.perform(.bubble(ask.id, try XCTUnwrap(ask.yes).route), live: before, book: CorcAskBook()).book
    slot.publish(due, pane: Ask.api)
    let same = answered.updated(with: Ask.sources([Ask.pane(board: slot)]))
    XCTAssertEqual(same.answered, [ask.id], "the same banner: still latched")
    slot.publish(try XCTUnwrap(Ask.rotation(Ask.pending(.context), percent: 75)), pane: Ask.api)
    XCTAssertEqual(same.updated(with: Ask.sources([Ask.pane(board: slot)])).answered, [], "another value: dropped")
  }

  /// ⟲ review-u2 R2-MUST-1: a SAME-NAMED re-ask (Rotate Anyway passed node 4242; node 5151, born since, holds again)
  /// is the same ask in the same words — the banner names processes, not pids — so no banner-value rule could drop a latch. Rotate
  /// Anyway is never latched: the bubble shows the re-ask, and Rotate Anyway and Cancel from the cell run.
  func testASameNamedReAskStaysAnswerable() throws {
    let first = ProtectedOperation(kind: .process, name: "node", pid: 4242)
    let born = ProtectedOperation(kind: .process, name: "node", pid: 5151)
    let (live, book) = try reAsked(try processes([first]), try processes([born]))
    XCTAssertEqual(try processes([first]).text, try processes([born]).text, "the same words: the pids are not in them")
    XCTAssertEqual(try processes([first]).detail, try processes([born]).detail, "the same ask: the pids are not in it")
    // lane-mark13 item 4: only its Rotate Anyway carries the pid it names, so the click passes node 5151, never 4242.
    XCTAssertEqual(try processes([born]).rotateAnywayClick, .backgroundProcesses([born.identity]))
    XCTAssertEqual(book.answered, [])
    XCTAssertEqual(book.visible(CorcAskFeed.asks(from: live)).count, 1, "the bubble shows the re-ask")
    for action in [AutomationBannerAction.rotateAnyway, .cancelRotation] {
      let click = AskClick.banner(pane: Ask.api, source: .rotation, occurrence: 1, action: action)
      XCTAssertEqual(AskAnswer.perform(click, live: live, book: book).outcome, .run(Ask.onBanner(action)), "\(action)")
    }
  }
}
