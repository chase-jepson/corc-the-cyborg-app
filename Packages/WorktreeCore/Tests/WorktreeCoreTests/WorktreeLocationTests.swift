import XCTest
@testable import WorktreeCore

/// Synthetic paths under a unique /private/tmp folder that never exists: `PathIdentity` resolves the
/// nearest existing ancestor (/private/tmp) and keeps the rest, so no filesystem setup is needed.
final class WorktreeLocationTests: XCTestCase {
  private let base = "/private/tmp/worktreelocation-\(UUID().uuidString)"

  func testRootIsASiblingNamedAfterTheRepository() throws {
    let root = try WorktreeLocation.root(repositoryToplevel: base + "/command-os", existingWorktrees: [base + "/command-os"])
    XCTAssertEqual(root, base + "/command-os.worktrees")
  }

  func testRootIsCanonicalEvenWhenGivenTheTmpSymlink() throws {
    let tmpForm = base.replacingOccurrences(of: "/private/tmp", with: "/tmp") + "/repo"
    XCTAssertEqual(try WorktreeLocation.root(repositoryToplevel: tmpForm, existingWorktrees: []), base + "/repo.worktrees")
  }

  func testRootIsAllowedWhenExistingWorktreesLiveInsideIt() throws {
    let root = try WorktreeLocation.root(
      repositoryToplevel: base + "/repo",
      existingWorktrees: [base + "/repo", base + "/repo.worktrees/fix"])
    XCTAssertEqual(root, base + "/repo.worktrees")
  }

  func testRefusesRootInsideAnExistingWorktree() {
    XCTAssertThrowsError(try WorktreeLocation.root(
      repositoryToplevel: base + "/outer/repo",
      existingWorktrees: [base + "/outer/repo", base + "/outer"])
    ) { error in
      XCTAssertEqual(error as? WorktreeError, .worktreeRootInsideRepository(path: base + "/outer/repo.worktrees"))
    }
  }

  func testRefusesRootInsideTheRepositoryItself() {
    XCTAssertThrowsError(try WorktreeLocation.root(repositoryToplevel: "/", existingWorktrees: ["/"]))
  }

  func testPathAppendsTheFolderName() {
    XCTAssertEqual(WorktreeLocation.path(root: base + "/repo.worktrees", folderName: "fix"), base + "/repo.worktrees/fix")
  }
}
