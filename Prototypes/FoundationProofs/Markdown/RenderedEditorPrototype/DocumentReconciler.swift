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
  public let localLines: [String]
  public let externalLines: [String]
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

/// A line-based three-way merge (diff3). Lines common to all three revisions are synchronization
/// points; between them, a segment changed by only ONE side is taken from that side, a segment changed
/// identically by both is taken once, and a segment changed differently by both is a CONFLICT that
/// retains both sides.
enum ThreeWayMerge {
  struct Outcome {
    let mergedBytes: [UInt8]
    let report: MergeReport
  }

  /// One side's change: replace `base[baseStart..<baseEnd]` with `lines`.
  private struct Hunk {
    let baseStart: Int
    let baseEnd: Int
    let lines: [String]
  }

  static func merge(base: RevisionedBytes, local: RevisionedBytes, external: RevisionedBytes)
    -> Outcome
  {
    let o = lines(base.bytes)
    let hunksA = hunks(o, lines(local.bytes))
    let hunksB = hunks(o, lines(external.bytes))

    var merged: [String] = []
    var conflicts: [ConflictRegion] = []
    var cursor = 0
    var ia = 0
    var ib = 0

    func emitBase(upTo end: Int) {
      if cursor < end { merged.append(contentsOf: o[cursor..<end]) }
      cursor = max(cursor, end)
    }

    while ia < hunksA.count || ib < hunksB.count {
      let aH = ia < hunksA.count ? hunksA[ia] : nil
      let bH = ib < hunksB.count ? hunksB[ib] : nil

      if let aH, let bH, overlap(aH, bH) {
        // Both sides changed the same base region -> conflict; retain BOTH sides.
        // MUTATION POINT 4 (conflict retains both sides): the conflict region and the merged output
        // carry BOTH the local and external lines. Recording `externalLines: []` (or dropping the
        // `bH.lines` emission) discards the external side —
        // testMergeSurfacesConflictRegionRetainingBothSides goes RED.
        emitBase(upTo: min(aH.baseStart, bH.baseStart))
        conflicts.append(ConflictRegion(localLines: aH.lines, externalLines: bH.lines))
        merged.append("<<<<<<< local")
        merged.append(contentsOf: aH.lines)
        merged.append("=======")
        merged.append(contentsOf: bH.lines)
        merged.append(">>>>>>> external")
        cursor = max(aH.baseEnd, bH.baseEnd)
        ia += 1
        ib += 1
      } else {
        // Apply the earlier-starting hunk; disjoint hunks from both sides both land.
        let takeA = bH == nil || (aH != nil && aH!.baseStart <= bH!.baseStart)
        let h = takeA ? aH! : bH!
        emitBase(upTo: h.baseStart)
        merged.append(contentsOf: h.lines)
        cursor = max(cursor, h.baseEnd)
        if takeA { ia += 1 } else { ib += 1 }
      }
    }
    emitBase(upTo: o.count)

    let mergedText = merged.joined(separator: "\n")
    let report = MergeReport(hasConflicts: !conflicts.isEmpty, conflictRegions: conflicts)
    return Outcome(mergedBytes: Array(mergedText.utf8), report: report)
  }

  /// Two hunks conflict when their base line ranges intersect.
  private static func overlap(_ a: Hunk, _ b: Hunk) -> Bool {
    a.baseStart < b.baseEnd && b.baseStart < a.baseEnd
  }

  /// Derive the change hunks that turn `o` (base) into `s` (one side), from their LCS.
  private static func hunks(_ o: [String], _ s: [String]) -> [Hunk] {
    var result: [Hunk] = []
    var prevO = -1
    var prevS = -1
    for (mo, ms) in lcsMatches(o, s) + [(o.count, s.count)] {
      if mo > prevO + 1 || ms > prevS + 1 {
        result.append(Hunk(baseStart: prevO + 1, baseEnd: mo, lines: Array(s[(prevS + 1)..<ms])))
      }
      prevO = mo
      prevS = ms
    }
    return result
  }

  private static func lines(_ bytes: [UInt8]) -> [String] {
    String(decoding: bytes, as: UTF8.self).components(separatedBy: "\n")
  }

  /// Longest common subsequence match pairs (base index, side index), increasing in both.
  private static func lcsMatches(_ x: [String], _ y: [String]) -> [(Int, Int)] {
    let n = x.count
    let m = y.count
    if n == 0 || m == 0 { return [] }
    var table = [[Int]](repeating: [Int](repeating: 0, count: m + 1), count: n + 1)
    for i in stride(from: n - 1, through: 0, by: -1) {
      for j in stride(from: m - 1, through: 0, by: -1) {
        table[i][j] =
          x[i].utf8.elementsEqual(y[j].utf8) ? table[i + 1][j + 1] + 1 : max(table[i + 1][j], table[i][j + 1])
      }
    }
    var matches: [(Int, Int)] = []
    var i = 0
    var j = 0
    while i < n && j < m {
      if x[i].utf8.elementsEqual(y[j].utf8) {
        matches.append((i, j))
        i += 1
        j += 1
      } else if table[i + 1][j] >= table[i][j + 1] {
        i += 1
      } else {
        j += 1
      }
    }
    return matches
  }
}
