import Foundation
import XCTest

@testable import SnapshotCore

/// A normal launch must stay a normal launch; only the explicit flag makes a snapshot run, and a
/// broken flag must stop the app rather than open its windows on screen.
final class SnapshotLaunchTests: XCTestCase {
  private let executable = "/Applications/Corc the Cyborg.app/Contents/MacOS/Corc the Cyborg"
  private let root = "/private/tmp/commandos-snapshot/run-1"

  func testALaunchWithoutTheFlagIsNormal() {
    XCTAssertEqual(SnapshotLaunch.parse(arguments: [executable]), .normal)
    XCTAssertEqual(SnapshotLaunch.parse(arguments: [executable, "-NSDocumentRevisionsDebugMode", "YES"]), .normal)
    XCTAssertEqual(SnapshotLaunch.parse(arguments: []), .normal)
    XCTAssertEqual(SnapshotLaunch.parse(arguments: [executable, "--commandos-snapshotX", root]), .normal)
  }

  func testTheFlagAndARunFolderMakeASnapshotRun() {
    XCTAssertEqual(
      SnapshotLaunch.parse(arguments: [executable, "-ApplePersistenceIgnoreState", "YES", "--commandos-snapshot", root]),
      .snapshot(SnapshotRun(root: URL(fileURLWithPath: root, isDirectory: true))))
  }

  func testTheRunFolderIsSpelledOutInFull() {
    guard case .snapshot(let run) = SnapshotLaunch.parse(
      arguments: [executable, "--commandos-snapshot", "/tmp/commandos-snapshot/./run-1/"])
    else { return XCTFail("expected a snapshot run") }
    XCTAssertEqual(run.root.path, root)
  }

  func testABrokenFlagIsRefusedNotIgnored() {
    for arguments in [
      [executable, "--commandos-snapshot"],
      [executable, "--commandos-snapshot", "-ApplePersistenceIgnoreState"],
      [executable, "--commandos-snapshot", "relative/run"],
      [executable, "--commandos-snapshot", root, "--commandos-snapshot", root],
    ] {
      guard case .invalid(let reason) = SnapshotLaunch.parse(arguments: arguments) else {
        XCTFail("\(arguments) should be refused")
        continue
      }
      XCTAssertTrue(reason.contains("--commandos-snapshot"), reason)
    }
  }

  func testTheRunFolderLayout() {
    let run = SnapshotRun(root: URL(fileURLWithPath: root, isDirectory: true))
    XCTAssertEqual(run.specURL.path, "\(root)/spec.json")
    XCTAssertEqual(run.homeURL.path, "\(root)/home")
    XCTAssertEqual(run.outputURL.path, "\(root)/out")
    XCTAssertEqual(run.defaultsSuitePath, "\(root)/prefs/dev.commandos.snapshot")
  }

  func testAMissingSpecFileMeansTheStandardSpec() throws {
    let folder = try temporaryFolder()
    XCTAssertEqual(try SnapshotRun(root: folder).loadSpec(), .standard)
  }

  func testASpecFileIsReadAndChecked() throws {
    let folder = try temporaryFolder()
    let run = SnapshotRun(root: folder)
    try Data(#"{"appearances": ["dark"]}"#.utf8).write(to: run.specURL)
    XCTAssertEqual(try run.loadSpec().appearances, [.dark])
    try Data(#"{"appearance": ["dark"]}"#.utf8).write(to: run.specURL)
    XCTAssertThrowsError(try run.loadSpec())
  }

  private func temporaryFolder() throws -> URL {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("snapshot-launch-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
    return folder
  }
}
