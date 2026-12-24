import Foundation

/// One match of a find-in-project search: which file, which line, and where in that line.
public struct ProjectSearchMatch: Sendable, Equatable, Identifiable {
  public let fileURL: URL
  /// 1-based line number within the file.
  public let lineNumber: Int
  public let lineText: String
  /// UTF-16 offset range of the match WITHIN `lineText`.
  public let matchRange: Range<Int>
  /// UTF-16 offset range of the match within the file's full text, as read at search time — the same
  /// unit `CodeEditorView`'s `selection` input uses, so a result can jump the editor directly without
  /// re-deriving an offset from `lineNumber`. (If the file changes between search and open, this can go
  /// stale — callers should treat it as best-effort, matching how the find-in-file selection already
  /// tolerates a stale range by ignoring it when it's out of bounds.)
  public let documentRange: Range<Int>

  public init(
    fileURL: URL, lineNumber: Int, lineText: String, matchRange: Range<Int>,
    documentRange: Range<Int>
  ) {
    self.fileURL = fileURL
    self.lineNumber = lineNumber
    self.lineText = lineText
    self.matchRange = matchRange
    self.documentRange = documentRange
  }

  public var id: String {
    "\(fileURL.path)#\(lineNumber):\(matchRange.lowerBound)-\(matchRange.upperBound)"
  }
}

/// Searches a project's text files for a query, returning every match with its file, line, and range.
/// Pure and synchronous — callers that don't want this blocking the main thread (e.g. on every
/// keystroke) should run it off `@MainActor`; see `ProjectSearchScheduler`.
public enum ProjectSearchEngine {
  /// Files larger than this are skipped rather than read whole into memory — a sensible cap for
  /// source-sized text files without hand-tuning per project.
  private static let maxSearchableFileSizeBytes = 5 * 1024 * 1024

  /// Finds every occurrence of `query` across every non-ignored text file under `root`.
  ///
  /// Directory skipping reuses the SAME `IgnoreRules`/`FileTreeBuilder` the file tree is built with —
  /// not a second, possibly-drifting notion of what's ignored — so a match can never leak from `.git`,
  /// `node_modules`, or any other ignored directory. An unreadable root, an unreadable individual file,
  /// or a file that isn't valid UTF-8 is skipped rather than failing the whole search.
  public static func search(
    _ query: String, in root: URL, ignoreRules: IgnoreRules = .default, caseSensitive: Bool = false
  ) -> [ProjectSearchMatch] {
    guard !query.isEmpty else { return [] }
    guard let tree = try? FileTreeBuilder(ignoreRules: ignoreRules).build(root: root) else { return [] }
    return tree.flattenedSearchableFiles.flatMap {
      matches(for: query, in: $0.url, caseSensitive: caseSensitive)
    }
  }

  private static func matches(for query: String, in url: URL, caseSensitive: Bool) -> [ProjectSearchMatch]
  {
    guard let data = try? Data(contentsOf: url), data.count <= maxSearchableFileSizeBytes else {
      return []
    }
    // A non-UTF-8 file's text projection would be lossy (invalid bytes -> U+FFFD) — the same reason
    // EditorBuffer.isEditableAsUTF8 refuses to treat such a file as plain text. Skip it rather than
    // search (and possibly report) a corrupted reading of its bytes.
    guard String(data: data, encoding: .utf8) != nil else { return [] }
    // Decoded as the editor decodes it (`EditorDisplay`), keeping a UTF-8 BOM as U+FEFF: decoded the
    // other way the BOM was dropped, and every result in such a file selected one character early
    // (review N2).
    let text = String(decoding: data, as: UTF8.self)

    let nsText = text as NSString
    var results: [ProjectSearchMatch] = []
    var lineNumber = 0
    nsText.enumerateSubstrings(
      in: NSRange(location: 0, length: nsText.length), options: [.byLines]
    ) { substring, substringRange, _, _ in
      lineNumber += 1
      guard let substring else { return }
      for range in FindState.matchRanges(of: query, in: substring, caseSensitive: caseSensitive) {
        let documentStart = substringRange.location + range.lowerBound
        let documentEnd = substringRange.location + range.upperBound
        results.append(
          ProjectSearchMatch(
            fileURL: url, lineNumber: lineNumber, lineText: substring, matchRange: range,
            documentRange: documentStart..<documentEnd))
      }
    }
    return results
  }
}
