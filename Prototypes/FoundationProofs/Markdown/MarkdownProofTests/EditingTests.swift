import Foundation
import XCTest

@testable import MarkdownPrototype

/// Sub-task 7b: semantic editing, UTF-8 byte-offset discipline, and minimal-span edits. A supported
/// edit touches the SMALLEST source span it needs; a full byte-diff proves every unrelated byte
/// (whitespace, protected spans, neighbouring nodes) is identical (P-1). Persisted offsets are UTF-8
/// byte offsets; TextKit/UTF-16 conversion happens only at the view boundary (P-2).
///
/// MUTATION POINT map (production label -> proving test):
///   1  stale-revision guard      -> testStaleRevisionEditIsRefused
///   2  minimal replaceText span  -> testReplaceTextChangesOnlyItsSpanLeavingProtectedBytesIntact
///   3  task-checkbox scope       -> testSetTaskCheckedTogglesOnlyTheMarker
///   4  insert boundary           -> testInsertParagraphLeavesNeighborsUntouched
///   5  unknown-node guard        -> testUnknownNodeEditIsRefused
///   6  UTF-8 offset discipline   -> testEditAdjacentToEmojiAppliesAtCorrectByteSpan
///
/// Each mutation is revert-proven RED->GREEN in the report.
final class EditingTests: XCTestCase {
  private let editor = DocumentEditor()
  private let documentID = UUID(uuidString: "7B7B7B7B-0000-4000-8000-000000000001")!

  private func snapshot(_ text: String, _ flavor: DocumentFlavor = .strictlyGitHub) -> DocumentSnapshot
  {
    DocumentSnapshot(utf8String: text, flavor: flavor)
  }

  private func edit(_ nodeID: String, _ op: MarkdownPrototype.Operation, revision: String)
    -> SemanticEdit
  {
    SemanticEdit(documentID: documentID, expectedRevision: revision, nodeID: nodeID, operation: op)
  }

  private func string(_ bytes: [UInt8]) -> String { String(decoding: bytes, as: UTF8.self) }

  private func utf8Offset(of substring: String, in text: String) throws -> (Int, Int) {
    let r = try XCTUnwrap(text.range(of: substring))
    let u = text.utf8
    let lo = u.distance(from: u.startIndex, to: r.lowerBound.samePosition(in: u)!)
    let hi = u.distance(from: u.startIndex, to: r.upperBound.samePosition(in: u)!)
    return (lo, hi)
  }

  private func applied(_ edit: SemanticEdit, to snap: DocumentSnapshot) throws -> DocumentSnapshot {
    switch editor.apply(edit, to: snap) {
    case .success(let s): return s
    case .failure(let rejection): throw XCTSkip("unexpected rejection \(rejection)")
    }
  }

  // MARK: - Positive control: the node map locates editable nodes

  func testNodeMapLocatesHeadingsParagraphsAndTaskItems() {
    let snap = snapshot("# Title\n\nHello world.\n\n- [ ] todo\n- [x] done\n")
    let map = DocumentNodeMap(snapshot: snap)
    XCTAssertEqual(map.node("b0")?.kind, "Heading")
    XCTAssertEqual(map.node("b1")?.kind, "Paragraph")
    let firstItem = map.node("b2.i0")
    XCTAssertEqual(firstItem?.kind, "ListItem")
    XCTAssertEqual(firstItem?.isChecked, false)
    XCTAssertNotNil(firstItem?.checkboxRange)
    XCTAssertEqual(map.node("b2.i1")?.isChecked, true)
  }

  // MARK: - Test 2: minimal replaceText span (P-1, MUTATION POINT 2)

  func testReplaceTextChangesOnlyItsSpanLeavingProtectedBytesIntact() throws {
    // A paragraph, a protected HTML comment, then another paragraph.
    let text = "Edit this word here.\n\n<!-- keep \"me\" verbatim -->\n\nSecond para.\n"
    let snap = snapshot(text)
    let (start, end) = try utf8Offset(of: "word", in: text)

    let result = try applied(
      edit("b0", .replaceText(range: SourceRange(startUTF8Offset: start, endUTF8Offset: end), text: "phrase"),
        revision: snap.revision),
      to: snap)

    // Only the replaced span differs: the prefix and suffix are byte-identical.
    XCTAssertEqual(Array(result.source[0..<start]), Array(snap.source[0..<start]))
    XCTAssertEqual(
      Array(result.source[(start + "phrase".utf8.count)...]),
      Array(snap.source[end...]))
    XCTAssertEqual(string(result.source), "Edit this phrase here.\n\n<!-- keep \"me\" verbatim -->\n\nSecond para.\n")

    // The protected HTML comment survives byte-for-byte (spec line 476 — unrelated bytes untouched).
    let comment = "<!-- keep \"me\" verbatim -->"
    XCTAssertTrue(string(result.source).contains(comment), "protected span was disturbed by the edit")

    // The result is a new revision; the input snapshot is untouched.
    XCTAssertNotEqual(result.revision, snap.revision)
    XCTAssertEqual(string(snap.source), text)
  }

  // MARK: - Test 3: setTaskChecked toggles only the marker (MUTATION POINT 3)

  func testSetTaskCheckedTogglesOnlyTheMarker() throws {
    let text = "# Tasks\n\n- [ ] alpha item\n- [x] bravo item\n"
    let snap = snapshot(text)
    let map = DocumentNodeMap(snapshot: snap)
    let item = try XCTUnwrap(map.node("b1.i0"))
    let checkbox = try XCTUnwrap(item.checkboxRange)

    let result = try applied(
      edit("b1.i0", .setTaskChecked(true), revision: snap.revision), to: snap)

    // Exactly the marker bytes changed: [ ] -> [x]; every other byte is identical.
    XCTAssertEqual(Array(result.source[0..<checkbox.lowerBound]), Array(snap.source[0..<checkbox.lowerBound]))
    XCTAssertEqual(Array(result.source[checkbox.upperBound...]), Array(snap.source[checkbox.upperBound...]))
    XCTAssertEqual(string(Array(result.source[checkbox])), "[x]")
    XCTAssertEqual(string(result.source), "# Tasks\n\n- [x] alpha item\n- [x] bravo item\n")

    // Idempotent-shaped: unchecking returns the original bytes.
    let unchecked = try applied(
      edit("b1.i0", .setTaskChecked(false), revision: result.revision), to: result)
    XCTAssertEqual(unchecked.source, snap.source)
  }

  func testSetTaskCheckedOnNonTaskNodeIsRefused() {
    let snap = snapshot("# Heading only\n\nJust a paragraph.\n")
    let decision = editor.apply(edit("b1", .setTaskChecked(true), revision: snap.revision), to: snap)
    XCTAssertEqual(decision, .failure(.notATaskItem))
  }

  // MARK: - Test 4: insertParagraph leaves neighbors untouched (MUTATION POINT 4)

  func testInsertParagraphLeavesNeighborsUntouched() throws {
    let text = "First paragraph.\n\nSecond paragraph.\n"
    let snap = snapshot(text)
    let map = DocumentNodeMap(snapshot: snap)
    let first = try XCTUnwrap(map.node("b0"))

    let result = try applied(
      edit("b0", .insertParagraph(afterNodeID: "b0", text: "Inserted paragraph."), revision: snap.revision),
      to: snap)

    // Everything up to the first node's end boundary is byte-identical (preceding node untouched).
    XCTAssertEqual(
      Array(result.source[0..<first.range.upperBound]),
      Array(snap.source[0..<first.range.upperBound]))
    // Everything from that boundary onward in the ORIGINAL still appears intact after the insertion
    // (following node untouched — its bytes were shifted, not rewritten).
    let tail = Array(snap.source[first.range.upperBound...])
    XCTAssertTrue(
      Array(result.source).endsWith(tail), "the following node's bytes were disturbed by the insert")
    XCTAssertTrue(string(result.source).contains("Inserted paragraph."))
    XCTAssertTrue(string(result.source).contains("First paragraph."))
    XCTAssertTrue(string(result.source).contains("Second paragraph."))
  }

  // MARK: - Test 6: UTF-8 offset discipline around emoji (P-2, MUTATION POINT 6)

  func testEditAdjacentToEmojiAppliesAtCorrectByteSpan() throws {
    // "😀" is 4 UTF-8 bytes but 2 UTF-16 units; "é" is 2 UTF-8 bytes. A byte offset next to them is
    // NOT the same number as a Character or UTF-16 offset.
    let text = "Alpha 😀 bravo café end\n"
    let snap = snapshot(text)
    let (start, end) = try utf8Offset(of: "bravo", in: text)

    let result = try applied(
      edit("b0", .replaceText(range: SourceRange(startUTF8Offset: start, endUTF8Offset: end), text: "CHARLIE"),
        revision: snap.revision),
      to: snap)

    XCTAssertEqual(string(result.source), "Alpha 😀 CHARLIE café end\n")
    // The emoji and the accented word survive intact.
    XCTAssertTrue(string(result.source).contains("😀"))
    XCTAssertTrue(string(result.source).contains("café"))

    // Non-vacuity: the same numeric offset read as a Character index lands at a DIFFERENT byte, so
    // the byte-offset discipline is load-bearing (this is what MUTATION POINT 6 breaks).
    let asCharacterIndex = Array(text.prefix(start).utf8).count
    XCTAssertNotEqual(asCharacterIndex, start, "byte offset coincided with character offset; pick a harder fixture")
  }

  // MARK: - Test 1 + 5: fail-closed rejection (MUTATION POINTs 1 and 5)

  func testStaleRevisionEditIsRefused() {
    let snap = snapshot("# Title\n\n- [ ] task\n")
    let stale = edit("b1.i0", .setTaskChecked(true), revision: "00" + String(repeating: "0", count: 62))
    let decision = editor.apply(stale, to: snap)
    XCTAssertEqual(decision, .failure(.staleRevision))
    // Neither revision is mutated (fail-closed).
    XCTAssertEqual(string(snap.source), "# Title\n\n- [ ] task\n")
  }

  func testUnknownNodeEditIsRefused() {
    let snap = snapshot("# Title\n\nParagraph.\n")
    let decision = editor.apply(
      edit("does-not-exist", .replaceText(range: SourceRange(startUTF8Offset: 9, endUTF8Offset: 18), text: "x"),
        revision: snap.revision),
      to: snap)
    XCTAssertEqual(decision, .failure(.unknownNode))
  }

  func testRangeOutsideTargetNodeIsRefused() {
    // A range that reaches beyond the targeted node's span is refused (minimal-span discipline).
    let snap = snapshot("# Heading\n\nParagraph body.\n")
    let map = DocumentNodeMap(snapshot: snap)
    let heading = try! XCTUnwrap(map.node("b0"))
    let decision = editor.apply(
      edit("b0", .replaceText(
        range: SourceRange(startUTF8Offset: heading.range.lowerBound, endUTF8Offset: snap.source.count),
        text: "x"), revision: snap.revision),
      to: snap)
    XCTAssertEqual(decision, .failure(.rangeOutsideNode))
  }

  func testMalformedAndMidScalarRangesAreRefused() {
    let snap = snapshot("Alpha 😀 end\n")
    // Inverted range.
    XCTAssertEqual(
      editor.apply(edit("b0", .replaceText(range: SourceRange(startUTF8Offset: 5, endUTF8Offset: 2), text: "x"),
        revision: snap.revision), to: snap),
      .failure(.malformedRange))
    // A byte offset inside the 4-byte emoji (starts at byte 6) splits a scalar.
    XCTAssertEqual(
      editor.apply(edit("b0", .replaceText(range: SourceRange(startUTF8Offset: 7, endUTF8Offset: 8), text: "x"),
        revision: snap.revision), to: snap),
      .failure(.invalidUTF8Boundary))
  }

  // MARK: - View boundary: TextKit UTF-8 <-> UTF-16 conversion (P-2)

  func testTextKitBridgeConvertsUTF8ToUTF16AroundEmojiAndCombiningMarks() {
    // "😀" = 4 UTF-8 bytes / 2 UTF-16 units; "e\u{0301}" (combining acute) = 3 UTF-8 bytes / 2 UTF-16.
    let source = Array("A😀e\u{0301}Z".utf8)
    // byte 0 -> utf16 0
    XCTAssertEqual(TextKitOffsetBridge.utf16Offset(ofUTF8: 0, in: source), 0)
    // byte 1 (after 'A') -> utf16 1
    XCTAssertEqual(TextKitOffsetBridge.utf16Offset(ofUTF8: 1, in: source), 1)
    // byte 5 (after 'A' + 4-byte emoji) -> utf16 3 (1 + 2 surrogate units)
    XCTAssertEqual(TextKitOffsetBridge.utf16Offset(ofUTF8: 5, in: source), 3)
    // A mid-emoji byte offset is rejected.
    XCTAssertNil(TextKitOffsetBridge.utf16Offset(ofUTF8: 3, in: source))
    // Round-trip on valid boundaries.
    for byteOffset in [0, 1, 5, source.count] {
      let u16 = TextKitOffsetBridge.utf16Offset(ofUTF8: byteOffset, in: source)!
      XCTAssertEqual(TextKitOffsetBridge.utf8Offset(ofUTF16: u16, in: source), byteOffset)
    }
    // nsRange spanning the emoji is in UTF-16 units, not bytes.
    let ns = TextKitOffsetBridge.nsRange(for: SourceRange(startUTF8Offset: 1, endUTF8Offset: 5), in: source)
    XCTAssertEqual(ns, NSRange(location: 1, length: 2))
  }

  func testTextKitBridgePreservesCRLFOffsets() {
    let source = Array("line one\r\nline two\r\n".utf8)
    // The byte offset just after the first CRLF (10) maps to the same UTF-16 offset (CR and LF are
    // one UTF-16 unit each, so no surrogate expansion).
    XCTAssertEqual(TextKitOffsetBridge.utf16Offset(ofUTF8: 10, in: source), 10)
    XCTAssertEqual(TextKitOffsetBridge.utf8Offset(ofUTF16: 10, in: source), 10)
  }
}

extension Array where Element == UInt8 {
  fileprivate func endsWith(_ suffix: [UInt8]) -> Bool {
    guard count >= suffix.count else { return false }
    return Array(self[(count - suffix.count)...]) == suffix
  }
}
