import XCTest
@testable import WorktreeCore

final class PathIdentityContainsTests: XCTestCase {
  private let base = "/private/tmp/pathidentitycontains-\(UUID().uuidString)"

  func testASiblingWithTheSamePrefixIsNotInside() {
    XCTAssertFalse(PathIdentity.contains(base + "/repo", base + "/repo.worktrees/x"))
    XCTAssertFalse(PathIdentity.contains(base + "/repo", base + "/repo2"))
  }

  func testAFolderContainsItselfAndItsDescendants() {
    XCTAssertTrue(PathIdentity.contains(base + "/repo", base + "/repo"))
    XCTAssertTrue(PathIdentity.contains(base + "/repo", base + "/repo/sub/deeper"))
  }
}
