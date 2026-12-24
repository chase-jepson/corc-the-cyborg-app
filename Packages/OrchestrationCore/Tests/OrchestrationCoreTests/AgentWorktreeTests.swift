import CommandOSShell
import Foundation
import SessionAllocation
import SessionPaneCore
import XCTest

@testable import OrchestrationCore

/// Plan S1.6: an Own-copy agent is recorded, saved, resumed, and matched in its own copy — never the
/// main folder — and "another agent is live in this folder" compares real paths.
final class AgentWorktreeTests: XCTestCase {
  private let project = ProjectContext(name: "demo", url: URL(fileURLWithPath: "/private/tmp/demo"))
  private let worktree = AgentWorktree(
    path: "/private/tmp/demo.worktrees/fix-login", branch: "cos/fix-login",
    baseCommit: "1503a98c812d02e65daf37e8528e9f5050646efe", baseBranch: "main",
    launchDirectory: "/private/tmp/demo.worktrees/fix-login", repositoryToplevel: "/private/tmp/demo")

  private func record(
    id: UUID = UUID(), worktree: AgentWorktree?, conversation: AgentConversation? = nil
  ) -> AgentSessionRecord {
    AgentSessionRecord(
      id: id, subscription: .codexPersonal, model: "gpt-5.5", project: project,
      conversation: conversation ?? AgentConversation(sessionID: nil, startedAt: Date(timeIntervalSince1970: 1_000)),
      worktree: worktree)
  }

  // MARK: Record → descriptor (every write path)

  func testRecordLaunchDirectoryIsInsideItsCopy() {
    XCTAssertEqual(record(worktree: worktree).launchDirectory, worktree.launchDirectory)
    XCTAssertEqual(record(worktree: nil).launchDirectory, "/private/tmp/demo")
  }

  func testDescriptorOfARecordCarriesTheWorktree() {
    XCTAssertEqual(record(worktree: worktree).descriptor.worktree, worktree)
  }

  /// The live Codex id capture: the tracker binds the id, and the saved entry is built from the
  /// bound record — the copy must still be on it.
  func testCodexCaptureKeepsTheWorktreeThroughTrackerAndDescriptor() {
    let tracker = AgentSessionTracker()
    let id = UUID()
    tracker.record(record(id: id, worktree: worktree))
    let bound = tracker.bindConversation(id, sessionID: "019a0000-0000-7000-8000-000000000001")
    XCTAssertEqual(bound?.worktree, worktree)
    XCTAssertEqual(bound?.descriptor.worktree, worktree)
    XCTAssertEqual(bound?.descriptor.conversation?.sessionID, "019a0000-0000-7000-8000-000000000001")
  }

  /// The relaunch update-in-place: the saved entry is rewritten, keeping its copy, even when the new
  /// descriptor handed in has none.
  func testRelaunchUpsertKeepsTheSavedWorktree() throws {
    let saved = record(worktree: worktree).descriptor
    let relaunched = AgentSessionDescriptor(
      id: UUID(), subscription: .codexPersonal, model: "gpt-5.5", project: project,
      conversation: AgentConversation(sessionID: "c-1", startedAt: Date(timeIntervalSince1970: 2_000)))
    var written: [AgentSessionDescriptor] = []
    try AgentSessionPersistence.upsert(
      relaunched, replacing: [saved.id], load: { [saved] }, save: { written = $0 })
    XCTAssertEqual(written.map(\.worktree), [worktree])
    XCTAssertEqual(written.map(\.id), [relaunched.id])
  }

  func testCaptureAndRelaunchRoundTripThroughTheSavedSessionsFile() throws {
    let file = URL(fileURLWithPath: "/private/tmp/agent-worktree-tests-\(UUID().uuidString).json")
    defer { try? FileManager.default.removeItem(at: file) }
    let store = AgentSessionDescriptorStore(fileURL: file)
    let tracker = AgentSessionTracker()
    let id = UUID()
    tracker.record(record(id: id, worktree: worktree))
    try AgentSessionPersistence.upsert(tracker.record(for: id)!.descriptor, load: store.load, save: store.save)
    let bound = tracker.bindConversation(id, sessionID: "c-1")!
    try AgentSessionPersistence.upsert(bound.descriptor, load: store.load, save: store.save)
    let relaunched = AgentSessionRecord(
      id: UUID(), subscription: bound.subscription, model: bound.model, project: bound.project,
      conversation: AgentConversation(sessionID: "c-1", startedAt: Date()), worktree: bound.worktree)
    try AgentSessionPersistence.upsert(relaunched.descriptor, replacing: [id], load: store.load, save: store.save)

    let loaded = try store.load()
    XCTAssertEqual(loaded.count, 1)
    XCTAssertEqual(loaded.first?.id, relaunched.id)
    XCTAssertEqual(loaded.first?.worktree, worktree)
  }

  /// A file a newer build wrote is never overwritten by a save through the real store.
  func testANewerSchemaFileIsNeverOverwritten() throws {
    let file = URL(fileURLWithPath: "/private/tmp/agent-worktree-tests-\(UUID().uuidString).json")
    defer { try? FileManager.default.removeItem(at: file) }
    let newer = Data(#"{"schemaVersion": 4, "descriptors": [{"future": true}]}"#.utf8)
    try newer.write(to: file)
    let store = AgentSessionDescriptorStore(fileURL: file)
    XCTAssertThrowsError(
      try AgentSessionPersistence.upsert(record(worktree: worktree).descriptor, load: store.load, save: store.save))
    XCTAssertEqual(try Data(contentsOf: file), newer)
  }

  // MARK: Resume folder

  func testResumeRunsInsideTheCopy() throws {
    let directory = try AgentResumePlanner.resumeDirectory(
      project: project, worktree: worktree, directoryExists: { _ in true })
    XCTAssertEqual(directory, worktree.launchDirectory)
  }

  func testResumeWithoutACopyRunsInTheProjectFolder() throws {
    let directory = try AgentResumePlanner.resumeDirectory(
      project: project, worktree: nil, directoryExists: { _ in true })
    XCTAssertEqual(directory, "/private/tmp/demo")
  }

  /// Never falls back to the main folder when the copy is gone.
  func testMissingCopyIsRefusedNotResumedInTheMainFolder() {
    XCTAssertThrowsError(
      try AgentResumePlanner.resumeDirectory(
        project: project, worktree: worktree, directoryExists: { $0 == "/private/tmp/demo" })
    ) { error in
      XCTAssertEqual(error as? AgentResumeError, .worktreeMissing(branch: "cos/fix-login"))
    }
    let message = AgentLaunchMessage.text(for: AgentResumeError.worktreeMissing(branch: "cos/fix-login"))
    XCTAssertTrue(message.contains("cos/fix-login"), message)
    XCTAssertTrue(message.contains("won't resume it in your main folder"), message)
  }

  /// ⟲ A removed copy is refused plainly, even when a folder exists at its path again.
  func testRemovedCopyIsRefusedEvenIfItsFolderExists() {
    XCTAssertThrowsError(
      try AgentResumePlanner.resumeDirectory(
        project: project, worktree: worktree, isWorktreeRemoved: true, directoryExists: { _ in true })
    ) { error in
      XCTAssertEqual(error as? AgentResumeError, .worktreeRemoved(branch: "cos/fix-login"))
    }
    let message = AgentLaunchMessage.text(for: AgentResumeError.worktreeRemoved(branch: "cos/fix-login"))
    XCTAssertTrue(message.contains("was removed"), message)
  }

  // MARK: Codex match in the copy

  private func meta(_ id: String, cwd: String) -> CodexSessionMeta {
    CodexSessionMeta(
      id: id, cwd: cwd, startedAt: Date(timeIntervalSince1970: 1_010), source: "cli", threadSource: "user")
  }

  /// A claim source is the folder the session RUNS in: an unidentified Own-copy Codex session
  /// competes for conversations in its copy, not in the main folder.
  func testClaimSourceOfAnOwnCopyRecordIsItsCopy() {
    XCTAssertEqual(
      CodexClaimSource(record: record(worktree: worktree), endedAt: nil).projectDirectory, worktree.launchDirectory)
  }

  func testCodexResumeInTheCopyFindsTheCopysConversationNotTheMainFolders() throws {
    let directory = try AgentResumePlanner.resumeDirectory(
      project: project, worktree: worktree, directoryExists: { _ in true })
    let sessionID = try AgentResumePlanner().resumeSessionID(
      provider: .codex, conversation: AgentConversation(sessionID: nil, startedAt: Date(timeIntervalSince1970: 1_000)),
      projectDirectory: directory, endedAt: Date(timeIntervalSince1970: 2_000), liveConversationIDs: [],
      claudeTranscriptExists: { _ in false }, codexClaims: { .empty },
      codexMetas: { [self.meta("main", cwd: "/private/tmp/demo"), self.meta("copy", cwd: self.worktree.launchDirectory)] })
    XCTAssertEqual(sessionID, "copy")
  }

  // MARK: Messages

  func testOwnCopyErrorsHavePlainMessages() {
    let unreadable = AgentLaunchMessage.text(
      for: OwnCopyLaunchError.savedSessionsUnreadable(AgentSessionDescriptorStoreError.unsupportedSchemaVersion(4)),
      savedSessionsFile: "~/sessions.json")
    XCTAssertTrue(unreadable.hasPrefix("Own copy records the copy in the saved sessions file"), unreadable)
    XCTAssertTrue(unreadable.contains("newer version of Corc"), unreadable)
    let kept = AgentLaunchMessage.text(
      for: OwnCopyLaunchError.failedLeavingCopy(
        path: worktree.path, cause: SessionLauncherError.executableNotFoundOnPath("codex")))
    XCTAssertTrue(kept.contains("Couldn't find \"codex\""), kept)
    XCTAssertTrue(kept.contains("was kept"), kept)
  }
}

/// P1/P7: is another agent already working in this folder? Real folders under /private/tmp.
final class WorkspaceOverlapTests: XCTestCase {
  /// QA 2026-09-30: the warning said "working" while the other agent sat idle, Waiting on Chase. It
  /// asks whenever another agent is open there, busy or not.
  func testTheWarningSaysAnotherAgentIsOpenNotWorking() {
    XCTAssertEqual(WorkspaceOverlap.warningTitle, "Another agent is already open in this folder")
    XCTAssertEqual(WorkspaceOverlap.warningMessage, "Two agents in one folder can overwrite each other's changes.")
    XCTAssertEqual(WorkspaceOverlap.useOwnCopyTitle, "Use Own Copy")
    XCTAssertEqual(WorkspaceOverlap.launchInFolderAnywayTitle, "Launch in Your Folder Anyway")
  }

  private var root: String!

  override func setUpWithError() throws {
    root = "/private/tmp/workspace-overlap-\(UUID().uuidString)"
    for folder in ["/Repo/apps/web", "/Repo.worktrees/fix"] {
      try FileManager.default.createDirectory(atPath: root + folder, withIntermediateDirectories: true)
    }
  }

  override func tearDown() {
    try? FileManager.default.removeItem(atPath: root)
    super.tearDown()
  }

  func testSameFolderIsOccupied() {
    XCTAssertTrue(WorkspaceOverlap.isOccupied(root + "/Repo", byAnyOf: [root + "/Repo"]))
  }

  func testNoLiveAgentsMeansFree() {
    XCTAssertFalse(WorkspaceOverlap.isOccupied(root + "/Repo", byAnyOf: []))
  }

  func testAnAgentInASubfolderOrParentOccupiesTheFolder() {
    XCTAssertTrue(WorkspaceOverlap.isOccupied(root + "/Repo", byAnyOf: [root + "/Repo/apps/web"]))
    XCTAssertTrue(WorkspaceOverlap.isOccupied(root + "/Repo/apps/web", byAnyOf: [root + "/Repo"]))
  }

  /// `Repo.worktrees/fix` starts with the characters `Repo` but is a different folder: Own-copy
  /// agents never occupy the main folder.
  func testAnAgentInItsOwnCopyDoesNotOccupyTheMainFolder() {
    XCTAssertFalse(WorkspaceOverlap.isOccupied(root + "/Repo", byAnyOf: [root + "/Repo.worktrees/fix"]))
  }

  func testSymlinkedSpellingIsTheSameFolder() {
    let viaTmp = root.replacingOccurrences(of: "/private/tmp/", with: "/tmp/")
    XCTAssertTrue(WorkspaceOverlap.isOccupied(viaTmp + "/Repo", byAnyOf: [root + "/Repo"]))
  }

  func testWrongCaseSpellingIsTheSameFolderOnACaseInsensitiveDisk() throws {
    try XCTSkipUnless(FileManager.default.fileExists(atPath: root + "/repo"), "case-sensitive volume")
    XCTAssertTrue(WorkspaceOverlap.isOccupied(root + "/repo", byAnyOf: [root + "/Repo"]))
  }
}
