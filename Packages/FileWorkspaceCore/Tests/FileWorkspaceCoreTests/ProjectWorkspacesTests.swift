import XCTest

@testable import FileWorkspaceCore

/// Editor tabs are remembered per project (owner ruling 2026-10-01): switching away and back keeps a
/// project's tabs, its active tab and its unsaved edits, with no question asked; quitting asks about
/// every project's unsaved tabs. `Workspace` stands in for `FileWorkspaceViewModel`: it holds the
/// project's `EditorTabs` exactly as the model does. Real files in a temp folder.
@MainActor
final class ProjectWorkspacesTests: XCTestCase {
  private final class Workspace: ProjectTabsHolding {
    let projectID: String
    let projectRoot: URL
    var tabs = EditorTabs()

    init(root: URL) {
      projectRoot = root
      projectID = root.path
    }
  }

  private var tempDir: URL!
  private var alpha: URL!
  private var beta: URL!

  override func setUp() async throws {
    tempDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("ProjectWorkspacesTests-\(UUID().uuidString)", isDirectory: true)
    alpha = tempDir.appendingPathComponent("alpha", isDirectory: true)
    beta = tempDir.appendingPathComponent("beta", isDirectory: true)
    for folder in [alpha!, beta!] {
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }
  }

  override func tearDown() async throws {
    try? FileManager.default.removeItem(at: tempDir)
  }

  // MARK: - Switching keeps each project's tabs

  func testSwitchingAwayAndBackKeepsTheTabsTheActiveTabAndTheUnsavedEdits() throws {
    let workspaces = ProjectWorkspaces<Workspace>()
    var made = 0
    let make = { (root: URL) -> () -> Workspace in { made += 1; return Workspace(root: root) } }

    let first = workspaces.workspace(for: alpha.path, make: make(alpha))
    let a = try write("a.txt", "A", in: alpha)
    let b = try write("b.txt", "B", in: alpha)
    first.tabs = try first.tabs.opening(EditorBuffer.open(url: a)).opening(EditorBuffer.open(url: b)).activating(a)
    first.tabs = first.tabs.applyingEdit(from: a, text: "A typed")

    _ = workspaces.workspace(for: beta.path, make: make(beta))
    let back = workspaces.workspace(for: alpha.path, make: make(alpha))

    XCTAssertTrue(back === first, "the project comes back with the workspace it had")
    XCTAssertEqual(made, 2, "one workspace per project, never rebuilt on a switch")
    XCTAssertEqual(back.tabs.urls, [a, b])
    XCTAssertEqual(back.tabs.activeURL, a)
    XCTAssertEqual(back.tabs.dirtyURLs, [a])
    XCTAssertEqual(text(of: back, a), "A typed")
    XCTAssertEqual(try contents(a), "A", "a switch saves nothing")
  }

  // MARK: - Quit asks about every project

  func testQuitListsTheUnsavedFilesOfEveryProjectNotJustTheOpenOne() throws {
    let workspaces = ProjectWorkspaces<Workspace>()
    let first = workspaces.workspace(for: alpha.path) { Workspace(root: alpha) }
    first.tabs = try edited(first.tabs, write("a.txt", "A", in: alpha), to: "A typed")
    let second = workspaces.workspace(for: beta.path) { Workspace(root: beta) }
    second.tabs = try second.tabs.opening(EditorBuffer.open(url: write("clean.txt", "C", in: beta)))
    second.tabs = try edited(second.tabs, write("b.txt", "B", in: beta), to: "B typed")

    let files = workspaces.all.flatMap(\.unsavedFiles)

    XCTAssertEqual(files.map(\.url.lastPathComponent), ["a.txt", "b.txt"])
    XCTAssertEqual(
      UnsavedChangesText.details(for: files),
      "alpha:\n• a.txt\nbeta:\n• b.txt\n\nIf you don’t save, your changes will be lost.",
      "files from more than one project say which project")
  }

  func testSaveAllAtQuitWritesEveryProjectsUnsavedTabs() throws {
    let workspaces = ProjectWorkspaces<Workspace>()
    let first = workspaces.workspace(for: alpha.path) { Workspace(root: alpha) }
    let a = try write("a.txt", "A", in: alpha)
    first.tabs = try edited(first.tabs, a, to: "A typed")
    let second = workspaces.workspace(for: beta.path) { Workspace(root: beta) }
    let b = try write("b.txt", "B", in: beta)
    second.tabs = try edited(second.tabs, b, to: "B typed")

    var failures: [UnsavedSaveFailure] = []
    for workspace in workspaces.all {
      let saved = workspace.tabs.savingAllDirty(with: EditorBufferSaver())
      workspace.tabs = saved.tabs
      failures += saved.failures
    }

    XCTAssertEqual(failures, [])
    XCTAssertEqual(try contents(a), "A typed")
    XCTAssertEqual(try contents(b), "B typed")
    XCTAssertEqual(workspaces.all.flatMap(\.unsavedFiles), [])
  }

  // MARK: - The disk changed while the project was in the background

  /// The fail-closed save guard (`EditorBufferSaver`) still protects a tab whose file another writer
  /// changed while its project was not shown: its save — ⌘S or Save All at quit — is refused as a
  /// conflict and writes nothing.
  func testAFileChangedOnDiskWhileItsProjectWasAwayIsRefusedNotOverwritten() throws {
    let workspaces = ProjectWorkspaces<Workspace>()
    let first = workspaces.workspace(for: alpha.path) { Workspace(root: alpha) }
    let a = try write("a.txt", "A", in: alpha)
    first.tabs = try edited(first.tabs, a, to: "A typed")
    _ = workspaces.workspace(for: beta.path) { Workspace(root: beta) }
    try Data("A from an agent".utf8).write(to: a)

    let back = workspaces.workspace(for: alpha.path) { Workspace(root: alpha) }
    let result = try EditorBufferSaver().save(XCTUnwrap(back.tabs.buffer(for: a)))
    let (_, failures) = back.tabs.savingAllDirty(with: EditorBufferSaver())

    guard case .conflict = result else { return XCTFail("a conflict, got \(result)") }
    guard case .conflict = failures.first?.reason else { return XCTFail("a conflict, got \(failures)") }
    XCTAssertEqual(try contents(a), "A from an agent", "the other writer's bytes are kept")
    XCTAssertEqual(text(of: back, a), "A typed", "and so are the unsaved edits")
  }

  /// Coming back, the model re-reads every open tab's own file (its watcher was off meanwhile): a
  /// clean tab shows the file as it is now; a tab with unsaved edits keeps them. A tab outside the
  /// project's folder is covered too, since the pass is keyed by the tabs' own paths.
  func testComingBackACleanTabCatchesUpWithTheDiskAndAnUnsavedOneKeepsItsEdits() throws {
    let outside = tempDir.appendingPathComponent("outside.txt")
    try Data("O".utf8).write(to: outside)
    let clean = try write("clean.txt", "C", in: alpha)
    let dirty = try write("dirty.txt", "D", in: alpha)
    var tabs = try EditorTabs().opening(EditorBuffer.open(url: clean)).opening(EditorBuffer.open(url: outside))
    tabs = try edited(tabs, dirty, to: "D typed")
    for url in [clean, outside, dirty] { try Data("changed".utf8).write(to: url) }

    let caughtUp = tabs.followingDisk(changedPaths: tabs.urls) { try? Array(Data(contentsOf: $0)) }

    XCTAssertEqual(caughtUp.buffer(for: clean).map(\.snapshot.source), Array("changed".utf8))
    XCTAssertEqual(caughtUp.buffer(for: outside).map(\.snapshot.source), Array("changed".utf8))
    XCTAssertEqual(caughtUp.buffer(for: dirty).map(\.snapshot.source), Array("D typed".utf8))
    XCTAssertEqual(caughtUp.dirtyURLs, [dirty])
  }

  // MARK: - Files and folders gone while the project was away

  func testAFileDeletedWhileAwayKeepsItsTextIsMarkedNotOnDiskAndIsNotRecreatedWithoutAsking() throws {
    let a = try write("a.txt", "A", in: alpha)
    let b = try write("b.txt", "B", in: alpha)
    var tabs = try EditorTabs().opening(EditorBuffer.open(url: b))
    tabs = try edited(tabs, a, to: "A typed")
    try FileManager.default.removeItem(at: a)

    XCTAssertEqual(tabs.urlsNotOnDisk(), [a])
    XCTAssertEqual(text(in: tabs, a), "A typed")
    XCTAssertEqual(try EditorBufferSaver().save(XCTUnwrap(tabs.buffer(for: a))), .mustAsk(.missing(isFolderThere: true)))
    XCTAssertFalse(FileManager.default.fileExists(atPath: a.path), "Save never recreates a gone file without asking")
  }

  func testAProjectFolderMovedWhileAwayNeverGetsWrittenAtEitherPath() throws {
    let a = try write("a.txt", "A", in: alpha)
    let tabs = try edited(EditorTabs(), a, to: "A typed")
    let moved = tempDir.appendingPathComponent("alpha-moved", isDirectory: true)
    try FileManager.default.moveItem(at: alpha, to: moved)

    let (after, failures) = tabs.savingAllDirty(with: EditorBufferSaver())

    XCTAssertEqual(tabs.urlsNotOnDisk(), [a])
    XCTAssertEqual(failures.map(\.reason), [.question(.missing(isFolderThere: false))])
    XCTAssertEqual(after.dirtyURLs, [a], "the edits stay in their tab")
    XCTAssertFalse(FileManager.default.fileExists(atPath: alpha.path), "nothing recreated the old folder")
    XCTAssertEqual(try contents(moved.appendingPathComponent("a.txt")), "A", "nothing written at the new path")
  }

  // MARK: - Leaving the list

  func testDiscardDropsAProjectsWorkspaceSoQuitNoLongerAsksAboutIt() throws {
    let workspaces = ProjectWorkspaces<Workspace>()
    let first = workspaces.workspace(for: alpha.path) { Workspace(root: alpha) }
    first.tabs = try edited(first.tabs, write("a.txt", "A", in: alpha), to: "A typed")
    let second = workspaces.workspace(for: beta.path) { Workspace(root: beta) }

    workspaces.discard(alpha.path)

    XCTAssertEqual(workspaces.all.map(ObjectIdentifier.init), [ObjectIdentifier(second)])
    XCTAssertNil(workspaces.existing(alpha.path))
    XCTAssertFalse(workspaces.hasUnsavedEdits(in: alpha.path))
  }

  /// A project that leaves the list without the user answering for its tabs (the recents cap) keeps
  /// its workspace while it has unsaved edits: only `discard`, after Save All or Don't Save, drops those.
  func testKeepOnlyNeverDropsAWorkspaceWithUnsavedEdits() throws {
    let workspaces = ProjectWorkspaces<Workspace>()
    let dirty = workspaces.workspace(for: alpha.path) { Workspace(root: alpha) }
    dirty.tabs = try edited(dirty.tabs, write("a.txt", "A", in: alpha), to: "A typed")
    let clean = workspaces.workspace(for: beta.path) { Workspace(root: beta) }
    clean.tabs = try clean.tabs.opening(EditorBuffer.open(url: write("b.txt", "B", in: beta)))

    workspaces.keepOnly([])

    XCTAssertEqual(workspaces.all.map(ObjectIdentifier.init), [ObjectIdentifier(dirty)])
    XCTAssertTrue(workspaces.hasUnsavedEdits(in: alpha.path))
  }

  func testHasUnsavedEditsIsPerProject() throws {
    let workspaces = ProjectWorkspaces<Workspace>()
    let first = workspaces.workspace(for: alpha.path) { Workspace(root: alpha) }
    first.tabs = try edited(first.tabs, write("a.txt", "A", in: alpha), to: "A typed")
    let second = workspaces.workspace(for: beta.path) { Workspace(root: beta) }
    second.tabs = try second.tabs.opening(EditorBuffer.open(url: write("b.txt", "B", in: beta)))

    XCTAssertTrue(workspaces.hasUnsavedEdits(in: alpha.path))
    XCTAssertFalse(workspaces.hasUnsavedEdits(in: beta.path))
    XCTAssertFalse(workspaces.hasUnsavedEdits(in: tempDir.appendingPathComponent("gamma").path))
  }

  // MARK: - Fixture

  private func write(_ name: String, _ text: String, in folder: URL) throws -> URL {
    let url = folder.appendingPathComponent(name)
    try Data(text.utf8).write(to: url)
    return url
  }

  /// `tabs` with `url` open (if it was not) and its text replaced by `text`.
  private func edited(_ tabs: EditorTabs, _ url: URL, to text: String) throws -> EditorTabs {
    try tabs.opening(EditorBuffer.open(url: url)).applyingEdit(from: url, text: text)
  }

  private func text(of workspace: Workspace, _ url: URL) -> String? {
    text(in: workspace.tabs, url)
  }

  private func text(in tabs: EditorTabs, _ url: URL) -> String? {
    tabs.buffer(for: url).map { String(decoding: $0.snapshot.source, as: UTF8.self) }
  }

  private func contents(_ url: URL) throws -> String {
    String(decoding: try Data(contentsOf: url), as: UTF8.self)
  }
}
