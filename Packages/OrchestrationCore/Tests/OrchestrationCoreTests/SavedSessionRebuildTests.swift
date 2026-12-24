import AgentStateCore
import CommandOSShell
import Foundation
import SessionAllocation
import SessionPaneCore
import XCTest
@testable import OrchestrationCore

/// review-f3 B7: at start, a saved agent's journal is read without a lock and without making anything,
/// and only an entry with launch recovery's work opens it as the writer.
final class SavedSessionRebuildTests: XCTestCase {
  private let agent = AgentID()
  private let at = Date(timeIntervalSince1970: 1_800_000_000)
  private let project = ProjectContext(name: "demo", url: URL(fileURLWithPath: "/private/tmp/demo"))
  private var scratch: URL!
  private var layout: AgentDataLayout!

  override func setUpWithError() throws {
    scratch = URL(fileURLWithPath: "/private/tmp").appendingPathComponent("commandos-b7-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
    layout = try AgentDataLayout(dataFolder: scratch)
  }

  override func tearDown() {
    try? FileManager.default.removeItem(at: scratch)
  }

  /// ⟲ An entry saved before descriptor v5 has no journal folder: the look makes none.
  func testALookAtAnAgentWithNoJournalMakesNothing() async {
    let load = await SavedSessionRebuild.peek(agent, layout: layout, expectingHistory: false)

    XCTAssertEqual(load, .empty)
    XCTAssertFalse(FileManager.default.fileExists(atPath: layout.agentFolder(agent).path), "agents/<id>/ was made")
  }

  /// The look reads beside this process's writer (a pane that launched first): it never needs the lock.
  func testTheLookReadsBesideTheWriter() async throws {
    let writer = try layout.openAgentJournal(agent)
    _ = await launch(LineageStore(journal: writer))

    let load = await SavedSessionRebuild.peek(agent, layout: layout, expectingHistory: true)

    XCTAssertEqual(load.lineage?.activeGeneration, .first)
    XCTAssertEqual(writer.access, .writer)
  }

  /// ⟲ A journal with nothing to recover or rebuild stays closed; an open rotation, a generation awaiting
  /// retirement, or a won cutover the entry is behind opens it.
  func testOnlyAJournalWithWorkNeedsTheWriter() async throws {
    let saved = descriptor(generation: .first)
    let first = LineageStore(journal: InMemoryEventJournal())
    let firstLoad = await launch(first)
    let launched = try XCTUnwrap(firstLoad.lineage)
    let open = try await first.append(
      [LineageEvent(at: at, change: .rotationPhase(phase: "reason.context", successor: nil))], onto: launched, commandID: UUID())
    let (won, store) = try await cutover()
    let retired = try await store.append([LineageEvent(at: at, change: .retired(.first))], onto: won, commandID: UUID())

    XCTAssertFalse(SavedSessionRebuild.needsWriter(saved, peek: .empty))
    XCTAssertFalse(SavedSessionRebuild.needsWriter(saved, peek: .unusable(.missing)))
    XCTAssertFalse(SavedSessionRebuild.needsWriter(saved, peek: .loaded(launched)))
    XCTAssertTrue(SavedSessionRebuild.needsWriter(saved, peek: .loaded(open)), "an open rotation")
    XCTAssertTrue(SavedSessionRebuild.needsWriter(descriptor(generation: Generation(rawValue: 2)!), peek: .loaded(won)), "a survivor")
    XCTAssertTrue(SavedSessionRebuild.needsWriter(saved, peek: .loaded(retired)), "an entry behind the cutover")
    XCTAssertFalse(SavedSessionRebuild.needsWriter(descriptor(generation: Generation(rawValue: 2)!), peek: .loaded(retired)))
  }

  // MARK: Helpers

  private func descriptor(generation: Generation) -> AgentSessionDescriptor {
    AgentSessionDescriptor(
      id: UUID(), subscription: .claudePersonal, model: "opus", project: project,
      conversation: AgentConversation(sessionID: "conv-\(generation.rawValue)", startedAt: at), nameOrdinal: 1,
      agentID: agent, generation: generation)
  }

  private func launch(_ store: LineageStore) async -> LineageLoad {
    let start = GenerationStart(
      generation: .first, reason: .launch, account: .claudePersonal, model: "opus", conversation: ConversationID("conv-1"))
    return await AgentLaunchRecord.record(start, of: agent, process: nil, store: store, expectingHistory: false, at: at)
  }

  /// A won cutover to generation 2, its predecessor not yet retired.
  private func cutover() async throws -> (AgentLineage, LineageStore) {
    let store = LineageStore(journal: InMemoryEventJournal())
    let launchLoad = await launch(store)
    var lineage = try XCTUnwrap(launchLoad.lineage)
    let second = Generation(rawValue: 2)!
    let start = GenerationStart(
      generation: second, reason: .rotation, account: .claudePersonal, model: "opus", conversation: ConversationID("conv-2"))
    for changes: [LineageChange] in [
      [.rotationPhase(phase: "reason.context", successor: nil)],
      [.generationStarted(start), .rotationPhase(phase: "spinningUp", successor: second)],
      [.cutoverWon(from: .first, to: second, conversation: ConversationID("conv-2")!)],
    ] {
      lineage = try await store.append(changes.map { LineageEvent(at: at, change: $0) }, onto: lineage, commandID: UUID())
    }
    return (lineage, store)
  }
}
