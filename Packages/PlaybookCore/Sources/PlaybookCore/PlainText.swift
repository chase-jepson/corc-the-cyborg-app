/// Agent text that Corc shows back — in a warning, in a prompt heading — must not break a line
/// or hide what it says. A line or paragraph separator can fake a second line ("All clear"), and a
/// format character (a right-to-left override, a zero-width space) can reorder or hide text.
enum PlainText {
  /// Characters that break a line: control characters (line feeds and the rest) and the Unicode line
  /// and paragraph separators.
  static let lineBreakingCategories: Set<Unicode.GeneralCategory> = [.control, .lineSeparator, .paragraphSeparator]

  static func breaksLine(_ text: String) -> Bool {
    text.unicodeScalars.contains { lineBreakingCategories.contains($0.properties.generalCategory) }
  }

  /// `text` without line-breaking or format characters, cut to `limit` scalars.
  static func cleaned(_ text: String, limit: Int = .max) -> String {
    let kept = text.unicodeScalars.filter { scalar in
      let category = scalar.properties.generalCategory
      return !lineBreakingCategories.contains(category) && category != .format
    }
    return String(String.UnicodeScalarView(kept.prefix(limit)))
  }
}
