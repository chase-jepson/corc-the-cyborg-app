import CommandOSShell
import Foundation

/// Why a run's watch stopped its audit CLI, whatever the provider (provider parity PP8): a stream
/// watcher's own violation (`ClaudeStreamViolation`, `CodexStreamViolation`) or the process watch's
/// (`AuditProcessViolation`). The run pipeline needs only these two answers.
public protocol AuditViolation: Sendable {
  /// What the run record and the row say, in plain words.
  var message: String { get }
  /// A fence breach pauses the playbook (D9); any other violation is a failed run.
  var isFenceBreach: Bool { get }
  /// The model the CLI showed it does not know, when that is why the watch stopped it (R18): the run
  /// ends "Model not found", never a breach. nil for every other violation.
  var refusedModel: String? { get }
  /// Same type and same value: `AgentRunResult`'s equality.
  func isSame(as other: any AuditViolation) -> Bool
}

extension AuditViolation {
  public var refusedModel: String? { nil }
}

extension AuditViolation where Self: Equatable {
  public func isSame(as other: any AuditViolation) -> Bool { (other as? Self) == self }
}

/// What the agent reported when its CLI ended. Claude: its final `result` event (PB0 V1). Codex: its
/// `--output-last-message` file, else its last `agent_message`.
public struct AuditRunResult: Equatable, Sendable {
  /// `success`, `error_max_turns`, `error_during_execution`, `turn_failed`, …
  public let subtype: String
  public let isError: Bool
  /// The agent's report; nil when the run ended without one (e.g. `error_max_turns`).
  public let report: String?
  /// Tool calls the CLI refused (`permission_denials`), by tool name — kept in `run.json`.
  public let deniedTools: [String]
  public let turns: Int?

  public init(subtype: String, isError: Bool, report: String?, deniedTools: [String], turns: Int?) {
    self.subtype = subtype
    self.isError = isError
    self.report = report
    self.deniedTools = deniedTools
    self.turns = turns
  }
}

/// One provider's watch over its audit CLI's stdout, as `AuditAgentRun` drives it. A watcher answers
/// `.kill` on the very line that breaks its rules, keeps the first violation, and says what the agent
/// reported once the CLI has ended.
public protocol AuditStreamWatching: AnyObject, Sendable {
  /// Hooks for `BoundedProcess`: every stdout line goes to `log` (the agent log), then to the watcher.
  func hooks(
    didStart: @escaping @Sendable (ProcessStartIdentity) -> Void, log: (@Sendable (Data) -> Void)?
  ) -> BoundedProcessHooks
  /// The first violation; nil while nothing broke the watcher's rules.
  var auditViolation: (any AuditViolation)? { get }
  /// What the agent reported. Read once, after the CLI has ended and been reaped.
  func finalResult() -> AuditRunResult?
}
