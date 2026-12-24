import SessionAllocation
import XCTest
@testable import AgentSignalsCore

/// lane-proc R2b: `turnActivitySinceStart` says whether a session still stands before its first prompt. The
/// rotation's process scan trusts a "false" to mean "the agent has run nothing yet", so every case it can't
/// tell must read as true or nil, never false.
final class TurnActivitySinceStartTests: XCTestCase {
  private func machine(_ kinds: [AgentSignal.Kind]) -> AgentInputStateMachine {
    AgentInputStateMachine(subscription: testAccount, generation: 1)
      .applying(kinds.enumerated().map { signal($0.element, at: TimeInterval($0.offset)) })
  }

  /// ⟲ Before the session's start line nothing can be said: Claude runs no hook until the folder is trusted.
  func testBeforeTheStartLineItIsUnknown() {
    XCTAssertNil(machine([]).turnActivitySinceStart)
  }

  /// ⟲ A fresh start — a launch, or a resume before any turn — with nothing since: before the first prompt.
  func testAFreshStartWithNothingSinceIsBeforeTheFirstPrompt() {
    XCTAssertEqual(machine([.sessionStarted(.startup)]).turnActivitySinceStart, false)
    XCTAssertEqual(machine([.sessionStarted(.resume)]).turnActivitySinceStart, false)
    XCTAssertEqual(machine([.sessionStarted(.startup), .notice(.idlePrompt)]).turnActivitySinceStart, false)
  }

  /// ⟲ Any prompt, turn, tool or compaction is activity, for good: the turn's end does not take it back.
  func testAPromptATurnAToolOrACompactionIsActivity() {
    let activity: [AgentSignal.Kind] = [
      promptIn, .automaticPrompt(promptID: "p1"), .turnStarted(), .toolStarted(name: "Bash"), .toolFinished(name: "Bash"),
      .compactionStarted, cleanStop,
    ]
    for kind in activity {
      XCTAssertEqual(machine([.sessionStarted(.startup), kind]).turnActivitySinceStart, true, "\(kind)")
      XCTAssertEqual(machine([kind]).turnActivitySinceStart, true, "with no start line: \(kind)")
    }
    XCTAssertEqual(machine([.sessionStarted(.startup), promptIn, cleanStop]).turnActivitySinceStart, true)
    XCTAssertEqual(
      machine([.sessionStarted(.startup), promptIn, cleanStop, .sessionStarted(.resume)]).turnActivitySinceStart, true)
  }

  /// ⟲ review-proc A1: a signal CommandOS could not read means a line may have been missed — a skipped oversized
  /// spool line, a spool cut short, hook data it could not read. That line could be the first prompt, so it reads
  /// as activity: after a fresh start, before any start line, and for good — a later fresh start clears the
  /// pane's "unknown" state, but never this.
  func testASignalCommandOSCouldNotReadReadsAsActivityForGood() {
    let unread = AgentSignal.Kind.unrecognized("a line CommandOS could not read")
    XCTAssertEqual(machine([.sessionStarted(.startup), unread]).turnActivitySinceStart, true)
    XCTAssertEqual(machine([unread]).turnActivitySinceStart, true, "with no start line")
    XCTAssertEqual(machine([unread, .sessionStarted(.startup)]).turnActivitySinceStart, true, "a fresh start took it back")
    XCTAssertEqual(
      machine([.sessionStarted(.startup), unread, .sessionStarted(.resume)]).turnActivitySinceStart, true,
      "a fresh resume took it back")
    // A start or a notice of a kind CommandOS does not know is one it could not read either.
    XCTAssertEqual(machine([.sessionStarted(.startup), .sessionStarted(.other("fork"))]).turnActivitySinceStart, true)
    XCTAssertEqual(
      machine([.sessionStarted(.startup), .notice(.other("new_notice")), .sessionStarted(.startup)]).turnActivitySinceStart, true)
  }

  /// ⟲ What this can't tell reads as activity: a start that is not fresh (`/clear`), an ended session.
  func testWhatItCanNotTellReadsAsActivity() {
    XCTAssertEqual(machine([.sessionStarted(.clear)]).turnActivitySinceStart, true)
    XCTAssertEqual(machine([.sessionStarted(.compact)]).turnActivitySinceStart, true)
    XCTAssertEqual(machine([.sessionStarted(.startup), .sessionEnded(reason: "exit")]).turnActivitySinceStart, true)
  }
}
