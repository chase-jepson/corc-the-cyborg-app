import Foundation

public enum ProofVerdict: String, Codable, Sendable {
  case accepted
  case acceptedWithConstraint = "accepted-with-constraint"
  case rejected
  case blocked
}

public struct ProofAssertion: Codable, Sendable, Equatable {
  public let name: String
  public let passed: Bool
  public let evidenceSHA256: String

  public init(name: String, passed: Bool, evidenceSHA256: String) {
    self.name = name
    self.passed = passed
    self.evidenceSHA256 = evidenceSHA256
  }

  public init(from decoder: Decoder) throws {
    try rejectUnknownKeys(decoder, allowed: ["name", "passed", "evidenceSHA256"])
    let container = try decoder.container(keyedBy: CodingKeys.self)
    self.init(
      name: try container.decode(String.self, forKey: .name),
      passed: try container.decode(Bool.self, forKey: .passed),
      evidenceSHA256: try container.decode(String.self, forKey: .evidenceSHA256)
    )
  }

  private enum CodingKeys: String, CodingKey {
    case name
    case passed
    case evidenceSHA256
  }
}

public struct FoundationProofResult: Codable, Sendable, Equatable {
  public let proofID: String
  public let revision: Int
  public let sourceRevision: String
  public let startedAt: Date
  public let finishedAt: Date
  public let verdict: ProofVerdict
  public let toolVersions: [String: String]
  public let requirementIDs: [String]
  public let assertions: [ProofAssertion]
  public let negativeControl: ProofAssertion
  public let constraints: [String]
  public let blockedReason: String?
  fileprivate let startedAtOrder: ProofTimestampOrder?
  fileprivate let finishedAtOrder: ProofTimestampOrder?

  public init(
    proofID: String,
    revision: Int,
    sourceRevision: String,
    startedAt: Date,
    finishedAt: Date,
    verdict: ProofVerdict,
    toolVersions: [String: String],
    requirementIDs: [String],
    assertions: [ProofAssertion],
    negativeControl: ProofAssertion,
    constraints: [String],
    blockedReason: String?
  ) throws {
    guard Self.isSupportedRevision(revision) else {
      throw ProofManifestValidationError.invalidRevision
    }
    self.init(
      proofID: proofID,
      revision: revision,
      sourceRevision: sourceRevision,
      startedAt: startedAt,
      finishedAt: finishedAt,
      verdict: verdict,
      toolVersions: toolVersions,
      requirementIDs: requirementIDs,
      assertions: assertions,
      negativeControl: negativeControl,
      constraints: constraints,
      blockedReason: blockedReason,
      startedAtOrder: nil,
      finishedAtOrder: nil
    )
  }

  init(
    uncheckedProofID proofID: String,
    revision: Int,
    sourceRevision: String,
    startedAt: Date,
    finishedAt: Date,
    verdict: ProofVerdict,
    toolVersions: [String: String],
    requirementIDs: [String],
    assertions: [ProofAssertion],
    negativeControl: ProofAssertion,
    constraints: [String],
    blockedReason: String?
  ) {
    self.init(
      proofID: proofID,
      revision: revision,
      sourceRevision: sourceRevision,
      startedAt: startedAt,
      finishedAt: finishedAt,
      verdict: verdict,
      toolVersions: toolVersions,
      requirementIDs: requirementIDs,
      assertions: assertions,
      negativeControl: negativeControl,
      constraints: constraints,
      blockedReason: blockedReason,
      startedAtOrder: nil,
      finishedAtOrder: nil
    )
  }

  private init(
    proofID: String,
    revision: Int,
    sourceRevision: String,
    startedAt: Date,
    finishedAt: Date,
    verdict: ProofVerdict,
    toolVersions: [String: String],
    requirementIDs: [String],
    assertions: [ProofAssertion],
    negativeControl: ProofAssertion,
    constraints: [String],
    blockedReason: String?,
    startedAtOrder: ProofTimestampOrder?,
    finishedAtOrder: ProofTimestampOrder?
  ) {
    self.proofID = proofID
    self.revision = revision
    self.sourceRevision = sourceRevision
    self.startedAt = startedAt
    self.finishedAt = finishedAt
    self.verdict = verdict
    self.toolVersions = toolVersions
    self.requirementIDs = requirementIDs
    self.assertions = assertions
    self.negativeControl = negativeControl
    self.constraints = constraints
    self.blockedReason = blockedReason
    self.startedAtOrder = startedAtOrder
    self.finishedAtOrder = finishedAtOrder
  }

  public init(from decoder: Decoder) throws {
    try rejectUnknownKeys(
      decoder,
      allowed: [
        "proofID", "revision", "sourceRevision", "startedAt", "finishedAt", "verdict",
        "toolVersions", "requirementIDs", "assertions", "negativeControl", "constraints",
        "blockedReason",
      ]
    )
    let container = try decoder.container(keyedBy: CodingKeys.self)
    let startedAt = try decodeProofTimestamp(from: container, forKey: .startedAt)
    let finishedAt = try decodeProofTimestamp(from: container, forKey: .finishedAt)
    let revisionText = try container.decode(String.self, forKey: .revision)
    guard let revision = Self.decodeRevision(revisionText) else {
      throw DecodingError.dataCorruptedError(
        forKey: .revision,
        in: container,
        debugDescription: "Expected a canonical proof revision."
      )
    }
    self.init(
      proofID: try container.decode(String.self, forKey: .proofID),
      revision: revision,
      sourceRevision: try container.decode(String.self, forKey: .sourceRevision),
      startedAt: startedAt.date,
      finishedAt: finishedAt.date,
      verdict: try container.decode(ProofVerdict.self, forKey: .verdict),
      toolVersions: try container.decode([String: String].self, forKey: .toolVersions),
      requirementIDs: try container.decode([String].self, forKey: .requirementIDs),
      assertions: try container.decode([ProofAssertion].self, forKey: .assertions),
      negativeControl: try container.decode(ProofAssertion.self, forKey: .negativeControl),
      constraints: try container.decode([String].self, forKey: .constraints),
      blockedReason: try container.decodeIfPresent(String.self, forKey: .blockedReason),
      startedAtOrder: startedAt.order,
      finishedAtOrder: finishedAt.order
    )
  }

  public func encode(to encoder: Encoder) throws {
    guard Self.isSupportedRevision(revision) else {
      throw EncodingError.invalidValue(
        revision,
        EncodingError.Context(
          codingPath: encoder.codingPath + [CodingKeys.revision],
          debugDescription: "Proof revision is outside the supported range."
        )
      )
    }
    var container = encoder.container(keyedBy: CodingKeys.self)
    try container.encode(proofID, forKey: .proofID)
    try container.encode(String(revision), forKey: .revision)
    try container.encode(sourceRevision, forKey: .sourceRevision)
    try container.encode(startedAt, forKey: .startedAt)
    try container.encode(finishedAt, forKey: .finishedAt)
    try container.encode(verdict, forKey: .verdict)
    try container.encode(toolVersions, forKey: .toolVersions)
    try container.encode(requirementIDs, forKey: .requirementIDs)
    try container.encode(assertions, forKey: .assertions)
    try container.encode(negativeControl, forKey: .negativeControl)
    try container.encode(constraints, forKey: .constraints)
    try container.encodeIfPresent(blockedReason, forKey: .blockedReason)
  }

  public static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.proofID == rhs.proofID
      && lhs.revision == rhs.revision
      && lhs.sourceRevision == rhs.sourceRevision
      && lhs.startedAt == rhs.startedAt
      && lhs.finishedAt == rhs.finishedAt
      && lhs.verdict == rhs.verdict
      && lhs.toolVersions == rhs.toolVersions
      && lhs.requirementIDs == rhs.requirementIDs
      && lhs.assertions == rhs.assertions
      && lhs.negativeControl == rhs.negativeControl
      && lhs.constraints == rhs.constraints
      && lhs.blockedReason == rhs.blockedReason
  }

  private enum CodingKeys: String, CodingKey {
    case proofID
    case revision
    case sourceRevision
    case startedAt
    case finishedAt
    case verdict
    case toolVersions
    case requirementIDs
    case assertions
    case negativeControl
    case constraints
    case blockedReason
  }

  fileprivate static func isSupportedRevision(_ revision: Int) -> Bool {
    (1...999_999_999_999_999).contains(revision)
  }

  private static func decodeRevision(_ text: String) -> Int? {
    let scalars = text.unicodeScalars
    guard (1...15).contains(scalars.count),
      let first = scalars.first,
      (0x0031...0x0039).contains(first.value),
      scalars.dropFirst().allSatisfy({ (0x0030...0x0039).contains($0.value) }),
      let revision = Int(text),
      isSupportedRevision(revision)
    else {
      return nil
    }
    return revision
  }
}

public struct FoundationProofManifest: Codable, Sendable, Equatable {
  public let result: FoundationProofResult
  public let artifactHashes: [String: String]

  public init(result: FoundationProofResult, artifactHashes: [String: String]) throws {
    self.result = result
    self.artifactHashes = artifactHashes
    try validate()
  }

  init(uncheckedResult: FoundationProofResult, artifactHashes: [String: String]) {
    self.result = uncheckedResult
    self.artifactHashes = artifactHashes
  }

  public init(from decoder: Decoder) throws {
    try rejectUnknownKeys(decoder, allowed: ["result", "artifactHashes"])
    let container = try decoder.container(keyedBy: CodingKeys.self)
    try self.init(
      result: container.decode(FoundationProofResult.self, forKey: .result),
      artifactHashes: container.decode([String: String].self, forKey: .artifactHashes)
    )
  }

  public func validate() throws {
    if result.assertions.isEmpty,
      result.verdict == .accepted || result.verdict == .acceptedWithConstraint
    {
      throw ProofManifestValidationError.acceptedProofHasNoAssertions
    }
    guard Self.isCanonicalText(result.proofID) else {
      throw ProofManifestValidationError.invalidProofID
    }
    guard FoundationProofResult.isSupportedRevision(result.revision) else {
      throw ProofManifestValidationError.invalidRevision
    }
    guard Self.isLowercaseSHA256OrGitRevision(result.sourceRevision, minimumLength: 40) else {
      throw ProofManifestValidationError.invalidSourceRevision
    }
    let timestampsAreNondecreasing: Bool
    if let startedAtOrder = result.startedAtOrder,
      let finishedAtOrder = result.finishedAtOrder
    {
      timestampsAreNondecreasing = finishedAtOrder >= startedAtOrder
    } else {
      timestampsAreNondecreasing = result.finishedAt >= result.startedAt
    }
    guard timestampsAreNondecreasing else {
      throw ProofManifestValidationError.finishedBeforeStarted
    }
    guard !result.toolVersions.isEmpty,
      result.toolVersions.allSatisfy({
        Self.isCanonicalText($0.key) && Self.isCanonicalText($0.value)
      })
    else {
      throw ProofManifestValidationError.invalidToolVersions
    }
    guard Self.areUniqueTrimmedNonEmpty(result.requirementIDs) else {
      throw ProofManifestValidationError.invalidRequirementIDs
    }
    guard !result.assertions.isEmpty,
      result.assertions.allSatisfy(Self.isValidAssertion)
    else {
      throw ProofManifestValidationError.invalidAssertion
    }
    guard Self.isValidAssertion(result.negativeControl) else {
      throw ProofManifestValidationError.invalidNegativeControl
    }
    guard Self.areUniqueTrimmedNonEmpty(result.constraints, allowsEmpty: true) else {
      throw ProofManifestValidationError.invalidConstraints
    }
    guard !artifactHashes.isEmpty,
      artifactHashes.allSatisfy({ Self.isCanonicalText($0.key) && Self.isSHA256($0.value) })
    else {
      throw ProofManifestValidationError.invalidArtifactHashes
    }

    switch result.verdict {
    case .accepted, .acceptedWithConstraint:
      guard !result.assertions.isEmpty else {
        throw ProofManifestValidationError.acceptedProofHasNoAssertions
      }
      guard result.assertions.allSatisfy(\.passed) else {
        throw ProofManifestValidationError.acceptedProofHasFailedAssertion
      }
      guard result.negativeControl.passed else {
        throw ProofManifestValidationError.acceptedProofHasFailedNegativeControl
      }
      if result.verdict == .acceptedWithConstraint, result.constraints.isEmpty {
        throw ProofManifestValidationError.acceptedProofHasNoConstraint
      }
    case .blocked:
      guard let blockedReason = result.blockedReason,
        Self.isCanonicalText(blockedReason)
      else {
        throw ProofManifestValidationError.blockedProofHasNoReason
      }
    case .rejected:
      break
    }

    if result.verdict != .blocked, result.blockedReason != nil {
      throw ProofManifestValidationError.nonBlockedProofHasBlockedReason
    }
  }

  private enum CodingKeys: String, CodingKey {
    case result
    case artifactHashes
  }

  private static func isCanonicalText(_ value: String) -> Bool {
    let scalars = value.unicodeScalars
    guard let first = scalars.first, let last = scalars.last,
      !isBoundaryWhiteSpace(first), !isBoundaryWhiteSpace(last)
    else {
      return false
    }
    return !scalars.contains(where: isLineTerminator)
  }

  private static func areUniqueTrimmedNonEmpty(_ values: [String], allowsEmpty: Bool = false)
    -> Bool
  {
    (allowsEmpty || !values.isEmpty) && values.allSatisfy(isCanonicalText)
      && Set(values).count == values.count
  }

  private static func isValidAssertion(_ assertion: ProofAssertion) -> Bool {
    isCanonicalText(assertion.name) && isSHA256(assertion.evidenceSHA256)
  }

  private static func isSHA256(_ value: String) -> Bool {
    let scalars = value.unicodeScalars
    return scalars.count == 64 && scalars.allSatisfy(isLowercaseHexadecimal)
  }

  private static func isLowercaseSHA256OrGitRevision(_ value: String, minimumLength: Int) -> Bool {
    let scalars = value.unicodeScalars
    return scalars.count >= minimumLength && scalars.count <= 64
      && scalars.allSatisfy(isLowercaseHexadecimal)
  }

  private static func isBoundaryWhiteSpace(_ scalar: UnicodeScalar) -> Bool {
    switch scalar.value {
    case 0x0009...0x000D, 0x0020, 0x0085, 0x00A0, 0x1680, 0x2000...0x200A,
      0x2028, 0x2029, 0x202F, 0x205F, 0x3000:
      return true
    default:
      return false
    }
  }

  private static func isLineTerminator(_ scalar: UnicodeScalar) -> Bool {
    switch scalar.value {
    case 0x000A...0x000D, 0x0085, 0x2028, 0x2029:
      return true
    default:
      return false
    }
  }

  private static func isLowercaseHexadecimal(_ scalar: UnicodeScalar) -> Bool {
    (0x0030...0x0039).contains(scalar.value) || (0x0061...0x0066).contains(scalar.value)
  }
}

private struct AnyProofManifestCodingKey: CodingKey {
  let stringValue: String
  let intValue: Int?

  init?(stringValue: String) {
    self.stringValue = stringValue
    self.intValue = nil
  }

  init?(intValue: Int) {
    self.stringValue = String(intValue)
    self.intValue = intValue
  }
}

private func rejectUnknownKeys(_ decoder: Decoder, allowed: Set<String>) throws {
  let container = try decoder.container(keyedBy: AnyProofManifestCodingKey.self)
  guard container.allKeys.allSatisfy({ allowed.contains($0.stringValue) }) else {
    throw ProofManifestDecodingError.unknownKey
  }
}

private func decodeProofTimestamp<Key: CodingKey>(
  from container: KeyedDecodingContainer<Key>,
  forKey key: Key
) throws -> (date: Date, order: ProofTimestampOrder) {
  let value = try container.decode(String.self, forKey: key)
  guard isValidProofDateTime(value),
    let order = ProofTimestampOrder(value)
  else {
    throw DecodingError.dataCorruptedError(
      forKey: key,
      in: container,
      debugDescription: "Expected a non-leap-second ISO-8601 timestamp."
    )
  }
  return (order.lossyDate, order)
}

private struct ProofTimestampOrder: Comparable, Sendable {
  let wholeSecond: Int64
  let fractionalDigits: String

  init?(_ value: String) {
    let datePattern = #"^([0-9]{4})-([0-9]{2})-([0-9]{2})T"#
    let timePattern = #"([0-9]{2}):([0-9]{2}):([0-9]{2})"#
    let fractionAndZonePattern = #"(?:\.([0-9]+))?(Z|[+-][0-9]{2}:[0-9]{2})(?![\s\S])"#
    let pattern = datePattern + timePattern + fractionAndZonePattern
    guard let expression = try? NSRegularExpression(pattern: pattern),
      let match = expression.firstMatch(
        in: value,
        range: NSRange(value.startIndex..., in: value)
      ),
      let year = Self.integer(1, from: match, in: value),
      let month = Self.integer(2, from: match, in: value),
      let day = Self.integer(3, from: match, in: value),
      let hour = Self.integer(4, from: match, in: value),
      let minute = Self.integer(5, from: match, in: value),
      let second = Self.integer(6, from: match, in: value),
      let zoneRange = Range(match.range(at: 8), in: value)
    else {
      return nil
    }

    let localSecond = Self.integralSecond(
      year: year,
      month: month,
      day: day,
      hour: hour,
      minute: minute,
      second: second
    )

    let zone = String(value[zoneRange])
    let offsetSeconds: Int64
    if zone == "Z" {
      offsetSeconds = 0
    } else {
      guard let hours = Int64(zone.dropFirst().prefix(2)),
        let minutes = Int64(zone.suffix(2))
      else {
        return nil
      }
      let magnitude = hours * 3_600 + minutes * 60
      offsetSeconds = zone.first == "+" ? magnitude : -magnitude
    }

    wholeSecond = localSecond - offsetSeconds
    if let fractionRange = Range(match.range(at: 7), in: value) {
      fractionalDigits = String(value[fractionRange])
    } else {
      fractionalDigits = ""
    }
  }

  var lossyDate: Date {
    let boundedDigits = String(fractionalDigits.prefix(9)).padding(
      toLength: 9,
      withPad: "0",
      startingAt: 0
    )
    let fractionalSecond = Double(Int(boundedDigits) ?? 0) / 1_000_000_000
    return Date(timeIntervalSince1970: Double(wholeSecond) + fractionalSecond)
  }

  static func < (lhs: Self, rhs: Self) -> Bool {
    guard lhs.wholeSecond == rhs.wholeSecond else {
      return lhs.wholeSecond < rhs.wholeSecond
    }
    let width = max(lhs.fractionalDigits.count, rhs.fractionalDigits.count)
    let left = lhs.fractionalDigits.padding(
      toLength: width,
      withPad: "0",
      startingAt: 0
    )
    let right = rhs.fractionalDigits.padding(
      toLength: width,
      withPad: "0",
      startingAt: 0
    )
    return left < right
  }

  static func == (lhs: Self, rhs: Self) -> Bool {
    !(lhs < rhs) && !(rhs < lhs)
  }

  private static func integer(
    _ capture: Int,
    from match: NSTextCheckingResult,
    in value: String
  ) -> Int64? {
    guard let range = Range(match.range(at: capture), in: value) else { return nil }
    return Int64(value[range])
  }

  private static func integralSecond(
    year: Int64,
    month: Int64,
    day: Int64,
    hour: Int64,
    minute: Int64,
    second: Int64
  ) -> Int64 {
    let priorYear = year - 1
    let daysBeforeYear =
      priorYear * 365 + priorYear / 4 - priorYear / 100 + priorYear / 400
    let cumulativeMonthDays: [Int64] = [
      0, 31, 59, 90, 120, 151, 181, 212, 243, 273, 304, 334,
    ]
    let leapDay: Int64 = month > 2 && isLeapYear(year) ? 1 : 0
    let daysThroughPriorMonth = cumulativeMonthDays[Int(month - 1)] + leapDay
    let absoluteDay = daysBeforeYear + daysThroughPriorMonth + (day - 1)
    let unixEpochPriorYear: Int64 = 1_969
    let unixEpochDay =
      unixEpochPriorYear * 365 + unixEpochPriorYear / 4 - unixEpochPriorYear / 100
      + unixEpochPriorYear / 400
    return (absoluteDay - unixEpochDay) * 86_400 + hour * 3_600 + minute * 60 + second
  }

  private static func isLeapYear(_ year: Int64) -> Bool {
    (year % 4 == 0 && year % 100 != 0) || year % 400 == 0
  }
}

private func isValidProofDateTime(_ value: String) -> Bool {
  let pattern =
    "^([0-9]{4})-([0-9]{2})-([0-9]{2})T([0-9]{2}):([0-9]{2}):([0-9]{2})(\\.[0-9]+)?(Z|[+-][0-9]{2}:[0-9]{2})(?![\\s\\S])"
  guard let expression = try? NSRegularExpression(pattern: pattern),
    let match = expression.firstMatch(
      in: value,
      range: NSRange(value.startIndex..., in: value)
    ),
    match.range == NSRange(value.startIndex..., in: value)
  else {
    return false
  }

  func integer(_ capture: Int) -> Int? {
    guard let range = Range(match.range(at: capture), in: value) else { return nil }
    return Int(value[range])
  }
  guard let year = integer(1), let month = integer(2), let day = integer(3),
    let hour = integer(4), let minute = integer(5), let second = integer(6),
    (1...9_999).contains(year),
    (1...12).contains(month),
    (0...23).contains(hour),
    (0...59).contains(minute),
    (0...59).contains(second),
    (1...maximumDay(year: year, month: month)).contains(day),
    let zoneRange = Range(match.range(at: 8), in: value)
  else {
    return false
  }

  let zone = String(value[zoneRange])
  guard zone != "Z" else { return true }
  let offsetHour = Int(zone.dropFirst().prefix(2))
  let offsetMinute = Int(zone.suffix(2))
  return offsetHour.map { (0...23).contains($0) } == true
    && offsetMinute.map { (0...59).contains($0) } == true
}

private func maximumDay(year: Int, month: Int) -> Int {
  switch month {
  case 1, 3, 5, 7, 8, 10, 12:
    return 31
  case 4, 6, 9, 11:
    return 30
  case 2:
    return ((year % 4 == 0 && year % 100 != 0) || year % 400 == 0) ? 29 : 28
  default:
    return 0
  }
}

private enum ProofManifestDecodingError: Error {
  case unknownKey
}

public enum ProofManifestValidationError: Error, Equatable, Sendable {
  case acceptedProofHasNoAssertions
  case acceptedProofHasFailedAssertion
  case acceptedProofHasFailedNegativeControl
  case acceptedProofHasNoConstraint
  case blockedProofHasNoReason
  case nonBlockedProofHasBlockedReason
  case finishedBeforeStarted
  case invalidProofID
  case invalidRevision
  case invalidSourceRevision
  case invalidToolVersions
  case invalidRequirementIDs
  case invalidAssertion
  case invalidNegativeControl
  case invalidConstraints
  case invalidArtifactHashes
}
