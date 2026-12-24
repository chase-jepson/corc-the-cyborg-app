import Foundation
import AgentStateCore
import SessionAllocation
import SessionRotation

/// Whether each pane's move target can start in the pane's folder, as last checked (headed-1107d F1, F2): the
/// launcher's own check before a fresh session starts (`SuccessorLauncher.launchRefusal` — a folder the target's CLI
/// never trusted, a Codex that can't run unseen). It reads config files and may run git, so it runs off the main
/// actor: the offer shows the last answer, and asks again once that answer is `maxAge` old, so trust given since
/// turns the offer back on. Pure: the App keeps the value.
public struct FailoverLaunchChecks: Sendable, Equatable {
  /// An answer this old is asked again.
  public static let maxAge: TimeInterval = 5

  struct Key: Sendable, Hashable {
    let pane: UUID
    let account: Subscription
  }

  /// The exact pane occupant and launch request whose folder was checked.
  public struct Subject: Sendable, Hashable {
    public let agent: AgentRef
    public let folder: String
    public let target: RotationTarget

    public init(agent: AgentRef, folder: String, target: RotationTarget) {
      self.agent = agent
      self.folder = folder
      self.target = target
    }
  }

  /// Only the scheduled operation that received this ticket may release its running marker.
  public struct ScheduledTicket: Sendable, Hashable {
    fileprivate let id: UUID
    fileprivate let key: Key
    public let subject: Subject

    fileprivate init(key: Key, subject: Subject) {
      self.id = UUID()
      self.key = key
      self.subject = subject
    }
  }

  struct Answer: Sendable, Equatable {
    let refusal: String?
    let subject: Subject
    /// When the check behind it started (monotonic).
    let startedAt: TimeInterval
  }

  /// By pane and account (review-handoff F5): Hand Off's target and a Rotate To account each keep their own.
  private var answers: [Key: Answer] = [:]
  /// The due checks running.
  private var running: [Key: ScheduledTicket] = [:]

  public init() {}

  /// The last answer for `pane`'s move to `account`: why it can't start; nil when it may, or before any answer.
  public func refusal(pane: UUID, subject: Subject) -> String? {
    answers[Key(pane: pane, account: subject.target.account)].flatMap { $0.subject == subject ? $0.refusal : nil }
  }

  /// What the offer shows for `pane`'s move to `account`: `FailoverAvailability.checking` before the first answer (the offer
  /// is off until the folder is known), else the last answer, kept while a re-check runs.
  public func offerRefusal(pane: UUID, subject: Subject) -> String? {
    guard let answer = answers[Key(pane: pane, account: subject.target.account)], answer.subject == subject
    else { return FailoverAvailability.checking }
    return answer.refusal
  }

  /// Whether a check of `pane`'s move to `account` should start at `uptime` (monotonic): no answer, or one whose check
  /// started `maxAge` ago, and no due check running.
  public func isDue(pane: UUID, subject: Subject, uptime: TimeInterval) -> Bool {
    let key = Key(pane: pane, account: subject.target.account)
    guard running[key] == nil else { return false }
    return answers[key].map { $0.subject != subject || uptime - $0.startedAt >= Self.maxAge } ?? true
  }

  /// A due check of `pane`'s move to `account` started.
  public func starting(pane: UUID, subject: Subject) -> (checks: FailoverLaunchChecks, ticket: ScheduledTicket?) {
    let key = Key(pane: pane, account: subject.target.account)
    guard running[key] == nil else { return (self, nil) }
    let ticket = ScheduledTicket(key: key, subject: subject)
    var next = self
    next.running[key] = ticket
    return (next, ticket)
  }

  /// A scheduled answer without the current owner's ticket cannot clear or approve anything.
  public func answeredScheduled(_ ticket: ScheduledTicket, refusal: String?, startedAt: TimeInterval) -> FailoverLaunchChecks {
    guard running[ticket.key] == ticket else { return self }
    var next = self
    next.running.removeValue(forKey: ticket.key)
    next.record(ticket.key, subject: ticket.subject, refusal: refusal, startedAt: startedAt)
    return next
  }

  /// A check whose subject disappeared releases only its own marker, without publishing an answer.
  public func abandonedScheduled(_ ticket: ScheduledTicket) -> FailoverLaunchChecks {
    guard running[ticket.key] == ticket else { return self }
    var next = self
    next.running.removeValue(forKey: ticket.key)
    return next
  }

  /// A click or confirm may update the newer answer, but never owns the scheduled marker.
  public func answeredIndependent(pane: UUID, subject: Subject, refusal: String?, startedAt: TimeInterval) -> FailoverLaunchChecks {
    var next = self
    next.record(Key(pane: pane, account: subject.target.account), subject: subject, refusal: refusal, startedAt: startedAt)
    return next
  }

  private mutating func record(_ key: Key, subject: Subject, refusal: String?, startedAt: TimeInterval) {
    if let kept = answers[key], kept.startedAt > startedAt { return }
    answers[key] = Answer(refusal: refusal, subject: subject, startedAt: startedAt)
  }
}
