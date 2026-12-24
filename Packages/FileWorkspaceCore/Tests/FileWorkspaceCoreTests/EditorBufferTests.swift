import XCTest

import DocumentCore

@testable import FileWorkspaceCore

final class EditorBufferTests: XCTestCase {
  private var tempDir: URL!

  override func setUpWithError() throws {
    tempDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("EditorBufferTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
  }

  override func tearDownWithError() throws {
    try? FileManager.default.removeItem(at: tempDir)
  }

  func testOpenReadsFileBytesIntoTheSnapshot() throws {
    let file = tempDir.appendingPathComponent("notes.md")
    try Data("hello world".utf8).write(to: file)

    let buffer = try EditorBuffer.open(url: file)

    XCTAssertEqual(buffer.snapshot.source, Array("hello world".utf8))
    XCTAssertEqual(buffer.url, file)
  }

  func testReplacingBytesChangesOnlyTheRequestedSpan() throws {
    let file = tempDir.appendingPathComponent("notes.md")
    try Data("the quick brown fox".utf8).write(to: file)
    let buffer = try EditorBuffer.open(url: file)

    // Replace "quick" (bytes 4..<9) with "slow" — everything outside that span must be untouched.
    let result = buffer.replacingBytes(in: 4..<9, with: "slow")

    guard case .success(let edited) = result else {
      return XCTFail("expected a successful edit")
    }
    XCTAssertEqual(String(decoding: edited.snapshot.source, as: UTF8.self), "the slow brown fox")
  }

  func testReplacingBytesRejectsAnOutOfBoundsRange() throws {
    let file = tempDir.appendingPathComponent("notes.md")
    try Data("short".utf8).write(to: file)
    let buffer = try EditorBuffer.open(url: file)

    let result = buffer.replacingBytes(in: 0..<999, with: "x")

    XCTAssertEqual(result, .failure(.replacementRangeOutOfBounds))
  }

  func testSaveWritesBytesToDiskWhenNoExternalChangeOccurred() throws {
    let file = tempDir.appendingPathComponent("notes.md")
    try Data("original".utf8).write(to: file)
    let buffer = try EditorBuffer.open(url: file)
    let edited = try XCTUnwrap(buffer.replacingBytes(in: 0..<8, with: "edited").get())

    let result = try EditorBufferSaver().save(edited)

    guard case .saved(let saved) = result else {
      return XCTFail("expected a clean save")
    }
    XCTAssertEqual(try Data(contentsOf: file), Data("edited".utf8))
    XCTAssertEqual(saved.snapshot.source, Array("edited".utf8))
  }

  func testSaveRefusesWhenTheFileChangedExternallySinceOpen() throws {
    let file = tempDir.appendingPathComponent("notes.md")
    try Data("original".utf8).write(to: file)
    let buffer = try EditorBuffer.open(url: file)
    let edited = try XCTUnwrap(buffer.replacingBytes(in: 0..<8, with: "my edit").get())

    // A real external writer changes the file AFTER open but BEFORE save.
    try Data("someone else's edit".utf8).write(to: file)

    let result = try EditorBufferSaver().save(edited)

    guard case .conflict(let conflict) = result else {
      return XCTFail("expected a refused save")
    }
    XCTAssertEqual(conflict.base.bytes, Array("original".utf8))
    XCTAssertEqual(conflict.local.bytes, Array("my edit".utf8))
    XCTAssertEqual(conflict.external.bytes, Array("someone else's edit".utf8))
    // The refusal must be REAL — the external writer's bytes are still on disk, untouched.
    XCTAssertEqual(try Data(contentsOf: file), Data("someone else's edit".utf8))
  }

  func testNoEditOpenSaveRoundTripIsByteIdentical() throws {
    let file = tempDir.appendingPathComponent("mixed.md")
    let original = Data([0x23, 0x20, 0xE2, 0x9C, 0x93, 0x0D, 0x0A, 0x74, 0x61, 0x62, 0x09, 0x65, 0x6E, 0x64])
    try original.write(to: file)
    let originalDigest = DocumentSnapshot.contentRevision(of: Array(original))

    let buffer = try EditorBuffer.open(url: file)
    let result = try EditorBufferSaver().save(buffer)

    guard case .saved(let saved) = result else {
      return XCTFail("expected a clean save")
    }
    let savedBytes = try Data(contentsOf: file)
    XCTAssertEqual(savedBytes, original)
    XCTAssertEqual(DocumentSnapshot.contentRevision(of: Array(savedBytes)), originalDigest)
    XCTAssertEqual(saved.base.bytes, Array(original))
  }
}
