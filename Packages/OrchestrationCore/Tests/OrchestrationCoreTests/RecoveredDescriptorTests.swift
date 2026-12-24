import AgentStateCore
import CommandOSShell
import Foundation
@testable import OrchestrationCore
import SessionAllocation
import SessionPaneCore
import XCTest

/// Core-three I8, F3 #6: launch recovery rebuilds the saved entry from the journal after a crash past a
/// won cutover; and B13: an open sheet follows the agent to the successor's pane.
final class RecoveredDescriptorTests: XCTestCase {
  private let agent = AgentID()
  private let at = Date(timeIntervalSince1970: 1_800_000_000)
  private let project = ProjectContext(name: "demo", url: URL(fileURLWithPath: "/private/tmp/demo"))

  /// ⟲ I8: the entry still names generation 1; the journal's won cutover names generation 2 with its
  /// own conversation, account and model. The rebuilt entry resumes that one, keeping the entry's place.
  func testAnEntryBehindAWonCutoverIsRebuiltOntoTheSuccessor() async throws {
    let lineage = try await lineageWithCutover(to: "conv-2", account: .claudeWork, model: "sonnet")
    let saved = descriptor(generation: .first, conversation: "conv-1")

    let rebuilt = try XCTUnwrap(RecoveredDescriptor.rebuilt(saved, from: lineage))

    XCTAssertEqual(rebuilt.id, saved.id)
    XCTAssertEqual(rebuilt.agentID, agent)
    XCTAssertEqual(rebuilt.generation, Generation(rawValue: 2))
    XCTAssertEqual(rebuilt.conversation?.sessionID, "conv-2")
    XCTAssertEqual(rebuilt.subscription, .claudeWork)
    XCTAssertEqual(rebuilt.model, "sonnet")
    XCTAssertEqual(rebuilt.nameOrdinal, saved.nameOrdinal)
    XCTAssertTrue(rebuilt.rotationOptOut)
  }

  /// ⟲ review-f3 B1: a Relaunch of an entry the crash left behind resumes the successor's conversation as
  /// the SAME agent's next generation — never the predecessor's conversation as a new agent.
  func testARelaunchAfterACrashPastTheCutoverResumesTheSuccessor() async throws {
    let lineage = try await lineageWithCutover(to: "conv-2", account: .claudePersonal, model: "opus")
    let saved = descriptor(generation: .first, conversation: "conv-1")

    let (relaunched, isRebuilt) = RecoveredDescriptor.forRelaunch(saved, lineage: .loaded(lineage))
    let decision = AgentRelaunchPlan.decide(saved: relaunched, lineage: .loaded(lineage), liveAgents: [], newAgentID: AgentID())

    XCTAssertTrue(isRebuilt)
    XCTAssertEqual(relaunched.conversation?.sessionID, "conv-2")
    guard case .sameAgent(let agent) = decision.identity else { return XCTFail("a new agent: \(decision.identity)") }
    XCTAssertEqual(agent.agentID, saved.agentID)
    let asSaved = AgentRelaunchPlan.decide(saved: saved, lineage: .loaded(lineage), liveAgents: [], newAgentID: AgentID())
    guard case .newAgent = asSaved.identity else { return XCTFail("the stale entry alone was the same agent") }
  }

  func testARelaunchOfAnUpToDateEntryKeepsIt() async throws {
    let lineage = try await lineageWithCutover(to: "conv-2", account: .claudePersonal, model: "opus")
    let current = descriptor(generation: Generation(rawValue: 2)!, conversation: "conv-2")

    let (relaunched, isRebuilt) = RecoveredDescriptor.forRelaunch(current, lineage: .loaded(lineage))

    XCTAssertFalse(isRebuilt)
    XCTAssertEqual(relaunched, current)
    XCTAssertFalse(RecoveredDescriptor.forRelaunch(current, lineage: .empty).isRebuilt)
  }

  func testAnEntryThatNamesTheActiveGenerationIsLeftAlone() async throws {
    let lineage = try await lineageWithCutover(to: "conv-2", account: .claudePersonal, model: "opus")

    XCTAssertNil(RecoveredDescriptor.rebuilt(descriptor(generation: Generation(rawValue: 2)!, conversation: "conv-2"), from: lineage))
  }

  func testNoCutoverLeavesTheEntryAlone() async throws {
    let store = LineageStore(journal: InMemoryEventJournal())
    let launched = await launch(store)
    let lineage = try XCTUnwrap(launched.lineage)

    XCTAssertNil(RecoveredDescriptor.rebuilt(descriptor(generation: .first, conversation: "conv-1"), from: lineage))
  }

  /// ⟲ review-f3 B8 (mutant M17): only a rotation's or failover's successor is a cutover the entry
  /// missed. A later relaunch generation, active with its own conversation, is the relaunch's own entry
  /// to write: an older entry is never rebuilt onto it.
  func testALaterRelaunchIsNoCutoverTheEntryMissed() async throws {
    let store = LineageStore(journal: InMemoryEventJournal())
    let launched = await launch(store)
    var lineage = try XCTUnwrap(launched.lineage)
    let second = Generation(rawValue: 2)!
    let relaunch = GenerationStart(
      generation: second, reason: .relaunch, account: .claudeWork, model: "sonnet", conversation: ConversationID("conv-r"))
    lineage = try await store.append([LineageEvent(at: at, change: .generationStarted(relaunch))], onto: lineage, commandID: UUID())
    XCTAssertEqual(lineage.activeGeneration, second, "the relaunch is the active generation")
    let saved = descriptor(generation: .first, conversation: "conv-1")

    XCTAssertNil(RecoveredDescriptor.rebuilt(saved, from: lineage))
    XCTAssertFalse(RecoveredDescriptor.forRelaunch(saved, lineage: .loaded(lineage)).isRebuilt)
  }

  /// ⟲ A failover's successor is one, as a rotation's is.
  func testAnEntryBehindAWonFailoverIsRebuiltOntoTheSuccessor() async throws {
    let lineage = try await lineageWithCutover(to: "conv-2", account: .claudeWork, model: "sonnet", reason: .failover)

    let rebuilt = try XCTUnwrap(RecoveredDescriptor.rebuilt(descriptor(generation: .first, conversation: "conv-1"), from: lineage))

    XCTAssertEqual(rebuilt.conversation?.sessionID, "conv-2")
    XCTAssertEqual(rebuilt.subscription, .claudeWork)
  }

  /// ⟲ B13: the sheet of a replaced pane follows its successor; others stay.
  func testASheetFollowsTheAgentToTheSuccessorsPane() {
    let (old, new, other) = (UUID(), UUID(), UUID())
    let replacements = [PaneReplacements.Replacement(old: old, new: new, projectID: "p")]

    XCTAssertEqual(PaneSheetFollow.pane(old, after: replacements), new)
    XCTAssertEqual(PaneSheetFollow.pane(other, after: replacements), other)
    XCTAssertEqual(PaneSheetFollow.pane(old, after: []), old)
  }

  // MARK: Helpers

  private func descriptor(generation: Generation, conversation: String) -> AgentSessionDescriptor {
    AgentSessionDescriptor(
      id: UUID(), subscription: .claudePersonal, model: "opus", project: project,
      conversation: AgentConversation(sessionID: conversation, startedAt: at), nameOrdinal: 2, agentID: agent,
      generation: generation, rotationOptOut: true)
  }

  private func launch(_ store: LineageStore) async -> LineageLoad {
    let start = GenerationStart(
      generation: .first, reason: .launch, account: .claudePersonal, model: "opus", conversation: ConversationID("conv-1"))
    return await AgentLaunchRecord.record(start, of: agent, process: nil, store: store, expectingHistory: false, at: at)
  }

  /// The journal of a rotation that crashed right after its won cutover, as RotationRun writes it.
  private func lineageWithCutover(
    to conversation: String, account: Subscription, model: String, reason: GenerationReason = .rotation
  ) async throws -> AgentLineage {
    let store = LineageStore(journal: InMemoryEventJournal())
    let launched = await launch(store)
    var lineage = try XCTUnwrap(launched.lineage)
    let second = Generation(rawValue: 2)!
    let start = GenerationStart(
      generation: second, reason: reason, account: account, model: model, conversation: ConversationID(conversation))
    let steps: [[LineageChange]] = [
      [.rotationPhase(phase: "reason.context", successor: nil)],
      [.rotationPhase(phase: "requestingHandoff", successor: nil)],
      [.generationStarted(start), .rotationPhase(phase: "spinningUp", successor: second)],
      [.rotationPhase(phase: "awaitingReady", successor: second)],
      [.rotationPhase(phase: "paused", successor: second)],
      [.cutoverWon(from: .first, to: second, conversation: ConversationID(conversation)!)],
    ]
    for changes in steps {
      lineage = try await store.append(changes.map { LineageEvent(at: at, change: $0) }, onto: lineage, commandID: UUID())
    }
    return lineage
  }
}

/// Core-three F3 #5, I12: History shows every generation with its account, model and why it started.
final class RotationHistoryRowsTests: XCTestCase {
  func testHistoryListsEveryGenerationNewestFirst() async throws {
    let agent = AgentID()
    let at = Date(timeIntervalSince1970: 1_800_000_000)
    let store = LineageStore(journal: InMemoryEventJournal())
    let start = GenerationStart(
      generation: .first, reason: .launch, account: .claudePersonal, model: "opus", conversation: ConversationID("c1"))
    let launched = await AgentLaunchRecord.record(start, of: agent, process: nil, store: store, expectingHistory: false, at: at)
    var lineage = try XCTUnwrap(launched.lineage)
    let second = Generation(rawValue: 2)!
    let successor = GenerationStart(
      generation: second, reason: .rotation, account: .claudeWork, model: "sonnet", conversation: ConversationID("c2"))
    for changes: [LineageChange] in [
      [.rotationPhase(phase: "reason.context", successor: nil)],
      [.generationStarted(successor), .rotationPhase(phase: "spinningUp", successor: second)],
      [.cutoverWon(from: .first, to: second, conversation: ConversationID("c2")!)],
      [.retired(.first)],
    ] {
      lineage = try await store.append(changes.map { LineageEvent(at: at, change: $0) }, onto: lineage, commandID: UUID())
    }

    let rows = RotationHistoryRows.rows(lineage) { _ in "Oct 7, 12:00" }

    XCTAssertEqual(rows.map(\.title), ["Session 2", "Session 1"])
    XCTAssertEqual(rows[0].detail, "Oct 7, 12:00 · Claude Work · sonnet")
    XCTAssertEqual(rows[0].why, "A fresh session took over from a handoff")
    XCTAssertEqual(rows[0].state, "Running now")
    XCTAssertEqual(rows[1].why, "Launched")
    XCTAssertEqual(rows[1].state, "Ended")
  }

  /// ⟲ CX8d: a try that rolled back reads "Didn't take over", and its why no longer says it took over.
  func testATryThatRolledBackDoesNotSayItTookOver() {
    XCTAssertEqual(RotationHistoryRows.why(.rotation, didTakeOver: false), "A fresh session tried to take over from a handoff")
    XCTAssertEqual(RotationHistoryRows.why(.failover, didTakeOver: false), "Tried to move to another account from a handoff")
    XCTAssertEqual(RotationHistoryRows.why(.launch, didTakeOver: false), "Launched")
    XCTAssertEqual(RotationHistoryRows.why(.rotation), "A fresh session took over from a handoff")
  }
}
