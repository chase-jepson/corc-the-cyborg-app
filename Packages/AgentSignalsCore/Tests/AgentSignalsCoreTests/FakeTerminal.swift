import Foundation
import SessionAllocation
@testable import AgentSignalsCore

/// A fake Claude 2.1.293 behind a pane's PTY, for the monitor tests: real time, a real spool file, no
/// CLI and no model call. It is the pane's output (`PaneOutputSource`: frames with their times) and its
/// input (`PaneByteWriter`): a pasted line is echoed, a multi-line paste becomes `[Pasted text #1 …]`,
/// and a CR records the prompt (`UserPromptSubmit` with every marker) and ends the turn (`Stop`).
final class FakeTerminal: PaneOutputSource, PaneByteWriter, @unchecked Sendable {
  let spoolPath: String
  let generation: UInt64
  private let lock = NSLock()
  private var frames: [PaneOutput.Frame] = []
  private var prompt = ""
  private var turns = 0
  private var exit: Date?
  /// Every byte write the injector made.
  private(set) var written: [Data] = []
  /// Runs after each write, with its index (the CLI's reaction, or a test's).
  var afterWrite: (@Sendable (Int) -> Void)?

  init(spoolPath: String, generation: UInt64 = 1) {
    self.spoolPath = spoolPath
    self.generation = generation
  }

  var writes: [Data] { lock.withLock { written } }

  // MARK: The CLI

  /// Paste mode on and the prompt drawn, `seconds` ago (so the output is quiet now).
  func showPrompt(secondsAgo seconds: TimeInterval = 5) {
    print("\u{1B}[?2004h❯ ", at: Date().addingTimeInterval(-seconds))
  }

  func print(_ text: String, at time: Date = Date()) {
    lock.withLock {
      frames.append(PaneOutput.Frame(sequence: UInt64(frames.count), bytes: Data(text.utf8), at: time))
    }
  }

  /// One hook line. Claude names `transcript_path` on every event (C0), and the self-check holds a pane whose hook
  /// lacks it (lane-anyver P5): the fake names the key, null unless a test gives one, so the pane follows no
  /// transcript — no record to wait for, as these tests have always run.
  func hook(_ event: String, _ fields: [String: Any] = [:], at time: Date = Date(), to path: String? = nil) throws {
    var stdin = fields
    stdin["hook_event_name"] = event
    stdin["session_id"] = "s1"
    stdin["transcript_path"] = stdin["transcript_path"] ?? NSNull()
    let line = ClaudeHookProjection.line(
      stdin: try JSONSerialization.data(withJSONObject: stdin), event: event, agent: testAgent, generation: generation,
      at: time)
    let target = path ?? spoolPath
    if !FileManager.default.fileExists(atPath: target) { FileManager.default.createFile(atPath: target, contents: nil) }
    let handle = try XCTUnwrapHandle(FileHandle(forWritingAtPath: target))
    defer { try? handle.close() }
    try handle.seekToEnd()
    try handle.write(contentsOf: line)
  }

  /// A status-line update naming `version`: the session reports what runs (the launch's cached `--version` never
  /// says which version, corc's A2). Nil leaves the field out, as a Claude that changed its status line might.
  func statusLine(version: String?, at time: Date = Date()) throws {
    var fields: [String: Any] = ["session_id": "s1", "context_window": ["context_window_size": 200_000, "used_percentage": NSNull()]]
    fields["version"] = version
    let stdin = try JSONSerialization.data(withJSONObject: fields)
    let line = StatusLineProjection.line(stdin: stdin, agent: testAgent, generation: generation, at: time)
    if !FileManager.default.fileExists(atPath: spoolPath) { FileManager.default.createFile(atPath: spoolPath, contents: nil) }
    let handle = try XCTUnwrapHandle(FileHandle(forWritingAtPath: spoolPath))
    defer { try? handle.close() }
    try handle.seekToEnd()
    try handle.write(contentsOf: line)
  }

  /// A whole owner turn, `seconds` ago: started, a prompt sent, its clean end.
  func pastTurn(secondsAgo seconds: TimeInterval = 4) throws {
    let start = Date().addingTimeInterval(-seconds)
    try hook("SessionStart", ["source": "startup"], at: start)
    try hook("UserPromptSubmit", ["prompt_id": "p0", "prompt": "fix the bug"], at: start.addingTimeInterval(1))
    try hook("Stop", ["prompt_id": "p0", "last_assistant_message": "Done.", "background_tasks": []], at: start.addingTimeInterval(2))
  }

  func exitProcess(at time: Date = Date()) {
    lock.withLock { exit = time }
  }

  // MARK: PaneOutputSource

  func output(after cursor: UInt64?) -> PaneOutput {
    lock.withLock {
      let start = cursor.map { Int($0) + 1 } ?? 0
      return PaneOutput(frames: start < frames.count ? Array(frames[start...]) : [], missedFrames: false)
    }
  }

  var exitedAt: Date? { lock.withLock { exit } }

  // MARK: PaneByteWriter

  func write(_ bytes: Data, within seconds: TimeInterval) throws {
    let index: Int = lock.withLock {
      written.append(bytes)
      return written.count - 1
    }
    let text = String(decoding: bytes, as: UTF8.self)
    if bytes == Data([0x0D]) {
      let (sent, turn): (String, Int) = lock.withLock {
        defer { prompt = "" }
        if !prompt.isEmpty { turns += 1 }
        return (prompt, turns)
      }
      if !sent.isEmpty {
        try hook("UserPromptSubmit", ["prompt_id": "p\(turn)", "prompt": sent])
        print("\r\n⏺ working")
      }
    } else if text.hasPrefix("\u{1B}[200~"), text.hasSuffix("\u{1B}[201~") {
      let pasted = String(text.dropFirst(6).dropLast(6))
      lock.withLock { prompt += pasted }
      print(pasted.contains("\n") ? "[Pasted text #1 +\(pasted.split(separator: "\n").count) lines]" : pasted)
    }
    afterWrite?(index)
  }
}

private struct NoHandle: Error {}

private func XCTUnwrapHandle(_ handle: FileHandle?) throws -> FileHandle {
  guard let handle else { throw NoHandle() }
  return handle
}
