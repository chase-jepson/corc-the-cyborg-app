import Foundation

/// Reads Claude's answer to the SDK control request `{"subtype":"get_usage"}` from the CLI's
/// stream-json stdout. Decodes into fixed structs only, so any field this parser does not name —
/// including anything credential-like — is dropped at decode time and never reaches a model value.
public enum ClaudeUsageParser {
  /// The request id `ClaudeUsageProbeCommand` sends; the parser only accepts its answer.
  public static let requestID = "u1"

  public static func parse(stdout: Data, requestID: String = requestID, observedAt: Date) -> ProbeOutcome {
    guard let response = controlResponse(in: stdout, requestID: requestID) else {
      return .failure(.malformed)
    }
    guard response.subtype == "success" else {
      return .failure(ParsingSupport.classifyError(response.error))
    }
    guard let payload = response.response else { return .failure(.malformed) }

    if payload.rateLimitsAvailable == false {
      // A3: signed out (or API-key only) is a SUCCESS reply with no plan — never "unsupported".
      return payload.subscriptionType == nil ? .failure(.notSignedIn) : .unsupported
    }
    guard let limits = payload.rateLimits else {
      // S0 finding 1: a failed fetch with no recent snapshot is a success with `rate_limits: null`.
      return .failure(payload.rateLimitsAvailable == true ? .usageUnreadable : .malformed)
    }
    let fiveHour = window(limits.fiveHour)
    let weekly = window(limits.sevenDay)
    // No plan-wide numbers is not "0 % used" — it would read as full headroom.
    guard fiveHour != nil || weekly != nil else { return .failure(.malformed) }
    return .reading(
      UsageReading(
        plan: payload.subscriptionType,
        fiveHour: fiveHour,
        weekly: weekly,
        perModel: perModel(limits),
        observedAt: observedAt,
        dataAsOf: ParsingSupport.isoDate(limits.sevenDayBreakdown?.asOf),
        // S0 finding 1: a failed fetch replays the last snapshot as success, minus `limits`.
        source: limits.limits == nil ? .fallbackSnapshot : .live))
  }

  /// True once stdout holds the answer to `requestID` — `ProcessProbeRunner` then closes stdin.
  public static func hasAnswer(in stdout: Data, requestID: String = requestID) -> Bool {
    controlResponse(in: stdout, requestID: requestID) != nil
  }

  private static func controlResponse(in stdout: Data, requestID: String) -> ControlResponse? {
    let decoder = JSONDecoder()
    decoder.keyDecodingStrategy = .convertFromSnakeCase
    for line in ParsingSupport.lines(of: stdout) {
      guard let envelope = try? decoder.decode(Envelope.self, from: line),
        envelope.type == "control_response", let response = envelope.response,
        response.requestId == requestID
      else { continue }
      return response
    }
    return nil
  }

  /// Every model bucket is a 7-day window (`seven_day_*`, `model_scoped` = `weekly_scoped` limits).
  static let modelBucketMinutes = 7 * 24 * 60

  private static func window(_ bucket: Bucket?) -> UsageWindow? {
    guard let bucket, let utilization = bucket.utilization else { return nil }
    return UsageWindow(usedPercent: utilization, resetsAt: ParsingSupport.isoDate(bucket.resetsAt))
  }

  /// A model bucket: always a weekly window.
  private static func modelWindow(_ bucket: Bucket?) -> UsageWindow? {
    guard let bucket, let utilization = bucket.utilization else { return nil }
    return UsageWindow(
      usedPercent: utilization, resetsAt: ParsingSupport.isoDate(bucket.resetsAt), windowMinutes: modelBucketMinutes,
      placement: .weekly)
  }

  /// Per-model weekly buckets. `model_scoped[]` is where they live today (S0 finding 4); the named
  /// `seven_day_opus` / `seven_day_sonnet` keys are null on current plans and read only if set.
  private static func perModel(_ limits: RateLimits) -> [String: UsageWindow] {
    var result: [String: UsageWindow] = [:]
    if let opus = modelWindow(limits.sevenDayOpus) { result["opus"] = opus }
    if let sonnet = modelWindow(limits.sevenDaySonnet) { result["sonnet"] = sonnet }
    for scoped in limits.modelScoped ?? [] {
      guard let name = scoped.displayName?.lowercased(), !name.isEmpty, result[name] == nil,
        let usage = modelWindow(Bucket(utilization: scoped.utilization, resetsAt: scoped.resetsAt))
      else { continue }
      result[name] = usage
    }
    return result
  }

  // MARK: Wire shapes (Claude 2.1.x `get_usage`, experimental)

  private struct Envelope: Decodable {
    let type: String?
    let response: ControlResponse?
  }

  private struct ControlResponse: Decodable {
    let subtype: String
    let requestId: String?
    let error: String?
    let response: Payload?
  }

  private struct Payload: Decodable {
    let subscriptionType: String?
    let rateLimitsAvailable: Bool?
    let rateLimits: RateLimits?
  }

  private struct RateLimits: Decodable {
    let fiveHour: Bucket?
    let sevenDay: Bucket?
    let sevenDayOpus: Bucket?
    let sevenDaySonnet: Bucket?
    let modelScoped: [ModelBucket]?
    /// Present on every live fetch; missing only on the failure fallback. Only its presence is read.
    let limits: [IgnoredEntry]?
    let sevenDayBreakdown: Breakdown?
  }

  private struct IgnoredEntry: Decodable {}

  private struct Breakdown: Decodable {
    let asOf: String?
  }

  private struct Bucket: Decodable {
    let utilization: Double?
    let resetsAt: String?
  }

  private struct ModelBucket: Decodable {
    let displayName: String?
    let utilization: Double?
    let resetsAt: String?
  }
}
