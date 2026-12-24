import AgentStateCore
import Foundation
import SessionPaneCore

/// Saving a launched agent's relaunch intent without ever destroying what is already saved.
public enum AgentSessionPersistence {
  /// Saves `descriptor`, updating in place rather than adding a duplicate: it takes the position of
  /// the first saved entry that is the same session (same id), is named in `replacing` (the session a
  /// relaunch replaced), or holds the same conversation id; any further such entries are dropped — they
  /// would all resume the one conversation. With no such entry it is appended.
  ///
  /// An updated entry is the SAVED one rewritten (`AgentSessionDescriptor.rewritten`): only its id,
  /// conversation and agent identity (`identified(as:)` — a relaunch's next generation, or the new agent
  /// a retired generation became) come from `descriptor`, plus its name number when the saved entry has
  /// none yet;
  /// every other field is kept as saved, so a caller holding a partial copy can never drop fields. If `load` throws (a corrupt or newer-schema file), this rethrows WITHOUT
  /// calling `save` — reading a bad file as "empty" and saving would overwrite every saved session. A
  /// `save` failure is rethrown too; the caller decides how to surface either one.
  public static func upsert(
    _ descriptor: AgentSessionDescriptor,
    replacing: Set<UUID> = [],
    load: () throws -> [AgentSessionDescriptor],
    save: ([AgentSessionDescriptor]) throws -> Void
  ) throws {
    let existing = try load()
    let conversationID = descriptor.conversation?.sessionID
    let isSame = { (saved: AgentSessionDescriptor) -> Bool in
      saved.id == descriptor.id || replacing.contains(saved.id)
        || (conversationID != nil && saved.conversation?.sessionID == conversationID)
    }
    guard let position = existing.firstIndex(where: isSame) else {
      try save(existing + [descriptor])
      return
    }
    let before = existing[..<position]
    let after = existing[(position + 1)...].filter { !isSame($0) }
    let updated = existing[position].rewritten(id: descriptor.id, conversation: descriptor.conversation)
      .fillingNameOrdinal(descriptor.nameOrdinal)
      .identified(as: newer(saved: existing[position].agent, incoming: descriptor.agent))
    try save(Array(before) + [updated] + after)
  }

  /// Moves session `id`'s saved entry to `agent` once that generation's start is in the agent's journal
  /// (review-i1a LOW-1), every other field kept. Only an entry already saved changes — a session that a
  /// relaunch replaced meanwhile is never saved again — and never to an older generation of its agent.
  /// Nothing to change → no save. A failed `load` is rethrown WITHOUT saving, like `upsert`.
  public static func recordGeneration(
    _ agent: AgentRef, of id: UUID, load: () throws -> [AgentSessionDescriptor],
    save: ([AgentSessionDescriptor]) throws -> Void
  ) throws {
    let existing = try load()
    guard let position = existing.firstIndex(where: { $0.id == id }) else { return }
    let target = newer(saved: existing[position].agent, incoming: agent)
    guard target != existing[position].agent else { return }
    var updated = existing
    updated[position] = existing[position].identified(as: target)
    try save(updated)
  }

  /// `incoming`, unless it is an older generation of the saved entry's own agent: a late write (a Codex
  /// id capture that read its record before the launch record landed) never moves an entry back.
  static func newer(saved: AgentRef, incoming: AgentRef) -> AgentRef {
    saved.agentID == incoming.agentID && saved.generation > incoming.generation ? saved : incoming
  }

  /// Marks the saved sessions `ids` "own copy removed" (`markingWorktreeRemoved`), every other field
  /// kept. Entries without a copy are left alone. Nothing to mark → no save. A failed `load` is
  /// rethrown WITHOUT saving, like `upsert`.
  public static func markWorktreeRemoved(
    _ ids: Set<UUID>, at date: Date, load: () throws -> [AgentSessionDescriptor],
    save: ([AgentSessionDescriptor]) throws -> Void
  ) throws {
    let existing = try load()
    let isTarget = { (saved: AgentSessionDescriptor) in ids.contains(saved.id) && saved.worktree != nil }
    guard existing.contains(where: isTarget) else { return }
    try save(existing.map { isTarget($0) ? $0.markingWorktreeRemoved(at: date) : $0 })
  }

  /// Sets "Don't Rotate This Session" on the saved entries of `agent`, every other field kept. Nothing
  /// saved for it, or nothing to change → no save. A failed `load` is rethrown WITHOUT saving, like
  /// `upsert`.
  public static func setRotationOptOut(
    _ optOut: Bool, agent: AgentID, load: () throws -> [AgentSessionDescriptor],
    save: ([AgentSessionDescriptor]) throws -> Void
  ) throws {
    let existing = try load()
    let isTarget = { (saved: AgentSessionDescriptor) in saved.agentID == agent && saved.rotationOptOut != optOut }
    guard existing.contains(where: isTarget) else { return }
    try save(existing.map { isTarget($0) ? $0.settingRotationOptOut(optOut) : $0 })
  }

  /// Drops session `id`'s saved entry — used when an Own copy made for it was rolled back before the
  /// agent ran. Nothing saved for `id` → no save at all. A failed `load` is rethrown WITHOUT saving,
  /// like `upsert`.
  public static func remove(
    _ id: UUID, load: () throws -> [AgentSessionDescriptor], save: ([AgentSessionDescriptor]) throws -> Void
  ) throws {
    let existing = try load()
    guard existing.contains(where: { $0.id == id }) else { return }
    try save(existing.filter { $0.id != id })
  }
}
