import XCTest

@testable import FileWorkspaceCore

/// A project's tab list survives a relaunch: which files, in which order, which one active. Never the
/// text — unsaved edits reach the disk only through Save. Real files in a temp folder.
final class RememberedTabsTests: XCTestCase {
  private var tempDir: URL!

  override func setUpWithError() throws {
    tempDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("RememberedTabsTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
  }

  override func tearDownWithError() throws {
    try? FileManager.default.removeItem(at: tempDir)
  }

  func testTheListComesBackInTabOrderWithTheSameActiveTab() throws {
    let a = try write("a.txt", "A")
    let b = try write("b.txt", "B")
    let c = try write("c.txt", "C")
    let tabs = try EditorTabs()
      .opening(EditorBuffer.open(url: a)).opening(EditorBuffer.open(url: b)).opening(EditorBuffer.open(url: c))
      .activating(b)

    let reopened = try roundTrip(RememberedTabs(tabs)).reopened(with: EditorBuffer.open(url:))

    XCTAssertEqual(reopened.urls.map(\.path), [a, b, c].map(\.path))
    XCTAssertEqual(reopened.activeURL?.path, b.path)
  }

  /// Don't Save at quit means the edits are gone: the tab comes back with the file as it is on disk.
  func testUnsavedTextIsNeverRememberedATabComesBackWithTheFileOnDisk() throws {
    let a = try write("a.txt", "A")
    let buffer = try EditorBuffer.open(url: a)
    let tabs = EditorTabs().opening(buffer).applyingEdit(from: a, text: "A typed, never saved")

    let remembered = RememberedTabs(tabs)
    let reopened = try roundTrip(remembered).reopened(with: EditorBuffer.open(url:))

    XCTAssertEqual(remembered, RememberedTabs(paths: [a.path], activePath: a.path))
    XCTAssertEqual(reopened.buffers.map(\.snapshot.source), [Array("A".utf8)])
    XCTAssertEqual(reopened.dirtyURLs, [])
  }

  func testAFileThatIsGoneIsSkippedAndTheFirstTabTakesOverAsActive() throws {
    let a = try write("a.txt", "A")
    let gone = try write("gone.txt", "G")
    let c = try write("c.txt", "C")
    let remembered = RememberedTabs(paths: [a.path, gone.path, c.path], activePath: gone.path)
    try FileManager.default.removeItem(at: gone)

    let reopened = remembered.reopened(with: EditorBuffer.open(url:))

    XCTAssertEqual(reopened.urls.map(\.path), [a.path, c.path])
    XCTAssertEqual(reopened.activeURL?.path, a.path)
  }

  func testNothingLeftToReopenGivesNoTabs() {
    let remembered = RememberedTabs(paths: [tempDir.appendingPathComponent("gone.txt").path], activePath: nil)

    XCTAssertTrue(remembered.reopened(with: EditorBuffer.open(url:)).isEmpty)
  }

  func testAtMostMaxTabsAreRememberedKeepingTheActiveOneWhenItFits() throws {
    var tabs = EditorTabs()
    for index in 0..<(RememberedTabs.maxTabs + 5) {
      tabs = try tabs.opening(EditorBuffer.open(url: write("\(index).txt", "\(index)")))
    }
    let firstURL = try XCTUnwrap(tabs.urls.first)

    let remembered = RememberedTabs(tabs.activating(firstURL))
    let lastActive = RememberedTabs(tabs)

    XCTAssertEqual(remembered.paths.count, RememberedTabs.maxTabs)
    XCTAssertEqual(remembered.activePath, firstURL.path)
    XCTAssertEqual(lastActive.paths.count, RememberedTabs.maxTabs)
    XCTAssertNil(lastActive.activePath, "an active tab past the cap is not remembered as active")
  }

  func testUnreadableStoredDataReadsAsNothingRemembered() {
    XCTAssertEqual(RememberedTabs.decode(nil), [:])
    XCTAssertEqual(RememberedTabs.decode(Data("not json".utf8)), [:])
  }

  func testEveryProjectsListRoundTrips() throws {
    let lists = [
      "/private/tmp/p1": RememberedTabs(paths: ["/private/tmp/p1/a.txt"], activePath: "/private/tmp/p1/a.txt"),
      "/private/tmp/p2": RememberedTabs(paths: ["/private/tmp/p2/b.txt", "/private/tmp/p2/c.txt"], activePath: nil),
    ]

    XCTAssertEqual(RememberedTabs.decode(RememberedTabs.encode(lists)), lists)
  }

  // MARK: - Reopening without blocking (review-tabs L3)

  func testOnlyPlainFilesWithinTheLimitAreReopened() throws {
    let plain = try write("plain.txt", "P")
    let folder = tempDir.appendingPathComponent("folder", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let fifo = tempDir.appendingPathComponent("fifo")
    XCTAssertEqual(mkfifo(fifo.path, 0o600), 0)
    let big = tempDir.appendingPathComponent("big.log")
    try Data(count: RememberedTabs.maxReopenedFileBytes + 1).write(to: big)
    let atLimit = tempDir.appendingPathComponent("limit.log")
    try Data(count: RememberedTabs.maxReopenedFileBytes).write(to: atLimit)
    let link = tempDir.appendingPathComponent("link.txt")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: plain)
    let remembered = RememberedTabs(paths: [plain, folder, fifo, big, atLimit, link].map(\.path), activePath: big.path)

    let reopened = remembered.reopened(with: RememberedTabs.openForReopen)

    XCTAssertEqual(reopened.urls.map(\.lastPathComponent), ["plain.txt", "limit.log", "link.txt"])
    XCTAssertEqual(reopened.activeURL?.lastPathComponent, "plain.txt")
    XCTAssertThrowsError(try RememberedTabs.openForReopen(big)) { error in
      XCTAssertEqual(error as? RememberedTabs.SkipReason, .tooLarge(bytes: RememberedTabs.maxReopenedFileBytes + 1))
    }
    XCTAssertThrowsError(try RememberedTabs.openForReopen(fifo)) { error in
      XCTAssertEqual(error as? RememberedTabs.SkipReason, .notAPlainFile)
    }
  }

  func testFilesAreReadOffTheMainThread() async throws {
    let a = try write("a.txt", "A")
    let readOnMain = LockedFlags()

    let reopened = await RememberedTabs(paths: [a.path], activePath: a.path).reopenedInBackground { url in
      readOnMain.append(Thread.isMainThread)
      return try EditorBuffer.open(url: url)
    }

    XCTAssertEqual(reopened.urls.map(\.path), [a.path])
    XCTAssertEqual(readOnMain.values, [false])
  }

  /// The list arrives after the project showed: a file opened meanwhile keeps its tab and its unsaved
  /// edits, and stays active.
  func testAListThatArrivesLateNeverReplacesATabOpenedMeanwhile() throws {
    let a = try write("a.txt", "A")
    let b = try write("b.txt", "B")
    let c = try write("c.txt", "C")
    let reopened = try EditorTabs()
      .opening(EditorBuffer.open(url: a)).opening(EditorBuffer.open(url: b)).activating(a)
    let meanwhile = try EditorTabs()
      .opening(EditorBuffer.open(url: c)).opening(EditorBuffer.open(url: b))
      .applyingEdit(from: b, text: "B typed meanwhile")

    let merged = meanwhile.addingReopened(reopened)

    XCTAssertEqual(merged.urls, [a, b, c])
    XCTAssertEqual(merged.activeURL, b, "the tab active now stays active")
    XCTAssertEqual(merged.buffer(for: b).map(\.snapshot.source), Array("B typed meanwhile".utf8))
    XCTAssertEqual(merged.dirtyURLs, [b])
    XCTAssertEqual(EditorTabs().addingReopened(reopened).activeURL, a, "with no tab open, the list's active one")
  }

  // MARK: - Fixture

  private final class LockedFlags: @unchecked Sendable {
    private let lock = NSLock()
    private var flags: [Bool] = []
    func append(_ flag: Bool) { lock.withLock { flags.append(flag) } }
    var values: [Bool] { lock.withLock { flags } }
  }

  private func roundTrip(_ remembered: RememberedTabs) throws -> RememberedTabs {
    try XCTUnwrap(RememberedTabs.decode(RememberedTabs.encode(["p": remembered]))["p"])
  }

  private func write(_ name: String, _ text: String) throws -> URL {
    let url = tempDir.appendingPathComponent(name)
    try Data(text.utf8).write(to: url)
    return url
  }
}
