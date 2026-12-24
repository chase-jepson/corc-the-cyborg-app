import AgentStateCore
import Foundation
@testable import OrchestrationCore
import SessionAllocation
import XCTest

/// review-f1 B9: the registry's lineage cache never goes back to an older load, and a Codex conversation
/// binding survives another writer's append (one revision conflict reloads and writes again).
final class LineageCacheTests: XCTestCase {
  private let agent = AgentID()
  private let at = Date(timeIntervalSince1970: 1_800_000_000)

  /// ⟲ An older load that finishes last never replaces a newer cached one.
  func testAnOlderLoadNeverReplacesANewerOne() async throws {
    let store = LineageStore(journal: InMemoryEventJournal())
    let older = try await launched(store)
    let newer = try await store.append(
      [LineageEvent(at: at, change: .processAttached(.first, AgentProcessIdentity(pid: 7, startMicroseconds: 9)))],
      onto: older, commandID: UUID())

    XCTAssertFalse(LineageCache.keeps(.loaded(older), over: .loaded(newer)))
    XCTAssertTrue(LineageCache.keeps(.loaded(newer), over: .loaded(older)))
    XCTAssertTrue(LineageCache.keeps(.loaded(newer), over: .loaded(newer)))
    XCTAssertTrue(LineageCache.keeps(.loaded(older), over: nil))
    XCTAssertTrue(LineageCache.keeps(.unusable(.missing), over: .loaded(newer)), "a broken journal is news")
  }

  /// ⟲ B9: the base is behind the journal (a rotation appended since); the binding still lands.
  func testABindingOntoAStaleBaseRetriesOnceAndLands() async throws {
    let store = LineageStore(journal: InMemoryEventJournal())
    let stale = try await launched(store)
    _ = try await store.append(
      [LineageEvent(at: at, change: .rotationPhase(phase: "pending", successor: nil))], onto: stale, commandID: UUID())
    let binding = PendingConversations.Binding(generation: .first, conversation: ConversationID("rollout-1")!)

    let outcome = await ConversationBinder.bind([binding], onto: stale, store: store, at: at)

    XCTAssertEqual(outcome.dropped, [])
    XCTAssertNil(outcome.problem)
    XCTAssertEqual(outcome.load.lineage?.record(of: .first)?.conversation, ConversationID("rollout-1"))
    let reloaded = await store.load()
    XCTAssertEqual(reloaded.lineage?.record(of: .first)?.conversation, ConversationID("rollout-1"))
  }

  func testABindingTheJournalHoldsIsNotWrittenAgain() async throws {
    let store = LineageStore(journal: InMemoryEventJournal())
    let lineage = try await launched(store)
    let binding = PendingConversations.Binding(generation: .first, conversation: ConversationID("rollout-1")!)
    let first = await ConversationBinder.bind([binding], onto: lineage, store: store, at: at)
    let revision = try XCTUnwrap(first.load.lineage).revision

    let again = await ConversationBinder.bind([binding], onto: try XCTUnwrap(first.load.lineage), store: store, at: at)

    XCTAssertEqual(again.load.lineage?.revision, revision)
    XCTAssertEqual(again.dropped, [])
  }

  func testABindingTheFoldRefusesIsDroppedAndSaysWhy() async throws {
    let store = LineageStore(journal: InMemoryEventJournal())
    let lineage = try await launched(store)
    let binding = PendingConversations.Binding(generation: Generation(rawValue: 5)!, conversation: ConversationID("r")!)

    let outcome = await ConversationBinder.bind([binding], onto: lineage, store: store, at: at)

    XCTAssertEqual(outcome.dropped, [binding])
    XCTAssertNotNil(outcome.problem)
  }

  private func launched(_ store: LineageStore) async throws -> AgentLineage {
    let start = GenerationStart(
      generation: .first, reason: .launch, account: .claudePersonal, model: "opus", conversation: nil)
    let load = await AgentLaunchRecord.record(start, of: agent, process: nil, store: store, expectingHistory: false, at: at)
    return try XCTUnwrap(load.lineage)
  }
}
