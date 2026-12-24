import Foundation
import SessionPaneCore

/// Why a saved session can't be relaunched from the Agents sheet.
public enum PreviousSessionUnavailability: Sendable, Equatable {
  /// It ran in the project folder, and that folder is gone. Or it ran in its own copy, and the
  /// repository folder the copy belongs to is gone: the resume first locks the copy with git there.
  case folderNotFound
  /// It ran in its own copy, and the copy was removed or its folder is gone. Never resumed in the
  /// main folder instead (`AgentResumePlanner.resumeDirectory`).
  case copyRemoved

  public var label: String {
    switch self {
    case .folderNotFound: "Folder not found"
    case .copyRemoved: "Copy removed"
    }
  }

  public var help: String {
    switch self {
    case .folderNotFound: "Its folder is gone, so this conversation can't resume there"
    case .copyRemoved: "Its own copy was removed, so this conversation can't resume there"
    }
  }
}

/// One saved session in the Agents sheet's Previous sessions.
public struct PreviousSessionRow: Sendable, Equatable, Identifiable {
  public let descriptor: AgentSessionDescriptor
  /// The agent's name, as its header showed it (`AgentName`).
  public let name: String
  /// Where it ran: its folder, home shown as `~`, and the branch of its own copy —
  /// "~/projects/qa-repo · cos/fix".
  public let place: String
  /// Why Relaunch is off; nil when it can run.
  public let unavailable: PreviousSessionUnavailability?

  public var id: UUID { descriptor.id }
}

/// The Agents sheet's Previous sessions (QA 2026-09-30): the shown project's first, then every other
/// project's, each labeled by its folder — two projects with one name read apart — and a session
/// whose folder is gone can't be relaunched. Saved order within each part. A session running now is
/// named as its live agent is (`live`: the running agents' records) — the saved number is only kept
/// for when it runs again.
public struct PreviousSessionsList: Sendable, Equatable {
  public let thisProject: [PreviousSessionRow]
  public let otherProjects: [PreviousSessionRow]

  public init(
    _ descriptors: [AgentSessionDescriptor], projectID: String, home: String, directoryExists: (String) -> Bool,
    live: [AgentSessionRecord] = []
  ) {
    let rows = descriptors.map {
      Self.row($0, liveName: Self.liveAgent(of: $0, among: live)?.name, home: home, directoryExists: directoryExists)
    }
    thisProject = rows.filter { $0.descriptor.project.id == projectID }
    otherProjects = rows.filter { $0.descriptor.project.id != projectID }
  }

  /// The running agent that is this saved session: the same session, or one running its conversation
  /// (the rule of `AgentResumePlanner.isLive`).
  private static func liveAgent(of descriptor: AgentSessionDescriptor, among live: [AgentSessionRecord]) -> AgentSessionRecord? {
    if let same = live.first(where: { $0.id == descriptor.id }) { return same }
    guard let sessionID = descriptor.conversation?.sessionID else { return nil }
    return live.first { $0.conversation?.sessionID == sessionID }
  }

  private static func row(
    _ descriptor: AgentSessionDescriptor, liveName: String?, home: String, directoryExists: (String) -> Bool
  ) -> PreviousSessionRow {
    let folder = AgentLaunchMessage.abbreviatingHome(descriptor.project.url.path, home: home)
    let place = descriptor.worktree.map { "\(folder) · \($0.branch)" } ?? folder
    return PreviousSessionRow(
      descriptor: descriptor, name: liveName ?? AgentName.label(of: descriptor), place: place,
      unavailable: unavailability(of: descriptor, directoryExists: directoryExists))
  }

  private static func unavailability(
    of descriptor: AgentSessionDescriptor, directoryExists: (String) -> Bool
  ) -> PreviousSessionUnavailability? {
    guard let worktree = descriptor.worktree else {
      return directoryExists(descriptor.project.url.path) ? nil : .folderNotFound
    }
    do {
      _ = try AgentResumePlanner.resumeDirectory(
        project: descriptor.project, worktree: worktree, isWorktreeRemoved: descriptor.isWorktreeRemoved,
        directoryExists: directoryExists)
    } catch {
      return .copyRemoved
    }
    // The resume locks the copy with `git worktree lock` run in this folder; without it the lock can't
    // start, and the click could only fail (re-review MED-1).
    return directoryExists(worktree.repositoryToplevel) ? nil : .folderNotFound
  }
}
