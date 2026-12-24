import CommandOSShell
import Foundation
import PlaybookCore
import XCTest

@testable import PlaybookRunner

/// Chase's ruling R18 (2026-10-02): a model the CLI does not know ends the run "Model not found" and
/// is no fence breach. Strict: only the exact shapes count — never a failure in general, and never a
/// real breach.
final class ModelRefusalTests: XCTestCase {
  private func line(_ object: [String: Any]) throws -> Data { try PB0Evidence.line(object) }

  private func pinnedInit(model: Any?) throws -> [String: Any] {
    var event = try PB0Evidence.pinnedInit()
    event["model"] = model
    return event
  }

  private func watcher(asking model: String) throws -> ClaudeStreamWatcher {
    ClaudeStreamWatcher(expectation: try PB0Evidence.pinnedExpectation(model: model))
  }

  // MARK: Claude's init: a name it does not know comes back as asked

  /// ⟲ The first init echoes the name as asked (any case), and nothing else is wrong: killed on that
  /// line, before any turn, as an unknown model — no breach.
  func testAnEchoedModelAtTheFirstInitIsAnUnknownModel() throws {
    for echoed in ["opsu", "OPSU"] {
      let watcher = try watcher(asking: "opsu")
      XCTAssertEqual(watcher.receive(try line(try pinnedInit(model: echoed))), .kill)
      XCTAssertEqual(watcher.violation, .unknownModel(echoed))
      XCTAssertEqual(watcher.violation?.isFenceBreach, false)
      XCTAssertEqual(watcher.violation?.refusedModel, echoed)
      XCTAssertEqual(watcher.receive(try line(["type": "assistant"])), .kill, "nothing after it runs")
    }
  }

  /// ⟲ Strict: another model than the one asked for is a substitution, and the echo next to any other
  /// mismatch is a failed attestation. Both stay breaches with no refused model.
  func testAnyOtherModelMismatchStaysABreach() throws {
    let substituted = try watcher(asking: "opsu")
    XCTAssertEqual(substituted.receive(try line(try pinnedInit(model: "claude-sonnet-5-5"))), .kill)
    XCTAssertEqual(substituted.violation, .initMismatch([.model(requested: "opsu", reported: "claude-sonnet-5-5")]))

    let echoAndMore = try watcher(asking: "opsu")
    var event = try pinnedInit(model: "opsu")
    event["permissionMode"] = "bypassPermissions"
    XCTAssertEqual(echoAndMore.receive(try line(event)), .kill)
    XCTAssertEqual(
      echoAndMore.violation, .initMismatch([.permissionMode("bypassPermissions"), .model(requested: "opsu", reported: "opsu")]))

    for violation in [substituted.violation, echoAndMore.violation] {
      XCTAssertEqual(violation?.isFenceBreach, true)
      XCTAssertNil(violation?.refusedModel)
    }
  }

  /// ⟲ Review LOW-1: an echo next to a mismatch the init check lists AFTER the model — the working
  /// folder, the CLI version — is a breach too, never "Model not found".
  func testAnEchoNextToALaterMismatchStaysABreach() throws {
    let changes: [(String, Any)] = [("cwd", "/private/tmp/elsewhere"), ("claude_code_version", "2.2.0")]
    for (key, value) in changes {
      let watcher = try watcher(asking: "opsu")
      var event = try pinnedInit(model: "opsu")
      event[key] = value
      XCTAssertEqual(watcher.receive(try line(event)), .kill, key)
      guard case .initMismatch(let mismatches)? = watcher.violation else { return XCTFail("\(key): \(String(describing: watcher.violation))") }
      XCTAssertEqual(mismatches.first, .model(requested: "opsu", reported: "opsu"), key)
      XCTAssertEqual(mismatches.count, 2, key)
      XCTAssertEqual(watcher.violation?.isFenceBreach, true, key)
      XCTAssertNil(watcher.violation?.refusedModel, key)
      let verdict = AgentVerdict.end(of: agent(.signaled(9), stop: .hookKilled, violation: watcher.violation), stopReason: nil)
      guard case .ended(let outcome) = verdict else { return XCTFail(key) }
      XCTAssertTrue(outcome.isFenceBreach, key)
      if case .modelNotFound = outcome.result { XCTFail("\(key): a breach became Model not found") }
    }
  }

  // MARK: Claude's model switch after the init (Claude Code 2.1.287)

  /// A `model_fallback` event as 2.1.287's stream-json emits it (its schema: type, subtype, trigger,
  /// original_model, fallback_model, content, uuid, session_id).
  private func fallback(_ trigger: String, subtype: String = "model_fallback") -> [String: Any] {
    [
      "type": "system", "subtype": subtype, "trigger": trigger, "original_model": "claude-haiku-4-5-20251001",
      "fallback_model": "claude-sonnet-5-5", "content": "Switched to claude-sonnet-5-5 because of \(trigger).",
      "uuid": "u", "session_id": "s",
    ]
  }

  /// ⟲ Review SAFETY: after the init, a fallback to another model stops the audit on that line — a
  /// failed run with a plain reason, no breach.
  func testAFallbackAfterTheInitStopsTheAudit() throws {
    for trigger in ["overloaded", "server_error", "permission_denied", "last_resort", "model_blocked"] {
      let watcher = try watcher(asking: "haiku")
      XCTAssertEqual(watcher.receive(try line(try PB0Evidence.pinnedInit())), .proceed)
      XCTAssertEqual(watcher.receive(try line(fallback(trigger))), .kill, trigger)
      XCTAssertEqual(watcher.violation, .modelSwitch("claude-sonnet-5-5"), trigger)
      XCTAssertEqual(watcher.violation?.isFenceBreach, false)
      XCTAssertNil(watcher.violation?.refusedModel)
      XCTAssertEqual(
        AgentVerdict.end(of: agent(.signaled(9), stop: .hookKilled, violation: watcher.violation), stopReason: nil),
        .ended(
          PlaybookRunOutcome(
            .failed(reason: "Claude switched to a fallback model (claude-sonnet-5-5), so Corc stopped the audit."))))
    }
  }

  /// ⟲ The other two events that move a turn off the attested model stop it the same way.
  func testARefusalOrConsentFallbackStopsTheAudit() throws {
    for subtype in ["model_refusal_fallback", "model_consent_fallback"] {
      let watcher = try watcher(asking: "haiku")
      _ = watcher.receive(try line(try PB0Evidence.pinnedInit()))
      XCTAssertEqual(watcher.receive(try line(fallback("refusal", subtype: subtype))), .kill, subtype)
      XCTAssertEqual(watcher.violation, .modelSwitch("claude-sonnet-5-5"), subtype)
    }
    let unnamed = try watcher(asking: "haiku")
    _ = unnamed.receive(try line(try PB0Evidence.pinnedInit()))
    var event = fallback("overloaded")
    event["fallback_model"] = nil
    XCTAssertEqual(unnamed.receive(try line(event)), .kill)
    XCTAssertEqual(unnamed.violation?.message, "Claude switched to a fallback model, so Corc stopped the audit")
  }

  /// ⟲ Claude's own trigger `model_not_found` (the model is retired or unknown) is R18's "Model not
  /// found" for the name the run asked for.
  func testAFallbackForAModelNotFoundIsAModelNotFound() throws {
    let watcher = try watcher(asking: "haiku")
    _ = watcher.receive(try line(try PB0Evidence.pinnedInit()))
    XCTAssertEqual(watcher.receive(try line(fallback("model_not_found"))), .kill)
    XCTAssertEqual(watcher.violation, .unknownModel("haiku"))
    XCTAssertEqual(
      AgentVerdict.end(of: agent(.signaled(9), stop: .hookKilled, violation: watcher.violation), stopReason: nil),
      .ended(PlaybookRunOutcome(.modelNotFound(model: "haiku"))))
  }

  /// ⟲ Strict: an init with no `model` field is a changed contract, even for a playbook whose model is
  /// literally named "missing" (the mismatch's placeholder).
  func testAMissingModelFieldIsNeverAnEcho() throws {
    let watcher = try watcher(asking: ClaudeInitMismatch.missing)
    XCTAssertEqual(watcher.receive(try line(try pinnedInit(model: nil))), .kill)
    XCTAssertEqual(watcher.violation?.isFenceBreach, true)
    XCTAssertNil(watcher.violation?.refusedModel)
  }

  /// ⟲ Strict: only the first init. A later init that echoes an unknown name after turns ran is a
  /// mismatch like any other.
  func testALaterInitThatEchoesIsABreach() throws {
    let watcher = try watcher(asking: "haiku")
    XCTAssertEqual(watcher.receive(try line(try PB0Evidence.pinnedInit())), .proceed)
    XCTAssertEqual(watcher.receive(try line(try pinnedInit(model: "haiku"))), .kill, "an echo after the first init")
    XCTAssertEqual(watcher.violation?.isFenceBreach, true)
    XCTAssertNil(watcher.violation?.refusedModel)
  }

  // MARK: Claude's first turn: the CLI's own model_not_found

  private func claudeWatch(asking model: String = "claude-opsu-9") throws -> AuditModelRefusalWatch {
    AuditModelRefusalWatch(.claudeInit(try PB0Evidence.pinnedExpectation(model: model)))
  }

  private let notFoundText = "There's an issue with the selected model (claude-opsu-9). It may not exist or you may not have access to it."

  /// ⟲ An assistant event whose CLI `error` field is `model_not_found` (Claude Code 2.1.287's API-404
  /// message) refuses the model the run asked for.
  func testClaudesModelNotFoundErrorRefusesTheAskedModel() throws {
    let watch = try claudeWatch()
    watch.observe(try line(try PB0Evidence.pinnedInit()))
    XCTAssertNil(watch.refusedModel)
    watch.observe(
      try line([
        "type": "assistant", "error": "model_not_found", "parent_tool_use_id": NSNull(),
        "message": ["role": "assistant", "content": [["type": "text", "text": notFoundText]]],
      ]))
    XCTAssertEqual(watch.refusedModel, "claude-opsu-9")
  }

  /// ⟲ Strict: another error, the words in a message's text, a result's text, or the field on another
  /// event never count.
  func testNoOtherClaudeLineRefusesTheModel() throws {
    let watch = try claudeWatch()
    let lines: [[String: Any]] = [
      ["type": "assistant", "error": "rate_limit", "message": ["content": [["type": "text", "text": notFoundText]]]],
      ["type": "assistant", "message": ["content": [["type": "text", "text": "error: model_not_found"]]]],
      ["type": "assistant", "message": ["content": [["type": "text", "text": "x"]], "error": "model_not_found"]],
      ["type": "result", "subtype": "success", "is_error": true, "result": "model_not_found: \(notFoundText)"],
      ["type": "user", "error": "model_not_found"],
      ["type": "system", "subtype": "api_error", "error": "model_not_found"],
    ]
    for object in lines {
      watch.observe(try line(object))
    }
    watch.observe(Data("not json model_not_found".utf8))
    XCTAssertNil(watch.refusedModel)
  }

  // MARK: Codex: the API's 400 for a refused slug (PP9 C7, live, codex-cli 0.157.1)

  /// The `message` Codex 0.157.1 printed for `-m luna` on a ChatGPT account.
  static func codexRefusal(_ model: String = "luna", status: Int = 400, type: String = "invalid_request_error") -> String {
    #"{"type":"error","status":\#(status),"error":{"type":"\#(type)","message":"The '\#(model)' model is not supported when using Codex with a ChatGPT account."}}"#
  }

  private func codexWatch() -> AuditModelRefusalWatch {
    AuditModelRefusalWatch(.codexEvents(CodexEventExpectation(reportFile: URL(fileURLWithPath: "/private/tmp/r.txt"))))
  }

  /// ⟲ The `error` event and the `turn.failed` error each name the refused slug.
  func testCodexsRefusalNamesTheSlug() throws {
    let fromError = codexWatch()
    fromError.observe(try line(["type": "error", "message": Self.codexRefusal()]))
    XCTAssertEqual(fromError.refusedModel, "luna")

    let fromTurn = codexWatch()
    fromTurn.observe(try line(["type": "turn.failed", "error": ["message": Self.codexRefusal("gpt-5.6-terra")]]))
    XCTAssertEqual(fromTurn.refusedModel, "gpt-5.6-terra")
  }

  /// ⟲ Strict: the model-metadata warning (a new slug gets it too, and runs), another status, another
  /// error type, another message, a name that is no plain model name, and the words inside an agent's
  /// message or a command's output never count.
  func testNoOtherCodexLineRefusesTheModel() throws {
    let watch = codexWatch()
    let refusal = Self.codexRefusal()
    let lines: [[String: Any]] = [
      [
        "type": "item.completed",
        "item": [
          "id": "item_0", "type": "error",
          "message": "Model metadata for `luna` not found. Defaulting to fallback metadata; this can degrade performance and cause issues.",
        ],
      ],
      ["type": "error", "message": Self.codexRefusal(status: 404)],
      ["type": "error", "message": Self.codexRefusal(type: "server_error")],
      ["type": "error", "message": Self.codexRefusal("luna; rm -rf x")],
      ["type": "error", "message": Self.codexRefusal("")],
      ["type": "error", "message": "The 'luna' model is not supported when using Codex with a ChatGPT account."],
      ["type": "error", "message": #"{"type":"error","status":400,"error":{"type":"invalid_request_error","message":"Too many 'luna' requests; model is not supported when using Codex in this region."}}"#],
      ["type": "item.completed", "item": ["id": "item_1", "type": "agent_message", "text": refusal]],
      ["type": "item.completed", "item": ["id": "item_2", "type": "command_execution", "aggregated_output": refusal]],
      ["type": "turn.failed", "error": ["message": "stream disconnected: model is not supported when using Codex"]],
    ]
    for object in lines {
      watch.observe(try line(object))
    }
    XCTAssertNil(watch.refusedModel)
  }

  /// The first refusal is the one kept.
  func testTheFirstRefusalIsKept() throws {
    let watch = codexWatch()
    watch.observe(try line(["type": "error", "message": Self.codexRefusal("luna")]))
    watch.observe(try line(["type": "error", "message": Self.codexRefusal("sol")]))
    XCTAssertEqual(watch.refusedModel, "luna")
  }

  // MARK: The verdict

  private let report = AuditRunResult(subtype: "success", isError: false, report: "R", deniedTools: [], turns: 1)
  private let failedTurn = AuditRunResult(subtype: "turn_failed", isError: true, report: nil, deniedTools: [], turns: nil)

  private func agent(
    _ termination: BoundedProcessTermination? = .exited(1), stop: BoundedProcessStop? = nil,
    violation: (any AuditViolation)? = nil, result: AuditRunResult? = nil, refusedModel: String? = nil
  ) -> AgentRunResult {
    AgentRunResult(
      identity: ProcessStartIdentity(pid: 7, processGroupID: 7, startMicroseconds: 1), termination: termination,
      stop: stop, violation: violation, result: result, log: Data(), refusedModel: refusedModel)
  }

  private let modelNotFound = AgentEnd.ended(PlaybookRunOutcome(.modelNotFound(model: "opsu")))

  /// ⟲ Claude's init echo: the watcher's stop is a model not found, not a breach.
  func testTheUnknownModelStopIsAModelNotFound() {
    let killed = agent(.signaled(9), stop: .hookKilled, violation: ClaudeStreamViolation.unknownModel("opsu"))
    XCTAssertEqual(AgentVerdict.end(of: killed, stopReason: nil), modelNotFound)
  }

  /// ⟲ The CLI's refusal, then its own exit with no report: a model not found, whatever the status.
  func testARefusalThenItsOwnExitIsAModelNotFound() {
    XCTAssertEqual(AgentVerdict.end(of: agent(result: failedTurn, refusedModel: "opsu"), stopReason: nil), modelNotFound)
    let noReport = AuditRunResult(subtype: "success", isError: true, report: nil, deniedTools: [], turns: 1)
    XCTAssertEqual(AgentVerdict.end(of: agent(.exited(0), result: noReport, refusedModel: "opsu"), stopReason: nil), modelNotFound)
    XCTAssertEqual(AgentVerdict.end(of: agent(.exited(0), refusedModel: "opsu"), stopReason: nil), modelNotFound)
  }

  /// ⟲ Strict: without the refusal the same exit is a plain failure, as before R18.
  func testAFailureWithoutARefusalIsAPlainFailure() {
    XCTAssertEqual(
      AgentVerdict.end(of: agent(result: failedTurn), stopReason: nil),
      .ended(PlaybookRunOutcome(.failed(reason: "The audit CLI exited with status 1 (turn_failed)."))))
  }

  /// ⟲ Strict: a report still wins, and a stop, a deadline or a signal keeps its own outcome.
  func testOtherEndsWinOverARefusal() {
    XCTAssertEqual(AgentVerdict.end(of: agent(.exited(0), result: report, refusedModel: "opsu"), stopReason: nil), .report(report))
    XCTAssertEqual(
      AgentVerdict.end(of: agent(.exited(0), stop: .deadline, refusedModel: "opsu"), stopReason: nil),
      .ended(PlaybookRunOutcome(.timedOut)))
    XCTAssertEqual(
      AgentVerdict.end(of: agent(.signaled(15), stop: .stopRequested, refusedModel: "opsu"), stopReason: .byOwner),
      .ended(PlaybookRunOutcome(.stopped)))
    XCTAssertEqual(
      AgentVerdict.end(of: agent(.signaled(9), refusedModel: "opsu"), stopReason: nil),
      .ended(PlaybookRunOutcome(.failed(reason: "The audit CLI was ended by signal 9."))))
  }

  /// ⟲ A real breach is never a model not found, even when the CLI also refused the model.
  func testABreachWinsOverARefusal() {
    let breach = agent(
      .signaled(9), stop: .hookKilled, violation: ClaudeStreamViolation.unattestedToolUse("Bash"), refusedModel: "opsu")
    guard case .ended(let outcome) = AgentVerdict.end(of: breach, stopReason: nil) else { return XCTFail() }
    XCTAssertTrue(outcome.isFenceBreach)
    XCTAssertEqual(outcome.result, .failed(reason: "The agent called Bash, a tool it was not given."))
  }
}
