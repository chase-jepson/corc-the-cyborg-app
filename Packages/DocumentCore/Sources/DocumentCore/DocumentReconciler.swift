import Foundation

/// Task 7c — workspace reconciliation (OD-3, the ruled fuller path).
///
/// When a save is attempted, the reconciler compares the revision the edit was authored against
/// (the OPEN revision) with the file's CURRENT on-disk revision. If they match, the save is clean.
/// If they differ, an external writer changed the file since it was opened: the save is REFUSED
/// fail-closed and NEITHER revision is discarded (P-4, UX-5). The owner then reconciles by reload,
/// keep-local, or a three-way merge (base = open revision, local edit, external edit); non-overlapping
/// spans combine, overlapping spans surface a conflict region with BOTH sides retained.
///
/// Behavioral guards carry `// MUTATION POINT n:` labels, each proven by one named test in
/// `ConflictTests`.

public struct RevisionedBytes: Sendable, Equatable {
  public let bytes: [UInt8]
  public let revision: String

  public init(_ bytes: [UInt8]) {
    self.bytes = bytes
    self.revision = DocumentSnapshot.contentRevision(of: bytes)
  }
}

public struct Conflict: Sendable, Equatable {
  public let base: RevisionedBytes
  public let local: RevisionedBytes
  public let external: RevisionedBytes
}

public enum SaveDecision: Sendable, Equatable {
  /// No external change since open — safe to write the local bytes.
  case cleanSave(RevisionedBytes)
  /// The file changed externally since open — refused fail-closed, both revisions retained.
  case staleRefused(Conflict)
}

public enum ReconciliationChoice: Sendable, Equatable {
  case reload
  case keepLocal
  case merge
}

public struct ConflictRegion: Sendable, Equatable {
  /// The exact alternatives, including original line endings and the absence of a final newline.
  public let localBytes: [UInt8]
  public let externalBytes: [UInt8]

  public var localLines: [String] { MergeLine.split(localBytes[...]).map(\.text) }
  public var externalLines: [String] { MergeLine.split(externalBytes[...]).map(\.text) }
}

public struct MergeReport: Sendable, Equatable {
  public let hasConflicts: Bool
  public let conflictRegions: [ConflictRegion]
  /// PR-5: a conflicting / material change pauses affected work and re-enters the adversarial gate.
  public var materialChange: Bool { hasConflicts }
}

public enum ReconciliationResult: Sendable, Equatable {
  /// reload: the external revision is adopted; the local revision is RETAINED, never discarded.
  case adoptedExternal(RevisionedBytes, retainedLocal: RevisionedBytes)
  /// keep-local: the local revision is kept, but the re-detected external change means a silent
  /// overwrite is refused — the caller must confirm before the local bytes replace the external file.
  case keptLocalPendingConfirmation(RevisionedBytes, external: RevisionedBytes)
  /// merge: a three-way merge; on conflict, both sides are retained in the report.
  case merged(RevisionedBytes, MergeReport)
  /// A line merge would replace invalid source bytes while decoding. All three revisions remain
  /// available to the caller for another choice.
  case mergeRefusedInvalidUTF8
}

public struct DocumentReconciler: Sendable {
  public init() {}

  /// Step 1 — the save guard. `base` is the OPEN revision the edit was authored against; `onDisk` is
  /// the file's current revision (read AFTER a real external writer may have changed it).
  public func evaluateSave(base: RevisionedBytes, local: RevisionedBytes, onDisk: RevisionedBytes)
    -> SaveDecision
  {
    // MUTATION POINT 1 (stale-save guard): comparing the open revision to the on-disk revision is
    // what refuses a save over an external change. Always returning `.cleanSave(local)` overwrites the
    // external edit — testStaleSaveIsRefusedAgainstARealExternalWriter goes RED.
    if base.revision == onDisk.revision {
      return .cleanSave(local)
    }
    return .staleRefused(Conflict(base: base, local: local, external: onDisk))
  }

  /// Step 2 — reconcile a refused save by the owner's choice. No branch discards a side silently.
  public func resolve(_ conflict: Conflict, choosing choice: ReconciliationChoice)
    -> ReconciliationResult
  {
    switch choice {
    case .reload:
      // MUTATION POINT 2 (no-discard on reload): the local revision is carried alongside the adopted
      // external one. Dropping `retainedLocal` discards the local edit —
      // testReloadAdoptsExternalWithoutDiscardingLocal goes RED.
      return .adoptedExternal(conflict.external, retainedLocal: conflict.local)
    case .keepLocal:
      // MUTATION POINT 3 (no silent overwrite): keep-local still surfaces the external revision so the
      // overwrite must be confirmed. Returning a clean save here overwrites the external change
      // silently — testKeepLocalRefusesSilentOverwrite goes RED.
      return .keptLocalPendingConfirmation(conflict.local, external: conflict.external)
    case .merge:
      guard String(bytes: conflict.base.bytes, encoding: .utf8) != nil,
        String(bytes: conflict.local.bytes, encoding: .utf8) != nil,
        String(bytes: conflict.external.bytes, encoding: .utf8) != nil
      else { return .mergeRefusedInvalidUTF8 }
      let merge = ThreeWayMerge.merge(
        base: conflict.base, local: conflict.local, external: conflict.external)
      return .merged(RevisionedBytes(merge.mergedBytes), merge.report)
    }
  }
}

/// Byte identity is significant even for canonically equivalent Unicode. A line owns its terminator.
private struct MergeLine: Hashable {
  let bytes: ArraySlice<UInt8>
  let endingLength: Int

  var text: String { String(decoding: bytes.dropLast(endingLength), as: UTF8.self) }
  var ending: ArraySlice<UInt8> { bytes.suffix(endingLength) }

  static func split(_ source: ArraySlice<UInt8>) -> [Self] {
    var result: [Self] = []
    var start = source.startIndex
    var index = start
    while index < source.endIndex {
      let byte = source[index]
      index += 1
      guard byte == 10 || byte == 13 else { continue }
      let isCRLF = byte == 13 && index < source.endIndex && source[index] == 10
      if isCRLF { index += 1 }
      result.append(Self(bytes: source[start..<index], endingLength: isCRLF ? 2 : 1))
      start = index
    }
    if start < index { result.append(Self(bytes: source[start..<index], endingLength: 0)) }
    return result
  }
}

/// Line-based three-way merge. Each side of a conflict includes the unchanged lines inside its base range.
enum ThreeWayMerge {
  struct Outcome {
    let mergedBytes: [UInt8]
    let report: MergeReport
  }

  private enum Side { case local, external }

  private struct Hunk {
    let range: Range<Int>
    let lines: ArraySlice<MergeLine>
    let side: Side
  }

  static func merge(base: RevisionedBytes, local: RevisionedBytes, external: RevisionedBytes) -> Outcome {
    let clean = MergeReport(hasConflicts: false, conflictRegions: [])
    if local.bytes == external.bytes || external.bytes == base.bytes { return Outcome(mergedBytes: local.bytes, report: clean) }
    if local.bytes == base.bytes { return Outcome(mergedBytes: external.bytes, report: clean) }

    let bom: [UInt8] = [0xEF, 0xBB, 0xBF]
    let prefix = [base, local, external].allSatisfy { $0.bytes.starts(with: bom) } ? bom : []
    let original = MergeLine.split(base.bytes.dropFirst(prefix.count))
    let localLines = MergeLine.split(local.bytes.dropFirst(prefix.count))
    let externalLines = MergeLine.split(external.bytes.dropFirst(prefix.count))
    let localEdits = hunks(original, localLines, side: .local)
    let externalEdits = hunks(original, externalLines, side: .external)
    let edits = separatingSharedReplacements(
      separatingBoundaryInsertions(localEdits, matching: externalEdits),
      separatingBoundaryInsertions(externalEdits, matching: localEdits))
      .sorted { ($0.range.lowerBound, $0.range.upperBound) < ($1.range.lowerBound, $1.range.upperBound) }

    var merged = prefix
    var conflicts: [ConflictRegion] = []
    var markerWidth: Int?
    var cursor = 0
    var index = 0
    while index < edits.count {
      let first = index
      let start = edits[index].range.lowerBound
      var end = edits[index].range.upperBound
      index += 1
      // A boundary insertion belongs before the line starting there. Two distinct insertions
      // at that same point have no such ordering. Interior edits join the entire overlapping range.
      while index < edits.count {
        let next = edits[index]
        let sameInsertion = start == end && next.range.isEmpty && next.range.lowerBound == start
        // Removing the final line break competes with an append at that boundary: applying both
        // independently would concatenate the two authors' last and first words.
        let joinsWords = next.range.isEmpty && next.range.lowerBound == end && edits[first..<index].contains {
          $0.side != next.side && $0.range.upperBound == end && $0.lines.last?.endingLength == 0
        }
        guard next.range.lowerBound < end || sameInsertion || joinsWords else { break }
        end = max(end, next.range.upperBound)
        index += 1
      }
      merged.append(contentsOf: original[cursor..<start].flatMap(\.bytes))
      let cluster = edits[first..<index]
      let localEdits = cluster.filter { $0.side == .local }
      let externalEdits = cluster.filter { $0.side == .external }
      let localPart = replay(localEdits, on: original, in: start..<end)
      let externalPart = replay(externalEdits, on: original, in: start..<end)
      if localEdits.isEmpty || localPart == externalPart {
        merged.append(contentsOf: externalPart)
      } else if externalEdits.isEmpty {
        merged.append(contentsOf: localPart)
      } else if localEdits.count == 1, externalEdits.count == 1,
        let extended = extendedSharedReplacement(localEdits[0], externalEdits[0]) {
        merged.append(contentsOf: extended.flatMap(\.bytes))
      } else if !cluster.allSatisfy({ $0.lines.isEmpty }) {
        // Overlapping pure deletions remove their union. Other unequal alternatives are a conflict.
        let conflict = ConflictRegion(localBytes: localPart, externalBytes: externalPart)
        conflicts.append(conflict)
        let separator = original[start..<end].first(where: { $0.endingLength > 0 })?.ending
          ?? cluster.lazy.flatMap(\.lines).first(where: { $0.endingLength > 0 })?.ending ?? [10]
        let needsFinalBreak = index < edits.count || end < original.count
          || hasLineEnding(localPart) || hasLineEnding(externalPart)
        let width = markerWidth ?? unusedMarkerWidth(in: [original, localLines, externalLines])
        markerWidth = width
        append(conflict, to: &merged, width: width, separator: separator, finalBreak: needsFinalBreak)
      }
      cursor = end
    }
    merged.append(contentsOf: original[cursor...].flatMap(\.bytes))
    return Outcome(mergedBytes: merged, report: MergeReport(hasConflicts: !conflicts.isEmpty, conflictRegions: conflicts))
  }

  /// A line diff can fold an agreed insertion into the other writer's adjacent replacement. Expose
  /// matching boundary lines as insertions when enough lines remain to replace the source range.
  private static func separatingBoundaryInsertions(_ edits: [Hunk], matching other: [Hunk]) -> [Hunk] {
    let insertions = Dictionary(uniqueKeysWithValues: other.filter { $0.range.isEmpty }.map {
      ($0.range.lowerBound, $0.lines)
    })
    guard !insertions.isEmpty else { return edits }
    return edits.flatMap { edit -> [Hunk] in
      let growth = edit.lines.count - edit.range.count
      guard !edit.range.isEmpty, growth > 0 else { return [edit] }
      let from = edit.range.lowerBound
      let to = edit.range.upperBound
      let front = insertions[from].flatMap { edit.lines.starts(with: $0) ? $0.count : nil } ?? 0
      let back = insertions[to].flatMap { edit.lines.suffix($0.count).elementsEqual($0) ? $0.count : nil } ?? 0
      guard front + back > 0, front + back <= growth else { return [edit] }
      var pieces: [Hunk] = []
      if front > 0 { pieces.append(Hunk(range: from..<from, lines: edit.lines.prefix(front), side: edit.side)) }
      pieces.append(Hunk(range: edit.range, lines: edit.lines.dropFirst(front).dropLast(back), side: edit.side))
      if back > 0 { pieces.append(Hunk(range: to..<to, lines: edit.lines.suffix(back), side: edit.side)) }
      return pieces
    }
  }

  /// A diff can group adjacent replacements into one hunk. When both writers replaced the same
  /// source line with identical bytes at the same offset, separate it from the neighboring edits.
  /// Only one-for-one replacements have that correspondence. Insertions have no source line.
  private static func separatingSharedReplacements(_ local: [Hunk], _ external: [Hunk]) -> [Hunk] {
    var localByLine: [Int: MergeLine] = [:]
    for hunk in local where hunk.lines.count == hunk.range.count {
      for (offset, line) in zip(hunk.range, hunk.lines) { localByLine[offset] = line }
    }
    var agreed = IndexSet()
    for hunk in external where hunk.lines.count == hunk.range.count {
      for (offset, line) in zip(hunk.range, hunk.lines) where localByLine[offset] == line {
        agreed.insert(offset)
      }
    }
    let edits = local + external
    guard !agreed.isEmpty else { return edits }
    return edits.flatMap { hunk -> [Hunk] in
      guard hunk.range.count == hunk.lines.count, hunk.range.count > 1 else { return [hunk] }
      let shift = hunk.lines.startIndex - hunk.range.lowerBound
      var pieces: [Hunk] = []
      var start = hunk.range.lowerBound
      for i in hunk.range.dropFirst() where agreed.contains(i) != agreed.contains(i - 1) {
        pieces.append(Hunk(range: start..<i, lines: hunk.lines[(start + shift)..<(i + shift)], side: hunk.side))
        start = i
      }
      pieces.append(Hunk(range: start..<hunk.range.upperBound, lines: hunk.lines[(start + shift)...], side: hunk.side))
      return pieces
    }
  }

  /// One writer retained the other's entire replacement and added lines at an edge. An unrelated
  /// deletion or unequal insertions at the same point cannot establish a shared replacement.
  private static func extendedSharedReplacement(_ local: Hunk, _ external: Hunk) -> ArraySlice<MergeLine>? {
    guard local.range == external.range, !local.range.isEmpty else { return nil }
    let (short, long) = local.lines.count <= external.lines.count ? (local.lines, external.lines) : (external.lines, local.lines)
    guard short.count == local.range.count, long.count > short.count,
      long.starts(with: short) || long.suffix(short.count).elementsEqual(short) else { return nil }
    return long
  }

  private static func replay(_ edits: [Hunk], on base: [MergeLine], in range: Range<Int>) -> [UInt8] {
    var bytes: [UInt8] = []
    var cursor = range.lowerBound
    for edit in edits {
      bytes.append(contentsOf: base[cursor..<edit.range.lowerBound].flatMap(\.bytes))
      bytes.append(contentsOf: edit.lines.flatMap(\.bytes))
      cursor = edit.range.upperBound
    }
    bytes.append(contentsOf: base[cursor..<range.upperBound].flatMap(\.bytes))
    return bytes
  }

  private static func hasLineEnding(_ bytes: [UInt8]) -> Bool { bytes.last == 10 || bytes.last == 13 }

  /// A literal marker in the file must be distinguishable from the generated separator. Choosing
  /// the first unused width also keeps a very long source line from inflating every conflict.
  private static func unusedMarkerWidth(in versions: [[MergeLine]]) -> Int {
    var used = Set<Int>()
    for lines in versions {
      for line in lines {
        guard let first = line.bytes.first, first == 60 || first == 61 || first == 62 else { continue }
        let count = line.bytes.prefix(while: { $0 == first }).count
        if count >= 7 { used.insert(count) }
      }
    }
    var width = 7
    while used.contains(width) { width += 1 }
    return width
  }

  private static func append(_ conflict: ConflictRegion, to merged: inout [UInt8], width: Int, separator: ArraySlice<UInt8>, finalBreak: Bool) {
    func appendSide(_ marker: String, _ bytes: [UInt8]) {
      merged.append(contentsOf: marker.utf8)
      merged.append(contentsOf: separator)
      merged.append(contentsOf: bytes)
      if !bytes.isEmpty && !hasLineEnding(bytes) { merged.append(contentsOf: separator) }
    }
    appendSide(String(repeating: "<", count: width) + " local", conflict.localBytes)
    appendSide(String(repeating: "=", count: width), conflict.externalBytes)
    merged.append(contentsOf: String(repeating: ">", count: width).utf8)
    merged.append(contentsOf: " external".utf8)
    if finalBreak { merged.append(contentsOf: separator) }
  }

  private static func hunks(_ base: [MergeLine], _ changed: [MergeLine], side: Side) -> [Hunk] {
    // Offsets in a CollectionDifference refer to the original and changed arrays respectively.
    // All unmarked lines align in order. Consecutive edits between two such matches form one hunk.
    var removed = IndexSet()
    var inserted = IndexSet()
    for change in changed.difference(from: base) {
      switch change {
      case .remove(let offset, _, _): removed.insert(offset)
      case .insert(let offset, _, _): inserted.insert(offset)
      }
    }
    var result: [Hunk] = []
    var i = 0
    var j = 0
    while i < base.count || j < changed.count {
      let baseStart = i
      let changedStart = j
      while removed.contains(i) { i += 1 }
      while inserted.contains(j) { j += 1 }
      if baseStart != i || changedStart != j {
        result.append(Hunk(range: baseStart..<i, lines: changed[changedStart..<j], side: side))
      }
      // The remaining unmarked line is the same on both sides.
      guard i < base.count else { break }
      i += 1
      j += 1
    }
    return result
  }
}
