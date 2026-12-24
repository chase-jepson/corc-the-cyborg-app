import XCTest
@testable import GitPanelCore

/// Fixtures are verbatim `git worktree list --porcelain -z` output from git 2.55, captured in
/// scratch repos under /private/tmp (NULs written as `\0`). Nothing here is hand-invented.
final class GitWorktreeListParserTests: XCTestCase {
  private static let sha = "1503a98c812d02e65daf37e8528e9f5050646efe"

  private func parse(_ fixture: String) -> [GitWorktree] {
    GitWorktreeListParser.parse(Data(fixture.utf8))
  }

  func testMainWorktreeOnly() {
    let fixture = "worktree /private/tmp/cosfx1\0HEAD \(Self.sha)\0branch refs/heads/main\0\0"
    XCTAssertEqual(parse(fixture), [
      GitWorktree(path: "/private/tmp/cosfx1", head: Self.sha, branch: "main"),
    ])
  }

  func testLinkedWorktreeWithBranch() {
    let fixture = "worktree /private/tmp/cosfx1\0HEAD \(Self.sha)\0branch refs/heads/main\0\0"
      + "worktree /private/tmp/cosfx1.worktrees/feat\0HEAD \(Self.sha)\0branch refs/heads/cos/feat\0\0"
    let worktrees = parse(fixture)
    XCTAssertEqual(worktrees.count, 2)
    XCTAssertEqual(worktrees[1], GitWorktree(path: "/private/tmp/cosfx1.worktrees/feat", head: Self.sha, branch: "cos/feat"))
  }

  func testDetachedWorktreeHasNoBranch() {
    let fixture = "worktree /private/tmp/cosfx1.worktrees/det\0HEAD \(Self.sha)\0detached\0\0"
    XCTAssertEqual(parse(fixture), [
      GitWorktree(path: "/private/tmp/cosfx1.worktrees/det", head: Self.sha, branch: nil, isDetached: true),
    ])
  }

  func testLockedWithoutReason() {
    let fixture = "worktree /private/tmp/cosfx1.worktrees/lock\0HEAD \(Self.sha)\0branch refs/heads/cos/lock\0locked\0\0"
    let worktree = parse(fixture).first
    XCTAssertEqual(worktree?.isLocked, true)
    XCTAssertNil(worktree?.lockReason)
  }

  func testLockedWithReason() {
    let fixture = "worktree /private/tmp/cosfx1.worktrees/lockr\0HEAD \(Self.sha)\0branch refs/heads/cos/lockr\0locked busy agent\0\0"
    let worktree = parse(fixture).first
    XCTAssertEqual(worktree?.isLocked, true)
    XCTAssertEqual(worktree?.lockReason, "busy agent")
  }

  /// With `-z` git writes the reason raw (the non-`-z` form C-quotes it as "line one\nline two").
  func testLockReasonContainingNewlineSurvivesVerbatim() {
    let fixture = "worktree /private/tmp/cosfx1.worktrees/locknl\0HEAD \(Self.sha)\0branch refs/heads/cos/locknl\0locked line one\nline two\0\0"
    XCTAssertEqual(parse(fixture).first?.lockReason, "line one\nline two")
  }

  func testPrunableWorktreeKeepsItsBranchAndReason() {
    let fixture = "worktree /private/tmp/cosfx1.worktrees/gone\0HEAD \(Self.sha)\0branch refs/heads/cos/gone\0prunable gitdir file points to non-existent location\0\0"
    let worktree = parse(fixture).first
    XCTAssertEqual(worktree?.isPrunable, true)
    XCTAssertEqual(worktree?.prunableReason, "gitdir file points to non-existent location")
    XCTAssertEqual(worktree?.branch, "cos/gone")
  }

  func testBareMainRepositoryHasNoHead() {
    let fixture = "worktree /private/tmp/cosfx1-bare.git\0bare\0\0"
      + "worktree /private/tmp/cosfx1-bare-wt\0HEAD \(Self.sha)\0branch refs/heads/cos/b\0\0"
    let worktrees = parse(fixture)
    XCTAssertEqual(worktrees.first, GitWorktree(path: "/private/tmp/cosfx1-bare.git", head: nil, branch: nil, isBare: true))
    XCTAssertEqual(worktrees.last?.branch, "cos/b")
  }

  func testPathContainingSpaceIsKeptWhole() {
    let fixture = "worktree /private/tmp/cosfx1.worktrees/with space\0HEAD \(Self.sha)\0branch refs/heads/cos/space\0\0"
    XCTAssertEqual(parse(fixture).first?.path, "/private/tmp/cosfx1.worktrees/with space")
  }

  func testFullRealListParsesEveryRecordInOrder() {
    let fixture = "worktree /private/tmp/cosfx1\0HEAD \(Self.sha)\0branch refs/heads/main\0\0"
      + "worktree /private/tmp/cosfx1.worktrees/det\0HEAD \(Self.sha)\0detached\0\0"
      + "worktree /private/tmp/cosfx1.worktrees/feat\0HEAD \(Self.sha)\0branch refs/heads/cos/feat\0\0"
      + "worktree /private/tmp/cosfx1.worktrees/gone\0HEAD \(Self.sha)\0branch refs/heads/cos/gone\0prunable gitdir file points to non-existent location\0\0"
      + "worktree /private/tmp/cosfx1.worktrees/lock\0HEAD \(Self.sha)\0branch refs/heads/cos/lock\0locked\0\0"
      + "worktree /private/tmp/cosfx1.worktrees/locknl\0HEAD \(Self.sha)\0branch refs/heads/cos/locknl\0locked line one\nline two\0\0"
      + "worktree /private/tmp/cosfx1.worktrees/lockr\0HEAD \(Self.sha)\0branch refs/heads/cos/lockr\0locked busy agent\0\0"
      + "worktree /private/tmp/cosfx1.worktrees/with space\0HEAD \(Self.sha)\0branch refs/heads/cos/space\0\0"
    let worktrees = parse(fixture)
    XCTAssertEqual(worktrees.map(\.path), [
      "/private/tmp/cosfx1",
      "/private/tmp/cosfx1.worktrees/det",
      "/private/tmp/cosfx1.worktrees/feat",
      "/private/tmp/cosfx1.worktrees/gone",
      "/private/tmp/cosfx1.worktrees/lock",
      "/private/tmp/cosfx1.worktrees/locknl",
      "/private/tmp/cosfx1.worktrees/lockr",
      "/private/tmp/cosfx1.worktrees/with space",
    ])
    XCTAssertEqual(worktrees.filter(\.isLocked).count, 3)
  }

  func testEmptyOutputIsNoWorktrees() {
    XCTAssertEqual(parse(""), [])
  }
}
