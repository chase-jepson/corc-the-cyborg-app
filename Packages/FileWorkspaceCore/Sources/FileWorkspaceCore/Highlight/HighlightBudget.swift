import Foundation

/// The largest text worth highlighting. Above it the file shows as plain text, never highlighted.
///
/// Every debounced edit re-highlights the whole file, and a started highlight can't be interrupted.
/// Measured on HighlighterSwift (release build, dense Swift at ~52 bytes a line): a named language
/// costs ~115 µs a line — 10,000 lines take 1.1 s, 20,000 take 2.3 s, 100,000 about 10 s. A guess
/// (auto-detect tries all 192 bundled languages) costs ~2.9 ms a line — 300 lines take 0.85 s. Each
/// limit keeps one highlight near a second, so colors catch up soon after the typing stops. The byte
/// limit catches long lines (minified JSON, logs) that the line limit misses.
public enum HighlightBudget: Sendable {
  public struct Limit: Sendable, Equatable {
    public let bytes: Int
    public let lineBreaks: Int
  }

  public static let namedLanguage = Limit(bytes: 512 * 1024, lineBreaks: 10_000)
  public static let autoDetect = Limit(bytes: 16 * 1024, lineBreaks: 300)

  /// Whether `text` may be highlighted as `language`. Plain text never is.
  public static func allowsHighlighting(_ text: String, as language: SyntaxLanguage) -> Bool {
    switch language {
    case .plainText: false
    case .named: fits(text, within: namedLanguage)
    case .autoDetect: fits(text, within: autoDetect)
    }
  }

  private static func fits(_ text: String, within limit: Limit) -> Bool {
    let utf8 = text.utf8
    guard utf8.count <= limit.bytes else { return false }
    var lineBreaks = 0
    for byte in utf8 where byte == UInt8(ascii: "\n") {
      lineBreaks += 1
      if lineBreaks > limit.lineBreaks { return false }
    }
    return true
  }
}
