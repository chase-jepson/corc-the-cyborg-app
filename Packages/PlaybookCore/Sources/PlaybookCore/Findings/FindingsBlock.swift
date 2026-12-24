import Foundation

public enum FindingSeverity: String, Codable, Sendable, CaseIterable {
  case high, medium, low
}

/// What the agent says about a finding: still there, or checked and fixed.
public enum FindingStatus: String, Codable, Sendable {
  case open, resolved
}

/// One entry of the agent's `playbook-findings` block (plan §3.6). `id` is an id from the open list
/// the prompt gave, or nil for a finding the agent believes is new.
public struct ReportedFinding: Equatable, Hashable, Sendable {
  public let id: String?
  public let status: FindingStatus
  public let severity: FindingSeverity
  public let title: String
  public let location: String
  public let detail: String
  /// The agent sent an id that is not `F-` and 1–18 digits. `id` is then nil, the raw id is dropped
  /// (it is never echoed), and the finding is New.
  public let hasUnusableID: Bool

  public init(
    id: String?, status: FindingStatus, severity: FindingSeverity, title: String, location: String, detail: String,
    hasUnusableID: Bool = false
  ) {
    self.id = id
    self.status = status
    self.severity = severity
    self.title = title
    self.location = location
    self.detail = detail
    self.hasUnusableID = hasUnusableID
  }
}

public enum FindingsBlockResult: Equatable, Sendable {
  /// `warnings` name what was read but not used: fields a finding had that Corc does not know.
  case readable([ReportedFinding], warnings: [String])
  /// The run's outcome is `findingsUnreadable`: the report is saved, the ledger is untouched, and
  /// Corc never says "no new findings".
  case unreadable(String)
}

/// Reads the findings out of an agent's report (plan §3.7): the LAST fenced block tagged
/// `playbook-findings` (an earlier one can be an echo of the format), strict JSON, strict schema. A
/// field a finding has beyond the six Corc uses is ignored with a warning (orchestrator's call,
/// 2026-10-01); the six stay strictly typed, and the block's own keys stay exact.
public enum FindingsBlock {
  public static let tag = "playbook-findings"
  public static let version = 1
  public static let maximumFindings = 200
  /// Caps in UTF-8 bytes, not characters: open findings go back into every later prompt, and one
  /// character (a letter plus combining marks) can be any number of bytes.
  public static let maximumTitleBytes = 200
  public static let maximumLocationBytes = 300
  public static let maximumDetailBytes = 4_000
  /// The ignored-field warning names at most this many fields, each cut to `ignoredNameScalars`.
  static let ignoredNamesShown = 10
  static let ignoredNameScalars = 40

  public static func parse(report: String) -> FindingsBlockResult {
    let json: String
    switch lastBlock(in: report) {
    case .none: return .unreadable("The report has no \(tag) block.")
    case .unclosed: return .unreadable("The last \(tag) block is not closed.")
    case .found(let text, _): json = text
    }
    guard StrictJSON.isValid(json) else { return .unreadable("The \(tag) block is not valid JSON.") }
    let envelope: Envelope
    do {
      envelope = try JSONDecoder().decode(Envelope.self, from: Data(json.utf8))
    } catch let error as SchemaError {
      return .unreadable(error.message)
    } catch {
      return .unreadable("The \(tag) block does not have the agreed shape.")
    }
    guard envelope.findings.count <= maximumFindings else {
      return .unreadable("The \(tag) block has more than \(maximumFindings) findings.")
    }
    return collapsingDuplicates(envelope.findings, warnings: ignoredFieldsWarning(envelope.ignoredKeys))
  }

  /// One warning naming the fields Corc ignored, or none. Names are agent text: at most
  /// `ignoredNamesShown`, each cut short, line-breaking and format characters dropped.
  private static func ignoredFieldsWarning(_ keys: Set<String>) -> [String] {
    guard !keys.isEmpty else { return [] }
    let names = keys.sorted().prefix(ignoredNamesShown).map(shortName).joined(separator: ", ")
    let more = keys.count > ignoredNamesShown ? " and \(keys.count - ignoredNamesShown) more" : ""
    return ["Findings had fields Corc does not use, so they were ignored: \(names)\(more)."]
  }

  private static func shortName(_ key: String) -> String {
    PlainText.cleaned(key, limit: ignoredNameScalars)
  }

  // MARK: The block

  private enum Block {
    case none
    case unclosed
    /// The block's text, and the raw report from its opening fence line through its closing one.
    case found(String, lines: Range<String.Index>)
  }

  /// Where the block `parse` reads sits in `report`: its opening fence line through its closing one,
  /// found with the same line ends and fence rules. nil when `parse` finds none, or the last one is
  /// not closed. The report view hides exactly this block (`PlaybookReportText`).
  static func lastBlockLines(in report: String) -> Range<String.Index>? {
    guard case .found(_, let lines) = lastBlock(in: report) else { return nil }
    return lines
  }

  /// The last block whose opening fence is three or more backticks and the tag. An unclosed last
  /// block is unreadable: falling back to an earlier block could read the format's echo.
  private static func lastBlock(in report: String) -> Block {
    // Line ends are LF, CR and CRLF only (CommonMark). `isNewline` would also cut at U+2028 inside a
    // JSON string and make a readable block invalid.
    let lines = report.split(omittingEmptySubsequences: false) { $0 == "\n" || $0 == "\r\n" || $0 == "\r" }
    var result = Block.none
    var index = lines.startIndex
    while index < lines.endIndex {
      guard let fence = openingFence(lines[index]) else {
        index += 1
        continue
      }
      guard let close = lines[(index + 1)...].firstIndex(where: { isClosingFence($0, length: fence) }) else {
        return .unclosed
      }
      result = .found(
        lines[(index + 1)..<close].joined(separator: "\n"), lines: lines[index].startIndex..<lines[close].endIndex)
      index = close + 1
    }
    return result
  }

  /// The opening fence's backtick count, when `line` opens a findings block.
  private static func openingFence(_ line: Substring) -> Int? {
    let trimmed = line.drop { $0 == " " }
    guard line.count - trimmed.count <= 3 else { return nil }
    let ticks = trimmed.prefix { $0 == "`" }.count
    guard ticks >= 3, trimmed.dropFirst(ticks).trimmingCharacters(in: .whitespaces) == tag else { return nil }
    return ticks
  }

  private static func isClosingFence(_ line: Substring, length: Int) -> Bool {
    let trimmed = line.trimmingCharacters(in: .whitespaces)
    return trimmed.count >= length && trimmed.allSatisfy { $0 == "`" }
  }

  // MARK: Duplicates

  /// Identical entries collapse to the first; two entries with one id and different content make
  /// the block unreadable (plan §3.7, A11).
  private static func collapsingDuplicates(_ findings: [ReportedFinding], warnings: [String]) -> FindingsBlockResult {
    var seen = Set<ReportedFinding>()
    var byID: [String: ReportedFinding] = [:]
    var unique: [ReportedFinding] = []
    for finding in findings where !seen.contains(finding) {
      if let id = finding.id {
        guard byID[id] == nil else {
          return .unreadable("\(id) is reported twice with different content.")
        }
        byID[id] = finding
      }
      seen.insert(finding)
      unique.append(finding)
    }
    return .readable(unique, warnings: warnings)
  }

  // MARK: Strict schema

  private struct SchemaError: Error {
    let message: String
  }

  private struct AnyKey: CodingKey {
    let stringValue: String
    let intValue: Int?

    init(stringValue: String) {
      self.stringValue = stringValue
      intValue = nil
    }

    init?(intValue: Int) {
      stringValue = String(intValue)
      self.intValue = intValue
    }
  }

  /// Every key present. Other keys are refused, or returned as ignored when `allowsOtherKeys`.
  private static func container(
    _ decoder: Decoder, keys: [String], what: String, allowsOtherKeys: Bool = false
  ) throws -> (KeyedDecodingContainer<AnyKey>, ignored: Set<String>) {
    let container = try decoder.container(keyedBy: AnyKey.self)
    let found = Set(container.allKeys.map(\.stringValue))
    let others = found.subtracting(keys)
    if !allowsOtherKeys, let extra = others.sorted().first {
      // The key is agent text of any length: repeat a short, cleaned part of it.
      let shown = PlainText.cleaned(extra, limit: FindingsBlock.ignoredNameScalars)
      throw SchemaError(message: "\(what) has an unknown key `\(shown)`.")
    }
    if let missing = keys.first(where: { !found.contains($0) }) {
      throw SchemaError(message: "\(what) has no `\(missing)`.")
    }
    return (container, others)
  }

  private struct Envelope: Decodable {
    let findings: [ReportedFinding]
    let ignoredKeys: Set<String>

    init(from decoder: Decoder) throws {
      let (container, _) = try FindingsBlock.container(
        decoder, keys: ["version", "findings"], what: "The \(FindingsBlock.tag) block")
      guard (try? container.decode(Int.self, forKey: AnyKey(stringValue: "version"))) == FindingsBlock.version else {
        throw SchemaError(message: "The \(FindingsBlock.tag) block is not version \(FindingsBlock.version).")
      }
      let entries = try container.decode([Entry].self, forKey: AnyKey(stringValue: "findings"))
      findings = entries.map(\.finding)
      ignoredKeys = entries.reduce(into: Set<String>()) { $0.formUnion($1.ignoredKeys) }
    }
  }

  private struct Entry: Decodable {
    let finding: ReportedFinding
    let ignoredKeys: Set<String>

    init(from decoder: Decoder) throws {
      let number = (decoder.codingPath.last?.intValue).map { $0 + 1 } ?? 0
      let what = "Finding \(number)"
      let (container, ignored) = try FindingsBlock.container(
        decoder, keys: ["id", "status", "severity", "title", "location", "detail"], what: what, allowsOtherKeys: true)
      ignoredKeys = ignored
      func string(_ key: String) throws -> String {
        guard let value = try? container.decode(String.self, forKey: AnyKey(stringValue: key)) else {
          throw SchemaError(message: "\(what): `\(key)` is not text.")
        }
        return value
      }
      func capped(_ key: String, _ limit: Int) throws -> String {
        let value = try string(key)
        guard value.utf8.count <= limit else {
          throw SchemaError(message: "\(what): `\(key)` is larger than \(limit) bytes.")
        }
        return value
      }
      let idKey = AnyKey(stringValue: "id")
      let rawID = try container.decodeNil(forKey: idKey) ? nil : try string("id")
      let id = rawID.flatMap { FindingsLedger.isWellFormedID($0) ? $0 : nil }
      guard let status = FindingStatus(rawValue: try string("status")) else {
        throw SchemaError(message: "\(what): `status` must be open or resolved.")
      }
      guard let severity = FindingSeverity(rawValue: try string("severity")) else {
        throw SchemaError(message: "\(what): `severity` must be high, medium or low.")
      }
      let title = try capped("title", FindingsBlock.maximumTitleBytes)
      guard !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
        throw SchemaError(message: "\(what): `title` is empty.")
      }
      finding = ReportedFinding(
        id: id, status: status, severity: severity, title: title,
        location: try capped("location", FindingsBlock.maximumLocationBytes),
        detail: try capped("detail", FindingsBlock.maximumDetailBytes), hasUnusableID: rawID != nil && id == nil)
    }
  }
}
