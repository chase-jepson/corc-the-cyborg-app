import Foundation

/// A message's text as the ledger keeps it and the recipient gets it (plan §3.5, §5, I10): cleaned once,
/// when it is sent. The stored text is what `read_messages`, `message_status`, the Messages list and a
/// successor's kickoff show, so it gets the same rules as AgentSignalsCore's `PromptSanitizer` — the
/// injector runs that again right before the paste, and a body cleaned here passes it unchanged. The
/// shared vectors AgentSignalsCore owns (`Tests/ContractFixtures/prompt-forgery-vectors.json`) pin both
/// packages to them.
///
/// - ESC, every C0 control but LF and TAB, C1 (U+0080–U+009F), DEL, every format character (category
///   Cf: zero-width spaces and joiners, the BOM, bidi controls) and every default-ignorable code point
///   (the tag block, variation selectors, the combining grapheme joiner, Hangul fillers, Mongolian
///   variation selectors) are dropped; CR LF, a lone CR and the Unicode line and paragraph separators
///   become LF. With ESC gone a body can never end the bracketed paste (`ESC[201~`) and type the rest
///   as keys.
/// - A line that looks like Corc's own gets `reservedLinePrefix`, so a body cannot forge a preface,
///   a body frame, a readiness line or a header. "Looks like" is judged as a reader sees it: compatibility
///   forms (NFKC), case, accents and width folded away, Cyrillic, Greek, Armenian, Coptic, Lisu and
///   Cherokee look-alikes (either case) and Latin small capitals folded to Latin, and everything before
///   the first letter skipped (spaces, punctuation, bullets, "1." list markers). A line that already starts with the prefix is left as it is, so
///   cleaning twice changes nothing.
/// - Blank text is refused, and so is text over the size limit (measured after cleaning).
public struct MessageBody: Sendable, Equatable, CustomStringConvertible {
  public static let reservedLinePrefix = "> "
  /// A line whose folded start is one of these looks like Corc's own: any line that starts "commandos", and a line that copies one of Corc's commands (the
  /// same list as AgentSignalsCore's `CorcWords.reservedLineStarts`; this package does not import it, and
  /// the shared vectors pin the two together).
  static let reservedLineStarts = ["commandos", "corcmessage", "corcbody", "corcrotation", "corchandoff", "corcresume", "corcready"]
  /// Letters of other scripts that look like the Latin letters of those starts, in either case: Cyrillic,
  /// Greek, Armenian, Coptic, Lisu and Cherokee letters, and Latin small capitals (the same table and
  /// rule as AgentSignalsCore's `PromptSanitizer`, §16).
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
  /// The table that wrote existing v1 ledger entries. Only the new t mappings may make an old
  /// canonical line need a prefix; other unquoted command lines still mean a damaged ledger.
  private static let previousLookAlikes = lookAlikes.filter { $0.value != "t" }

  /// A line as a reader sees it, before the look-alikes: compatibility forms to plain letters (NFKC),
  /// case, accents and width folded away.
  static func fold(_ text: String) -> String {
    text.precomposedStringWithCompatibilityMapping
      .folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
  }

  /// The Messages list and the kickoff show at most this much of the first line.
  public static let firstLineCharacters = 120

  public let text: String

  private init(text: String) {
    self.text = text
  }

  /// The cleaned body, or why it can't be sent.
  public static func make(_ raw: String, limits: MessageLimits = .standard) -> Result<MessageBody, MessageBodyError> {
    let cleaned = clean(raw)
    guard !cleaned.allSatisfy(\.isWhitespace) else { return .failure(.empty) }
    let lines = cleaned.split(separator: "\n", omittingEmptySubsequences: false).map { line in
      !line.hasPrefix(reservedLinePrefix) && looksReserved(line) ? reservedLinePrefix + line : String(line)
    }
    let text = lines.joined(separator: "\n")
    let bytes = text.utf8.count
    guard bytes <= limits.maximumBodyBytes else {
      return .failure(.tooLong(bytes: bytes, limit: limits.maximumBodyBytes))
    }
    return .success(MessageBody(text: text))
  }

  /// A body read back from the ledger. Older ledgers may hold an unquoted t look-alike line that was
  /// canonical before this rule. Quote only that newly recognized line in memory while replaying;
  /// do not refuse the whole project's messages or rewrite its append-only journal.
  static func stored(_ text: String) -> MessageBody? {
    guard case .success(let body) = make(text, limits: .unbounded) else { return nil }
    if body.text == text { return body }
    let original = text.components(separatedBy: "\n")
    let updated = body.text.components(separatedBy: "\n")
    guard original.count == updated.count else { return nil }
    for (before, after) in zip(original, updated) {
      if before == after { continue }
      guard after == reservedLinePrefix + before,
            !looksReserved(before[...], lookAlikes: previousLookAlikes),
            looksReserved(before[...]) else { return nil }
    }
    return body
  }

  /// The first line with text, trimmed and cut to `firstLineCharacters`.
  public var firstLine: String {
    let line = text.split(separator: "\n").lazy
      .map { $0.trimmingCharacters(in: .whitespaces) }
      .first { !$0.isEmpty } ?? ""
    guard line.count > Self.firstLineCharacters else { return line }
    return String(line.prefix(Self.firstLineCharacters - 1)) + "…"
  }

  public var description: String { firstLine }

  // MARK: Cleaning

  /// CR LF, a lone CR, U+2028 and U+2029 to LF, then every forbidden scalar dropped.
  static func clean(_ raw: String) -> String {
    var scalars = String.UnicodeScalarView()
    var previousWasCR = false
    for scalar in raw.unicodeScalars {
      defer { previousWasCR = scalar == "\r" }
      if scalar == "\r" || scalar == "\u{2028}" || scalar == "\u{2029}" {
        scalars.append("\n")
        continue
      }
      if scalar == "\n", previousWasCR { continue }
      if isAllowed(scalar) { scalars.append(scalar) }
    }
    return String(scalars)
  }

  private static func isAllowed(_ scalar: Unicode.Scalar) -> Bool {
    switch scalar.value {
    case 0x0A, 0x09: true
    case 0x00...0x1F, 0x7F, 0x80...0x9F: false
    default: scalar.properties.generalCategory != .format && !scalar.properties.isDefaultIgnorableCodePoint
    }
  }

  /// The line as a reader sees it: compatibility forms to plain letters (NFKC), case, accents and width
  /// folded away, look-alike letters to Latin, then everything before the first letter dropped, and
  /// separators between the letters of "commandos" skipped ("Command OS").
  static func looksReserved(_ line: Substring) -> Bool {
    looksReserved(line, lookAlikes: lookAlikes)
  }

  private static func looksReserved(_ line: Substring, lookAlikes: [Character: Character]) -> Bool {
    let latin = String(fold(String(line)).map { lookAlikes[$0] ?? $0 })
    return startsReserved(latin.drop { !$0.isLetter })
  }

  /// Whether `text` (from its first letter) spells "commandos" with nothing but word separators between
  /// its letters (corc4's B12 ruling): "Command OS", "Command-OS", "Command_OS", "Command.OS", an NBSP
  /// or thin-space split. A false positive costs only a "> ".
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
  /// connectors, dots, middle dots and hyphenation points.
  static func isWordSeparator(_ character: Character) -> Bool {
    character.unicodeScalars.allSatisfy { scalar in
      switch scalar.properties.generalCategory {
      case .spaceSeparator, .dashPunctuation, .connectorPunctuation: true
      default: [0x09, 0x2E, 0xB7, 0x2027, 0x30FB, 0x3A].contains(scalar.value)
      }
    }
  }
}

public enum MessageBodyError: Error, Equatable, Sendable, CustomStringConvertible {
  case empty
  case tooLong(bytes: Int, limit: Int)

  public var description: String {
    switch self {
    case .empty: "The message is empty."
    case .tooLong(let bytes, let limit): "The message is \(bytes) bytes; the limit is \(limit)."
    }
  }
}

extension MessageLimits {
  /// For reading back a body some other limit let through.
  static let unbounded = MessageLimits(
    maximumBodyBytes: .max, sendsPerWindow: .max, sendWindow: 0, waitingPerRecipient: .max, expiry: 0,
    maximumHop: .max, messageTurnsInARow: .max, readPage: .max, maximumReadPage: .max)
}
