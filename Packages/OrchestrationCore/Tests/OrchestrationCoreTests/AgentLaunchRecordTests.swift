import AgentStateCore
import Foundation
@testable import OrchestrationCore
import SessionAllocation
import XCTest

/// The journal side of a launch (core-three §3.2; SessionRotation's "Load after the launch record"):
/// one append of the generation's start and its process, then the lineage loaded back. A journal that
/// can't take it turns automation off for the agent and never drops it (A23).
final class AgentLaunchRecordTests: XCTestCase {
  private let agent = AgentID()
  private let at = Date(timeIntervalSince1970: 1_800_000_000)
  private let process = AgentProcessIdentity(pid: 4242, startMicroseconds: 1_700_000_000_000_000)

  private func start(_ generation: UInt64, _ reason: GenerationReason, conversation: String? = "c-1") -> GenerationStart {
    GenerationStart(
      generation: Generation(rawValue: generation)!, reason: reason, account: .claudePersonal, model: "opus",
      conversation: conversation.flatMap(ConversationID.init))
  }

  /// ⟲ A new agent's launch makes generation 1 active with its process attached, in one append, and the
  /// lineage comes back loaded — so the rotation coordinator's `load()` after it is not "automation off".
  func testANewAgentsLaunchIsRecordedWithItsProcess() async throws {
    let journal = InMemoryEventJournal()
    let store = LineageStore(journal: journal)
    let load = await AgentLaunchRecord.record(
      start(1, .launch), of: agent, process: process, store: store, expectingHistory: false, at: at)
    let lineage = try XCTUnwrap(load.lineage, "\(load)")
    XCTAssertEqual(lineage.activeGeneration, .first)
    XCTAssertEqual(lineage.active?.process, process)
    XCTAssertEqual(lineage.active?.conversation, ConversationID("c-1"))
    XCTAssertEqual(lineage.revision, 2)
    let records = try await journal.read(stream: .lineage, after: 0)
    XCTAssertEqual(Set(records.map(\.commandID)).count, 1, "one append")
    if case .loaded = await store.load() {} else { XCTFail("the coordinator's load sees the launch") }
  }

  func testARelaunchSupersedesThePreviousGeneration() async throws {
    let store = LineageStore(journal: InMemoryEventJournal())
    _ = await AgentLaunchRecord.record(start(1, .launch), of: agent, process: nil, store: store, expectingHistory: false, at: at)
    let load = await AgentLaunchRecord.record(
      start(2, .relaunch, conversation: "c-1"), of: agent, process: process, store: store, expectingHistory: true, at: at)
    let lineage = try XCTUnwrap(load.lineage)
    XCTAssertEqual(lineage.activeGeneration?.rawValue, 2)
    XCTAssertEqual(lineage.record(of: .first)?.status, .superseded)
    XCTAssertEqual(lineage.awaitingRetirement.map(\.generation), [.first])
  }

  /// Recording the same launch twice writes it once (the command id is fixed by agent and generation).
  func testRecordingTheSameLaunchTwiceWritesItOnce() async throws {
    let journal = InMemoryEventJournal()
    let store = LineageStore(journal: journal)
    _ = await AgentLaunchRecord.record(start(1, .launch), of: agent, process: process, store: store, expectingHistory: false, at: at)
    let again = await AgentLaunchRecord.record(
      start(1, .launch), of: agent, process: process, store: store, expectingHistory: false, at: at)
    XCTAssertEqual(again.lineage?.revision, 2)
    let head = try await journal.head(of: .lineage)
    XCTAssertEqual(head, 2)
  }

  /// ⟲ A start the lineage refuses (a generation that does not follow) is never written: automation is
  /// off for the agent, with the reason.
  func testARefusedStartIsNotWrittenAndTurnsAutomationOff() async throws {
    let journal = InMemoryEventJournal()
    let store = LineageStore(journal: journal)
    _ = await AgentLaunchRecord.record(start(1, .launch), of: agent, process: nil, store: store, expectingHistory: false, at: at)
    let load = await AgentLaunchRecord.record(
      start(5, .relaunch), of: agent, process: nil, store: store, expectingHistory: true, at: at)
    guard case .unusable(.lineage(.inconsistent)) = load else { return XCTFail("\(load)") }
    let head = try await journal.head(of: .lineage)
    XCTAssertEqual(head, 1)
  }

  /// An agent saved with a journal whose journal is gone: nothing is written, automation is off (A23).
  func testALostJournalIsNotStartedOver() async throws {
    let journal = InMemoryEventJournal()
    let load = await AgentLaunchRecord.record(
      start(2, .relaunch), of: agent, process: nil, store: LineageStore(journal: journal), expectingHistory: true, at: at)
    XCTAssertEqual(load, .unusable(.missing))
    let head = try await journal.head(of: .lineage)
    XCTAssertEqual(head, 0)
  }

  /// ⟲ A generation "landed" only when the lineage that came back holds its start (review-i1a LOW-1).
  func testAStartLandedOnlyWhenTheLineageHoldsIt() async throws {
    let store = LineageStore(journal: InMemoryEventJournal())
    let first = await AgentLaunchRecord.record(
      start(1, .launch), of: agent, process: nil, store: store, expectingHistory: false, at: at)
    XCTAssertTrue(AgentLaunchRecord.landed(.first, in: first))
    XCTAssertFalse(AgentLaunchRecord.landed(Generation(rawValue: 2)!, in: first))
    let refused = await AgentLaunchRecord.record(
      start(3, .relaunch), of: agent, process: nil, store: store, expectingHistory: true, at: at)
    XCTAssertFalse(AgentLaunchRecord.landed(Generation(rawValue: 3)!, in: refused), "\(refused)")
    XCTAssertFalse(AgentLaunchRecord.landed(.first, in: .empty))
    XCTAssertFalse(AgentLaunchRecord.landed(.first, in: .unusable(.missing)))
  }

  func testTheCommandIdIsFixedByAgentAndGeneration() {
    let first = AgentLaunchRecord.commandID(agent: agent, generation: .first)
    XCTAssertEqual(first, AgentLaunchRecord.commandID(agent: agent, generation: .first))
    XCTAssertNotEqual(first, AgentLaunchRecord.commandID(agent: agent, generation: Generation(rawValue: 2)!))
    XCTAssertNotEqual(first, AgentLaunchRecord.commandID(agent: AgentID(), generation: .first))
  }
}
