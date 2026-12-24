import Foundation
import XCTest

@testable import ProjectMoveCore

/// MV1 #3: paths match by whole components, never by string prefix; on a volume that ignores case two
/// spellings of one folder match. Nothing here depends on whether the two code folders exist.
final class ProjectMoveMatchTests: XCTestCase {
  private var fixture: MoveFixture!

  override func setUpWithError() throws { fixture = try MoveFixture() }
  override func tearDown() { fixture?.remove() }

  /// ⟲ (mutant: string-prefix matching) `/x/command-os-lanes` is never re-keyed by a move of `/x/command-os`.
  func testAFolderWhoseNameStartsWithTheOldNameIsNotMoved() throws {
    let move = try fixture.move()
    let lanes = fixture.lanes.path + "/mv1-wt"

    XCTAssertNil(move.rewrite(lanes))
    XCTAssertNil(move.rewrite(fixture.parent.path + "/command-osx"))
    XCTAssertEqual(move.rewrite(fixture.oldRoot.path + "/App"), fixture.newRoot.path + "/App")
    XCTAssertEqual(move.rewrite(fixture.oldRoot.path), fixture.newRoot.path)
  }

  func testTheCopiesFolderMovesWithTheCodeFolder() throws {
    let move = try fixture.move()

    XCTAssertEqual(move.rewrite(fixture.worktrees.path + "/fix-1/App"), fixture.newWorktrees.path + "/fix-1/App")
    XCTAssertNil(move.rewrite(fixture.parent.path + "/command-os.worktreesx/a"))
  }

  /// ⟲ (mutant: a case-sensitive match on this case-insensitive volume) the older lowercase spelling of the
  /// folder above is the same folder and is re-keyed; what follows the old folder keeps its spelling.
  func testAnotherSpellingOfTheSameFolderIsMoved() throws {
    let move = try fixture.move()
    XCTAssertFalse(move.isCaseSensitive, "/private/tmp is on the Mac's case-insensitive volume")
    let lower = fixture.root.path + "/parent/command-os/Packages/X"

    XCTAssertEqual(move.rewrite(lower), fixture.newRoot.path + "/Packages/X")
    XCTAssertEqual(move.rewrite(fixture.root.path + "/PARENT/Command-OS"), fixture.newRoot.path)
  }

  func testTheFirmlinkSpellingIsTheSameFolder() throws {
    let move = try fixture.move()

    XCTAssertEqual(move.rewrite("/System/Volumes/Data" + fixture.oldRoot.path + "/a"), fixture.newRoot.path + "/a")
  }

  func testTheRootsAreSpelledFromTheRealFolderAbove() throws {
    let move = try ProjectMove(
      oldRoot: "/tmp/" + fixture.root.lastPathComponent + "/parent/command-os",
      newRoot: fixture.root.path + "/Parent/corc-the-cyborg")

    XCTAssertEqual(move.oldRoot, fixture.oldRoot.path)
    XCTAssertEqual(move.newRoot, fixture.newRoot.path)
    XCTAssertEqual(move.oldWorktreesRoot, fixture.worktrees.path)
  }

  func testAMoveThatIsNotAPlainPairIsRefused() async throws {
    let old = fixture.oldRoot.path
    await XCTAssertMoveError(.notAFullPath("relative/x")) { try ProjectMove(oldRoot: "relative/x", newRoot: old) }
    await XCTAssertMoveError(.dotInPath(old + "/../y")) { try ProjectMove(oldRoot: old, newRoot: old + "/../y") }
    await XCTAssertMoveError(.sameOrNested) { try ProjectMove(oldRoot: old, newRoot: old + "/inside") }
    await XCTAssertMoveError(.sameOrNested) { try ProjectMove(oldRoot: old, newRoot: old.uppercased()) }
    await XCTAssertMoveError(.folderAboveMissing("/private/tmp/no-such-folder-x/a")) {
      try ProjectMove(oldRoot: old, newRoot: "/private/tmp/no-such-folder-x/a")
    }
  }

  /// The plan is the same before the code folder moves (the dry run) and after (`--go`'s recompute).
  func testThePlanDoesNotDependOnWhereTheCodeFolderIsNow() throws {
    let repo = fixture.oldRoot.path
    try fixture.saveSessions([
      fixture.session(project: repo, worktree: fixture.ownCopy("fix-1", repository: repo)),
      fixture.session(project: repo + "/App"),
    ])
    try fixture.messageFolder(for: repo)
    try fixture.saveStates([fixture.key(repo)])
    try fixture.saveRun(fixture.key(repo), copyPath: fixture.worktrees.path + "/run-1")
    let before = try ProjectMovePlanner.plan(fixture.move(), sources: fixture.sources)

    try fixture.moveCodeFolder()
    let after = try ProjectMovePlanner.plan(fixture.move(), sources: fixture.sources)

    XCTAssertFalse(before.isEmpty)
    XCTAssertEqual(after, before)
    XCTAssertEqual(after.sha256, before.sha256)
  }
}
