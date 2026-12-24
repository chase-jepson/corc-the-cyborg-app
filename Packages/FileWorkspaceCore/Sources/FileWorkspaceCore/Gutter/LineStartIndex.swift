import Foundation

/// Where every line of a text starts, as UTF-16 offsets, per `NSString`'s own line convention: LF,
/// CR, CRLF, NEL (U+0085), LS (U+2028), and PS (U+2029) each end a line, and a text that ends in
/// one has one more, empty, final line — the same lines `GoToLine` and `NSTextView` use. Answers
/// "which line holds this offset" by binary search instead of scanning from the top (review
/// 2026-09-29: 3.6 ms per lookup near line 100k), and follows an edit by rescanning only the lines
/// around it.
public struct LineStartIndex: Sendable {
  /// Ascending line starts. Always begins with 0; ends with `length` when the text ends in a
  /// terminator.
  private(set) var starts: [Int] = [0]
  /// The UTF-16 length of the text the index describes.
  public private(set) var length = 0
  /// Lines walked by every scan so far — lets a test pin that lookups and edits stay local.
  public private(set) var linesScanned = 0

  public init(_ content: NSString) {
    rebuild(from: content)
  }

  /// The number of lines, counting the empty final line after a trailing terminator.
  public var lineCount: Int { starts.count }

  /// The 1-based line containing `location`; offsets past the end clamp to the last line.
  public func lineNumber(containing location: Int) -> Int {
    max(1, startCount(atOrBefore: location))
  }

  /// Rescans the whole text.
  public mutating func rebuild(from content: NSString) {
    starts = [0]
    length = content.length
    appendStarts(in: content, after: 0, through: length)
  }

  /// Follows one edit, in `NSTextStorage` terms: `editedRange` is the changed span in the NEW text
  /// and `changeInLength` is how much longer the text got. Whether offset p starts a line depends
  /// only on the characters at p - 1 and p, so starts before the edit stay as they are, starts more
  /// than one character past it only shift, and just the lines in between are rescanned.
  public mutating func applyEdit(editedRange: NSRange, changeInLength: Int, in content: NSString) {
    let newEnd = NSMaxRange(editedRange)
    let oldEnd = newEnd - changeInLength
    let shifted = starts[startCount(atOrBefore: oldEnd)...].map { $0 + changeInLength }
    starts.removeSubrange(max(1, startCount(before: editedRange.location))...)
    length = content.length
    appendStarts(in: content, after: starts[starts.count - 1], through: newEnd)
    starts.append(contentsOf: shifted)
  }

  /// Appends every line start p with `start` < p <= `limit`, walking lines forward from `start`,
  /// which must itself be a line start.
  private mutating func appendStarts(in content: NSString, after start: Int, through limit: Int) {
    var index = start
    while index < length {
      var end = 0
      var contentsEnd = 0
      content.getLineStart(
        nil, end: &end, contentsEnd: &contentsEnd, for: NSRange(location: index, length: 0))
      linesScanned += 1
      // The last line has no terminator, so its end is not the start of another line.
      guard end > index, end <= limit, contentsEnd < end else { return }
      starts.append(end)
      index = end
    }
  }

  /// How many starts are <= `location`.
  private func startCount(atOrBefore location: Int) -> Int {
    startCount(before: location + 1)
  }

  /// How many starts are < `location`.
  private func startCount(before location: Int) -> Int {
    var low = 0
    var high = starts.count
    while low < high {
      let middle = (low + high) / 2
      if starts[middle] < location { low = middle + 1 } else { high = middle }
    }
    return low
  }
}
