import Foundation

/// The passive Codex fallback: the newest `token_count` event in a rollout file under
/// `<CODEX_HOME>/sessions`. No process, no network. The reading is dated by the EVENT's own
/// timestamp and marked `.rollout`, so the freshness classifier never calls it `fresh` (A6).
public enum CodexRolloutParser {
  /// nil when no event carries rate limits and a timestamp — an undatable reading is never used.
  public static func newestReading(in rollout: Data) -> UsageReading? {
    let decoder = JSONDecoder()
    decoder.keyDecodingStrategy = .convertFromSnakeCase
    for line in ParsingSupport.lines(of: rollout).reversed() {
      guard let event = try? decoder.decode(Event.self, from: line),
        event.type == "event_msg", event.payload?.type == "token_count",
        let limits = event.payload?.rateLimits,
        let timestamp = ParsingSupport.isoDate(event.timestamp)
      else { continue }
      let placed = CodexWindowPlacement.place(primary: report(limits.primary), secondary: report(limits.secondary))
      guard placed.fiveHour != nil || placed.weekly != nil else { continue }
      return UsageReading(
        plan: limits.planType, fiveHour: placed.fiveHour, weekly: placed.weekly,
        observedAt: timestamp, source: .rollout)
    }
    return nil
  }

  private static func report(_ window: Window?) -> CodexWindowReport? {
    guard let window, let used = window.usedPercent else { return nil }
    return CodexWindowReport(
      usedPercent: used, windowMinutes: window.windowMinutes, resetsAt: ParsingSupport.unixDate(window.resetsAt))
  }

  // MARK: Wire shapes (rollout JSONL, snake_case)

  private struct Event: Decodable {
    let timestamp: String?
    let type: String?
    let payload: Payload?
  }

  private struct Payload: Decodable {
    let type: String?
    let rateLimits: Limits?
  }

  private struct Limits: Decodable {
    let primary: Window?
    let secondary: Window?
    let planType: String?
  }

  private struct Window: Decodable {
    let usedPercent: Double?
    let windowMinutes: Int?
    let resetsAt: Double?
  }
}
