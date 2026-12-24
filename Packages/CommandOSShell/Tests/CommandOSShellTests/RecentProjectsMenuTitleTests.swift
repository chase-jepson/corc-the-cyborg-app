import XCTest

@testable import CommandOSShell

/// The project menus list recents by folder name; two folders with the same name must not look the
/// same (the old sidebar's path tooltip is gone).
final class RecentProjectsMenuTitleTests: XCTestCase {
  private func project(_ path: String) -> ProjectContext {
    ProjectContext(url: URL(fileURLWithPath: path))
  }

  func testAUniqueNameIsJustTheName() {
    let titles = RecentProjects.menuTitles([project("/private/tmp/a/app"), project("/private/tmp/b/site")])
    XCTAssertEqual(titles, ["/private/tmp/a/app": "app", "/private/tmp/b/site": "site"])
  }

  func testTheSameNameTwiceAddsEachParentFolder() {
    let titles = RecentProjects.menuTitles([
      project("/private/tmp/a/app"), project("/private/tmp/b/app"), project("/private/tmp/b/site"),
    ])
    XCTAssertEqual(
      titles,
      ["/private/tmp/a/app": "app — a", "/private/tmp/b/app": "app — b", "/private/tmp/b/site": "site"])
  }
}
