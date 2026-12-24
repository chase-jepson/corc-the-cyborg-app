import GitPanelCore
import XCTest
@testable import WorktreeCore

final class BranchesInOtherCopiesTests: XCTestCase {
  private let base = "/private/tmp/branchesinothercopies-\(UUID().uuidString)"

  private var listed: [GitWorktree] {
    [
      GitWorktree(path: base + "/repo", head: "a", branch: "main"),
      GitWorktree(path: base + "/repo.worktrees/fix", head: "b", branch: "cos/fix"),
      GitWorktree(path: base + "/repo.worktrees/gone", head: "c", branch: "cos/gone", isPrunable: true),
      GitWorktree(path: base + "/repo.worktrees/detached", head: "d", branch: nil, isDetached: true),
    ]
  }

  func testFromYourFolderEveryCopysBranchIsTaken() {
    let taken = BranchesInOtherCopies.find(listed: listed, directory: base + "/repo")
    XCTAssertEqual(taken, ["cos/fix": base + "/repo.worktrees/fix", "cos/gone": base + "/repo.worktrees/gone"])
  }

  func testFromACopyYourFoldersBranchIsTakenButItsOwnIsNot() {
    let taken = BranchesInOtherCopies.find(listed: listed, directory: base + "/repo.worktrees/fix/sub")
    XCTAssertEqual(Set(taken.keys), ["main", "cos/gone"])
  }

  private let copy = "/private/tmp/r.worktrees/x"

  private func message(_ standardError: String, locations: [GitPanelLocation]) -> String? {
    BranchesInOtherCopies.switchRefusedMessage(standardError: standardError, branch: "cos/x", locations: locations)
  }

  func testRecognizesBothGitWordings() {
    let new = "fatal: 'cos/x' is already used by worktree at '\(copy)'\n"
    let old = "fatal: 'cos/x' is already checked out at '\(copy)'\n"
    XCTAssertEqual(message(new, locations: []), "cos/x is checked out in another folder: \(copy).")
    XCTAssertEqual(message(old, locations: []), "cos/x is checked out in another folder: \(copy).")
    XCTAssertNil(message("error: pathspec 'x' did not match", locations: []))
  }

  func testPointsAtShowingOnlyWhenTheCopyIsListed() {
    let listed = [GitPanelLocation(directory: copy + "/sub", branch: "cos/x")]
    let refused = "fatal: 'cos/x' is already used by worktree at '\(copy)'"
    XCTAssertEqual(
      message(refused, locations: listed),
      "cos/x is checked out in another folder: \(copy). Pick it under Showing: to see its changes.")
    let elsewhere = [GitPanelLocation(directory: "/private/tmp/r.worktrees/other", branch: "cos/other")]
    XCTAssertEqual(message(refused, locations: elsewhere), "cos/x is checked out in another folder: \(copy).")
  }
  func testOutsideEveryWorktreeEveryBranchIsTaken() {
    let taken = BranchesInOtherCopies.find(listed: listed, directory: base + "/elsewhere")
    XCTAssertEqual(Set(taken.keys), ["main", "cos/fix", "cos/gone"])
  }
}
