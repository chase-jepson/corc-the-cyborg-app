import AgentSignalsCore
import Foundation
import SessionAllocation
import SessionRotation
import XCTest
@testable import OrchestrationCore

/// lane-mark8 item 1 (review-mark round 2, opened by lane-mark7's 2 s margin): on a loaded Mac Corc's `Stop` helper can start a second or more after Claude started it, in one batch
/// with the owner's own Stop hooks. Stamped when it wrote its line, the turn's end came after those hooks were born, so they read as born inside the turn: the agent's work, in the
/// mark's begin list, stopped. Each line now carries the helper's own birth, and the turn windows go by it.
final class HookBirthStampScanTests: XCTestCase {
  private let start: Double = 1_000_000
  private func at(_ seconds: Double) -> Date { Date(timeIntervalSince1970: start + seconds) }
  private func micro(_ seconds: Double) -> UInt64 { UInt64((start + seconds) * 1_000_000) }

  private func hook(_ stdin: [String: Any], written: Double, born: Double) throws -> AgentSignal {
    let data = try JSONSerialization.data(withJSONObject: stdin)
    let line = ClaudeHookProjection.line(
      stdin: data, event: stdin["hook_event_name"] as? String ?? "", agent: "agent-1", generation: 1, at: at(written), born: at(born))
    let reader = SignalSpoolReader(agent: "agent-1", generation: 1, subscription: .claudePersonal)
    guard case .hook(let event) = reader.read(line: line.dropLast(), now: at(written)) else { throw XCTSkip("not a hook line") }
    return event.signal
  }

  /// The turns a Claude pane records: a prompt whose helper ran at once, and a `Stop` whose helper was born at the batch's birth (100) and wrote its line `late` seconds after.
  private func turns(stopWrittenLate late: Double) throws -> AgentTurnWindows {
    let common: [String: Any] = ["session_id": "s", "transcript_path": "/private/tmp/t.jsonl", "prompt_id": "p1"]
    let prompt = try hook(common.merging(["hook_event_name": "UserPromptSubmit", "prompt": "go"]) { $1 }, written: 40.01, born: 40)
    let stop = try hook(
      common.merging(["hook_event_name": "Stop", "last_assistant_message": "Done.", "background_tasks": [] as [Any]]) { $1 }, written: 100 + late, born: 100)
    return [prompt, stop].reduce(AgentInputStateMachine(subscription: .claudePersonal, generation: 1)) { $0.applying($1) }.turnWindows
  }

  /// The tree at the turn's end: the owner's Stop hook (`node`, a session of its own) born with the batch, 20 ms before Corc's helper, and a job the agent started 3 s before.
  private var tree: [ProcessSnapshotEntry] {
    [
      ProcessSnapshotEntry(pid: 500, parent: 1, startMicroseconds: micro(0), name: "claude.exe", processGroup: 500),
      ProcessSnapshotEntry(pid: 501, parent: 500, startMicroseconds: micro(99.98), name: "node", processGroup: 501),
      ProcessSnapshotEntry(pid: 502, parent: 500, startMicroseconds: micro(97), name: "zsh", processGroup: 502),
    ]
  }

  /// ⟲ Mutant "the windows go by the write time": a `Stop` helper that starts 3 s after its batch still ends the turn at the batch's birth. The owner's Stop hook born with the batch
  /// is the CLI's own: never listed as the agent's work, so no begin list at the mark can have it, and the run waits for it. The agent's job from 3 s before stays its work. Written
  /// at once, the line reads the same.
  func testAStopHelperThatStartsThreeSecondsLateStillEndsTheTurnAtItsBatchsBirth() throws {
    for late in [3.0, 0.001] {
      let turns = try turns(stopWrittenLate: late)
      XCTAssertEqual(turns.lastEnd, at(100), "late \(late)")
      XCTAssertEqual(ProtectedOperationScan.backgroundProcesses(in: tree, root: 500, turns: turns).compactMap(\.pid), [502], "late \(late)")
      XCTAssertEqual(ProtectedOperationScan.helpersInFlight(in: tree, root: 500, turns: turns).compactMap(\.pid), [501], "late \(late)")
      XCTAssertEqual(ProtectedOperationScan.stopPhase(in: tree, root: 500, turns: turns).compactMap(\.pid), [501], "late \(late)")
    }
  }
}
