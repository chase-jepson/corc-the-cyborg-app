import AgentStateCore
import CommandOSShell
import Foundation
import SessionAllocation
import SessionPaneCore
import XCTest

@testable import OrchestrationCore

/// Descriptor v5 through the save path (core-three I1a #2): a relaunch's saved entry carries its next
/// generation, a retired generation relaunched carries its new agent, and "Don't Rotate This Session"
/// survives every rewrite.
final class AgentIdentityPersistenceTests: XCTestCase {
  private let project = ProjectContext(name: "command-os", url: URL(fileURLWithPath: "/private/tmp/command-os"))

  private func record(
    _ id: UUID = UUID(), agent: AgentRef? = nil, savedAgent: AgentRef? = nil, sessionID: String = "c-1"
  ) -> AgentSessionRecord {
    AgentSessionRecord(
      id: id, subscription: .claudePersonal, model: "opus", project: project,
      conversation: AgentConversation(sessionID: sessionID, startedAt: Date(timeIntervalSince1970: 1)), agent: agent,
      savedAgent: savedAgent)
  }

  private func recordGeneration(
    _ agent: AgentRef, of id: UUID, in existing: [AgentSessionDescriptor]
  ) throws -> [AgentSessionDescriptor]? {
    var saved: [AgentSessionDescriptor]?
    try AgentSessionPersistence.recordGeneration(agent, of: id, load: { existing }, save: { saved = $0 })
    return saved
  }

  private func upsert(
    _ descriptor: AgentSessionDescriptor, replacing: Set<UUID> = [], into existing: [AgentSessionDescriptor]
  ) throws -> [AgentSessionDescriptor]? {
    var saved: [AgentSessionDescriptor]?
    try AgentSessionPersistence.upsert(descriptor, replacing: replacing, load: { existing }, save: { saved = $0 })
    return saved
  }

  func testARecordIsItsAgentsGenerationAndANewOneIsNamedByItsPane() {
    let id = UUID()
    XCTAssertEqual(record(id).agent, AgentRef(agentID: AgentID(id), generation: .first))
    let agent = AgentRef(agentID: AgentID(), generation: Generation(rawValue: 4)!)
    XCTAssertEqual(record(agent: agent).descriptor.agent, agent)
  }

  /// ⟲ A relaunch saves its next generation over the entry it replaced; the opt-out stays.
  func testARelaunchSavesItsNextGenerationAndKeepsTheOptOut() throws {
    let agent = AgentID()
    let saved = record(agent: AgentRef(agentID: agent, generation: .first)).descriptor.settingRotationOptOut(true)
    let next = AgentRef(agentID: agent, generation: Generation(rawValue: 2)!)
    let relaunched = record(agent: next).descriptor
    let written = try XCTUnwrap(try upsert(relaunched, replacing: [saved.id], into: [saved]))
    XCTAssertEqual(written.count, 1)
    XCTAssertEqual(written.first?.agent, next)
    XCTAssertEqual(written.first?.id, relaunched.id)
    XCTAssertEqual(written.first?.rotationOptOut, true)
  }

  // MARK: The saved generation follows the journal (review-i1a LOW-1)

  /// ⟲ A relaunch's pane runs its next generation at once, but its saved entry names the generation it
  /// resumed until the launch record lands — then the new one.
  func testASavedEntryNamesItsNewGenerationOnlyOnceItsStartIsRecorded() throws {
    let id = UUID()
    let agent = AgentID()
    let resumed = AgentRef(agentID: agent, generation: try XCTUnwrap(Generation(rawValue: 2)))
    let next = AgentRef(agentID: agent, generation: try XCTUnwrap(Generation(rawValue: 3)))
    let tracker = AgentSessionTracker()
    tracker.record(record(id, agent: next, savedAgent: resumed))
    XCTAssertEqual(tracker.record(for: id)?.agent, next)
    XCTAssertEqual(tracker.record(for: id)?.descriptor.agent, resumed)
    XCTAssertEqual(tracker.launchRecorded(id)?.descriptor.agent, next)
    XCTAssertEqual(tracker.record(for: id)?.descriptor.agent, next)
    XCTAssertNil(tracker.launchRecorded(id), "already saved as it runs")
    XCTAssertNil(tracker.launchRecorded(UUID()))
  }

  /// ⟲ A recorded generation moves only an entry already saved: a session a relaunch replaced meanwhile is
  /// never added back, an older generation never overwrites a newer one, and a bad file is never saved.
  func testARecordedGenerationMovesOnlyASavedEntryForward() throws {
    let agent = AgentID()
    let second = AgentRef(agentID: agent, generation: try XCTUnwrap(Generation(rawValue: 2)))
    let third = AgentRef(agentID: agent, generation: try XCTUnwrap(Generation(rawValue: 3)))
    let entry = record(agent: second).descriptor.settingRotationOptOut(true)
    let moved = try XCTUnwrap(try recordGeneration(third, of: entry.id, in: [entry]))
    XCTAssertEqual(moved.map(\.agent), [third])
    XCTAssertEqual(moved.first?.rotationOptOut, true)
    XCTAssertEqual(moved.first?.conversation, entry.conversation)
    XCTAssertNil(try recordGeneration(third, of: UUID(), in: [entry]), "a replaced session is never saved again")
    let ahead = record(agent: third).descriptor
    XCTAssertNil(try recordGeneration(second, of: ahead.id, in: [ahead]), "never back")
    struct Unreadable: Error {}
    var saved: [AgentSessionDescriptor]?
    XCTAssertThrowsError(
      try AgentSessionPersistence.recordGeneration(third, of: entry.id, load: { throw Unreadable() }, save: { saved = $0 }))
    XCTAssertNil(saved)
  }

  /// ⟲ A late save of the same session — a Codex id capture that read its record before the launch
  /// record landed — never moves the entry to an older generation of its agent.
  func testALateSaveNeverMovesAnEntryBack() throws {
    let agent = AgentID()
    let second = AgentRef(agentID: agent, generation: try XCTUnwrap(Generation(rawValue: 2)))
    let third = AgentRef(agentID: agent, generation: try XCTUnwrap(Generation(rawValue: 3)))
    let id = UUID()
    let saved = record(id, agent: third).descriptor
    let late = record(id, agent: third, savedAgent: second, sessionID: "c-2").descriptor
    let written = try XCTUnwrap(try upsert(late, into: [saved]))
    XCTAssertEqual(written.map(\.agent), [third])
    XCTAssertEqual(written.first?.conversation?.sessionID, "c-2")
  }

  /// A retired generation relaunched as a new agent: its saved entry names the new agent.
  func testARetiredGenerationRelaunchedSavesTheNewAgent() throws {
    let retired = record(agent: AgentRef(agentID: AgentID(), generation: .first)).descriptor
    let fresh = AgentRef(agentID: AgentID(), generation: .first)
    let written = try XCTUnwrap(try upsert(record(agent: fresh).descriptor, replacing: [retired.id], into: [retired]))
    XCTAssertEqual(written.map(\.agent), [fresh])
  }

  /// A Codex id capture rewrites the same session: its identity is unchanged.
  func testAConversationCaptureKeepsTheIdentity() throws {
    let agent = AgentRef(agentID: AgentID(), generation: Generation(rawValue: 3)!)
    let saved = record(agent: agent, sessionID: "c-9").descriptor
    let written = try XCTUnwrap(try upsert(saved, into: [saved]))
    XCTAssertEqual(written.map(\.agent), [agent])
  }

  /// ⟲ "Don't Rotate This Session" is set on that agent's entries only; nothing to change → no save; a
  /// file that can't be read is never overwritten.
  func testTheOptOutIsSetOnThatAgentOnly() throws {
    let mine = record().descriptor
    let other = record().descriptor
    var saved: [AgentSessionDescriptor]?
    try AgentSessionPersistence.setRotationOptOut(true, agent: mine.agentID, load: { [mine, other] }, save: { saved = $0 })
    XCTAssertEqual(saved?.map(\.rotationOptOut), [true, false])
    saved = nil
    try AgentSessionPersistence.setRotationOptOut(
      false, agent: mine.agentID, load: { [mine, other] }, save: { saved = $0 })
    XCTAssertNil(saved, "already off: no save")
    struct Unreadable: Error {}
    XCTAssertThrowsError(
      try AgentSessionPersistence.setRotationOptOut(true, agent: mine.agentID, load: { throw Unreadable() }, save: { saved = $0 }))
    XCTAssertNil(saved)
  }
}
