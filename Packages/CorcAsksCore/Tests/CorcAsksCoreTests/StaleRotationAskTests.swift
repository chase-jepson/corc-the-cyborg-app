import Foundation
import OrchestrationCore
import SessionRotation
import XCTest
@testable import CorcAsksCore

/// Chase's ruling, 2026-11-12 (CT-268): a stale "Rotation didn't finish" ask goes AT ONCE when a new usage limit arrives for that pane,
/// so the bubble shows only the limit. The pane's own banner slots do not change: the bubble hides the ask, as Later does.
final class StaleRotationAskTests: XCTestCase {
  private let failed = RotationStatus(phase: .rolledBack, lastRollback: .noHandoff)

  private func failedBanner() throws -> PaneAutomationBanner { try XCTUnwrap(Ask.rotation(failed)) }

  /// One snapshot: `banners` on `pane`, plus other panes' own banners.
  private func snapshot(_ panes: [(UUID, String, [PaneAutomationBanner])], at seconds: TimeInterval) -> AskSources {
    Ask.sources(panes.map { Ask.pane($0.0, $0.1, board: Ask.board($0.2, pane: $0.0)) }, at: Ask.t0 + seconds)
  }

  private func visibleWords(_ book: CorcAskBook, _ sources: AskSources) -> [String] {
    book.visible(CorcAskFeed.asks(from: sources)).map(\.words)
  }

  /// ⟲ Mutant: the book never hides the failed ask when a limit comes. The stale ask stays under "Show N more".
  func testANewLimitClearsTheSamePanesRotationFailedAsk() throws {
    let before = snapshot([(Ask.api, "api", [try failedBanner()])], at: 0)
    var book = CorcAskBook().updated(with: before)
    XCTAssertEqual(visibleWords(book, before).count, 1)
    let after = snapshot([(Ask.api, "api", [try failedBanner(), Ask.limit()])], at: 1)
    book = book.updated(with: after)
    let words = visibleWords(book, after)
    XCTAssertEqual(words.count, 1, "\(words)")
    XCTAssertFalse(words[0].contains("did not finish"), words[0])
    XCTAssertEqual(CorcAskFeed.asks(from: after).count, 2, "the state is untouched: the banner still asks")
  }

  /// ⟲ Mutant: the clear reaching every pane. Another pane's failed ask stays.
  func testAnotherPanesFailedAskStays() throws {
    let before = snapshot([(Ask.api, "api", [try failedBanner()]), (Ask.web, "web", [try failedBanner()])], at: 0)
    var book = CorcAskBook().updated(with: before)
    let after = snapshot([(Ask.api, "api", [try failedBanner(), Ask.limit()]), (Ask.web, "web", [try failedBanner()])], at: 1)
    book = book.updated(with: after)
    let words = visibleWords(book, after)
    XCTAssertTrue(words.contains { $0.contains("\"web\"") && $0.contains("did not finish") }, "\(words)")
    XCTAssertFalse(words.contains { $0.contains("\"api\"") && $0.contains("did not finish") }, "\(words)")
  }

  /// ⟲ Mutant: the clear taking every rotation ask. Other kinds of ask on the same pane stay: a rotation that is due, a waiting alert.
  func testOtherAskKindsOnThatPaneStay() throws {
    let due = try XCTUnwrap(Ask.rotation(Ask.pending(.context, wait: .askFirst)))
    let before = AskSources(
      now: Ask.t0, timeText: Ask.timeText,
      panes: [Ask.pane(Ask.api, "api", board: Ask.board([due]), waiting: true)])
    var book = CorcAskBook().updated(with: before)
    let afterPane = Ask.pane(Ask.api, "api", board: Ask.board([due, Ask.limit()]), waiting: true)
    let after = AskSources(now: Ask.t0 + 1, timeText: Ask.timeText, panes: [afterPane])
    book = book.updated(with: after)
    let ids = Set(book.visible(CorcAskFeed.asks(from: after)).map(\.id))
    XCTAssertEqual(ids.count, 3, "the due rotation, the waiting alert and the limit all show: \(ids)")
  }

  /// ⟲ Only a NEW limit clears. A failure that comes after the limit (the usual road: the limit starts the move, the move fails) shows.
  func testAFailureAfterTheLimitShows() throws {
    let limitOnly = snapshot([(Ask.api, "api", [Ask.limit()])], at: 0)
    var book = CorcAskBook().updated(with: limitOnly)
    let both = snapshot([(Ask.api, "api", [Ask.limit(), try failedBanner()])], at: 1)
    book = book.updated(with: both)
    let words = visibleWords(book, both)
    XCTAssertTrue(words.contains { $0.contains("did not finish") }, "\(words)")
  }

  /// ⟲ Mutant: the limit counted as new on every fold. The failure that came after the limit stays through the next snapshots.
  func testAFailureAfterTheLimitStaysThroughLaterSnapshots() throws {
    var book = CorcAskBook().updated(with: snapshot([(Ask.api, "api", [Ask.limit()])], at: 0))
    book = book.updated(with: snapshot([(Ask.api, "api", [Ask.limit(), try failedBanner()])], at: 1))
    let later = snapshot([(Ask.api, "api", [Ask.limit(), try failedBanner()])], at: 2)
    book = book.updated(with: later)
    XCTAssertTrue(visibleWords(book, later).contains { $0.contains("did not finish") })
  }

  /// ⟲ A failure and a limit that arrive in the same snapshot both show: the failure was never stale.
  func testAFailureNewInTheSameSnapshotShows() throws {
    let both = snapshot([(Ask.api, "api", [try failedBanner(), Ask.limit()])], at: 0)
    let book = CorcAskBook().updated(with: both)
    let words = visibleWords(book, both)
    XCTAssertEqual(words.count, 2, "\(words)")
  }
}
