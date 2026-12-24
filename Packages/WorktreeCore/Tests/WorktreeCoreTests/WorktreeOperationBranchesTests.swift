import XCTest
@testable import WorktreeCore

/// The state files `WorktreeOperationBranches` reads, laid out by hand: a repository's shared `.git`
/// and one linked worktree ("twin") whose git directory is `.git/worktrees/twin`.
final class WorktreeOperationBranchesTests: XCTestCase {
  private var container: URL!
  private var toplevel: String!
  private var common: String!
  private var twinGitDir: String!
  private var twinFolder: String!

  override func setUpWithError() throws {
    container = FileManager.default.temporaryDirectory.appendingPathComponent("op-branches-\(UUID().uuidString)")
    toplevel = container.appendingPathComponent("repo").path
    common = toplevel + "/.git"
    twinGitDir = common + "/worktrees/twin"
    twinFolder = container.appendingPathComponent("twin").path
    try FileManager.default.createDirectory(atPath: twinGitDir, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(atPath: twinFolder, withIntermediateDirectories: true)
    try write(twinFolder + "/.git\n", to: twinGitDir + "/gitdir")
  }

  override func tearDownWithError() throws {
    try? FileManager.default.removeItem(at: container)
  }

  private func write(_ text: String, to path: String) throws {
    try FileManager.default.createDirectory(
      atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
    try text.write(toFile: path, atomically: false, encoding: .utf8)
  }

  private func folders(using branch: String) throws -> [String] {
    try WorktreeOperationBranches.folders(using: branch, commonDirectory: common, repositoryToplevel: toplevel)
  }

  private static let oid = "19554b6c2595c320b53f2275c42e270813fa3867"
  private static let zero = String(repeating: "0", count: 40)

  /// ⟲ Review W2a: `git rebase --update-refs` moves every branch of the stack it rebases. Its
  /// `rebase-merge/update-refs` lists them as three lines each (refname, old oid, new oid — the new
  /// one all zeros until the rebase sets it), as git 2.54 wrote it live. Each listed branch is in use
  /// in that worktree; the branch the rebase is on stays named by `head-name`.
  func testBranchesAnUpdateRefsRebaseWillMoveAreInUse() throws {
    try write("refs/heads/stack\n", to: twinGitDir + "/rebase-merge/head-name")
    try write(
      "refs/heads/part1\n\(Self.oid)\n\(Self.zero)\nrefs/heads/cos/fix\n\(Self.oid)\n\(Self.zero)\n",
      to: twinGitDir + "/rebase-merge/update-refs")
    let twin = PathIdentity.canonical(twinFolder)
    XCTAssertEqual(try folders(using: "cos/fix"), [twin])
    XCTAssertEqual(try folders(using: "COS/Fix"), [twin], "names are compared ignoring case")
    XCTAssertEqual(try folders(using: "part1"), [twin])
    XCTAssertEqual(try folders(using: "stack"), [twin])
    XCTAssertEqual(try folders(using: "cos/other"), [])
    XCTAssertEqual(try folders(using: Self.oid), [], "an oid line names no branch")
  }

  /// The main worktree's own rebase state lives in the shared `.git`.
  func testTheMainWorktreesUpdateRefsCountToo() throws {
    try write("refs/heads/top\n", to: common + "/rebase-merge/head-name")
    try write("refs/heads/cos/fix\n\(Self.oid)\n\(Self.zero)\n", to: common + "/rebase-merge/update-refs")
    XCTAssertEqual(try folders(using: "cos/fix"), [PathIdentity.canonical(toplevel)])
  }

  // MARK: Read errors (review W2b)

  /// "Not there" is only ENOENT, or ENOTDIR (something on the path is a file, e.g. a `rebase-merge`
  /// FILE): no operation, so nothing names the branch.
  func testMissingStateFilesAndAFileWhereAFolderIsExpectedNameNothing() throws {
    XCTAssertEqual(try folders(using: "cos/fix"), [])
    try write("not a folder\n", to: twinGitDir + "/rebase-merge")
    XCTAssertEqual(try folders(using: "cos/fix"), [])
    try write("not a folder\n", to: common + "/worktrees-file")
    XCTAssertEqual(
      try WorktreeOperationBranches.folders(
        using: "cos/fix", commonDirectory: common + "/worktrees-file/..", repositoryToplevel: toplevel),
      [], "ENOTDIR on the way to worktrees/")
  }

  /// ⟲ W2b: any other read error throws — the remover then keeps the branch — instead of reading as
  /// "no operation": a state file without read permission, `update-refs` too, and a folder where a
  /// state file should be.
  func testAStateFileThatCantBeReadThrows() throws {
    for file in WorktreeOperationBranches.stateFiles + [WorktreeOperationBranches.updateRefsFile] {
      let path = twinGitDir + "/" + file
      try write("refs/heads/unrelated\n", to: path)
      try withPermissions(0o000, at: path) {
        XCTAssertThrowsError(try folders(using: "cos/fix"), "\(file) without read permission read as no operation")
      }
      try FileManager.default.removeItem(atPath: path)
    }
    try FileManager.default.createDirectory(atPath: twinGitDir + "/BISECT_START", withIntermediateDirectories: true)
    XCTAssertThrowsError(try folders(using: "cos/fix"), "a folder named BISECT_START read as no bisect")
  }

  /// ⟲ W2b: a `worktrees/` folder that can't be listed hides every linked worktree's state.
  func testALinkedWorktreesFolderThatCantBeListedThrows() throws {
    try withPermissions(0o000, at: common + "/worktrees") {
      XCTAssertThrowsError(try folders(using: "cos/fix"))
    }
  }

  /// A state file that isn't UTF-8 can't be compared with a branch name: it throws, too.
  func testAStateFileThatIsNotUTF8Throws() throws {
    let path = twinGitDir + "/rebase-merge/head-name"
    try write("", to: path)
    try Data([0x72, 0x65, 0x66, 0xFF, 0xFE, 0x0A]).write(to: URL(fileURLWithPath: path))
    XCTAssertThrowsError(try folders(using: "cos/fix"))
  }

  private func withPermissions(_ mode: Int, at path: String, _ body: () throws -> Void) throws {
    let original = try FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? Int ?? 0o755
    try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: path)
    defer { try? FileManager.default.setAttributes([.posixPermissions: original], ofItemAtPath: path) }
    try body()
  }
}
