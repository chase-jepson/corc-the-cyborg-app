import Foundation
import XCTest
@testable import AgentSignalsCore

/// V1j delta 1: a Claude `UserPromptSubmit` that may be a cron fire holds the Enter it would take until its
/// transcript record says who started its turn (`DraftTracker.hold`): taken when a person did, given back
/// when Claude did.
final class DraftTrackerHoldTests: XCTestCase {
  /// The owner's `/cost` at 10: keys, then an Enter no prompt took. A cron fire's line at 11 holds it.
  private func heldDud() -> DraftTracker {
    var drafts = DraftTracker()
    drafts.recordDraftInput(at: Clock.at(9.5))
    drafts.recordEnter(at: Clock.at(10), midTurn: false)
    XCTAssertEqual(drafts.hold(forSubmissionAt: Clock.at(11)), Clock.at(10))
    return drafts
  }

  /// ⟲ A held Enter is no other submission's: one typed after it goes with its own prompt.
  func testAHeldEnterIsNoOtherSubmissions() {
    var drafts = heldDud()
    drafts.recordDraftInput(at: Clock.at(11.2))
    drafts.recordEnter(at: Clock.at(11.3), midTurn: true)
    XCTAssertEqual(drafts.submission(at: Clock.at(11.33)), Clock.at(11.3))
    XCTAssertEqual(drafts.endHold(of: Clock.at(11), isTaken: true), Clock.at(10))
  }

  /// ⟲ A held Enter never lapses while held: taken long past its window, it is still the prompt's.
  func testAHeldEnterNeverLapses() {
    var drafts = heldDud()
    drafts.recordDraftInput(at: Clock.at(14))
    XCTAssertEqual(drafts.pending(asOf: Clock.at(14))?.kind, .draft)
    XCTAssertEqual(drafts.endHold(of: Clock.at(11), isTaken: true), Clock.at(10))
  }

  /// ⟲ Given back, it is as if no submission had found it: past its window it is an unseen Enter.
  func testAGivenBackEnterLapsesAsUnseen() {
    var drafts = heldDud()
    XCTAssertNil(drafts.endHold(of: Clock.at(11), isTaken: false))
    XCTAssertEqual(drafts.pending(asOf: Clock.at(13))?.kind, .unseenEnter)
    XCTAssertNil(drafts.endHold(of: Clock.at(11), isTaken: true), "once")
  }

  /// ⟲ Given back while a submission that found no Enter still waits for one, that submission takes it.
  func testAGivenBackEnterGoesToASubmissionThatWaits() {
    var drafts = heldDud()
    XCTAssertNil(drafts.submission(at: Clock.at(11.1)))
    drafts.endHold(of: Clock.at(11), isTaken: false)
    XCTAssertNil(drafts.pending(asOf: Clock.at(20)), "the waiting submission took it")
  }
}
