@testable import AgentSignalsCore
import AgentStateCore
import Foundation
import SessionAllocation
import SessionPaneCore
@testable import SessionRotation
import XCTest
@testable import OrchestrationCore

/// #89, stall B (`docs/evidence/codex-live-cx8b-2026-11-04.md`, finding 3): a pane off screen before `paused`. The cutover won, and no Continue came for 103 s, until a Show, 2.7 s after it. A Codex screen read needs a view,
/// and a view came only at the first mount. Now it comes when the pane starts (`PaneViewStart`). The real reader, verdict and coordinator; `CodexPlay` is the CLI and the pane's screen, in the App's
/// order: the fresh session is staged, hidden, with no view until adopt makes one (`AgentLauncher.show`, `makeViewAtStart`). Nobody shows any pane here.
final class UnseenCodexPaneRotationTests: CodexPlayTestCase {
  /// How long a test waits for what a stall would never bring: a RED by name, not a slow suite.
  private static let bound: TimeInterval = 8

  private func isContinueTyped() -> Bool { play.typed(into: second).count == 1 }

  override func setUp() async throws {
    try await super.setUp()
    play.readsItsScreen = true
    play.isViewAtStart = PaneViewStart.comesWithThePane(provider: .codex)
  }

  /// ⟲ Stall B, both panes never shown: a rotation comes due, the request goes in, the cutover wins, and Continue goes in, with no Show. The fresh session had no view while staged: adopt made it.
  /// Revert-check: the view at mount again (`PaneViewStart` says no); and adopt makes no view (`makesViewAtAdopt` off).
  func testARotationOfAPaneNeverShownRunsThroughToContinue() async throws {
    try play.turn(first, tokens: 232_560, reply: "M2-DONE")
    await tick(until: isRotated, within: Self.bound)
    XCTAssertTrue(play.wasStagedAtAdopt(second), "launched: no view until adopt")
    XCTAssertFalse(play.isStaged(second), "adopt made its view")
    await tick(until: { self.isContinueTyped() }, within: Self.bound)
    XCTAssertTrue(try XCTUnwrap(play.typed(into: second).first).hasSuffix("Continue with the next step from the handoff."))
    XCTAssertEqual(play.typed(into: first).count, 1, "one handoff request")
    let status = await coordinator.status
    XCTAssertNil(status.lastRollback)
  }

  /// ⟲ Stall B as it was live: the old pane on screen until the cutover, the fresh one never. Revert-check as above.
  func testAFreshSessionNeverShownGetsItsContinue() async throws {
    play.show(first)
    try play.turn(first, tokens: 232_560, reply: "M2-DONE")
    await tick(until: isRotated, within: Self.bound)
    await tick(until: { self.isContinueTyped() }, within: Self.bound)
    XCTAssertEqual(play.typed(into: second).count, 1)
  }

  /// ⟲ The stall itself, whatever the rule says today: with no view the cutover still wins, Continue holds with nothing typed, in the reader's own words, and a Show frees it at once. So the tests above can fail.
  func testWithNoViewContinueWaitsForAShow() async throws {
    play.isViewAtStart = false
    play.show(first)
    try play.turn(first, tokens: 232_560, reply: "M2-DONE")
    await tick(until: isRotated, within: Self.bound)
    let deadline = Date().addingTimeInterval(1)
    while Date() < deadline {
      await tick(second)
      _ = play.pump(second)
      try? await Task.sleep(nanoseconds: 20_000_000)
    }
    XCTAssertEqual(play.typed(into: second), [], "no Continue with no screen to read")
    XCTAssertTrue(play.holds(.continuePrompt, of: second).contains(.codexScreenUnclear(.noScreen)), "\(play.holds(.continuePrompt, of: second))")
    play.show(second)
    await tick(until: { self.isContinueTyped() }, within: Self.bound)
  }
}
