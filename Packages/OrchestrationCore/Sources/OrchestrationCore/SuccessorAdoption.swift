import AgentStateCore
import Foundation
import SessionAllocation
import SessionPaneCore

/// What adopting a successor writes (core-three I1c #3): its record for this app run, and its saved
/// entry for Relaunch, which takes the predecessor's place.
public enum SuccessorAdoption {
  /// What the agent's lineage lets a successor's launch do (review-i1a MED-6). A rotation runs on a
  /// lineage that holds the successor's start, so only a loaded one is usable; an empty or unusable one
  /// gives reads only, and a reads-only launch gets no kickoff: it fails closed before anything starts.
  public static func lineageUse(_ load: LineageLoad) -> AgentLineageUse {
    switch load {
    case .loaded: .usable
    case .empty: .readsOnly("This agent has no history yet.")
    case .unusable(let problem): .readsOnly(problem.description)
    }
  }

  /// The successor's record: its pane, generation, account, model and conversation, in the
  /// predecessor's project and Own copy, with `ordinal` (the predecessor's number when the kind is the
  /// same: it takes the predecessor's cell and its name) and the model its name shows (`nameModel`; nil:
  /// `model`).
  public static func record(
    paneID: UUID, successor: AgentRef, account: Subscription, model: String, nameModel: String? = nil,
    conversation: AgentConversation?, replacing predecessor: AgentSessionRecord, ordinal: Int
  ) -> AgentSessionRecord {
    AgentSessionRecord(
      id: paneID, subscription: account, model: model, project: predecessor.project, conversation: conversation,
      worktree: predecessor.worktree, nameOrdinal: ordinal, agent: successor, nameModel: nameModel)
  }

  /// The model the successor's name shows (K2). `keepsName` (the rotation runs it on the session's own account and
  /// model — a `/model` change carried, Q119 — not one the owner picked or a move chose): its predecessor's while the
  /// model is of its family, so "claude·personal·haiku 2" stays "claude·personal·haiku 2" on "claude-haiku-4-5",
  /// the CLI's full id, which the name never shows; another family's word else ("sonnet"), with that kind's number
  /// (`AgentName.nameModel(keeping:for:)`). Otherwise the model it launches on.
  public static func nameModel(
    keepsName: Bool, account: Subscription, model: String, replacing predecessor: AgentSessionRecord
  ) -> String {
    // The family rule reads Claude ids; a Codex session is named by its model (review-kickoff delta LOW-1).
    guard keepsName, account == predecessor.subscription, account.provider == .claude else { return model }
    return AgentName.nameModel(keeping: predecessor.nameModel, for: model)
  }

  /// The staged successor's number, HELD in `reservations` under `paneID` while it is staged (review-i1c
  /// fix 2; corc4's provisional default): the predecessor's number on the same account and model (it
  /// takes that name back), else the lowest free one of its kind. A launch of that kind meanwhile skips
  /// it, so no two cells ever share a name. The launcher releases it when the successor is recorded at
  /// adopt (its record holds the number from then on) or when it is discarded. `model`: the model its
  /// name shows (`nameModel`). `among`: the agents in the grids now.
  public static func reserveOrdinal(
    for paneID: UUID, account: Subscription, model: String, replacing predecessor: AgentSessionRecord,
    among records: [AgentSessionRecord], in reservations: AgentNameReservations
  ) -> Int {
    let isSameKind = account == predecessor.subscription && model == predecessor.nameModel
    let kind = AgentNameReservations.Kind(projectID: predecessor.project.id, subscription: account, model: model)
    return reservations.reserve(paneID, kind: kind, preferred: isSameKind ? predecessor.nameOrdinal : nil) {
      AgentName.takenOrdinals(
        subscription: account, model: model, projectID: predecessor.project.id, among: records,
        excluding: [predecessor.id])
    }
  }

  /// The successor's saved entry, rebuilt from the journal (§3.2, A23): when the lineage's active
  /// generation is the successor's — a won cutover — its account, model and conversation come from
  /// there (a Codex successor's rollout is bound in the journal, not in the record). Otherwise (the
  /// journal could not be read) from the record. The Own copy's removal mark and "Don't Rotate This
  /// Session" stay as the predecessor's entry had them.
  public static func descriptor(
    of successor: AgentSessionRecord, rebuiltFrom lineage: AgentLineage?, keeping saved: AgentSessionDescriptor?
  ) -> AgentSessionDescriptor {
    var account = successor.subscription
    var model = successor.model
    var conversation = successor.conversation
    if let active = lineage?.active, active.generation == successor.agent.generation {
      account = active.start.account
      model = active.start.model
      if let bound = active.conversation {
        conversation = AgentConversation(sessionID: bound.rawValue, startedAt: active.startedAt)
      }
    }
    return AgentSessionDescriptor(
      id: successor.id, subscription: account, model: model, project: successor.project, conversation: conversation,
      worktree: successor.worktree, worktreeRemovedAt: saved?.worktreeRemovedAt, nameOrdinal: successor.nameOrdinal,
      agentID: successor.agent.agentID, generation: successor.agent.generation,
      rotationOptOut: saved?.rotationOptOut ?? false, nameModel: successor.nameModel)
  }

  /// Saves `descriptor` in the place of the predecessor's entry `predecessorID`, whole: unlike a
  /// relaunch (`AgentSessionPersistence.upsert`), a successor may run on another account or model. Any
  /// other entry that is the same session or resumes the same conversation is dropped. With no entry to
  /// replace it is appended. A failed `load` rethrows WITHOUT saving: a bad file is never overwritten.
  public static func save(
    _ descriptor: AgentSessionDescriptor, replacing predecessorID: UUID,
    load: () throws -> [AgentSessionDescriptor], save: ([AgentSessionDescriptor]) throws -> Void
  ) throws {
    let existing = try load()
    let conversationID = descriptor.conversation?.sessionID
    let isSame = { (saved: AgentSessionDescriptor) -> Bool in
      saved.id == descriptor.id || saved.id == predecessorID
        || (conversationID != nil && saved.conversation?.sessionID == conversationID)
    }
    guard let position = existing.firstIndex(where: isSame) else {
      try save(existing + [descriptor])
      return
    }
    let after = existing[(position + 1)...].filter { !isSame($0) }
    try save(Array(existing[..<position]) + [descriptor] + after)
  }

  /// Adopt's one read-modify-write of the saved sessions (review-i1c fix 1): the predecessor's entry is
  /// read as it is NOW — a "Don't Rotate This Session" set a moment ago included — the successor's entry
  /// is rebuilt from the journal keeping its fields (`descriptor(of:rebuiltFrom:keeping:)`), and saved
  /// in its place from that same read. Returns the saved entry. A failed load rethrows WITHOUT saving.
  @discardableResult
  public static func rebuildAndSave(
    _ successor: AgentSessionRecord, rebuiltFrom lineage: AgentLineage?, replacing predecessorID: UUID,
    load: () throws -> [AgentSessionDescriptor], save: ([AgentSessionDescriptor]) throws -> Void
  ) throws -> AgentSessionDescriptor {
    let existing = try load()
    let rebuilt = descriptor(of: successor, rebuiltFrom: lineage, keeping: existing.first { $0.id == predecessorID })
    try Self.save(rebuilt, replacing: predecessorID, load: { existing }, save: save)
    return rebuilt
  }
}
