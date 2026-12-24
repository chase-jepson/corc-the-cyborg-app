@testable import AgentSignalsCore
import AgentStateCore
import Foundation
import SessionAllocation
import SessionRotation
import XCTest
@testable import OrchestrationCore

/// Chase's ruling, 2026-11-04, through `CodexPlay`, with real signals, a real verdict and the real banners: a session told to wait hands off with `STATUS: waiting`. Nothing starts its work, the pane
/// says why until the owner's key, and a message from another agent still goes in. The rule itself, on both providers, is `WaitingStatusRotationTests`.
final class CodexWaitingStatusTests: CodexPlayTestCase {
  private let tokensPastTheMarks = 232_560
  private let waitingBanner = "Rotated. The fresh session confirmed the handoff. This session is waiting for you, so Corc didn't start the work. Tell it what to do."

  private func display(_ status: RotationStatus, rotatedAgo seconds: TimeInterval = 0) -> RotationPaneDisplay {
    let rotatedAt = Date().addingTimeInterval(-seconds)
    return RotationBanners.display(status, facts: RotationBannerFacts(percent: 5, mode: .automatic, rotatedAt: rotatedAt, provider: .codex), time: { _ in "" })
  }

  private func settle(_ agent: AgentRef) async throws {
    _ = play.pump(agent)
    try await Task.sleep(nanoseconds: 700_000_000)
    for _ in 0..<3 { await tick(agent) }
  }

  /// ⟲ The whole way. No Continue. The banner stands with no expiry, past the Done banner's 10 s. A message still goes in, and its turn ends nothing. The owner's key ends the wait, and the banner goes.
  func testWaitingGetsNoContinueAndTheBannerStandsUntilTheOwnersKey() async throws {
    play.handoffStatusWord = "waiting"
    try play.turn(first, tokens: tokensPastTheMarks, reply: "M2-DONE")
    await tick(until: isRotated)
    try await settle(second)

    XCTAssertTrue(play.typed(into: second).isEmpty, "no Continue went into a session told to wait")
    let pending = await coordinator.pendingContinue
    XCTAssertNil(pending)
    let waiting = await coordinator.status
    XCTAssertTrue(waiting.isWaitingForOwner)
    XCTAssertFalse(waiting.isWaitingAfterPlanMode)
    let banner = try XCTUnwrap(display(waiting, rotatedAgo: 60).banner)
    XCTAssertEqual(banner.text, waitingBanner)
    XCTAssertNil(banner.expiresAt, "it stays until the owner's key")
    XCTAssertEqual(banner.tone, .warning)

    // A message from another agent goes in: it isn't held, and its turn is no answer.
    XCTAssertEqual(play.holds(.message, of: second), [], "a sender's message is a real input it should see")
    try play.turn(second, prompt: "A message from another agent.", tokens: 40_000, reply: "Noted. Still waiting.")
    try await settle(second)
    let afterAMessage = await coordinator.status
    XCTAssertTrue(afterAMessage.isWaitingForOwner, "a message is no OK from the owner")
    XCTAssertEqual(play.typed(into: second), [], "and still no Continue")

    await coordinator.activity(.userInput, of: second)
    let typed = await coordinator.status
    XCTAssertFalse(typed.isWaitingForOwner)
    XCTAssertLessThan(try XCTUnwrap(display(typed, rotatedAgo: 60).banner?.expiresAt), Date(), "a banner long past its 10 s goes")
  }

  /// ⟲ A status Corc can't read (CX8e, N3), the whole way: no Continue, and the pane says why in a banner with no expiry, where it was a plain Rotated banner for 10 s and then an idle pane. The owner's key ends it.
  func testAStatusNobodyCanReadStandsInThePaneUntilTheOwnersKey() async throws {
    play.handoffStatusWord = "maybe"
    try play.turn(first, tokens: tokensPastTheMarks, reply: "M2-DONE")
    await tick(until: isRotated)
    try await settle(second)
    XCTAssertTrue(play.typed(into: second).isEmpty)
    let waiting = await coordinator.status
    XCTAssertTrue(waiting.isWaitingForOwner)
    let banner = try XCTUnwrap(display(waiting, rotatedAgo: 60).banner)
    XCTAssertEqual(banner.text, "Rotated. The fresh session confirmed the handoff. Corc couldn't read this handoff's status, so it didn't start the work. Tell this session what to do.")
    XCTAssertNil(banner.expiresAt, "it stays until the owner's key")
    XCTAssertEqual(banner.tone, .warning)
    await coordinator.activity(.userInput, of: second)
    let typed = await coordinator.status
    XCTAssertFalse(typed.isWaitingForOwner)
  }

  /// ⟲ `working` goes as it did: Continue typed, the Done banner on its 10 s, no wait.
  func testWorkingStillGetsContinue() async throws {
    try play.turn(first, tokens: tokensPastTheMarks, reply: "M2-DONE")
    await tick(until: isRotated)
    let ended = await coordinator.status
    XCTAssertFalse(ended.isWaitingForOwner)
    XCTAssertNotNil(display(ended).banner?.expiresAt)
    await tick(until: { self.play.typed(into: self.second).count == 1 })
    XCTAssertTrue(try XCTUnwrap(play.typed(into: second).first).hasSuffix("Continue with the next step from the handoff."))
  }

  /// ⟲ Plan mode and `waiting`: Plan's hold wins. Its messages hold, in its words.
  func testPlansHoldWinsOverWaiting() async throws {
    play.handoffStatusWord = "waiting"
    play.keepPlanMode(in: first)
    try play.turn(first, tokens: tokensPastTheMarks, reply: "M2-DONE")
    await tick(until: isRotated)
    try await settle(second)
    XCTAssertTrue(play.holds(.message, of: second).contains(.planModeNotCarried))
    let status = await coordinator.status
    XCTAssertTrue(try XCTUnwrap(display(status).banner?.text).contains("Plan mode didn't carry over, so Corc didn't start the work."))
  }
}
