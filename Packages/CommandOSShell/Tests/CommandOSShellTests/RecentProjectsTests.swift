import Foundation
import XCTest

@testable import CommandOSShell

/// A recent project whose folder is missing must not be opened at launch (it opened with a modal
/// error), but it stays in recents: the folder may be on a drive that is not connected.
final class RecentProjectsTests: XCTestCase {
  func testMissingListsTheRecentsWhoseFolderIsNotThere() {
    let projects = ["/p/unmounted", "/p/two"].map { ProjectContext(url: URL(fileURLWithPath: $0)) }
    let present: Set<String> = ["/p/two"]

    XCTAssertEqual(RecentProjects.missing(projects, directoryExists: present.contains), ["/p/unmounted"])
  }

  func testLaunchSelectsTheMostRecentProjectWhoseFolderIsThere() {
    let projects = ["/p/unmounted", "/p/two", "/p/three"].map { ProjectContext(url: URL(fileURLWithPath: $0)) }

    XCTAssertEqual(RecentProjects.launchSelection(projects, missing: ["/p/unmounted"]), "/p/two")
  }

  /// QA pass 4 Q3: switching projects does not reorder Recents, so "the first recent" was not the
  /// project open at quit. Relaunch reopens that one.
  func testLaunchReopensTheProjectOpenAtQuit() {
    let projects = ["/p/one", "/p/two", "/p/three"].map { ProjectContext(url: URL(fileURLWithPath: $0)) }

    XCTAssertEqual(RecentProjects.launchSelection(projects, missing: [], lastOpen: "/p/three"), "/p/three")
  }

  func testLaunchFallsBackToTheFirstRecentWhenTheLastOpenProjectIsGone() {
    let projects = ["/p/one", "/p/two"].map { ProjectContext(url: URL(fileURLWithPath: $0)) }

    XCTAssertEqual(RecentProjects.launchSelection(projects, missing: ["/p/two"], lastOpen: "/p/two"), "/p/one")
    XCTAssertEqual(RecentProjects.launchSelection(projects, missing: [], lastOpen: "/p/removed"), "/p/one")
    XCTAssertEqual(RecentProjects.launchSelection(projects, missing: [], lastOpen: nil), "/p/one")
  }

  func testLaunchSelectsNothingWhenNoFolderIsThere() {
    let projects = [ProjectContext(url: URL(fileURLWithPath: "/p/gone"))]
    XCTAssertNil(RecentProjects.launchSelection(projects, missing: ["/p/gone"]))
  }

  func testIsDirectoryIsFalseForAMissingPathAndForAFile() throws {
    let folder = FileManager.default.temporaryDirectory
      .appendingPathComponent("RecentProjectsTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let file = folder.appendingPathComponent("file.txt")
    try Data("x".utf8).write(to: file)

    XCTAssertTrue(RecentProjects.isDirectory(folder.path))
    XCTAssertFalse(RecentProjects.isDirectory(file.path))
    XCTAssertFalse(RecentProjects.isDirectory(folder.appendingPathComponent("gone").path))
  }
}
