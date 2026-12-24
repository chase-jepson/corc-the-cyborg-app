@testable import AgentSignalsCore
import AgentStateCore
import Foundation
import SessionAllocation
import SessionRotation
import XCTest
@testable import OrchestrationCore

/// CX8d, finding 4 of the first real Codex rotation, through `CodexPlay`: Type into Codex sessions goes off 1 s after the handoff request. Before, the words blamed the folder's trust, the bubble
/// offered Try Again, and the pane never showed why.
final class CodexKillSwitchWordsTests: CodexPlayTestCase {
  private func display(_ status: RotationStatus) -> RotationPaneDisplay {
    RotationBanners.display(status, facts: RotationBannerFacts(percent: 90, mode: .automatic, provider: .codex), time: { _ in "" })
  }

  /// A cell shows one banner, and the toggle's own pause banner stands above a rotation's (CX8b: the reason never showed there). This one goes first, for as long as the toggle is off.
  private func assertThePaneShowsIt(_ banner: PaneAutomationBanner) throws {
    let pane = UUID()
    let paused = PaneAutomationBanner(
      source: .pausedVersion, text: "Type into Codex sessions is off in Settings ▸ Automation.",
      detail: PaneAutomationBannerDetail(.automationPaused(.providerWritesOff(.codex), isHooksOff: false)), tone: .warning)
    var board = PaneAutomationBoardState()
    board.publish(paused, pane: pane)
    board.publish(banner, pane: pane)
    XCTAssertEqual(board.primary(for: pane, at: Date().addingTimeInterval(3600)), banner)
    var limited = board
    let limit = PaneAutomationBanner(
      source: .limit, text: "A limit.", detail: PaneAutomationBannerDetail(.lastTurnFailed), tone: .problem)
    limited.publish(limit, pane: pane)
    XCTAssertEqual(limited.primary(for: pane, at: Date().addingTimeInterval(3600)), limit, "a limit still comes first")
  }

  /// ⟲ With the toggle off, no stop offers Try Again: nothing observes the pane, so it could start nothing. The stop stays readable, and its other buttons stay. With it on, and on Claude, as before.
  func testNoStopOffersTryAgainWithTheToggleOff() throws {
    let off = AgentAutomationUse.of(
      launch: AgentLaunchFacts(provider: .codex, writeGate: .allowed, lineage: .usable), offReason: nil, livePause: .providerWritesOff(.codex))
    let failed = RotationStatus(phase: .rolledBack, lastRollback: .noHandoff)
    let facts = { (provider: Provider) in RotationBannerFacts(percent: 90, mode: .automatic, provider: provider) }
    let shown = try XCTUnwrap(RotationBanners.display(failed, facts: facts(.codex), time: { _ in "" }, use: off).banner)
    XCTAssertTrue(shown.text.contains("no handoff in 10 min"))
    XCTAssertEqual(shown.buttons.map(\.action), [.showDetails])
    XCTAssertTrue(
      try XCTUnwrap(RotationBanners.display(failed, facts: facts(.codex), time: { _ in "" }, use: .full).banner).buttons.contains { $0.action == .tryAgain })
    XCTAssertTrue(
      try XCTUnwrap(RotationBanners.display(failed, facts: facts(.claude), time: { _ in "" }, use: off).banner).buttons.contains { $0.action == .tryAgain })
    let waiting = RotationStatus(phase: .pending, reason: .context, wait: .notice(until: Date()))
    XCTAssertEqual(RotationBanners.display(waiting, facts: facts(.codex), time: { _ in "" }, use: off), .none, "a wait still says nothing")
  }

  /// ⟲ The run: the toggle's name in the pane, no Try Again, no bubble, no launch, and the session stays. The toggle coming back lets it go again, by itself, and it takes over.
  func testTheToggleMidRunSaysSoAndComesBack() async throws {
    play.turnsTypingOffAtTheRequest = true
    try play.turn(first, tokens: 232_560, reply: "M2-DONE")
    await tick(until: { await self.coordinator.status.lastRollback != nil })

    let status = await coordinator.status
    XCTAssertEqual(status.lastRollback, .typingTurnedOff)
    XCTAssertTrue(play.launches.isEmpty)
    let shown = display(status)
    XCTAssertEqual(
      shown.banner?.text, "Type into Codex sessions went off in Settings ▸ Automation, so this rotation stopped.")
    XCTAssertEqual(shown.banner?.buttons ?? [], [], "nothing to retry")
    XCTAssertEqual(shown.banner?.tone, .info, "nothing failed")
    XCTAssertNil(RotationNotices.failed(.typingTurnedOff, agentName: "pane"), "no bubble says it didn't finish")
    XCTAssertFalse(
      RotationBanners.isWaitOverTyping(status, provider: .codex, use: play.use(of: first)), "the pane shows it with the toggle off")
    try assertThePaneShowsIt(try XCTUnwrap(shown.banner))
    let lineage = await store.load().lineage
    XCTAssertEqual(lineage?.generations.count, 1)

    play.isTypingOn = true
    await tick(until: { await self.coordinator.status.phase == .rotated })
    let after = await coordinator.status
    XCTAssertNil(after.lastRollback)
    XCTAssertEqual(play.launches.count, 1)
    XCTAssertEqual(play.ended, [first])
  }
}
