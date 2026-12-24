import XCTest

import DocumentCore

@testable import FileWorkspaceCore

/// Per-tab dirty detection. A buffer is dirty when its in-memory bytes differ from the revision it was
/// opened against (or last saved to). The tab UI shows the unsaved marker off this, and closing a
/// dirty tab warns — so the truth of "dirty" must live here, in pure logic, not in the view.
final class EditorBufferDirtyTests: XCTestCase {
  private var tempDir: URL!

  override func setUpWithError() throws {
    tempDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("EditorBufferDirtyTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
  }

  override func tearDownWithError() throws {
    try? FileManager.default.removeItem(at: tempDir)
  }

  func testAFreshlyOpenedBufferIsNotDirty() throws {
    let file = tempDir.appendingPathComponent("a.txt")
    try Data("original".utf8).write(to: file)
    let buffer = try EditorBuffer.open(url: file)

    XCTAssertFalse(buffer.isDirty)
  }

  func testAnEditedBufferIsDirty() throws {
    let file = tempDir.appendingPathComponent("a.txt")
    try Data("original".utf8).write(to: file)
    let buffer = try EditorBuffer.open(url: file)

    guard case .success(let edited) = buffer.replacingFullText(from: file, with: "edited") else {
      return XCTFail("expected the matching-URL edit to succeed")
    }
    XCTAssertTrue(edited.isDirty)
  }

  func testAnEditThatRestoresTheOriginalBytesIsNotDirty() throws {
    let file = tempDir.appendingPathComponent("a.txt")
    try Data("original".utf8).write(to: file)
    let buffer = try EditorBuffer.open(url: file)

    guard case .success(let typedAway) = buffer.replacingFullText(from: file, with: "changed"),
      case .success(let restored) = typedAway.replacingFullText(from: file, with: "original")
    else {
      return XCTFail("expected both edits to succeed")
    }
    // Byte-for-byte back to the opened content — the SHA anchor matches again, so not dirty.
    XCTAssertFalse(restored.isDirty)
  }

  func testASavedBufferIsNotDirtyAfterItsBaseAdvances() throws {
    let file = tempDir.appendingPathComponent("a.txt")
    try Data("original".utf8).write(to: file)
    let buffer = try EditorBuffer.open(url: file)

    guard case .success(let edited) = buffer.replacingFullText(from: file, with: "edited") else {
      return XCTFail("expected the edit to succeed")
    }
    XCTAssertTrue(edited.isDirty)

    guard case .saved(let saved) = try EditorBufferSaver().save(edited) else {
      return XCTFail("expected a clean save")
    }
    XCTAssertFalse(saved.isDirty)
  }
}
