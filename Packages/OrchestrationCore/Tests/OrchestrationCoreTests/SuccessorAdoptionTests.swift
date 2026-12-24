import AgentSignalsCore
import AgentStateCore
import CommandOSShell
import Foundation
@testable import OrchestrationCore
import SessionAllocation
import SessionPaneCore
import XCTest

/// core-three I1c #3, A23: after a won cutover the saved entry is rebuilt from the journal, so Relaunch
/// resumes the SUCCESSOR's conversation as the agent's next generation.
final class SuccessorAdoptionTests: XCTestCase {
  private let agent = AgentID()
  private let project = ProjectContext(url: URL(fileURLWithPath: "/private/tmp/commandos-i1c-project"))
  private let at = Date(timeIntervalSince1970: 1_800_000_000)

  private func ref(_ generation: UInt64) -> AgentRef {
    AgentRef(agentID: agent, generation: Generation(rawValue: generation)!)
  }

  /// ⟲ review-i1a MED-6 for a successor: only a loaded lineage lets its launch write; an empty or an
  /// unusable one gives reads only, and then its kickoff is refused before anything starts.
  func testASuccessorOnALineageThatCantBeUsedGetsNoKickoff() async throws {
    let loaded = LineageLoad.loaded(try await rotatedLineage(account: .claudePersonal, model: "opus"))
    let problem = LineageProblem.other("the journal was changed outside CommandOS")
    let unusable = LineageLoad.unusable(problem)
    XCTAssertEqual(SuccessorAdoption.lineageUse(loaded), .usable)
    XCTAssertEqual(SuccessorAdoption.lineageUse(.empty), .readsOnly("This agent has no history yet."))
    XCTAssertEqual(SuccessorAdoption.lineageUse(unusable), .readsOnly(problem.description))

    let parts = AutomationLaunchArguments.Parts.forLaunch(
      provider: .claude, usesClaudeStatusLine: false, messagesEnabled: false, writeGate: .allowed, cliVersion: "2.1.302",
      codexNoticesParse: false, lineage: SuccessorAdoption.lineageUse(unusable), userMayDefineServer: false,
      consumers: .all)
    XCTAssertThrowsError(
      try AutomationLaunchArgumentsTests.request(
        .claudePersonal, AutomationLaunchArgumentsTests.automation(parts: parts, kickoff: "Corc handoff: go"))
    ) { XCTAssertEqual($0 as? AutomationLaunchError, .kickoffNeedsWrites) }
  }

  /// Generation 1 on `first`, then a rotation to generation 2 that won its cutover; the successor's
  /// conversation is bound after its first turn (a Codex rollout) — the journal knows it, the record
  /// does not.
  private func rotatedLineage(account: Subscription, model: String) async throws -> AgentLineage {
    let store = LineageStore(journal: InMemoryEventJournal())
    let first = GenerationStart(
      generation: .first, reason: .launch, account: .claudePersonal, model: "opus", conversation: ConversationID("conv-one"))
    var lineage = try await store.append([LineageEvent(at: at, change: .generationStarted(first))], onto: .empty, commandID: UUID())
    let second = GenerationStart(generation: ref(2).generation, reason: .rotation, account: account, model: model, conversation: nil)
    lineage = try await store.append(
      [
        LineageEvent(at: at, change: .generationStarted(second)),
        LineageEvent(at: at, change: .conversationBound(ref(2).generation, ConversationID("conv-two")!)),
        LineageEvent(at: at, change: .cutoverWon(from: .first, to: ref(2).generation, conversation: ConversationID("conv-two")!)),
      ], onto: lineage, commandID: UUID())
    XCTAssertEqual(lineage.activeGeneration, ref(2).generation)
    return lineage
  }

  private func predecessorRecord() -> AgentSessionRecord {
    AgentSessionRecord(
      id: UUID(), subscription: .claudePersonal, model: "opus", project: project,
      conversation: AgentConversation(sessionID: "conv-one", startedAt: at), nameOrdinal: 2, agent: ref(1))
  }

  /// ⟲ review-i1c fix 2: a successor of another kind holds its number while staged, so a launch of that
  /// kind meanwhile takes the next one — never two cells with one name; once released (adopted and
  /// recorded, or discarded), the number is the grid's to count again.
  func testAStagedSuccessorHoldsItsNumberUntilReleased() {
    let reservations = AgentNameReservations()
    let predecessor = predecessorRecord()
    let codexOne = AgentSessionRecord(id: UUID(), subscription: .codexPersonal, model: "gpt-6-sol", project: project, nameOrdinal: 1)
    let successorID = UUID()
    let kind = AgentNameReservations.Kind(projectID: project.id, subscription: .codexPersonal, model: "gpt-6-sol")

    let staged = SuccessorAdoption.reserveOrdinal(
      for: successorID, account: .codexPersonal, model: "gpt-6-sol", replacing: predecessor,
      among: [predecessor, codexOne], in: reservations)
    let launched = reservations.reserve(UUID(), kind: kind, preferred: nil) { [1] }
    reservations.release(successorID)
    let afterRelease = reservations.reserve(UUID(), kind: kind, preferred: nil) { [1] }

    XCTAssertEqual(staged, 2)
    XCTAssertEqual(launched, 3, "a launch during staging took the successor's number")
    XCTAssertEqual(afterRelease, 2)
  }

  /// On the same account and model the successor takes its predecessor's number back.
  func testASuccessorOfTheSameKindTakesThePredecessorsNumber() {
    let predecessor = predecessorRecord()
    let other = AgentSessionRecord(id: UUID(), subscription: .claudePersonal, model: "opus", project: project, nameOrdinal: 1)

    let ordinal = SuccessorAdoption.reserveOrdinal(
      for: UUID(), account: .claudePersonal, model: "opus", replacing: predecessor, among: [predecessor, other],
      in: AgentNameReservations())

    XCTAssertEqual(ordinal, predecessor.nameOrdinal)
  }

  /// ⟲ A23: the rebuilt entry carries the journal's active generation and ITS conversation, so its
  /// Relaunch is the same agent's generation 3 resuming "conv-two" — never the predecessor's.
  func testTheRebuiltEntryResumesTheSuccessorsConversationOnRelaunch() async throws {
    let lineage = try await rotatedLineage(account: .claudePersonal, model: "opus")
    let predecessor = predecessorRecord()
    let saved = predecessor.descriptor.settingRotationOptOut(true)
    let successor = SuccessorAdoption.record(
      paneID: UUID(), successor: ref(2), account: .claudePersonal, model: "opus", conversation: nil,
      replacing: predecessor, ordinal: predecessor.nameOrdinal)

    let rebuilt = SuccessorAdoption.descriptor(of: successor, rebuiltFrom: lineage, keeping: saved)

    XCTAssertEqual(rebuilt.id, successor.id)
    XCTAssertEqual(rebuilt.agent, ref(2))
    XCTAssertEqual(rebuilt.conversation?.sessionID, "conv-two")
    XCTAssertEqual(rebuilt.nameOrdinal, 2)
    XCTAssertTrue(rebuilt.rotationOptOut, "Don't Rotate This Session follows the agent")
    XCTAssertEqual(
      AgentRelaunchPlan.decide(saved: rebuilt, lineage: .loaded(lineage), liveAgents: [], newAgentID: AgentID()).identity,
      .sameAgent(ref(3)),
      "a relaunch of the rebuilt entry must be the agent's next generation")
    XCTAssertEqual(
      AgentRelaunchPlan.decide(saved: saved, lineage: .loaded(lineage), liveAgents: [], newAgentID: AgentID())
        .identity.reason, .launch,
      "precondition: the predecessor's own entry would relaunch as a new agent")
  }

  /// ⟲ A Rotate To or a failover: the account and the model are the journal's.
  func testTheRebuiltEntryRunsOnTheJournalsAccountAndModel() async throws {
    let lineage = try await rotatedLineage(account: .codexPersonal, model: "gpt-6-sol")
    let predecessor = predecessorRecord()
    let successor = SuccessorAdoption.record(
      paneID: UUID(), successor: ref(2), account: .claudePersonal, model: "opus", conversation: nil,
      replacing: predecessor, ordinal: 1)

    let rebuilt = SuccessorAdoption.descriptor(of: successor, rebuiltFrom: lineage, keeping: predecessor.descriptor)

    XCTAssertEqual(rebuilt.subscription, .codexPersonal)
    XCTAssertEqual(rebuilt.model, "gpt-6-sol")
  }

  /// No journal (it could not be read): the entry still names the successor, from its record.
  func testWithoutAJournalTheEntryComesFromTheRecord() {
    let predecessor = predecessorRecord()
    let successor = SuccessorAdoption.record(
      paneID: UUID(), successor: ref(2), account: .claudePersonal, model: "opus",
      conversation: AgentConversation(sessionID: "conv-two", startedAt: at), replacing: predecessor, ordinal: 2)

    let rebuilt = SuccessorAdoption.descriptor(of: successor, rebuiltFrom: nil, keeping: nil)

    XCTAssertEqual(rebuilt.agent, ref(2))
    XCTAssertEqual(rebuilt.conversation?.sessionID, "conv-two")
    XCTAssertEqual(rebuilt.project, project)
  }

  /// ⟲ The successor's entry takes the predecessor's place, whole; other entries stay in order.
  func testTheSavedEntryReplacesThePredecessorsInPlace() throws {
    let predecessor = predecessorRecord().descriptor
    let other = AgentSessionDescriptor(id: UUID(), subscription: .codexPersonal, model: "gpt-6-sol", project: project)
    let before = AgentSessionDescriptor(id: UUID(), subscription: .claudePersonal, model: "haiku", project: project)
    let successor = AgentSessionDescriptor(
      id: UUID(), subscription: .codexPersonal, model: "gpt-6-luna", project: project,
      conversation: AgentConversation(sessionID: "conv-two", startedAt: at), agentID: agent, generation: ref(2).generation)
    var stored = [before, predecessor, other]

    try SuccessorAdoption.save(successor, replacing: predecessor.id, load: { stored }, save: { stored = $0 })

    XCTAssertEqual(stored, [before, successor, other])
  }

  /// A saved sessions file that can't be read is never overwritten.
  func testAnUnreadableFileIsNeverSaved() {
    var saves = 0
    XCTAssertThrowsError(
      try SuccessorAdoption.save(
        predecessorRecord().descriptor, replacing: UUID(), load: { throw CocoaError(.fileReadCorruptFile) },
        save: { _ in saves += 1 }))
    XCTAssertEqual(saves, 0)
  }

  /// ⟲ review-i1c fix 1: adopt's one read-modify-write keeps what the predecessor's entry says NOW (a
  /// "Don't Rotate This Session" set while the rotation ran), rebuilds from the journal, and saves from
  /// that same single read, in the predecessor's place.
  func testRebuildAndSaveKeepsTheEntryAsItIsNowFromOneRead() async throws {
    let lineage = try await rotatedLineage(account: .claudePersonal, model: "opus")
    let predecessor = predecessorRecord()
    let other = AgentSessionDescriptor(id: UUID(), subscription: .codexPersonal, model: "gpt-6-sol", project: project)
    var stored = [predecessor.descriptor.settingRotationOptOut(true), other]
    var loads = 0
    let successor = SuccessorAdoption.record(
      paneID: UUID(), successor: ref(2), account: .claudePersonal, model: "opus", conversation: nil,
      replacing: predecessor, ordinal: 2)

    let saved = try SuccessorAdoption.rebuildAndSave(
      successor, rebuiltFrom: lineage, replacing: predecessor.id,
      load: {
        loads += 1
        return stored
      }, save: { stored = $0 })

    XCTAssertEqual(loads, 1, "one read for the rebuild and the save")
    XCTAssertTrue(saved.rotationOptOut, "the entry's Don't Rotate This Session was lost")
    XCTAssertEqual(saved.conversation?.sessionID, "conv-two")
    XCTAssertEqual(stored, [saved, other])
  }
}
