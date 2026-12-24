import PlaybookRunner
import WorktreeCore
import XCTest

final class PlaybookCopyNameTests: XCTestCase {
  /// A playbook id has at most 31 characters (plan §3.1), so its copy's task name `playbook-<id>`
  /// fits the worktree slug cap whole: two playbooks never share a copy branch.
  func testTheLongestIDKeepsItsWholeNameInTheCopyBranch() {
    let longestID = String(repeating: "a", count: 31)

    let taskName = PlaybookCopyName.taskName(forPlaybookID: longestID)

    XCTAssertEqual(taskName, "playbook-\(longestID)")
    XCTAssertEqual(WorktreeNaming.slug(taskName), taskName)
  }
}
