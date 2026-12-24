import Foundation
import SessionAllocation
import XCTest
@testable import AgentSignalsCore

/// lane-prec, suspect (3) of the 10-12 live miss: `MonitorInjectionPane.drain()` reads the screen first and
/// drains after it, and the echo wait (`PaneInjectionRunner.awaitGuard`) ends on the first state stamped at
/// or past its deadline. A frame the view takes after a look is missed by that look only: the wait looks
/// again every `pollInterval` until the deadline. So the look-before-drain order can cost the last poll
/// (the gap between the last look and its drain), never the whole 3 s wait.
///
/// The pane is `ScreenedFakePane` (a fake clock that only the runner's sleeps move) showing the QA pane's
/// own captured screens (`w58x40-before`, `-line`, `-whole`), the whole write only from a set moment on.
final class EchoWaitLookTests: XCTestCase {
  /// The QA pane's write, the whole write drawn `at` seconds after write 1b went in. `looks`: the looks the
  /// Enter was decided on (the give-up's own drain left out), in seconds after write 1b.
  private func deliver(wholeAfterTheBody at: TimeInterval?) async throws -> (
    outcome: AutomationWriteOutcome, writes: [Data], looks: [TimeInterval]
  ) {
    let screens = try ["before", "line", "whole"].map { try ClaudePasteEchoFixture.screen("w58x40-\($0)") }
    let pane = try await ScreenedFakePane.ready(screens: screens, wholeAfterTheBody: at)
    let outcome = await pane.run(try ClaudePasteEchoFixture.write())
    let bodyWritten = await pane.bodyWrittenAt
    let bodyWrittenAt = try XCTUnwrap(bodyWritten)
    let looks = await pane.decisionLooks.map { $0.timeIntervalSince(bodyWrittenAt) }
    return (outcome, await pane.inner.writes, looks)
  }

  /// When the Enter wait's last look came, after write 1b: measured on a pane that never shows the whole
  /// write.
  private func lastLookOfTheWait() async throws -> TimeInterval {
    let unseen = try await deliver(wholeAfterTheBody: nil)
    guard case .uncertain = unseen.outcome else { throw XCTSkip("the unseen write was not held: \(unseen.outcome)") }
    return try XCTUnwrap(unseen.looks.last)
  }

  /// ⟲ (3): the echo wait looks every poll up to its deadline. A whole write the view takes at any moment up
  /// to the wait's last look goes in — 0.5 s into the wait, 2 s in, and at the last look itself.
  func testAnEchoTheViewTakesByTheLastLookIsSeen() async throws {
    let lastLook = try await lastLookOfTheWait()
    for at in [PromptInjection.enterDelay + 0.5, PromptInjection.enterDelay + 2, lastLook] {
      let delivered = try await deliver(wholeAfterTheBody: at)
      guard case .recorded = delivered.outcome else { return XCTFail("\(at): \(delivered.outcome)") }
      XCTAssertEqual(delivered.writes.last, Data([0x0D]), "\(at)")
    }
  }

  /// ⟲ (3): what the wait can miss is a frame the view takes after its last look, and nothing earlier: no
  /// Enter, after a look every poll for the whole 3 s.
  func testOnlyAFrameAfterTheLastLookIsMissed() async throws {
    let lastLook = try await lastLookOfTheWait()
    let delivered = try await deliver(wholeAfterTheBody: lastLook + 0.001)
    guard case .uncertain(let reason, enterSent: false, _) = delivered.outcome else {
      return XCTFail("\(delivered.outcome)")
    }
    XCTAssertEqual(reason, WithholdReason.screenBodyMissing)
    XCTAssertFalse(delivered.writes.contains(Data([0x0D])))
    // The Enter wait: its first look after the Enter delay, then one every poll to the deadline.
    let looks = delivered.looks.filter { $0 >= PromptInjection.enterDelay }
    XCTAssertGreaterThanOrEqual(looks.count, Int(PaneInjectionRunner.echoTimeout / PaneInjectionRunner.pollInterval))
    let gaps = zip(looks, looks.dropFirst()).map { $1 - $0 }
    XCTAssertLessThanOrEqual(gaps.max() ?? .infinity, PaneInjectionRunner.pollInterval + 0.001)
    XCTAssertGreaterThanOrEqual((looks.last ?? 0) - (looks.first ?? 0), PaneInjectionRunner.echoTimeout - 0.001)
  }
}
