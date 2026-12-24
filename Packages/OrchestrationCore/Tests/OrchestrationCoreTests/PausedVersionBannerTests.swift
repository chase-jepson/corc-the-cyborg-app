import AgentSignalsCore
import AgentStateCore
import Foundation
@testable import OrchestrationCore
import SessionAllocation
import XCTest

/// A pane's `.pausedVersion` banner (I1b #5; lane-f6; lane-anyver): "Automation paused", for a version Corc can't read or a
/// change its self-check found, with no button — and once the gate allows the version a launch left the writes out for,
/// that Corc can type into it now and the session needs a Relaunch to use it.
final class PausedVersionBannerTests: XCTestCase {
  private let support = SignalSupport(isCodexWriteEnabled: true)

  private func notice(_ version: String?, _ provider: Provider = .codex) throws -> PausedVersionNotice {
    try XCTUnwrap(PausedVersionNotice(support.writeGate(provider: provider, version: version), provider: provider))
  }

  /// The pause, with no button: nothing on the banner lifts it.
  func testThePauseSaysItsWordsWithNoButton() throws {
    let banner = try XCTUnwrap(PausedVersionBanner.banner(notice: notice(nil, .claude), needsRelaunch: false))
    XCTAssertEqual(banner.source, .pausedVersion)
    XCTAssertEqual(banner.tone, .warning)
    XCTAssertEqual(banner.text, try notice(nil, .claude).text)
    XCTAssertEqual(banner.buttons, [])
  }

  /// ⟲ lane-anyver P5: a change a pane's self-check found shows its words and no button.
  func testAChangedContractShowsItsWordsAndNoButton() throws {
    let pause = WritePause.contractChanged(.claude, version: "2.1.311", findings: ["Claude's Stop hook data has no prompt_id."])
    let notice = try XCTUnwrap(PausedVersionNotice(.paused(pause), provider: .claude))
    let banner = try XCTUnwrap(PausedVersionBanner.banner(notice: notice, needsRelaunch: false))
    XCTAssertEqual(
      banner.text,
      "Automation paused: Claude 2.1.311 changed in a way Corc can't read. Claude's Stop hook data has no prompt_id.")
    XCTAssertEqual(banner.tone, .warning)
    XCTAssertEqual(banner.buttons, [])
  }

  /// ⟲ (lane-f6) The pause is gone, but the launch left the writes out: the pane says Corc can type into the version now
  /// and a Relaunch uses it — never nothing, which read as automation working.
  func testAPaneThatNeedsARelaunchSaysSo() throws {
    let banner = try XCTUnwrap(PausedVersionBanner.banner(notice: nil, needsRelaunch: true))
    XCTAssertEqual(banner.source, .pausedVersion)
    XCTAssertEqual(banner.tone, .info)
    XCTAssertEqual(banner.text, "Corc can type into this version now. Relaunch this session to use it.")
    XCTAssertEqual(banner.buttons, [])
  }

  /// ⟲ A14, CX7: a Codex pane's Relaunch banner names the toggle.
  func testACodexPaneThatNeedsARelaunchNamesTheToggle() throws {
    let banner = try XCTUnwrap(PausedVersionBanner.banner(notice: nil, needsRelaunch: true, provider: .codex, hasConversation: true))
    XCTAssertEqual(banner.text, "Type into Codex sessions is on now. Relaunch this session so Corc can type into it.")
  }

  /// ⟲ #87: a Codex pane Corc doesn't know to have a conversation is not told plainly that a Relaunch fixes it: Relaunch fails on none. Claude's words don't change.
  func testACodexPaneWithNoConversationIsNotPromisedARelaunch() throws {
    let banner = try XCTUnwrap(PausedVersionBanner.banner(notice: nil, needsRelaunch: true, provider: .codex, hasConversation: false))
    XCTAssertEqual(
      banner.text,
      "Type into Codex sessions is on now. Type a first prompt by hand if this session has had none, then Relaunch it so Corc can type into it. A new session also works.")
    for hasConversation in [false, true] {
      let claude = try XCTUnwrap(PausedVersionBanner.banner(notice: nil, needsRelaunch: true, provider: .claude, hasConversation: hasConversation))
      XCTAssertEqual(claude.text, VersionRelaunch.words)
    }
  }

  /// ⟲ No pause and nothing to relaunch for: no banner.
  func testNoBannerWhenWritesRun() {
    XCTAssertNil(PausedVersionBanner.banner(notice: nil, needsRelaunch: false))
  }
}
