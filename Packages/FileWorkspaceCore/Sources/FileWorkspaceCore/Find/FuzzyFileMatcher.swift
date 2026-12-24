import Foundation

/// Fuzzy file matching for quick-open (⌘P). A file matches when the query is a case-insensitive
/// SUBSEQUENCE of its path relative to the workspace root (so "srcmodelstore" finds
/// `src/model/Store.swift`). Matches are ranked so contiguous runs and path-boundary starts come
/// first; non-matches are dropped. Pure — no filesystem access.
public enum FuzzyFileMatcher {
  /// Ranks `files` for `query`, best first. An empty query returns `files` unchanged (input order).
  public static func rank(_ query: String, in files: [FileNode], relativeTo root: URL) -> [FileNode] {
    guard !query.isEmpty else { return files }
    let needle = Array(query.lowercased())
    let scored = files.compactMap { node -> (node: FileNode, score: Int, order: Int)? in
      let path = relativePath(of: node.url, under: root)
      guard let score = subsequenceScore(needle, in: Array(path.lowercased())) else { return nil }
      return (node, score, files.firstIndex(of: node) ?? 0)
    }
    // Higher score first; stable on ties by original tree order.
    return scored
      .sorted { $0.score != $1.score ? $0.score > $1.score : $0.order < $1.order }
      .map(\.node)
  }

  /// The path of `url` relative to `root`, or the last component when `url` is not under `root`.
  private static func relativePath(of url: URL, under root: URL) -> String {
    let rootParts = root.standardizedFileURL.pathComponents
    let urlParts = url.standardizedFileURL.pathComponents
    guard urlParts.count > rootParts.count, Array(urlParts.prefix(rootParts.count)) == rootParts
    else {
      return url.lastPathComponent
    }
    return urlParts.dropFirst(rootParts.count).joined(separator: "/")
  }

  /// A greedy leftmost subsequence score of `needle` in `haystack` (both already lowercased), or nil
  /// when `needle` is not a subsequence. Higher is better: contiguous matches and matches right after
  /// a path boundary (start, `/`, `_`, `-`, `.`) score more; a later first match scores less.
  private static func subsequenceScore(_ needle: [Character], in haystack: [Character]) -> Int? {
    guard !needle.isEmpty else { return 0 }
    var score = 0
    var needleIndex = 0
    var previousMatch = -2
    var firstMatch = -1
    for (position, character) in haystack.enumerated() {
      guard needleIndex < needle.count, character == needle[needleIndex] else { continue }
      if firstMatch < 0 { firstMatch = position }
      if position == previousMatch + 1 {
        score += 10  // contiguous with the previous matched character
      } else {
        score += 1
      }
      if position == 0 || isBoundary(haystack[position - 1]) {
        score += 5  // match sits at a path/word boundary
      }
      previousMatch = position
      needleIndex += 1
    }
    guard needleIndex == needle.count else { return nil }
    return score - firstMatch
  }

  private static func isBoundary(_ character: Character) -> Bool {
    character == "/" || character == "_" || character == "-" || character == "."
  }
}
