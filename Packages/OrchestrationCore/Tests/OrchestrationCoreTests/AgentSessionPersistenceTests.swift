import CommandOSShell
import Foundation
import SessionAllocation
import SessionPaneCore
import XCTest

@testable import OrchestrationCore

/// Saving a launched agent's relaunch intent. The old app code did `(try? load()) ?? []`, then saved —
/// so a corrupt or newer-schema file read as empty and the save overwrote every saved session. These
/// pin the rule: a failed load never leads to a save.
final class AgentSessionPersistenceTests: XCTestCase {
  private let project = ProjectContext(name: "command-os", url: URL(fileURLWithPath: "/private/tmp/command-os"))

  private func makeDescriptor(id: UUID = UUID(), sessionID: String? = nil) -> AgentSessionDescriptor {
    AgentSessionDescriptor(
      id: id, subscription: .claudePersonal, model: "haiku", project: project,
      conversation: AgentConversation(sessionID: sessionID, startedAt: Date(timeIntervalSince1970: 1)))
  }

  private func upsert(
    _ descriptor: AgentSessionDescriptor, replacing: Set<UUID> = [], into existing: [AgentSessionDescriptor]
  ) throws -> [AgentSessionDescriptor]? {
    var saved: [AgentSessionDescriptor]?
    try AgentSessionPersistence.upsert(descriptor, replacing: replacing, load: { existing }, save: { saved = $0 })
    return saved
  }

  func testAppendsANewConversationAfterTheExistingOnes() throws {
    let existing = [makeDescriptor(sessionID: "a"), makeDescriptor(sessionID: "b")]
    let new = makeDescriptor(sessionID: "c")
    XCTAssertEqual(try upsert(new, into: existing), existing + [new])
  }

  func testAppendsANewSessionWithNoConversationIdYet() throws {
    let existing = [makeDescriptor()]
    let new = makeDescriptor()
    XCTAssertEqual(try upsert(new, into: existing), existing + [new])
  }

  // M3: every relaunch used to append another entry for the same conversation.
  func testResumingAConversationReplacesItsSavedEntryInPlace() throws {
    let first = makeDescriptor(sessionID: "c-1")
    let other = makeDescriptor(sessionID: "c-2")
    let resumed = makeDescriptor(sessionID: "c-1")
    XCTAssertEqual(try upsert(resumed, into: [first, other]), [resumed, other])
  }

  func testDuplicateEntriesForTheSameConversationCollapseIntoOne() throws {
    let duplicateA = makeDescriptor(sessionID: "c-1")
    let other = makeDescriptor(sessionID: "c-2")
    let duplicateB = makeDescriptor(sessionID: "c-1")
    let resumed = makeDescriptor(sessionID: "c-1")
    XCTAssertEqual(try upsert(resumed, into: [duplicateA, other, duplicateB]), [resumed, other])
  }

  func testASessionsOwnEntryIsUpdatedById() throws {
    let paneID = UUID()
    let other = makeDescriptor(sessionID: "c-2")
    let unidentified = makeDescriptor(id: paneID)
    let identified = makeDescriptor(id: paneID, sessionID: "found")
    XCTAssertEqual(try upsert(identified, into: [unidentified, other]), [identified, other])
  }

  func testReplacingDropsTheRelaunchedSessionsEntry() throws {
    let old = makeDescriptor()
    let other = makeDescriptor(sessionID: "c-2")
    let new = makeDescriptor(sessionID: "found-at-relaunch")
    XCTAssertEqual(try upsert(new, replacing: [old.id], into: [old, other]), [new, other])
  }

  func testCorruptFileIsNeverOverwritten() {
    var saveCount = 0

    XCTAssertThrowsError(
      try AgentSessionPersistence.upsert(
        makeDescriptor(),
        load: { throw AgentSessionDescriptorStoreError.corruptData("truncated") },
        save: { _ in saveCount += 1 })
    ) { error in
      XCTAssertEqual(error as? AgentSessionDescriptorStoreError, .corruptData("truncated"))
    }
    XCTAssertEqual(saveCount, 0)
  }

  func testNewerSchemaFileIsNeverOverwritten() {
    var saveCount = 0

    XCTAssertThrowsError(
      try AgentSessionPersistence.upsert(
        makeDescriptor(),
        load: { throw AgentSessionDescriptorStoreError.unsupportedSchemaVersion(3) },
        save: { _ in saveCount += 1 }))
    XCTAssertEqual(saveCount, 0)
  }

  func testSaveFailureIsReportedNotSwallowed() {
    struct DiskFull: Error {}

    XCTAssertThrowsError(
      try AgentSessionPersistence.upsert(makeDescriptor(), load: { [] }, save: { _ in throw DiskFull() })
    ) { error in
      XCTAssertTrue(error is DiskFull)
    }
  }

  // A rewrite (conversation found, relaunch in place) must keep every field of the saved entry — never
  // rebuild it from what the caller happens to carry. `model` here stands in for any field the caller's
  // copy lacks or holds differently (a later lane adds fields).
  func testARewriteKeepsEveryFieldOfTheSavedEntry() throws {
    let saved = AgentSessionDescriptor(
      id: UUID(), subscription: .codexPersonal, model: "gpt-saved", project: project,
      conversation: AgentConversation(sessionID: nil, startedAt: Date(timeIntervalSince1970: 1)))
    let found = AgentConversation(sessionID: "found", startedAt: Date(timeIntervalSince1970: 1))
    let callersCopy = AgentSessionDescriptor(
      id: saved.id, subscription: .codexPersonal, model: "rebuilt", project: project, conversation: found)

    XCTAssertEqual(try upsert(callersCopy, into: [saved]), [saved.rewritten(id: saved.id, conversation: found)])
    XCTAssertEqual(try upsert(callersCopy, into: [saved])?.first?.model, "gpt-saved")
  }

  func testARelaunchKeepsEveryFieldOfTheSavedEntryUnderItsNewId() throws {
    let saved = makeDescriptor(sessionID: "c-1")
    let resumed = AgentConversation(sessionID: "c-1", startedAt: Date(timeIntervalSince1970: 99))
    let callersCopy = AgentSessionDescriptor(
      id: UUID(), subscription: .claudePersonal, model: "rebuilt", project: project, conversation: resumed)

    let result = try XCTUnwrap(try upsert(callersCopy, into: [saved]))
    // v5: the caller's agent identity is the relaunch's (its next generation, or a new agent).
    XCTAssertEqual(result, [saved.rewritten(id: callersCopy.id, conversation: resumed).identified(as: callersCopy.agent)])
    XCTAssertEqual(result.first?.model, "haiku")
  }

  /// An Own-copy agent's entry is saved before its number is known, and entries saved before agents
  /// were numbered have none: the first save that knows the number fills it in. A saved number is
  /// never changed — a relaunch that had to take another number keeps the saved one for next time.
  func testAnUpdateFillsInAMissingNameNumberButNeverChangesOne() throws {
    let unnumbered = makeDescriptor(sessionID: "c-1")
    let numbered = AgentSessionDescriptor(
      id: unnumbered.id, subscription: .claudePersonal, model: "haiku", project: project,
      conversation: unnumbered.conversation, nameOrdinal: 2)
    XCTAssertEqual(try upsert(numbered, into: [unnumbered])?.first?.nameOrdinal, 2)

    let renumbered = AgentSessionDescriptor(
      id: UUID(), subscription: .claudePersonal, model: "haiku", project: project,
      conversation: unnumbered.conversation, nameOrdinal: 3)
    XCTAssertEqual(try upsert(renumbered, into: [numbered])?.first?.nameOrdinal, 2)
  }

  func testRewrittenChangesOnlyIdAndConversation() {
    let saved = makeDescriptor(sessionID: "c-1")
    let newID = UUID()
    let conversation = AgentConversation(sessionID: "c-2", startedAt: Date(timeIntervalSince1970: 7))
    XCTAssertEqual(
      saved.rewritten(id: newID, conversation: conversation),
      AgentSessionDescriptor(
        id: newID, subscription: saved.subscription, model: saved.model, project: saved.project,
        conversation: conversation, agentID: saved.agentID))
  }

  /// Round trip through the real store file: save, rewrite in place, load back — every field intact.
  func testARewriteRoundTripsThroughTheSavedSessionsFile() throws {
    let file = URL(fileURLWithPath: "/private/tmp/agent-sessions-\(UUID().uuidString).json")
    defer { try? FileManager.default.removeItem(at: file) }
    let store = AgentSessionDescriptorStore(fileURL: file)
    let saved = AgentSessionDescriptor(
      id: UUID(), subscription: .codexPersonal, model: "gpt-saved", project: project,
      conversation: AgentConversation(sessionID: nil, startedAt: Date(timeIntervalSince1970: 1)))
    let other = makeDescriptor(sessionID: "c-2")
    try store.save([saved, other])
    let found = AgentConversation(sessionID: "found", startedAt: Date(timeIntervalSince1970: 1))

    try AgentSessionPersistence.upsert(
      AgentSessionDescriptor(id: saved.id, subscription: .codexPersonal, model: "rebuilt", project: project, conversation: found),
      load: store.load, save: store.save)

    XCTAssertEqual(try store.load(), [saved.rewritten(id: saved.id, conversation: found), other])
  }

  /// Relaunch path, through the real store file: the relaunched session's saved entry moves to the new
  /// id and conversation with every other field intact — here `subscription`, which the caller's copy
  /// holds differently.
  func testARelaunchRoundTripsThroughTheSavedSessionsFileKeepingEveryField() throws {
    let file = URL(fileURLWithPath: "/private/tmp/agent-sessions-\(UUID().uuidString).json")
    defer { try? FileManager.default.removeItem(at: file) }
    let store = AgentSessionDescriptorStore(fileURL: file)
    let saved = AgentSessionDescriptor(
      id: UUID(), subscription: .codexPersonal, model: "gpt-saved", project: project,
      conversation: AgentConversation(sessionID: "x-1", startedAt: Date(timeIntervalSince1970: 1)))
    try store.save([saved])
    let resumed = AgentConversation(sessionID: "x-1", startedAt: Date(timeIntervalSince1970: 50))
    let callersCopy = AgentSessionDescriptor(
      id: UUID(), subscription: .claudePersonal, model: "rebuilt", project: project, conversation: resumed)

    try AgentSessionPersistence.upsert(callersCopy, replacing: [saved.id], load: store.load, save: store.save)

    let loaded = try store.load()
    XCTAssertEqual(loaded, [saved.rewritten(id: callersCopy.id, conversation: resumed).identified(as: callersCopy.agent)])
    XCTAssertEqual(loaded.first?.subscription, .codexPersonal)
  }

  // MARK: remove — forgetting the record of an Own copy that was rolled back

  func testRemoveDropsOnlyThatSession() throws {
    let kept = makeDescriptor(sessionID: "a")
    let dropped = makeDescriptor()
    var saved: [AgentSessionDescriptor]?
    try AgentSessionPersistence.remove(dropped.id, load: { [kept, dropped] }, save: { saved = $0 })
    XCTAssertEqual(saved, [kept])
  }

  func testRemovingAnUnknownSessionSavesNothing() throws {
    var didSave = false
    try AgentSessionPersistence.remove(UUID(), load: { [self.makeDescriptor()] }, save: { _ in didSave = true })
    XCTAssertFalse(didSave)
  }

  func testRemoveNeverSavesOverAnUnreadableFile() {
    var didSave = false
    XCTAssertThrowsError(
      try AgentSessionPersistence.remove(
        UUID(), load: { throw AgentSessionDescriptorStoreError.unsupportedSchemaVersion(4) },
        save: { _ in didSave = true }))
    XCTAssertFalse(didSave)
  }

  // MARK: Own copy removed

  private func withCopy(_ id: UUID = UUID()) -> AgentSessionDescriptor {
    AgentSessionDescriptor(
      id: id, subscription: .claudePersonal, model: "haiku", project: project,
      worktree: AgentWorktree(
        path: "/private/tmp/command-os.worktrees/fix", branch: "cos/fix", baseCommit: "abc", baseBranch: "main",
        launchDirectory: "/private/tmp/command-os.worktrees/fix", repositoryToplevel: "/private/tmp/command-os"))
  }

  func testMarksOnlyTheNamedSessionsThatHaveACopy() throws {
    let copy = withCopy()
    let other = withCopy()
    let plain = makeDescriptor()
    let date = Date(timeIntervalSince1970: 5)
    var saved: [AgentSessionDescriptor]?
    try AgentSessionPersistence.markWorktreeRemoved(
      [copy.id, plain.id], at: date, load: { [copy, other, plain] }, save: { saved = $0 })
    XCTAssertEqual(saved, [copy.markingWorktreeRemoved(at: date), other, plain])
  }

  func testMarkingNeverOverwritesAnUnreadableFile() {
    var didSave = false
    XCTAssertThrowsError(
      try AgentSessionPersistence.markWorktreeRemoved(
        [UUID()], at: Date(), load: { throw AgentSessionDescriptorStoreError.corruptData("bad") },
        save: { _ in didSave = true }))
    XCTAssertFalse(didSave)
  }
}
