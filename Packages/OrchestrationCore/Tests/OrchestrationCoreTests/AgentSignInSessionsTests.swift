import Foundation
import SessionAllocation
import XCTest
@testable import OrchestrationCore

/// Review L4: one sign-in at a time per account. A second Sign In… while that account's sign-in still
/// runs shows the running one; two `codex login` servers would fight over one port.
final class AgentSignInSessionsTests: XCTestCase {
  private let first = UUID()
  private let second = UUID()

  /// ⟲ While an account's sign-in runs, it is the one to show.
  func testARunningSignInIsReused() {
    var sessions = AgentSignInSessions()
    sessions.started(first, for: .codexPersonal)

    XCTAssertEqual(sessions.running(for: .codexPersonal, isRunning: { _ in true }), first)
  }

  /// ⟲ Once it ended or was closed, a new one may start.
  func testAnEndedSignInIsForgotten() {
    var sessions = AgentSignInSessions()
    sessions.started(first, for: .codexPersonal)

    XCTAssertNil(sessions.running(for: .codexPersonal, isRunning: { _ in false }))
    XCTAssertNil(sessions.running(for: .codexPersonal, isRunning: { _ in true }), "an ended one never comes back")
  }

  /// Each account has its own.
  func testEachAccountHasItsOwn() {
    var sessions = AgentSignInSessions()
    sessions.started(first, for: .claudePersonal)
    sessions.started(second, for: .codexPersonal)

    XCTAssertEqual(sessions.running(for: .claudePersonal, isRunning: { _ in true }), first)
    XCTAssertEqual(sessions.running(for: .codexPersonal, isRunning: { _ in true }), second)
    XCTAssertNil(sessions.running(for: .claudeWork, isRunning: { _ in true }))
  }

  // MARK: Watching a session's end (PP4 N2)

  /// ⟲ One pane never has two watches: a reuse while its watch still runs starts none.
  func testAWatchedSessionGetsNoSecondWatch() {
    var sessions = AgentSignInSessions()
    XCTAssertTrue(sessions.beginWatch(first))
    XCTAssertFalse(sessions.beginWatch(first), "a reuse started a second watch")
  }

  /// ⟲ A pane reused after its watch ran out is watched again, so its end still refreshes readiness.
  func testASessionWhoseWatchEndedIsWatchedAgain() {
    var sessions = AgentSignInSessions()
    XCTAssertTrue(sessions.beginWatch(first))
    sessions.endWatch(first)
    XCTAssertTrue(sessions.beginWatch(first), "a reuse past the watch limit had no watch")
  }

  /// Each session has its own watch.
  func testEachSessionHasItsOwnWatch() {
    var sessions = AgentSignInSessions()
    XCTAssertTrue(sessions.beginWatch(first))
    XCTAssertTrue(sessions.beginWatch(second))
    sessions.endWatch(second)
    XCTAssertFalse(sessions.beginWatch(first))
  }

  /// ⟲ R15: while an account's old sign-in is being closed for a new one, no other close or sign-in for
  /// it may start; other accounts are not held back.
  func testAClosingAccountHoldsBackItsSignIns() {
    var sessions = AgentSignInSessions()

    XCTAssertTrue(sessions.beginClosing(.claudePersonal))
    XCTAssertTrue(sessions.isClosing(.claudePersonal))
    XCTAssertFalse(sessions.beginClosing(.claudePersonal), "one close at a time")
    XCTAssertFalse(sessions.isClosing(.codexPersonal))

    sessions.endClosing(.claudePersonal)
    XCTAssertFalse(sessions.isClosing(.claudePersonal))
    XCTAssertTrue(sessions.beginClosing(.claudePersonal))
  }

  /// The plain words a held-back sign-in shows.
  func testAHeldBackSignInSaysWhy() {
    XCTAssertEqual(
      AgentSignInError.stillClosing(.codex).localizedDescription,
      "The last Codex sign-in is still closing. Try again in a moment.")
  }
}
