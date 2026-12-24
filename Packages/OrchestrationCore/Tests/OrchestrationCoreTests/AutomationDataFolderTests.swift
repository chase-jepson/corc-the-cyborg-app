import AgentStateCore
import Foundation
@testable import OrchestrationCore
import XCTest

/// The data folder automation may use (plan §3.7; review-i1a MED-1, M24): never inside a project, never
/// without the helper; and new launches get no automation until every check has passed.
final class AutomationDataFolderTests: XCTestCase {
  private var root: URL!

  override func setUpWithError() throws {
    root = URL(fileURLWithPath: "/private/tmp", isDirectory: true)
      .appendingPathComponent("i1a-fix-data-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
  }

  override func tearDownWithError() throws {
    try? FileManager.default.removeItem(at: root)
  }

  private func folder(_ path: String) throws -> URL {
    let url = root.appendingPathComponent(path, isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
  }

  // MARK: The check (M24)

  /// ⟲ (the reviewer's M24) A data folder inside a project is refused; outside every project it is used.
  func testADataFolderInsideAProjectIsRefused() throws {
    let project = try folder("project")
    let inside = try AgentDataLayout(dataFolder: try folder("project/.commandos"))
    let outside = try AgentDataLayout(dataFolder: try folder("data/CommandOS"))
    let problem = AutomationDataFolder.problem(
      layout: inside, projectRoots: [try folder("other"), project], helperPath: "/h", isExecutable: { _ in true })
    XCTAssertTrue(try XCTUnwrap(problem).hasPrefix("Automation is off: "), "\(String(describing: problem))")
    XCTAssertNil(
      AutomationDataFolder.problem(layout: outside, projectRoots: [project], helperPath: "/h", isExecutable: { _ in true }))
  }

  /// ⟲ A project that IS the data folder by another spelling (a symbolic link) is refused too.
  func testADataFolderReachedByAnotherSpellingIsRefused() throws {
    let data = try folder("real/CommandOS")
    let link = root.appendingPathComponent("link", isDirectory: true)
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: data)
    let layout = try AgentDataLayout(dataFolder: data)
    XCTAssertNotNil(
      AutomationDataFolder.problem(layout: layout, projectRoots: [link], helperPath: "/h", isExecutable: { _ in true }))
  }

  /// ⟲ No helper in the app: automation is off, plainly.
  func testABuildWithoutTheHelperIsRefused() throws {
    let layout = try AgentDataLayout(dataFolder: try folder("data/CommandOS"))
    var asked: [String] = []
    XCTAssertEqual(
      AutomationDataFolder.problem(layout: layout, projectRoots: [], helperPath: "/app/helper") {
        asked.append($0)
        return false
      },
      "Automation is off: this build has no commandos-agent helper.")
    XCTAssertEqual(asked, ["/app/helper"])
  }

  // MARK: The gate (MED-1)

  /// ⟲ New launches get no automation while a check runs; once every check passed, they do.
  func testLaunchesWaitForEveryRunningCheck() {
    var gate = AutomationStartGate()
    XCTAssertNil(gate.offReason)
    let atLaunch = gate.beginCheck()
    XCTAssertEqual(gate.offReason, AutomationStartGate.checkingReason)
    let opened = gate.beginCheck()
    gate.finish(atLaunch, problem: nil)
    XCTAssertEqual(gate.offReason, AutomationStartGate.checkingReason, "another check still runs")
    gate.finish(opened, problem: nil)
    XCTAssertNil(gate.offReason)
  }

  /// ⟲ A failed check keeps automation off for the run: a later check that passes, or one that finishes
  /// after it, never turns it back on. A problem known up front stays too.
  func testAFailedCheckStaysOff() {
    var gate = AutomationStartGate()
    let first = gate.beginCheck()
    let second = gate.beginCheck()
    gate.finish(second, problem: "Automation is off: inside a project")
    gate.finish(first, problem: nil)
    XCTAssertEqual(gate.offReason, "Automation is off: inside a project")
    gate.finish(gate.beginCheck(), problem: "Automation is off: another")
    XCTAssertEqual(gate.offReason, "Automation is off: inside a project", "the first problem stays")
    XCTAssertEqual(AutomationStartGate(problem: "bad path").offReason, "bad path")
  }
}
