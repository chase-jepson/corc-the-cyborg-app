import Foundation

/// The result of a find-in-file search over one buffer's text: the query, the ordered match ranges,
/// and which match is current. Immutable — `movingToNext`/`movingToPrevious` return a new value.
///
/// Match ranges are UTF-16 code-unit offsets (the unit `NSRange`/`NSTextView` selection uses), so the
/// editor view can select `currentRange` directly. They are NOT Character or Unicode-scalar offsets —
/// a surrogate pair (e.g. an emoji) advances the offset by two, matching how `NSTextView` counts.
public struct FindState: Sendable, Equatable {
  public let query: String
  public let caseSensitive: Bool
  /// Non-overlapping match ranges in UTF-16 offsets, in document order.
  public let matches: [Range<Int>]
  /// Index into `matches` of the current match, or nil when there are none — or when the search kept
  /// the caret off every match (`find(_:in:caseSensitive:keepingCaret:)`).
  public let current: Int?
  /// The caret the search kept, while no match is current: Next and Previous go on from it.
  private let caret: Range<Int>?

  private init(query: String, caseSensitive: Bool, matches: [Range<Int>], current: Int?, caret: Range<Int>? = nil) {
    self.query = query
    self.caseSensitive = caseSensitive
    self.matches = matches
    self.current = current
    self.caret = caret
  }

  /// The current match's UTF-16 range, or nil when there are no matches.
  public var currentRange: Range<Int>? {
    guard let current, matches.indices.contains(current) else { return nil }
    return matches[current]
  }

  /// Searches `text` for `query` and starts on the first match. An empty query matches nothing.
  public static func find(_ query: String, in text: String, caseSensitive: Bool = false) -> FindState
  {
    let matches = matchRanges(of: query, in: text, caseSensitive: caseSensitive)
    return FindState(
      query: query, caseSensitive: caseSensitive, matches: matches,
      current: matches.isEmpty ? nil : 0)
  }

  /// Searches `text` without moving the caret, which is at `caret` (UTF-16 offsets): a match the caret
  /// selects exactly is current; otherwise none is, and Next and Previous go on from the caret. For a
  /// search the user did not start — the text changed, or a tab was shown again with the Find bar open
  /// (review L4).
  public static func find(
    _ query: String, in text: String, caseSensitive: Bool = false, keepingCaret caret: Range<Int>
  ) -> FindState {
    let matches = matchRanges(of: query, in: text, caseSensitive: caseSensitive)
    return FindState(query: query, caseSensitive: caseSensitive, matches: matches, current: nil).anchored(at: caret)
  }

  /// The same matches with the caret at `caret`: the user clicked or typed away from the current match.
  /// A match the caret selects exactly is current; otherwise Next and Previous go on from the caret.
  public func anchored(at caret: Range<Int>) -> FindState {
    let selected = matches.firstIndex(of: caret)
    return FindState(
      query: query, caseSensitive: caseSensitive, matches: matches, current: selected,
      caret: selected == nil ? caret : nil)
  }

  /// Advances to the next match, wrapping past the last to the first; with no current match, the first
  /// one at or after the caret. A no-op with no matches.
  public func movingToNext() -> FindState {
    guard !matches.isEmpty else { return self }
    guard let current else {
      let after = caret?.upperBound ?? 0
      return moved(to: matches.firstIndex { $0.lowerBound >= after } ?? 0)
    }
    return moved(to: (current + 1) % matches.count)
  }

  /// Steps to the previous match, wrapping past the first to the last; with no current match, the last
  /// one before the caret. A no-op with no matches.
  public func movingToPrevious() -> FindState {
    guard !matches.isEmpty else { return self }
    guard let current else {
      let before = caret?.lowerBound ?? 0
      return moved(to: matches.lastIndex { $0.upperBound <= before } ?? matches.count - 1)
    }
    return moved(to: (current - 1 + matches.count) % matches.count)
  }

  private func moved(to index: Int) -> FindState {
    FindState(query: query, caseSensitive: caseSensitive, matches: matches, current: index)
  }

  /// All non-overlapping occurrences of `query` in `text`, as UTF-16 offset ranges. Search resumes at
  /// each match's end, so matches never overlap.
  static func matchRanges(of query: String, in text: String, caseSensitive: Bool) -> [Range<Int>] {
    guard !query.isEmpty else { return [] }
    let haystack = text as NSString
    let options: NSString.CompareOptions = caseSensitive ? [] : [.caseInsensitive]
    var results: [Range<Int>] = []
    var searchStart = 0
    while searchStart <= haystack.length {
      let searchRange = NSRange(location: searchStart, length: haystack.length - searchStart)
      let found = haystack.range(of: query, options: options, range: searchRange)
      guard found.location != NSNotFound, found.length > 0 else { break }
      results.append(found.location..<(found.location + found.length))
      searchStart = found.location + found.length
    }
    return results
  }
}
