import Foundation
import XCTest
@testable import AgentSignalsCore

/// How long Codex's input box has been out of sight (A5, CX6), across a change of the pane's size (CX8h).
final class CodexBoxWatchTests: XCTestCase {
  /// ⟲ Mutant: a settling look resets the watch. A size on its way says nothing of the box, so a box out of sight for 60 s still reaches its words across one. A box back in sight still clears it.
  func testASizeChangeDoesntResetTheWatch() {
    let hidden = CodexScreenReading.cannotTell(.inputBoxHidden)
    let start = Clock.at(100)
    let watch = CodexBoxWatch()
      .noting(hidden, isIdleAndSettled: true, at: start)
      .noting(.cannotTell(.sizeSettling), isIdleAndSettled: true, at: start.addingTimeInterval(30))
      .noting(hidden, isIdleAndSettled: true, at: start.addingTimeInterval(31.5))
    XCTAssertEqual(watch.reading(hidden, now: start.addingTimeInterval(59)), hidden)
    XCTAssertEqual(watch.reading(hidden, now: start.addingTimeInterval(60)), .cannotTell(.inputBoxNotFound))
    let back = watch.noting(.mainConversation, isIdleAndSettled: true, at: start.addingTimeInterval(61))
    XCTAssertEqual(back.reading(hidden, now: start.addingTimeInterval(62)), hidden)
  }
}
