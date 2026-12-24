import XCTest

import DocumentCore

@testable import FileWorkspaceCore

final class EditorBufferReconcilerTests: XCTestCase {
  private var tempDir: URL!

  override func setUpWithError() throws {
    tempDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("EditorBufferReconcilerTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
  }

  override func tearDownWithError() throws {
    try? FileManager.default.removeItem(at: tempDir)
  }

  /// A `Conflict` can only be constructed inside DocumentCore, so tests derive a REAL one the same way
  /// production code does: open, edit, let a real external writer change the file, then attempt a save
  /// that gets refused.
  private func triggerConflict(base: String, local: String, external: String, at file: URL) throws -> (
    buffer: EditorBuffer, conflict: Conflict
  ) {
    try Data(base.utf8).write(to: file)
    let opened = try EditorBuffer.open(url: file)
    let edited = try XCTUnwrap(
      opened.replacingBytes(in: 0..<opened.snapshot.source.count, with: local).get())
    try Data(external.utf8).write(to: file)
    guard case .conflict(let conflict) = try EditorBufferSaver().save(edited) else {
      throw XCTSkip("setup did not produce a conflict")
    }
    return (edited, conflict)
  }

  func testReloadAdoptsExternalContentAndASecondSaveIsImmediatelyClean() throws {
    let file = tempDir.appendingPathComponent("f.txt")
    let (buffer, conflict) = try triggerConflict(
      base: "original", local: "my local edit", external: "external content", at: file)

    let resolution = EditorBufferReconciler().resolve(conflict, choosing: .reload, for: buffer)

    guard case .reloadedExternal(let reloaded) = resolution else {
      return XCTFail("expected reloadedExternal")
    }
    XCTAssertEqual(String(decoding: reloaded.snapshot.source, as: UTF8.self), "external content")

    // Prove the anchor is actually right, not just assert a field: an immediate save() must be clean
    // since disk still holds exactly "external content".
    guard case .saved = try EditorBufferSaver().save(reloaded) else {
      return XCTFail("expected a clean save after reload")
    }
  }

  func testKeepLocalLeavesLocalBytesUntouchedButASecondSaveThenOverwrites() throws {
    let file = tempDir.appendingPathComponent("f.txt")
    let (buffer, conflict) = try triggerConflict(
      base: "original", local: "my local edit", external: "external content", at: file)

    let resolution = EditorBufferReconciler().resolve(conflict, choosing: .keepLocal, for: buffer)

    guard case .readyToOverwrite(let ready) = resolution else {
      return XCTFail("expected readyToOverwrite")
    }
    XCTAssertEqual(String(decoding: ready.snapshot.source, as: UTF8.self), "my local edit")

    guard case .saved = try EditorBufferSaver().save(ready) else {
      return XCTFail("expected save to now succeed")
    }
    XCTAssertEqual(try Data(contentsOf: file), Data("my local edit".utf8))
  }

  func testMergeProducesCombinedBytesAndASecondSaveWritesThem() throws {
    let file = tempDir.appendingPathComponent("f.txt")
    // Disjoint one-line-each edits so the merge has NO conflicting region — proves both sides land.
    let base = "line1\nline2\nline3"
    let local = "line1 LOCAL\nline2\nline3"
    let external = "line1\nline2\nline3 EXTERNAL"
    let (buffer, conflict) = try triggerConflict(base: base, local: local, external: external, at: file)

    let resolution = EditorBufferReconciler().resolve(conflict, choosing: .merge, for: buffer)

    guard case .merged(let merged, let report) = resolution else { return XCTFail("expected merged") }
    XCTAssertFalse(report.hasConflicts)
    let mergedText = String(decoding: merged.snapshot.source, as: UTF8.self)
    XCTAssertTrue(mergedText.contains("line1 LOCAL"))
    XCTAssertTrue(mergedText.contains("line3 EXTERNAL"))

    guard case .saved = try EditorBufferSaver().save(merged) else {
      return XCTFail("expected save to succeed, writing the merged bytes")
    }
    XCTAssertEqual(try Data(contentsOf: file), Data(mergedText.utf8))
  }

  /// The conflict banner doesn't stop typing: a merge chosen afterwards must include what was typed
  /// after the save was refused, not just the bytes the refused save carried.
  func testMergeUsesTheBufferAsItIsNowNotAsItWasWhenTheSaveWasRefused() throws {
    let file = tempDir.appendingPathComponent("f.txt")
    let (buffer, conflict) = try triggerConflict(
      base: "one\ntwo\nthree\n", local: "one\nLOCAL two\nthree\n",
      external: "one\ntwo\nthree\nEXTERNAL\n", at: file)
    let typedSince = try XCTUnwrap(
      buffer.replacingFullText(from: file, with: "MORE one\nLOCAL two\nthree\n").get())

    guard case .merged(let merged, _) = EditorBufferReconciler().resolve(
      conflict, choosing: .merge, for: typedSince)
    else { return XCTFail("expected a merge") }

    let text = String(decoding: merged.snapshot.source, as: UTF8.self)
    XCTAssertTrue(text.contains("MORE one"), text)
    XCTAssertTrue(text.contains("LOCAL two"), text)
    XCTAssertTrue(text.contains("EXTERNAL"), text)
  }

  func testInvalidExternalBytesRefuseMergeAndKeepAllThreeRevisionsRecoverable() throws {
    let file = tempDir.appendingPathComponent("red.txt")
    let base = Array("a\nb\n".utf8)
    let local = Array("local a\nb\n".utf8)
    let external: [UInt8] = [0x61, 0x0a, 0xff, 0x62, 0x0a]
    try Data(base).write(to: file)
    let opened = try EditorBuffer.open(url: file)
    let edited = try opened.replacingFullText(from: file, with: "local a\nb\n").get()
    try Data(external).write(to: file)
    guard case .conflict(let conflict) = try EditorBufferSaver().save(edited) else {
      return XCTFail("expected a refused save")
    }

    XCTAssertEqual(conflict.base.bytes, base)
    XCTAssertEqual(conflict.local.bytes, local)
    XCTAssertEqual(conflict.external.bytes, external)
    XCTAssertEqual(
      EditorBufferReconciler().resolve(conflict, choosing: .merge, for: edited),
      .mergeRefusedInvalidUTF8)
    XCTAssertEqual(edited.snapshot.source, local)
    XCTAssertEqual(edited.base.bytes, base)
    XCTAssertEqual(try Array(Data(contentsOf: file)), external)

    guard case .reloadedExternal(let reloaded) = EditorBufferReconciler().resolve(
      conflict, choosing: .reload, for: edited)
    else { return XCTFail("reload unavailable") }
    XCTAssertEqual(reloaded.snapshot.source, external)
    XCTAssertEqual(try Array(Data(contentsOf: file)), external)

    guard case .readyToOverwrite(let ready) = EditorBufferReconciler().resolve(
      conflict, choosing: .keepLocal, for: edited)
    else { return XCTFail("keep-local unavailable") }
    XCTAssertEqual(ready.snapshot.source, local)
    XCTAssertEqual(try Array(Data(contentsOf: file)), external)
    guard case .saved = try EditorBufferSaver().save(ready) else {
      return XCTFail("explicit Keep Mine could not save")
    }
    XCTAssertEqual(try Array(Data(contentsOf: file)), local)
  }

  func testInvalidUTF8MergeMessageExplainsRecoveryChoices() {
    XCTAssertEqual(
      EditorConflictResolution.invalidUTF8MergeMessage(for: URL(fileURLWithPath: "/tmp/red.txt")),
      "Couldn't merge red.txt: one version has bytes that aren't valid UTF-8. Your edits and the file on disk are still here. Choose Keep Mine, Reload From Disk, or Save As.")
  }

  func testMergeChecksTheCurrentBufferBytesAfterTheConflictWasRaised() throws {
    let file = tempDir.appendingPathComponent("current.txt")
    let (buffer, conflict) = try triggerConflict(
      base: "one\ntwo\n", local: "LOCAL\ntwo\n", external: "one\nEXTERNAL\n", at: file)
    let currentBytes = [UInt8(0xff)] + buffer.snapshot.source
    let current = EditorBuffer(
      url: file, snapshot: DocumentSnapshot(source: currentBytes, flavor: .both), base: buffer.base)

    XCTAssertEqual(
      EditorBufferReconciler().resolve(conflict, choosing: .merge, for: current),
      .mergeRefusedInvalidUTF8)
    XCTAssertEqual(current.snapshot.source, currentBytes)
    XCTAssertEqual(current.base.bytes, conflict.base.bytes)
    XCTAssertEqual(try Array(Data(contentsOf: file)), conflict.external.bytes)
  }

  /// The agent wrote again after the banner came up. Reload From Disk must show what is on disk now —
  /// not the bytes the refused save saw, which would read as clean yet be stale.
  func testReloadReadsTheDiskAsItIsWhenChosen() throws {
    let file = tempDir.appendingPathComponent("f.txt")
    let (buffer, conflict) = try triggerConflict(
      base: "original", local: "my local edit", external: "external one", at: file)
    try Data("external two".utf8).write(to: file)

    guard case .reloadedExternal(let reloaded) = EditorBufferReconciler().resolve(
      conflict, choosing: .reload, for: buffer)
    else { return XCTFail("expected a reload") }

    XCTAssertEqual(String(decoding: reloaded.snapshot.source, as: UTF8.self), "external two")
    XCTAssertFalse(reloaded.isDirty)
    guard case .saved = try EditorBufferSaver().save(reloaded) else {
      return XCTFail("the reloaded buffer matches the disk, so its save is clean")
    }
  }

  /// QA 2026-09-30 (editor A1): the file was removed, or its permissions changed, after the conflict
  /// banner came up. Reload From Disk must keep the edits — never swap in the stale bytes the refused
  /// save saw, or a blank — and say why nothing was reloaded.
  func testReloadOfARemovedFileKeepsTheEdits() throws {
    let file = tempDir.appendingPathComponent("f.txt")
    let (buffer, conflict) = try triggerConflict(
      base: "original", local: "my local edit", external: "", at: file)
    try FileManager.default.removeItem(at: file)

    XCTAssertEqual(EditorBufferReconciler().resolve(conflict, choosing: .reload, for: buffer), .diskUnreadable)
  }

  func testReloadOfAFileThatCantBeReadKeepsTheEdits() throws {
    let file = tempDir.appendingPathComponent("f.txt")
    let (buffer, conflict) = try triggerConflict(
      base: "original", local: "my local edit", external: "external content", at: file)
    try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: file.path)
    defer { try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.path) }

    XCTAssertEqual(EditorBufferReconciler().resolve(conflict, choosing: .reload, for: buffer), .diskUnreadable)
  }

  func testTheUnreadableMessageNamesTheFileAndKeepsTheEdits() {
    XCTAssertEqual(
      EditorConflictResolution.unreadableMessage(for: URL(fileURLWithPath: "/private/tmp/demo/notes.md")),
      "Couldn't reload notes.md: it was removed or can't be read. Your edits are still here.")
  }
}
