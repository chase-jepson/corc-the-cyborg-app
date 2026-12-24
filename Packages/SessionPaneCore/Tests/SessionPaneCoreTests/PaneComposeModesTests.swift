import Foundation
import Observation
import XCTest

@testable import SessionPaneCore

/// Q23 (A2): the compose chip mirrors each pane view's own Option mode, which SwiftTerm flips inside
/// its `keyDown` on ⌥⌘O and tells no one. The map re-reads the view one run-loop turn after every
/// key-down (whatever the key), and never writes while SwiftUI builds a view.
@MainActor
final class PaneComposeModesTests: XCTestCase {
  /// A pane view's Option mode, as the view itself holds it.
  private final class FakeView {
    var isMeta: Bool
    init(isMeta: Bool) { self.isMeta = isMeta }
  }

  /// Run-loop turns the test runs by hand.
  @MainActor
  private final class Turns {
    var pending: [@MainActor @Sendable () -> Void] = []

    func runAll() {
      while !pending.isEmpty {
        let work = pending
        pending = []
        work.forEach { $0() }
      }
    }
  }

  private final class Flag: @unchecked Sendable {
    var isSet = false
  }

  private let id = UUID()
  private var turns = Turns()
  private lazy var modes = PaneComposeModes(nextTurn: { [turns] work in turns.pending.append(work) })

  /// Fires `flag` when anything `read` looks at changes.
  private func observe(_ read: @escaping () -> Void) -> Flag {
    let flag = Flag()
    withObservationTracking(read) { flag.isSet = true }
    return flag
  }

  // MARK: the re-read rule

  /// ⌥⌘O: SwiftTerm flips the view while it handles the key, after the app saw the key-down. The
  /// re-read on the next turn sees the flip; a read at key-down time would not.
  func testAKeyDownReReadsTheViewOnTheNextTurn() {
    let view = FakeView(isMeta: true)
    modes.paneAppeared(id) { view.isMeta }
    turns.runAll()
    XCTAssertFalse(modes.isComposing(id))

    modes.keyDownWillReach(id) { view.isMeta }
    view.isMeta = false  // SwiftTerm's own toggle, inside its keyDown
    XCTAssertFalse(modes.isComposing(id), "written before the key was handled")
    turns.runAll()
    XCTAssertTrue(modes.isComposing(id))

    modes.keyDownWillReach(id) { view.isMeta }
    view.isMeta = true
    turns.runAll()
    XCTAssertFalse(modes.isComposing(id))
  }

  /// A new pane's view is made inside `updateNSView`: its mode is recorded on the next turn, never at
  /// once. A pane that starts in compose mode (the Settings default) shows it after that turn.
  func testANewPaneIsRecordedOnTheNextTurnNeverAtOnce() {
    let view = FakeView(isMeta: false)
    let changed = observe { _ = self.modes.isComposing(self.id) }
    modes.paneAppeared(id) { view.isMeta }
    XCTAssertFalse(changed.isSet, "wrote the map while the view was being made")
    XCTAssertFalse(modes.isComposing(id))
    turns.runAll()
    XCTAssertTrue(modes.isComposing(id))
  }

  /// A key-down re-read that finds no change writes nothing, so typing never redraws the headers.
  func testAReReadWithNoChangeWritesNothing() {
    let view = FakeView(isMeta: true)
    modes.paneAppeared(id) { view.isMeta }
    turns.runAll()
    let changed = observe { _ = self.modes.isComposing(self.id) }
    for _ in 0..<5 {
      modes.keyDownWillReach(id) { view.isMeta }
    }
    turns.runAll()
    XCTAssertFalse(changed.isSet)
  }

  /// A view that went away before the turn (pane closed) is not read back into the map.
  func testAGoneViewIsNotRecorded() {
    modes.keyDownWillReach(id) { nil }
    turns.runAll()
    XCTAssertFalse(modes.isComposing(id))
  }

  func testForgetDropsThePaneAndOnlyItsPane() {
    let other = UUID()
    let view = FakeView(isMeta: false)
    modes.paneAppeared(id) { view.isMeta }
    modes.paneAppeared(other) { view.isMeta }
    turns.runAll()
    modes.forget(id)
    XCTAssertFalse(modes.isComposing(id))
    XCTAssertTrue(modes.isComposing(other))
  }

  /// A pane forgotten (closed) before its pending re-read ran stays forgotten.
  func testAReReadAfterForgetDoesNotBringThePaneBack() {
    let view = FakeView(isMeta: true)
    modes.paneAppeared(id) { view.isMeta }
    turns.runAll()
    modes.keyDownWillReach(id) { view.isMeta }
    view.isMeta = false
    modes.forget(id)
    turns.runAll()
    XCTAssertFalse(modes.isComposing(id))
  }

  /// The production turn is the main queue's next pass.
  func testTheDefaultTurnRunsOnTheMainQueueLater() {
    let modes = PaneComposeModes()
    let view = FakeView(isMeta: false)
    modes.paneAppeared(id) { view.isMeta }
    XCTAssertFalse(modes.isComposing(id))
    let done = expectation(description: "next turn")
    DispatchQueue.main.async { done.fulfill() }
    wait(for: [done], timeout: 5)
    XCTAssertTrue(modes.isComposing(id))
  }
}
