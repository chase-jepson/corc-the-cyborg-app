import XCTest

@testable import CommandOSShell

/// Whether the workspace window has a sheet up, for the menu commands that must stay off meanwhile.
/// Review LOW 1 (2026-09-30): counting begin/end notices left the menus off forever after one missed
/// end notice. The window's own answer is read again on the run-loop turn after every notice, so the
/// next notice heals a missed one.
@MainActor
final class SheetPresenceTests: XCTestCase {
  /// The window as the test sets it, and the run-loop turns the presence asked for.
  private var isAttached = false
  private var turns: [@MainActor () -> Void] = []

  private func makePresence() -> SheetPresence {
    SheetPresence(isSheetAttached: { [unowned self] in isAttached }, nextTurn: { [unowned self] in turns.append($0) })
  }

  private func runNextTurn() {
    let due = turns
    turns = []
    due.forEach { $0() }
  }

  func testItStartsFromTheWindowsAnswer() {
    isAttached = true
    XCTAssertTrue(makePresence().isSheetUp)
  }

  /// The menus turn off at once; the window confirms on the next turn.
  func testABeginNoticeIsUpAtOnce() {
    let presence = makePresence()
    presence.noticed(.began)
    XCTAssertTrue(presence.isSheetUp)
    isAttached = true
    runNextTurn()
    XCTAssertTrue(presence.isSheetUp)
  }

  /// During the end notice the sheet may still be attached: the next turn decides.
  func testAnEndNoticeIsReadOnTheNextTurn() {
    let presence = makePresence()
    presence.noticed(.began)
    isAttached = true
    runNextTurn()

    presence.noticed(.ended)
    XCTAssertTrue(presence.isSheetUp, "not before the window has let the sheet go")
    isAttached = false
    runNextTurn()
    XCTAssertFalse(presence.isSheetUp)
  }

  /// The sheet ended but its end notice never came. The window becoming key again is the next notice.
  func testAMissedEndNoticeHealsOnTheNextNotice() {
    let presence = makePresence()
    presence.noticed(.began)
    isAttached = true
    runNextTurn()

    isAttached = false  // no end notice
    XCTAssertTrue(presence.isSheetUp)
    presence.noticed(.windowBecameKey)
    runNextTurn()
    XCTAssertFalse(presence.isSheetUp)
  }

  /// A second sheet, then a missed end notice for the first: the next end still leaves nothing up.
  func testAMissedEndNoticeHealsAcrossLaterSheets() {
    let presence = makePresence()
    presence.noticed(.began)
    isAttached = true
    runNextTurn()
    isAttached = false  // the first sheet's end notice is missed

    presence.noticed(.began)
    isAttached = true
    runNextTurn()
    presence.noticed(.ended)
    isAttached = false
    runNextTurn()
    XCTAssertFalse(presence.isSheetUp)
  }

  /// An alert over a sheet ends while the sheet stays: the window still has a sheet.
  func testTheWindowsAnswerWinsOverTheNotice() {
    let presence = makePresence()
    presence.noticed(.began)
    isAttached = true
    runNextTurn()

    presence.noticed(.ended)
    runNextTurn()
    XCTAssertTrue(presence.isSheetUp)
  }
}
