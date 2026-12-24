import AgentSignalsCore
import AgentStateCore
import CommandOSShell
import Foundation
import SessionAllocation
import SessionPaneCore
import XCTest

@testable import OrchestrationCore

/// #86 I8: the saved limit waits — which pane takes one back, when one is saved or dropped, and the file (0600, whole, fails closed).
final class LimitWatchWaitsTests: XCTestCase {
  private let project = ProjectContext(name: "corc", url: URL(fileURLWithPath: "/private/tmp/corc-i8-project"))
  private let agent = AgentID(UUID())
  private let now = LimitWatchHarness.hitAt

  /// A Codex wait carried by a real watch: hit at 3:05 PM, reset 3:10 PM.
  private func carried() throws -> LimitWatchCarriedWait {
    let pane = LimitWatchHarness(.codexPersonal)
    pane.codexWritesEnabled = true
    pane.ranOneTurn()
    pane.hitsTheLimit()
    return try XCTUnwrap(pane.watch.carriedWait)
  }

  private func record(
    agent: AgentID? = nil, conversation: String? = "thread-1", subscription: Subscription = .codexPersonal, resumes: Bool = true
  ) -> AgentSessionRecord {
    AgentSessionRecord(
      id: UUID(), subscription: subscription, model: "gpt-6-sol", project: project,
      conversation: AgentConversation(sessionID: conversation, startedAt: now),
      agent: AgentRef(agentID: agent ?? self.agent, generation: Generation(rawValue: 2)!), resumesConversation: resumes)
  }

  private func waits(saving wait: LimitWatchCarriedWait, for record: AgentSessionRecord) throws -> LimitWatchWaits {
    let conversation = try XCTUnwrap(LimitWatchConversation(record))
    return try XCTUnwrap(LimitWatchWaits(now: now).noting(wait, of: conversation, state: .limitBlocked(wait.hit), at: now))
  }

  // MARK: Who takes a wait back

  /// ⟲ A relaunch of the same agent, conversation and account takes the wait back.
  func testARelaunchOfTheSameConversationTakesTheWaitBack() throws {
    let wait = try carried()
    let saved = try waits(saving: wait, for: record(resumes: false))
    XCTAssertEqual(saved.adoptable(for: record()), wait)
  }

  /// The collection was loaded while the wait was live. It may age past expiry in memory before the next relaunch;
  /// adoption must still carry its guards, even if a later save gave it a recent savedAt.
  func testAnInMemoryExpiredWaitIsStillAdoptableUntilPruned() throws {
    let wait = try carried()
    let expiry = try XCTUnwrap(wait.hit.resetsAt).addingTimeInterval(LimitWatchWaits.keptPastReset)
    let conversation = try XCTUnwrap(LimitWatchConversation(record()))
    let entry = LimitWatchSavedWait(conversation: conversation, wait: wait, savedAt: expiry.addingTimeInterval(-60))
    let openWaits = LimitWatchWaits([entry], now: expiry.addingTimeInterval(-1))
    XCTAssertEqual(openWaits.adoptable(for: record()), wait)
    XCTAssertEqual(openWaits.pruned(now: expiry)?.isEmpty, true)
    XCTAssertEqual(openWaits.adoptable(for: record()), wait, "pruning is not run just by the passage of time")
  }

  /// ⟲ M1: another conversation of the same agent — a rotation's fresh one — takes nothing.
  func testAnotherConversationHolds() throws {
    let saved = try waits(saving: carried(), for: record())
    XCTAssertNil(saved.adoptable(for: record(conversation: "thread-2")))
  }

  /// ⟲ Another agent on the same conversation id (History's Resume is a new agent) takes nothing.
  func testAnotherAgentHolds() throws {
    let saved = try waits(saving: carried(), for: record())
    XCTAssertNil(saved.adoptable(for: record(agent: AgentID(UUID()))))
  }

  /// ⟲ Another account takes nothing.
  func testAnotherAccountHolds() throws {
    let saved = try waits(saving: carried(), for: record())
    XCTAssertNil(saved.adoptable(for: record(subscription: .codexWork)))
  }

  /// ⟲ A pane whose CLI did not resume a conversation (a fresh launch) takes nothing, and neither does one with no conversation id.
  func testOnlyARelaunchTakesAWaitBack() throws {
    let saved = try waits(saving: carried(), for: record())
    XCTAssertNil(saved.adoptable(for: record(resumes: false)))
    XCTAssertNil(saved.adoptable(for: record(conversation: nil)))
    XCTAssertNil(LimitWatchConversation(record(conversation: nil)))
  }

  // MARK: When a wait is saved and dropped

  /// ⟲ M4: an exit changes nothing — the wait the watch let go of at the exit stays saved for the relaunch.
  func testTheSavedWaitSurvivesTheExit() throws {
    let saved = try waits(saving: carried(), for: record())
    let conversation = try XCTUnwrap(LimitWatchConversation(record()))
    XCTAssertNil(saved.noting(nil, of: conversation, state: .exited, at: now), "an exit drops nothing")
    XCTAssertNotNil(saved.adoptable(for: record()))
  }

  /// ⟲ M5: a typed "continue" planned ends the wait in a running pane: the saved one goes, so no relaunch types it again.
  func testTheSavedWaitIsClearedAfterTheTypedContinue() throws {
    let pane = LimitWatchHarness(.codexPersonal)
    pane.codexWritesEnabled = true
    pane.ranOneTurn()
    pane.hitsTheLimit()
    let conversation = try XCTUnwrap(LimitWatchConversation(record()))
    var saved = try XCTUnwrap(LimitWatchWaits(now: now).noting(pane.watch.carriedWait, of: conversation, state: pane.machine.state, at: now))
    pane.tick(at: LimitWatchHarness.resetAt.addingTimeInterval(60))
    XCTAssertEqual(pane.typedContinues, 1)
    XCTAssertNil(pane.watch.carriedWait)
    saved = try XCTUnwrap(saved.noting(pane.watch.carriedWait, of: conversation, state: pane.machine.state, at: pane.now))
    XCTAssertTrue(saved.isEmpty)
    XCTAssertNil(saved.adoptable(for: record()))
  }

  /// ⟲ The same wait saved again changes nothing (no write); a changed one replaces it, one per conversation.
  func testOneWaitPerConversationAndNoWriteWithoutAChange() throws {
    let wait = try carried()
    let conversation = try XCTUnwrap(LimitWatchConversation(record()))
    let saved = try waits(saving: wait, for: record())
    XCTAssertNil(saved.noting(wait, of: conversation, state: .limitBlocked(wait.hit), at: now))
    let pane = LimitWatchHarness(.codexPersonal)
    pane.ranOneTurn()
    pane.hitsTheLimit(resetsAt: LimitWatchHarness.resetAt.addingTimeInterval(3_600))
    let other = try XCTUnwrap(pane.watch.carriedWait)
    let replaced = try XCTUnwrap(saved.noting(other, of: conversation, state: .limitBlocked(other.hit), at: now))
    XCTAssertEqual(replaced.entries.count, 1)
    XCTAssertEqual(replaced.adoptable(for: record()), other)
  }

  /// ⟲ A wait goes a day after its reset; at most 32 are kept, the newest.
  func testOldWaitsAgeOutAndTheNewestAreKept() throws {
    let wait = try carried()
    let saved = try waits(saving: wait, for: record())
    let dayAfter = LimitWatchHarness.resetAt.addingTimeInterval(LimitWatchWaits.keptPastReset)
    XCTAssertNil(saved.pruned(now: dayAfter.addingTimeInterval(-1)))
    XCTAssertEqual(saved.pruned(now: dayAfter)?.isEmpty, true)
    XCTAssertTrue(LimitWatchWaits(saved.entries, now: dayAfter).isEmpty, "an expired wait is not loaded either")
    let many = (0..<40).map { index in
      LimitWatchSavedWait(
        conversation: LimitWatchConversation(agentID: agent, conversationID: "thread-\(index)", subscription: .codexPersonal),
        wait: wait, savedAt: now.addingTimeInterval(Double(index)))
    }
    let kept = LimitWatchWaits(many, now: now)
    XCTAssertEqual(kept.entries.count, LimitWatchWaits.maximumCount)
    XCTAssertEqual(kept.entries.first?.conversation.conversationID, "thread-8")
    XCTAssertEqual(kept.entries.last?.conversation.conversationID, "thread-39")
  }

  // MARK: The file

  private func folder() throws -> URL {
    let folder = URL(fileURLWithPath: "/private/tmp/corc-i8-waits-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
    return folder
  }

  /// ⟲ Saved and loaded back whole.
  func testASavedWaitRoundTrips() throws {
    let store = LimitWatchWaitStore(folder: try folder())
    let saved = try waits(saving: carried(), for: record())
    try store.save(saved)
    XCTAssertTrue(String(decoding: try Data(contentsOf: store.fileURL), as: UTF8.self).contains(#""schemaVersion":1"#))
    let loaded = store.load(now: now)
    XCTAssertNil(loaded.problem)
    XCTAssertTrue(loaded.mayOverwrite)
    XCTAssertEqual(loaded.waits, saved)
    XCTAssertNotNil(loaded.waits.adoptable(for: record()))
  }

  /// ⟲ M8: owner-only: 0600, and no temporary file left beside it.
  func testTheFileIs0600() throws {
    let folder = try folder()
    let store = LimitWatchWaitStore(folder: folder)
    try store.save(waits(saving: carried(), for: record()))
    let attributes = try FileManager.default.attributesOfItem(atPath: store.fileURL.path)
    XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, 0o600)
    XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), [LimitWatchWaitStore.fileName])
  }

  /// ⟲ No file: no waits, and no problem to log.
  func testAMissingFileLoadsNoWaits() throws {
    let loaded = LimitWatchWaitStore(folder: try folder()).load(now: now)
    XCTAssertTrue(loaded.waits.isEmpty)
    XCTAssertNil(loaded.problem)
    XCTAssertTrue(loaded.mayOverwrite)
  }

  /// ⟲ M7: a corrupt file loads as no waits — nothing is taken back, so nothing types — with a reason, and never throws.
  func testACorruptFileLoadsNoWaitsAndHolds() throws {
    let store = LimitWatchWaitStore(folder: try folder())
    for bytes in ["", "{", "[]", #"{"schemaVersion":1,"waits":[{"conversation":7}]}"#, "\u{0}\u{1}"] {
      try Data(bytes.utf8).write(to: store.fileURL)
      let loaded = store.load(now: now)
      XCTAssertTrue(loaded.waits.isEmpty, bytes)
      XCTAssertNotNil(loaded.problem, bytes)
      XCTAssertTrue(loaded.mayOverwrite, bytes)
    }
  }

  /// ⟲ A newer Corc's file: no waits, and this build never writes over it.
  func testANewerSchemaIsNotOverwritten() throws {
    let store = LimitWatchWaitStore(folder: try folder())
    try Data(#"{"schemaVersion":3,"waits":[]}"#.utf8).write(to: store.fileURL)
    let loaded = store.load(now: now)
    XCTAssertTrue(loaded.waits.isEmpty)
    XCTAssertFalse(loaded.mayOverwrite)
  }

  /// A version-two file missing its receipt field cannot silently be interpreted as empty proof.
  func testAnIncompleteReceiptFileIsNotReadAsValid() throws {
    let store = LimitWatchWaitStore(folder: try folder())
    let bytes = Data(#"{"schemaVersion":2,"waits":[]}"#.utf8)
    try bytes.write(to: store.fileURL)
    let loaded = store.load(now: now)
    XCTAssertNotNil(loaded.problem)
    XCTAssertTrue(loaded.waits.spentResets.isEmpty)
    XCTAssertFalse(loaded.mayOverwrite)
    XCTAssertEqual(try Data(contentsOf: store.fileURL), bytes)
  }

  func testVersionTwoReceiptFileLoads() throws {
    let store = LimitWatchWaitStore(folder: try folder())
    let data = Data(#"{"schemaVersion":2,"waits":[],"spentResets":[{"conversation":{"agentID":"00000000-0000-0000-0000-000000000001","conversationID":"private-test","subscription":{"provider":"codex","workspace":"personal"}},"key":{"subscription":{"provider":"codex","workspace":"personal"},"window":{"weekly":{}},"resetsAt":813510000}}]}"#.utf8)
    try data.write(to: store.fileURL)
    let loaded = store.load(now: LimitWatchHarness.weeklyResetAt)
    XCTAssertNil(loaded.problem)
    XCTAssertTrue(loaded.mayOverwrite)
    XCTAssertEqual(loaded.waits.spentResets.count, 1)
  }

  func testOnlyNumericCodexResetsBecomeReceipts() {
    let conversation = LimitWatchConversation(agentID: agent, conversationID: "thread-1", subscription: .codexPersonal)
    XCTAssertNil(LimitWatchSpentReset(conversation: conversation,
      key: UsageWindowKey(subscription: .codexPersonal, window: .weekly, resetsAt: nil)))
    XCTAssertNil(LimitWatchSpentReset(conversation: conversation,
      key: UsageWindowKey(subscription: .codexWork, window: .weekly, resetsAt: now)))
    XCTAssertNil(LimitWatchSpentReset(conversation: LimitWatchConversation(agentID: agent,
      conversationID: "thread-1", subscription: .claudePersonal),
      key: UsageWindowKey(subscription: .claudePersonal, window: .weekly, resetsAt: now)))
  }

  /// Capacity never removes an older receipt to make room; the last valid file stays whole.
  func testReceiptCapacityFailurePreservesThePreviousFile() throws {
    let store = LimitWatchWaitStore(folder: try folder())
    let baseline = try waits(saving: carried(), for: record())
    try store.save(baseline)
    let before = try Data(contentsOf: store.fileURL)
    let key = UsageWindowKey(subscription: .codexPersonal, window: .weekly, resetsAt: now.addingTimeInterval(300))
    let receipts = Set((0..<4_000).compactMap { index in
      LimitWatchSpentReset(conversation: LimitWatchConversation(agentID: agent,
        conversationID: String(format: "%04d", index) + String(repeating: "x", count: 252),
        subscription: .codexPersonal), key: key)
    })
    XCTAssertEqual(receipts.count, 4_000)
    let large = LimitWatchWaits(baseline.entries, spentResets: receipts, now: now)
    XCTAssertThrowsError(try store.save(large)) { XCTAssertEqual($0 as? LimitWatchWaitStore.Problem, .tooLarge) }
    XCTAssertEqual(try Data(contentsOf: store.fileURL), before)
  }

  /// ⟲ A link in the file's place is not read.
  func testALinkInTheFilesPlaceIsNotRead() throws {
    let folder = try folder()
    let store = LimitWatchWaitStore(folder: folder)
    let real = folder.appendingPathComponent("elsewhere.json")
    try store.save(waits(saving: carried(), for: record()))
    try FileManager.default.moveItem(at: store.fileURL, to: real)
    try FileManager.default.createSymbolicLink(at: store.fileURL, withDestinationURL: real)
    let loaded = store.load(now: now)
    XCTAssertTrue(loaded.waits.isEmpty)
    XCTAssertNotNil(loaded.problem)
  }

  /// ⟲ Review NIT-1: the file holds the agent's id — its FIRST pane's id, kept on purpose (it keeps History's Resume, a new agent, out) — and
  /// no other pane id: not the relaunched pane's whose wait it is. No path, no pane name, no pane text: the conversation id, the account, times
  /// and Corc's own decisions.
  func testTheFileHoldsNoPanePathOrName() throws {
    let store = LimitWatchWaitStore(folder: try folder())
    let firstPane = UUID()
    let rec = record(agent: AgentID(firstPane))
    XCTAssertNotEqual(rec.id, firstPane, "the relaunched pane is another pane")
    try store.save(waits(saving: carried(), for: rec))
    let text = try String(contentsOf: store.fileURL, encoding: .utf8).lowercased()
    XCTAssertTrue(text.contains(firstPane.uuidString.lowercased()), "the agent's id: its first pane's")
    XCTAssertFalse(text.contains(rec.id.uuidString.lowercased()), "no other pane id, in either case")
    XCTAssertFalse(text.contains("/private/tmp"), "no path")
    XCTAssertFalse(text.contains("opus 2"), "no pane name")
    XCTAssertTrue(text.contains("thread-1"))
  }

  // MARK: Review LOW-2, NIT-2, NIT-3

  /// ⟲ The owner closed the pane: a stop (corc's ruling) — its saved wait goes, so reopening it from Previous sessions types nothing.
  func testAnOwnersCloseDropsTheSavedWait() throws {
    let saved = try waits(saving: carried(), for: record(resumes: false))
    let conversation = try XCTUnwrap(LimitWatchConversation(record()))
    let closed = try XCTUnwrap(saved.closing(conversation, live: [], at: now))
    XCTAssertNil(closed.adoptable(for: record()), "reopened from Previous sessions: nothing to take back")
    XCTAssertNil(saved.closing(conversation, live: [record(conversation: "thread-2")], at: now)?.adoptable(for: record()), "another conversation runs")
  }

  /// ⟲ A Relaunch closes the old pane after its new one runs the same conversation: the saved wait stays, and the new pane takes it back.
  func testARelaunchsReplaceKeepsTheSavedWait() throws {
    let saved = try waits(saving: carried(), for: record(resumes: false))
    let conversation = try XCTUnwrap(LimitWatchConversation(record()))
    let relaunched = record()
    XCTAssertNil(saved.closing(conversation, live: [relaunched], at: now), "nothing changes")
    XCTAssertNotNil(saved.adoptable(for: relaunched))
  }

  /// ⟲ A load sweeps the temporary files a crash left beside the file, and only those.
  func testALoadSweepsLeftTemporaryFiles() throws {
    let folder = try folder()
    let store = LimitWatchWaitStore(folder: folder)
    try store.save(waits(saving: carried(), for: record()))
    let left = folder.appendingPathComponent(LimitWatchWaitStore.tempPrefix + "crash" + LimitWatchWaitStore.tempSuffix)
    let other = folder.appendingPathComponent("notes.tmp")
    try Data("x".utf8).write(to: left)
    try Data("x".utf8).write(to: other)
    XCTAssertNotNil(store.load(now: now).waits.adoptable(for: record()))
    XCTAssertFalse(FileManager.default.fileExists(atPath: left.path))
    XCTAssertTrue(FileManager.default.fileExists(atPath: other.path))
  }

  /// ⟲ A saved wait whose times don't fit is dropped at load, with a reason: saved after now (a clock gone back), or a first busy look after its
  /// save. A check, never a clamp.
  func testAWaitWithTimesThatDontFitIsDropped() throws {
    let store = LimitWatchWaitStore(folder: try folder())
    try store.save(waits(saving: carried(), for: record()))
    let earlier = store.load(now: now.addingTimeInterval(-1))
    XCTAssertTrue(earlier.waits.isEmpty, "saved after now")
    XCTAssertNotNil(earlier.problem)
    let busy = LimitWatchHarness(.codexPersonal)
    busy.codexWritesEnabled = true
    busy.continueHold = .pane(why: "A key went in.")
    busy.ranOneTurn()
    busy.hitsTheLimit()
    busy.tick(at: LimitWatchHarness.resetAt.addingTimeInterval(60))
    let wait = try XCTUnwrap(busy.watch.carriedWait)
    let firstLook = try XCTUnwrap(wait.pending.firstDueLook)
    let conversation = try XCTUnwrap(LimitWatchConversation(record()))
    for (savedAt, kept) in [(firstLook.addingTimeInterval(-1), false), (firstLook, true)] {
      try store.save(LimitWatchWaits([LimitWatchSavedWait(conversation: conversation, wait: wait, savedAt: savedAt)], now: savedAt))
      XCTAssertEqual(store.load(now: firstLook.addingTimeInterval(60)).waits.isEmpty, !kept, "\(savedAt)")
    }
  }
}
