import Foundation
import SessionAllocation
@testable import AgentSignalsCore

/// An injected clock: every test time is seconds after one fixed instant. Nothing here sleeps.
enum Clock {
  static let origin = Date(timeIntervalSince1970: 1_791_413_000)

  static func at(_ seconds: TimeInterval) -> Date { origin.addingTimeInterval(seconds) }
}

let testAgent = "00000000-0000-4000-8000-0000000000a1"
/// The account every test pane runs on.
let testAccount = Subscription.claudePersonal

func signal(_ kind: AgentSignal.Kind, at seconds: TimeInterval, generation: UInt64 = 1) -> AgentSignal {
  AgentSignal(generation: generation, at: Clock.at(seconds), kind: kind)
}

extension WriteKind {
  /// Every kind but a limit's own "continue", which holds with no usage limit standing whatever else holds (CX5, I2; `CodexLimitContinueTests`).
  static var withNoLimitStanding: [WriteKind] { allCases.filter { $0 != .limitContinue } }
}

let cleanStop = AgentSignal.Kind.turnEnded(TurnEnd(promptID: "p1", replyHead: "ok", replyLength: 2))
let promptIn = AgentSignal.Kind.promptSubmitted(promptID: "p1", markers: [])

/// A transcript timestamp as Claude writes one (UTC, milliseconds, `Z`).
func transcriptStamp(_ date: Date) -> String {
  date.ISO8601Format(.iso8601.year().month().day().time(includingFractionalSeconds: true).timeZone(separator: .omitted))
}

/// Claude's `system`/`turn_duration` record, with its newline: it lands after a turn's FINAL `Stop` (C0: 0.2–0.5 s
/// after the final record; V1l: 80 ms after the `Stop`), and confirms that `Stop` ended its turn (V1l R1).
func turnDurationLine(at date: Date) -> String {
  #"{"durationMs":1000,"isMeta":false,"subtype":"turn_duration","timestamp":""# + transcriptStamp(date)
    + #"","type":"system"}"# + "\n"
}

/// A fresh folder under the temp directory for one test; files are written and appended by name.
final class TempFolder {
  let url: URL

  init() throws {
    url = FileManager.default.temporaryDirectory.appendingPathComponent("agent-signals-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
  }

  func path(_ name: String) -> String { url.appendingPathComponent(name).path }

  func write(_ name: String, _ text: String) throws {
    try Data(text.utf8).write(to: url.appendingPathComponent(name))
  }

  func append(_ name: String, _ text: String) throws {
    let handle = try FileHandle(forWritingTo: url.appendingPathComponent(name))
    defer { try? handle.close() }
    try handle.seekToEnd()
    try handle.write(contentsOf: Data(text.utf8))
  }

  func remove() {
    try? FileManager.default.removeItem(at: url)
  }
}
