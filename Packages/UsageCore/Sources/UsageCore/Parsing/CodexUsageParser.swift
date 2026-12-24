import Foundation

/// A Codex rate-limit window before it is placed as 5-hour or weekly.
struct CodexWindowReport: Equatable {
  let usedPercent: Double
  let windowMinutes: Int?
  let resetsAt: Date?

  var usageWindow: UsageWindow {
    UsageWindow(usedPercent: usedPercent, resetsAt: resetsAt, windowMinutes: windowMinutes)
  }
}

/// Places Codex's primary/secondary windows by their reported length, not their slot: a Pro plan
/// reports only a weekly PRIMARY window (`secondary: null`), which must not read as a 5-hour window.
enum CodexWindowPlacement {
  /// Windows up to a day long count as the short (5-hour) window; longer ones as weekly.
  static let shortWindowMaxMinutes = 24 * 60

  static func place(primary: CodexWindowReport?, secondary: CodexWindowReport?)
    -> (fiveHour: UsageWindow?, weekly: UsageWindow?)
  {
    var fiveHour: UsageWindow?
    var weekly: UsageWindow?
    // Slot order is only the fallback when a window does not report its length.
    for (report, slotIsShort) in [(primary, true), (secondary, false)] {
      guard let report else { continue }
      let isShort = report.windowMinutes.map { $0 <= shortWindowMaxMinutes } ?? slotIsShort
      if isShort, fiveHour == nil {
        fiveHour = report.usageWindow
      } else if !isShort, weekly == nil {
        weekly = report.usageWindow
      }
    }
    return (fiveHour, weekly)
  }
}

/// Reads Codex's answer to JSON-RPC `account/rateLimits/read` from `codex app-server --stdio`
/// stdout (A6). Fixed structs only, like `ClaudeUsageParser`.
public enum CodexUsageParser {
  /// The JSON-RPC id `CodexUsageProbeCommand` gives the rate-limits request.
  public static let requestID = 2

  public static func parse(stdout: Data, requestID: Int = requestID, observedAt: Date) -> ProbeOutcome {
    guard let message = answer(in: stdout, requestID: requestID) else { return .failure(.malformed) }
    if let error = message.error { return .failure(ParsingSupport.classifyError(error.message)) }
    guard let snapshot = message.result?.rateLimits else { return .failure(.malformed) }

    let placed = CodexWindowPlacement.place(
      primary: report(snapshot.primary), secondary: report(snapshot.secondary))
    // No windows is not "0 % used" — it would read as full headroom.
    guard placed.fiveHour != nil || placed.weekly != nil else { return .failure(.malformed) }
    return .reading(
      UsageReading(
        plan: snapshot.planType,
        fiveHour: placed.fiveHour,
        weekly: placed.weekly,
        perModel: perModel(message.result?.rateLimitsByLimitId, mainLimitID: snapshot.limitId),
        observedAt: observedAt,
        source: .live))
  }

  /// True once stdout holds the answer (result or error) to `requestID`.
  public static func hasAnswer(in stdout: Data, requestID: Int = requestID) -> Bool {
    answer(in: stdout, requestID: requestID) != nil
  }

  private static func answer(in stdout: Data, requestID: Int) -> RPCMessage? {
    let decoder = JSONDecoder()
    for line in ParsingSupport.lines(of: stdout) {
      guard let message = try? decoder.decode(RPCMessage.self, from: line), message.id == requestID,
        message.result != nil || message.error != nil
      else { continue }
      return message
    }
    return nil
  }

  private static func report(_ window: Window?) -> CodexWindowReport? {
    guard let window, let used = window.usedPercent else { return nil }
    return CodexWindowReport(
      usedPercent: used, windowMinutes: window.windowDurationMins,
      resetsAt: ParsingSupport.unixDate(window.resetsAt))
  }

  /// Model-scoped limits (e.g. Codex Spark), keyed by lowercased limit name. The plan-wide limit is
  /// skipped. Each model's bucket is its FULLER window, with that window's own length and placement:
  /// the one that binds. Spark at 5h 100 % and weekly 20 % is "Spark 5h 100 %", never 80 % room. A tie
  /// keeps weekly. The placement tells the two windows apart even when neither reports a length.
  private static func perModel(_ byLimitID: [String: Snapshot]?, mainLimitID: String?) -> [String: UsageWindow] {
    var result: [String: UsageWindow] = [:]
    for (limitID, snapshot) in byLimitID ?? [:] where limitID != (mainLimitID ?? "codex") {
      let placed = CodexWindowPlacement.place(
        primary: report(snapshot.primary), secondary: report(snapshot.secondary))
      guard let window = fuller(placed.weekly?.placed(.weekly), placed.fiveHour?.placed(.fiveHour)) else { continue }
      result[(snapshot.limitName ?? limitID).lowercased()] = window
    }
    return result
  }

  /// The more used of two windows; `preferred` on a tie or when the other is missing.
  private static func fuller(_ preferred: UsageWindow?, _ other: UsageWindow?) -> UsageWindow? {
    guard let preferred, let other else { return preferred ?? other }
    return other.usedPercent > preferred.usedPercent ? other : preferred
  }

  // MARK: Wire shapes (codex app-server v2, camelCase)

  private struct RPCMessage: Decodable {
    let id: Int?
    let result: RateLimitsResult?
    let error: RPCError?
  }

  private struct RPCError: Decodable {
    let message: String?
  }

  private struct RateLimitsResult: Decodable {
    let rateLimits: Snapshot?
    let rateLimitsByLimitId: [String: Snapshot]?
  }

  private struct Snapshot: Decodable {
    let limitId: String?
    let limitName: String?
    let primary: Window?
    let secondary: Window?
    let planType: String?
  }

  private struct Window: Decodable {
    let usedPercent: Double?
    let windowDurationMins: Int?
    let resetsAt: Double?
  }
}

extension UsageWindow {
  /// This window as a model bucket's window in `placement`.
  fileprivate func placed(_ placement: UsageWindowPlacement) -> UsageWindow {
    UsageWindow(usedPercent: usedPercent, resetsAt: resetsAt, windowMinutes: windowMinutes, placement: placement)
  }
}
