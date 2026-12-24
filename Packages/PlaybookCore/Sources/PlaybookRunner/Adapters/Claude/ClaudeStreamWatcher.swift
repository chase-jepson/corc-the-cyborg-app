import CommandOSShell
import Foundation

/// Why the watcher stopped a Claude audit.
public enum ClaudeStreamViolation: Equatable, Sendable {
  /// The first event was not `system/init` (its `type/subtype`, or `unreadable`).
  case eventBeforeInit(String)
  /// The init event broke the attestation.
  case initMismatch([ClaudeInitMismatch])
  /// Claude does not know the model asked for (R18), so the run ends "Model not found": the first init
  /// broke the attestation only by its model, and that model came back as it was asked (any case;
  /// QA pass 4: `qa-no-such-model`); or a `model_fallback` event says its trigger was
  /// `model_not_found`. It carries the name the run asked for.
  case unknownModel(String)
  /// After the init, Claude switched the turn to another model than the one attested: a
  /// `model_fallback` (any other trigger), `model_refusal_fallback` or `model_consent_fallback`
  /// event (Claude Code 2.1.287's code), with the fallback model when it named one. Fail closed: the
  /// audit stops, as a failed run.
  case modelSwitch(String?)
  /// A tool call to a tool the init did not attest.
  case unattestedToolUse(String)
  /// After the init, a line that is not a JSON object: garbled, or cut at the line cap. It cannot be
  /// checked, so it is not let through.
  case unreadableEvent

  /// A fence breach pauses the playbook (D9): a failed attestation, an unattested tool, or a turn or
  /// a hook before the init. Any other first event (an error `result`, a new kind of `system`
  /// event) is a failed run: the CLI's contract changed, and it was stopped before any turn. A model
  /// Claude did not know is no breach either (R18).
  public var isFenceBreach: Bool {
    switch self {
    case .initMismatch, .unattestedToolUse: true
    case .unreadableEvent, .unknownModel, .modelSwitch: false
    case .eventBeforeInit(let event):
      event.hasPrefix("assistant") || event.hasPrefix("user") || event.hasPrefix("system/hook_")
    }
  }

  public var message: String {
    switch self {
    case .eventBeforeInit(let event): "the CLI's first event was \(event), not its init"
    case .initMismatch(let mismatches):
      "the CLI started with " + mismatches.map(\.description).joined(separator: "; ")
    case .unattestedToolUse(let tool): "the agent called \(tool), a tool it was not given"
    case .unreadableEvent: "the CLI printed a line Corc could not read (garbled or too long)"
    case .unknownModel(let model): "Claude does not know the model \(model)"
    case .modelSwitch(let model):
      "Claude switched to a fallback model\(model.map { " (\($0))" } ?? ""), so Corc stopped the audit"
    }
  }

  public var refusedModel: String? {
    if case .unknownModel(let model) = self { model } else { nil }
  }
}

/// Watches a Claude audit's stream-json lines as they arrive (plan §3.3 step 8, A2, O3). The first
/// event (after any `allowedBeforeInit` ones) must be an init that passes `ClaudeInitAttestation`;
/// the decision for that very line is `.kill` otherwise, so the CLI dies before its first turn.
/// After that it fails closed: a tool call (any content block whose type ends in `tool_use`, in any
/// event) to a tool the init did not attest is a kill, a line that is not a JSON object is a kill,
/// a switch to another model (`modelSwitchEvents`) is a kill, and a later init is checked again.
/// Blank lines carry nothing and are skipped. The final `result`
/// event is kept (`result`). After a violation every line answers `.kill`.
///
/// `receive` is called on the run's thread; the properties may be read from anywhere.
public final class ClaudeStreamWatcher: @unchecked Sendable {
  private let expectation: ClaudeInitExpectation
  private let socketCleanup: ClaudeSocketCleanup
  private let lock = NSLock()
  private var attestedTools: Set<String>?
  private var storedViolation: ClaudeStreamViolation?
  private var storedResult: ClaudeRunResult?

  public init(expectation: ClaudeInitExpectation, socketCleanup: ClaudeSocketCleanup = ClaudeSocketCleanup()) {
    self.expectation = expectation
    self.socketCleanup = socketCleanup
  }

  public var violation: ClaudeStreamViolation? { lock.withLock { storedViolation } }
  /// The init passed and nothing broke the attestation since.
  public var isAttested: Bool { lock.withLock { attestedTools != nil && storedViolation == nil } }
  public var result: ClaudeRunResult? { lock.withLock { storedResult } }

  /// Hooks for `BoundedProcess`: every stdout line goes to `log` (the agent log), then here; once
  /// the CLI is dead and before it is reaped, its leftover messaging socket is removed.
  public func hooks(
    didStart: @escaping @Sendable (ProcessStartIdentity) -> Void = { _ in },
    log: (@Sendable (Data) -> Void)? = nil
  ) -> BoundedProcessHooks {
    let socketCleanup = socketCleanup
    return BoundedProcessHooks(
      didStart: didStart,
      didReadLine: { [self] line in
        log?(line)
        return receive(line)
      },
      willReap: { socketCleanup.removeSocket(of: $0) })
  }

  public func receive(_ line: Data) -> BoundedProcessDecision {
    lock.withLock {
      guard storedViolation == nil else { return .kill }
      if let violation = inspect(line) {
        storedViolation = violation
        return .kill
      }
      return .proceed
    }
  }

  /// Events that may come before the init. `system/commands_changed` is Claude's "fire-and-forget
  /// push of the full slash-command list after a mid-session change" (its own schema: `commands`,
  /// `uuid`, `session_id`): no turn, no tool. It raced ahead of the init in 1 of 3 live runs on
  /// 2.1.286 (PB2a, 2026-09-30). Nothing else is let through before the init.
  public static let allowedBeforeInit: Set<String> = ["system/commands_changed"]
  /// The events that switch a turn to another model (Claude Code 2.1.287): each stops the audit.
  public static let modelSwitchEvents: Set<String> = [
    "system/model_fallback", "system/model_refusal_fallback", "system/model_consent_fallback",
  ]
  /// A model name the CLI printed is kept to this many characters.
  static let maximumNameLength = 80

  /// Called with the lock held.
  private func inspect(_ line: Data) -> ClaudeStreamViolation? {
    if Self.isBlank(line) { return nil }
    let event = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any]
    let kind = event.map(Self.kind) ?? "unreadable"
    guard let tools = attestedTools else {
      if Self.allowedBeforeInit.contains(kind) { return nil }
      guard let event, kind == "system/init" else { return .eventBeforeInit(kind) }
      return attest(event, isFirst: true)
    }
    guard let event else { return .unreadableEvent }
    if kind == "system/init" { return attest(event, isFirst: false) }
    if Self.modelSwitchEvents.contains(kind) { return modelSwitch(event, kind: kind) }
    if let tool = Self.toolUses(in: event).first(where: { !tools.contains($0) }) {
      return .unattestedToolUse(tool)
    }
    if event["type"] as? String == "result" { storedResult = ClaudeRunResult(claudeResult: event) }
    return nil
  }

  /// Empty, or spaces, tabs and carriage returns only.
  private static func isBlank(_ line: Data) -> Bool {
    line.allSatisfy { $0 == 0x20 || $0 == 0x09 || $0 == 0x0D }
  }

  /// `isFirst`: the init before any turn. Only there can a model come back unknown (R18); a later
  /// init that changes the model is a mismatch like any other.
  private func attest(_ event: [String: Any], isFirst: Bool) -> ClaudeStreamViolation? {
    let mismatches = ClaudeInitAttestation.check(event, against: expectation)
    guard mismatches.isEmpty else {
      if isFirst, let model = Self.unknownModel(mismatches, reported: event["model"]) { return .unknownModel(model) }
      return .initMismatch(mismatches)
    }
    attestedTools = Set(event["tools"] as? [String] ?? [])
    return nil
  }

  /// Claude left the attested model. Its own `trigger` `model_not_found` (the model is retired or
  /// unknown) is R18's "Model not found"; anything else is a failed run.
  private func modelSwitch(_ event: [String: Any], kind: String) -> ClaudeStreamViolation {
    if kind == "system/model_fallback", event["trigger"] as? String == "model_not_found" {
      return .unknownModel(expectation.model)
    }
    return .modelSwitch((event["fallback_model"] as? String).map { String($0.prefix(Self.maximumNameLength)) })
  }

  /// The model Claude echoed when the model is the init's only mismatch and it came back as asked
  /// (any case): the name it did not know. Read from the event itself, so a missing `model` field —
  /// a changed contract — is never taken for one.
  private static func unknownModel(_ mismatches: [ClaudeInitMismatch], reported: Any?) -> String? {
    guard mismatches.count == 1, case .model(let requested, _) = mismatches[0], let echoed = reported as? String,
      echoed.lowercased() == requested.lowercased()
    else { return nil }
    return echoed
  }

  /// `type`, or `type/subtype` when there is a subtype.
  private static func kind(_ event: [String: Any]) -> String {
    let type = event["type"] as? String ?? "untyped"
    guard let subtype = event["subtype"] as? String else { return type }
    return "\(type)/\(subtype)"
  }

  /// The tool names in a message's tool-call blocks: every block whose type ends in `tool_use`
  /// (`tool_use`, `server_tool_use`, `mcp_tool_use`), whatever the event's type or subtype.
  private static func toolUses(in event: [String: Any]) -> [String] {
    let content = (event["message"] as? [String: Any])?["content"] as? [Any] ?? []
    return content.compactMap { block in
      guard let block = block as? [String: Any], (block["type"] as? String)?.hasSuffix("tool_use") == true else {
        return nil
      }
      return block["name"] as? String ?? "unnamed"
    }
  }
}

/// Claude's final `result` event (PB0 V1): the report is its `result` text. The provider-neutral
/// `AuditRunResult` under the name the Claude watcher has always used.
public typealias ClaudeRunResult = AuditRunResult

extension AuditRunResult {
  /// Claude's `result` event.
  init(claudeResult event: [String: Any]) {
    let denials = event["permission_denials"] as? [Any] ?? []
    self.init(
      subtype: event["subtype"] as? String ?? "unknown",
      isError: event["is_error"] as? Bool ?? true,
      report: event["result"] as? String,
      deniedTools: denials.map { ($0 as? [String: Any])?["tool_name"] as? String ?? "unnamed" },
      turns: event["num_turns"] as? Int)
  }
}

extension ClaudeStreamViolation: AuditViolation {}

extension ClaudeStreamWatcher: AuditStreamWatching {
  public var auditViolation: (any AuditViolation)? { violation }

  public func finalResult() -> AuditRunResult? { result }
}
