import AgentStateCore
import Foundation
import PlaybookCore
import PlaybookRunner
import XCTest

@testable import ProjectMoveCore

/// MV1 #5, B3: the residue scan finds the old paths ignoring case and in every spelling a file holds them,
/// and the old keys; a hit in a keyed value, a key-named folder, the held-runs index or the defaults export
/// fails; history is counted.
final class ProjectMoveResidueTests: XCTestCase {
  private var fixture: MoveFixture!
  private var repo: String { fixture.oldRoot.path }

  override func setUpWithError() throws { fixture = try MoveFixture() }
  override func tearDown() { fixture?.remove() }

  private func scan(_ keys: [ProjectMoveOldKey] = [], defaults: String? = nil) throws -> ProjectMoveResidueReport {
    ProjectMoveResidue.scan(fixture.sources, move: try fixture.move(), oldKeys: keys, defaultsExport: defaults)
  }

  /// ⟲ (mutant: a case-sensitive residue match) a keyed value left in another spelling of the old folder.
  func testAKeyedValueInAnotherSpellingOfTheOldFolderFails() throws {
    try fixture.saveSessions([fixture.session(project: repo.uppercased() + "/App")])

    let report = try scan()

    XCTAssertEqual(report.problems.count, 1, "\(report.problems)")
    XCTAssertEqual(report.problems.first?.hasPrefix("A saved session still names an old folder"), true, "\(report.problems)")
  }

  /// ⟲ (mutant: a case-sensitive residue match) the defaults export, in any case and as JSON writes a path.
  func testTheDefaultsExportFailsInAnySpelling() throws {
    let upper = "<string>\(repo.uppercased())</string>"
    let escaped = #"{"recent":[""# + repo.replacingOccurrences(of: "/", with: "\\/") + #"\/App"]}"#

    XCTAssertEqual(try scan(defaults: upper).problems, ["The settings of Corc the Cyborg still name an old path or key."])
    XCTAssertEqual(try scan(defaults: escaped).problems, ["The settings of Corc the Cyborg still name an old path or key."])
    XCTAssertEqual(try scan(defaults: "<string>\(fixture.newRoot.path)</string>").problems, [])
    XCTAssertEqual(try scan(defaults: "<string>\(fixture.lanes.path)/x</string>").problems, [])
  }

  /// ⟲ (mutant: no key-hash residue search) a folder still named by an old key, and an old key in the
  /// held-runs index.
  func testAnOldKeyLeftBehindFails() throws {
    let folder = try fixture.messageFolder(for: repo)
    let messageKey = ProjectMoveOldKey(kind: .messages, key: folder.lastPathComponent)
    let playbookKey = ProjectMoveOldKey(kind: .playbooks, key: PlaybookDataFolder.projectKey(for: fixture.key(repo)))
    try FileManager.default.createDirectory(at: fixture.playbooks.url, withIntermediateDirectories: true)
    try Data(#"{"runs":["\#(playbookKey.key)/security/2026-01-01-000000-abcd"]}"#.utf8)
      .write(to: fixture.playbooks.heldRunsFile)

    let report = try scan([messageKey, playbookKey])

    XCTAssertEqual(report.problems, [
      "messages/\(folder.lastPathComponent) is still there.",
      "playbooks/held-runs.json still names an old path or key.",
    ])
  }

  /// Old paths in history are counted, not failed; a path that only starts with the old name is not one.
  func testHistoryIsCountedNotFailed() throws {
    let handoffs = fixture.data.appendingPathComponent("agents/a-1/handoffs", isDirectory: true)
    try FileManager.default.createDirectory(at: handoffs, withIntermediateDirectories: true)
    try Data("Read \(repo)/docs/x.md and \(repo.lowercased())/y, not \(fixture.lanes.path)/z.\n".utf8)
      .write(to: handoffs.appendingPathComponent("1-x.md"))
    try Data("old \(repo)\n".utf8).write(to: handoffs.appendingPathComponent("1-x.md.before-move-20260101-000000"))

    let report = try scan()

    XCTAssertEqual(report.problems, [])
    XCTAssertEqual(report.history, [ProjectMoveResidueReport.History(place: "agents", files: 1, hits: 2)])
  }

  func testAFreshDataFolderIsClean() throws {
    let report = try scan()

    XCTAssertTrue(report.isClean)
    XCTAssertEqual(report.history, [])
  }
}
