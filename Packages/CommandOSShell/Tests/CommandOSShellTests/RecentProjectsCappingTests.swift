import CommandOSShell
import Foundation
import XCTest

/// Opening a project past the 12-project cap drops the oldest recents. A project whose editor tabs
/// hold unsaved edits never drops off that way: its tabs are remembered (owner ruling 2026-10-01), and
/// its edits must stay one click away in the project menu, not only in the quit alert.
final class RecentProjectsCappingTests: XCTestCase {
  private let projects = ["a", "b", "c", "d"].map { ProjectContext(url: URL(fileURLWithPath: "/private/tmp/\($0)")) }

  func testTheOldestProjectsDropOffPastTheLimit() {
    XCTAssertEqual(RecentProjects.capped(projects, limit: 2, keeping: []), Array(projects.prefix(2)))
  }

  func testAProjectWithUnsavedTabsStaysAndTheNextOldestDropsInstead() {
    let kept = RecentProjects.capped(projects, limit: 2, keeping: [projects[3].id])

    XCTAssertEqual(kept, [projects[0], projects[3]])
  }

  /// The caller keeps the project it just opened too; when every project must stay, the list goes past
  /// the limit rather than drop one.
  func testTheListGoesPastTheLimitRatherThanDropAProjectItMustKeep() {
    XCTAssertEqual(RecentProjects.capped(projects, limit: 2, keeping: Set(projects.map(\.id))), projects)
  }

  func testAListWithinTheLimitIsUnchanged() {
    XCTAssertEqual(RecentProjects.capped(projects, limit: 12, keeping: []), projects)
  }
}
