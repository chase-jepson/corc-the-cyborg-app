import CommandOSShell
import Foundation
import SessionAllocation
import SessionPaneCore
import XCTest

@testable import OrchestrationCore

/// QA 2026-09-30: the Agents sheet's Previous sessions listed every project's sessions, each labeled
/// by project name only — two different "qa-repo" projects read the same — and offered Relaunch for
/// sessions whose folder was gone.
final class PreviousSessionsListTests: XCTestCase {
  private let home = "/private/tmp/fixture-home"
  private let mine = ProjectContext(name: "qa-repo", url: URL(fileURLWithPath: "/private/tmp/fixture-home/qa/2026-09-30/qa-repo"))
  private let sameName = ProjectContext(name: "qa-repo", url: URL(fileURLWithPath: "/private/tmp/qa-2026-09-29/qa-repo"))
  private let other = ProjectContext(name: "api", url: URL(fileURLWithPath: "/private/tmp/fixture-home/projects/api"))
  private let copy = AgentWorktree(
    path: "/private/tmp/fixture-home/qa/2026-09-30/qa-repo.worktrees/fix", branch: "cos/fix", baseCommit: "abc",
    baseBranch: "main", launchDirectory: "/private/tmp/fixture-home/qa/2026-09-30/qa-repo.worktrees/fix",
    repositoryToplevel: "/private/tmp/fixture-home/qa/2026-09-30/qa-repo")

  private func saved(
    _ project: ProjectContext, worktree: AgentWorktree? = nil, removed: Bool = false, ordinal: Int? = nil
  ) -> AgentSessionDescriptor {
    let descriptor = AgentSessionDescriptor(
      id: UUID(), subscription: .claudePersonal, model: "opus", project: project, worktree: worktree,
      nameOrdinal: ordinal)
    return removed ? descriptor.markingWorktreeRemoved(at: Date(timeIntervalSince1970: 1)) : descriptor
  }

  private func list(
    _ descriptors: [AgentSessionDescriptor], existing: Set<String>? = nil
  ) -> PreviousSessionsList {
    PreviousSessionsList(
      descriptors, projectID: mine.id, home: home, directoryExists: { existing?.contains($0) ?? true })
  }

  func testThisProjectsSessionsComeFirstThenEveryOtherProjects() {
    let (a, b, c, d) = (saved(other), saved(mine), saved(sameName), saved(mine))
    let sessions = list([a, b, c, d])
    XCTAssertEqual(sessions.thisProject.map(\.id), [b.id, d.id])
    XCTAssertEqual(sessions.otherProjects.map(\.id), [a.id, c.id])
  }

  /// Two projects named "qa-repo" are told apart by their folder, shown with ~ for home.
  func testEachSessionIsLabeledByItsFolderPath() {
    let sessions = list([saved(mine), saved(sameName), saved(mine, worktree: copy)])
    XCTAssertEqual(sessions.thisProject.map(\.place), ["~/qa/2026-09-30/qa-repo", "~/qa/2026-09-30/qa-repo · cos/fix"])
    XCTAssertEqual(sessions.otherProjects.map(\.place), ["/private/tmp/qa-2026-09-29/qa-repo"])
  }

  func testEachSessionIsNamedAsItsAgentWas() {
    XCTAssertEqual(list([saved(mine, ordinal: 2)]).thisProject.first?.name, "claude·personal·opus 2")
  }

  func testASessionWhoseFolderIsGoneCannotRelaunch() {
    let gone = saved(sameName)
    let sessions = list([gone, saved(mine)], existing: [mine.url.path])
    XCTAssertEqual(sessions.otherProjects.first?.unavailable, .folderNotFound)
    XCTAssertNil(sessions.thisProject.first?.unavailable)
  }

  /// An Own-copy session resumes in its copy: a copy that is gone or removed can't relaunch.
  func testAnOwnCopySessionDependsOnItsCopy() {
    let inCopy = saved(mine, worktree: copy)
    XCTAssertNil(
      list([inCopy], existing: [copy.launchDirectory, copy.repositoryToplevel]).thisProject.first?.unavailable)
    XCTAssertEqual(list([inCopy], existing: [mine.url.path]).thisProject.first?.unavailable, .copyRemoved)
    XCTAssertEqual(list([saved(mine, worktree: copy, removed: true)]).thisProject.first?.unavailable, .copyRemoved)
  }

  /// ⟲ Re-review MED-1: the resume first locks the copy with git, run in its repository's folder. With
  /// that folder gone, the click could only fail, so the row is Folder not found, like a session that
  /// ran in the project folder — in this project or another.
  func testAnOwnCopySessionNeedsItsRepositoryFolderToo() {
    let sessions = list([saved(mine, worktree: copy), saved(other)], existing: [copy.launchDirectory, other.url.path])
    XCTAssertEqual(sessions.thisProject.first?.unavailable, .folderNotFound)
    XCTAssertNil(sessions.otherProjects.first?.unavailable)
  }

  /// ⟲ Review-nitssessions X4: the check is the copy's repository folder, not the project folder. A
  /// project opened inside a linked worktree has a different folder than the repository its copies
  /// belong to: the row follows the repository folder either way.
  func testAnOwnCopySessionChecksTheRepositoryFolderNotTheProjectFolder() {
    let linked = ProjectContext(
      name: "qa-repo-linked", url: URL(fileURLWithPath: "/private/tmp/fixture-home/qa/2026-09-30/qa-repo-linked"))
    XCTAssertNotEqual(linked.url.path, copy.repositoryToplevel)
    let inCopy = AgentSessionDescriptor(
      id: UUID(), subscription: .claudePersonal, model: "opus", project: linked, worktree: copy, nameOrdinal: nil)
    func unavailable(existing: Set<String>) -> PreviousSessionUnavailability? {
      PreviousSessionsList([inCopy], projectID: linked.id, home: home, directoryExists: { existing.contains($0) })
        .thisProject.first?.unavailable
    }

    XCTAssertEqual(
      unavailable(existing: [linked.url.path, copy.launchDirectory]), .folderNotFound,
      "the project folder is there, the repository folder is not")
    XCTAssertNil(
      unavailable(existing: [copy.repositoryToplevel, copy.launchDirectory]),
      "the repository folder is there; the project folder is not what the lock needs")
  }

  func testTheReasonsReadPlainly() {
    XCTAssertEqual(PreviousSessionUnavailability.folderNotFound.label, "Folder not found")
    XCTAssertEqual(PreviousSessionUnavailability.copyRemoved.label, "Copy removed")
  }

  /// Review 2026-09-30: a session running right now shows the name its header shows — the live
  /// agent's number, which may differ from the saved one when that number was taken at relaunch.
  func testARunningSessionIsNamedAsItsLiveAgent() {
    let conversation = AgentConversation(sessionID: "c-1", startedAt: Date(timeIntervalSince1970: 1))
    let savedEntry = AgentSessionDescriptor(
      id: UUID(), subscription: .claudePersonal, model: "opus", project: mine, conversation: conversation,
      nameOrdinal: 1)
    let resumed = AgentSessionRecord(
      id: UUID(), subscription: .claudePersonal, model: "opus", project: mine, conversation: conversation,
      nameOrdinal: 3)
    let byID = AgentSessionRecord(id: savedEntry.id, subscription: .claudePersonal, model: "opus", project: mine, nameOrdinal: 2)
    func name(live: [AgentSessionRecord]) -> String? {
      PreviousSessionsList([savedEntry], projectID: mine.id, home: home, directoryExists: { _ in true }, live: live)
        .thisProject.first?.name
    }
    XCTAssertEqual(name(live: [resumed]), "claude·personal·opus 3")
    XCTAssertEqual(name(live: [byID]), "claude·personal·opus 2")
    XCTAssertEqual(name(live: []), "claude·personal·opus", "not running: the saved number")
  }
}
