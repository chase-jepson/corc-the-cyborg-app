import XCTest

@testable import FileWorkspaceCore

/// Tree file operations: create file/folder, rename, delete, move. Every operation is fail-closed —
/// it refuses to overwrite an existing destination, refuses an invalid name, and refuses a missing
/// source, throwing a typed error rather than silently clobbering. The refuse-overwrite guards are
/// the data-safety heart of this type (a bare `FileManager.createFile` truncates an existing file).
final class FileSystemMutatorTests: XCTestCase {
  private var tempDir: URL!
  private let mutator = FileSystemMutator()

  override func setUpWithError() throws {
    tempDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("FileSystemMutatorTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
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

  // MARK: - Create

  func testCreateFileMakesAnEmptyFileAndReturnsItsURL() throws {
    let url = try mutator.createFile(named: "new.txt", in: tempDir)
    XCTAssertEqual(url, tempDir.appendingPathComponent("new.txt"))
    XCTAssertEqual(try Data(contentsOf: url), Data())
  }

  func testCreateFolderMakesADirectory() throws {
    let url = try mutator.createFolder(named: "sub", in: tempDir)
    var isDir: ObjCBool = false
    XCTAssertTrue(FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir))
    XCTAssertTrue(isDir.boolValue)
  }

  func testCreateFileRefusesToOverwriteAnExistingFileAndPreservesItsBytes() throws {
    _ = try write("keep.txt", "important data")
    XCTAssertThrowsError(try mutator.createFile(named: "keep.txt", in: tempDir)) { error in
      XCTAssertEqual(
        error as? FileMutationError,
        .destinationExists(tempDir.appendingPathComponent("keep.txt")))
    }
    // The real guarantee: the existing file is byte-for-byte intact, not truncated.
    XCTAssertEqual(try Data(contentsOf: tempDir.appendingPathComponent("keep.txt")),
      Data("important data".utf8))
  }

  func testCreateRefusesAnInvalidName() throws {
    XCTAssertThrowsError(try mutator.createFile(named: "", in: tempDir)) {
      XCTAssertEqual($0 as? FileMutationError, .invalidName(""))
    }
    XCTAssertThrowsError(try mutator.createFile(named: "a/b.txt", in: tempDir)) {
      XCTAssertEqual($0 as? FileMutationError, .invalidName("a/b.txt"))
    }
    XCTAssertThrowsError(try mutator.createFolder(named: "..", in: tempDir)) {
      XCTAssertEqual($0 as? FileMutationError, .invalidName(".."))
    }
  }

  // MARK: - Rename

  func testRenameMovesTheFileToTheNewNameInTheSameDirectory() throws {
    let src = try write("old.txt", "body")
    let renamed = try mutator.rename(src, to: "new.txt")
    XCTAssertEqual(renamed, tempDir.appendingPathComponent("new.txt"))
    XCTAssertFalse(exists(src))
    XCTAssertEqual(try Data(contentsOf: renamed), Data("body".utf8))
  }

  func testRenameRefusesToClobberAnExistingSiblingAndKeepsBothFiles() throws {
    let a = try write("a.txt", "A body")
    _ = try write("b.txt", "B body")
    XCTAssertThrowsError(try mutator.rename(a, to: "b.txt")) {
      XCTAssertEqual($0 as? FileMutationError, .destinationExists(tempDir.appendingPathComponent("b.txt")))
    }
    // Neither file was harmed.
    XCTAssertEqual(try Data(contentsOf: a), Data("A body".utf8))
    XCTAssertEqual(try Data(contentsOf: tempDir.appendingPathComponent("b.txt")), Data("B body".utf8))
  }

  func testRenameRefusesAMissingSource() throws {
    let ghost = tempDir.appendingPathComponent("ghost.txt")
    XCTAssertThrowsError(try mutator.rename(ghost, to: "x.txt")) {
      XCTAssertEqual($0 as? FileMutationError, .sourceNotFound(ghost))
    }
  }

  // MARK: - Delete

  func testDeletePermanentlyRemovesTheFile() throws {
    let url = try write("gone.txt", "x")
    try mutator.deletePermanently(url)
    XCTAssertFalse(exists(url))
  }

  func testDeletePermanentlyRefusesAMissingSource() throws {
    let ghost = tempDir.appendingPathComponent("ghost.txt")
    XCTAssertThrowsError(try mutator.deletePermanently(ghost)) {
      XCTAssertEqual($0 as? FileMutationError, .sourceNotFound(ghost))
    }
  }

  // MARK: - Move

  func testMoveRelocatesTheFileIntoTheDestinationDirectory() throws {
    let src = try write("doc.txt", "body")
    let dstDir = try mutator.createFolder(named: "into", in: tempDir)
    let moved = try mutator.move(src, into: dstDir)
    XCTAssertEqual(moved, dstDir.appendingPathComponent("doc.txt"))
    XCTAssertFalse(exists(src))
    XCTAssertEqual(try Data(contentsOf: moved), Data("body".utf8))
  }

  func testMoveRefusesToClobberAFileAlreadyAtTheDestination() throws {
    let src = try write("doc.txt", "source body")
    let dstDir = try mutator.createFolder(named: "into", in: tempDir)
    let collision = dstDir.appendingPathComponent("doc.txt")
    try Data("existing body".utf8).write(to: collision)

    XCTAssertThrowsError(try mutator.move(src, into: dstDir)) {
      XCTAssertEqual($0 as? FileMutationError, .destinationExists(collision))
    }
    XCTAssertEqual(try Data(contentsOf: collision), Data("existing body".utf8))
    XCTAssertEqual(try Data(contentsOf: src), Data("source body".utf8))
  }

  func testMoveRefusesADestinationThatIsNotADirectory() throws {
    let src = try write("doc.txt", "body")
    let notADir = try write("file.txt", "x")
    XCTAssertThrowsError(try mutator.move(src, into: notADir)) {
      XCTAssertEqual($0 as? FileMutationError, .destinationNotADirectory(notADir))
    }
  }
}

/// QA pass 5 B1: the tree lists links to folders and dangling links as entries of their own. Rename,
/// Move and Delete act on the link itself, never on what it points to, and a dangling link counts as
/// a taken name: creating a file there would write through the link, wherever it points.
final class FileSystemMutatorLinkTests: XCTestCase {
  private var tempDir: URL!
  private let mutator = FileSystemMutator()

  override func setUpWithError() throws {
    tempDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("FileSystemMutatorLinkTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
  }

  override func tearDownWithError() throws {
    try? FileManager.default.removeItem(at: tempDir)
  }

  private func link(_ name: String, to destination: String) throws -> URL {
    let url = tempDir.appendingPathComponent(name)
    try FileManager.default.createSymbolicLink(atPath: url.path, withDestinationPath: destination)
    return url
  }

  private func isEntry(_ url: URL) -> Bool {
    (try? FileManager.default.attributesOfItem(atPath: url.path)) != nil
  }

  func testDeletingALinkToAFolderKeepsTheFolder() throws {
    let target = tempDir.appendingPathComponent("target", isDirectory: true)
    try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
    try Data("keep".utf8).write(to: target.appendingPathComponent("a.txt"))
    let linked = try link("linked", to: "target")

    try mutator.deletePermanently(linked)

    XCTAssertFalse(isEntry(linked))
    XCTAssertEqual(try String(contentsOf: target.appendingPathComponent("a.txt"), encoding: .utf8), "keep")
  }

  func testADanglingLinkCanBeDeleted() throws {
    let dangling = try link("gone", to: "no-such-target")

    try mutator.deletePermanently(dangling)

    XCTAssertFalse(isEntry(dangling))
  }

  func testADanglingLinkCanBeRenamedAndMoved() throws {
    let dangling = try link("gone", to: "no-such-target")
    let folder = tempDir.appendingPathComponent("folder", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

    let renamed = try mutator.rename(dangling, to: "still-gone")
    let moved = try mutator.move(renamed, into: folder)

    XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: moved.path), "no-such-target")
  }

  /// Before: the name looked free, and the new file was written where the link points.
  func testCreatingAFileWhereADanglingLinkIsIsRefused() throws {
    let outside = tempDir.appendingPathComponent("outside-target.txt")
    let dangling = try link("name.txt", to: outside.path)

    XCTAssertThrowsError(try mutator.createFile(named: "name.txt", in: tempDir)) {
      XCTAssertEqual($0 as? FileMutationError, .destinationExists(dangling))
    }
    XCTAssertFalse(isEntry(outside), "nothing was written through the link")
    XCTAssertThrowsError(try mutator.createFolder(named: "name.txt", in: tempDir))
  }

  /// The mutator itself sees the name as taken and says so in its own words ("already exists"). Checked
  /// with `fileExists`, the name looked free and only `moveItem`'s Cocoa error stopped it (review LOW-1).
  func testMovingOntoADanglingLinkIsRefused() throws {
    let source = tempDir.appendingPathComponent("a.txt")
    try Data("a".utf8).write(to: source)
    let folder = tempDir.appendingPathComponent("folder", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let taken = folder.appendingPathComponent("a.txt")
    try FileManager.default.createSymbolicLink(atPath: taken.path, withDestinationPath: "no-such-target")

    XCTAssertThrowsError(try mutator.move(source, into: folder)) {
      XCTAssertEqual($0 as? FileMutationError, .destinationExists(taken))
    }
    XCTAssertTrue(isEntry(source))
    XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: taken.path), "no-such-target")
  }

  func testRenamingOntoADanglingLinksNameIsRefused() throws {
    let source = tempDir.appendingPathComponent("a.txt")
    try Data("a".utf8).write(to: source)
    let taken = try link("b.txt", to: "no-such-target")

    XCTAssertThrowsError(try mutator.rename(source, to: "b.txt")) {
      XCTAssertEqual($0 as? FileMutationError, .destinationExists(taken))
    }
    XCTAssertTrue(isEntry(source))
    XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: taken.path), "no-such-target")
  }
}
