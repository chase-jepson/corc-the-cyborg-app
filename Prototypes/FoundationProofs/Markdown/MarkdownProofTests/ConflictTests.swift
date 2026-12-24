import Foundation
import XCTest

@testable import MarkdownPrototype

/// Sub-task 7c: workspace reconciliation (OD-3, the ruled fuller path). A save whose OPEN revision no
/// longer matches the file's on-disk revision is refused fail-closed; neither revision is discarded.
/// The owner reconciles by reload, keep-local, or a three-way merge. Non-overlapping edits combine;
/// overlapping edits surface a conflict region retaining BOTH sides (P-4, UX-5, PR-5).
///
/// The external change is produced by a REAL separate process (`/bin/sh` writing the file over a
/// pipe) between open and save — not a mocked revision counter.
///
/// MUTATION POINT map (production label -> proving test):
///   1  stale-save guard              -> testStaleSaveIsRefusedAgainstARealExternalWriter
///   2  no-discard on reload          -> testReloadAdoptsExternalWithoutDiscardingLocal
///   3  no silent overwrite           -> testKeepLocalRefusesSilentOverwrite
///   4  conflict retains both sides   -> testMergeSurfacesConflictRegionRetainingBothSides
///
/// Each mutation is revert-proven RED->GREEN in the report.
final class ConflictTests: XCTestCase {
  private let reconciler = DocumentReconciler()
  private let editor = DocumentEditor()

  // MARK: - Real external writer (a separate process mutates the file)

  private func temporaryFile() throws -> URL {
    let dir = FileManager.default.temporaryDirectory
      .appendingPathComponent("markdown-conflict-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir.appendingPathComponent("doc.md")
  }

  /// Mutate `url` from a genuinely separate OS process: `/bin/sh` runs `cat > file`, fed the new
  /// bytes over stdin. This is the P-4 real external writer, not an in-process revision bump.
  private func externalProcessWrite(_ bytes: [UInt8], to url: URL) throws {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/bin/sh")
    process.arguments = ["-c", "cat > \"$1\"", "sh", url.path]
    let stdin = Pipe()
    process.standardInput = stdin
    try process.run()
    stdin.fileHandleForWriting.write(Data(bytes))
    try stdin.fileHandleForWriting.close()
    process.waitUntilExit()
    XCTAssertEqual(process.terminationStatus, 0, "external writer process failed")
  }

  private func read(_ url: URL) throws -> [UInt8] {
    Array(try Data(contentsOf: url))
  }

  private func bytes(_ s: String) -> [UInt8] { Array(s.utf8) }

  // MARK: - Test 1: stale save refused against a REAL external writer (P-4, MUTATION POINT 1)

  func testStaleSaveIsRefusedAgainstARealExternalWriter() throws {
    let file = try temporaryFile()
    let baseText = "# Notes\n\n- [ ] alpha\n- [ ] bravo\n"
    try Data(bytes(baseText)).write(to: file)

    // Open the document.
    let base = RevisionedBytes(try read(file))
    let openSnapshot = DocumentSnapshot(source: base.bytes, flavor: .strictlyGitHub)

    // Make a local edit (check the first task).
    let map = DocumentNodeMap(snapshot: openSnapshot)
    let item = try XCTUnwrap(map.nodes(ofKind: "ListItem").first)
    let localSnapshot: DocumentSnapshot
    switch editor.apply(
      SemanticEdit(
        documentID: UUID(), expectedRevision: openSnapshot.revision, nodeID: item.nodeID,
        operation: .setTaskChecked(true)), to: openSnapshot)
    {
    case .success(let s): localSnapshot = s
    case .failure(let r): return XCTFail("local edit rejected: \(r)")
    }
    let local = RevisionedBytes(localSnapshot.source)

    // A REAL separate process changes the file on disk between open and save.
    let externalText = "# Notes\n\n- [ ] alpha\n- [ ] bravo\n- [ ] charlie\n"
    try externalProcessWrite(bytes(externalText), to: file)

    // Save attempt: the on-disk revision no longer matches the open revision.
    let onDisk = RevisionedBytes(try read(file))
    XCTAssertNotEqual(base.revision, onDisk.revision, "external writer did not change the file")

    let decision = reconciler.evaluateSave(base: base, local: local, onDisk: onDisk)
    guard case .staleRefused(let conflict) = decision else {
      return XCTFail("stale save was not refused: \(decision)")
    }
    // Neither revision is discarded: the conflict retains base, local, and external.
    XCTAssertEqual(conflict.base.bytes, base.bytes)
    XCTAssertEqual(conflict.local.bytes, local.bytes)
    XCTAssertEqual(conflict.external.bytes, onDisk.bytes)
    // Fail-closed: the refusal did not overwrite the external file.
    XCTAssertEqual(try read(file), onDisk.bytes)
  }

  func testCleanSaveWhenNoExternalWriterRan() throws {
    let file = try temporaryFile()
    let baseText = "# Notes\n\nBody.\n"
    try Data(bytes(baseText)).write(to: file)
    let base = RevisionedBytes(try read(file))
    // No external writer. On-disk revision still equals the open revision.
    let onDisk = RevisionedBytes(try read(file))
    let local = RevisionedBytes(bytes("# Notes\n\nEdited body.\n"))
    guard case .cleanSave(let toWrite) = reconciler.evaluateSave(base: base, local: local, onDisk: onDisk)
    else {
      return XCTFail("a save with no external change was not clean")
    }
    XCTAssertEqual(toWrite.bytes, local.bytes)
  }

  // MARK: - Test 2: reload adopts external without discarding local (MUTATION POINT 2)

  func testReloadAdoptsExternalWithoutDiscardingLocal() throws {
    let conflict = Conflict(
      base: RevisionedBytes(bytes("a\nb\nc\n")),
      local: RevisionedBytes(bytes("a\nLOCAL\nc\n")),
      external: RevisionedBytes(bytes("a\nEXTERNAL\nc\n")))

    let result = reconciler.resolve(conflict, choosing: .reload)
    guard case .adoptedExternal(let adopted, let retainedLocal) = result else {
      return XCTFail("reload did not adopt external: \(result)")
    }
    XCTAssertEqual(adopted.bytes, conflict.external.bytes)
    // The local revision is RETAINED, never discarded.
    XCTAssertEqual(retainedLocal.bytes, conflict.local.bytes)
  }

  // MARK: - Test 3: keep-local refuses a silent overwrite (MUTATION POINT 3)

  func testKeepLocalRefusesSilentOverwrite() throws {
    let conflict = Conflict(
      base: RevisionedBytes(bytes("a\nb\nc\n")),
      local: RevisionedBytes(bytes("a\nLOCAL\nc\n")),
      external: RevisionedBytes(bytes("a\nEXTERNAL\nc\n")))

    let result = reconciler.resolve(conflict, choosing: .keepLocal)
    guard case .keptLocalPendingConfirmation(let kept, let external) = result else {
      return XCTFail("keep-local silently overwrote: \(result)")
    }
    XCTAssertEqual(kept.bytes, conflict.local.bytes)
    // The external change is re-surfaced — the overwrite is not silent.
    XCTAssertEqual(external.bytes, conflict.external.bytes)
  }

  // MARK: - Test: three-way merge combines non-overlapping edits (PR-5 adopt-with-confirmation)

  func testMergeCombinesNonOverlappingExternalAndLocalEdits() throws {
    // base 5 lines; local changes line 2; external changes line 4 — disjoint.
    let conflict = Conflict(
      base: RevisionedBytes(bytes("one\ntwo\nthree\nfour\nfive\n")),
      local: RevisionedBytes(bytes("one\nLOCAL\nthree\nfour\nfive\n")),
      external: RevisionedBytes(bytes("one\ntwo\nthree\nEXTERNAL\nfive\n")))

    let result = reconciler.resolve(conflict, choosing: .merge)
    guard case .merged(let merged, let report) = result else {
      return XCTFail("merge did not run: \(result)")
    }
    XCTAssertFalse(report.hasConflicts, "disjoint edits should not conflict")
    XCTAssertFalse(report.materialChange, "a clean merge is adopted with confirmation, not paused")
    // BOTH edits are present; neither side was discarded.
    let text = String(decoding: merged.bytes, as: UTF8.self)
    XCTAssertTrue(text.contains("LOCAL"))
    XCTAssertTrue(text.contains("EXTERNAL"))
    XCTAssertEqual(text, "one\nLOCAL\nthree\nEXTERNAL\nfive\n")
  }

  // MARK: - Test 4: merge surfaces conflict retaining both sides (MUTATION POINT 4, PR-5 pause)

  func testMergeSurfacesConflictRegionRetainingBothSides() throws {
    // base; local and external both change the SAME line differently.
    let conflict = Conflict(
      base: RevisionedBytes(bytes("one\ntwo\nthree\n")),
      local: RevisionedBytes(bytes("one\nLOCAL TWO\nthree\n")),
      external: RevisionedBytes(bytes("one\nEXTERNAL TWO\nthree\n")))

    let result = reconciler.resolve(conflict, choosing: .merge)
    guard case .merged(let merged, let report) = result else {
      return XCTFail("merge did not run: \(result)")
    }
    XCTAssertTrue(report.hasConflicts)
    // PR-5: a conflicting / material change pauses affected work and re-enters the adversarial gate.
    XCTAssertTrue(report.materialChange)
    // NEITHER side is discarded — the conflict region retains both.
    let region = try XCTUnwrap(report.conflictRegions.first)
    XCTAssertEqual(region.localLines, ["LOCAL TWO"])
    XCTAssertEqual(region.externalLines, ["EXTERNAL TWO"])
    let text = String(decoding: merged.bytes, as: UTF8.self)
    XCTAssertTrue(text.contains("LOCAL TWO"))
    XCTAssertTrue(text.contains("EXTERNAL TWO"))
  }

  // A full reconciliation round trip driven end-to-end by a real external writer.
  func testEndToEndReconciliationWithRealExternalWriterMergesCleanly() throws {
    let file = try temporaryFile()
    try Data(bytes("alpha\nbravo\ncharlie\ndelta\n")).write(to: file)
    let base = RevisionedBytes(try read(file))

    // Local edit: change the first line.
    let local = RevisionedBytes(bytes("ALPHA\nbravo\ncharlie\ndelta\n"))

    // External process edit: change the last content line — disjoint from local.
    try externalProcessWrite(bytes("alpha\nbravo\ncharlie\nDELTA\n"), to: file)
    let onDisk = RevisionedBytes(try read(file))

    guard case .staleRefused(let conflict) = reconciler.evaluateSave(base: base, local: local, onDisk: onDisk)
    else {
      return XCTFail("expected a stale-save refusal")
    }
    guard case .merged(let merged, let report) = reconciler.resolve(conflict, choosing: .merge) else {
      return XCTFail("merge did not run")
    }
    XCTAssertFalse(report.hasConflicts)
    XCTAssertEqual(String(decoding: merged.bytes, as: UTF8.self), "ALPHA\nbravo\ncharlie\nDELTA\n")
  }
}
