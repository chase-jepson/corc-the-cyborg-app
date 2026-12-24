import AgentStateCore
import CommandOSShell
import Foundation
import SessionAllocation
import SessionPaneCore

/// One launched agent session's identity + launch metadata for THIS APP RUN. Built by `AgentLauncher`
/// (app layer) right after a successful `SessionRegistry.create`. Distinct from
/// `AgentSessionDescriptor` (SessionPaneCore): a record is in-memory only and always paired with a real
/// live pane somewhere; a descriptor is what survives to disk as relaunchable intent.
public struct AgentSessionRecord: Identifiable, Sendable, Equatable {
  public let id: UUID
  public let subscription: Subscription
  public let model: String
  public let project: ProjectContext
  /// The CLI conversation this session runs — what its Relaunch resumes. Set once for a Codex session
  /// (see `AgentSessionTracker.bindConversation`); immutable from outside.
  public private(set) var conversation: AgentConversation?
  /// The agent's own copy when it runs in one; nil in the project folder.
  public let worktree: AgentWorktree?
  /// Its number among agents of its kind in its project (see `AgentName`).
  public let nameOrdinal: Int
  /// The model its name shows (`AgentName`): `model`, except for a successor whose model a rotation carried from a
  /// `/model` change — it keeps the name its predecessor showed, "claude·personal·haiku 2", never the CLI's full id
  /// (K2). Its kind for the number is this name's.
  public let nameModel: String
  /// The agent and generation this pane runs (core-three §3.2). A new agent is named by its first
  /// pane's id.
  public let agent: AgentRef
  /// The agent and generation its saved entry names (review-i1a LOW-1): `agent` once that generation's
  /// start is in the agent's journal (`recordingLaunch`), until then the generation the entry resumed.
  /// So an entry is past generation 1 only when its journal holds the start, and a launch that got no
  /// automation, or whose journal write never landed, never claims a history the journal lacks.
  public private(set) var savedAgent: AgentRef
  /// Its CLI resumed an earlier conversation (a Relaunch, History's Resume), so that conversation has turns from before this launch.
  public let resumesConversation: Bool

  /// `savedAgent` nil: the entry names `agent` at once (a new agent's first generation). `nameModel` nil: `model`.
  public init(
    id: UUID, subscription: Subscription, model: String, project: ProjectContext,
    conversation: AgentConversation? = nil, worktree: AgentWorktree? = nil, nameOrdinal: Int = 1,
    agent: AgentRef? = nil, savedAgent: AgentRef? = nil, resumesConversation: Bool = false, nameModel: String? = nil
  ) {
    self.resumesConversation = resumesConversation
    self.id = id
    self.subscription = subscription
    self.model = model
    self.project = project
    self.conversation = conversation
    self.worktree = worktree
    self.nameOrdinal = nameOrdinal
    self.nameModel = nameModel ?? model
    let agent = agent ?? AgentRef(agentID: AgentID(id), generation: .first)
    self.agent = agent
    self.savedAgent = savedAgent ?? agent
  }

  /// What its header, its banners and the Agents list call it: "claude·personal·opus 2".
  public var name: String {
    AgentName.label(subscription: subscription, model: nameModel, ordinal: nameOrdinal)
  }

  /// The folder the agent runs in — also the folder its Codex conversation records as `cwd`.
  public var launchDirectory: String {
    worktree?.launchDirectory ?? project.url.path
  }

  /// What is saved for Relaunch. The one place a record becomes a descriptor, so every write path
  /// (launch, Codex id capture, relaunch) carries every field — the worktree included.
  public var descriptor: AgentSessionDescriptor {
    AgentSessionDescriptor(
      id: id, subscription: subscription, model: model, project: project, conversation: conversation,
      worktree: worktree, nameOrdinal: nameOrdinal, agentID: savedAgent.agentID, generation: savedAgent.generation,
      nameModel: nameModel)
  }

  /// A copy whose saved entry names the generation it runs: that generation's start is in the journal.
  public func recordingLaunch() -> AgentSessionRecord {
    var copy = self
    copy.savedAgent = agent
    return copy
  }

  /// A copy with a new conversation and every other field kept — copy-and-set, never a rebuild.
  public func with(conversation: AgentConversation?) -> AgentSessionRecord {
    var copy = self
    copy.conversation = conversation
    return copy
  }
}

public enum AgentSessionStatus: String, Sendable, Equatable {
  case running
  case exited
}

/// A record plus its current status, as rendered by the multi-agent list.
public struct AgentSessionListItem: Identifiable, Sendable, Equatable {
  public let record: AgentSessionRecord
  public let status: AgentSessionStatus
  public var id: UUID { record.id }

  public init(record: AgentSessionRecord, status: AgentSessionStatus) {
    self.record = record
    self.status = status
  }
}

/// Pure, in-memory tracker over the agent sessions THIS APP RUN has launched: records identity/launch
/// metadata, tracks which one is selected for display, and drops an entry on stop. Deliberately knows
/// nothing about PTYs or processes — only `AgentLauncher` (app layer) can answer "is this one still
/// running," and passes that answer in as `isRunning` each time the list is asked for. Thread-safe via
/// a single lock, mirroring `SessionRegistry`'s pattern; the `isRunning` closure is always called AFTER
/// the lock is released so a re-entrant caller can never deadlock against it.
public final class AgentSessionTracker: @unchecked Sendable {
  private let lock = NSLock()
  private var records: [AgentSessionRecord] = []
  private var selectedID: UUID?

  public init() {}

  /// Records a newly launched session. The very first recorded session becomes selected automatically;
  /// later ones do not disturb an existing selection (a fresh launch should not yank focus away from
  /// whatever Chase is looking at).
  public func record(_ record: AgentSessionRecord) {
    lock.lock()
    defer { lock.unlock() }
    records.append(record)
    if selectedID == nil {
      selectedID = record.id
    }
  }

  /// Drops `id` from the tracked list. If it was selected, selection falls to the first remaining
  /// session (or `nil` if none remain) — never left pointing at a session no longer in the list.
  /// Returns whether `id` was actually tracked.
  @discardableResult
  public func remove(_ id: UUID) -> Bool {
    lock.lock()
    defer { lock.unlock() }
    guard let index = records.firstIndex(where: { $0.id == id }) else { return false }
    records.remove(at: index)
    if selectedID == id {
      selectedID = records.first?.id
    }
    return true
  }

  /// Selects `id` for display. Silently ignored if `id` is not tracked (a stale click from a race
  /// against a concurrent `remove` should not corrupt state).
  public func select(_ id: UUID) {
    lock.lock()
    defer { lock.unlock() }
    guard records.contains(where: { $0.id == id }) else { return }
    selectedID = id
  }

  public func record(for id: UUID) -> AgentSessionRecord? {
    lock.lock()
    defer { lock.unlock() }
    return records.first { $0.id == id }
  }

  /// Records the conversation id found for session `id` (a Codex session, whose id is only known
  /// after launch). Returns the updated record, or nil when `id` is not tracked or already has an id —
  /// a known conversation is never swapped for another.
  @discardableResult
  public func bindConversation(_ id: UUID, sessionID: String) -> AgentSessionRecord? {
    lock.lock()
    defer { lock.unlock() }
    guard let index = records.firstIndex(where: { $0.id == id }), let conversation = records[index].conversation,
      conversation.sessionID == nil
    else { return nil }
    let bound = records[index].with(
      conversation: AgentConversation(sessionID: sessionID, startedAt: conversation.startedAt))
    records[index] = bound
    return bound
  }

  /// Session `id`'s generation is in its agent's journal now (review-i1a LOW-1), so its saved entry may
  /// name it. Returns the updated record, or nil when `id` is not tracked or its entry already names it.
  @discardableResult
  public func launchRecorded(_ id: UUID) -> AgentSessionRecord? {
    lock.lock()
    defer { lock.unlock() }
    guard let index = records.firstIndex(where: { $0.id == id }), records[index].savedAgent != records[index].agent
    else { return nil }
    let recorded = records[index].recordingLaunch()
    records[index] = recorded
    return recorded
  }

  /// Every tracked record, in launch order.
  public var allRecords: [AgentSessionRecord] {
    lock.lock()
    defer { lock.unlock() }
    return records
  }

  public var currentSelectedID: UUID? {
    lock.lock()
    defer { lock.unlock() }
    return selectedID
  }

  /// The full list, each record paired with a status computed by calling `isRunning` for its id. The
  /// lock is released before any call to `isRunning` — it may do real (bounded) work, e.g. a liveness
  /// check against a real pid, and must never run while this tracker's lock is held.
  public func sessions(isRunning: (UUID) -> Bool) -> [AgentSessionListItem] {
    lock.lock()
    let snapshot = records
    lock.unlock()
    return snapshot.map { AgentSessionListItem(record: $0, status: isRunning($0.id) ? .running : .exited) }
  }
}
