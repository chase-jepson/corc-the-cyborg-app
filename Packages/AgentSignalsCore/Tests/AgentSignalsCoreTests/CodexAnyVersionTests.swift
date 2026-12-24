import Foundation
import SessionAllocation
import XCTest
@testable import AgentSignalsCore

/// CX6 (#60, H1): once Codex writes are on, Corc types into any Codex version it can read, and its readings go exact through
/// the pane's own self-check, as Claude's do. Replays of the CX1 fixtures, zero spend; a made-up version stands for one
/// nobody has checked.
final class CodexAnyVersionTests: XCTestCase {
  private var folders: [TempFolder] = []
  private let writesOn = SignalSupport(isCodexWriteEnabled: true)

  override func tearDown() {
    folders.forEach { $0.remove() }
    folders = []
    super.tearDown()
  }

  /// `lines` followed as the App follows a rollout, each `session_meta` naming `version`.
  private func pane(_ lines: [Data], version: String = "0.999.0") throws -> AgentPaneSignals {
    let folder = try TempFolder()
    folders.append(folder)
    try folder.write("signals.jsonl", "")
    let text = lines.map { String(decoding: $0, as: UTF8.self).replacingOccurrences(of: "\"0.164.0\"", with: "\"\(version)\"") }
    try folder.write("rollout.jsonl", text.joined(separator: "\n") + "\n")
    return AgentPaneSignals(
      .init(
        agent: testAgent, generation: 1, subscription: .codexPersonal, spoolPath: folder.path("signals.jsonl"),
        launchedAt: Clock.at(0), launchVersion: version, expectsStatusLine: false)
    )
    .followingCLIFile(folder.path("rollout.jsonl")) { _ in Clock.at(1) }
    .draining(now: Clock.at(1_000_000)).signals
  }

  private func isTokenCount(_ line: Data) -> Bool {
    if case .tokenCount = CodexRolloutRecordParser.parse(line: line).record { return true }
    return false
  }

  /// ⟲ Item 9: on a made-up 0.999.0 reads and writes run with writes on, and hold with writes off.
  func testAMadeUpVersionReadsAndWritesWithWritesOnAndHoldsWithWritesOff() throws {
    let signals = try pane(try Cx1Fixture.records(session: "A", turns: ["launch", "T1"]))
    XCTAssertEqual(signals.cliVersion, "0.999.0")
    XCTAssertEqual(signals.selfCheck.result, .passed)
    XCTAssertEqual(signals.writeGate(writesOn), .allowed)
    XCTAssertEqual(signals.writeGate(SignalSupport()), .paused(.providerWritesOff(.codex)))
    let reading = signals.reading(now: Clock.at(1_000_000))
    XCTAssertEqual(reading.label, .exact, "\(reading)")
    XCTAssertEqual(reading.caveats, [])
    XCTAssertNotNil(reading.usedPercent)
  }

  /// ⟲ Mutant "Codex skips the self-check for an exact reading": a Codex reading is Corc's estimate until the check saw a
  /// turn end, and goes exact with it.
  func testACodexReadingIsExactOnlyOnceTheSelfCheckSawATurnEnd() throws {
    let turn = try Cx1Fixture.records(session: "A", turns: ["launch", "T1"])
    let last = try XCTUnwrap(turn.lastIndex(where: isTokenCount))
    let before = try pane(Array(turn[...last])).reading(now: Clock.at(1_000_000))
    XCTAssertEqual(before.label, .estimated, "\(before)")
    XCTAssertEqual(before.caveats, [.signalsUnconfirmed(waitingFor: nil)])
    XCTAssertEqual(ContextMeterText(reading: before, now: Clock.at(1_000_000)).chip.first, "~")
  }

  /// ⟲ A finding wins: the same number, Corc's estimate, for the rest of the generation.
  func testAFindingMakesACodexReadingAnEstimate() throws {
    let turn = try Cx1Fixture.records(session: "A", turns: ["launch", "T1"])
    var fields = try XCTUnwrap(JSONSerialization.jsonObject(with: try XCTUnwrap(turn.last)) as? [String: Any])
    fields["type"] = nil
    let broken = try JSONSerialization.data(withJSONObject: fields)
    let signals = try pane(turn + [broken])
    guard case .failed = signals.selfCheck.result else { return XCTFail("\(signals.selfCheck.result)") }
    let reading = signals.reading(now: Clock.at(1_000_000))
    XCTAssertEqual(reading.label, .estimated)
    XCTAssertEqual(reading.caveats, [.signalsChanged])
  }
}
