import Foundation

/// Helpers shared by the provider parsers.
enum ParsingSupport {
  /// Newline-delimited JSON (stream-json, JSON-RPC over stdio, rollout files) split into lines.
  /// Empty lines are dropped; a trailing partial line is kept and simply fails to decode.
  static func lines(of data: Data) -> [Data] {
    data.split(separator: UInt8(ascii: "\n")).map { Data($0) }.filter { !$0.isEmpty }
  }

  private static let fractionalISO = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
  private static let wholeSecondISO = Date.ISO8601FormatStyle()

  /// An ISO-8601 time with or without fractional seconds ("…59.950453+00:00", "…00+00:00", "…Z").
  static func isoDate(_ text: String?) -> Date? {
    guard let text else { return nil }
    return (try? fractionalISO.parse(text)) ?? (try? wholeSecondISO.parse(text))
  }

  /// Unix seconds, as Codex reports reset times.
  static func unixDate(_ seconds: Double?) -> Date? {
    seconds.map { Date(timeIntervalSince1970: $0) }
  }

  /// Classifies a provider's error text. Signed-out wins first: its text may name the rate-limits
  /// request itself ("authentication required to read rate limits").
  static func classifyError(_ message: String?) -> UsageFailure {
    let text = (message ?? "").lowercased()
    let has = { (needles: [String]) in needles.contains { text.contains($0) } }
    if has(["not logged in", "not signed in", "login required", "authentication required", "please log in"]) {
      return .notSignedIn
    }
    if has(["429", "rate limit exceeded", "rate limited", "rate_limit_exceeded", "too many requests"]) {
      return .rateLimited
    }
    if has(["401", "403", "unauthorized", "forbidden", "expired", "revoked", "invalid credential"]) {
      return .authRejected
    }
    return .providerError
  }
}
