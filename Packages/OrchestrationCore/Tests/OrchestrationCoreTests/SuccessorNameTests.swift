import AgentStateCore
import CommandOSShell
import Foundation
@testable import OrchestrationCore
import SessionAllocation
import SessionPaneCore
import XCTest

/// K2 (10-23 QA T2): after the model carried to the fresh session, the pane name changed "claude·personal·haiku 2" →
/// "claude·personal·claude-haiku-4-5". Claude's status line names a `/model` change by the CLI's full id, the fresh
/// session runs on it (Q119), and its name was built from that launch model — another kind, so its number went too.
/// It keeps the name the pane showed, and its number; it still runs the model the session ran last.
final class SuccessorNameTests: XCTestCase {
  private let agent = AgentID()
  private let project = ProjectContext(url: URL(fileURLWithPath: "/private/tmp/commandos-k2-project"))

  private func ref(_ generation: UInt64) -> AgentRef {
    AgentRef(agentID: agent, generation: Generation(rawValue: generation)!)
  }

  /// "claude·personal·haiku 2", launched with `--model haiku`, then `/model claude-haiku-4-5`.
  private func predecessor() -> AgentSessionRecord {
    AgentSessionRecord(
      id: UUID(), subscription: .claudePersonal, model: "haiku", project: project, nameOrdinal: 2, agent: ref(1))
  }

  private func successor(
    keepsName: Bool, account: Subscription = .claudePersonal, model: String, among others: [AgentSessionRecord] = []
  ) -> AgentSessionRecord {
    let predecessor = predecessor()
    let nameModel = SuccessorAdoption.nameModel(keepsName: keepsName, account: account, model: model, replacing: predecessor)
    let ordinal = SuccessorAdoption.reserveOrdinal(
      for: UUID(), account: account, model: nameModel, replacing: predecessor, among: [predecessor] + others,
      in: AgentNameReservations())
    return SuccessorAdoption.record(
      paneID: UUID(), successor: ref(2), account: account, model: model, nameModel: nameModel, conversation: nil,
      replacing: predecessor, ordinal: ordinal)
  }

  /// ⟲ K2: a carried `/model` change keeps the name and the number the pane showed; the launch model is the full id.
  func testACarriedModelKeepsTheNameThePaneShowed() {
    let first = AgentSessionRecord(id: UUID(), subscription: .claudePersonal, model: "haiku", project: project)
    let successor = successor(keepsName: true, model: "claude-haiku-4-5", among: [first])
    XCTAssertEqual(successor.name, "claude·personal·haiku 2")
    XCTAssertEqual(successor.model, "claude-haiku-4-5", "it runs the model the session ran last")
  }

  /// ⟲ K2 past a restart: the saved entry names it as the pane did, and relaunches it on the full id.
  func testTheSavedEntryKeepsTheName() throws {
    let successor = successor(keepsName: true, model: "claude-haiku-4-5")
    let saved = SuccessorAdoption.descriptor(of: successor, rebuiltFrom: nil, keeping: predecessor().descriptor)
    let decoded = try JSONDecoder().decode(AgentSessionDescriptor.self, from: JSONEncoder().encode(saved))
    XCTAssertEqual(decoded.model, "claude-haiku-4-5")
    XCTAssertEqual(AgentName.label(of: decoded), "claude·personal·haiku 2")
    XCTAssertEqual(decoded.nameModel, "haiku")
  }

  /// Its number is its name's: a new "haiku" launch takes the next one, never "haiku 2" again.
  func testTheKeptNameHoldsItsNumber() {
    let successor = successor(keepsName: true, model: "claude-haiku-4-5")
    let taken = AgentName.takenOrdinals(
      subscription: .claudePersonal, model: "haiku", projectID: project.id, among: [successor], excluding: [])
    XCTAssertEqual(taken, [2])
  }

  /// The owner's Rotate To… pick names the fresh session, as before.
  func testAnOwnersPickNamesTheFreshSession() {
    XCTAssertEqual(successor(keepsName: false, model: "sonnet").name, "claude·personal·sonnet")
  }

  /// A move to another account names it by its own kind, as before.
  func testAMoveToAnotherAccountNamesItByItsOwnKind() {
    XCTAssertEqual(successor(keepsName: true, account: .codexPersonal, model: "gpt-6-sol").name, "codex·personal·gpt-6-sol")
  }

  /// ⟲ review-kickoff SHOULD-2: a name never claims a model the session doesn't run. "claude·personal·opus 2" that
  /// carried `/model sonnet` is named by its family, with that kind's number.
  func testACarriedModelOfAnotherFamilyIsNamedByItsFamily() {
    let opus = AgentSessionRecord(
      id: UUID(), subscription: .claudePersonal, model: "opus", project: project, nameOrdinal: 2, agent: ref(1))
    let sonnet = AgentSessionRecord(id: UUID(), subscription: .claudePersonal, model: "sonnet", project: project)
    let nameModel = SuccessorAdoption.nameModel(
      keepsName: true, account: .claudePersonal, model: "claude-sonnet-5-5", replacing: opus)
    let ordinal = SuccessorAdoption.reserveOrdinal(
      for: UUID(), account: .claudePersonal, model: nameModel, replacing: opus, among: [opus, sonnet],
      in: AgentNameReservations())
    let successor = SuccessorAdoption.record(
      paneID: UUID(), successor: ref(2), account: .claudePersonal, model: "claude-sonnet-5-5", nameModel: nameModel,
      conversation: nil, replacing: opus, ordinal: ordinal)
    XCTAssertEqual(successor.name, "claude·personal·sonnet 2")
    XCTAssertEqual(successor.model, "claude-sonnet-5-5")
  }

  /// The family rule: an alias, a full id, a bracketed alias; a name launched by a full id keeps it only within its
  /// family.
  func testTheNameKeepsItsAliasOnlyWithinTheModelsFamily() {
    XCTAssertEqual(AgentName.nameModel(keeping: "haiku", for: "claude-haiku-4-5"), "haiku")
    XCTAssertEqual(AgentName.nameModel(keeping: "haiku", for: "haiku"), "haiku")
    XCTAssertEqual(AgentName.nameModel(keeping: "opus[1m]", for: "claude-opus-4-1[1m]"), "opus[1m]")
    XCTAssertEqual(AgentName.nameModel(keeping: "opus", for: "claude-sonnet-5-5"), "sonnet")
    XCTAssertEqual(AgentName.nameModel(keeping: "claude-opus-4-1", for: "claude-opus-4-1"), "claude-opus-4-1")
    XCTAssertEqual(AgentName.nameModel(keeping: "claude-opus-4-1", for: "claude-sonnet-4-5"), "sonnet")
  }

  /// ⟲ review-kickoff SHOULD-1: a Relaunch of a kept-name successor's entry — after a restart, through the saved file
  /// and `RecoveredDescriptor.forRelaunch` — takes "claude·personal·haiku 2" back (`AgentName.reserve`, the launch's
  /// own naming step).
  func testARelaunchOfAKeptNameTakesItBack() throws {
    let successor = successor(keepsName: true, model: "claude-haiku-4-5")
    let saved = try JSONDecoder().decode(
      AgentSessionDescriptor.self,
      from: JSONEncoder().encode(SuccessorAdoption.descriptor(of: successor, rebuiltFrom: nil, keeping: nil)))
    let (entry, _) = RecoveredDescriptor.forRelaunch(saved, lineage: .empty)
    let other = AgentSessionRecord(id: UUID(), subscription: .claudePersonal, model: "haiku", project: project)

    let name = AgentName.reserve(
      UUID(), subscription: entry.subscription, model: entry.model, nameModel: entry.nameModel, projectID: project.id,
      preferred: entry.nameOrdinal, among: { [other] }, excluding: [saved.id], in: AgentNameReservations())

    XCTAssertEqual(name.nameModel, "haiku")
    XCTAssertEqual(AgentName.label(subscription: entry.subscription, model: name.nameModel, ordinal: name.ordinal),
      "claude·personal·haiku 2")
  }

  /// ⟲ review-kickoff LOW-2: an entry rebuilt from the journal after a crash past the cutover keeps the name the
  /// session showed on the same account (within the model's family); on another account it is named by its model.
  func testARebuiltEntryKeepsTheNameOnItsAccount() async throws {
    let saved = predecessor().descriptor
    let haiku = try await RecoveredDescriptor.rebuilt(saved, from: rotatedLineage(account: .claudePersonal, model: "claude-haiku-4-5"))
    XCTAssertEqual(haiku.map(AgentName.label(of:)), "claude·personal·haiku 2")
    XCTAssertEqual(haiku?.model, "claude-haiku-4-5")
    let sonnet = try await RecoveredDescriptor.rebuilt(
      saved, from: rotatedLineage(account: .claudePersonal, model: "claude-sonnet-5-5"))
    XCTAssertEqual(sonnet.map(AgentName.label(of:)), "claude·personal·sonnet 2")
    let codex = try await RecoveredDescriptor.rebuilt(saved, from: rotatedLineage(account: .codexPersonal, model: "gpt-6-sol"))
    XCTAssertNil(codex?.nameModel)
    XCTAssertEqual(codex.map(AgentName.label(of:)), "codex·personal·gpt-6-sol 2")
  }

  /// ⟲ review-kickoff delta LOW-1: every Codex id reads as one family ("gpt"), so a Codex session is named by its
  /// model — a rebuilt entry after a same-account Rotate To… (sol → luna) and a successor alike.
  func testACodexSessionIsNamedByItsModel() async throws {
    let sol = AgentSessionRecord(
      id: UUID(), subscription: .codexPersonal, model: "gpt-6-sol", project: project, nameOrdinal: 2, agent: ref(1))
    let rebuilt = try await RecoveredDescriptor.rebuilt(
      sol.descriptor,
      from: rotatedLineage(account: .codexPersonal, model: "gpt-6-luna", first: (.codexPersonal, "gpt-6-sol")))
    XCTAssertEqual(rebuilt.map(AgentName.label(of:)), "codex·personal·gpt-6-luna 2")
    XCTAssertEqual(
      SuccessorAdoption.nameModel(keepsName: true, account: .codexPersonal, model: "gpt-6-luna", replacing: sol), "gpt-6-luna")
  }

  /// Generation 1 (`first`: "haiku", `predecessor()`'s) and its rotation to generation 2 on `account` and `model`, cut
  /// over, with its conversation on record.
  private func rotatedLineage(
    account: Subscription, model: String, first launched: (Subscription, String) = (.claudePersonal, "haiku")
  ) async throws -> AgentLineage {
    let at = Date(timeIntervalSince1970: 1_800_000_000)
    let store = LineageStore(journal: InMemoryEventJournal())
    let first = GenerationStart(
      generation: .first, reason: .launch, account: launched.0, model: launched.1, conversation: ConversationID("conv-one"))
    var lineage = try await store.append([LineageEvent(at: at, change: .generationStarted(first))], onto: .empty, commandID: UUID())
    let second = GenerationStart(generation: ref(2).generation, reason: .rotation, account: account, model: model, conversation: nil)
    lineage = try await store.append(
      [
        LineageEvent(at: at, change: .generationStarted(second)),
        LineageEvent(at: at, change: .conversationBound(ref(2).generation, ConversationID("conv-two")!)),
        LineageEvent(at: at, change: .cutoverWon(from: .first, to: ref(2).generation, conversation: ConversationID("conv-two")!)),
      ], onto: lineage, commandID: UUID())
    return lineage
  }

  /// A session launched by its model saves no name model: its entry is the same as before K2, and an entry saved
  /// before K2 is named by its model.
  func testAnEntryWithoutANameModelIsNamedByItsModel() throws {
    let plain = AgentSessionRecord(id: UUID(), subscription: .claudePersonal, model: "opus", project: project, nameOrdinal: 3)
    let json = try XCTUnwrap(String(data: JSONEncoder().encode(plain.descriptor), encoding: .utf8))
    XCTAssertFalse(json.contains("nameModel"), json)
    XCTAssertEqual(AgentName.label(of: plain.descriptor), "claude·personal·opus 3")
  }
}
