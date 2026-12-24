import CommandOSShell
import Foundation
import PlaybookCore
import SessionAllocation
import SessionPaneCore
import XCTest

@testable import ProjectMoveCore

/// The re-key rebuilds some owners' values through their public initializers (`SessionRekey`,
/// `PlaybookRekey`). These counts fail the day an owner gains a stored field, so the rebuild is taught to
/// carry it before a re-key could drop it. And the saved sessions' file name is the App's.
final class OwnerShapeTests: XCTestCase {
  private func fieldCount(_ value: Any) -> Int { Mirror(reflecting: value).children.count }

  func testTheRebuiltTypesHaveTheFieldsTheRebuildCarries() {
    let url = URL(fileURLWithPath: "/private/tmp/p", isDirectory: true)
    let worktree = AgentWorktree(
      path: "/private/tmp/p.worktrees/a", branch: "b", baseCommit: "c", baseBranch: nil, launchDirectory: "/d",
      repositoryToplevel: "/e")
    let descriptor = AgentSessionDescriptor(
      id: UUID(), subscription: .claudePersonal, model: "m", project: ProjectContext(url: url), worktree: worktree)
    let key = PlaybookKey(repository: "/r", projectSubpath: "", id: "i")

    XCTAssertEqual(fieldCount(descriptor), 12, "AgentSessionDescriptor changed: update SessionRekey.rekeyed")
    XCTAssertEqual(fieldCount(worktree), 6, "AgentWorktree changed: update SessionRekey.rekeyed")
    XCTAssertEqual(fieldCount(ProjectContext(url: url)), 2, "ProjectContext changed: update SessionRekey.rekeyed")
    XCTAssertEqual(fieldCount(key), 3, "PlaybookKey changed: update PlaybookRekey.rekeyed")
    XCTAssertEqual(fieldCount(PlaybookStates.empty), 3, "PlaybookStates changed: update PlaybookRekey.rekeyed")
    XCTAssertEqual(
      fieldCount(PlaybookStates.Entry(key: key, record: .discovered)), 2, "PlaybookStates.Entry changed: update PlaybookRekey.rekeyed")
  }

  /// A descriptor with every field set comes back from a re-key with every field but the moved paths.
  func testARekeyedSessionKeepsEveryOtherField() throws {
    let fixture = try MoveFixture()
    defer { fixture.remove() }
    let repo = fixture.oldRoot.path
    let descriptor = fixture.session(project: repo, worktree: fixture.ownCopy("fix-1", repository: repo))
      .markingWorktreeRemoved(at: Date(timeIntervalSince1970: 1_700_000_100))

    let rekeyed = SessionRekey.rekeyed(descriptor, try fixture.move()).descriptor

    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    let old = try XCTUnwrap(try JSONSerialization.jsonObject(with: encoder.encode(descriptor)) as? [String: Any])
    let new = try XCTUnwrap(try JSONSerialization.jsonObject(with: encoder.encode(rekeyed)) as? [String: Any])
    XCTAssertEqual(Set(old.keys), Set(new.keys))
    for field in old.keys where !["project", "worktree"].contains(field) {
      XCTAssertEqual(old[field] as? NSObject, new[field] as? NSObject, field)
    }
    XCTAssertEqual(rekeyed.worktree?.branch, "cos/fix-1")
    XCTAssertEqual(rekeyed.worktree?.baseCommit, MoveFixture.rootCommit)
    XCTAssertEqual(rekeyed.worktree?.baseBranch, "main")
  }

  /// `AgentLauncher.defaultDescriptorStore()` names the file in the App; MV2 hands its data folder here.
  func testTheSavedSessionsFileNameIsTheApps() throws {
    let source = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
      .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
      .appendingPathComponent("App/Sources/Orchestration/AgentLauncher+SavedSessions.swift")
    let text = try String(contentsOf: source, encoding: .utf8)

    XCTAssertTrue(
      text.contains("directory.appendingPathComponent(\"\(ProjectMoveSources.sessionsFileName)\")"),
      "the App's saved sessions file is no longer \(ProjectMoveSources.sessionsFileName)")
  }
}
