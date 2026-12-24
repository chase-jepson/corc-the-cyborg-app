import Foundation

/// Agent text the Playbooks window shows: a finding's title, location and detail, a run's report, a
/// kept copy's reason, a `PLAYBOOK.md` header. The agent read a repository that can say anything, so
/// its text must not fake a second line ("Resolved — no action") or reorder itself with a right-to-left
/// override.
public enum PlaybookAgentText {
  /// One line: no line breaks, no hidden (format) characters.
  public static func line(_ text: String) -> String {
    PlainText.cleaned(text)
  }

  /// A block: line feeds and tabs stay (a line or paragraph separator becomes a line feed); every other
  /// control character and every hidden (format) character goes.
  public static func block(_ text: String) -> String {
    var kept = String.UnicodeScalarView()
    for scalar in text.replacingOccurrences(of: "\r\n", with: "\n").unicodeScalars {
      switch blockRule(scalar) {
      case .keep: kept.append(scalar)
      case .lineFeed: kept.append("\n")
      case .drop: continue
      }
    }
    return String(kept)
  }

  /// `block` applied to parsed text, attributes (links) kept. Markdown decodes character references
  /// (`&#x202E;`, `&rlm;`), so text cleaned before parsing can hold hidden characters again after it.
  public static func block(_ text: AttributedString) -> AttributedString {
    var cleaned = text
    let scalars = cleaned.unicodeScalars
    let changes = scalars.indices.compactMap { index -> (AttributedString.Index, BlockRule)? in
      let rule = blockRule(scalars[index])
      return rule == .keep ? nil : (index, rule)
    }
    // From the end, so each index still points at its scalar.
    for (index, rule) in changes.reversed() {
      let range = index..<cleaned.unicodeScalars.index(after: index)
      if rule == .lineFeed {
        cleaned.replaceSubrange(range, with: AttributedString("\n"))
      } else {
        cleaned.removeSubrange(range)
      }
    }
    return cleaned
  }

  private enum BlockRule {
    case keep, lineFeed, drop
  }

  private static func blockRule(_ scalar: Unicode.Scalar) -> BlockRule {
    switch scalar.properties.generalCategory {
    case .lineSeparator, .paragraphSeparator: .lineFeed
    case .control where scalar == "\n" || scalar == "\t": .keep
    case .control, .format: .drop
    default: .keep
    }
  }
}
