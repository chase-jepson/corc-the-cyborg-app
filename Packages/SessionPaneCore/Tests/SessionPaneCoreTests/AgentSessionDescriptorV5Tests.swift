import AgentStateCore
import CommandOSShell
import Foundation
import SessionAllocation
import XCTest

@testable import SessionPaneCore

/// Descriptor schema v5 (core-three I1a #2): the agent's identity rides along with its launch intent.
/// An older file loads with defaults (its pane id as the agent, generation 1, no opt-out). Who a
/// relaunch starts is OrchestrationCore's `AgentRelaunchPlan` (review-i1a MED-3).
final class AgentSessionDescriptorV5Tests: XCTestCase {
  private var fileURL: URL!
  private static let project = ProjectContext(name: "demo", url: URL(fileURLWithPath: "/private/tmp/demo"))

  override func setUp() {
    super.setUp()
    fileURL = FileManager.default.temporaryDirectory
      .appendingPathComponent("agent-session-descriptor-v5-tests-\(UUID().uuidString).json")
  }

  override func tearDown() {
    try? FileManager.default.removeItem(at: fileURL)
    fileURL = nil
    super.tearDown()
  }

  private func descriptor(generation: Generation = .first, agentID: AgentID? = nil) -> AgentSessionDescriptor {
    AgentSessionDescriptor(
      id: UUID(), subscription: .claudePersonal, model: "opus", project: Self.project, agentID: agentID,
      generation: generation)
  }

  // MARK: Loading older files

  /// ⟲ A file exactly as a v4 build wrote it loads with the v5 defaults: the entry's own id names its
  /// agent, at generation 1, with rotation allowed.
  func testALiteralVersionFourFileLoadsWithDefaults() throws {
    let id = UUID()
    let v4 = """
      {"schemaVersion": 4, "descriptors": [{"id": "\(id.uuidString)",
        "subscription": {"provider": "claude", "workspace": "personal"}, "model": "opus",
        "project": {"name": "demo", "url": "file:///private/tmp/demo/"},
        "conversation": {"sessionID": "5f0c1d7e-0000-4000-8000-000000000001", "startedAt": 1000},
        "nameOrdinal": 2}]}
      """
    try Data(v4.utf8).write(to: fileURL)
    let loaded = try XCTUnwrap(try AgentSessionDescriptorStore(fileURL: fileURL).load().first)
    XCTAssertEqual(loaded.agentID, AgentID(id))
    XCTAssertEqual(loaded.generation, .first)
    XCTAssertFalse(loaded.rotationOptOut)
    XCTAssertEqual(loaded.agent, AgentRef(agentID: AgentID(id), generation: .first))
    XCTAssertEqual(loaded.nameOrdinal, 2)
    XCTAssertEqual(loaded.conversation?.sessionID, "5f0c1d7e-0000-4000-8000-000000000001")
  }

  func testANewDescriptorIsNamedByItsIdUnlessGivenAnAgent() {
    let plain = descriptor()
    XCTAssertEqual(plain.agentID, AgentID(plain.id))
    let agent = AgentID()
    XCTAssertEqual(descriptor(agentID: agent).agentID, agent)
  }

  // MARK: Round trip

  func testTheIdentityAndOptOutRoundTripInTheCurrentVersion() throws {
    let store = AgentSessionDescriptorStore(fileURL: fileURL)
    let agent = AgentID()
    let saved = descriptor(generation: try XCTUnwrap(Generation(rawValue: 4)), agentID: agent)
      .settingRotationOptOut(true)
    try store.save([saved])
    XCTAssertEqual(try store.load(), [saved])
    let raw = try JSONSerialization.jsonObject(with: Data(contentsOf: fileURL)) as? [String: Any]
    XCTAssertEqual(raw?["schemaVersion"] as? Int, 5)
    let entry = try XCTUnwrap((raw?["descriptors"] as? [[String: Any]])?.first)
    XCTAssertEqual(entry["agentID"] as? String, agent.description)
    XCTAssertEqual(entry["generation"] as? Int, 4)
    XCTAssertEqual(entry["rotationOptOut"] as? Bool, true)
  }

  func testAnUnreadableAgentIdIsCorruptNeverAGuess() throws {
    let v5 = """
      {"schemaVersion": 5, "descriptors": [{"id": "\(UUID().uuidString)",
        "subscription": {"provider": "claude", "workspace": "personal"}, "model": "opus",
        "project": {"name": "demo", "url": "file:///private/tmp/demo/"}, "agentID": "not-an-id"}]}
      """
    try Data(v5.utf8).write(to: fileURL)
    XCTAssertThrowsError(try AgentSessionDescriptorStore(fileURL: fileURL).load()) { error in
      guard case .corruptData? = error as? AgentSessionDescriptorStoreError else {
        return XCTFail("\(error)")
      }
    }
  }

  // MARK: Copy-and-set

  func testRewritesKeepTheIdentityAndOptOut() throws {
    let agent = AgentID()
    let original = descriptor(generation: try XCTUnwrap(Generation(rawValue: 3)), agentID: agent)
      .settingRotationOptOut(true)
    let rewritten = original.rewritten(id: UUID(), conversation: nil)
    XCTAssertEqual(rewritten.agentID, agent)
    XCTAssertEqual(rewritten.generation.rawValue, 3)
    XCTAssertTrue(rewritten.rotationOptOut)
    let next = AgentRef(agentID: agent, generation: try XCTUnwrap(Generation(rawValue: 4)))
    let identified = original.identified(as: next)
    XCTAssertEqual(identified.agent, next)
    XCTAssertTrue(identified.rotationOptOut)
    XCTAssertEqual(identified.id, original.id)
  }
}
