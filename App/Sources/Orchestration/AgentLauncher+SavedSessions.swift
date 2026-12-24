import AgentStateCore
import CommandOSShell
import Foundation
import OrchestrationCore
import SessionPaneCore

// The saved sessions file: each launch's relaunchable intent (moved from AgentLauncher.swift,
// review-i1c).
extension AgentLauncher {
  /// "Don't Rotate This Session" on `agent`'s saved entries (descriptor v5). Throws when they can't be
  /// read or saved: the caller keeps what it shows as it was (LOW-5).
  func setRotationOptOut(_ optOut: Bool, agent: AgentID) throws {
    try descriptorQueue.sync {
      try AgentSessionPersistence.setRotationOptOut(
        optOut, agent: agent, load: descriptorStore.load, save: descriptorStore.save)
    }
  }

  /// Previously launched agents' relaunchable intent, read fresh from disk each call. Throws (rather
  /// than silently returning `[]`) on corrupt/unrecognized-schema content — the caller decides how to
  /// surface that to Chase; see `AgentSessionDescriptorStoreError`.
  public func previousDescriptors() throws -> [AgentSessionDescriptor] {
    try descriptorStore.load()
  }

  /// Best-effort: a persistence failure must never block or unwind a launch that has already succeeded
  /// (the agent is already up in `registry`). But it is never silent, and a file that cannot be read is
  /// never overwritten (`AgentSessionPersistence.upsert`) — returns a warning to show instead.
  func persistDescriptor(_ descriptor: AgentSessionDescriptor, replacing: Set<UUID> = []) -> String? {
    do {
      try descriptorQueue.sync {
        try AgentSessionPersistence.upsert(
          descriptor, replacing: replacing, load: descriptorStore.load, save: descriptorStore.save)
      }
      return nil
    } catch {
      return Self.notSavedWarning(message(for: error))
    }
  }

  /// What a launch — or a successor's adopt — shows when its saved entry could not be written.
  static func notSavedWarning(_ reason: String) -> String {
    "Launched, but not saved for relaunch. \(reason)"
  }

  /// Strict save for an Own copy's record: it must exist BEFORE the copy does, so a failure here
  /// stops the launch (unlike `persistDescriptor`, which never blocks a running agent).
  func saveDescriptor(_ descriptor: AgentSessionDescriptor) throws {
    try descriptorQueue.sync {
      try AgentSessionPersistence.upsert(descriptor, load: descriptorStore.load, save: descriptorStore.save)
    }
  }

  /// After the Worktrees sheet removed a copy: marks the saved sessions that ran in it, so Relaunch
  /// refuses plainly and the copy's folder and branch are never reused. Throws (without saving) when
  /// the saved sessions file can't be read.
  public func markWorktreeRemoved(agentIDs: [UUID]) throws {
    try descriptorQueue.sync {
      try AgentSessionPersistence.markWorktreeRemoved(
        Set(agentIDs), at: Date(), load: descriptorStore.load, save: descriptorStore.save)
    }
  }

  func forgetDescriptor(_ id: UUID) throws {
    try descriptorQueue.sync {
      try AgentSessionPersistence.remove(id, load: descriptorStore.load, save: descriptorStore.save)
    }
  }

  /// This machine's real path for persisted agent-session descriptors, in the data folder — the
  /// app-layer counterpart to `AgentToolchainConfiguration` (real facts live here;
  /// `AgentSessionDescriptorStore` itself stays pure and takes any `fileURL`).
  public static func defaultDescriptorStore() -> AgentSessionDescriptorStore {
    let directory = CommandOSDataFolder.url
    try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    return AgentSessionDescriptorStore(fileURL: directory.appendingPathComponent("agent-sessions.json"))
  }
}
