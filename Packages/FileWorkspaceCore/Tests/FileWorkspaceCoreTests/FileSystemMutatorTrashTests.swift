import XCTest

@testable import FileWorkspaceCore

/// A fake Trash: moves the item into a folder under /private/tmp, so a test never touches the owner's
/// real ~/.Trash. Records every URL it was asked to trash.
private final class FakeTrasher: ItemTrasher, @unchecked Sendable {
  let trashDir: URL
  private let lock = NSLock()
  private var asked: [URL] = []
  var requests: [URL] { lock.lock(); defer { lock.unlock() }; return asked }

  init(trashDir: URL) { self.trashDir = trashDir }

  func trash(_ url: URL) throws {
    lock.lock(); asked.append(url); lock.unlock()
    try FileManager.default.moveItem(at: url, to: trashDir.appendingPathComponent(url.lastPathComponent))
  }
}

private struct RefusingTrasher: ItemTrasher {
  struct Refused: LocalizedError { var errorDescription: String? { "The volume has no Trash." } }
  func trash(_ url: URL) throws { throw Refused() }
}

/// "Delete moves to Trash" (Chase, 2026-11-01): the tree's delete goes to the Trash, so Finder's Put
/// Back works. A refusing Trash never turns into an erase.
final class FileSystemMutatorTrashTests: XCTestCase {
  private var tempDir: URL!
  private var fakeTrash: URL!

  override func setUpWithError() throws {
    tempDir = URL(fileURLWithPath: "/private/tmp")
      .appendingPathComponent("FileSystemMutatorTrashTests-\(UUID().uuidString)", isDirectory: true)
    fakeTrash = tempDir.appendingPathComponent("fake-trash", isDirectory: true)
    try FileManager.default.createDirectory(at: fakeTrash, withIntermediateDirectories: true)
  }

  override func tearDownWithError() throws {
    try? FileManager.default.removeItem(at: tempDir)
  }

  private func write(_ name: String, _ contents: String) throws -> URL {
    let url = tempDir.appendingPathComponent(name)
    try Data(contents.utf8).write(to: url)
    return url
  }

  private func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }

  func testTrashSendsTheFileToTheTrashAndKeepsItsBytes() throws {
    let trasher = FakeTrasher(trashDir: fakeTrash)
    let url = try write("note.txt", "keep me")

    try FileSystemMutator(trasher: trasher).trash(url)

    XCTAssertEqual(trasher.requests, [url])
    XCTAssertFalse(exists(url))
    let recovered = fakeTrash.appendingPathComponent("note.txt")
    XCTAssertEqual(try Data(contentsOf: recovered), Data("keep me".utf8), "the file is recoverable")
  }

  func testTrashSendsAFolderWithItsContents() throws {
    let trasher = FakeTrasher(trashDir: fakeTrash)
    let folder = tempDir.appendingPathComponent("dir", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    try Data("inner".utf8).write(to: folder.appendingPathComponent("a.txt"))

    try FileSystemMutator(trasher: trasher).trash(folder)

    XCTAssertFalse(exists(folder))
    XCTAssertEqual(
      try String(contentsOf: fakeTrash.appendingPathComponent("dir/a.txt"), encoding: .utf8), "inner")
  }

  func testTrashRefusesAMissingSourceWithoutAskingTheTrash() throws {
    let trasher = FakeTrasher(trashDir: fakeTrash)
    let ghost = tempDir.appendingPathComponent("ghost.txt")

    XCTAssertThrowsError(try FileSystemMutator(trasher: trasher).trash(ghost)) {
      XCTAssertEqual($0 as? FileMutationError, .sourceNotFound(ghost))
    }
    XCTAssertEqual(trasher.requests, [])
  }

  func testARefusingTrashLeavesTheFileInPlaceAndNeverErasesIt() throws {
    let url = try write("stay.txt", "still here")

    XCTAssertThrowsError(try FileSystemMutator(trasher: RefusingTrasher()).trash(url)) {
      guard case .cannotTrash(let failed, let reason)? = $0 as? FileMutationError else {
        return XCTFail("expected cannotTrash, got \($0)")
      }
      XCTAssertEqual(failed, url)
      XCTAssertEqual(reason, "The volume has no Trash.")
    }
    XCTAssertEqual(try Data(contentsOf: url), Data("still here".utf8))
  }

  func testPermanentDeleteRefusesAnItemThatWasReplacedSinceItWasChosen() throws {
    let url = try write("swap.txt", "original")
    let chosen = try XCTUnwrap(ItemIdentity(of: url))
    // A different item at the same path: move the original away, put a new file there.
    try FileManager.default.moveItem(at: url, to: tempDir.appendingPathComponent("moved.txt"))
    try Data("a different file".utf8).write(to: url)

    XCTAssertThrowsError(try FileSystemMutator().deletePermanently(url, ifUnchangedSince: chosen)) {
      XCTAssertEqual($0 as? FileMutationError, .changedSinceChosen(url))
    }
    XCTAssertEqual(try Data(contentsOf: url), Data("a different file".utf8))
  }

  func testPermanentDeleteWithNoIdentityRefusesAndErasesNothing() throws {
    let url = try write("noid.txt", "keep me")
    XCTAssertThrowsError(try FileSystemMutator().deletePermanently(url, ifUnchangedSince: nil)) {
      XCTAssertEqual($0 as? FileMutationError, .changedSinceChosen(url))
    }
    XCTAssertEqual(try Data(contentsOf: url), Data("keep me".utf8))
  }

  func testPermanentDeleteRefusesAFileSwappedForALink() throws {
    let url = try write("linkswap.txt", "original")
    let target = try write("target.txt", "link target")
    let chosen = try XCTUnwrap(ItemIdentity(of: url))
    try FileManager.default.removeItem(at: url)
    try FileManager.default.createSymbolicLink(at: url, withDestinationURL: target)

    XCTAssertThrowsError(try FileSystemMutator().deletePermanently(url, ifUnchangedSince: chosen)) {
      XCTAssertEqual($0 as? FileMutationError, .changedSinceChosen(url))
    }
    XCTAssertEqual(try Data(contentsOf: target), Data("link target".utf8))
    XCTAssertNotNil(ItemIdentity(of: url), "the link is still there")
  }

  func testPermanentDeleteOfAnItemThatVanishedIsRefusedAsMissing() throws {
    let url = try write("gone.txt", "x")
    let chosen = try XCTUnwrap(ItemIdentity(of: url))
    try FileManager.default.removeItem(at: url)
    XCTAssertThrowsError(try FileSystemMutator().deletePermanently(url, ifUnchangedSince: chosen)) {
      XCTAssertEqual($0 as? FileMutationError, .sourceNotFound(url))
    }
  }

  func testPermanentDeleteErasesTheSameItemItWasChosenFor() throws {
    let url = try write("same.txt", "x")
    let chosen = try XCTUnwrap(ItemIdentity(of: url))
    try FileSystemMutator().deletePermanently(url, ifUnchangedSince: chosen)
    XCTAssertFalse(exists(url))
  }

  func testCannotTrashReadsAsPlainText() {
    let url = URL(fileURLWithPath: "/private/tmp/x/stay.txt")
    let text = FileMutationError.cannotTrash(url, reason: "The volume has no Trash.").errorDescription
    XCTAssertEqual(text, "“stay.txt” can't be moved to the Trash. The volume has no Trash.")
  }

  func testChangedSinceChosenReadsAsPlainText() {
    let url = URL(fileURLWithPath: "/private/tmp/x/a.txt")
    XCTAssertEqual(
      FileMutationError.changedSinceChosen(url).errorDescription,
      "“a.txt” changed since you chose to delete it. Nothing was deleted.")
  }

  func testTheWordsNameTheTrashAndPermanentDelete() {
    XCTAssertEqual(TrashWords.menuItem, "Move to Trash")
    XCTAssertEqual(TrashWords.confirmTitle(name: "a.txt"), "Move “a.txt” to the Trash?")
    XCTAssertTrue(TrashWords.confirmMessage(isLink: false).contains("put it back"))
    XCTAssertTrue(TrashWords.confirmMessage(isLink: true).contains("not what it points to"))
    XCTAssertEqual(TrashWords.permanentButton, "Delete Permanently")
    XCTAssertTrue(TrashWords.permanentMessage(reason: "R", isLink: false).contains("cannot be undone"))
  }

  func testALinkToAFileIsALinkByLstat() throws {
    let dir = URL(fileURLWithPath: "/private/tmp/trash-words-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let file = dir.appendingPathComponent("f.txt")
    try "x".write(to: file, atomically: true, encoding: .utf8)
    let toFile = dir.appendingPathComponent("to-file")
    try FileManager.default.createSymbolicLink(at: toFile, withDestinationURL: file)
    let toFolder = dir.appendingPathComponent("to-folder")
    try FileManager.default.createSymbolicLink(at: toFolder, withDestinationURL: dir)
    XCTAssertTrue(TrashWords.isLink(at: toFile), "a link to a file is a link")
    XCTAssertTrue(TrashWords.isLink(at: toFolder))
    XCTAssertFalse(TrashWords.isLink(at: file))
    XCTAssertFalse(TrashWords.isLink(at: dir))
    XCTAssertFalse(TrashWords.isLink(at: dir.appendingPathComponent("missing")))
  }

  func testTheSecondDialogDropsAReasonThatOnlyRepeatsTheTitle() {
    let echo = "“a.txt” couldn’t be moved to the trash."
    XCTAssertEqual(TrashWords.permanentMessage(reason: echo, isLink: false), "Delete it permanently instead? This cannot be undone.")
    XCTAssertEqual(TrashWords.permanentMessage(reason: "", isLink: false), "Delete it permanently instead? This cannot be undone.")
    let cause = "The volume has no Trash."
    XCTAssertTrue(TrashWords.permanentMessage(reason: cause, isLink: false).hasPrefix(cause + "\n\n"))
  }

  func testTheMissingFileMessageIsTrueAfterADeleteInsideCorcToo() {
    let text = SaveQuestion.missing(isFolderThere: true).message
    XCTAssertTrue(text.hasPrefix("It was deleted, moved or renamed. "))
    XCTAssertFalse(text.contains("outside Corc"))
  }
}
