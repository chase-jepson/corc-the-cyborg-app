import CommandOSShell
import Foundation
import XCTest

/// Settings ▸ General ▸ Clear Recent Projects (owner call 2026-09-30): the open project stays, and so
/// does every project with a running shell or agent — otherwise its sessions could not be reached
/// from the sidebar.
final class RecentProjectsClearingTests: XCTestCase {
  private let a = ProjectContext(url: URL(fileURLWithPath: "/private/tmp/a"))
  private let b = ProjectContext(url: URL(fileURLWithPath: "/private/tmp/b"))
  private let c = ProjectContext(url: URL(fileURLWithPath: "/private/tmp/c"))
  private let d = ProjectContext(url: URL(fileURLWithPath: "/private/tmp/d"))

  func testTheOpenProjectStays() {
    XCTAssertEqual(RecentProjects.keptWhenClearing([a, b, c], open: b.id, withRunningSessions: []), [b])
  }

  func testProjectsWithRunningSessionsStayInTheirOrder() {
    XCTAssertEqual(
      RecentProjects.keptWhenClearing([a, b, c, d], open: c.id, withRunningSessions: [d.id, a.id]), [a, c, d])
  }

  func testWithNothingOpenOrRunningEverythingGoes() {
    XCTAssertEqual(RecentProjects.keptWhenClearing([a, b], open: nil, withRunningSessions: []), [])
  }

  func testARunningProjectThatIsNotARecentIsNotAdded() {
    XCTAssertEqual(RecentProjects.keptWhenClearing([a], open: nil, withRunningSessions: [b.id]), [])
  }
}
