import XCTest

import DocumentCore

@testable import FileWorkspaceCore

/// The fail-closed data guard behind the editor's whole-buffer write path (`replacingFullText`).
/// These are the unit-testable half of bugs #1 (wrong-file editing) and #5 (non-UTF-8 corruption):
/// the SwiftUI `.id` rebind is confirmed live, but the guarantee that a mis-routed or lossy keystroke
/// can NEVER overwrite the wrong bytes lives here, at the model layer, with no AppKit involved.
final class EditorBufferEditGuardTests: XCTestCase {
  private var tempDir: URL!

  override func setUpWithError() throws {
    tempDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("EditorBufferEditGuardTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
  }

  override func tearDownWithError() throws {
    try? FileManager.default.removeItem(at: tempDir)
  }

  // MARK: - Bug #1 (b): a change tagged with a different file's URL must never touch this buffer.

  func testEditFromAnotherFilesURLIsRefusedAndBytesAreUntouched() throws {
    let fileB = tempDir.appendingPathComponent("b.txt")
    try Data("file B original".utf8).write(to: fileB)
    let bufferB = try EditorBuffer.open(url: fileB)

    // The editor is still showing file A and reports A's text tagged with A's URL while B is open.
    let fileA = tempDir.appendingPathComponent("a.txt")
    let result = bufferB.replacingFullText(from: fileA, with: "file A contents plus a keystroke")

    XCTAssertEqual(result, .failure(.editOriginMismatch))
    // The real guarantee: B's bytes are exactly what they were — A's text never leaked in.
    XCTAssertEqual(bufferB.snapshot.source, Array("file B original".utf8))
  }

  func testEditFromTheMatchingURLSucceedsAndReplacesTheText() throws {
    let file = tempDir.appendingPathComponent("b.txt")
    try Data("original".utf8).write(to: file)
    let buffer = try EditorBuffer.open(url: file)

    let result = buffer.replacingFullText(from: file, with: "edited on screen")

    guard case .success(let edited) = result else {
      return XCTFail("expected the matching-URL edit to succeed")
    }
    XCTAssertEqual(String(decoding: edited.snapshot.source, as: UTF8.self), "edited on screen")
  }

  // MARK: - Bug #5: a keystroke on a non-UTF-8 file must never replace exact bytes with a lossy round-trip.

  func testEditOfANonUTF8BufferIsRefusedAndExactBytesArePreserved() throws {
    let file = tempDir.appendingPathComponent("latin1.txt")
    // 0xE9 is "é" in Latin-1 — an invalid standalone UTF-8 byte. Displaying it as UTF-8 yields U+FFFD.
    let rawBytes: [UInt8] = [0x63, 0x61, 0x66, 0xE9]  // "caf" + 0xE9
    try Data(rawBytes).write(to: file)
    let buffer = try EditorBuffer.open(url: file)

    XCTAssertFalse(buffer.isEditableAsUTF8)

    // The lossy on-screen projection ("caf\u{FFFD}") comes back from the editor with one char appended.
    let lossyDisplay = String(decoding: rawBytes, as: UTF8.self) + "x"
    let result = buffer.replacingFullText(from: file, with: lossyDisplay)

    XCTAssertEqual(result, .failure(.bufferNotUTF8Editable))
    // Byte fidelity is sacred: the exact original bytes survive the rejected keystroke.
    XCTAssertEqual(buffer.snapshot.source, rawBytes)
  }

  func testACleanUTF8BufferReportsEditable() throws {
    let file = tempDir.appendingPathComponent("clean.txt")
    try Data("plain ascii and utf-8 ✓".utf8).write(to: file)
    let buffer = try EditorBuffer.open(url: file)

    XCTAssertTrue(buffer.isEditableAsUTF8)
  }
}
