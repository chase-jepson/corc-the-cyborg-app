import Foundation
import SessionAllocation
import XCTest
@testable import AgentSignalsCore

/// Core-three I1b #5 — the "Automation paused" banner's words (A17). Nothing on it lifts a pause: every version Corc can
/// read is written to (Chase's 2026-10-23 ruling, H1).
final class PausedVersionNoticeTests: XCTestCase {
  private let codexOn = SignalSupport(isCodexWriteEnabled: true)

  /// ⟲ The pause's own words: Codex with its toggle off, a version Corc can't read, a change the self-check found.
  func testTheNoticeSaysThePause() throws {
    let support = SignalSupport()
    let codex = try XCTUnwrap(PausedVersionNotice(support.writeGate(provider: .codex, version: "0.157.1"), provider: .codex))
    XCTAssertEqual(codex.text, "Type into Codex sessions is off in Settings ▸ Automation.")
    let unknown = try XCTUnwrap(PausedVersionNotice(support.writeGate(provider: .claude, version: nil), provider: .claude))
    XCTAssertEqual(unknown.text, "Automation paused: Corc can't tell which Claude version runs here.")
    let changed = WriteGate.paused(.contractChanged(.claude, version: "2.1.311", findings: ["Claude's status-line data has no version."]))
    XCTAssertEqual(
      try XCTUnwrap(PausedVersionNotice(changed, provider: .claude)).text,
      "Automation paused: Claude 2.1.311 changed in a way Corc can't read. Claude's status-line data has no version.")
  }

  /// ⟲ Step 6 A0: the notice keeps the gate's own pause, so a second surface (Corc's bubble) tells a changed contract
  /// from an unknown version without reading the banner's words.
  func testTheNoticeKeepsTheGatesPause() throws {
    let pauses: [(WritePause, Provider)] = [
      (.providerWritesOff(.codex), .codex), (.versionUnknown(.claude), .claude),
      (.contractChanged(.claude, version: "2.1.311", findings: ["x"]), .claude),
    ]
    for (pause, provider) in pauses {
      XCTAssertEqual(try XCTUnwrap(PausedVersionNotice(.paused(pause), provider: provider)).pause, pause)
    }
  }

  /// ⟲ Chase, 2026-10-23, H1: an update shows no banner — every version Corc can read is written to.
  func testAnAllowedVersionHasNoBanner() {
    for version in ["2.1.293", "2.1.311", "2.2.0"] {
      XCTAssertNil(PausedVersionNotice(SignalSupport().writeGate(provider: .claude, version: version), provider: .claude))
    }
    for version in ["0.161.0", "0.164.0", "0.999.0"] {
      XCTAssertNil(PausedVersionNotice(codexOn.writeGate(provider: .codex, version: version), provider: .codex))
    }
  }
}
