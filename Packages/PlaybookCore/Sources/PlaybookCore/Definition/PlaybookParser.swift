import Foundation
import SessionAllocation

/// Why a playbook is Invalid. `line` is the 1-based line in `PLAYBOOK.md`; nil when the problem is
/// not on a line (the folder name, the file's encoding).
public struct PlaybookParseError: Error, Equatable, Sendable, CustomStringConvertible {
  public let line: Int?
  public let message: String

  public init(line: Int?, message: String) {
    self.line = line
    self.message = message
  }

  public var description: String { line.map { "Line \($0): \(message)" } ?? message }
}

/// The strict `PLAYBOOK.md` parser (plan §3.2): a header between two `---` lines, then the job in
/// Markdown. An unknown key, a duplicate key, a bad value or a missing required key makes the
/// playbook Invalid, and an Invalid playbook never runs, not even with Run Now. Blank header lines
/// are allowed; comments are not.
public enum PlaybookParser {
  public static let fileName = "PLAYBOOK.md"
  static let fence = "---"
  static let wholeRepositoryTarget = "."
  static let maximumNameLength = 60
  static let maximumRoleLength = 200
  static let maximumModelLength = 64
  static let maximumBytesPerCharacter = 4

  private enum Key: String, CaseIterable {
    case name, role, target, schedule, provider, account, model
    case timeLimit = "time-limit"
  }

  /// Parses the file's bytes; anything but UTF-8 text is Invalid.
  public static func parse(id: String, contents: Data) throws -> PlaybookDefinition {
    let text = String(decoding: contents, as: UTF8.self)
    guard Array(text.utf8) == Array(contents) else {
      throw PlaybookParseError(line: nil, message: "\(fileName) is not UTF-8 text")
    }
    return try parse(id: id, text: text)
  }

  public static func parse(id: String, text: String) throws -> PlaybookDefinition {
    if let problem = PlaybookID.problem(id) { throw PlaybookParseError(line: nil, message: problem) }
    let withoutMark = text.unicodeScalars.first == "\u{FEFF}" ? String(text.unicodeScalars.dropFirst()) : text
    let lines = withoutMark.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).map(String.init)
    guard lines.first?.trimmingCharacters(in: .whitespaces) == fence else {
      throw PlaybookParseError(line: 1, message: "\(fileName) must start with a `---` line")
    }
    guard let close = lines.indices.dropFirst().first(where: { lines[$0].trimmingCharacters(in: .whitespaces) == fence })
    else { throw PlaybookParseError(line: 1, message: "the header has no closing `---` line") }

    let values = try headerValues(lines[1..<close])
    let body = lines[(close + 1)...].joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    guard !body.isEmpty else {
      throw PlaybookParseError(line: close + 2, message: "there is no job text below the header")
    }
    return try definition(id: id, values: values, body: body)
  }

  // MARK: Header

  private struct HeaderValue {
    let text: String
    let line: Int
  }

  /// Each key's value and line. `lines` keeps the file's indices, so line = index + 1.
  private static func headerValues(_ lines: ArraySlice<String>) throws -> [Key: HeaderValue] {
    var values: [Key: HeaderValue] = [:]
    for (index, raw) in zip(lines.indices, lines) {
      let line = index + 1
      guard !raw.trimmingCharacters(in: .whitespaces).isEmpty else { continue }
      guard let colon = raw.firstIndex(of: ":") else {
        throw PlaybookParseError(line: line, message: "expected `key: value`")
      }
      let name = raw[..<colon].trimmingCharacters(in: .whitespaces)
      let value = raw[raw.index(after: colon)...].trimmingCharacters(in: .whitespaces)
      guard let key = Key(rawValue: name) else {
        throw PlaybookParseError(line: line, message: "unknown key `\(name)`")
      }
      if let first = values[key] {
        throw PlaybookParseError(line: line, message: "`\(name)` is set twice (first on line \(first.line))")
      }
      guard !value.isEmpty else { throw PlaybookParseError(line: line, message: "`\(name)` has no value") }
      values[key] = HeaderValue(text: value, line: line)
    }
    return values
  }

  private static func definition(id: String, values: [Key: HeaderValue], body: String) throws -> PlaybookDefinition {
    guard let role = values[.role] else { throw PlaybookParseError(line: 1, message: "the header has no `role`") }
    guard let schedule = values[.schedule] else {
      throw PlaybookParseError(line: 1, message: "the header has no `schedule`")
    }
    return PlaybookDefinition(
      id: id,
      name: try values[.name].map { try capped($0, key: .name, at: maximumNameLength) } ?? id,
      role: try capped(role, key: .role, at: maximumRoleLength),
      targets: try values[.target].map(targets) ?? [wholeRepositoryTarget],
      schedule: try parseSchedule(schedule),
      provider: try values[.provider].map(provider) ?? .claude,
      account: try values[.account].map(account) ?? .auto,
      model: try values[.model].map(model) ?? .auditDefault,
      timeLimitMinutes: try values[.timeLimit].map(timeLimit) ?? PlaybookTunables.defaultTimeLimitMinutes,
      body: body)
  }

  // MARK: Values

  /// At most `limit` characters, and at most 4 UTF-8 bytes a character (the most a plain character
  /// takes): one character of a letter plus combining marks can be any number of bytes.
  private static func capped(_ value: HeaderValue, key: Key, at limit: Int) throws -> String {
    guard value.text.count <= limit else {
      throw PlaybookParseError(line: value.line, message: "`\(key.rawValue)` is longer than \(limit) characters")
    }
    let byteLimit = limit * maximumBytesPerCharacter
    guard value.text.utf8.count <= byteLimit else {
      throw PlaybookParseError(line: value.line, message: "`\(key.rawValue)` is larger than \(byteLimit) bytes")
    }
    return value.text
  }

  private static func targets(_ value: HeaderValue) throws -> [String] {
    try value.text.split(separator: ",", omittingEmptySubsequences: false).map { item in
      let path = item.trimmingCharacters(in: .whitespaces)
      guard !path.isEmpty else { throw PlaybookParseError(line: value.line, message: "`target` has an empty path") }
      guard !path.hasPrefix("/"), !path.hasPrefix("~") else {
        throw PlaybookParseError(line: value.line, message: "`target` path `\(path)` must be relative to the project")
      }
      guard !path.split(separator: "/").contains("..") else {
        throw PlaybookParseError(line: value.line, message: "`target` path `\(path)` must not use `..`")
      }
      return path
    }
  }

  private static func parseSchedule(_ value: HeaderValue) throws -> PlaybookSchedule {
    guard let schedule = PlaybookSchedule.parse(value.text) else {
      throw PlaybookParseError(
        line: value.line, message: "`schedule` must be \(PlaybookSchedule.allowedForms)")
    }
    return schedule
  }

  private static func provider(_ value: HeaderValue) throws -> Provider {
    guard let provider = Provider(rawValue: value.text) else {
      throw PlaybookParseError(line: value.line, message: "`provider` must be claude or codex")
    }
    return provider
  }

  private static func account(_ value: HeaderValue) throws -> PlaybookAccount {
    if value.text == PlaybookAccount.auto.headerValue { return .auto }
    guard let workspace = Workspace(rawValue: value.text) else {
      throw PlaybookParseError(line: value.line, message: "`account` must be auto, personal or work")
    }
    return .named(workspace)
  }

  /// `default`, or a plain model name: it goes on the command line as one argument, so it starts
  /// with a letter or digit and holds only letters, digits and `. _ - [ ]`.
  private static func model(_ value: HeaderValue) throws -> PlaybookModel {
    if value.text == PlaybookModel.auditDefault.headerValue { return .auditDefault }
    let scalars = value.text.unicodeScalars
    let isPlain = scalars.count <= maximumModelLength
      && scalars.first.map(isASCIIAlphanumeric) == true
      && scalars.allSatisfy { isASCIIAlphanumeric($0) || "._-[]".unicodeScalars.contains($0) }
    guard isPlain else {
      throw PlaybookParseError(
        line: value.line,
        message: "`model` must be default or a model name of letters, digits and . _ - [ ] (at most \(maximumModelLength))")
    }
    return .named(value.text)
  }

  /// `<n>m`, 5–120 (D10).
  private static func timeLimit(_ value: HeaderValue) throws -> Int {
    let digits = value.text.dropLast()
    let range = PlaybookTunables.minimumTimeLimitMinutes...PlaybookTunables.maximumTimeLimitMinutes
    guard value.text.hasSuffix("m"), !digits.isEmpty, digits.unicodeScalars.allSatisfy(isASCIIDigit),
      let minutes = Int(digits), range.contains(minutes)
    else {
      throw PlaybookParseError(
        line: value.line,
        message: "`time-limit` must be <n>m with n from \(range.lowerBound) to \(range.upperBound)")
    }
    return minutes
  }

  private static func isASCIIDigit(_ scalar: Unicode.Scalar) -> Bool { ("0"..."9").contains(scalar) }

  private static func isASCIIAlphanumeric(_ scalar: Unicode.Scalar) -> Bool {
    isASCIIDigit(scalar) || ("a"..."z").contains(scalar) || ("A"..."Z").contains(scalar)
  }
}
