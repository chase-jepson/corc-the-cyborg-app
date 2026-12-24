import XCTest

@testable import FileWorkspaceCore

final class FileTreeBuilderTests: XCTestCase {
  private var tempDir: URL!

  override func setUpWithError() throws {
    tempDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("FileWorkspaceCoreTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
  }

  override func tearDownWithError() throws {
    try? FileManager.default.removeItem(at: tempDir)
  }

  func testBuildsDirectoryNodeForEmptyRoot() throws {
    let builder = FileTreeBuilder()
    let node = try builder.build(root: tempDir)
    XCTAssertEqual(node.kind, .directory)
    XCTAssertEqual(node.name, tempDir.lastPathComponent)
    XCTAssertEqual(node.children, [])
  }

  func testClassifiesFilesAndDirectoriesAndSortsDirectoriesBeforeFilesAlphabetically() throws {
    try touch("zeta.txt", in: tempDir)
    try touch("alpha.txt", in: tempDir)
    try mkdir("beta", in: tempDir)

    let builder = FileTreeBuilder()
    let node = try builder.build(root: tempDir)

    XCTAssertEqual(node.children.map(\.name), ["beta", "alpha.txt", "zeta.txt"])
    XCTAssertEqual(node.children.map(\.kind), [.directory, .file, .file])
  }

  func testSkipsDefaultIgnoredDirectoriesAndFiles() throws {
    try mkdir(".git", in: tempDir)
    try touch(".git/HEAD", in: tempDir)
    try mkdir("node_modules", in: tempDir)
    try touch("node_modules/left-pad.js", in: tempDir)
    try mkdir(".build", in: tempDir)
    try touch("real-source.swift", in: tempDir)

    let builder = FileTreeBuilder()
    let node = try builder.build(root: tempDir)

    XCTAssertEqual(node.children.map(\.name), ["real-source.swift"])
  }

  func testCustomIgnoreRulesReplaceTheDefaults() throws {
    try mkdir(".git", in: tempDir)
    try mkdir("dist", in: tempDir)
    try touch("keep.txt", in: tempDir)

    let builder = FileTreeBuilder(ignoreRules: IgnoreRules(ignoredNames: ["dist"]))
    let node = try builder.build(root: tempDir)

    // .git is NOT in the custom ignore set, so it must show up — proves custom rules aren't merged
    // with the defaults, they replace them.
    XCTAssertEqual(node.children.map(\.name), [".git", "keep.txt"])
  }

  func testAdditionalExactNamesHideFilesAndDirectories() throws {
    try mkdir("dist", in: tempDir)
    try touch("dist/output.txt", in: tempDir)
    try touch("private.txt", in: tempDir)
    try touch("public.txt", in: tempDir)
    let hidden = IgnoreRules.default.ignoredNames.union(["dist", "private.txt"])

    let tree = try FileTreeBuilder(ignoreRules: IgnoreRules(ignoredNames: hidden)).build(root: tempDir)

    XCTAssertEqual(tree.children.map(\.name), ["public.txt"])
  }

  func testThrowsRootNotFoundForAMissingPath() {
    let missing = tempDir.appendingPathComponent("does-not-exist")
    let builder = FileTreeBuilder()
    XCTAssertThrowsError(try builder.build(root: missing)) { error in
      XCTAssertEqual(error as? FileTreeError, .rootNotFound(missing))
    }
  }

  /// A deleted project showed "FileTreeError error 0" in a modal.
  func testAMissingRootReadsAsPlainText() {
    let missing = tempDir.appendingPathComponent("gone-project")
    XCTAssertEqual(
      FileTreeError.rootNotFound(missing).localizedDescription,
      "The folder “gone-project” no longer exists. It may have been moved or deleted.")
  }

  func testThrowsRootIsNotADirectoryWhenRootIsAFile() throws {
    let file = tempDir.appendingPathComponent("plain.txt")
    try Data().write(to: file)
    let builder = FileTreeBuilder()
    XCTAssertThrowsError(try builder.build(root: file)) { error in
      XCTAssertEqual(error as? FileTreeError, .rootIsNotADirectory(file))
    }
  }

  private func touch(_ relativePath: String, in dir: URL) throws {
    try Data().write(to: dir.appendingPathComponent(relativePath))
  }

  private func mkdir(_ relativePath: String, in dir: URL) throws {
    try FileManager.default.createDirectory(
      at: dir.appendingPathComponent(relativePath), withIntermediateDirectories: true)
  }
}
