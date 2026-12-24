import CommandOSShell
import Foundation
import SessionAllocation
import XCTest

@testable import SessionPaneCore

/// WS-agent-depth (v1) persistence half: a descriptor is LAUNCH INTENT (subscription + model +
/// project), not a live process — a killed PTY child cannot be resurrected across an app relaunch, so
/// this store's contract is "save/load launch intent," never "reconnect a session." Round-trip,
/// schema-version, and corrupt-file behavior are the load-bearing guarantees; every test here uses a
/// throwaway temp file, never a real agent process.
final class AgentSessionDescriptorStoreTests: XCTestCase {
  private var fileURL: URL!

  override func setUp() {
    super.setUp()
    fileURL = FileManager.default.temporaryDirectory
      .appendingPathComponent("agent-session-descriptor-store-tests-\(UUID().uuidString).json")
  }

  override func tearDown() {
    try? FileManager.default.removeItem(at: fileURL)
    fileURL = nil
    super.tearDown()
  }

  private func makeDescriptor(id: UUID = UUID()) -> AgentSessionDescriptor {
    AgentSessionDescriptor(
      id: id, subscription: .claudePersonal, model: "haiku",
      project: ProjectContext(name: "command-os", url: URL(fileURLWithPath: "/tmp/command-os")))
  }

  // MARK: Round trip

  func testLoadReturnsEmptyWhenNoFileExistsYet() throws {
    let store = AgentSessionDescriptorStore(fileURL: fileURL)
    XCTAssertEqual(try store.load(), [])
  }

  func testSaveThenLoadRoundTripsDescriptors() throws {
    let store = AgentSessionDescriptorStore(fileURL: fileURL)
    let descriptors = [makeDescriptor(), makeDescriptor()]
    try store.save(descriptors)
    XCTAssertEqual(try store.load(), descriptors)
  }

  func testSaveOverwritesPreviousContents() throws {
    let store = AgentSessionDescriptorStore(fileURL: fileURL)
    try store.save([makeDescriptor()])
    let second = [makeDescriptor(), makeDescriptor()]
    try store.save(second)
    XCTAssertEqual(try store.load(), second)
  }

  // MARK: Corrupt-file handling — fail closed, never crash, never silently return an empty/partial list

  func testLoadThrowsOnCorruptData() throws {
    try Data("not json at all".utf8).write(to: fileURL)
    let store = AgentSessionDescriptorStore(fileURL: fileURL)
    XCTAssertThrowsError(try store.load()) { error in
      guard case AgentSessionDescriptorStoreError.corruptData = error else {
        return XCTFail("expected corruptData, got \(error)")
      }
    }
  }

  func testLoadThrowsOnUnsupportedSchemaVersion() throws {
    let envelope = """
      {"schemaVersion": 999, "descriptors": []}
      """
    try Data(envelope.utf8).write(to: fileURL)
    let store = AgentSessionDescriptorStore(fileURL: fileURL)
    XCTAssertThrowsError(try store.load()) { error in
      XCTAssertEqual(error as? AgentSessionDescriptorStoreError, .unsupportedSchemaVersion(999))
    }
  }
}

/// Schema v2 adds the resumable conversation. Older (v1) files must still load — never refused, never
/// overwritten — and a v2 save must round-trip the conversation.
final class AgentSessionDescriptorStoreSchemaTests: XCTestCase {
  private var fileURL: URL!

  override func setUp() {
    super.setUp()
    fileURL = FileManager.default.temporaryDirectory
      .appendingPathComponent("agent-session-descriptor-schema-tests-\(UUID().uuidString).json")
  }

  override func tearDown() {
    try? FileManager.default.removeItem(at: fileURL)
    super.tearDown()
  }

  func testCurrentSchemaIsVersionFive() {
    XCTAssertEqual(AgentSessionDescriptorStore.currentSchemaVersion, 5)
  }

  func testLoadsAVersionOneFileWithoutConversations() throws {
    let id = UUID()
    let v1 = """
      {"schemaVersion": 1, "descriptors": [{"id": "\(id.uuidString)",
        "subscription": {"provider": "claude", "workspace": "personal"}, "model": "haiku",
        "project": {"name": "demo", "url": "file:///private/tmp/demo/"}}]}
      """
    try Data(v1.utf8).write(to: fileURL)
    let loaded = try AgentSessionDescriptorStore(fileURL: fileURL).load()
    XCTAssertEqual(loaded.map(\.id), [id])
    XCTAssertNil(loaded.first?.conversation)
  }

  func testRoundTripsConversationAndWritesCurrentVersion() throws {
    let store = AgentSessionDescriptorStore(fileURL: fileURL)
    let conversation = AgentConversation(
      sessionID: "5f0c1d7e-0000-4000-8000-000000000001", startedAt: Date(timeIntervalSince1970: 1_000))
    let descriptor = AgentSessionDescriptor(
      id: UUID(), subscription: .claudePersonal, model: "haiku",
      project: ProjectContext(name: "demo", url: URL(fileURLWithPath: "/private/tmp/demo")),
      conversation: conversation)
    try store.save([descriptor])
    XCTAssertEqual(try store.load(), [descriptor])
    let raw = try JSONSerialization.jsonObject(with: Data(contentsOf: fileURL)) as? [String: Any]
    XCTAssertEqual(raw?["schemaVersion"] as? Int, AgentSessionDescriptorStore.currentSchemaVersion)
  }

  func testStillRefusesAFutureVersion() throws {
    try Data(#"{"schemaVersion": 6, "descriptors": []}"#.utf8).write(to: fileURL)
    XCTAssertThrowsError(try AgentSessionDescriptorStore(fileURL: fileURL).load()) { error in
      XCTAssertEqual(error as? AgentSessionDescriptorStoreError, .unsupportedSchemaVersion(6))
    }
  }

  // MARK: Schema v3 — the agent's own copy

  static let worktree = AgentWorktree(
    path: "/private/tmp/demo.worktrees/fix-login", branch: "cos/fix-login",
    baseCommit: "1503a98c812d02e65daf37e8528e9f5050646efe", baseBranch: "main",
    launchDirectory: "/private/tmp/demo.worktrees/fix-login/apps/web", repositoryToplevel: "/private/tmp/demo")

  /// A file exactly as a v2 build wrote it (conversation, no worktree) must load unchanged.
  func testLoadsALiteralVersionTwoFile() throws {
    let id = UUID()
    let v2 = """
      {"schemaVersion": 2, "descriptors": [{"id": "\(id.uuidString)",
        "subscription": {"provider": "codex", "workspace": "personal"}, "model": "gpt-5.5",
        "project": {"name": "demo", "url": "file:///private/tmp/demo/"},
        "conversation": {"sessionID": "019a0000-0000-7000-8000-000000000001", "startedAt": 1000}}]}
      """
    try Data(v2.utf8).write(to: fileURL)
    let loaded = try AgentSessionDescriptorStore(fileURL: fileURL).load()
    XCTAssertEqual(loaded.map(\.id), [id])
    XCTAssertEqual(loaded.first?.conversation?.sessionID, "019a0000-0000-7000-8000-000000000001")
    XCTAssertNil(loaded.first?.worktree)
    XCTAssertEqual(loaded.first?.launchDirectory, "/private/tmp/demo")
  }

  func testRoundTripsTheWorktreeAndWritesTheCurrentVersion() throws {
    let store = AgentSessionDescriptorStore(fileURL: fileURL)
    let descriptor = AgentSessionDescriptor(
      id: UUID(), subscription: .claudePersonal, model: "haiku",
      project: ProjectContext(name: "demo", url: URL(fileURLWithPath: "/private/tmp/demo")),
      conversation: AgentConversation(sessionID: "5f0c1d7e-0000-4000-8000-000000000001", startedAt: Date(timeIntervalSince1970: 1_000)),
      worktree: Self.worktree)
    try store.save([descriptor])
    let loaded = try store.load()
    XCTAssertEqual(loaded, [descriptor])
    XCTAssertEqual(loaded.first?.worktree, Self.worktree)
    XCTAssertEqual(loaded.first?.launchDirectory, "/private/tmp/demo.worktrees/fix-login/apps/web")
    let raw = try JSONSerialization.jsonObject(with: Data(contentsOf: fileURL)) as? [String: Any]
    XCTAssertEqual(raw?["schemaVersion"] as? Int, AgentSessionDescriptorStore.currentSchemaVersion)
  }

  // MARK: Schema v4 — the copy was removed

  /// ⟲ A file exactly as a v3 build wrote it (worktree, no removal mark) must load unchanged.
  func testLoadsALiteralVersionThreeFile() throws {
    let id = UUID()
    let v3 = """
      {"schemaVersion": 3, "descriptors": [{"id": "\(id.uuidString)",
        "subscription": {"provider": "claude", "workspace": "personal"}, "model": "haiku",
        "project": {"name": "demo", "url": "file:///private/tmp/demo/"},
        "worktree": {"path": "/private/tmp/demo.worktrees/fix-login", "branch": "cos/fix-login",
          "baseCommit": "1503a98c812d02e65daf37e8528e9f5050646efe", "baseBranch": "main",
          "launchDirectory": "/private/tmp/demo.worktrees/fix-login/apps/web",
          "repositoryToplevel": "/private/tmp/demo"}}]}
      """
    try Data(v3.utf8).write(to: fileURL)
    let loaded = try AgentSessionDescriptorStore(fileURL: fileURL).load()
    XCTAssertEqual(loaded.first?.worktree, Self.worktree)
    XCTAssertNil(loaded.first?.worktreeRemovedAt)
    XCTAssertEqual(loaded.first?.isWorktreeRemoved, false)
  }

  /// ⟲ The removal mark survives a save and load, and a relaunch-style rewrite keeps it.
  func testRoundTripsTheRemovalMarkAndRewriteKeepsIt() throws {
    let store = AgentSessionDescriptorStore(fileURL: fileURL)
    let removed = AgentSessionDescriptor(
      id: UUID(), subscription: .claudePersonal, model: "haiku",
      project: ProjectContext(name: "demo", url: URL(fileURLWithPath: "/private/tmp/demo")), worktree: Self.worktree
    ).markingWorktreeRemoved(at: Date(timeIntervalSince1970: 2_000))
    try store.save([removed])
    let loaded = try store.load()
    XCTAssertEqual(loaded, [removed])
    XCTAssertEqual(loaded.first?.isWorktreeRemoved, true)
    XCTAssertEqual(loaded.first?.rewritten(id: UUID(), conversation: nil).worktreeRemovedAt, Date(timeIntervalSince1970: 2_000))
  }

  /// The agent's number (its name, "claude·personal·opus 2") survives a save and load and a
  /// relaunch-style rewrite; a file saved before numbers loads with none, in the same schema version.
  func testRoundTripsTheNameNumberAndLoadsFilesWithoutOne() throws {
    let store = AgentSessionDescriptorStore(fileURL: fileURL)
    let numbered = AgentSessionDescriptor(
      id: UUID(), subscription: .claudePersonal, model: "opus",
      project: ProjectContext(name: "demo", url: URL(fileURLWithPath: "/private/tmp/demo")), nameOrdinal: 2)
    let older = AgentSessionDescriptor(
      id: UUID(), subscription: .claudePersonal, model: "opus",
      project: ProjectContext(name: "demo", url: URL(fileURLWithPath: "/private/tmp/demo")))
    try store.save([numbered, older])
    let loaded = try store.load()
    XCTAssertEqual(loaded.map(\.nameOrdinal), [2, nil])
    XCTAssertEqual(loaded.first?.rewritten(id: UUID(), conversation: nil).nameOrdinal, 2)
    XCTAssertEqual(AgentSessionDescriptorStore.currentSchemaVersion, 5)
  }

  /// Copy-and-set: a relaunch or a Codex id capture rewrites id + conversation and must never drop
  /// the copy the agent runs in.
  func testRewrittenKeepsTheWorktree() {
    let descriptor = AgentSessionDescriptor(
      id: UUID(), subscription: .claudePersonal, model: "haiku",
      project: ProjectContext(name: "demo", url: URL(fileURLWithPath: "/private/tmp/demo")),
      conversation: nil, worktree: Self.worktree)
    let rewritten = descriptor.rewritten(
      id: UUID(), conversation: AgentConversation(sessionID: "x", startedAt: Date(timeIntervalSince1970: 1)))
    XCTAssertEqual(rewritten.worktree, Self.worktree)
  }
}
