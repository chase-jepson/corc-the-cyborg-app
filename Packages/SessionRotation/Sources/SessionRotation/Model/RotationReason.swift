import Foundation
import SessionAllocation

/// Why a rotation is pending or started (S3 #3, fold B).
public enum RotationReason: String, Codable, Sendable, Equatable, CaseIterable {
  /// The context reading crossed the pending or the forced threshold.
  case context
  /// The token cap (PF4).
  case tokens
  /// No reading: the turn or Working-time budget ran out.
  case budget
  /// The CLI compacted its context on its own (never the owner's own `/compact`, Q117).
  case compaction
  /// The account is near its usage limit and another one has room (PF2, automatic setting).
  case usageNear
  /// The account hit its limit, and the automatic Keep working setting hands the session off (PF1).
  case usageLimit
  /// Rotate Now, Rotate To… or Hand Off.
  case owner
  /// The context is full ("Prompt is too long"); the handoff is built by Corc (fold B), only after the
  /// owner's Start Fresh Session (Q115).
  case contextFull

  /// The agent can't run a turn now — its context is full, or its account hit its usage limit — so no
  /// minimum notice applies (PF14). The hold after two retried rollbacks applies to it as to any plan
  /// (`RotationGuards.retryHold`; b6's ruling of 2026-10-11 took out the gate that let it pass).
  public var blocksAgentTurns: Bool { self == .contextFull || self == .usageLimit }
}

/// What Chase clicked, passed with the next observation.
public enum OwnerCommand: String, Codable, Sendable, Equatable, CaseIterable {
  /// Start at the next safe point; skips the minimum notice and the automatic holds.
  case rotateNow
  /// Hold the pending rotation until the forced threshold.
  case notNow
  /// Stop a waiting or running rotation; it then holds like Not Now.
  case cancel
  /// Clear the pause after failed rotations or after "You typed in this session".
  case tryAgain
  /// Start even though background processes run; retire stops them (PF13).
  case rotateAnyway
  /// A full context: rotate now with the Corc-built handoff (PF17).
  case startFreshSession
}

/// What the banner showed when the owner clicked its Rotate Anyway (lane-mark13 item 4, review-mark4 F4): the wait it named, and its processes by identity. The process banner and
/// the hook's hold put the button in the same place, so a click aimed at "Waiting for 1 background process" could land after the banner turned into "Your CLI is still running
/// Python… Rotate Anyway ends it.", and Corc SIGTERMed the owner's hook. The coordinator passes or ends only what this names (`RotationCoordinator.rotateAnyway(_:)`), and a
/// click on a banner that no longer stands does nothing, as Corc's ask says "That ask changed."
public enum RotateAnywayClick: Sendable, Equatable {
  /// "Waiting for N background processes" (`RotationWait.backgroundProcesses`).
  case backgroundProcesses([ProtectedOperation.Identity])
  /// The hold on what the CLI started for itself (`RotationWait.cliHelpersRunning`).
  case cliHelpers([ProtectedOperation.Identity])
  /// The sub-agents banner (`RotationWait.subAgentsRunning`): it names no process.
  case subAgents

  /// What a banner over `wait` shows its Rotate Anyway for; nil for a wait whose banner has none.
  public init?(wait: RotationWait?) {
    switch wait {
    case .backgroundProcesses(let operations)?: self = .backgroundProcesses(operations.map(\.identity))
    case .cliHelpersRunning(let helpers)?: self = .cliHelpers(helpers.map(\.identity))
    case .subAgentsRunning(_)?: self = .subAgents
    default: return nil
    }
  }

  /// Whether it answers `wait`: the same kind of wait, and one of the processes it names still in it.
  func answers(_ wait: RotationWait?) -> Bool {
    switch (self, wait) {
    case (.backgroundProcesses(let named), .backgroundProcesses(let operations)?): operations.contains { named.contains($0.identity) }
    case (.cliHelpers(let named), .cliHelpersRunning(let helpers)?): helpers.contains { named.contains($0.identity) }
    case (.subAgents, .subAgentsRunning(_)?): true
    default: false
    }
  }

  /// Whether it names `operation`: always on the sub-agents banner, which passes what its wait names.
  func names(_ operation: ProtectedOperation) -> Bool {
    switch self {
    case .backgroundProcesses(let named), .cliHelpers(let named): named.contains(operation.identity)
    case .subAgents: true
    }
  }
}

/// Who writes the handoff (S3 #8).
public enum HandoffOrigin: String, Codable, Sendable, Equatable {
  /// The predecessor's own final reply to the handoff request.
  case agentWritten
  /// Built by Corc from the transcript and git state: the agent cannot run a turn (a full
  /// context or a hard limit).
  case commandOSBuilt
}

/// The account and model a successor runs on.
public struct RotationTarget: Sendable, Equatable, Hashable {
  public let account: Subscription
  public let model: String

  public init(account: Subscription, model: String) {
    self.account = account
    self.model = model
  }
}

/// Whether a rotation started on its own (counts toward the loop guard) or from a click.
public enum RotationInitiator: String, Sendable, Equatable {
  case automatic
  case owner
}

/// A rotation the policy or a caller decided to run.
public struct RotationPlan: Sendable, Equatable {
  public let reason: RotationReason
  public let origin: HandoffOrigin
  /// nil: the predecessor's own account and model.
  public let target: RotationTarget?
  public let initiator: RotationInitiator

  public init(reason: RotationReason, origin: HandoffOrigin, target: RotationTarget?, initiator: RotationInitiator) {
    self.reason = reason
    self.origin = origin
    self.target = target
    self.initiator = initiator
  }

  func with(origin: HandoffOrigin) -> RotationPlan {
    RotationPlan(reason: reason, origin: origin, target: target, initiator: initiator)
  }

  /// Chase's move to `target` for `reason` (`RotationCoordinator.rotate(to:…)`), whoever writes its
  /// handoff: a full context switches the origin (`with(origin:)`).
  func isOwnersMove(to target: RotationTarget, reason: RotationReason) -> Bool {
    initiator == .owner && self.reason == reason && self.target == target
  }
}
