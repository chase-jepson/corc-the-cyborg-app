import XCTest
@testable import CommandOSShell

final class ProjectContextTests: XCTestCase {
  func testFolderURLTakesFolderNameAndPathIdentity() {
    let url = URL(fileURLWithPath: "/private/tmp/commandos-test/sample-project")
    let project = ProjectContext(url: url)
    XCTAssertEqual(project.name, "sample-project")
    XCTAssertEqual(project.id, "/private/tmp/commandos-test/sample-project")
  }

  func testSameFolderIsSameProjectIdentity() {
    let url = URL(fileURLWithPath: "/tmp/demo")
    XCTAssertEqual(ProjectContext(url: url).id, ProjectContext(name: "renamed", url: url).id)
  }

  // MARK: displayPath — the window subtitle

  private let home = "/private/tmp/home"

  func testDisplayPathShowsTheHomeFolderItselfAsTilde() {
    let project = ProjectContext(url: URL(fileURLWithPath: home, isDirectory: true))
    XCTAssertEqual(project.displayPath(home: home), "~")
  }

  func testDisplayPathShowsAFolderUnderHomeFromTilde() {
    let project = ProjectContext(url: URL(fileURLWithPath: "\(home)/projects/app", isDirectory: true))
    XCTAssertEqual(project.displayPath(home: home), "~/projects/app")
  }

  func testDisplayPathLeavesASiblingThatOnlySharesTheHomePrefixUnchanged() {
    let project = ProjectContext(url: URL(fileURLWithPath: "/private/tmp/home2/x", isDirectory: true))
    XCTAssertEqual(project.displayPath(home: home), "/private/tmp/home2/x")
  }

  func testDisplayPathLeavesAFolderOutsideHomeUnchanged() {
    let project = ProjectContext(url: URL(fileURLWithPath: "/private/tmp/elsewhere/app", isDirectory: true))
    XCTAssertEqual(project.displayPath(home: home), "/private/tmp/elsewhere/app")
  }
}
