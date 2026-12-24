import Foundation

/// Task 7b — the semantic-edit apply engine.
///
/// Applying an edit produces a NEW immutable `DocumentSnapshot`; the input is never mutated. A
/// supported edit touches the SMALLEST source span it needs, so a full byte-diff proves every
/// unrelated byte — whitespace, protected spans, neighbouring nodes — is identical (spec line 476,
/// P-1). Offsets are UTF-8 byte offsets into the exact source revision (P-2). An edit whose
/// `expectedRevision` or `nodeID` no longer matches the document is refused, fail-closed (this feeds
/// the 7c reconciliation core).
///
/// Behavioral guards carry `// MUTATION POINT n:` labels, each proven by one named test in
/// `EditingTests`.
public enum EditRejection: String, Error, Sendable, Equatable {
  case staleRevision
  case unknownNode
  case rangeOutsideNode
  case malformedRange
  case invalidUTF8Boundary
  case notATaskItem
}

public struct DocumentEditor: Sendable {
  public init() {}

  public func apply(_ edit: SemanticEdit, to snapshot: DocumentSnapshot)
    -> Result<DocumentSnapshot, EditRejection>
  {
    // MUTATION POINT 1 (stale-revision guard): dropping this check applies an edit authored against a
    // different revision — testStaleRevisionEditIsRefused goes RED.
    guard edit.expectedRevision == snapshot.revision else {
      return .failure(.staleRevision)
    }
    let map = DocumentNodeMap(snapshot: snapshot)
    switch edit.operation {
    case .replaceText(let range, let text):
      return applyReplace(range: range, text: text, nodeID: edit.nodeID, snapshot: snapshot, map: map)
    case .setTaskChecked(let checked):
      return applyTaskChecked(checked, nodeID: edit.nodeID, snapshot: snapshot, map: map)
    case .insertParagraph(let afterNodeID, let text):
      return applyInsertParagraph(afterNodeID: afterNodeID, text: text, snapshot: snapshot, map: map)
    }
  }

  // MARK: replaceText

  private func applyReplace(
    range: SourceRange, text: String, nodeID: String, snapshot: DocumentSnapshot,
    map: DocumentNodeMap
  ) -> Result<DocumentSnapshot, EditRejection> {
    let source = snapshot.source
    guard range.startUTF8Offset >= 0, range.endUTF8Offset <= source.count,
      range.startUTF8Offset <= range.endUTF8Offset
    else {
      return .failure(.malformedRange)
    }
    // P-2: both endpoints must fall on UTF-8 scalar boundaries.
    guard TextKitOffsetBridge.utf16Offset(ofUTF8: range.startUTF8Offset, in: source) != nil,
      TextKitOffsetBridge.utf16Offset(ofUTF8: range.endUTF8Offset, in: source) != nil
    else {
      return .failure(.invalidUTF8Boundary)
    }
    // MUTATION POINT 5 (unknown-node guard): dropping this applies an edit against a node that no
    // longer exists — testUnknownNodeEditIsRefused goes RED.
    guard let node = map.node(nodeID) else {
      return .failure(.unknownNode)
    }
    // Minimal-span discipline: the edit must lie within the targeted node's byte span.
    guard range.startUTF8Offset >= node.range.lowerBound,
      range.endUTF8Offset <= node.range.upperBound
    else {
      return .failure(.rangeOutsideNode)
    }
    let effective = effectiveReplacementRange(range: range, node: node)
    var newBytes = prefixBytes(of: source, utf8Offset: effective.lowerBound)
    newBytes.append(contentsOf: Array(text.utf8))
    newBytes.append(contentsOf: suffixBytes(of: source, fromUTF8Offset: effective.upperBound))
    return .success(DocumentSnapshot(source: newBytes, flavor: snapshot.flavor))
  }

  /// MUTATION POINT 2 (minimal span): the correct effective range is exactly the requested span.
  /// Returning `node.range` widens the edit to the whole node and disturbs unrelated bytes —
  /// testReplaceTextChangesOnlyItsSpan goes RED.
  func effectiveReplacementRange(range: SourceRange, node: DocumentNode) -> Range<Int> {
    return range.startUTF8Offset..<range.endUTF8Offset
  }

  /// MUTATION POINT 6 (UTF-8 offset discipline): the prefix is a UTF-8 BYTE slice. Reinterpreting the
  /// offset as a Character count —
  /// `Array(String(decoding: source, as: UTF8.self).prefix(utf8Offset).utf8)` — corrupts edits
  /// adjacent to emoji / combining marks; testEditAdjacentToEmojiAppliesAtCorrectByteSpan goes RED.
  func prefixBytes(of source: [UInt8], utf8Offset: Int) -> [UInt8] {
    return Array(source[0..<utf8Offset])
  }

  func suffixBytes(of source: [UInt8], fromUTF8Offset offset: Int) -> [UInt8] {
    return Array(source[offset...])
  }

  // MARK: setTaskChecked

  private func applyTaskChecked(
    _ checked: Bool, nodeID: String, snapshot: DocumentSnapshot, map: DocumentNodeMap
  ) -> Result<DocumentSnapshot, EditRejection> {
    guard let node = map.node(nodeID) else {
      return .failure(.unknownNode)
    }
    guard let checkbox = node.checkboxRange, node.isChecked != nil else {
      return .failure(.notATaskItem)
    }
    let marker = checked ? "[x]" : "[ ]"
    let replaceRange = checkboxReplacementRange(node: node, checkbox: checkbox)
    var newBytes = Array(snapshot.source[0..<replaceRange.lowerBound])
    newBytes.append(contentsOf: Array(marker.utf8))
    newBytes.append(contentsOf: Array(snapshot.source[replaceRange.upperBound...]))
    return .success(DocumentSnapshot(source: newBytes, flavor: snapshot.flavor))
  }

  /// MUTATION POINT 3 (task checkbox scope): the correct replacement span is exactly the `[ ]` / `[x]`
  /// marker. Returning `node.range` rewrites the entire task-item line —
  /// testSetTaskCheckedTogglesOnlyTheMarker goes RED.
  func checkboxReplacementRange(node: DocumentNode, checkbox: Range<Int>) -> Range<Int> {
    return checkbox
  }

  // MARK: insertParagraph

  private func applyInsertParagraph(
    afterNodeID: String, text: String, snapshot: DocumentSnapshot, map: DocumentNodeMap
  ) -> Result<DocumentSnapshot, EditRejection> {
    guard let node = map.node(afterNodeID) else {
      return .failure(.unknownNode)
    }
    let insertPos = insertionOffset(after: node, source: snapshot.source)
    let insertion = "\n\n" + text + "\n"
    var newBytes = Array(snapshot.source[0..<insertPos])
    newBytes.append(contentsOf: Array(insertion.utf8))
    newBytes.append(contentsOf: Array(snapshot.source[insertPos...]))
    return .success(DocumentSnapshot(source: newBytes, flavor: snapshot.flavor))
  }

  /// MUTATION POINT 4 (insert boundary): the correct insertion offset is the node's END boundary.
  /// Inserting one byte earlier splits the preceding node —
  /// testInsertParagraphLeavesNeighborsUntouched goes RED.
  func insertionOffset(after node: DocumentNode, source: [UInt8]) -> Int {
    return min(node.range.upperBound, source.count)
  }
}
