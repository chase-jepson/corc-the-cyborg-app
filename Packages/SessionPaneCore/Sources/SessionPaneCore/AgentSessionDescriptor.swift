import AgentStateCore
import CommandOSShell
import Foundation
import SessionAllocation

/// The agent CLI's own conversation behind a session — what Relaunch resumes (Chase ruling
/// 2026-09-24: Relaunch resumes the same conversation, never silently starts fresh).
/// `sessionID` is the CLI's conversation id: known at launch for Claude (`--session-id`), found later
/// for Codex (which cannot take one at launch) from its session files, or nil until then.
/// `startedAt` is wall-clock launch time — the Codex search window starts there.
public struct AgentConversation: Codable, Sendable, Equatable {
  public let sessionID: String?
  public let startedAt: Date

  public init(sessionID: String?, startedAt: Date) {
    self.sessionID = sessionID
    self.startedAt = startedAt
  }
}

/// LAUNCH INTENT for one agent session — subscription + model + project, plus the CLI conversation to
/// resume — never a live process handle. Persisted by `AgentSessionDescriptorStore` so the app can
/// offer a one-tap RELAUNCH on next open. A PTY child does not survive an app relaunch, so there is no
/// pid, no scrollback, no "reconnect": Relaunch starts a NEW process that resumes `conversation` via
/// the CLI's own resume. `conversation` is nil for descriptors saved before schema v2; `worktree` is
/// nil before schema v3 and for agents that run in the project folder itself; `worktreeRemovedAt` is
/// nil before schema v4 and until the copy is removed from the Worktrees sheet. `nameOrdinal` is nil
/// for descriptors saved before agents were numbered (2026-09-30).
///
/// Schema v5 (core-three I1a #2) adds the agent's identity: `agentID` (one agent for its whole life —
/// relaunch, rotation and failover keep it), `generation` (which of its processes this entry resumes)
/// and `rotationOptOut` ("Don't Rotate This Session"). A record saved before v5 takes its pane id as its
/// `agentID`, generation 1 and no opt-out. The agent's journal is the truth for its active generation;
/// this entry mirrors it for Relaunch (plan §3.2).
public struct AgentSessionDescriptor: Codable, Sendable, Equatable {
  /// `private(set) var` only so `rewritten` can copy-and-set: from outside, a descriptor is immutable.
  public private(set) var id: UUID
  public let subscription: Subscription
  public let model: String
  /// The project the agent belongs to — also for an Own-copy agent, whose files are in `worktree`.
  public let project: ProjectContext
  public private(set) var conversation: AgentConversation?
  /// The agent's own copy, when it runs in one ("Own copy"); nil when it runs in `project`'s folder.
  public let worktree: AgentWorktree?
  /// When the user removed `worktree` (O1: removal is final). The record is kept, so its folder and
  /// branch are never handed to a new copy, and Relaunch refuses plainly (`.worktreeRemoved`).
  public private(set) var worktreeRemovedAt: Date?
  /// The agent's number among agents of its kind in its project: 2 names it "claude·personal·opus 2"
  /// (`AgentName`). Kept for the session's life, so a relaunch takes the same name back. Optional and
  /// cosmetic, so it needed no schema version: a build that predates it drops it, and the agent is
  /// numbered afresh on its next relaunch.
  public private(set) var nameOrdinal: Int?
  /// The model its name shows when that is not `model` (K2): a rotation that carried a `/model` change keeps the name
  /// the pane showed — "claude·personal·haiku 2", never the CLI's full id. nil: `model`. Optional and cosmetic like
  /// `nameOrdinal`: a build that predates it names the session by `model`.
  public let nameModel: String?
  /// The agent this entry belongs to (v5). Older entries: their `id`.
  public private(set) var agentID: AgentID
  /// The generation this entry resumes (v5). Older entries: 1.
  public private(set) var generation: Generation
  /// "Don't Rotate This Session" (v5, P1-Q2). Older entries: off.
  public private(set) var rotationOptOut: Bool

  /// `agentID` nil: the agent is named by `id`, as for a record saved before v5 and for a new agent.
  public init(
    id: UUID, subscription: Subscription, model: String, project: ProjectContext,
    conversation: AgentConversation? = nil, worktree: AgentWorktree? = nil, worktreeRemovedAt: Date? = nil,
    nameOrdinal: Int? = nil, agentID: AgentID? = nil, generation: Generation = .first, rotationOptOut: Bool = false,
    nameModel: String? = nil
  ) {
    self.id = id
    self.subscription = subscription
    self.model = model
    self.project = project
    self.conversation = conversation
    self.worktree = worktree
    self.worktreeRemovedAt = worktreeRemovedAt
    self.nameOrdinal = nameOrdinal
    self.nameModel = nameModel == model ? nil : nameModel
    self.agentID = agentID ?? AgentID(id)
    self.generation = generation
    self.rotationOptOut = rotationOptOut
  }

  private enum CodingKeys: String, CodingKey {
    case id, subscription, model, project, conversation, worktree, worktreeRemovedAt, nameOrdinal
    case agentID, generation, rotationOptOut, nameModel
  }

  /// Every field before v5 decodes as it always did; a v5 field an older entry lacks takes its default.
  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    let id = try container.decode(UUID.self, forKey: .id)
    self.init(
      id: id,
      subscription: try container.decode(Subscription.self, forKey: .subscription),
      model: try container.decode(String.self, forKey: .model),
      project: try container.decode(ProjectContext.self, forKey: .project),
      conversation: try container.decodeIfPresent(AgentConversation.self, forKey: .conversation),
      worktree: try container.decodeIfPresent(AgentWorktree.self, forKey: .worktree),
      worktreeRemovedAt: try container.decodeIfPresent(Date.self, forKey: .worktreeRemovedAt),
      nameOrdinal: try container.decodeIfPresent(Int.self, forKey: .nameOrdinal),
      agentID: try container.decodeIfPresent(AgentID.self, forKey: .agentID),
      generation: try container.decodeIfPresent(Generation.self, forKey: .generation) ?? .first,
      rotationOptOut: try container.decodeIfPresent(Bool.self, forKey: .rotationOptOut) ?? false,
      nameModel: try container.decodeIfPresent(String.self, forKey: .nameModel))
  }

  /// This entry's agent and generation.
  public var agent: AgentRef { AgentRef(agentID: agentID, generation: generation) }

  public var isWorktreeRemoved: Bool { worktree != nil && worktreeRemovedAt != nil }

  /// A copy marked "its own copy was removed at `date`", EVERY other field kept (copy-and-set).
  public func markingWorktreeRemoved(at date: Date) -> AgentSessionDescriptor {
    var copy = self
    copy.worktreeRemovedAt = date
    return copy
  }

  /// The folder the agent runs in: inside its own copy when it has one, else the project folder.
  public var launchDirectory: String {
    worktree?.launchDirectory ?? project.url.path
  }

  /// A copy numbered `ordinal` if it has no number yet (saved before its number was known, or before
  /// agents were numbered); a number it has is kept.
  public func fillingNameOrdinal(_ ordinal: Int?) -> AgentSessionDescriptor {
    var copy = self
    copy.nameOrdinal = nameOrdinal ?? ordinal
    return copy
  }

  /// A copy with a new session id and conversation and EVERY other field kept — copy-and-set, never a
  /// rebuild through `init`, so fields added later survive without this method knowing them.
  public func rewritten(id: UUID, conversation: AgentConversation?) -> AgentSessionDescriptor {
    var copy = self
    copy.id = id
    copy.conversation = conversation
    return copy
  }

  /// A copy that resumes `agent` — a relaunch's next generation, or the new agent a retired generation
  /// became — every other field kept.
  public func identified(as agent: AgentRef) -> AgentSessionDescriptor {
    var copy = self
    copy.agentID = agent.agentID
    copy.generation = agent.generation
    return copy
  }

  /// A copy with "Don't Rotate This Session" set to `optOut`, every other field kept.
  public func settingRotationOptOut(_ optOut: Bool) -> AgentSessionDescriptor {
    var copy = self
    copy.rotationOptOut = optOut
    return copy
  }
}
