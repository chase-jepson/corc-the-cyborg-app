import Foundation

/// A selection carried over from other text — a kept caret (`EditorViewState`), or the caret of text
/// replaced from outside (`EditorTextSync.adopt`) — put inside the text on screen now. A stale offset
/// can land past the end, or between the CR and the LF of a CRLF line break. NSTextView moves an offset
/// inside an emoji or before a combining mark onto the character's start, but not that one, and typing
/// there split the break: "a\r" + "x" + "\nb", saved with a lone CR (QA pass 6 review L2).
enum SelectionBounds {
  /// `range` cut to `text`'s length, with each end that lands between a CR and its LF moved onto the CR.
  static func kept(_ range: NSRange, in text: NSString) -> NSRange {
    let length = text.length
    let start = min(max(range.location, 0), length)
    let end = min(max(range.location + max(range.length, 0), start), length)
    let lower = snapped(start, in: text)
    let upper = max(snapped(end, in: text), lower)
    return NSRange(location: lower, length: upper - lower)
  }

  /// `offset`, or the CR before it when it sits between a CR and an LF.
  static func snapped(_ offset: Int, in text: NSString) -> Int {
    guard offset > 0, offset < text.length, text.character(at: offset - 1) == 0x0D,
      text.character(at: offset) == 0x0A
    else { return offset }
    return offset - 1
  }
}
