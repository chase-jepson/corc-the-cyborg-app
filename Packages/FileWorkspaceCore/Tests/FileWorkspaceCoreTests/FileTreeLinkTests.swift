import XCTest

@testable import FileWorkspaceCore

/// QA pass 5 B1: one link to a folder anywhere in a project ("ln -s repo/src link") made every tree
/// build throw — `contentsOfDirectory(at:)` does not follow the link — so switching to the project
/// showed "Couldn't read <project>: The file “link” couldn't be opened" and the tree stayed on
/// Loading…; project search and quick open found nothing. A link to a folder is now listed and never
/// followed, and a folder that can't be read shows as its own entry: no entry stops the tree.
final class FileTreeLinkTests: XCTestCase {
  private var tempDir: URL!
  private var project: URL!
  private var lockedFolders: [URL] = []

  override func setUpWithError() throws {
    tempDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("FileTreeLinkTests-\(UUID().uuidString)", isDirectory: true)
    project = tempDir.appendingPathComponent("project", isDirectory: true)
    try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
  }

  override func tearDownWithError() throws {
    for folder in lockedFolders {
      try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path)
    }
    try? FileManager.default.removeItem(at: tempDir)
  }

  // MARK: - Links to folders

  /// The QA repro: `ln -s repo/src link` in the project's top folder.
  func testALinkToAFolderIsListedAsALinkAndTheTreeStillBuilds() throws {
    try write("repo/src/main.swift", "let a = 1")
    try write("notes.txt", "")
    try link("link", to: "repo/src")

    let tree = try FileTreeBuilder().build(root: project)

    XCTAssertEqual(tree.children.map(\.name), ["link", "repo", "notes.txt"])
    let linked = try XCTUnwrap(tree.children.first { $0.name == "link" })
    XCTAssertEqual(linked.kind, .link(destination: "repo/src"))
    XCTAssertEqual(linked.url.path, realPath(project) + "/link")
    XCTAssertEqual(linked.children, [], "never followed")
    XCTAssertNil(linked.displayChildren, "no disclosure arrow")
    XCTAssertEqual(
      tree.flattenedFiles.map(\.name), ["main.swift", "notes.txt"],
      "quick open lists the folder's files once, from the folder itself")
  }

  /// A link to the folder that holds it would loop forever if it were followed.
  func testALoopingLinkIsListedOnce() throws {
    try write("a.txt", "")
    try link("loop", to: ".")
    try link("self", to: "self")

    let tree = try FileTreeBuilder().build(root: project)

    XCTAssertEqual(tree.children.map(\.name), ["loop", "self", "a.txt"])
    XCTAssertEqual(tree.children.map(\.kind), [.link(destination: "."), .link(destination: "self"), .file])
    XCTAssertEqual(tree.flattenedFiles.map(\.name), ["a.txt"])
  }

  /// A link whose target is gone is listed, not opened as a file that isn't there.
  func testADanglingLinkIsListedAsALink() throws {
    try link("gone", to: "/private/tmp/commandos-test-no-such-folder/x")

    let tree = try FileTreeBuilder().build(root: project)

    XCTAssertEqual(tree.children.map(\.kind), [.link(destination: "/private/tmp/commandos-test-no-such-folder/x")])
    XCTAssertEqual(tree.flattenedFiles, [])
  }

  /// A link to a folder outside the project never brings that folder's files into the tree, quick
  /// open or project search.
  func testALinkOutOfTheProjectNeverLeadsOutOfIt() throws {
    let outside = tempDir.appendingPathComponent("outside", isDirectory: true)
    try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
    try Data("needle outside".utf8).write(to: outside.appendingPathComponent("secret.txt"))
    try write("inside.txt", "needle inside")
    try link("elsewhere", to: outside.path)

    let tree = try FileTreeBuilder().build(root: project)

    XCTAssertEqual(tree.children.map(\.kind), [.link(destination: outside.path), .file])
    XCTAssertEqual(tree.flattenedFiles.map(\.name), ["inside.txt"])
    XCTAssertEqual(ProjectSearchEngine.search("needle", in: project).map(\.lineText), ["needle inside"])
  }

  /// Before the fix one folder link anywhere made project search return nothing at all.
  func testProjectSearchStillFindsMatchesBesideAFolderLink() throws {
    try write("repo/src/main.swift", "let needle = 1")
    try link("link", to: "repo/src")

    let matches = ProjectSearchEngine.search("needle", in: project)

    XCTAssertEqual(matches.map(\.fileURL.lastPathComponent), ["main.swift"])
  }

  // MARK: - Links to files (unchanged)

  func testALinkToAFileIsAFile() throws {
    try write("notes-a.txt", "a")
    try link("link-file.txt", to: "notes-a.txt")

    let tree = try FileTreeBuilder().build(root: project)

    XCTAssertEqual(tree.children.map(\.name), ["link-file.txt", "notes-a.txt"])
    XCTAssertEqual(tree.children.map(\.kind), [.file, .file])
    XCTAssertEqual(tree.children.first?.url.path, realPath(project) + "/link-file.txt")
  }

  // MARK: - Folders that can't be read

  /// One folder that can't be listed shows as an entry of its own; its siblings still show.
  func testAnUnreadableFolderIsAnEntryAndTheRestStillShows() throws {
    try write("locked/hidden.txt", "")
    try write("open/visible.txt", "")
    let locked = project.appendingPathComponent("locked")
    try lock(locked)

    let tree = try FileTreeBuilder().build(root: project)

    XCTAssertEqual(tree.children.map(\.name), ["locked", "open"])
    guard case .unreadable(let reason) = tree.children[0].kind else {
      return XCTFail("expected an unreadable entry, got \(tree.children[0].kind)")
    }
    XCTAssertTrue(reason.contains("permission"), reason)
    XCTAssertNil(tree.children[0].displayChildren)
    XCTAssertEqual(tree.flattenedFiles.map(\.name), ["visible.txt"])
  }

  /// The project's own folder still has to be readable: that is the one error the tree reports.
  func testAnUnreadableProjectFolderStillThrows() throws {
    try lock(project)
    XCTAssertThrowsError(try FileTreeBuilder().build(root: project))
  }

  // MARK: - A project opened through a link

  /// The folder the user opened is listed even when it is a link itself.
  func testAProjectOpenedThroughALinkIsListed() throws {
    try write("a.txt", "")
    let opened = tempDir.appendingPathComponent("opened-link")
    try FileManager.default.createSymbolicLink(at: opened, withDestinationURL: project)

    let tree = try FileTreeBuilder().build(root: opened)

    XCTAssertEqual(tree.url, opened)
    XCTAssertEqual(tree.children.map(\.name), ["a.txt"])
  }

  // MARK: - Order

  /// Folders, folders that can't be read and links first, then files: each group by name.
  func testFoldersAndLinksSortBeforeFiles() throws {
    try write("b.txt", "")
    try write("d/x.txt", "")
    try write("a.txt", "")
    try link("c-link", to: "d")
    try link("e-file-link", to: "a.txt")

    let tree = try FileTreeBuilder().build(root: project)

    XCTAssertEqual(tree.children.map(\.name), ["c-link", "d", "a.txt", "b.txt", "e-file-link"])
  }

  // MARK: - Helpers

  private func write(_ relativePath: String, _ contents: String) throws {
    let url = project.appendingPathComponent(relativePath)
    try FileManager.default.createDirectory(
      at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data(contents.utf8).write(to: url)
  }

  private func link(_ name: String, to destination: String) throws {
    try FileManager.default.createSymbolicLink(
      atPath: project.appendingPathComponent(name).path, withDestinationPath: destination)
  }

  /// Listing names every entry by its real path (/private/var/… for /var/…).
  private func realPath(_ url: URL) -> String {
    guard let resolved = realpath(url.path, nil) else { return url.path }
    defer { free(resolved) }
    return String(cString: resolved)
  }

  private func lock(_ folder: URL) throws {
    lockedFolders.append(folder)
    try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: folder.path)
  }
}
