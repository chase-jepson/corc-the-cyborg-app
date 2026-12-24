import CoreFoundation
import Foundation

/// A diagnostic selected and reduced from a raw rollout record. A source boundary
/// can carry this value, but cannot manufacture its contents from arbitrary text.
public struct CodexLimitDiagnostic: Sendable, Equatable {
  public let line: String

  private init(line: String) { self.line = line }

  public static func parsing(_ raw: Data) -> Self? {
    CodexRolloutRecordParser.limitLine(raw).map { Self(line: $0) }
  }
}

/// What the recorder keeps of a rollout line (CX5, D5, Chase's CT-259): only a line about a limit, and of it only typed facts below. An allowlist, not a list of
/// what to remove: a prompt, a reply, a tool's output or anything Codex adds later never reaches the file, however deep it sits or whatever its words.
extension CodexRolloutRecordParser {
  /// Values found in the local rollout fixtures or in the probed CLI's limit contract. Unknown strings are not diagnostic facts to save.
  private static let reachedTypes: Set<String> = [
    "rate_limit_reached", "workspace_owner_credits_depleted", "workspace_member_credits_depleted",
    "workspace_owner_usage_limit_reached", "workspace_member_usage_limit_reached",
  ]
  private static let errorKinds: Set<String> = ["usage_limit_exceeded", "rate_limit_exceeded", "context_window_exceeded", "other"]
  // Codex 0.171.0 app-server GetAccountRateLimitsResponse.PlanType.
  private static let planTypes: Set<String> = [
    "free", "go", "plus", "pro", "prolite", "promax", "team", "self_serve_business_prolite",
    "self_serve_business_usage_based", "business", "ent26", "enterprise_cbp_automation",
    "enterprise_cbp_usage_based", "enterprise", "edu", "edu_plus", "edu_pro", "sci", "sci_plus", "unknown",
  ]
  /// The kinds whose own `message` may say a limit was hit.
  static let messageKinds: Set<String> = ["error", "stream_error", "warning", "background_event"]

  /// The whole words that name a limit, with the joined forms a renamed word could take.
  static let limitWords: Set<String> = ["limit", "limits", "ratelimit", "ratelimits", "usagelimit", "usagelimits"]

  /// Whether `text` names a limit: one of `limitWords`, whole, which Codex's own words hold too, in snake_case or camelCase (`usage_limit_reached`, `rateLimitExceeded`). `unlimited`,
  /// `delimiter` and `ulimit` don't.
  public static func namesALimit(_ text: String) -> Bool {
    words(of: text).contains(where: limitWords.contains)
  }

  /// `text`'s words, lowercased: it splits at anything that isn't a letter or a digit, and where a capital follows a small letter or a digit.
  private static func words(of text: String) -> [String] {
    var words: [String] = []
    var word = ""
    func end() {
      if !word.isEmpty { words.append(word.lowercased()) }
      word = ""
    }
    for character in text {
      guard character.isLetter || character.isNumber else {
        end()
        continue
      }
      if character.isUppercase, let last = word.last, !last.isUppercase { end() }
      word.append(character)
    }
    end()
    return words
  }

  /// This line as the recorder saves it; nil when it says nothing of a limit. Message text is used only to select a line, then discarded.
  public static func limitLine(_ line: Data) -> String? {
    guard let fields = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any], fields["type"] as? String == "event_msg",
      let payload = fields["payload"] as? [String: Any], let kind = payload["type"] as? String, let kept = limitFields(of: kind, in: payload)
    else { return nil }
    var saved: [String: Any] = ["type": "event_msg", "payload": kept]
    // The date parser accepts a valid prefix. Only copy a timestamp that it consumed in full.
    if let stamp = fields["timestamp"] as? String, stamp.utf8.count <= 64,
      stamp.wholeMatch(of: Date.ISO8601FormatStyle(includingFractionalSeconds: true)) != nil
        || stamp.wholeMatch(of: Date.ISO8601FormatStyle()) != nil {
      saved["timestamp"] = stamp
    }
    guard let data = try? JSONSerialization.data(withJSONObject: saved, options: [.sortedKeys, .withoutEscapingSlashes]) else { return nil }
    return String(decoding: data, as: UTF8.self)
  }

  private static func limitFields(of kind: String, in payload: [String: Any]) -> [String: Any]? {
    switch kind {
    case "token_count":
      guard let limits = payload["rate_limits"] as? [String: Any] else { return nil }
      let kept = keptRateLimits(limits)
      guard kept["primary"] is [String: Any] || kept["secondary"] is [String: Any] || kept["rate_limit_reached_type"] is String else { return nil }
      return ["type": kind, "rate_limits": kept]
    case "task_complete":
      guard let error = payload["error"] as? [String: Any], errorNamesALimit(error) else { return nil }
      var kept: [String: Any] = ["type": kind, "error": keptError(error)]
      if let turn = payload["turn_id"] as? String, UUID(uuidString: turn) != nil { kept["turn_id"] = turn }
      return kept
    case _ where messageKinds.contains(kind):
      guard errorNamesALimit(payload) else { return nil }
      var kept = keptError(payload)
      kept["type"] = kind
      return kept
    case "rate_limit_recovery_pending":
      return ["type": kind]
    default:
      return namesALimit(kind) ? ["type": "unrecognized_limit_event"] : nil
    }
  }

  private static func errorNamesALimit(_ error: [String: Any]) -> Bool {
    if let message = error["message"] as? String, namesALimit(message) { return true }
    switch error["codex_error_info"] {
    case let word as String: return namesALimit(word)
    case let form as [String: Any]: return form.keys.contains(where: namesALimit)
    default: return false
    }
  }

  /// The parser's error kind and reset only. The message may include request details, even when it names a limit.
  private static func keptError(_ error: [String: Any]) -> [String: Any] {
    switch error["codex_error_info"] {
    case let word as String:
      return ["codex_error_info": errorKinds.contains(word) ? word : "unrecognized_limit_error"]
    case let form as [String: Any] where !form.isEmpty:
      var safe: [String: Any] = [:]
      for (word, value) in form where errorKinds.contains(word) {
        safe[word] = errorDetails(value)
      }
      if safe.isEmpty {
        // The enclosing message can identify a limit even when this reason uses different words.
        // A Codex error has one discriminant. Never attribute a reset to an ambiguous unknown reason.
        safe["unrecognized_limit_error"] = form.count == 1 ? errorDetails(form.values.first) : [:]
      }
      return ["codex_error_info": safe]
    default: return [:]
    }
  }

  private static func errorDetails(_ value: Any?) -> [String: Any] {
    guard let detail = value as? [String: Any], let reset = number(detail["resets_at"]),
      SignalTime.epochDate(reset.doubleValue) != nil else { return [:] }
    return ["resets_at": reset]
  }

  private static func keptRateLimits(_ limits: [String: Any]) -> [String: Any] {
    var kept: [String: Any] = [:]
    // Preserve the presence and type of account-specific metadata without copying its contents.
    for name in ["limit_id", "limit_name", "individual_limit"] where limits[name] is NSNull { kept[name] = NSNull() }
    if let id = limits["limit_id"] as? String { kept["limit_id"] = id == "codex" ? id : "<redacted>" }
    if limits["limit_name"] is String { kept["limit_name"] = "<redacted>" }
    if limits["individual_limit"] is [String: Any] { kept["individual_limit"] = [String: Any]() }
    for name in ["primary", "secondary"] {
      if limits[name] is NSNull { kept[name] = NSNull() }
      else if let window = limits[name] as? [String: Any] {
        let safe = keptWindow(window)
        if !safe.isEmpty { kept[name] = safe }
      }
    }
    if limits["credits"] is NSNull { kept["credits"] = NSNull() }
    else if let credits = limits["credits"] as? [String: Any] {
      var safe: [String: Any] = [:]
      for name in ["has_credits", "unlimited"] {
        if let flag = boolean(credits[name]) { safe[name] = flag }
      }
      if !safe.isEmpty { kept["credits"] = safe }
    }
    if limits["spend_control_reached"] is NSNull { kept["spend_control_reached"] = NSNull() }
    else if let flag = boolean(limits["spend_control_reached"]) { kept["spend_control_reached"] = flag }
    if limits["plan_type"] is NSNull { kept["plan_type"] = NSNull() }
    else if let plan = limits["plan_type"] as? String { kept["plan_type"] = planTypes.contains(plan) ? plan : "unrecognized" }
    if limits["rate_limit_reached_type"] is NSNull { kept["rate_limit_reached_type"] = NSNull() }
    else if let reason = limits["rate_limit_reached_type"] as? String {
      kept["rate_limit_reached_type"] = reachedTypes.contains(reason) ? reason : "unrecognized"
    }
    return kept
  }

  private static func keptWindow(_ window: [String: Any]) -> [String: Any] {
    var kept: [String: Any] = [:]
    if let used = number(window["used_percent"]), used.doubleValue >= 0 { kept["used_percent"] = used }
    if let minutes = number(window["window_minutes"]), minutes.doubleValue >= 0,
      minutes.doubleValue.rounded() == minutes.doubleValue, Int(exactly: minutes.doubleValue) != nil { kept["window_minutes"] = minutes }
    if let reset = number(window["resets_at"]), SignalTime.epochDate(reset.doubleValue) != nil { kept["resets_at"] = reset }
    return kept
  }

  private static func number(_ value: Any?) -> NSNumber? {
    guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(), number.doubleValue.isFinite else { return nil }
    return number
  }

  private static func boolean(_ value: Any?) -> Bool? {
    guard let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else { return nil }
    return number.boolValue
  }
}
