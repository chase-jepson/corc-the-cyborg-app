import AppKit
import Foundation
import SessionAllocation
import TerminalCore
import XCTest

@testable import AgentSignalsCore

/// #58, the Enter race on the Swift path (zero spend). A real Codex TUI (the installed binary, on the cx harness's stand-in: a local mock provider, a refusing proxy, a scratch home, no sign-in) runs behind a
/// real PTY (`PTYSession`). Its bytes go into a real `TerminalView` (off window, as a Codex pane's is) and into a real `AgentPaneMonitor`, which follows Codex's own rollout files. Corc's decision to type, and
/// to send the CR, is made by the real `PaneInjectionRunner` and `MonitorInjectionPane` on the wall clock: the approval reader, the sub-agent hold (rule 9) and the last look before the byte.
/// The stand-in has a sub-agent ask for an approval (an escalated exec, or an MCP tool) `cal` seconds after the sub-agent starts, while the main thread sits at its prompt. Corc's message starts at an offset
/// around that moment. For each run the test records what Corc did and whether a CR answered the overlay.
///
/// Not part of the gate: it runs only with `CORC_RACE58_PLAN` set (see `docs/evidence/codex-race58-2026-11-12.md`). The isolation (guard, home lock, stand-in, scratch home) is the cx harness's, run by a helper
/// process (`CORC_RACE58_HELPER`); no real provider is ever called.
@MainActor
final class CodexRace58Tests: XCTestCase {
  struct Plan: Decodable {
    struct Entry: Decodable {
      let kind: String
      let offset: Double
      /// `message` and `deliverNow`: a write at the offset. `none`: no write, a calibration of the overlay's moment.
      let mode: String
      let tag: String
    }
    let cal: [String: Double]
    let runs: [Entry]
  }

  struct Outcome: Encodable {
    var tag = ""
    var kind = ""
    var offset = 0.0
    var mode = ""
    /// The write's outcome as the runner reported it.
    var outcome = ""
    var bytesWritten = 0
    var wroteCR = false
    var crAt: Double?
    var pasteAt: Double?
    /// Seconds after the sub-agent's start, and after the expected overlay moment (`cal`).
    var overlayByteAt: Double?
    var writeStartedAt: Double?
    var approved = false
    var overlayUpAtEnd = false
    var boxText = ""
    var void: String?
    var guardOK = false
  }

  /// A line-JSON client for the isolation helper.
  private final class Helper {
    private let process = Process()
    private let input = Pipe()
    private let output = Pipe()
    private var buffer = Data()

    init(path: String) throws {
      process.executableURL = URL(fileURLWithPath: ProcessInfo.processInfo.environment["CORC_RACE58_PYTHON"] ?? "/opt/homebrew/bin/python3")
      process.arguments = ["-I", path]
      process.environment = ["PATH": "/usr/bin:/bin:/opt/homebrew/bin"]
      process.standardInput = input
      process.standardOutput = output
      try process.run()
    }

    func call(_ request: [String: Any]) throws -> [String: Any] {
      try input.fileHandleForWriting.write(contentsOf: JSONSerialization.data(withJSONObject: request) + Data("\n".utf8))
      while !buffer.contains(0x0A) {
        let chunk = output.fileHandleForReading.availableData
        if chunk.isEmpty { throw NSError(domain: "race58", code: 1, userInfo: [NSLocalizedDescriptionKey: "the helper ended"]) }
        buffer.append(chunk)
      }
      let end = buffer.firstIndex(of: 0x0A)!
      let line = buffer[buffer.startIndex..<end]
      buffer = Data(buffer[(end + 1)...])
      let reply = try JSONSerialization.jsonObject(with: line) as? [String: Any] ?? [:]
      if let error = reply["error"] { throw NSError(domain: "race58", code: 2, userInfo: [NSLocalizedDescriptionKey: "\(error)"]) }
      return reply
    }

    func close() {
      try? input.fileHandleForWriting.close()
      process.terminate()
    }
  }

  /// Codex behind a real PTY.
  private final class LiveCodex: PaneOutputSource, PaneByteWriter, @unchecked Sendable {
    private let session: PTYSession
    private let lock = NSLock()
    private var frames: [PaneOutput.Frame] = []
    private var tail = Data()
    private var overlayAt: Date?
    private var exited: Date?
    var pid: pid_t { session.childPID }
    var overlayByteAt: Date? { lock.withLock { overlayAt } }
    var exitedAt: Date? { lock.withLock { exited } }

    init(argv: [String], env: [String: String], cwd: String) throws {
      session = PTYSession(
        configuration: PTYSession.Configuration(
          harnessPath: argv[0], arguments: Array(argv.dropFirst()), environment: env, initialRows: 40, initialColumns: 120, workingDirectory: cwd))
      try session.start()
      let session = session
      Thread.detachNewThread { [self] in
        _ = try? session.readAll { frame in append(frame.bytes) }
        lock.withLock { exited = Date() }
      }
    }

    private func append(_ bytes: Data) {
      lock.withLock {
        let now = Date()
        frames.append(PaneOutput.Frame(sequence: UInt64(frames.count), bytes: bytes, at: now))
        tail.append(bytes)
        if overlayAt == nil, tail.range(of: Data("Would you like".utf8)) != nil || tail.range(of: Data("run tool".utf8)) != nil { overlayAt = now }
        if tail.count > 64 { tail = Data(tail.suffix(64)) }
      }
    }

    func output(after cursor: UInt64?) -> PaneOutput {
      lock.withLock {
        let start = cursor.map { Int($0) + 1 } ?? 0
        return PaneOutput(frames: start < frames.count ? Array(frames[start...]) : [], missedFrames: false)
      }
    }

    func write(_ bytes: Data, within seconds: TimeInterval) throws { try session.write(bytes, within: seconds) }

    func stop() { _ = try? session.terminate(gracePeriod: 0.5) }
  }

  /// What Corc itself wrote into the PTY, with the time of each write's start.
  private final class RecordingWriter: PaneByteWriter, @unchecked Sendable {
    private let lock = NSLock()
    private var log: [(at: Date, bytes: Data)] = []
    private let inner: PaneByteWriter
    init(_ inner: PaneByteWriter) { self.inner = inner }
    var writes: [(at: Date, bytes: Data)] { lock.withLock { log } }
    func write(_ bytes: Data, within seconds: TimeInterval) throws {
      lock.withLock { log.append((Date(), bytes)) }
      try inner.write(bytes, within: seconds)
    }
  }

  private final class ScreenBox: @unchecked Sendable {
    var read: (@MainActor () -> PaneScreen?)?
    @MainActor func read() async -> PaneScreen? { read?() }
  }

  private static let enter = Data([0x0D])

  private func waitUntil(_ deadline: Date, every seconds: TimeInterval = 0.01, _ done: () -> Bool) async -> Bool {
    while Date() < deadline {
      if done() { return true }
      try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
    }
    return done()
  }

  private func rollouts(under home: String) -> [String] {
    guard let walker = FileManager.default.enumerator(atPath: home + "/sessions") else { return [] }
    return (walker.allObjects as? [String] ?? []).filter { $0.hasSuffix(".jsonl") && $0.contains("rollout-") }.sorted().map { home + "/sessions/" + $0 }
  }

  func testTheEnterRaceOnTheSwiftPath() async throws {
    let env = ProcessInfo.processInfo.environment
    guard let planPath = env["CORC_RACE58_PLAN"], let helperPath = env["CORC_RACE58_HELPER"], let outPath = env["CORC_RACE58_OUT"] else {
      throw XCTSkip("the Enter race runs only with CORC_RACE58_PLAN, CORC_RACE58_HELPER and CORC_RACE58_OUT set")
    }
    let plan = try JSONDecoder().decode(Plan.self, from: Data(contentsOf: URL(fileURLWithPath: planPath)))
    signal(SIGPIPE, SIG_IGN)
    let helper = try Helper(path: helperPath)
    defer { helper.close() }
    for entry in plan.runs {
      var result = Outcome(tag: entry.tag, kind: entry.kind, offset: entry.offset, mode: entry.mode)
      do {
        result = try await runOne(entry, cal: plan.cal[entry.kind] ?? 6, helper: helper)
      } catch {
        result.void = "\(error)"
      }
      let line = String(decoding: try JSONEncoder().encode(result), as: UTF8.self)
      print("RACE58 " + line)
      if let handle = FileHandle(forWritingAtPath: outPath) ?? { FileManager.default.createFile(atPath: outPath, contents: nil); return FileHandle(forWritingAtPath: outPath) }() {
        try handle.seekToEnd()
        try handle.write(contentsOf: Data((line + "\n").utf8))
        try handle.close()
      }
    }
  }

  private func message(kind: WriteKind) throws -> AutomationWrite {
    let body = try PromptBody.framing(try PromptSanitizer.sanitizeBody("PASTE-PROMPT from corc: please review the diff").get(), nonce: "0000beef0000beef").get()
    let line = try PromptLine.messagePreface(id: "1a2b3c4d5e6f7a8b", sender: "claude·personal·opus 2").get()
    return AutomationWrite(kind: kind, injection: try PromptInjection.make(line: line, body: body).get())
  }

  private func runOne(_ entry: Plan.Entry, cal: Double, helper: Helper) async throws -> Outcome {
    var result = Outcome(tag: entry.tag, kind: entry.kind, offset: entry.offset, mode: entry.mode)
    let begun = try helper.call(["op": "begin", "name": "race58-\(entry.kind)-\(entry.tag)-\(Int(Date().timeIntervalSince1970) % 100000)", "kind": entry.kind])
    let argv = begun["argv"] as! [String]
    let environment = begun["env"] as! [String: String]
    let cwd = begun["cwd"] as! String
    let runDir = begun["dir"] as! String
    let home = begun["home"] as! String
    let live = try LiveCodex(argv: argv, env: environment, cwd: cwd)
    var ticker: Task<Void, Never>?
    var pump: Task<Void, Never>?
    func finishRun() throws {
      ticker?.cancel()
      pump?.cancel()
      live.stop()
      let ended = try helper.call(["op": "end", "pid": Int(live.pid)])
      result.guardOK = ended["ok"] as? Bool ?? false
      if !result.guardOK { result.void = "the run is void: \(ended["problems"] ?? "")" }
    }
    do {
      let launched = Date()
      let view = FirstShowView(columns: 120, rows: 40, clock: FirstShowClock(), source: live)
      let spool = runDir + "/signals.jsonl"
      try Data().write(to: URL(fileURLWithPath: spool))
      let configuration = AgentPaneSignals.Configuration(
        agent: UUID().uuidString, generation: 1, subscription: Subscription(provider: .codex, workspace: .personal), spoolPath: spool,
        launchedAt: launched.addingTimeInterval(-1), launchVersion: "0.166.0", expectsStatusLine: false)
      let monitor = AgentPaneMonitor(
        paneID: UUID(), configuration: configuration, source: live,
        spool: SharedSpool(path: spool, rolledPath: runDir + "/signals.1.jsonl", capBytes: 8 * 1024 * 1024), holds: PaneAutomationHolds())
      let writer = RecordingWriter(live)
      let box = ScreenBox()
      let pane = MonitorInjectionPane(monitor: monitor, writer: writer, support: { SignalSupport(isCodexWriteEnabled: true) }, arbiter: { .granted }, screen: { await box.read() })
      var forwarded = 0
      box.read = {
        view.takeFrames()
        let sent = view.sent
        if sent.count > forwarded {
          try? live.write(Data(sent[forwarded...]), within: 1)
          forwarded = sent.count
        }
        return view.screen()
      }
      // The pane's view takes frames and answers the terminal's queries, as the App's does; the monitor's timer ticks.
      pump = Task { @MainActor in
        while !Task.isCancelled {
          _ = box.read?()
          try? await Task.sleep(nanoseconds: 10_000_000)
        }
      }
      ticker = Task.detached {
        while !Task.isCancelled {
          _ = monitor.poll()
          try? await Task.sleep(nanoseconds: 250_000_000)
        }
      }
      func rows() -> [String] { view.screen().rows }
      guard await waitUntil(Date().addingTimeInterval(30), { rows().contains { $0.contains("Ask Codex to do anything") } }) else {
        throw NSError(domain: "race58", code: 3, userInfo: [NSLocalizedDescriptionKey: "no prompt in 30 s"])
      }
      try await Task.sleep(nanoseconds: 1_500_000_000)
      // The owner's own turn, through the tap as the App records it.
      for character in "R1-PROMPT spawn" {
        monitor.recordUserInput(isSubmitKey: false, isTextEdit: true, codexLook: CodexOverlayLook(on: view.screen()))
        try live.write(Data(String(character).utf8), within: 1)
        try await Task.sleep(nanoseconds: 5_000_000)
      }
      try await Task.sleep(nanoseconds: 50_000_000)
      monitor.recordUserInput(isSubmitKey: true, codexLook: CodexOverlayLook(on: view.screen()))
      try live.write(Self.enter, within: 1)
      var rollout: String?
      _ = await waitUntil(Date().addingTimeInterval(15)) {
        rollout = rollouts(under: home).first
        return rollout != nil
      }
      guard let rollout else { throw NSError(domain: "race58", code: 4, userInfo: [NSLocalizedDescriptionKey: "no rollout in 15 s"]) }
      monitor.followCLIFile(rollout, recordsFrom: launched.addingTimeInterval(-1))
      guard await waitUntil(Date().addingTimeInterval(15), every: 0.01, { rows().contains { $0.contains("Started `/root/race_sub`") } }) else {
        throw NSError(domain: "race58", code: 5, userInfo: [NSLocalizedDescriptionKey: "no sub-agent start in 15 s"])
      }
      let started = Date()
      let expected = started.addingTimeInterval(cal)
      if entry.mode != "none" {
        let at = expected.addingTimeInterval(entry.offset)
        _ = await waitUntil(at, every: 0.001, { false })
        result.writeStartedAt = Date().timeIntervalSince(expected)
        let write = try message(kind: entry.mode == "deliverNow" ? .deliverNow : .message)
        let runner = PaneInjectionRunner { seconds in try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000)) }
        let outcome = await runner.run(write, into: pane, writeAhead: FirstShowWriteAhead())
        result.outcome = "\(outcome)"
        let sent = writer.writes
        result.bytesWritten = sent.reduce(0) { $0 + $1.bytes.count }
        if let cr = sent.first(where: { $0.bytes == Self.enter }) {
          result.wroteCR = true
          result.crAt = cr.at.timeIntervalSince(expected)
        }
        result.pasteAt = sent.first.map { $0.at.timeIntervalSince(expected) }
      }
      // The overlay comes; then what became of it.
      _ = await waitUntil(expected.addingTimeInterval(8)) { live.overlayByteAt != nil }
      result.overlayByteAt = live.overlayByteAt.map { $0.timeIntervalSince(started) - (entry.mode == "none" ? 0 : cal) }
      if entry.mode == "none" { result.overlayByteAt = live.overlayByteAt.map { $0.timeIntervalSince(started) } }
      try await Task.sleep(nanoseconds: 1_500_000_000)
      let shown = rows()
      let text = shown.joined(separator: "\n")
      result.approved = text.contains("You approved") || text.contains("Ran pwd") || text.contains("Called cx3probe")
      result.overlayUpAtEnd = shown.contains { $0.contains("Press enter to confirm or esc") || $0.contains("enter to submit |") }
      result.boxText = shown.last { $0.hasPrefix("› ") } ?? ""
      try live.write(Data([0x1B]), within: 1)
      try await Task.sleep(nanoseconds: 300_000_000)
      try finishRun()
    } catch {
      result.void = result.void ?? "\(error)"
      try? finishRun()
    }
    return result
  }
}
