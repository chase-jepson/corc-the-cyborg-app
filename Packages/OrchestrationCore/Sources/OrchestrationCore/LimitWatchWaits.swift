import AgentSignalsCore
import AgentStateCore
import Foundation
import SessionAllocation

/// The conversation a limit wait belongs to (#86 I8): its agent, the CLI's own conversation id and the account — what the saved
/// sessions file already holds. A relaunch takes a wait back only into the same three: a rotation's fresh conversation, History's
/// Resume (a new agent) and another account never match. The agent's id is its first pane's id (`AgentID`): the one pane id saved.
public struct LimitWatchConversation: Codable, Sendable, Hashable {
  public let agentID: AgentID
  public let conversationID: String
  public let subscription: Subscription

  public init(agentID: AgentID, conversationID: String, subscription: Subscription) {
    self.agentID = agentID
    self.conversationID = conversationID
    self.subscription = subscription
  }

  /// `record`'s conversation; nil while its CLI's conversation id isn't known (a Codex session before it is found): nothing of its
  /// wait is saved, so nothing is taken back.
  public init?(_ record: AgentSessionRecord) {
    guard let id = record.conversation?.sessionID, !id.isEmpty else { return nil }
    self.init(agentID: record.agent.agentID, conversationID: id, subscription: record.subscription)
  }
}

/// One saved wait, under its conversation.
public struct LimitWatchSavedWait: Codable, Sendable, Equatable {
  public let conversation: LimitWatchConversation
  public let wait: LimitWatchCarriedWait
  public let savedAt: Date

  public init(conversation: LimitWatchConversation, wait: LimitWatchCarriedWait, savedAt: Date) {
    self.conversation = conversation
    self.wait = wait
    self.savedAt = savedAt
  }

  /// When nothing of it counts any more: a day past its reset, or past its hit when it named none.
  var expiresAt: Date { wait.expiresAt }
}

/// Denial-only proof that this conversation already resumed a numeric Codex reset.
/// It is separate from wait selection: expiry and the 32-wait limit cannot discard it.
public struct LimitWatchSpentReset: Codable, Sendable, Hashable {
  public let conversation: LimitWatchConversation
  public let key: UsageWindowKey

  public init?(conversation: LimitWatchConversation, key: UsageWindowKey) {
    guard conversation.subscription.provider == .codex, key.subscription == conversation.subscription,
      let reset = key.resetsAt, reset.timeIntervalSince1970.isFinite else { return nil }
    self.conversation = conversation
    self.key = key
  }
}

/// The limit waits Corc keeps for a relaunch (#86 I8): one per conversation, oldest first. A value: the App keeps one, replaces it with
/// each answer and saves it (`LimitWatchWaitStore`).
///
/// A wait is saved while it runs and dropped when it ends in a running pane — a prompt, a turn, Claude's own resume, a typed resume
/// planned, a handoff — and when the owner closes its pane (`closing`). An exit keeps it: a quit, a crash, an update, a Mac restart or
/// a Relaunch is what it must outlive. Past `keptPastReset` after its reset the wait goes; a spent numeric Codex reset
/// remains as denial-only proof until the owner closes the last live pane of that conversation.
public struct LimitWatchWaits: Sendable, Equatable {
  /// How long past its reset a saved wait is kept.
  public static let keptPastReset: TimeInterval = 24 * 60 * 60
  /// At most this many: the newest stay.
  public static let maximumCount = 32

  public private(set) var entries: [LimitWatchSavedWait]

  public private(set) var spentResets: Set<LimitWatchSpentReset>

  public init(_ entries: [LimitWatchSavedWait] = [], spentResets: Set<LimitWatchSpentReset> = [], now: Date) {
    self.entries = Self.kept(entries, now: now)
    self.spentResets = spentResets.union(entries.flatMap { saved in
      saved.wait.resumed.compactMap { LimitWatchSpentReset(conversation: saved.conversation, key: $0) }
    })
  }

  public var isEmpty: Bool { entries.isEmpty }

  /// The wait `record`'s pane takes back: only a pane whose CLI resumed a conversation (a Relaunch), and only its own agent's,
  /// conversation's and account's.
  public func adoptable(for record: AgentSessionRecord) -> LimitWatchCarriedWait? {
    guard record.resumesConversation, let conversation = LimitWatchConversation(record) else { return nil }
    return entries.last { $0.conversation == conversation }?.wait
  }

  /// Only a fresh watch of the same resumed conversation uses these keys, for duplicate denial.
  public func spentKeys(for record: AgentSessionRecord) -> [UsageWindowKey] {
    guard record.resumesConversation, let conversation = LimitWatchConversation(record) else { return [] }
    return spentResets.filter { $0.conversation == conversation }.map(\.key)
  }

  /// After an update of `conversation`'s pane, in state `state`: its wait now (`LimitWatchPane.carriedWait`) saved, or dropped when
  /// none waits. An exited pane changes nothing: the wait its watch let go of at the exit is the one a relaunch takes back. Nil when
  /// nothing changes.
  public func noting(
    _ wait: LimitWatchCarriedWait?, of conversation: LimitWatchConversation, state: AgentInputState, at now: Date
  ) -> LimitWatchWaits? {
    guard state != .exited else { return nil }
    let saved = entries.last { $0.conversation == conversation }
    guard let wait else {
      return saved == nil ? nil : LimitWatchWaits(entries.filter { $0.conversation != conversation }, spentResets: spentResets, now: now)
    }
    guard saved?.wait != wait else { return nil }
    let others = entries.filter { $0.conversation != conversation }
    return LimitWatchWaits(others + [LimitWatchSavedWait(conversation: conversation, wait: wait, savedAt: now)],
      spentResets: spentResets, now: now)
  }

  /// A normal watch update can spend a reset and end its wait in the same drain. Save every newly spent numeric
  /// key even when there is no longer a wait to carry. A watch update only appends to its resumed history.
  public func noting(
    _ watch: LimitWatchPane, after previous: LimitWatchPane, of conversation: LimitWatchConversation, state: AgentInputState, at now: Date
  ) -> LimitWatchWaits? {
    guard state != .exited else { return nil }
    let changedWait = noting(watch.carriedWait, of: conversation, state: state, at: now)
    var next = changedWait ?? self
    for key in watch.schedule.resumed.dropFirst(previous.schedule.resumed.count) {
      if let receipt = LimitWatchSpentReset(conversation: conversation, key: key) {
        next.spentResets.insert(receipt)
      }
    }
    return changedWait != nil || next.spentResets.count != spentResets.count ? next : nil
  }

  /// The owner closed `conversation`'s pane: a stop (corc's ruling, 2026-11-12), so its saved wait goes — unless a live pane runs the same
  /// conversation, as a Relaunch's new pane does (it starts before the old one closes). A quit, a crash or an update closes no pane while the
  /// limit watch runs, and an exit closes none. Nil when nothing changes.
  public func closing(_ conversation: LimitWatchConversation, live: [AgentSessionRecord], at now: Date) -> LimitWatchWaits? {
    let hasWait = entries.contains { $0.conversation == conversation }
    guard hasWait || spentResets.contains(where: { $0.conversation == conversation }),
      !live.contains(where: { LimitWatchConversation($0) == conversation })
    else { return nil }
    var next = self
    next.spentResets = spentResets.filter { $0.conversation != conversation }
    // Closing an actual wait keeps the usual pruning pass. A receipt-only close removes just its receipts.
    if hasWait { next.entries = Self.kept(entries.filter { $0.conversation != conversation }, now: now) }
    return next
  }

  /// The waits still kept at `now`; nil when that is all of them.
  public func pruned(now: Date) -> LimitWatchWaits? {
    let kept = Self.kept(entries, now: now)
    return kept == entries ? nil : LimitWatchWaits(kept, spentResets: spentResets, now: now)
  }

  /// Unexpired, one per conversation (the newest), at most `maximumCount` (the newest), oldest first.
  private static func kept(_ entries: [LimitWatchSavedWait], now: Date) -> [LimitWatchSavedWait] {
    var seen = Set<LimitWatchConversation>()
    let newestFirst = entries.reversed().filter { $0.expiresAt > now && seen.insert($0.conversation).inserted }
    return Array(newestFirst.prefix(maximumCount).reversed())
  }
}
