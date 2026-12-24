import Foundation
import SessionAllocation

/// Why a generation started (plan §3.2).
public enum GenerationReason: String, Codable, Sendable, CaseIterable {
  /// A new agent. Only ever its first generation.
  case launch
  /// The agent started again — the app restarted, or Relaunch — and resumes its conversation.
  case relaunch
  /// A fresh session takes over from a full one.
  case rotation
  /// The agent moves to another account or provider (AP-8).
  case failover

  /// A rotation or failover successor: a candidate until a won cutover makes it active.
  var isSuccessor: Bool { self == .rotation || self == .failover }
}

/// The start of one generation: which one, why, on which account and model, and its conversation when
/// known at start (Claude's `--session-id`; a Codex rollout is bound later with `conversationBound`).
/// `model` is the value a CLI takes in its argv: letters, digits, `. _ : - [ ]` (`opus[1m]`), never a
/// leading `-`; the fold refuses anything else.
public struct GenerationStart: Sendable, Equatable {
  public let generation: Generation
  public let reason: GenerationReason
  public let account: Subscription
  public let model: String
  public let conversation: ConversationID?

  public init(
    generation: Generation, reason: GenerationReason, account: Subscription, model: String,
    conversation: ConversationID?
  ) {
    self.generation = generation
    self.reason = reason
    self.account = account
    self.model = model
    self.conversation = conversation
  }
}

/// One change to an agent's lineage.
public enum LineageChange: Sendable, Equatable {
  case generationStarted(GenerationStart)
  /// The generation's CLI process, saved at spawn, so launch recovery can end a survivor by its
  /// identity (I8).
  case processAttached(Generation, AgentProcessIdentity)
  /// The generation's conversation once it is known (a Codex rollout) or when it changes (`/clear`).
  case conversationBound(Generation, ConversationID)
  /// A rotation phase, by SessionRotation's name for it, for History and recovery; `successor` once
  /// the successor exists.
  case rotationPhase(phase: String, successor: Generation?)
  /// The won active-generation CAS: `to` is the active generation from here, and `conversation` is the
  /// successor's — what Relaunch resumes after a crash past cutover (A23).
  case cutoverWon(from: Generation, to: Generation, conversation: ConversationID)
  /// A rotation that ended before cutover. The predecessor keeps its authority and its cell (I5).
  case rolledBack(from: Generation, successor: Generation?, reason: String)
  /// A generation that is no longer active has ended: its process is gone.
  case retired(Generation)
}

/// One lineage event: a version, a time and a change. A fold refuses an event whose version this build
/// does not know rather than guess at it — a newer Corc may have written it.
public struct LineageEvent: Sendable, Equatable {
  public static let currentVersion = 1

  public let version: Int
  /// Kept to the millisecond, the precision it is stored with.
  public let at: Date
  public let change: LineageChange

  public init(at: Date, change: LineageChange) {
    self.init(version: Self.currentVersion, at: at, change: change)
  }

  init(version: Int, at: Date, change: LineageChange) {
    self.version = version
    self.at = Date(milliseconds: at.milliseconds)
    self.change = change
  }
}

extension Date {
  /// Whole milliseconds since 1970, rounded to the nearest.
  var milliseconds: Int64 { Int64((timeIntervalSince1970 * 1000).rounded()) }

  init(milliseconds: Int64) {
    self.init(timeIntervalSince1970: Double(milliseconds) / 1000)
  }
}
