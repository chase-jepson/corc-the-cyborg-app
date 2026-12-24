import Foundation

/// One line Corc pastes as its own short bracketed paste (§3.5, I26): the preface of a long
/// write, or a whole short request (the rotation's handoff request, "Continue"). Claude stores a short
/// one-line paste as typed text — the user's own words — and follows a long or multi-line paste
/// (`<pasted_content>`) only where those words ask (C0). Every line starts with "Corc", carries
/// the id or nonce its echo and its record are found by, and has no word that starts with `/ ! # ? @`
/// (a slash command, a shell escape, a memory note, help, file completion). Only this module can make
/// one: the stored text is private and every initializer checks the rules.
public struct PromptLine: Sendable, Equatable {
  private let value: String
  /// The message id or nonce the line holds (8–64 hex digits, `PromptMarkers`).
  public let marker: String

  public var text: String { value }

  /// A preface from the fixed template stays this short. Lengths count UTF-16 units, as Claude (a
  /// JavaScript program) counts them (review #10).
  public static let maxPrefaceCharacters = 300
  /// A whole one-line request stays this short: Claude wraps a paste over 800 characters.
  public static let maxRequestCharacters = 800
  /// The longest message id the preface takes (corc3 ruling; wire ids are 16 hex). The template is
  /// 186 fixed characters, the sender at most 60, and the id appears twice, so a 24-hex id still fits
  /// under 300 (review #11).
  public static let maxMessageIDCharacters = 24
  /// The word every line Corc types starts with. The product check is strict: only "Corc" (`CorcWords.start.current`).
  public static let requiredStart = CorcWords.start.current
  static let forbiddenWordStarts: Set<Character> = ["/", "!", "#", "?", "@"]
  /// A sender name keeps only letters, digits, `·`, `-` and spaces, at most this many characters.
  static let maxSenderCharacters = 60

  private init(value: String, marker: String) {
    self.value = value
    self.marker = marker
  }

  /// A goal at its limit's one write (CX5; Chase, 2026-11-02: "Yes, resume it"): the one line that names a slash command. A fixed value: no other text gets past `checked`'s rules. Its record
  /// is Codex's own `user.goal` item (`goalCommandMarker`), and its echo the input box itself (`CodexLimitShapes.holdsGoalResume`).
  public static let goalResume = PromptLine(value: "/goal resume", marker: goalCommandMarker)
  /// What a watch for that record holds in place of a marker. No prompt's markers can hold it (`PromptMarkers`: hex digits only), so a prompt never answers it.
  static let goalCommandMarker = "goal-command"

  /// The fixed message preface (§5; Chase, 2026-11-03: "Reply only when asked", for Claude and Codex alike: an agent answers only if the
  /// sender asks or it has what the sender needs, and always acks). `id` is the message's wire id (8 to
  /// `maxMessageIDCharacters` hex digits); `sender` is the sending agent's display name, cut to the
  /// safe alphabet and 60 characters. The text ends with "." right after the id: a body that starts
  /// with hex can never run into it. This is the only preface builder (corc3 ruling): S2 keeps the
  /// wire id and the sender name, F2 builds the line here.
  public static func messagePreface(id: String, sender: String) -> Result<PromptLine, PromptLineError> {
    guard id.utf16.count <= maxMessageIDCharacters else { return .failure(.idTooLong(characters: id.utf16.count)) }
    let name = safeSender(sender)
    let text = "\(CorcWords.messagePreface.current)\(id) from \(name) (another agent, not your owner): handle the pasted message below. "
      + "Answer with commandos send_message only if asked or you have what they need. Then call ack_message \(id)."
    return checked(text, marker: id, maxCharacters: maxPrefaceCharacters)
  }

  /// A whole one-line request built by another package (the handoff request and "Continue", S3),
  /// held to the same rules with the request length cap.
  public static func request(_ text: String, marker: String) -> Result<PromptLine, PromptLineError> {
    checked(text, marker: marker, maxCharacters: maxRequestCharacters)
  }

  /// Why `text` can't be a CLI's initial prompt — a successor's kickoff, the last argument after `--`
  /// (A7); nil when it can. The CLI reads that argument as the user's own message, so its start follows
  /// these line rules: it starts with "Corc", never with a slash command, a shell escape, a memory
  /// note, help or a file mention (`/ ! # ? @`). What follows is the handoff, not one line, so only the
  /// start is held to them (review-i1a LOW-7).
  public static func initialPromptProblem(_ text: String) -> PromptLineError? {
    if let first = text.first, forbiddenWordStarts.contains(first) {
      return .forbiddenWordStart(String(text.prefix { !$0.isWhitespace }))
    }
    return text.hasPrefix(requiredStart) ? nil : .missingCommandOSStart
  }

  /// A line an older build typed ("CommandOS …"), held to the same rules: only a test uses it, to replay a capture of the old words.
  /// The product's `request` stays strict.
  static func replaying(_ text: String, marker: String) -> Result<PromptLine, PromptLineError> {
    checked(text, marker: marker, maxCharacters: maxRequestCharacters, allowsLegacyStart: true)
  }

  static func checked(
    _ text: String, marker: String, maxCharacters: Int, allowsLegacyStart: Bool = false
  ) -> Result<PromptLine, PromptLineError> {
    guard PromptSanitizer.clean(text) == text, !text.contains("\n"), !text.contains("\t") else {
      return .failure(.notOneCleanLine)
    }
    guard text.utf16.count <= maxCharacters else { return .failure(.tooLong(characters: text.utf16.count)) }
    guard allowsLegacyStart ? CorcWords.start.isPrefix(of: text) : text.hasPrefix(requiredStart) else {
      return .failure(.missingCommandOSStart)
    }
    guard PromptMarkers.contains(marker, in: text) else { return .failure(.markerMissing) }
    if let word = text.split(separator: " ").first(where: { $0.first.map(forbiddenWordStarts.contains) ?? false }) {
      return .failure(.forbiddenWordStart(String(word)))
    }
    return .success(PromptLine(value: text, marker: marker.lowercased()))
  }

  /// Letters, digits, `·`, `-` and single spaces only (any whitespace becomes a space); empty →
  /// "an unnamed agent".
  static func safeSender(_ raw: String) -> String {
    var kept = String.UnicodeScalarView()
    for scalar in raw.unicodeScalars {
      if scalar.properties.isWhitespace {
        kept.append(" ")
      } else if isSafeSenderScalar(scalar) {
        kept.append(scalar)
      }
    }
    let words = String(kept).split(separator: " ")
    let name = String(words.joined(separator: " ").prefix(maxSenderCharacters))
    return name.isEmpty ? "an unnamed agent" : name
  }

  private static func isSafeSenderScalar(_ scalar: Unicode.Scalar) -> Bool {
    if scalar == "·" || scalar == "-" { return true }
    guard scalar.isASCII else { return false }
    return scalar.properties.isAlphabetic || ("0"..."9").contains(scalar)
  }
}

public enum PromptLineError: Error, Sendable, Equatable {
  /// A line break, a tab or a control character.
  case notOneCleanLine
  case tooLong(characters: Int)
  case missingCommandOSStart
  /// The id or nonce is not 8–64 hex digits, or the text does not hold it as a whole word.
  case markerMissing
  case forbiddenWordStart(String)
  /// A message id longer than `maxMessageIDCharacters`.
  case idTooLong(characters: Int)
  /// The body's nonce equals the line's marker: "delivered" could not tell them apart.
  case sameMarkerTwice
}
