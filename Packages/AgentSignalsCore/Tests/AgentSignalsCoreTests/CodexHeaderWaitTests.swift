import Foundation
import XCTest
@testable import AgentSignalsCore

final class CodexHeaderWaitTests: XCTestCase {
  private let thread = CodexThreadWatch()

  private func shown(_ name: String) throws -> PaneScreen {
    try CodexScreenFixture.screen(name, in: "codex/cx1-0164-screens.txt")
  }

  func testFreshAndResumedIdleBoxesReadWaitingBeforeOutputTimer() throws {
    let idle = try shown("t-first-plain")
    XCTAssertTrue(CodexHeaderWait.isWaiting(on: idle, thread: thread, state: .starting, turnSettle: .settled))
    XCTAssertTrue(CodexHeaderWait.isWaiting(on: idle, thread: thread, state: .atPrompt(since: Date()), turnSettle: .settled))
    XCTAssertFalse(CodexHeaderWait.isWaiting(on: idle, thread: thread, state: .working, turnSettle: .settled))
    XCTAssertFalse(CodexHeaderWait.isWaiting(on: idle, thread: thread, state: .atPrompt(since: Date()), turnSettle: .settling(1)))
  }

  func testTrustAndApprovalReadWaitingWithoutIdleBox() throws {
    let trust = try shown("t-first-repo")
    XCTAssertTrue(CodexHeaderWait.isWaiting(on: trust, thread: thread, state: .starting, turnSettle: .settled))
    let approval = try shown("o-O1-exec-overlay")
    XCTAssertTrue(CodexHeaderWait.isWaiting(on: approval, thread: thread, state: .awaitingPermission, turnSettle: .turnRunning))
    XCTAssertFalse(CodexHeaderWait.isWaiting(on: try shown("s-subagent-view"), thread: thread, state: .starting, turnSettle: .settled))
    XCTAssertFalse(CodexHeaderWait.isWaiting(on: nil, thread: thread, state: .starting, turnSettle: .settled))
  }
}
