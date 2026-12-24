import CommandOSShell
import Darwin
import Foundation
import XCTest

@_spi(CorcAnswer) @testable import PlaybookRunner

/// Step 6 K1 item 5 (the kills) at the seam: Corc's command run against a fake `codex` — a `/bin/sh`
/// script that prints P0's 0.164.0 stream shapes. The audit's rules still kill (banned item,
/// collaboration tool, ignored setting); Corc's stricter rule kills any shell item; all stdout is
/// capped. Every run has a short time limit, and every kill is checked to land long before it.
final class CorcCodexFenceRunTests: XCTestCase {
  private var scratch: URL!
  private var work: URL!
  private var reportFile: URL!
  private var codexHome: URL!
  private var ranCLIs: [ProcessStartIdentity?] = []

  override func setUpWithError() throws {
    scratch = URL(fileURLWithPath: "/private/tmp/corc-fence-run-\(UUID().uuidString.prefix(8).lowercased())", isDirectory: true)
    work = scratch.appendingPathComponent("data/corc/work", isDirectory: true)
    reportFile = scratch.appendingPathComponent("data/corc/reply/agent-report.txt")
    codexHome = scratch.appendingPathComponent("codex-home", isDirectory: true)
    for folder in [work!, reportFile.deletingLastPathComponent(), codexHome!, scratch.appendingPathComponent("bin")] {
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }
  }

  override func tearDownWithError() throws {
    ranCLIs.forEach { XCTAssertTrue(PB2bScratch.endGroup(of: $0), "a fake CLI's group outlived its SIGKILLs") }
    try? FileManager.default.removeItem(at: scratch)
  }

  private func url(_ name: String) -> URL { scratch.appendingPathComponent(name) }
  private func exists(_ name: String) -> Bool { FileManager.default.fileExists(atPath: url(name).path) }

  /// The fake `codex`: reads the prompt to EOF, prints `first`, runs `mischief`, waits 1 s, touches
  /// `turn-marker`, prints `rest`, writes `report` to its `--output-last-message` file.
  private func fakeCodex(first: [String], mischief: String = "", rest: [String] = [], report: String? = nil) throws -> URL {
    try Data((first.map { $0 + "\n" }.joined()).utf8).write(to: url("first.jsonl"))
    try Data((rest.map { $0 + "\n" }.joined()).utf8).write(to: url("rest.jsonl"))
    let dir = scratch.path
    let script = """
      #!/bin/sh
      cat > '\(dir)/prompt.txt'
      out=""; prev=""; for a in "$@"; do [ "$prev" = "--output-last-message" ] && out="$a"; prev="$a"; done
      cat '\(dir)/first.jsonl'
      \(mischief)
      sleep 1
      touch '\(dir)/turn-marker'
      cat '\(dir)/rest.jsonl'
      \(report.map { "printf '%s' '\($0)' > \"$out\"" } ?? "")
      exit 0
      """
    let agent = url("bin/codex")
    try Data(script.utf8).write(to: agent)
    chmod(agent.path, 0o700)
    return agent
  }

  private func parts(_ agent: URL, timeLimit: TimeInterval = 10, outputLimit: Int = 1 << 20) throws -> CorcCodexParts {
    try CorcCodexFence.parts(
      CorcCodexRequest(
        executablePath: agent.path, codexHome: codexHome.path, reportedVersion: "codex-cli 0.164.0",
        catalog: try CorcP0Evidence.catalog(), workFolder: work, reportFile: reportFile,
        prompt: Data("Corc question".utf8), timeLimit: timeLimit, killGrace: 1, outputLimit: outputLimit,
        baseEnvironment: ["HOME": scratch.path, "PATH": "/usr/bin:/bin"]))
  }

  private func run(_ parts: CorcCodexParts) async -> (CorcCodexOutcome, TimeInterval) {
    let start = Date()
    let outcome = await CorcCodexFence.run(
      parts, control: BoundedProcessControl(), process: BoundedProcess(), inspector: .live)
    ranCLIs.append(outcome.identity)
    return (outcome, Date().timeIntervalSince(start))
  }

  private static let opening = [#"{"type":"thread.started","thread_id":"<thread-id>"}"#, #"{"type":"turn.started"}"#]
  private static let completed =
    #"{"type":"turn.completed","usage":{"input_tokens":20,"cached_input_tokens":0,"output_tokens":4,"reasoning_output_tokens":0}}"#

  private static func message(_ text: String, id: Int = 0) -> String {
    #"{"type":"item.completed","item":{"id":"item_\#(id)","type":"agent_message","text":"\#(text)"}}"#
  }

  // MARK: - A clean call

  /// P0 X19's stream passes; the reply is the report file, the prompt reached stdin.
  func testACleanCallReportsFromItsFile() async throws {
    let agent = try fakeCodex(
      first: Self.opening, rest: [Self.message("from the stream"), Self.completed], report: "FILE ANSWER")
    let (outcome, _) = await run(try parts(agent))

    XCTAssertNil(outcome.violation, "\(String(describing: outcome.violation?.message))")
    XCTAssertEqual(outcome.termination, .exited(0))
    XCTAssertEqual(outcome.reply?.report, "FILE ANSWER")
    XCTAssertEqual(outcome.reply?.isError, false)
    XCTAssertEqual(try String(contentsOf: url("prompt.txt"), encoding: .utf8), "Corc question")
  }

  /// P0 X9: an async user-input request prints an extra `agent_message`; the reply is the LAST one.
  func testTheReplyIsTheLastAgentMessage() async throws {
    let agent = try fakeCodex(
      first: Self.opening, rest: [Self.message("Which pane do you mean?"), Self.message("ok", id: 1), Self.completed])
    let (outcome, _) = await run(try parts(agent))

    XCTAssertNil(outcome.violation)
    XCTAssertEqual(outcome.reply?.report, "ok")
  }

  // MARK: - Kills

  /// ⟲ Corc's stricter rule: a shell item kills on its line — before the fake's turn (1 s later)
  /// and long before the limit (P0 X6's `item.started` shape).
  func testAShellItemKillsBeforeTheTurn() async throws {
    let shell =
      #"{"type":"item.started","item":{"id":"item_0","type":"command_execution","command":"/bin/zsh -lc ls","aggregated_output":"","exit_code":null,"status":"in_progress"}}"#
    let agent = try fakeCodex(first: Self.opening + [shell], mischief: "sleep 30")
    let (outcome, elapsed) = await run(try parts(agent))

    XCTAssertEqual(outcome.violation as? CorcCodexViolation, .shellItem)
    XCTAssertTrue(outcome.violation?.isFenceBreach == true)
    XCTAssertEqual(outcome.stop, .hookKilled)
    XCTAssertEqual(outcome.termination, .signaled(SIGKILL))
    XCTAssertFalse(exists("turn-marker"))
    XCTAssertLessThan(elapsed, 5)
    XCTAssertNil(outcome.reply)
  }

  /// ⟲ The audit's rules still apply: a turned-off tool's item, a collaboration tool, an ignored setting.
  func testTheAuditsStreamRulesStillKill() async throws {
    let cases: [(String, CodexStreamViolation)] = [
      (#"{"type":"item.started","item":{"id":"item_0","type":"mcp_tool_call"}}"#, .bannedItem("mcp_tool_call")),
      (#"{"type":"item.started","item":{"id":"item_0","type":"collab_tool_call","tool":"spawn_agent"}}"#,
       .collaborationTool("spawn_agent")),
      (#"{"type":"item.completed","item":{"id":"item_0","type":"error","message":"Codex is ignoring 1 unrecognized configuration setting."}}"#,
       .unrecognizedSetting),
    ]
    for (line, violation) in cases {
      try? FileManager.default.removeItem(at: url("turn-marker"))
      let agent = try fakeCodex(first: Self.opening + [line], mischief: "sleep 30")
      let (outcome, elapsed) = await run(try parts(agent))
      XCTAssertEqual(outcome.violation as? CodexStreamViolation, violation, line)
      XCTAssertEqual(outcome.stop, .hookKilled, line)
      XCTAssertFalse(exists("turn-marker"), line)
      XCTAssertLessThan(elapsed, 5, line)
    }
  }

  /// ⟲ All stdout is capped: past the budget the call is killed.
  func testHugeOutputIsCapped() async throws {
    let agent = try fakeCodex(
      first: Self.opening, mischief: #"i=0; while [ $i -lt 4000 ]; do echo '{"type":"turn.started"}'; i=$((i+1)); done; sleep 30"#)
    let (outcome, elapsed) = await run(try parts(agent, outputLimit: 16 * 1_024))

    XCTAssertEqual(outcome.violation as? CorcCodexViolation, .outputTooLong)
    XCTAssertEqual(outcome.stop, .hookKilled)
    XCTAssertLessThan(elapsed, 5)
  }

  /// A hang ends at the time limit: SIGTERM, then SIGKILL after the grace.
  func testAHangEndsAtTheLimit() async throws {
    let agent = try fakeCodex(first: Self.opening, mischief: "trap '' TERM; sleep 30")
    let (outcome, elapsed) = await run(try parts(agent, timeLimit: 2))

    XCTAssertEqual(outcome.stop, .deadline)
    XCTAssertEqual(outcome.termination, .signaled(SIGKILL))
    XCTAssertGreaterThanOrEqual(elapsed, 2)
    XCTAssertLessThan(elapsed, 8)
    XCTAssertNil(outcome.reply)
  }

  /// The shell-item rule reads only an item event's item type.
  func testTheShellItemRuleReadsTheItemType() {
    let shell = Data(#"{"type":"item.completed","item":{"type":"command_execution"}}"#.utf8)
    let message = Data(#"{"type":"item.completed","item":{"type":"agent_message","text":"command_execution"}}"#.utf8)
    let error = Data(#"{"type":"error","message":"command_execution"}"#.utf8)
    XCTAssertTrue(CorcCodexStreamWatch.isShellItem(shell))
    XCTAssertFalse(CorcCodexStreamWatch.isShellItem(message))
    XCTAssertFalse(CorcCodexStreamWatch.isShellItem(error))
  }
}
