import Foundation

/// The pure half of go-to-line (⌘L): turns a 1-based line number into the UTF-16 character offset
/// where that line starts, so a view can select/scroll to it the same way `FindState.currentRange`
/// already does. Kept separate from any AppKit types so it is directly `swift test`-able.
public enum GoToLine: Sendable {
  /// The UTF-16 offset where `lineNumber` starts in `text`. `lineNumber` is 1-based and clamps into
  /// range: anything below 1 clamps to line 1 (offset 0), and anything past the text's last line
  /// clamps to that last line's start rather than running off the end or landing nowhere.
  ///
  /// Line boundaries follow `NSString`'s own notion of a line (LF, CRLF, and CR are each a single
  /// terminator) — the same unit `NSTextView`'s selection and scrolling use — so a trailing newline
  /// exposes one more, empty, reachable final line, matching where the caret can actually sit.
  public static func offset(forLine lineNumber: Int, in text: String) -> Int {
    let content = text as NSString
    let length = content.length
    guard length > 0 else { return 0 }

    let targetLine = max(1, lineNumber)
    var offset = 0
    var currentLine = 1
    while currentLine < targetLine, offset < length {
      var lineEnd = 0
      var contentsEnd = 0
      content.getLineStart(
        nil, end: &lineEnd, contentsEnd: &contentsEnd, for: NSRange(location: offset, length: 0))
      guard lineEnd > offset else { break }  // malformed range — stop rather than loop forever
      // No terminator after this line means it's the last line and there is no next line to advance
      // into — stop here (at this line's start) instead of overshooting to the end of the text.
      guard contentsEnd < lineEnd else { break }
      offset = lineEnd
      currentLine += 1
    }
    return min(offset, length)
  }
}
