import Foundation

/// Text that passed `PromptSanitizer` — the only text a `PromptInjection` takes (I10). Only this
/// module can make one: the stored text is private and the initializer is internal.
public struct SanitizedText: Sendable, Equatable {
  private let value: String
  /// How many body lines got the `reservedLinePrefix` because they looked like a Corc line.
  public let prefixedLineCount: Int

  init(value: String, prefixedLineCount: Int) {
    self.value = value
    self.prefixedLineCount = prefixedLineCount
  }

  public var text: String { value }
}

public enum PromptSanitizerError: Error, Sendable, Equatable {
  case empty
  case tooLong(bytes: Int)
}

/// Cleans every automation text before it reaches a PTY (§3.5, I10, S1 #8): drops ESC, every C0
/// control except LF and TAB, C1 (U+0080–U+009F), DEL, every Unicode format character (zero-width
/// spaces and joiners, the BOM, the word joiner, bidi controls: category Cf), every default-ignorable
/// code point (the Hangul fillers, which count as letters; the grapheme joiner; variation selectors;
/// Mongolian variation selectors; the whole tag block U+E0000–E0FFF); turns CR LF, a lone CR,
/// U+2028 and U+2029 into LF; refuses empty or blank text and text over 32 KB. With ESC gone, a
/// body can never close
/// the bracketed paste (`ESC[201~`) and type the rest as keys. Body lines that look like a Corc
/// line — after leading spaces and punctuation, compatibility forms (NFKC), case and look-alike
/// letters of other scripts (in either case) are folded away — get a visible prefix, so a body cannot forge a preface (review #3). A
/// line that already starts with that prefix is left as it is, so cleaning twice (S2 cleans a message
/// body, then the framing cleans it again) changes nothing.
///
/// A body's `<pasted_content` and `</pasted_content` (any case, `_` or `-`) are written the way Claude
/// 2.1.295 writes them on an account with the paste wrapper, `<\pasted_content` (V1i S2): Claude then
/// leaves them alone — its own pattern skips a `<` with a `\` after it — so the body is stored as sent
/// and its size still matches. Left as they were, each escape Claude added made a whole body read
/// "unconfirmed". Spellings Claude also catches (look-alike letters, filler between the letters) are left
/// to it: those bodies still read unconfirmed (fail closed).
public enum PromptSanitizer {
  public static let maxBodyBytes = 32 * 1024
  /// What a body line that looks like a Corc line is prefixed with.
  public static let reservedLinePrefix = "> "
  /// Claude's paste tag, opening or closing, not yet escaped.
  static let pasteTagPattern = "<(?=/?pasted[-_]content)"

  /// A line whose folded start is one of these looks like Corc's own: any line that starts "commandos", and a line
  /// that copies one of Corc's commands, "corcmessage" and the rest (`CorcWords.reservedLineStarts`).
  static let reservedLineStarts = CorcWords.reservedLineStarts
  /// Letters of other scripts that look like the Latin letters of those starts, in either case:
  /// Cyrillic, Greek, Armenian, Coptic, Lisu and Cherokee letters, and Latin small capitals.
  static let lookAlikeLetters: [Character: String] = [
    "c": "сСϲϹᴄⲥⲤꓚᏟ",
    "o": "оОοΟөӨօՕᴏⲟⲞꓳᎾ",
    "m": "мМμΜᴍⲙⲘꓟᎷ",
    "a": "аАαΑɑᴀⲁⲀꓮᎪ",
    "n": "пոνΝɴⲛⲚꓠᏁ",
    "d": "ԁԀᴅꓓᎠ",
    "s": "ѕЅꜱꓢᏚ",
    "r": "ʀꓣᏒгⲅᎡᴦɾ",
    "e": "еҽ",
    "g": "ɡց",
    "b": "ƅᏏᖯ",
    "y": "уүγ",
    "i": "іιıɩ",
    "h": "һհ",
    "f": "ƒ",
    "u": "υսʋ",
    "t": "тТτΤᴛⲧⲦꓔᎢ",
  ]
  /// The look-alike table as a folded line meets it, generated (review-f2 MF4): every letter above, its
  /// other case, and both of those folded the way `looksReserved` folds a line. So a capital that folds
  /// to another letter (Greek Μ to μ, a Cherokee letter to its other case) is never missed.
  static let lookAlikes: [Character: Character] = {
    var table: [Character: Character] = [:]
    for (latin, letters) in lookAlikeLetters {
      for letter in letters {
        let forms = [String(letter), String(letter).uppercased(), String(letter).lowercased()]
        for key in forms + forms.map(fold) where key.count == 1 { table[key.first!] = latin }
      }
    }
    return table
  }()

  /// A line as a reader sees it, before the look-alikes: compatibility forms to plain letters (NFKC),
  /// case, accents and width folded away.
  static func fold(_ text: String) -> String {
    text.precomposedStringWithCompatibilityMapping
      .folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
  }

  public static func sanitizeBody(_ text: String) -> Result<SanitizedText, PromptSanitizerError> {
    let cleaned = clean(text)
    guard !cleaned.allSatisfy(\.isWhitespace) else { return .failure(.empty) }
    var prefixed = 0
    let lines = cleaned.split(separator: "\n", omittingEmptySubsequences: false).map { line -> String in
      guard !line.hasPrefix(reservedLinePrefix), looksReserved(line) else { return String(line) }
      prefixed += 1
      return reservedLinePrefix + line
    }
    let body = lines.joined(separator: "\n")
      .replacingOccurrences(of: pasteTagPattern, with: "<\\\\", options: [.regularExpression, .caseInsensitive])
    guard body.utf8.count <= maxBodyBytes else { return .failure(.tooLong(bytes: body.utf8.count)) }
    return .success(SanitizedText(value: body, prefixedLineCount: prefixed))
  }

  /// CR LF and lone CR to LF, then every forbidden scalar dropped.
  static func clean(_ text: String) -> String {
    var scalars = String.UnicodeScalarView()
    var previousWasCR = false
    for scalar in text.unicodeScalars {
      defer { previousWasCR = scalar == "\r" }
      if scalar == "\r" || isLineSeparator(scalar) {
        scalars.append("\n")
        continue
      }
      if scalar == "\n", previousWasCR { continue }
      if isAllowed(scalar), scalar.properties.generalCategory != .format,
        !scalar.properties.isDefaultIgnorableCodePoint
      {
        scalars.append(scalar)
      }
    }
    return String(scalars)
  }

  private static func isAllowed(_ scalar: Unicode.Scalar) -> Bool {
    switch scalar.value {
    case 0x0A, 0x09: true
    case 0x00...0x1F, 0x7F, 0x80...0x9F: false
    default: true
    }
  }

  /// U+2028 LINE SEPARATOR and U+2029 PARAGRAPH SEPARATOR start a new line for a reader: they are
  /// line breaks before the forgery check, so a forged line after one gets its prefix.
  private static func isLineSeparator(_ scalar: Unicode.Scalar) -> Bool {
    scalar.value == 0x2028 || scalar.value == 0x2029
  }

  /// Folds a line the way a reader sees it: compatibility forms to their plain letters (NFKC: a
  /// fullwidth "ＣommandOS"), case and accents and combining marks away, look-alike letters to Latin,
  /// then everything before the first letter dropped ("[Corc", "**CommandOS", "• Corc",
  /// "1. CommandOS"), and separators between the letters of "corc" or "commandos" skipped ("Command OS").
  static func looksReserved(_ line: Substring) -> Bool {
    let latin = String(fold(String(line)).map { lookAlikes[$0] ?? $0 })
    return startsReserved(latin.drop { !$0.isLetter })
  }

  /// Whether `text` (from its first letter) spells one of the reserved starts ("corc", "commandos") with
  /// nothing but word separators between its letters (corc4's B12 ruling): "Command OS", "Command-OS",
  /// "Command_OS", "Command.OS", "Co rc", an NBSP or thin-space split. A false positive costs only a "> ".
  static func startsReserved(_ text: Substring) -> Bool {
    reservedLineStarts.contains { startsReserved(text, spelling: $0) }
  }

  private static func startsReserved(_ text: Substring, spelling: String) -> Bool {
    var expected = spelling[...]
    for character in text {
      guard let next = expected.first else { return true }
      if character == next {
        expected = expected.dropFirst()
      } else if expected.count == spelling.count || !isWordSeparator(character) {
        return false
      }
    }
    return expected.isEmpty
  }

  /// Spaces of every width (NBSP and thin spaces too), tabs, dashes and hyphens, underscores and other
  /// connectors, dots, middle dots, hyphenation points and colons ("Corc: message").
  static func isWordSeparator(_ character: Character) -> Bool {
    character.unicodeScalars.allSatisfy { scalar in
      switch scalar.properties.generalCategory {
      case .spaceSeparator, .dashPunctuation, .connectorPunctuation: true
      default: [0x09, 0x2E, 0xB7, 0x2027, 0x30FB, 0x3A].contains(scalar.value)
      }
    }
  }
}
