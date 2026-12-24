import CommandOSShell
import Foundation
import PlaybookCore
import SessionAllocation
import XCTest

@testable import PlaybookRunner

/// R18 end to end: `AuditAgentRun` (what a run uses) against fake CLIs — `/bin/sh` scripts that print
/// what a real CLI prints for a model it does not know — then the verdict the run reads from it. Every
/// run has a 10 s limit; each ends long before it.
final class ModelRefusalAgentRunTests: XCTestCase {
  private var scratch: URL!
  /// Each fake CLI run: tearDown ends what is left of its group (`PB2bScratch.endGroup`).
  private var ranCLIs: [ProcessStartIdentity?] = []

  override func setUpWithError() throws {
    let made = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
      .appendingPathComponent("commandos-model-refusal-\(UUID().uuidString.prefix(8))", isDirectory: true)
    try FileManager.default.createDirectory(at: made, withIntermediateDirectories: true)
    scratch = URL(fileURLWithPath: try XCTUnwrap(AuditCommandBuilder.realPath(made.path)), isDirectory: true)
  }

  override func tearDownWithError() throws {
    ranCLIs.forEach { XCTAssertTrue(PB2bScratch.endGroup(of: $0), "a fake CLI's group outlived its SIGKILLs") }
    try? FileManager.default.removeItem(at: scratch)
  }

  /// PP9 C7's stream (codex-cli 0.157.1, `-m luna`, a ChatGPT account), thread id left out: the
  /// metadata warning, then the API's 400 as an `error` event and as the failed turn. It exits 1.
  static let codexC7Lines = [
    #"{"type":"thread.started","thread_id":"t"}"#,
    #"{"type":"item.completed","item":{"id":"item_0","type":"error","message":"Model metadata for `luna` not found. Defaulting to fallback metadata; this can degrade performance and cause issues."}}"#,
    #"{"type":"turn.started"}"#,
    #"{"type":"error","message":"{\"type\":\"error\",\"status\":400,\"error\":{\"type\":\"invalid_request_error\",\"message\":\"The 'luna' model is not supported when using Codex with a ChatGPT account.\"}}"}"#,
    #"{"type":"turn.failed","error":{"message":"{\"type\":\"error\",\"status\":400,\"error\":{\"type\":\"invalid_request_error\",\"message\":\"The 'luna' model is not supported when using Codex with a ChatGPT account.\"}}"}}"#,
  ].map { Data($0.utf8) }

  /// A fake CLI: reads the prompt to EOF, prints `lines`, runs `then`, exits `status`.
  private func fakeCLI(printing lines: [Data], then: String = "", exit status: Int32) throws -> URL {
    let output = scratch.appendingPathComponent("out-\(UUID().uuidString.prefix(8)).jsonl")
    try lines.reduce(Data()) { $0 + $1 + Data([0x0A]) }.write(to: output)
    let script = "#!/bin/sh\ncat > /dev/null\ncat '\(output.path)'\n\(then)\nexit \(status)\n"
    let cli = scratch.appendingPathComponent("cli-\(UUID().uuidString.prefix(8))")
    try Data(script.utf8).write(to: cli)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: cli.path)
    return cli
  }

  private func run(_ cli: URL, _ provider: Provider, _ attestation: AuditAttestation) async -> (AgentRunResult, TimeInterval) {
    let command = AuditCommand(
      provider: provider, executableURL: cli, arguments: [], environment: ["PATH": "/usr/bin:/bin", "HOME": scratch.path],
      workingDirectory: scratch, prompt: Data("audit this copy".utf8), timeLimit: 10, attestation: attestation)
    let start = Date()
    let result = await AuditAgentRun.run(
      command, process: BoundedProcess(), control: BoundedProcessControl(), logLimit: 1 << 20, didStart: { _ in },
      didRecordDescendants: { _ in })
    ranCLIs.append(result.identity)
    return (result, Date().timeIntervalSince(start))
  }

  private var codex: AuditAttestation {
    .codexEvents(CodexEventExpectation(reportFile: scratch.appendingPathComponent("agent-report.txt")))
  }

  private func line(_ object: [String: Any]) throws -> Data { try PB0Evidence.line(object) }

  // MARK: Codex

  /// ⟲ C7's real stream: no watcher kill, the refused slug, and the run ends "Model not found".
  func testCodexsRefusedSlugEndsAsModelNotFound() async throws {
    let (result, elapsed) = await run(try fakeCLI(printing: Self.codexC7Lines, exit: 1), .codex, codex)

    XCTAssertNil(result.violation, "\(String(describing: result.violation?.message))")
    XCTAssertEqual(result.termination, .exited(1))
    XCTAssertEqual(result.refusedModel, "luna")
    XCTAssertEqual(AgentVerdict.end(of: result, stopReason: nil), .ended(PlaybookRunOutcome(.modelNotFound(model: "luna"))))
    XCTAssertLessThan(elapsed, 5)
  }

  /// ⟲ The same stream with another 400 in place of the refusal: a plain failed run, as before.
  func testAnotherFailedTurnIsAPlainFailure() async throws {
    let other = #"{"type":"turn.failed","error":{"message":"{\"type\":\"error\",\"status\":400,\"error\":{\"type\":\"invalid_request_error\",\"message\":\"Your input is too long.\"}}"}}"#
    let lines = Array(Self.codexC7Lines.prefix(3)) + [Data(other.utf8)]
    let (result, _) = await run(try fakeCLI(printing: lines, exit: 1), .codex, codex)

    XCTAssertNil(result.refusedModel)
    XCTAssertEqual(
      AgentVerdict.end(of: result, stopReason: nil),
      .ended(PlaybookRunOutcome(.failed(reason: "The audit CLI exited with status 1 (turn_failed)."))))
  }

  // MARK: Claude

  /// ⟲ A full id Claude takes at its init (it comes back exactly), then the CLI's `model_not_found`
  /// on the first turn and its own exit: "Model not found" for the name asked.
  func testClaudesModelNotFoundAtTheFirstTurnEndsAsModelNotFound() async throws {
    var initEvent = try PB0Evidence.pinnedInit()
    initEvent["model"] = "claude-opsu-9"
    let text = "There's an issue with the selected model (claude-opsu-9). It may not exist or you may not have access to it."
    let lines = [
      try line(initEvent),
      try line([
        "type": "assistant", "error": "model_not_found", "parent_tool_use_id": NSNull(),
        "message": ["role": "assistant", "content": [["type": "text", "text": text]]],
      ]),
      try line(["type": "result", "subtype": "success", "is_error": true, "result": text, "num_turns": 1]),
    ]
    let attestation = AuditAttestation.claudeInit(try PB0Evidence.pinnedExpectation(model: "claude-opsu-9"))
    let (result, elapsed) = await run(try fakeCLI(printing: lines, exit: 1), .claude, attestation)

    XCTAssertNil(result.violation, "\(String(describing: result.violation?.message))")
    XCTAssertEqual(result.refusedModel, "claude-opsu-9")
    XCTAssertEqual(
      AgentVerdict.end(of: result, stopReason: nil), .ended(PlaybookRunOutcome(.modelNotFound(model: "claude-opsu-9"))))
    XCTAssertLessThan(elapsed, 5)
  }

  /// ⟲ A name Claude does not know at all comes back as asked in its init: the watcher stops the CLI
  /// on that line, long before the fake's 30 s sleep, and the run ends "Model not found" — no breach.
  func testClaudesEchoedInitIsStoppedAsModelNotFound() async throws {
    var initEvent = try PB0Evidence.pinnedInit()
    initEvent["model"] = "opsu"
    let attestation = AuditAttestation.claudeInit(try PB0Evidence.pinnedExpectation(model: "opsu"))
    let (result, elapsed) = await run(
      try fakeCLI(printing: [try line(initEvent)], then: "sleep 30", exit: 0), .claude, attestation)

    XCTAssertEqual(result.violation as? ClaudeStreamViolation, .unknownModel("opsu"))
    XCTAssertEqual(result.stop, .hookKilled)
    XCTAssertLessThan(elapsed, 5)
    guard case .ended(let outcome) = AgentVerdict.end(of: result, stopReason: nil) else { return XCTFail() }
    XCTAssertEqual(outcome, PlaybookRunOutcome(.modelNotFound(model: "opsu")))
    XCTAssertFalse(outcome.isFenceBreach)
  }

  /// ⟲ Review SAFETY end to end: a `model_fallback` after a passing init is stopped on its line, long
  /// before the fake's 30 s sleep, and the run is a failed run, not a breach.
  func testClaudesFallbackAfterTheInitIsStopped() async throws {
    let lines = [
      try line(try PB0Evidence.pinnedInit()),
      try line([
        "type": "system", "subtype": "model_fallback", "trigger": "overloaded", "original_model": "claude-haiku-4-5-20251001",
        "fallback_model": "claude-sonnet-5-5", "content": "Switched to claude-sonnet-5-5.", "uuid": "u", "session_id": "s",
      ]),
    ]
    let attestation = AuditAttestation.claudeInit(try PB0Evidence.pinnedExpectation())
    let (result, elapsed) = await run(try fakeCLI(printing: lines, then: "sleep 30", exit: 0), .claude, attestation)

    XCTAssertEqual(result.violation as? ClaudeStreamViolation, .modelSwitch("claude-sonnet-5-5"))
    XCTAssertEqual(result.stop, .hookKilled)
    XCTAssertLessThan(elapsed, 5)
    guard case .ended(let outcome) = AgentVerdict.end(of: result, stopReason: nil) else { return XCTFail() }
    XCTAssertFalse(outcome.isFenceBreach)
    XCTAssertEqual(
      outcome.result, .failed(reason: "Claude switched to a fallback model (claude-sonnet-5-5), so Corc stopped the audit."))
  }
}
