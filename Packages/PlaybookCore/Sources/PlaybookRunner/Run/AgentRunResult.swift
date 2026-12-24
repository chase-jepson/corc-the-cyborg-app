import CommandOSShell
import Foundation
import PlaybookCore
import SessionAllocation

/// What one run of the audit CLI asks for (plan §3.3 step 8).
public struct AgentLaunch: Equatable, Sendable {
  public let account: Subscription
  public let model: String
  /// What the CLI printed for `--version` at step 3; the command is pinned to it.
  public let cliVersion: String
  /// The copy's launch folder.
  public let launchDirectory: URL
  public let prompt: Data
  public let timeLimit: TimeInterval
  /// The run's tag, already in `run.json` (`RunProcessTree`): the CLI must start with it (PP3).
  public let environmentTag: String
  /// The run's id: a CLI that writes its report to a file writes it in this run's folder (Codex).
  public let runID: String?
  /// The copy's root: Codex checks the links in its skills folders before it starts (PP9 D3).
  public let copyFolder: URL?

  public init(
    account: Subscription, model: String, cliVersion: String, launchDirectory: URL, prompt: Data,
    timeLimit: TimeInterval, environmentTag: String, runID: String? = nil, copyFolder: URL? = nil
  ) {
    self.account = account
    self.model = model
    self.cliVersion = cliVersion
    self.launchDirectory = launchDirectory
    self.prompt = prompt
    self.timeLimit = timeLimit
    self.environmentTag = environmentTag
    self.runID = runID
    self.copyFolder = copyFolder
  }
}

/// How the audit CLI ended, as the bounded process and the run's watches saw it.
public struct AgentRunResult: Equatable, Sendable {
  public let identity: ProcessStartIdentity?
  /// nil when the CLI never started.
  public let termination: BoundedProcessTermination?
  /// Why the runner signalled a CLI that still ran; nil when it ended on its own.
  public let stop: BoundedProcessStop?
  /// What a watch killed it for; nil when nothing broke the attestation.
  public let violation: (any AuditViolation)?
  /// What the agent reported, if anything (Claude: the final `result` event).
  public let result: AuditRunResult?
  /// `agent.log`: the stdout lines, capped, the last line always kept.
  public let log: Data
  /// The model the CLI said does not exist, in its own output (`AuditModelRefusalWatch`, R18); nil
  /// when it said no such thing.
  public let refusedModel: String?

  public init(
    identity: ProcessStartIdentity?, termination: BoundedProcessTermination?, stop: BoundedProcessStop?,
    violation: (any AuditViolation)?, result: AuditRunResult?, log: Data, refusedModel: String? = nil
  ) {
    self.identity = identity
    self.termination = termination
    self.stop = stop
    self.violation = violation
    self.result = result
    self.log = log
    self.refusedModel = refusedModel
  }

  public static func == (lhs: AgentRunResult, rhs: AgentRunResult) -> Bool {
    let sameViolation =
      switch (lhs.violation, rhs.violation) {
      case (nil, nil): true
      case (let left?, let right?): left.isSame(as: right)
      default: false
      }
    return sameViolation && lhs.identity == rhs.identity && lhs.termination == rhs.termination
      && lhs.stop == rhs.stop && lhs.result == rhs.result && lhs.log == rhs.log && lhs.refusedModel == rhs.refusedModel
  }
}

/// How the agent's part of a run ended: a report to read findings from, or an outcome already.
public enum AgentEnd: Equatable, Sendable {
  /// The CLI exited 0 on its own with a successful result carrying a report.
  case report(AuditRunResult)
  case ended(PlaybookRunOutcome)
}

/// Turns how the CLI ended into the run's outcome (plan §3.3; PB2a review LOW-2). The outcome comes
/// from WHY the process ended — `stop` and its termination — and the fence breach from the watcher's
/// violation. A `result` event alone never means success: a CLI that traps SIGTERM can print one
/// after Stop or the deadline (it reaches the hooks in the post-reap sweep). And `stop` is nil when
/// a watcher kill raced the CLI's own exit, so a violation counts whatever `stop` says.
///
/// A model the CLI does not know ends the run "Model not found" (R18), never a breach: the watcher's
/// own stop for it (Claude's init), or the CLI's refusal when it then exited on its own. A report it
/// still sent wins, and a stop, a deadline or a signal keeps its own outcome.
public enum AgentVerdict {
  public static func end(of run: AgentRunResult, stopReason: PlaybookStopReason?) -> AgentEnd {
    if let violation = run.violation {
      if let model = violation.refusedModel { return .ended(PlaybookRunOutcome(.modelNotFound(model: model))) }
      return .ended(PlaybookRunOutcome(.failed(reason: capitalized(violation.message)), isFenceBreach: violation.isFenceBreach))
    }
    guard let termination = run.termination else {
      // Never started: a stop that came first, or a spawn failure.
      return .ended(PlaybookRunOutcome(stopReason?.result ?? .failed(reason: "The audit CLI did not start.")))
    }
    switch run.stop {
    case .stopRequested, .killRequested:
      return .ended(PlaybookRunOutcome((stopReason ?? .byOwner).result))
    case .deadline:
      return .ended(PlaybookRunOutcome(.timedOut))
    case .hookKilled:
      return .ended(PlaybookRunOutcome(.failed(reason: "The stream watcher stopped the audit CLI.")))
    case nil:
      let end = ownEnd(termination, result: run.result)
      guard case .ended = end, case .exited = termination, let model = run.refusedModel else { return end }
      return .ended(PlaybookRunOutcome(.modelNotFound(model: model)))
    }
  }

  private static func ownEnd(_ termination: BoundedProcessTermination, result: AuditRunResult?) -> AgentEnd {
    switch termination {
    case .signaled(let signal):
      return .ended(PlaybookRunOutcome(.failed(reason: "The audit CLI was ended by signal \(signal).")))
    case .exited(let code) where code != 0:
      let detail = result.map { " (\(PlainTextLine.cleaned($0.subtype)))" } ?? ""
      return .ended(PlaybookRunOutcome(.failed(reason: "The audit CLI exited with status \(code)\(detail).")))
    case .exited:
      guard let result else {
        return .ended(PlaybookRunOutcome(.failed(reason: "The audit CLI ended without a result.")))
      }
      guard result.subtype == "success", !result.isError, let report = result.report, !report.isEmpty else {
        let why = PlainTextLine.cleaned(result.subtype)
        return .ended(PlaybookRunOutcome(.failed(reason: "The audit ended without a report (\(why)).")))
      }
      return .report(result)
    }
  }

  private static func capitalized(_ message: String) -> String {
    let sentence = message.prefix(1).uppercased() + message.dropFirst()
    return sentence.hasSuffix(".") ? sentence : sentence + "."
  }
}
